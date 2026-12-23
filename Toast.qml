// One compact notification card with an always-visible close button and a
// 3-second auto-dismiss countdown.

import QtQuick
import QtQuick.Effects
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Security.js" as Security
import "Delivery.js" as Delivery
import "Store.js" as Store
import "Icons.js" as Icons

Item {
  id: card

  property var row: ({})
  property var place: ({ y: 0, scale: 1, opacity: 1, z: 1, front: true, hidden: false })
  property var scene: null
  property bool expanded: false
  property bool sole: false
  property bool paused: false
  property bool hovered: false
  property bool selected: false
  property double now: Date.now()
  property real baseWidth: Style.space(276)
  property real minWidth: Style.space(150)
  property real maxWidth: Style.space(320)
  property var actions: []

  property real hoverX: -1
  property real hoverY: -1
  readonly property real localHoverX: hoverX - x
  readonly property real localHoverY: hoverY - y

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function pointerOver(item) {
    if (!hovered) return false
    var origin = item.mapToItem(card, 0, 0)
    return localHoverX >= origin.x && localHoverX <= origin.x + item.width
        && localHoverY >= origin.y && localHoverY <= origin.y + item.height
  }

  function ago() {
    var t = Number(row.ts || 0) * 1000
    if (!t) return ""
    var s = Math.max(0, (now - t) / 1000)
    if (s < 300) return ""
    if (s < 3600) return strings.t("time.minutesAgo").arg(Commons.I18n.formatNumber(Math.round(s / 60)))
    var then = new Date(t)
    var locale = Qt.locale(Commons.I18n.formatLocale)
    var sameDay = new Date(now).toDateString() === then.toDateString()
    if (sameDay) return locale.toString(then, "HH:mm")
    var yest = new Date(now - 86400000).toDateString() === then.toDateString()
    if (yest) return strings.t("time.yesterday")
    return locale.toString(then, "ddd")
  }

  readonly property int fade: Style.duration(140)

  signal expired()
  signal activated()
  signal dismissed()
  signal codeCopied(string code)
  signal actionInvoked(string identifier)
  signal execInvoked(int index)
  signal linkOpened()

  readonly property bool critical: row.urgency === 2
  readonly property color dimColor: Qt.darker(Commons.Color.notifications.text, 1.4)
  readonly property color bodyColor: Qt.darker(Commons.Color.notifications.text, 1.15)
  readonly property color accentColor: critical ? Commons.Color.urgent
                                               : (row.urgency === 0 ? dimColor : Commons.Color.notifications.countdown)
  readonly property bool hasBody: String(row.body || "").length > 0
  readonly property string ageText: ago()
  readonly property bool redacted: Store.redacted(row)
  readonly property bool anonymous: row.app === "omarchy-action" || row.app === "notify-send"
  readonly property bool glyphLed: Delivery.summaryStartsWithGlyph(row.summary)
  readonly property real contentPaddingX: Style.space(10)
  readonly property real contentPaddingY: hasBody ? Style.space(9) : Style.space(7)
  readonly property real progressBarHeight: Math.max(2, Style.space(2))

  property real contentOpacity: expanded || place.front ? 1 : 0
  Behavior on contentOpacity {
    id: contentFade
    enabled: !(card.scene && card.scene.jumping)
    NumberAnimation {
      duration: contentFade.targetValue > 0 ? card.fade : card.fade / 2
      easing.type: Easing.OutCubic
    }
  }

  readonly property bool bodyOpen: expanded || (hovered && sole)
  readonly property int bodyLines: bodyOpen ? 6 : 2

  readonly property var foundCodes: {
    var all = String(row.codes || row.code || "").split(" ")
    var out = []
    for (var i = 0; i < all.length; i++) if (all[i]) out.push(all[i])
    return out
  }

  readonly property var execActions: Security.parseExecActions(row.execActions) || []

  readonly property var allDeeds: {
    var out = Delivery.deeds(row, actions)
    for (var i = 0; i < out.length; i++)
      if (out[i].kind === "code")
        out[i].label = foundCodes.length > 1 ? strings.t("toast.copyThisCode").arg(out[i].value)
                                             : strings.t("toast.copyCode")
    return out
  }

  readonly property var marks: {
    var out = []
    if (String(row.code || "")) out.push("\u{f0306}")
    return out
  }

  function doDeed(deed) {
    var kind = String(deed.kind || "")
    if (kind === "action") { actionInvoked(String(deed.value)); return }
    if (kind === "exec") { execInvoked(Number(deed.value)); return }
    codeCopied(String(deed.value))
    copiedCode = String(deed.value)
    tick.restart()
  }

  property string copiedCode: ""
  Timer { id: tick; interval: 1400; onTriggered: card.copiedCode = "" }

  readonly property real totalDuration: Math.max(1000, Number(row.duration || Store.DEFAULT_DURATION))
  property real remaining: totalDuration
  readonly property bool ticking: totalDuration > 0 && !paused
  readonly property real progressFraction: totalDuration > 0 ? Math.max(0, Math.min(1, remaining / totalDuration)) : 0
  readonly property string arrival: String(row.ts) + ":" + String(row.duration)
  property bool reloading: false
  onArrivalChanged: {
    remaining = totalDuration
    thumb.failed = 0
    reloading = true
    Qt.callLater(function() { card.reloading = false })
  }

  Timer {
    interval: 100
    repeat: true
    running: card.ticking && card.remaining > 0
    onTriggered: {
      card.remaining = Math.max(0, card.remaining - interval)
      if (card.remaining <= 0) card.expired()
    }
  }

  // Always reserve room for the visible close button so nothing shifts on hover.
  readonly property bool dynamicWidth: !hasBody && allDeeds.length === 0
  readonly property real naturalWidth: Math.ceil(
    plate.contentLeftInset + plate.contentRightInset
    + contentPaddingX * 2
    + (thumb.visible ? thumb.width + layout.spacing : 0)
    + titleProbe.implicitWidth + 1
    + (titleMarks.visible ? titleMarks.width + Style.space(6) : 0)
    + rightSide.width + Style.space(8)
  )
  readonly property real targetWidth: dynamicWidth
      ? Math.min(maxWidth, Math.max(minWidth, naturalWidth))
      : baseWidth
  property real drawnWidth: targetWidth

  width: drawnWidth > 0 ? drawnWidth : targetWidth
  height: body.height

  LayoutMirroring.enabled: Commons.I18n.rightToLeft
  LayoutMirroring.childrenInherit: true

  readonly property real textBlock:
      headline.height + (hasBody ? column.spacing + bodyBox.height : 0)

  readonly property real restingBlock:
      headline.height + (hasBody ? column.spacing + bodyBox.restHeight : 0)

  readonly property real textOffset: Math.max(0, (thumb.height - restingBlock) / 2)

  readonly property real fixedHeight: plate.borderTop + plate.borderBottom
      + contentPaddingY * 2 + Math.max(thumb.height, textOffset + textBlock) + progressBarHeight

  readonly property real targetHeight: fixedHeight + deedArea.wanted
  property real drawnHeight: targetHeight

  y: scene ? scene.at(row.key, "y") : 0
  z: place.z
  scale: scene ? scene.at(row.key, "scale") : 1
  opacity: place.hidden ? 0 : (scene ? scene.at(row.key, "opacity") : 1)
  transformOrigin: Item.Top
  enabled: !place.hidden && !place.leaving

  BorderSurface {
    id: plate
    width: body.width
    height: body.height
    radius: Style.cornerRadius
    color: Commons.Color.notifications.background
    borderSpec: Border.surfaceSpec("notifications", "border", Commons.Color.notifications.border,
                                   Math.max(1, Style.space(2)))
  }

  Rectangle {
    anchors.fill: plate
    anchors { leftMargin: plate.borderLeft; rightMargin: plate.borderRight
              topMargin: plate.borderTop; bottomMargin: plate.borderBottom }
    visible: card.selected
    color: Style.hoverFillFor(Commons.Color.notifications.text, Commons.Color.accent)
  }

  Item {
    id: body
    width: parent.width
    height: card.drawnHeight
    clip: true

    Row {
      id: layout
      anchors { left: parent.left; top: parent.top
                leftMargin: plate.contentLeftInset + card.contentPaddingX
                topMargin: plate.contentTopInset + card.contentPaddingY }
      width: Math.max(1, card.targetWidth
             - plate.contentLeftInset - plate.contentRightInset - card.contentPaddingX * 2)
      spacing: thumb.compact ? Style.space(7) : Style.space(9)

      Item {
        id: thumb
        readonly property bool pictured: picture.status === Image.Ready && best !== ""
        readonly property bool glyphed: !pictured && String(card.row.glyph || "").length > 0
        readonly property bool lettered: !pictured && !glyphed && !card.anonymous && !card.glyphLed
        readonly property bool compact: glyphed && !card.hasBody
        readonly property real slot: Style.space(32)
        width: pictured || lettered ? slot : glyphed ? (compact ? glyphText.implicitWidth : slot) : 0
        height: width > 0 ? (compact ? glyphText.implicitHeight : slot) : 0
        visible: width > 0
        y: Math.max(0, (card.restingBlock - height) / 2)
        opacity: card.contentOpacity

        function entryIcon(icon) {
          var value = String(icon || "")
          if (value.charAt(0) === "/") return Util.fileUrl(value)
          if (!value) return ""
          var themed = Quickshell.iconPath(value, true)
          return themed || ""
        }

        readonly property string sent: /^image:\/\/qsimage\/[0-9]+\/[0-9]+$/.test(String(card.row.image || ""))
                                       ? String(card.row.image) : Security.localImageUrl(card.row.image)

        function firstOf(names, look) {
          for (var i = 0; i < names.length; i++) {
            var found = look(names[i])
            if (found) return found
          }
          return ""
        }
        readonly property var sources: {
          var appsRevision = DesktopEntries.applications.values.length
          var want = Icons.candidates(card.row)
          var found = [sent,
            firstOf(want.themed, function(name) { return thumb.entryIcon(name) }),
            firstOf(want.entries, function(name) {
              var entry = DesktopEntries.heuristicLookup(name)
              return entry ? thumb.entryIcon(entry.icon) : ""
            })]
          return found.filter(function(url, i) { return url && found.indexOf(url) === i })
        }
        readonly property string sourcesKey: sources.join("\n")
        property int failed: 0
        onSourcesKeyChanged: failed = 0
        readonly property string best: sources[failed] || ""
        readonly property bool photo: best !== "" && best === sent
        readonly property bool mono: !photo && Icons.isSymbolic(best)

        Rectangle {
          anchors.fill: parent
          visible: thumb.lettered
          radius: Style.cornerRadius
          color: Style.normalFillFor(Commons.Color.notifications.text, card.accentColor, Commons.Color.urgent)

          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: String(card.row.source || card.row.app || "?").substring(0, 1).toUpperCase()
            color: card.dimColor
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.weight: Font.DemiBold
          }
        }

        Text {
          id: glyphText
          textFormat: Text.PlainText
          anchors.centerIn: parent
          visible: thumb.glyphed
          text: String(card.row.glyph || "")
          color: Commons.Color.notifications.text
          font.family: Delivery.omarchyGlyph(card.row.glyph) ? "omarchy" : Style.font.family
          font.pixelSize: thumb.compact ? Style.font.icon : Style.font.iconLarge
        }

        Image {
          id: picture
          anchors.fill: parent
          visible: thumb.pictured
          source: card.reloading ? "" : thumb.best
          onStatusChanged: if (status === Image.Error && thumb.failed < thumb.sources.length) thumb.failed += 1
          fillMode: thumb.photo ? Image.PreserveAspectCrop : Image.PreserveAspectFit
          sourceSize.width: thumb.slot * Screen.devicePixelRatio
          sourceSize.height: thumb.slot * Screen.devicePixelRatio
          asynchronous: true
          cache: !(thumb.photo && thumb.best.indexOf("file:") === 0)
          readonly property bool rounded: thumb.photo && Style.cornerRadius > 0
          opacity: thumb.mono ? 0.85 : 1
          layer.enabled: visible && (thumb.mono || rounded)
          layer.effect: MultiEffect {
            maskEnabled: picture.rounded
            maskSource: mask
            brightness: thumb.mono ? 1.0 : 0.0
            colorization: thumb.mono ? 1.0 : 0.0
            colorizationColor: Commons.Color.notifications.text
          }
        }

        Rectangle {
          id: mask
          anchors.fill: parent
          visible: false
          layer.enabled: true
          radius: Style.cornerRadius
          color: "black"
        }
      }

      Column {
        id: column
        y: card.textOffset
        width: layout.width - (thumb.visible ? thumb.width + layout.spacing : 0)
        spacing: Style.space(2)

        Item {
          id: headline
          width: parent.width
          height: Math.max(title.implicitHeight, rightSide.height)
          opacity: card.contentOpacity

          Text {
            textFormat: Text.PlainText
            id: title
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(1, parent.width
                   - rightSide.width - Style.space(8)
                   - (titleMarks.visible ? titleMarks.width + Style.space(6) : 0))
            text: card.redacted ? strings.t("toast.redactedSummary") : String(card.row.summary || "")
            color: Commons.Color.notifications.text
            font.family: "Liberation Sans"
            font.pixelSize: Style.font.subtitle
            font.bold: true
            wrapMode: Text.Wrap
            maximumLineCount: card.bodyOpen ? 5 : 2
            elide: Text.ElideRight
          }

          Text {
            id: titleProbe
            visible: false
            textFormat: Text.PlainText
            text: title.text
            font: title.font
          }

          Row {
            id: titleMarks
            visible: card.marks.length > 0
            anchors.verticalCenter: title.verticalCenter
            readonly property real titleInk: Math.min(title.implicitWidth, title.width)
            x: card.LayoutMirroring.enabled
               ? title.x + title.width - titleInk - Style.space(6) - width
               : title.x + titleInk + Style.space(6)
            spacing: Style.space(4)

            Repeater {
              model: card.marks
              Text {
                textFormat: Text.PlainText
                required property var modelData
                text: modelData
                color: Commons.Color.notifications.text
                opacity: 0.9
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
              }
            }
          }

          Row {
            id: rightSide
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(5)

            Text {
              textFormat: Text.PlainText
              id: stamp
              anchors.verticalCenter: parent.verticalCenter
              text: card.ageText
              color: card.dimColor
              visible: card.ageText.length > 0
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            // Always-visible, comfortably sized close button (no hover required).
            Rectangle {
              id: shut
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(24)
              height: Style.space(24)
              radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(6)) : 0
              readonly property bool hot: card.pointerOver(shut) || closeMouse.containsMouse
              color: hot
                ? Style.hoverFillFor(Commons.Color.notifications.text, Commons.Color.accent)
                : Qt.rgba(Commons.Color.notifications.text.r, Commons.Color.notifications.text.g, Commons.Color.notifications.text.b, 0.08)
              Behavior on color { ColorAnimation { duration: Style.duration(120) } }

              Text {
                id: closeMark
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: "✕"
                color: shut.hot ? Commons.Color.notifications.text : card.bodyColor
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }

              MouseArea {
                id: closeMouse
                anchors.fill: parent
                anchors.margins: -Style.space(4)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: card.dismissed()
              }
            }
          }
        }

        FontMetrics {
          id: metrics
          font.family: "Liberation Sans"
          font.pixelSize: Style.font.body
        }

        Text {
          id: bodyBox
          width: parent.width
          readonly property real restHeight: Math.ceil(Math.max(1, metrics.height) * Math.min(2, lineCount))
          visible: card.hasBody
          opacity: card.contentOpacity

          textFormat: Text.StyledText
          text: card.redacted ? strings.t("toast.redactedBody") : String(card.row.bodyRich || "")
          color: card.bodyColor
          linkColor: Commons.Color.notifications.countdown
          font.family: "Liberation Sans"
          font.pixelSize: Style.font.body
          wrapMode: Text.Wrap
          maximumLineCount: card.bodyLines
          elide: Text.ElideRight
          onLinkActivated: function(url) { card.linkOpened(); Security.openExternalUrl(url) }
        }
      }
    }

    // Subtle 3-second countdown bar along the bottom edge of the toast.
    Item {
      id: progressTrack
      anchors {
        left: parent.left
        right: parent.right
        bottom: deedArea.visible ? deedArea.top : parent.bottom
        leftMargin: plate.borderLeft
        rightMargin: plate.borderRight
        bottomMargin: deedArea.visible ? 0 : plate.borderBottom
      }
      height: card.progressBarHeight
      opacity: card.contentOpacity

      Rectangle {
        anchors.fill: parent
        color: Qt.rgba(card.dimColor.r, card.dimColor.g, card.dimColor.b, 0.16)
      }

      Rectangle {
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        width: Math.round(parent.width * card.progressFraction)
        color: card.accentColor
        opacity: card.paused ? 0.45 : 0.85
        Behavior on width {
          enabled: !Style.reduceMotion
          NumberAnimation { duration: Style.duration(100); easing.type: Easing.Linear }
        }
      }
    }

    Item {
      id: deedArea
      anchors { left: parent.left; right: parent.right; bottom: parent.bottom
                leftMargin: plate.borderLeft; rightMargin: plate.borderRight
                bottomMargin: plate.borderBottom }

      readonly property bool shown: card.allDeeds.length > 0 && (card.expanded ? card.hovered : card.place.front)
      readonly property int columns: Math.max(1, Math.min(3, card.allDeeds.length))
      readonly property int rows: Math.ceil(card.allDeeds.length / columns)
      readonly property real rule: 1
      readonly property color ruleColor: Qt.rgba(card.dimColor.r, card.dimColor.g, card.dimColor.b, 0.35)
      readonly property real segmentHeight: Style.spacing.controlHeight + Style.space(4)
      readonly property real barHeight: rows * (rule + segmentHeight)
      readonly property real wanted: shown ? barHeight : 0
      height: Math.max(0, card.drawnHeight - card.fixedHeight)
      visible: height > 0
      clip: true

      Item {
        id: deedRow
        anchors.bottom: parent.bottom
        width: parent.width
        height: deedArea.barHeight
        opacity: deedArea.shown ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: card.fade; easing.type: Easing.InOutQuad } }

        Repeater {
          model: card.allDeeds
          DeedButton {
            required property var modelData
            required property int index
            readonly property int line: Math.floor(index / deedArea.columns)
            readonly property int slot: index % deedArea.columns
            readonly property int perLine: line < deedArea.rows - 1 ? deedArea.columns
                                           : card.allDeeds.length - line * deedArea.columns
            readonly property real start: Math.round(slot * deedRow.width / perLine)
            deed: modelData
            toast: card
            hint: card.selected && index < 9 ? String(index + 1) : ""
            rule: deedArea.rule
            ruleColor: deedArea.ruleColor
            leftRule: slot > 0
            width: Math.round((slot + 1) * deedRow.width / perLine) - start
            x: card.LayoutMirroring.enabled ? deedRow.width - start - width : start
            y: line * (deedArea.rule + deedArea.segmentHeight)
            height: deedArea.rule + deedArea.segmentHeight
          }
        }
      }
    }

    MouseArea {
      anchors.fill: parent
      z: -1
      hoverEnabled: false
      acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
      cursorShape: Qt.PointingHandCursor

      onClicked: function(mouse) {
        if (mouse.button === Qt.LeftButton) card.activated()
        else card.dismissed()
      }
    }
  }
}
