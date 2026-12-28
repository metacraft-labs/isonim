import isonim/editor/views/view_lifecycle
## IsoNim Editor — Vector Graphics Editor View.
##
## Embedded SVG editor for design system symbols (icons, illustrations).
## Left: tool palette. Center: SVG canvas with grid. Right: properties
## (stroke, fill, transform). Bottom: layers panel.

import std/[options, sequtils, strutils]

import isonim/core/[signals, computation, owner, batch]
import isonim/dsl/ui
import isonim/editor/viewmodels
import isonim/editor/types
import isonim/editor/views/ct_icons
import isonim/editor/views/choice_row
import isonim/editor/vector_readout

when defined(js):
  import isonim/editor/browser_vector_adapter

const
  bgBase = "var(--isonim-bg-base, #F7F5F0)"
  bgSurface = "var(--isonim-bg-surface, #F2EFE9)"
  bgSidebar = "var(--isonim-bg-sidebar, #FAF8F4)"
  bgCard = "var(--isonim-bg-card, #FCFBF8)"
  border = "var(--isonim-border, #E5E0D7)"
  borderFaint = "var(--isonim-border-faint, #ECE8E1)"
  textPrimary = "var(--isonim-text-primary, #1D1C1A)"
  textSecondary = "var(--isonim-text-secondary, #4A4742)"
  textMuted = "var(--isonim-text-muted, #646058)"
  textDim = "var(--isonim-text-dim, #66625A)"
  accent = "var(--isonim-accent, #775403)"
  accentOn = "var(--isonim-accent-on, #FFFFFF)"
  accentPillBg = "var(--isonim-accent-pill-bg, #FCEEB0)"
  noStrokeDetail = "\xE2\x80\x94"
    ## An em dash: what the stroke's width, cap and join rows show when no
    ## stroke is drawn.
  noStrokeReason = "No stroke is drawn, so it has no width, cap or join."
  noLayersNote = "No layers. This symbol draws no shapes; draw one with " &
    "a shape tool to add a layer."

proc extractSvgViewBoxSize(svg: string): tuple[w, h: string] =
  let lt = svg.find("<svg")
  if lt >= 0:
    let gt = svg.find('>', lt)
    if gt > lt:
      let svgTag = svg[lt ..< gt]
      let wAttr = svgAttrValue(svgTag, "width").replace("px", "").strip()
      let hAttr = svgAttrValue(svgTag, "height").replace("px", "").strip()
      if wAttr.len > 0 and hAttr.len > 0 and "%" notin wAttr and "%" notin hAttr:
        return (wAttr, hAttr)
      let vb = svgAttrValue(svgTag, "viewBox")
      if vb.len > 0:
        let parts = vb.splitWhitespace()
        if parts.len == 4:
          return (parts[2], parts[3])
  ("64", "64")

type
  ToolDef = object
    name: string
    glyph: string     ## Text face, only where the CodeTracer set has no icon.
    iconName: string  ## ``ct*`` constant name (``data-icon``).
    icon: string      ## CodeTracer icon SVG; empty = gap, ``glyph`` shows.
    shortcut: string

proc vectorTools(): seq[ToolDef] =
  @[
    ToolDef(name: "Select", iconName: "ctExtCursorArrow",
            icon: ctExtCursorArrow, shortcut: "V"),
    ToolDef(name: "Pen", iconName: "ctExtEditPen", icon: ctExtEditPen,
            shortcut: "P"),
    ToolDef(name: "Pencil", iconName: "ctExtEditPencil", icon: ctExtEditPencil,
            shortcut: "N"),
    # GAP: the CodeTracer set has no rectangle shape icon.
    ToolDef(name: "Rectangle", glyph: "\xE2\x96\xAD", shortcut: "R"), # ▭
    ToolDef(name: "Ellipse", iconName: "ctExtGeometricCircle",
            icon: ctExtGeometricCircle, shortcut: "O"),
    ToolDef(name: "Polygon", iconName: "ctExtGeometricPolygon",
            icon: ctExtGeometricPolygon, shortcut: "Y"),
    ToolDef(name: "Star", iconName: "ctExtFavoriteStar",
            icon: ctExtFavoriteStar, shortcut: "S"),
    ToolDef(name: "Line", iconName: "ctUiLine", icon: ctUiLine, shortcut: "L"),
    ToolDef(name: "Text", iconName: "ctExtTextType", icon: ctExtTextType,
            shortcut: "T"),
    # GAP: no path / node-edit icon in the CodeTracer set.
    ToolDef(name: "Path Edit", glyph: "\xE2\x97\x87", shortcut: "A"), # ◇
  ]

func vectorToolAt(index: int): VectorTool =
  case index
  of 0: vtSelect
  of 1: vtPen
  of 2: vtPencil
  of 3: vtRectangle
  of 4: vtEllipse
  of 5: vtPolygon
  of 6: vtStar
  of 7: vtLine
  of 8: vtText
  else: vtPathEdit

proc vectorToolHandler(vm: EditorVM; tool: VectorTool): proc() =
  let captured = tool
  result = proc() = vm.setVectorTool(captured)

proc makeVectorLayerSelectHandler(sig: Signal[int]; vm: EditorVM;
    index: int; syncVmSymbol: bool): proc() =
  let capturedSig = sig
  let capturedVm = vm
  let capturedIdx = index
  let capturedSync = syncVmSymbol
  result = proc() =
    capturedSig.val = capturedIdx
    if capturedSync:
      discard capturedVm.selectVectorSymbol(capturedIdx)

proc bindVectorLayerRowState[R, E](r: R; node: E; sig: Signal[int];
    index: int) =
  let capturedNode = node
  let capturedSig = sig
  let capturedIdx = index
  createRenderEffect proc() =
    let on = capturedSig.val == capturedIdx
    r.setAttribute(capturedNode, "aria-selected", if on: "true" else: "false")
    r.setStyle(capturedNode, "background-color",
      if on: accentPillBg else: "transparent")

proc vectorLayerHandler(vm: EditorVM; index: int): proc() =
  let captured = index
  result = proc() = discard vm.selectVectorSymbol(captured)

proc isActiveVectorTool(vm: EditorVM; tool: VectorTool): bool =
  vm.vectorEditor.activeTool.val == tool

proc isSelectedVectorLayer(vm: EditorVM; index: int): bool =
  vm.vectorEditor.selectedSymbol.val == index

proc bindVectorToolState[R, E](r: R; node: E; vm: EditorVM;
    tool: VectorTool) =
  let captured = tool
  createRenderEffect proc() =
    let isActive = vm.isActiveVectorTool(captured)
    r.setAttribute(node, "aria-pressed", if isActive: "true" else: "false")
    r.setStyle(node, "background-color",
        if isActive: accent else: "transparent")
    r.setStyle(node, "color", if isActive: accentOn else: textMuted)

proc bindVectorLayerState[R, E](r: R; node: E; vm: EditorVM; index: int) =
  let captured = index
  createRenderEffect proc() =
    let isSelected = vm.isSelectedVectorLayer(captured)
    r.setAttribute(node, "aria-selected", if isSelected: "true" else: "false")
    r.setStyle(node, "background-color",
      if isSelected: accentPillBg else: "transparent")

