import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BarModel.js" as BarModel
import "WeatherModel.js" as WeatherModel

Item {
  id: root

  // The omarchy-shell host injects omarchyPath from OMARCHY_PATH. Declared
  // optional (not `required`) because the host loads plugin bars through a
  // URL-based Loader, which cannot initialize required properties — the host
  // fills these via configureBar() immediately after load.
  property string omarchyPath: ""
  // Injected by the host shell so bar slots can resolve enabled widgets.
  property var barWidgetRegistry: null
  // Injected by the host shell every time shell.json is reloaded. Holds the
  // `bar:` subtree: position, centerAnchor, layout. The host owns file IO;
  // the bar just renders whatever it's handed. The bar font follows the
  // OS-level fontconfig monospace binding — it is not stored in shell.json.
  property var barConfig: null
  // Injected by the host shell. Used for shell-wide actions such as opening
  // settings and persisting inline widget state.
  property var shell: null
  // Manifest for the active bar option. Present for custom bars and useful for
  // diagnostics; the built-in bar does not otherwise need it.
  property var manifest: null
  // Module id of the shipped menu widget — the layout entry named after the
  // plugin itself. Read from the manifest so a renamed clone still finds its
  // own quick action panel for the bar-owned skal.bar.controls IPC below.
  readonly property string menuWidgetModuleId: manifest && manifest.id ? String(manifest.id) : "skal.bar"

  // Omarchy 4.6 never compiles a bar-widget whose plugin id equals the
  // selected bar id: findEntryLocation reports that plugin as the bar option
  // itself, so the host registers this plugin's menu widget with a null
  // component, and the scoped registry a third-party bar receives is a
  // read-only snapshot that cannot be written back to. ModuleSlot falls back
  // to this component when the registry starves our own entry.
  Component { id: selfMenuWidgetComponent; MenuWidget { } }
  // Mirrors the on-disk `bar-off` flag so the user can hide the bar without
  // killing the entire shell. Hidden panels stay mapped but park off-screen
  // without an exclusion zone; updated by the FileView watcher further down.
  property bool barHidden: false
  property string home: Quickshell.env("HOME")
  property string stateHome: home + "/.local/state"
  property string omarchyConfigDir: home + "/.config/omarchy"
  property var fallbackBarConfig: ({
    position: "top",
    transparent: false,
    centerAnchor: "omarchy.clock",
    layout: { left: [], center: [], right: [] }
  })
  property var layoutConfig: fallbackBarConfig.layout
  property string centerAnchor: ""
  property bool requestedTransparent: false
  property bool useTransparentForeground: false
  property bool transparent: false
  property bool centerSectionHovered: false
  // One bar surface exists per monitor and each reports into this count, so a
  // pointer crossing from one monitor's bar to another's stays counted however
  // the enter and leave interleave. A single shared bool would be left false by
  // whichever event landed last.
  property int barHoverCount: 0
  // True while the pointer is over any bar, widgets included.
  readonly property bool barHovered: barHoverCount > 0
  property bool centerSectionRevealHeld: false
  property bool centerHoverRevealSuppressed: false
  property int barConfigSerial: 0
  // Bumped by the inline-settings patch path, which mutates layoutConfig
  // arrays in place. Bindings derived from layout entries (e.g. the hidden
  // widget chevrons) read this to re-evaluate without a full rebuild.
  property int settingsSerial: 0
  property string position: "top"
  // Resolves through fontconfig at paint time (Style.font.family defaults
  // to "monospace"), so changing the system font (via `omarchy-font-set`)
  // updates the bar without a reload.
  property string fontFamily: Style.font.family
  // Bound to the central Color singleton so the bar tracks shell.toml's
  // [bar] section. Property names kept for the rest of this file's bindings.
  property color themeForeground: Commons.Color.bar.text
  property color themeContrastForeground: Commons.Color.background
  property color transparentForeground: Commons.Color.bar.text
  property color foreground: themeForeground
  property color barForeground: useTransparentForeground ? transparentForeground : themeForeground
  property bool foregroundAnimationEnabled: true
  property color background: Commons.Color.bar.background
  property color urgent: Commons.Color.bar.active

  Behavior on barForeground { enabled: root.foregroundAnimationEnabled; ColorAnimation { duration: 420; easing.type: Easing.InOutCubic } }
  Behavior on background { ColorAnimation { duration: 420; easing.type: Easing.InOutCubic } }
  Behavior on urgent { ColorAnimation { duration: 420; easing.type: Easing.InOutCubic } }
  property var tooltipTarget: null
  property var pendingTooltipTarget: null
  property string tooltipText: ""
  property string pendingTooltipText: ""
  property bool tooltipShown: false
  property int tooltipRequest: 0
  property var activePopout: null
  property var barDragSource: null
  property var barDragTarget: null
  property var barDragTargetGeometry: null
  property bool barDragAfter: false
  property var barDragWindow: null
  property var barDragScreen: null
  property url barDragImageUrl: ""
  property real barDragSceneX: 0
  property real barDragSceneY: 0
  property real barDragScreenX: 0
  property real barDragScreenY: 0
  property real barDragOffsetX: 0
  property real barDragOffsetY: 0
  property bool barMoveActive: false
  property string barMoveCandidate: ""
  property var barMoveWindow: null
  property var barMoveScreen: null
  property var clickTargets: []
  property var moduleSlots: []

  function registerClickTarget(target) {
    if (!target || clickTargets.indexOf(target) !== -1) return
    var next = clickTargets.slice()
    next.push(target)
    clickTargets = next
  }

  function unregisterClickTarget(target) {
    var next = clickTargets.filter(function(item) { return item !== target })
    clickTargets = next
  }

  function registerModuleSlot(slot) {
    if (!slot || moduleSlots.indexOf(slot) !== -1) return
    var next = moduleSlots.slice()
    next.push(slot)
    moduleSlots = next
  }

  function unregisterModuleSlot(slot) {
    var next = moduleSlots.filter(function(item) { return item !== slot })
    moduleSlots = next
  }

  function debugBarGeometry() {
    var out = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      var point = { x: slot.x, y: slot.y }
      try {
        point = slot.mapToItem(null, 0, 0)
      } catch (e) {
      }
      out.push({
        id: slot.moduleName,
        section: slot.region,
        x: Math.round(point.x),
        y: Math.round(point.y),
        width: Math.round(slot.width),
        height: Math.round(slot.height),
        visible: slot.visible === true && slot.width > 0 && slot.height > 0,
        itemVisible: slot.activeItem.visible === true,
        itemWidth: Math.round(slot.activeItem.implicitWidth || 0),
        itemHeight: Math.round(slot.activeItem.implicitHeight || 0)
      })
    }
    return out
  }

  function targetWindow(target) {
    return target && target.QsWindow ? target.QsWindow.window : null
  }

  function targetBelongsToWindow(target, window) {
    return !!target && !!window && targetWindow(target) === window
  }

  function slotWindow(slot) {
    if (!slot) return null
    return targetWindow(slot.activeItem) || targetWindow(slot)
  }

  function sameWindow(left, right) {
    if (!left || !right) return false
    if (left === right) return true
    return !!left.screen && !!right.screen && !!left.screen.name && !!right.screen.name && left.screen.name === right.screen.name
  }

  function targetTooltipHovered(target) {
    return !!target && target.visible !== false && target.opacity !== 0 && target.tooltipHovered === true
  }

  function clearTooltip() {
    tooltipTimer.stop()
    pendingTooltipTarget = null
    pendingTooltipText = ""
    tooltipTarget = null
    tooltipText = ""
    tooltipShown = false
  }

  function clearBarDrag() {
    barDragSource = null
    barDragWindow = null
    barDragScreen = null
    barDragImageUrl = ""
    barDragTarget = null
    barDragTargetGeometry = null
    barDragAfter = false
    barDragSceneX = 0
    barDragSceneY = 0
    barDragScreenX = 0
    barDragScreenY = 0
    barDragOffsetX = 0
    barDragOffsetY = 0
  }

  function windowScreenPoint(scenePoint, window) {
    var x = scenePoint ? scenePoint.x : 0
    var y = scenePoint ? scenePoint.y : 0
    if (!window || !window.screen) return { x: x, y: y }

    if (root.position === "bottom")
      y += Math.max(0, window.screen.height - window.height)
    else if (root.position === "right")
      x += Math.max(0, window.screen.width - window.width)

    return { x: x, y: y }
  }

  function barDragScreenPoint(scenePoint) {
    return windowScreenPoint(scenePoint, barDragWindow)
  }

  function dropMarkerRect(slot, after) {
    if (!slot) return null

    try {
      var slotPoint = slot.mapToItem(null, 0, 0)
      var screenPoint = barDragScreenPoint(slotPoint)
      var thickness = Style.spacing.xs
      if (vertical) {
        return {
          x: screenPoint.x,
          y: screenPoint.y + (after ? slot.height : 0) - thickness / 2,
          width: slot.width,
          height: thickness
        }
      }

      return {
        x: screenPoint.x + (after ? slot.width : 0) - thickness / 2,
        y: screenPoint.y,
        width: thickness,
        height: slot.height
      }
    } catch (e) {
      return null
    }
  }

  // Split the screen along its diagonals (in normalized space, so widescreens
  // don't bias toward left/right): whichever triangle holds the cursor names
  // the candidate edge.
  function nearestScreenEdge(point, screen) {
    var nx = screen.width > 0 ? Util.clamp(point.x / screen.width, 0, 1) : 0.5
    var ny = screen.height > 0 ? Util.clamp(point.y / screen.height, 0, 1) : 0.5

    var edge = "top"
    var best = ny
    if (1 - ny < best) { edge = "bottom"; best = 1 - ny }
    if (nx < best) { edge = "left"; best = nx }
    if (1 - nx < best) { edge = "right"; best = 1 - nx }
    return edge
  }

  function beginBarMove(window) {
    barMoveWindow = window
    barMoveScreen = window ? window.screen : null
    barMoveCandidate = position
    barMoveActive = true
  }

  function updateBarMove(screenPoint) {
    if (!barMoveActive || !barMoveScreen) return
    barMoveCandidate = nearestScreenEdge(screenPoint, barMoveScreen)
  }

  function clearBarMove() {
    barMoveActive = false
    barMoveCandidate = ""
    barMoveWindow = null
    barMoveScreen = null
  }

  function finishBarMove() {
    var edge = barMoveCandidate
    if (!barMoveActive || !edge || edge === position) {
      clearBarMove()
      return
    }

    clearBarMove()
    setBarPosition(edge)
  }

  // Omarchy 4.0.3 has two host-side config bugs: the scoped shell API can
  // refuse third-party mutations outright, and when it does apply them they
  // land in memory only — the host's persist step (userConfigFile.setText)
  // silently never writes shell.json. So this plugin treats shell.json as
  // the source of truth and writes it directly; the host watches the file
  // and applies changes live, which re-renders this bar on its own.
  property var shellConfigDoc: ({})

  FileView {
    id: barShellConfigFile
    printErrors: false
    watchChanges: true
    atomicWrites: true
    path: Quickshell.env("HOME") + "/.config/omarchy/shell.json"
    onFileChanged: reload()
    onLoaded: {
      try { root.shellConfigDoc = JSON.parse(text()) } catch (e) { /* keep last good */ }
    }
    onLoadFailed: root.shellConfigDoc = ({})
  }

  function mutateShell(fn) {
    if (!Util.isPlainObject(root.shellConfigDoc) || !Util.isPlainObject(root.shellConfigDoc.bar)) return false
    var next = JSON.parse(JSON.stringify(root.shellConfigDoc))
    fn(next)
    next.version = 1
    barShellConfigFile.setText(JSON.stringify(next, null, 2) + "\n")
    // The FileView watcher does not fire for our own setText writes — adopt
    // the new document so the next mutation starts from current state.
    root.shellConfigDoc = next
    return true
  }

  function setBarPosition(value) {
    var next = normalizePosition(value)
    if (!mutateShell(function(config) {
      if (!Util.isPlainObject(config.bar)) config.bar = {}
      config.bar.position = next
    })) {
      root.position = next
    }
  }

  function captureBarDragGhost(slot) {
    var item = slot && slot.activeItem ? slot.activeItem : null
    barDragImageUrl = ""
    if (!item || typeof item.grabToImage !== "function") return

    var grabWidth = Math.max(1, Math.ceil(item.width || item.implicitWidth || slot.width || 1))
    var grabHeight = Math.max(1, Math.ceil(item.height || item.implicitHeight || slot.height || 1))
    item.grabToImage(function(result) {
      if (root.barDragSource !== slot || !result || !result.url) return
      root.barDragImageUrl = result.url
    }, Qt.size(grabWidth, grabHeight))
  }

  function requestPopout(owner) {
    if (activePopout === owner) return
    if (activePopout) {
      if ("closeForPopoutSwitch" in activePopout) activePopout.closeForPopoutSwitch()
      else if ("close" in activePopout) activePopout.close()
    }
    activePopout = owner
  }

  function releasePopout(owner) {
    if (activePopout === owner) activePopout = null
  }

  readonly property bool vertical: position === "left" || position === "right"

  // ---- skal.bar customization -------------------------------------------
  // Noctalia-style appearance options, all optional. Defaults reproduce the
  // stock omarchy bar: theme size, docked full-bleed, theme background,
  // no gap between widgets. Set them on the `bar` subtree of shell.json.
  property int customHeight: 0        // >0 = bar thickness (px, font-scaled); 0 = theme size
  property int barMargin: 0           // >0 = floating bar, offset this far from screen edges
  property int barRadius: 0           // corner radius (clamped to half the bar size)
  property string backgroundHex: ""   // "" = theme background; else #rrggbb override
  property real backgroundOpacity: 1  // 0..1 alpha for the bar background
  property int widgetSpacing: 0       // gap between widgets inside a section
  property int edgePadding: -1        // -1 = theme default; else padding at section outer edges
  // Bartender-style hiding: layout entries with "hidden": true collapse to
  // zero width until revealed. "hover" reveals while the pointer is on the
  // bar; "click" only via the chevron toggle. Clicking the chevron in either
  // mode pins the reveal open until clicked again.
  property string hiddenReveal: "hover"
  // Per-region overrides for the reveal gesture and the indicator glyph,
  // set from the settings panel: hiddenRevealByRegion / revealIcons maps
  // keyed by section. Regions without an entry fall back to the global
  // hiddenReveal and the default "›" glyph (the tray section keeps its own
  // chevron icon unless one is configured).
  property var hiddenRevealByRegion: ({})
  property var revealIcons: ({})
  // Per-region exposure control: each section's hidden widgets open and
  // close through their own icon — the tray cluster chevron for the tray's
  // section, a dedicated chevron for the others. Pinned is the click state;
  // the hover latch holds a region open after its expansion moves the icon
  // out from under the pointer (a bare hover flag would oscillate), until
  // the pointer leaves the bar.
  property var hiddenPinnedByRegion: ({ left: false, center: false, right: false })
  property var regionLatch: ({})
  property bool trayHovered: false

  onTrayHoveredChanged: if (trayHovered && regionRevealMode(traySection) !== "click") setRegionLatch(traySection, true)
  onBarHoveredChanged: if (!barHovered) regionLatch = ({})
  // Native tray chrome (TrayCluster.qml): which section's inner edge hosts
  // the tray, and the persisted pinned/hidden tray item ids. "none" hides
  // the tray entirely.
  property string traySection: "right"
  property var trayConfig: null
  readonly property bool trayEnabled: traySection === "left" || traySection === "right"

  function setRegionLatch(region, on) {
    var key = String(region || "")
    if (key !== "left" && key !== "center" && key !== "right") return
    var next = {}
    for (var k in regionLatch) next[k] = regionLatch[k]
    if (on) next[key] = true
    else delete next[key]
    regionLatch = next
  }

  function toggleRegionPinned(region) {
    var key = String(region || "")
    if (key !== "left" && key !== "center" && key !== "right") return
    var next = {}
    for (var k in hiddenPinnedByRegion) next[k] = hiddenPinnedByRegion[k]
    next[key] = !hiddenPinnedByRegion[key]
    hiddenPinnedByRegion = next
  }

  // The tray section's unified exposure: drawer + that section's hidden
  // widgets, driven by the tray cluster chevron.
  function trayExposureOpen() {
    return hiddenPinnedByRegion[traySection] === true || regionLatch[traySection] === true
  }

  function regionRevealMode(region) {
    var key = String(region || "")
    var value = String(hiddenRevealByRegion[key] || "").toLowerCase()
    if (value === "hover" || value === "click") return value
    return hiddenReveal
  }

  // A bar item's display name for hover tooltips, from the widget registry.
  function widgetDisplayName(id) {
    var widgets = barWidgetRegistry ? barWidgetRegistry.widgets : null
    var found = widgets ? widgets[canonicalWidgetId(id)] : null
    if (found && found.displayName) {
      var name = String(found.displayName)
      var dot = name.lastIndexOf(".")
      return dot === -1 ? name : name.substring(dot + 1)
    }
    return String(id || "")
  }

  // Hovering an item shows its name — unless the widget brings its own
  // tooltip, in which case theirs wins. Starting a drag clears it (the
  // drag path already hides the tooltip for the dragged item).
  function showWidgetNameTooltip(slot) {
    if (!slot) return
    var item = slot.activeItem
    if (item && "tooltipText" in item && String(item.tooltipText) !== "") return
    var name = widgetDisplayName(slot.moduleName)
    if (name === "") return
    showTooltip(slot, name)
  }

  function revealIconFor(region) {
    var icon = String(revealIcons[String(region || "")] || "")
    return icon !== "" ? icon : "›"
  }

  function regionRevealed(region) {
    var key = String(region || "")
    if (!sectionHasHidden(key)) return false
    if (hiddenPinnedByRegion[key] === true) return true
    if (regionLatch[key] === true) return true
    return regionRevealMode(key) !== "click" && barHovered
  }
  readonly property bool floating: barMargin > 0
  readonly property int sectionEdgePadding: edgePadding >= 0 ? edgePadding : Style.space(8)
  // A shaped background (radius, translucency, or color override) must be
  // painted inside the window; a flat docked bar can keep painting the
  // window surface itself.
  readonly property bool shapedBackground: !transparent && (barRadius > 0 || backgroundOpacity < 1 || backgroundHex !== "")

  function clampInt(value, min, max) {
    var n = Math.round(Number(value))
    if (!isFinite(n)) return min
    return Math.max(min, Math.min(max, n))
  }

  function entryHiddenState(entry) {
    var value = entrySettings(entry).hidden
    if (value === true || value === "hover") return "hover"
    if (value === "always") return "always"
    return "shown"
  }

  function entryHidden(entry) {
    return entryHiddenState(entry) !== "shown"
  }

  // Revealable hidden widgets only ("hover" state). "Always hidden" entries
  // never join the reveal, so a section holding only those shows no chevron.
  function sectionHasHidden(region) {
    var serial = settingsSerial
    var entries = layoutEntries(region)
    for (var i = 0; i < entries.length; i++) {
      if (entryHiddenState(entries[i]) === "hover") return true
    }
    return false
  }

  // Section entry partitions: shown entries render through the normal
  // module lists; hover-hidden entries render inside that section's
  // HiddenDrawer (the sliding reveal); always-hidden entries render nowhere.
  function shownEntries(region) {
    var entries = layoutEntries(region)
    var out = []
    for (var i = 0; i < entries.length; i++) {
      if (entryHiddenState(entries[i]) === "shown") out.push(entries[i])
    }
    return out
  }

  function revealEntries(region) {
    var entries = layoutEntries(region)
    var out = []
    for (var i = 0; i < entries.length; i++) {
      if (entryHiddenState(entries[i]) === "hover") out.push(entries[i])
    }
    return out
  }

  // The native tray cluster owns the reveal affordance (its chevron pins).
  // Without a tray, each section falls back to its own chevron.

  readonly property int barSize: {
    var themed = vertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal
    if (customHeight <= 0) return themed
    // Mirror Style.barToken: custom heights scale with the bar font scale so
    // a taller bar set at 12px grows with the system font like theme sizes.
    var scale = Style.barScaleWithFont ? Style.fontScale : 1
    return Math.max(1, Math.round(customHeight * scale))
  }

  function normalizePosition(value) {
    return BarModel.normalizePosition(value)
  }

  // The tray is native chrome (TrayCluster), never a layout entry: strip
  // any leftover *.tray entries defensively. Hidden widgets hoist to their
  // section's inner edge so the reveal expands out of the tray cluster —
  // Bartender-style. The center anchor entry stays where the user put it.
  //
  // Omarchy 4.5 layouts carry six sections. centerBegin and centerEnd fold
  // into the center group around it, and the host's "tray" section (widgets
  // drawn inside the tray drawer) joins the tray's side as hidden-until-
  // reveal, so it opens with the tray chevron. Without this, every widget
  // in those sections silently vanished from the bar.
  function normalizeLayout(layout) {
    var normalized = Util.normalizeLayout(Util.isPlainObject(layout) ? layout : fallbackBarConfig.layout)
    var drawer = trayDrawerEntries(normalized.tray)
    var trayLeft = String((barConfig && barConfig.traySection) || "").trim().toLowerCase() === "left"
    var center = []
      .concat(normalized.centerBegin || [], normalized.center || [], normalized.centerEnd || [])
    return {
      left:   hoistHidden(stripTrayEntries((normalized.left || []).concat(trayLeft ? drawer : [])), false),
      center: hoistHidden(stripTrayEntries(center), false),
      right:  hoistHidden(stripTrayEntries((normalized.right || []).concat(trayLeft ? [] : drawer)), true)
    }
  }

  function trayDrawerEntries(entries) {
    var values = Array.isArray(entries) ? entries : []
    var out = []
    for (var i = 0; i < values.length; i++) {
      var entry = values[i]
      if (!Util.isPlainObject(entry)) continue
      if (entryHiddenState(entry) === "shown") {
        var copy = Util.cloneJson(entry)
        copy.hidden = "hover"
        out.push(copy)
      } else {
        out.push(entry)
      }
    }
    return out
  }

  // Omarchy 4.5 keeps its "center" section centered with centerBegin and
  // centerEnd hanging off its edges. With no explicit centerAnchor, anchor
  // on a lone center widget (the clock, usually) so folding the sections
  // into one group doesn't push it off center.
  function implicitCenterAnchor(layout) {
    if (!Util.isPlainObject(layout)) return ""
    var center = Array.isArray(layout.center) ? layout.center : []
    var begin = Array.isArray(layout.centerBegin) ? layout.centerBegin : []
    var end = Array.isArray(layout.centerEnd) ? layout.centerEnd : []
    if (center.length !== 1 || begin.length + end.length === 0) return ""
    return entryId(center[0])
  }

  // The tray widget's own Bartender state, read from its (stripped) layout
  // entry: "hover" collapses every tray icon into the drawer, "always"
  // hides them outright. The chevron stays while the section has hidden
  // widgets to reveal.
  property string trayHiddenState: "shown"

  function trayEntryHiddenState(layout) {
    var src = Util.isPlainObject(layout) ? layout : {}
    var sections = Util.barSections || ["left", "center", "right"]
    for (var s = 0; s < sections.length; s++) {
      var entries = Array.isArray(src[sections[s]]) ? src[sections[s]] : []
      for (var i = 0; i < entries.length; i++) {
        if (/\.tray$/.test(entryId(entries[i]))) return entryHiddenState(entries[i])
      }
    }
    return "shown"
  }

  function stripTrayEntries(entries) {
    var values = Array.isArray(entries) ? entries : []
    var out = []
    for (var i = 0; i < values.length; i++) {
      if (!/\.tray$/.test(entryId(values[i]))) out.push(values[i])
    }
    return out
  }

  function hoistHidden(entries, atStart) {
    var values = Array.isArray(entries) ? entries : []
    var hidden = []
    var rest = []
    for (var i = 0; i < values.length; i++) {
      var entry = values[i]
      var id = entryId(entry)
      if (entryHiddenState(entry) !== "shown" && id !== centerAnchor) hidden.push(entry)
      else rest.push(entry)
    }
    return atStart ? hidden.concat(rest) : rest.concat(hidden)
  }

  // The tray drawer reveals inward (away from the bar edge). Place it at the
  // section's inner edge: start of the right section, end of the left/center
  // sections. The drawer's reserved space then sits next to the bar center,
  // not stranded mid-section.
  function pinTrayToInner(entries, section) {
    return BarModel.pinTrayToInner(entries, section)
  }

  function groupHiddenAtTray(entries, section, anchorId) {
    return BarModel.groupHiddenAtTray(entries, section, anchorId)
  }

  function applyBarConfig() {
    var config = Util.isPlainObject(barConfig) ? barConfig : fallbackBarConfig

    position = normalizePosition(config.position)
    setRequestedTransparency(config.transparent === true)
    centerAnchor = Util.canonicalWidgetId(config.centerAnchor || implicitCenterAnchor(config.layout))

    customHeight = clampInt(config.height, 0, 200)
    barMargin = clampInt(config.margin, 0, 128)
    barRadius = clampInt(config.radius, 0, 64)
    widgetSpacing = clampInt(config.widgetSpacing, 0, 64)
    edgePadding = clampInt(config.edgePadding, -1, 128)
    backgroundOpacity = Math.max(0, Math.min(1, Number(config.backgroundOpacity) || 1))
    backgroundHex = /^#[0-9A-Fa-f]{3,8}$/.test(String(config.backgroundColor || "")) ? String(config.backgroundColor) : ""
    var reveal = String(config.hiddenReveal || "").trim().toLowerCase()
    hiddenReveal = reveal === "click" ? "click" : "hover"
    var section = String(config.traySection || "").trim().toLowerCase()
    traySection = (section === "left" || section === "right" || section === "none") ? section : "right"
    trayConfig = Util.isPlainObject(config.tray) ? config.tray : ({})
    hiddenRevealByRegion = Util.isPlainObject(config.hiddenRevealByRegion) ? config.hiddenRevealByRegion : ({})
    revealIcons = Util.isPlainObject(config.revealIcons) ? config.revealIcons : ({})

    if (!trayEnabled) hiddenPinned = false
    trayHiddenState = trayEntryHiddenState(config.layout)

    // layoutEntries feeds plain JS arrays to the module Repeaters, and QML
    // cannot diff those: reassigning layoutConfig rebuilds every widget on
    // every monitor. When a shell.json write only changed inline widget
    // settings, patch the live layout and running widgets in place instead.
    // A hidden-state change is the exception: hidden widgets render beside
    // the tray, so the visual order changes and a full rebuild is needed.
    var next = normalizeLayout(config.layout)
    var delta = BarModel.inlineSettingsDelta(layoutConfig, next)
    if (delta && !deltaChangesHiddenState(delta)) {
      applySettingsDelta(delta)
      return
    }
    layoutConfig = next
    barConfigSerial++
  }

  function deltaChangesHiddenState(delta) {
    for (var i = 0; i < delta.length; i++) {
      var change = delta[i]
      var current = layoutConfig[change.region][change.index]
      if (BarModel.hiddenStateOf(current) !== BarModel.hiddenStateOf(change.entry)) return true
    }
    return false
  }

  function applySettingsDelta(delta) {
    for (var i = 0; i < delta.length; i++) {
      var change = delta[i]
      layoutConfig[change.region][change.index] = change.entry
      var settings = entrySettings(change.entry)
      for (var s = 0; s < moduleSlots.length; s++) {
        var slot = moduleSlots[s]
        if (!slot || slot.region !== change.region || slot.moduleName !== entryId(change.entry)) continue
        // Re-point the slot's entry so bar-level entry flags (e.g. the
        // Bartender "hidden" toggle) re-evaluate; the Repeater never sees
        // in-place array element swaps.
        slot.entry = change.entry
        var item = slot.activeItem
        if (item && "settings" in item) item.settings = settings
      }
    }
    settingsSerial++
  }

  onBarConfigChanged: applyBarConfig()

  function layoutEntries(region) {
    var serial = barConfigSerial
    var entries = layoutConfig ? layoutConfig[region] : null
    return Array.isArray(entries) ? entries : []
  }

  // Tab order for the panels in one bar region. Scoped to a single bar surface
  // so tabbing walks the bar the open panel belongs to instead of hopping the
  // panel to another monitor's copy of the same widget.
  function panelNavigationSlots(region, window) {
    var entries = layoutEntries(region)
    var slots = []
    for (var i = 0; i < entries.length; i++) {
      var id = entryId(entries[i])
      for (var j = 0; j < moduleSlots.length; j++) {
        var slot = moduleSlots[j]
        if (!slot || slot.region !== region || slot.moduleName !== id) continue
        if (window && !sameWindow(slotWindow(slot), window)) continue
        var item = slot.activeItem
        if (!item || item.visible !== true || slot.visible !== true || slot.width <= 0 || slot.height <= 0) continue
        if (typeof item.open !== "function" || typeof item.close !== "function" || item.opened === undefined) continue
        slots.push(slot)
        break
      }
    }
    return slots
  }

  // The Nth panel in a bar region, counted the way the bar reads: layout order,
  // and only the panels actually on screen. A widget with no panel (the tray)
  // and one that is hiding itself are passed over, so the number lands on the
  // Nth panel icon the user can see rather than the Nth layout entry.
  // One-based, because it exists for hotkeys; anything else lands on no slot.
  //
  // Counting any bar surface is enough: every monitor lays its bar out from the
  // one layout, and summoning the id routes through pickPanelSlot, which opens
  // the focused monitor's copy whichever surface was counted.
  function panelWidgetIdAt(region, index) {
    var slots = panelNavigationSlots(String(region || ""), null)
    var slot = slots[Math.round(Number(index)) - 1]
    return slot ? String(slot.moduleName || "") : ""
  }

  function switchPanelFrom(owner, direction) {
    if (!owner) return false

    var currentSlot = null
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) {
        currentSlot = slot
        break
      }
    }
    if (!currentSlot) return false

    var slots = panelNavigationSlots(currentSlot.region, slotWindow(currentSlot))
    if (slots.length < 2) return false

    var currentIndex = -1
    for (var j = 0; j < slots.length; j++) {
      if (slots[j] === currentSlot) {
        currentIndex = j
        break
      }
    }
    if (currentIndex < 0) return false

    var step = direction < 0 ? -1 : 1
    var nextSlot = slots[(currentIndex + step + slots.length) % slots.length]
    if (!nextSlot || !nextSlot.activeItem || nextSlot.activeItem === owner) return false

    nextSlot.activeItem.open()
    return true
  }

  // Every live instance of a widget id. A bar surface is built per monitor, so
  // a widget that appears once in the layout is still live once per screen.
  function moduleWidgets(pluginId) {
    var id = String(pluginId || "")
    var items = []
    if (!id) return items
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem || slot.moduleName !== id) continue
      items.push(slot.activeItem)
    }
    return items
  }

  function slotScreenName(slot) {
    var window = slotWindow(slot)
    return window && window.screen ? String(window.screen.name || "") : ""
  }

  // The output Hyprland has focused, which is where a keyboard-summoned panel
  // belongs. Empty until Hyprland reports one, which leaves panel routing on
  // its per-monitor fallback rather than guessing at an output.
  function focusedScreenName() {
    var monitor = Hyprland.focusedMonitor
    return monitor ? String(monitor.name || "") : ""
  }

  // Resolve the live bar-widget instance for a plugin id (e.g. "omarchy.bluetooth").
  // Only widgets that expose popup open/close methods count; plain indicators
  // (clock, workspaces, tray) return null. Used by shell.summon/toggle so
  // panel hotkeys route through the bar instead of a per-target IPC handler
  // that only reaches whichever per-monitor instance claimed the target.
  function findPanelWidget(pluginId) {
    var id = String(pluginId || "")
    if (!id) return null
    var candidates = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      // An omarchy.menu entry renders this plugin's menu widget; its hotkey
      // (skal.bar.controls) must still find it.
      if (slot.moduleName !== id && registryWidgetId(slot.moduleName) !== id) continue
      var item = slot.activeItem
      if (typeof item.open !== "function" || typeof item.close !== "function" || item.opened === undefined) continue
      candidates.push({ slot: slot, screenName: slotScreenName(slot), opened: item.opened === true })
    }
    // One copy per monitor, plus a zero-size placeholder for anchored center
    // modules. See BarModel.pickPanelSlot for which one a hotkey acts on.
    var chosen = BarModel.pickPanelSlot(candidates, focusedScreenName())
    return chosen ? chosen.activeItem : null
  }

  function summonBarWidget(pluginId) {
    var item = findPanelWidget(pluginId)
    if (!item || typeof item.open !== "function") return false
    item.open()
    return true
  }

  function hideBarWidget(pluginId) {
    var item = findPanelWidget(pluginId)
    if (!item || typeof item.close !== "function") return false
    item.close()
    return true
  }

  function isBarWidgetOpen(pluginId) {
    var item = findPanelWidget(pluginId)
    return !!item && item.opened === true
  }

  function entrySettings(entry) {
    return BarModel.entrySettings(entry)
  }

  function entryId(entry) {
    return BarModel.entryId(entry)
  }

  function moduleString(entry, key, fallback) {
    return BarModel.moduleString(entry, key, fallback)
  }

  function entryIndex(entries, name) {
    return BarModel.entryIndex(entries, name)
  }

  function entriesBefore(entries, name) {
    return BarModel.entriesBefore(entries, name)
  }

  function entriesAfter(entries, name) {
    return BarModel.entriesAfter(entries, name)
  }

  function canonicalWidgetId(name) {
    return Util.canonicalWidgetId(name)
  }

  // The stock Omarchy menu entry renders with this plugin's menu widget,
  // which honors the Logo tab's settings (logo, logoImage, logoColor...).
  // The stock widget ignores them, so a layout carrying "omarchy.menu" —
  // every layout migrated from the stock bar — showed no custom logo.
  function registryWidgetId(name) {
    var id = canonicalWidgetId(name)
    var widgets = barWidgetRegistry ? barWidgetRegistry.widgets : null
    if (id === "omarchy.menu" && widgets && widgets[menuWidgetModuleId]) return menuWidgetModuleId
    return id
  }

  function expandPath(path) {
    return BarModel.expandPath(path, home)
  }

  function customModuleSafeName(name) {
    return BarModel.customModuleSafeName(name)
  }

  function customModuleType(entry) {
    return BarModel.customModuleType(entry)
  }

  function customModuleSource(entry) {
    var source = BarModel.customModulePath(entry, home, omarchyConfigDir)
    return source ? Util.fileUrl(source) : ""
  }

  Component.onCompleted: {
    applyBarConfig()
    probeQuickState()
    probeWeather()
    refreshNotificationRows()
  }

  // Revealing the indicators widens their section, which can slide a neighbour
  // under a stationary pointer. Collapsing on that un-hover would move it back
  // out and re-open the peek, so hold until the pointer leaves the bar.
  function setCenterSectionHovered(hovered) {
    centerSectionHovered = hovered
    if (hovered) {
      centerSectionRevealTimer.stop()
      centerSectionRevealHeld = true
    } else {
      centerSectionRevealTimer.restart()
    }
  }

  function setBarHovered(hovered) {
    barHoverCount = Math.max(0, barHoverCount + (hovered ? 1 : -1))
    if (barHoverCount === 0) centerSectionRevealTimer.restart()
  }

  Timer {
    id: centerSectionRevealTimer
    interval: 120
    // Collapse only. Opening the peek is the center section's own gesture, done
    // in setCenterSectionHovered, so a timer left pending by a pointer that dipped
    // off the bar and came back cannot reveal indicators it never pointed at.
    onTriggered: if (!root.centerSectionHovered && !root.barHovered) root.centerSectionRevealHeld = false
  }

  function run(command) {
    if (!command) return

    Util.execDetached(command)
  }

  function toggleTransparency() {
    var nextTransparent = !(root.requestedTransparent === true)
    if (!mutateShell(function(config) {
      if (!Util.isPlainObject(config.bar)) config.bar = {}
      config.bar.transparent = nextTransparent
    })) {
      root.setRequestedTransparency(nextTransparent)
    }
  }

  // Right-click on blank bar space / SUPER+B: summon or dismiss the settings
  // panel declared in this plugin's manifest (kind "panel"). The scoped shell
  // API the host injects can be destroyed under us by the host's plugin-API
  // pruning (Omarchy 4.0.3), so when it is missing or refuses, fall back to
  // the host CLI toggle.
  function openSettingsPanel() {
    if (root.shell && typeof root.shell.toggle === "function" && root.shell.toggle("skal.bar")) return
    console.warn("skal.bar: shell API toggle unavailable, falling back to host IPC")
    Util.execArgv(["omarchy-shell", "shell", "toggle", "skal.bar"])
  }

  function rawLayoutSection(config, region) {
    if (!Util.isPlainObject(config.bar)) config.bar = {}
    if (!Util.isPlainObject(config.bar.layout)) config.bar.layout = {}
    if (!Array.isArray(config.bar.layout[region])) config.bar.layout[region] = []

    return config.bar.layout[region]
  }

  function rawEntryIndex(entries, name) {
    for (var i = 0; i < entries.length; i++) {
      if (root.entryId(entries[i]) === name) return i
    }

    return -1
  }

  function moveModuleInConfig(config, fromRegion, fromName, toRegion, beforeName) {
    var fromEntries = rawLayoutSection(config, fromRegion)
    var toEntries = rawLayoutSection(config, toRegion)
    var fromIndex = rawEntryIndex(fromEntries, fromName)
    if (fromIndex < 0) return false

    var toIndex = beforeName ? rawEntryIndex(toEntries, beforeName) : toEntries.length
    if (toIndex < 0) toIndex = toEntries.length

    if (fromRegion === toRegion && fromIndex === toIndex) return false

    var movedEntry = fromEntries[fromIndex]
    fromEntries.splice(fromIndex, 1)

    if (fromRegion === toRegion && fromIndex < toIndex) toIndex -= 1
    if (toIndex < 0) toIndex = 0
    if (toIndex > toEntries.length) toIndex = toEntries.length
    if (fromRegion === toRegion && fromIndex === toIndex) {
      fromEntries.splice(fromIndex, 0, movedEntry)
      return false
    }

    toEntries.splice(toIndex, 0, movedEntry)
    return true
  }

  function dropBarModule(source, toRegion, beforeName) {
    if (!source || !source.region || !source.moduleName || !toRegion) return false
    if (source.region === toRegion && source.moduleName === beforeName) return false

    var changed = false
    mutateShell(function(config) {
      changed = moveModuleInConfig(config, source.region, source.moduleName, toRegion, beforeName)
    })
    return changed
  }

  function moduleDropAtScene(scenePoint, sourceSlot) {
    var sourceWindow = root.slotWindow(sourceSlot) || root.barDragWindow
    if (sourceWindow && sourceWindow.contentItem) {
      var barPoint = sourceWindow.contentItem.mapFromItem(null, scenePoint.x, scenePoint.y)
      if (barPoint.x < 0 || barPoint.x > sourceWindow.contentItem.width ||
          barPoint.y < 0 || barPoint.y > sourceWindow.contentItem.height)
        return null
    }

    var candidates = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || slot === sourceSlot || !slot.visible || slot.width <= 0 || slot.height <= 0) continue
      if (sourceWindow && !root.sameWindow(root.slotWindow(slot), sourceWindow)) continue

      var slotPoint = { x: slot.x, y: slot.y }
      try {
        slotPoint = slot.mapToItem(null, 0, 0)
      } catch (e) {
      }

      candidates.push({
        slot: slot,
        x: slotPoint.x,
        y: slotPoint.y,
        width: slot.width,
        height: slot.height
      })
    }

    return BarModel.nearestDropTarget(candidates, scenePoint, root.vertical)
  }

  function visibleModuleSlot(region, name, sourceSlot) {
    var sourceWindow = root.slotWindow(sourceSlot) || root.barDragWindow
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || slot === sourceSlot || slot.region !== region || slot.moduleName !== name ||
          !slot.visible || slot.width <= 0 || slot.height <= 0) continue
      if (sourceWindow && !root.sameWindow(root.slotWindow(slot), sourceWindow)) continue
      return slot
    }

    return null
  }

  function nextVisibleModuleName(region, afterName, sourceSlot) {
    var entries = layoutEntries(region)
    var found = false
    for (var i = 0; i < entries.length; i++) {
      var name = entryId(entries[i])
      if (!found) {
        found = name === afterName
        continue
      }

      if (visibleModuleSlot(region, name, sourceSlot)) return name
    }

    return ""
  }

  function dropBarModuleAtTarget(sourceSlot, targetSlot, afterTarget) {
    if (!sourceSlot || !targetSlot) return false

    var beforeName = afterTarget ? nextVisibleModuleName(targetSlot.region, targetSlot.moduleName, sourceSlot) : targetSlot.moduleName
    return dropBarModule(sourceSlot, targetSlot.region, beforeName)
  }

  function moduleTargetClickable(target) {
    return target
      && target.visible !== false
      && target.opacity !== 0
      && target.interactive !== false
      && target.pressable !== false
      && target.concealed !== true
      && typeof target.triggerPress === "function"
  }

  function moduleClickTargetAt(slot, localX, localY) {
    for (var i = clickTargets.length - 1; i >= 0; i--) {
      var target = clickTargets[i]
      if (!moduleTargetClickable(target)) continue

      var targetPoint = { x: localX, y: localY }
      try {
        targetPoint = slot.mapToItem(target, localX, localY)
      } catch (e) {
        continue
      }

      if (targetPoint.x >= 0 && targetPoint.x <= target.width &&
          targetPoint.y >= 0 && targetPoint.y <= target.height) {
        return target
      }
    }

    if (moduleTargetClickable(slot.activeItem)) return slot.activeItem
    return null
  }

  function pressModuleClickTarget(slot, button, localX, localY) {
    var target = moduleClickTargetAt(slot, localX, localY)
    if (!target) return false

    target.triggerPress(button)
    return true
  }

  function colorHex(colorValue) {
    var c = colorValue
    if (typeof c === "string") c = Qt.color(c)
    function hexChannel(value) {
      var s = Math.round(Util.clamp(value, 0, 1) * 255).toString(16)
      return s.length < 2 ? "0" + s : s
    }
    return "#" + hexChannel(c.r) + hexChannel(c.g) + hexChannel(c.b)
  }

  function setRequestedTransparency(value) {
    var nextTransparent = value === true
    requestedTransparent = nextTransparent
    if (!nextTransparent) {
      foregroundAnimationEnabled = false
      useTransparentForeground = false
      transparent = false
      transparentForeground = themeForeground
      restoreForegroundAnimation()
      return
    }
    scheduleTransparentForegroundRefresh()
  }

  function restoreForegroundAnimation() {
    Qt.callLater(function() {
      Qt.callLater(function() { root.foregroundAnimationEnabled = true })
    })
  }

  function scheduleTransparentForegroundRefresh() {
    if (!requestedTransparent) {
      transparentForeground = themeForeground
      return
    }
    transparentForegroundTimer.restart()
  }

  function refreshTransparentForeground() {
    if (!requestedTransparent || transparentForegroundProc.running) return

    transparentForegroundProc.command = [
      "omarchy-bar-text-color",
      root.position,
      String(root.barSize),
      colorHex(root.themeForeground),
      colorHex(root.themeContrastForeground)
    ]
    transparentForegroundProc.running = true
  }

  onRequestedTransparentChanged: scheduleTransparentForegroundRefresh()
  onPositionChanged: scheduleTransparentForegroundRefresh()
  onThemeForegroundChanged: scheduleTransparentForegroundRefresh()
  onThemeContrastForegroundChanged: scheduleTransparentForegroundRefresh()

  Timer {
    id: transparentForegroundTimer
    interval: 120
    repeat: false
    onTriggered: root.refreshTransparentForeground()
  }

  Process {
    id: transparentForegroundProc
    stdout: SplitParser {
      onRead: function(line) {
        var value = String(line || "").trim()
        if (!/^#[0-9A-Fa-f]{6}$/.test(value)) return

        root.foregroundAnimationEnabled = false
        root.transparentForeground = value
        if (root.requestedTransparent) {
          root.useTransparentForeground = true
          root.transparent = true
        }
        root.restoreForegroundAnimation()
      }
    }
  }

  FileView {
    path: root.stateHome + "/omarchy/current"
    watchChanges: true
    printErrors: false
    onFileChanged: root.scheduleTransparentForegroundRefresh()
  }

  function runProcess(process) {
    if (!process.running)
      process.running = true
  }

  function showTooltip(target, text) {
    clearTooltip()

    if (!targetTooltipHovered(target) || !text) {
      tooltipRequest += 1
      return
    }

    var request = tooltipRequest + 1
    tooltipRequest = request
    pendingTooltipTarget = target
    pendingTooltipText = text

    Qt.callLater(function() {
      if (request !== tooltipRequest) return
      if (!targetTooltipHovered(pendingTooltipTarget)) {
        clearTooltip()
        return
      }
      tooltipTarget = pendingTooltipTarget
      tooltipText = pendingTooltipText
      pendingTooltipTarget = null
      pendingTooltipText = ""
      tooltipTimer.restart()
    })
  }

  function hideTooltip(target) {
    if (tooltipTarget !== target && pendingTooltipTarget !== target) return

    tooltipRequest += 1
    clearTooltip()
  }

  Timer {
    id: tooltipTimer
    interval: 400
    onTriggered: {
      if (root.targetTooltipHovered(root.tooltipTarget)) root.tooltipShown = true
      else root.clearTooltip()
    }
  }

  Timer {
    interval: 100
    running: root.tooltipShown
    repeat: true
    onTriggered: if (!root.targetTooltipHovered(root.tooltipTarget)) root.hideTooltip(root.tooltipTarget)
  }

  // Presence of the `bar-off` flag = bar hidden. Watching the parent toggles
  // directory because FileView can't observe a file that doesn't exist yet,
  // and the flag is created/removed by `omarchy-toggle-bar`.
  Process {
    id: barHiddenProbe
    running: true
    command: ["bash", "-c", "[[ -f $HOME/.local/state/omarchy/toggles/bar-off ]] && echo yes || echo no"]
    stdout: SplitParser { onRead: function(line) { root.barHidden = String(line).trim() === "yes" } }
  }
  FileView {
    path: root.home + "/.local/state/omarchy/toggles"
    watchChanges: true
    printErrors: false
    onFileChanged: barHiddenProbe.running = true
  }

  // The directory watch can permanently stop delivering events after flag
  // changes land in quick succession, stranding the bar off screen until the
  // shell restarts. `omarchy-toggle-bar` nudges this after flipping the flag
  // so the probe re-reads it even when the watch has gone quiet.
  IpcHandler {
    target: "omarchy.bar"

    // Start rather than restart: a probe already in flight was launched by the
    // directory watch after the flag flipped, so its answer is current, and
    // killing it here can swallow the result entirely.
    function syncHidden(): void {
      barHiddenProbe.running = true
    }
  }

  // The menu widget's quick action panel exists once per bar surface, so its
  // own IpcHandler would only answer on whichever monitor's copy registered
  // the target first — with more than one screen the hotkey would pop the
  // panel somewhere other than where the user is. The bar is a singleton, so
  // it owns the target instead and resolves the focused monitor's copy the
  // same way shell.summon/toggle do (findPanelSlot -> pickPanelSlot). The
  // widget's Panel sets manageIpc: false to keep this the only registration.
  IpcHandler {
    target: "skal.bar.controls"

    function open(): void {
      var item = root.findPanelWidget(root.menuWidgetModuleId)
      if (item) item.open()
    }

    function close(): void {
      var item = root.findPanelWidget(root.menuWidgetModuleId)
      if (item) item.close()
    }

    function toggle(): void {
      var item = root.findPanelWidget(root.menuWidgetModuleId)
      if (item) item.toggleControls()
    }

    // Aliases matching the stock Panel IPC surface, for callers written
    // against omarchy's per-widget panels. Self-contained rather than
    // delegating to the siblings above: an unqualified open()/close() in
    // here resolves against the IpcHandler itself, which reads as recursion.
    function show(): void {
      var item = root.findPanelWidget(root.menuWidgetModuleId)
      if (item) item.open()
    }

    function hide(): void {
      var item = root.findPanelWidget(root.menuWidgetModuleId)
      if (item) item.close()
    }

    // Dictation is the one quick action with no service to watch; this runs
    // the toggle and lets the notifier announce the resulting daemon state.
    function dictation(): void {
      actionNotifier.toggleDictation()
    }

    // Dismiss every quick-menu notification (toasts + recorded history) —
    // exposed for a keybinding, same shape as the siblings above.
    function dismissAll(): void {
      root.dismissAllNotificationRows()
    }

    // Pin or unpin a section's hidden-widget reveal (left, center, right;
    // empty = the tray's section) — for a keybinding, and for scripted
    // screenshots of the open state.
    function toggleReveal(region: string): string {
      var key = String(region || "") === "" ? root.traySection : String(region)
      if (key !== "left" && key !== "center" && key !== "right") return "unknown region"
      root.toggleRegionPinned(key)
      return root.hiddenPinnedByRegion[key] ? "open" : "closed"
    }
  }

  // ---- Quick-action ground truth -----------------------------------
  // Omarchy 4.0.3 can destroy the scoped shell API it injects (plugin-API
  // pruning during registry churn), which silently kills every service
  // binding the quick menu tiles and indicator dots read. The state files
  // and probes below are what the host itself persists and watches, so the
  // bar treats them as the source of truth for display; live service
  // objects are only used to APPLY toggles while they happen to be alive
  // (they keep the host's in-memory state consistent), with the omarchy CLI
  // as the fallback.
  property bool dndState: false
  property bool stayAwakeState: false
  property bool nightlightState: false
  property bool dictationActive: false
  property var notificationRows: []
  property var hiddenNotificationKeys: ({})
  property var weatherReport: null
  property real weatherAt: 0
  property var weatherLocation: ({ name: "", latitude: null, longitude: null })
  // Third-party weather response bound: curl stops mid-stream at this size and
  // the collector rejects anything larger before JSON.parse.
  readonly property int weatherMaxBytes: 262144
  // Notification rows are third-party application data. Bound before parse:
  // the host caps live.json at 100 rows of 16 KiB and history.json at 100
  // rows of 4 KiB, so anything past these sizes is not the host's file.
  // Rows keep 24 entries and cut each string before it reaches the panel.
  readonly property int notificationMaxRows: 24
  readonly property int notificationMaxLiveBytes: 2 * 1024 * 1024
  readonly property int notificationMaxHistoryBytes: 512 * 1024
  readonly property int notificationMaxTextChars: 2000

  readonly property string notificationsStateDir: stateHome + "/omarchy/notifications"

  function liveServiceFor(id) {
    return shell && typeof shell.firstPartyServiceFor === "function"
      ? shell.firstPartyServiceFor(id) : null
  }

  function toggleQuickDnd() {
    var s = liveServiceFor("omarchy.notifications")
    if (s && typeof s.setDoNotDisturb === "function") s.setDoNotDisturb(!s.doNotDisturb)
    else Util.execArgv(["omarchy-shell", "-q", "notifications", "toggleDnd"])
  }

  function toggleQuickNightlight() {
    var s = liveServiceFor("omarchy.nightlight")
    if (s && typeof s.setNightlight === "function") s.setNightlight(!s.enabled)
    else Util.execArgv(["omarchy", "toggle", "nightlight"])
    nightlightProbeDelay.restart()
  }

  function toggleQuickStayAwake() {
    var s = liveServiceFor("omarchy.idle")
    // idleEnabled is the complement of stayAwake, so passing the current
    // stayAwake flips it (the same dance the stock indicator does).
    if (s && typeof s.setIdleEnabled === "function") s.setIdleEnabled(s.stayAwake)
    else Util.execArgv(["omarchy", "toggle", "idle"])
    stayAwakeProbeDelay.restart()
  }

  // Re-probe everything with no watchable file (nightlight lives in
  // hyprsunset, dictation in the voxtype daemon). The panel calls this on
  // every open; files cover the rest continuously.
  function probeQuickState() {
    if (!stayAwakeProbe.running) stayAwakeProbe.running = true
    if (!nightlightProbe.running) nightlightProbe.running = true
    if (typeof actionNotifier.probeDictation === "function") actionNotifier.probeDictation()
  }

  Process {
    id: stayAwakeProbe
    command: ["bash", "-c",
      "[[ -f \"$HOME/.local/state/omarchy/indicators/stay-awake\" ]] && echo yes || echo no"]
    stdout: SplitParser {
      onRead: function(line) { root.stayAwakeState = String(line).trim() === "yes" }
    }
  }

  Process {
    id: nightlightProbe
    command: ["omarchy", "toggle", "nightlight", "--status"]
    stdout: SplitParser {
      onRead: function(line) {
        var raw = String(line).trim()
        if (raw.indexOf("{") !== 0) return
        try { root.nightlightState = JSON.parse(raw).enabled === true } catch (e) {}
      }
    }
  }

  // hyprsunset applies asynchronously; give the toggle a beat before probing.
  Timer {
    id: nightlightProbeDelay
    interval: 900
    onTriggered: if (!nightlightProbe.running) nightlightProbe.running = true
  }

  // Omarchy 4.5 keeps do-not-disturb in notifications/quiet.json (4.0 used
  // notifications.json, which no longer exists — the tile never updated).
  FileView {
    id: dndStateFile
    printErrors: false
    watchChanges: true
    path: root.notificationsStateDir + "/quiet.json"
    onFileChanged: reload()
    onLoaded: {
      var raw = text()
      if (raw.length > 4096) return
      try { root.dndState = JSON.parse(raw).dnd === true } catch (e) {}
    }
  }

  // Stay-awake is a flag file's existence, which a file watcher can't see
  // appear; re-probe shortly after our own toggle, and the open panel polls
  // (quickStatePoll) for changes made elsewhere.
  Timer {
    id: stayAwakeProbeDelay
    interval: 300
    onTriggered: if (!stayAwakeProbe.running) stayAwakeProbe.running = true
  }

  // While a quick panel is open, re-probe the state that has no watchable
  // file, so toggles made by hotkeys or the CLI show without reopening.
  property int quickPanelsOpen: 0
  Timer {
    id: quickStatePoll
    interval: 1500
    repeat: true
    running: root.quickPanelsOpen > 0
    onTriggered: root.probeQuickState()
  }

  // ---- Notification list -------------------------------------------
  // Omarchy 4.5 persists notifications as two JSON arrays in
  // ~/.local/state/omarchy/notifications/: live.json (on screen, oldest
  // first) and history.json (closed, newest first). Watching both files
  // gives a live, machine-wide list with no service object. (4.0 kept one
  // file per toast; reading 4.5's directory that way turned quiet.json into
  // a blank row and found no notifications at all.)
  function notificationRowKey(row) {
    if (!row) return ""
    if (row.key) return "k:" + row.key
    return "t:" + row.app + "|" + row.summary + "|" + row.timestamp
  }

  function refreshNotificationRows() {
    liveNotificationsFile.reload()
    historyNotificationsFile.reload()
  }

  function clipText(value) {
    var text = value === undefined || value === null ? "" : String(value)
    return text.length > notificationMaxTextChars ? text.substring(0, notificationMaxTextChars) : text
  }

  function parseNotificationFile(raw, maxBytes) {
    var text = String(raw || "")
    if (text === "" || text.length > maxBytes) return []
    try {
      var rows = JSON.parse(text)
      return rows instanceof Array ? rows : []
    } catch (e) {
      return []
    }
  }

  function notificationRowFrom(entry, live) {
    if (!Util.isPlainObject(entry)) return null
    var ts = Number(entry.ts)
    return {
      key: /^[A-Za-z0-9_-]{1,120}$/.test(String(entry.key || "")) ? String(entry.key) : "",
      app: clipText(entry.app),
      glyph: String(entry.glyph || "").substring(0, 4),
      summary: clipText(entry.summary),
      body: clipText(entry.body),
      // 4.5 stores seconds; the panel's relative time reads milliseconds.
      timestamp: isFinite(ts) && ts > 0 ? Math.round(ts * 1000) : 0,
      live: live
    }
  }

  function rebuildNotificationRows() {
    var live = parseNotificationFile(liveNotificationsFile.text(), notificationMaxLiveBytes)
    var history = parseNotificationFile(historyNotificationsFile.text(), notificationMaxHistoryBytes)
    var rows = []
    for (var i = live.length - 1; i >= 0 && rows.length < notificationMaxRows * 2; i--) {
      var l = notificationRowFrom(live[i], true)
      if (l) rows.push(l)
    }
    for (var j = 0; j < history.length && rows.length < notificationMaxRows * 2; j++) {
      var h = notificationRowFrom(history[j], false)
      if (h) rows.push(h)
    }
    applyNotificationRows(rows)
  }

  function applyNotificationRows(rows) {
    if (!(rows instanceof Array)) return
    var kept = []
    var seen = ({})
    var present = ({})
    for (var i = 0; i < rows.length; i++) {
      var key = notificationRowKey(rows[i])
      present[key] = true
      if (hiddenNotificationKeys[key] || seen[key]) continue
      seen[key] = true
      if (kept.length < notificationMaxRows) kept.push(rows[i])
    }
    notificationRows = kept

    // Dismissed keys only matter while their row is still on disk; drop the
    // rest once the host has aged it out (history keeps 24 hours).
    var prune = ({})
    var changed = false
    for (var k in hiddenNotificationKeys) {
      if (present[k]) prune[k] = true
      else changed = true
    }
    if (changed) {
      hiddenNotificationKeys = prune
      persistHiddenNotificationKeys()
    }
  }

  function hideNotificationKeys(keys) {
    var hidden = ({})
    for (var k in hiddenNotificationKeys) hidden[k] = true
    for (var i = 0; i < keys.length; i++) if (keys[i]) hidden[keys[i]] = true
    hiddenNotificationKeys = hidden
    persistHiddenNotificationKeys()
    rebuildNotificationRows()
  }

  function dismissNotificationRow(row) {
    if (!row) return
    // Live toasts close through the host, landing in history under the same
    // key; history has no removal IPC, so a dismissed row stays hidden here.
    // The summary never lands in a process argument, where another local
    // user could read it: it goes to the helper over stdin, and the helper
    // speaks to the shell's own IPC socket (scripts/dismiss-toast).
    if (row.live === true && row.summary) {
      liveToastDismissProc.pendingSummary = String(row.summary)
      liveToastDismissProc.running = true
    }
    hideNotificationKeys([notificationRowKey(row)])
  }

  function dismissAllNotificationRows() {
    var keys = []
    for (var i = 0; i < notificationRows.length; i++) keys.push(notificationRowKey(notificationRows[i]))
    Util.execArgv(["omarchy-shell", "-q", "notifications", "dismissAll"])
    hideNotificationKeys(keys)
  }

  // Dismissed keys persist so history rows stay dismissed across restarts.
  function persistHiddenNotificationKeys() {
    var keys = Object.keys(hiddenNotificationKeys).slice(-400)
    dismissedNotificationsFile.setText(JSON.stringify(keys) + "\n")
  }

  // Closes a live toast without its summary passing through a process
  // argument. The helper is a fixed program; only the summary is dynamic,
  // and it travels over stdin (see scripts/dismiss-toast).
  Process {
    id: liveToastDismissProc
    command: [Qt.resolvedUrl("scripts/dismiss-toast").toString().replace(/^file:\/\//, "")]
    stdinEnabled: true
    property string pendingSummary: ""
    onStarted: {
      write(pendingSummary + "\n")
      pendingSummary = ""
    }
  }

  FileView {
    id: dismissedNotificationsFile
    printErrors: false
    atomicWrites: true
    path: root.stateHome + "/skal-bar/dismissed-notifications.json"
    onLoaded: {
      var raw = text()
      if (raw.length > 65536) return
      try {
        var keys = JSON.parse(raw)
        if (!(keys instanceof Array)) return
        var hidden = ({})
        for (var i = 0; i < keys.length && i < 400; i++)
          if (typeof keys[i] === "string" && keys[i].length <= 200) hidden[keys[i]] = true
        root.hiddenNotificationKeys = hidden
        root.rebuildNotificationRows()
      } catch (e) {}
    }
  }

  FileView {
    id: liveNotificationsFile
    printErrors: false
    watchChanges: true
    path: root.notificationsStateDir + "/live.json"
    onFileChanged: reload()
    onLoaded: root.rebuildNotificationRows()
    onLoadFailed: root.rebuildNotificationRows()
  }

  FileView {
    id: historyNotificationsFile
    printErrors: false
    watchChanges: true
    path: root.notificationsStateDir + "/history.json"
    onFileChanged: reload()
    onLoaded: root.rebuildNotificationRows()
    onLoadFailed: root.rebuildNotificationRows()
  }

  // ---- Weather -------------------------------------------------------
  // Same sources as the stock weather panel: the location file (when set)
  // and a wttr.in current-conditions fetch, kept alive on the bar so the
  // per-monitor menu copies share one request.
  readonly property var weatherCurrent: weatherReport && weatherReport.current_condition
    && weatherReport.current_condition.length > 0 ? weatherReport.current_condition[0] : null
  readonly property var weatherArea: weatherReport && weatherReport.nearest_area
    && weatherReport.nearest_area[0] ? weatherReport.nearest_area[0] : null
  readonly property string weatherCountry: weatherArea && weatherArea.country
    && weatherArea.country[0] ? weatherArea.country[0].value : ""
  readonly property bool weatherImperial: WeatherModel.shouldUseImperial("", Qt.locale().name, weatherCountry)
  readonly property bool weatherIsNight: {
    var h = new Date().getHours()
    return h < 7 || h >= 19
  }
  readonly property string weatherIcon: weatherCurrent
    ? WeatherModel.iconForCode(weatherCurrent.weatherCode, weatherIsNight) : "󰼰"
  readonly property string weatherTemp: weatherCurrent
    ? WeatherModel.formatTemp(weatherImperial ? weatherCurrent.temp_F : weatherCurrent.temp_C, weatherImperial) : ""
  readonly property string weatherCondition: weatherCurrent && weatherCurrent.weatherDesc
    && weatherCurrent.weatherDesc[0] ? weatherCurrent.weatherDesc[0].value : ""
  readonly property string weatherPlace: weatherLocation.name
    || (weatherArea && weatherArea.areaName && weatherArea.areaName[0]
      ? weatherArea.areaName[0].value : "")
  readonly property string weatherWind: weatherCurrent && weatherCurrent.windspeedKmph !== undefined
    ? (weatherImperial ? weatherCurrent.windspeedMiles + " mph" : weatherCurrent.windspeedKmph + " km/h") : ""

  function probeWeather() {
    if (!weatherProc.running) weatherProc.running = true
  }

  FileView {
    id: weatherLocationFile
    printErrors: false
    watchChanges: true
    path: root.stateHome + "/omarchy/settings/weather.json"
    onFileChanged: reload()
    onLoaded: {
      var next = WeatherModel.parseLocationFile(text())
      weatherLocation = next
      probeWeather()
    }
    onLoadFailed: weatherLocation = WeatherModel.parseLocationFile("")
  }

  Process {
    id: weatherProc
    command: ["curl", "-fsS", "--max-time", "8", "--max-filesize",
      String(root.weatherMaxBytes), "https://wttr.in/"
      + WeatherModel.wttrLocationQuery(root.weatherLocation.name, root.weatherLocation.latitude,
          root.weatherLocation.longitude)
      + "?format=j1"]
    // wttr.in answers with pretty-printed multi-line JSON, so collect the
    // whole response rather than parse per line. It is untrusted third-party
    // input in a long-lived process: --max-filesize stops curl mid-stream,
    // and curl < 7.84 ignores that flag without a content-length, so the
    // length guard below rejects oversized bodies before JSON.parse.
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw.indexOf("{") !== 0) return
        if (raw.length > root.weatherMaxBytes) return
        try {
          root.weatherReport = JSON.parse(raw)
          root.weatherAt = Date.now()
        } catch (e) {}
      }
    }
  }

  Timer {
    interval: 15 * 60 * 1000
    running: true
    repeat: true
    onTriggered: root.probeWeather()
  }

  // Toggle notifications for the quick actions. On the bar, not the menu
  // widget, so each toggle toasts once per machine rather than once per
  // monitor.
  ActionNotifier {
    id: actionNotifier
    shell: root.shell
    barHost: root
  }

  function announceDictationToggle() {
    actionNotifier.toggleDictation()
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      BarPanel {
        required property var modelData

        screen: modelData
      }
    }
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      DragGhostPanel {
        required property var modelData

        screen: modelData
        ghostScreen: modelData
      }
    }
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      BarMoveGhostPanel {
        required property var modelData

        screen: modelData
        ghostScreen: modelData
      }
    }
  }

  component BarPanel: PanelWindow {
    id: barWindow

    // Hiding parks the bar just past its screen edge instead of unmapping it.
    // Unmapping frees the layer surface and the whole scene graph, so every
    // reveal has to rebuild them — new surface, re-shaped glyphs, re-uploaded
    // textures — which measures ~150ms against ~20ms to tear down. Parking
    // keeps the surface alive, so showing is only a margin change.
    visible: true
    // Auto exclusion keeps window tops tracking the bar's real geometry:
    // the reserved zone includes the bar's layer margins, so a floating
    // (offset) or taller/shorter bar moves window tops accordingly, with
    // Hyprland's gaps_out landing between the bar and the windows.
    exclusionMode: root.barHidden ? ExclusionMode.Ignore : ExclusionMode.Auto

    margins {
      top: root.barHidden && root.position === "top" ? -root.barSize : (root.position === "top" || root.vertical ? root.barMargin : 0)
      bottom: root.barHidden && root.position === "bottom" ? -root.barSize : (root.position === "bottom" || root.vertical ? root.barMargin : 0)
      left: root.barHidden && root.position === "left" ? -root.barSize : (root.position === "left" || !root.vertical ? root.barMargin : 0)
      right: root.barHidden && root.position === "right" ? -root.barSize : (root.position === "right" || !root.vertical ? root.barMargin : 0)
    }

    anchors {
      top: root.position === "top" || root.vertical
      bottom: root.position === "bottom" || root.vertical
      left: root.position === "left" || !root.vertical
      right: root.position === "right" || !root.vertical
    }

    implicitWidth: root.vertical ? root.barSize : 0
    implicitHeight: root.vertical ? 0 : root.barSize
    color: root.transparent || root.shapedBackground ? "transparent" : root.background
    surfaceFormat.opaque: false
    WlrLayershell.namespace: "omarchy-bar"
    WlrLayershell.layer: WlrLayer.Top

    // Shaped backgrounds (radius / translucency / color override) paint here
    // so the window surface itself can stay transparent for real corners.
    Rectangle {
      anchors.fill: parent
      visible: root.shapedBackground
      color: root.backgroundHex !== "" ? root.backgroundHex : root.background
      opacity: root.backgroundOpacity
      radius: Math.min(root.barRadius, Math.min(width, height) / 2)

      Behavior on color {
        enabled: root.foregroundAnimationEnabled
        ColorAnimation { duration: 420; easing.type: Easing.InOutCubic }
      }
    }

    Loader {
      anchors.fill: parent
      sourceComponent: root.vertical ? verticalBar : horizontalBar

      // A child of the loader, not a sibling of the sections: an ancestor stays
      // hovered while the pointer is over a widget, where a sibling would lose
      // hover to the section the pointer entered.
      HoverHandler {
        onHoveredChanged: root.setBarHovered(hovered)
        // Unplugging a monitor destroys its bar without a leave event, which
        // would strand this surface's tally and hold the peek open for good.
        Component.onDestruction: if (hovered) root.setBarHovered(false)
      }
    }

    PopupWindow {
      id: tooltipWindow

      visible: root.tooltipShown && root.tooltipTarget !== null && root.tooltipText !== "" && root.targetBelongsToWindow(root.tooltipTarget, barWindow)
      color: "transparent"
      implicitWidth: Math.ceil(tooltipBubble.implicitWidth)
      implicitHeight: Math.ceil(tooltipBubble.implicitHeight)

      anchor {
        id: tooltipAnchor
        window: barWindow
        adjustment: PopupAdjustment.Slide
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Right
        rect.width: 1
        rect.height: 1

        onAnchoring: {
          var target = root.tooltipTarget
          if (!root.targetBelongsToWindow(target, barWindow)) return

          var popupWidth = tooltipWindow.implicitWidth
          var popupHeight = tooltipWindow.implicitHeight
          var localX = target.width / 2 - popupWidth / 2
          var localY = target.height + 6

          if (root.position === "bottom") {
            localY = -popupHeight - 6
          } else if (root.position === "left") {
            localX = target.width + 6
            localY = target.height / 2 - popupHeight / 2
          } else if (root.position === "right") {
            localX = -popupWidth - 6
            localY = target.height / 2 - popupHeight / 2
          }

          var point = barWindow.contentItem.mapFromItem(target, localX, localY)
          tooltipAnchor.rect.x = Math.round(point.x)
          tooltipAnchor.rect.y = Math.round(point.y)
        }
      }

      BorderSurface {
        id: tooltipBubble
        implicitWidth: tooltipLabel.implicitWidth + 20
        implicitHeight: tooltipLabel.implicitHeight + 14
        color: Commons.Color.tooltip.background
        borderSpec: Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
        radius: Style.cornerRadius

        Text {
          id: tooltipLabel
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: root.tooltipText
          color: Commons.Color.tooltip.text
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          horizontalAlignment: Text.AlignHCenter
          verticalAlignment: Text.AlignVCenter
        }
      }
    }

    Component {
      id: horizontalBar

      Item {
        anchors.fill: parent

        CenterModules { anchors.fill: parent }

        Row {
          anchors.left: parent.left
          anchors.leftMargin: root.sectionEdgePadding
          anchors.verticalCenter: parent.verticalCenter
          spacing: root.widgetSpacing

          LeftModules {}

          HiddenDrawer {
            region: "left"
          }

          SectionToggle {
            region: "left"
          }

          TrayCluster {
            bar: root
            visible: root.traySection === "left"
          }
        }

        Row {
          anchors.right: parent.right
          anchors.rightMargin: root.sectionEdgePadding
          anchors.verticalCenter: parent.verticalCenter
          spacing: root.widgetSpacing

          TrayCluster {
            bar: root
            visible: root.traySection === "right"
          }

          SectionToggle {
            region: "right"
          }

          HiddenDrawer {
            region: "right"
          }

          RightModules {}
        }
      }
    }

    Component {
      id: verticalBar

      Item {
        anchors.fill: parent

        CenterModules { anchors.fill: parent }

        Column {
          anchors.top: parent.top
          anchors.topMargin: root.sectionEdgePadding
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: root.widgetSpacing

          LeftModules {}

          HiddenDrawer {
            region: "left"
          }

          SectionToggle {
            region: "left"
          }

          TrayCluster {
            bar: root
            visible: root.traySection === "left"
          }
        }

        Column {
          anchors.bottom: parent.bottom
          anchors.bottomMargin: root.sectionEdgePadding
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: root.widgetSpacing

          TrayCluster {
            bar: root
            visible: root.traySection === "right"
          }

          SectionToggle {
            region: "right"
          }

          HiddenDrawer {
            region: "right"
          }

          RightModules {}
        }
      }
    }
  }

  Component { id: emptyModuleComponent; Item { implicitWidth: 0; implicitHeight: 0; visible: false } }

  component DragGhostPanel: PanelWindow {
    id: ghostWindow

    required property var ghostScreen
    readonly property bool screenMatches: root.barDragScreen === ghostScreen ||
      (root.barDragScreen && ghostScreen && root.barDragScreen.name && ghostScreen.name && root.barDragScreen.name === ghostScreen.name)
    readonly property bool active: root.barDragSource && root.barDragScreen && screenMatches
    readonly property var sourceItem: root.barDragSource ? root.barDragSource.activeItem : null
    readonly property int ghostPadding: Style.space(1)
    readonly property int ghostWidth: sourceItem ? Math.max(1, Math.ceil(sourceItem.width)) : 1
    readonly property int ghostHeight: sourceItem ? Math.max(1, Math.ceil(sourceItem.height)) : 1

    visible: active && sourceItem !== null
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-bar-drag-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Visual-only drag feedback. Keep the input region empty so the ghost can
    // sit under the cursor without stealing the MouseArea's active pointer grab.
    mask: Region {}

    Item {
      visible: ghostWindow.visible
      x: Math.round(root.barDragScreenX - root.barDragOffsetX - ghostWindow.ghostPadding)
      y: Math.round(root.barDragScreenY - root.barDragOffsetY - ghostWindow.ghostPadding)
      width: ghostWindow.ghostWidth + ghostWindow.ghostPadding * 2
      height: ghostWindow.ghostHeight + ghostWindow.ghostPadding * 2

      BorderSurface {
        anchors.fill: parent
        color: root.transparent ? "transparent" : root.background
        borderSpec: Border.flat(root.barForeground, 1)
        radius: Math.min(Style.cornerRadius, height / 2)
        opacity: root.transparent ? 0.45 : 0.94
      }

      Image {
        anchors.fill: parent
        anchors.margins: ghostWindow.ghostPadding
        source: root.barDragImageUrl
        fillMode: Image.Stretch
        smooth: true
        opacity: 0.84
      }
    }

    Rectangle {
      readonly property var targetRect: root.barDragTargetGeometry

      visible: ghostWindow.active && targetRect !== null
      x: targetRect ? Math.round(targetRect.x) : 0
      y: targetRect ? Math.round(targetRect.y) : 0
      width: targetRect ? targetRect.width : 0
      height: targetRect ? targetRect.height : 0
      color: Commons.Color.accent
      radius: Math.min(width, height) / 2
    }
  }

  component BarMoveGhostPanel: PanelWindow {
    id: moveGhostWindow

    required property var ghostScreen
    readonly property bool screenMatches: root.barMoveScreen === ghostScreen ||
      (root.barMoveScreen && ghostScreen && root.barMoveScreen.name && ghostScreen.name && root.barMoveScreen.name === ghostScreen.name)
    visible: root.barMoveActive && screenMatches
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-bar-move-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Visual-only preview of the candidate edge. Keep the input region empty
    // so the overlay never steals the gesture area's active pointer grab.
    mask: Region {}

    // One fixed-geometry slab per edge, crossfaded on candidate changes.
    // Resizing a single slab between edges repaints mid-transition and
    // flickers; fading between static ones does not.
    Repeater {
      model: ["top", "bottom", "left", "right"]

      BorderSurface {
        id: edgeSlab

        required property string modelData
        readonly property bool edgeVertical: modelData === "left" || modelData === "right"
        readonly property int edgeSize: edgeVertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal

        x: modelData === "right" ? parent.width - edgeSize : 0
        y: modelData === "bottom" ? parent.height - edgeSize : 0
        width: edgeVertical ? edgeSize : parent.width
        height: edgeVertical ? parent.height : edgeSize
        color: root.transparent ? "transparent" : root.background
        borderSpec: Border.flat(root.barForeground, 1)
        visible: opacity > 0
        opacity: root.barMoveCandidate === modelData ? (root.transparent ? 0.45 : 0.7) : 0

        Behavior on opacity {
          NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
      }
    }
  }

  function findCenterAnchorEntry() {
    var entries = root.layoutEntries("center")
    var idx = root.entryIndex(entries, root.centerAnchor)
    return idx === -1 ? null : entries[idx]
  }

  component LeftModules: ModuleList {
    entries: root.shownEntries("left")
    region: "left"
  }

  component RightModules: ModuleList {
    entries: root.shownEntries("right")
    region: "right"
  }

  component CenterModules: Item {
    id: centerRoot

    // Hidden entries never render inline here — the section's HiddenDrawer
    // (placed after the group) owns them.
    readonly property var entries: root.shownEntries("center")
    readonly property bool hasAnchor: root.entryIndex(entries, root.centerAnchor) !== -1
    readonly property var anchorEntry: root.findCenterAnchorEntry()

    Loader {
      anchors.fill: parent
      sourceComponent: root.vertical ? verticalCenterModules : horizontalCenterModules
    }

    Component {
      id: horizontalCenterModules

      Item {
        anchors.fill: parent

        CenterGestureArea { anchors.fill: parent }

        HoverHandler {
          onHoveredChanged: root.setCenterSectionHovered(hovered)
        }

        Row {
          visible: !centerRoot.hasAnchor
          anchors.centerIn: parent
          spacing: root.widgetSpacing

          ModuleList {
            entries: centerRoot.entries
            region: "center"
          }

          HiddenDrawer {
            region: "center"
          }

          SectionToggle {
            region: "center"
          }
        }

        ModuleList {
          visible: centerRoot.hasAnchor
          entries: root.entriesBefore(centerRoot.entries, root.centerAnchor)
          region: "center"
          anchors.right: centerAnchorModule.left
          anchors.verticalCenter: centerAnchorModule.verticalCenter
        }

        ModuleSlot {
          id: centerAnchorModule
          visible: centerRoot.hasAnchor
          entry: centerRoot.anchorEntry
          region: "center"
          anchors.centerIn: parent
        }

        Row {
          visible: centerRoot.hasAnchor
          spacing: root.widgetSpacing
          anchors.left: centerAnchorModule.right
          anchors.verticalCenter: centerAnchorModule.verticalCenter

          ModuleList {
            id: centerAfterList
            entries: root.entriesAfter(centerRoot.entries, root.centerAnchor)
            region: "center"
          }

          HiddenDrawer {
            region: "center"
          }

          SectionToggle {
            region: "center"
          }
        }
      }
    }

    Component {
      id: verticalCenterModules

      Item {
        anchors.fill: parent

        CenterGestureArea { anchors.fill: parent }

        HoverHandler {
          onHoveredChanged: root.setCenterSectionHovered(hovered)
        }

        Column {
          visible: !centerRoot.hasAnchor
          anchors.centerIn: parent
          spacing: root.widgetSpacing

          ModuleList {
            entries: centerRoot.entries
            region: "center"
          }

          HiddenDrawer {
            region: "center"
          }

          SectionToggle {
            region: "center"
          }
        }

        ModuleList {
          visible: centerRoot.hasAnchor
          entries: root.entriesBefore(centerRoot.entries, root.centerAnchor)
          region: "center"
          anchors.bottom: centerAnchorModule.top
          anchors.horizontalCenter: centerAnchorModule.horizontalCenter
        }

        ModuleSlot {
          id: centerAnchorModule
          visible: centerRoot.hasAnchor
          entry: centerRoot.anchorEntry
          region: "center"
          anchors.centerIn: parent
        }

        Column {
          visible: centerRoot.hasAnchor
          spacing: root.widgetSpacing
          anchors.top: centerAnchorModule.bottom
          anchors.horizontalCenter: centerAnchorModule.horizontalCenter

          ModuleList {
            entries: root.entriesAfter(centerRoot.entries, root.centerAnchor)
            region: "center"
          }

          HiddenDrawer {
            region: "center"
          }

          SectionToggle {
            region: "center"
          }
        }
      }
    }
  }

  component CenterGestureArea: MouseArea {
    id: gestureArea

    property bool dragging: false
    property bool suppressClick: false
    property real pressedX: 0
    property real pressedY: 0
    readonly property real dragThreshold: Style.space(4)

    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: dragging ? Qt.ClosedHandCursor : Qt.ArrowCursor
    pressAndHoldInterval: 200

    function startDrag(x, y) {
      if (dragging) return
      dragging = true
      root.beginBarMove(root.targetWindow(gestureArea))
      var scenePoint = gestureArea.mapToItem(null, x, y)
      root.updateBarMove(root.windowScreenPoint(scenePoint, root.barMoveWindow))
    }

    onPressed: function(mouse) {
      dragging = false
      suppressClick = false
      pressedX = mouse.x
      pressedY = mouse.y
    }

    onPressAndHold: function(mouse) {
      // A widget above us propagates its composed press-and-hold down here without
      // ever handing over the grab, so we'd get no release or cancel to end the move.
      if (!gestureArea.pressed) return
      if (mouse.button !== Qt.LeftButton) return
      startDrag(mouse.x, mouse.y)
    }

    onPositionChanged: function(mouse) {
      if (!(mouse.buttons & Qt.LeftButton)) return

      if (!dragging) {
        var distance = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
        if (distance < dragThreshold) return
        startDrag(mouse.x, mouse.y)
        return
      }

      var scenePoint = gestureArea.mapToItem(null, mouse.x, mouse.y)
      root.updateBarMove(root.windowScreenPoint(scenePoint, root.barMoveWindow))
    }

    onReleased: function(mouse) {
      if (!dragging) return
      dragging = false
      suppressClick = true
      root.finishBarMove()
      mouse.accepted = true
    }

    onCanceled: {
      dragging = false
      suppressClick = false
      root.clearBarMove()
    }

    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) {
        root.openSettingsPanel()
        mouse.accepted = true
        return
      }

      if (suppressClick) {
        suppressClick = false
        mouse.accepted = true
      }
    }

    onDoubleClicked: function(mouse) {
      if (suppressClick) {
        suppressClick = false
        return
      }
      if (mouse.button === Qt.LeftButton) {
        root.toggleTransparency()
        mouse.accepted = true
      }
    }
  }

  // The section's sliding reveal: a clipping container whose width animates
  // between zero and its content, with the content anchored to the inner
  // edge — the same reveal mechanic as the tray drawer. Hover-hidden
  // widgets render inside; always-hidden ones render nowhere.
  component HiddenDrawer: Item {
    id: drawer

    property string region: ""
    readonly property var drawerEntries: root.revealEntries(region)
    readonly property bool open: drawerEntries.length > 0 && root.regionRevealed(region)
    property real progress: open ? 1 : 0

    // Direction depends on the section: right-section drawers grow leftward
    // (content pinned right), left/center drawers grow rightward.
    readonly property bool growLeft: region === "right"
    readonly property real contentBreadth: root.vertical
      ? (content.item ? content.item.implicitHeight : 0)
      : (content.item ? content.item.implicitWidth : 0)

    Behavior on progress {
      NumberAnimation { duration: 350; easing.type: Easing.OutCubic }
    }

    clip: true
    visible: drawerEntries.length > 0
    width: root.vertical ? (root.barSize) : contentBreadth * progress
    height: root.vertical ? contentBreadth * progress : root.barSize

    ModuleList {
      id: content
      entries: drawer.drawerEntries
      region: drawer.region
      revealDrawer: true
      anchors.right: !root.vertical && drawer.growLeft ? parent.right : undefined
      anchors.left: !root.vertical && !drawer.growLeft ? parent.left : undefined
      anchors.verticalCenter: !root.vertical ? parent.verticalCenter : undefined
      anchors.bottom: root.vertical && drawer.growLeft ? parent.bottom : undefined
      anchors.top: root.vertical && !drawer.growLeft ? parent.top : undefined
      anchors.horizontalCenter: root.vertical ? parent.horizontalCenter : undefined
    }
  }

  // A section's chevron adjacent to its drawer. Suppressed in the tray's
  // section, where the tray chevron owns the toggle.
  component SectionToggle: Item {
    id: toggleRoot

    property string region: ""
    readonly property bool active: root.sectionHasHidden(region)
      && !(root.trayEnabled && region === root.traySection)

    implicitWidth: active ? sectionChevron.implicitWidth : 0
    implicitHeight: active ? sectionChevron.implicitHeight : 0
    width: implicitWidth
    height: implicitHeight
    visible: active

    SectionChevron {
      id: sectionChevron
      anchors.fill: parent
      region: toggleRoot.region
      active: toggleRoot.active
    }
  }

  component ModuleList: Loader {
    id: moduleListRoot

    property var entries: []
    property string region: ""
    // Drawers host always-expanded slots; the container animates exposure.
    property bool revealDrawer: false
    readonly property bool hasHidden: root.sectionHasHidden(region)

    visible: entries.length > 0
    // A hidden list must not build its modules. The center section declares
    // both an anchored and an unanchored arrangement and shows whichever
    // fits, so leaving the other one loaded mounts every center module
    // twice — two IPC handlers registered for the same target, two clocks
    // ticking, two of every timer and fetch behind them.
    active: visible && entries.length > 0
    sourceComponent: root.vertical ? verticalModuleList : horizontalModuleList
    width: item ? item.implicitWidth : 0
    height: item ? item.implicitHeight : 0

    Component {
      id: horizontalModuleList

      Row {
        spacing: root.widgetSpacing

        Repeater {
          model: moduleListRoot.entries

          ModuleSlot {
            required property var modelData
            entry: modelData
            region: moduleListRoot.region
            slotInDrawer: moduleListRoot.revealDrawer
          }
        }

      }
    }

    Component {
      id: verticalModuleList

      Column {
        spacing: root.widgetSpacing

        Repeater {
          model: moduleListRoot.entries

          ModuleSlot {
            required property var modelData
            entry: modelData
            region: moduleListRoot.region
            slotInDrawer: moduleListRoot.revealDrawer
          }
        }

      }
    }
  }

  // Per-region reveal toggle rendered at the inner edge of each section
  // that holds hidden widgets — suppressed in the tray's section, where the
  // tray cluster chevron owns the exposure. Click pins/unpins this region's
  // reveal; hovering latches it open until the pointer leaves the bar.
  component SectionChevron: Item {
    id: chevronRoot

    property string region: ""
    property bool active: false

    readonly property bool open: root.regionRevealed(region)
    readonly property string icon: root.revealIconFor(region)
    // Chevrons and arrows swing open; glyph icons (dots, bars) crossfade
    // into an X instead.
    readonly property bool swings: icon !== "⋯" && icon !== "≡"

    implicitWidth: active ? Math.max(iconBtn.implicitWidth, xBtn.implicitWidth) : 0
    implicitHeight: active ? Math.max(iconBtn.implicitHeight, xBtn.implicitHeight) : 0
    width: implicitWidth
    height: implicitHeight
    visible: active

    HoverHandler {
      onHoveredChanged: if (hovered && root.regionRevealMode(chevronRoot.region) !== "click") root.setRegionLatch(chevronRoot.region, true)
    }

    property real swing: open && swings ? (root.vertical ? 90 : 180) : 0
    Behavior on swing {
      NumberAnimation { duration: 350; easing.type: Easing.OutCubic }
    }

    BarIconButton {
      id: iconBtn

      bar: root
      anchors.fill: parent
      text: ""
      hasVisualContent: true
      opacity: chevronRoot.open ? (chevronRoot.swings ? 0.6 : 0) : 1
      enabled: !(chevronRoot.open && !chevronRoot.swings)
      tooltipText: chevronRoot.open ? "Collapse hidden widgets" : "Reveal hidden widgets"

      Behavior on opacity {
        NumberAnimation { duration: 250; easing.type: Easing.OutCubic }
      }

      onPressed: function(button) {
        if (button === Qt.LeftButton) root.toggleRegionPinned(chevronRoot.region)
      }

      RevealGlyph {
        // Exact coordinates: centerIn rounds odd differences off center.
        x: (parent.width - width) / 2
        y: (parent.height - height) / 2
        glyph: chevronRoot.icon
        rotation: (root.vertical ? 90 : 0) + chevronRoot.swing
        color: iconBtn.foreground
        scale: iconBtn.pressScale
      }
    }

    BarIconButton {
      id: xBtn

      bar: root
      anchors.fill: parent
      text: ""
      hasVisualContent: true
      opacity: chevronRoot.open && !chevronRoot.swings ? 1 : 0
      enabled: chevronRoot.open && !chevronRoot.swings
      tooltipText: "Collapse hidden widgets"

      Behavior on opacity {
        NumberAnimation { duration: 250; easing.type: Easing.OutCubic }
      }

      onPressed: function(button) {
        if (button === Qt.LeftButton) root.toggleRegionPinned(chevronRoot.region)
      }

      RevealGlyph {
        // Exact coordinates: centerIn rounds odd differences off center.
        x: (parent.width - width) / 2
        y: (parent.height - height) / 2
        glyph: "✕"
        color: xBtn.foreground
        scale: xBtn.pressScale
      }
    }
  }

  component ModuleSlot: Item {
    id: slot

    required property var entry
    property string region: ""
    readonly property string moduleName: root.entryId(entry)
    readonly property var moduleSettings: root.entrySettings(entry)
    readonly property string customType: root.customModuleType(entry)
    // Re-evaluate when the registry mutates (Component reference changes,
    // plugin enabled/disabled, etc.). Reading the `widgets` property creates
    // the binding dependency — the wrapped function call alone wouldn't.
    readonly property var registryComponent: {
      var w = root.barWidgetRegistry.widgets
      if (customType) return null
      var registryName = root.registryWidgetId(moduleName)
      var entry = w[registryName]
      if (entry && entry.component) return entry.component
      // The plugin's own menu widget (also standing in for "omarchy.menu"
      // entries): the host never compiles it while this plugin is the
      // selected bar, so serve it locally instead of rendering an empty slot.
      if (registryName === root.menuWidgetModuleId) return selfMenuWidgetComponent
      return null
    }
    readonly property bool qmlCustom: customType === "qml"
    readonly property bool commandCustom: customType === "command"
    readonly property bool registered: registryComponent !== null
    readonly property var activeItem: {
      if (registered) return registryLoader.item
      if (qmlCustom) return qmlLoader.item
      return componentLoader.item
    }
    readonly property bool hovered: moduleHover.hovered
    // The tooltip gate reads `tooltipHovered` on the target; exposing the
    // slot's own hover makes the name tooltip race-free at pointer entry
    // (the widget's internal flag updates only after its MouseArea hears
    // about the hover) and works for non-WidgetButton items too.
    readonly property bool tooltipHovered: moduleHover.hovered
    readonly property bool dragSource: root.barDragSource === slot
    readonly property bool panelOpen: root.activePopout === slot.activeItem
    // Bartender hiding: entries with "hidden": true|"hover"|"always"
    // collapse to zero size until revealed (hover or chevron pin).
    // "always" stays collapsed even while the rest are revealed.
    readonly property string hiddenState: root.entryHiddenState(entry)
    readonly property bool collapsed: !slotInDrawer && hiddenState !== "shown"
      && (hiddenState === "always" || !root.regionRevealed(slot.region))
    // Assigned by the enclosing ModuleList's Repeater context below.
    property bool slotInDrawer: false
    // Modules bigger than the mark they want (a text label in a padded slot,
    // a multi-line stack on a vertical bar) can say how long the open-panel
    // dot should be along the bar, so it tracks what the module paints
    // instead of a fraction of whatever slot it happens to fill.
    readonly property real panelIndicatorExtent: {
      var key = root.vertical ? "openPanelIndicatorHeight" : "openPanelIndicatorWidth"
      var hint = activeItem && key in activeItem ? activeItem[key] : undefined
      if (hint !== undefined && hint !== null && hint > 0) return Math.round(hint)
      return Math.max(Style.space(10), Math.round((root.vertical ? slot.height : slot.width) * 0.55))
    }
    visible: !collapsed
    implicitWidth: !collapsed && activeItem && activeItem.visible ? (root.vertical ? root.barSize : activeItem.implicitWidth) : 0
    implicitHeight: !collapsed && activeItem && activeItem.visible ? activeItem.implicitHeight : 0
    width: implicitWidth
    height: implicitHeight
    z: modulePointer.dragging ? 100 : 0

    Component.onCompleted: root.registerModuleSlot(slot)
    Component.onDestruction: {
      if (root.barDragSource === slot) root.clearBarDrag()
      root.unregisterModuleSlot(slot)
    }

    HoverHandler {
      id: moduleHover
      onHoveredChanged: {
        if (hovered) root.showWidgetNameTooltip(slot)
        else {
          root.hideTooltip(slot)
          if (slot.activeItem) root.hideTooltip(slot.activeItem)
        }
      }
    }

    BorderSurface {
      visible: slot.dragSource
      anchors.fill: parent
      anchors.margins: Style.space(1)
      color: root.transparent ? "transparent" : root.background
      borderSpec: Border.flat(root.barForeground, 1)
      radius: Math.min(Style.cornerRadius, height / 2)
      opacity: root.transparent ? 0.22 : 0.32
    }

    Loader {
      id: componentLoader
      active: !slot.qmlCustom && !slot.registered
      sourceComponent: slot.commandCustom ? customCommandModuleComponent : emptyModuleComponent
      anchors.fill: parent
      opacity: slot.dragSource ? 0.22 : 1.0
      onLoaded: {
        slot.injectProps()
        Qt.callLater(slot.injectProps)
      }
    }

    Loader {
      id: registryLoader
      active: slot.registered
      sourceComponent: slot.registered ? slot.registryComponent : null
      anchors.fill: parent
      opacity: slot.dragSource ? 0.22 : 1.0
      onLoaded: {
        slot.injectProps()
        Qt.callLater(slot.injectProps)
      }
    }

    Loader {
      id: qmlLoader
      active: slot.qmlCustom
      source: slot.qmlCustom ? root.customModuleSource(slot.entry) : ""
      anchors.fill: parent
      opacity: slot.dragSource ? 0.22 : 1.0
      onLoaded: {
        slot.injectProps()
        Qt.callLater(slot.injectProps)
      }
    }

    Rectangle {
      id: openPanelIndicator

      readonly property int inset: Style.space(2)

      visible: opacity > 0
      opacity: slot.panelOpen && !slot.dragSource ? 0.9 : 0
      color: Commons.Color.accent
      radius: Math.min(width, height) / 2
      width: root.vertical ? Style.space(2) : slot.panelIndicatorExtent
      height: root.vertical ? slot.panelIndicatorExtent : Style.space(2)
      // The mark sits on the module's inner edge — the one facing the
      // desktop — so it underlines a top bar, overlines a bottom one, and
      // points inward from a left or right one. It reads as pointing at the
      // panel that opens on that side.
      x: root.vertical
        ? (root.position === "left" ? parent.width - width - inset : inset)
        : Math.round((parent.width - width) / 2)
      y: root.vertical
        ? Math.round((parent.height - height) / 2)
        : (root.position === "top" ? parent.height - height - inset : inset)
      z: 50

      Behavior on opacity {
        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
      }
    }

    MouseArea {
      id: modulePointer

      property bool dragging: false
      property bool suppressClick: false
      property real pressedX: 0
      property real pressedY: 0
      readonly property bool canReorder: Util.isPlainObject(root.shellConfigDoc.bar)
      readonly property real dragThreshold: Style.space(4)

      anchors.fill: parent
      acceptedButtons: Qt.LeftButton
      enabled: slot.visible && slot.width > 0 && slot.height > 0
      propagateComposedEvents: true
      cursorShape: root.moduleClickTargetAt(slot, mouseX, mouseY) ? Qt.PointingHandCursor : Qt.ArrowCursor
      // Do not assign drag.target here: ModuleSlot is owned by Row/Column
      // positioners, and mutating slot.x/slot.y can leave stale offsets that
      // make neighboring modules overlap after a small aborted drag.

      onPressed: function(mouse) {
        dragging = false
        suppressClick = false
        pressedX = mouse.x
        pressedY = mouse.y
        root.clearBarDrag()
      }

      onPositionChanged: function(mouse) {
        if (!canReorder || !(mouse.buttons & Qt.LeftButton)) return

        var distance = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
        if (distance >= dragThreshold) {
          if (!dragging) {
            root.barDragWindow = root.targetWindow(slot.activeItem) || root.targetWindow(slot)
            root.barDragScreen = root.barDragWindow ? root.barDragWindow.screen : null
            root.barDragOffsetX = pressedX
            root.barDragOffsetY = pressedY
            root.captureBarDragGhost(slot)
            root.barDragSource = slot
          }
          dragging = true
          root.hideTooltip(slot.activeItem)
        }

        if (dragging) {
          var scenePoint = slot.mapToItem(null, mouse.x, mouse.y)
          var screenPoint = root.barDragScreenPoint(scenePoint)
          root.barDragSceneX = scenePoint.x
          root.barDragSceneY = scenePoint.y
          root.barDragScreenX = screenPoint.x
          root.barDragScreenY = screenPoint.y

          var drop = root.moduleDropAtScene(scenePoint, slot)
          root.barDragTarget = drop ? drop.slot : null
          root.barDragAfter = drop ? drop.after : false
          root.barDragTargetGeometry = drop ? root.dropMarkerRect(drop.slot, drop.after) : null
        }
      }

      onReleased: function(mouse) {
        var wasDragging = dragging
        var targetSlot = root.barDragTarget
        var afterTarget = root.barDragAfter

        if (wasDragging) suppressClick = true

        dragging = false
        root.clearBarDrag()

        if (wasDragging && targetSlot) {
          root.dropBarModuleAtTarget(slot, targetSlot, afterTarget)
          mouse.accepted = true
        } else if (!wasDragging) {
          mouse.accepted = false
        }
      }

      onCanceled: {
        dragging = false
        suppressClick = false
        root.clearBarDrag()
      }

      onClicked: function(mouse) {
        if (suppressClick) {
          suppressClick = false
          mouse.accepted = true
          return
        }

        if (!root.pressModuleClickTarget(slot, mouse.button, mouse.x, mouse.y)) mouse.accepted = false
      }
    }

    onActiveItemChanged: Qt.callLater(injectProps)
    onModuleSettingsChanged: injectProps()

    function injectProps() {
      var target = activeItem
      if (!target) return
      if ("bar" in target) target.bar = root
      if ("moduleName" in target) target.moduleName = moduleName
      if ("settings" in target) target.settings = moduleSettings
    }

    Component {
      id: customCommandModuleComponent
      CustomCommandModule { entry: slot.entry }
    }
  }

  component CustomCommandModule: WidgetButton {
    id: customRoot

    required property var entry
    readonly property string moduleName: root.entryId(entry)
    readonly property var settings: root.entrySettings(entry)
    property string outputText: ""
    property string outputTooltip: ""
    property bool outputActive: false

    function setting(name, fallback) {
      var value = settings ? settings[name] : undefined
      return value === undefined || value === null ? fallback : value
    }

    function update(raw) {
      var data = Util.parseModuleJson(raw)
      var klass = data.class || data.alt || ""

      outputText = data.text || String(raw || "").trim()
      outputTooltip = data.tooltip || String(setting("tooltip", ""))
      outputActive = klass === "active" || (Array.isArray(klass) && klass.indexOf("active") !== -1)
    }

    bar: root
    text: outputText || String(setting("text", ""))
    tooltipText: outputTooltip || String(setting("tooltip", ""))
    active: outputActive
    keepSpace: setting("keepSpace", false) === true
    horizontalMargin: Number(setting("horizontalMargin", 7.5))
    verticalPadding: Number(setting("verticalPadding", 6))
    fontSize: Number(setting("fontSize", 12))

    onPressed: function(button) {
      var command = ""
      if (button === Qt.RightButton)
        command = String(setting("onRightClick", ""))
      else if (button === Qt.MiddleButton)
        command = String(setting("onMiddleClick", ""))
      else
        command = String(setting("onClick", ""))

      if (command) root.run(command)
    }

    Process {
      id: customProc
      command: ["bash", "-lc", String(customRoot.setting("exec", ""))]
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: customRoot.update(text)
      }
    }

    Timer {
      interval: Math.max(1, Number(customRoot.setting("interval", 5))) * 1000
      running: String(customRoot.setting("exec", "")) !== ""
      repeat: true
      triggeredOnStart: true
      onTriggered: root.runProcess(customProc)
    }
  }
}
