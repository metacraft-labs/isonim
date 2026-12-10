import isonim/editor/views/view_lifecycle
## Dedicated foundations-page editor.

import std/[sequtils, strutils]

import isonim/core/[computation, signals]
import isonim/dsl/ui
import isonim/editor/preview_identity
import isonim/editor/types
import isonim/editor/viewmodels
import isonim/editor/streaming_preview
import isonim/editor/views/canvas_mount

const
  bgBase = "var(--isonim-bg-base, #F7F5F0)"
  bgSurface = "var(--isonim-bg-surface, #F2EFE9)"
  bgCard = "var(--isonim-bg-card, #FCFBF8)"
  border = "var(--isonim-border, #E5E0D7)"
  textPrimary = "var(--isonim-text-primary, #1D1C1A)"
  textSecondary = "var(--isonim-text-secondary, #4A4742)"
  textMuted = "var(--isonim-text-muted, #6B675F)"
  textDim = "var(--isonim-text-dim, #8D887E)"
  accent = "var(--isonim-accent, #775403)"
  accentOn = "var(--isonim-accent-on, #FFFFFF)"
  danger = "var(--isonim-error, #BE302A)"

proc categoryButtonHandler[R, E](r: R; node: E; vm: EditorVM;
    kind: FoundationTokenKind): proc() =
  let captured = kind
  let capturedNode = node
  result = proc() =
    discard vm.setFoundationCategory(captured)
    r.setAttribute(capturedNode, "aria-pressed", "true")
    r.setStyle(capturedNode, "background-color", accent)
    r.setStyle(capturedNode, "color", accentOn)
    when isDomViewHost(E):
      let current = capturedNode
      {.emit: ["""
        const active = """, current, """;
        active.parentElement?.querySelectorAll('[data-foundation-category]').forEach((node) => {
          if (node === active) return;
          node.setAttribute('aria-pressed', 'false');
          node.style.backgroundColor = '""", bgSurface, """';
          node.style.color = '""", textSecondary, """';
        });
      """].}

proc tokenButtonHandler(vm: EditorVM; key: string): proc() =
  let captured = key
  result = proc() = discard vm.selectFoundationToken(captured)

proc editTokenHandler[R, E](r: R; vm: EditorVM; input: E): proc() =
  let capturedInput = input
  result = proc() =
    let token = vm.foundations.selectedToken.val
    if token.key.len > 0:
      discard vm.editFoundationToken(token.key, r.inputValue(capturedInput))

proc foundationUndoIsNext(vm: EditorVM): bool =
  ## Whether the next undo on the one timeline is a foundation token edit.
  vm.nextHistoryKind(redo = false) == ehkFoundation

proc undoHandler(vm: EditorVM): proc() =
  ## The page's Undo is the editor's undo command, not a private one.
  ##
  ## It called `undoFoundationTokenEdit` directly, which skipped the one
  ## recency-ordered timeline and the keystroke-time refusal check (editor
  ## spec "Saving"): it could undo a token edit older than an inspector edit
  ## made after it, and stage a restoration the write then refused, with the
  ## history already moved. It now runs exactly what Mod+Z runs, and only
  ## while the next undo is a foundation token edit, so the label stays true.
  result = proc() =
    if vm.foundationUndoIsNext:
      discard vm.runEditorCommand(eckUndo)

proc searchHandler[R, E](r: R; vm: EditorVM; input: E): proc() =
  let captured = input
  result = proc() = vm.setFoundationSearch(r.inputValue(captured))

proc tokenPreviewStyle(token: FoundationTokenEntry): string =
  let value = token.value
  case token.kind
  of ftkColorPalette, ftkSemanticColor, ftkAccessibilityConstraint:
    if value.startsWith("#"):
      "background:" & value & ";"
    else:
      "background:var(--isonim-border-strong, #D5CFC5);"
  of ftkTypographyScale:
    "font-size:" & value & ";"
  of ftkSpacingScale:
    "width:" & value & ";height:" & value & ";background:var(--isonim-accent, #775403);"
  of ftkRadiusScale:
    "border-radius:" & value & ";background:var(--isonim-accent, #775403);"
  of ftkShadow:
    "box-shadow:" & value & ";background:white;"
  of ftkMotion:
    "transition-duration:" & value & ";"
  of ftkBreakpoint:
    "width:min(" & value & ",100%);"
  of ftkDensity:
    "padding:" & value & ";"

