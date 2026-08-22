import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.Commons
import qs.Ui
import "LabelGenerator.js" as Labels

Item {
  id: root

  // Injected by the Omarchy shell when the plugin is loaded.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null

  property bool opened: false
  property var gridRect: null          // {x, y, w, h} monitor rect being gridded
  // parent rects of zoomed levels (one entry per level).
  // ponytail: never push/pop this in place — QML var properties only notify
  // bindings on reassignment, so always assign a new array (see zoomIn/zoomOut).
  property var gridStack: []
  property string typeBuffer: ""       // label typeahead buffer (two-letter labels, e.g. AQ)
  property string zoomBuffer: ""       // shift+letter zoom typeahead buffer
  property var levelDims: [{ cols: 8, rows: 8, labelSize: Style.font.heading }, { cols: 4, rows: 4, labelSize: Math.round(Style.font.heading * 1.5) }, { cols: 2, rows: 2, labelSize: Math.round(Style.font.heading * 2) }]  // per-level grid dims + label font size
  property var levelLabels: Labels.defaultLabels  // per-level label arrays (parallel to levelDims)
  readonly property int maxDepth: root.levelDims.length - 1
  property var curDims: root.levelDims[0]   // dims of the currently shown level (tracked for bindings)
  property var curLabels: root.levelLabels[Math.min(root.gridStack.length, Math.max(0, root.levelLabels.length - 1))]  // labels of the shown level
  property int maxLabelLen: 2
  property int gridSelected: 0
  property bool hasYdotool: false

  // ---- ydotool presence (binary + daemon socket) ----
  Process {
    id: ydotoolCheck
    command: ["sh", "-c", "command -v ydotool >/dev/null 2>&1 && test -S \"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/.ydotool_socket\" && echo yes || echo no"]
    stdout: SplitParser {
      onRead: function (line) {
        if (String(line).trim() === "yes") root.hasYdotool = true
      }
    }
  }
  Component.onCompleted: ydotoolCheck.running = true

  // ---- lifecycle ----
  function open(payloadJson) {
    root.opened = true
    root.gridStack = []
    root.typeBuffer = ""
    root.zoomBuffer = ""
    root.hasYdotool = false   // fresh check each open — the check only ever set true before
    ydotoolCheck.running = true
    configLoader.running = true   // applies config, then builds the grid (onStreamFinished)
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

  function close() { root.opened = false }

  function dismiss() {
    root.opened = false
    root.shell.hide(root.manifest.id)
  }

  function toggle() { root.opened ? root.dismiss() : root.open("{}") }

  // debug via: omarchy-shell shell call <id> debugState
  function debugState() {
    return "opened=" + root.opened
      + " gridRect=" + (root.gridRect ? JSON.stringify(root.gridRect) : "null")
      + " dims=" + JSON.stringify(root.levelDims)
      + " labels=" + (root.curLabels ? JSON.stringify(root.curLabels.slice(0, 8)) : "none")
      + " depth=" + root.gridStack.length
  }

  // ---- per-user config (grid dims), re-read on every open so edits apply live ----
  property var config: ({})
  Process {
    id: configLoader
    // ponytail: cap the read at 1 MiB so a huge/broken config can't bloat the shell;
    // truncated JSON fails parse and falls back to defaults below.
    command: ["sh", "-c", "f=\"$HOME/.config/omarchy/plugins/io.github.grzeskobyte.omagrid/config.json\"; [ -f \"$f\" ] && head -c 1048576 \"$f\" || echo '{}'"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyConfig(String(text))
    }
  }

  function applyConfig(raw) {
    try { root.config = JSON.parse(raw) } catch (e) { root.config = {} }
    var levels = root.config.levels
    var dims = [], labels = []
    // ponytail: caps below bound every config-driven allocation: 5 levels max
    // (default is 3), 676 cells/level, labels <= 8 chars, labelSize <= 200px.
    var ok = Array.isArray(levels) && levels.length >= 1 && levels.length <= 5
    if (ok) {
      for (var i = 0; i < levels.length; i++) {
        var lvl = levels[i] || {}
        var c = Number(lvl.cols), r = Number(lvl.rows)
        if (!(c >= 1 && r >= 1 && c === Math.floor(c) && r === Math.floor(r) && c * r <= 676)) { ok = false; break }
        var ls = Number(lvl.labelSize); ls = ls > 0 ? Math.min(ls, 200) : Style.font.heading
        var explicit = Array.isArray(lvl.labels) && lvl.labels.length === c * r
        if (explicit) {
          for (var li = 0; li < lvl.labels.length; li++)
            if (String(lvl.labels[li]).length > 8) { ok = false; break }
          if (!ok) break
        }
        dims.push({ cols: c, rows: r, labelSize: ls, colW: root.weights(c, lvl.colWeights), rowW: root.weights(r, lvl.rowWeights) })
        // Per level: explicit labels, or single-letter (A–Z), or two-letter row+col combos.
        labels.push(explicit
          ? lvl.labels.map(String)
          : lvl.singleLetter === true && c * r <= 26
              ? Labels.single(c * r)
              : Labels.generate(c, r, root.config.rowLetters, root.config.colLetters))
      }
    }
    if (ok) {
      root.levelDims = dims
      root.levelLabels = labels
      root.maxLabelLen = 2
      for (var j = 0; j < labels.length; j++)
        for (var k = 0; k < labels[j].length; k++)
          root.maxLabelLen = Math.max(root.maxLabelLen, labels[j][k].length)
    }
    root.gridRetryCount = 0
    root.openScreenGrid()
    if (!root.gridRect) gridRetryTimer.restart()  // Hyprland data may still be populating
  }

  // ---- grid ----
  property int gridRetryCount: 0

  Timer {
    id: gridRetryTimer
    interval: 200
    onTriggered: {
      root.gridRetryCount++
      if (root.gridRetryCount > 15) return  // give up after ~3s
      root.openScreenGrid()
      if (!root.gridRect) gridRetryTimer.restart()
    }
  }
  function openScreenGrid() {
    var m = Hyprland.focusedMonitor
    if (!m) {
      // fall back to the first known monitor
      var ms = Hyprland.monitors.values
      m = ms.length > 0 ? ms[0] : null
    }
    if (!m) return
    // Hyprland reports PHYSICAL geometry; the overlay/panel space is LOGICAL.
    var s = (m.scale && m.scale > 0) ? m.scale : 1
    root.gridRect = { x: m.x, y: m.y, w: m.width / s, h: m.height / s }
    root.curDims = root.levelDims[0]
    root.gridSelected = 0
  }

  // label typeahead: click once the buffer uniquely names a cell (labels are two letters)
  function resolveLabel(buf) {
    var count = root.curLabels.length
    var exact = -1, prefixes = 0
    for (var i = 0; i < count; i++) {
      var lbl = root.curLabels[i]
      if (lbl === buf) exact = i
      if (lbl.indexOf(buf) === 0) prefixes++
    }
    return (exact >= 0 && prefixes === 1) ? exact : -1
  }

  // per-level column/row weight arrays (all 1s when unset). Sum is normalized
  // to the rect, so e.g. colWeights [1,2,1] makes the middle column twice as wide.
  // ponytail: clamp each weight to 1000 so huge values can't overflow the sum to
  // Infinity and produce NaN geometry (only ratios matter, so legit configs are unaffected).
  function weights(len, arr) {
    var w = []
    for (var i = 0; i < len; i++) {
      var v = (arr && i < arr.length) ? Number(arr[i]) : 0
      w.push(v > 0 ? Math.min(v, 1000) : 1)
    }
    return w
  }

  // pixel rect of cell idx in the current grid, honoring colWeights/rowWeights.
  function cellRect(idx) {
    var d = root.curDims
    var col = idx % d.cols, row = Math.floor(idx / d.cols)
    var cw = d.colW, rw = d.rowW
    if (!cw || cw.length !== d.cols) cw = root.weights(d.cols, null)
    if (!rw || rw.length !== d.rows) rw = root.weights(d.rows, null)
    var csum = 0, rsum = 0, xo = 0, yo = 0, i
    for (i = 0; i < d.cols; i++) csum += cw[i]
    for (i = 0; i < d.rows; i++) rsum += rw[i]
    for (i = 0; i < col; i++) xo += cw[i]
    for (i = 0; i < row; i++) yo += rw[i]
    return {
      x: root.gridRect.x + root.gridRect.w * xo / csum,
      y: root.gridRect.y + root.gridRect.h * yo / rsum,
      w: root.gridRect.w * cw[col] / csum,
      h: root.gridRect.h * rw[row] / rsum
    }
  }

  // zoom one level deeper: subdivide the selected cell into a fresh grid.
  function zoomIn(idx) {
    var cols = root.curDims.cols, rows = root.curDims.rows
    if (idx < 0 || idx >= cols * rows) return
    if (root.gridStack.length >= root.maxDepth) return  // deepest level reached; clicks instead
    root.gridStack = root.gridStack.concat([root.gridRect])
    root.gridRect = root.cellRect(idx)
    root.curDims = root.levelDims[root.gridStack.length]
    root.gridSelected = 0
  }

  function zoomOut() {
    if (root.gridStack.length > 0) {
      root.gridRect = root.gridStack[root.gridStack.length - 1]
      root.gridStack = root.gridStack.slice(0, -1)
      root.curDims = root.levelDims[root.gridStack.length]
      root.gridSelected = 0
    }
  }

  function gridClickIndex(idx) {
    if (!root.gridRect || !root.hasYdotool) return
    var r = root.cellRect(idx)
    var cx = r.x + r.w / 2
    var cy = r.y + r.h / 2
    root.dismiss()
    // ponytail: ydotoold's abs-device max = logical/2 on this setup (measured via
    // hyprctl cursorpos: dev 500,300 -> cursor 1000,600). Adjust divisor if geometry changes.
    Quickshell.execDetached(["sh", "-c",
      "ydotool mousemove --absolute -x " + Math.round(cx / 2) + " -y " + Math.round(cy / 2) + " && ydotool click 0xC0"])
  }

  function moveGrid(dCol, dRow) {
    var cols = root.curDims.cols
    var rows = root.curDims.rows
    var c = root.gridSelected % cols
    var r = Math.floor(root.gridSelected / cols)
    c = Math.max(0, Math.min(cols - 1, c + dCol))
    r = Math.max(0, Math.min(rows - 1, r + dRow))
    root.gridSelected = r * cols + c
  }

  // ---- overlay window ----
  PanelWindow {
    id: panel
    visible: root.opened
    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }
    color: "transparent"
    WlrLayershell.namespace: "io.github.grzeskobyte.omagrid"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    // scrim (click outside the grid to dismiss)
    Rectangle {
      anchors.fill: parent
      color: Color.menu.scrim
      MouseArea {
        anchors.fill: parent
        onClicked: root.dismiss()
      }
    }

    // ---- grid overlay (screen-aligned over the whole focused monitor) ----
    Rectangle {
      id: gridOverlay
      visible: root.gridRect !== null
      x: root.gridRect ? root.gridRect.x : 0
      y: root.gridRect ? root.gridRect.y : 0
      width: root.gridRect ? root.gridRect.w : 0
      height: root.gridRect ? root.gridRect.h : 0
      color: Util.alpha(Color.menu.selectedBackground, 0.12)
      border.color: Color.menu.border
      border.width: 1

      Repeater {
        model: root.curDims.cols * root.curDims.rows
        delegate: Rectangle {
          readonly property var _r: root.cellRect(index)
          // Grid would treat the Repeater as one child; position cells manually.
          x: _r.x - gridOverlay.x
          y: _r.y - gridOverlay.y
          width: _r.w
          height: _r.h
          color: index === root.gridSelected ? Util.alpha(Color.menu.selectedBackground, 0.35) : "transparent"
          border.color: Util.alpha(Color.menu.border, 0.5)
          border.width: 1
          Text {
            anchors.centerIn: parent
            text: root.curLabels[index]
            textFormat: Text.PlainText  // labels are user config; never interpret as rich text
            color: index === root.gridSelected ? Color.menu.selectedText : Color.menu.text
            font.family: Style.font.family
            font.pixelSize: root.curDims.labelSize || Style.font.heading
            font.bold: true
          }
          MouseArea {
            anchors.fill: parent
            onClicked: root.gridClickIndex(index)
          }
        }
      }
    }

    // hint bar
    BorderSurface {
      id: gridHint
      anchors.top: parent.top
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.topMargin: Style.gapsOut
      width: hintText.width + Style.spacing.panelPadding * 2
      height: hintText.height + Style.spacing.panelPadding
      color: Color.menu.background
      borderSpec: Border.surfaceSpec("menu", "border", Color.menu.border, Math.max(1, Style.space(2)))
      radius: Style.cornerRadius
      Text {
        id: hintText
        anchors.centerIn: parent
        text: root.hasYdotool
          ? (root.gridStack.length === root.maxDepth
              ? "Deepest level · letter clicks here · Esc back"
              : root.gridStack.length > 0
                  ? "Zoom level " + root.gridStack.length + " · letter clicks · Shift+letter zooms deeper · Esc back"
                  : "Click: type a label (2 letters, row+column, e.g. AQ–KI) · Zoom: Shift+label · ↑/↓/←/→ select · Enter click · Esc close")
          : "Clicking needs ydotool — install: sudo pacman -S ydotool && systemctl --user enable --now ydotool · Esc close"
        color: Color.menu.text
        font.family: Style.font.family
        font.pixelSize: Style.font.title
      }
    }

    // ---- key catcher ----
    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true
      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function (event) {
        if (!root.opened) return

        if (event.key === Qt.Key_Escape) {
          event.accepted = true
          if (root.typeBuffer.length > 0) { root.typeBuffer = ""; return }
          if (root.zoomBuffer.length > 0) { root.zoomBuffer = ""; return }
          if (root.gridStack.length > 0) root.zoomOut()
          else root.dismiss()
          return
        }

        if (event.key === Qt.Key_Backspace) {
          if (root.zoomBuffer.length > 0) { event.accepted = true; root.zoomBuffer = root.zoomBuffer.slice(0, -1) }
          else if (root.typeBuffer.length > 0) { event.accepted = true; root.typeBuffer = root.typeBuffer.slice(0, -1) }
          return
        }

        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          event.accepted = true
          if (root.zoomBuffer.length > 0) {
            var z = root.resolveLabel(root.zoomBuffer)
            root.zoomBuffer = ""
            if (z >= 0) {
              if (root.gridStack.length >= root.maxDepth) root.gridClickIndex(z)
              else root.zoomIn(z)
            }
            return
          }
          var b = root.resolveLabel(root.typeBuffer)
          if (b >= 0) root.gridClickIndex(b)
          else root.gridClickIndex(root.gridSelected)
          return
        }

        if (event.key === Qt.Key_Up) { event.accepted = true; root.moveGrid(0, -1); return }
        if (event.key === Qt.Key_Down) { event.accepted = true; root.moveGrid(0, 1); return }
        if (event.key === Qt.Key_Left) { event.accepted = true; root.moveGrid(-1, 0); return }
        if (event.key === Qt.Key_Right) { event.accepted = true; root.moveGrid(1, 0); return }

        var txt = event.text
        if (txt && txt.length === 1 && /[a-zA-Z]/.test(txt)) {
          event.accepted = true
          var up = txt.toUpperCase()
          if (event.modifiers & Qt.ShiftModifier) {
            // shift+letter: typeahead zoom — same label resolution as clicking
            root.typeBuffer = ""
            root.zoomBuffer = (root.zoomBuffer + up).slice(-root.maxLabelLen)  // labels are short
            var zidx = root.resolveLabel(root.zoomBuffer)
            if (zidx >= 0) {
              root.zoomBuffer = ""
              if (root.gridStack.length >= root.maxDepth) root.gridClickIndex(zidx)
              else root.zoomIn(zidx)
            }
            return
          }
          root.zoomBuffer = ""
          root.typeBuffer = (root.typeBuffer + up).slice(-root.maxLabelLen)  // labels are short
          var idx = root.resolveLabel(root.typeBuffer)
          if (idx >= 0) { root.typeBuffer = ""; root.gridClickIndex(idx) }
        }
      }
    }
  }
}
