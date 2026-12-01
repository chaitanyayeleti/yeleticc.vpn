import QtQuick
import Quickshell.Io
import "Model.js" as Model

// Owns every VPN backend, decides which one the panel is looking at, and polls
// the detected ones. The panel talks to `active` and never to a specific tool.
//
// Backend contract (duck-typed — a backend is any Item exposing these):
//
//   backendId, label, glyph            identity for the switcher chips
//   detected                           tool is installed and has something to offer
//   setupHint                          what to do about being undetected
//   connected, summary                 headline state
//   englishSummary                     the same for the CLI, never translated
//   details                            [{ label, value }] shown while connected
//   targets                            [{ key, label, detail, glyph, args }]
//   emptyText                          shown when targets is empty
//   busy, actionStatus, lastError      transient feedback
//   detect(force)                      is the tool here? probing only
//   refresh()                          ask the tool where it stands
//   connectTo(target), disconnect(), reconnect(), toggleConnection()
Item {
  id: root
  visible: false

  property var settings: ({})
  property var strings: null

  // Set when the user picks a chip; "" follows the connected backend or the
  // first available one.
  property string selectedId: ""

  function tr(key, fallback) {
    if (root.strings && typeof root.strings.t === "function") {
      var value = root.strings.t(key, fallback)
      if (typeof value === "string" && value !== "") return value
    }
    return fallback !== undefined ? fallback : key
  }

  readonly property var backends: [wireGuard]
  readonly property var detectedBackends: backends.filter(function(backend) { return backend.detected })
  readonly property var availableBackends: detectedBackends
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 15, 5, 600)

  readonly property var active: {
    var available = availableBackends
    if (available.length === 0) return null

    for (var i = 0; i < available.length; i++) {
      if (available[i].backendId === selectedId) return available[i]
    }

    // Auto: whichever tool is actually carrying traffic wins, so the panel
    // opens on the connection you are using rather than on a list order.
    for (var k = 0; k < available.length; k++) {
      if (available[k].connected) return available[k]
    }
    return available[0]
  }

  readonly property bool anyConnected: availableBackends.some(function(backend) { return backend.connected })
  readonly property bool anyDetected: availableBackends.length > 0

  readonly property var connectedBackend: {
    var available = availableBackends
    for (var i = 0; i < available.length; i++) {
      if (available[i].connected) return available[i]
    }
    return null
  }

  // What the bar tooltip and the hero say. Re-evaluates with the language.
  readonly property string barSummary: {
    if (!anyDetected) return root.tr("vpn.summary.noTool", "No VPN tool installed")
    var backend = connectedBackend
    if (!backend) {
      if (active && active.profiles && active.profiles.length === 0) return root.tr("vpn.summary.noProfiles", "No profiles")
      return root.tr("vpn.summary.notConnected", "Not connected")
    }
    return backend.label + " · " + backend.summary
  }

  // IPC output is read by scripts and stays in English, like every other
  // diagnostic in the shell.
  readonly property string statusEnglish: {
    if (!anyDetected) return "No VPN tool installed"
    var backend = connectedBackend
    if (!backend) {
      if (active && active.profiles && active.profiles.length === 0) return "No profiles"
      return "Not connected"
    }
    return backend.label + " · " + backend.englishSummary
  }

  // An installed tool with nothing to show explains itself, so the panel does
  // not tell you to install what you already have.
  readonly property string setupHint: backends.length > 0 ? backends[0].setupHint : ""

  // ------------------------------------------------------------- public IP & Geo

  property string publicIp: ""
  property string geoCity: ""
  property string geoRegion: ""
  property string geoCountry: ""
  property string geoFlag: ""
  property string geoOrg: ""
  property string locationText: ""
  readonly property var geoInfo: ({
    ip: publicIp,
    city: geoCity,
    region: geoRegion,
    country: geoCountry,
    flag: geoFlag,
    org: geoOrg,
    locationText: locationText
  })

  property bool ipFetching: false
  property bool ipFailed: false
  property bool _ipPending: false
  property int _ipRetryCount: 0

  readonly property bool ipLookupEnabled: setting("lookupPublicIp", true) === true
  readonly property bool notificationsEnabled: setting("notifications", true) === true

  // Identifies the tunnel currently carrying traffic. Any change to it — a
  // connect, a disconnect, a server switch — means the exit address changed,
  // which is the only thing that should cost a network round trip. No polling.
  // The English summary keeps a language switch from looking like a new tunnel.
  readonly property string connectionKey: {
    var activeBackend = null
    for (var i = 0; i < availableBackends.length; i++) {
      if (availableBackends[i]._activeNow) {
        activeBackend = availableBackends[i]
        break
      }
    }
    if (!activeBackend) return "direct"
    var sum = String(activeBackend.englishSummary || "").trim()
    if (sum === "" || sum === "Not connected" || sum === "No profiles") {
      var prof = activeBackend.activeProfile
      if (prof && prof.name) sum = prof.name
      else return "direct"
    }
    return activeBackend.backendId + "|" + sum
  }

  property string _previousConnectionKey: ""
  property string _lastNotifiedKey: ""

  Process {
    id: notifyProcess
    running: false
    command: []
  }

  function notify(title, message, glyph, urgency) {
    if (!notificationsEnabled) return
    var u = urgency || "normal"
    var g = glyph || Model.GLYPH_SHIELD
    // --exec takes the click command as separate argv words; passing one
    // quoted sentence would look for a program with spaces in its name.
    notifyProcess.command = [
      "omarchy-notification-send",
      "--app-name", "VPN",
      "-g", g,
      "-u", u,
      // One stable id: a bar exists per monitor, so two instances can report
      // the same change. Replacing keeps that to one visible card.
      "-r", "7311",
      title,
      Model.elide(message || "", 120),
      "--exec", "omarchy-shell", "yeleticc.vpn", "open"
    ]
    notifyProcess.running = true
  }

  Timer {
    id: disconnectNotifyTimer
    interval: 800
    repeat: false
    onTriggered: {
      if (connectionKey === "direct" && _lastNotifiedKey !== "direct" && _lastNotifiedKey !== "") {
        _lastNotifiedKey = "direct"
        notify(root.tr("vpn.notify.disconnected", "VPN Disconnected"),
          root.tr("vpn.notify.direct", "Reverted to direct network"),
          Model.GLYPH_SHIELD_OFF, "normal")
      }
    }
  }

  function clearGeo() {
    publicIp = ""
    geoCity = ""
    geoRegion = ""
    geoCountry = ""
    geoFlag = ""
    geoOrg = ""
    locationText = ""
    ipFailed = false
    _ipRetryCount = 0
  }

  onConnectionKeyChanged: {
    var oldKey = _previousConnectionKey
    _previousConnectionKey = connectionKey
    clearGeo()
    if (ipLookupEnabled) {
      ipFetching = true
      ipSettle.restart()
    } else {
      ipFetching = false
    }

    if (oldKey !== "" && oldKey !== undefined) {
      if (connectionKey !== "direct") {
        disconnectNotifyTimer.stop()
        var backend = connectedBackend
        var summary = backend ? backend.summary : ""
        if (summary !== "" && _lastNotifiedKey !== connectionKey) {
          _lastNotifiedKey = connectionKey
          notify(root.tr("vpn.notify.connected", "VPN Connected"), summary, Model.GLYPH_SHIELD, "normal")
        }
      } else if (oldKey !== "direct") {
        disconnectNotifyTimer.restart()
      }
    }
  }

  onIpLookupEnabledChanged: {
    if (ipLookupEnabled) {
      if (publicIp === "") ipSettle.restart()
    } else {
      ipSettle.stop()
      ipRetryTimer.stop()
      clearGeo()
      ipFetching = false
    }
  }

  // A shell restart inherits whatever tunnel was already up, so no change ever
  // fires. Adopt the current key without inventing a notification; the first
  // real change after that is what gets announced.
  Component.onCompleted: {
    _previousConnectionKey = connectionKey
    _lastNotifiedKey = connectionKey
  }

  function refreshPublicIp() {
    if (!ipLookupEnabled) return
    if (ipProcess.running) {
      _ipPending = true
      return
    }
    if (publicIp === "") ipFetching = true
    ipFailed = false
    ipProcess.running = true
  }

  // Routes take a moment to settle after the tunnel reports up; asking too
  // early returns the old address.
  Timer {
    id: ipSettle
    interval: 900
    repeat: false
    onTriggered: root.refreshPublicIp()
  }

  Timer {
    id: ipRetryTimer
    interval: 2000
    repeat: false
    onTriggered: {
      if (root.publicIp === "") {
        root.refreshPublicIp()
      }
    }
  }

  // A reconnect turns the same tunnel back on, so connectionKey does not
  // change and the normal on-change lookup never fires. Give wg-quick time to
  // finish before asking what the exit address is now.
  Timer {
    id: reconnectIpTimer
    interval: 2500
    repeat: false
    onTriggered: if (root.ipLookupEnabled) root.refreshPublicIp()
  }

  // Over HTTPS, and not by accident: a bare hostname would leave curl on plain
  // HTTP, where anyone between this machine and the exit — the very party a
  // VPN is run against — could hand back any address they liked and have the
  // panel present it as proof the tunnel works. --fail keeps an error body out
  // of the answer, --max-filesize bounds it, and the parser rejects anything
  // that is not an address.
  Process {
    id: ipProcess
    running: false
    command: [
      "curl", "--silent", "--fail", "--location",
      "--max-time", "6", "--max-filesize", "65536",
      "--proto", "=https", "--proto-redir", "=https",
      "https://ipinfo.io/json"
    ]
    stdout: StdioCollector { id: ipStdout; waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      root.ipFetching = false
      var raw = String(ipStdout.text || "")
      var geo = Model.parseGeoIp(raw)
      if (exitCode === 0 && geo.ip !== "") {
        root.publicIp = geo.ip
        root.geoCity = geo.city
        root.geoRegion = geo.region
        root.geoCountry = geo.country
        root.geoFlag = geo.flag
        root.geoOrg = geo.org
        root.locationText = geo.locationText
        root.ipFailed = false
        root._ipRetryCount = 0
      } else {
        root.ipFailed = true
        if (root._ipRetryCount < 3) {
          root._ipRetryCount += 1
          root.ipFetching = true
          ipRetryTimer.restart()
        }
      }

      if (root._ipPending) {
        root._ipPending = false
        ipSettle.restart()
      }
    }
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    if (n < min) n = min
    if (n > max) n = max
    return n
  }

  function selectBackend(backendId) {
    root.selectedId = String(backendId || "")
    var backend = root.active
    if (backend) backend.refresh()
  }

  // Two tunnels up at once is never what anyone means by "connect". Bringing
  // one up therefore takes every other backend down first, and the new
  // connection waits for them so the tools do not fight over the routes.
  function connectVia(backend, target) {
    runExclusive(backend, function() { backend.connectTo(target) })
  }

  function toggleActive() {
    var backend = root.active
    if (!backend) return
    if (backend.connected) {
      disconnectActive()
      return
    }
    runExclusive(backend, function() { backend.toggleConnection() })
  }

  // Every disconnect goes through here rather than straight to the backend,
  // because a connect still queued behind somebody else's teardown is part of
  // the request being withdrawn. Left in place it lands seconds later and
  // reconnects the tunnel the user just asked to bring down.
  function disconnectActive() {
    var backend = root.active
    if (!backend) return
    cancelPending()
    clearNotice()
    backend.disconnect()
  }

  function reconnectActive() {
    var backend = root.active
    if (!backend || !backend.connected || backend.busy) return
    cancelPending()
    clearNotice()
    backend.reconnect()
    reconnectIpTimer.restart()
  }

  // A warning about the connect that is about to run, kept here rather than on
  // the backend's lastError — connectTo() clears that as its first act, so the
  // action being warned about would wipe the warning on its way out. Expires on
  // its own, since it describes one attempt and not a standing condition.
  property string notice: ""

  Timer {
    id: noticeTimer
    interval: 12000
    repeat: false
    onTriggered: root.notice = ""
  }

  function setNotice(text) {
    root.notice = text
    noticeTimer.restart()
  }

  function clearNotice() {
    root.notice = ""
    noticeTimer.stop()
  }

  function cancelPending() {
    exclusiveWait.running = false
    exclusiveWait.ticks = 0
    root._pendingAction = null
    root._pendingBackend = null
  }

  function runExclusive(backend, action) {
    clearNotice()

    var others = otherConnected(backend)
    if (others.length === 0) {
      // Nothing to wait for — but something queued behind an earlier teardown
      // may still be waiting, and it is the request this one replaces. Running
      // both lands on the first target after the second one was asked for.
      cancelPending()
      action()
      return
    }

    for (var i = 0; i < others.length; i++) {
      others[i].disconnect()
    }
    // Picking a second target while the first is still waiting means the second
    // one: nobody clicks two countries wanting both. The deadline stays where
    // the first click put it, though — resetting it on every click would let an
    // impatient user push the bail-out back indefinitely and leave the panel
    // waiting on a teardown that is never going to land.
    if (!exclusiveWait.running) exclusiveWait.ticks = 0
    root._pendingAction = action
    root._pendingBackend = backend
    exclusiveWait.restart()
  }

  function otherConnected(backend) {
    return availableBackends.filter(function(candidate) {
      return candidate !== backend && candidate.connected
    })
  }

  property var _pendingAction: null
  property var _pendingBackend: null

  // The backends report their new state through their own polling, so wait for
  // them to actually report down rather than assuming the disconnect landed.
  // Giving up after ~10s still runs the action: a stuck teardown should not
  // silently swallow the connect the user asked for.
  Timer {
    id: exclusiveWait
    property int ticks: 0
    interval: 700
    repeat: true
    running: false
    onTriggered: {
      ticks += 1
      var action = root._pendingAction
      if (!action) { exclusiveWait.running = false; return }

      if (root.otherConnected(root._pendingBackend).length === 0 || ticks >= 15) {
        exclusiveWait.running = false
        root._pendingAction = null
        root._pendingBackend = null
        action()
      }
    }
  }

  // Binaries do not come and go while the shell runs, so a tool that answered
  // "not installed" is asked once and then left alone; the poll would otherwise
  // spawn a probe per missing tool every interval, forever, to re-answer a
  // question whose answer never changed. `force` is the user asking — opening
  // the panel, pressing r, middle-clicking the icon — which is exactly when
  // something might have been installed since.
  function refreshAll(force) {
    var recheck = force === true
    for (var i = 0; i < backends.length; i++) {
      backends[i].detect(recheck)
      backends[i].refresh()
    }
  }

  WireGuardBackend {
    id: wireGuard
    settings: root.settings
    strings: root.strings
    geoInfo: root.geoInfo
  }

  Timer {
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refreshAll()
  }
}