proc renderFoundationsPage*[R, E](r: R; vm: EditorVM): E =
  ## M-EVP-6: per-view inner header (breadcrumb + status) removed. The
  ## canonical chrome bar lives in `renderPreviewChromeBar` above the
  ## view stack; the foundations page body starts directly at the
  ## per-backend foundation preview iframe (when present) and the
  ## token-browser grid.
  let page = ui(r):
    tdiv(class = "editor-preview",
          `data-foundations-page` = "true",
          display = "flex", flex_direction = "column",
          flex = "1", min_width = "0", height = "100%",
          background_color = bgBase, color = textPrimary)

  # M-EVP-1: per-backend preview iframe for foundation stories. The
  # foundations page is primarily a token browser, but a foundation story
  # (e.g. "Typography", "Spacing") also produces a backend-styled
  # `documentHtml` via the project's preview hook. Surfacing that as an
  # iframe lets the user see the per-backend rendering when they click a
  # backend chip while a foundation story is selected — the same reactive
  # chain that powers `component_detail.nim` and `page_preview.nim`.
  var foundationProjectFrame: E
  var foundationProjectSectionEl: E
  # M-EVP-13: Pattern A canvas mount for Foundations. The shared helper
  # builds the canvas + overlay tree; the iframe stays for Web while
  # the canvas takes over for non-Web backends.
  let foundationCanvasMnt = renderCanvasMount[R, E](r,
    "data-foundation-project-canvas")
  let foundationProjectSection = ui(r):
    tdiv(ref = foundationProjectSectionEl,
          `data-foundation-project-frame-host` = "true",
          display = "none",
          flex_direction = "column",
          padding = "12px 20px", gap = "8px",
          border_bottom = "1px solid " & border):
      span(font_size = "10px", font_weight = "700",
            color = textDim, text_transform = "uppercase"):
        text "Story preview"
      iframe(ref = foundationProjectFrame,
          title = "Foundation preview",
          width = "100%",
          height = "240",
          border = "0",
          `data-foundation-project-frame` = "true")
  # M-EVP-13: mount the canvas wrapper alongside the iframe inside the
  # foundation-project section. The wrapper fills the available width
  # and is sized to a min-height of 240px so the canvas reads at the
  # same height as the iframe (the launcher's actual surface ratio is
  # preserved via `object-fit: contain`).
  r.setStyle(foundationCanvasMnt.wrapper, "width", "100%")
  r.setStyle(foundationCanvasMnt.wrapper, "min-height", "240px")
  r.appendChild(foundationProjectSection, foundationCanvasMnt.wrapper)
  r.setStyle(foundationCanvasMnt.breadcrumb, "margin", "8px 0 0 0")
  r.setStyle(foundationCanvasMnt.breadcrumb, "max-width", "100%")
  r.appendChild(foundationProjectSection, foundationCanvasMnt.breadcrumb)
  r.appendChild(page, foundationProjectSection)

  when isDomViewHost(E):
    let foundationBridgeBinding = newBridgeBinding()

  var lastFoundationSrcdoc = ""
  createRenderEffect proc() =
    let story = vm.selectedStory.val
    let preview = vm.preview.current.val
    let isFoundationStory = story.kind == skFoundation
    let useCanvas = isFoundationStory and vm.platform.val != pbWeb
    # CHRM-M5 Fix B: the iframe (``documentHtml``) path is now
    # Web-only — Web has no streaming launcher because the editor
    # itself is HTML, so the per-backend ``documentHtml`` from the
    # project's preview hook is mounted in-iframe via srcdoc. Every
    # non-Web backend uses the canvas above (live render stream);
    # the iframe HTML fallback for non-Web was removed because the
    # user reported the chrome bar occasionally flipping back to
    # CSS-themed HTML rendering after live captures were active.
    let showIframe = isFoundationStory and (not useCanvas) and
      vm.platform.val == pbWeb and preview.documentHtml.len > 0
    # The section is visible when either the iframe path or the
    # canvas path has something to show.
    let showFoundationProject = showIframe or useCanvas
    let nextSrcdoc =
      if showIframe: identifiedPreviewDocument(preview.documentHtml, story, vm.livePreviewReloadGeneration.val)
      else: ""
    if nextSrcdoc != lastFoundationSrcdoc:
      r.setAttribute(foundationProjectFrame, "srcdoc", nextSrcdoc)
      lastFoundationSrcdoc = nextSrcdoc
    r.setStyle(foundationProjectFrame, "display",
      if showIframe: "block" else: "none")
    r.setStyle(foundationProjectSectionEl, "display",
      if showFoundationProject: "flex" else: "none")
    r.applyCanvasFitStyle(foundationCanvasMnt, useCanvas)
    if useCanvas:
      # ERV-M1 fix: explicit viewport-pixel wrapper sizing — matches
      # page_preview's working pattern. The previous content-driven
      # approach left the flex-child wrapper at 0×0 in this layout.
      let vp = vm.viewport.val
      let radius =
        case vp.kind
        of pvkDesktop, pvkLaptop, pvkWide, pvkUltrawide,
            pvkTui80x24, pvkTui120x40: "8px"
        else: "18px"
      if vp.isCells:
        r.setStyle(foundationCanvasMnt.wrapper, "width", "100%")
        r.setStyle(foundationCanvasMnt.wrapper, "height", "100%")
        r.setStyle(foundationCanvasMnt.wrapper, "min-width", "320px")
        r.setStyle(foundationCanvasMnt.wrapper, "min-height", "240px")
        r.setStyle(foundationCanvasMnt.wrapper, "flex", "1 1 auto")
        r.setStyle(foundationCanvasMnt.wrapper, "border-radius", "8px")
      else:
        let vw = previewViewportWidth(vp)
        let vh = previewViewportHeight(vp)
        r.setStyle(foundationCanvasMnt.wrapper, "width", $vw & "px")
        r.setStyle(foundationCanvasMnt.wrapper, "height", $vh & "px")
        r.setStyle(foundationCanvasMnt.wrapper, "min-width", $vw & "px")
        r.setStyle(foundationCanvasMnt.wrapper, "min-height", $vh & "px")
        r.setStyle(foundationCanvasMnt.wrapper, "flex", "0 0 auto")
        r.setStyle(foundationCanvasMnt.wrapper, "border-radius", radius)
    when isDomViewHost(E):
      foundationBridgeBinding.attachIfNeeded(vm, foundationCanvasMnt.canvas,
                                             useCanvas)
      # VRS-M2: fire a resize whenever the viewport changes so the
      # foundation-launcher re-renders at the user's pill dimensions.
      # ``publishResize`` is the front-door — Web / TUI / no-publisher
      # cases short-circuit; F/M/I bridges receive the I packet.
      if useCanvas and vm.streamingPreview != nil:
        let vp = vm.viewport.val
        publishResize(vm.streamingPreview,
                      previewViewportWidth(vp),
                      previewViewportHeight(vp))

  # M-EVP-13: overlay positioning effect for the foundation canvas.
  bindCanvasOverlayEffect(r, vm, foundationCanvasMnt)

  let body = ui(r):
    tdiv(display = "grid",
          grid_template_columns = "220px minmax(260px, 1fr) 320px",
          gap = "0", flex = "1", min_height = "0")
  r.appendChild(page, body)

  let categories = ui(r):
    aside(display = "flex", flex_direction = "column", gap = "10px",
          padding = "16px", border_right = "1px solid " & border,
          overflow_y = "auto"):
      span(font_size = "10px", font_weight = "700",
            color = textDim, text_transform = "uppercase"):
        text "Categories"
  r.appendChild(body, categories)

  # M2: when the selected foundation story imposes a category scope
  # (``StoryItem.foundationCategories``), the story itself IS the category
  # selector, so the in-page category rail is redundant and is hidden.
  # With no scope (legacy single-story pilots) the rail stays visible and
  # drives ``selectedCategory`` exactly as before.
  createRenderEffect proc() =
    let scoped = vm.foundations.storyCategories.val.len > 0
    r.setStyle(categories, "display", if scoped: "none" else: "flex")

  for kind in allFoundationTokenKinds():
    let capturedKind = kind
    let label = foundationTokenKindLabel(capturedKind)
    let slug = foundationTokenKindSlug(capturedKind)
    let count = vm.foundations.tokens.val.filterIt(it.kind == capturedKind).len
    var button: E
    let row = ui(r):
      tdiv(ref = button, role = "button", tabindex = "0",
            `aria-label` = "Select foundation category " & label,
            `data-foundation-category` = slug,
            display = "flex", align_items = "center",
            justify_content = "space-between",
            padding = "8px 10px", border_radius = "6px",
            cursor = "pointer", font_size = "12px"):
        span:
          text label
        span(font_size = "10px", color = textDim):
            text $count
    let chooseCategory = categoryButtonHandler[R, E](r, button, vm, capturedKind)
    r.addEventListener(button, "click", chooseCategory)
    r.addEventListener(button, "keydown", chooseCategory)
    let active = vm.foundations.selectedCategory.val == capturedKind
    r.setStyle(button, "background-color", if active: accent else: bgSurface)
    r.setStyle(button, "color", if active: accentOn else: textSecondary)
    r.setAttribute(button, "aria-pressed", if active: "true" else: "false")
    r.appendChild(categories, row)

  var searchInput: E
  var tokenList: E
  let tokenPane = ui(r):
    section(display = "flex", flex_direction = "column",
            min_width = "0", min_height = "0"):
      tdiv(display = "flex", align_items = "center", gap = "10px",
            padding = "14px 16px", border_bottom = "1px solid " & border):
        input(ref = searchInput, class = "editor-input",
              `aria-label` = "Search foundation tokens",
              placeholder = "Search tokens",
              width = "100%", padding = "8px 10px",
              border = "1px solid " & border,
              border_radius = "6px", background_color = bgSurface,
              color = textPrimary)
      tdiv(ref = tokenList,
            `data-foundation-token-list` = "true",
            display = "flex", flex_direction = "column",
            gap = "8px", padding = "16px",
            overflow_y = "auto")
  r.addEventListener(searchInput, "input", searchHandler[R, E](r, vm, searchInput))
  r.appendChild(body, tokenPane)

  var previewName: E
  var previewValue: E
  var previewBox: E
  var valueInput: E
  var diagnosticsNode: E
  var impactNode: E
  var sourceNode: E
  var undoButton: E
  var applyButton: E
  let detail = ui(r):
    aside(display = "flex", flex_direction = "column",
          min_width = "0", min_height = "0",
          padding = "16px", gap = "14px",
          border_left = "1px solid " & border,
          overflow_y = "auto"):
      tdiv(display = "flex", flex_direction = "column", gap = "4px"):
        span(ref = previewName, font_size = "13px",
              font_weight = "700", color = textPrimary):
          text "No token selected"
        span(ref = previewValue, font_size = "11px",
              color = textMuted, font_family = "monospace"):
          text ""
      tdiv(ref = previewBox,
            `data-foundation-preview` = "true",
            min_height = "120px", display = "flex",
            align_items = "center", justify_content = "center",
            border = "1px solid " & border,
            border_radius = "8px",
            background_color = bgSurface,
            overflow = "hidden"):
        span(font_size = "20px", font_weight = "700",
              color = textPrimary):
          text "Aa"
      tdiv(display = "flex", flex_direction = "column", gap = "8px"):
        label(font_size = "11px", font_weight = "700", color = textSecondary):
          text "Value"
        input(ref = valueInput, class = "editor-input",
              `aria-label` = "Foundation token value",
              padding = "9px 10px",
              border = "1px solid " & border,
              border_radius = "6px", background_color = bgSurface,
              color = textPrimary,
              font_family = "monospace")
      tdiv(display = "grid", grid_template_columns = "1fr 1fr",
            gap = "8px"):
        tdiv(ref = applyButton, role = "button", tabindex = "0",
              `aria-label` = "Apply foundation token value",
              padding = "8px 10px", border_radius = "6px",
              background_color = accent, color = accentOn,
              text_align = "center", cursor = "pointer",
              font_size = "12px", font_weight = "700"):
          text "Apply"
        tdiv(ref = undoButton, role = "button", tabindex = "0",
              `aria-label` = "Undo foundation token edit",
              padding = "8px 10px", border_radius = "6px",
              background_color = bgSurface, color = textSecondary,
              text_align = "center", cursor = "pointer",
              font_size = "12px", font_weight = "700"):
          text "Undo"
        # No Save or Revert control: an applied token is written
        # automatically (editor spec "Saving"), and Undo / Mod+Z take it
        # back, including after the write.
      tdiv(ref = diagnosticsNode,
            `data-foundation-diagnostics` = "true",
            display = "flex", flex_direction = "column", gap = "6px",
            padding = "10px", border = "1px solid " & border,
            border_radius = "6px", color = textSecondary,
            font_size = "11px"):
        text "No diagnostics"
      tdiv(ref = impactNode,
            `data-foundation-impact` = "true",
            padding = "10px", border = "1px solid " & border,
            border_radius = "6px", color = textSecondary,
            font_size = "11px"):
        text "No impact analysis yet"
      tdiv(ref = sourceNode,
            `data-foundation-source` = "true",
            padding = "10px", border = "1px solid " & border,
            border_radius = "6px", color = textMuted,
            font_size = "11px", font_family = "monospace",
            overflow_wrap = "anywhere"):
        text ""
  r.addEventListener(applyButton, "click", editTokenHandler[R, E](r, vm, valueInput))
  r.addEventListener(applyButton, "keydown", editTokenHandler[R, E](r, vm,
    valueInput))
  r.addEventListener(undoButton, "click", undoHandler(vm))
  r.addEventListener(undoButton, "keydown", undoHandler(vm))
  r.appendChild(body, detail)

  createRenderEffect proc() =
    r.setInputValue(searchInput, vm.foundations.searchFilter.val)
    r.setTextContent(tokenList, "")
    for token in vm.foundations.filteredTokens.val:
      let key = token.key
      let value = token.value
      let previewStyle = tokenPreviewStyle(token)
      let chooseToken = tokenButtonHandler(vm, key)
      var button: E
      let node = ui(r):
        tdiv(ref = button, role = "button", tabindex = "0",
              `aria-label` = "Select foundation token " & key,
              `data-foundation-token` = key,
              display = "grid",
              grid_template_columns = "32px minmax(0, 1fr)",
              gap = "10px", align_items = "center",
              padding = "10px", border = "1px solid " & border,
              border_radius = "8px", background_color = bgCard,
              cursor = "pointer"):
          span(width = "28px", height = "28px",
                border = "1px solid " & border,
                border_radius = "6px",
                style = previewStyle)
          tdiv(display = "flex", flex_direction = "column", gap = "3px",
                min_width = "0"):
            span(font_size = "12px", font_weight = "700",
                  color = textPrimary,
                  overflow = "hidden", text_overflow = "ellipsis",
                  white_space = "nowrap"):
              text key
            span(font_size = "11px", color = textMuted,
                  font_family = "monospace",
                  overflow = "hidden", text_overflow = "ellipsis",
                  white_space = "nowrap"):
              text value
      r.addEventListener(button, "click", chooseToken)
      r.addEventListener(button, "keydown", chooseToken)
      let selected = key.toLowerAscii() ==
        vm.foundations.selectedTokenKey.val.toLowerAscii()
      r.setAttribute(button, "aria-selected", if selected: "true" else: "false")
      r.setStyle(button, "border-color", if selected: accent else: border)
      r.appendChild(tokenList, node)

    let token = vm.foundations.selectedToken.val
    r.setTextContent(previewName,
      if token.key.len > 0: token.key else: "No token selected")
    r.setTextContent(previewValue, token.value)
    r.setInputValue(valueInput, token.value)
    r.setAttribute(previewBox, "style",
      "min-height:120px;display:flex;align-items:center;justify-content:center;border:1px solid " &
      border & ";border-radius:8px;background-color:" & bgSurface &
      ";overflow:hidden;" & tokenPreviewStyle(token))
    r.setTextContent(sourceNode,
      if token.key.len > 0:
        token.sourceFile & ":" & $token.sourceLine & " " & token.schemaKey
      else:
        "")
    if vm.foundations.diagnostics.val.len == 0:
      r.setTextContent(diagnosticsNode, "No diagnostics")
      r.setStyle(diagnosticsNode, "color", textSecondary)
      r.setStyle(diagnosticsNode, "border-color", border)
    else:
      r.setTextContent(diagnosticsNode,
        vm.foundations.diagnostics.val.mapIt(it.message).join(" "))
      r.setStyle(diagnosticsNode, "color", danger)
      r.setStyle(diagnosticsNode, "border-color", danger)
    if vm.foundations.impacts.val.len > 0:
      r.setTextContent(impactNode, vm.foundations.impacts.val[0].message)
    else:
      r.setTextContent(impactNode, "No impact analysis yet")


  # Its own effect: the timeline reads every history, and an inspector edit
  # must not rebuild the token list above.
  createRenderEffect proc() =
    let enabled = vm.foundationUndoIsNext
    r.setAttribute(undoButton, "aria-disabled",
      if enabled: "false" else: "true")
    r.setAttribute(undoButton, "title",
      if enabled: "Undo the last foundation token edit"
      elif vm.foundations.undoStack.val.len > 0:
        "A more recent edit comes first; undo it with Mod+Z"
      else: "No foundation token edit to undo")
    r.setStyle(undoButton, "opacity", if enabled: "1" else: "var(--isonim-disabled-opacity, 0.5)")

  page
