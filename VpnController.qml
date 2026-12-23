import QtQuick
import Quickshell.Io
import "Model.js" as Model

// Owns the WireGuard backend and its public state. One bar exists per monitor,
// so the panel creates one controller per instance; only the instance elected
// by ShellIpc (`owned: true`) polls, pings or looks up the public IP. The
// other instances display the owner's controller through Panel.vpn.
Item {
  id: root
  visible: false

  property var settings: ({})
  property var strings: null
  property bool owned: true

  function tr(key, fallback) {
    if (root.strings && typeof root.strings.t === "function") {
      var value = root.strings.t(key, fallback)
      if (typeof value === "string" && value !== "") return value
    }
    return fallback !== undefined ? fallback : key
  }

  readonly property var backend: wireGuard
  readonly property var active: wireGuard.detected ? wireGuard : null
  readonly property bool anyDetected: wireGuard.detected
  readonly property bool anyConnected: wireGuard.detected && wireGuard.connected
  readonly property bool ready: wireGuard.ready
  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 15, 5, 600)

  // What the bar tooltip and the hero say. Re-evaluates with the language.
  readonly property string barSummary: {
    if (!anyDetected) return root.tr("vpn.summary.noTool", "No VPN tool installed")
    if (!wireGuard.connected) {
      return wireGuard.profiles.length === 0
        ? root.tr("vpn.summary.noProfiles", "No profiles")
        : root.tr("vpn.summary.notConnected", "Not connected")
    }
    return wireGuard.label + " · " + wireGuard.summary
  }

  // IPC output is read by scripts and stays in English, like every other
  // diagnostic in the shell.
  readonly property string statusEnglish: {
    if (!anyDetected) return "No VPN tool installed"
    if (!wireGuard.connected) {
      return wireGuard.profiles.length === 0 ? "No profiles" : "Not connected"
    }
    return wireGuard.label + " · " + wireGuard.englishSummary
  }

  readonly property string setupHint: wireGuard.setupHint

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
  // Incremented whenever a lookup's connection context is abandoned. Each
  // request tags itself at start and a mismatched reply is discarded, so a
  // slow request can never repaint the previous exit IP on a new connection.
  property int _ipGeneration: 0
  property int _ipRequestGeneration: 0

  readonly property bool ipLookupEnabled: setting("lookupPublicIp", true) === true
  readonly property bool notificationsEnabled: setting("notifications", true) === true

  // Identifies the tunnel currently carrying traffic. Any change to it — a
  // connect, a disconnect, a server switch — means the exit address changed,
  // which is the only thing that should cost a network round trip. No polling.
  // The English summary keeps a language switch from looking like a new tunnel.
  readonly property string connectionKey: {
    if (!wireGuard.activeNow) return "direct"
    var sum = String(wireGuard.englishSummary || "").trim()
    if (sum === "" || sum === "Not connected" || sum === "No profiles") {
      var prof = wireGuard.activeProfile
      if (prof && prof.name) sum = prof.name
      else return "direct"
    }
    return wireGuard.backendId + "|" + sum
  }

  // The first settled state after probe + profile refresh is the baseline.
  // A shell restart with a tunnel already up must not announce itself or
  // start a startup-only IP request; only changes after that do.
  property bool _baselineAdopted: false
  property string _previousConnectionKey: ""
  property string _lastNotifiedKey: ""

  Process {
    id: notifyProcess
    running: false
    command: []
  }

  function notify(title, message, glyph, urgency) {
    if (!root.owned || !notificationsEnabled) return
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
      if (!root.owned) return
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

  function cancelIpLookup() {
    _ipGeneration += 1
    _ipPending = false
    ipRetryTimer.stop()
    ipSettle.stop()
    actionIpTimer.stop()
    if (ipProcess.running) ipProcess.running = false
    ipFetching = false
  }

  function adoptBaseline() {
    if (!root.owned || root._baselineAdopted) return
    root._baselineAdopted = true
    root._previousConnectionKey = root.connectionKey
    root._lastNotifiedKey = root.connectionKey
    root.cancelIpLookup()
    root.clearGeo()
    root.ipFetching = false
  }

  onReadyChanged: {
    if (root.ready && !root._baselineAdopted) root.adoptBaseline()
  }

  onOwnedChanged: {
    if (!root.owned) {
      root.cancelIpLookup()
      disconnectNotifyTimer.stop()
      // The next owner will establish its own baseline after a fresh scan;
      // this copy's idle backend must not report its old ready state.
      wireGuard._ready = false
      return
    }
    root._baselineAdopted = false
    // Force a fresh probe/scan for the new ownership before adopting a
    // baseline, so an idle backend's old ready state cannot be reused.
    wireGuard._ready = false
    root.refreshAll(true)
  }

  onConnectionKeyChanged: {
    if (!root.owned || !root._baselineAdopted) return
    var oldKey = _previousConnectionKey
    _previousConnectionKey = connectionKey
    clearGeo()
    cancelIpLookup()
    if (ipLookupEnabled) {
      ipFetching = true
      ipSettle.restart()
    }

    if (oldKey !== "" && oldKey !== undefined) {
      if (connectionKey !== "direct") {
        disconnectNotifyTimer.stop()
        var summary = wireGuard.summary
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
    if (!root.owned) return
    if (ipLookupEnabled) {
      if (publicIp === "" && root._baselineAdopted) ipSettle.restart()
    } else {
      cancelIpLookup()
      clearGeo()
      ipFetching = false
    }
  }

  Component.onCompleted: {
    if (root.owned && root.ready) root.adoptBaseline()
  }

  function refreshPublicIp() {
    if (!root.owned || !ipLookupEnabled) return
    if (ipProcess.running) {
      _ipPending = true
      return
    }
    if (publicIp === "") ipFetching = true
    ipFailed = false
    _ipRequestGeneration = _ipGeneration
    ipProcess.running = true
  }

  // Routes take a moment to settle after the tunnel reports up; asking too
  // early returns the old address.
  Timer {
    id: ipSettle
    interval: 900
    repeat: false
    onTriggered: if (root.owned) root.refreshPublicIp()
  }

  Timer {
    id: ipRetryTimer
    interval: 2000
    repeat: false
    onTriggered: {
      if (root.owned && root.ipLookupEnabled && root.publicIp === "") root.refreshPublicIp()
    }
  }

  // Disconnect/reconnect can leave connectionKey unchanged (a reconnect of
  // the same profile) or change it only after the command finishes. This
  // fallback refresh covers both; a real key change stops it and uses the
  // normal ipSettle path.
  Timer {
    id: actionIpTimer
    interval: 2500
    repeat: false
    onTriggered: if (root.owned && root.ipLookupEnabled) root.refreshPublicIp()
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
      if (root._ipRequestGeneration !== root._ipGeneration) {
        if (root._ipPending && root.owned && root.ipLookupEnabled) {
          root._ipPending = false
          root.refreshPublicIp()
        }
        return
      }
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

  function primeIpAfterAction() {
    cancelIpLookup()
    clearGeo()
    if (ipLookupEnabled) {
      ipFetching = true
      actionIpTimer.restart()
    }
  }

  function connectTo(target) {
    if (!root.owned || !target || wireGuard.busy) return
    if (!target.active && target.key !== wireGuard.currentKey && !target.blocked) primeIpAfterAction()
    wireGuard.connectTo(target)
  }

  function toggleActive() {
    if (!wireGuard.detected) return "no backend"
    if (wireGuard.busy) return "busy"
    if (wireGuard.connected) {
      disconnectActive()
      return "ok"
    }
    return wireGuard.toggleConnection()
  }

  function disconnectActive() {
    if (!wireGuard.detected) return
    clearNotice()
    primeIpAfterAction()
    wireGuard.disconnect()
  }

  function reconnectActive() {
    if (!wireGuard.detected || !wireGuard.connected || wireGuard.busy) return
    clearNotice()
    primeIpAfterAction()
    wireGuard.reconnect()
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

  // Binaries do not come and go while the shell runs, so a tool that answered
  // "not installed" is asked once and then left alone; the poll would otherwise
  // spawn a probe per missing tool every interval, forever, to re-answer a
  // question whose answer never changed. `force` is the user asking — opening
  // the panel, pressing r, middle-clicking the icon — which is exactly when
  // something might have been installed since.
  function refreshAll(force) {
    if (!root.owned) return
    wireGuard.detect(force === true)
    wireGuard.refresh()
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
    running: root.owned
    triggeredOnStart: true
    onTriggered: root.refreshAll()
  }
}
