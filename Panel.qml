import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// One bar widget: the shield, its popup, and the WireGuard backend's public
// status. The popup's content is built on first open, as every current
// Omarchy panel does, so a closed widget costs a bar slot and a poll, not an
// entire panel tree per monitor.
Panel {
  id: root
  moduleName: "yeleticc.vpn"
  ipcTarget: "yeleticc.vpn"
  manageIpc: false

  // The bar covers either a horizontal or a vertical edge. BarIconButton
  // follows that itself; this is also exposed so the widget satisfies and
  // documents the vertical-bar contract. The popup is a column either way.
  readonly property bool vertical: bar ? bar.vertical === true : false

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color warning: Commons.Color.warning
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // There is one bar copy per monitor. The first live copy in the bar's
  // widget list owns the only VpnController allowed to poll, ping or query
  // the public IP; every other copy displays that controller. IpcRegistry
  // revision changes whenever a copy's ShellIpc registers or disappears, so
  // the owner is reselected when monitors or widgets come and go.
  readonly property int ipcRevision: Commons.IpcRegistry.revision
  readonly property var peers: {
    if (root.ipcRevision < 0) return []
    return bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(root.moduleName) : []
  }
  readonly property var leaderPanel: root.ipcRevision >= 0 && root.peers.length > 0 ? root.peers[0] : null
  readonly property bool isDataOwner: !root.leaderPanel || root.leaderPanel === root
  readonly property var ownController: ownVpn
  readonly property var vpn: root.isDataOwner ? ownVpn : root.leaderPanel.ownController

  readonly property var backend: vpn.active
  readonly property bool reconnectVisible: backend !== null && backend.connected
  readonly property bool masterVisible: backend !== null
  // Header cursor targets: 0 is Reconnect when it is on screen, then the
  // master switch. Without a backend the switch is gone and so is the header.
  readonly property int masterIndex: reconnectVisible ? 1 : 0
  readonly property int headerSize: reconnectVisible ? 2 : (masterVisible ? 1 : 0)
  readonly property bool headerHasCursor: cursorActive && focusSection === "header"

  onHeaderSizeChanged: if (headerIndex >= headerSize) headerIndex = Math.max(0, headerSize - 1)

  property string focusSection: "rows"   // "header" | "rows"
  property int headerIndex: 0
  property int rowIndex: 0
  property bool cursorActive: false
  property bool ipCopied: false
  // The row whose Remove button is asking for confirmation, or null.
  property var deleteTarget: null

  // Profiles first, then the two actions that add or open them. Keeping them
  // in one list gives the keyboard and the pointer the same set of targets
  // and lets the cursor land on Import as naturally as on a profile.
  readonly property var rowItems: {
    var items = []
    var candidates = backend !== null ? backend.targets : []
    for (var i = 0; i < candidates.length; i++) {
      items.push({ kind: "target", target: candidates[i] })
    }
    if (backend !== null) {
      items.push({ kind: "import" })
      items.push({ kind: "folder" })
    }
    return items
  }

  readonly property string statusLine: {
    if (vpn.notice !== "") return vpn.notice
    if (backend === null) {
      return vpn.setupHint !== "" ? vpn.setupHint : strings.t("vpn.setup.noTools")
    }
    if (backend.actionStatus !== "") return backend.actionStatus
    if (backend.lastError !== "") return backend.lastError
    return backend.healthWarning
  }
  readonly property bool statusIsError: vpn.notice !== ""
    || (backend !== null && backend.actionKey === "vpn.action.blocked")
    || (backend !== null && backend.lastError !== "" && backend.actionStatus === "")
    || (backend !== null && backend.healthWarning !== "")

  readonly property string heroTitle: {
    if (backend !== null && backend.activeProfile) return Model.elide(backend.activeProfile.name, 120)
    return strings.t("vpn.title")
  }
  readonly property string heroMeta: {
    if (backend === null) return strings.t("vpn.meta.noTool")
    if (backend.busy) return strings.t("vpn.meta.working")
    if (backend.connected) {
      if (vpn.locationText !== "") return Model.format(strings.t("vpn.meta.connectedTo"), vpn.locationText)
      return strings.t("vpn.meta.connected")
    }
    if (backend.profiles.length === 0) return strings.t("vpn.meta.noProfiles")
    return strings.t("vpn.meta.disconnected")
  }
  readonly property bool heroConnected: backend !== null && backend.connected

  function formatNumber(value, decimals) {
    return Commons.I18n.formatNumber(value, decimals)
  }

  function ensureCursor() {
    if (headerSize === 0 && focusSection === "header") focusSection = "rows"
    if (rowItems.length === 0 && focusSection === "rows") focusSection = "header"
    if (headerSize === 0 && rowItems.length === 0) return
    if (headerIndex < 0) headerIndex = 0
    if (headerIndex >= headerSize) headerIndex = Math.max(0, headerSize - 1)
    if (rowIndex < 0) rowIndex = 0
    if (rowIndex >= rowItems.length) rowIndex = Math.max(0, rowItems.length - 1)
  }

  function setHeaderCursor(index) {
    if (headerSize === 0) return
    cursorActive = true
    focusSection = "header"
    headerIndex = index === undefined ? masterIndex : Math.max(0, Math.min(headerSize - 1, index))
    if (panel.loadedContent && panel.loadedContent.panelFlick)
      panel.loadedContent.panelFlick.contentY = 0
  }

  function stepHeader(direction) {
    if (headerSize < 2) return
    headerIndex = Math.max(0, Math.min(headerSize - 1, headerIndex + direction))
  }

  function setRowCursor(index) {
    if (rowItems.length === 0) return
    cursorActive = true
    focusSection = "rows"
    rowIndex = Math.max(0, Math.min(rowItems.length - 1, index))
    scrollCursorIntoView()
  }

  function moveCursor(dx, dy) {
    cursorActive = true
    ensureCursor()

    if (dx !== 0) {
      if (focusSection === "header") stepHeader(dx)
      else if (headerSize > 0) setHeaderCursor(masterIndex)
      return
    }
    if (dy === 0) return

    if (focusSection === "header") {
      if (dy > 0 && rowItems.length > 0) setRowCursor(0)
      return
    }
    if (dy < 0 && rowIndex === 0) {
      if (headerSize > 0) setHeaderCursor(masterIndex)
      return
    }
    if (rowIndex < rowItems.length) setRowCursor(rowIndex + dy)
  }

  function activateCursor() {
    ensureCursor()
    if (focusSection === "header") {
      if (reconnectVisible && headerIndex === 0) vpn.reconnectActive()
      else vpn.toggleActive()
      return
    }
    var item = rowItems[rowIndex]
    if (item) activateRow(item)
  }

  function activateRow(item) {
    if (!item) return
    if (item.kind === "import") {
      if (backend !== null) backend.pickAndImport()
      return
    }
    if (item.kind === "folder") {
      if (backend !== null) backend.openProfilesFolder()
      return
    }
    if (!item.target || backend === null) return
    if (item.target.blocked) {
      vpn.setNotice(strings.t("vpn.action.blocked"))
      return
    }
    // The current row already carries traffic; connecting it again would only
    // make wg-quick complain that the interface exists.
    if (item.target.active || item.target.key === backend.currentKey) return
    vpn.connectTo(item.target)
  }

  function requestRemove(target) {
    if (!target || backend === null || backend.busy) return
    deleteTarget = target
  }

  function confirmDelete() {
    var target = deleteTarget
    deleteTarget = null
    if (target !== null && backend !== null) backend.removeProfile(target)
    focusKeys()
  }

  function closeDelete() {
    deleteTarget = null
    focusKeys()
  }

  function focusKeys() {
    var content = panel.loadedContent
    if (content) content.forceActiveFocus()
  }

  function rowItemAt(index) {
    var content = panel.loadedContent
    if (!content || !content.rowColumn) return null
    var children = content.rowColumn.children
    for (var i = 0; i < children.length; i++) {
      var child = children[i]
      if (child && child.itemIndex === index) return child
    }
    return null
  }

  function scrollCursorIntoView() {
    if (focusSection !== "rows") return
    var item = rowItemAt(rowIndex)
    if (item) scrollIntoView(item)
  }

  function scrollIntoView(item) {
    var content = panel.loadedContent
    if (!content || !content.panelFlick || !item) return
    var flick = content.panelFlick
    Qt.callLater(function() {
      if (!item || !flick) return
      var margin = Style.space(6)
      var point = item.mapToItem(flick.contentItem, 0, 0)
      var top = point.y
      var bottom = top + item.height
      var viewTop = flick.contentY
      var viewBottom = viewTop + flick.height
      var maxY = Math.max(0, flick.contentHeight - flick.height)
      if (top < viewTop + margin) flick.contentY = Math.max(0, top - margin)
      else if (bottom > viewBottom - margin) flick.contentY = Math.min(maxY, bottom + margin - flick.height)
    })
  }

  function copyPublicIp() {
    if (vpn.publicIp === "" || vpn.ipFetching) return
    Quickshell.execDetached(["wl-copy", vpn.publicIp])
    ipCopied = true
    ipCopiedTimer.restart()
  }

  function ipTooltip() {
    if (ipCopied) return strings.t("vpn.ip.copied")
    var lines = []
    var exitKey = vpn.anyConnected ? "vpn.ip.exit" : "vpn.ip.direct"
    lines.push(Model.format(strings.t(exitKey), vpn.publicIp !== "" ? vpn.publicIp : "—"))
    if (vpn.locationText !== "") {
      var location = (vpn.geoFlag !== "" ? vpn.geoFlag + " " : "") + vpn.locationText
      lines.push(Model.format(strings.t("vpn.ip.location"), location))
    }
    if (vpn.geoOrg !== "") lines.push(Model.format(strings.t("vpn.ip.network"), vpn.geoOrg))
    if (vpn.publicIp !== "" && !vpn.ipFetching) lines.push(strings.t("vpn.ip.clickToCopy"))
    return lines.join("\n")
  }

  onOpenedChanged: {
    if (opened) {
      cursorActive = false
      rowIndex = 0
      headerIndex = masterIndex
      deleteTarget = null
      focusSection = rowItems.length > 0 ? "rows" : "header"
      vpn.refreshAll(true)
      if (vpn.publicIp === "" && vpn.ipLookupEnabled) vpn.refreshPublicIp()
      Qt.callLater(function() {
        root.focusKeys()
        if (panel.loadedContent && panel.loadedContent.panelFlick)
          panel.loadedContent.panelFlick.contentY = 0
      })
    } else {
      deleteTarget = null
    }
  }

  VpnController {
    id: ownVpn
    settings: root.settings
    strings: strings
    owned: root.isDataOwner
  }

  Timer {
    id: ipCopiedTimer
    interval: 1600
    repeat: false
    onTriggered: root.ipCopied = false
  }

  ShellIpc {
    id: ipc
    target: root.ipcTarget

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): string {
      return vpn.toggleActive()
    }
    function refresh(): string {
      vpn.refreshAll(true)
      vpn.refreshPublicIp()
      return "ok"
    }
    function status(): string { return vpn.statusEnglish }
    function ip(): string { return vpn.publicIp !== "" ? vpn.publicIp : "unknown" }
    function connect(target: string): string {
      if (!vpn.active) return "no backend"
      var wanted = String(target || "").trim()
      if (wanted === "") return vpn.toggleActive()
      // A bare profile name and its .conf spelling both address the same
      // row. Display-only text such as "WireGuard profile" never matches.
      var candidate = Model.profileForTarget(vpn.active.targets, wanted)
      if (!candidate) return "unknown target"
      if (candidate.blocked) return "blocked: profile contains root hooks (PostUp/PreUp)"
      if (candidate.active || candidate.key === vpn.active.currentKey) return "already connected"
      vpn.connectTo(candidate)
      return "ok"
    }
    function disconnect(): string {
      if (!vpn.active) return "no backend"
      if (!vpn.active.connected) return "not connected"
      if (vpn.active.busy) return "busy"
      vpn.disconnectActive()
      return "ok"
    }
    // A declared IPC argument is mandatory, so "connect, no target in mind"
    // needs a method of its own rather than an empty string.
    function quickconnect(): string {
      if (!vpn.active) return "no backend"
      if (vpn.active.connected) return "already connected"
      return vpn.toggleActive()
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: Model.GLYPH_VPN
    active: vpn.anyConnected
    activeColor: root.accent
    dimmed: !vpn.anyConnected
    tooltipText: Model.format(strings.t("vpn.tooltip"), vpn.barSummary)
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) {
        // A right-click can only toggle directly when there is one answer.
        // With several profiles (or none) open the panel on the action
        // status so the click is never silent.
        var result = vpn.toggleActive()
        if (result !== "ok" && result !== "busy") root.open()
      } else if (buttonCode === Qt.MiddleButton) {
        vpn.refreshAll(true)
        vpn.refreshPublicIp()
      } else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(560))

    content: PanelKeyCatcher {
      id: keyCatcher
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      blocked: root.deleteTarget !== null
      property alias panelFlick: panelFlick
      property alias rowColumn: rowColumn

      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: {
        if (!root.cursorActive || root.focusSection !== "rows") return
        var item = root.rowItems[root.rowIndex]
        if (item && item.kind === "target")
          root.requestRemove(item.target)
      }
      onTextKey: function(t) {
        if (root.deleteTarget !== null) return
        if (t === "d" || t === "D") vpn.disconnectActive()
        else if (t === "r" || t === "R") {
          vpn.refreshAll(true)
          vpn.refreshPublicIp()
        } else if (t === "i" || t === "I") {
          if (root.backend !== null) root.backend.pickAndImport()
        } else if (t === "o" || t === "O") {
          if (root.backend !== null) root.backend.openProfilesFolder()
        }
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          // Hero: the profile that carries traffic, its location, and the two
          // header controls. Status only — the switch owns the toggling.
          PanelHero {
            id: hero
            width: parent.width
            title: root.heroTitle
            meta: root.heroMeta
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: root.heroConnected ? 1.0 : 0.5
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.backend ? root.backend.glyph : Model.GLYPH_VPN
                color: root.heroConnected ? root.accent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(10)

                PanelActionButton {
                  id: reconnectButton
                  visible: root.reconnectVisible
                  enabled: root.backend !== null && !root.backend.busy
                  iconText: Model.GLYPH_REFRESH
                  tooltipText: strings.t("vpn.action.reconnect")
                  hasCursor: root.headerHasCursor && root.headerIndex === 0
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onHovered: function(on) { if (on) root.setHeaderCursor(0) }
                  onClicked: vpn.reconnectActive()
                }

                ToggleSwitch {
                  id: masterSwitch
                  visible: root.masterVisible
                  checked: root.backend ? root.backend.connected : false
                  busy: root.backend ? root.backend.busy : false
                  hasCursor: root.headerHasCursor && root.headerIndex === root.masterIndex
                  foreground: root.foreground
                  onHovered: function(on) {
                    if (on) root.setHeaderCursor(root.masterIndex)
                  }
                  onToggled: vpn.toggleActive()

                  PanelToolTip {
                    visible: masterSwitch.containsMouse
                    text: masterSwitch.checked
                      ? strings.t("vpn.action.disconnect")
                      : strings.t("vpn.action.connect")
                    fontFamily: root.fontFamily
                  }
                }
              }
            }
          }

          // The exit address is the number a VPN user actually checks, so it
          // sits above the fold and copies in one click.
          BorderSurface {
            id: ipBadge
            visible: vpn.ipLookupEnabled
            width: parent.width
            implicitHeight: ipRow.implicitHeight + Style.space(16)
            radius: Style.cornerRadius
            color: vpn.anyConnected
              ? (ipMouse.containsMouse ? Util.alpha(root.accent, 0.16) : Util.alpha(root.accent, 0.08))
              : (ipMouse.containsMouse ? Util.alpha(root.foreground, 0.10) : Util.alpha(root.foreground, 0.05))
            borderSpec: Border.flat(
              vpn.anyConnected ? Util.alpha(root.accent, 0.34) : Util.alpha(root.foreground, 0.18),
              Style.normalBorderWidth
            )

            readonly property bool copyable: vpn.publicIp !== "" && !vpn.ipFetching

            RowLayout {
              id: ipRow
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(12)
              anchors.rightMargin: Style.space(12)
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                text: vpn.geoFlag !== "" ? vpn.geoFlag : Model.GLYPH_GLOBE
                color: vpn.anyConnected ? root.accent : root.dim
                font.family: root.fontFamily
                font.pixelSize: vpn.geoFlag !== "" ? Style.space(13) : Style.font.bodySmall
                Layout.alignment: Qt.AlignVCenter
              }

              Text {
                textFormat: Text.PlainText
                text: (vpn.ipFetching && vpn.publicIp === "")
                  ? strings.t("vpn.ip.checking")
                  : (vpn.publicIp !== "" ? vpn.publicIp : (vpn.ipFailed ? strings.t("vpn.ip.unavailable") : "—"))
                color: vpn.anyConnected ? root.accent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.weight: Font.DemiBold
                elide: Text.ElideRight
                Layout.alignment: Qt.AlignVCenter
              }

              Text {
                textFormat: Text.PlainText
                visible: vpn.locationText !== ""
                Layout.fillWidth: true
                text: vpn.locationText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
                Layout.alignment: Qt.AlignVCenter
              }

              Text {
                textFormat: Text.PlainText
                visible: ipBadge.copyable
                text: root.ipCopied ? Model.GLYPH_CHECK : Model.GLYPH_COPY
                color: root.ipCopied ? root.accent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.icon
                Layout.alignment: Qt.AlignVCenter
              }
            }

            MouseArea {
              id: ipMouse
              anchors.fill: parent
              hoverEnabled: true
              enabled: ipBadge.copyable
              cursorShape: Qt.PointingHandCursor
              onClicked: root.copyPublicIp()
            }

            PanelToolTip {
              visible: ipMouse.containsMouse
              text: root.ipTooltip()
              fontFamily: root.fontFamily
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: root.statusLine !== ""
            width: parent.width
            text: root.statusLine
            color: root.statusIsError ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          PanelSeparator {
            visible: root.backend !== null
            foreground: root.foreground
          }

          Column {
            visible: root.backend !== null
            width: parent.width
            spacing: Style.space(10)

            PanelSectionHeader {
              text: strings.t("vpn.section.profiles")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Text {
              textFormat: Text.PlainText
              visible: root.backend !== null && root.backend.targets.length === 0
              width: parent.width
              text: root.backend ? root.backend.emptyText : ""
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
            }

            Column {
              id: rowColumn
              width: parent.width
              spacing: Style.space(6)

              Repeater {
                model: root.rowItems
                RowItem {
                  required property var modelData
                  required property int index
                  width: rowColumn.width
                  item: modelData
                  itemIndex: index
                }
              }
            }
          }
          PanelSeparator {
            visible: root.heroConnected
            foreground: root.foreground
          }

          Column {
            visible: root.heroConnected
            width: parent.width
            spacing: Style.space(10)

            PanelSectionHeader {
              text: strings.t("vpn.section.metrics")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Grid {
              id: statsGrid
              width: parent.width
              columns: 2
              spacing: Style.space(8)

              readonly property real cellWidth: (width - spacing) / 2

              StatCard {
                width: statsGrid.cellWidth
                iconText: Model.GLYPH_DOWNLOAD
                accentColor: root.accent
                title: strings.t("vpn.metric.receiving")
                value: Model.formatRate(root.backend ? root.backend.rxRate : 0, root.formatNumber)
                subtext: "↓ " + Model.formatBytes(root.backend ? root.backend.rxBytes : 0, root.formatNumber)
                fontFamily: root.fontFamily
              }

              StatCard {
                width: statsGrid.cellWidth
                iconText: Model.GLYPH_UPLOAD
                accentColor: root.accent
                title: strings.t("vpn.metric.sending")
                value: Model.formatRate(root.backend ? root.backend.txRate : 0, root.formatNumber)
                subtext: "↑ " + Model.formatBytes(root.backend ? root.backend.txBytes : 0, root.formatNumber)
                fontFamily: root.fontFamily
              }

              StatCard {
                width: statsGrid.cellWidth
                iconText: Model.GLYPH_SPEED
                accentColor: (root.backend && root.backend.pingInfo && root.backend.pingInfo.packetLoss >= 100)
                  ? root.urgent
                  : ((root.backend && root.backend.pingInfo && root.backend.pingInfo.packetLoss > 0)
                    ? root.warning : root.accent)
                title: strings.t("vpn.metric.latency")
                value: Model.formatLatency(root.backend ? root.backend.pingInfo : null)
                subtext: Model.format(strings.t("vpn.metric.loss"),
                  Model.formatPacketLoss(root.backend ? root.backend.pingInfo : null))
                fontFamily: root.fontFamily
              }

              StatCard {
                width: statsGrid.cellWidth
                iconText: Model.GLYPH_LOCK
                accentColor: root.accent
                title: strings.t("vpn.metric.tunnel")
                value: (root.backend && root.backend.activeHealth)
                  ? (root.backend.activeHealth.defaultRoute
                    ? strings.t("vpn.metric.fullRoute")
                    : strings.t("vpn.metric.splitRoute"))
                  : "—"
                subtext: vpn.locationText !== ""
                  ? ((vpn.geoFlag !== "" ? vpn.geoFlag + " " : "") + vpn.locationText)
                  : (root.backend && root.backend.endpoint !== ""
                    ? Model.elide(root.backend.endpoint, 24)
                    : strings.t("vpn.metric.wireguard"))
                fontFamily: root.fontFamily
              }
            }
          }

          Column {
            visible: root.heroConnected && root.backend !== null && root.backend.details.length > 0
            width: parent.width
            spacing: Style.spacing.labelGap

            Repeater {
              model: root.backend ? root.backend.details : []
              InfoPair {
                required property var modelData
                width: parent.width
                label: modelData.label
                value: modelData.value
              }
            }
          }

        }
      }

      ConfirmDialog {
        id: deleteConfirm
        anchors.fill: parent
        z: 20
        opened: root.deleteTarget !== null
        message: {
          var name = root.deleteTarget ? Model.elide(root.deleteTarget.label || root.deleteTarget.name, 120) : ""
          var active = root.deleteTarget && root.deleteTarget.active === true
          var key = active ? "vpn.confirm.removeActive" : "vpn.confirm.remove"
          return Model.format(strings.t(key), name)
        }
        cancelText: strings.t("common.cancel")
        confirmText: strings.t("common.delete")
        foreground: root.foreground
        background: Commons.Color.popups.background
        fontFamily: root.fontFamily
        onOpenedChanged: {
          // Delete then Return removes, as in every other confirmation; start
          // on the destructive action, not on a no-op Cancel.
          selectedIndex = 1
          if (opened) forceActiveFocus()
          else root.focusKeys()
        }
        Keys.onPressed: function(event) {
          handleKey(event)
          event.accepted = true
        }
        onCanceled: root.closeDelete()
        onConfirmed: root.confirmDelete()
      }
    }
  }

  component RowItem: CursorSurface {
    id: rowItem
    property var item: null
    property int itemIndex: 0

    readonly property bool isTarget: item !== null && item.kind === "target"
    readonly property var target: isTarget ? item.target : null
    readonly property bool isCurrent: isTarget && target !== null
      && root.backend !== null && root.backend.currentKey !== ""
      && target.key === root.backend.currentKey
    readonly property bool blocked: isTarget && target.blocked === true

    readonly property string label: {
      if (!isTarget) return item && item.kind === "folder"
        ? strings.t("vpn.action.openFolder")
        : strings.t("vpn.action.import")
      return Model.elide(target.label, 120)
    }
    readonly property string detailText: {
      if (!isTarget) return item && item.kind === "folder"
        ? strings.t("vpn.action.openFolderDetail")
        : strings.t("vpn.action.importDetail")
      return target.detail
    }
    readonly property string rowGlyph: {
      if (!isTarget) return item && item.kind === "folder" ? Model.GLYPH_FOLDER : Model.GLYPH_DOWNLOAD
      return target.glyph
    }
    readonly property color rowColor: blocked
      ? root.urgent
      : (isCurrent ? root.accent : root.foreground)

    hasCursor: root.cursorActive && root.focusSection === "rows" && root.rowIndex === itemIndex
    current: isCurrent
    foreground: root.foreground
    implicitHeight: rowLayout.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setRowCursor(rowItem.itemIndex)
      onClicked: root.activateRow(rowItem.item)
    }

    RowLayout {
      id: rowLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: rowItem.rowGlyph
        color: rowItem.rowColor
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: rowItem.label
          color: rowItem.rowColor
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.weight: rowItem.isCurrent ? Font.DemiBold : Font.Normal
          elide: Text.ElideRight
        }

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          visible: rowItem.detailText !== ""
          text: rowItem.detailText
          color: rowItem.blocked ? root.urgent : (rowItem.isCurrent ? root.accent : root.dim)
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: rowItem.isCurrent
        text: Model.GLYPH_CHECK
        color: root.accent
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      PanelActionButton {
        visible: rowItem.isTarget
        iconText: Model.GLYPH_TRASH
        tooltipText: strings.t("vpn.action.remove")
        hoverColor: root.urgent
        foreground: root.foreground
        enabled: root.backend !== null && !root.backend.busy
        Layout.alignment: Qt.AlignVCenter
        onClicked: root.requestRemove(rowItem.target)
      }
    }
  }

  component InfoPair: RowLayout {
    id: infoPair
    property string label: ""
    property string value: ""

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      text: infoPair.label
      color: root.foreground
      opacity: 0.6
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      Layout.alignment: Qt.AlignTop
    }

    Item {
      Layout.fillWidth: true
      implicitHeight: 1
    }

    Text {
      textFormat: Text.PlainText
      text: infoPair.value
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
      horizontalAlignment: Text.AlignRight
      Layout.maximumWidth: Math.max(Style.space(140), parent.width * 0.62)
      Layout.alignment: Qt.AlignTop
    }
  }

  component StatCard: BorderSurface {
    id: statCard
    property string iconText: ""
    property color accentColor: root.accent
    property string title: ""
    property string value: ""
    property string subtext: ""
    property string fontFamily: root.fontFamily

    implicitHeight: cardLayout.implicitHeight + Style.space(16)
    radius: Style.cornerRadius
    color: Util.alpha(accentColor, 0.08)
    borderSpec: Border.flat(Util.alpha(accentColor, 0.26), Style.normalBorderWidth)

    Column {
      id: cardLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(2)

      Row {
        spacing: Style.space(5)

        Text {
          textFormat: Text.PlainText
          text: statCard.iconText
          color: statCard.accentColor
          font.family: statCard.fontFamily
          font.pixelSize: Style.font.icon
          anchors.verticalCenter: parent.verticalCenter
        }

        Text {
          textFormat: Text.PlainText
          text: statCard.title
          color: statCard.accentColor
          font.family: statCard.fontFamily
          font.pixelSize: Style.font.caption
          font.weight: Font.Bold
          font.letterSpacing: 0.5
          anchors.verticalCenter: parent.verticalCenter
        }
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width
        text: statCard.value
        color: root.foreground
        font.family: statCard.fontFamily
        font.pixelSize: Style.font.body
        font.weight: Font.Bold
        elide: Text.ElideRight
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width
        text: statCard.subtext
        color: root.dim
        font.family: statCard.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }
  }
}
