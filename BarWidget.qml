import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Bar widget for watching, streaming, pinning PiP, and opening isolated offscreen desktops.
BarWidget {
  id: root
  moduleName: "bernoussama.offscreen-desktop"

  readonly property bool previewMode: moduleName === "preview"
  readonly property string pluginDir: {
    var raw = String(Qt.resolvedUrl("."))
    if (raw.indexOf("file://") === 0) raw = raw.slice(7)
    try { raw = decodeURIComponent(raw) } catch (e) {}
    return raw.replace(/\/+$/, "")
  }
  readonly property var fpsOptions: [2, 5, 10]
  readonly property var pipWidthOptions: [360, 520, 680]

  property var sessions: []
  property string selectedSession: ""
  property string lastProbeRaw: ""
  property string probeError: ""
  property string actionError: ""
  property string busySession: ""

  property bool popupOpen: false
  property bool pipOpen: false
  property bool streamPaused: false
  property int streamFps: 5
  property bool pendingRestart: false

  property int pipSizeIndex: 1
  property int pipCorner: 0 // 0: BR, 1: TR, 2: TL, 3: BL
  property bool pipCustomPos: false
  property real pipX: 0
  property real pipY: 0

  property string framePathA: ""
  property int frameSeqA: 0
  property string framePathB: ""
  property int frameSeqB: 0
  property int latestSlot: -1
  property int streamEpoch: 0
  property bool streamConnecting: false

  readonly property int sessionCount: sessions.length
  readonly property bool showCount: !vertical && sessionCount > 0
  readonly property color panelForeground: bar ? bar.foreground : Commons.Color.popups.text
  readonly property string panelFontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var selectedSessionObj: {
    for (var i = 0; i < sessions.length; i++) {
      if (sessions[i].name === selectedSession) return sessions[i]
    }
    return sessions.length > 0 ? sessions[0] : null
  }

  readonly property real currentAspect: {
    var s = selectedSessionObj
    if (s && Number(s.width) > 0 && Number(s.height) > 0) {
      return Math.max(0.5, Math.min(3.0, Number(s.width) / Number(s.height)))
    }
    return 16 / 10
  }

  readonly property bool wantStream: !previewMode
    && (popupOpen || pipOpen)
    && !streamPaused
    && selectedSessionObj !== null
    && isValidSessionName(selectedSessionObj.name)

  readonly property string desiredStreamScale: (pipOpen && pipSizeIndex === 2) ? "0.8" : "0.65"
  readonly property string streamSpecKey: wantStream
    ? (selectedSessionObj.name + ":" + String(streamFps) + ":" + desiredStreamScale)
    : ""

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function sanitizePlainText(value, maxLen) {
    var s = String(value === undefined || value === null ? "" : value)
    s = s.replace(/[<>&\r\n\t\u0000-\u001f]/g, " ").trim()
    return (maxLen > 0 && s.length > maxLen) ? s.slice(0, maxLen) : s
  }

  function isValidSessionName(name) {
    return /^[A-Za-z0-9._-]{1,64}$/.test(String(name || ""))
  }

  function resetStreamFrames() {
    framePathA = ""
    frameSeqA = 0
    framePathB = ""
    frameSeqB = 0
    latestSlot = -1
  }

  function close() {
    popupOpen = false
  }

  function refresh() {
    if (previewMode || probeProc.running) return
    probeProc.command = (popupOpen || pipOpen)
      ? ["bash", pluginDir + "/scripts/probe.sh", "--details"]
      : ["bash", pluginDir + "/scripts/probe.sh"]
    probeProc.running = true
  }

  function cycleFps() {
    var idx = fpsOptions.indexOf(streamFps)
    streamFps = fpsOptions[(idx + 1) % fpsOptions.length]
  }

  function togglePip() {
    if (selectedSessionObj === null && !pipOpen) return
    pipOpen = !pipOpen
  }

  function openViewer(name) {
    var target = isValidSessionName(name) ? name : (selectedSessionObj ? selectedSessionObj.name : "")
    if (!isValidSessionName(target)) return
    actionError = ""
    Quickshell.execDetached(["node", pluginDir + "/scripts/viewer.mjs", "--session", target])
  }

  function runAction(act, name, extra) {
    if (previewMode || actionProc.running) return
    if (name !== undefined && name !== "" && !isValidSessionName(name)) return
    actionError = ""
    busySession = name || "__global__"
    var cmd = ["bash", pluginDir + "/scripts/action.sh", act]
    if (name !== undefined && name !== "") cmd.push(name)
    if (extra !== undefined && extra !== "") cmd.push(extra)
    actionProc.command = cmd
    actionProc.running = true
  }

  function startStreamNow() {
    if (!wantStream || !selectedSessionObj) return
    pendingRestart = false
    actionError = ""
    streamEpoch += 1
    streamConnecting = true
    streamProc.command = [
      "node",
      pluginDir + "/scripts/stream.mjs",
      "--session", selectedSessionObj.name,
      "--fps", String(streamFps),
      "--scale", desiredStreamScale,
      "--quality", "80"
    ]
    streamProc.running = true
  }

  function sessionSummary(session) {
    if (!session) return ""
    var res = Commons.I18n.formatNumber(Number(session.width) || 1280)
      + "×" + Commons.I18n.formatNumber(Number(session.height) || 800)
    var parts = [res]
    var apps = Array.isArray(session.apps) ? session.apps : []
    var appCount = Number(session.appCount) || 0
    if (apps.length > 0) {
      var cleanApps = []
      for (var i = 0; i < apps.length; i++) {
        var cleaned = sanitizePlainText(apps[i], 24)
        if (cleaned !== "") cleanApps.push(cleaned)
      }
      if (cleanApps.length > 0) parts.push(cleanApps.join(", "))
    } else if (appCount > 0) {
      parts.push(strings.tn("session.apps", appCount).arg(Commons.I18n.formatNumber(appCount)))
    } else {
      parts.push(strings.t("session.noApps"))
    }
    return sanitizePlainText(parts.join(" · "), 120)
  }

  onStreamSpecKeyChanged: {
    if (previewMode) return
    if (streamSpecKey === "") {
      pendingRestart = false
      streamRestartTimer.stop()
      streamConnecting = false
      if (streamProc.running) streamProc.running = false
      return
    }
    if (streamProc.running) {
      pendingRestart = true
      streamProc.running = false
    } else {
      streamRestartTimer.restart()
    }
  }

  onSelectedSessionChanged: {
    if (selectedSession === "" || (!popupOpen && !pipOpen)) {
      resetStreamFrames()
    }
  }

  onPopupOpenChanged: {
    if (previewMode) return
    if (popupOpen) refresh()
    else if (!pipOpen) resetStreamFrames()
  }

  onPipOpenChanged: {
    if (previewMode) return
    if (pipOpen) refresh()
    else if (!popupOpen) resetStreamFrames()
  }

  Component.onCompleted: {
    if (!previewMode) refresh()
  }

  Timer {
    id: pollTimer
    interval: (root.popupOpen || root.pipOpen) ? 2000 : 3500
    repeat: true
    running: !root.previewMode
    onTriggered: root.refresh()
  }

  Timer {
    id: streamRestartTimer
    interval: 60
    repeat: false
    onTriggered: root.startStreamNow()
  }

  Process {
    id: probeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw === "" || raw === root.lastProbeRaw) return
        root.lastProbeRaw = raw
        try {
          var parsed = JSON.parse(raw)
          var list = Array.isArray(parsed.sessions) ? parsed.sessions : []
          var valid = []
          for (var i = 0; i < list.length; i++) {
            if (list[i] && root.isValidSessionName(list[i].name)) valid.push(list[i])
          }
          root.sessions = valid
          root.probeError = ""

          var found = false
          for (var j = 0; j < valid.length; j++) {
            if (valid[j].name === root.selectedSession) {
              found = true
              break
            }
          }
          if (!found) {
            root.selectedSession = valid.length > 0 ? valid[0].name : ""
            root.resetStreamFrames()
          }
          if (valid.length === 0 && root.pipOpen) {
            root.pipOpen = false
          }
        } catch (e) {
          root.probeError = strings.t("error.probe")
        }
      }
    }
    onExited: function(code) {
      if (code !== 0 && root.probeError === "") {
        root.probeError = strings.t("error.probe")
      }
    }
  }

  Process {
    id: streamProc
    stdout: SplitParser {
      onRead: function(line) {
        var trimmed = String(line || "").trim()
        if (!trimmed) return
        try {
          var msg = JSON.parse(trimmed)
          if (msg.type === "frame") {
            root.streamConnecting = false
            var slot = Number(msg.slot)
            var rawSeq = Number(msg.seq) || 0
            var seq = (root.streamEpoch * 1000000) + rawSeq
            var path = String(msg.path || "")
            if (path.indexOf("/tmp/omarchy-offscreen-view-") !== 0) return
            if (slot === 0) {
              root.framePathA = path
              root.frameSeqA = seq
              root.latestSlot = 0
            } else if (slot === 1) {
              root.framePathB = path
              root.frameSeqB = seq
              root.latestSlot = 1
            }
          } else if (msg.type === "heartbeat") {
            root.streamConnecting = false
          } else if (msg.type === "ended") {
            root.streamConnecting = false
            root.resetStreamFrames()
            root.refresh()
          } else if (msg.type === "error") {
            root.streamConnecting = false
            root.actionError = strings.t("error.stream").arg(root.sanitizePlainText(msg.message, 100))
          }
        } catch (e) {}
      }
    }
    onExited: {
      root.streamConnecting = false
      if (root.wantStream && (root.pendingRestart || root.streamSpecKey !== "")) {
        streamRestartTimer.restart()
      }
    }
  }

  Process {
    id: actionProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var msg = root.sanitizePlainText(text, 120)
        if (msg !== "") root.actionError = msg
      }
    }
    onExited: function(code) {
      if (code !== 0 && root.actionError === "") {
        root.actionError = strings.t("error.action")
      }
      root.busySession = ""
      root.refresh()
    }
  }

  // ---------- Bar icon button ----------
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰢹"
    labelText: root.showCount ? Commons.I18n.formatNumber(root.sessionCount) : ""
    slotSize: Style.bar.iconSlot * (root.showCount ? 1.85 : 1)
    active: root.sessionCount > 0
    activeColor: Commons.Color.accent
    tooltipText: root.sessionCount > 0
      ? root.sanitizePlainText(strings.t("tooltip.active").arg(strings.tn("summary.active", root.sessionCount).arg(Commons.I18n.formatNumber(root.sessionCount))), 96)
      : root.sanitizePlainText(strings.t("tooltip.none"), 96)
    onPressed: function(b) {
      if (root.previewMode) return
      if (b === Qt.RightButton) {
        if (root.selectedSessionObj !== null) root.togglePip()
        else root.refresh()
        return
      }
      if (b === Qt.MiddleButton) {
        if (root.selectedSessionObj !== null) root.openViewer("")
        return
      }
      root.popupOpen = !root.popupOpen
    }
  }

  // ---------- In-bar PopupCard ----------
  PopupCard {
    id: popup
    anchorItem: button
    bar: root.bar
    owner: root
    open: !root.previewMode && root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(440))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      spacing: Style.space(10)

      // Header row
      Item {
        width: parent.width
        height: Math.max(headerTitle.implicitHeight + Style.space(2) + headerSummary.implicitHeight, headerActions.implicitHeight)

        Text {
          id: headerTitle
          anchors.left: parent.left
          anchors.top: parent.top
          textFormat: Text.PlainText
          text: strings.t("title")
          color: root.panelForeground
          font.family: root.panelFontFamily
          font.pixelSize: Style.font.heading
          font.bold: true
        }

        Text {
          id: headerSummary
          anchors.left: parent.left
          anchors.top: headerTitle.bottom
          anchors.topMargin: Style.space(2)
          textFormat: Text.PlainText
          text: root.sessionCount > 0
            ? strings.tn("summary.active", root.sessionCount).arg(Commons.I18n.formatNumber(root.sessionCount))
            : strings.t("summary.none")
          color: Qt.darker(root.panelForeground, 1.4)
          font.family: root.panelFontFamily
          font.pixelSize: Style.font.caption
        }

        Row {
          id: headerActions
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(4)

          PanelActionButton {
            visible: root.selectedSessionObj !== null
            iconText: root.pipOpen ? "󰤰" : "󰐃"
            tooltipText: root.sanitizePlainText(root.pipOpen ? strings.t("action.unpinPip") : strings.t("action.pinPip"), 64)
            foreground: root.pipOpen ? Commons.Color.accent : root.panelForeground
            fontFamily: root.panelFontFamily
            onClicked: root.togglePip()
          }

          PanelActionButton {
            iconText: "󰑐"
            tooltipText: root.sanitizePlainText(strings.t("action.refresh"), 64)
            foreground: root.panelForeground
            fontFamily: root.panelFontFamily
            onClicked: root.refresh()
          }
        }
      }

      // Live preview + quick controls when a session exists
      Column {
        visible: root.selectedSessionObj !== null
        width: parent.width
        spacing: Style.space(8)

        LivePreview {
          width: parent.width
          height: Math.min(Style.space(270), Math.max(Style.space(160), Math.round(width / root.currentAspect)))
          framePathA: root.framePathA
          frameSeqA: root.frameSeqA
          framePathB: root.framePathB
          frameSeqB: root.frameSeqB
          latestSlot: root.latestSlot
          live: streamProc.running
          paused: root.streamPaused
          connecting: root.streamConnecting
          sessionLabel: root.selectedSessionObj ? root.selectedSessionObj.name : ""
          resolutionLabel: root.selectedSessionObj
            ? (Commons.I18n.formatNumber(Number(root.selectedSessionObj.width) || 1280) + "×" + Commons.I18n.formatNumber(Number(root.selectedSessionObj.height) || 800))
            : ""
          fps: root.streamFps
          statusLiveText: strings.t("status.live")
          statusPausedText: strings.t("status.paused")
          statusConnectingText: strings.t("status.connecting")
          statusOfflineText: strings.t("status.offline")
          waitingText: strings.t("status.waitingFrame")
          pausedHintText: strings.t("status.pausedHint")
          foregroundColor: root.panelForeground
          fontFamily: root.panelFontFamily
          onActivated: root.openViewer("")
        }

        // Control strip under preview
        Item {
          width: parent.width
          height: Math.max(controlLeft.implicitHeight, openViewerBtn.implicitHeight)

          Row {
            id: controlLeft
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            PanelActionButton {
              iconText: root.streamPaused ? "󰐊" : "󰏤"
              tooltipText: root.sanitizePlainText(root.streamPaused ? strings.t("action.resume") : strings.t("action.pause"), 64)
              foreground: root.panelForeground
              fontFamily: root.panelFontFamily
              bordered: true
              onClicked: root.streamPaused = !root.streamPaused
            }

            Button {
              text: root.sanitizePlainText(strings.t("session.fpsBadge").arg(Commons.I18n.formatNumber(root.streamFps)), 20)
              tooltipText: root.sanitizePlainText(strings.t("action.cycleFps").arg(Commons.I18n.formatNumber(root.streamFps)), 64)
              foreground: root.panelForeground
              fontFamily: root.panelFontFamily
              fontSize: Style.font.caption
              bordered: true
              horizontalPadding: Style.space(8)
              verticalPadding: Style.space(4)
              onClicked: root.cycleFps()
            }

            PanelActionButton {
              iconText: "󰄀"
              tooltipText: root.sanitizePlainText(strings.t("action.screenshot"), 64)
              foreground: root.panelForeground
              fontFamily: root.panelFontFamily
              bordered: true
              enabled: root.busySession === "" && root.selectedSessionObj !== null
              onClicked: root.runAction("screenshot", root.selectedSessionObj.name)
            }

            PanelActionButton {
              iconText: "󰆏"
              tooltipText: root.sanitizePlainText(strings.t("action.copyClip"), 64)
              foreground: root.panelForeground
              fontFamily: root.panelFontFamily
              bordered: true
              enabled: root.busySession === "" && root.selectedSessionObj !== null
              onClicked: root.runAction("copy-clip", root.selectedSessionObj.name)
            }

            PanelActionButton {
              iconText: root.pipOpen ? "󰤰" : "󰐃"
              tooltipText: root.sanitizePlainText(root.pipOpen ? strings.t("action.unpinPip") : strings.t("action.pinPip"), 64)
              foreground: root.pipOpen ? Commons.Color.accent : root.panelForeground
              fontFamily: root.panelFontFamily
              bordered: true
              onClicked: root.togglePip()
            }
          }

          Button {
            id: openViewerBtn
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: root.sanitizePlainText(strings.t("action.openViewer"), 32)
            iconText: "󰏌"
            tooltipText: root.sanitizePlainText(strings.t("action.openViewerTooltip"), 80)
            foreground: root.panelForeground
            fontFamily: root.panelFontFamily
            bordered: true
            active: true
            horizontalPadding: Style.spacing.controlPaddingX
            verticalPadding: Style.space(4)
            onClicked: {
              root.openViewer("")
              root.close()
            }
          }
        }
      }

      // Active sessions list
      Flickable {
        visible: root.sessions.length > 0
        width: parent.width
        height: Math.min(sessionRows.implicitHeight, Style.space(4 * 46))
        contentHeight: sessionRows.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        Column {
          id: sessionRows
          width: parent.width
          spacing: Style.space(2)

          Repeater {
            model: root.sessions
            delegate: SessionRow {}
          }
        }
      }

      // Empty state card
      BorderSurface {
        visible: root.sessions.length === 0
        width: parent.width
        height: emptyCol.implicitHeight + Style.space(20)
        radius: Style.cornerRadius
        color: Style.normalFillFor(root.panelForeground, Commons.Color.accent)
        borderSpec: Border.controlSpec("normal", root.panelForeground, Commons.Color.accent)

        Column {
          id: emptyCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.space(10)
          spacing: Style.space(6)

          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: strings.t("empty.title")
            color: root.panelForeground
            font.family: root.panelFontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: strings.t("empty.body")
            color: Qt.darker(root.panelForeground, 1.4)
            font.family: root.panelFontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }

      // Start session footer button when idle
      Button {
        visible: root.sessions.length === 0
        width: parent.width
        text: root.sanitizePlainText(strings.t("action.startSession"), 32)
        iconText: "󰐕"
        foreground: root.panelForeground
        fontFamily: root.panelFontFamily
        bordered: true
        enabled: root.busySession === ""
        onClicked: root.runAction("start", "default", "1280x800")
      }

      // Error line
      Text {
        visible: root.actionError !== "" || root.probeError !== ""
        width: parent.width
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.actionError !== "" ? root.actionError : root.probeError
        color: Commons.Color.urgent
        font.family: root.panelFontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  // ---------- Floating PiP PanelWindow overlay (only instantiated when pinned) ----------
  Loader {
    id: pipLoader
    active: !root.previewMode && root.pipOpen && root.selectedSessionObj !== null

    sourceComponent: Component {
      PanelWindow {
        id: pipWin
        readonly property var anchorWin: root.QsWindow.window
        screen: anchorWin && anchorWin.screen
          ? anchorWin.screen
          : (Quickshell.screens.length > 0 ? Quickshell.screens[0] : null)

        visible: true
        anchors { top: true; bottom: true; left: true; right: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "bernoussama-offscreen-pip"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region { item: pipCard }

        readonly property real edgeMargin: Style.gapsOut
        readonly property real barThickness: !root.bar ? 0
          : (typeof root.bar.barSizeFor === "function" && screen ? root.bar.barSizeFor(screen.name) : root.bar.barSize)
        readonly property real topClearance: ((root.bar && root.bar.position === "top") ? barThickness : 0) + edgeMargin
        readonly property real bottomClearance: ((root.bar && root.bar.position === "bottom") ? barThickness : 0) + edgeMargin
        readonly property real leftClearance: ((root.bar && root.bar.position === "left") ? barThickness : 0) + edgeMargin
        readonly property real rightClearance: ((root.bar && root.bar.position === "right") ? barThickness : 0) + edgeMargin

        BorderSurface {
          id: pipCard
          readonly property real cardPad: Style.space(8)
          readonly property real targetViewportW: Math.min(
            Style.space(root.pipWidthOptions[root.pipSizeIndex]),
            Math.max(Style.space(220), pipWin.width - pipWin.leftClearance - pipWin.rightClearance - cardPad * 2)
          )
          readonly property real targetViewportH: Math.min(
            Style.space(520),
            Math.max(Style.space(140), Math.round(targetViewportW / root.currentAspect)),
            Math.max(Style.space(140), pipWin.height - pipWin.topClearance - pipWin.bottomClearance - Style.space(64))
          )

          width: targetViewportW + cardPad * 2
          height: pipCol.implicitHeight + cardPad * 2
          radius: Style.cornerRadius
          color: Commons.Color.popups.background
          borderSpec: Border.localOrSurfaceSpec("popups", "border", Commons.Color.popups.border, Commons.Color.popups.border, Math.max(1, Style.space(2)))

          readonly property real maxX: Math.max(pipWin.leftClearance, pipWin.width - width - pipWin.rightClearance)
          readonly property real maxY: Math.max(pipWin.topClearance, pipWin.height - height - pipWin.bottomClearance)
          readonly property real defaultX: (root.pipCorner === 2 || root.pipCorner === 3) ? pipWin.leftClearance : maxX
          readonly property real defaultY: (root.pipCorner === 1 || root.pipCorner === 2) ? pipWin.topClearance : maxY

          x: Math.round(Math.max(pipWin.leftClearance, Math.min(maxX, root.pipCustomPos ? root.pipX : defaultX)))
          y: Math.round(Math.max(pipWin.topClearance, Math.min(maxY, root.pipCustomPos ? root.pipY : defaultY)))

          property bool entered: false
          Component.onCompleted: entered = true
          opacity: entered ? 1 : 0
          scale: entered ? 1 : 0.97
          Behavior on opacity {
            NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
          }
          Behavior on scale {
            NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }

          Column {
            id: pipCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: pipCard.cardPad
            spacing: Style.space(6)

            // Draggable PiP header bar
            Item {
              width: parent.width
              height: Math.max(pipTitleRow.implicitHeight, pipBtns.implicitHeight)

              MouseArea {
                id: dragArea
                anchors.left: parent.left
                anchors.right: pipBtns.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.rightMargin: Style.space(4)
                cursorShape: Qt.SizeAllCursor

                property real startCardX: 0
                property real startCardY: 0
                property real startWinX: 0
                property real startWinY: 0

                onPressed: function(mouse) {
                  var pt = mapToItem(pipWin.contentItem, mouse.x, mouse.y)
                  startCardX = pipCard.x
                  startCardY = pipCard.y
                  startWinX = pt.x
                  startWinY = pt.y
                }
                onPositionChanged: function(mouse) {
                  if (!(pressedButtons & Qt.LeftButton)) return
                  var pt = mapToItem(pipWin.contentItem, mouse.x, mouse.y)
                  root.pipCustomPos = true
                  root.pipX = startCardX + (pt.x - startWinX)
                  root.pipY = startCardY + (pt.y - startWinY)
                }
              }

              Row {
                id: pipTitleRow
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)

                Rectangle {
                  width: Style.space(8)
                  height: Style.space(8)
                  radius: width / 2
                  anchors.verticalCenter: parent.verticalCenter
                  color: root.streamPaused ? Commons.Color.urgent : Commons.Color.accent
                }

                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: root.sanitizePlainText(
                    strings.t("pip.title").arg(root.selectedSessionObj ? root.selectedSessionObj.name : ""),
                    32
                  )
                  color: Commons.Color.popups.text
                  font.family: root.panelFontFamily
                  font.pixelSize: Style.font.subtitle
                  font.bold: true
                  elide: Text.ElideRight
                  width: Math.max(Style.space(60), pipCard.width - pipBtns.implicitWidth - Style.space(40))
                }
              }

              Row {
                id: pipBtns
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)

                PanelActionButton {
                  iconText: root.streamPaused ? "󰐊" : "󰏤"
                  tooltipText: root.sanitizePlainText(root.streamPaused ? strings.t("action.resume") : strings.t("action.pause"), 48)
                  foreground: Commons.Color.popups.text
                  fontFamily: root.panelFontFamily
                  onClicked: root.streamPaused = !root.streamPaused
                }

                PanelActionButton {
                  iconText: "󰊓"
                  tooltipText: root.sanitizePlainText(strings.t("action.resizePip"), 48)
                  foreground: Commons.Color.popups.text
                  fontFamily: root.panelFontFamily
                  onClicked: root.pipSizeIndex = (root.pipSizeIndex + 1) % root.pipWidthOptions.length
                }

                PanelActionButton {
                  iconText: "󰄘"
                  tooltipText: root.sanitizePlainText(strings.t("action.snapCorner"), 48)
                  foreground: Commons.Color.popups.text
                  fontFamily: root.panelFontFamily
                  onClicked: {
                    root.pipCustomPos = false
                    root.pipCorner = (root.pipCorner + 1) % 4
                  }
                }

                PanelActionButton {
                  iconText: "󰏌"
                  tooltipText: root.sanitizePlainText(strings.t("action.openViewerTooltip"), 64)
                  foreground: Commons.Color.popups.text
                  fontFamily: root.panelFontFamily
                  onClicked: root.openViewer("")
                }

                PanelActionButton {
                  iconText: "󰅖"
                  tooltipText: root.sanitizePlainText(strings.t("action.closePip"), 48)
                  foreground: Commons.Color.popups.text
                  hoverColor: Commons.Color.urgent
                  fontFamily: root.panelFontFamily
                  onClicked: root.pipOpen = false
                }
              }
            }

            LivePreview {
              width: parent.width
              height: pipCard.targetViewportH
              compact: true
              framePathA: root.framePathA
              frameSeqA: root.frameSeqA
              framePathB: root.framePathB
              frameSeqB: root.frameSeqB
              latestSlot: root.latestSlot
              live: streamProc.running
              paused: root.streamPaused
              connecting: root.streamConnecting
              sessionLabel: root.selectedSessionObj ? root.selectedSessionObj.name : ""
              resolutionLabel: root.selectedSessionObj
                ? (Commons.I18n.formatNumber(Number(root.selectedSessionObj.width) || 1280) + "×" + Commons.I18n.formatNumber(Number(root.selectedSessionObj.height) || 800))
                : ""
              fps: root.streamFps
              statusLiveText: strings.t("status.live")
              statusPausedText: strings.t("status.paused")
              statusConnectingText: strings.t("status.connecting")
              statusOfflineText: strings.t("status.offline")
              waitingText: strings.t("status.waitingFrame")
              pausedHintText: strings.t("status.pausedHint")
              foregroundColor: Commons.Color.popups.text
              fontFamily: root.panelFontFamily
              onActivated: root.openViewer("")
            }
          }
        }
      }
    }
  }

  component SessionRow: Rectangle {
    id: srow
    required property var modelData
    readonly property var session: modelData
    readonly property bool isCurrent: root.selectedSessionObj && root.selectedSessionObj.name === session.name
    readonly property bool isBusy: root.busySession === session.name

    width: parent.width
    height: Style.space(44)
    radius: Style.cornerRadius
    color: rowHover.hovered
      ? Style.hoverFillFor(root.panelForeground, Commons.Color.accent)
      : (isCurrent ? Style.selectedFillFor(root.panelForeground, Commons.Color.accent) : "transparent")
    opacity: isBusy ? 0.55 : 1
    Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }

    HoverHandler { id: rowHover }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        if (root.selectedSession !== srow.session.name) {
          root.selectedSession = srow.session.name
          root.resetStreamFrames()
        }
      }
    }

    BorderSurface {
      id: tile
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(30)
      height: Style.space(30)
      radius: Style.cornerRadius
      color: Style.normalFillFor(root.panelForeground, Commons.Color.accent)
      borderSpec: Border.controlSpec(srow.isCurrent ? "selected" : "normal", root.panelForeground, Commons.Color.accent)

      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: "󰢹"
        color: srow.isCurrent ? Commons.Color.accent : Qt.darker(root.panelForeground, 1.3)
        font.family: root.panelFontFamily
        font.pixelSize: Style.font.subtitle
      }
    }

    Column {
      anchors.left: tile.right
      anchors.leftMargin: Style.space(10)
      anchors.right: rowActions.left
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.sanitizePlainText(srow.session.name, 48)
        color: root.panelForeground
        font.family: root.panelFontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
        elide: Text.ElideRight
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.sessionSummary(srow.session)
        color: Qt.darker(root.panelForeground, 1.55)
        font.family: root.panelFontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    Row {
      id: rowActions
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      PanelActionButton {
        iconText: "󰏌"
        tooltipText: root.sanitizePlainText(strings.t("action.openViewerTooltip"), 64)
        foreground: root.panelForeground
        fontFamily: root.panelFontFamily
        onClicked: root.openViewer(srow.session.name)
      }

      PanelActionButton {
        iconText: "󰐥"
        tooltipText: root.sanitizePlainText(strings.t("action.stopSession"), 48)
        foreground: root.panelForeground
        hoverColor: Commons.Color.urgent
        fontFamily: root.panelFontFamily
        enabled: root.busySession === ""
        onClicked: root.runAction("stop", srow.session.name)
      }
    }
  }
}
