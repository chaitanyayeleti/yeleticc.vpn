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
  // The latency ping is an outbound request. It follows the same privacy
  // switch as the IP lookup so "lookup off" really means no traffic of its own.
  readonly property bool networkChecksEnabled: setting("lookupPublicIp", true) === true

  // Transient status is kept as a key and an argument rather than a finished
  // sentence, so a language switch while it is on screen translates it too.
  property string actionKey: ""
  property string actionArg: ""
  readonly property string actionStatus: actionKey === ""
    ? ""
    : Model.format(root.tr(actionKey, actionKey), actionArg)
  // Errors are stored as a key (or a raw diagnostic), never as a finished
  // sentence, so switching language re-renders a visible error too.
  property string errorKey: ""
  property string errorFallback: ""
  property string errorArg: ""
  property string lastErrorRaw: ""
  readonly property string lastError: {
    if (root.errorKey !== "") return Model.format(root.tr(root.errorKey, root.errorFallback), root.errorArg)
    return root.lastErrorRaw
  }
  // A failed scan is cleared by the next successful scan; an action error is
  // cleared only by the user's next action or a later success. Polling must
  // never erase the reason a connect/disconnect failed.
  property bool _listErrorActive: false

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

  function setError(key, fallback, arg) {
    root._listErrorActive = false
    root.errorKey = key || ""
    root.errorFallback = fallback || ""
    root.errorArg = arg === undefined || arg === null ? "" : String(arg)
    root.lastErrorRaw = ""
  }

  function setRawError(text) {
    root._listErrorActive = false
    root.errorKey = ""
    root.errorFallback = ""
    root.errorArg = ""
    root.lastErrorRaw = String(text === undefined || text === null ? "" : text)
  }

  function clearError() {
    root._listErrorActive = false
    root.errorKey = ""
    root.errorFallback = ""
    root.errorArg = ""
    root.lastErrorRaw = ""
  }

  function isAuthCancellation(exitCode) {
    return !root._sudoNoPasswd && (exitCode === 126 || exitCode === 127)
  }

  // Make the common system failures actionable and keep localised errors as
  // keys. Raw wg-quick diagnostics are the fallback for anything unexpected.
  function errorInfo(output, exitCode) {
    var text = String(output || "").trim()
    if (!root._sudoNoPasswd && exitCode === 126) {
      return { key: "vpn.error.authCancelled", fallback: "Authentication was cancelled.", raw: "" }
    }
    if (!root._sudoNoPasswd && exitCode === 127) {
      return { key: "vpn.error.authRefused", fallback: "Authentication was refused.", raw: "" }
    }
    if (Model.isResolvconfError(text)) {
      return {
        key: "vpn.error.resolvconf",
        fallback: "WireGuard could not set DNS because resolvconf is missing. Install systemd-resolvconf or openresolv from the official repositories.",
        raw: ""
      }
    }
    if (text === "") return { key: "vpn.error.command", fallback: "The WireGuard command failed.", raw: "" }
    return { key: "", fallback: "", raw: Model.elide(text, 160) }
  }

  // Map the small codes the import/remove shell helpers print to strings a
  // person can act on. Anything else is technical output, elided and shown raw.
  function setShellError(raw, fallbackKey, fallbackText) {
    root._listErrorActive = false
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
    if (text === "") return root.setError(fallbackKey, fallbackText)
    root.setRawError(Model.elide(text, 160))
  }

  onConnectedChanged: {
    if (!connected) {
      pingInfo = null
      _previousHealth = ({})
      _healthSampleTime = 0
    }
  }

  // Ping only after the kernel actually reports the tunnel up, never on the
  // optimistic _desired state while wg-quick is still running.
  onActiveNowChanged: {
    if (!activeNow) {
      pingInfo = null
    } else if (networkChecksEnabled && !pingProcess.running) {
      pingProcess.running = true
    }
  }

  onNetworkChecksEnabledChanged: {
    if (!networkChecksEnabled) {
      pingInfo = null
      if (pingProcess.running) pingProcess.running = false
    } else if (activeNow && !pingProcess.running) {
      pingProcess.running = true
    }
  }

  property bool _wgPresent: false
  property bool _probed: false
  property bool _ready: false
  property bool _sudoWgShow: false
  // Detected after the tools are found: does `sudo -n wg-quick ...` work
  // without a password prompt? If so, elevateWgQuick() prefers it over pkexec so
  // connecting is silent on machines with a NOPASSWD sudoers rule for
  // wg-quick.
  property bool _sudoNoPasswd: false

  function polkitReason(action, confFile) {
    var name = Model.wgInterfaceFor(confFile)
    if (action === "down") return Model.format(root.tr("vpn.polkit.disconnect", "Disconnect WireGuard profile %1"), name)
    if (root._op === "reconnect") return Model.format(root.tr("vpn.polkit.reconnect", "Reconnect WireGuard profile %1"), name)
    return Model.format(root.tr("vpn.polkit.connect", "Connect to WireGuard profile %1"), name)
  }

  // Builds the elevated command for one wg-quick action. pkexec gets an
  // Omarchy polkit expectation first, so the password card says why it is
  // asking instead of showing a bare command line. exec preserves pkexec's
  // 126/127 cancelled/refused exit codes.
  function elevateWgQuick(action, confFile) {
    if (root._sudoNoPasswd) return ["sudo", "-n", "wg-quick", action, confFile]
    var program = "wg-quick " + action + " " + confFile
    var reason = root.polkitReason(action, confFile)
    return [
      "bash", "-c",
      'omarchy-shell -q omarchy.polkit expect "$1" "$2" 2>/dev/null || true; shift 2; exec pkexec "$@"',
      "_", program, reason, "wg-quick", action, confFile
    ]
  }

  // -1 follows reality, 0/1 overrides it while a command is in flight, so the
  // switch flips the instant it is clicked instead of waiting a poll cycle.
  property int _desired: -1
  property var _pendingTarget: null
  property var _pendingRemoval: null
  // High-level action in flight: "" | "connect" | "disconnect" |
  // "reconnect" | "remove-active". `_phase` is the elevated command that the
  // preflight is about to allow: "down" or "up".
  property string _op: ""
  property string _phase: ""
  property string _nextAction: ""
  property string _nextConf: ""

  readonly property bool detected: _wgPresent
  readonly property bool ready: _ready
  readonly property bool connected: _desired === -1 ? activeNow : (_desired === 1)
  readonly property bool activeNow: Model.activeWgProfile(profiles) !== null
  readonly property bool _working: verifyProcess.running || connectProcess.running || _desired !== -1
  // Polling is not an action: a background refresh should not make the master
  // switch flicker or refuse a click every fifteen seconds.
  readonly property bool busy: _working || removeProcess.running || importProcess.running

  readonly property string profilesDir: Model.resolveProfilesDir(
    root.setting("profilesDir", "~/.config/omarchy/vpn/profiles"),
    Quickshell.env("HOME") || ""
  )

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
    if (!_wgPresent || _op !== "" || verifyProcess.running || connectProcess.running
        || listProcess.running || statusProcess.running || removeProcess.running) return
    listProcess.running = true
  }

  // Every elevated wg-quick command is preceded by a fresh read of the exact
  // profile file. The listing scan only decides how rows look; it is never
  // trusted as authorization. A missing, unreadable, or hook-carrying file
  // fails closed, and the timer/removal flags are cleared with it so a failed
  // preflight cannot leave a queued operation behind.
  function beginAction(op, target) {
    root._op = op
    root._pendingTarget = target || null
    root._pendingRemoval = null
    root.clearError()
  }

  function abortAction(errorKey, fallback, raw, actionKey) {
    root._op = ""
    root._phase = ""
    root._nextAction = ""
    root._nextConf = ""
    root._pendingTarget = null
    root._pendingRemoval = null
    root._desired = -1
    root._listErrorActive = false
    root.errorKey = errorKey || ""
    root.errorFallback = fallback || ""
    root.errorArg = ""
    root.lastErrorRaw = raw || ""
    if (actionKey && actionKey !== "") root.setAction(actionKey)
    else root.clearAction()
    settleTimer.ticks = 0
    settleTimer.restart()
    root.refresh()
  }

  function finishAction() {
    root._op = ""
    root._phase = ""
    root._nextAction = ""
    root._nextConf = ""
    root._pendingTarget = null
    root._pendingRemoval = null
    root.clearError()
    root.clearAction()
    settleTimer.ticks = 0
    settleTimer.restart()
    root.refresh()
  }

  function runVerified(action, confFile, phase) {
    if (!confFile || (action !== "up" && action !== "down")) {
      root.abortAction("vpn.error.action", "The VPN action could not be started.")
      return
    }
    root._nextAction = action
    root._nextConf = confFile
    root._phase = phase
    // status 1 means "no hook directive matched" — the only safe result.
    // A match (0), a missing file, an unreadable file, or a grep error blocks
    // the command. Model.profileScanCommand is the exact command tested by
    // tests/run.js, so the runtime scanner cannot drift from its tests.
    verifyProcess.command = ["bash", "-c", Model.profileScanCommand(Util.shellQuote(confFile))]
    verifyProcess.running = true
  }

  function startElevated() {
    var action = root._nextAction
    var confFile = root._nextConf
    if (!confFile || (action !== "up" && action !== "down")) {
      root.abortAction("vpn.error.action", "The VPN action could not be started.")
      return
    }
    if (root._op === "connect" || root._op === "reconnect") root._desired = 1
    else if (root._op === "disconnect" || root._op === "remove-active") root._desired = 0
    connectProcess.command = root.elevateWgQuick(action, confFile)
    connectProcess.running = true
  }

  function connectTo(target) {
    if (!detected || _working || !target || !target.confFile) return

    if (target.blocked || target.hasHooks) {
      root.setError("vpn.action.blocked", "Blocked: Profile contains executable root hooks (PostUp/PreUp). Remove hooks to connect.")
      root.setAction("vpn.action.blocked")
      return
    }
    // Clicking the profile that is already up is not a request to bring it up
    // twice; wg-quick would fail with "already exists".
    if (target.active || target.key === currentKey) return

    var active = Model.activeWgProfile(profiles)
    if (active && active.confFile === target.confFile) return

    // wg-quick will happily run two tunnels at once, and picking one profile
    // is never a request for both. The controller only enforces this between
    // backends, so the profiles inside this one take each other down: the
    // active tunnel first, then the one that was asked for. Both the teardown
    // and the bring-up are re-verified immediately before they run.
    var handover = active && active.confFile !== target.confFile ? active.confFile : ""
    beginAction("connect", target)
    root.setAction("vpn.action.connecting", target.label)
    if (handover !== "") root.runVerified("down", handover, "down")
    else root.runVerified("up", target.confFile, "up")
  }

  function disconnect() {
    if (!detected || _working) return

    var active = Model.activeWgProfile(profiles)
    if (!active) return

    beginAction("disconnect", null)
    root.setAction("vpn.action.disconnecting")
    root.runVerified("down", active.confFile, "down")
  }

  function reconnect() {
    if (!detected || _working) return
    var active = Model.activeWgProfile(profiles)
    if (!active) return
    beginAction("reconnect", active)
    root.setAction("vpn.action.reconnecting", active.name)
    root.runVerified("down", active.confFile, "down")
  }

  function toggleConnection() {
    if (connected) {
      disconnect()
      return "ok"
    }
    if (profiles.length === 1) {
      var target = targets[0]
      if (!target) return "no profiles"
      if (target.blocked || target.hasHooks) {
        root.setError("vpn.action.blocked", "Blocked: Profile contains executable root hooks (PostUp/PreUp). Remove hooks to connect.")
        root.setAction("vpn.action.blocked")
        return "blocked"
      }
      if (target.active || target.key === currentKey) return "already connected"
      connectTo(target)
      return "ok"
    }
    if (profiles.length === 0) {
      setAction("vpn.action.noProfiles", profilesDir)
      return "no profiles"
    }
    setAction("vpn.action.pickProfile")
    return "pick a profile"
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
    if (_working) {
      setError("vpn.error.busy", "A tunnel action is still running. Try again in a moment.")
      return
    }
    root.clearError()
    root.clearAction()

    // wg-quick down reads the config to undo its routes. Deleting the file
    // first would leave that teardown without the file it needs, so an active
    // profile comes down first and is removed when the command reports back.
    // It goes through the same preflight as disconnect: a profile that now
    // carries hooks is neither torn down nor deleted.
    if (root.activeProfile && target.confFile === root.activeProfile.confFile) {
      beginAction("remove-active", target)
      root._pendingRemoval = target
      root.setAction("vpn.action.disconnecting")
      root.runVerified("down", target.confFile, "down")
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
      var unreadable = typeof item === "object" ? item.unreadable === true : false
      var safe = typeof item === "object" ? item.safe !== false : true
      var name = Model.wgInterfaceFor(confFile)
      if (name === "") continue
      list.push({
        name: name,
        confFile: confFile,
        hasHooks: hasHooks,
        unreadable: unreadable,
        safe: safe && !hasHooks && !unreadable,
        active: root.upInterfaces.indexOf(name) !== -1
      })
    }
    root.profiles = list
    if (_op === "" && _desired !== -1 && (Model.activeWgProfile(list) !== null) === (_desired === 1)) _desired = -1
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
    // Started by the owning controller once the widget knows it is the one
    // instance responsible for polling (see VpnController.owned).
    running: false
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      root._wgPresent = exitCode === 0
      if (!root._wgPresent) root._ready = true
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
      if (root._sudoNoPasswd) sudoWgShowProbe.running = true
    }
  }

  // Handshake timestamps sit behind CAP_NET_ADMIN. Try the passwordless sudo
  // path once when the machine already has NOPASSWD for wg-quick; if that
  // does not cover wg(8), the row simply stays hidden instead of prompting or
  // logging a failed sudo every poll.
  Process {
    id: sudoWgShowProbe
    command: ["sudo", "-n", "wg", "show", "all", "latest-handshakes"]
    running: false
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      root._sudoWgShow = exitCode === 0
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
      "if [[ ! -d \"$dir\" ]]; then mkdir -m 0700 -p -- \"$dir\" 2>/dev/null || true; fi; " +
      "for f in \"$dir\"/*.conf; do " +
      "  [[ -f \"$f\" ]] || continue; " +
      "  if [[ ! -r \"$f\" ]]; then printf '%s\\t%s\\n' \"$f\" unreadable; continue; fi; " +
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
        var listText = String(listStderr.text || "").trim()
        if (listText !== "") root.setRawError(Model.elide(listText, 160))
        else root.setError("vpn.error.list", "Could not list WireGuard profiles.")
        root._listErrorActive = true
        return
      }
      if (root._listErrorActive) root.clearError()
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
      root._ready = true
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
      "declare -A handshakes=(); " +
      "while IFS=$'\\t' read -r h_if h_key h_ts; do " +
      "  [[ \"$h_if\" =~ ^[a-zA-Z0-9_.-]+$ ]] || continue; " +
      "  [[ \"$h_ts\" =~ ^[0-9]+$ ]] || continue; " +
      "  if (( h_ts > ${handshakes[$h_if]:-0} )); then handshakes[$h_if]=$h_ts; fi; " +
      "done < <(" + (root._sudoWgShow ? "sudo -n wg show all latest-handshakes" : "wg show all latest-handshakes") + " 2>/dev/null || true); " +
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
      "      endpoint) ep=\"${ep:+$ep,}$v\" ;; " +
      "      allowedips) allowed=\"${allowed:+$allowed,}$v\" ;; " +
      "    esac; " +
      "  done < \"$conf\"; " +
      "fi; " +
      "printf \"%s\\t%s\\t%s\\t%s\\t%s\\t%s\\n\" \"$iface\" \"$rx\" \"$tx\" \"$ep\" \"$allowed\" \"${handshakes[$iface]:-0}\"; " +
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

      if (root.activeNow && root.networkChecksEnabled && !pingProcess.running) {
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
      if (root.connected && root.networkChecksEnabled) {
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

  // A fresh, unprivileged read of the exact file before every elevated
  // wg-quick command. Exit 0 is the only result that lets the command run.
  Process {
    id: verifyProcess
    running: false
    command: []
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.abortAction(
          "vpn.action.blocked",
          "Blocked: Profile contains executable root hooks (PostUp/PreUp). Remove hooks to connect.",
          "",
          "vpn.action.blocked"
        )
        return
      }
      root.startElevated()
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
      var phase = root._phase
      var op = root._op

      if (phase === "down") {
        // A failed teardown is final. Bringing the new tunnel up anyway would
        // leave both up, fighting over routes and DNS.
        if (exitCode !== 0) {
          if (op === "remove-active" && !root.isAuthCancellation(exitCode)) {
            root.abortAction("vpn.error.removeActive", "The tunnel could not be disconnected, so the profile was left in place.")
          } else {
            var downError = root.errorInfo(output, exitCode)
            root.abortAction(downError.key, downError.fallback, downError.raw)
          }
          return
        }
        root.clearError()
        if (op === "connect" || op === "reconnect") {
          var target = root._pendingTarget
          if (!target || !target.confFile) {
            root.abortAction("vpn.error.action", "The VPN action could not be started.")
            return
          }
          root.setAction(op === "connect" ? "vpn.action.connecting" : "vpn.action.reconnecting",
            op === "connect" ? target.label : target.name)
          // The target may have changed while the old tunnel was going down;
          // it gets its own fresh preflight before wg-quick up.
          root.runVerified("up", target.confFile, "up")
          return
        }
        if (op === "disconnect") {
          root.finishAction()
          return
        }
        if (op === "remove-active") {
          var pending = root._pendingRemoval
          root._op = ""
          root._phase = ""
          root._nextAction = ""
          root._nextConf = ""
          root._pendingTarget = null
          root._pendingRemoval = null
          if (pending) {
            settleTimer.ticks = 0
            settleTimer.restart()
            root.runRemove(pending)
          } else {
            root.finishAction()
          }
          return
        }
        root.finishAction()
        return
      }

      if (phase === "up") {
        if (exitCode !== 0) {
          var upError = root.errorInfo(output, exitCode)
          root.abortAction(upError.key, upError.fallback, upError.raw)
          return
        }
        root.finishAction()
        return
      }

      var fallbackError = root.errorInfo(output, exitCode)
      root.abortAction(fallbackError.key, fallbackError.fallback, fallbackError.raw)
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
