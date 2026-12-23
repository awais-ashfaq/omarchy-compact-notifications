// Compact notification daemon: owns org.freedesktop.Notifications, renders
// compact 3-second toasts with an always-visible close button, and exposes
// live + persisted history to the bar notification center widget.
//
// Portions derived from Omarchy / Omapager, Copyright (c) 2026 Neil Jagdish
// Patel, licensed under the MIT License.

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Notifications
import qs.Commons
import qs.Commons as Commons

import "Store.js" as Store
import "Security.js" as Security
import "Layout.js" as Layout
import "Markup.js" as Markup
import "Delivery.js" as Delivery

Item {
  id: service

  property var shell: null

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // ------------------------------------------------------------- displays
  property string deckDisplayName: ""
  readonly property var displayNames: Quickshell.screens.map(function(screen) { return screen.name })
  readonly property string focusedDisplayName: {
    var name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
    return displayNames.indexOf(name) >= 0 ? name : (displayNames[0] || "")
  }
  readonly property string targetDisplayName: displayNames.indexOf(deckDisplayName) >= 0 ? deckDisplayName : focusedDisplayName
  onDisplayNamesChanged: {
    if (deckDisplayName && displayNames.indexOf(deckDisplayName) < 0)
      deckDisplayName = focusedDisplayName
  }
  function pinDeckDisplay() {
    if (toasts.count === 0) deckDisplayName = focusedDisplayName
  }

  function showsOn(name) {
    return name === targetDisplayName
  }

  // ------------------------------------------------------------- quiet & panel state
  property bool doNotDisturb: false
  property bool panelOpen: false
  property int unreadCount: 0
  property int historyRevision: 0

  function setDoNotDisturb(value) {
    var on = !!value
    if (on === doNotDisturb) return
    doNotDisturb = on
    saveQuiet()
  }

  function toggleDoNotDisturb() {
    setDoNotDisturb(!doNotDisturb)
  }

  function markAllRead() {
    unreadCount = 0
  }

  function saveQuiet() { saveSoon("quiet") }

  readonly property int gap: Style.space(6)

  // ------------------------------------------------------------- the bar
  readonly property var barRef: shell && shell.bar ? shell.bar : null
  readonly property string barPosition: barRef ? String(barRef.position || "top") : "top"
  readonly property bool barVertical: barPosition === "left" || barPosition === "right"
  readonly property int defaultBarSize: barVertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal
  function marginsFor(screenName) {
    return Delivery.deckMargins(barPosition, Delivery.barThickness(barRef, screenName, defaultBarSize), Style.gapsOut)
  }

  // Compact toast dimensions.
  readonly property int notificationWidth: Style.space(276)
  readonly property int maxNotificationWidth: Style.space(320)

  // ---------------------------------------------------- fullscreen windows
  property int hyprRevision: 0

  function surfaceStates() {
    var out = []
    var list = surfaceVariants.instances
    for (var i = 0; i < list.length; i++) {
      var s = list[i]
      out.push({ display: s.modelData ? String(s.modelData.name) : "", mapped: s.visible === true,
                 stepAside: s.stepAside === true, showing: s.showingNotifications === true })
    }
    return out
  }

  function fullscreenOn(name) {
    var revision = hyprRevision
    if (!name) return false
    var screen = null
    for (var s = 0; s < Quickshell.screens.length; s++)
      if (String(Quickshell.screens[s].name) === name) screen = Quickshell.screens[s]
    var monitor = screen ? Hyprland.monitorFor(screen) : null
    if (!monitor) return false
    var special = monitor.lastIpcObject ? monitor.lastIpcObject.specialWorkspace : null
    var specialName = special && special.name ? String(special.name) : ""
    if (specialName) {
      var all = Hyprland.toplevels ? Hyprland.toplevels.values : []
      for (var t = 0; t < all.length; t++) {
        var toplevel = all[t]
        if (!toplevel || !toplevel.workspace || toplevel.workspace.name !== specialName) continue
        var topIpc = toplevel.lastIpcObject || {}
        if ((Number(topIpc.fullscreen) & 2) !== 0) return true
      }
      return false
    }
    var workspace = monitor.activeWorkspace
    if (!workspace || !workspace.hasFullscreen) return false
    var windows = workspace.toplevels ? workspace.toplevels.values : []
    for (var i = 0; i < windows.length; i++) {
      var ipc = windows[i].lastIpcObject || {}
      if ((Number(ipc.fullscreen) & 2) !== 0) return true
    }
    return false
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      switch (event.name) {
      case "urgent":
        service.raiseUrgent(String(event.data || ""))
        break
      case "fullscreen": case "openwindow": case "closewindow": case "movewindowv2":
      case "activewindowv2": case "workspacev2": case "focusedmonv2": case "changefloatingmode":
      case "activespecial": case "activespecialv2":
        hyprRefresh.restart()
      }
    }
  }

  Timer {
    id: hyprRefresh
    interval: 100
    onTriggered: { Hyprland.refreshMonitors(); Hyprland.refreshWorkspaces(); Hyprland.refreshToplevels(); hyprSettle.restart() }
  }
  Timer {
    id: hyprSettle
    interval: 250
    onTriggered: service.hyprRevision++
  }

  // ------------------------------------------------------------- lifetime
  // Every notification disappears after 3 seconds.
  readonly property int defaultDuration: Store.DEFAULT_DURATION
  readonly property int lowDuration: Store.DEFAULT_DURATION
  readonly property int normalDuration: Store.DEFAULT_DURATION

  function durationFor(urgency, requested) {
    return defaultDuration
  }

  // ------------------------------------------------------------- state
  property var refs: ({})
  property int refsRevision: 0
  property int keySeed: 0

  ListModel {
    id: toasts
    onCountChanged: {
      if (count === 0) service.deckDisplayName = ""
      if (service.keyboardMode) Qt.callLater(function() { service.keepSelection(0) })
      service.historyRevision += 1
    }
  }

  // Combined newest-first view of live + persisted history for the bar panel.
  readonly property var recentNotifications: {
    var _rev = historyRevision
    var seen = Object.create(null)
    var out = []
    for (var i = liveEntries.length - 1; i >= 0; i--) {
      var liveItem = Store.normalise(liveEntries[i])
      if (!liveItem.key || seen[liveItem.key]) continue
      seen[liveItem.key] = true
      liveItem.isLive = true
      out.push(liveItem)
    }
    var kept = Store.retain(historyEntries, Date.now() / 1000)
    for (var j = 0; j < kept.length; j++) {
      var histItem = Store.normalise(kept[j])
      if (!histItem.key || seen[histItem.key]) continue
      seen[histItem.key] = true
      histItem.isLive = false
      out.push(histItem)
    }
    return out
  }

  // ------------------------------------------------------ live capacity
  readonly property int maxLiveNotifications: 100
  property var liveKeys: Object.create(null)

  function liveCount() { return Object.keys(liveKeys).length }

  function reserveLive(key) {
    if (!key) return false
    if (liveKeys[key]) return true
    if (liveCount() >= maxLiveNotifications) return false
    liveKeys[key] = { originalId: 0, row: null, scheduled: false, held: false, skipHistory: false }
    return true
  }

  function releaseLive(key) {
    if (!liveKeys[key]) return
    delete liveKeys[key]
    held = held.filter(function(heldKey) { return heldKey !== key })
  }

  property double nowTick: Date.now()
  Timer {
    interval: 20000
    repeat: true
    triggeredOnStart: true
    running: toasts.count > 0 || service.panelOpen
    onTriggered: service.nowTick = Date.now()
  }

  // ------------------------------------------------------------- the deck
  property bool pointerIn: false
  property bool expanded: false
  property string openDeck: ""
  property string hoverKey: ""
  property real hoverX: -1
  property real hoverY: -1

  property var heights: ({})
  property var widths: ({})
  property int layoutRevision: 0
  property var fresh: ({})
  onExpandedChanged: fresh = ({})
  property string arriving: ""

  Timer {
    id: collapseGrace
    interval: 120
    onTriggered: {
      if (service.keyboardMode) return
      service.commit(function() { service.expanded = false; service.openDeck = "" })
      service.releaseHeld()
    }
  }

  property var held: []

  function holding() { return (pointerIn || keyboardMode) && expanded }

  function releaseHeld() {
    if (!held.length) return
    var queue = held
    held = []
    for (var i = 0; i < queue.length; i++) {
      var pending = liveKeys[queue[i]]
      if (!pending || !pending.row) continue
      pending.held = false
      service.showRow(pending.row)
    }
  }

  Timer {
    id: heldTooLong
    interval: 30000
    running: service.held.length > 0
    onTriggered: service.releaseHeld()
  }

  function pointerEntered(deckKey) {
    collapseGrace.stop()
    if (expanded && (deckKey === undefined || openDeck === deckKey)) return
    commit(function() {
      service.expanded = true
      if (deckKey !== undefined) service.openDeck = deckKey
    })
  }
  function pointerLeft() { collapseGrace.restart() }

  // ------------------------------------------------------------- keyboard
  property bool keyboardMode: false
  property string keyboardKey: ""
  property var keyboardRejected: ({})

  Timer { id: keyboardIdle; interval: 10000; onTriggered: service.stopKeyboard() }

  function keyboardOrder() {
    var out = [], decks = layout.decks
    for (var i = 0; i < decks.length; i++)
      for (var j = 0; j < decks[i].rows.length; j++) out.push(String(decks[i].rows[j].key))
    return out
  }

  function selectCard(key) {
    var at = rowIndexFor(key)
    if (at < 0) return false
    keyboardKey = key
    hoverKey = key
    pointerEntered(Layout.groupKeyFor(toasts.get(at)))
    return true
  }

  function startKeyboard(key) {
    var order = keyboardOrder()
    if (!order.length) return false
    keyboardMode = true
    keyboardRejected = ({})
    selectCard(order.indexOf(key) >= 0 ? key : order[0])
    keyboardIdle.restart()
    return true
  }

  function stopKeyboard() {
    if (!keyboardMode) return
    keyboardIdle.stop()
    keyboardMode = false
    keyboardKey = ""
    if (!pointerIn) {
      hoverKey = ""
      collapseGrace.restart()
    }
  }

  function keepSelection(fromIndex) {
    if (!keyboardMode || rowIndexFor(keyboardKey) >= 0 && !leaving[keyboardKey]) return
    var order = keyboardOrder()
    for (var i = Math.min(Math.max(0, fromIndex), order.length - 1); i >= 0; i--) {
      if (!keyboardRejected[order[i]] && reachable(order[i])) { selectCard(order[i]); return }
    }
    stopKeyboard()
  }

  function reachable(key) {
    var at = rowIndexFor(key)
    if (at < 0) return false
    var place = layoutWith(true, Layout.groupKeyFor(toasts.get(at))).placements[key]
    if (!place || place.hidden) return false
    var screen = null
    for (var s = 0; s < Quickshell.screens.length; s++)
      if (String(Quickshell.screens[s].name) === targetDisplayName) screen = Quickshell.screens[s]
    if (!screen) return true
    var room = screen.height - marginsFor(targetDisplayName).top - gap
    return place.y + (place.height || Style.space(52)) <= room
  }

  function moveSelection(step) {
    var order = keyboardOrder()
    for (var next = order.indexOf(keyboardKey) + step; next >= 0 && next < order.length; next += step) {
      if (!keyboardRejected[order[next]] && reachable(order[next])) { selectCard(order[next]); return }
    }
  }

  function keepSelectionInReach() {
    if (!keyboardMode || reachable(keyboardKey)) return
    keyboardRejected[keyboardKey] = true
    var order = keyboardOrder()
    for (var i = order.indexOf(keyboardKey) - 1; i >= 0; i--) {
      if (!keyboardRejected[order[i]] && reachable(order[i])) { selectCard(order[i]); return }
    }
  }

  function deedsFor(key) {
    var at = rowIndexFor(key)
    return at < 0 ? [] : Delivery.deeds(toasts.get(at), actionsOf(key, refsRevision))
  }

  function runDeed(key, index) {
    var deed = deedsFor(key)[index]
    if (!deed) return false
    if (deed.kind === "code") copyCode(deed.value, key)
    else if (deed.kind === "exec") runExecAction(key, Number(deed.value))
    else invokeAction(key, String(deed.value))
    return true
  }

  function keyboardPressed(key, text) {
    if (!keyboardMode) return false
    keyboardIdle.restart()
    var selected = keyboardKey
    if (key === Qt.Key_Escape) {
      stopKeyboard()
    } else if (key === Qt.Key_Down || key === Qt.Key_J || key === Qt.Key_Tab) {
      moveSelection(1)
    } else if (key === Qt.Key_Up || key === Qt.Key_K || key === Qt.Key_Backtab) {
      moveSelection(-1)
    } else if (key === Qt.Key_Return || key === Qt.Key_Enter) {
      stopKeyboard()
      activate(selected)
    } else if (key === Qt.Key_Delete || key === Qt.Key_Backspace) {
      var at = keyboardOrder().indexOf(selected)
      closeToast(selected, "dismissed")
      keepSelection(at)
    } else if (/^[1-9]$/.test(text)) {
      if (Number(text) <= deedsFor(selected).length) {
        stopKeyboard()
        runDeed(selected, Number(text) - 1)
      }
    } else {
      return false
    }
    return true
  }

  function noteSize(key, w, h) {
    var dw = Math.abs((widths[key] || 0) - w) >= 0.5
    var dh = Math.abs((heights[key] || 0) - h) >= 0.5
    if (!dw && !dh) return
    if (key === arriving) {
      if (dw) widths[key] = w
      if (dh) heights[key] = h
      return
    }
    if (fresh[key] && !expanded && !sceneRun.running) {
      if (dw) widths[key] = w
      if (dh) heights[key] = h
      land()
    } else {
      commit(function() {
        if (dw) service.widths[key] = w
        if (dh) service.heights[key] = h
      })
    }
    if (dh && key === keyboardKey) keepSelectionInReach()
  }

  // ------------------------------------------------------- the scene clock
  readonly property var sceneCurve: Style.easeOut
  readonly property int arriveDuration: 200
  readonly property int leaveDuration: 150
  property int sceneDuration: arriveDuration
  readonly property real travel: Style.space(20)

  property real t: 1
  property var was: ({})
  property real deckWas: 0
  property bool jumping: false

  NumberAnimation {
    id: sceneRun
    target: service; property: "t"; from: 0; to: 1
    duration: Math.max(1, Style.duration(service.sceneDuration))
    easing.type: Easing.Bezier
    easing.bezierCurve: service.sceneCurve
    onFinished: {
      service.finishLeaving()
      service.settled()
    }
  }

  function at(key, what) {
    var target = placements[key]
    if (!target) return 0
    var to = target[what]
    if (t >= 1) return to
    var from = was[key]
    if (!from || from[what] === undefined) return to
    return from[what] + (to - from[what]) * t
  }

  readonly property real deckHeight: t >= 1 ? layout.height
                                            : deckWas + (layout.height - deckWas) * t

  function snapshot() {
    var snap = {}
    for (var key in placements)
      snap[key] = { y: at(key, "y"), scale: at(key, "scale"),
                    opacity: at(key, "opacity"), height: at(key, "height"),
                    width: at(key, "width") }
    return snap
  }

  function commit(change) {
    var snap = snapshot(), deckNow = deckHeight
    change()
    retarget(snap, deckNow, expanded ? arriveDuration : leaveDuration)
  }

  function retarget(snap, deckNow, duration) {
    if (!snap) { snap = snapshot(); deckNow = deckHeight }
    deckWas = deckNow
    was = snap
    sceneDuration = duration || arriveDuration
    layoutRevision += 1
    t = 0
    sceneRun.restart()
  }

  function land() {
    sceneRun.stop()
    jumping = true
    layoutRevision += 1
    t = 1
    jumping = false
    Qt.callLater(landed)
  }

  signal settled()
  function landed() { if (t >= 1) settled() }

  readonly property var layout: { const _ = layoutRevision; return layoutWith(expanded, openDeck) }

  function layoutWith(isExpanded, deckKey) {
    var rows = []
    for (var i = 0; i < toasts.count; i++) {
      var row = toasts.get(i)
      if (!leaving[row.key]) rows.push(row)
    }
    return Layout.compute(rows, {
      expanded: isExpanded,
      openDeck: deckKey,
      gap: gap,
      deckGap: Style.space(10),
      heightOf: function(key) { return service.heights[key] || Style.space(52) },
      widthOf: function(key) { return (service.widths && service.widths[key]) || service.notificationWidth }
    })
  }

  property var departures: ({})
  readonly property var placements: {
    var out = {}
    var base = layout.placements
    for (var k in base) out[k] = base[k]
    for (var key in leaving) if (departures[key]) out[key] = departures[key]
    return out
  }

  function nextKey() {
    var key
    do {
      keySeed += 1
      key = "n" + Date.now().toString(36) + keySeed.toString(36)
    } while (liveKeys[key])
    return key
  }

  function rowIndexFor(key) {
    for (var i = 0; i < toasts.count; i++)
      if (toasts.get(i).key === key) return i
    return -1
  }

  function keyForOriginal(id) {
    if (!id) return ""
    for (var key in liveKeys)
      if (liveKeys[key].originalId === id && refs[key]) return key
    return ""
  }

  function keyForDuplicate(row, notification) {
    var buttons = JSON.stringify(senderActions(notification))
    for (var key in liveKeys) {
      if (leaving[key]) continue
      var at = rowIndexFor(key)
      var shown = liveKeys[key].row || (at >= 0 ? toasts.get(at) : null)
      if (Store.isDuplicate(row, shown) && JSON.stringify(actionsOf(key)) === buttons) return key
    }
    return ""
  }

  // ------------------------------------------------------------- arrival
  function handleNotification(notification) {
    var known = keyForOriginal(notification.id)
    var row = Store.snapshot(notification, known, NotificationUrgency)
    var key = known || keyForDuplicate(row, notification) || nextKey()
    var isFreshNotification = !known && rowIndexFor(key) < 0
    row.key = key
    row.groupKey = Markup.regroup(row)

    if (!reserveLive(key)) {
      notification.tracked = false
      return
    }
    liveKeys[key].originalId = notification.id || 0
    notification.tracked = true

    // Every notification auto-dismisses after 3 seconds.
    row.duration = defaultDuration

    var previous = refs[key]
    refs[key] = notification
    refsRevision += 1
    if (previous !== notification) watchNotification(notification, key)
    if (previous && previous !== notification) {
      try { previous.tracked = false } catch (e) {}
    }

    if (isFreshNotification && !row.transient && !panelOpen) {
      unreadCount += 1
    }

    var muted = Delivery.quietReason(row, doNotDisturb, fullscreenOn(targetDisplayName))
    if (muted) {
      if (!row.transient) {
        storeRecord(row, muted)
        storeDrop(key)
      }
      release(key)
      if (rowIndexFor(key) < 0) {
        releaseLive(key)
        storeDrop(key)
      } else {
        liveKeys[key].row = null
      }
      return
    }

    storePut(row)

    if (service.holding() && service.rowIndexFor(key) < 0) {
      var pending = liveKeys[key]
      pending.row = row
      if (!pending.held) {
        pending.held = true
        service.held = service.held.concat([key])
      }
      return
    }

    service.showRow(row)
  }

  function watchNotification(notification, key) {
    var reservation = liveKeys[key]
    notification.closed.connect(function() {
      if (service.refs[key] !== notification) return
      delete service.refs[key]
      service.refsRevision += 1
      if (service.rowIndexFor(key) < 0) service.finishClose(key, "closed")
    })
    var queued = false
    var refresh = function() {
      if (!queued) return
      queued = false
      if (reservation.refresh === refresh) reservation.refresh = null
      if (service.liveKeys[key] !== reservation || service.refs[key] !== notification) return
      service.handleNotification(notification)
    }
    var schedule = function() {
      if (queued || service.liveKeys[key] !== reservation || service.refs[key] !== notification) return
      queued = true
      reservation.refresh = refresh
      Qt.callLater(refresh)
    }
    var signals = [notification.summaryChanged, notification.bodyChanged,
                   notification.appNameChanged, notification.appIconChanged,
                   notification.imageChanged, notification.urgencyChanged,
                   notification.expireTimeoutChanged, notification.hintsChanged,
                   notification.actionsChanged]
    for (var i = 0; i < signals.length; i++) signals[i].connect(schedule)
  }

  function showRow(row) {
    var key = String(row.key || "")
    if (!reserveLive(key)) return
    var pending = liveKeys[key]
    pending.row = row
    pending.originalId = row.originalId || 0
    if (pending.held) {
      pending.held = false
      held = held.filter(function(heldKey) { return heldKey !== key })
    }
    if (pending.scheduled) return
    pending.scheduled = true
    Qt.callLater(function() {
      if (service.liveKeys[key] !== pending) return
      if (pending.refresh) pending.refresh()
      pending.scheduled = false
      if (service.liveKeys[key] !== pending || pending.held || !pending.row) return
      var row = pending.row
      pending.row = null
      var at = service.rowIndexFor(key)
      var snap = service.snapshot(), deckNow = service.deckHeight
      if (at >= 0) {
        if (service.leaving[key]) service.unmarkLeaving(key)
        Store.applyTo(toasts, at, row)
        service.retarget(snap, deckNow)
      } else {
        service.pinDeckDisplay()
        service.fresh[key] = true
        service.arriving = key
        toasts.insert(0, row)
        service.arriving = ""
        var landing = service.layout.placements[key]
        snap[key] = { y: (landing ? landing.y : 0) - service.travel,
                      scale: landing ? landing.scale : 1, opacity: 0,
                      height: landing ? landing.height : 0,
                      width: landing ? landing.width : service.notificationWidth }
        service.retarget(snap, deckNow, service.arriveDuration)
      }
    })
  }

  function release(key, reason) {
    var ref = refs[key]
    if (!ref) return
    delete refs[key]
    refsRevision += 1
    try {
      if (reason === "expired") ref.expire()
      else if (reason) ref.dismiss()
      else ref.tracked = false
    } catch (e) {}
  }

  // ------------------------------------------------------------- departure
  property var leaving: ({})

  function closeToast(key, reason, instant) { closeToasts([key], reason, instant) }

  function closeToasts(keys, reason, instant) {
    var next = {}, marked = false
    for (var k in leaving) next[k] = leaving[k]
    for (var i = 0; i < keys.length; i++) {
      var key = keys[i]
      if (next[key]) continue
      if (rowIndexFor(key) < 0) {
        finishClose(key, reason || "dismissed")
        continue
      }
      next[key] = reason || "dismissed"
      marked = true
    }
    if (!marked) return
    if (instant) {
      jumping = true
      leaving = next
      jumping = false
      land()
      Qt.callLater(finishLeaving)
      return
    }
    var snap = snapshot(), deckNow = deckHeight
    var staying = 0
    for (var r = 0; r < toasts.count; r++) if (!next[toasts.get(r).key]) staying++
    var gone = {}
    for (var d in departures) gone[d] = departures[d]
    for (var j = 0; j < keys.length; j++) {
      var from = snap[keys[j]], place = placements[keys[j]]
      if (!next[keys[j]] || gone[keys[j]] || !from) continue
      gone[keys[j]] = { y: from.y - travel, scale: from.scale, opacity: 0,
                        height: from.height, width: from.width,
                        z: 0, front: staying === 0, hidden: place ? place.hidden === true : true,
                        leaving: true, until: Date.now() + Style.duration(leaveDuration) }
    }
    departures = gone
    leaving = next
    retarget(snap, deckNow, leaveDuration)
    if (!departureDeadline.running) departureDeadline.start()
  }

  Timer {
    id: departureDeadline
    interval: Math.max(1, Style.duration(service.leaveDuration))
    onTriggered: service.finishDeparted(Date.now())
  }

  function finishDeparted(now) {
    var keys = Object.keys(departures), waiting = false
    for (var i = 0; i < keys.length; i++) {
      if (departures[keys[i]].until <= now) finishClose(keys[i], leaving[keys[i]])
      else waiting = true
    }
    if (waiting) departureDeadline.restart()
  }

  function finishLeaving() {
    var keys = Object.keys(leaving)
    for (var i = 0; i < keys.length; i++) finishClose(keys[i], leaving[keys[i]])
  }

  function unmarkLeaving(key) {
    var rest = {}, stay = {}
    for (var k in leaving) if (k !== key) rest[k] = leaving[k]
    for (var g in departures) if (g !== key) stay[g] = departures[g]
    leaving = rest
    departures = stay
  }

  function finishClose(key, reason) {
    unmarkLeaving(key)
    var at = rowIndexFor(key)
    var skipHist = liveKeys[key] ? liveKeys[key].skipHistory === true : false
    if (!liveKeys[key]) return
    releaseLive(key)
    release(key, reason)
    if (at >= 0) toasts.remove(at)
    delete heights[key]
    delete widths[key]
    delete fresh[key]
    if (key.indexOf("placeholder") !== 0) {
      if (skipHist) storeDrop(key)
      else storeClose(key, reason)
    }
    layoutRevision += 1
  }

  function clearAll(reason, instant) {
    var keys = Object.keys(liveKeys)
    closeToasts(keys, reason, instant)
    return keys.length
  }

  // History panel actions.
  function removeHistoryEntry(key) {
    var target = String(key || "")
    if (!target) return
    if (liveKeys[target]) {
      liveKeys[target].skipHistory = true
      closeToast(target, "dismissed", true)
    }
    storeDrop(target)
    var next = Store.dropHistory(historyEntries, target)
    if (next.length !== historyEntries.length) {
      historyEntries = next
      saveSoon("history")
    }
    historyRevision += 1
  }

  function clearHistory() {
    var keys = Object.keys(liveKeys)
    for (var i = 0; i < keys.length; i++) {
      if (liveKeys[keys[i]]) liveKeys[keys[i]].skipHistory = true
    }
    closeToasts(keys, "dismissed", true)
    liveEntries = []
    historyEntries = []
    unreadCount = 0
    saveSoon("live")
    saveSoon("history")
    historyRevision += 1
  }

  function activateHistoryEntry(entry) {
    if (!entry) return
    raiseUntil = 0
    var argv = Security.parseExecArgv(entry.execArgv || "")
    if (argv) {
      Util.execArgv(argv)
      return
    }
    var win = windowForPid(entry.senderPid) || windowForSource(entry.source)
    if (win) focusWindow(win)
    else if (Markup.hostname(entry.source))
      Security.openExternalUrl("https://" + Markup.hostname(entry.source) + "/")
    else if (String(entry.link || ""))
      Security.openExternalUrl(String(entry.link))
    else if (String(entry.app || "") && entry.app !== "notify-send" && entry.app !== "omarchy-action")
      Util.execArgv(["omarchy-hyprland-focus-app", String(entry.app)])
  }

  function newestLive() {
    for (var i = 0; i < toasts.count; i++) {
      var key = String(toasts.get(i).key)
      if (!leaving[key]) return key
    }
    return ""
  }

  function dismissNewest(instant) {
    var key = newestLive()
    if (!key) return false
    closeToast(key, "dismissed", instant)
    return true
  }

  function dismissBySummary(summary) {
    var needle = String(summary || "")
    if (!needle) return false
    var seen = Object.create(null)
    var keys = []
    for (var i = 0; i < toasts.count; i++) {
      var row = toasts.get(i)
      if (String(row.summary || "").indexOf(needle) !== -1) {
        var key = String(row.key)
        seen[key] = true
        keys.push(key)
      }
    }
    for (var liveKey in liveKeys) {
      if (seen[liveKey]) continue
      var pending = liveKeys[liveKey]
      if (pending && pending.row && String(pending.row.summary || "").indexOf(needle) !== -1) {
        seen[liveKey] = true
        keys.push(liveKey)
      }
    }
    if (!keys.length) return false
    for (var m = 0; m < keys.length; m++)
      if (liveKeys[keys[m]]) liveKeys[keys[m]].row = null
    closeToasts(keys, "dismissed")
    return true
  }

  function actOnNewest() {
    var key = newestLive()
    if (!key) return false
    var deeds = deedsFor(key).length
    var click = clickable(key)
    if (deeds + (click ? 1 : 0) > 1) startKeyboard(key)
    else if (click) activate(key, true)
    else if (deeds) runDeed(key, 0)
    else closeToast(key, "dismissed", true)
    return true
  }

  function clickable(key) {
    var at = rowIndexFor(key)
    if (at < 0) return false
    var row = toasts.get(at)
    if (Security.parseExecArgv(row.execArgv)) return true
    var ref = refs[key]
    var actions = (ref && ref.actions) || []
    for (var i = 0; i < Math.min(actions.length, Security.MAX_ACTIONS); i++)
      if (String(actions[i].identifier) === "default") return true
    return !!(windowForPid(row.senderPid) || Markup.hostname(row.source) || String(row.link || ""))
  }

  function actionsOf(key, revision) { return senderActions(refs[key]) }

  function senderActions(ref) {
    var out = []
    if (!ref || !ref.actions) return out
    for (var i = 0; i < Math.min(ref.actions.length, Security.MAX_ACTIONS); i++) {
      var a = ref.actions[i]
      var identifier = String(a.identifier || "")
      if (identifier.length > Security.MAX_ACTION_ID || !identifier) continue
      if (identifier === "default") continue
      var label = Security.bounded(String(a.text || identifier), Security.MAX_ACTION_LABEL)
      if (/^settings$/i.test(label) || /^settings$/i.test(identifier)) continue
      out.push({ id: identifier, text: label })
    }
    return out
  }

  function invokeAction(key, identifier) {
    if (typeof identifier !== "string" || identifier.length > Security.MAX_ACTION_ID) return
    invokeSenderAction(key, identifier)
    closeToast(key, "activated")
  }

  function runExecAction(key, index) {
    var at = rowIndexFor(key)
    var actions = Security.parseExecActions(at >= 0 ? toasts.get(at).execActions : "")
    if (!actions || index < 0 || index >= actions.length) return
    raiseUntil = 0
    Util.execArgv(actions[index].argv)
    closeToast(key, "activated")
  }

  function invokeSenderAction(key, identifier) {
    var ref = refs[key]
    if (!ref || !ref.actions) return false
    for (var i = 0; i < Math.min(ref.actions.length, Security.MAX_ACTIONS); i++) {
      if (String(ref.actions[i].identifier) === identifier) {
        try { ref.actions[i].invoke() } catch (e) { return false }
        var at = rowIndexFor(key)
        var row = at >= 0 ? toasts.get(at) : {}
        raiseFor = { pid: Number(row.senderPid || 0), source: String(row.source || ""), app: String(row.app || "") }
        raiseUntil = Date.now() + 3000
        return true
      }
    }
    return false
  }

  property double raiseUntil: 0
  property var raiseFor: null

  function raiseUrgent(address) {
    if (Date.now() > raiseUntil || !raiseFor) return
    var want = "0x" + address
    var pid = raiseFor.pid
    var own = windowsForSource(raiseFor.source).concat(windowsForSource(raiseFor.app))
    if (pid) own = own.concat(openWindows().filter(function(w) { return w.pid === pid }))
    for (var i = 0; i < own.length; i++) {
      if (own[i].address !== want) continue
      raiseUntil = 0
      focusWindow(own[i])
      return
    }
  }

  // ------------------------------------------------------- source routing
  function wordIn(text, word) {
    var at = text.indexOf(word)
    while (at >= 0) {
      var before = at === 0 ? "" : text.charAt(at - 1)
      var after = text.charAt(at + word.length)
      if (!/[a-z0-9]/.test(before) && !/[a-z0-9]/.test(after)) return true
      at = text.indexOf(word, at + 1)
    }
    return false
  }

  function openWindows() {
    var list = Hyprland.toplevels ? Hyprland.toplevels.values : []
    var out = []
    for (var i = 0; i < list.length; i++) {
      var ipc = list[i].lastIpcObject
      var wmClass = String((ipc && ipc["class"]) || "")
      if (wmClass) out.push({ wmClass: wmClass,
                              title: String((ipc && ipc.title) || ""),
                              address: String((ipc && ipc.address) || ""),
                              pid: Number((ipc && ipc.pid) || 0),
                              focusOrder: Number(ipc && ipc.focusHistoryID !== undefined
                                                 ? ipc.focusHistoryID : 9999) })
    }
    return out
  }

  readonly property var browserClasses: /^(chrome|chromium|firefox|zen|brave|edge|vivaldi|helium)/
  readonly property var browserSuffix:
    /\s*[-–—|]\s*(google chrome|chromium|mozilla firefox|firefox|zen browser|brave origin|brave|microsoft edge|vivaldi|helium)\s*$/
  readonly property var genericLabels: ({ www: 1, app: 1, web: 1, my: 1, m: 1,
                                          mail: 1, com: 1, org: 1, net: 1,
                                          io: 1, co: 1, dev: 1, ai: 1, so: 1,
                                          site: 1, uk: 1 })

  function brandsOf(host) {
    var labels = String(host || "").toLowerCase().split(".")
    var out = []
    for (var i = 0; i < labels.length; i++) {
      if (labels[i].length >= 4 && !genericLabels[labels[i]]) { out.push(labels[i]); break }
    }
    var registered = labels.length >= 2 ? labels[labels.length - 2] : ""
    if (registered.length >= 4 && !genericLabels[registered] && out.indexOf(registered) < 0)
      out.push(registered)
    return out
  }

  function windowForPid(pid) {
    var want = Number(pid || 0)
    if (!want) return null
    var windows = openWindows()
    for (var i = 0; i < windows.length; i++)
      if (windows[i].pid === want) return windows[i]
    return null
  }

  function mostRecent(candidates) {
    if (!candidates.length) return null
    var best = candidates[0]
    for (var i = 1; i < candidates.length; i++)
      if (candidates[i].focusOrder < best.focusOrder) best = candidates[i]
    return best
  }

  function windowForSource(source) { return mostRecent(windowsForSource(source)) }

  function windowsForSource(source) {
    var name = String(source || "").toLowerCase()
    if (!name) return []
    var windows = openWindows()
    var i
    var found = []
    if (name.indexOf(".") > 0) {
      for (i = 0; i < windows.length; i++)
        if (windows[i].wmClass.toLowerCase().indexOf(name) >= 0) found.push(windows[i])
      if (found.length) return found

      var brands = brandsOf(name)
      for (var b = 0; b < brands.length; b++) {
        found = []
        for (i = 0; i < windows.length; i++) {
          if (!browserClasses.test(windows[i].wmClass.toLowerCase())) continue
          var title = windows[i].title.toLowerCase().replace(browserSuffix, "")
          if (wordIn(title, brands[b])) found.push(windows[i])
        }
        if (found.length) return found
      }
      return []
    }

    var slug = name.replace(/[^a-z0-9]+/g, "")
    if (slug.length < 4) return []
    var words = name.split(/[^a-z0-9]+/).filter(function(w) { return w })
    var tail = words.length > 1 ? "." + words.join(".") : ""
    found = []
    for (i = 0; i < windows.length; i++) {
      var lower = windows[i].wmClass.toLowerCase()
      if (lower === slug) { found.push(windows[i]); continue }
      var dotted = "." + lower.replace(/[^a-z0-9]+/g, ".")
      if (tail && dotted.slice(-tail.length) === tail) { found.push(windows[i]); continue }
      if (lower.indexOf("chrome-") !== 0) continue
      var labels = lower.substring(7).split("__")[0].split(".")
      for (var l = 0; l < labels.length; l++)
        if (labels[l] === slug) { found.push(windows[i]); break }
    }
    return found
  }

  function focusWindow(win) {
    if (!win) return
    if (!/^0x[0-9a-f]+$/i.test(String(win.address || ""))) return
    Hyprland.dispatch('hl.dsp.focus({window = hl.get_window("address:' + win.address + '")})')
  }

  function activate(key, instant) {
    raiseUntil = 0
    var at = rowIndexFor(key)
    var row = at >= 0 ? toasts.get(at) : null
    var argv = Security.parseExecArgv(row ? row.execArgv : "")
    if (argv) {
      Util.execArgv(argv)
      closeToast(key, "activated", instant)
      return
    }

    var handled = invokeSenderAction(key, "default")
    if (!handled && row) {
      var win = windowForPid(row.senderPid) || windowForSource(row.source)
      if (win) focusWindow(win)
      else if (Markup.hostname(row.source))
        Security.openExternalUrl("https://" + Markup.hostname(row.source) + "/")
      else if (String(row.link || "")) Security.openExternalUrl(String(row.link))
      else if (String(row.app || "") && row.app !== "notify-send" && row.app !== "omarchy-action")
        Util.execArgv(["omarchy-hyprland-focus-app", String(row.app)])
    }
    closeToast(key, "activated", instant)
  }

  // -------------------------------------------------------------- codes
  Process { id: clipProc; running: false }

  function runClip(args) {
    clipProc.running = false
    clipProc.command = args
    clipProc.running = true
  }

  property string secretHeld: ""

  function copySecret(text) {
    var value = String(text || "")
    if (!value || value.length > 64) return
    runClip(["wl-copy", "--sensitive", "--", value])
    secretHeld = value
    secretLife.restart()
  }

  Timer {
    id: secretLife
    interval: 60000
    onTriggered: clipReader.running = true
  }

  Process {
    id: clipReader
    running: false
    command: ["wl-paste", "--no-newline"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (String(text) === service.secretHeld && service.secretHeld)
          service.runClip(["wl-copy", "--clear"])
        service.secretHeld = ""
      }
    }
  }

  function copyCode(value, key) {
    var at = rowIndexFor(String(key || ""))
    var codes = at >= 0 ? String(toasts.get(at).codes) : ""
    if (at < 0 || codes.split(" ").indexOf(String(value)) < 0) return
    copySecret(value)
    if (codes.indexOf(" ") <= 0) codeTaken.keys = codeTaken.keys.concat([String(key)])
  }

  Timer {
    id: codeTaken
    property var keys: []
    interval: 900
    repeat: true
    running: keys.length > 0
    onTriggered: {
      var pending = keys
      keys = []
      for (var i = 0; i < pending.length; i++) service.closeToast(pending[i], "activated")
    }
  }

  // ------------------------------------------------------------- store
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/notifications"
  property bool storeReady: false
  property bool liveLoaded: false
  property bool historyLoaded: false
  property bool quietLoaded: false
  property var liveEntries: []
  property var historyEntries: []
  property var unsaved: ({})

  function storePut(row) {
    if (row.transient) {
      storeDrop(row.key)
      return
    }
    liveEntries = Store.putLive(liveEntries, Store.persistable(row))
    historyRevision += 1
    saveSoon("live")
  }

  function storeClose(key, reason) {
    var entry = Store.liveEntry(liveEntries, key)
    if (!entry) return
    storeDrop(key)
    storeRecord(entry, reason)
  }

  function storeDrop(key) {
    if (!Store.liveEntry(liveEntries, key)) return
    liveEntries = Store.dropLive(liveEntries, key)
    historyRevision += 1
    saveSoon("live")
  }

  function storeRecord(row, reason) {
    var now = Date.now() / 1000
    historyEntries = Store.addHistory(historyEntries, Store.closedEntry(row, reason, now), now)
    historyRevision += 1
    saveSoon("history")
  }

  function currentHistory() {
    var kept = Store.retain(historyEntries, Date.now() / 1000)
    if (kept.length !== historyEntries.length) {
      historyEntries = kept
      historyRevision += 1
      saveSoon("history")
    }
    return kept
  }

  function saveSoon(file) {
    unsaved[file] = true
    if (!saveTimer.running) saveTimer.start()
  }

  Timer {
    id: saveTimer
    interval: 250
    onTriggered: service.flushStore()
  }

  function flushStore() {
    if (unsaved.live && liveLoaded) {
      delete unsaved.live
      liveFile.setText(Store.serialise(liveEntries))
    }
    if (unsaved.history && historyLoaded) {
      delete unsaved.history
      historyFile.setText(Store.serialise(historyEntries))
    }
    if (unsaved.quiet && quietLoaded) {
      delete unsaved.quiet
      quietFile.setText(Store.serialiseQuiet({ dnd: doNotDisturb }))
    }
  }

  function loadLive(text) {
    if (liveLoaded) return
    var stored = Store.parseLive(text)
    liveLoaded = true
    restoreRows(stored, false)
    liveEntries = Store.mergeLive(stored.filter(function(entry) { return !!service.liveKeys[entry.key] }), liveEntries)
    historyRevision += 1
    if (unsaved.live || Store.serialise(liveEntries) !== String(text)) saveSoon("live")
  }

  function loadHistory(text) {
    if (historyLoaded) return
    historyEntries = Store.retain(historyEntries.concat(Store.parseHistory(text)), Date.now() / 1000)
    historyLoaded = true
    historyRevision += 1
    if (unsaved.history || Store.serialise(historyEntries) !== String(text)) saveSoon("history")
  }

  function loadQuiet(text) {
    if (quietLoaded) return
    applyQuiet(Store.parseQuiet(text))
  }

  function applyQuiet(read) {
    if (quietLoaded) return
    if (read) doNotDisturb = read.dnd
    quietLoaded = true
    if (unsaved.quiet) saveSoon("quiet")
  }

  FileView {
    id: liveFile
    path: service.storeReady ? service.stateDir + "/live.json" : ""
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadLive(text())
    onLoadFailed: service.loadLive("")
  }

  FileView {
    id: historyFile
    path: service.storeReady ? service.stateDir + "/history.json" : ""
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadHistory(text())
    onLoadFailed: service.loadHistory("")
  }

  FileView {
    id: quietFile
    path: service.storeReady ? service.stateDir + "/quiet.json" : ""
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadQuiet(text())
    onLoadFailed: service.loadQuiet("")
  }

  Process {
    id: storePrepare
    command: ["bash", "-c",
      "umask 077\n" +
      "dir=$1\n" +
      "mkdir -p -- \"$dir\" && chmod 700 -- \"$dir\" || exit 1\n" +
      "for name in live.json history.json quiet.json; do\n" +
      "  file=$dir/$name\n" +
      "  if [[ -L $file ]]; then rm -f -- \"$file\"; fi\n" +
      "  if [[ -f $file ]]; then chmod 600 -- \"$file\"; elif [[ ! -e $file ]]; then : >\"$file\"; fi\n" +
      "done\n",
      "compact-notifications-state", service.stateDir]
    onExited: function(code) { service.storeReady = code === 0 }
  }

  Component.onCompleted: storePrepare.running = true
  Component.onDestruction: flushStore()

  function restoreRows(rows, replay) {
    for (var i = replay ? rows.length - 1 : 0;
         replay ? i >= 0 : i < rows.length; i += replay ? -1 : 1) {
      var row = Store.restored(rows[i])
      if (!row) continue
      if (liveKeys[row.key]) {
        if (!replay) continue
        row.key = nextKey()
        row.groupKey = Markup.regroup(row)
      }
      if (!reserveLive(row.key)) break
      showRow(row)
    }
  }

  // ------------------------------------------------------------- server
  NotificationServer {
    id: server
    keepOnReload: false
    imageSupported: true
    actionsSupported: true
    bodyMarkupSupported: true
    bodyHyperlinksSupported: true
    persistenceSupported: true

    onNotification: function(notification) { service.handleNotification(notification) }
  }

  // ------------------------------------------------------------- history replay
  readonly property int replayCount: 6

  function replayHistory() {
    var rows = currentHistory().slice(0, replayCount)
    if (rows.length === 0) showPlaceholder(strings.t("toast.noneRecent"))
    else restoreRows(rows, true)
  }

  function showPlaceholder(summary) {
    var key = "placeholder" + nextKey()
    if (!reserveLive(key)) return
    var row = Store.normalise({ key: key, app: "omarchy-action", summary: summary, glyph: "\u{f009a}",
                                urgency: NotificationUrgency.Low, ts: Date.now() / 1000 })
    row.duration = defaultDuration
    row.restored = true
    showRow(row)
  }

  // ------------------------------------------------------------- IPC
  function runShortcut(method) {
    if (typeof ipcHandler[method] !== "function") return false
    ipcHandler[method]()
    return true
  }

  ShellIpc {
    id: ipcHandler
    target: "notifications"

    function ping(): string { return "ok" }
    function isDnd(): string { return service.doNotDisturb ? "on" : "off" }

    function toggleDnd(): string {
      service.setDoNotDisturb(!service.doNotDisturb)
      return isDnd()
    }

    function setDnd(value: string): string {
      var v = String(value || "").toLowerCase()
      service.setDoNotDisturb(v === "true" || v === "1" || v === "on" || v === "yes")
      return isDnd()
    }

    function act(): string { return service.actOnNewest() ? "ok" : "none" }
    function dismissOne(): string { return service.dismissNewest(true) ? "ok" : "none" }
    function dismissAll(): string { service.clearAll("dismissed", true); return "ok" }

    function invokeLast(): string {
      var key = service.newestLive()
      if (!key) return "none"
      service.activate(key, true)
      return "ok"
    }

    function invokeAction(n: int): string {
      var key = service.newestLive()
      if (!key) return "none"
      return service.runDeed(key, n - 1) ? "ok" : "none"
    }

    function keyboard(): string {
      if (service.keyboardMode) { service.stopKeyboard(); return "off" }
      return service.startKeyboard() ? "on" : "none"
    }

    function showHistory(): string { service.replayHistory(); return "ok" }

    function dismiss(summary: string): string {
      return service.dismissBySummary(summary) ? "ok" : "none"
    }

    function count(): string { return String(toasts.count) }

    function expand(): string {
      if (service.expanded) {
        service.commit(function() {
          service.expanded = false; service.openDeck = ""; service.hoverKey = ""
        })
      } else if (toasts.count > 0) {
        var front = toasts.get(0)
        service.pointerEntered(Layout.groupKeyFor(front))
        service.hoverKey = String(front.key)
      } else {
        service.pointerEntered(undefined)
      }
      return service.expanded ? "expanded" : "collapsed"
    }

    function probe(): string {
      return JSON.stringify({ toasts: toasts.count,
        history: service.recentNotifications.length,
        unread: service.unreadCount,
        doNotDisturb: service.doNotDisturb, expanded: service.expanded,
        keyboardMode: service.keyboardMode, keyboardKey: service.keyboardKey,
        displays: service.displayNames, focusedDisplay: service.focusedDisplayName,
        targetDisplay: service.targetDisplayName,
        notificationDisplays: service.displayNames.filter(function(name) { return service.showsOn(name) }),
        surfaces: service.surfaceStates() })
    }
  }

  // ------------------------------------------------------------- surface
  Variants {
    id: surfaceVariants
    model: Quickshell.screens

    PanelWindow {
      id: surface
      required property var modelData
      screen: modelData
      readonly property bool showingNotifications: service.showsOn(String(modelData.name))
      readonly property var margins: service.marginsFor(String(modelData.name))
      readonly property int maxCardWidth: Math.min(service.maxNotificationWidth,
          Math.max(service.notificationWidth, Math.round(screen.width * 0.4)))
      readonly property bool stepAside: service.fullscreenOn(String(modelData.name))
      readonly property bool hasSomethingToShow: showingNotifications && toasts.count > 0
      visible: !stepAside || hasSomethingToShow
      color: "transparent"

      WlrLayershell.namespace: "omarchy-notifications"
      WlrLayershell.layer: WlrLayer.Overlay
      readonly property bool takesKeyboard: service.keyboardMode && service.targetDisplayName === String(modelData.name)
      WlrLayershell.keyboardFocus: takesKeyboard ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore

      anchors { top: true; bottom: true; right: true }
      implicitWidth: clipper.width + Style.space(10)

      mask: Region { item: surface.showingNotifications ? deck : null }

      Item {
        focus: surface.takesKeyboard
        Keys.onPressed: function(event) {
          event.accepted = service.keyboardPressed(event.key, event.text)
        }
      }

      Item {
        id: clipper
        visible: surface.showingNotifications
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: surface.margins.top
        readonly property int motionInset: Style.spacing.sm
        width: surface.maxCardWidth + motionInset + surface.margins.right
        height: deck.y + deck.height + motionInset
        clip: true

        Item {
          id: deck
          anchors.right: parent.right
          anchors.rightMargin: surface.margins.right
          width: service.layout.width
          height: service.deckHeight

          MouseArea {
            id: hoverArea
            z: 5000
            anchors.fill: parent
            anchors.margins: -Style.space(4)
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
            propagateComposedEvents: true
            cursorShape: containsMouse && !service.keyboardMode && service.hoverKey !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor

            function hoverAt(x, y) {
              service.hoverX = x
              service.hoverY = y
              var places = service.placements
              var found = ""
              for (var key in places) {
                var pl = places[key]
                if (pl.hidden || pl.leaving) continue
                var h = pl.height || Style.space(52)
                var w = pl.width || service.notificationWidth
                var left = deck.width - w
                if (x >= left && x <= deck.width && y >= pl.y && y <= pl.y + h) { found = key; break }
              }
              service.hoverKey = found
            }

            Connections {
              target: service
              function onSettled() {
                Qt.callLater(function() {
                  if (hoverArea.containsMouse)
                    hoverArea.hoverAt(hoverArea.mouseX, hoverArea.mouseY)
                })
              }
            }

            onContainsMouseChanged: {
              service.pointerIn = containsMouse
              if (containsMouse) {
                service.pointerEntered(undefined)
                hoverAt(mouseX, mouseY)
              } else {
                service.hoverKey = ""
                service.pointerLeft()
              }
            }
            onPositionChanged: function(mouse) {
              hoverAt(mouse.x, mouse.y)

              var decks = service.layout.decks
              for (var i = 0; i < decks.length; i++) {
                var first = decks[i].rows[0]
                var place = service.layout.placements[first.key]
                if (!place) continue
                var top = place.y
                var bottom = top + (service.heights[first.key] || Style.space(52))
                var left = deck.width - (place.width || service.notificationWidth)
                if (mouse.x >= left - Style.space(6) && mouse.y >= top - Style.space(6) && mouse.y <= bottom + Style.space(6)) {
                  if (service.keyboardMode && decks[i].key !== service.openDeck) service.stopKeyboard()
                  service.pointerEntered(decks[i].key)
                  return
                }
              }
            }
          }

          Repeater {
            model: toasts

            Toast {
              id: toastCard
              required property var model
              row: model
              scene: service
              x: deck.width - width
              baseWidth: service.notificationWidth
              maxWidth: surface.maxCardWidth
              place: service.placements[model.key]
                     || ({ y: 0, scale: 1, opacity: 0, z: 1, front: false, hidden: true })
              hovered: service.keyboardMode ? service.keyboardKey === model.key : service.hoverKey === model.key
              selected: service.keyboardMode && service.keyboardKey === model.key
              actions: service.actionsOf(model.key, service.refsRevision)
              hoverX: service.hoverX
              hoverY: service.hoverY
              onActionInvoked: function(identifier) { service.stopKeyboard(); service.invokeAction(model.key, identifier) }
              onExecInvoked: function(index) { service.stopKeyboard(); service.runExecAction(model.key, index) }
              onCodeCopied: function(code) { service.stopKeyboard(); service.copyCode(code, model.key) }
              onLinkOpened: service.stopKeyboard()
              now: service.nowTick
              expanded: service.expanded
                        && service.openDeck === Layout.groupKeyFor(model)
              sole: toasts.count === 1
              paused: service.expanded

              drawnWidth: service.at(model.key, "width") || targetWidth
              drawnHeight: service.at(model.key, "height")
              onTargetWidthChanged: if (surface.showingNotifications) service.noteSize(model.key, targetWidth, targetHeight)
              onTargetHeightChanged: if (surface.showingNotifications) service.noteSize(model.key, targetWidth, targetHeight)
              Component.onCompleted: if (surface.showingNotifications) service.noteSize(model.key, targetWidth, targetHeight)

              Connections {
                target: surface
                function onShowingNotificationsChanged() {
                  if (surface.showingNotifications)
                    service.noteSize(toastCard.model.key, toastCard.targetWidth, toastCard.targetHeight)
                }
              }

              onExpired: service.closeToast(model.key, "expired")
              onActivated: { service.stopKeyboard(); service.activate(model.key) }
              onDismissed: { service.stopKeyboard(); service.closeToast(model.key, "dismissed") }
            }
          }
        }
      }
    }
  }
}
