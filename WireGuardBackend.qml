import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// WireGuard backend: manages the plain *.conf WireGuard profiles in a profiles
// directory (default ~/.config/omarchy/vpn/profiles/) with wg-quick. The
// interface name is the config basename, and `wg show interfaces` — which needs
// no root — reports what is up, so status is pollable without elevation.
// Connecting needs root. If the machine has passwordless sudo configured for
// wg-quick specifically (`sudo -n wg-quick ...` succeeds without a prompt),
// that is used silently; otherwise this falls back to pkexec, which raises a
// polkit password dialog.
//
// The panel owns the translations and passes them in as `strings`; every
// display string goes through tr() so changing Omarchy's language re-renders
// the bindings live. The controller reads `englishSummary` for the CLI, which
// stays in English like every other diagnostic.
Item {
  id: root
  visible: false

  property var settings: ({})
  property var strings: null

  readonly property string backendId: "wireguard"
  readonly property string label: "WireGuard"
  readonly property string glyph: Model.GLYPH_SHIELD

  property var profiles: []
  property var healthByInterface: ({})
  property var _previousHealth: ({})
  property double _healthSampleTime: 0
  property var pingInfo: null
  property var geoInfo: null

  // Transient status is kept as a key and an argument rather than a finished
  // sentence, so a language switch while it is on screen translates it too.
  property string actionKey: ""
  property string actionArg: ""
  readonly property string actionStatus: actionKey === ""
    ? ""
    : Model.format(root.tr(actionKey, actionKey), actionArg)
  property string lastError: ""

  function tr(key, fallback) {
    if (root.strings && typeof root.strings.t === "function") {
      var value = root.strings.t(key, fallback)
      if (typeof value === "string" && value !== "") return value
    }
    return fallback !== undefined ? fallback : key
  }

  function setAction(key, arg) {
    root.actionKey = key
    root.actionArg = Model.elide(arg === undefined ? "" : String(arg), 120)
    actionStatusTimer.restart()
  }

  function clearAction() {
    root.actionKey = ""
    root.actionArg = ""
    actionStatusTimer.stop()
  }

  function setError(key, fallback) {
    root.lastError = root.tr(key, fallback)
  }

  function clearError() {
    root.lastError = ""
  }

  // Make the one common system-package failure actionable. Without the
  // provider wg-quick reaches set_dns, fails, and tears the interface back
  // down, so the raw line looks like the tunnel itself was rejected.
  function connectError(output) {
    if (Model.isResolvconfError(output)) {
      return root.tr("vpn.error.resolvconf", "WireGuard could not set DNS because resolvconf is missing. Install systemd-resolvconf or openresolv from the official repositories.")
    }
    return Model.elide(output, 160)
  }

  // Map the small codes the import/remove shell helpers print to strings a
  // person can act on. Anything else is technical output, elided and shown raw.
  function setShellError(raw, fallbackKey, fallbackText) {
    root.clearAction()
    var text = String(raw || "").trim()
    if (text.indexOf("code:exists") === 0) return root.setError("vpn.error.exists", "A profile with that name already exists.")
    if (text.indexOf("code:notconf") === 0) return root.setError("vpn.error.notConf", "Choose a WireGuard .conf file.")
    if (text.indexOf("code:read") === 0) return root.setError("vpn.error.read", "That file cannot be read.")
    if (text.indexOf("code:size") === 0) return root.setError("vpn.error.size", "That file is empty or too large to be a WireGuard profile.")
    if (text.indexOf("code:dir") === 0) return root.setError("vpn.error.dir", "The profiles folder cannot be created.")
    if (text.indexOf("code:copy") === 0) return root.setError("vpn.error.copy", "The profile could not be saved.")
    if (text.indexOf("code:path") === 0) return root.setError("vpn.error.path", "That profile is outside the profiles folder.")
    if (text.indexOf("code:missing") === 0) return root.setError("vpn.error.missing", "That profile no longer exists.")
    if (text.indexOf("code:remove") === 0) return root.setError("vpn.error.remove", "The profile could not be removed.")
    root.lastError = Model.elide(text !== "" ? text : root.tr(fallbackKey, fallbackText), 160)
  }

  onConnectedChanged: {
    if (!connected) {
      pingInfo = null
      _previousHealth = ({})
      _healthSampleTime = 0
    } else if (!pingProcess.running) {
      pingProcess.running = true
    }
  }

  property bool _wgPresent: false
  property bool _probed: false
  // Detected after the tools are found: does `sudo -n wg-quick ...` work
  // without a password prompt? If so, elevate() prefers it over pkexec so
  // connecting is silent on machines with a NOPASSWD sudoers rule for
  // wg-quick.
  property bool _sudoNoPasswd: false

  // Builds the elevated command for a wg-quick action, e.g. elevate(["up", path]).
  function elevate(args) {
    var prefix = root._sudoNoPasswd ? ["sudo", "-n"] : ["pkexec"]
    return prefix.concat(["wg-quick"]).concat(args)
  }

  // -1 follows reality, 0/1 overrides it while a command is in flight, so the
  // switch flips the instant it is clicked instead of waiting a poll cycle.
  property int _desired: -1
  property var _pendingTarget: null
  property var _pendingRemoval: null
  // "" when nothing is in flight, "handover" while the old tunnel is being
  // taken down, "final" while the picked one comes up.
  property string _stage: ""

  readonly property bool detected: _wgPresent
  readonly property bool connected: _desired === -1 ? _activeNow : (_desired === 1)
  readonly property bool _activeNow: Model.activeWgProfile(profiles) !== null
  readonly property bool _working: connectProcess.running || chainTimer.running || _desired !== -1
  // Polling is not an action: a background refresh should not make the master
  // switch flicker or refuse a click every fifteen seconds.
  readonly property bool busy: _working || removeProcess.running || importProcess.running

  readonly property string profilesDir: {
    var dir = String(root.setting("profilesDir", "~/.config/omarchy/vpn/profiles")).trim()
    if (dir === "") dir = "~/.config/omarchy/vpn/profiles"
    var home = Quickshell.env("HOME") || ""
    if (dir === "~") return home
    if (dir.indexOf("~/") === 0) return home + dir.substring(1)
    return dir
  }

  // The display copy is bounded; the English copy keeps the full name so
  // connectionKey stays stable and collision-free.
  readonly property string summary: Model.elide(Model.wgSummary(profiles, root.tr), 120)
  readonly property string englishSummary: Model.wgSummary(profiles, null)
  readonly property var details: Model.wgDetails(profiles, healthByInterface, pingInfo, geoInfo, root.tr, Commons.I18n.formatNumber)
  readonly property var targets: Model.wgTargets(profiles, root.tr)
  readonly property string emptyText: Model.format(root.tr("vpn.empty.noProfiles", "No profiles yet. Drop a WireGuard *.conf in %1"), profilesDir)
  readonly property string setupHint: !_wgPresent
    ? root.tr("vpn.setup.noTools", "WireGuard tools (wg / wg-quick) are not installed.")
    : (profiles.length === 0 ? emptyText : "")
  readonly property var activeProfile: Model.activeWgProfile(profiles)
  readonly property var activeHealth: activeProfile ? healthByInterface[Model.wgInterfaceFor(activeProfile.confFile)] : null
  readonly property real rxRate: activeHealth ? (activeHealth.rxRate || 0) : 0
  readonly property real txRate: activeHealth ? (activeHealth.txRate || 0) : 0
  readonly property real rxBytes: activeHealth ? (activeHealth.rxBytes || 0) : 0
  readonly property real txBytes: activeHealth ? (activeHealth.txBytes || 0) : 0
  readonly property string endpoint: activeHealth && activeHealth.endpoints && activeHealth.endpoints.length > 0 ? activeHealth.endpoints[0] : ""

  readonly property string currentKey: {
    var profile = activeProfile
    return profile ? "profile:" + profile.name : ""
  }

  readonly property string healthWarning: {
    var profile = activeProfile
    if (!profile) return ""
    var health = activeHealth
    return health && !health.defaultRoute
      ? root.tr("vpn.health.noDefaultRoute", "This profile has no default route; some traffic may bypass the VPN.")
      : ""
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  // Probing only. `detected` depends on the tools being installed, so the
  // controller keeps calling this on a machine that has wg-quick but no
  // profiles. Once probed this is a no-op unless the user asks again.
  function detect(force) {
    if (wgProbe.running) return
    if (_probed && force !== true) return
    wgProbe.running = true
  }

  function _probeFinished() {
    root._probed = true
    if (root._wgPresent) root.refresh()
  }

  function refresh() {
    if (!_wgPresent || listProcess.running || statusProcess.running || removeProcess.running) return
    listProcess.running = true
  }

  function connectTo(target) {
    if (!detected || _working || !target || !target.confFile) return

    if (target.blocked || target.hasHooks) {
      root.lastError = root.tr("vpn.action.blocked", "Blocked: Profile contains executable root hooks (PostUp/PreUp). Remove hooks to connect.")
      setAction("vpn.action.blocked")
      return
    }
    // Clicking the profile that is already up is not a request to bring it up
    // twice; wg-quick would fail with "already exists".
    if (target.active || target.key === currentKey) return

    _desired = 1
    _pendingTarget = target
    clearError()
    setAction("vpn.action.connecting", target.label)

    // wg-quick will happily run two tunnels at once, and picking one profile
    // is never a request for both. The controller only enforces this between
    // backends, so the profiles inside this one take each other down: the
    // active tunnel first, then the one that was asked for.
    var active = Model.activeWgProfile(profiles)
    if (active && active.confFile !== target.confFile) {
      _stage = "handover"
      connectProcess.command = root.elevate(["down", active.confFile])
    } else {
      _stage = "final"
      connectProcess.command = root.elevate(["up", target.confFile])
    }
    connectProcess.running = true
  }

  function disconnect() {
    if (!detected || _working) return

    var active = Model.activeWgProfile(profiles)
    if (!active) return

    _desired = 0
    _stage = "final"
    clearError()
    setAction("vpn.action.disconnecting")
    connectProcess.command = root.elevate(["down", active.confFile])
    connectProcess.running = true
  }

  function reconnect() {
    if (!detected || _working) return
    var active = Model.activeWgProfile(profiles)
    if (!active) return
    _desired = 1
    _pendingTarget = active
    _stage = "handover"
    clearError()
    setAction("vpn.action.reconnecting", active.name)
    connectProcess.command = root.elevate(["down", active.confFile])
    connectProcess.running = true
  }

  function toggleConnection() {
    if (connected) {
      disconnect()
      return
    }
    if (profiles.length === 1) {
      connectTo(targets[0])
    } else if (profiles.length === 0) {
      setAction("vpn.action.noProfiles", profilesDir)
    } else {
      setAction("vpn.action.pickProfile")
    }
  }

  function openProfilesFolder() {
    Quickshell.execDetached([
      "bash", "-c",
      "mkdir -m 0700 -p -- " + Util.shellQuote(root.profilesDir) + " && xdg-open " + Util.shellQuote(root.profilesDir)
    ])
  }

  // The desktop portal's file chooser, through Omarchy's helper. It is a real
  // portal dialog (theme and sandbox aware), and the fallbacks only exist for
  // older Omarchy releases.
  function pickAndImport() {
    if (pickerProcess.running || importProcess.running) return
    root.clearError()
    root.clearAction()
    pickerProcess.running = true
  }

  function importChosen(path) {
    root.clearError()
    root.clearAction()
    var name = Model.safeProfileFileName(path)
    if (name === "") {
      setError("vpn.error.notConf", "Choose a WireGuard .conf file.")
      return
    }
    importProcess.command = [
      "bash", "-c",
      "src=" + Util.shellQuote(path) + "; " +
      "dest=" + Util.shellQuote(root.profilesDir) + "; " +
      "name=" + Util.shellQuote(name) + "; " +
      "[[ -f \"$src\" && -r \"$src\" ]] || { echo 'code:read' >&2; exit 3; }; " +
      "size=$(stat -c %s -- \"$src\" 2>/dev/null) || { echo 'code:read' >&2; exit 3; }; " +
      "(( size > 0 && size <= 65536 )) || { echo 'code:size' >&2; exit 4; }; " +
      "mkdir -m 0700 -p -- \"$dest\" || { echo 'code:dir' >&2; exit 5; }; " +
      "[[ -e \"$dest/$name\" || -L \"$dest/$name\" ]] && { echo 'code:exists' >&2; exit 6; }; " +
      "umask 077; set -o noclobber; " +
      "cat -- \"$src\" > \"$dest/$name\" || { rm -f -- \"$dest/$name\"; echo 'code:copy' >&2; exit 7; }; " +
      "chmod 0600 -- \"$dest/$name\" || { rm -f -- \"$dest/$name\"; echo 'code:copy' >&2; exit 8; }; " +
      "printf '%s\\n' \"$name\""
    ]
    importProcess.running = true
  }

  function removeProfile(target) {
    if (!target || !target.confFile) return
    root.clearError()
    root.clearAction()
    if (_working) {
      setError("vpn.error.busy", "A tunnel action is still running. Try again in a moment.")
      return
    }

    // wg-quick down reads the config to undo its routes. Deleting the file
    // first would leave that teardown without the file it needs, so an active
    // profile comes down first and is removed when the command reports back.
    if (root.activeProfile && target.confFile === root.activeProfile.confFile) {
      root._pendingRemoval = target
      root.disconnect()
      return
    }
    root.runRemove(target)
  }

  function runRemove(target) {
    root._pendingRemoval = null
    root.clearError()
    root.clearAction()
    removeProcess.command = [
      "bash", "-c",
      "dest=" + Util.shellQuote(root.profilesDir) + "; " +
      "f=" + Util.shellQuote(target.confFile) + "; " +
      "case \"$f\" in \"$dest\"/*.conf) ;; *) echo 'code:path' >&2; exit 3;; esac; " +
      "[[ -f \"$f\" ]] || { echo 'code:missing' >&2; exit 4; }; " +
      "rm -f -- \"$f\" || { echo 'code:remove' >&2; exit 5; }; " +
      "printf '%s\\n' " + Util.shellQuote(target.name || target.label)
    ]
    removeProcess.running = true
  }

  // A config appearing mid-session (or being renamed) should show up, so the
  // list carries a raw conf path to the parser instead of a name the widget
  // invented. The active flag comes from `wg show interfaces`, matched on the
  // interface name wg-quick derives from the basename.
  function applyProfiles(entries) {
    var list = []
    for (var i = 0; i < entries.length; i++) {
      var item = entries[i]
      var confFile = typeof item === "string" ? item : item.path
      var hasHooks = typeof item === "object" ? item.hasHooks === true : false
      var name = Model.wgInterfaceFor(confFile)
      if (name === "") continue
      list.push({
        name: name,
        confFile: confFile,
        hasHooks: hasHooks,
        active: root.upInterfaces.indexOf(name) !== -1
      })
    }
    root.profiles = list
    if (_desired !== -1 && (Model.activeWgProfile(list) !== null) === (_desired === 1)) _desired = -1
  }

  Timer {
    id: actionStatusTimer
    interval: 3200
    repeat: false
    onTriggered: root.clearAction()
  }

  Process {
    id: wgProbe
    command: ["omarchy-cmd-present", "wg"]
    running: true
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      root._wgPresent = exitCode === 0
      root._probeFinished()
      // Only ask sudo about wg-quick when there is a wg to elevate. The probe
      // itself never prompts: -n makes sudo fail immediately when a password
      // would be required.
      if (root._wgPresent) sudoProbe.running = true
    }
  }

  Process {
    id: sudoProbe
    command: ["sudo", "-n", "wg-quick", "--help"]
    running: false
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      root._sudoNoPasswd = exitCode === 0
    }
  }

  // List *.conf profiles in the profiles directory and scan for dangerous root
  // execution hooks (PostUp/PreUp/PreDown/PostDown) before offering to connect.
  // A scanner error fails closed: an unreadable file is treated as unsafe.
  Process {
    id: listProcess
    running: false
    command: [
      "bash", "-c",
      "LC_ALL=C; " +
      "dir=" + Util.shellQuote(root.profilesDir) + "; " +
      "mkdir -m 0700 -p -- \"$dir\" 2>/dev/null || true; " +
      "[[ -O \"$dir\" ]] && chmod 0700 -- \"$dir\" 2>/dev/null; " +
      "for f in \"$dir\"/*.conf; do " +
      "  [[ -f \"$f\" && -r \"$f\" ]] || continue; " +
      "  grep -Eiq '^[[:space:]]*(preup|postup|predown|postdown)[[:space:]]*=' \"$f\" 2>/dev/null; " +
      "  status=$?; " +
      "  if (( status == 0 )); then h=has_hooks; elif (( status == 1 )); then h=safe; else h=has_hooks; fi; " +
      "  printf '%s\\t%s\\n' \"$f\" \"$h\"; " +
      "done"
    ]
    stdout: StdioCollector { id: listStdout; waitForEnd: true }
    stderr: StdioCollector { id: listStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.clearAction()
        root.lastError = Model.elide(String(listStderr.text || "") || root.tr("vpn.error.list", "Could not list WireGuard profiles"), 160)
        return
      }
      root.lastError = ""
      var entries = Model.parseProfileListing(String(listStdout.text || ""))
      root._pendingFiles = entries
      statusProcess.running = true
    }
  }

  // `wg show interfaces` needs no root and reports the up interfaces by name.
  // Status lags a beat after wg-quick returns, so the settle timer re-asks a
  // few times before letting _desired lapse.
  Process {
    id: statusProcess
    running: false
    command: ["wg", "show", "interfaces"]
    stdout: StdioCollector { id: statusStdout; waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      root.upInterfaces = exitCode === 0
        ? Model.parseWgInterfaces(String(statusStdout.text || ""))
        : []
      root.applyProfiles(root._pendingFiles || [])
      root._pendingFiles = null
      if (!healthProcess.running) healthProcess.running = true
    }
  }

  property var _pendingFiles: null
  property var upInterfaces: []

  Process {
    id: healthProcess
    running: false
    command: [
      "bash", "-c",
      "LC_ALL=C; " +
      "dir=" + Util.shellQuote(root.profilesDir) + "; " +
      "for iface in $(wg show interfaces 2>/dev/null); do " +
      "[[ \"$iface\" =~ ^[a-zA-Z0-9_.-]+$ ]] || continue; " +
      "rx=0; tx=0; ep=\"\"; allowed=\"\"; " +
      "[[ -r \"/sys/class/net/$iface/statistics/rx_bytes\" ]] && read -r rx < \"/sys/class/net/$iface/statistics/rx_bytes\"; " +
      "[[ -r \"/sys/class/net/$iface/statistics/tx_bytes\" ]] && read -r tx < \"/sys/class/net/$iface/statistics/tx_bytes\"; " +
      "conf=\"$dir/$iface.conf\"; " +
      "if [[ -r \"$conf\" ]]; then " +
      "  while IFS=\"=\" read -r rawk rawv || [[ -n \"$rawk\" ]]; do " +
      "    k=\"${rawk//[[:space:]]/}\"; v=\"${rawv%%#*}\"; v=\"${v//[[:space:]]/}\"; " +
      "    case \"${k,,}\" in " +
      "      endpoint) ep=\"$v\" ;; " +
      "      allowedips) allowed=\"$v\" ;; " +
      "    esac; " +
      "  done < \"$conf\"; " +
      "fi; " +
      "printf \"%s\\t%s\\t%s\\t%s\\t%s\\n\" \"$iface\" \"$rx\" \"$tx\" \"$ep\" \"$allowed\"; " +
      "done"
    ]
    stdout: StdioCollector { id: healthStdout; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      var now = Date.now()
      var next = Model.parseSysfsStats(String(healthStdout.text || ""))
      var previous = root._previousHealth
      var elapsed = root._healthSampleTime > 0 ? Math.max(0.001, (now - root._healthSampleTime) / 1000) : 0
      for (var iface in next) {
        var prior = previous[iface]
        if (prior && elapsed > 0) {
          next[iface].rxRate = Math.max(0, next[iface].rxBytes - prior.rxBytes) / elapsed
          next[iface].txRate = Math.max(0, next[iface].txBytes - prior.txBytes) / elapsed
        }
      }
      root.healthByInterface = next
      root._previousHealth = next
      root._healthSampleTime = now

      if (root.connected && !pingProcess.running) {
        pingProcess.running = true
      }
    }
  }

  Process {
    id: pingProcess
    running: false
    command: ["ping", "-c", "2", "-W", "1", "1.1.1.1"]
    stdout: StdioCollector { id: pingStdout; waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      if (root.connected) {
        root.pingInfo = Model.parsePingOutput(String(pingStdout.text || ""))
      } else {
        root.pingInfo = null
      }
    }
  }

  Process {
    id: pickerProcess
    running: false
    command: [
      "bash", "-c",
      "title=" + Util.shellQuote(root.tr("vpn.import.title", "Select WireGuard Configuration")) + "; " +
      "if command -v omarchy-file-select >/dev/null 2>&1; then " +
      "  exec omarchy-file-select --title \"$title\" --extensions conf; " +
      "fi; " +
      "if command -v zenity >/dev/null 2>&1; then " +
      "  exec zenity --file-selection --title=\"$title\" --file-filter='WireGuard config (*.conf) | *.conf'; " +
      "fi; " +
      "if command -v kdialog >/dev/null 2>&1; then " +
      "  exec kdialog --getopenfilename " + Util.shellQuote((Quickshell.env("HOME") || "") + "/Downloads") + " '*.conf|WireGuard config (*.conf)'; " +
      "fi; " +
      "echo 'no file chooser' >&2; exit 2"
    ]
    stdout: StdioCollector { id: pickerStdout; waitForEnd: true }
    stderr: StdioCollector { id: pickerStderr; waitForEnd: true }
    onExited: function(exitCode) {
      // omarchy-file-select and zenity both use 1 for "nothing picked", which
      // is a decision and not an error.
      if (exitCode === 1) return
      if (exitCode !== 0) {
        root.setShellError(String(pickerStderr.text || ""), "vpn.error.chooser", "No file chooser is available.")
        return
      }
      var picked = String(pickerStdout.text || "").trim()
      if (picked !== "") root.importChosen(picked)
    }
  }

  Process {
    id: importProcess
    running: false
    command: []
    stdout: StdioCollector { id: importStdout; waitForEnd: true }
    stderr: StdioCollector { id: importStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.setShellError(String(importStderr.text || ""), "vpn.error.import", "The profile could not be imported.")
        return
      }
      var name = String(importStdout.text || "").trim()
      if (name !== "") {
        root.clearError()
        root.setAction("vpn.action.imported", name)
        root.refresh()
      }
    }
  }

  Process {
    id: removeProcess
    running: false
    command: []
    stdout: StdioCollector { id: removeStdout; waitForEnd: true }
    stderr: StdioCollector { id: removeStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.setShellError(String(removeStderr.text || ""), "vpn.error.remove", "The profile could not be removed.")
        return
      }
      var name = String(removeStdout.text || "").trim()
      if (name !== "") {
        root.clearError()
        root.setAction("vpn.action.removed", name)
        root.refresh()
      }
    }
  }

  Process {
    id: connectProcess
    running: false
    command: []
    stdout: StdioCollector { id: connectStdout; waitForEnd: true }
    stderr: StdioCollector { id: connectStderr; waitForEnd: true }
    onExited: function(exitCode) {
      var output = String(connectStderr.text || "") + "\n" + String(connectStdout.text || "")

      // The old tunnel is down (or refused to come down, which is not a reason
      // to swallow the connect the user asked for). Either way, bring up the
      // one they picked.
      if (root._stage === "handover") {
        root._stage = ""
        chainTimer.restart()
        return
      }

      root._stage = ""
      if (exitCode !== 0) {
        root._desired = -1
        root.lastError = root.connectError(output)
      } else {
        root.lastError = ""
      }
      root._pendingTarget = null

      // A removal that was waiting for the tunnel to come down can run now.
      var pending = root._pendingRemoval
      if (pending) {
        root._pendingRemoval = null
        if (exitCode === 0) {
          root.runRemove(pending)
        } else {
          root.setError("vpn.error.removeActive", "The tunnel could not be disconnected, so the profile was left in place.")
          root.clearAction()
        }
      } else {
        root.clearAction()
      }

      settleTimer.ticks = 0
      settleTimer.restart()
      root.refresh()
    }
  }

  // Starting the second command from inside onExited would re-enter the process
  // that is still finishing, so the handover hops through the event loop first.
  Timer {
    id: chainTimer
    interval: 0
    repeat: false
    onTriggered: {
      var target = root._pendingTarget
      if (!target) {
        root._stage = ""
        root._desired = -1
        root.clearAction()
        return
      }
      root._stage = "final"
      connectProcess.command = root.elevate(["up", target.confFile])
      connectProcess.running = true
    }
  }

  Timer {
    id: settleTimer
    property int ticks: 0
    interval: 1500
    repeat: true
    running: false
    onTriggered: {
      settleTimer.ticks += 1
      root.refresh()
      if (settleTimer.ticks >= 4) {
        settleTimer.ticks = 0
        settleTimer.running = false
        root._desired = -1
      }
    }
  }
}
