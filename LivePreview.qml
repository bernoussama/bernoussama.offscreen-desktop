import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Flicker-free double-buffered live viewport fed by alternating JPEG slots.
BorderSurface {
  id: root

  property string framePathA: ""
  property int frameSeqA: 0
  property string framePathB: ""
  property int frameSeqB: 0
  property int latestSlot: -1
  property bool live: false
  property bool paused: false
  property bool connecting: false
  property string sessionLabel: ""
  property string resolutionLabel: ""
  property int fps: 5
  property string statusLiveText: "LIVE"
  property string statusPausedText: "PAUSED"
  property string statusConnectingText: "CONNECTING"
  property string statusOfflineText: "OFFLINE"
  property string waitingText: "Waiting for first frame…"
  property string pausedHintText: "Stream paused"
  property bool showBadges: true
  property bool compact: false
  property color foregroundColor: Commons.Color.popups.text
  property string fontFamily: Style.font.family

  // Track which buffer finished decoding last so older slow frames never overwrite newer ones.
  property int visibleSlot: -1
  property int visibleSeq: 0

  signal activated()

  readonly property bool hasRenderedFrame: visibleSlot >= 0

  function sanitizeText(value, maxLen) {
    var s = String(value === undefined || value === null ? "" : value)
    s = s.replace(/[<>&\r\n\t\u0000-\u001f]/g, " ").trim()
    return maxLen > 0 && s.length > maxLen ? s.slice(0, maxLen) : s
  }

  function safeFileUrl(path, seq) {
    if (!path || seq <= 0) return ""
    var p = String(path)
    if (p.indexOf("/") !== 0) return ""
    return "file://" + p + "?s=" + seq
  }

  function resetBuffers() {
    visibleSlot = -1
    visibleSeq = 0
  }

  onFrameSeqAChanged: {
    if (frameSeqA === 0 && frameSeqB === 0) resetBuffers()
  }
  onFrameSeqBChanged: {
    if (frameSeqA === 0 && frameSeqB === 0) resetBuffers()
  }
  onSessionLabelChanged: resetBuffers()

  radius: Style.cornerRadius
  color: "#11131a"
  borderSpec: Border.controlSpec("normal", foregroundColor, Commons.Color.accent)
  clip: true

  Image {
    id: imgA
    anchors.fill: parent
    anchors.margins: Style.space(1)
    source: root.safeFileUrl(root.framePathA, root.frameSeqA)
    cache: false
    asynchronous: true
    smooth: true
    fillMode: Image.PreserveAspectFit
    z: root.visibleSlot === 0 ? 2 : 1
    visible: status !== Image.Null && source !== ""
    onStatusChanged: {
      if (status === Image.Ready && source !== "" && root.frameSeqA >= root.visibleSeq) {
        root.visibleSlot = 0
        root.visibleSeq = root.frameSeqA
      }
    }
  }

  Image {
    id: imgB
    anchors.fill: parent
    anchors.margins: Style.space(1)
    source: root.safeFileUrl(root.framePathB, root.frameSeqB)
    cache: false
    asynchronous: true
    smooth: true
    fillMode: Image.PreserveAspectFit
    z: root.visibleSlot === 1 ? 2 : 1
    visible: status !== Image.Null && source !== ""
    onStatusChanged: {
      if (status === Image.Ready && source !== "" && root.frameSeqB >= root.visibleSeq) {
        root.visibleSlot = 1
        root.visibleSeq = root.frameSeqB
      }
    }
  }

  // Empty / waiting / paused overlay when no decoded frame is visible yet.
  Rectangle {
    anchors.fill: parent
    z: 3
    visible: !root.hasRenderedFrame
    color: "#141720"
    radius: root.radius

    Column {
      anchors.centerIn: parent
      spacing: Style.space(6)
      width: Math.min(parent.width - Style.space(24), Style.space(260))

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: root.paused ? "󰏤" : "󰢹"
        color: Util.alpha(root.foregroundColor, 0.55)
        font.family: root.fontFamily
        font.pixelSize: Style.space(root.compact ? 22 : 28)
      }

      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.paused ? root.sanitizeText(root.pausedHintText, 80) : root.sanitizeText(root.waitingText, 80)
        color: Util.alpha(root.foregroundColor, 0.72)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  // Top-left status pill (LIVE / PAUSED / CONNECTING).
  Rectangle {
    visible: root.showBadges
    z: 4
    anchors.top: parent.top
    anchors.left: parent.left
    anchors.margins: Style.space(root.compact ? 6 : 8)
    height: statusRow.implicitHeight + Style.space(6)
    width: statusRow.implicitWidth + Style.space(12)
    radius: Style.cornerRadius
    color: "#cc11131a"
    border.width: 1
    border.color: Util.alpha(root.foregroundColor, 0.16)

    Row {
      id: statusRow
      anchors.centerIn: parent
      spacing: Style.space(5)

      Rectangle {
        width: Style.space(7)
        height: Style.space(7)
        radius: width / 2
        anchors.verticalCenter: parent.verticalCenter
        color: root.paused ? Commons.Color.urgent
          : (root.hasRenderedFrame || root.live) ? Commons.Color.accent
          : Util.alpha(root.foregroundColor, 0.5)
      }

      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: root.paused ? root.sanitizeText(root.statusPausedText, 24)
          : (root.hasRenderedFrame || root.live) ? root.sanitizeText(root.statusLiveText, 24)
          : root.connecting ? root.sanitizeText(root.statusConnectingText, 24)
          : root.sanitizeText(root.statusOfflineText, 24)
        color: "#eef1f8"
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }
    }
  }

  // Top-right resolution + FPS pill.
  Rectangle {
    visible: root.showBadges && !root.compact && root.resolutionLabel !== ""
    z: 4
    anchors.top: parent.top
    anchors.right: parent.right
    anchors.margins: Style.space(8)
    height: metaText.implicitHeight + Style.space(6)
    width: metaText.implicitWidth + Style.space(12)
    radius: Style.cornerRadius
    color: "#cc11131a"
    border.width: 1
    border.color: Util.alpha(root.foregroundColor, 0.16)

    Text {
      id: metaText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: root.sanitizeText(root.resolutionLabel, 32) + " · " + Commons.I18n.formatNumber(root.fps) + " fps"
      color: "#d7dceb"
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  MouseArea {
    anchors.fill: parent
    z: 5
    cursorShape: Qt.PointingHandCursor
    onClicked: root.activated()
  }
}
