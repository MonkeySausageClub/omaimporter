import QtQuick
import QtQuick.Controls as QQC
import Quickshell
import Quickshell.Io
import Qt.labs.folderlistmodel
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "monkeysausageclub.omaimporter"
  ipcTarget: "monkeysausageclub.omaimporter"

  // ---------------------------------------------------------------- state --

  property string currentDir: ""
  property string destDir: root.defaultDestination()
  property string renamePrefix: ""
  property string status: ""          // "", scanning, copying, done, error
  property string statusMessage: ""
  property bool picking: false
  property int scanToken: 0
  property int selectedTotal: 0
  property int cursorIndex: -1
  property int scanTotal: 0

  // Import progress, kept apart from browsing so you can keep looking around
  // while files copy.
  property bool importing: false
  property int importTotal: 0
  property int importDone: 0
  property string importState: ""     // "", done, partial, error
  property string importMessage: ""
  property string importDest: ""
  property var importedPaths: ({})    // source path -> true, for this session
  property var mounts: []

  readonly property int columns: 5
  readonly property bool autoOpen: root.setting("autoOpen", true) === true
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Util.alpha(foreground, 0.62)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string userName: Quickshell.env("USER") || homeDir.split("/").pop() || ""
  readonly property string mediaRoot: "/run/media/" + userName

  // Scripts live beside this file, wherever the plugin was installed.
  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")).replace(/\/+$/, "")
  function scriptPath(name) { return pluginDir + "/" + name }

  readonly property var rawExtensions: ["raw", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srw", "orf", "raf", "rw2", "pef", "dng", "3fr", "dcr", "kdc", "mdc", "mrw", "mos", "erf", "iiq", "fff", "mef"]

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  ListModel { id: entriesModel }

  // -------------------------------------------------------------- helpers --

  function defaultDestination() {
    var configured = String(root.setting("destination", "") || "")
    return configured ? expandHome(configured) : (homeDir ? homeDir + "/Pictures" : "")
  }

  function expandHome(p) {
    p = String(p || "").replace(/^\s+|\s+$/g, "")
    if (p === "~") return homeDir
    if (p.indexOf("~/") === 0) return homeDir + p.substring(1)
    return p
  }

  function isAbsolute(p) { return String(p).charAt(0) === "/" }

  function normalize(p) {
    var out = String(p).replace(/\/+/g, "/")
    if (out.length > 1) out = out.replace(/\/$/, "")
    return out
  }

  // ~/Pictures rather than /home/you/Pictures.
  function prettyPath(p) {
    p = String(p || "")
    if (homeDir && (p === homeDir || p.indexOf(homeDir + "/") === 0)) return "~" + p.substring(homeDir.length)
    return p
  }

  function escapeMarkup(t) {
    return String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  }

  function baseName(p) {
    var parts = String(p).split("/")
    return parts[parts.length - 1] || String(p)
  }

  function mountFor(p) {
    for (var i = 0; i < mounts.length; i++) {
      var m = mounts[i].path
      if (p === m || String(p).indexOf(m + "/") === 0) return mounts[i]
    }
    return null
  }

  // Path segments shown as buttons: from the drive when inside one,
  // otherwise from the filesystem root. Long paths collapse to the last few.
  readonly property var crumbs: {
    var dir = root.currentDir
    if (!dir) return []
    var out = []
    var mount = root.mountFor(dir)
    var start = mount ? mount.path : ""
    var rest = mount ? dir.substring(start.length) : dir
    if (mount) out.push({ label: mount.name, path: start })
    else out.push({ label: "/", path: "/" })
    var acc = start
    var parts = rest.split("/")
    for (var i = 0; i < parts.length; i++) {
      if (!parts[i]) continue
      acc += "/" + parts[i]
      out.push({ label: parts[i], path: acc })
    }
    var keep = 4
    if (out.length > keep + 1) {
      var hidden = out[out.length - keep - 1]
      out = [out[0], { label: "…", path: hidden.path }].concat(out.slice(out.length - keep))
    }
    return out
  }

  // ------------------------------------------------------------ lifecycle --

  onOpenedChanged: {
    if (!opened) return
    if (status === "error") { status = ""; statusMessage = "" }
    refreshMounts()
  }

  function restoreOverlay() {
    picking = false
    open()
  }

  // --------------------------------------------------------------- drives --

  function refreshMounts() {
    mountsProc.running = false
    mountsProc.running = true
  }

  function setMounts(names) {
    var m = []
    for (var i = 0; i < names.length; i++) {
      var n = names[i]
      if (!n || n.indexOf("\n") !== -1) continue
      m.push({ name: n, path: mediaRoot + "/" + n })
    }
    mounts = m
    return m
  }

  // Called with the drive list each time the panel opens.
  function applyMounts(m) {
    if (picking) return
    if (m.length === 0) {
      if (!currentDir || currentDir.indexOf(mediaRoot) === 0) {
        currentDir = ""
        clearEntries()
        status = "error"
        statusMessage = strings.t("status.noDrives").arg(mediaRoot)
      }
      return
    }
    // Stay where we are if it is still there; otherwise show the first drive.
    var stillMounted = currentDir && (mountFor(currentDir) || currentDir.indexOf(mediaRoot) !== 0)
    if (stillMounted && (entriesModel.count > 0 || status === "scanning")) return
    goTo(stillMounted ? currentDir : m[0].path)
  }

  Process {
    id: mountsProc
    command: ["ls", "-1", "--", root.mediaRoot]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyMounts(root.setMounts(String(text || "").split("\n")))
    }
  }

  // Auto-open: watch /run/media/$USER for a drive being mounted and open the
  // importer on it. Only the bar on the first monitor watches, so the panel
  // opens once. udisks creates /run/media/$USER on the first mount after
  // boot, and a folder watch cannot see its own folder appear, so the watch
  // starts at /run and steps down as each level turns up. Nothing runs and
  // nothing is scanned until a drive actually appears.
  readonly property bool isPrimaryMonitor: Screen.name === (Quickshell.screens[0] || {}).name
  readonly property bool watchMounts: autoOpen && isPrimaryMonitor && userName !== ""
  property bool mediaParentSeen: false
  property bool mediaRootSeen: false
  property bool mountWatchSettled: false
  property var knownMounts: []

  function folderNames(model) {
    var names = []
    for (var i = 0; i < model.count; i++) names.push(String(model.get(i, "fileName")))
    return names
  }

  FolderListModel {
    id: runWatch
    folder: root.watchMounts && !root.mediaParentSeen ? "file:///run" : ""
    showFiles: false
    showDotAndDotDot: false
    onStatusChanged: {
      if (status !== FolderListModel.Ready || !folder.toString()) return
      if (root.folderNames(runWatch).indexOf("media") !== -1) root.mediaParentSeen = true
    }
  }

  FolderListModel {
    id: mediaParentWatch
    folder: root.watchMounts && root.mediaParentSeen ? "file:///run/media" : ""
    showFiles: false
    showDotAndDotDot: false
    onStatusChanged: {
      if (status !== FolderListModel.Ready || !folder.toString()) return
      root.mediaRootSeen = root.folderNames(mediaParentWatch).indexOf(root.userName) !== -1
    }
  }

  FolderListModel {
    id: mediaWatch
    folder: root.watchMounts && root.mediaRootSeen ? Util.fileUrl(root.mediaRoot) : ""
    showFiles: false
    showDotAndDotDot: false
    onStatusChanged: if (status === FolderListModel.Ready && folder.toString()) mountWatchDebounce.restart()
  }

  // Drives already mounted when the shell (or the plugin) starts are not news:
  // whatever the watch lists in its first few seconds is taken as known.
  Timer {
    interval: 3000
    running: root.watchMounts
    onTriggered: root.mountWatchSettled = true
  }

  Timer {
    id: mountWatchDebounce
    interval: 400
    onTriggered: root.checkForNewMount(root.folderNames(mediaWatch))
  }

  function checkForNewMount(names) {
    var fresh = []
    for (var i = 0; i < names.length; i++)
      if (knownMounts.indexOf(names[i]) === -1) fresh.push(names[i])
    knownMounts = names
    if (!mountWatchSettled || fresh.length === 0 || picking) return
    setMounts(names)
    open()
    goTo(mediaRoot + "/" + fresh[0])
  }

  // ------------------------------------------------------------ browsing --

  function goTo(p) {
    p = expandHome(p)
    if (!p) return
    if (!isAbsolute(p)) {
      status = "error"
      statusMessage = strings.t("status.notAbsolute")
      return
    }
    currentDir = normalize(p)
    scanDir(currentDir)
  }

  function up() {
    if (!currentDir || currentDir === "/") return
    var parent = currentDir.substring(0, currentDir.lastIndexOf("/")) || "/"
    goTo(parent)
  }

  function goDrives() {
    if (mounts.length > 0) goTo(mounts[0].path)
    else refreshMounts()
  }

  function clearEntries() {
    entriesModel.clear()
    selectedTotal = 0
    cursorIndex = -1
  }

  function scanDir(p) {
    scanProc.running = false
    scanToken++
    clearEntries()
    scanTotal = 0
    status = "scanning"
    statusMessage = ""
    scanProc.scanToken = scanToken
    scanProc.command = [scriptPath("list-images.sh"), p]
    scanProc.running = true
  }

  function addScanRow(line) {
    var cols = String(line || "").split("\t")
    var p = cols[0]
    if (p === "#total") { scanTotal = parseInt(cols[1]) || 0; return }
    if (!p || !isAbsolute(p)) return
    var ext = p.toLowerCase().split(".").pop()
    // Rows arrive cached-first, then as thumbnails finish; keep them by name.
    var lo = 0, hi = entriesModel.count
    while (lo < hi) {
      var mid = (lo + hi) >> 1
      if (entriesModel.get(mid).path < p) lo = mid + 1
      else hi = mid
    }
    if (cursorIndex >= lo) cursorIndex++
    entriesModel.insert(lo, {
      path: p,
      thumb: cols.length > 1 && cols[1] ? cols[1] : p,
      fileName: baseName(p),
      kind: rawExtensions.indexOf(ext) !== -1 ? "raw" : "jpeg",
      selected: false,
      imported: importedPaths[p] === true
    })
  }

  Process {
    id: scanProc
    property int scanToken: 0
    stdout: SplitParser {
      onRead: function(line) {
        if (scanProc.scanToken === root.scanToken) root.addScanRow(line)
      }
    }
    stderr: StdioCollector { id: scanErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (scanProc.scanToken !== root.scanToken || root.status !== "scanning") return
      if (entriesModel.count > 0) {
        root.status = ""
        root.statusMessage = ""
      } else {
        root.status = "error"
        var err = String(scanErr.text || "").split("\n")[0]
        root.statusMessage = exitCode !== 0 && err ? err : strings.t("status.noImages")
      }
    }
  }

  // ------------------------------------------------------------ selection --

  function setSelected(index, value) {
    if (index < 0 || index >= entriesModel.count) return
    if (entriesModel.get(index).selected === value) return
    entriesModel.setProperty(index, "selected", value)
    selectedTotal += value ? 1 : -1
  }

  function toggleItem(index) {
    if (index < 0 || index >= entriesModel.count) return
    setSelected(index, !entriesModel.get(index).selected)
  }

  function toggleAll() {
    var value = selectedTotal < entriesModel.count
    for (var i = 0; i < entriesModel.count; i++) entriesModel.setProperty(i, "selected", value)
    selectedTotal = value ? entriesModel.count : 0
  }

  function clearSelection() {
    for (var i = 0; i < entriesModel.count; i++) entriesModel.setProperty(i, "selected", false)
    selectedTotal = 0
  }

  function selectedPaths() {
    var out = []
    for (var i = 0; i < entriesModel.count; i++)
      if (entriesModel.get(i).selected) out.push(entriesModel.get(i).path)
    return out
  }

  function moveCursor(dx, dy) {
    var n = entriesModel.count
    if (n === 0) return
    if (cursorIndex < 0) { cursorIndex = 0; return }
    cursorIndex = Math.max(0, Math.min(n - 1, cursorIndex + dx + dy * columns))
  }

  // --------------------------------------------------------------- import --

  readonly property bool canImport: destDir !== "" && selectedTotal > 0 && !importing

  function pickDestDir() {
    picking = true
    close()
    destProc.running = true
  }

  function runImport() {
    if (!canImport) return
    var dest = expandHome(destDir)
    if (!isAbsolute(dest)) {
      status = "error"
      statusMessage = strings.t("status.notAbsolute")
      return
    }
    var paths = selectedPaths()
    if (paths.length === 0) return
    importing = true
    importTotal = paths.length
    importDone = 0
    importState = ""
    importMessage = ""
    importDest = dest
    copyProc.copiedCount = 0
    copyProc.errorCount = 0
    copyProc.dest = dest
    copyProc.command = [scriptPath("copy-files.sh"), dest, renamePrefix].concat(paths)
    copyProc.running = true
  }

  Process {
    id: destProc
    command: ["omarchy", "file", "select", "--directory", "--title", strings.t("pickTitle")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var p = String(text || "").split("\n")[0].replace(/^\s+|\s+$/g, "")
        if (p && root.isAbsolute(p)) root.destDir = p
      }
    }
    onExited: if (root.picking) root.restoreOverlay()
  }

  function markImported(src) {
    importedPaths[src] = true
    for (var i = 0; i < entriesModel.count; i++) {
      if (entriesModel.get(i).path !== src) continue
      entriesModel.setProperty(i, "imported", true)
      if (entriesModel.get(i).selected) setSelected(i, false)
      return
    }
  }

  function dismissImport() {
    importState = ""
    importMessage = ""
  }

  function openDestination() {
    if (importDest) Util.execArgv(["xdg-open", importDest])
  }

  function finishImport(copied, failed, error) {
    importing = false
    var where = prettyPath(importDest)
    if (error) {
      importState = "error"
      importMessage = error
    } else if (failed > 0) {
      importState = "partial"
      importMessage = strings.tn("import.done", copied).arg(Commons.I18n.formatNumber(copied)).arg(where)
        + " \u00b7 " + strings.tn("import.failed", failed).arg(Commons.I18n.formatNumber(failed))
    } else {
      importState = "done"
      importMessage = strings.tn("import.done", copied).arg(Commons.I18n.formatNumber(copied)).arg(where)
    }
    // Closed the panel while it copied? Say it is finished.
    if (!opened)
      Util.execArgv(["notify-send", "-a", strings.t("title"), "-i", "drive-removable-media",
        strings.t(importState === "done" ? "import.notifyTitle" : "import.notifyTitleProblem"),
        escapeMarkup(importMessage)])
  }

  Process {
    id: copyProc
    property int copiedCount: 0
    property int errorCount: 0
    property string dest: ""
    stdout: SplitParser {
      onRead: function(line) {
        var cols = String(line).split("\t")
        if (cols[0] === "copied") {
          copyProc.copiedCount++
          if (cols[2]) root.markImported(cols[2])
        } else if (cols[0] === "error") {
          copyProc.errorCount++
        } else {
          return
        }
        root.importDone = copyProc.copiedCount + copyProc.errorCount
      }
    }
    stderr: StdioCollector { id: copyErr; waitForEnd: true }
    onExited: function(exitCode) {
      var c = copyProc.copiedCount
      var e = copyProc.errorCount
      if (c === 0 && e === 0 && exitCode !== 0)
        root.finishImport(0, 0, String(copyErr.text || "").split("\n")[0] || strings.t("import.copyFailed"))
      else
        root.finishImport(c, e, "")
    }
  }

  // ------------------------------------------------------------------ bar --

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    bar: root.bar
    text: "\u{F02CA}"
    useActiveColor: true
    tooltipText: strings.t("tooltip")
    onPressed: root.toggle()
  }

  Text {
    anchors.centerIn: button
    anchors.horizontalCenterOffset: Style.space(10)
    anchors.verticalCenterOffset: -Style.space(10)
    visible: root.selectedTotal > 0
    text: String(root.selectedTotal)
    textFormat: Text.PlainText
    color: Commons.Color.accent
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
  }

  // --------------------------------------------------------------- panel --

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(1040))
    contentHeight: panel.cappedContentHeight(Style.space(700))

    // Built on first open, not on every monitor at shell startup.
    content: PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: addressField.editing || destField.editing || renameField.editing

      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: function(modifiers) {
        if (modifiers & Qt.ControlModifier) root.runImport()
        else root.toggleItem(root.cursorIndex)
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t, modifiers) {
        if (t === "a" || t === "A" || t === "\u0001") root.toggleAll()
        else if (t === "r" || t === "R") root.goTo(root.currentDir)
        else if (t === "\b") root.up()
        else if (t === "/") addressField.edit()
      }

      function returnFocus() { keyCatcher.forceActiveFocus() }

      function ensureCursorVisible() {
        if (root.cursorIndex < 0) return
        var row = Math.floor(root.cursorIndex / root.columns)
        var rowHeight = grid.cellHeight + grid.rowSpacing
        var top = row * rowHeight
        var bottom = top + grid.cellHeight
        if (top < flick.contentY) flick.contentY = top
        else if (bottom > flick.contentY + flick.height) flick.contentY = bottom - flick.height
      }

      Connections {
        target: root
        function onCursorIndexChanged() { keyCatcher.ensureCursorVisible() }
      }

      Item {
        anchors.fill: parent

        Column {
          id: header
          width: parent.width
          spacing: Style.space(10)

          PlainText {
            text: strings.t("title")
            font.pixelSize: Style.font.title
            font.bold: true
          }

          PlainText {
            width: parent.width
            text: strings.t("intro")
            color: root.dim
            wrapMode: Text.WordWrap
          }

          // Drives
          Row {
            width: parent.width
            spacing: Style.space(6)
            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("drive")
              color: root.dim
            }
            Repeater {
              model: root.mounts
              Button {
                required property var modelData
                text: String(modelData.name)
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                selected: (root.mountFor(root.currentDir) || {}).path === modelData.path
                onClicked: root.goTo(String(modelData.path))
              }
            }
            Button {
              text: strings.t("refresh")
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.refreshMounts()
            }
          }

          // Location
          Row {
            width: parent.width
            spacing: Style.space(6)
            Button {
              text: "↑ " + strings.t("up")
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.up()
            }
            Repeater {
              model: root.crumbs
              Button {
                required property var modelData
                text: String(modelData.label)
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                selected: String(modelData.path) === root.currentDir
                onClicked: root.goTo(String(modelData.path))
              }
            }
          }

          Row {
            width: parent.width
            spacing: Style.space(6)
            Field {
              id: addressField
              width: parent.width - goButton.width - parent.spacing
              text: root.currentDir
              placeholder: root.mediaRoot
              onAccepted: function(value) { root.goTo(value) }
              onFinished: keyCatcher.returnFocus()
            }
            Button {
              id: goButton
              text: strings.t("go")
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.goTo(addressField.text)
            }
          }

          // Destination
          Row {
            id: destRow
            width: parent.width
            spacing: Style.space(6)
            PlainText {
              id: destLabel
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("copyTo")
              color: root.dim
            }
            Field {
              id: destField
              width: destRow.width - destLabel.width - destPick.width - importButton.width - destRow.spacing * 3
              text: root.destDir
              placeholder: strings.t("destPlaceholder")
              alert: root.destDir === ""
              onEdited: function(value) { root.destDir = value }
              onFinished: keyCatcher.returnFocus()
            }
            Button {
              id: destPick
              text: strings.t("pick")
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.pickDestDir()
            }
            Button {
              id: importButton
              text: root.importing ? strings.t("importing") : strings.t("import") + " →"
              fontFamily: root.fontFamily
              fontSize: Style.font.body
              foreground: Commons.Color.background
              background: root.canImport ? Commons.Color.accent : Util.alpha(root.foreground, 0.25)
              enabled: root.canImport
              onClicked: root.runImport()
            }
          }

          // Rename
          Row {
            id: renameRow
            width: parent.width
            spacing: Style.space(6)
            PlainText {
              id: renameLabel
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("rename")
              color: root.dim
            }
            Field {
              id: renameField
              width: renameRow.width - renameLabel.width - renameExample.width - renameRow.spacing * 2
              text: root.renamePrefix
              placeholder: strings.t("renamePlaceholder")
              selectOnFocus: true
              onEdited: function(value) { root.renamePrefix = value.replace(/\//g, "") }
              onFinished: keyCatcher.returnFocus()
            }
            PlainText {
              id: renameExample
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(240)
              text: root.renamePrefix ? strings.t("renameExample").arg(root.renamePrefix) : strings.t("keepNames")
              color: root.dim
              elide: Text.ElideRight
            }
          }

          // Selection and status
          Row {
            id: statusRow
            width: parent.width
            spacing: Style.space(10)
            PlainText {
              id: countLabel
              anchors.verticalCenter: parent.verticalCenter
              text: strings.tn("selected", root.selectedTotal).arg(Commons.I18n.formatNumber(root.selectedTotal))
              color: root.selectedTotal > 0 ? root.foreground : root.dim
              font.bold: root.selectedTotal > 0
            }
            Button {
              id: selectAllButton
              text: strings.t("selectAll")
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.toggleAll()
            }
            Button {
              id: clearButton
              text: strings.t("clear")
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.clearSelection()
            }
            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              width: statusRow.width - countLabel.width - selectAllButton.width - clearButton.width - statusRow.spacing * 3
              text: root.status === "scanning" ? strings.t("status.scanning") : root.statusMessage
              color: root.status === "error" ? Commons.Color.urgent : root.dim
              elide: Text.ElideMiddle
            }
          }

          // Import progress, then the result; or thumbnail progress while a
          // folder loads.
          Item {
            id: progressStrip
            readonly property bool showImport: root.importing
            readonly property bool showResult: !root.importing && root.importState !== ""
            readonly property bool showScan: !showImport && !showResult && root.status === "scanning" && root.scanTotal > 0
            width: parent.width
            height: Style.space(30)
            visible: showImport || showResult || showScan

            // Progress: label, then a bar filling the rest.
            Row {
              anchors.fill: parent
              spacing: Style.space(10)
              visible: progressStrip.showImport || progressStrip.showScan

              PlainText {
                id: progressLabel
                anchors.verticalCenter: parent.verticalCenter
                text: progressStrip.showImport
                  ? strings.t("import.progress").arg(Commons.I18n.formatNumber(root.importDone)).arg(Commons.I18n.formatNumber(root.importTotal))
                  : strings.t("scan.progress").arg(Commons.I18n.formatNumber(entriesModel.count)).arg(Commons.I18n.formatNumber(root.scanTotal))
                color: progressStrip.showImport ? root.foreground : root.dim
                font.bold: progressStrip.showImport
              }

              Rectangle {
                id: track
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - progressLabel.width - parent.spacing
                height: Style.space(6)
                radius: height / 2
                color: Util.alpha(root.foreground, 0.12)

                Rectangle {
                  readonly property real ratio: progressStrip.showImport
                    ? (root.importTotal > 0 ? root.importDone / root.importTotal : 0)
                    : (root.scanTotal > 0 ? entriesModel.count / root.scanTotal : 0)
                  width: Math.max(height, track.width * Math.min(1, ratio))
                  height: parent.height
                  radius: parent.radius
                  color: progressStrip.showImport ? Commons.Color.accent : Util.alpha(root.foreground, 0.45)
                  Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                }
              }
            }

            // Result banner.
            Rectangle {
              anchors.fill: parent
              visible: progressStrip.showResult
              radius: Style.cornerRadius > 0 ? Style.space(6) : 0
              color: Util.alpha(root.importState === "done" ? Commons.Color.accent : Commons.Color.urgent, 0.14)
              border.width: 1
              border.color: Util.alpha(root.importState === "done" ? Commons.Color.accent : Commons.Color.urgent, 0.5)

              PlainText {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(10)
                anchors.right: resultButtons.left
                anchors.rightMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                text: root.importMessage
                color: root.importState === "done" ? Commons.Color.accent : Commons.Color.urgent
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideMiddle
              }

              Row {
                id: resultButtons
                anchors.right: parent.right
                anchors.rightMargin: Style.space(4)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(4)
                Button {
                  visible: root.importState !== "error"
                  text: strings.t("openFolder")
                  fontFamily: root.fontFamily
                  fontSize: Style.font.caption
                  onClicked: root.openDestination()
                }
                Button {
                  text: "×"
                  tooltipText: strings.t("dismiss")
                  fontFamily: root.fontFamily
                  fontSize: Style.font.caption
                  onClicked: root.dismissImport()
                }
              }
            }
          }
        }

        // Thumbnails fill the rest
        Rectangle {
          id: gridHost
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: header.bottom
          anchors.topMargin: Style.space(12)
          anchors.bottom: hints.top
          anchors.bottomMargin: Style.space(8)
          radius: Style.cornerRadius > 0 ? Style.space(6) : 0
          color: Util.alpha(root.foreground, 0.03)
          border.width: 1
          border.color: Util.alpha(root.foreground, 0.08)

          Flickable {
            id: flick
            anchors.fill: parent
            anchors.margins: Style.space(8)
            clip: true
            contentWidth: width
            contentHeight: grid.height
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: QQC.ScrollBar { policy: QQC.ScrollBar.AsNeeded }

            Grid {
              id: grid
              width: flick.width
              columns: root.columns
              columnSpacing: Style.space(8)
              rowSpacing: Style.space(8)
              readonly property real cellWidth: (width - columnSpacing * (columns - 1)) / columns
              readonly property real cellHeight: cellWidth + Style.space(22)

              Repeater {
                model: entriesModel

                Item {
                  id: cell
                  required property int index
                  required property string path
                  required property string thumb
                  required property string fileName
                  required property string kind
                  required property bool selected
                  required property bool imported
                  readonly property bool isRaw: kind === "raw"
                  readonly property bool hasCursor: index === root.cursorIndex

                  width: grid.cellWidth
                  height: grid.cellHeight

                  Rectangle {
                    anchors.fill: parent
                    radius: Style.space(4)
                    color: cell.selected ? Util.alpha(Commons.Color.accent, 0.16) : Util.alpha(root.foreground, 0.04)
                    border.width: cell.selected || cell.hasCursor ? 2 : 1
                    border.color: cell.hasCursor ? root.foreground
                      : cell.selected ? Commons.Color.accent
                      : Util.alpha(root.foreground, 0.14)

                    Column {
                      anchors.fill: parent
                      anchors.margins: Style.space(3)
                      spacing: Style.space(3)

                      Image {
                        width: parent.width
                        height: cell.width - Style.space(4)
                        fillMode: Image.PreserveAspectCrop
                        // A RAW file with no thumbnail cannot be shown; Qt only
                        // decodes the JPEG fallback.
                        source: cell.thumb && !(cell.isRaw && cell.thumb === cell.path) ? Util.fileUrl(cell.thumb) : ""
                        // Decode no bigger than a tile, even when the thumbnail
                        // falls back to the full-size original.
                        sourceSize.width: Style.space(256)
                        sourceSize.height: Style.space(256)
                        asynchronous: true
                        smooth: true
                        clip: true
                      }

                      Row {
                        width: parent.width
                        spacing: Style.space(3)
                        PlainText {
                          width: Style.space(28)
                          text: cell.isRaw ? "RAW" : "JPG"
                          color: cell.isRaw ? Commons.Color.urgent : root.dim
                          font.bold: true
                        }
                        PlainText {
                          width: parent.width - Style.space(28)
                          text: cell.fileName
                          elide: Text.ElideMiddle
                        }
                      }
                    }

                    Rectangle {
                      anchors.top: parent.top
                      anchors.left: parent.left
                      width: Style.space(18)
                      height: Style.space(18)
                      radius: Style.space(9)
                      color: cell.selected ? Commons.Color.accent : Util.alpha(root.foreground, 0.18)
                      border.width: 1
                      border.color: Util.alpha(root.foreground, 0.4)
                      PlainText {
                        anchors.centerIn: parent
                        text: "✓"
                        visible: cell.selected
                        color: Commons.Color.background
                      }
                    }

                    // Copied in this session.
                    Rectangle {
                      visible: cell.imported
                      anchors.top: parent.top
                      anchors.right: parent.right
                      anchors.margins: Style.space(4)
                      width: importedLabel.implicitWidth + Style.space(10)
                      height: importedLabel.implicitHeight + Style.space(4)
                      radius: height / 2
                      color: Commons.Color.accent
                      PlainText {
                        id: importedLabel
                        anchors.centerIn: parent
                        text: "✓ " + strings.t("imported")
                        color: Commons.Color.background
                        font.bold: true
                      }
                    }

                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        root.cursorIndex = cell.index
                        root.toggleItem(cell.index)
                        keyCatcher.returnFocus()
                      }
                    }
                  }
                }
              }
            }
          }
        }

        PlainText {
          id: hints
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          text: strings.t("hints")
          color: root.dim
          elide: Text.ElideRight
        }
      }
    }
  }
}