proc bindVectorSourceState[R, E](r: R; node: E; vm: EditorVM) =
  ## Source write state, exposed on the toolbar. There is no Save control
  ## (editor spec "Saving"): a vector edit is written automatically, so this
  ## is status, not an affordance.
  createRenderEffect proc() =
    r.setAttribute(node, "data-vector-source-stage",
      $vm.workspaceEditStage.val)
    r.setAttribute(node, "data-vector-pending-source-edits",
      $vm.inspector.pendingSourceEdits.val.len)

proc renderVectorEditor*[R, E](r: R; vm: EditorVM): E =
  ## M-EVP-6 note: the vector editor keeps its own top toolbar (title +
  ## boolean ops + zoom + Export SVG; source write state as attributes) because the shared chrome
  ## bar is hidden while the vector view is active (`shell.nim` sets
  ## `display: none` on `chromeBarEl` for `evVectorEditor`). The
  ## acceptance "exactly one top bar above the view body" already holds
  ## for the vector editor — there is no duplicate to drop. M-EVP-8
  ## tracks the broader vector-affordance refactor (boolean ops, export,
  ## usage-context panel).
  let tools = vectorTools()
  var fabricHost: E
  var refusalNote: E
  let vectorRefusal = createSignal("")

  let container = ui(r):
    tdiv(class = "editor-preview",
          `data-vector-editor` = "true",
          flex = "1", display = "flex", flex_direction = "column",
          min_width = "0", height = "100%",
          background_color = bgBase):

      # Top toolbar
      var backBtn: E
      var symbolNameLabel: E
      var toolbar: E
      tdiv(ref = toolbar, display = "flex", align_items = "center",
            justify_content = "space-between",
            height = "44px", min_height = "44px", padding = "0 16px",
            background_color = bgCard,
            `data-vector-editor-toolbar` = "true",
            border_bottom = "1px solid " & border):
        tdiv(display = "flex", align_items = "center", gap = "10px"):
          # M-EVP-8: back affordance. Only rendered when the vector
          # editor is active; the shell's view-stack effect already
          # gates the whole subtree on ``evVectorEditor`` so the
          # button is intrinsically scoped to the right view.
          tdiv(ref = backBtn,
                `data-vector-editor-back` = "true",
                `role` = "button", tabindex = "0",
                `aria-label` = "Close vector editor",
                display = "flex", align_items = "center",
                justify_content = "center",
                width = "26px", height = "26px",
                border_radius = "4px", cursor = "pointer",
                color = textSecondary, font_size = "16px",
                background_color = bgSurface,
                border = "1px solid " & border):
            r.newCtIconHost(ctUiChevronLeft)
          span(font_size = "13px", font_weight = "600", color = textPrimary):
            text "Vector Editor"
          span(ref = symbolNameLabel,
                font_size = "11px", color = textDim):
            text "\xE2\x80\x94 check-icon.svg"
          # The shared chrome is hidden in the vector workspace, so its
          # sidebar toggle belongs in this workspace's sole toolbar.
          button(`type` = "button", `aria-label` = "Toggle right sidebar",
                 title = "Toggle right sidebar", cursor = "pointer",
                 color = textSecondary, background_color = "transparent",
                 border = "0", padding = "4px",
                 display = "inline-flex", align_items = "center",
                 onclick = proc() = vm.togglePanel(epInspector)):
            r.newCtIconHost(ctUiSidebarRight)
        # Boolean operations are delegated to Paper.js, a supplemental path backend.
        tdiv(display = "flex", align_items = "center", gap = "2px",
              background_color = bgSurface, border_radius = "6px",
              padding = "3px", border = "1px solid " & border):
          for op in [("Union", "boolean-unite", "Union"),
              ("Sub", "boolean-subtract", "Subtract"),
              ("Inter", "boolean-intersect", "Intersect"),
              ("Excl", "boolean-exclude", "Exclude")]:
            let opLabel = op[0]
            let opAction = op[1]
            tdiv(padding = "4px 8px", border_radius = "4px",
                  font_size = "10px", font_weight = "500",
                  color = textSecondary, cursor = "pointer",
                  `role` = "button", tabindex = "0",
                  `aria-label` = "Vector " & opLabel,
                  `data-vector-action` = opAction,
                  title = op[2]):
              text opLabel
        # Zoom / export
        tdiv(display = "flex", align_items = "center", gap = "8px"):
          span(font_size = "11px", color = textMuted):
            text "100%"
          tdiv(padding = "4px 10px", border_radius = "4px",
                font_size = "11px", font_weight = "500",
                background_color = "var(--isonim-accent-button, #ECC930)",
                color = "var(--isonim-accent-on-button, #1D1C1A)",
                cursor = "pointer"):
            text "Export SVG"
          block:
            r.bindVectorSourceState(toolbar, vm)
            # The browser adapter's "saved" marker follows the automatic
            # write: a successful transaction that carried a vector plan.
            when isDomViewHost(E):
              createRenderEffect proc() =
                let written = vm.workspaceEditPatches.val
                if vm.workspaceEditStage.val == wesClean and
                    written.anyIt(it.plan.originDetail.startsWith(
                      "vector-symbol:")):
                  markFabricVectorSourceSaved(fabricHost)

      block:
        # M-EVP-8: wire the back affordance + reactive symbol-name label.
        let close = proc() = vm.closeVectorEditor()
        r.addEventListener(backBtn, "click", close)
        # A role="button" has no keyboard activation of its own. Enter and
        # Space run the action and cancel that key; Tab and arrows do not.
        r.bindChoiceKeyboard(backBtn, true, close)
        let capturedVm = vm
        createRenderEffect proc() =
          let target = capturedVm.vectorEditorTarget.val
          let label =
            if target.isSome:
              "\xE2\x80\x94 " & target.get.name
            else:
              ""
          r.setTextContent(symbolNameLabel, label)

  # Main area: tool palette + canvas + properties
  let mainArea = ui(r):
    tdiv(flex = "1", display = "flex", overflow = "hidden")

  # Left: Tool palette
  let toolPalette = ui(r):
    tdiv(width = "44px", min_width = "44px",
          display = "flex", flex_direction = "column",
          align_items = "center", gap = "2px",
          padding = "8px 0",
          background_color = bgSidebar,
          border_right = "1px solid " & border)

  for i, tool in tools:
    let tGlyph = tool.glyph
    let tIconName = tool.iconName
    let tIcon = tool.icon
    let tName = tool.name
    let toolKind = vectorToolAt(i)
    let chooseTool = vectorToolHandler(vm, toolKind)
    let toolBtn = ui(r):
      tdiv(width = "32px", height = "32px",
            display = "flex", align_items = "center", justify_content = "center",
            border_radius = "6px", cursor = "pointer",
            font_size = "14px",
            transition = "background-color 0.1s",
            background_color = (if vm.isActiveVectorTool(
                toolKind): accent else: "transparent"),
            color = (if vm.isActiveVectorTool(
                toolKind): accentOn else: textMuted)):
        if tIcon.len > 0:
          newCtIconHostNamed(r, tIconName, tIcon)
        else:
          text tGlyph
    r.setAttribute(toolBtn, "role", "button")
    r.setAttribute(toolBtn, "tabindex", "0")
    r.setAttribute(toolBtn, "aria-label", "Select " & tName & " vector tool")
    r.addEventListener(toolBtn, "click", chooseTool)
    r.bindChoiceKeyboard(toolBtn, true, chooseTool)
    r.bindVectorToolState(toolBtn, vm, toolKind)
    r.appendChild(toolPalette, toolBtn)

  # Separator
  let sep = ui(r):
    tdiv(width = "20px", height = "1px",
          background_color = border, margin = "4px 0")
  r.appendChild(toolPalette, sep)

  # Grid / snap toggles
  let gridBtn = ui(r):
    tdiv(width = "32px", height = "32px",
          display = "flex", align_items = "center", justify_content = "center",
          border_radius = "6px", cursor = "pointer",
          font_size = "10px", color = accent,
          background_color = bgSurface):
      r.newCtIconHost(ctExtEditGrid)
  r.setAttribute(gridBtn, "role", "button")
  r.setAttribute(gridBtn, "tabindex", "0")
  r.setAttribute(gridBtn, "aria-label", "Toggle vector grid")
  createRenderEffect proc() =
    r.setAttribute(gridBtn, "aria-pressed",
      if vm.vectorEditor.showGrid.val: "true" else: "false")
    r.setStyle(gridBtn, "background-color",
      if vm.vectorEditor.showGrid.val: bgSurface else: "transparent")
    r.setStyle(gridBtn, "color",
      if vm.vectorEditor.showGrid.val: accent else: textMuted)
  let toggleGrid = proc() =
    vm.vectorEditor.showGrid.val = not vm.vectorEditor.showGrid.val
  r.addEventListener(gridBtn, "click", toggleGrid)
  r.bindChoiceKeyboard(gridBtn, true, toggleGrid)
  r.appendChild(toolPalette, gridBtn)

  let snapBtn = ui(r):
    tdiv(width = "32px", height = "32px",
          display = "flex", align_items = "center", justify_content = "center",
          border_radius = "6px", cursor = "pointer",
          color = textMuted):
      r.newCtIconHost(ctExtEditMagnet)
  r.setAttribute(snapBtn, "role", "button")
  r.setAttribute(snapBtn, "tabindex", "0")
  r.setAttribute(snapBtn, "aria-label", "Toggle vector snap")
  createRenderEffect proc() =
    r.setAttribute(snapBtn, "aria-pressed",
      if vm.vectorEditor.snapToGrid.val: "true" else: "false")
    r.setStyle(snapBtn, "background-color",
      if vm.vectorEditor.snapToGrid.val: bgSurface else: "transparent")
    r.setStyle(snapBtn, "color",
      if vm.vectorEditor.snapToGrid.val: accent else: textMuted)
  let toggleSnap = proc() =
    vm.vectorEditor.snapToGrid.val = not vm.vectorEditor.snapToGrid.val
  r.addEventListener(snapBtn, "click", toggleSnap)
  r.bindChoiceKeyboard(snapBtn, true, toggleSnap)
  r.appendChild(toolPalette, snapBtn)

  r.appendChild(mainArea, toolPalette)

  # Center: Fabric-backed SVG Canvas
  var artboardMetaEl: E
  var layersListHost: E
  let canvas = ui(r):
    tdiv(flex = "1", display = "flex", flex_direction = "column",
          overflow = "hidden"):

      tdiv(flex = "1", position = "relative",
            background_color = bgBase,
            background_image = "linear-gradient(" & borderFaint &
            " 1px, transparent 1px), linear-gradient(90deg, " & borderFaint &
            " 1px, transparent 1px)",
            background_size = "16px 16px",
            display = "flex", flex_direction = "column",
            # `safe` centring: a canvas wider or taller than the area
            # overflows towards the end, where the area scrolls to it,
            # never past the start, where no scrolling reaches.
            align_items = "safe center", justify_content = "safe center",
            overflow = "auto", padding = "28px 24px 28px 36px"):

        # The column takes the canvas area's width, up to the widest
        # canvas's own width and margin: its action row wraps to the width
        # that is on screen, so no action is out of view and reaching one
        # never scrolls the canvas. The canvas keeps its size (the adapter
        # sizes the host to it); a narrower area scrolls to show the rest.
        tdiv(display = "flex", flex_direction = "column", gap = "12px",
              align_items = "safe center", width = "100%", max_width = "760px",
              min_width = "0"):
          tdiv(display = "flex", align_items = "center",
                justify_content = "space-between", flex_wrap = "wrap",
                width = "100%", gap = "10px", padding = "0 2px"):
            span(ref = artboardMetaEl, font_size = "11px", font_weight = "500",
                  color = textSecondary, letter_spacing = "0.01em",
                  white_space = "nowrap"):
              text "Artboard · 64 × 64 px"
            # Every toolbar action of the editor spec's vector editor (fill,
            # stroke, duplicate, delete, transform, import, the path-node
            # edits and the path history, zoom and export), in five clusters
            # (View / Fill+Stroke / Object / Path / History+Export) divided
            # by hairlines. The clusters wrap inside the column, and a
            # cluster wraps its buttons, so every action stays on screen.
            tdiv(display = "flex", align_items = "center", gap = "0",
                  flex_wrap = "wrap", row_gap = "8px",
                  `data-vector-action-row` = "true"):
              const actionClusters: array[5, seq[(string, string)]] = [
                @[("import-sample", "Import"), ("zoom-in", "Zoom in"),
                  ("zoom-out", "Zoom out"), ("pan-right", "Pan")],
                @[("set-fill", "Recolor Fill"), ("set-stroke", "Stroke")],
                @[("duplicate", "Duplicate"), ("delete", "Delete"),
                  ("group", "Group"), ("ungroup", "Ungroup"),
                  ("transform-selection", "Transform")],
                @[("move-segment", "Move segment"), ("path-insert", "Add node"),
                  ("path-delete-node", "Delete node"),
                  ("path-convert-smooth", "Smooth node"),
                  ("path-handle-drag", "Drag handle"),
                  ("path-nudge-right", "Nudge node")],
                @[("path-undo", "Undo"), ("path-redo", "Redo"),
                  ("export", "Export")],
              ]
              for ci, cluster in actionClusters:
                let isLast = ci == actionClusters.high
                tdiv(display = "flex", gap = "4px", flex_wrap = "wrap",
                      padding = "0 10px 0 0",
                      margin_right = (if isLast: "0" else: "10px"),
                      border_right = (
                        if isLast: "0"
                        else: "1px solid " & border),
                      `data-vector-action-cluster` = $ci):
                  for item in cluster:
                    let actionName = item[0]
                    let actionLabel = item[1]
                    tdiv(`role` = "button", tabindex = "0",
                          `aria-label` = "Vector " & actionName,
                          `data-vector-action` = actionName,
                          padding = "3px 9px", border_radius = "5px",
                          background_color = bgSurface,
                          border = "1px solid " & border,
                          color = textSecondary, font_size = "11px",
                          font_weight = "500",
                          white_space = "nowrap",
                          cursor = "pointer"):
                      text actionLabel

          tdiv(ref = fabricHost,
                `data-vector-adapter` = "fabric",
                `data-vector-library-backed` = "pending",
                # The adapter sets the host to its canvas's size.
                width = "720px", height = "420px", flex_shrink = "0",
                background_color = bgCard,
                border = "1px solid " & border,
                border_radius = "12px",
                box_shadow = "var(--isonim-shadow-frame, 0 18px 48px rgba(29, 28, 26, 0.11))",
                overflow = "hidden")
          # A refused canvas edit's reason (a workspace read-only for source
          # changes), under the canvas until the next accepted edit.
          tdiv(ref = refusalNote, `role` = "alert",
                `data-vector-refusal` = "true",
                padding = "6px 10px", border_radius = "4px",
                background_color = bgSurface,
                border = "1px solid " & border, color = textPrimary,
                font_size = "12px", display = "none")

        # Rulers (top + left)
        tdiv(position = "absolute", top = "0", left = "0", right = "0",
              height = "20px", background_color = bgSurface,
              border_bottom = "1px solid " & border, opacity = "0.8")
        tdiv(position = "absolute", top = "0", left = "0", bottom = "0",
              width = "20px", background_color = bgSurface,
              border_right = "1px solid " & border, opacity = "0.8")

      # Bottom: Layers panel (reactively populated from active SVG symbol)
      tdiv(height = "156px", min_height = "156px",
            background_color = bgSidebar,
            border_top = "1px solid " & border,
            display = "flex", flex_direction = "column"):
        tdiv(display = "flex", align_items = "center",
              justify_content = "space-between",
              padding = "6px 12px",
              border_bottom = "1px solid " & borderFaint):
          span(font_size = "10px", font_weight = "600", color = textSecondary,
                text_transform = "uppercase", letter_spacing = "0.5px"):
            text "Layers"
          tdiv(font_size = "12px", color = textMuted, cursor = "pointer"):
            text "+"
        # Reactive layer list
        tdiv(ref = layersListHost, flex = "1", overflow_y = "auto",
              padding = "4px 0 10px 0")

  block:
    let captLayersHost = layersListHost
    let captMetaEl = artboardMetaEl
    var layersDispose: proc() = nil
    var cachedSymName = ""
    var cachedSemanticLayers: seq[string] = @[]
    var lastRenderedLayersKey = ""
    var layersMounted = false
    let activeLayerSig = createSignal(1)
    onCleanup proc() =
      if layersDispose != nil:
        layersDispose()
        layersDispose = nil
    createRenderEffect proc() =
      let symbols = vm.vectorEditor.symbols.val
      let selected = vm.vectorEditor.selectedSymbol.val
      var symName = "Artboard"
      var svgStr = ""
      if selected >= 0 and selected < symbols.len:
        symName = symbols[selected].name
        svgStr = symbols[selected].svgContent
      let (vbW, vbH) = extractSvgViewBoxSize(svgStr)
      r.setTextContent(captMetaEl, symName & " · " & vbW & " × " & vbH & " px · SVG Symbol")
      let parsedLayers = svgLayerNames(svgStr)
      let hasSemantic = "data-name=" in svgStr or "id=" in svgStr
      let symChanged = symName != cachedSymName
      if symChanged:
        cachedSymName = symName
        cachedSemanticLayers = if hasSemantic: parsedLayers else: @[]
      elif hasSemantic:
        cachedSemanticLayers = parsedLayers
      let layerNames =
        if cachedSemanticLayers.len > 0: cachedSemanticLayers
        else: parsedLayers
      let syncVmSymbol = selected < 0 or selected >= symbols.len
      let renderKey = symName & "\x1e" & $syncVmSymbol & "\x1e" & layerNames.join("\x1f")
      if layersMounted and renderKey == lastRenderedLayersKey:
        return
      layersMounted = true
      lastRenderedLayersKey = renderKey
      if layersDispose != nil:
        layersDispose()
        layersDispose = nil
      if symChanged:
        activeLayerSig.val = if parsedLayers.len >= 2 and hasSemantic: 1 else: 0
      r.clearChildren(captLayersHost)
      untrack proc() =
        createDetachedRoot proc(dispose: proc()) =
          layersDispose = dispose
          # A symbol that draws no shapes has no layers; the panel says so,
          # and how one is added, rather than listing rows for objects that
          # do not exist.
          if layerNames.len == 0:
            let emptyNote = ui(r):
              tdiv(`data-vector-layers-empty` = "true",
                    padding = "6px 12px", font_size = "11px",
                    color = textMuted, line_height = "1.5"):
                text noLayersNote
            r.appendChild(captLayersHost, emptyNote)
          for i, lName in layerNames:
            let idx = i
            let isSel = activeLayerSig.val == idx
            let onSelect = makeVectorLayerSelectHandler(
              activeLayerSig, vm, idx, syncVmSymbol)
            var layerNode: E
            let row = ui(r):
              tdiv(display = "flex", align_items = "center", gap = "8px",
                    ref = layerNode,
                    `role` = "button", tabindex = "0",
                    `aria-label` = "Select vector layer " & lName,
                    `aria-selected` = (if isSel: "true" else: "false"),
                    onclick = onSelect,
                    padding = "4px 12px", cursor = "pointer",
                    background_color = (if isSel: accentPillBg else: "transparent")):
                span(color = textMuted, display = "inline-flex",
                      flex_shrink = "0"):
                  r.newCtIconHost(ctExtGeometricCircle, "14px")
                span(font_size = "11px",
                      color = (if isSel: textPrimary else: textSecondary)):
                  text lName
                tdiv(margin_left = "auto", display = "inline-flex",
                      color = textDim, cursor = "pointer"):
                  r.newCtIconHost(ctCodeVisible, "14px")
            r.bindChoiceKeyboard(layerNode, true, onSelect)
            r.appendChild(captLayersHost, row)
            r.bindVectorLayerRowState(layerNode, activeLayerSig, idx)

  r.appendChild(mainArea, canvas)
  when isDomViewHost(E):
    ownViewResources(fabricHost)
    r.addEventListener(fabricHost, "isonim-vector-source-change", proc() =
      let exported = currentFabricVectorSvg(fabricHost)
      if exported.len > 0:
        let outcome = vm.commitBrowserVectorSvg(exported)
        if outcome.ok:
          acceptFabricVectorEdits(fabricHost, outcome.sourceEdit.historyId)
          vectorRefusal.val = ""
        else:
          # Refused at the act (a workspace read-only for source changes):
          # the change is taken off the canvas, back to the canvas the
          # editor last accepted -- not through the active tool, which would
          # draw again and be refused again -- and the reason is shown.
          restoreFabricVectorEdits(fabricHost)
          vectorRefusal.val =
            if outcome.diagnostics.len > 0: outcome.diagnostics[0].message
            else: "This vector edit was refused.")
    # The symbol list follows every accepted edit and every undo or redo of
    # a symbol; for the open symbol the canvas has already shown that
    # content (it made the edit, or followed the step), so such a change is
    # not loaded again. It is told apart by the open document, which those
    # steps set to the same content (`vectorSymbolContentIsDocument`); the
    # document is read untracked, so only the list and the selection rerun
    # the mount.
    createRenderEffect proc() =
      var symbolName = "Vector Symbol"
      var svgContent = ""
      var canvasShowsContent = false
      let symbols = vm.vectorEditor.symbols.val
      let selected = vm.vectorEditor.selectedSymbol.val
      if selected >= 0 and selected < symbols.len:
        symbolName = symbols[selected].name
        svgContent = symbols[selected].svgContent
        canvasShowsContent = untrack(proc(): bool =
          vm.vectorSymbolContentIsDocument(selected))
      mountFabricVectorEditor(fabricHost, symbolName, svgContent,
        vm.vectorEditor.activeTool.val.toolSlug, canvasShowsContent)
    # The editor's undo and redo of a vector edit (one timeline, editor
    # spec "Saving") move the vector history; the canvas follows, showing
    # what was accepted with the entry now on top of it.
    createRenderEffect proc() =
      let history = vm.vectorEditor.undoStack.val
      showFabricVectorHistory(fabricHost,
        if history.len > 0: history[^1].sourceEdit.historyId else: 0)
    # An undo or redo, once complete (`historySteps` is written after the
    # step's document and stacks): when the canvas holds no canvas for the
    # entry now on top and the step changed the open symbol's file, the
    # canvas loads the symbol again from what the file now holds (editor
    # spec "Opening the vector editor"). A commit does not move the count,
    # so the canvas it just accepted is never reloaded; nor does the first
    # run, at the mount, which shows the symbol as it is opened.
    var stepsSeen = -1
    createRenderEffect proc() =
      let steps = vm.vectorEditor.historySteps.val
      if stepsSeen < 0 or steps == stepsSeen:
        stepsSeen = steps
        return
      stepsSeen = steps
      untrack proc() =
        let history = vm.vectorEditor.undoStack.val
        let source = vm.openVectorSymbolSource()
        followFabricVectorHistoryStep(fabricHost,
          if history.len > 0: history[^1].sourceEdit.historyId else: 0,
          source.owned, source.svg)
    # The refusal's reason, beside the canvas, until the next accepted edit.
    createRenderEffect proc() =
      let reason = vectorRefusal.val
      r.setTextContent(refusalNote, reason)
      r.setAttribute(refusalNote, "data-vector-refusal-visible",
        if reason.len > 0: "true" else: "false")
      r.setStyle(refusalNote, "display", if reason.len > 0: "block" else: "none")

  # Right: Properties panel (reactively bound to active symbol)
  var propWVal: E
  var propHVal: E
  var propFillSwatch: E
  var propFillLabel: E
  var propStrokeSwatch: E
  var propStrokeLabel: E
  var propStrokeWidthRow: E
  var propStrokeWidthVal: E
  var propStrokeCapRow: E
  var propStrokeCapVal: E
  var propStrokeJoinRow: E
  var propStrokeJoinVal: E
  var propA11yTitle: E
  var propA11yDesc: E
  let propsPanel = ui(r):
    tdiv(width = "220px", min_width = "220px",
          display = "flex", flex_direction = "column",
          background_color = bgSidebar,
          border_left = "1px solid " & border,
          overflow_y = "auto"):

      # Transform section
      tdiv(padding = "12px", display = "flex", flex_direction = "column",
            gap = "8px", border_bottom = "1px solid " & borderFaint):
        span(font_size = "10px", font_weight = "600", color = textSecondary,
              text_transform = "uppercase", letter_spacing = "0.5px"):
          text "Transform"
        for prop in [("X", "0"), ("Y", "0")]:
          let pLabel = prop[0]
          let pVal = prop[1]
          tdiv(display = "flex", align_items = "center", gap = "6px"):
            span(font_size = "10px", color = textMuted, width = "16px"):
              text pLabel
            tdiv(flex = "1", height = "24px", background_color = bgSurface,
                  border = "1px solid " & border, border_radius = "3px",
                  display = "flex", align_items = "center", padding = "0 6px"):
              span(font_size = "10px", color = textPrimary,
                    font_family = "monospace"):
                text pVal
        tdiv(display = "flex", align_items = "center", gap = "6px"):
          span(font_size = "10px", color = textMuted, width = "16px"):
            text "W"
          tdiv(flex = "1", height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px"):
            span(ref = propWVal, font_size = "10px", color = textPrimary,
                  font_family = "monospace"):
              text "64"
        tdiv(display = "flex", align_items = "center", gap = "6px"):
          span(font_size = "10px", color = textMuted, width = "16px"):
            text "H"
          tdiv(flex = "1", height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px"):
            span(ref = propHVal, font_size = "10px", color = textPrimary,
                  font_family = "monospace"):
              text "64"
        tdiv(display = "flex", align_items = "center", gap = "6px"):
          span(font_size = "10px", color = textMuted, width = "16px"):
            text "R"
          tdiv(flex = "1", height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px"):
            span(font_size = "10px", color = textPrimary,
                  font_family = "monospace"):
              text "0\xC2\xB0"

      # Fill section
      tdiv(padding = "12px", display = "flex", flex_direction = "column",
            gap = "8px", border_bottom = "1px solid " & borderFaint):
        span(font_size = "10px", font_weight = "600", color = textSecondary,
              text_transform = "uppercase", letter_spacing = "0.5px"):
          text "Fill"
        tdiv(display = "flex", align_items = "center", gap = "8px"):
          tdiv(ref = propFillSwatch, width = "24px", height = "24px",
                border_radius = "4px",
                background_color = "transparent",
                border = "1px solid " & border)
          span(ref = propFillLabel, font_size = "11px", color = textPrimary,
                font_family = "monospace"):
            text "No fill"

      # Stroke section
      tdiv(padding = "12px", display = "flex", flex_direction = "column",
            gap = "8px", border_bottom = "1px solid " & borderFaint):
        span(font_size = "10px", font_weight = "600", color = textSecondary,
              text_transform = "uppercase", letter_spacing = "0.5px"):
          text "Stroke"
        tdiv(display = "flex", align_items = "center", gap = "8px"):
          tdiv(ref = propStrokeSwatch, width = "24px", height = "24px",
                border_radius = "4px",
                background_color = "transparent",
                border = "1px solid " & border)
          span(ref = propStrokeLabel, font_size = "11px", color = textPrimary,
                font_family = "monospace"):
            text "No stroke"
        # The width, cap and join the stroke is drawn with; filled in by
        # the effect below, which shows them as not applying when no
        # stroke is drawn.
        tdiv(ref = propStrokeWidthRow, display = "flex",
              align_items = "center", gap = "6px"):
          span(font_size = "10px", color = textMuted, width = "36px"):
            text "Width"
          tdiv(flex = "1", height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px"):
            span(ref = propStrokeWidthVal, font_size = "10px",
                  color = textMuted):
              text noStrokeDetail
        tdiv(ref = propStrokeCapRow, display = "flex",
              align_items = "center", gap = "6px"):
          span(font_size = "10px", color = textMuted, width = "36px"):
            text "Cap"
          tdiv(flex = "1", height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px"):
            span(ref = propStrokeCapVal, font_size = "10px",
                  color = textMuted):
              text noStrokeDetail
        tdiv(ref = propStrokeJoinRow, display = "flex",
              align_items = "center", gap = "6px"):
          span(font_size = "10px", color = textMuted, width = "36px"):
            text "Join"
          tdiv(flex = "1", height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px"):
            span(ref = propStrokeJoinVal, font_size = "10px",
                  color = textMuted):
              text noStrokeDetail

      # Accessibility section
      tdiv(padding = "12px", display = "flex", flex_direction = "column",
            gap = "8px"):
        span(font_size = "10px", font_weight = "600", color = textSecondary,
              text_transform = "uppercase", letter_spacing = "0.5px"):
          text "Accessibility"
        tdiv(display = "flex", flex_direction = "column", gap = "4px"):
          span(font_size = "10px", color = textMuted):
            text "Title"
          tdiv(height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px",
                overflow = "hidden"):
            span(ref = propA11yTitle, font_size = "10px", color = textPrimary,
                  white_space = "nowrap", overflow = "hidden",
                  text_overflow = "ellipsis"):
              text "Vector Symbol"
        tdiv(display = "flex", flex_direction = "column", gap = "4px"):
          span(font_size = "10px", color = textMuted):
            text "Description"
          tdiv(height = "24px", background_color = bgSurface,
                border = "1px solid " & border, border_radius = "3px",
                display = "flex", align_items = "center", padding = "0 6px",
                overflow = "hidden"):
            span(ref = propA11yDesc, font_size = "10px", color = textSecondary,
                  white_space = "nowrap", overflow = "hidden",
                  text_overflow = "ellipsis"):
              text "Brand emblem"

  block:
    let captW = propWVal
    let captH = propHVal
    let captFillSw = propFillSwatch
    let captFillLbl = propFillLabel
    let captStrokeSw = propStrokeSwatch
    let captStrokeLbl = propStrokeLabel
    let captStrokeDetails = [
      (row: propStrokeWidthRow, val: propStrokeWidthVal,
        attr: "data-vector-inspector-stroke-width"),
      (row: propStrokeCapRow, val: propStrokeCapVal,
        attr: "data-vector-inspector-stroke-linecap"),
      (row: propStrokeJoinRow, val: propStrokeJoinVal,
        attr: "data-vector-inspector-stroke-linejoin")]
    let captTitle = propA11yTitle
    let captDesc = propA11yDesc
    createRenderEffect proc() =
      let symbols = vm.vectorEditor.symbols.val
      let selected = vm.vectorEditor.selectedSymbol.val
      var symName = "Vector Symbol"
      var svgStr = ""
      if selected >= 0 and selected < symbols.len:
        symName = symbols[selected].name
        svgStr = symbols[selected].svgContent
      let (vbW, vbH) = extractSvgViewBoxSize(svgStr)
      r.setTextContent(captW, vbW)
      r.setTextContent(captH, vbH)
      # The fill the canvas draws (`svgReportedPaint`): a shape without one
      # is drawn black, the SVG initial value, so that is reported, marked
      # as the default; only an explicit `none` (or no filled shape at all,
      # a line's fill never being drawn) is "No fill". A `style`
      # declaration wins over the attribute, `currentColor` is the shape's
      # `color`, and a named colour is shown as hex, as the swatch draws it.
      let fill = svgReportedPaint(svgStr, sspFill, initial = svgInitialFill)
      r.setAttribute(captFillLbl, "data-vector-inspector-fill", fill.color)
      r.setAttribute(captFillLbl, "data-vector-inspector-fill-default",
        $fill.implicit)
      if fill.color.len > 0:
        r.setStyle(captFillSw, "background-color", fill.color)
        r.setTextContent(captFillLbl,
          if fill.implicit: fill.color & " (default)" else: fill.color)
        r.setStyle(captFillLbl, "color", textPrimary)
      else:
        r.setStyle(captFillSw, "background-color", "transparent")
        r.setTextContent(captFillLbl, "No fill")
        r.setStyle(captFillLbl, "color", textMuted)
      # The stroke the canvas draws. SVG's initial stroke is `none`
      # (https://www.w3.org/TR/SVG2/painting.html#StrokeProperty), so a
      # shape that neither specifies nor inherits one is drawn without a
      # stroke and the row says so, as it does for an explicit `none`
      # (editor spec "Loading a symbol": a shape's paint is the paint it
      # renders with).
      let strokeReadout = svgReportedStroke(svgStr)
      let stroke = strokeReadout.paint
      r.setAttribute(captStrokeLbl, "data-vector-inspector-stroke", stroke.color)
      if stroke.color.len > 0:
        r.setStyle(captStrokeSw, "background-color", stroke.color)
        r.setTextContent(captStrokeLbl, stroke.color)
        r.setStyle(captStrokeLbl, "color", textPrimary)
      else:
        r.setStyle(captStrokeSw, "background-color", "transparent")
        r.setTextContent(captStrokeLbl, "No stroke")
        r.setStyle(captStrokeLbl, "color", textMuted)
      # The width, cap and join of that stroke: the shape's own, inherited,
      # else SVG's initial `1`, `butt` and `miter`, marked as the default
      # as the fill is. With no stroke drawn they do not apply: each row is
      # shown disabled, with the reason, and its value dimmed.
      let strokeApplies = stroke.color.len > 0
      for i, detail in [strokeReadout.width, strokeReadout.linecap,
          strokeReadout.linejoin]:
        let target = captStrokeDetails[i]
        r.setAttribute(target.val, target.attr, detail.value)
        r.setAttribute(target.val, "data-vector-inspector-stroke-default",
          $detail.implicit)
        if strokeApplies:
          r.setTextContent(target.val,
            if detail.implicit: detail.value & " (default)" else: detail.value)
          r.setStyle(target.val, "color", textPrimary)
          r.setAttribute(target.row, "aria-disabled", "false")
          r.setAttribute(target.row, "title", "")
        else:
          r.setTextContent(target.val, noStrokeDetail)
          r.setStyle(target.val, "color", textMuted)
          r.setAttribute(target.row, "aria-disabled", "true")
          r.setAttribute(target.row, "title", noStrokeReason)
      r.setTextContent(captTitle, symName)
      r.setTextContent(captDesc, symName & " brand mark")

  r.appendChild(mainArea, propsPanel)

  # M-EVP-8: usage-context companion panel. The centre column splits
  # into [vector canvas | usages]. The split is only mounted when the
  # vector editor has a target — until then the canvas fills the full
  # width. The right split is reactive: the layout switches between
  # the stacked variant (<=3 usages) and the carousel variant (>3
  # usages) by toggling display on the two host containers.
  let splitRoot = ui(r):
    tdiv(`data-vector-editor-split` = "true",
          flex = "1", display = "flex", flex_direction = "row",
          min_height = "0", overflow = "hidden")

  let leftSplit = ui(r):
    tdiv(`data-vector-editor-canvas-split` = "true",
          flex = "1.5", display = "flex", flex_direction = "column",
          min_width = "0", overflow = "hidden")
  r.appendChild(leftSplit, mainArea)

  var stackedPanel: E
  var carouselPanel: E
  var carouselPrev: E
  var carouselNext: E
  var carouselDots: E
  var carouselContent: E
  var usagePanelRoot: E
  let rightSplit = ui(r):
    tdiv(ref = usagePanelRoot,
          `data-vector-editor-usage-split` = "true",
          flex = "1", display = "none", flex_direction = "column",
          min_width = "0", overflow_y = "auto",
          background_color = bgSidebar,
          border_left = "1px solid " & border):
      tdiv(padding = "10px 14px",
            border_bottom = "1px solid " & borderFaint,
            color = textSecondary, font_size = "11px",
            font_weight = "600",
            text_transform = "uppercase",
            letter_spacing = "0.5px"):
        text "Usage Context"
      tdiv(ref = stackedPanel,
            `data-vector-usage-layout` = "split",
            display = "none", flex_direction = "column",
            gap = "10px", padding = "10px 12px")
      tdiv(ref = carouselPanel,
            `data-vector-usage-carousel` = "true",
            `data-vector-usage-layout` = "carousel",
            `data-vector-usage-index` = "0",
            display = "none", flex_direction = "column",
            gap = "8px", padding = "10px 12px"):
        tdiv(ref = carouselContent,
              `data-vector-usage-carousel-content` = "true",
              display = "flex", flex_direction = "column",
              gap = "6px", min_height = "120px",
              padding = "8px",
              background_color = bgCard,
              border = "1px solid " & border,
              border_radius = "6px")
        tdiv(display = "flex", align_items = "center",
              justify_content = "space-between",
              gap = "8px"):
          tdiv(ref = carouselPrev,
                `data-vector-usage-prev` = "true",
                `role` = "button", tabindex = "0",
                `aria-label` = "Previous vector usage",
                padding = "4px 8px",
                border_radius = "4px",
                border = "1px solid " & border,
                background_color = bgSurface,
                color = textSecondary, font_size = "11px",
                cursor = "pointer"):
            text "\xE2\x80\xB9 Prev"
          tdiv(ref = carouselDots,
                `data-vector-usage-dots` = "true",
                display = "flex", align_items = "center",
                gap = "6px")
          tdiv(ref = carouselNext,
                `data-vector-usage-next` = "true",
                `role` = "button", tabindex = "0",
                `aria-label` = "Next vector usage",
                padding = "4px 8px",
                border_radius = "4px",
                border = "1px solid " & border,
                background_color = bgSurface,
                color = textSecondary, font_size = "11px",
                cursor = "pointer"):
            text "Next \xE2\x80\xBA"

  r.appendChild(splitRoot, leftSplit)
  r.appendChild(splitRoot, rightSplit)
  r.appendChild(container, splitRoot)

  block:
    let capturedVm = vm
    # Wire prev/next/jump handlers once.
    let prevUsage = proc() = capturedVm.prevVectorUsage()
    let nextUsage = proc() = capturedVm.nextVectorUsage()
    r.addEventListener(carouselPrev, "click", prevUsage)
    r.bindChoiceKeyboard(carouselPrev, true, prevUsage)
    r.addEventListener(carouselNext, "click", nextUsage)
    r.bindChoiceKeyboard(carouselNext, true, nextUsage)

    proc normalizeVectorUsageSvg(rawSvg: string): string =
      let trimmed = rawSvg.strip()
      if trimmed.len == 0:
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 64 64\" width=\"100%\" height=\"100%\" style=\"display:block\"><circle cx=\"32\" cy=\"32\" r=\"18\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"3\"/></svg>"
      let lower = trimmed.toLowerAscii()
      if "<script" in lower or "javascript:" in lower:
        return ""
      if lower.startsWith("<svg"):
        # Ensure the root svg scales cleanly inside any preview box.
        let gt = trimmed.find('>')
        if gt > 0:
          let openTag = trimmed[0 ..< gt]
          let rest = trimmed[gt .. ^1]
          if "style=" in openTag.toLowerAscii():
            return trimmed
          return openTag & " style=\"width:100%;height:100%;display:block\"" & rest
        return trimmed
      "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 64 64\" width=\"100%\" height=\"100%\" style=\"display:block\">" &
        trimmed & "</svg>"

    proc currentLiveVectorSvg(): string =
      let symbols = capturedVm.vectorEditor.symbols.val
      let selected = capturedVm.vectorEditor.selectedSymbol.val
      let doc = capturedVm.vectorEditor.document.val
      var raw = ""
      if selected >= 0 and selected < symbols.len and symbols[selected].svgContent.len > 0:
        raw = symbols[selected].svgContent
      elif doc.symbols.len > 0 and doc.symbols[0].svgContent.len > 0:
        raw = doc.symbols[0].svgContent
      elif symbols.len > 0:
        raw = symbols[0].svgContent
      normalizeVectorUsageSvg(raw)

    proc usageContextVariant(usage: VectorSymbolUsage; slotIdx: int): int =
      let lower = (usage.story.group & " " & usage.story.name).toLowerAscii()
      if "home" in lower or "nav" in lower or "header" in lower: 0
      elif "order" in lower or "card" in lower or "menu" in lower or "pastry" in lower: 1
      elif "confirm" in lower or "pass" in lower or "icon" in lower or "mobile" in lower: 2
      else: slotIdx mod 3

    proc renderUsageRow(label: string; usage: VectorSymbolUsage;
                        svgMarkup: string; slotIdx: int): E =
      let variant = usageContextVariant(usage, slotIdx)
      var svgHost: E
      let contextTag =
        case variant
        of 0: "Navigation Header"
        of 1: "Order Card Emblem"
        else: "App Icon & Pass"
      result = ui(r):
        tdiv(`data-vector-usage` = "true",
              `data-vector-usage-label` = label,
              `data-vector-usage-story` =
                usage.story.group & "/" & usage.story.name,
              `data-vector-usage-context` = contextTag,
              display = "flex", flex_direction = "column",
              gap = "8px", padding = "10px 12px",
              border = "1px solid " & border,
              border_radius = "8px",
              background_color = bgCard,
              # Read-only — clicks in usage previews must NOT bubble
              # into selection in the main vector editor.
              pointer_events = "none"):
          tdiv(display = "flex", align_items = "center",
                justify_content = "space-between", gap = "6px"):
            span(font_size = "10px", font_weight = "600",
                  color = textSecondary,
                  text_transform = "uppercase",
                  letter_spacing = "0.5px"):
              text label
            span(font_size = "9px", font_weight = "500",
                  color = textMuted,
                  padding = "1px 6px", border_radius = "999px",
                  background_color = bgSurface,
                  border = "1px solid " & borderFaint):
              text contextTag
          if variant == 0:
            # Miniature light storefront navigation header lockup
            tdiv(display = "flex", flex_direction = "column", gap = "8px",
                  padding = "10px", border_radius = "6px",
                  background_color = "#FAF6F0",
                  border = "1px solid #E8DFD1",
                  color = "#2B241E"):
              tdiv(display = "flex", align_items = "center",
                    justify_content = "space-between", gap = "8px"):
                tdiv(display = "flex", align_items = "center", gap = "7px"):
                  tdiv(ref = svgHost, `data-vector-usage-live-svg` = "true",
                        width = "24px", height = "24px", flex_shrink = "0",
                        display = "flex", align_items = "center",
                        justify_content = "center")
                  span(font_size = "11px", font_weight = "700",
                        color = "#2B241E", letter_spacing = "-0.01em"):
                    text "Sunroom Bakehouse"
                tdiv(display = "flex", align_items = "center", gap = "6px"):
                  span(font_size = "9px", color = "#7A6F64"):
                    text "Menu"
                  span(font_size = "9px", color = "#7A6F64"):
                    text "Hours"
                  span(font_size = "9px", font_weight = "600",
                        padding = "2px 6px", border_radius = "999px",
                        background_color = "#B85A3A", color = "#FAF6F0"):
                    text "Order"
              tdiv(height = "1px", background_color = "#E8DFD1")
              tdiv(display = "flex", align_items = "center",
                    justify_content = "space-between"):
                span(font_size = "9px", color = "#7A6F64"):
                  text "Warm sourdough & morning pastries"
                span(font_size = "9px", font_weight = "600", color = "#B85A3A"):
                  text "Open 7:00 AM"
          elif variant == 1:
            # Miniature order card with emblem
            tdiv(display = "flex", align_items = "center", gap = "10px",
                  padding = "10px", border_radius = "6px",
                  background_color = "#FFFFFF",
                  border = "1px solid #E6E0D6",
                  color = "#2B241E"):
              tdiv(width = "40px", height = "40px", border_radius = "10px",
                    background_color = "#FAF6F0",
                    border = "1px solid #EADFD0",
                    display = "flex", align_items = "center",
                    justify_content = "center", flex_shrink = "0",
                    padding = "6px"):
                tdiv(ref = svgHost, `data-vector-usage-live-svg` = "true",
                      width = "26px", height = "26px",
                      display = "flex", align_items = "center",
                      justify_content = "center")
              tdiv(display = "flex", flex_direction = "column", gap = "3px",
                    flex = "1", min_width = "0"):
                span(font_size = "11px", font_weight = "600", color = "#2B241E"):
                  text "Morning Pastry Box"
                span(font_size = "9px", color = "#7A6F64"):
                  text "Ready for 8:30 AM pickup"
              span(font_size = "10px", font_weight = "600",
                    padding = "3px 7px", border_radius = "6px",
                    background_color = "#F3EAE0", color = "#2B241E"):
                text "Add +"
          else:
            # Mobile app icon + dark contrast pickup badge
            tdiv(display = "flex", align_items = "center",
                  justify_content = "space-between", gap = "10px",
                  padding = "10px 12px", border_radius = "6px",
                  background_color = "#1B1917",
                  border = "1px solid #322E2A",
                  color = "#FAF6F0"):
              tdiv(display = "flex", align_items = "center", gap = "10px"):
                tdiv(width = "44px", height = "44px", border_radius = "12px",
                      background_color = "#FAF6F0",
                      box_shadow = "0 4px 12px rgba(0,0,0,0.28)",
                      display = "flex", align_items = "center",
                      justify_content = "center", flex_shrink = "0",
                      padding = "7px"):
                  tdiv(ref = svgHost, `data-vector-usage-live-svg` = "true",
                        width = "30px", height = "30px",
                        display = "flex", align_items = "center",
                        justify_content = "center")
                tdiv(display = "flex", flex_direction = "column", gap = "2px"):
                  span(font_size = "11px", font_weight = "600", color = "#FAF6F0"):
                    text "Pickup Pass #SB-204"
                  span(font_size = "9px", color = "#B7ADA2"):
                    text "Sunroom Bakehouse · 8:30 AM"
              span(font_size = "9px", font_weight = "600",
                    padding = "2px 6px", border_radius = "999px",
                    background_color = "rgba(184, 90, 58, 0.25)",
                    color = "#F4A484"):
                text "Ready"
      r.setInnerHtml(svgHost, svgMarkup)

    createRenderEffect proc() =
      let usages = capturedVm.vectorEditorUsages.val
      let liveSvg = currentLiveVectorSvg()
      let count = usages.len
      let visible = count > 0 and
        capturedVm.activeView.val == evVectorEditor
      r.setStyle(usagePanelRoot, "display", if visible: "flex" else: "none")

      let useCarousel = count > 3
      r.setStyle(stackedPanel, "display",
        if visible and not useCarousel: "flex" else: "none")
      r.setStyle(carouselPanel, "display",
        if visible and useCarousel: "flex" else: "none")

      # Rebuild stacked variant: <=3 usages stacked vertically.
      r.clearChildren(stackedPanel)
      if visible and not useCarousel:
        for slotIdx, usage in usages:
          let label = usage.story.group & " / " & usage.story.name
          let row = renderUsageRow(label, usage, liveSvg, slotIdx)
          r.appendChild(stackedPanel, row)

      # Rebuild carousel variant: only the active index is shown.
      if visible and useCarousel:
        var idx = capturedVm.vectorEditorUsageIndex.val
        if idx < 0: idx = 0
        if idx >= count: idx = count - 1
        # Defensive write-back so the signal reflects the clamped value.
        if capturedVm.vectorEditorUsageIndex.val != idx:
          capturedVm.vectorEditorUsageIndex.val = idx
        r.setAttribute(carouselPanel, "data-vector-usage-index", $idx)
        r.clearChildren(carouselContent)
        let usage = usages[idx]
        let label = usage.story.group & " / " & usage.story.name
        r.appendChild(carouselContent, renderUsageRow(label, usage, liveSvg, idx))
        # Boundary state on prev / next buttons.
        let atFirst = idx <= 0
        let atLast = idx >= count - 1
        r.setAttribute(carouselPrev, "aria-disabled",
          if atFirst: "true" else: "false")
        r.setAttribute(carouselNext, "aria-disabled",
          if atLast: "true" else: "false")
        r.setStyle(carouselPrev, "opacity", if atFirst: "var(--isonim-disabled-opacity, 0.4)" else: "1")
        r.setStyle(carouselNext, "opacity", if atLast: "var(--isonim-disabled-opacity, 0.4)" else: "1")
        # Rebuild dot indicators.
        r.clearChildren(carouselDots)
        proc appendDot(i: int) =
          # A proc call gives this item its own callback/effect environment.
          let capturedIdx = i
          let isActive = i == idx
          var dotNode: E
          let dot = ui(r):
            tdiv(ref = dotNode,
                  `data-vector-usage-dot` = $i,
                  `role` = "button", tabindex = "0",
                  `aria-label` = "Show usage " & $(i + 1),
                  `aria-current` =
                    (if isActive: "true" else: "false"),
                  width = "8px", height = "8px",
                  border_radius = "4px",
                  cursor = "pointer",
                  background_color =
                    (if isActive: accent else: borderFaint))
          let jump = proc() =
            capturedVm.vectorEditorUsageIndex.val = capturedIdx
          r.addEventListener(dotNode, "click", jump)
          r.bindChoiceKeyboard(dotNode, true, jump)
          r.appendChild(carouselDots, dot)

        for i in 0 ..< count:
          appendDot(i)

  container
