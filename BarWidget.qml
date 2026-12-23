// Bar bell icon + notification history panel for Compact Notifications.

import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

import "Delivery.js" as Delivery
import "Icons.js" as Icons
import "Store.js" as Store

BarWidget {
  id: root
  moduleName: "io.github.awais-ashfaq.compact-notifications"

  property int servicePollTick: 0
  readonly property var notifService: {
    const _poll = servicePollTick
    return bar && bar.shell
      ? bar.shell.serviceFor("io.github.awais-ashfaq.compact-notifications")
      : null
  }

  // Runs only briefly at startup if the widget mounts before the service registers.
  Timer {
    interval: 400
    repeat: true
    running: root.notifService === null && root.servicePollTick < 25 && root.previewItems.length === 0
    onTriggered: root.servicePollTick += 1
  }

  // Optional demo override used only when previewing states with --set.
  property var previewItems: []
  property int previewUnread: -1
  property bool previewDnd: false
  property bool popupOpen: false
  property string expandedKey: ""

  readonly property var historyItems: previewItems.length > 0
    ? previewItems
    : (notifService ? notifService.recentNotifications : [])
  readonly property int historyCount: historyItems.length
  readonly property int unreadCount: previewUnread >= 0
    ? previewUnread
    : (notifService ? notifService.unreadCount : 0)
  readonly property bool dnd: previewDnd || (notifService ? notifService.doNotDisturb === true : false)
  readonly property double nowTick: notifService ? notifService.nowTick : Date.now()

  readonly property color fgColor: Commons.Color.popups.text
  readonly property color dimColor: Qt.darker(Commons.Color.popups.text, 1.4)
  readonly property color bodyColor: Qt.darker(Commons.Color.popups.text, 1.15)
  readonly property color accentColor: Commons.Color.accent

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function close() {
    popupOpen = false
  }

  onPopupOpenChanged: {
    if (notifService) {
      notifService.panelOpen = popupOpen
      if (popupOpen) notifService.markAllRead()
    }
    if (!popupOpen) expandedKey = ""
  }

  // Neutralize markup before handing text to shared tooltip sinks.
  function safePlain(value) {
    return String(value || "").replace(/[&<>]/g, function(ch) {
      if (ch === "&") return "and"
      return ""
    }).trim()
  }

  function formatAge(tsSeconds) {
    var t = Number(tsSeconds || 0) * 1000
    if (!t) return ""
    var s = Math.max(0, (nowTick - t) / 1000)
    if (s < 60) return strings.t("time.justNow")
    if (s < 3600) return strings.t("time.minutesAgo").arg(Commons.I18n.formatNumber(Math.round(s / 60)))
    var then = new Date(t)
    var locale = Qt.locale(Commons.I18n.formatLocale)
    var sameDay = new Date(nowTick).toDateString() === then.toDateString()
    if (sameDay) return locale.toString(then, "HH:mm")
    var yest = new Date(nowTick - 86400000).toDateString() === then.toDateString()
    if (yest) return strings.t("time.yesterday")
    return locale.toString(then, "ddd")
  }

  function resolveIcon(entry) {
    if (!entry) return ""
    var want = Icons.candidates(entry)
    for (var i = 0; i < want.themed.length; i++) {
      var themed = Quickshell.iconPath(want.themed[i], true)
      if (themed) return themed
    }
    for (var j = 0; j < want.entries.length; j++) {
      var desktop = DesktopEntries.heuristicLookup(want.entries[j])
      if (desktop && desktop.icon) {
        var resolved = desktop.icon.charAt(0) === "/"
          ? Util.fileUrl(desktop.icon)
          : Quickshell.iconPath(desktop.icon, true)
        if (resolved) return resolved
      }
    }
    return ""
  }

  readonly property string bellGlyph: {
    if (dnd) return "󰂛"
    if (unreadCount > 0) return "󱅫"
    return "󰂚"
  }

  readonly property string tooltipLabel: {
    if (dnd) return safePlain(strings.t("tooltip.dnd"))
    if (unreadCount > 0) {
      return safePlain(strings.tn("tooltip.unread", unreadCount).arg(Commons.I18n.formatNumber(unreadCount)))
    }
    if (historyCount > 0) {
      return safePlain(strings.tn("tooltip.history", historyCount).arg(Commons.I18n.formatNumber(historyCount)))
    }
    return safePlain(strings.t("tooltip.empty"))
  }

  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.bellGlyph
    active: root.unreadCount > 0 && !root.dnd
    tooltipText: root.tooltipLabel

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        if (root.notifService) root.notifService.toggleDoNotDisturb()
      } else if (mouseButton === Qt.MiddleButton) {
        if (root.notifService) root.notifService.clearHistory()
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(panelColumn.implicitHeight, Style.space(520))

    ColumnLayout {
      id: panelColumn
      width: parent.width
      spacing: Style.space(8)

      // ----------------------------------------------------------- header
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(6)

        Text {
          textFormat: Text.PlainText
          text: root.bellGlyph
          color: root.dnd ? Commons.Color.urgent : root.fgColor
          font.family: Style.font.family
          font.pixelSize: Style.font.icon
          Layout.alignment: Qt.AlignVCenter
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.title")
          color: root.fgColor
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
          Layout.alignment: Qt.AlignVCenter
        }

        Rectangle {
          visible: root.historyCount > 0
          radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(8)) : 0
          color: Style.normalFillFor(root.fgColor, root.accentColor)
          implicitWidth: countText.implicitWidth + Style.space(10)
          implicitHeight: countText.implicitHeight + Style.space(4)
          Layout.alignment: Qt.AlignVCenter

          Text {
            id: countText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: Commons.I18n.formatNumber(root.historyCount)
            color: root.dimColor
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }

        Item { Layout.fillWidth: true }

        // DND toggle button
        BorderSurface {
          id: dndBtn
          implicitWidth: Style.space(28)
          implicitHeight: Style.space(26)
          radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(6)) : 0
          color: root.dnd
            ? Style.selectedFillFor(root.fgColor, Commons.Color.urgent)
            : (dndMouse.containsMouse
                ? Style.hoverFillFor(root.fgColor, root.accentColor)
                : Style.normalFillFor(root.fgColor, root.accentColor))
          borderSpec: root.dnd
            ? Border.controlSpec("active", root.fgColor, Commons.Color.urgent)
            : Border.controlSpec("normal", root.fgColor, root.accentColor)

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: root.dnd ? "󰂛" : "󰂚"
            color: root.dnd ? Commons.Color.urgent : root.fgColor
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          MouseArea {
            id: dndMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (root.notifService) root.notifService.toggleDoNotDisturb()
          }
        }

        // Clear all button
        BorderSurface {
          id: clearBtn
          visible: root.historyCount > 0
          implicitWidth: clearLabel.implicitWidth + Style.space(14)
          implicitHeight: Style.space(26)
          radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(6)) : 0
          color: clearMouse.containsMouse
            ? Style.hoverFillFor(root.fgColor, root.accentColor)
            : Style.normalFillFor(root.fgColor, root.accentColor)
          borderSpec: Border.controlSpec("normal", root.fgColor, root.accentColor)

          Text {
            id: clearLabel
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: strings.t("panel.clearAll")
            color: root.fgColor
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          MouseArea {
            id: clearMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: if (root.notifService) root.notifService.clearHistory()
          }
        }
      }

      PanelSeparator {
        Layout.fillWidth: true
        foreground: root.fgColor
      }

      // ----------------------------------------------------------- DND notice
      BorderSurface {
        visible: root.dnd
        Layout.fillWidth: true
        implicitHeight: dndNoticeText.implicitHeight + Style.space(10)
        radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(6)) : 0
        color: Style.normalFillFor(root.fgColor, Commons.Color.urgent)
        borderSpec: Border.controlSpec("normal", root.fgColor, Commons.Color.urgent)

        Text {
          id: dndNoticeText
          anchors {
            left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
            leftMargin: Style.space(8); rightMargin: Style.space(8)
          }
          textFormat: Text.PlainText
          text: strings.t("panel.dndOn")
          color: root.bodyColor
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }
      }

      // ----------------------------------------------------------- empty state
      Column {
        visible: root.historyCount === 0
        Layout.fillWidth: true
        Layout.topMargin: Style.space(18)
        Layout.bottomMargin: Style.space(18)
        spacing: Style.space(6)

        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          textFormat: Text.PlainText
          text: "󰂜"
          color: root.dimColor
          font.family: Style.font.family
          font.pixelSize: Style.font.displayLarge
        }

        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          textFormat: Text.PlainText
          text: strings.t("panel.emptyTitle")
          color: root.fgColor
          font.family: Style.font.family
          font.pixelSize: Style.font.body
          font.bold: true
        }

        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          width: parent.width - Style.space(20)
          horizontalAlignment: Text.AlignHCenter
          textFormat: Text.PlainText
          text: strings.t("panel.emptyHint")
          color: root.dimColor
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }
      }

      // ----------------------------------------------------------- history list
      ListView {
        id: historyList
        visible: root.historyCount > 0
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(contentHeight, Style.space(410))
        clip: true
        spacing: Style.space(6)
        boundsBehavior: Flickable.StopAtBounds
        model: root.historyItems

        delegate: BorderSurface {
          id: entryCard
          required property var modelData
          readonly property var item: modelData
          readonly property bool isRedacted: Store.redacted(item)
          readonly property string summaryText: isRedacted ? strings.t("toast.redactedSummary") : String(item.summary || "")
          readonly property string bodyText: isRedacted ? strings.t("toast.redactedBody") : String(item.bodyLine || item.body || "")
          readonly property string sourceLabel: {
            var src = String(item.source || item.app || "")
            if (src === "notify-send" || src === "omarchy-action") return ""
            return src
          }
          readonly property string ageLabel: root.formatAge(item.ts)
          readonly property string iconUrl: root.resolveIcon(item)
          readonly property bool hasGlyph: !iconUrl && String(item.glyph || "").length > 0
          readonly property bool isExpanded: root.expandedKey === String(item.key || "")

          width: historyList.width
          height: cardRow.implicitHeight + Style.space(16)
          radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(8)) : 0
          color: cardMouse.containsMouse
            ? Style.hoverFillFor(root.fgColor, root.accentColor)
            : Style.normalFillFor(root.fgColor, root.accentColor)
          borderSpec: Border.controlSpec("normal", root.fgColor, root.accentColor)

          MouseArea {
            id: cardMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (entryCard.bodyText.length > 70 && !entryCard.isExpanded) {
                root.expandedKey = String(entryCard.item.key || "")
              } else if (root.notifService) {
                root.notifService.activateHistoryEntry(entryCard.item)
                root.popupOpen = false
              }
            }
          }

          RowLayout {
            id: cardRow
            anchors {
              left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter
              leftMargin: Style.space(10); rightMargin: Style.space(8)
            }
            spacing: Style.space(9)

            // Icon / glyph / initial
            Rectangle {
              Layout.preferredWidth: Style.space(30)
              Layout.preferredHeight: Style.space(30)
              Layout.alignment: Qt.AlignTop
              Layout.topMargin: Style.space(2)
              radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(6)) : 0
              color: entryIcon.status === Image.Ready
                ? "transparent"
                : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.08)

              Image {
                id: entryIcon
                anchors.fill: parent
                source: entryCard.iconUrl
                visible: status === Image.Ready
                fillMode: Image.PreserveAspectFit
                sourceSize.width: Style.space(30) * Screen.devicePixelRatio
                sourceSize.height: Style.space(30) * Screen.devicePixelRatio
                asynchronous: true
              }

              Text {
                anchors.centerIn: parent
                visible: entryIcon.status !== Image.Ready && entryCard.hasGlyph
                textFormat: Text.PlainText
                text: String(entryCard.item.glyph || "")
                color: root.fgColor
                font.family: Delivery.omarchyGlyph(entryCard.item.glyph) ? "omarchy" : Style.font.family
                font.pixelSize: Style.font.icon
              }

              Text {
                anchors.centerIn: parent
                visible: entryIcon.status !== Image.Ready && !entryCard.hasGlyph
                textFormat: Text.PlainText
                text: (entryCard.sourceLabel || entryCard.summaryText || "󰂚").substring(0, 1).toUpperCase()
                color: root.dimColor
                font.family: Style.font.family
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
            }

            // Text block
            ColumnLayout {
              Layout.fillWidth: true
              spacing: Style.space(2)

              RowLayout {
                Layout.fillWidth: true
                spacing: Style.space(6)
                visible: entryCard.sourceLabel.length > 0 || entryCard.ageLabel.length > 0

                Text {
                  visible: entryCard.sourceLabel.length > 0
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: entryCard.sourceLabel
                  color: root.dimColor
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Item {
                  visible: entryCard.sourceLabel.length === 0
                  Layout.fillWidth: true
                }

                Text {
                  visible: entryCard.ageLabel.length > 0
                  textFormat: Text.PlainText
                  text: entryCard.ageLabel
                  color: root.dimColor
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: entryCard.summaryText
                color: root.fgColor
                font.family: "Liberation Sans"
                font.pixelSize: Style.font.body
                font.bold: true
                wrapMode: Text.Wrap
                maximumLineCount: entryCard.isExpanded ? 4 : 2
                elide: Text.ElideRight
              }

              Text {
                visible: entryCard.bodyText.length > 0
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: entryCard.bodyText
                color: root.bodyColor
                font.family: "Liberation Sans"
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
                maximumLineCount: entryCard.isExpanded ? 8 : 2
                elide: Text.ElideRight
              }
            }

            // Easy-to-click per-item remove button
            Rectangle {
              id: removeBtn
              Layout.preferredWidth: Style.space(24)
              Layout.preferredHeight: Style.space(24)
              Layout.alignment: Qt.AlignTop
              radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(6)) : 0
              color: removeMouse.containsMouse
                ? Style.hoverFillFor(root.fgColor, Commons.Color.urgent)
                : Qt.rgba(root.fgColor.r, root.fgColor.g, root.fgColor.b, 0.06)

              Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: "✕"
                color: removeMouse.containsMouse ? Commons.Color.urgent : root.dimColor
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              MouseArea {
                id: removeMouse
                anchors.fill: parent
                anchors.margins: -Style.space(3)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: if (root.notifService) root.notifService.removeHistoryEntry(entryCard.item.key)
              }
            }
          }
        }
      }
    }
  }
}
