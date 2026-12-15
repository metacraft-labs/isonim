## IsoNim Editor — shell View (three-panel layout).
##
## Fully dogfoods IsoNim: all elements via ui macro with if/for/case.
## Only uses manual setStyle for reactive effects (createRenderEffect).

import isonim/core/nondet as nondet
from nim_everywhere/platform import HttpRequest, HttpResponse, HttpMethod, hmPost
when defined(js):
  from std/jsffi import JsObject
import isonim/editor/views/view_lifecycle
import std/[json, math, options, sets, strutils, tables]

import isonim/core/[signals, computation, owner]
from isonim/core/batch import untrack
import isonim/dsl/ui
import isonim/viewmodel  # AsyncState (asIdle/asLoading/asReady/asError)
import isonim/editor/viewmodels
import isonim/editor/control
import isonim/editor/types
import isonim/editor/preview_zoom
import isonim/editor/preview_identity
import isonim/editor/element_semantics
import isonim/editor/views/choice_row
import isonim/editor/views/storyboard
import isonim/editor/views/component_detail
import isonim/editor/views/component_edit
import isonim/editor/views/scene_graph_walk
import isonim/editor/views/foundations_page
import isonim/editor/views/page_preview
import isonim/editor/views/vector_editor
import isonim/editor/views/chat_panel
import isonim/editor/views/icons
import isonim/editor/views/design_review_mount as design_review_mount_view
import isonim/editor/views/widgets as editor_widgets
import isonim/editor/views/widgets/inspector_search
import isonim/editor/views/widgets/exposed_css_rows
from isonim/editor/views/widgets/property_commit import inspectorRowWiring
import isonim/editor/views/widgets/gradient_editor
import isonim/editor/views/widgets/shadow_editor
import isonim/editor/views/widgets/timing_editor
import isonim/editor/views/widgets/section_raw_css
from isonim/core/context import provide
import isonim/editor/design_review/brief_format
import isonim/editor/design_review/brief_index
import isonim/editor/design_review/brief_index_static
import isonim/editor/design_review/editor_http_client as editor_http_client
import isonim/editor/views/spec_pane as spec_pane_view
import isonim/editor/views/spec_comment_popover as spec_comment_popover_view
import isonim/editor/views/spec_comment_chat as spec_comment_chat_view

# ---------------------------------------------------------------------------
# Theme tokens
# ---------------------------------------------------------------------------
const
  editorProductName = "IsoNim Editor"
  editorVersion = "0.1.0"
  bgBase = "var(--isonim-bg-base, #F7F5F0)"
  bgSurface* = "var(--isonim-bg-surface, #F2EFE9)"
  bgSidebar = "var(--isonim-bg-sidebar, #FAF8F4)"
  bgToolbar = "var(--isonim-bg-toolbar, #FCFBF8)"
  bgEdgeStrip = "var(--isonim-bg-edge, #EFECE5)"
  bgPreview* = "var(--isonim-bg-preview, #F2EFE9)"
  bgCanvas* = "var(--isonim-bg-canvas, #E9E5DC)"
  border* = "var(--isonim-border, #E5E0D7)"
  borderStrong = "var(--isonim-border-strong, #D5CFC5)"
  borderFaint* = "var(--isonim-border-faint, #ECE8E1)"
  textPrimary* = "var(--isonim-text-primary, #1D1C1A)"
  textSecondary* = "var(--isonim-text-secondary, #4A4742)"
  textMuted* = "var(--isonim-text-muted, #6B675F)"
  sidebarCaptionFont = "10px"   ## section headers, small captions
  sidebarBodyFont    = "12px"   ## every row, and the search inputs
  sidebarIconFont    = "12px"   ## every glyph that is not text
  textDim = "var(--isonim-text-dim, #8D887E)"
  accent* = "var(--isonim-accent, #775403)"
  accentSoft* = "var(--isonim-accent-soft, #FFF8D4)"
  accentHot = "var(--isonim-accent-hot, #775403)"

const inspectorSections = [
  isLayout, isSize, isSpacing, isPosition, isFill, isStroke, isTypography,
  isEffects, isTransitions, isFilters, isState, isSource]

const inspectorSectionNames = [
  "Layout", "Size", "Space", "Pos", "Fill", "Stroke", "Type", "FX", "Trans",
  "Filter", "State", "Source"]

func inspectorSectionAttr*(section: InspectorSection): string =
  ## ``data-inspector-section`` value for an ``InspectorSection`` enum
  ## entry. The 12 legacy slugs (``layout``, ``size``, ``spacing``, …)
  ## match ``sectionFullTitle`` in ``component_edit.nim`` lower-cased.
  ## Phase C (2026-05-28) extends the mapping with the four section-
  ## catalogue additions (Appearance, Selection colors,
  ## Component properties, Export) so the section frame click handlers
  ## can resolve their owning ``InspectorSection`` value cheaply.
  case section
  of isLayout: "layout"
  of isSize: "size"
  of isSpacing: "spacing"
  of isPosition: "position"
  of isFill: "fill"
  of isStroke: "stroke"
  of isTypography: "typography"
  of isEffects: "effects"
  of isTransitions: "transitions"
  of isFilters: "filters"
  of isState: "state"
  of isSource: "source"
  of isAppearance: "appearance"
  of isSelectionColors: "selection-colors"
  of isComponentProps: "component-properties"
  of isExport: "export"

func inspectorSectionFromAttr*(slug: string): InspectorSection =
  ## Inverse of ``inspectorSectionAttr``. Returns ``isLayout`` for
  ## unknown slugs so the caller can decide whether to no-op. Tests
  ## should pin the round-trip property.
  case slug
  of "layout": isLayout
  of "size": isSize
  of "spacing": isSpacing
  of "position": isPosition
  of "fill": isFill
  of "stroke": isStroke
  of "typography": isTypography
  of "effects": isEffects
  of "transitions": isTransitions
  of "filters": isFilters
  of "state": isState
  of "source": isSource
  of "appearance": isAppearance
  of "selection-colors": isSelectionColors
  of "component-properties": isComponentProps
  of "export": isExport
  else: isLayout

const sidebarSections = [
  ssUserJourneys, ssPages, ssComponents, ssFoundations, ssGuidelines]

# M-EVP-9: quick-nav category order. One icon per StoryKind
# *category type* (skPattern is folded into the Components section, so
# it doesn't get its own icon). Five icons total, in the SAME order as
# the five sidebar sections below them (``sidebarSections``), so the
# strip reads as an index of the list it jumps into.
const quickNavCategories: array[5, StoryKind] = [
  skFlow, skPage, skComponent, skFoundation, skGuideline]

func quickNavLabel(kind: StoryKind): string =
  case kind
  of skFoundation: "Foundations"
  of skComponent: "Components"
  of skPattern: "Components"
  of skPage: "Pages"
  of skFlow: "User Journeys"
  of skGuideline: "Guidelines"
  of skVectorSymbol: "Foundations" # M-EVP-8: vector symbols fold into Foundations.

func quickNavIcon(kind: StoryKind): tuple[name, svg: string] =
  ## CodeTracer icon for a story kind (``name`` = the ``ct*`` constant,
  ## written to ``data-icon``). Shared by the quick-nav strip, the section
  ## headers and the group rows so one kind reads the same everywhere.
  case kind
  of skFoundation: ("ctExtEditColorPalette", ctExtEditColorPalette)
  of skComponent: ("ctExtDashboardLayoutSquare", ctExtDashboardLayoutSquare)
  of skPattern: ("ctExtLayoutTwoColumns", ctExtLayoutTwoColumns)
  of skPage: ("ctExtDashboardLayout", ctExtDashboardLayout)
  of skFlow: ("ctExtHierarchy", ctExtHierarchy)
  of skGuideline: ("ctExtContentBookOpen", ctExtContentBookOpen)
  of skVectorSymbol: ("ctExtEditPencil", ctExtEditPencil) # M-EVP-8

func quickNavSectionId(kind: StoryKind): string =
  ## Slug used in ``data-quicknav-section`` markers on the section
  ## body, so the quick-nav handler can ``scrollIntoView`` the right
  ## section.
  case kind
  of skFoundation: "foundations"
  of skComponent: "components"
  of skPattern: "components"
  of skPage: "pages"
  of skFlow: "user-journeys"
  of skGuideline: "guidelines"
  of skVectorSymbol: "foundations" # M-EVP-8: vector symbols nest inside Foundations.

func sectionToQuickNavKind(section: SidebarSection): StoryKind =
  case section
  of ssUserJourneys: skFlow
  of ssPages: skPage
  of ssComponents: skComponent
  of ssFoundations: skFoundation
  of ssGuidelines: skGuideline

func sectionLabel(section: SidebarSection): string =
  case section
  of ssUserJourneys:
    "User Journeys"
  of ssPages:
    "Pages"
  of ssComponents:
    "Components"
  of ssFoundations:
    "Foundations"
  of ssGuidelines:
    "Guidelines"

func sectionIcon(section: SidebarSection): tuple[name, svg: string] =
  quickNavIcon(sectionToQuickNavKind(section))

func sectionView(section: SidebarSection): EditorView =
  case section
  of ssUserJourneys:
    evStoryboard
  of ssPages:
    evPagePreview
  of ssComponents, ssGuidelines:
    evComponentDetail
  of ssFoundations:
    evFoundationsPage

func groupInSection(group: StoryGroup; section: SidebarSection): bool =
  case section
  of ssUserJourneys:
    group.kind == skFlow
  of ssPages:
    group.kind == skPage
  of ssComponents:
    group.kind in {skComponent, skPattern}
  of ssFoundations:
    group.kind in {skFoundation, skVectorSymbol}
      # M-EVP-8: vector-symbol groups appear in the Foundations section.
  of ssGuidelines:
    group.kind == skGuideline

func sectionEmptyText(section: SidebarSection): string =
  ## What an expanded section with no stories says in place of its tree:
  ## what belongs in the section, and how a workspace puts it there (a
  ## ``StoryGroup`` of the section's ``StoryKind`` in
  ## ``EditorWorkspace.storyGroups``; ``groupInSection`` is the mapping).
  ## Without it an empty section expands to nothing, which reads as a
  ## failure to load rather than as a workspace that declares no such
  ## stories.
  case section
  of ssUserJourneys:
    "No user journeys. A journey is a sequence of pages joined by the " &
      "user's actions. A workspace lists one by declaring a story group " &
      "of kind skFlow."
  of ssPages:
    "No pages. A page is a whole screen with realistic data, shown in the " &
      "page preview at a screen size. A workspace lists one by declaring " &
      "a story group of kind skPage."
  of ssComponents:
    "No components. A component is one UI element in one state. A " &
      "workspace lists one by declaring a story group of kind skComponent " &
      "or skPattern."
  of ssFoundations:
    "No foundations. Foundations are the design tokens and the vector " &
      "symbols. A workspace lists them by declaring a story group of kind " &
      "skFoundation or skVectorSymbol."
  of ssGuidelines:
    "No guidelines. A guideline is a usage rule with examples. A " &
      "workspace lists one by declaring a story group of kind skGuideline."

func groupShowsStoriesInSidebar(group: StoryGroup): bool =
  ## User Journeys are opened as journey rows; their step/page cards live on
  ## the storyboard canvas and navigate to the matching Pages story.
  group.kind != skFlow

proc makeButton[R, E](r: R; node: E; label: string) =
  r.setAttribute(node, "role", "button")
  r.setAttribute(node, "tabindex", "0")
  r.setAttribute(node, "aria-label", label)

proc groupToggleHandler(vm: EditorVM; groupName: string): proc() =
  let captured = groupName
  result = proc() = vm.sidebar.toggleGroup(captured)

proc journeyOpenHandler(vm: EditorVM): proc() =
  result = proc() =
    vm.setActiveView(evStoryboard)
    vm.sidebar.setSectionExpanded(ssUserJourneys, true)

proc sectionToggleHandler(vm: EditorVM; section: SidebarSection): proc() =
  let captured = section
  result = proc() =
    vm.sidebar.toggleSection(captured)

proc sectionOpenHandler(vm: EditorVM; section: SidebarSection): proc() =
  let captured = section
  result = proc() =
    vm.setActiveView(sectionView(captured))
    vm.sidebar.setSectionExpanded(captured, true)

proc storySelectHandler(vm: EditorVM; story: StoryRef): proc() =
  let captured = story
  result = proc() = discard vm.sidebar.selectStory(vm, captured)

proc openVectorEditorHandler*(vm: EditorVM; story: StoryRef): proc() =
  ## M-EVP-8: inline Edit affordance handler. Opens the vector editor
  ## on the supplied vector-symbol story. Defined ``*`` so the page /
  ## component preview hooks (Edit-mode double-click) can re-use it.
  let captured = story
  result = proc() = discard vm.openVectorEditor(captured)

proc closeVectorEditorHandler*(vm: EditorVM): proc() =
  ## M-EVP-8: chrome-bar back affordance handler.
  result = proc() = vm.closeVectorEditor()

proc vectorUsageNextHandler*(vm: EditorVM): proc() =
  result = proc() = vm.nextVectorUsage()

proc vectorUsagePrevHandler*(vm: EditorVM): proc() =
  result = proc() = vm.prevVectorUsage()

proc vectorUsageJumpHandler*(vm: EditorVM; index: int): proc() =
  let captured = index
  result = proc() =
    let total = vm.vectorEditorUsages.val.len
    if captured >= 0 and captured < total:
      vm.vectorEditorUsageIndex.val = captured

proc platformHandler(vm: EditorVM; platform: Platform): proc() =
  let captured = platform
  result = proc() =
    if vm.streamingPreview != nil and
        captured in vm.streamingPreview.availableBackends.val:
      selectBackend(vm.streamingPreview, captured)
    vm.changePlatform(captured)

proc viewportSelectHandler(vm: EditorVM; viewport: PreviewViewport): proc() =
  let captured = viewport
  result = proc() = vm.changeViewport(captured)

proc inspectorSectionHandler(vm: EditorVM; section: InspectorSection): proc() =
  let captured = section
  result = proc() = vm.switchInspectorSection(captured)

proc inspectorPropertyEditHandler[R, E](r: R; vm: EditorVM; input: E;
    property: string): proc() =
  let capturedProperty = property
  let capturedInput = input
  result = proc() =
    discard vm.editCssProperty(capturedProperty, r.inputValue(capturedInput),
      pesLocal, peoInspector)

proc editModeHandler(vm: EditorVM; mode: EditMode): proc() =
  let captured = mode
  result = proc() =
    case captured
    of emSpec:
      # Phase L (2026-05-28): selecting Spec drives the surfaceSig +
      # editMode coupling via setEditMode. There is no dedicated
      # ``eckSpec`` command; the mode strip flips editMode directly
      # so the spec pane mounts and the AI assistant takes the
      # sidebar.
      vm.setEditMode(emSpec)
    of emView:
      discard vm.runEditorCommand(eckInspect)
    of emComment:
      discard vm.runEditorCommand(eckComment)
    of emEdit:
      discard vm.runEditorCommand(eckEdit)

proc searchInputHandler[R, E](r: R; vm: EditorVM; input: E): proc() =
  let capturedInput = input
  result = proc() = vm.sidebar.setSearch(r.inputValue(capturedInput))

proc dispatchSidebarSectionScroll(sectionId: string) =
  ## M-EVP-9: ask the host page to scroll the matching sidebar section
  ## into view. Native renderers make this a no-op; only the JS target
  ## wires this through to ``scrollIntoView``, and only where a host
  ## document exists. A JS build with no document (Node, rendering
  ## through the headless mock) has no section to scroll, so the click
  ## still activates the category and the scroll is skipped.
  when defined(js):
    {.emit: ["""
      (function () {
        if (typeof document === 'undefined' ||
            typeof document.querySelector !== 'function') return;
        const toJsString = (raw) => Array.isArray(raw)
          ? String.fromCharCode.apply(null, raw)
          : String(raw || '');
        const id = toJsString(""", sectionId, """);
        if (!id) return;
        const el = document.querySelector('[data-quicknav-section="' + id + '"]');
        if (el && typeof el.scrollIntoView === 'function') {
          el.scrollIntoView({ block: 'start', behavior: 'smooth' });
        }
      })();
    """].}
  else:
    discard sectionId

proc quickNavHandler(vm: EditorVM; kind: StoryKind): proc() =
  ## M-EVP-9: click handler for a quick-nav icon. Empty categories
  ## refuse the click (the icon carries ``aria-disabled="true"`` and
  ## ``tabindex="-1"`` so the affordance is also a11y-disabled). Live
  ## categories activate, collapse siblings, and scroll into view.
  let captured = kind
  result = proc() =
    if not vm.sidebar.categoryHasStories(captured):
      return
    vm.sidebar.setActiveCategory(captured)
    dispatchSidebarSectionScroll(quickNavSectionId(captured))

proc matchesSidebarSearch(query: string; group: StoryGroup): bool =
  ## M-EVP-9: a group is visible if any of its stories matches (or if
  ## the query is empty). We DON'T treat the group description as a
  ## match — story names are the user-facing filter target per the
  ## spec ("Search input filters story names in real time"). Group
  ## name still matches because it functions as the component path.
  if query.len == 0:
    return true
  let q = query.toLowerAscii()
  if q in group.name.toLowerAscii():
    return true
  for item in group.items:
    if q in item.name.toLowerAscii():
      return true

proc matchesSidebarSearch(query: string; group: StoryGroup;
    item: StoryItem): bool =
  ## M-EVP-9: a story is visible if its name matches OR its
  ## component-path (group name) matches OR the query is empty. The
  ## group description is intentionally NOT consulted — otherwise a
  ## stray word in the description ("colors, typography, spacing")
  ## would surface every sibling item under the group as a "match".
  if query.len == 0:
    return true
  let q = query.toLowerAscii()
  if q in group.name.toLowerAscii():
    return true
  q in item.name.toLowerAscii()

proc isSelectedStory(vm: EditorVM; story: StoryRef): bool =
  let selected = vm.selectedStory.val
  selected.group == story.group and selected.name == story.name and
    selected.kind == story.kind

proc isActiveInspectorSection(vm: EditorVM; section: InspectorSection): bool =
  vm.inspector.activeSection.val == section

proc bindSidebarStoryState[R, E](r: R; node: E; vm: EditorVM;
    story: StoryRef) =
  ## M-EVP-4: sidebar row selection state. The selected row carries the
  ## indigo `accent` as a left border AND an accent-tinted background
  ## (`accentSoft`). Every row — selected or not — declares a
  ## ``border-left: <w>px solid <color>`` so the row's left edge does
  ## not shift horizontally when selection toggles. Unselected rows
  ## use ``transparent``, which renders nothing but reserves the same
  ## width.
  ##
  ## M-EVP-12 fix-cycle 1: bumped from 3 px to 4 px so the accent
  ## reads as the dominant selection cue at full-window screenshot
  ## scale; the previous 3 px stripe was easy to miss against the
  ## `accentSoft` background tint at 1920×1080.
  let captured = story
  createRenderEffect proc() =
    let isSelected = vm.isSelectedStory(captured)
    r.setAttribute(node, "aria-current", if isSelected: "true" else: "false")
    # Padding identical between states; the 4 px transparent / accent
    # border-left handles the visual indent rhythm. Vertical padding
    # mirrors the v4 polish (7 px) so the row reads at ~32 px tall.
    r.setStyle(node, "padding", "7px 12px 7px 28px")
    r.setStyle(node, "background-color",
        if isSelected: accentSoft else: "transparent")
    r.setStyle(node, "border-left-width", "4px")
    r.setStyle(node, "border-left-style", "solid")
    r.setStyle(node, "border-left-color",
        if isSelected: accent else: "transparent")

proc bindSidebarGroupFilter[R, E](r: R; node: E; vm: EditorVM;
    group: StoryGroup) =
  let captured = group
  createRenderEffect proc() =
    r.setStyle(node, "display",
      if matchesSidebarSearch(vm.sidebar.searchQuery.val, captured): "flex"
      else: "none")

proc bindSidebarSectionState[R, E](r: R; header, disclosure, chevron, body,
    emptyNote: E; vm: EditorVM; section: SidebarSection) =
  let captured = section
  createRenderEffect proc() =
    let expanded = vm.sidebar.sections.val.isExpanded(captured)
    let active = vm.activeView.val == sectionView(captured)
    # A section is empty by the same rule that disables its quick-nav icon
    # (M-EVP-9), so the two never disagree. It reads ``groups``, so a
    # workspace whose groups change (a catalog refresh) updates the note.
    let empty = not vm.sidebar.categoryHasStories(
      sectionToQuickNavKind(captured))
    r.setAttribute(header, "data-section-empty",
        if empty: "true" else: "false")
    r.setStyle(emptyNote, "display", if empty: "block" else: "none")
    r.setAttribute(disclosure, "aria-expanded",
        if expanded: "true" else: "false")
    if expanded: r.paintCtIcon(chevron, ctUiChevronDown)
    else: r.paintCtIcon(chevron, ctUiChevronRight)
    r.setStyle(header, "background-color",
      if active: accentSoft elif expanded: bgSurface else: "transparent")
    r.setStyle(body, "display", if expanded: "flex" else: "none")

proc bindSidebarGroupState[R, E](r: R; header, body, chevron: E;
    vm: EditorVM; groupName: string) =
  let captured = groupName
  createRenderEffect proc() =
    var expanded = false
    for group in vm.sidebar.groups.val:
      if group.name == captured:
        expanded = group.expanded
    r.setAttribute(header, "aria-expanded", if expanded: "true" else: "false")
    if expanded: r.paintCtIcon(chevron, ctUiChevronDown)
    else: r.paintCtIcon(chevron, ctUiChevronRight)
    r.setStyle(body, "display", if expanded: "flex" else: "none")

proc bindSidebarItemFilter[R, E](r: R; node: E; vm: EditorVM;
    group: StoryGroup; item: StoryItem) =
  let capturedGroup = group
  let capturedItem = item
  createRenderEffect proc() =
    r.setStyle(node, "display",
      if matchesSidebarSearch(vm.sidebar.searchQuery.val, capturedGroup,
          capturedItem): "flex" else: "none")

proc bindQuickNavIcon[R, E](r: R; node: E; vm: EditorVM; kind: StoryKind) =
  ## M-EVP-9: keep each quick-nav icon's enabled/active state in sync
  ## with ``vm.sidebar.groups`` (empty -> disabled) and
  ## ``vm.sidebar.activeCategory`` (active -> tinted background +
  ## ``aria-pressed="true"``).
  ##
  ## M-EVP-12 fix-cycle 1: the active state previously used
  ## ``accentSoft`` background + ``textPrimary`` text. That combo was
  ## too subtle for the v5-style screenshot review — the active icon
  ## read as "slightly tinted" rather than "selected". The fix:
  ## the active icon gets a 2 px accent border + the brighter
  ## ``accent`` color for the glyph, so it's unambiguously selected.
  ## The disabled state also drops to ``opacity: 0.4`` (was 0.45)
  ## per the brief's "≥ 40 % opacity drop" guidance.
  ##
  ## M-EVP-12 fix-cycle 2: pass-2 review still rated the active state
  ## as "is this on or off?" ambiguous — the ``accentSoft`` fill was
  ## too low-contrast against the dark sidebar. Bump the background to
  ## a saturated ``rgba(124,122,237,0.35)`` (the ``accent`` colour at
  ## 35 % alpha), keep the 2 px accent border + accent glyph colour,
  ## and add a 4 px accent dot below the icon (rendered via an inset
  ## ``box-shadow`` so we don't need to mutate child markup) as a
  ## redundant cue for unambiguous active read.
  ##
  ## Design call (2026-12): quiet active state. The active tile is shown by
  ## its accent icon and caption alone: no fill, no ring, no dot. Hover dims
  ## an inactive tile's icon to 70 % (``[data-quicknav-icon]`` in
  ## index.html); the active tile never dims.
  let captured = kind
  createRenderEffect proc() =
    let hasStories = vm.sidebar.categoryHasStories(captured)
    let activeOpt = vm.sidebar.activeCategory.val
    let active = activeOpt.isSome and activeOpt.get == captured
    r.setAttribute(node, "aria-disabled",
      if hasStories: "false" else: "true")
    r.setAttribute(node, "data-category-empty",
      if hasStories: "false" else: "true")
    r.setAttribute(node, "tabindex",
      if hasStories: "0" else: "-1")
    r.setAttribute(node, "aria-pressed",
      if active: "true" else: "false")
    r.setAttribute(node, "data-active",
      if active and hasStories: "true" else: "false")
    r.setStyle(node, "color",
      if not hasStories: textDim
      elif active: accentHot
      else: textMuted)
    r.setStyle(node, "background-color", "transparent")
    r.setStyle(node, "box-shadow", "none")
    r.setStyle(node, "cursor",
      if hasStories: "pointer" else: "default")
    r.setStyle(node, "opacity",
      if hasStories: "1" else: "var(--isonim-disabled-opacity, 0.4)")

proc bindInspectorTabState[R, E](r: R; node: E; vm: EditorVM;
    section: InspectorSection) =
  let captured = section
  createRenderEffect proc() =
    let isActive = vm.isActiveInspectorSection(captured)
    r.setAttribute(node, "aria-selected", if isActive: "true" else: "false")
    r.setStyle(node, "color", if isActive: accent else: textMuted)
    r.setStyle(node, "box-shadow",
      if isActive: "inset 0 -2px 0 " & accent else: "none")

proc bindStatusPanelButton[R, E](r: R; node: E; vm: EditorVM;
    panel: EditorPanel) =
  let captured = panel
  createRenderEffect proc() =
    let panels = vm.panels.val
    let active =
      case captured
      of epSidebar: panels.sidebar
      of epInspector: panels.inspector
    r.setAttribute(node, "aria-pressed", if active: "true" else: "false")
    # Chrome-bar quiet active state: no fill, accent icon.
    r.setStyle(node, "background-color", "transparent")
    r.setStyle(node, "color", if active: accentHot else: textDim)

proc bindRightPanelWidth[R, E](r: R; node, handle: E; vm: EditorVM) =
  ## Mirrors ``vm.rightPanelWidth`` onto the panel and onto its resize
  ## handle's ``aria-valuenow`` in the one effect the width already had.
  createRenderEffect proc() =
    let value = vm.rightPanelWidth.val
    let width = $value & "px"
    r.setStyle(node, "width", width)
    r.setStyle(node, "flex-basis", width)
    r.setStyle(node, "min-width", $rightPanelMinWidth & "px")
    r.setStyle(node, "max-width", $rightPanelMaxWidth & "px")
    r.setAttribute(node, "data-right-panel-width", $value)
    r.setAttribute(handle, "aria-valuenow", $value)

type SidebarResizeSide = enum
  srsLeftSidebar, srsRightPanel

proc installSidebarResizeKeyboard[R, E](r: R; handle: E; vm: EditorVM;
    side: SidebarResizeSide) =
  ## Editor spec "Resizable sidebars": each 4 px resize handle is also a
  ## WAI-ARIA window splitter -- a focusable vertical ``separator`` whose
  ## value is the panel width. ArrowLeft / ArrowRight move the handle
  ## ``sidebarResizeKeyStep`` px in that direction, Home / End set the
  ## minimum / maximum width, and every other key is left alone. The pointer
  ## drag itself is the per-handle shim below each call site.
  mixin preventDefault
  let minWidth =
    case side
    of srsLeftSidebar: leftSidebarMinWidth
    of srsRightPanel: rightPanelMinWidth
  let maxWidth =
    case side
    of srsLeftSidebar: leftSidebarMaxWidth
    of srsRightPanel: rightPanelMaxWidth
  r.setAttribute(handle, "role", "separator")
  r.setAttribute(handle, "aria-orientation", "vertical")
  r.setAttribute(handle, "tabindex", "0")
  r.setAttribute(handle, "aria-label",
    if side == srsLeftSidebar: "Resize left sidebar" else: "Resize right sidebar")
  r.setAttribute(handle, "aria-valuemin", $minWidth)
  r.setAttribute(handle, "aria-valuemax", $maxWidth)
  var alive = true
  onCleanup proc() = alive = false
  let capturedVm = vm
  proc current(): int =
    case side
    of srsLeftSidebar: capturedVm.leftSidebarWidth.val
    of srsRightPanel: capturedVm.rightPanelWidth.val
  proc apply(width: int) =
    case side
    of srsLeftSidebar: capturedVm.setLeftSidebarWidth(width)
    of srsRightPanel: capturedVm.setRightPanelWidth(width)
  r.addEventListener(handle, "keydown", proc(ev: auto) =
    if not alive:
      return
    let key = choiceKey(ev)
    # Moving the handle left narrows the left sidebar and widens the right.
    let towardsLeft =
      if side == srsLeftSidebar: -sidebarResizeKeyStep
      else: sidebarResizeKeyStep
    let next =
      case key
      of "ArrowLeft": current() + towardsLeft
      of "ArrowRight": current() - towardsLeft
      of "Home": minWidth
      of "End": maxWidth
      else: -1
    if next < 0:
      return
    when compiles(ev.preventDefault()):
      ev.preventDefault()
    elif defined(js):
      proc prevent(event: typeof(ev)) {.importjs: "#.preventDefault()".}
      prevent(ev)
    apply(next))
  # Keyboard focus is shown on the 4 px strip itself.
  r.addEventListener(handle, "focus", proc() =
    r.setStyle(handle, "background-color", accent))
  r.addEventListener(handle, "blur", proc() =
    r.setStyle(handle, "background-color", "transparent"))

proc statusPanelButton[R, E](r: R; vm: EditorVM; panel: EditorPanel;
    label, glyph: string): E =
  ## 2026-05-28 icon-coverage expansion: the status-bar sidebar toggles
  ## now render an inline SVG icon instead of a Unicode arrow glyph.
  ## The ``glyph`` parameter is repurposed to hold the SVG markup —
  ## the call sites pass ``currentIconSet().sidebarLeft`` /
  ## ``sidebarRight``. The button size grows from 24x22 to 26x26 so the
  ## SVG icon has room to read at the status-bar density (the previous
  ## arrow glyph was a single text character; the SVG is rendered as
  ## an 18x18 host inside the button chrome to match the sidebar tab
  ## bar's icon size).
  var iconHost: E
  # Only the colours fade (``bindStatusPanelButton``). The chrome bar's
  # compaction rules narrow the button with the preview column, and a
  # transition on the width would leave the row wider than its final
  # layout while the column changes.
  result = ui(r):
    tdiv(width = "26px", height = "26px", border_radius = "4px",
          display = "flex", align_items = "center", justify_content = "center",
          cursor = "pointer",
          transition = "background-color 0.12s, color 0.12s",
          flex_shrink = "0"):
      tdiv(ref = iconHost,
            `aria-hidden` = "true",
            display = "flex", align_items = "center",
            justify_content = "center",
            width = "18px", height = "18px",
            line_height = "1",
            flex_shrink = "0")
  r.setInnerHtml(iconHost, glyph)
  r.makeButton(result, label)
  r.addEventListener(result, "click", proc() = vm.togglePanel(panel))
  # Enter and Space only (editor spec, "Preview-pane chrome layout"): Tab and
  # the modifier keys reach the toggle too, and must not hide the sidebar.
  r.bindChoiceKeyboard(result, true, proc() = vm.togglePanel(panel))
  r.bindStatusPanelButton(result, vm, panel)

type
  StatusBreadcrumbState = enum
    ## How one breadcrumb segment relates to the single selection.
    sbsStory     ## Group / story name — navigation context, not an element
    sbsAncestor  ## An ancestor of the selected element
    sbsSelected  ## The selected element itself
    sbsTrail     ## Deeper than the selection: retained, dimmed, clickable

  StatusBreadcrumbPart = object
    label: string
    id: string
    state: StatusBreadcrumbState
    ancestorIndex: int
      ## Position among the element segments, for the legacy
      ## index-addressed preview fallback used when a segment carries no
      ## stable id. -1 for story segments.

proc statusBreadcrumbParts(vm: EditorVM): seq[StatusBreadcrumbPart] =
  let story = vm.selectedStory.val
  var storyParts: seq[string]
  if story.group.len > 0:
    storyParts.add story.group
  if story.name.len > 0:
    storyParts.add story.name

  let path = vm.inspector.breadcrumbPath()
  var elementParts: seq[StatusBreadcrumbPart]
  for i, entry in path.entries:
    elementParts.add StatusBreadcrumbPart(
      label: entry.label,
      id: entry.id,
      state:
        if i < path.selectedIndex: sbsAncestor
        elif i == path.selectedIndex: sbsSelected
        else: sbsTrail,
      ancestorIndex: i)

  # M-EVP-14 Wave Chrome CR-4: suppress a leading element segment that
  # merely echoes the story path. The page-preview root element commonly
  # labels as the same word as the story leaf (story "Inbox" + root
  # element "Inbox"), which produced breadcrumbs like
  # "Task App / Pages / Inbox / Inbox". The duplicate is dropped from the
  # *story* side rather than the element side: the two read identically,
  # and the element segment is the one you can click to select.
  while storyParts.len > 0 and elementParts.len > 0 and
      storyParts[^1] == elementParts[0].label:
    storyParts.setLen(storyParts.len - 1)

  for label in storyParts:
    result.add StatusBreadcrumbPart(label: label, state: sbsStory,
      ancestorIndex: -1)
  result.add elementParts

proc dispatchPreviewAncestorSelection[E](index: int) =
  when isDomViewHost(E):
    {.emit: ["""
      window.dispatchEvent(new CustomEvent('isonim-select-preview-ancestor', {
        detail: { index: """, index, """ }
      }));
    """].}
  else:
    discard index

proc dispatchPreviewElementVisibility[E](id: string; visible: bool) =
  ## Show or hide the selected element in the preview.
  ##
  ## Preview-only and not written to source: this is the "what would it look
  ## like without this" gesture, and a source edit is a different intent
  ## that the inspector already has rows for.
  when isDomViewHost(E):
    let shown = visible
    {.emit: ["""
      (function () {
      const toJsString = (raw) => Array.isArray(raw)
        ? String.fromCharCode.apply(null, raw)
        : String(raw || '');
      window.dispatchEvent(new CustomEvent('isonim-preview-element-visibility', {
        detail: { id: toJsString(""", id, """), visible: """, shown, """ }
      }));
      })();
    """].}
  else:
    discard id
    discard visible

proc dispatchPreviewElementHover[E](id: string) =
  ## Tell the preview which element the pointer is over, or "" for none.
  ##
  ## Window-scoped like the selection event: the injected bridge listens on
  ## `parent`, so the panel does not need a handle on the frame -- which
  ## matters because the Layers panel lives in the left sidebar and has no
  ## reason to know which view is currently mounting a preview.
  when isDomViewHost(E):
    {.emit: ["""
      (function () {
      const toJsString = (raw) => Array.isArray(raw)
        ? String.fromCharCode.apply(null, raw)
        : String(raw || '');
      window.dispatchEvent(new CustomEvent('isonim-hover-preview-element-id', {
        detail: { id: toJsString(""", id, """) }
      }));
      })();
    """].}
  else:
    discard id

proc dispatchPreviewElementSelection[E](id: string) =
  when isDomViewHost(E):
    {.emit: ["""
      (function () {
      const toJsString = (raw) => Array.isArray(raw)
        ? String.fromCharCode.apply(null, raw)
        : String(raw || '');
      window.dispatchEvent(new CustomEvent('isonim-select-preview-element-id', {
        detail: { id: toJsString(""", id, """) }
      }));
      })();
    """].}
  else:
    discard id

proc previewAncestorSelectionHandler[E](vm: EditorVM; index: int; id: string): proc() =
  let captured = index
  let capturedId = id
  result = proc() =
    dispatchPreviewAncestorSelection[E](captured)
  if capturedId.len > 0:
    result = proc() =
      # ``soBreadcrumb`` is the whole difference between walking this
      # trail and jumping somewhere else: it tells the ViewModel to keep
      # the segments below the one being clicked, so the path stays
      # walkable in both directions. It also arms the trail against the
      # selection echo that the preview bridge sends back for the same
      # element a moment later.
      discard vm.selectInspectorElementById(capturedId, soBreadcrumb)
      dispatchPreviewElementSelection[E](capturedId)

func selectedOriginLabel(element: ElementRef): string =
  if element.properties.len == 0:
    return "none"
  case element.properties[0].origin
  of poTailwindClass: "class"
  of poSetStyle: "style"
  of poThemeToken: "token"
  of poConstant: "const"
  of poInherited: "inherited"

func selectedScopeLabel(element: ElementRef): string =
  for prop in element.properties:
    if prop.sharedCount > 0:
      return "shared"
  if element.tag.len > 0: "local" else: "none"

proc renderStatusBar[R, E](r: R; vm: EditorVM): E =
  var breadcrumbNode: E
  var leftControls: E
  var rightControls: E
  var statusBadges: E
  result = ui(r):
    tdiv(class = "editor-statusbar",
          height = "26px", min_height = "26px",
          display = "flex", align_items = "center",
          justify_content = "space-between",
          gap = "10px", padding = "0 8px",
          background_color = bgToolbar,
          border_top = "1px solid " & border,
          color = textMuted, font_size = "11px"):
      tdiv(ref = leftControls,
            display = "flex", align_items = "center", gap = "6px"):
        discard
      tdiv(display = "flex", align_items = "center", gap = "6px",
            min_width = "0", flex = "1"):
        span(font_size = "10px", color = textDim):
          text "\xE2\x80\xA2"
        tdiv(ref = breadcrumbNode,
              display = "flex", align_items = "center", gap = "4px",
              min_width = "0", overflow = "hidden"):
          discard
      tdiv(ref = rightControls,
            display = "flex", align_items = "center", gap = "6px"):
        tdiv(ref = statusBadges,
              display = "flex", align_items = "center", gap = "5px",
              min_width = "0", overflow = "hidden"):
          discard
        span(color = textDim):
          text editorProductName & " v" & editorVersion
  # Phase Q (2026-05-29): the left + right sidebar toggle buttons used
  # to live here in the status bar's left / right control slots. They
  # were promoted to the chrome bar's leading + trailing bookend
  # positions in ``renderPreviewChromeBar`` so the toggles align
  # vertically with the sidebar headers they control. The
  # ``leftControls`` / ``rightControls`` slots remain in the status
  # bar layout so future affordances can drop in without re-shaping
  # the status row.
  discard leftControls

  # Save failures, and only failures.
  #
  # Saving is automatic, so a successful write is not news -- announcing it
  # would train the eye to ignore this corner, which is the corner that has
  # to work when something goes wrong. A refusal is different: it is the one
  # thing the user has to act on, it names a file they may be sharing with
  # an agent, and it is the difference between "my edit did not take" and
  # "my edit was silently dropped".
  #
  # `role="alert"` so a screen reader is told without the user having to
  # look at a 26px strip at the bottom of the window.
  var saveErrorEl: E
  let saveError = ui(r):
    tdiv(ref = saveErrorEl,
          `data-save-error` = "true",
          role = "alert",
          `aria-live` = "assertive",
          display = "none",
          align_items = "center", gap = "6px",
          max_width = "46vw",
          padding = "0 8px", height = "18px",
          border_radius = "4px",
          background_color = "color-mix(in srgb, var(--isonim-error, #BE302A) 12%, transparent)",
          border = "1px solid color-mix(in srgb, var(--isonim-error, #BE302A) 34%, transparent)",
          color = "var(--isonim-error, #BE302A)",
          font_size = "10px",
          white_space = "nowrap", overflow = "hidden",
          text_overflow = "ellipsis"):
      text ""
  # In the RIGHT slot, immediately left of the version tag, rather than in
  # the left slot. The left slot sits before the breadcrumb, so a message
  # appearing there shoved the breadcrumb sideways -- the status bar moved
  # under the reader at the exact moment it asked them to read something.
  # The right slot is already a quiet corner and the message can grow into
  # it without displacing anything that was being looked at.
  r.insertBefore(rightControls, saveError, statusBadges)

  # A read of the preview that could not put the page back
  # (`previewCaptureFault`): not a save result, so not in `data-save-error`,
  # but an alert like it -- the preview no longer shows the page, and the
  # editor refuses to read it until it is reloaded. The message names what
  # was left changed as the person sees it, and the Reload preview action is
  # what puts it back; a report that only a scroll position was left
  # elsewhere offers Dismiss alone.
  var captureFaultEl, captureFaultText, captureFaultReload,
    captureFaultDismiss: E
  let captureFault = ui(r):
    tdiv(ref = captureFaultEl,
          `data-preview-capture-fault` = "true",
          role = "alert",
          `aria-live` = "assertive",
          display = "none",
          align_items = "center", gap = "6px",
          max_width = "52vw",
          padding = "0 4px 0 8px", height = "18px",
          border_radius = "4px",
          background_color = "color-mix(in srgb, var(--isonim-warn, #995C00) 12%, transparent)",
          border = "1px solid color-mix(in srgb, var(--isonim-warn, #995C00) 38%, transparent)",
          color = "var(--isonim-warn, #995C00)",
          font_size = "10px"):
      span(ref = captureFaultText,
            `data-preview-capture-fault-message` = "true",
            min_width = "0",
            white_space = "nowrap", overflow = "hidden",
            text_overflow = "ellipsis"):
        text ""
      button(ref = captureFaultReload, `type` = "button",
              `data-preview-capture-fault-reload` = "true",
              flex_shrink = "0", height = "14px", padding = "0 6px",
              border = "1px solid color-mix(in srgb, var(--isonim-warn, #995C00) 50%, transparent)",
              border_radius = "3px", background_color = "transparent",
              color = "inherit", font_size = "10px", cursor = "pointer"):
        text "Reload preview"
      button(ref = captureFaultDismiss, `type` = "button",
              `data-preview-capture-fault-dismiss` = "true",
              `aria-label` = "Dismiss the preview notice",
              flex_shrink = "0", height = "14px", padding = "0 4px",
              border = "none", background_color = "transparent",
              color = "inherit", font_size = "10px", cursor = "pointer"):
        text "Dismiss"
  r.insertBefore(rightControls, captureFault, statusBadges)
  r.addEventListener(captureFaultReload, "click", proc() =
    vm.reloadPreviewAfterCaptureFault())
  r.addEventListener(captureFaultDismiss, "click", proc() =
    vm.dismissPreviewCaptureFault())
  createRenderEffect proc() =
    let fault = vm.previewCaptureFault.val
    # Dismissed: hidden, though reads stay refused until the preview is
    # replaced (the next one shows it again).
    let message = if fault.dismissed: "" else: previewCaptureFaultMessage(fault)
    r.setTextContent(captureFaultText, message)
    # The full text in `title` too: the bar truncates.
    r.setAttribute(captureFaultEl, "title", message)
    r.setStyle(captureFaultEl, "display", if message.len > 0: "flex" else: "none")
    r.setStyle(captureFaultReload, "display",
      if fault.changesPage: "inline-block" else: "none")

  # Why the last undo or redo moved nothing visible (`historyNotice`): an
  # undo of an edit an accepted agent proposal replaced before it was saved
  # withdraws nothing, and without a word the keystroke reads as ignored.
  # Not an alert and not a save result -- a quiet `role="status"` note,
  # gone with the next undo, redo or edit.
  var historyNoticeEl: E
  let historyNotice = ui(r):
    span(ref = historyNoticeEl,
          `data-history-notice` = "true",
          role = "status",
          display = "none",
          max_width = "46vw",
          color = textDim,
          font_size = "10px",
          white_space = "nowrap", overflow = "hidden",
          text_overflow = "ellipsis"):
      text ""
  r.insertBefore(rightControls, historyNotice, statusBadges)
  createRenderEffect proc() =
    let notice = vm.inspector.historyNotice.val
    r.setTextContent(historyNoticeEl, notice)
    r.setAttribute(historyNoticeEl, "title", notice)
    r.setStyle(historyNoticeEl, "display", if notice.len > 0: "inline" else: "none")

  createRenderEffect proc() =
    let indicator = vm.saveIndicator()
    if indicator.state == sisFailed:
      let detail =
        if indicator.detail.len > 0: indicator.detail
        else: "The last save was refused."
      r.setTextContent(saveErrorEl, "Not saved \xE2\x80\x94 " & detail)
      # The full text in `title` too: the bar truncates, and the truncated
      # half is usually the half that says what to do about it.
      r.setAttribute(saveErrorEl, "title", detail)
      r.setStyle(saveErrorEl, "display", "flex")
    else:
      r.setTextContent(saveErrorEl, "")
      r.setAttribute(saveErrorEl, "title", "")
      r.setStyle(saveErrorEl, "display", "none")
  createRenderEffect proc() =
    r.clearChildren(statusBadges)
    let selected = vm.inspector.selectedElement.val
    let mode = case vm.editMode.val
      of emSpec: "Spec"
      of emView: "View"
      of emComment: "Comment"
      of emEdit: "Edit"
    # Compact status badges — show only the user-meaningful state. The
    # scope/binding/dirty/write badges are dev-only diagnostics and now
    # live behind the telemetry overlay; the status bar reads as a single
    # quiet line: "mode · selection".
    var badges: seq[string] = @[mode]
    if selected.tag.len > 0:
      badges.add selected.tag
    for i in 0 ..< badges.len:
      let badgeText = badges[i]
      let node = ui(r):
        span(white_space = "nowrap", color = textDim,
              font_size = "10px"):
          text badgeText
      r.appendChild(statusBadges, node)

    r.clearChildren(breadcrumbNode)
    let parts = statusBreadcrumbParts(vm)
    if parts.len == 0:
      let empty = ui(r):
        span(white_space = "nowrap", overflow = "hidden",
              text_overflow = "ellipsis"):
          text "No selection"
      r.appendChild(breadcrumbNode, empty)
    else:
      proc appendBreadcrumb(i: int; part: StatusBreadcrumbPart) =
        # A proc call gives this item its own callback/effect environment.
        let label = part.label
        # Three element states, three fills. The selected segment is the
        # only one wearing the editor's selection colour; ancestors sit
        # on the flat surface chip; the retained tail has no fill at all
        # and is outlined instead, so it reads as "still here, not
        # currently selected" rather than as a greyed-out dead control.
        let chip = ui(r):
          tdiv(`role` = "button", tabindex = "0",
                `aria-label` = "Select breadcrumb " & label,
                `data-breadcrumb-state` = (case part.state
                  of sbsStory: "story"
                  of sbsAncestor: "ancestor"
                  of sbsSelected: "selected"
                  of sbsTrail: "trail"),
                `data-breadcrumb-id` = part.id,
                `aria-current` = (if part.state == sbsSelected: "true" else: "false"),
                padding = "1px 5px", border_radius = "4px",
                white_space = "nowrap", overflow = "hidden",
                text_overflow = "ellipsis", max_width = "180px",
                cursor = "pointer",
                background_color = (case part.state
                  of sbsStory, sbsTrail: "transparent"
                  of sbsAncestor: bgSurface
                  of sbsSelected: accentSoft),
                border = (case part.state
                  of sbsTrail: "1px dashed " & borderStrong
                  else: "1px solid transparent"),
                font_weight = (if part.state == sbsSelected: "600" else: "400"),
                color = (case part.state
                  of sbsStory: textMuted
                  of sbsAncestor: textSecondary
                  of sbsSelected: textPrimary
                  of sbsTrail: textMuted)):
            text label
        if part.state != sbsStory:
          let selectAncestor = previewAncestorSelectionHandler[E](vm,
            part.ancestorIndex, part.id)
          r.addEventListener(chip, "click", selectAncestor)
          r.addEventListener(chip, "keydown", selectAncestor)
          # The dimmed tail is the least obviously clickable thing in the
          # status bar, so it says so on hover: the outline and the text
          # both brighten. Inline handlers rather than a `:hover` rule
          # because this view has no stylesheet to hang one on.
          if part.state == sbsTrail:
            let hovered = chip
            r.addEventListener(chip, "mouseenter", proc() =
              r.setStyle(hovered, "color", textSecondary)
              r.setStyle(hovered, "border", "1px dashed " & accent))
            r.addEventListener(chip, "mouseleave", proc() =
              r.setStyle(hovered, "color", textMuted)
              r.setStyle(hovered, "border", "1px dashed " & borderStrong))
        r.appendChild(breadcrumbNode, chip)
        if i < parts.high:
          let sep = ui(r):
            span(color = textDim):
              text "/"
          r.appendChild(breadcrumbNode, sep)

      for i, part in parts:
        appendBreadcrumb(i, part)

proc bindSceneGraphRow[R, E](vm: EditorVM; r: R; node: E; rowId: string) =
  ## Route a scene-graph row click into the ONE selection the editor has.
  ##
  ## `selectInspectorElementById` is the same proc the preview's keyboard
  ## navigation uses, so a click here and a click in the preview converge
  ## immediately: the Inspector loads the element, the preview outlines it,
  ## and the tree highlights the row. There is no separate "tree selection"
  ## to keep in sync, which is the bug this avoids rather than solves.
  let capturedVm = vm
  let capturedId = rowId
  r.addEventListener(node, "click", proc() =
    capturedVm.selectInspectorElementById(capturedId)
    # Tell the preview too, so the outline moves. The iframe listens for this
    # on its parent; if no preview is mounted the event is simply unheard.
    #
    # Through `dispatchPreviewElementSelection`, NOT a local `{.emit.}`. A Nim
    # `string` on the JS backend is an array of char codes, so handing one
    # straight to a `CustomEvent` detail delivered an array; the iframe's
    # `String(detail.id)` then read "47,85,115,..." and matched nothing, so a
    # row click moved the Inspector but never outlined the element. That
    # helper converts, and is the same one the status-bar breadcrumb uses.
    dispatchPreviewElementSelection[E](capturedId)
  )
  # Hovering a row outlines the element in the preview, dimmer than the
  # selection. The signal alone was never enough: it flagged the ROW, and
  # nothing told the preview, so pointing at a layer highlighted the list
  # and not the thing the list is about.
  #
  # The injected bridge already listens for this and already draws it as a
  # 1px dashed outline against the selection's 2px solid, so "dimmer than
  # selected" needs no new styling -- only the message.
  r.addEventListener(node, "mouseenter", proc() =
    capturedVm.inspector.setLayerHover(capturedId)
    dispatchPreviewElementHover[E](capturedId))
  r.addEventListener(node, "mouseleave", proc() =
    if capturedVm.inspector.hoveredElementId.val == capturedId:
      capturedVm.inspector.setLayerHover("")
      dispatchPreviewElementHover[E](""))

proc installSceneGraphReader[R, E](vm: EditorVM; r: R; host: E) =
  ## Read the preview's element tree from the parent side. THE producer.
  ##
  ## The alternative was to have the preview publish its own tree, which the
  ## selection bridge used to do as well. It cannot serve the scene graph,
  ## because the bridge is injected only OUTSIDE View mode (`page_preview.nim`
  ## and `component_edit.nim` both hand View the raw document deliberately, so
  ## the preview is exactly what ships). The panel is specified as visible in
  ## every mode, so a View-mode-shaped hole in it is not acceptable — and
  ## injecting the bridge into View mode to fill the hole would change the one
  ## mode whose whole job is to be unmodified.
  ##
  ## Running BOTH was worse than either: two producers wrote one signal, the
  ## last writer won, and which tree the panel showed depended on whether the
  ## user had just switched modes or just moved the mouse. The bridge no
  ## longer publishes (see `component_edit.nim`); this is the only producer,
  ## in every mode.
  ##
  ## The srcdoc iframe is same-origin, so the editor can simply walk
  ## `contentDocument` itself. No injection, one code path, every mode.
  ##
  ## It walks the RENDERED DOM, not `[data-isonim-src]`. The attribute is
  ## stamped by the SSR `ui:` DSL on the elements it generates, and that is a
  ## minority of a real page: the grip pilot's home page renders 3465
  ## elements and 70 carry it. Everything assembled as an HTML string (`raw`
  ## in the DSL) or built by the page's own client script has no attribute and
  ## can never have one — a compile-time stamp cannot reach markup the
  ## compiler never saw. Filtering on it produced a 62-row tree for a page
  ## whose visible hierarchy is 230 elements deep-and-wide, which is the
  ## "shallow, incomplete" panel this replaces. Source attribution still comes
  ## from the attribute WHERE IT EXISTS; membership does not depend on it.
  ##
  ## The walk itself is `scene_graph_walk.nim`, the same source text the
  ## in-iframe bridge instantiates, so an element's id is one string on both
  ## sides of the boundary and a row click resolves to the element the bridge
  ## would have selected.
  let capturedVm = vm
  var knownIds: seq[string] = @[]
    ## Ids this reader has already seen. The seeding rule below is "open a
    ## shallow node the first time it appears", and that word `first` is what
    ## needs remembering -- without it, every poll would re-open whatever the
    ## user had just collapsed.
  let ingest = proc(rows: cstring) =
    let parsed = previewDomLayerRows($rows,
      capturedVm.inspector.selectedElement.val.id,
      capturedVm.inspector.hoveredElementId.val,
      capturedVm.inspector.expandedLayerIds.val)
    # Seed the shallow levels open the FIRST time each node is seen.
    #
    # `expandedLayerIds` is a list of explicitly-expanded ids, so an untouched
    # tree would render as a single root row -- technically a tree, useless as
    # a panel. Seeding only ids we have not seen before is what preserves a
    # collapse the user performed: a node they folded is already known, so it
    # is not re-seeded on the next publish and stays folded.
    #
    # How deep to seed is a budget, not a constant. A fixed depth of 2 reads
    # as "shallow" on exactly the trees where it matters: a page composed of
    # `div.w > section > div > ...` wrappers spends its first three levels on
    # containers and shows seven rows, while a flat one shows fifty. The rule
    # is instead "open as many whole levels as fit in `seedBudget` visible
    # rows", which gives a comparable amount of tree whatever the nesting
    # style, and still stops well short of `everything` -- opening every node
    # buries the page structure in leaf spans.
    const seedBudget = 120
    var perDepth: seq[int] = @[]
    for row in parsed:
      while perDepth.len <= row.depth:
        perDepth.add 0
      perDepth[row.depth] += 1
    # Opening every node down to depth `k` makes every row of depth <= k+1
    # visible, so the affordable `k` is one less than the deepest level whose
    # running total still fits. Floor of 2 so a tree that is wide at the top
    # is not left closed by the budget alone.
    var seedDepth = 2
    var visible = 0
    for d in 0 ..< perDepth.len:
      visible += perDepth[d]
      if visible > seedBudget:
        break
      seedDepth = max(seedDepth, d - 1)
    var seeded = capturedVm.inspector.expandedLayerIds.val
    var changed = false
    for row in parsed:
      if row.childCount > 0 and row.depth <= seedDepth and
          row.id notin knownIds:
        knownIds.add row.id
        if row.id notin seeded:
          seeded.add row.id
          changed = true
      elif row.id notin knownIds:
        knownIds.add row.id
    if changed:
      capturedVm.inspector.expandedLayerIds.val = seeded

    # The reader decides when an empty tree is real (see `emptyPolls`), so an
    # empty arriving here is deliberate and is published. The flicker guard
    # lives at the producer, where the timing information is.
    capturedVm.inspector.setSelectionTree(parsed)
  let walkSource: cstring = cstring(sceneGraphWalkJs)
  let frameSelector: cstring = cstring(selectedStoryPreviewFrameSelector)
  when isDomViewHost(E):
    {.emit: ["""
      (function(ingest, host, walkSource, frameSelector, model) {
        if (!host || typeof host.closest !== 'function') return;
        // One parent producer per model; UI mounts own their registrations.
        // A replacement mount joins before old cleanup without losing its
        // reader, and another editor's teardown cannot clear this record.
        const runtime = window.__isonimSceneGraphReaderRuntime ||= {records: new Map()};
        const existing = runtime.records.get(model);
        if (existing && !existing.closed) { existing.register(host); return; }
        // `polls` counts the reader's timed polls (not the notification
        // walks). It is read-only state for tests and tooling that need to
        // know the reader has looked at the current frames, rather than
        // waiting a guessed interval.
        const record = {owners: new Set(), preferred: host, closed: false,
          frame: null, doc: null, docObserver: null, roots: new Map(), polls: 0};
        runtime.records.set(model, record);
        window.__isonimSceneGraphReaderInstalled = true;
        // The walk is a Nim const shared with the injected preview bridge.
        // The editor's own window needs its own instance of it; a script
        // element is the plainest way to evaluate it here without a second
        // copy of the source living in this file.
        if (!window.__isonimSceneGraphWalk) {
          try {
            var tag = document.createElement('script');
            tag.setAttribute('data-isonim-scene-graph-walk', 'true');
            tag.textContent = walkSource;
            document.head.appendChild(tag);
          } catch (e) {}
        }
        var lastSignature = '';
        function previewDoc() {
          // The tree describes the SELECTED story, so only the views' frames
          // that preview the selected story are candidates
          // (`selectedStoryPreviewFrameSelector`, preview_identity.nim, the
          // same list the control host's capture reads). It is a list of the
          // frames that qualify, not every iframe minus the ones known not
          // to: any other frame on screen pictures some other screen, and
          // picking among all of them let a storyboard flow card's rendered
          // page stand in for the selected story because it was larger.
          //
          // Several of these frames exist at once (the detail view, the edit
          // view, and hidden ones kept mounted). Only a VISIBLE one is the
          // preview the user is looking at: a hidden one is a still-mounted
          // previous story, and returning it left the tree showing the old
          // page when stories switched -- measured, not hypothetical. With no
          // visible candidate there is no selected story's document on
          // screen, and the reader publishes the empty state.
          //
          // Among visible candidates, a frame under the most recently
          // registered or loaded editor root wins, and element count is only
          // the tie-break after that.
          var frames = [];
          const preferredRoot = record.preferred && record.preferred.isConnected &&
            record.preferred.closest('[data-isonim-editor="true"]');
          for (const owner of record.owners) {
            if (!owner.isConnected || owner.__isonimViewDisposed) continue;
            const root = owner.closest('[data-isonim-editor="true"]');
            if (!root) continue;
            for (const frame of root.querySelectorAll(frameSelector)) {
              if (!frames.includes(frame)) frames.push(frame);
            }
          }
          var best = null, bestScore = -1;
          for (var i = 0; i < frames.length; i++) {
            try {
              var f = frames[i];
              var d = f.contentDocument;
              if (!d || !d.body) continue;
              var n = d.body.querySelectorAll('*').length;
              if (n === 0) continue;
              var rect = f.getBoundingClientRect();
              var visible = rect.width > 1 && rect.height > 1 &&
                f.offsetParent !== null;
              if (!visible) continue;
              var score = n;
              if (preferredRoot && preferredRoot.contains(f)) score += 10000000;
              if (score > bestScore) { bestScore = score; best = d; }
            } catch (e) {}
          }
          return bestScore > 0 ? best : null;
        }
        function build(doc) {
          if (!window.__isonimSceneGraphWalk) return [];
          // No `selected` argument: the row flags are applied on the Nim
          // side from `vm.inspector`, which is the one selection both the
          // panel and the preview read.
          return window.__isonimSceneGraphWalk(doc).layerTree(null);
        }
        // Distinguish "this preview has nothing in it" from "the preview is
        // between renders". Both look like zero rows for an instant; only the
        // first should empty the panel. Two consecutive empty polls (~1.4s)
        // is the threshold -- a reload is far quicker than that, and a story
        // that genuinely renders nothing never stops being empty.
        var emptyPolls = 0;
        function tick(notificationOnly) {
          if (record.closed) return;
          if (notificationOnly !== true) record.polls++;
          updateRoots();
          try {
            var doc = previewDoc();
            observeDocument(doc);
            if (!doc) {
              // Notifications do not shorten the two real-poll empty guard.
              if (notificationOnly !== true) emptyPolls++;
              if (emptyPolls === 2 && lastSignature !== 'EMPTY') {
                lastSignature = 'EMPTY';
                ingest('[]');
              }
              return;
            }
            var rows = build(doc);
            // An empty loaded document can contain injected editor chrome.
            // Its DOM count is nonzero while the shared walk has no layers;
            // preserve the same temporal reload guard as a missing document.
            if (!rows.length) {
              if (notificationOnly !== true) emptyPolls++;
              if (emptyPolls === 2 && lastSignature !== 'EMPTY') {
                lastSignature = 'EMPTY'; ingest('[]');
              }
              return;
            }
            emptyPolls = 0;
            // Signature-gated: the walk is cheap but re-entering the reactive
            // graph is not, and an unconditional publish every poll would
            // re-render the panel forever.
            // Interior identities, labels and source metadata can change
            // while count/first/middle/last remain the same. Hover/selection
            // belong to the VM and must not create a publication feedback loop.
            var sig = JSON.stringify(rows.map(function (row) {
              const value = Object.assign({}, row);
              delete value.hovered; delete value.selected;
              return value;
            }));
            if (sig === lastSignature) return;
            lastSignature = sig;
            ingest(JSON.stringify(rows));
          } catch (e) {}
        }
        function schedule() {
          if (record.closed || record.frame !== null) return;
          record.frame = requestAnimationFrame(function () {
            record.frame = null; tick(true);
          });
        }
        function relevantMutation(mutation, walker) {
          if (walker.isEditorChrome && walker.isEditorChrome(mutation.target)) return false;
          if (mutation.type === 'attributes' &&
              ['data-isonim-hovered', 'data-isonim-selected',
               'data-editor-agent-highlight'].includes(mutation.attributeName)) return false;
          if (mutation.type !== 'childList') return true;
          return [...mutation.addedNodes, ...mutation.removedNodes].some(function (node) {
            return !walker.isEditorChrome || !walker.isEditorChrome(node);
          });
        }
        function observeDocument(doc) {
          if (record.doc === doc) return;
          if (record.docObserver) record.docObserver.disconnect();
          record.doc = doc; record.docObserver = null;
          if (!doc || !doc.body || typeof MutationObserver === 'undefined') return;
          const walker = window.__isonimSceneGraphWalk(doc);
          record.docObserver = new MutationObserver(function (mutations) {
            if (record.closed || record.doc !== doc) return;
            if (mutations.some(mutation => relevantMutation(mutation, walker))) schedule();
          });
          record.docObserver.observe(doc.body, {subtree: true, childList: true,
            characterData: true, attributes: true});
        }
        function updateRoots() {
          const roots = new Set();
          for (const owner of record.owners) {
            if (!owner.isConnected || owner.__isonimViewDisposed) continue;
            const root = owner.closest('[data-isonim-editor="true"]');
            if (root) roots.add(root);
          }
          for (const [root, observer] of record.roots) {
            if (!roots.has(root)) { observer.disconnect(); record.roots.delete(root); }
          }
          if (typeof MutationObserver === 'undefined') return;
          for (const root of roots) {
            if (record.roots.has(root)) continue;
            const observer = new MutationObserver(function (mutations) {
              if (record.closed) return;
              // Layers rebuilding and overlay chrome are outside the frame
              // visibility ancestry, so they cannot schedule another walk.
              const frames = Array.from(root.querySelectorAll('iframe'));
              const changed = mutations.some(function (mutation) {
                if (mutation.type === 'attributes') {
                  return frames.some(frame => mutation.target === frame || mutation.target.contains(frame));
                }
                return [...mutation.addedNodes, ...mutation.removedNodes].some(function (node) {
                  return node.nodeType === 1 && (node.tagName === 'IFRAME' || node.querySelector('iframe'));
                });
              });
              if (changed) schedule();
            });
            observer.observe(root, {subtree: true, childList: true, attributes: true,
              attributeFilter: ['style', 'class', 'hidden', 'src', 'srcdoc']});
            record.roots.set(root, observer);
          }
        }
        function frameLoaded(event) {
          if (record.closed || !event.target || event.target.tagName !== 'IFRAME') return;
          for (const owner of record.owners) {
            const root = owner.isConnected && owner.closest('[data-isonim-editor="true"]');
            if (root && root.contains(event.target)) {
              record.preferred = owner; schedule(); return;
            }
          }
        }
        var interval = setInterval(tick, 700);
        var timer = setTimeout(tick, 300);
        document.addEventListener('load', frameLoaded, true);
        window.addEventListener('resize', schedule);
        function detach(owner) {
          record.owners.delete(owner);
          if (record.closed) return;
          if (record.preferred === owner) record.preferred = record.owners.values().next().value;
          if (record.owners.size) { updateRoots(); observeDocument(previewDoc()); schedule(); return; }
          record.closed = true;
          clearInterval(interval); clearTimeout(timer);
          if (record.frame !== null) cancelAnimationFrame(record.frame);
          record.frame = null;
          if (record.docObserver) record.docObserver.disconnect();
          record.docObserver = null; record.doc = null;
          for (const observer of record.roots.values()) observer.disconnect();
          record.roots.clear();
          document.removeEventListener('load', frameLoaded, true);
          window.removeEventListener('resize', schedule);
          if (runtime.records.get(model) === record) runtime.records.delete(model);
          window.__isonimSceneGraphReaderInstalled = runtime.records.size > 0;
        }
        record.register = function (owner) {
          if (record.closed) return;
          record.owners.add(owner); record.preferred = owner;
          owner.__isonimSceneGraphCleanup = function () { detach(owner); };
          schedule();
        };
        record.register(host);
      })(""", ingest, """, """, host, """, """, walkSource, """, """, frameSelector, """, """, capturedVm, """);
    """].}
    onCleanup proc() =
      {.emit: ["if (", host, ".__isonimSceneGraphCleanup) ", host, ".__isonimSceneGraphCleanup();"].}

proc bindSceneGraphTwisty[R, E](vm: EditorVM; r: R; node: E; rowId: string) =
  ## Expand/collapse without selecting. `stopPropagation` is the whole point:
  ## the twisty sits inside the row, and without it every collapse would also
  ## move the selection and the inspector to the node you were trying to fold
  ## away.
  let capturedVm = vm
  let capturedId = rowId
  r.addEventListener(node, "click", proc() =
    capturedVm.inspector.toggleLayerExpanded(capturedId))
  when isDomViewHost(E):
    {.emit: [node, """.addEventListener('click', function (e) {
      e.stopPropagation();
    });"""].}

proc renderSidebarSearchBox[R, E](r: R; dataAttr, ariaLabel,
    placeholder: string): tuple[root: E, input: E] =
  ## THE search box. Both of the left sidebar's searches are this proc.
  ##
  ## They were built separately and looked it: the story search was a
  ## bordered 28px well with a magnifier and a transparent 12px input; the
  ## layers search was a bare 22px field with its own background, its own
  ## border colour, its own radius and an 11px font. Two controls doing the
  ## same job in one column, sharing nothing.
  var inputEl: E
  let root = ui(r):
    tdiv(display = "flex", align_items = "center",
          background_color = bgSurface,
          border = "1px solid " & border,
          border_radius = "5px", padding = "0 8px", height = "28px",
          flex = "1", min_width = "0"):
      span(opacity = "0.5", margin_right = "6px", display = "inline-flex",
            flex_shrink = "0"):
        r.newCtIconHost(ctUiSearch, "14px")
      input(class = "editor-input",
            ref = inputEl,
            background_color = "transparent", border = "none",
            font_size = sidebarBodyFont, color = textSecondary,
            outline = "none", flex = "1", min_width = "0")
  r.setAttribute(inputEl, dataAttr, "true")
  r.setAttribute(inputEl, "aria-label", ariaLabel)
  r.setAttribute(inputEl, "placeholder", placeholder)
  (root, inputEl)

proc renderSceneGraphPanel*[R, E](r: R; vm: EditorVM): E =
  ## SGR-M3: the scene graph — the rendered element hierarchy of the selected
  ## story, in the LEFT sidebar beside the storyboard.
  ##
  ## The storyboard answers "which view am I looking at?"; this answers "what
  ## is it made of?". Both are questions about the same selection, which is
  ## why they share a panel rather than competing for one. See
  ## Editor specification § "Layers — the element tree".
  ##
  ## It renders `vm.inspector.filteredLayers` — the SAME signal the Inspector's
  ## "Source / Cascade" tree reads. That is deliberate: one tree, two views of
  ## it, one selection. A second tree state would drift from the first within a
  ## day and there would be no way to tell which was right.
  ##
  ## Visible in every mode, unlike the right sidebar, which swaps content per
  ## mode: understanding structure is as useful while reading a spec or leaving
  ## a comment as while changing a padding.
  let capturedVm = vm
  var rowsHost: E
  var countEl: E
  var layerSearchSlot: E
  var layerSearchEl: E
  let panel = ui(r):
    tdiv(class = "editor-scene-graph",
          `data-scene-graph` = "true",
          role = "region", `aria-label` = "Layers",
          display = "flex", flex_direction = "column",
          border_top = "1px solid " & borderFaint,
          # A sibling of the story tree, not a child of it. `flex-shrink: 0`
          # plus `max-height: 45%` kept it from collapsing when the tree was
          # long; now that the tree scrolls itself the panel can simply take
          # its share of the column.
          flex = "0 1 26%", min_height = "0",
          overflow = "hidden"):
      tdiv(`data-scene-graph-header` = "true",
            display = "flex", align_items = "center", gap = "6px",
            height = "40px", min_height = "40px", padding = "0 10px",
            border_bottom = "1px solid " & borderFaint,
            flex_shrink = "0"):
        # A search box rather than a "LAYERS" label. The panel is 61 rows
        # deep on the grip pilot's Hero alone and the label was the least
        # useful thing that could occupy the header: it told you what you
        # were already looking at.
        #
        # Mounted from `renderSidebarSearchBox`, so it IS the story search's
        # control rather than a second one that resembles it.
        #
        # The `data-scene-graph-*` attributes are deliberately NOT renamed:
        # they are the test and tooling surface.
        tdiv(ref = layerSearchSlot, display = "flex",
              align_items = "center", flex = "1", min_width = "0")
        span(ref = countEl,
              `data-scene-graph-count` = "true",
              margin_left = "auto", font_size = "10px", color = textDim):
          text ""
      tdiv(ref = rowsHost,
            `data-scene-graph-rows` = "true", role = "region",
            tabindex = "-1", `aria-label` = "Layers",
            display = "flex", flex_direction = "column",
            overflow_y = "auto", overflow_x = "hidden",
            padding = "4px 0", flex = "1", min_height = "0")
  block:
    let layerSearch = renderSidebarSearchBox[R, E](r,
      "data-scene-graph-search", "Search layers",
      "Search layers")
    r.setAttribute(layerSearch.root, "data-sidebar-search-field", "layers")
    r.appendChild(layerSearchSlot, layerSearch.root)
    layerSearchEl = layerSearch.input
    r.setAttribute(layerSearchEl, "data-layer-search", "true")

  # The preview tells us what the pointer is over; the rows show it softly.
  # `hoveredElementId` already drives `ElementLayerRow.hovered`, which
  # already renders a background four times fainter than the selection --
  # nothing was setting it from the preview side.
  when isDomViewHost(E):
    let hoverVm = vm
    let onPreviewHover = proc(id: cstring) =
      # `setLayerHover`, not the raw signal: the row flags are baked when the
      # tree is PUBLISHED, and the reader only republishes when the tree's
      # signature changes -- which hovering never does. Setting the id alone
      # moved a value nothing re-read.
      hoverVm.inspector.setLayerHover($id)
    {.emit: ["""
      (function (onHover, panel) {
        function hovered(event) {
          onHover(String((event.detail && event.detail.id) || ''));
        }
        window.addEventListener('isonim-preview-element-hovered', hovered);
        panel.__isonimHoverCleanup = function () {
          window.removeEventListener('isonim-preview-element-hovered', hovered);
        };
      })(""", onPreviewHover, ", ", panel, ");"].}
    onCleanup proc() =
      {.emit: ["if (", panel, ".__isonimHoverCleanup) ", panel, ".__isonimHoverCleanup();"].}

  result = panel
  ownViewResources(rowsHost)
  vm.installSceneGraphReader(r, rowsHost)
  when isDomViewHost(E):
    let toggleExpanded = proc(id: cstring) =
      capturedVm.inspector.toggleLayerExpanded($id)
    {.emit: ["""
      (function (host, search, toggle) {
        if (!host || typeof host.querySelectorAll !== 'function') return;
        function focusId(id, previous) {
          function restore() {
            const row = Array.from(host.querySelectorAll('[data-scene-graph-row]'))
              .find(row => row.getAttribute('data-scene-graph-row') === id);
            if (row) { row.focus(); return true; }
            return false;
          }
          // Expansion/selection replaces the row synchronously. Keep rapid
          // consecutive keyboard gestures on its real replacement, rather
          // than leaving focus on body until the next animation frame.
          const active = host.ownerDocument.activeElement;
          if (!host.isConnected || host.__isonimViewDisposed) return;
          if (active !== previous && active !== host.ownerDocument.body &&
              active?.getAttribute('data-scene-graph-row') !== id) return;
          restore();
        }
        function keydown(event) {
          if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
          const row = event.target.closest('[data-scene-graph-row]');
          if (!row || !host.contains(row)) return;
          const rows = Array.from(host.querySelectorAll('[data-scene-graph-row]'));
          const index = rows.indexOf(row), depth = Number(row.getAttribute('data-scene-graph-depth'));
          const id = row.getAttribute('data-scene-graph-row');
          const expanded = row.getAttribute('aria-expanded');
          let target = null;
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault(); row.click(); focusId(id, row); return;
          }
          if (event.key === 'ArrowDown') target = rows[Math.min(index + 1, rows.length - 1)];
          else if (event.key === 'ArrowUp') target = rows[Math.max(0, index - 1)];
          else if (event.key === 'Home') target = rows[0];
          else if (event.key === 'End') target = rows[rows.length - 1];
          else if (event.key === 'ArrowRight') {
            if (expanded === 'false' && !search.value.trim()) {
              event.preventDefault(); toggle(id); focusId(id, row); return;
            }
            if (expanded === 'true' && rows[index + 1] &&
                Number(rows[index + 1].getAttribute('data-scene-graph-depth')) > depth) target = rows[index + 1];
          } else if (event.key === 'ArrowLeft') {
            if (expanded === 'true' && !search.value.trim()) {
              event.preventDefault(); toggle(id); focusId(id, row); return;
            }
            for (let i = index - 1; i >= 0; i--) {
              if (Number(rows[i].getAttribute('data-scene-graph-depth')) < depth) {target = rows[i]; break;}
            }
          } else return;
          event.preventDefault(); if (target) target.focus();
        }
        host.addEventListener('keydown', keydown);
        host.__isonimLayerKeyboardCleanup = function () { host.removeEventListener('keydown', keydown); };
      })(""", rowsHost, ", ", layerSearchEl, ", ", toggleExpanded, """);
    """].}
    onCleanup proc() =
      {.emit: ["if (", rowsHost, ".__isonimLayerKeyboardCleanup) ", rowsHost, ".__isonimLayerKeyboardCleanup();"].}
  let onSearch = proc() =
    capturedVm.inspector.setLayerSearch(r.inputValue(layerSearchEl))
  r.addEventListener(layerSearchEl, "input", onSearch)
  r.addEventListener(layerSearchEl, "change", onSearch)
  createRenderEffect proc() =
    let query = capturedVm.inspector.layerSearch.val
    if r.inputValue(layerSearchEl) != query: r.setInputValue(layerSearchEl, query)

  # Rows are rebuilt by a render effect rather than by a `for` inside the DSL
  # block, because the row set changes identity wholesale on every republish
  # from the preview (a new tree arrives, not a mutation of the old one).
  createRenderEffect proc() =
    let allRows = capturedVm.inspector.filteredLayers.val
    # A row is visible only if every ancestor is expanded. `filteredLayers`
    # carries the whole tree flat with a `depth` and a `parentId`; collapsing
    # is a property of what we DRAW, not of what the tree contains, so it is
    # computed here rather than pruning the model. That keeps a collapsed
    # subtree searchable and keeps the selection valid while hidden.
    let expanded = capturedVm.inspector.expandedLayerIds.val
    let searching = capturedVm.inspector.layerSearch.val.strip.len > 0
    var collapsedIds: seq[string] = @[]
    var rows: seq[ElementLayerRow] = @[]
    for i in 0 ..< allRows.len:
      let row = allRows[i]
      var hiddenByAncestor = false
      # Walk up to find a collapsed ancestor.
      var cursor = row.parentId
      while not searching and cursor.len > 0:
        if cursor in collapsedIds:
          hiddenByAncestor = true
          break
        var found = false
        for j in 0 ..< allRows.len:
          if allRows[j].id == cursor:
            cursor = allRows[j].parentId
            found = true
            break
        if not found: break
      if hiddenByAncestor: continue
      if not searching and row.childCount > 0 and row.id notin expanded:
        collapsedIds.add row.id
      rows.add row
    r.setTextContent(countEl,
      if allRows.len == 0: "" else: $allRows.len)
    while true:
      let first = r.firstChild(rowsHost)
      if first == nil: break
      r.removeChild(rowsHost, first)

    if rows.len == 0:
      # An empty tree is a state worth naming. Silence here reads as a broken
      # panel, which is exactly how this feature was first reported.
      let empty = ui(r):
        tdiv(`data-scene-graph-empty` = "true",
              padding = "10px 12px", font_size = sidebarBodyFont,
              line_height = "1.5", color = textDim):
          text (if searching: "No matching layers" else:
            "Nothing to show: this preview renders no visible " &
            "elements, or has not rendered yet.")
      r.appendChild(rowsHost, empty)
      return

    for i in 0 ..< rows.len:
      # Copy the fields out before the DSL block: `for row in rows` yields a
      # `lent ElementLayerRow`, which Nim refuses to let a closure capture --
      # correctly, since the row's storage belongs to the memo and the
      # closure outlives this iteration.
      let rowId = rows[i].id
      let rowDepth = rows[i].depth
      let rowChildCount = rows[i].childCount
      let rowSelected = rows[i].selected
      let rowHovered = rows[i].hovered
      let rowExpanded = rowChildCount == 0 or rowId in expanded or
        (searching and rows[i].expanded)
      let indent = 8 + rowDepth * 12
      let bg = if rowSelected: accentSoft
               elif rowHovered: "var(--isonim-bg-hover, #EAE6DD)"
               else: "transparent"
      let fg = if rowSelected: textPrimary else: textSecondary
      let label = if rows[i].label.len > 0: rows[i].label else: rows[i].tag
      # Attribution is optional: a rendered string/client-built node still
      # belongs in Layers without a compiler source stamp. Keep the full path
      # available while the visible suffix fits beside an ellipsised label.
      let sourceFile = rows[i].sourceFile
      let sourceLine = rows[i].sourceLine
      let sourcePath = sourceFile.replace('\\', '/')
      let sourceName = sourcePath.split('/')[^1]
      let sourceLabel = if sourceFile.len > 0:
        sourceName & (if sourceLine > 0: ":" & $sourceLine else: "")
        else: ""
      let sourceDetail = sourceFile &
        (if sourceLine > 0: ":" & $sourceLine else: "")
      var twisty: E
      let rowEl = ui(r):
        tdiv(class = "editor-scene-graph-row",
              `data-scene-graph-row` = rowId,
              `data-scene-graph-depth` = $rowDepth,
              `data-selected` = (if rowSelected: "true" else: "false"),
              role = "button", tabindex = "0",
              `aria-label` = label,
              display = "flex", align_items = "center", gap = "6px",
              padding = "0 8px 0 " & $indent & "px",
              height = "22px", min_height = "22px",
              font_size = sidebarBodyFont, cursor = "pointer",
              white_space = "nowrap", overflow = "hidden",
              text_overflow = "ellipsis",
              background_color = bg, color = fg):
          # The twisty is its own control: clicking it expands or collapses
          # WITHOUT changing the selection, which is what every tree does and
          # what a designer expects. Clicking the label selects.
          span(ref = twisty,
                `data-scene-graph-twisty` = (if rowChildCount > 0: rowId else: ""),
                `aria-hidden` = "true",
                color = textDim, font_size = sidebarCaptionFont, flex_shrink = "0",
                width = "14px", height = "14px",
                display = "inline-flex", align_items = "center",
                justify_content = "center",
                cursor = (if rowChildCount > 0: "pointer" else: "default")):
            # A leaf's dot is typography, not an icon; a parent's twisty is
            # the CodeTracer chevron, painted below.
            if rowChildCount == 0:
              text "\xC2\xB7"
          span(flex = "1", min_width = "0", overflow = "hidden",
                text_overflow = "ellipsis", title = label):
            text label
          if sourceLabel.len > 0:
            span(`data-scene-graph-source` = rowId, title = sourceDetail,
                  color = textDim, font_size = sidebarCaptionFont,
                  max_width = "45%", overflow = "hidden",
                  text_overflow = "ellipsis", flex_shrink = "0"):
              text sourceLabel
      # Selection routes through the same proc the preview's own click path
      # uses, so a tree click and a preview click are indistinguishable
      # downstream -- including to the Inspector, which is the point.
      if rowChildCount > 0:
        r.setAttribute(rowEl, "aria-expanded", if rowExpanded: "true" else: "false")
        if rowExpanded: r.paintCtIcon(twisty, ctUiChevronDown)
        else: r.paintCtIcon(twisty, ctUiChevronRight)
      capturedVm.bindSceneGraphRow(r, rowEl, rowId)
      if rowChildCount > 0:
        capturedVm.bindSceneGraphTwisty(r, twisty, rowId)
      r.appendChild(rowsHost, rowEl)

  # Bring the selection into view -- and only the selection.
  #
  # Selecting an element in the preview is a statement about which row you
  # want, and a 61-row panel showing rows 1-14 is not showing it. Hovering
  # is NOT such a statement: the pointer sweeps across a page and a panel
  # that chased it would be unreadable, which is why this watches the
  # selected id and nothing else.
  #
  # `block: "nearest"` so a row already on screen does not jump. Tracked by
  # id rather than run on every rebuild, because the reader republishes the
  # tree about twice a second and scrolling on each would fight the user's
  # own scrolling.
  when isDomViewHost(E):
    var lastScrolledTo = ""
    createRenderEffect proc() =
      let selectedId = capturedVm.inspector.selectedElement.val.id
      if selectedId.len == 0 or selectedId == lastScrolledTo:
        return
      lastScrolledTo = selectedId
      let host = rowsHost
      let wanted = selectedId.cstring
      {.emit: ["""
        (function (host, id) {
          // After the rebuild effect above has run.
          globalThis.__isonimFrameView(host, function () {
            if (!host) return;
            var row = host.querySelector('[data-scene-graph-row="' +
              (window.CSS && CSS.escape ? CSS.escape(id) : id) + '"]');
            if (row && row.scrollIntoView) {
              row.scrollIntoView({ block: 'nearest', inline: 'nearest' });
            }
          });
        })(""", host, ", ", wanted, ");"].}

proc bindSidebarSectionGroups[R, E](r: R; host: E; vm: EditorVM;
    section: SidebarSection) =
  ## Reactively mount the story groups belonging to ``section`` inside ``host``.
  ## Extracted into its own proc so JS closures capture a per-section frame
  ## rather than sharing a single loop-scoped variable across all five sections.
  let capturedVm = vm
  let captHost = host
  let captSection = section
  var groupsDispose: proc() = nil
  var lastStructureKey = ""
  var mountedOnce = false
  onCleanup proc() =
    if groupsDispose != nil:
      groupsDispose()
      groupsDispose = nil
  createRenderEffect proc() =
    let currentGroups = capturedVm.sidebar.groups.val
    var structureKey = ""
    for group in currentGroups:
      if group.name == "Toggle Setting Flow":
        continue
      if groupInSection(group, captSection):
        structureKey.add(group.name)
        structureKey.add('\x1e')
        structureKey.add($ord(group.kind))
        structureKey.add('\x1e')
        for item in group.items:
          structureKey.add(item.group)
          structureKey.add('/')
          structureKey.add(item.name)
          structureKey.add('\x1f')
        structureKey.add('\x1d')
    if mountedOnce and structureKey == lastStructureKey:
      return
    mountedOnce = true
    lastStructureKey = structureKey
    if groupsDispose != nil:
      groupsDispose()
      groupsDispose = nil
    r.clearChildren(captHost)
    # A section whose only group carries the section's own name
    # (FOUNDATIONS > Foundations, GUIDELINES > Guidelines) lists that
    # group's stories straight under the section header: the group row
    # would repeat the header and add a click before the stories.
    var sectionGroupCount = 0
    var onlyGroupName = ""
    for group in currentGroups:
      if group.name != "Toggle Setting Flow" and
          groupInSection(group, captSection):
        sectionGroupCount += 1
        onlyGroupName = $group.name
    let flattenSection = sectionGroupCount == 1 and
      onlyGroupName.toLowerAscii == sectionLabel(captSection).toLowerAscii
    untrack proc() =
      createDetachedRoot proc(dispose: proc()) =
        groupsDispose = dispose
        for group in currentGroups:
          if group.name == "Toggle Setting Flow":
            continue
          if groupInSection(group, captSection):
            let gName = $group.name
            let gItems = group.items
            let gShowsStories = groupShowsStoriesInSidebar(group)
            let gFlat = flattenSection and gShowsStories
            # skVectorSymbol -> edit-pencil (M-EVP-8 affordance hint).
            let gIcon = quickNavIcon(group.kind)
            let gExpanded = group.expanded
            var groupNode: E
            var groupHeader: E
            var groupBody: E
            var groupChevron: E

            let renderedGroup = ui(r):
              tdiv(display = "flex", flex_direction = "column",
                    ref = groupNode, margin_bottom = "2px"):
                let toggleGroup = groupToggleHandler(capturedVm, gName)
                let openJourney = journeyOpenHandler(capturedVm)
                # Flattened section: no group row, the section header
                # already names the group.
                if not gFlat:
                  tdiv(display = "flex", align_items = "center",
                        ref = groupHeader,
                        `role` = "button", tabindex = "0",
                        `aria-label` = (
                            if gShowsStories: "Toggle " & gName & " stories"
                            else: "Open " & gName & " journey"),
                        `aria-expanded` = (
                            if gShowsStories:
                              if gExpanded: "true" else: "false"
                            else: "false"),
                        onclick = (
                            if gShowsStories: toggleGroup else: openJourney),
                        onkeydown = (
                            if gShowsStories: toggleGroup else: openJourney),
                        gap = "6px", padding = "8px 8px 8px 18px",
                        border_radius = "4px", cursor = "pointer"):
                    span(color = textMuted, display = "inline-flex",
                          flex_shrink = "0"):
                      newCtIconHostNamed(r, gIcon.name, gIcon.svg, "14px")
                    span(font_size = sidebarBodyFont, font_weight = "500",
                          color = textPrimary,
                          white_space = "nowrap",
                          overflow = "hidden",
                          text_overflow = "ellipsis",
                          flex = "1", min_width = "0"):
                      text gName
                    span(ref = groupChevron,
                          `aria-hidden` = "true",
                          color = textMuted,
                          margin_left = "auto",
                          display = (if gShowsStories: "inline-flex"
                                     else: "none"),
                          width = "16px", height = "16px",
                          flex_shrink = "0")

                if gShowsStories:
                  tdiv(ref = groupBody,
                        display = (
                            if gExpanded or gFlat: "flex" else: "none"),
                        flex_direction = "column", gap = "1px"):
                    var itemIdx = 0
                    for item in gItems:
                      let iName = $item.name
                      let iGroup = $item.group
                      let iKind = item.kind
                      let story = StoryRef(group: iGroup, name: iName,
                                            kind: iKind, index: itemIdx)
                      let selectStory = storySelectHandler(capturedVm, story)
                      let selected = capturedVm.isSelectedStory(story)
                      let storyBackground =
                        if selected: accentSoft else: "transparent"
                      let storyBorderColor =
                        if selected: accent else: "transparent"
                      let storyWeight =
                        if selected: "500" else: "400"
                      var storyNode: E
                      var storyEditBtn: E
                      let isVector = iKind == skVectorSymbol

                      tdiv(display = "flex", flex_direction = "row",
                            align_items = "center",
                            ref = storyNode,
                            `role` = "button", tabindex = "0",
                            `aria-label` = "Select story " & iGroup &
                              " / " & iName,
                            `data-story-row` = iGroup & "/" & iName,
                            `aria-current` = (
                                if selected: "true" else: "false"),
                            onclick = selectStory,
                            onkeydown = selectStory,
                            padding = "10px 12px 10px 28px",
                            border_radius = "4px", cursor = "pointer",
                            transition = "background-color 0.1s, border-left-color 0.1s",
                            background_color = storyBackground,
                            border_left_width = "3px",
                            border_left_style = "solid",
                            border_left_color = storyBorderColor):
                        span(font_size = sidebarBodyFont, line_height = "1.4",
                              flex = "1", min_width = "0",
                              overflow = "hidden",
                              text_overflow = "ellipsis",
                              white_space = "nowrap",
                              color = (
                                  if selected: textPrimary
                                  else: textSecondary),
                              font_weight = storyWeight):
                          text iName
                        if isVector:
                          tdiv(ref = storyEditBtn,
                                `data-vector-edit` = "true",
                                `data-vector-edit-target` =
                                  iGroup & "/" & iName,
                                `role` = "button", tabindex = "0",
                                `aria-label` =
                                  "Edit vector symbol " & iName,
                                margin_left = "8px",
                                flex_shrink = "0",
                                padding = "2px 6px",
                                border_radius = "3px",
                                font_size = sidebarCaptionFont,
                                color = textSecondary,
                                background_color = bgSurface,
                                border = "1px solid " & border,
                                cursor = "pointer"):
                            text "Edit"
                      block:
                        r.bindSidebarStoryState(storyNode, capturedVm, story)
                        r.bindSidebarItemFilter(storyNode, capturedVm, group, item)
                        if isVector:
                          let openVec = openVectorEditorHandler(capturedVm, story)
                          r.addEventListener(storyEditBtn, "click", openVec)
                          r.addEventListener(storyEditBtn, "keydown", openVec)
                          when isDomViewHost(E):
                            # The edit action's own activation does not
                            # also select the row. Registered through the
                            # nondet listen seam (`previewListenOn`).
                            let listenOn = previewListenOn
                            {.emit: ["""(function (button, listenOn) {
                              listenOn(button, 'click', function (e) {
                                e.stopPropagation();
                              });
                              listenOn(button, 'keydown', function (e) {
                                if (e.key === 'Enter' || e.key === ' ') e.stopPropagation();
                              });
                            })(""", storyEditBtn, ", ", listenOn, ");"].}
                      itemIdx += 1
                else:
                  tdiv(ref = groupBody, display = "none")
            r.appendChild(captHost, renderedGroup)
            r.bindSidebarGroupFilter(groupNode, capturedVm, group)
            if gShowsStories and not gFlat:
              r.bindSidebarGroupState(groupHeader, groupBody,
                groupChevron, capturedVm, gName)

proc renderSidebar*[R, E](r: R; vm: EditorVM): E =
  ## Left panel: storyboard navigation tree.
  ## Built entirely with the ui DSL — if/for inside the body.
  ##
  ## 2026-05-28: drag-resize affordance landed. The sidebar root is now
  ## ``position: relative`` so a 4 px ``data-resize-handle="left-sidebar"``
  ## strip can absolute-position itself at the right edge; mousedown on
  ## the strip drives ``vm.setLeftSidebarWidth`` via the
  ## ``window.__isonimEditor.setLeftSidebarWidth`` exposure in
  ## ``browser.nim``. A reactive effect mirrors ``vm.leftSidebarWidth``
  ## back onto the sidebar's inline ``width`` so headless tests (and
  ## programmatic callers) can drive the same signal.
  let capturedVm = vm
  let sidebar = ui(r):
    tdiv(class = "editor-sidebar",
          `data-editor-sidebar` = "true",
          display = "flex", flex_direction = "column",
          width = "260px", min_width = "180px", max_width = "420px",
          height = "100%",
          position = "relative",
          flex_shrink = "0",
          background_color = bgSidebar,
          border_right = "1px solid " & borderStrong,
          # NOT a scroll container. The story tree and the Layers panel are
          # siblings inside it and each scrolls itself, so the column has two
          # scroll regions stacked rather than one nested inside another.
          #
          # It used to scroll, with the Layers rows scrolling inside it:
          # 1084px of content in 792px of sidebar, wrapped around 1350px of
          # rows in 325px of panel. Two scrollbars, one inside the other,
          # neither of which scrolled the thing under the pointer.
          overflow = "hidden"):

      # Search input — mounted from `renderSidebarSearchBox` below, so it
      # is the same control as the Layers search by construction.
      var storySearchSlot: E
      # CHRM-M7 — sidebar header row holds the search input plus a
      # narrow-only history affordance.  At wide / laptop widths the
      # chrome-bar's history button (rendered inside the centre
      # column) is the canonical entry to the gallery; at narrow
      # widths the centre column collapses (``display: none`` via
      # ``browser.nim``'s ``@media (max-width: 768px)`` rule) so the
      # chrome-bar button is unreachable. This sidebar-resident
      # mirror is shown only at narrow widths (the
      # ``editor-sidebar-history-narrow`` class is gated on the same
      # CSS media query) and drives the same gallery host state.
      var sidebarHistorySlot: E
      # Phase N (2026-05-29): standardised sidebar header. All three
      # sidebars (left story-tree, right Inspector, right AI assistant)
      # carry a 44 px header row above their content, separated from
      # the body by a 1 px ``borderFaint`` hairline. The
      # ``data-sidebar-header`` attribute lets headless tests assert
      # the consistency contract across all three surfaces.
      tdiv(`data-sidebar-header` = "left",
            display = "flex", align_items = "center",
            height = "44px", min_height = "44px",
            padding = "0 10px",
            background_color = bgSidebar,
            border_bottom = "1px solid " & borderFaint,
            flex_shrink = "0"):
        tdiv(display = "flex", align_items = "center",
              gap = "6px", width = "100%"):
          tdiv(ref = storySearchSlot, display = "flex",
                align_items = "center", flex = "1", min_width = "0")
          # Narrow-only history-button slot. ``mountHistoryButtonForEditor``
          # appends the 🕘 button into this slot. The
          # ``editor-sidebar-history-narrow`` class is gated by the
          # CSS media query in ``browser.nim``: ``display: none`` at
          # wide / laptop widths, ``inline-flex`` at narrow widths.
          # No inline ``display`` here so the class rule wins.
          tdiv(ref = sidebarHistorySlot,
                class = "editor-sidebar-history-narrow",
                `data-sidebar-history-slot` = "true",
                align_items = "center",
                justify_content = "center")
      # CHRM-M7 — mount a sidebar-only history affordance. The button
      # is in the DOM at all widths but the slot is ``display: none``
      # by default; the CSS rule injected in ``browser.nim`` flips it
      # to ``inline-flex`` at narrow widths so the affordance surfaces
      # only when the chrome-bar button is unreachable. The sidebar
      # mirror uses a distinct data attribute so existing
      # ``[data-design-review-history-button="true"]`` selectors
      # continue to resolve to a single (chrome-bar) element.
      block:
        design_review_mount_view.mountSidebarHistoryButtonForEditor[R, E](
          r, sidebarHistorySlot, vm)
      block:
        let storySearch = renderSidebarSearchBox[R, E](r,
          "data-sidebar-search", "Search stories",
          "Search stories\xE2\x80\xA6")
        r.setAttribute(storySearch.root, "data-sidebar-search-field", "true")
        r.appendChild(storySearchSlot, storySearch.root)
        let searchInput = storySearch.input
        let onSearch = searchInputHandler[R, E](r, vm, searchInput)
        r.addEventListener(searchInput, "input", onSearch)
        r.addEventListener(searchInput, "change", onSearch)
        r.addEventListener(searchInput, "keyup", onSearch)
        createRenderEffect proc() =
          let query = vm.sidebar.searchQuery.val
          if r.inputValue(searchInput) != query: r.setInputValue(searchInput, query)


      # M-EVP-9: Quick-navigation strip — one icon per canonical
      # design-system category. Click an icon to focus that category
      # (activates ``SidebarVM.activeCategory``, collapses siblings,
      # scrolls the matching section into view). Empty categories are
      # marked ``aria-disabled="true"`` and refuse the click.
      #
      # M-EVP-12 fix-cycle 3 (Finding B): give the strip a clearly
      # distinct container so wide-viewport reviewers don't read it as
      # part of the sidebar tree below. Outer wrapper uses ``bgBase``
      # (a touch darker than ``bgSidebar``) with 8px horizontal margin
      # and a bottom hairline; the inner row inset adds breathing room
      # so the 5 icons read as their own toolbar above the section
      # tree.
      tdiv(padding = "8px 8px 10px 8px",
            border_bottom = "1px solid " & borderFaint):
        tdiv(`data-sidebar-quicknav` = "true",
              display = "flex", flex_direction = "row",
              align_items = "stretch", justify_content = "space-around",
              gap = "4px", padding = "6px 6px",
              border_radius = "6px",
              background_color = bgBase,
              border = "1px solid " & borderFaint):
          for k in quickNavCategories:
            var iconNode: E
            let cKind = k
            let cLabel = quickNavLabel(k)
            let cIcon = quickNavIcon(k)
            let cSectionId = quickNavSectionId(k)
            let onPick = quickNavHandler(vm, cKind)
            # Icon only (design call 2026-12-07): the section's full name
            # is the hover tooltip (`title`, shown by the editor's own
            # tooltip) and the `aria-label`; no caption under the glyph.
            tdiv(ref = iconNode,
                  `data-category-kind` = $cKind,
                  `data-quicknav-icon` = cSectionId,
                  `role` = "button",
                  `aria-label` = "Focus " & cLabel & " category",
                  onclick = onPick,
                  onkeydown = onPick,
                  display = "flex", flex_direction = "column",
                  align_items = "center", justify_content = "center",
                  flex = "1", min_width = "0",
                  padding = "6px 2px",
                  border_radius = "5px",
                  color = textMuted,
                  transition = "background-color 0.12s, color 0.12s"):
              newCtIconHostNamed(r, cIcon.name, cIcon.svg)
            block:
              # The full name, shown as the hover tooltip.
              r.setAttribute(iconNode, "title", cLabel)
              r.bindQuickNavIcon(iconNode, vm, cKind)

      # Story sections (section shells + empty notes stay stable across
      # catalog refreshes; each section's group list reactively follows
      # ``vm.sidebar.groups``).
      tdiv(`data-sidebar-story-tree` = "true", role = "region",
            tabindex = "0", `aria-label` = "Stories",
            display = "flex", flex_direction = "column",
            gap = "2px", padding = "8px 8px 16px 8px",
            # `min-height: 0` is what lets a flex child shrink below its
            # content and scroll; without it the tree pushes the Layers panel
            # off the bottom instead.
            # Allocate from the shared viewport, not the long tree's intrinsic
            # height; otherwise this sibling squeezes Layers down to one row.
            flex = "1 1 74%", min_height = "0",
            overflow_y = "auto", overflow_x = "hidden"):
        for section in sidebarSections:
          let sLabel = sectionLabel(section)
          let sIcon = sectionIcon(section)
          let sExpanded = vm.sidebar.sections.val.isExpanded(section)
          let openSection = sectionOpenHandler(vm, section)
          let toggleSection = sectionToggleHandler(vm, section)
          var sectionHeader: E
          var sectionDisclosure: E
          var sectionChevron: E
          var sectionBody: E
          var sectionGroupsHost: E
          var sectionEmptyNote: E
          let sEmptyText = sectionEmptyText(section)
          let qnSectionId = quickNavSectionId(sectionToQuickNavKind(section))

          tdiv(display = "flex", flex_direction = "column", gap = "2px",
                margin_bottom = "6px",
                `data-quicknav-section` = qnSectionId):
            tdiv(display = "flex", align_items = "center",
                  gap = "4px"):
              tdiv(display = "flex", align_items = "center", flex = "1",
                    ref = sectionHeader,
                    `role` = "button", tabindex = "0",
                    `aria-label` = "Open " & sLabel & " section",
                    onclick = openSection,
                    onkeydown = openSection,
                    gap = "8px", padding = "7px 8px",
                    border_radius = "5px", cursor = "pointer",
                    background_color = (
                        if sExpanded: bgSurface else: "transparent")):
                span(color = textMuted, opacity = "0.85",
                      display = "inline-flex", flex_shrink = "0"):
                  newCtIconHostNamed(r, sIcon.name, sIcon.svg, "14px")
                span(font_size = sidebarCaptionFont, font_weight = "600",
                      color = textMuted, text_transform = "uppercase",
                      letter_spacing = "0.9px"):
                  text sLabel
              tdiv(ref = sectionDisclosure,
                    display = "flex", align_items = "center",
                    justify_content = "center",
                    width = "24px", min_width = "24px", height = "28px",
                    border_radius = "4px",
                    `role` = "button", tabindex = "0",
                    `aria-label` = "Toggle " & sLabel & " section",
                    `aria-expanded` = (if sExpanded: "true" else: "false"),
                    onclick = toggleSection,
                    onkeydown = toggleSection,
                    color = textMuted, cursor = "pointer"):
                span(ref = sectionChevron, `aria-hidden` = "true",
                      display = "inline-flex", width = "16px", height = "16px",
                      flex_shrink = "0")

            tdiv(ref = sectionBody,
                  display = (if sExpanded: "flex" else: "none"),
                  flex_direction = "column", gap = "2px"):
              tdiv(ref = sectionGroupsHost,
                    display = "flex", flex_direction = "column", gap = "2px")
              # Shown, by ``bindSidebarSectionState``, only while the
              # section has no stories: it says what belongs here and how
              # a workspace declares it, so an expanded empty section is
              # never a blank gap under its header.
              tdiv(ref = sectionEmptyNote,
                    `data-sidebar-section-empty` = qnSectionId,
                    display = "none",
                    padding = "4px 8px 8px 18px",
                    font_size = sidebarBodyFont, line_height = "1.45",
                    color = textSecondary, white_space = "normal"):
                text sEmptyText
          block:
            r.bindSidebarSectionState(sectionHeader, sectionDisclosure,
              sectionChevron, sectionBody, sectionEmptyNote, vm, section)
            r.bindSidebarSectionGroups(sectionGroupsHost, vm, section)

  # 2026-05-28: drag-resize handle. A 4 px-wide strip pinned to the
  # right edge of the sidebar; cursor: col-resize. The JS-side
  # mousedown/move/up wiring lives in ``installSidebarResizeWiring``
  # below and calls ``window.__isonimEditor.setLeftSidebarWidth`` which
  # is exposed in ``browser.nim``. Headless tests drive the same VM
  # signal directly via ``setLeftSidebarWidth``.
  let resizeHandle = ui(r):
    tdiv(`data-resize-handle` = "left-sidebar",
         position = "absolute",
         right = "0", top = "0",
         width = "4px", height = "100%",
         cursor = "col-resize",
         # A touch or pen drag is not handed to the browser's panning.
         touch_action = "none",
         outline = "none",
         background_color = "transparent",
         z_index = "30")
  r.appendChild(sidebar, resizeHandle)

  # Reactive width mirror — ``vm.leftSidebarWidth`` is the source of
  # truth; this effect writes its current value back onto the sidebar's
  # inline ``width``. This is the same pattern used for the right
  # panel via ``bindRightPanelWidth``.
  block:
    let captSidebar = sidebar
    let captHandle = resizeHandle
    createRenderEffect proc() =
      let w = capturedVm.leftSidebarWidth.val
      let wpx = $w & "px"
      r.setStyle(captSidebar, "width", wpx)
      r.setStyle(captSidebar, "flex-basis", wpx)
      r.setAttribute(captSidebar, "data-left-sidebar-width", $w)
      r.setAttribute(captHandle, "aria-valuenow", $w)
  r.installSidebarResizeKeyboard(resizeHandle, vm, srsLeftSidebar)

  when isDomViewHost(E):
    # Mousedown on the handle records the starting cursor X + sidebar
    # width; mousemove computes the delta and pushes the new width
    # through the ``window.__isonimEditor.setLeftSidebarWidth`` hook
    # (exposed in ``browser.nim``). Mouseup releases the drag. We
    # mirror the same body-level cursor / user-select toggles the
    # right-panel handler uses so dragging across the viewport doesn't
    # select text.
    let handleEl = resizeHandle
    let sidebarEl = sidebar
    let persistVm = vm
    proc persistWidths() = persistVm.persistSidebarWidths()
    let persistJs = persistWidths
    {.emit: ["""
      (function (handle, sidebar, persist) {
        if (!handle || typeof document === 'undefined' || !document.addEventListener || !handle.addEventListener) return;
        var startX = 0;
        var startW = 0;
        var dragging = false;
        var moved = false;
        // Pointer events with the pointer captured for the whole gesture, so
        // mouse, touch and pen drags all work. Without the capture the moves
        // and the release of a drag that crosses into an iframe (the preview
        // sits right next to both sidebars) are dispatched to the iframe's
        // document, so the width never changes and the drag never ends.
        // With it they target the handle and bubble to this document's
        // listeners. If the handle is detached mid-drag (a mode switch swaps
        // the right sidebar without disposing it) the capture is lost:
        // Chromium fires lostpointercapture at the document, and a later
        // release over the iframe would never reach us, so losing the
        // capture ends the drag, as does any move with no button held.
        // https://w3c.github.io/pointerevents/#pointer-capture
        var pointerId = null;
        function onEnd(e) {
          if (e && e.pointerId !== undefined && pointerId !== null &&
              e.pointerId !== pointerId) return;
          endDrag();
        }
        function endDrag() {
          if (!dragging) return;
          dragging = false;
          pointerId = null;
          document.body.style.cursor = '';
          document.body.style.userSelect = '';
          if (moved) { moved = false; persist(); }
        }
        function startDrag(e) {
          if (e.button !== 0 || e.isPrimary === false) return;
          dragging = true;
          pointerId = e.pointerId;
          if (handle.setPointerCapture) {
            try { handle.setPointerCapture(e.pointerId); } catch (_) {}
          }
          startX = e.clientX;
          // Start from the width the VM holds (mirrored on aria-valuenow),
          // not the box, which includes the 1 px border: starting from the
          // box made every drag, however small, add 1 px.
          var held = parseInt(handle.getAttribute('aria-valuenow'), 10);
          startW = isFinite(held) ? held : sidebar.getBoundingClientRect().width;
          moved = false;
          document.body.style.cursor = 'col-resize';
          document.body.style.userSelect = 'none';
          if (e.preventDefault) e.preventDefault();
        }
        function moveDrag(e) {
          if (!dragging || e.pointerId !== pointerId) return;
          if (e.buttons === 0) { endDrag(); return; }
          var delta = e.clientX - startX;
          var w = Math.max(180, Math.min(420, Math.round(startW + delta)));
          moved = true;
          // Storage is written once, on release (``persist``), not per move.
          if (window.__isonimEditor &&
              window.__isonimEditor.setLeftSidebarWidth) {
            window.__isonimEditor.setLeftSidebarWidth(w, { persist: false });
          }
        }
        handle.addEventListener('pointerdown', startDrag);
        document.addEventListener('pointermove', moveDrag);
        document.addEventListener('pointerup', onEnd);
        document.addEventListener('pointercancel', onEnd);
        document.addEventListener('lostpointercapture', onEnd);
        handle.__isonimResizeCleanup = function () {
          endDrag();
          handle.removeEventListener('pointerdown', startDrag);
          document.removeEventListener('pointermove', moveDrag);
          document.removeEventListener('pointerup', onEnd);
          document.removeEventListener('pointercancel', onEnd);
          document.removeEventListener('lostpointercapture', onEnd);
        };
      })(""", handleEl, """, """, sidebarEl, """, """, persistJs, """);
    """].}

    onCleanup proc() =
      {.emit: ["if (", handleEl, ".__isonimResizeCleanup) ", handleEl, ".__isonimResizeCleanup();"].}

  # SGR-M3: the scene graph sits below the storyboard in the same sidebar.
  # Appended after the resize wiring so the handle keeps covering the whole
  # sidebar height rather than just the storyboard's share of it.
  r.appendChild(sidebar, renderSceneGraphPanel[R, E](r, vm))

  result = sidebar

proc bindBackendChip[R, E](r: R; chip: E; vm: EditorVM;
    backend: PreviewBackend) =
  ## Rewire the backend chip's reactive bits (aria-pressed, accent
  ## fill, font weight, text colour) to track `vm.platform`. Called
  ## from `renderPreviewLeftEdge` once per visible chip so the active
  ## chip flips without rebuilding the strip.
  ##
  ## Also installs a click / keydown listener that dispatches the
  ## backend change *every* time, regardless of the snapshot-time
  ## enabled flag the choice-row macro baked into its own
  ## `compactChoiceHandler` capture. Reason: the chip's enabled flag
  ## depends on `vm.streamingPreview.availableBackends`, which may
  ## itself flip after construction; the choice-row's captured handler
  ## would otherwise refuse the click for ever. The platform handler
  ## already checks availability internally before forwarding to
  ## `selectBackend`.
  let captured = backend
  createRenderEffect proc() =
    let selected = vm.platform.val == captured
    let available =
      if vm.streamingPreview != nil:
        vm.streamingPreview.backendIsAvailable(captured)
      else:
        true
    r.setAttribute(chip, "aria-pressed", if selected: "true" else: "false")
    # M-EVP-14: pill chip styling.
    #  * Active   — solid accent fill, accent-on text, font-weight 600,
    #              no border (Wave Chrome CR-2: dropped the 1px
    #              transparent border so the active chip reads as a
    #              clean fill, not a bordered shape — the previous
    #              "1px solid transparent" still reserved a 1px gap
    #              that made the active state read as a border swap
    #              rather than a fill state at thumbnail scale).
    #  * Inactive — transparent fill, text-secondary label, 1px
    #              `border` token.
    #  * Unavailable — same shape as inactive but with opacity 0.35 and
    #              `cursor: not-allowed`.
    r.setStyle(chip, "background-color",
      if selected: accent else: "transparent")
    r.setStyle(chip, "color",
      if selected: "var(--isonim-accent-on, #FFFFFF)"
      elif available: textSecondary
      else: textDim)
    r.setStyle(chip, "border",
      if selected: "none"
      else: "1px solid " & border)
    r.setStyle(chip, "border-radius", "6px")
    r.setStyle(chip, "padding", "4px 12px")
    r.setStyle(chip, "font-weight", if selected: "600" else: "500")
    r.setStyle(chip, "opacity", if available: "1" else: "var(--isonim-disabled-opacity, 0.35)")
    r.setStyle(chip, "cursor",
      if available: "pointer" else: "not-allowed")
    r.setStyle(chip, "box-shadow", "none")
    r.setAttribute(chip, "data-preview-backend-available",
      if available: "true" else: "false")
    r.setAttribute(chip, "aria-disabled",
      if available: "false" else: "true")
    r.setAttribute(chip, "data-compact-choice-enabled",
      if available: "true" else: "false")
    r.setAttribute(chip, "tabindex",
      if available: "0" else: "-1")
  let liveHandler = platformHandler(vm, captured)
  let availabilityCheck = proc() =
    let okNow =
      if vm.streamingPreview != nil:
        vm.streamingPreview.backendIsAvailable(captured)
      else:
        true
    if okNow:
      liveHandler()
  r.addEventListener(chip, "click", availabilityCheck)
  r.addEventListener(chip, "keydown", availabilityCheck)

proc bindViewportChip[R, E](r: R; chip: E; vm: EditorVM;
    viewport: PreviewViewport) =
  ## Rewire the viewport chip's reactive bits to track `vm.viewport`.
  ## Also installs a live click listener so the chip dispatches the
  ## viewport change regardless of any stale `enabled` capture inside
  ## the choice-row's compactChoiceHandler.
  let captured = viewport
  createRenderEffect proc() =
    let selected = viewportsEqual(vm.viewport.val, captured)
    r.setAttribute(chip, "aria-pressed", if selected: "true" else: "false")
    # M-EVP-14: unified pill chip styling — solid accent fill with
    # white label on the active chip; transparent fill with muted label
    # and a faint 1px border on the inactive chip. Mirrors
    # `bindBackendChip` and `bindModeChip` so the three clusters share
    # one affordance.
    r.setStyle(chip, "background-color",
      if selected: accent else: "transparent")
    r.setStyle(chip, "color",
      if selected: "var(--isonim-accent-on, #FFFFFF)" else: textSecondary)
    r.setStyle(chip, "border",
      if selected: "none"
      else: "1px solid " & border)
    r.setStyle(chip, "border-radius", "6px")
    r.setStyle(chip, "padding", "4px 12px")
    r.setStyle(chip, "font-weight", if selected: "600" else: "500")
    r.setStyle(chip, "cursor", "pointer")
    r.setStyle(chip, "opacity", "1")
    r.setStyle(chip, "box-shadow", "none")
  let liveHandler = viewportSelectHandler(vm, captured)
  r.addEventListener(chip, "click", liveHandler)
  r.addEventListener(chip, "keydown", liveHandler)

proc bindModeChip[R, E](r: R; chip: E; vm: EditorVM;
    mode: EditMode) =
  ## Rewire the mode chip's reactive bits to track `vm.editMode` and
  ## the per-mode command-enabled state.
  ##
  ## Like `bindBackendChip`, this also installs a live event listener
  ## so the chip's onClick path bypasses the snapshot-time `enabled`
  ## capture that the choice-row's compactChoiceHandler bakes in. The
  ## per-mode command (eckInspect / eckComment / eckEdit) is gated by
  ## `vm.runEditorCommand` itself, which re-evaluates the requirement
  ## on every invocation; deferring to the VM avoids the stale-capture
  ## class of bug that motivated this fix.
  let captured = mode
  # Phase I (2026-05-28): ``emSpec`` doesn't map to a dedicated editor
  # command — the mode-strip click handler routes Spec through
  # ``setEditMode`` directly. ``eckInspect`` is harmless here because
  # the enabled-state computation falls back to the "is a story
  # selected" requirement that all four modes share.
  let command = case mode
    of emSpec: eckInspect
    of emView: eckInspect
    of emComment: eckComment
    of emEdit: eckEdit
  let capturedCommand = command
  createRenderEffect proc() =
    let selected = vm.editMode.val == captured
    let state = vm.evaluateCommand(capturedCommand)
    let enabled = state.status != ecsDisabled
    r.setAttribute(chip, "aria-pressed", if selected: "true" else: "false")
    # M-EVP-14: unified pill chip styling — see `bindBackendChip` for
    # the shared rule.
    r.setStyle(chip, "background-color",
      if selected: accent else: "transparent")
    r.setStyle(chip, "color",
      if selected: "var(--isonim-accent-on, #FFFFFF)"
      elif enabled: textSecondary
      else: textDim)
    r.setStyle(chip, "border",
      if selected: "none"
      else: "1px solid " & border)
    r.setStyle(chip, "border-radius", "6px")
    r.setStyle(chip, "padding", "4px 12px")
    r.setStyle(chip, "font-weight", if selected: "600" else: "500")
    r.setStyle(chip, "opacity", if enabled: "1" else: "var(--isonim-disabled-opacity, 0.35)")
    r.setStyle(chip, "cursor",
      if enabled: "pointer" else: "not-allowed")
    r.setStyle(chip, "box-shadow", "none")
    r.setAttribute(chip, "data-preview-mode-disabled",
      if enabled: "false" else: "true")
    r.setAttribute(chip, "aria-disabled",
      if enabled: "false" else: "true")
    r.setAttribute(chip, "data-compact-choice-enabled",
      if enabled: "true" else: "false")
    r.setAttribute(chip, "tabindex",
      if enabled: "0" else: "-1")
  let liveHandler = editModeHandler(vm, captured)
  r.addEventListener(chip, "click", liveHandler)
  r.addEventListener(chip, "keydown", liveHandler)

proc backendsForLeftEdge(): array[7, PreviewBackend] =
  [pbWeb, pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid, pbIos]

proc backendShortLabelsForLeftEdge(): array[7, string] =
  ["Web", "TUI", "GPUI", "Freya", "Cocoa", "Android", "iOS"]

proc buildBackendOptions(vm: EditorVM): seq[CompactChoiceOption] =
  ## M58: the backend strip's option list is now produced by a thunk so
  ## the column's `createRenderEffect` re-runs and diffs the chip set
  ## whenever `vm.platform` or `vm.streamingPreview.availableBackends`
  ## change. Today the backend ENUM list is fixed; the availability flag
  ## is what flips per option, but routing it through the thunk gives
  ## the column a single reactive idiom shared with the viewport strip.
  result = @[]
  let backends = backendsForLeftEdge()
  let backendShortLabels = backendShortLabelsForLeftEdge()
  let active = vm.platform.val
  for i in 0 ..< backends.len:
    let b = backends[i]
    # M1: honour the project's optional platform allow-list. An empty set
    # means "all platforms" (the default), so pilots that do not opt in are
    # byte-unchanged; a non-empty set hides any backend it excludes.
    if vm.allowedPlatforms.len > 0 and b notin vm.allowedPlatforms:
      continue
    let available =
      if vm.streamingPreview != nil:
        vm.streamingPreview.backendIsAvailable(b)
      else:
        true
    let captured = b
    result.add CompactChoiceOption(
      label: backendLabel(b),
      shortLabel: backendShortLabels[i],
      ariaLabel: "Preview backend " & backendLabel(b),
      selected: active == b,
      enabled: available,
      dataAttrs: @[
        ("data-preview-backend", backendId(b)),
        ("data-preview-backend-available",
          if available: "true" else: "false")],
      onChoose: platformHandler(vm, captured))

proc buildViewportOptions(vm: EditorVM): seq[CompactChoiceOption] =
  ## M58 thunk producing the viewport strip's option list. Reading
  ## `vm.platform.val` here registers the column's rebuild effect with
  ## the platform signal so switching backend flips the pinned chip
  ## set in place.
  result = @[]
  let backend = vm.platform.val
  let pinnedForBackend = pinnedViewports(backend)
  let popupForBackend = popupViewports(backend)
  let activeViewport = vm.viewport.val
  for vp in pinnedForBackend:
    let captured = vp
    result.add CompactChoiceOption(
      label: vp.label,
      shortLabel: vp.label,
      ariaLabel: "Preview viewport " & vp.label,
      selected: viewportsEqual(activeViewport, vp),
      enabled: true,
      dataAttrs: @[
        ("data-preview-viewport", vp.slug),
        ("data-preview-viewport-pinned", "true")],
      onChoose: viewportSelectHandler(vm, captured))
  for vp in popupForBackend:
    let captured = vp
    result.add CompactChoiceOption(
      label: vp.label,
      shortLabel: vp.label,
      ariaLabel: "Preview viewport " & vp.label,
      selected: viewportsEqual(activeViewport, vp),
      enabled: true,
      dataAttrs: @[
        ("data-preview-viewport", vp.slug),
        ("data-preview-viewport-pinned", "false")],
      onChoose: viewportSelectHandler(vm, captured))

proc viewportFromChipOption(option: CompactChoiceOption): PreviewViewport =
  ## Recover the `PreviewViewport` enum value from a chip's data
  ## attributes; the M58 thunk path needs this because
  ## `onChipMounted` only sees the option, not the original viewport
  ## list.
  for (key, value) in option.dataAttrs:
    if key == "data-preview-viewport":
      return builtinViewportFromSlug(value)
  result = builtinViewportFromSlug("desktop")

proc modeFromChipOption(option: CompactChoiceOption): EditMode =
  for (key, value) in option.dataAttrs:
    if key == "data-preview-mode":
      case value
      of "view": return emView
      of "comment": return emComment
      of "edit": return emEdit
      else: discard
  result = emView

proc renderPreviewLeftEdge*[R, E](r: R; vm: EditorVM): E =
  ## Legacy left-edge column. The backend / viewport chip groups moved
  ## into the preview-pane's top toolbar (see `renderPreviewPane`); this
  ## proc is preserved only to keep its public symbol stable for code
  ## that still imports it directly. Returns a hidden stub.
  result = ui(r):
    tdiv(display = "none",
          `data-preview-left-edge-legacy` = "true")

proc buildModeOptions(vm: EditorVM): seq[CompactChoiceOption] =
  ## M58 thunk for the mode-strip option list. The set is statically
  ## three entries — the migration to the thunk pattern is for idiom
  ## uniformity with the left-edge strips (per the M58 spec).
  const modes = [emView, emComment, emEdit]
  const modeLabels = ["View", "Comment", "Edit"]
  # Short labels mirror the full labels — the v3 widened right edge has
  # room for "Comment" without truncating, so we no longer fall back to
  # the cramped "Cmt" abbreviation that v2 used.
  const modeShorts = ["View", "Comment", "Edit"]
  let activeMode = vm.editMode.val
  for i in 0 ..< modes.len:
    let mode = modes[i]
    let captured = mode
    let command = case mode
      of emSpec: eckInspect  # Legacy renderPreviewPane: emSpec never
                             # appears in ``modes``, but the case must
                             # cover it now that EditMode includes it.
      of emView: eckInspect
      of emComment: eckComment
      of emEdit: eckEdit
    let state = vm.evaluateCommand(command)
    result.add CompactChoiceOption(
      label: modeLabels[i],
      shortLabel: modeShorts[i],
      ariaLabel: "Preview mode " & modeLabels[i],
      selected: activeMode == mode,
      enabled: state.status != ecsDisabled,
      dataAttrs: @[
        ("data-preview-mode", modeLabels[i].toLowerAscii()),
        ("data-preview-mode-disabled",
          if state.status == ecsDisabled: "true" else: "false")],
      onChoose: editModeHandler(vm, captured))

proc renderPreviewRightEdge*[R, E](r: R; vm: EditorVM): E =
  ## Legacy right-edge column. The mode chip group moved into the
  ## preview-pane's top toolbar (see `renderPreviewPane`); this proc is
  ## preserved only to keep its public symbol stable. Returns a hidden
  ## stub.
  result = ui(r):
    tdiv(display = "none",
          `data-preview-right-edge-legacy` = "true")

proc renderPreviewPane*[R, E](r: R; vm: EditorVM): E =
  ## Center panel: component preview with consolidated top-toolbar
  ## chrome. The legacy M57 left/right edge strips are gone — backend,
  ## viewport, and mode chip groups all live in the preview-pane's top
  ## toolbar alongside the view switcher. The streaming-preview VM,
  ## when present on `vm.streamingPreview`, drives backend availability
  ## and selection.
  let pane = ui(r):
    tdiv(class = "editor-preview",
          display = "flex", flex_direction = "column",
          flex = "1", min_width = "0", height = "100%",
          background_color = bgPreview)

  # --- Top toolbar (backend / viewport / mode chips) ---------------------
  # M-EVP-7: the view-switcher chip group is gone; the sidebar drives
  # the active view via ``selectStory`` + ``viewForStory``. Wraps to two
  # rows on narrow viewports so the three groups stay readable at
  # 1440x900 without horizontal scroll.
  let toolbar = ui(r):
    tdiv(display = "flex", align_items = "center",
          justify_content = "flex-start",
          gap = "10px", flex_wrap = "wrap",
          row_gap = "6px",
          min_height = "44px", padding = "8px 14px",
          background_color = bgToolbar,
          border_bottom = "1px solid " & border,
          `data-preview-toolbar` = "true")

  # --- Backend / Viewport / Mode chip groups (was: left + right edge) -----
  # All three chip groups now live in the top toolbar so the preview pane
  # sits edge-to-edge without vertical chrome columns. Each group is
  # rendered as a horizontal compact-choice row reusing the thunk-driven
  # M58 reactive pipeline; the column variants previously used for the
  # M57 edge strips are gone.
  let capturedVm = vm

  # Reuse `renderCompactChoiceColumn` (which already has the M58
  # reactive chip-set rebuild logic) and override its CSS to flow
  # horizontally. This keeps M58's per-backend viewport pinned-set
  # reactivity intact without duplicating the rebuild machinery.
  ## M-EVP-14: the column variant ships its primary strip inside a
  ## bordered, dark, rounded container (the M57 edge-strip affordance).
  ## When the cluster lives in the chrome bar each chip should read as
  ## its own pill — NOT as a segment of a single filled bar — so we
  ## strip the container's background + border, force a transparent
  ## surface, and add a 4px inter-chip gap so the pills don't kiss.
  proc tiltHorizontal(root: E; ariaLabel: string) =
    r.setStyle(root, "flex-direction", "row")
    r.setStyle(root, "align-items", "center")
    r.setStyle(root, "width", "auto")
    r.setStyle(root, "min-width", "0")
    r.setStyle(root, "background-color", "transparent")
    r.setStyle(root, "border", "none")
    r.setStyle(root, "border-radius", "0")
    r.setStyle(root, "gap", "4px")
    r.setAttribute(root, "aria-orientation", "horizontal")

  let backendThunk = proc(): seq[CompactChoiceOption] =
    buildBackendOptions(capturedVm)
  let backendOnChipMounted = proc(node: E; option: CompactChoiceOption;
      index: int) =
    var backendId = ""
    for (key, value) in option.dataAttrs:
      if key == "data-preview-backend":
        backendId = value
        break
    let b = backendFromId(backendId)
    r.bindBackendChip(node, capturedVm, b)
  let backendCol = renderCompactChoiceColumn[R, E](r,
    ariaLabel = "Preview backend",
    optionsThunk = backendThunk,
    visibleLimit = 7,
    chipWidth = "44px",
    chipHeight = "26px",
    dataAttrs = @[
      ("data-edge-strip", "backend"),
      ("data-preview-edge-group", "backend")],
    onChipMounted = backendOnChipMounted)
  tiltHorizontal(backendCol.root, "Preview backend")
  r.appendChild(toolbar, backendCol.root)

  let viewportThunk = proc(): seq[CompactChoiceOption] =
    buildViewportOptions(capturedVm)
  let viewportVisibleLimitThunk = proc(): int =
    pinnedViewports(capturedVm.platform.val).len
  let viewportOnChipMounted = proc(node: E; option: CompactChoiceOption;
      index: int) =
    let vp = viewportFromChipOption(option)
    r.bindViewportChip(node, capturedVm, vp)
  let viewportCol = renderCompactChoiceColumn[R, E](r,
    ariaLabel = "Preview screen size",
    optionsThunk = viewportThunk,
    visibleLimitThunk = viewportVisibleLimitThunk,
    chipWidth = "44px",
    chipHeight = "24px",
    dataAttrs = @[
      ("data-edge-strip", "viewport"),
      ("data-preview-edge-group", "viewport")],
    onChipMounted = viewportOnChipMounted)
  tiltHorizontal(viewportCol.root, "Preview screen size")
  r.appendChild(toolbar, viewportCol.root)

  let modeThunk = proc(): seq[CompactChoiceOption] =
    buildModeOptions(capturedVm)
  let modeOnChipMounted = proc(node: E; option: CompactChoiceOption;
      index: int) =
    let mode = modeFromChipOption(option)
    r.bindModeChip(node, capturedVm, mode)
  let modeCol = renderCompactChoiceColumn[R, E](r,
    ariaLabel = "Preview mode",
    optionsThunk = modeThunk,
    visibleLimit = 3,
    chipWidth = "60px",
    chipHeight = "26px",
    dataAttrs = @[
      ("data-edge-strip", "mode"),
      ("data-preview-edge-group", "mode")],
    onChipMounted = modeOnChipMounted)
  tiltHorizontal(modeCol.root, "Preview mode")
  r.appendChild(toolbar, modeCol.root)

  r.appendChild(pane, toolbar)

  # --- Body row: preview canvas only (edge strips removed) ----------------
  let body = ui(r):
    tdiv(flex = "1", display = "flex", flex_direction = "row",
          min_width = "0", min_height = "0",
          align_items = "stretch",
          `data-preview-body` = "true")

  # Preview canvas — fully inline (preserves the existing affordance).
  # Empty state: a quiet branded landing card centered on the canvas.
  # M-EVP-5: the canvas itself sits one luminance step lighter than
  # the surrounding pane (`bgPreview`) AND carries a 1 px hairline
  # border, so it reads as the visible focal area inside the pane
  # rather than blending into the panel surface. Both acceptance
  # conditions hold individually; doing both yields the unambiguous
  # "canvas surface" affordance reviewers asked for.
  let previewArea = ui(r):
    tdiv(flex = "1", display = "flex",
          align_items = "center", justify_content = "center",
          background_color = bgCanvas, position = "relative",
          min_width = "0",
          border = "1px solid " & border,
          background_image = "radial-gradient(circle at center, " &
            borderFaint & " 1px, transparent 1.5px)",
          background_size = "28px 28px",
          `data-preview-canvas` = "true"):
      tdiv(display = "flex", flex_direction = "column",
            align_items = "stretch", gap = "20px",
            padding = "40px", max_width = "520px", width = "100%",
            background_color = bgSurface,
            border = "1px solid " & border,
            border_radius = "14px",
            box_shadow = "0 24px 80px rgba(0,0,0,0.32)"):
        tdiv(display = "flex", flex_direction = "column", gap = "6px"):
          span(font_size = "11px", font_weight = "600",
                color = accentHot, text_transform = "uppercase",
                letter_spacing = "0.12em"):
            text "IsoNim Examples"
          span(font_size = "20px", font_weight = "600",
                color = textPrimary, letter_spacing = "-0.01em"):
            text "Pick a story to start exploring"
          span(font_size = "13px", color = textSecondary,
                line_height = "1.5"):
            text "Six renderers wrap the same view-model. Choose " &
              "Task App or Settings App from the sidebar to load a " &
              "live demo into the preview canvas."
        tdiv(display = "flex", flex_direction = "column", gap = "10px"):
          for hint in [
            ("Switch renderers", "Use the left-edge strip"),
            ("Resize the preview", "Viewport chips under the strip"),
            ("View · Comment · Edit", "Right-edge mode toggle")]:
            let title = hint[0]
            let detail = hint[1]
            tdiv(display = "flex", align_items = "center", gap = "12px",
                  padding = "10px 14px",
                  background_color = bgBase,
                  border = "1px solid " & border,
                  border_radius = "8px"):
              tdiv(width = "8px", height = "8px",
                    border_radius = "999px",
                    background_color = accent,
                    flex_shrink = "0")
              tdiv(display = "flex", flex_direction = "column",
                    flex = "1", gap = "2px"):
                span(font_size = "13px", font_weight = "500",
                      color = textPrimary):
                  text title
                span(font_size = "11px", color = textMuted):
                  text detail
  r.appendChild(body, previewArea)

  r.appendChild(pane, body)

  # REV-M2: ``renderPreviewPane`` is the legacy entry-point and is
  # currently only exercised by tests; the production mount path goes
  # through ``renderEditorShell`` directly, which is where the brief
  # tab strip is appended. We deliberately avoid mounting the strip
  # here so the legacy preview-pane tests (which assert on
  # ``pane.children.len``) remain stable.
  pane

const inspectorRawCssSections* = ["position", "layout", "appearance",
    "fill", "stroke", "effects", "typography"]
  ## The sections whose rows edit CSS declarations, and so carry a raw CSS
  ## field and Raw CSS toggle. Selection colours, Source, Component
  ## properties, State and Export edit no section-owned declarations as CSS
  ## text (State and Component properties edit signals and schema values).

const inspectorPlaceholderSections* = [
  ("position",             "Position"),
  ("layout",               "Layout"),
  ("appearance",           "Appearance"),
  ("fill",                 "Fill"),
  ("stroke",               "Stroke"),
  ("effects",              "Effects"),
  ("typography",           "Typography"),
  ("selection-colors",     "Selection colors"),
  ("source",               "Source"),
  ("component-properties", "Component properties"),
  ("state",                "State"),
  ("export",               "Export")
]
  ## Phase A — Section-based inspector demolition. The single-column
  ## scroll surface that replaces the prior 12-sub-tab + Manual/
  ## Assistant tab pair lists these twelve sections in
  ## user-decided order. Each entry is ``(slug, displayName)``.
  ## Phase C wires real expansion state + conditional visibility
  ## (Typography when the element can hold text, Component properties only
  ## for instances). Phase G moved per-section content into
  ## per-section widget files; the retired single-body manual
  ## inspector they were extracted from has been removed.

const inspectorSectionsWithPlusAction = [
  ("fill", "Adding another fill layer from this header is unavailable."),
  ("stroke", "Adding another stroke layer from this header is unavailable."),
  ("effects", "Adding another effect from this header is unavailable."),
  ("export", "Adding another export target from this header is unavailable.")]
  ## Reserved header Add slots have no action callback. Keep their reasons
  ## together with slot membership so they cannot appear enabled by omission.
  ## Body widgets retain their independent value/configuration controls.
  ## Other section action slots stay empty for consistent chevron alignment.

# `selectionDisplayName` moved to `editor/element_semantics.nim`: the Fill
# section needs the same classification to decide which property it edits,
# and two copies of "what kind of element is this" drift.


proc renderSelectionHeader[R, E](r: R; vm: EditorVM): E =
  ## Phase B (2026-05-28): the always-visible selection header that
  ## sits above the section list. Layout matches the Figma reference
  ## (`docs/sidebar-figma-reference.png`):
  ##
  ##   ``[Group ▾]                    [</>] [◐] [▭▾] [⫶⫶]``
  ##
  ## Left: an element-type dropdown trigger that reads from
  ## ``vm.inspector.selectedElement.tag`` via ``selectionDisplayName``.
  ## When no element is selected the trigger renders "Nothing
  ## selected" in muted text (no chevron).
  ##
  ## Right: a four-icon cluster (Code / Visibility / Duplicate /
  ## More) wired to Phase B placeholder hooks on the VM. The
  ## Visibility button is the only one whose pressed-state is
  ## reactive in Phase B; the rest are no-op handlers ready for
  ## Phase D / E / G to wire up real behaviour.
  ##
  ## The header is `flex-shrink: 0` so it stays pinned to the top
  ## of the inspector regardless of how the section list scrolls,
  ## and carries ``data-inspector-selection-header="true"`` for the
  ## test harness + future hydration.

  var labelEl: E
  var chevronEl: E
  var codeBtn: E
  var codeIcon: E
  var visBtn: E
  var visIcon: E
  var dupBtn: E
  var dupIcon: E
  var moreBtn: E
  var moreIcon: E
  let header = ui(r):
    tdiv(`data-inspector-selection-header` = "true",
         `data-sidebar-header` = "right-inspector",
         display = "flex", align_items = "center",
         justify_content = "space-between",
         padding = "0 12px",
         gap = "8px",
         height = "44px", min_height = "44px",
         flex_shrink = "0",
         background_color = bgSidebar,
         border_bottom = "1px solid " & borderFaint):
      # Left: element-type dropdown trigger. The chevron is rendered
      # as a separate node so the empty-selection state can hide it
      # without splitting the markup further.
      tdiv(`data-inspector-selection-trigger` = "true",
           role = "button",
           tabindex = "0",
           `aria-label` = "Selection element type",
           display = "flex", align_items = "center", gap = "4px",
           padding = "4px 6px",
           border_radius = "4px",
           cursor = "default",
           min_width = "0",
           font_size = "14px", font_weight = "700",
           letter_spacing = "-0.01em"):
        span(ref = labelEl,
             `data-inspector-selection-label` = "true",
             color = textPrimary,
             overflow = "hidden",
             text_overflow = "ellipsis",
             white_space = "nowrap"):
          text "Nothing selected"
        span(ref = chevronEl,
             `data-inspector-selection-chevron` = "true",
             `aria-hidden` = "true",
             color = textMuted,
             display = "inline-flex",
             width = "14px", height = "14px",
             flex_shrink = "0")
      # Right: 4 quick-action icon buttons. They share a uniform
      # 24×24 footprint so the right-edge alignment matches the
      # Figma reference; the inner 16×16 host carries the SVG glyph
      # itself. Refs are captured so the SVG-paint, reactive style
      # binds, and click wiring below can address each button + its
      # icon host directly (no tree walks — the `DomRenderer` path
      # only exposes navigation helpers, not flat ``children``).
      tdiv(`data-inspector-selection-actions` = "true",
           display = "flex", align_items = "center", gap = "2px",
           flex_shrink = "0"):
        tdiv(ref = codeBtn,
             `data-inspector-selection-action` = "code",
             role = "button",
             tabindex = "0",
             `aria-label` = "Open source for selection",
             display = "flex", align_items = "center",
             justify_content = "center",
             width = "24px", height = "24px",
             border_radius = "4px",
             color = textMuted,
             cursor = "pointer"):
          tdiv(ref = codeIcon,
               `aria-hidden` = "true",
               display = "flex", align_items = "center",
               justify_content = "center",
               width = "16px", height = "16px",
               line_height = "1")
        tdiv(ref = visBtn,
             `data-inspector-selection-action` = "visibility",
             role = "button",
             tabindex = "0",
             `aria-label` = "Toggle selection visibility",
             display = "flex", align_items = "center",
             justify_content = "center",
             width = "24px", height = "24px",
             border_radius = "4px",
             color = textMuted,
             cursor = "pointer"):
          tdiv(ref = visIcon,
               `aria-hidden` = "true",
               display = "flex", align_items = "center",
               justify_content = "center",
               width = "16px", height = "16px",
               line_height = "1")
        tdiv(ref = dupBtn,
             `data-inspector-selection-action` = "duplicate",
             role = "button",
             tabindex = "0",
             `aria-label` = "Duplicate selection",
             display = "flex", align_items = "center",
             justify_content = "center",
             width = "24px", height = "24px",
             border_radius = "4px",
             color = textMuted,
             cursor = "pointer"):
          tdiv(ref = dupIcon,
               `aria-hidden` = "true",
               display = "flex", align_items = "center",
               justify_content = "center",
               width = "16px", height = "16px",
               line_height = "1")
        tdiv(ref = moreBtn,
             `data-inspector-selection-action` = "more",
             role = "button",
             tabindex = "0",
             `aria-label` = "More selection actions",
             display = "flex", align_items = "center",
             justify_content = "center",
             width = "24px", height = "24px",
             border_radius = "4px",
             color = textMuted,
             cursor = "pointer"):
          tdiv(ref = moreIcon,
               `aria-hidden` = "true",
               display = "flex", align_items = "center",
               justify_content = "center",
               width = "16px", height = "16px",
               line_height = "1")

  # Paint glyphs via setInnerHtml — established affordance for inline
  # SVG payloads (mirrors ``renderQuickNavIcon`` and the chrome bar).
  r.setInnerHtml(codeIcon, selectionCodeSvg)
  r.paintCtIcon(chevronEl, ctUiChevronDown)
  r.setInnerHtml(visIcon, selectionVisibilitySvg)
  r.setInnerHtml(dupIcon, selectionDuplicateSvg)
  r.setInnerHtml(moreIcon, selectionMoreSvg)

  # Reactive bind: the label + chevron track the selected element;
  # the visibility button tracks ``selectionVisible``. Both flow
  # through ``createRenderEffect`` so the no-setStyle-outside-effect
  # rule holds.
  createRenderEffect proc() =
    let element = vm.inspector.selectedElement.val
    let label = selectionDisplayName(element.tag)
    if label.len > 0:
      r.setTextContent(labelEl, label)
      r.setStyle(labelEl, "color", textPrimary)
      r.setStyle(chevronEl, "display", "inline")
    else:
      r.setTextContent(labelEl, "Nothing selected")
      r.setStyle(labelEl, "color", textMuted)
      r.setStyle(chevronEl, "display", "none")

  createRenderEffect proc() =
    let visible = vm.inspector.selectionVisible.val
    r.setAttribute(visBtn, "aria-pressed",
      if visible: "true" else: "false")
    r.setStyle(visBtn, "color",
      if visible: textPrimary else: textMuted)
    # And actually hide it in the preview. The signal used to recolour this
    # button and nothing else, which is the definition of a control that
    # does not work: it had a pressed state and no effect.
    let selected = vm.inspector.selectedElement.val
    let targetId =
      if selected.id.len > 0: selected.id
      elif selected.sourceKey.len > 0: selected.sourceKey
      else: selected.schemaKey
    dispatchPreviewElementVisibility[E](targetId, visible)

  # A button that does nothing is worse than a button that is not there:
  # it spends a click and teaches the user that this corner is dead.
  #
  # `duplicate` needs to write NEW source, which is a different capability
  # from editing a declaration and one no workspace here grants -- so it
  # follows `permissions.duplicate`. `more` has no menu behind it at all,
  # so it is hidden outright rather than gated on something that might
  # accidentally become true.
  createRenderEffect proc() =
    r.setStyle(dupBtn, "display",
      if vm.workspacePermissions.val.duplicate: "flex" else: "none")
  r.setStyle(moreBtn, "display", "none")

  # Click wiring. The "code" / "duplicate" / "more" actions hit the
  # Phase B placeholder procs on ``EditorVM``; the "visibility"
  # action flips the signal that the reactive bind above watches.
  r.addEventListener(codeBtn, "click", proc() = vm.openSourceForSelection())
  r.addEventListener(codeBtn, "keydown", proc() = vm.openSourceForSelection())
  r.addEventListener(visBtn, "click", proc() = vm.toggleSelectionVisible())
  r.addEventListener(visBtn, "keydown", proc() = vm.toggleSelectionVisible())
  r.addEventListener(dupBtn, "click", proc() = vm.duplicateSelection())
  r.addEventListener(dupBtn, "keydown", proc() = vm.duplicateSelection())
  r.addEventListener(moreBtn, "click", proc() = vm.showSelectionMore())
  r.addEventListener(moreBtn, "keydown", proc() = vm.showSelectionMore())

  header

proc renderSectionFrame[R, E](r: R; vm: EditorVM;
    slug, displayName: string): tuple[row: E, body: E] =
  ## Phase B (2026-05-28): structured section frame — header (title
  ## + per-section action slot + chevron caret) plus an empty body
  ## the Phase G extraction will populate. The whole frame respects
  ## the dark-theme tokens established in ``shell.nim`` (``border``
  ## hairline divider, ``textPrimary`` headline, ``textMuted``
  ## chevron, ``bgSidebar`` surface).
  ##
  ## Phase C (2026-05-28): the header is now a real toggle. Click /
  ## Enter / Space flip the owning section's ``expandedSections``
  ## membership via ``toggleSectionExpanded``; a reactive effect
  ## mirrors the live expanded state into ``data-expanded`` /
  ## ``aria-expanded`` on the header, the body's ``display``
  ## (``flex`` vs ``none``), and the chevron glyph (``▾`` vs
  ## ``▸``). Phase G fills the body from per-section widget files.
  ##
  ## The header right slot is reserved per the section catalogue. In
  ## Phase B only Fill / Stroke / Effects / Export carry a ``+`` plus
  ## button placeholder — the other sections leave the slot empty so
  ## the right margin lines up but the chrome stays quiet.
  var addUnavailableReason = ""
  for (addSlug, reason) in inspectorSectionsWithPlusAction:
    if addSlug == slug:
      addUnavailableReason = reason
  let hasPlus = addUnavailableReason.len > 0
  let section = inspectorSectionFromAttr(slug)
  var plusIcon: E
  var headerEl: E
  var bodyEl: E
  var chevronEl: E
  var addBtn: E
  let row = ui(r):
    tdiv(`data-inspector-section-row` = slug,
         display = "flex", flex_direction = "column"):
      tdiv(ref = headerEl,
           `data-inspector-section-header` = slug,
           `data-expanded` = "true",
           role = "button",
           tabindex = "0",
           `aria-expanded` = "true",
           display = "flex", align_items = "center",
           justify_content = "space-between",
           gap = "8px",
           padding = "8px 12px 6px 12px",
           cursor = "pointer",
           user_select = "none"):
        span(`data-inspector-section-title` = "true",
             font_size = "13px", font_weight = "700",
             letter_spacing = "-0.01em",
             color = textPrimary,
             flex = "1", min_width = "0",
             overflow = "hidden",
             text_overflow = "ellipsis",
             white_space = "nowrap"):
          text displayName
        # Per-section action slot. The slot is always rendered (even
        # when empty) so chevron alignment is uniform across the
        # 12 frames.
        tdiv(`data-inspector-section-actions` = slug,
             display = "flex", align_items = "center",
             gap = "2px",
             flex_shrink = "0"):
          if hasPlus:
            tdiv(ref = addBtn,
                 `data-inspector-section-action` = "add",
                 role = "button",
                 tabindex = "0",
                 `aria-label` = "Add " & displayName & " entry",
                 display = "flex", align_items = "center",
                 justify_content = "center",
                 width = "20px", height = "20px",
                 border_radius = "4px",
                 color = textMuted,
                 cursor = "default"):
              tdiv(ref = plusIcon,
                   `aria-hidden` = "true",
                   display = "flex", align_items = "center",
                   justify_content = "center",
                   width = "14px", height = "14px",
                   line_height = "1")
        tdiv(ref = chevronEl,
             `data-inspector-section-chevron` = slug,
             `aria-hidden` = "true",
             display = "flex", align_items = "center",
             justify_content = "center",
             width = "14px", height = "14px",
             flex_shrink = "0",
             color = textMuted)
      tdiv(ref = bodyEl,
           `data-inspector-section-body` = slug,
           display = "flex", flex_direction = "column",
           padding = "2px 12px 10px 12px",
           min_height = "0")
  # Paint the plus glyph outside the DSL — the renderer affordance
  # for inline SVG payloads is ``setInnerHtml``, which is an imperative
  # call. The icon host ref is only assigned when ``hasPlus`` flagged
  # the slot to be rendered.
  if hasPlus:
    r.setInnerHtml(plusIcon, plusSvg)
    r.setAttribute(addBtn, "aria-disabled", "true")
    r.setAttribute(addBtn, "title", addUnavailableReason)

  # Phase C reactive bind: the header's ``data-expanded`` /
  # ``aria-expanded`` attributes, the chevron glyph, and the body's
  # display mode all track ``inspector.expandedSections``. A single
  # ``createRenderEffect`` keeps them in sync — flipping the signal
  # (via header click, keyboard activation, storage hydration, or
  # ``collapseAllSections``/``expandRelevantSections``) repaints the
  # frame on the next render tick.
  createRenderEffect proc() =
    let expanded = section in vm.inspector.expandedSections.val
    r.setAttribute(headerEl, "data-expanded",
      if expanded: "true" else: "false")
    r.setAttribute(headerEl, "aria-expanded",
      if expanded: "true" else: "false")
    r.setStyle(bodyEl, "display",
      if expanded: "flex" else: "none")
    if expanded: r.paintCtIcon(chevronEl, ctUiChevronDown)
    else: r.paintCtIcon(chevronEl, ctUiChevronRight)

  # Click + keyboard activation flip the owning section in
  # ``expandedSections``. The no-arg handler mirrors the selection-
  # header buttons above; under MockRenderer ``fireEvent`` calls it
  # directly (tests pass the slug they want, no key filtering needed).
  # Under DomRenderer the JS shim below filters keydown to Enter /
  # Space + intercepts the per-section ``+`` button click so it
  # doesn't bubble into the header (otherwise pressing Fill's ``+``
  # would also toggle Fill's expansion).
  r.addEventListener(headerEl, "click", proc() =
    vm.inspector.toggleSectionExpanded(section))
  r.addEventListener(headerEl, "keydown", proc() =
    vm.inspector.toggleSectionExpanded(section))

  when isDomViewHost(E):
    let headerJsEl = headerEl
    {.emit: ["""
      (function (header) {
        if (!header || header.__isonimSectionHeaderReady) return;
        header.__isonimSectionHeaderReady = true;
        // Suppress the default scroll-on-Space behaviour and stop
        // Tab / Shift+Tab from triggering the keydown listener that
        // the renderer registered. The listener itself is a no-arg
        // callback so we cannot filter inside it; the capture-phase
        // shim below pre-empts non-activation keys by stopping
        // propagation before the renderer's listener sees them.
        header.addEventListener('keydown', function (ev) {
          if (!ev) return;
          var k = ev.key;
          if (k === 'Enter' || k === ' ' || k === 'Spacebar') {
            if (ev.preventDefault) ev.preventDefault();
            return;
          }
          if (ev.stopImmediatePropagation) ev.stopImmediatePropagation();
          else if (ev.stopPropagation) ev.stopPropagation();
        }, true);
      })(""", headerJsEl, """);
    """].}

    if hasPlus:
      let addBtnJsEl = addBtn
      {.emit: ["""
        (function (btn) {
          if (!btn || btn.__isonimSectionAddReady) return;
          btn.__isonimSectionAddReady = true;
          btn.addEventListener('click', function (ev) {
            if (ev && ev.stopPropagation) ev.stopPropagation();
          }, false);
          if(btn.getAttribute('aria-disabled') === 'true') {
            btn.addEventListener('keydown', function (ev) {
              if(ev && (ev.key === 'Enter' || ev.key === ' ' || ev.key === 'Spacebar')) {
                ev.preventDefault();ev.stopPropagation();
              }
            }, true);
          }
        })(""", addBtnJsEl, """);
      """].}

  result = (row: row, body: bodyEl)

proc mountInspectorSectionBody[R, E](r: R; vm: EditorVM;
    slug: string; body: E) =
  ## Phase G — dispatch the section body content to its widget. The
  ## body slot was left empty by ``renderSectionFrame``; this proc
  ## reads the slug, picks the matching ``mountSection<Name>`` widget,
  ## and mounts its property rows into ``body``. Unknown slugs are a
  ## no-op so future section additions don't trip the dispatcher
  ## before they have a widget module.
  case slug
  of "position":
    mountSectionPosition[R, E](r, body, vm)
  of "layout":
    mountSectionLayout[R, E](r, body, vm)
    # flex-wrap is the Layout section's own Wrap row and `Enable flex wrap`
    # (`section_layout_controls`).
    # The shorthand row keeps a multi-value padding (`8px 16px`) editable as
    # written; the per-side rows above edit one side at a time.
    mountExposedCssRows[R, E](r, body, vm, ["padding", "aspect-ratio"])
  of "appearance":
    mountSectionAppearance[R, E](r, body, vm)
  of "fill":
    mountSectionFill[R, E](r, body, vm)
    # The gradient editor edits the Background image row's property through
    # that row's wiring (`gradient_editor`).
    let imageWiring = vm.inspectorRowWiring(gradientProperty)
    mountExposedCssRow[R, E](r, body, vm, gradientProperty, imageWiring)
    mountGradientEditor[R, E](r, body, vm, imageWiring)
    mountExposedCssRows[R, E](r, body, vm, ["background-size"])
  of "stroke":
    mountSectionStroke[R, E](r, body, vm)
    mountExposedCssRows[R, E](r, body, vm, ["outline-offset"])
  of "effects":
    mountSectionEffects[R, E](r, body, vm)
    # The shadow and timing curve editors edit their rows' properties through
    # those rows' wirings (`shadow_editor`, `timing_editor`).
    let shadowWiring = vm.inspectorRowWiring(shadowProperty)
    mountExposedCssRow[R, E](r, body, vm, shadowProperty, shadowWiring)
    mountShadowEditor[R, E](r, body, vm, shadowWiring)
    mountExposedCssRows[R, E](r, body, vm, ["filter", "backdrop-filter",
      "transform", "transition-property", "transition-duration",
      "transition-delay"])
    let timingWiring = vm.inspectorRowWiring(timingProperty)
    mountExposedCssRow[R, E](r, body, vm, timingProperty, timingWiring)
    mountTimingEditor[R, E](r, body, vm, timingWiring)
  of "typography":
    mountSectionTypography[R, E](r, body, vm)
  of "selection-colors":
    mountSectionSelectionColors[R, E](r, body, vm)
  of "source":
    mountSectionSource[R, E](r, body, vm)
  of "component-properties":
    mountSectionComponentProps[R, E](r, body, vm)
  of "state":
    mountSectionState[R, E](r, body, vm)
  of "export":
    mountSectionExport[R, E](r, body, vm)
  else: discard

when defined(js):
  # Inspector focus across browser-history traversal. The inspector names
  # the control that last held focus with a KEY rather than a node, because
  # the key must survive in ``history.state`` and match a re-rendered row:
  #
  # - a control carrying ``data-isonim-focus-id`` is keyed by that id (the
  #   section search field, the same id ``eckFocusInspector`` records);
  # - a control inside a property row is keyed by the row's stable
  #   ``data-property-row`` slug plus the control's accessible name, as
  #   JSON (``["property-row", slug, name]``), since one row can hold
  #   several controls (value, unit, binding chip);
  # - a section header by its ``data-inspector-section-header`` slug.
  #
  # Anything else in the inspector has no key and is not remembered.
  from std/dom import Element, Event

  proc inspectorControlKey*(node: Element): string =
    ## The focus key of ``node``, or "" when it is not a keyed inspector
    ## control.
    var key: cstring
    {.emit: ["""
      """, key, """ = (function (node) {
        if (!node || !node.getAttribute || !node.closest) return '';
        var tagged = node.getAttribute('data-isonim-focus-id');
        if (tagged) return tagged;
        var row = node.closest('[data-property-row]');
        if (row) {
          return JSON.stringify(['property-row',
            row.getAttribute('data-property-row') || '',
            node.getAttribute('aria-label') || node.tagName.toLowerCase()]);
        }
        var header = node.closest('[data-inspector-section-header]');
        if (header) {
          return JSON.stringify(['inspector-section',
            header.getAttribute('data-inspector-section-header') || '']);
        }
        return '';
      })(""", node, """);
    """].}
    $key

  proc focusedInspectorControlKey*(): string =
    ## The focus key of the control focused right now, when it is inside
    ## the mounted inspector; "" otherwise.
    var active: Element
    {.emit: ["""
      """, active, """ = (typeof document !== 'undefined' && document.activeElement &&
        document.activeElement.closest &&
        document.activeElement.closest('[data-sidebar-content="inspector"]'))
        ? document.activeElement : null;
    """].}
    if active.isNil: "" else: inspectorControlKey(active)

  proc focusInspectorControl[E](root: E; key: string) =
    ## Gives focus to the control under ``root`` whose key is ``key``.
    ##
    ## The first attempt runs on the next frame and takes focus from
    ## wherever it is (the control that navigated away keeps it until
    ## then). A traversal can also make the inspector re-render the very
    ## rows it is restoring -- the preview re-reports the selection and the
    ## row's input is replaced, which drops focus to ``body``. So the
    ## request stays armed: whenever the inspector's DOM changes while
    ## focus has fallen to nothing, the control is focused again. The first
    ## pointer or key input of the user disarms it, as does the next
    ## request and the inspector's disposal; it never takes focus from a
    ## control the user chose.
    let wanted = key.cstring
    let keyOf = proc(node: Element): cstring = inspectorControlKey(node).cstring
    {.emit: ["""
      (function (root, wanted, keyOf) {
        if (!root || typeof document === 'undefined') return;
        if (root.__isonimFocusRestoreDisarm) root.__isonimFocusRestoreDisarm();
        if (!wanted) return;
        var armed = true;
        var observer = null;
        function find() {
          var candidates = root.querySelectorAll(
            '[data-isonim-focus-id], [data-property-row] input, ' +
            '[data-property-row] button, [data-property-row] select, ' +
            '[data-property-row] textarea, [data-property-row] [tabindex], ' +
            '[data-inspector-section-header]');
          for (var i = 0; i < candidates.length; i++) {
            var node = candidates[i];
            if (keyOf(node) !== wanted) continue;
            if (!node.isConnected || node.disabled || !node.getClientRects().length) continue;
            return node;
          }
          return null;
        }
        function focusLost() {
          var active = document.activeElement;
          return !active || active === document.body || !active.isConnected;
        }
        function attempt(takeFocus) {
          if (!armed) return;
          var node = find();
          if (!node || document.activeElement === node) return;
          if (takeFocus || focusLost()) node.focus({ preventScroll: true });
        }
        function disarm() {
          if (!armed) return;
          armed = false;
          if (observer) observer.disconnect();
          document.removeEventListener('pointerdown', disarm, true);
          document.removeEventListener('keydown', disarm, true);
          if (root.__isonimFocusRestoreDisarm === disarm) {
            root.__isonimFocusRestoreDisarm = null;
          }
        }
        root.__isonimFocusRestoreDisarm = disarm;
        document.addEventListener('pointerdown', disarm, true);
        document.addEventListener('keydown', disarm, true);
        if (typeof MutationObserver === 'function') {
          observer = new MutationObserver(function () { attempt(false); });
          observer.observe(root, { childList: true, subtree: true });
        }
        globalThis.__isonimFrameView(root, function () { attempt(true); });
      })(""", root, """, """, wanted, """, """, keyOf, """);
    """].}

proc renderInspectorPanel*[R, E](r: R; vm: EditorVM): E =
  ## Right sidebar — a selection header above a single-column scroll
  ## surface of inspector section frames.
  ##
  ## 2026-05-28 Phase A demolition: the prior Manual/Assistant tab
  ## pair plus the 12-sub-tab strip were torn out (see
  ## ``isonim-specs/isonim-editor.md`` §"Property Inspector
  ## Panel — Section-Based Design"). The sidebar now scrolls a
  ## single column of section frames — the same shape Figma's
  ## UI3 design panel uses. The AI assistant moved out of the
  ## sidebar entirely; per-chat robot icons live in the chrome bar
  ## and open a slide-out drawer (Phase F).
  ##
  ## 2026-05-28 Phase B: the placeholders are replaced by structured
  ## section frames (header + per-section action slot + chevron caret
  ## + empty body) and a non-scrolling selection header is mounted
  ## above the section list. See ``renderSelectionHeader`` and
  ## ``renderSectionFrame`` above.
  ##
  ## Phase B scope:
  ##   * Mount the selection header (element-type dropdown + 4 quick-
  ##     action icons) above the section list.
  ##   * Replace each placeholder row with the structured frame —
  ##     header title, per-section action slot (``+`` for Fill /
  ##     Stroke / Effects / Export, empty otherwise), chevron, empty
  ##     body.
  ##   * Keep the sidebar root's ``data-test-id="property-panel"``
  ##     contract (existing e2e tests resolve the sidebar by it).
  ##   * Keep the left-edge drag-resize handle.
  ##   * Mount no single-body manual inspector; section content comes
  ##     from the per-section widget files.
  ##
  ## Every section frame is mounted once and shown or hidden in place,
  ## so presence can change without re-mounting. The catalogue's
  ## conditional presence applies to Typography (when the element can
  ## hold text), Selection colours (only with a colour), Component
  ## properties (only for a component instance) and State (only with
  ## reactive state).

  # Selection header. Sits above the section list and stays pinned —
  # ``flex-shrink: 0`` inside the header proc.
  let selectionHeaderEl = renderSelectionHeader[R, E](r, vm)

  # Section list container — the single scrollable column that the
  # section frames mount into. Direct child of the sidebar root.
  var sectionList: E
  let sectionListEl = ui(r):
    tdiv(ref = sectionList,
         `data-inspector-section-list` = "true",
         display = "flex", flex_direction = "column",
         flex = "1", min_height = "0", min_width = "0",
         overflow_y = "auto", overflow_x = "hidden")

  ownViewResources(sectionListEl)

  # `openSourceForSelection` expands the Source section and asks for it to
  # be brought into view; the scroll is here because only the view knows
  # where the section landed.
  when isDomViewHost(E):
    let revealVm = vm
    var lastReveal = 0
    createRenderEffect proc() =
      let generation = revealVm.inspector.revealSectionRequest.val
      if generation == lastReveal: return
      lastReveal = generation
      {.emit: ["""
        globalThis.__isonimFrameView(""", sectionListEl, """, function () {
          var el = """, sectionListEl, """.querySelector('[data-inspector-section-source]')
            || """, sectionListEl, """.querySelector('[data-inspector-section="source"]');
          if (!el) {
            var heads = """, sectionListEl, """.querySelectorAll('[data-inspector-section-title]');
            for (var i = 0; i < heads.length; i++) {
              if (/^source$/i.test(heads[i].textContent.trim())) {
                el = heads[i];
                break;
              }
            }
          }
          if (el && el.scrollIntoView) {
            el.scrollIntoView({ block: 'nearest' });
          }
        });
      """].}

  # Section search (editor spec "Section catalogue": "A search field at the
  # top of the inspector (⌘F focus) filters sections by name and properties
  # by label — sections without matches collapse; sections with matches open
  # and highlight the matched rows"). The field existed only as a VM signal
  # serving the retired tabbed body; nothing mounted rendered it.
  var searchInput: E
  let searchBar = ui(r):
    tdiv(`data-inspector-search` = "true",
         display = "flex", align_items = "center",
         padding = "6px 12px",
         border_bottom = "1px solid " & borderFaint,
         flex_shrink = "0"):
      input(ref = searchInput,
            `type` = "text",
            `aria-label` = "Search inspector sections",
            placeholder = "Search properties",
            `data-isonim-focus-id` = "section-search",
            `data-inspector-search-input` = "true",
            width = "100%", min_width = "0",
            height = "24px", padding = "0 8px",
            background_color = bgSurface,
            border = "1px solid " & border,
            border_radius = "4px",
            color = textPrimary,
            font_size = sidebarBodyFont,
            font_family = "inherit")
  r.addEventListener(searchInput, "input", proc() =
    vm.inspector.setSectionSearch(r.inputValue(searchInput)))
  # Escape clears an active query (and so restores the sections); with an
  # empty field it is left to whatever else handles Escape.
  r.addEventListener(searchInput, "keydown", proc(ev: auto) =
    mixin preventDefault
    if inspectorSearchKey(ev) != "Escape" or
        vm.inspector.sectionSearch.val.len == 0: return
    when compiles(ev.preventDefault()):
      ev.preventDefault()
    elif defined(js):
      proc prevent(event: typeof(ev)) {.importjs: "#.preventDefault()".}
      prevent(ev)
    r.setInputValue(searchInput, "")
    vm.inspector.setSectionSearch(""))
  createRenderEffect proc() =
    let query = vm.inspector.sectionSearch.val
    if r.inputValue(searchInput) != query:
      r.setInputValue(searchInput, query)

  let panelOwner = getOwner()
  proc mountSection(slug, displayName: string) =
    ## Each section mounts under its own child root, which provides the
    ## section's search registry to every row mounted below it (see
    ## `inspector_search`). The root is disposed with the panel.
    let frame = renderSectionFrame[R, E](r, vm, slug, displayName)
    r.appendChild(sectionList, frame.row)
    let section = inspectorSectionFromAttr(slug)
    let search = createInspectorSectionSearch(proc(): string =
      normalizedSearchQuery(vm.inspector.sectionSearch.val))
    # A section that edits CSS ends with its raw CSS field and Raw CSS
    # toggle (editor spec "Universal Patterns": "Raw CSS toggle — switch to
    # raw CSS text editing for any section"). Its rows mount into a host of
    # their own, which the toggle hides while the section shows raw CSS, and
    # register their wirings with the section's registry so the raw CSS
    # commits through them.
    let editsCss = slug in inspectorRawCssSections
    let cssRows = createInspectorSectionCss()
    var rowsHost = frame.body
    if editsCss:
      rowsHost = ui(r):
        tdiv(`data-inspector-section-rows` = slug,
             display = "flex", flex_direction = "column", min_width = "0")
      r.appendChild(frame.body, rowsHost)
    createRoot proc(dispose: proc()) =
      provide(inspectorSectionSearchContext, search)
      provide(inspectorSectionCssContext, cssRows)
      mountInspectorSectionBody[R, E](r, vm, slug, rowsHost)
      if editsCss:
        mountSectionRawCss[R, E](r, frame.body, rowsHost, vm, cssRows,
          section, slug, displayName)
    let row = frame.row
    var lastQuery = ""
    var lastRowsMatched = false
    createRenderEffect proc() =
      let query = search.query()
      let rowsMatched = search.sectionRowsMatch(query)
      let nameMatched = searchTextMatches(displayName, query) or
        searchTextMatches(slug, query)
      let matched = query.len == 0 or nameMatched or rowsMatched
      # Editor spec "Section catalogue" (Visibility column and the reading
      # of its conditional entries below it): Typography when the element
      # can hold text (with no selection the "when element" conditions are not
      # applied), Selection colours when the selection has a colour,
      # Component properties only for a component instance, State only
      # when the selection has reactive state. An absent section is not
      # brought back by a search.
      let applicable =
        case slug
        of "typography":
          not vm.inspector.hasElement.val or
            canHoldText(vm.inspector.selectedElement.val.tag)
        of "selection-colors":
          collectSelectionColors(vm.inspector.properties.val).len > 0
        of "component-properties":
          isComponentInstance(vm.inspector.selectedElement.val)
        of "state":
          collectReactiveProperties(vm.inspector.properties.val).len > 0
        else: true
      r.setStyle(row, "display",
        if matched and applicable: "flex" else: "none")
      r.setAttribute(row, "data-inspector-search-hidden",
        if matched: "false" else: "true")
      # A section whose ROWS match opens, once per query (and when its rows
      # start matching), through the neutral setter: the user can still
      # collapse it, and clearing the query restores the pre-search state.
      # A section matched by name alone keeps its own open/closed state.
      # An absent section is left as it is: a search that matches its rows
      # does not change whether it is open (editor spec "Section catalogue").
      if applicable and rowsMatched and
          (query != lastQuery or not lastRowsMatched):
        untrack(proc() = vm.inspector.setSectionExpanded(section, true))
      lastQuery = query
      lastRowsMatched = rowsMatched and applicable

  for (slug, displayName) in inspectorPlaceholderSections:
    mountSection(slug, displayName)

  result = ui(r):
    tdiv(class = "editor-inspector",
          `data-test-id` = "property-panel",
          `data-sidebar-content` = "inspector",
          display = "flex", flex_direction = "column",
          # 2026-05-28: default width bumped to 320 (signal default in
          # viewmodels.nim); ``bindRightPanelWidth`` overwrites this
          # static value reactively on first paint. Floor stays at
          # 200 px so the AI inspector rail can still narrow.
          width = "320px", min_width = "240px", max_width = "420px",
          height = "100%",
          position = "relative",
          flex_shrink = "0",
          background_color = bgSidebar,
          border_left = "1px solid " & borderStrong,
          overflow_x = "hidden")

  let sidebarRoot = result

  # Remember the inspector control that takes focus, and give it focus back
  # when a browser-history traversal asks for it (``browser.nim`` stamps the
  # key into the entry the editor leaves, and requests the restore on
  # ``popstate``). Focus that leaves the inspector does not clear the key:
  # leaving is exactly what the history entry has to outlive.
  when isDomViewHost(E):
    let focusVm = vm
    # Through the renderer's listener seam: the listener lives on the
    # sidebar root and goes with it, and the flag keeps a retained callback
    # inert after the inspector is disposed.
    var focusMemoryAlive = true
    r.addEventListener(sidebarRoot, "focusin", proc(ev: Event) =
      if not focusMemoryAlive: return
      let key = inspectorControlKey(cast[Element](ev.target))
      if key.len > 0:
        focusVm.inspector.rememberInspectorFocus(key))
    onCleanup proc() =
      focusMemoryAlive = false
      {.emit: ["if (", sidebarRoot, ".__isonimFocusRestoreDisarm) ",
        sidebarRoot, ".__isonimFocusRestoreDisarm();"].}
    # focusInspectorControl schedules its first attempt with
    # __isonimFrameView(sidebarRoot, ...), whose cancellation is registered on
    # this node; owning it cancels an animation frame still pending when the
    # inspector is disposed.
    ownViewResources(sidebarRoot)

    var lastFocusRestore = untrack(proc(): int =
      focusVm.inspector.focusRestoreRequest.val)
    createRenderEffect proc() =
      let generation = focusVm.inspector.focusRestoreRequest.val
      if generation == lastFocusRestore: return
      lastFocusRestore = generation
      let key = untrack(proc(): string = focusVm.inspector.focusedControlId.val)
      focusInspectorControl(sidebarRoot, key)

  createRenderEffect proc() =
    let story = vm.selectedStory.val
    r.setAttribute(sidebarRoot, "data-inspector-selection-context",
      $(%*[story.group, story.name, $story.kind,
        vm.inspector.selectedElement.val.id, $vm.preview.sourceGeneration.val]))

  # 2026-05-28: left-edge drag-resize handle. Symmetrical with the
  # left sidebar's right-edge handle; drives ``setRightPanelWidth``
  # via the ``window.__isonimEditor.setRightPanelWidth`` exposure in
  # ``browser.nim``. The handle is absolutely-positioned on the inner
  # edge (which is the LEFT edge for the right panel) at z-index 30
  # so it sits above the section-list content. Appended FIRST so
  # downstream tests / consumers find the handle reliably regardless
  # of section-list growth.
  let rightResizeHandle = ui(r):
    tdiv(`data-resize-handle` = "right-panel",
         position = "absolute",
         left = "0", top = "0",
         width = "4px", height = "100%",
         cursor = "col-resize",
         # A touch or pen drag is not handed to the browser's panning.
         touch_action = "none",
         outline = "none",
         background_color = "transparent",
         z_index = "30")
  r.appendChild(sidebarRoot, rightResizeHandle)
  r.installSidebarResizeKeyboard(rightResizeHandle, vm, srsRightPanel)
  # Phase B (2026-05-28): selection header sits above the scrollable
  # section list. Append BEFORE the list so the DOM order matches the
  # visual order (header first, then list).
  r.appendChild(sidebarRoot, selectionHeaderEl)
  r.appendChild(sidebarRoot, searchBar)
  r.appendChild(sidebarRoot, sectionListEl)

  when isDomViewHost(E):
    let handleEl = rightResizeHandle
    let panelEl = sidebarRoot
    let persistVm = vm
    proc persistWidths() = persistVm.persistSidebarWidths()
    let persistJs = persistWidths
    {.emit: ["""
      (function (handle, panel, persist) {
        if (!handle || typeof document === 'undefined' || !document.addEventListener || !handle.addEventListener) return;
        var startX = 0;
        var startW = 0;
        var dragging = false;
        var moved = false;
        // Pointer events with the pointer captured for the whole gesture, so
        // mouse, touch and pen drags all work. Without the capture the moves
        // and the release of a drag that crosses into an iframe (the preview
        // sits right next to both sidebars) are dispatched to the iframe's
        // document, so the width never changes and the drag never ends.
        // With it they target the handle and bubble to this document's
        // listeners. If the handle is detached mid-drag (a mode switch swaps
        // the right sidebar without disposing it) the capture is lost:
        // Chromium fires lostpointercapture at the document, and a later
        // release over the iframe would never reach us, so losing the
        // capture ends the drag, as does any move with no button held.
        // https://w3c.github.io/pointerevents/#pointer-capture
        var pointerId = null;
        function onEnd(e) {
          if (e && e.pointerId !== undefined && pointerId !== null &&
              e.pointerId !== pointerId) return;
          endDrag();
        }
        function endDrag() {
          if (!dragging) return;
          dragging = false;
          pointerId = null;
          document.body.style.cursor = '';
          document.body.style.userSelect = '';
          if (moved) { moved = false; persist(); }
        }
        function startDrag(e) {
          if (e.button !== 0 || e.isPrimary === false) return;
          dragging = true;
          pointerId = e.pointerId;
          if (handle.setPointerCapture) {
            try { handle.setPointerCapture(e.pointerId); } catch (_) {}
          }
          startX = e.clientX;
          // Start from the width the VM holds (mirrored on aria-valuenow),
          // not the box, which includes the 1 px border: starting from the
          // box made every drag, however small, add 1 px.
          var held = parseInt(handle.getAttribute('aria-valuenow'), 10);
          startW = isFinite(held) ? held : panel.getBoundingClientRect().width;
          moved = false;
          document.body.style.cursor = 'col-resize';
          document.body.style.userSelect = 'none';
          if (e.preventDefault) e.preventDefault();
        }
        function moveDrag(e) {
          if (!dragging || e.pointerId !== pointerId) return;
          if (e.buttons === 0) { endDrag(); return; }
          // Right panel grows when the cursor moves LEFT (delta < 0
          // means user wants a wider panel). Hence subtract.
          var delta = startX - e.clientX;
          var w = Math.max(240, Math.min(420, Math.round(startW + delta)));
          moved = true;
          // Storage is written once, on release (``persist``), not per move.
          if (window.__isonimEditor &&
              window.__isonimEditor.setRightPanelWidth) {
            window.__isonimEditor.setRightPanelWidth(w, { persist: false });
          }
        }
        handle.addEventListener('pointerdown', startDrag);
        document.addEventListener('pointermove', moveDrag);
        document.addEventListener('pointerup', onEnd);
        document.addEventListener('pointercancel', onEnd);
        document.addEventListener('lostpointercapture', onEnd);
        handle.__isonimResizeCleanup = function () {
          endDrag();
          handle.removeEventListener('pointerdown', startDrag);
          document.removeEventListener('pointermove', moveDrag);
          document.removeEventListener('pointerup', onEnd);
          document.removeEventListener('pointercancel', onEnd);
          document.removeEventListener('lostpointercapture', onEnd);
        };
      })(""", handleEl, """, """, panelEl, """, """, persistJs, """);
    """].}

    onCleanup proc() =
      {.emit: ["if (", handleEl, ".__isonimResizeCleanup) ", handleEl, ".__isonimResizeCleanup();"].}

  # Phase C (2026-05-28): hydrate the inspector's expanded-section
  # set from ``localStorage`` BEFORE the first reactive paint so the
  # default-vs-restored state lands on the inspector frames in a
  # single pass (no flash of the default four). The hydration is a
  # no-op on native (the native build still uses the
  # ``createInspectorVM`` default), so the call is unconditional.
  hydrateInspectorExpansionFromStorage(vm)

  # Phase C reactive write-back: every change to
  # ``expandedSections`` (whether from header click, programmatic
  # toggle, hydration, or ``collapseAllSections``) is serialized to
  # ``localStorage["isonim:inspector:expanded"]``. The shim runs
  # only on JS targets; the native build still owns the
  # signal-write side but skips the storage emit.
  when isDomViewHost(E):
    createRenderEffect proc() =
      let payload = serializeExpandedSections(vm.inspector.expandedSections.val)
      try: nondet.storageSet("isonim:inspector:expanded", payload)
      except: discard # Preserve optional preferences even for native JS storage errors.

  r.bindRightPanelWidth(result, rightResizeHandle, vm)

proc renderCommandPalette[R, E](r: R; vm: EditorVM): E =
  var listNode: E
  var searchInput: E
  var diagnosticNode: E
  result = ui(r):
    tdiv(`data-editor-command-palette` = "true",
          role = "dialog",
          `aria-modal` = "true",
          `aria-label` = "Editor command palette",
          position = "fixed", inset = "0", z_index = "50",
          display = "none", align_items = "flex-start",
          justify_content = "center",
          padding_top = "80px",
          background_color = "rgba(0, 0, 0, 0.5)"):
      tdiv(width = "520px", max_width = "calc(100vw - 32px)",
            border = "1px solid " & borderStrong,
            border_radius = "8px",
            background_color = bgSidebar,
            box_shadow = "0 24px 80px rgba(0, 0, 0, 0.42)",
            overflow = "hidden"):
        input(ref = searchInput,
              class = "editor-input",
              height = "42px", width = "100%",
              background_color = bgSurface,
              border = "0",
              border_bottom = "1px solid " & border,
              padding = "0 14px",
              font_size = "13px",
              color = textPrimary,
              outline = "none",
              `aria-label` = "Search editor commands",
              `aria-controls` = "isonim-command-palette-list",
              placeholder = "Search commands")
        tdiv(ref = diagnosticNode,
              id = "isonim-command-palette-diagnostic",
              role = "status",
              `aria-live` = "polite",
              min_height = "18px",
              padding = "6px 10px 0 10px",
              font_size = sidebarCaptionFont,
              color = textDim):
          text "Use arrow keys to choose a command."
        tdiv(ref = listNode,
              id = "isonim-command-palette-list",
              role = "listbox",
              `aria-label` = "Editor commands",
              display = "flex", flex_direction = "column",
              max_height = "420px", overflow_y = "auto",
              padding = "6px"):
          discard

  let paletteRoot = result
  ownViewResources(paletteRoot)
  when isDomViewHost(E):
    {.emit: ["""
      (function () {
        const root = """, paletteRoot, """;
        const input = """, searchInput, """;
        const list = """, listNode, """;
        const diagnostic = """, diagnosticNode, """;
        if (!root || root.__isonimPaletteReady) return;
        root.__isonimPaletteReady = true;
        root.__isonimActiveIndex = 0;

        const options = () => Array.from(
          root.querySelectorAll('[data-editor-command-option="true"]')
        );
        const writeDiagnostic = (message) => {
          if (diagnostic) diagnostic.textContent = message || '';
        };
        const setActive = (index, focusOption) => {
          const items = options();
          if (!items.length) {
            root.__isonimActiveIndex = 0;
            if (input) input.removeAttribute('aria-activedescendant');
            return;
          }
          const next = Math.max(0, Math.min(items.length - 1, index));
          root.__isonimActiveIndex = next;
          items.forEach((item, i) => {
            const active = i === next;
            item.setAttribute('tabindex', active ? '0' : '-1');
            item.setAttribute('aria-selected', active ? 'true' : 'false');
          });
          const active = items[next];
          if (input && active.id) {
            input.setAttribute('aria-activedescendant', active.id);
          }
          writeDiagnostic(active.getAttribute('data-command-diagnostic') || 'Ready');
          if (focusOption && active.focus) active.focus({ preventScroll: true });
          if (active.scrollIntoView) active.scrollIntoView({ block: 'nearest' });
        };
        const move = (delta, focusOption) => {
          const items = options();
          if (!items.length) return;
          setActive((root.__isonimActiveIndex || 0) + delta, focusOption);
        };
        const activate = () => {
          const items = options();
          const active = items[root.__isonimActiveIndex || 0];
          if (!active) return;
          if (active.getAttribute('aria-disabled') === 'true') {
            writeDiagnostic(active.getAttribute('data-command-diagnostic') || 'Command unavailable.');
            return;
          }
          active.click();
        };
        const firstFocusable = () => input;
        const lastFocusable = () => options()[root.__isonimActiveIndex || 0] || input;
        const restoreReturnFocus = () => {
          const target = root.__isonimReturnFocus;
          if (target && target.focus) {
            globalThis.__isonimDeferView(root, () => { if (target.isConnected) target.focus({ preventScroll: true }); }, 0);
            globalThis.__isonimDeferView(root, () => { if (target.isConnected) target.focus({ preventScroll: true }); }, 25);
          }
        };
        root.__isonimPaletteReset = () => setActive(0, false);
        root.addEventListener('focusin', (event) => {
          const item = event.target && event.target.closest
            ? event.target.closest('[data-editor-command-option="true"]')
            : null;
          if (!item) return;
          const index = options().indexOf(item);
          if (index >= 0) setActive(index, false);
        });
        root.addEventListener('keydown', (event) => {
          if (root.getAttribute('aria-hidden') === 'true') return;
          const key = event.key;
          if (key === 'ArrowDown') {
            event.preventDefault();
            move(1, event.target !== input);
          } else if (key === 'ArrowUp') {
            event.preventDefault();
            move(-1, event.target !== input);
          } else if (key === 'Home') {
            event.preventDefault();
            setActive(0, event.target !== input);
          } else if (key === 'End') {
            event.preventDefault();
            setActive(options().length - 1, event.target !== input);
          } else if (key === 'Enter' ||
              ((key === ' ' || key === 'Space' || key === 'Spacebar') && event.target !== input)) {
            event.preventDefault();
            activate();
          } else if (key === 'Escape') {
            event.preventDefault();
            const close = new CustomEvent('isonim-command-palette-close', { bubbles: true });
            root.dispatchEvent(close);
            restoreReturnFocus();
          } else if (key === 'Tab') {
            const first = firstFocusable();
            const last = lastFocusable();
            if (!first || !last) return;
            if (event.shiftKey && document.activeElement === first) {
              event.preventDefault();
              last.focus({ preventScroll: true });
            } else if (!event.shiftKey && document.activeElement === last) {
              event.preventDefault();
              first.focus({ preventScroll: true });
            }
          }
        });
      })();
    """].}
  r.addEventListener(paletteRoot, "isonim-command-palette-close", proc() =
    vm.closeCommandPalette())

  proc bindPaletteItem(item: E; commandKind: EditorCommandKind) =
    let activate = proc() =
      let state = vm.evaluateCommand(commandKind)
      if state.status == ecsDisabled:
        let failed = vm.runEditorCommand(commandKind)
        if failed.diagnostic.len > 0:
          r.setTextContent(diagnosticNode, failed.diagnostic)
      else:
        discard vm.runEditorCommand(commandKind)
        vm.closeCommandPalette()
    r.addEventListener(item, "click", activate)

  createRenderEffect proc() =
    let open = vm.commandPaletteOpen.val
    r.setStyle(paletteRoot, "display", if open: "flex" else: "none")
    r.setAttribute(paletteRoot, "aria-hidden", if open: "false" else: "true")
    r.clearChildren(listNode)
    if not open:
      when isDomViewHost(E):
        {.emit: ["""
          (function () {
            const root = """, paletteRoot, """;
            if (!root || !root.__isonimWasOpen) return;
            root.__isonimWasOpen = false;
            const target = root.__isonimReturnFocus;
            root.__isonimReturnFocus = null;
            if (target && target.focus) {
              globalThis.__isonimDeferView(root, () => { if (target.isConnected) target.focus({ preventScroll: true }); }, 0);
              globalThis.__isonimDeferView(root, () => { if (target.isConnected) target.focus({ preventScroll: true }); }, 25);
            }
          })();
        """].}
      return
    r.setTextContent(diagnosticNode, "Use arrow keys to choose a command.")
    var index = 0
    for entry in vm.commandPaletteEntries():
      let disabled = entry.status == ecsDisabled
      let label = entry.label
      let command = entry.kind
      let section = entry.section
      let shortcut = entry.shortcut
      let status = $entry.status
      let diagnostic =
        if entry.diagnostic.len > 0: entry.diagnostic else: "Ready"
      let itemId = "isonim-command-palette-option-" & $index
      let diagnosticId = itemId & "-diagnostic"
      let item = ui(r):
        tdiv(id = itemId,
              `data-editor-command-option` = "true",
              `data-command-kind` = $command,
              `data-command-status` = status,
              `data-command-diagnostic` = diagnostic,
              role = "option", tabindex = (if index == 0: "0" else: "-1"),
              `aria-label` = label & " command, " & diagnostic,
              `aria-describedby` = diagnosticId,
              `aria-disabled` = (if disabled: "true" else: "false"),
              `aria-selected` = (if index == 0: "true" else: "false"),
              display = "grid",
              `grid-template-columns` = "minmax(0, 1fr) auto",
              gap = "10px", align_items = "center",
              padding = "8px 10px",
              border_radius = "6px",
              cursor = (if disabled: "not-allowed" else: "pointer"),
              opacity = (if disabled: "var(--isonim-disabled-opacity, 0.56)" else: "1"),
              color = textPrimary,
              outline = "none"):
          tdiv(display = "flex", flex_direction = "column",
                min_width = "0", gap = "2px"):
            span(font_size = "12px", font_weight = "700",
                  overflow = "hidden", text_overflow = "ellipsis",
                  white_space = "nowrap"):
              text label
            span(font_size = sidebarCaptionFont, color = textDim,
                  overflow = "hidden", text_overflow = "ellipsis",
                  white_space = "nowrap",
                  id = diagnosticId):
              text section & " - " & diagnostic
          span(font_size = sidebarIconFont, color = textMuted,
                font_family = "monospace", white_space = "nowrap"):
            text shortcut
      bindPaletteItem(item, command)
      r.appendChild(listNode, item)
      inc index
    when isDomViewHost(E):
      if open:
        {.emit: ["""
          (function () {
            const root = """, paletteRoot, """;
            const input = """, searchInput, """;
            if (root && !root.__isonimWasOpen) {
              const active = document.activeElement;
              root.__isonimReturnFocus = active && !root.contains(active) ? active : root.__isonimReturnFocus;
              root.__isonimWasOpen = true;
            }
            if (root && root.__isonimPaletteReset) root.__isonimPaletteReset();
            if (input && document.activeElement !== input) {
              globalThis.__isonimDeferView(root, () => input.focus({ preventScroll: true }), 0);
            }
          })();
        """].}

proc renderTelemetryOverlay[R, E](r: R; vm: EditorVM): E =
  var budgetsNode: E
  var eventsNode: E
  result = ui(r):
    tdiv(`data-editor-telemetry-overlay` = "true",
          role = "status",
          `aria-label` = "Editor performance telemetry",
          position = "fixed", right = "10px", bottom = "34px",
          z_index = "40", width = "320px",
          display = "none", flex_direction = "column", gap = "6px",
          padding = "10px",
          border = "1px solid " & borderStrong,
          border_radius = "8px",
          background_color = bgToolbar,
          color = textSecondary,
          font_size = sidebarCaptionFont,
          box_shadow = "0 16px 48px rgba(0, 0, 0, 0.32)"):
      tdiv(display = "flex", align_items = "center",
            justify_content = "space-between", gap = "8px"):
        span(font_weight = "800", color = textPrimary,
              text_transform = "uppercase"):
          text "Telemetry"
        span(color = textDim):
          text "dev"
      tdiv(ref = budgetsNode,
            display = "grid",
            `grid-template-columns` = "1fr auto",
            gap = "3px 8px"):
        discard
      tdiv(ref = eventsNode,
            display = "flex", flex_direction = "column", gap = "2px",
            max_height = "120px", overflow_y = "auto"):
        discard

  let overlayRoot = result
  r.setStyle(overlayRoot, "pointer-events", "none")
  createRenderEffect proc() =
    let visible = vm.telemetryOverlayVisible.val
    r.setStyle(overlayRoot, "display", if visible: "flex" else: "none")
    r.setAttribute(overlayRoot, "aria-hidden", if visible: "false" else: "true")
    r.clearChildren(budgetsNode)
    for budget in vm.performanceBudgets.val:
      let budgetKind = $budget.kind
      let budgetMax = $budget.maxMs
      let budgetLabel = budget.label
      let label = ui(r):
        span(`data-performance-budget-kind` = budgetKind,
              `data-performance-budget-ms` = budgetMax,
              color = textMuted):
          text budgetLabel
      let value = ui(r):
        span(color = textSecondary, font_family = "monospace"):
          text budgetMax & "ms"
      r.appendChild(budgetsNode, label)
      r.appendChild(budgetsNode, value)

    r.clearChildren(eventsNode)
    for event in vm.telemetryEvents.val:
      let eventName = event.name
      let eventDuration = $event.durationMs
      let eventWithinBudget = event.withinBudget
      let eventDetail = event.detail
      let item = ui(r):
        tdiv(`data-editor-telemetry-event` = eventName,
              `data-editor-telemetry-detail` = eventDetail,
              display = "grid",
              `grid-template-columns` = "minmax(0, 1fr) auto",
              gap = "8px",
              color = (if eventWithinBudget: textMuted else: "var(--isonim-error, #BE302A)")):
          span(overflow = "hidden", text_overflow = "ellipsis",
                white_space = "nowrap"):
            text eventName
          span(font_family = "monospace"):
            text eventDuration & "ms"
      r.appendChild(eventsNode, item)

proc renderEditorTitleBar[R, E](r: R; vm: EditorVM): E =
  ## Slim header bar above the shell row. Carries the product name (and
  ## the currently-loaded project) so the editor reads as a real tool
  ## rather than a frameless canvas. The header sits above the M57 edge
  ## strips and the sidebar.
  result = ui(r):
    tdiv(display = "flex", align_items = "center",
          gap = "12px",
          height = "36px", min_height = "36px",
          padding = "0 14px",
          background_color = bgSidebar,
          border_bottom = "1px solid " & border):
      tdiv(display = "flex", align_items = "center", gap = "8px"):
        tdiv(width = "20px", height = "20px",
              border_radius = "6px",
              background_color = "var(--isonim-accent-button, #ECC930)")
        span(font_size = "13px", font_weight = "600",
              color = textPrimary, letter_spacing = "-0.005em"):
          text editorProductName
        span(font_size = "11px", color = textMuted):
          text "IsoNim Examples"
      tdiv(flex = "1")
      span(font_size = "11px", color = textDim, font_family = "monospace"):
        text "v" & editorVersion

proc requestBrowserFullScreen*() =
  ## PSZ-M2 (open decision D2): ask the browser for its own full screen on the
  ## document. This is the one place that touches the browser's full-screen API.
  ## It is not in the story URL, and the browser's own Escape leaves it. Without
  ## a DOM (native tests) it does nothing.
  when defined(js):
    {.emit: ["""
      (function () {
        const root = document.documentElement;
        if (!root || !root.requestFullscreen || document.fullscreenElement) return;
        const pending = root.requestFullscreen();
        if (pending && pending.catch) pending.catch(function () {});
      })();
    """].}

proc focusPreviewNode*[E](node: E) =
  ## PSZ-M2: move keyboard focus to ``node`` after the current effect has applied
  ## its display change. The focus is deferred, because a node that was hidden a
  ## moment ago takes focus only once it is displayed.
  when isDomViewHost(E):
    # The deferred focus is a scheduled callback; page_preview owns the nondet
    # timer seam it goes through.
    previewFocusLater(node)
  else:
    discard

proc chromeGlyphButton[R, E](r: R; label, glyph: string;
    action: proc() {.closure.}): E =
  ## A glyph control of the chrome bar. The flow controls and the PSZ-M1 preview
  ## zoom cluster share it, so their hit area, type and icon style agree.
  result = ui(r):
    button(`type` = "button", tabindex = "0", `aria-label` = label,
         title = label, min_width = "24px", min_height = "24px",
         display = "inline-flex", align_items = "center",
         justify_content = "center", color = textPrimary,
         border = "0", background_color = "transparent",
         padding = "2px", border_radius = "4px", cursor = "pointer"):
      text glyph
  r.makeButton(result, label)
  r.addEventListener(result, "click", action)

proc chromeIconButtonParts[R, E](r: R; label, iconName, svg: string;
    action: proc() {.closure.}): tuple[button, icon: E] =
  ## ``chromeGlyphButton`` with a CodeTracer icon on its face: same hit area
  ## and colour, the icon in a 16 px host (``icon``) so a toggle can repaint
  ## it.
  var host: E
  let button = ui(r):
    button(`type` = "button", tabindex = "0", `aria-label` = label,
         title = label, min_width = "24px", min_height = "24px",
         display = "inline-flex", align_items = "center",
         justify_content = "center", color = textPrimary,
         border = "0", background_color = "transparent",
         padding = "2px", border_radius = "4px", cursor = "pointer"):
      span(ref = host, `aria-hidden` = "true",
           display = "inline-flex", width = "16px", height = "16px",
           flex_shrink = "0")
  r.paintCtIconNamed(host, iconName, svg)
  r.makeButton(button, label)
  r.addEventListener(button, "click", action)
  (button, host)

proc chromeIconButton[R, E](r: R; label, iconName, svg: string;
    action: proc() {.closure.}): E =
  chromeIconButtonParts[R, E](r, label, iconName, svg, action).button

proc renderFlowControls[R, E](r: R; vm: EditorVM): E =
  ## Playback and navigation have one owner in the shared chrome bar.
  ## They operate on the same selection/zoom reducers as canvas gestures.
  let group = ui(r):
    tdiv(`data-flow-controls` = "true", display = "inline-flex",
         align_items = "center", gap = "4px", flex_shrink = "0")
  proc control(label, glyph: string; action: proc() {.closure.}): E =
    chromeGlyphButton[R, E](r, label, glyph, action)
  # Play enters step-through playback at the current step (its story is
  # selected); pressed while playing it pauses there.
  # The playback buttons are hidden when the workspace provides no flow
  # steps; zoom and Fit stay.
  let playback = ui(r):
    span(`data-flow-playback` = "true", display = "inline-flex",
         align_items = "center", gap = "4px")
  r.appendChild(group, playback)
  let (playButton, playIcon) = chromeIconButtonParts[R, E](r, "Play flow",
    "ctUiPlay", ctUiPlay, proc() = vm.toggleFlowPlayback())
  r.appendChild(playback, playButton)
  r.appendChild(playback, chromeIconButton[R, E](r, "Stop flow", "ctUiStop", ctUiStop,
    proc() = discard vm.stopFlow()))
  r.appendChild(playback, chromeIconButton[R, E](r, "Previous flow step",
    "ctUiChevronLeft", ctUiChevronLeft, proc() = discard vm.prevFlowStep()))
  r.appendChild(playback, chromeIconButton[R, E](r, "Next flow step",
    "ctUiChevronRight", ctUiChevronRight, proc() = discard vm.nextFlowStep()))
  # Zoom and Fit are carried out by the mounted storyboard canvas, which
  # knows its laid-out size (zoom is about its centre) and its content
  # (Fit fits the flow headers and cards).
  let zoomOut = chromeIconButton[R, E](r, "Zoom storyboard out", "ctUiMinusSm", ctUiMinusSm,
    proc() = vm.storyboard.requestStoryboard(sckZoomOut))
  r.appendChild(group, zoomOut)
  let zoomLevel = ui(r):
    span(`data-storyboard-zoom-level` = "true", min_width = "34px",
         text_align = "center", font_size = "11px", color = textSecondary):
      text "100%"
  r.appendChild(group, zoomLevel)
  let zoomIn = chromeIconButton[R, E](r, "Zoom storyboard in", "ctUiPlusSm", ctUiPlusSm,
    proc() = vm.storyboard.requestStoryboard(sckZoomIn))
  r.appendChild(group, zoomIn)
  r.appendChild(group, control("Fit storyboard", "Fit", proc() =
    vm.storyboard.requestStoryboard(sckFit)))
  createRenderEffect proc() =
    let playing = vm.flowPlayer.playState.val == psPlaying
    r.setAttribute(playButton, "aria-label", if playing: "Pause flow" else: "Play flow")
    r.setAttribute(playButton, "aria-pressed", if playing: "true" else: "false")
    if playing: r.paintCtIcon(playIcon, ctUiPause)
    else: r.paintCtIcon(playIcon, ctUiPlay)
    r.setStyle(playback, "display",
      if vm.flowPlayer.totalSteps.val > 0: "inline-flex" else: "none")
    let shown = vm.activeView.val == evStoryboard and
      vm.surfaceSig.val == sPreview
    r.setStyle(group, "display", if shown: "inline-flex" else: "none")
    # Lets the chrome row compact sooner while this group takes its room
    # (browser.nim's ``data-flow-controls-shown`` container rules).
    r.setAttribute(group, "data-flow-controls-shown",
      if shown: "true" else: "false")
  createRenderEffect proc() =
    let zoom = vm.storyboard.zoom.val
    r.setTextContent(zoomLevel, percentLabel(zoom))
    r.setAttribute(zoomOut, "aria-disabled",
      if zoom <= storyboardMinZoom: "true" else: "false")
    r.setAttribute(zoomIn, "aria-disabled",
      if zoom >= storyboardMaxZoom: "true" else: "false")
  group

proc renderPreviewZoomCluster[R, E](r: R; vm: EditorVM): E =
  ## PSZ-M1: the preview zoom cluster, beside the viewport strip. ``Fit`` and
  ## ``100%`` pick the mode; ``−`` / readout / ``+`` step through the fixed
  ## levels in ``previewZoomSteps``. The cluster shows only where the zoom
  ## applies: the page preview on every backend (PSZ-M3). The storyboard keeps
  ## its own cluster in the flow controls, and the component and foundations
  ## views have no zoom yet (spec open decision D4).
  # The trough and the pill metrics match the viewport strip beside it (the
  # ChoiceGroup trough ``cgGroupBg`` #22232e, 22 px pills, 4 px radius, 500
  # weight, 600 when pressed), so the cluster reads as part of the same row.
  let group = ui(r):
    tdiv(`data-preview-zoom-cluster` = "true",
         `data-toolbar-cluster` = "zoom",
         `data-preview-edge-group` = "zoom",
         display = "none", align_items = "center",
         gap = "4px", flex_shrink = "0",
         transition = "opacity 0.15s",
         # The cluster is an ordinary item of the chrome bar's row: it is not
         # pinned over the row (PSZ-M3 had it sticky at the trailing edge), so
         # it never covers the viewport strip or any other control. When the
         # row does not fit, the row scrolls, as for every other control.
         # Design call (2026-12): two troughs, "Fit" on its own and
         # "− 100% +" together; the middle readout is the 100% button.
         background_color = "transparent", padding = "0")
  proc trough(kind: string): E =
    result = ui(r):
      tdiv(`data-preview-zoom-trough` = kind,
           display = "inline-flex", align_items = "center", gap = "4px",
           background_color = bgSurface, border = "1px solid " & border,
           border_radius = "6px", padding = "2px")
  let fitTrough = trough("fit")
  let stepTrough = trough("step")
  r.appendChild(group, fitTrough)
  r.appendChild(group, stepTrough)
  proc textControl(label, glyph: string; action: proc() {.closure.}): E =
    result = ui(r):
      button(`type` = "button", tabindex = "0", `aria-label` = label,
           title = label, min_height = "22px", min_width = "30px",
           display = "inline-flex", align_items = "center",
           justify_content = "center", padding = "2px 10px",
           font_size = "11px", font_weight = "500", line_height = "1",
           font_family = "inherit", color = textSecondary,
           background_color = "transparent",
           border = "1px solid transparent", border_radius = "4px",
           cursor = "pointer", user_select = "none"):
        text glyph
    r.makeButton(result, label)
    r.addEventListener(result, "click", action)
  let fitButton = textControl("Fit preview to the area", "Fit",
    proc() = vm.setPreviewZoomFit())
  r.appendChild(fitTrough, fitButton)
  let zoomOutButton = chromeIconButton[R, E](r, "Zoom preview out",
    "ctUiMinusSm", ctUiMinusSm, proc() = vm.stepPreviewZoomBy(-1))
  r.appendChild(stepTrough, zoomOutButton)
  # The readout and the "100%" button are one element: it shows the current
  # scale and a press sets the preview to 100 % (filled while it is).
  let readout = textControl("Show preview at 100%", "100%",
    proc() = vm.setPreviewZoomLevel(1.0))
  let actualButton = readout
  r.setAttribute(readout, "data-preview-zoom-actual", "true")
  r.setAttribute(readout, "data-preview-zoom-level", "true")
  r.setStyle(readout, "min-width", "48px")
  r.setStyle(readout, "padding", "2px 6px")
  r.setStyle(readout, "font-variant-numeric", "tabular-nums")
  r.appendChild(stepTrough, readout)
  let zoomInButton = chromeIconButton[R, E](r, "Zoom preview in",
    "ctUiPlusSm", ctUiPlusSm, proc() = vm.stepPreviewZoomBy(1))
  r.appendChild(stepTrough, zoomInButton)
  # PSZ-M2: the two controls only full screen adds. Hidden in the chrome bar;
  # shown when the cluster floats (the effect below). The browser request is
  # open decision D2: a press asks the browser for its own full screen.
  let browserFullScreenButton = chromeIconButton[R, E](r,
    "Request browser full screen", "ctExtArrowsExpand", ctExtArrowsExpand,
    proc() = requestBrowserFullScreen())
  let leaveFullScreenButton = chromeIconButton[R, E](r,
    "Leave full screen", "ctUiCloseSm", ctUiCloseSm, proc() = vm.setPreviewFullScreen(false))
  r.appendChild(stepTrough, browserFullScreenButton)
  r.appendChild(stepTrough, leaveFullScreenButton)
  r.setStyle(browserFullScreenButton, "display", "none")
  r.setStyle(leaveFullScreenButton, "display", "none")
  # The glyph buttons keep the shared chrome-glyph width but take the 22 px
  # pill height of their neighbours. Without an explicit height their 14 px
  # glyph line box made them 25 px tall and the trough 29 px, against the
  # viewport strip's 26 px.
  # ``min-height`` too: chromeGlyphButton declares a 24 px floor that would
  # otherwise win over ``height``.
  for glyph in [zoomOutButton, zoomInButton, browserFullScreenButton,
      leaveFullScreenButton]:
    r.setStyle(glyph, "min-height", "22px")
    r.setStyle(glyph, "height", "22px")

  createRenderEffect proc() =
    let viewport = vm.viewport.val
    let zoom = vm.previewZoom.val
    let area = vm.previewArea.val
    # PSZ-M3: the readout is the scale of the frame, which for a cell viewport
    # is its grid in pixels, not the cell count.
    let (frameW, frameH) = previewFrameSize(viewport, vm.previewCellWidth.val)
    let scale = previewScale(zoom, frameW, frameH, area)
    let fixedFullSize = zoom.mode == pzmFixed and zoom.level == 1.0
    r.setTextContent(readout, percentLabel(scale))
    # Design call (2026-12): like every chrome-bar active state, the pressed
    # mode has no fill; only its label takes the accent. One weight, so the
    # label does not shift when it is pressed.
    let fitPressed = zoom.mode == pzmFit
    r.setAttribute(fitButton, "aria-pressed",
      if fitPressed: "true" else: "false")
    r.setStyle(fitButton, "background-color", "transparent")
    r.setStyle(fitButton, "color",
      if fitPressed: accentHot else: textSecondary)
    r.setStyle(fitButton, "font-weight", "500")
    r.setAttribute(fitButton, "data-preview-zoom-mode",
      if fitPressed: "fit" else: "fixed")
    r.setAttribute(actualButton, "aria-pressed",
      if fixedFullSize: "true" else: "false")
    r.setStyle(actualButton, "background-color", "transparent")
    r.setStyle(actualButton, "color",
      if fixedFullSize: accentHot else: textSecondary)
    r.setStyle(actualButton, "font-weight", "500")
    r.setAttribute(zoomOutButton, "aria-disabled",
      if scale <= previewZoomSteps[0] + 1e-9: "true" else: "false")
    r.setAttribute(zoomInButton, "aria-disabled",
      if scale >= previewZoomSteps[^1] - 1e-9: "true" else: "false")
    # PSZ-M3: the page preview on every backend (web and streamed).
    let shown = vm.activeView.val == evPagePreview and
      vm.surfaceSig.val == sPreview
    r.setStyle(group, "display", if shown: "inline-flex" else: "none")
    # Lets the chrome row compact sooner while the cluster (and the Full
    # screen button shown with it) takes its room: browser.nim's
    # ``data-preview-zoom-shown`` container rules.
    r.setAttribute(group, "data-preview-zoom-shown",
      if shown: "true" else: "false")
    # PSZ-M2: in full screen the cluster floats in the corner and is see-through
    # until the pointer is in the reveal zone or focus is inside it. Keyboard
    # focus still reaches it while it is transparent (pointer-events do not
    # affect focus), and focusing it reveals it (the shell's focusin listener).
    let fullScreen = vm.previewFullScreenActive()
    let revealed = vm.previewControlsRevealed.val
    r.setStyle(browserFullScreenButton, "display",
      if fullScreen: "inline-flex" else: "none")
    r.setStyle(leaveFullScreenButton, "display",
      if fullScreen: "inline-flex" else: "none")
    for t in [fitTrough, stepTrough]:
      r.setStyle(t, "box-shadow",
        if fullScreen: "0 8px 24px rgba(0,0,0,0.45)" else: "none")
    r.setStyle(group, "opacity",
      if fullScreen and not revealed: "0" else: "1")
    r.setStyle(group, "pointer-events",
      if fullScreen and not revealed: "none" else: "auto")
  group

proc workspaceSettingIconSvg(name: string): string =
  ## Canonical crisp 16x16 stroke SVGs for common workspace-wide top-bar knobs
  ## (light/dark theme icons, language globe, multi-theme palette, sliders).
  case name.toLowerAscii
  of "moon":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M13.2 9.9A5.5 5.5 0 0 1 6.1 2.8a5.6 5.6 0 1 0 7.1 7.1Z"/></svg>"""
  of "sun":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="3"/><path d="M8 1.5v1.6M8 12.9v1.6M1.5 8h1.6M12.9 8h1.6M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1"/></svg>"""
  of "globe":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><path d="M2 8h12M8 2a9.2 9.2 0 0 1 0 12M8 2a9.2 9.2 0 0 0 0 12"/></svg>"""
  of "palette":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2a6 6 0 1 0 0 12c.9 0 1.4-.5 1.4-1.2 0-.4-.1-.7-.3-1-.2-.3-.3-.6-.3-1 0-.7.5-1.2 1.2-1.2h1.4A2.6 2.6 0 0 0 14 7c0-2.8-2.7-5-6-5Z"/><circle cx="5.5" cy="7" r=".7" fill="currentColor"/><circle cx="7.5" cy="4.8" r=".7" fill="currentColor"/><circle cx="10.5" cy="5.5" r=".7" fill="currentColor"/></svg>"""
  of "sliders":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"><path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11"/><circle cx="5.5" cy="4.5" r="1.4" fill="currentColor"/><circle cx="10.5" cy="8" r="1.4" fill="currentColor"/><circle cx="6.5" cy="11.5" r="1.4" fill="currentColor"/></svg>"""
  else:
    ""

proc setWorkspaceIconHtml[E](node: E; svg: string) =
  when isDomViewHost(E):
    let s = cstring(svg)
    {.emit: ["if (", node, ") { ", node, ".innerHTML = ", s, "; }"].}
  else:
    discard node
    discard svg

proc effectiveWorkspaceControlKind(sp: WorkspaceSettingSpec): WorkspaceSettingControlKind =
  if sp.controlKind != wskAuto:
    return sp.controlKind
  if sp.options.len > 2:
    return wskDropdown
  for opt in sp.options:
    if opt.icon.len > 0:
      return wskIconToggle
  wskSegmented

proc renderWorkspaceSettingsCluster[R, E](r: R; vm: EditorVM): E =
  ## Project-defined workspace-wide setting pickers rendered in the central
  ## top-bar area beside the screen-size strip. Follows IsoNim workspace
  ## control guidelines:
  ##   - 2 choices with icons (e.g. Dark/Light Moon & Sun): compact icon toggle
  ##   - 2 choices without icons: compact segmented pills
  ##   - >2 choices or `wskDropdown` (e.g. multi-theme, language): labeled
  ##     dropdown picker with live search filter
  let cluster = ui(r):
    tdiv(`data-toolbar-cluster` = "workspace-settings",
         `data-workspace-settings-cluster` = "true",
         display = "none", align_items = "center",
         gap = "8px", flex_shrink = "0")

  let capturedVm = vm
  var disposeInner: proc() = nil

  createRenderEffect proc() =
    let specs = capturedVm.workspaceSettingSpecs.val
    if disposeInner != nil:
      disposeInner()
      disposeInner = nil
    r.clearChildren(cluster)
    if specs.len == 0:
      r.setStyle(cluster, "display", "none")
      return
    r.setStyle(cluster, "display", "inline-flex")

    let sep = ui(r):
      tdiv(width = "1px", height = "16px",
           background_color = border, flex_shrink = "0")
    r.appendChild(cluster, sep)

    createDetachedRoot(proc(dispose: proc()) =
      disposeInner = dispose
      for specIdx in 0 ..< specs.len:
        closureScope:
          let sp = specs[specIdx]
          let kind = effectiveWorkspaceControlKind(sp)
          let curVal = capturedVm.workspaceSettingValues.value.getOrDefault(
            sp.key, sp.defaultValue)

          var itemWrap: E
          discard ui(r):
            tdiv(ref = itemWrap,
                 `data-workspace-setting` = sp.key,
                 `data-workspace-setting-kind` = $kind,
                 display = "inline-flex", align_items = "center",
                 gap = "4px", flex_shrink = "0", position = "relative")
          r.appendChild(cluster, itemWrap)

          if kind == wskCustom and sp.customControlMount != nil:
            when isDomViewHost(E):
              let mountHost = cast[WorkspaceCustomControlHost](itemWrap)
              sp.customControlMount(
                mountHost,
                proc(): string =
                  capturedVm.workspaceSettingValues.val.getOrDefault(sp.key, sp.defaultValue),
                proc(nextVal: string) =
                  capturedVm.setWorkspaceSetting(sp.key, nextVal))
          elif kind == wskIconToggle:
            # Compact iconic toggle trough (e.g. Moon | Sun for Dark / Light).
            var trough: E
            discard ui(r):
              tdiv(ref = trough,
                   role = "group",
                   `aria-label` = sp.label,
                   display = "inline-flex", align_items = "center",
                   gap = "1px",
                   background_color = bgSurface,
                   border = "1px solid " & border,
                   border_radius = "6px", padding = "1px 2px")
            r.appendChild(itemWrap, trough)
            var btnNodes: seq[tuple[val: string, el: E]] = @[]
            for optIdx in 0 ..< sp.options.len:
              closureScope:
                let optVal = sp.options[optIdx].value
                let optLbl = sp.options[optIdx].label
                let svg = workspaceSettingIconSvg(sp.options[optIdx].icon)
                var btn: E
                discard ui(r):
                  tdiv(ref = btn,
                       role = "button", tabindex = "0",
                       `aria-label` = sp.label & ": " & optLbl,
                       title = sp.label & ": " & optLbl,
                       `data-workspace-setting-key` = sp.key,
                       `data-workspace-setting-option` = optVal,
                       display = "inline-flex", align_items = "center",
                       justify_content = "center",
                       min_width = "24px", height = "22px",
                       padding = "0 5px", border_radius = "4px",
                       cursor = "pointer", user_select = "none",
                       font_size = "11px", font_weight = "500")
                if svg.len > 0:
                  setWorkspaceIconHtml(btn, svg)
                else:
                  r.setTextContent(btn, optLbl)
                r.addEventListener(btn, "click", proc() =
                  capturedVm.setWorkspaceSetting(sp.key, optVal))
                r.appendChild(trough, btn)
                btnNodes.add((optVal, btn))

            let capturedBtns = btnNodes
            createRenderEffect proc() =
              let vals = capturedVm.workspaceSettingValues.val
              let activeVal = vals.getOrDefault(sp.key, sp.defaultValue)
              for entry in capturedBtns:
                let active = entry.val == activeVal
                r.setAttribute(entry.el, "aria-pressed", if active: "true" else: "false")
                r.setStyle(entry.el, "background-color",
                  if active: "var(--isonim-bg-active-pill, rgba(255,255,255,0.12))" else: "transparent")
                r.setStyle(entry.el, "color",
                  if active: textPrimary else: textSecondary)

          elif kind == wskDropdown:
            # Labeled dropdown picker with live search filter (>2 choices or language).
            let dropdownOpen = createSignal(false)
            let searchQuery = createSignal("")
            var triggerBtn: E
            var valueLabelEl: E
            var leadIconEl: E
            let leadSvg = workspaceSettingIconSvg(sp.icon)
            discard ui(r):
              tdiv(ref = triggerBtn,
                   role = "button", tabindex = "0",
                   `aria-haspopup` = "listbox",
                   `aria-expanded` = "false",
                   `aria-label` = sp.label,
                   title = sp.label,
                   `data-workspace-setting-trigger` = sp.key,
                   display = "inline-flex", align_items = "center",
                   gap = "5px", height = "24px",
                   padding = "0 7px",
                   background_color = bgSurface,
                   border = "1px solid " & border,
                   border_radius = "6px",
                   font_size = "11px", line_height = "1",
                   color = textPrimary,
                   cursor = "pointer", user_select = "none"):
                if leadSvg.len > 0:
                  tspan(ref = leadIconEl, display = "inline-flex",
                        align_items = "center", color = textSecondary)
                tspan(font_size = "10px", font_weight = "600",
                      color = textSecondary, white_space = "nowrap"):
                  text sp.label
                tspan(ref = valueLabelEl, font_weight = "600",
                      color = textPrimary, white_space = "nowrap"):
                  text curVal
                r.newCtIconHost(ctUiChevronDown, "12px")
            if leadSvg.len > 0:
              setWorkspaceIconHtml(leadIconEl, leadSvg)
            r.appendChild(itemWrap, triggerBtn)

            var popupEl: E
            var searchInputEl: E
            var listEl: E
            discard ui(r):
              tdiv(ref = popupEl,
                   `data-workspace-setting-dropdown` = sp.key,
                   position = "fixed", left = "0", top = "0",
                   min_width = "168px", max_width = "240px",
                   padding = "6px",
                   background_color = "var(--isonim-bg-popup, #FCFBF8)",
                   border = "1px solid var(--isonim-border-popup, #E5E0D7)",
                   border_radius = "6px",
                   box_shadow = "var(--isonim-shadow-popover, 0 16px 40px rgba(29,28,26,0.14))",
                   z_index = "55",
                   display = "none", flex_direction = "column", gap = "4px"):
                input(ref = searchInputEl,
                      `type` = "text",
                      placeholder = "Search " & sp.label & "…",
                      `aria-label` = "Search " & sp.label,
                      `data-workspace-setting-search` = sp.key,
                      width = "100%", box_sizing = "border-box",
                      padding = "4px 7px",
                      font_size = "11px", font_family = "inherit",
                      color = textPrimary,
                      background_color = bgSurface,
                      border = "1px solid " & border,
                      border_radius = "4px", outline = "none")
                tdiv(ref = listEl, role = "listbox",
                     `aria-label` = sp.label & " options",
                     display = "flex", flex_direction = "column",
                     gap = "1px", max_height = "220px", overflow_y = "auto")
            r.appendChild(itemWrap, popupEl)

            let openSig = dropdownOpen
            let querySig = searchQuery
            let trigEl = triggerBtn
            let popEl = popupEl
            let srchEl = searchInputEl
            let lstEl = listEl
            let valLblEl = valueLabelEl

            r.addEventListener(trigEl, "click", proc() =
              let next = not openSig.value
              if next:
                querySig.val = ""
                when isDomViewHost(E):
                  {.emit: ["if (", srchEl, ") { ", srchEl, ".value = ''; }"].}
              openSig.val = next)

            when isDomViewHost(E):
              let onInputCb = proc(q: cstring) =
                querySig.val = $q
              let closeCb = proc() =
                openSig.val = false
              {.emit: ["""
                (function (trig, pop, inp, onInp, onClose) {
                  if (inp) {
                    inp.addEventListener('input', function () { onInp(inp.value || ''); });
                    inp.addEventListener('keydown', function (e) {
                      if (e.key === 'Escape') { e.preventDefault(); onClose(); }
                    });
                  }
                  var onDown = function (e) {
                    if (pop.style.display === 'none') return;
                    if (trig.contains(e.target) || pop.contains(e.target)) return;
                    onClose();
                  };
                  var onKey = function (e) {
                    if (e.key === 'Escape' && pop.style.display !== 'none') {
                      e.preventDefault(); onClose();
                    }
                  };
                  document.addEventListener('mousedown', onDown, true);
                  window.addEventListener('keydown', onKey, true);
                  pop.__wsCleanup = function () {
                    document.removeEventListener('mousedown', onDown, true);
                    window.removeEventListener('keydown', onKey, true);
                  };
                })(""", trigEl, ", ", popEl, ", ", srchEl, ", ", onInputCb, ", ", closeCb, ");"].}
              onCleanup proc() =
                {.emit: ["if (", popEl, " && ", popEl, ".__wsCleanup) ", popEl, ".__wsCleanup();"].}

            createRenderEffect proc() =
              let open = openSig.val
              r.setAttribute(trigEl, "aria-expanded", if open: "true" else: "false")
              if open:
                when isDomViewHost(E):
                  var pl = 0.0
                  var pt = 0.0
                  {.emit: ["""
                    if (""", trigEl, """ && """, trigEl, """.getBoundingClientRect) {
                      var b = """, trigEl, """.getBoundingClientRect();
                      """, pl, """ = Math.max(8, Math.min(b.left, window.innerWidth - 190));
                      """, pt, """ = b.bottom + 4;
                    }
                  """].}
                  r.setStyle(popEl, "left", $pl & "px")
                  r.setStyle(popEl, "top", $pt & "px")
                r.setStyle(popEl, "display", "flex")
                when isDomViewHost(E):
                  {.emit: ["setTimeout(function(){ try { if (", srchEl, ") ", srchEl, ".focus(); } catch(e){} }, 0);"].}
              else:
                r.setStyle(popEl, "display", "none")

            createRenderEffect proc() =
              let vals = capturedVm.workspaceSettingValues.val
              let activeVal = vals.getOrDefault(sp.key, sp.defaultValue)
              let q = querySig.val.strip().toLowerAscii
              var activeLabel = activeVal
              for opt in sp.options:
                if opt.value == activeVal:
                  activeLabel = opt.label
                  break
              r.setTextContent(valLblEl, activeLabel)
              r.clearChildren(lstEl)
              for optIdx in 0 ..< sp.options.len:
                let opt = sp.options[optIdx]
                if q.len > 0 and q notin opt.label.toLowerAscii and q notin opt.value.toLowerAscii:
                  continue
                closureScope:
                  let optVal = sp.options[optIdx].value
                  let optLbl = sp.options[optIdx].label
                  let isSel = optVal == activeVal
                  var rowEl: E
                  discard ui(r):
                    tdiv(ref = rowEl,
                         role = "option",
                         `aria-selected` = (if isSel: "true" else: "false"),
                         `data-workspace-setting-key` = sp.key,
                         `data-workspace-setting-option` = optVal,
                         display = "flex", align_items = "center",
                         justify_content = "space-between",
                         gap = "8px", padding = "5px 8px",
                         font_size = "11px",
                         font_weight = (if isSel: "600" else: "500"),
                         color = textPrimary,
                         background_color = (if isSel: "var(--isonim-bg-active-pill, rgba(255,255,255,0.08))" else: "transparent"),
                         border_radius = "4px", cursor = "pointer",
                         white_space = "nowrap"):
                      tspan():
                        text optLbl
                      tspan(font_size = "10px",
                            color = (if isSel: textPrimary else: "transparent")):
                        text "✓"
                  r.addEventListener(rowEl, "click", proc() =
                    capturedVm.setWorkspaceSetting(sp.key, optVal)
                    openSig.val = false)
                  r.appendChild(lstEl, rowEl)

          else:
            # Compact segmented pills with subtle prefix label (2 choices).
            var labels = newSeqOfCap[string](sp.options.len)
            for opt in sp.options:
              labels.add opt.label
            var initIdx = 0
            for idx, opt in sp.options:
              if opt.value == curVal:
                initIdx = idx
                break
            var choiceHost: E
            let segWrap = ui(r):
              tdiv(display = "inline-flex", align_items = "center", gap = "4px"):
                span(font_size = "10px", font_weight = "600",
                     letter_spacing = "0.03em",
                     color = textSecondary, white_space = "nowrap",
                     user_select = "none"):
                  text sp.label
                tdiv(ref = choiceHost,
                     display = "inline-flex", align_items = "center",
                     background_color = bgSurface,
                     border = "1px solid " & border,
                     border_radius = "6px", padding = "1px 2px")
            r.appendChild(itemWrap, segWrap)

            let choiceVm = createSegmentedChoiceVM(labels, initialIndex = initIdx)
            r.mountSegmentedChoice(choiceHost, choiceVm,
              proc(i: int) {.closure.} =
                if i >= 0 and i < sp.options.len:
                  capturedVm.setWorkspaceSetting(sp.key, sp.options[i].value),
              variant = cgvTransparent,
              quietActive = true,
              onPillMounted = proc(pill: E; i: int) =
                if i >= 0 and i < sp.options.len:
                  r.setAttribute(pill, "data-workspace-setting-key", sp.key)
                  r.setAttribute(pill, "data-workspace-setting-option", sp.options[i].value)
                  r.setAttribute(pill, "aria-label", sp.label & ": " & sp.options[i].label))

            createRenderEffect proc() =
              let vals = capturedVm.workspaceSettingValues.val
              let activeVal = vals.getOrDefault(sp.key, sp.defaultValue)
              for idx, opt in sp.options:
                if opt.value == activeVal:
                  if choiceVm.activeIndex.value != idx:
                    choiceVm.activate(idx)
                  break

          # Conditional visibility for dependent settings (`visibleWhenKey`).
          let wrappedItem = itemWrap
          if sp.visibleWhenKey.len > 0:
            createRenderEffect proc() =
              let vals = capturedVm.workspaceSettingValues.val
              let condVal = vals.getOrDefault(sp.visibleWhenKey, "")
              let vis = condVal == sp.visibleWhenValue
              r.setStyle(wrappedItem, "display", if vis: "inline-flex" else: "none")
              r.setAttribute(wrappedItem, "data-workspace-setting-visible",
                if vis: "true" else: "false"))

  onCleanup proc() =
    if disposeInner != nil:
      disposeInner()
      disposeInner = nil

  cluster

proc renderPreviewChromeBar*[R, E](r: R; vm: EditorVM;
    floatingHost: E = default(E)): E =
  ## Shared preview-pane top toolbar that sits above every view in the
  ## center column. Carries the three reactive chip groups
  ## (Backend / Viewport / Mode). Mounted once per shell and shared
  ## across the storyboard, component detail, component edit, page
  ## preview, foundations, and vector views — so clicking a backend
  ## chip always works no matter which view is active.
  ##
  ## M-EVP-7: the view-switcher chip group (Flow / Detail / Page /
  ## Foundations / Vector) was removed because the sidebar is now the
  ## sole navigation surface. ``selectStory`` derives the active view
  ## from the selected story's ``StoryKind`` via ``viewForStory``, so a
  ## dedicated chrome-bar tab strip would duplicate the sidebar's role.
  ##
  ## Replaces the M57 left/right edge strips and the per-view
  ## breadcrumb / "Edit | Code" toolbars. The single row scrolls
  ## horizontally within its column when the controls do not fit.
  # M-EVP-3: explicit `gap = "14px"` (centred in the spec's 12-16 px
  # band) gives every adjacent chip cluster a clearly-visible breathing
  # gap; `padding-right = "12px"` keeps the rightmost (mode) cluster
  # from sitting flush against the inspector edge. Padding is declared
  # via the four `padding-{top,right,bottom,left}` properties (not the
  # shorthand) so the headless layout test can assert `padding-right`
  # directly from `node.styles`.
  # Phase Q (2026-05-29): chrome bar height pinned to exactly 44 px so
  # its bottom edge aligns pixel-perfect with the three sidebar headers
  # (data-sidebar-header="left" / "right-inspector" / "right-ai-
  # assistant"). The previous 45 px total (8 px top padding + ~28 px
  # content + 8 px bottom padding + 1 px border) sat one pixel below
  # the sidebar header line at the panel boundary. ``box-sizing:
  # border-box`` ensures the declared height includes the 1 px bottom
  # border. Vertical padding is dropped (controls centre vertically
  # via flex ``align-items: center`` against the 44 px row); horizontal
  # padding is preserved so the leading toggle / cluster row doesn't
  # kiss the sidebar boundary. The separator colour is dropped to
  # ``borderFaint`` (#1F212C) — same token the sidebar headers carry
  # — so all four horizontal hairlines at the chrome-bar / sidebar-
  # header boundary read as one continuous line.
  let toolbar = ui(r):
    tdiv(display = "flex", align_items = "center",
          justify_content = "flex-start",
          gap = "12px", flex_shrink = "0",
          overflow_x = "auto", overflow_y = "hidden",
          height = "44px", min_height = "44px",
          box_sizing = "border-box",
          padding_top = "0", padding_right = "12px",
          padding_bottom = "0", padding_left = "8px",
          background_color = bgToolbar,
          border_bottom = "1px solid " & borderFaint,
          # AIVS-NSO — the chrome bar needs to sit ABOVE the
          # ``no-story`` overlay (z-index 20) so the user can still
          # flip the surface back to Preview, change the viewport, or
          # toggle the mode triplet even while the centre-column
          # body is grayed out.  ``position: relative`` activates the
          # z-index; the layout stays in the centerColumn flex flow.
          position = "relative",
          z_index = "25",
          `data-preview-toolbar` = "true",
          `data-preview-chrome-bar` = "true")

  # 2026-05-28: cluster dividers removed. Per user, the thin vertical
  # hairlines between Backend / Viewport / Mode clusters added visual
  # noise to a chrome bar that was already crowded; the cluster pills
  # themselves carry enough segmentation. The proc and ``appendChild``
  # calls were dropped together so no dead code remains.

  # Where the column is too narrow for the row, the row scrolls (browser.nim's
  # ``chromeOverflowCss``). A control that takes focus from the keyboard (Tab)
  # or from script ends up wholly in view and clear of the edge shadows.
  # Chromium itself scrolls a focused control into view when any part of it
  # is hidden (centring it, as far as the row scrolls), but leaves one that is
  # wholly in view where it is, even under an edge shadow; this brings that
  # one 12 px in from the edge (the row's scroll-padding).
  # Not when a pointer press focuses the control, which is then under the
  # pointer: scrolling the row would move it away before the press completes,
  # and the click would land on whatever is there instead. A touch tap
  # focuses its control after its ``pointerup`` (the compatibility mouse
  # events follow the touch), so a press lasts until its ``click``, or its
  # ``pointerup`` for a mouse, whose presses with other buttons end in no
  # click.
  # The popups the row anchors (dialogs, the size list) are placed on the
  # page, not in the row, and are left alone.
  when isDomViewHost(E):
    var pressed = false
    var focusRevealAlive = true
    r.addEventListener(toolbar, "pointerdown", proc() = pressed = true)
    r.addEventListener(toolbar, "pointerup", proc(ev: Event) =
      var mouse = false
      {.emit: [mouse, " = ", ev, ".pointerType === 'mouse';"].}
      if mouse: pressed = false)
    r.addEventListener(toolbar, "click", proc() = pressed = false)
    r.addEventListener(toolbar, "pointercancel", proc() = pressed = false)
    r.addEventListener(toolbar, "focusin", proc(ev: Event) =
      if not focusRevealAlive: return
      if pressed:
        pressed = false
        return
      let target = cast[Element](ev.target)
      {.emit: ["if (", target, " && !", target,
        ".closest('[role=\"dialog\"], [role=\"listbox\"]')) ", target,
        ".scrollIntoView({block: 'nearest', inline: 'nearest'});"].})
    onCleanup proc() =
      focusRevealAlive = false

  let capturedVm = vm

  # CHRM-M2: backend cluster now uses the ChoiceGroup segmented widget
  # with the per-option ``disabledIndices`` signal driving the
  # streaming-preview availability check + the transparent container
  # variant so the pills sit directly on the chrome-bar surface
  # without the bespoke ``tiltHorizontal`` setStyle workaround.
  # M1: honour the project's optional platform allow-list on BOTH backend
  # controls. Like ``buildBackendOptions`` (the left-edge strip), whose
  # ``if vm.allowedPlatforms.len > 0 and b notin vm.allowedPlatforms: continue``
  # guard hides excluded backends, the chrome-bar backend cluster now filters
  # its option list by ``vm.allowedPlatforms`` too. An empty set means "all
  # platforms" (the default), so multi-backend pilots render all 7 pills
  # byte-unchanged; a non-empty set (e.g. the docs pilot's ``{pbWeb}``) renders
  # only the listed platforms. The parallel label + icon seqs are filtered in
  # lockstep with ``backendOrder`` so every downstream index (initial
  # selection, disabled set, mount callback, sync effects) stays aligned.
  let allBackendOrder = backendsForLeftEdge()
  let allBackendShortLabels = backendShortLabelsForLeftEdge()
  # 2026-05-28 icon-coverage expansion — Backend cluster pills render the
  # per-backend glyph from the active IconSet. The label text is surfaced as
  # the pill's tooltip + screen-reader label. The icon order must match
  # ``backendsForLeftEdge()`` (pbWeb, pbTui, pbGpui, pbFreya, pbCocoa,
  # pbAndroid, pbIos).
  let chromeIcons = currentIconSet()
  let allBackendIcons = [
    chromeIcons.backendWeb,
    chromeIcons.backendTui,
    chromeIcons.backendGpui,
    chromeIcons.backendFreya,
    chromeIcons.backendCocoa,
    chromeIcons.backendAndroid,
    chromeIcons.backendIos,
  ]
  var backendOrder: seq[PreviewBackend] = @[]
  var backendLabelSeq: seq[string] = @[]
  var backendIcons: seq[string] = @[]
  for i in 0 ..< allBackendOrder.len:
    let b = allBackendOrder[i]
    if vm.allowedPlatforms.len > 0 and b notin vm.allowedPlatforms:
      continue
    backendOrder.add b
    backendLabelSeq.add allBackendShortLabels[i]
    backendIcons.add allBackendIcons[i]

  let backendWrapper = ui(r):
    tdiv(`data-edge-strip` = "backend",
         `data-preview-edge-group` = "backend",
         `data-toolbar-cluster` = "backend",
         display = "inline-flex", align_items = "center",
         flex_shrink = "0",
         `aria-label` = "Preview backend")

  var backendInitialIndex = 0
  block:
    let current = capturedVm.platform.val
    for i in 0 ..< backendOrder.len:
      if backendOrder[i] == current:
        backendInitialIndex = i
        break
  let backendVm = createSegmentedChoiceVMWithIcons(
    backendLabelSeq, backendIcons, initialIndex = backendInitialIndex)

  proc computeBackendDisabled(): HashSet[int] =
    result = initHashSet[int]()
    if capturedVm.streamingPreview == nil:
      return
    for i in 0 ..< backendOrder.len:
      if not capturedVm.streamingPreview.backendIsAvailable(backendOrder[i]):
        result.incl i
  backendVm.setDisabledIndices(computeBackendDisabled())

  r.mountSegmentedChoice(backendWrapper, backendVm,
    proc(i: int) {.closure.} =
      if i < 0 or i >= backendOrder.len:
        return
      let target = backendOrder[i]
      if capturedVm.streamingPreview != nil and
          target in capturedVm.streamingPreview.availableBackends.val:
        selectBackend(capturedVm.streamingPreview, target)
      capturedVm.changePlatform(target),
    variant = cgvTransparent,
    quietActive = true,
    onPillMounted = proc(pill: E; i: int) =
      r.setAttribute(pill, "data-preview-backend", backendId(backendOrder[i]))
      r.setAttribute(pill, "aria-label", "Preview backend " & backendLabel(backendOrder[i])))

  # Mirror external writes to ``vm.platform`` onto the segmented
  # control. Same ``.value``-not-``.val`` precaution as the Surface
  # cluster — reading ``.val`` here would feedback-loop with the
  # mount's click handler. Also refresh the disabled set when
  # ``availableBackends`` flips.
  block:
    let syncVm = backendVm
    createRenderEffect proc() =
      let current = capturedVm.platform.val
      var target = 0
      for i in 0 ..< backendOrder.len:
        if backendOrder[i] == current:
          target = i
          break
      if syncVm.activeIndex.value != target:
        syncVm.activate(target)
    createRenderEffect proc() =
      if capturedVm.streamingPreview == nil:
        syncVm.setDisabledIndices(initHashSet[int]())
        return
      let available = capturedVm.streamingPreview.availableBackends.val
      var disabled = initHashSet[int]()
      for i in 0 ..< backendOrder.len:
        if backendOrder[i] notin available:
          disabled.incl i
      syncVm.setDisabledIndices(disabled)

  # Phase I (2026-05-28): the Surface (Preview / Spec) cluster is
  # removed. ``surfaceSig`` is now coupled to ``editMode`` via
  # ``setEditMode`` — selecting ``emSpec`` flips the signal to
  # ``sSpec`` and selecting any other mode restores ``sPreview``.
  # The on-screen cluster order is now ``[backend, viewport, mode]``
  # with Spec folded into the Mode cluster.

  # Phase Q (2026-05-29): the chrome bar's leading bookend is now the
  # left-sidebar toggle button (was: the History pill). The toggle
  # used to live in the bottom status bar; promoting it to the chrome
  # bar gives the user a sidebar-show/hide affordance in line with the
  # right-sidebar toggle on the trailing edge and removes the visual
  # gap between the sidebar header line and the chrome-bar line at the
  # panel boundary. Reuses the existing ``statusPanelButton`` helper —
  # which already binds the togglePanel signal and renders the
  # canonical SVG icon — so call sites in the status bar drop without
  # duplicating wiring.
  let chromeIconSet = currentIconSet()
  let leftToggleBtn = statusPanelButton[R, E](r, vm, epSidebar,
    "Toggle left sidebar", chromeIconSet.sidebarLeft)
  r.appendChild(toolbar, leftToggleBtn)

  # Cluster order:
  #
  #   [L-toggle] [Backend] [History] <spacer> [Viewport] <spacer>
  #     [Mode] [R-toggle]
  #
  # Viewport is CENTRED -- it is the control the eye returns to while
  # looking at the centre column, and the two flex-1 spacers put it over the
  # middle of the preview rather than over the sidebar.
  #
  # There is no Save cluster. Saving is automatic, so there is no state for
  # a control to report and nothing to press; a failure surfaces in the
  # status bar, where a message can sit without a toolbar slot standing
  # reserved for the case that almost never happens.
  r.appendChild(toolbar, backendWrapper)
  r.appendChild(toolbar, renderFlowControls[R, E](r, vm))
  design_review_mount_view.mountHistoryButtonForEditor[R, E](r, toolbar, vm)

  # A chooser with one option is not a chooser. A project that declares a
  # single target platform -- `allowedPlatforms = {pbWeb}`, which is every
  # web-only site in the workspace -- gets a backend cluster containing
  # exactly one chip that is already active and cannot be clicked to
  # anything. Hiding it gives that space back to the controls that do
  # something.
  #
  # `allowedPlatforms` is a plain field rather than a signal, so this reads
  # it once inside a render effect that also touches the backend option list
  # -- which IS reactive -- so a workspace swap re-runs it.
  block singlePlatformBackend:
    let capturedBackendWrapper = backendWrapper
    let backendVm = vm
    createRenderEffect proc() =
      let allowed = backendVm.allowedPlatforms
      # Touch the active backend so a workspace swap re-runs this.
      discard backendVm.platform.val
      let onlyOne = allowed.card == 1
      r.setStyle(capturedBackendWrapper, "display",
        if onlyOne: "none" else: "inline-flex")
      # Left as a marker rather than unmounted: a test that asserts the
      # cluster set should be able to see that the project HAS one platform,
      # not that the editor forgot to render a backend cluster.
      r.setAttribute(capturedBackendWrapper, "data-toolbar-cluster-hidden",
        if onlyOne: "single-platform" else: "")

  # Spacer #1 — flex-grow:1 wedge that claims free horizontal space
  # so the Viewport cluster centres in the chrome bar. Paired with
  # the symmetric spacer #2 (appended after Viewport, below). The
  # two-spacer pattern is preferred over ``margin: auto`` on the
  # cluster itself because it preserves the Mode cluster's existing
  # ``margin-left: auto`` right-dock contract — using auto-margins on
  # both Viewport AND Mode would cause them to fight over the
  # trailing free space.
  let leadingSpacer = ui(r):
    tdiv(`data-preview-toolbar-spacer` = "leading",
         flex = "1",
         min_width = "8px")

  # Phase Q (2026-05-29): viewport selector restructured from a single
  # chevron+popup to a segmented strip of the most-common viewports
  # PLUS a trailing chevron button that opens a dropdown of the
  # less-common viewports. The strip joins the cluster pill family
  # (Backend / Mode) — same ``mountSegmentedChoice`` widget, same
  # transparent container variant — so all three cluster clusters
  # read as the same widget family rather than the chevron-trigger
  # being a one-off.
  #
  # "Common" viewports = ``pinnedViewports(backend)`` — the same set
  # that historically lit up the M57 left-edge strip and the legacy
  # chip-set. The "less common" set = ``popupViewports(backend)`` —
  # exactly what the chevron exposed before. So this restructure is
  # purely a presentation move: every viewport reachable today stays
  # reachable, with the most-common ones promoted to one-tap pills.
  proc viewportOptionList(backend: PreviewBackend): seq[PreviewViewport] =
    result = @[]
    for vp in pinnedViewports(backend):
      result.add vp
    for vp in popupViewports(backend):
      result.add vp
  proc pinnedViewportLabels(backend: PreviewBackend): seq[string] =
    result = @[]
    for vp in pinnedViewports(backend):
      result.add vp.label
  proc popupViewportLabels(backend: PreviewBackend): seq[string] =
    result = @[]
    for vp in popupViewports(backend):
      result.add vp.label

  let initialBackend = capturedVm.platform.val
  let initialPinned = pinnedViewports(initialBackend)
  let initialPopup = popupViewports(initialBackend)
  var initialPinnedIndex = -1
  block:
    let active = capturedVm.viewport.val
    for i, vp in initialPinned:
      if viewportsEqual(active, vp):
        initialPinnedIndex = i
        break

  # Outer wrapper — the cluster surface the test harness resolves via
  # ``data-toolbar-cluster="viewport"``. Position: relative so the
  # popup can anchor against it.
  # The cluster does not shrink below its content: a shrunk cluster let its
  # pills overflow its box and run under the zoom cluster beside it, which
  # then took their clicks. When the row does not fit, the row scrolls.
  let viewportClusterWrapper = ui(r):
    tdiv(`data-edge-strip` = "viewport",
         `data-toolbar-cluster` = "viewport",
         `data-preview-edge-group` = "viewport",
         `data-preview-viewport-strip` = "true",
         display = "inline-flex", align_items = "center",
         gap = "4px", flex_shrink = "0",
         position = "relative")

  # Inner host — the strip (``mountSegmentedChoice`` mounts here). Kept
  # separate from the chevron button so the strip can be cleared +
  # rebuilt on backend change without losing the chevron's click
  # listeners.
  let viewportStripHost = ui(r):
    tdiv(`data-preview-viewport-strip-host` = "true",
         display = "inline-flex", align_items = "center")
  r.appendChild(viewportClusterWrapper, viewportStripHost)

  # Overflow dropdown open signal — flipped by the chevron button.
  let viewportDropdownOpen = createSignal(false)
  let viewportPopupPositionRevision = createSignal(0)
  r.addEventListener(toolbar, "scroll", proc() =
    viewportPopupPositionRevision.val = viewportPopupPositionRevision.value + 1)

  # Chevron button — last element in the strip. Opens the dropdown of
  # all viewports in a compact column, or popup-only viewports when the
  # pinned strip fits. Pill chrome chosen to read as the same
  # family as the segmented pills (transparent body, same border-
  # radius, small chevron glyph). ``data-preview-viewport-overflow``
  # is the canonical e2e selector.
  var viewportChevronBtn: E
  var viewportCurrentLabel: E
  let viewportChevronWrap = ui(r):
    tdiv(ref = viewportChevronBtn,
         `role` = "button", tabindex = "0",
         `aria-haspopup` = "listbox",
         `aria-expanded` = "false",
         `aria-label` = "More viewport sizes",
         title = "More viewport sizes",
         `data-preview-viewport-overflow` = "true",
         `data-compact-choice-overflow` = "true",
         display = "inline-flex",
         align_items = "center",
         justify_content = "center",
         min_width = "24px", min_height = "22px",
         padding = "2px 6px",
         font_size = "10px", line_height = "1",
         color = textSecondary,
         background_color = "transparent",
         border = "1px solid transparent",
         border_radius = "4px",
         cursor = "pointer",
         user_select = "none"):
      tspan(ref = viewportCurrentLabel,
            `data-preview-viewport-current` = "true",
            display = "none", white_space = "nowrap"):
        text capturedVm.viewport.value.label
      r.newCtIconHost(ctUiChevronDown, "14px")
  createRenderEffect proc() =
    let currentLabel = capturedVm.viewport.val.label
    r.setTextContent(viewportCurrentLabel, currentLabel)
    # The narrow chrome hides the size chips and may truncate this label;
    # the overflow trigger still names the current size.
    r.setAttribute(viewportChevronBtn, "title",
      "Current viewport: " & currentLabel & "; choose another size")
    r.setAttribute(viewportChevronBtn, "aria-description",
      "Current viewport: " & currentLabel)
  r.appendChild(viewportClusterWrapper, viewportChevronWrap)

  # The active breakpoint, immediately right of the screen-size chips.
  #
  # Ambient on purpose. Somebody editing an 840px-wide preview is editing
  # inside `@media (max-width:1080px)` whether or not they remember writing
  # it, and every property that block redeclares is written THERE -- so the
  # change applies below 1080px and nowhere else. Told afterwards, that reads
  # as the editor having done something surprising; shown continuously, it is
  # just where you are. It sits next to the screen-size chips because that is
  # the control that moves it.
  #
  # Silent when no query matches, because then there is nothing to say: edits
  # are global, and a chip reading "Base" through every ordinary edit is noise
  # that teaches people to stop reading the chip.
  #
  # The width it reports is the MEASURED one. On this layout the "Desktop"
  # chip renders at ~840px, so the chip's nominal 1440 would name a breakpoint
  # the user is not in -- which is exactly the confusion this is here to end.
  var breakpointChip: E
  var breakpointLabel: E
  breakpointChip = ui(r):
    tdiv(ref = breakpointChip,
         `data-active-breakpoint` = "true",
         display = "none", align_items = "center", gap = "4px",
         min_height = "22px", padding = "2px 7px",
         font_size = "10px", line_height = "1",
         border_radius = "4px",
         border = "1px solid var(--isonim-accent-border, rgba(155, 115, 0, 0.5))",
         background_color = "var(--isonim-accent-pill-bg, #FCEEB0)",
         color = "var(--isonim-accent-pill-ink, #563900)",
         white_space = "nowrap",
         cursor = "default",
         user_select = "none"):
      span(font_size = "9px", opacity = "0.7",
           letter_spacing = "0.05em"):
        text "SCOPE"
      span(ref = breakpointLabel, font_weight = "600"):
        text ""
  r.appendChild(viewportClusterWrapper, breakpointChip)

  createRenderEffect proc() =
    let bp = capturedVm.activeBreakpoint.val
    let width = capturedVm.previewRenderedWidth.val
    let inBreakpoint = bp.condition.len > 0
    r.setStyle(breakpointChip, "display",
               if inBreakpoint: "inline-flex" else: "none")
    r.setAttribute(breakpointChip, "data-active-breakpoint-condition",
                   bp.condition)
    if inBreakpoint:
      r.setTextContent(breakpointLabel, bp.label)
      # The consequence lives in the tooltip: it is the part that matters and
      # it will not fit in a chip this size.
      r.setAttribute(breakpointChip, "title",
        "The preview is " & $width & "px wide, which matches " &
        bp.condition & ". Changes to properties this breakpoint defines are " &
        "written into it, so they apply at " & bp.label &
        " and not at wider sizes.")
  block:
    let openSig = viewportDropdownOpen
    let toggleHandler = proc() = openSig.val = not openSig.val
    r.addEventListener(viewportChevronBtn, "click", toggleHandler)
    when not defined(js):
      r.addEventListener(viewportChevronBtn, "keydown", toggleHandler)
    r.addEventListener(viewportChevronBtn, "isonim-close-viewport", proc() = openSig.val = false)

  # Overflow dropdown — listbox of every viewport option. CSS keeps pinned
  # entries in the strip at wide column widths and exposes them here when
  # the strip becomes the compact current-viewport selector. Anchored
  # below the cluster wrapper using its measured viewport coordinates.
  # Fixed positioning keeps it outside the horizontal scrolling clip.
  # The dropdown is
  # rebuilt on backend-flip alongside the strip.
  var viewportDropdownEl: E
  let viewportDropdownNode = ui(r):
    tdiv(ref = viewportDropdownEl,
         `role` = "listbox",
         `aria-label` = "More viewport sizes",
         `data-preview-viewport-dropdown` = "true",
         position = "fixed",
         left = "0", top = "100%",
         margin_top = "4px",
         min_width = "160px",
         padding = "4px",
         background_color = "var(--isonim-bg-popup, #FCFBF8)",
         border = "1px solid var(--isonim-border-popup, #E5E0D7)",
         border_radius = "6px",
         box_shadow = "var(--isonim-shadow-popover, 0 16px 40px rgba(29,28,26,0.14))",
         z_index = "40",
         display = "none")
  r.appendChild(viewportClusterWrapper, viewportDropdownNode)

  # Reactive popup visibility — drives the chevron's aria-expanded and
  # the dropdown's inline display. Kept inside ``createRenderEffect``
  # so the no-setStyle-outside-effect rule stays green.
  block:
    let dropdown = viewportDropdownEl
    let chevron = viewportChevronBtn
    let openSig = viewportDropdownOpen
    createRenderEffect proc() =
      let open = openSig.val
      discard viewportPopupPositionRevision.val
      when isDomViewHost(E):
        if open:
          let cluster = viewportClusterWrapper
          var popupLeft = 0.0
          var popupTop = 0.0
          {.emit: ["""
            if (""", cluster, """.getBoundingClientRect) {
              var clusterBox = """, cluster, """.getBoundingClientRect();
              var column = """, cluster, """.closest('[data-preview-center-column]');
              var columnBox = column ? column.getBoundingClientRect() : {left: 0, right: window.innerWidth};
              """, popupLeft, """ = Math.max(columnBox.left, Math.min(clusterBox.left, columnBox.right - 170));
              """, popupTop, """ = clusterBox.bottom;
            }
          """].}
          r.setStyle(dropdown, "left", $popupLeft & "px")
          r.setStyle(dropdown, "top", $popupTop & "px")
      r.setStyle(dropdown, "display", if open: "block" else: "none")
      r.setAttribute(chevron, "aria-expanded",
        if open: "true" else: "false")

  # The strip VM + the popup-options seq are mutated in lockstep when
  # the backend flips. We hold them as ``var`` bindings so the
  # rebuild closure can reassign without losing identity.
  var viewportStripVm = createSegmentedChoiceVM(
    pinnedViewportLabels(initialBackend),
    initialIndex = max(0, initialPinnedIndex))
  # A viewport that is not pinned (Wide on web) must press no pill. The VM
  # cannot start unselected on its own: its initial index is clamped to 0.
  if initialPinnedIndex < 0:
    viewportStripVm.clearActive()
  var viewportPinned = initialPinned
  var viewportPopup = initialPopup
  r.mountSegmentedChoice(viewportStripHost, viewportStripVm,
    proc(i: int) {.closure.} =
      if i >= 0 and i < viewportPinned.len:
        capturedVm.changeViewport(viewportPinned[i]),
    variant = cgvTransparent,
    quietActive = true,
    onPillMounted = proc(pill: E; i: int) =
      r.setAttribute(pill, "data-preview-viewport", viewportPinned[i].slug)
      r.setAttribute(pill, "aria-label", "Preview viewport " & viewportPinned[i].label))

  proc rebuildViewportDropdown(host: E; popup: seq[PreviewViewport]) =
    r.clearChildren(host)
    let cvm = capturedVm
    let openSig = viewportDropdownOpen
    for i in 0 ..< popup.len:
      closureScope:
        let idx = i
        let vp = popup[idx]
        let lbl = vp.label
        var entry: E
        discard ui(r):
          tdiv(ref = entry,
               `role` = "option", tabindex = "-1",
               `aria-selected` = "false",
               `data-preview-viewport-pinned-option` =
                 (if vp in pinnedViewports(cvm.platform.value): "true" else: "false"),
               `data-preview-viewport-dropdown-option` = vp.slug,
               `data-preview-viewport-dropdown-option-label` = lbl,
               display = "flex", align_items = "center",
               padding = "6px 10px",
               font_size = "11px", font_weight = "500",
               font_family = "inherit", line_height = "1.4",
               color = textPrimary,
               background_color = "transparent",
               border_radius = "4px",
               cursor = "pointer", white_space = "nowrap"):
            text lbl
        r.appendChild(host, entry)
        let pickHandler = proc() =
          cvm.changeViewport(vp)
          openSig.val = false
        r.addEventListener(entry, "click", pickHandler)
        when not defined(js):
          r.addEventListener(entry, "keydown", pickHandler)

  rebuildViewportDropdown(viewportDropdownEl, viewportOptionList(capturedVm.platform.value))

  when isDomViewHost(E):
    let trigger = viewportChevronBtn
    let dropdown = viewportDropdownEl
    {.emit: ["""
      (function (bar, trigger, dropdown) {
        if (!trigger || !trigger.addEventListener) return;
        function close(returnFocus) {
          trigger.dispatchEvent(new Event('isonim-close-viewport'));
          if (returnFocus) trigger.focus();
        }
        function outside(event) {
          if (!trigger.contains(event.target) && !dropdown.contains(event.target)) close(false);
        }
        function escape(event) {
          if (event.key === 'Escape' && trigger.getAttribute('aria-expanded') === 'true') {
            event.preventDefault(); close(true);
          }
        }
        function moved() { close(false); }
        trigger.addEventListener('keydown', function (event) {
          if (event.key !== 'Enter' && event.key !== ' ') return;
          event.preventDefault(); trigger.click();
          if (trigger.getAttribute('aria-expanded') === 'true') {
            var first = Array.from(dropdown.querySelectorAll('[role=option]')).find(function (option) { return option.getClientRects().length; });
            if (first) first.focus();
          }
        });
        dropdown.addEventListener('keydown', function (event) {
          var options = Array.from(dropdown.querySelectorAll('[role=option]')).filter(function (option) { return option.getClientRects().length; });
          var index = options.indexOf(document.activeElement);
          if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
            event.preventDefault();
            if (options.length) options[(index + (event.key === 'ArrowDown' ? 1 : options.length - 1)) % options.length].focus();
          } else if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault(); if (index >= 0) { options[index].click(); trigger.focus(); }
          }
        });
        document.addEventListener('mousedown', outside);
        document.addEventListener('keydown', escape);
        window.addEventListener('resize', moved);
        bar.__isonimViewportCleanup = function () {
          document.removeEventListener('mousedown', outside);
          document.removeEventListener('keydown', escape);
          window.removeEventListener('resize', moved);
        };
      })(""", toolbar, """, """, trigger, """, """, dropdown, """);
    """].}
    onCleanup proc() =
      {.emit: ["if (", toolbar, ".__isonimViewportCleanup) ", toolbar, ".__isonimViewportCleanup();"].}

  # Reactive rebuild — when the backend flips, BOTH the strip's pinned
  # set AND the dropdown's popup set change. We rebuild both in the
  # same effect so they stay coherent. The strip is re-mounted (the
  # ``mountSegmentedChoice`` widget doesn't expose a relabel API; it
  # bakes the label set into per-pill DOM nodes at mount time). When
  # the active viewport sits inside the new pinned set, the strip's
  # initial index lands there; when it doesn't, the strip activates
  # index 0 and the active viewport reads from the popup-side instead.
  proc viewportSlugSeq(vps: seq[PreviewViewport]): seq[string] =
    result = newSeqOfCap[string](vps.len)
    for vp in vps:
      result.add vp.slug

  # Split into two effects so the strip rebuild path (which calls
  # ``mountSegmentedChoice`` and therefore creates a nested
  # ``createRenderEffect`` inside ``choice_group``) runs ONLY on
  # backend change. Reading ``viewport.val`` tracked in this effect
  # caused the rebuild to re-run on every viewport click; on re-run
  # ``cleanNode`` disposes everything in this effect's ``owned`` set,
  # including the inner pill-style effect that was created during the
  # previous rebuild. The strip's pills would then keep firing click
  # handlers (those live on the DOM, not the reactive graph) but no
  # subscriber existed to repaint ``aria-pressed`` / styles — the
  # exact "click iPhone + 2 viewport clicks → stuck active state"
  # user repro.
  #
  # 2026-05-29 follow-up: even with the split, a second user repro
  # triggered the same stuck-state — click iPhone → Zed → Freya
  # quickly. Zed and Freya share the same pinned set (both desktop),
  # so the iPhone → Zed switch rebuilds the strip and creates a new
  # inner effect, but the Zed → Freya switch sees
  # ``needsRebuild = false`` (labels unchanged) and skips the
  # remount. The rebuild effect's ``cleanNode`` still disposed the
  # Zed-strip's inner effect on re-run, leaving the strip lifeless.
  # Fix: mount each strip inside its own ``createRoot``, so the
  # inner effect is owned by the dedicated root (not by the rebuild
  # effect). On the NEXT rebuild we explicitly call the previous
  # root's ``dispose`` before clearing the DOM and mounting the new
  # strip, which gives us tight reactive lifetime + zero leaks.
  var disposeViewportStrip: proc() = nil
  createRenderEffect proc() =
    let backend = capturedVm.platform.val
    let newPinned = pinnedViewports(backend)
    let newPopup = popupViewports(backend)
    let newPinnedLabels = pinnedViewportLabels(backend)
    let needsRebuild = newPinnedLabels != viewportStripVm.labels
    if needsRebuild:
      # ``.value`` is the un-tracked accessor — needed at strip-mount
      # time to land the new VM's initial index on the currently-active
      # viewport, but we do not want a subscription. The viewport-side
      # effect below handles every subsequent change.
      let active = capturedVm.viewport.value
      if disposeViewportStrip != nil:
        disposeViewportStrip()
        disposeViewportStrip = nil
      r.clearChildren(viewportStripHost)
      viewportPinned = newPinned
      var pinnedIdx = -1
      for i, vp in newPinned:
        if viewportsEqual(active, vp):
          pinnedIdx = i
          break
      viewportStripVm = createSegmentedChoiceVM(
        newPinnedLabels, initialIndex = max(0, pinnedIdx))
      if pinnedIdx < 0:
        viewportStripVm.clearActive()
      # Detached: the rebuild effect re-runs without a rebuild too, and the
      # strip must survive that; it is disposed by hand on the next rebuild.
      createDetachedRoot(proc(dispose: proc()) =
        disposeViewportStrip = dispose
        r.mountSegmentedChoice(viewportStripHost, viewportStripVm,
          proc(i: int) {.closure.} =
            if i >= 0 and i < viewportPinned.len:
              capturedVm.changeViewport(viewportPinned[i]),
          variant = cgvTransparent,
          quietActive = true,
          onPillMounted = proc(pill: E; i: int) =
            r.setAttribute(pill, "data-preview-viewport", viewportPinned[i].slug)
            r.setAttribute(pill, "aria-label", "Preview viewport " & viewportPinned[i].label)))
    else:
      viewportPinned = newPinned
    if needsRebuild or viewportSlugSeq(newPopup) != viewportSlugSeq(viewportPopup):
      viewportPopup = newPopup
      rebuildViewportDropdown(viewportDropdownEl, viewportOptionList(backend))
    else:
      viewportPopup = newPopup

  # Sync the strip's ``activeIndex`` to the current viewport. This
  # effect intentionally lives outside the rebuild effect: it reads
  # ``viewport.val`` (tracked) but never creates child computations,
  # so re-running it on every viewport change disposes nothing of
  # consequence. Needed for two paths: (a) a dropdown pick changes
  # viewport without going through the strip; (b) the strip rebuild
  # above only seeds initial index, this effect keeps it in sync
  # afterwards.
  createRenderEffect proc() =
    let active = capturedVm.viewport.val
    var pinnedIdx = -1
    for i, vp in viewportPinned:
      if viewportsEqual(active, vp):
        pinnedIdx = i
        break
    # A viewport outside the strip (Wide, in the overflow menu) must clear the
    # pressed pill rather than leave the last pinned one pressed.
    if pinnedIdx < 0:
      if viewportStripVm.activeIndex.value != -1:
        viewportStripVm.clearActive()
    elif viewportStripVm.activeIndex.value != pinnedIdx:
      viewportStripVm.activate(pinnedIdx)

  # Backend and viewport both answer "what am I looking at", so they sit
  # together in the left group rather than one being bookended and the other
  # centred. History and Save both answer "what has happened to the
  # document", so they are the centred pair.
  r.appendChild(toolbar, leadingSpacer)
  r.appendChild(toolbar, viewportClusterWrapper)
  # PSZ-M1: the zoom cluster sits right beside the viewport strip it shares a
  # meaning with (the frame's size and how it is shown).
  # PSZ-M2: the full-screen button sits beside the zoom cluster, in the same
  # glyph style. It is shown wherever the cluster is shown.
  let fullScreenButton = chromeIconButton[R, E](r, "Full screen preview",
    "ctExtArrowsExpand", ctExtArrowsExpand, proc() = vm.setPreviewFullScreen(true))
  r.setAttribute(fullScreenButton, "data-preview-fullscreen-toggle", "true")
  r.appendChild(toolbar, fullScreenButton)
  # PSZ-M3: the zoom cluster is the last control before the trailing spacer.
  # It is not pinned over the row (see renderPreviewZoomCluster).
  let zoomCluster = renderPreviewZoomCluster[R, E](r, vm)
  r.appendChild(toolbar, zoomCluster)
  let workspaceSettingsCluster = renderWorkspaceSettingsCluster[R, E](r, vm)
  r.appendChild(toolbar, workspaceSettingsCluster)
  createRenderEffect proc() =
    r.setStyle(fullScreenButton, "display",
      if vm.previewFullScreenShown(): "inline-flex" else: "none")

  # Spacer #2 — trailing flex-grow:1 wedge. Symmetric with the
  # leading spacer above; together they centre the Viewport cluster
  # in the chrome bar.
  let trailingSpacer = ui(r):
    tdiv(`data-preview-toolbar-spacer` = "trailing",
         flex = "1",
         min_width = "8px")
  r.appendChild(toolbar, trailingSpacer)

  # PSZ-M2: the zoom cluster moves into the floating host while full screen is
  # on, and back into the chrome bar when it ends. A single element moves, so
  # the cluster is never in the tree twice (its readout is found by one
  # selector). Focus is handled by the full-screen effect in renderEditorShell,
  # which puts it on the preview on both entry and exit.
  if floatingHost != nil:
    let capturedVm = vm
    var inFloatingHost = false
    createRenderEffect proc() =
      let fullScreen = capturedVm.previewFullScreenActive()
      if fullScreen == inFloatingHost:
        return
      inFloatingHost = fullScreen
      if fullScreen:
        r.appendChild(floatingHost, zoomCluster)
      else:
        r.insertBefore(toolbar, zoomCluster, workspaceSettingsCluster)

  # Phase I (2026-05-28): the Surface (Preview / Spec) cluster is
  # gone; the Mode cluster now carries four options — Spec / View /
  # Comment / Edit — with ``emSpec`` in front. Picking ``emSpec``
  # couples ``surfaceSig`` to ``sSpec`` via ``setEditMode`` so the
  # existing centre-column mounting logic flips to the spec pane;
  # picking View/Comment/Edit restores ``sPreview``. The reactive
  # mirror that flips ``SpecPaneVM.mode`` from ``editMode + surface
  # == sSpec`` (below) is unchanged.
  const modeOrder = [emSpec, emView, emComment, emEdit]
  const modeLabels = @["Spec", "View", "Comment", "Edit"]

  # Phase O (2026-05-29): the Mode cluster docks to the RIGHT edge of
  # the centre column. Phase Q (2026-05-29) refines the docking
  # mechanism: instead of ``margin-left: auto`` on the cluster itself
  # (which fights the centred Viewport strip for trailing free space),
  # the chrome bar uses two flex-1 ``data-preview-toolbar-spacer``
  # wedges flanking the Viewport cluster. Mode sits AFTER the trailing
  # spacer, so it lands flush with the right-sidebar toggle button.
  # The ``data-toolbar-cluster-docked`` attribute is retained for
  # tests that assert the right-dock contract.
  let modeWrapper = ui(r):
    tdiv(`data-edge-strip` = "mode",
         `data-preview-edge-group` = "mode",
         `data-toolbar-cluster` = "mode",
         `data-toolbar-cluster-docked` = "right",
         display = "inline-flex", align_items = "center",
         flex_shrink = "0",
         `aria-label` = "Preview mode")

  var modeInitialIndex = 0
  block:
    let active = capturedVm.editMode.val
    for i in 0 ..< modeOrder.len:
      if modeOrder[i] == active:
        modeInitialIndex = i
        break
  # Phase I (2026-05-28) icon set — Mode cluster renders the
  # IconSet's spec / modeView / modeComment / modeEdit glyphs in
  # ``modeOrder``. The Spec pill reuses the document-text glyph
  # the demolished Surface cluster used so users still read it as
  # "the brief".
  let modeIcons = @[
    chromeIcons.spec,
    chromeIcons.modeView, chromeIcons.modeComment, chromeIcons.modeEdit]
  let modeVm = createSegmentedChoiceVMWithIcons(modeLabels, modeIcons,
                                       initialIndex = modeInitialIndex)

  proc commandForMode(m: EditMode): EditorCommandKind =
    # Phase I (2026-05-28): ``emSpec`` is NOT gated by a story
    # selection — the demolished Surface (Preview/Spec) cluster was
    # always enabled and the no-story overlay surfaced an
    # explanatory message when no story was selected. To preserve
    # that contract, emSpec maps onto ``eckOpenCommandPalette``,
    # which ``commandRequirementFailure`` short-circuits to always-
    # available. The remaining modes (View/Comment/Edit) keep their
    # legacy "needs a story selection" gate via ``eckInspect`` /
    # ``eckComment`` / ``eckEdit``.
    case m
    of emSpec: eckOpenCommandPalette
    of emView: eckInspect
    of emComment: eckComment
    of emEdit: eckEdit

  proc computeModeDisabled(): HashSet[int] =
    result = initHashSet[int]()
    for i in 0 ..< modeOrder.len:
      let state = capturedVm.evaluateCommand(commandForMode(modeOrder[i]))
      if state.status == ecsDisabled:
        result.incl i
  modeVm.setDisabledIndices(computeModeDisabled())

  r.mountSegmentedChoice(modeWrapper, modeVm, proc(i: int) {.closure.} =
    if i < 0 or i >= modeOrder.len:
      return
    let mode = modeOrder[i]
    # Phase L: Spec doesn't route through ``runEditorCommand`` — flip
    # ``editMode`` directly so ``setEditMode`` mirrors ``surfaceSig``.
    if mode == emSpec:
      capturedVm.setEditMode(emSpec)
    else:
      discard capturedVm.runEditorCommand(commandForMode(mode)),
    variant = cgvTransparent,
    quietActive = true,
    onPillMounted = proc(pill: E; i: int) =
      let slug = modeLabels[i].toLowerAscii
      r.setAttribute(pill, "data-preview-mode", slug)
      r.setAttribute(pill, "aria-label", "Switch to " & slug & " mode")
      let capturedIndex = i
      createRenderEffect proc() =
        r.setAttribute(pill, "data-preview-mode-disabled",
          if modeVm.isDisabled(capturedIndex): "true" else: "false"))

  block:
    let syncVm = modeVm
    createRenderEffect proc() =
      let current = capturedVm.editMode.val
      var target = 0
      for i in 0 ..< modeOrder.len:
        if modeOrder[i] == current:
          target = i
          break
      if syncVm.activeIndex.value != target:
        syncVm.activate(target)
    createRenderEffect proc() =
      syncVm.setDisabledIndices(computeModeDisabled())

  r.appendChild(toolbar, modeWrapper)

  # Refined Publish action — triggers standalone live site materialization and
  # shows a compact anchored confirmation popover with an "Open live site" link.
  block publishAction:
    let publishOpen = createSignal(false)
    let publishBusy = createSignal(false)
    let defaultDomain =
      if capturedVm.workspaceId.toLowerAscii().startsWith("sunroom"):
        "sunroom.isonim.app"
      elif capturedVm.workspaceId.len > 0:
        capturedVm.workspaceId.toLowerAscii() & ".isonim.app"
      else:
        "app.isonim.app"
    let publishDomain = createSignal(defaultDomain)
    let publishUrl = createSignal("/live/")
    let publishPosRev = createSignal(0)
    var publishBtn: E
    var publishPopover: E
    var publishTitleEl: E
    var publishLinkEl: E
    let publishWrap = ui(r):
      tdiv(display = "inline-flex", align_items = "center", flex_shrink = "0",
           position = "relative"):
        button(ref = publishBtn,
               `type` = "button",
               `aria-label` = "Publish live site",
               # Names the button while a narrow chrome bar folds it to its
               # status dot (browser.nim's ``data-preview-publish-label``).
               title = "Publish live site",
               `aria-expanded` = "false",
               `aria-haspopup` = "dialog",
               `data-preview-publish-button` = "true",
               display = "inline-flex", align_items = "center",
               justify_content = "center", gap = "5px",
               height = "26px", padding = "0 10px",
               border_radius = "6px",
               background_color = bgSurface,
               border = "1px solid " & borderStrong,
               color = textPrimary,
               font_size = "11px", font_weight = "500",
               font_family = "inherit", line_height = "1",
               white_space = "nowrap", cursor = "pointer"):
          span(width = "6px", height = "6px", border_radius = "999px",
               background_color = "var(--isonim-ok, #1F7738)", flex_shrink = "0")
          span(`data-preview-publish-label` = "true"):
            text "Publish"
        tdiv(ref = publishPopover,
             `role` = "dialog",
             `aria-label` = "Published site status",
             `data-preview-publish-popover` = "true",
             position = "fixed", left = "0", top = "48px",
             width = "268px", padding = "14px",
             background_color = bgToolbar,
             border = "1px solid " & border,
             border_radius = "10px",
             box_shadow = "var(--isonim-shadow-popover, 0 16px 40px rgba(29,28,26,0.14))",
             z_index = "45",
             display = "none", flex_direction = "column", gap = "10px"):
          tdiv(display = "flex", align_items = "center",
               justify_content = "space-between", gap = "8px"):
            tdiv(display = "flex", align_items = "center", gap = "7px"):
              span(width = "7px", height = "7px", border_radius = "999px",
                   background_color = "var(--isonim-ok, #1F7738)", flex_shrink = "0")
              span(font_size = "11px", font_weight = "600",
                   color = "var(--isonim-ok, #1F7738)", letter_spacing = "0.02em"):
                text "Live"
            span(font_size = "10px", color = textMuted):
              text "IsoNim Hosting"
          span(ref = publishTitleEl,
               `data-preview-publish-domain` = "true",
               font_size = "12px", font_weight = "500",
               color = textPrimary, line_height = "1.45"):
            text "Published — " & defaultDomain
          a(ref = publishLinkEl,
            `data-preview-publish-live-link` = "true",
            href = "/live/", target = "_blank", rel = "noopener",
            display = "inline-flex", align_items = "center",
            justify_content = "center", gap = "6px",
            height = "32px", padding = "0 12px",
            border_radius = "6px",
            background_color = accent,
            color = "var(--isonim-accent-on, #FFFFFF)",
            font_size = "12px", font_weight = "500",
            text_decoration = "none"):
            text "Open live site \xE2\x86\x97"
    r.appendChild(toolbar, publishWrap)

    proc triggerPublish() =
      if publishOpen.val:
        publishOpen.val = false
        return
      publishBusy.val = true
      publishOpen.val = true
      publishPosRev.val = publishPosRev.val + 1
      when isDomViewHost(E):
        let onDone = proc(domain, url: cstring) =
          let d = $domain
          let u = $url
          if d.len > 0: publishDomain.val = d
          if u.len > 0: publishUrl.val = u
          publishBusy.val = false
          publishPosRev.val = publishPosRev.val + 1
        # The editor host's publish endpoint, through the nondet fetch seam.
        # A failed request or a reply that is not `ok` falls back to the
        # default domain and the live site's path.
        let fallbackDomain = defaultDomain
        nondet.fetch(HttpRequest(httpMethod: hmPost,
            url: "/api/editor/publish")).onComplete(
          proc(response: HttpResponse) =
            var domain = fallbackDomain
            var url = "/live/"
            if response.status >= 200 and response.status < 300:
              try:
                let data = parseJson(response.body)
                if data.kind == JObject and data{"ok"}.getBool(false):
                  if data{"domain"}.getStr().len > 0: domain = data{"domain"}.getStr()
                  if data{"url"}.getStr().len > 0: url = data{"url"}.getStr()
              except CatchableError: discard
            onDone(domain.cstring, url.cstring),
          proc(message: string) =
            onDone(fallbackDomain.cstring, "/live/".cstring))
      else:
        publishBusy.val = false

    r.addEventListener(publishBtn, "click", triggerPublish)
    r.addEventListener(publishBtn, "isonim-close-publish", proc() =
      publishOpen.val = false)

    when isDomViewHost(E):
      let pBtn = publishBtn
      let pPop = publishPopover
      # The outside-click and Escape listeners register through the nondet
      # listen seam (`previewListenOn`); the cleanup calls their disposers.
      let listenOn = previewListenOn
      {.emit: ["""
        (function (bar, trigger, popover, listenOn) {
          if (!trigger || !popover) return;
          function close() {
            trigger.dispatchEvent(new Event('isonim-close-publish'));
          }
          function onOutside(event) {
            if (!trigger.contains(event.target) && !popover.contains(event.target)) {
              close();
            }
          }
          function onKey(event) {
            if (event.key === 'Escape' && trigger.getAttribute('aria-expanded') === 'true') {
              event.preventDefault();
              close();
              trigger.focus();
            }
          }
          var disposers = [listenOn(document, 'mousedown', onOutside),
                           listenOn(document, 'keydown', onKey)];
          bar.__isonimPublishCleanup = function () {
            disposers.forEach(function (dispose) { dispose(); });
          };
        })(""", toolbar, ", ", pBtn, ", ", pPop, ", ", listenOn, ");"].}
      onCleanup proc() =
        {.emit: ["if (", toolbar, ".__isonimPublishCleanup) ", toolbar, ".__isonimPublishCleanup();"].}

    let pBtnRef = publishBtn
    let pPopRef = publishPopover
    let pTitleRef = publishTitleEl
    let pLinkRef = publishLinkEl
    createRenderEffect proc() =
      let open = publishOpen.val
      let domain = publishDomain.val
      let url = publishUrl.val
      discard publishBusy.val
      discard publishPosRev.val
      r.setTextContent(pTitleRef, "Published \xE2\x80\x94 " & domain)
      r.setAttribute(pLinkRef, "href", url)
      r.setAttribute(pBtnRef, "aria-expanded", if open: "true" else: "false")
      when isDomViewHost(E):
        if open:
          # The button's box through the nondet measure seam.
          let b = previewBoxOf(cast[JsObject](pBtnRef))
          var innerWidth = 0.0
          {.emit: [innerWidth, " = window.innerWidth;"].}
          let popLeft = max(12.0, min(b.x + b.width - 268.0, innerWidth - 280.0))
          let popTop = b.y + b.height + 6.0
          r.setStyle(pPopRef, "left", $popLeft & "px")
          r.setStyle(pPopRef, "top", $popTop & "px")
      r.setStyle(pPopRef, "display", if open: "flex" else: "none")

  # Settings button + Theme Selector popover (Gold Dark / Warm Light Editorial).
  # Studio Dark is hidden (2026-12-08); its CSS block stays in browser.nim.
  block:
    let capturedVm = vm
    let settingsOpen = createSignal(false)
    let settingsPosRev = createSignal(0)
    var settingsBtn: E
    var settingsPopover: E
    var goldBtn: E
    var lightBtn: E
    var settingsIconHost: E
    let settingsWrap = ui(r):
      tdiv(display = "inline-flex", align_items = "center", flex_shrink = "0",
           position = "relative"):
        button(ref = settingsBtn,
               `type` = "button",
               `aria-label` = "Editor settings",
               `aria-expanded` = "false",
               `aria-haspopup` = "dialog",
               `data-editor-settings-button` = "true",
               title = "Editor settings & theme",
               display = "inline-flex", align_items = "center",
               justify_content = "center",
               width = "26px", height = "26px",
               border_radius = "6px",
               background_color = bgSurface,
               border = "1px solid " & borderStrong,
               color = textSecondary,
               cursor = "pointer", padding = "0"):
          span(ref = settingsIconHost, `aria-hidden` = "true",
               display = "inline-flex", align_items = "center",
               justify_content = "center", width = "14px", height = "14px")
        tdiv(ref = settingsPopover,
             `role` = "dialog",
             `aria-label` = "Editor settings",
             `data-editor-settings-popover` = "true",
             position = "fixed", left = "0", top = "48px",
             width = "288px", padding = "14px",
             background_color = "var(--isonim-bg-popup, #FCFBF8)",
             border = "1px solid var(--isonim-border-popup, #E5E0D7)",
             border_radius = "10px",
             box_shadow = "var(--isonim-shadow-popover, 0 12px 32px rgba(29,28,26,0.14))",
             z_index = "46",
             display = "none", flex_direction = "column", gap = "10px"):
          tdiv(display = "flex", align_items = "center",
               justify_content = "space-between", gap = "8px"):
            span(font_size = "12px", font_weight = "600", color = textPrimary):
              text "Editor Settings"
            span(font_size = "10px", color = textMuted):
              text "Appearance"
          tdiv(display = "grid", grid_template_columns = "1fr 1fr", gap = "6px",
               padding = "3px", border_radius = "8px",
               background_color = bgSurface, border = "1px solid " & border):
            button(ref = goldBtn, `type` = "button",
                   `data-theme-option` = "gold",
                   `aria-pressed` = "true",
                   display = "inline-flex", align_items = "center",
                   justify_content = "center", gap = "6px",
                   height = "30px", padding = "0 4px",
                   border_radius = "6px", border = "0",
                   font_size = "11px", font_weight = "600",
                   white_space = "nowrap",
                   font_family = "inherit", cursor = "pointer"):
              text "Gold Dark"
            button(ref = lightBtn, `type` = "button",
                   `data-theme-option` = "light",
                   `aria-pressed` = "true",
                   display = "inline-flex", align_items = "center",
                   justify_content = "center", gap = "6px",
                   height = "30px", padding = "0 4px",
                   border_radius = "6px", border = "0",
                   font_size = "11px", font_weight = "600",
                   white_space = "nowrap",
                   font_family = "inherit", cursor = "pointer"):
              text "Warm Light"
          span(font_size = "11px", color = textMuted, line_height = "1.45"):
            text "Gold Dark is IsoNim's default. Warm Light matches the isonim.com paper palette."
    when defined(js):
      r.setInnerHtml(settingsIconHost,
        "<svg width=\"14\" height=\"14\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><circle cx=\"12\" cy=\"12\" r=\"3\"/><path d=\"M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9c.26.604.852.997 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z\"/></svg>")
    else:
      r.setTextContent(settingsIconHost, "S")
    r.appendChild(toolbar, settingsWrap)

    r.addEventListener(settingsBtn, "click", proc() =
      settingsOpen.val = not settingsOpen.val
      settingsPosRev.val = settingsPosRev.val + 1)
    r.addEventListener(settingsBtn, "isonim-close-settings", proc() =
      settingsOpen.val = false)
    r.addEventListener(goldBtn, "click", proc() =
      capturedVm.setEditorTheme("gold"))
    r.addEventListener(lightBtn, "click", proc() =
      capturedVm.setEditorTheme("light"))

    when isDomViewHost(E):
      let sBtn = settingsBtn
      let sPop = settingsPopover
      # The outside-click and Escape listeners register through the nondet
      # listen seam (`previewListenOn`); the cleanup calls their disposers.
      let listenOn = previewListenOn
      {.emit: ["""
        (function (bar, trigger, popover, listenOn) {
          if (!trigger || !popover) return;
          function close() {
            trigger.dispatchEvent(new Event('isonim-close-settings'));
          }
          function onOutside(event) {
            if (!trigger.contains(event.target) && !popover.contains(event.target)) close();
          }
          function onKey(event) {
            if (event.key === 'Escape' && trigger.getAttribute('aria-expanded') === 'true') {
              event.preventDefault();
              close();
              trigger.focus();
            }
          }
          var disposers = [listenOn(document, 'mousedown', onOutside),
                           listenOn(document, 'keydown', onKey)];
          bar.__isonimSettingsCleanup = function () {
            disposers.forEach(function (dispose) { dispose(); });
          };
        })(""", toolbar, ", ", sBtn, ", ", sPop, ", ", listenOn, ");"].}
      onCleanup proc() =
        {.emit: ["if (", toolbar, ".__isonimSettingsCleanup) ", toolbar, ".__isonimSettingsCleanup();"].}

    let sBtnRef = settingsBtn
    let sPopRef = settingsPopover
    let sGoldRef = goldBtn
    let sLightRef = lightBtn
    createRenderEffect proc() =
      let open = settingsOpen.val
      let theme = capturedVm.editorTheme.val
      discard settingsPosRev.val
      r.setAttribute(sBtnRef, "aria-expanded", if open: "true" else: "false")
      for (btn, on) in [(sGoldRef, theme == "gold"), (sLightRef, theme == "light")]:
        r.setAttribute(btn, "aria-pressed", if on: "true" else: "false")
        r.setStyle(btn, "background-color", if on: accent else: "transparent")
        r.setStyle(btn, "color", if on: "var(--isonim-accent-on, #FFFFFF)" else: textSecondary)
      when isDomViewHost(E):
        if open:
          # The button's box through the nondet measure seam.
          let b = previewBoxOf(cast[JsObject](sBtnRef))
          var innerWidth = 0.0
          {.emit: [innerWidth, " = window.innerWidth;"].}
          let popLeft = max(12.0, min(b.x + b.width - 288.0, innerWidth - 300.0))
          let popTop = b.y + b.height + 6.0
          r.setStyle(sPopRef, "left", $popLeft & "px")
          r.setStyle(sPopRef, "top", $popTop & "px")
      r.setStyle(sPopRef, "display", if open: "flex" else: "none")

  # Phase Q (2026-05-29): right-sidebar toggle button — the trailing
  # bookend symmetrical to the leading left-sidebar toggle. Promoted
  # from the bottom status bar; see comment near the leading toggle
  # mount for rationale. Reuses ``statusPanelButton`` so the toggle
  # signal binding stays identical to the legacy status-bar mount.
  let rightToggleBtn = statusPanelButton[R, E](r, vm, epInspector,
    "Toggle right sidebar", chromeIconSet.sidebarRight)
  r.appendChild(toolbar, rightToggleBtn)

  # Phase O (2026-05-29): the History button is no longer mounted
  # here at the trailing edge — it now sits BEFORE the Backend
  # cluster (see the ``mountHistoryButtonForEditor`` call above the
  # ``r.appendChild(toolbar, backendWrapper)`` line). Keeping the
  # comment block as a breadcrumb so future readers don't reinstate
  # the old trailing mount when carrying chrome-bar work forward.

  # Phase I (2026-05-28): the per-chat robot strip + trailing "+"
  # button are removed from the chrome bar. Chat sessions now live
  # entirely inside the AI assistant sidebar (Phase J — see
  # ``renderAiAssistantPanel`` below), which renders a traditional
  # tab strip at the top with the chat content beneath it. The
  # legacy chrome-bar AI affordances (and the slide-out drawer they
  # opened) are gone.

  toolbar

proc renderAiAssistantPanel*[R, E](r: R; vm: EditorVM): E =
  ## Phase J (2026-05-28) — AI assistant right-sidebar panel.
  ##
  ## Mounted as the right sidebar's content whenever the active
  ## editing mode is NOT ``emEdit`` (Spec / View / Comment all
  ## surface the assistant). The layout is a traditional tab strip
  ## at the top — one tab per ``ChatSession`` in ``vm.chats``, an
  ## overflow chevron (``▾``) that opens a dropdown listing every
  ## session, and a trailing ``+`` button that creates a new
  ## session. Below the tab strip the existing ``renderChatPanel``
  ## renders the active chat's transcript + composer;
  ## ``renderChatPanel`` reads ``vm.activeChat()`` so clicking a tab
  ## automatically swaps the visible content.
  ##
  ## Width tracks ``vm.rightPanelWidth`` (same signal the inspector
  ## uses) so the inspector and AI assistant occupy the same
  ## horizontal slot.
  let capturedVm = vm
  var panelAlive = true
  onCleanup proc() = panelAlive = false
  proc livePanel(): bool = panelAlive
  let panelCurrent = livePanel
  proc listen(node: E; event: string; callback: proc()) =
    var listenerAlive = true
    onCleanup proc() = listenerAlive = false
    r.addEventListener(node, event, proc() =
      if panelAlive and listenerAlive: callback())

  var tabStripEl: E
  var tabListEl: E
  var overflowBtn: E
  var overflowDropdown: E
  var newChatBtn: E
  var chatContentHost: E
  result = ui(r):
    tdiv(class = "editor-ai-assistant",
         `data-test-id` = "property-panel",
         `data-sidebar-content` = "ai-assistant",
         display = "flex", flex_direction = "column",
         width = "320px", min_width = "240px", max_width = "420px",
         height = "100%",
         position = "relative",
         flex_shrink = "0",
         background_color = bgSidebar,
         border_left = "1px solid " & borderStrong,
         overflow_x = "hidden"):
      # Tab strip row — tabs + overflow chevron + plus button.
      tdiv(ref = tabStripEl,
           `data-ai-assistant-tab-strip` = "true",
           `data-sidebar-header` = "right-ai-assistant",
           `role` = "tablist",
           `aria-label` = "AI chat sessions",
           display = "flex",
           align_items = "stretch",
           min_height = "44px",
           height = "44px",
           padding_left = "4px",
           padding_right = "4px",
           background_color = bgSidebar,
           border_bottom = "1px solid " & borderFaint,
           flex_shrink = "0",
           overflow = "hidden"):
        # Sub-container that hosts the per-session tabs. Kept
        # separate from the chevron + plus controls so the rebuild
        # closure can ``clearChildren`` only the tab area without
        # losing the right-edge controls (which carry click
        # listeners that would have to be re-wired on every rebuild
        # otherwise).
        tdiv(ref = tabListEl,
             `data-ai-assistant-tab-list` = "true",
             display = "flex",
             align_items = "stretch",
             flex = "1",
             min_width = "0",
             overflow = "hidden"):
          discard
      # Chat content host — ``renderChatPanel`` mounts inside.
      tdiv(ref = chatContentHost,
           `data-ai-assistant-content` = "true",
           display = "flex", flex_direction = "column",
           flex = "1", min_height = "0", min_width = "0",
           overflow = "hidden"):
        discard
  let panelRoot = result

  # Each active conversation owns a disposable view scope. Switching tabs
  # rebinds every composer/activity effect to that conversation, while its VM
  # retains the draft, transcript, backend identity and scroll position. The
  # scope is a root owned by this effect, so a re-run (and the panel's
  # disposal) disposes the previous one.
  createRenderEffect proc() =
    discard vm.activeChatId.val
    r.clearChildren(chatContentHost)
    createRoot proc(dispose: proc()) =
      let chatPanel = renderChatPanel[R, E](r, vm)
      r.appendChild(chatContentHost, chatPanel)

  # Left-edge drag-resize handle. Symmetrical with the inspector's
  # handle (same data-resize-handle="right-panel" id so the same JS
  # mousemove shim wires both surfaces).
  let aiResizeHandle = ui(r):
    tdiv(`data-resize-handle` = "right-panel",
         position = "absolute",
         left = "0", top = "0",
         width = "4px", height = "100%",
         cursor = "col-resize",
         # A touch or pen drag is not handed to the browser's panning.
         touch_action = "none",
         outline = "none",
         background_color = "transparent",
         z_index = "30")
  r.appendChild(panelRoot, aiResizeHandle)
  r.installSidebarResizeKeyboard(aiResizeHandle, vm, srsRightPanel)
  # Width binding — mirror the inspector's bindRightPanelWidth so
  # both right-sidebar surfaces occupy the same horizontal slot.
  r.bindRightPanelWidth(panelRoot, aiResizeHandle, vm)
  when isDomViewHost(E):
    let handleEl = aiResizeHandle
    let panelEl = panelRoot
    let persistVm = vm
    proc persistWidths() = persistVm.persistSidebarWidths()
    let persistJs = persistWidths
    {.emit: ["""
      (function (handle, panel, live, persist) {
        if (!handle || typeof document === 'undefined' || !document.addEventListener || !handle.addEventListener) return;
        var startX = 0;
        var startW = 0;
        var dragging = false;
        var moved = false;
        // Pointer events with the pointer captured for the whole gesture, so
        // mouse, touch and pen drags all work. Without the capture the moves
        // and the release of a drag that crosses into an iframe (the preview
        // sits right next to both sidebars) are dispatched to the iframe's
        // document, so the width never changes and the drag never ends.
        // With it they target the handle and bubble to this document's
        // listeners. If the handle is detached mid-drag (a mode switch swaps
        // the right sidebar without disposing it) the capture is lost:
        // Chromium fires lostpointercapture at the document, and a later
        // release over the iframe would never reach us, so losing the
        // capture ends the drag, as does any move with no button held.
        // https://w3c.github.io/pointerevents/#pointer-capture
        var pointerId = null;
        function onEnd(e) {
          if (e && e.pointerId !== undefined && pointerId !== null &&
              e.pointerId !== pointerId) return;
          endDrag();
        }
        function releaseDrag() {
          if (!dragging) return;
          dragging = false;
          pointerId = null;
          document.body.style.cursor = '';
          document.body.style.userSelect = '';
          if (moved) { moved = false; persist(); }
        }
        function endDrag() {
          if (live()) releaseDrag();
        }
        function startDrag(e) {
          if (!live() || e.button !== 0 || e.isPrimary === false) return;
          dragging = true;
          pointerId = e.pointerId;
          if (handle.setPointerCapture) {
            try { handle.setPointerCapture(e.pointerId); } catch (_) {}
          }
          startX = e.clientX;
          // Start from the width the VM holds (mirrored on aria-valuenow),
          // not the box, which includes the 1 px border: starting from the
          // box made every drag, however small, add 1 px.
          var held = parseInt(handle.getAttribute('aria-valuenow'), 10);
          startW = isFinite(held) ? held : panel.getBoundingClientRect().width;
          moved = false;
          document.body.style.cursor = 'col-resize';
          document.body.style.userSelect = 'none';
          if (e.preventDefault) e.preventDefault();
        }
        function moveDrag(e) {
          if (!live() || !dragging || e.pointerId !== pointerId) return;
          if (e.buttons === 0) { endDrag(); return; }
          var delta = startX - e.clientX;
          var w = Math.max(240, Math.min(420, Math.round(startW + delta)));
          moved = true;
          // Storage is written once, on release (``persist``), not per move.
          if (window.__isonimEditor &&
              window.__isonimEditor.setRightPanelWidth) {
            window.__isonimEditor.setRightPanelWidth(w, { persist: false });
          }
        }
        handle.addEventListener('pointerdown', startDrag);
        document.addEventListener('pointermove', moveDrag);
        document.addEventListener('pointerup', onEnd);
        document.addEventListener('pointercancel', onEnd);
        document.addEventListener('lostpointercapture', onEnd);
        handle.__isonimResizeCleanup = function () {
          releaseDrag();
          handle.removeEventListener('pointerdown', startDrag);
          document.removeEventListener('pointermove', moveDrag);
          document.removeEventListener('pointerup', onEnd);
          document.removeEventListener('pointercancel', onEnd);
          document.removeEventListener('lostpointercapture', onEnd);
        };
      })(""", handleEl, """, """, panelEl, """, """, panelCurrent, """, """, persistJs, """);
    """].}

    onCleanup proc() =
      {.emit: ["if (", handleEl, ".__isonimResizeCleanup) ", handleEl, ".__isonimResizeCleanup();"].}

  # Overflow-dropdown open signal.
  let dropdownOpen = createSignal(false)

  # Overflow chevron — appears at the right edge of the tab strip
  # when the strip cannot fit every tab. Anchored to the right end
  # so it sits BEFORE the "+" button.
  let overflowEl = ui(r):
    tdiv(ref = overflowBtn,
         `data-ai-assistant-overflow` = "true",
         `role` = "button", tabindex = "0",
         title = "Show all chat sessions",
         `aria-label` = "Show all chat sessions",
         `aria-haspopup` = "listbox",
         `aria-expanded` = "false",
         display = "none",
         align_items = "center", justify_content = "center",
         width = "28px", min_width = "28px",
         margin = "4px 2px",
         border_radius = "4px",
         color = textMuted,
         cursor = "pointer", flex_shrink = "0",
         font_size = "12px", line_height = "1",
         background_color = "transparent"):
      r.newCtIconHost(ctUiChevronDown)
  r.appendChild(tabStripEl, overflowEl)

  # Trailing "+" button.
  let newChatEl = ui(r):
    tdiv(ref = newChatBtn,
         `data-ai-assistant-new-chat` = "true",
         `role` = "button", tabindex = "0",
         title = "Create new chat",
         `aria-label` = "Create new chat",
         display = "flex", align_items = "center",
         justify_content = "center",
         width = "28px", min_width = "28px",
         margin = "4px 2px 4px 2px",
         border_radius = "4px",
         color = textMuted,
         cursor = "pointer", flex_shrink = "0",
         font_size = "16px", line_height = "1",
         font_weight = "600",
         background_color = "transparent"):
      text "+"
  r.appendChild(tabStripEl, newChatEl)
  block:
    let cvm = capturedVm
    let newClick = proc() = discard cvm.createNewChat()
    listen(newChatBtn, "click", newClick)
    listen(newChatBtn, "keydown", newClick)

  # Overflow dropdown.
  let dropdownEl = ui(r):
    tdiv(ref = overflowDropdown,
         `data-ai-assistant-overflow-dropdown` = "true",
         `role` = "listbox",
         `aria-label` = "All chat sessions",
         position = "absolute",
         top = "44px", right = "8px",
         min_width = "180px", max_width = "240px",
         max_height = "320px",
         overflow_y = "auto",
         background_color = bgSidebar,
         border = "1px solid " & borderStrong,
         border_radius = "6px",
         box_shadow = "0 12px 32px -12px rgba(0, 0, 0, 0.45)",
         z_index = "40",
         display = "none",
         padding = "4px"):
      discard
  r.appendChild(panelRoot, dropdownEl)
  block:
    let dropdown = overflowDropdown
    let overflowCapture = overflowBtn
    let openSig = dropdownOpen
    createRenderEffect proc() =
      let open = openSig.val
      r.setStyle(dropdown, "display", if open: "block" else: "none")
      r.setAttribute(overflowCapture, "aria-expanded",
        if open: "true" else: "false")

  block:
    let openSig = dropdownOpen
    let toggleHandler = proc() = openSig.val = not openSig.val
    listen(overflowBtn, "click", toggleHandler)
    listen(overflowBtn, "keydown", toggleHandler)

  # Tab strip rebuild: reactive on ``chats`` + ``activeChatId``.
  block:
    let cvm = capturedVm
    let tabList = tabListEl
    let dropdown = overflowDropdown
    let openSig = dropdownOpen

    proc tabClickHandler(vm: EditorVM; sessionId: string): proc() =
      result = proc() = discard vm.switchToChat(sessionId)

    proc dropdownEntryClick(vm: EditorVM; sessionId: string;
        openSig: Signal[bool]): proc() =
      result = proc() =
        discard vm.switchToChat(sessionId)
        openSig.val = false

    proc renderTabStrip() =
      r.clearChildren(tabList)
      r.clearChildren(dropdown)

      let sessions = cvm.chats.val
      let activeId = cvm.activeChatId.val

      proc appendSession(session: ChatSession) =
        # A proc call gives this item its own callback/effect environment.
        let sessionId = session.id
        let title = session.title.val
        let isActive = sessionId == activeId
        var labelHost: E
        var statusDot: E
        # Phase P (2026-05-29): tab styling rebalanced so the
        # first chat's tab no longer reads as a button. The active
        # tab now stays transparent — same surface as the inactive
        # tabs — but renders the label in ``textPrimary`` at a
        # bolder weight and carries a 2 px accent underline at the
        # bottom edge. Inactive tabs stay muted (``textMuted``) on
        # a transparent background. Net effect: the active tab
        # reads as the current view (Linear / Notion style) rather
        # than a saturated accent rectangle competing with the
        # other on-screen controls.
        let tabEl = ui(r):
          tdiv(`role` = "tab", tabindex = "0",
               `data-ai-assistant-tab` = sessionId,
               `aria-selected` = (if isActive: "true" else: "false"),
               title = title,
               display = "inline-flex",
               align_items = "center",
               gap = "6px",
               padding_left = "10px", padding_right = "10px",
               margin = "6px 2px 0 2px",
               border_radius = "0",
               background_color = "transparent",
               color = (if isActive: textPrimary else: textMuted),
               font_weight = (if isActive: "600" else: "400"),
               border_bottom_width = "2px",
               border_bottom_style = "solid",
               border_bottom_color = (
                 if isActive: accent else: "transparent"),
               cursor = "pointer", flex_shrink = "0",
               font_size = "12px",
               white_space = "nowrap",
               max_width = "140px",
               overflow = "hidden",
               text_overflow = "ellipsis",
               transition = "color 0.12s, border-bottom-color 0.12s"):
            tdiv(ref = statusDot,
                 `data-ai-assistant-tab-status-dot` = "true",
                 width = "6px", height = "6px",
                 border_radius = "3px",
                 flex_shrink = "0",
                 background_color = "var(--isonim-text-muted, #646058)")
            span(ref = labelHost,
                 `data-ai-assistant-tab-label` = "true",
                 overflow = "hidden",
                 text_overflow = "ellipsis",
                 white_space = "nowrap"):
              text title
        r.appendChild(tabList, tabEl)
        discard labelHost
        # The active tab carries the conversation's close ×: always
        # visible, a bare icon (no fill), dims on hover like every
        # icon button. It closes the conversation on THIS tab, by id;
        # ``listen`` retires it when the strip is rebuilt. A real
        # <button>, so Enter / Space press it natively.
        if isActive:
          let closeEl = ui(r):
            button(`type` = "button",
                 `data-agent-close` = "true",
                 `data-ai-assistant-tab-close` = sessionId,
                 title = "Close conversation",
                 `aria-label` = "Close conversation",
                 display = "inline-flex", align_items = "center",
                 justify_content = "center",
                 width = "16px", height = "16px", min_width = "16px",
                 padding = "0", margin_left = "2px",
                 border = "none", border_radius = "3px",
                 background_color = "transparent",
                 color = textSecondary,
                 cursor = "pointer", flex_shrink = "0"):
              r.newCtIconHost(ctUiCloseSm, "14px")
          r.appendChild(tabEl, closeEl)
          let closeVm = cvm
          listen(closeEl, "click", proc() = discard closeVm.closeChat(sessionId))

        let click = tabClickHandler(cvm, sessionId)
        listen(tabEl, "click", click)
        listen(tabEl, "keydown", click)
        block:
          let dot = statusDot
          let chatVm = session.vm
          createRenderEffect proc() =
            let state = chatVm.sessionStatus.val
            let color = case state
              of asIdle: "var(--isonim-text-muted, #646058)"
              of asLoading: "var(--isonim-warn, #995C00)"
              of asReady: "var(--isonim-ok, #1F7738)"
              of asError: "var(--isonim-error, #BE302A)"
            r.setStyle(dot, "background-color", color)
            r.setAttribute(dot, "data-ai-assistant-tab-status",
              case state
              of asIdle: "idle"
              of asLoading: "loading"
              of asReady: "ready"
              of asError: "error")

        # Dropdown entry mirrors the tab for this session.
        var dotEntryHost: E
        let entryEl = ui(r):
          tdiv(`role` = "option",
               tabindex = "0",
               `data-ai-assistant-overflow-entry` = sessionId,
               `aria-selected` = (if isActive: "true" else: "false"),
               display = "flex",
               align_items = "center",
               gap = "8px",
               padding = "8px 10px",
               border_radius = "4px",
               cursor = "pointer",
               color = (if isActive: textPrimary else: textSecondary),
               background_color = (if isActive: accentSoft else: "transparent"),
               font_size = "12px",
               white_space = "nowrap",
               overflow = "hidden",
               text_overflow = "ellipsis"):
            tdiv(ref = dotEntryHost,
                 width = "6px", height = "6px",
                 border_radius = "3px",
                 flex_shrink = "0",
                 background_color = "var(--isonim-text-muted, #646058)")
            span(overflow = "hidden",
                 text_overflow = "ellipsis",
                 white_space = "nowrap"):
              text title
        r.appendChild(dropdown, entryEl)
        let entryClick = dropdownEntryClick(cvm, sessionId, openSig)
        listen(entryEl, "click", entryClick)
        listen(entryEl, "keydown", entryClick)
        block:
          let dot = dotEntryHost
          let chatVm = session.vm
          createRenderEffect proc() =
            let state = chatVm.sessionStatus.val
            let color = case state
              of asIdle: "var(--isonim-text-muted, #646058)"
              of asLoading: "var(--isonim-warn, #995C00)"
              of asReady: "var(--isonim-ok, #1F7738)"
              of asError: "var(--isonim-error, #BE302A)"
            r.setStyle(dot, "background-color", color)

      for session in sessions:
        appendSession(session)

    createRenderEffect proc() =
      discard cvm.chats.val
      discard cvm.activeChatId.val
      renderTabStrip()

    ownViewResources(tabList)

    # Overflow detection — reveal the chevron when the tab list's
    # scrollWidth exceeds its clientWidth.
    when isDomViewHost(E):
      let listJs = tabList
      let overflowJs = overflowBtn
      createRenderEffect proc() =
        discard cvm.chats.val
        {.emit: ["""
          (function (list, btn) {
            if (!list || !btn) return;
            globalThis.__isonimDeferView(list, function () {
              var overflowing = list.scrollWidth > list.clientWidth;
              btn.style.display = overflowing ? 'flex' : 'none';
            }, 0);
          })(""", listJs, """, """, overflowJs, """);
        """].}

  # Click-outside / ESC closes the overflow dropdown when open.
  when isDomViewHost(E):
    let panelJs = panelRoot
    let dropdownJs = overflowDropdown
    {.emit: ["""
      (function (panel, dropdown, live) {
        if (!panel || !dropdown) return;
        if (panel.__isonimAiAssistantReady) return;
        panel.__isonimAiAssistantReady = true;
        function outside(event) {
          if (!live()) return;
          if (dropdown.style.display === 'none') return;
          var target = event.target;
          if (!target) return;
          if (dropdown.contains(target)) return;
          var trigger = panel.querySelector(
            '[data-ai-assistant-overflow="true"]');
          if (trigger && trigger.contains(target)) return;
          dropdown.style.display = 'none';
          if (trigger) trigger.setAttribute('aria-expanded', 'false');
        }
        function escape(event) {
          if (!live()) return;
          if (event.key !== 'Escape') return;
          if (dropdown.style.display === 'none') return;
          dropdown.style.display = 'none';
          var trigger = panel.querySelector(
            '[data-ai-assistant-overflow="true"]');
          if (trigger) trigger.setAttribute('aria-expanded', 'false');
        }
        document.addEventListener('mousedown', outside);
        document.addEventListener('keydown', escape);
        panel.__isonimAiCleanup = function () {
          document.removeEventListener('mousedown', outside);
          document.removeEventListener('keydown', escape);
        };
      })(""", panelJs, """, """, dropdownJs, """, """, panelCurrent, """);
    """].}

    onCleanup proc() =
      {.emit: ["if (", panelJs, ".__isonimAiCleanup) ", panelJs, ".__isonimAiCleanup();"].}

  # TODO(spec): wire title summarization once agent emits summary
  # signal — the per-spec future-work item. Today titles default to
  # "New chat" / "New chat 2" / ... via ``createChatSession``.
  discard panelRoot

proc renderEditorShell*[R, E](r: R; vm: EditorVM;
    onSpecPaneMounted: proc(vm: spec_pane_view.SpecPaneVM) {.closure.} = nil): E =
  ## Optionally observe the actual Spec VM once per mount. Its subscriptions
  ## belong to this mount's owner; the default nil observer changes no behavior.
  ## Top-level editor layout: [sidebar | center column | inspector chat] +
  ## status bar. The global title bar and the M57 left/right edge strips
  ## are gone — backend / viewport / mode chips now live in the shared
  ## preview chrome bar at the top of the center column
  ## (`renderPreviewChromeBar`). The shell row sits edge-to-edge at the
  ## top of the viewport.
  let shellRoot = ui(r):
    tdiv(`data-isonim-editor` = "true", `data-theme` = vm.editorTheme.val,
          display = "flex", flex_direction = "column",
          width = "100%", height = "100%",
          font_family = "var(--isonim-font-sans, -apple-system, BlinkMacSystemFont, 'Inter', 'Segoe UI', system-ui, sans-serif)",
          font_size = "14px", background_color = bgBase,
          color = textPrimary, overflow = "hidden")
  block:
    let capturedVm = vm
    createRenderEffect proc() =
      r.setAttribute(shellRoot, "data-theme", capturedVm.editorTheme.val)
  let shell = ui(r):
    tdiv(`data-shell-row` = "true",
          display = "flex", flex = "1", min_height = "0",
          width = "100%", overflow = "hidden")

  let sidebarEl = renderSidebar[R, E](r, vm)
  let storyboardEl = renderStoryboardCanvas[R, E](r, vm)
  let componentDetailEl = renderComponentDetail[R, E](r, vm)
  let componentEditEl = renderComponentEditView[R, E](r, vm)
  let pagePreviewEl = renderPagePreview[R, E](r, vm)
  let foundationsEl = renderFoundationsPage[R, E](r, vm)
  let vectorEditorEl = renderVectorEditor[R, E](r, vm)
  # Right sidebar — a SINGLE tabbed panel hosting both the manual
  # property inspector and the AI assistant chat. Per the user's
  # restructure, the AI assistant is no longer a separate column; it
  # is a tab inside the right sidebar so logically related editing
  # affordances (manual property edits + AI-driven changes) live
  # together. The ``data-test-id="property-panel"`` attribute is
  # stamped inside ``renderInspectorPanel`` on the sidebar root so
  # the existing e2e tests still resolve it.
  #
  # Phase J (2026-05-28) — the right sidebar is mode-driven now: the
  # Inspector mounts when ``vm.editMode.val == emEdit`` and the AI
  # assistant mounts in every other mode (Spec / View / Comment). The
  # two surfaces are mutually-exclusive; the ``data-test-id`` is
  # carried by BOTH so existing e2e selectors keep working, and a
  # ``data-sidebar-content`` attribute distinguishes which one is up.
  let inspectorEl = renderInspectorPanel[R, E](r, vm)
  let aiAssistantEl = renderAiAssistantPanel[R, E](r, vm)

  # Center column wraps the shared preview chrome bar + the view stack
  # so the toolbar sits above every view. Replaces the previous
  # per-view top toolbars + the legacy global title bar.
  # PSZ-M2: the floating host of full screen. It sits in the centre column's
  # top-right corner and is shown only in full screen; the zoom cluster moves
  # into it (renderPreviewChromeBar). It is appended below, once the column exists.
  let fullScreenControlsEl = ui(r):
    tdiv(`data-preview-fullscreen-controls` = "true",
         position = "absolute", top = "12px", right = "12px",
         display = "none", align_items = "center",
         z_index = "30")
  let chromeBarEl = renderPreviewChromeBar[R, E](r, vm, fullScreenControlsEl)
  let centerColumn = ui(r):
    tdiv(display = "flex", flex_direction = "column",
          flex = "1", min_width = "0", min_height = "0",
          # AIVS-NSO: center column is ``position: relative`` so the
          # "select an item" overlay (mounted below) can absolute-
          # position itself across the view stack + chrome bar without
          # spilling into the sidebar / chat column.  The overlay is
          # the load-bearing carrier for the UX-correctness contract:
          # when a mode requires a selected story, the centre column
          # grays out and surfaces an explanatory message — but the AI
          # sidebar stays mounted so the user can keep talking to the
          # assistant.
          position = "relative",
          # Keep chrome and center overlays in this column's stacking
          # context. Dropdowns remain unclipped inside the preview.
          z_index = "0",
          `data-preview-center-column` = "true")
  let viewStack = ui(r):
    tdiv(display = "flex", flex = "1", min_width = "0", min_height = "0",
          flex_direction = "column",
          `data-preview-view-stack` = "true")

  # TBAR-M4: Spec-pane mount. Renders inside the center column when
  # ``surfaceSig.val == sSpec``. The body is the active brief's
  # markdown rendered through the vendored TipTap editor (read-only).
  # When the vendor UMD failed to load the spec_pane mount falls back
  # to a setTextContent of the raw markdown so the user still sees the
  # brief body (rather than a hard crash) — see ``spec_pane.nim``.
  #
  # The outer ``specPaneEl`` keeps the TBAR-M3 ``data-test-id``
  # selector + the ``display: none/flex`` reactive toggle below so the
  # surface-switch e2e test contract is preserved.
  let specPaneEl = ui(r):
    tdiv(`data-preview-spec-pane` = "true",
         `data-test-id` = "spec-pane",
         display = "none", flex = "1", min_width = "0", min_height = "0",
         flex_direction = "column",
         background_color = bgPreview)
  let specPaneVm = spec_pane_view.createSpecPaneVM("")
  # TBAR-M5: wire the Save/Cancel callbacks the mount delivers. Save
  # POSTs the current markdown to /api/design-review/save-brief via
  # the editor's HTTP client (the daemon writes to disk + re-parses
  # the brief). Cancel reverts to the last-saved body.
  let designReviewState = ensureDesignReviewState(vm)
  let specPaneCallbacks = SpecPaneMountCallbacks(
    onSaveRequested: proc(markdown: string) {.closure.} =
      let bid = designReviewState.briefId.val
      let client = designReviewState.httpClient
      if bid.len == 0 or client == nil:
        return
      let saver: SaveBriefHttpProc = proc(briefId, body: string;
                                          cb: proc(success: bool;
                                                   payload: string)) =
        editor_http_client.saveBrief(client, briefId, body, proc(res: HttpCallbackResult) =
          cb(res.kind == hcOk, res.body))
      saveEdits(specPaneVm, bid, markdown, saver, proc(success: bool) =
        if success:
          # Keep the shell's editMode triplet in sync with the
          # spec-pane mode so the user sees the View chip light up
          # after a successful save.  The shell's mode-mirror effect
          # would otherwise reset the pane mode back to ``spmEdit``
          # on the next pass (it tracks ``editMode``, not
          # ``spmMode``).
          vm.setEditMode(emView)
          specPaneVm.setMode(spmView)),
    onCancelRequested: proc() {.closure.} =
      # Same direction as the save success path: tell the shell's
      # ``editMode`` triplet to flip to View so the mirror effect
      # doesn't snap the pane back to Edit on the next tick.
      vm.setEditMode(emView)
      cancelEdits(specPaneVm),
  )
  spec_pane_view.mountSpecPane[R, E](r, specPaneEl, specPaneVm, specPaneCallbacks)
  if onSpecPaneMounted != nil:
    onSpecPaneMounted(specPaneVm)
  # Reactively feed the active brief's markdown into the spec pane VM.
  # ``resolveBriefId`` follows the active story + selected backend.
  # We prepend the brief's ``title`` as an H1 so the rendered TipTap
  # surface carries the canonical title heading even when the brief
  # body itself only starts at H2 (the render briefs follow that
  # pattern; the title field carries the H1 text).
  block:
    let capturedVm = vm
    var lastBody = ""
    var lastBriefId = ""
    createRenderEffect proc() =
      let story = capturedVm.selectedStory.val
      let backend = capturedVm.platform.val
      let bid = design_review_mount_view.resolveBriefId(story, backend, designReviewState.index)
      var body = ""
      if bid.len > 0:
        let idx = designReviewState.index
        if idx != nil and bid in idx.byBriefId:
          let b = idx.byBriefId[bid]
          if b.title.len > 0:
            body.add "# "
            body.add b.title
            body.add "\n\n"
          body.add b.bodyMarkdown
      if body.len == 0:
        body = "# Spec\n\nNo brief available for the selected story."
      # TBAR-M5: a brief-body change from outside (e.g. story switch)
      # is a fresh saved-state baseline. Use markSaved so ``dirty``
      # stays false and any prior unsaved edits are discarded.
      #
      # Guard against re-firing on identical inputs: this effect
      # tracks ``selectedStory`` + ``platform`` (both reactive); if
      # neither the resolved briefId nor the assembled body actually
      # changed across runs, suppress the ``markSaved`` write so an
      # in-progress Edit-mode session doesn't get its ``dirty`` flag
      # silently reset by a redundant re-evaluation.
      if bid == lastBriefId and body == lastBody:
        return
      lastBody = body
      lastBriefId = bid
      specPaneVm.markSaved(body)

  # TBAR-M5: when surface is Spec, mirror the View/Comment/Edit
  # mode triplet onto the spec pane's mode signal. In Preview mode
  # the triplet keeps its existing meaning (preview chrome); the
  # spec pane reacts only when surface == sSpec.
  block:
    let capturedVm = vm
    let capturedSpecVm = specPaneVm
    createRenderEffect proc() =
      if capturedVm.surfaceSig.val != sSpec:
        return
      let em = capturedVm.editMode.val
      # Phase L (2026-05-28): ``emSpec`` is the user-facing
      # selection that puts the spec editor into its editable state —
      # there is no separate "Spec View" mode. Map ``emSpec`` directly
      # to ``spmEdit`` so the TipTap surface mounts editable. The
      # legacy View/Comment/Edit triplet still flips ``spmMode`` for
      # back-compatibility with the existing save/cancel flow that
      # programmatically calls ``setEditMode(emView)``.
      let target =
        case em
        of emSpec: spmEdit
        of emView: spmView
        of emComment: spmComment
        of emEdit: spmEdit
      if capturedSpecVm.mode.val != target:
        capturedSpecVm.setMode(target)

  # Default: storyboard visible, everything else hidden
  r.setStyle(componentDetailEl, "display", "none")
  r.setStyle(componentEditEl, "display", "none")
  r.setStyle(pagePreviewEl, "display", "none")
  r.setStyle(foundationsEl, "display", "none")
  r.setStyle(vectorEditorEl, "display", "none")

  # Reactive view switching
  createRenderEffect proc() =
    let view = vm.activeView.val
    let panels = vm.panels.val
    let surface = vm.surfaceSig.val
    let preview = surface == sPreview
    r.setStyle(storyboardEl, "display", if preview and view ==
        evStoryboard: "flex" else: "none")
    r.setStyle(componentDetailEl, "display", if preview and view ==
        evComponentDetail: "flex" else: "none")
    r.setStyle(componentEditEl, "display", if preview and view ==
        evComponentEdit: "flex" else: "none")
    r.setStyle(pagePreviewEl, "display", if preview and view ==
        evPagePreview: "flex" else: "none")
    r.setStyle(foundationsEl, "display", if preview and view ==
        evFoundationsPage: "flex" else: "none")
    r.setStyle(vectorEditorEl, "display", if preview and view ==
        evVectorEditor: "flex" else: "none")
    # PSZ-M2: full screen hides the sidebar and the chrome bar as well.
    let fullScreen = vm.previewFullScreenActive()
    r.setStyle(sidebarEl, "display", if panels.sidebar and view !=
        evVectorEditor and not fullScreen: "flex" else: "none")
    # Vector editor takes over the whole center column; hide the
    # shared chrome bar so the vector-editor toolbar isn't doubled up.
    r.setStyle(chromeBarEl, "display",
      if view == evVectorEditor or fullScreen: "none" else: "flex")
    # TBAR-M3: spec-pane swaps in when surface is sSpec.
    r.setStyle(specPaneEl, "display",
      if not preview: "flex" else: "none")
    # CHRM-M3 Wave A: the viewStack (which hosts the per-preview
    # surfaces — storyboard, component detail, page preview, etc.) is
    # itself a flex=1 child of centerColumn. When surface flips to
    # sSpec every CHILD of viewStack is set to display:none above —
    # but the viewStack ITSELF stays display:flex and keeps its
    # flex=1, so it splits the centre column's vertical budget evenly
    # with specPaneEl. Result: the spec pane only gets ~half of the
    # available height (rootClientHeight ≈ 505 px on a 1080 viewport),
    # the brief content scrolls inside a too-short pane, and the
    # CHRM-M4 toolbar sits halfway down the visible column. Collapse
    # the empty viewStack when surface is Spec so specPaneEl gets the
    # full flex:1 budget. This is a single setStyle inside the
    # existing createRenderEffect — no new effects introduced, no
    # setStyle outside a render effect.
    r.setStyle(viewStack, "display",
      if preview: "flex" else: "none")

  r.appendChild(viewStack, storyboardEl)
  r.appendChild(viewStack, componentDetailEl)
  r.appendChild(viewStack, componentEditEl)
  r.appendChild(viewStack, pagePreviewEl)
  r.appendChild(viewStack, foundationsEl)
  r.appendChild(viewStack, vectorEditorEl)
  r.appendChild(centerColumn, chromeBarEl)

  # CHRM-M2: the legacy in-pane Preview/Brief tab strip is gone. The
  # chrome-bar Surface switch covers the Preview ⇄ Spec axis and the
  # TipTap-backed spec pane renders the brief body; the only
  # load-bearing affordance the strip carried — the
  # "Review this preview" button — is now mounted in the chrome bar's
  # trailing-edge slot before the 🕘 history button.
  r.appendChild(centerColumn, viewStack)
  # TBAR-M3: spec-pane placeholder sits inside the center column
  # alongside the view stack — display swaps between them via the
  # reactive effect above.
  r.appendChild(centerColumn, specPaneEl)

  # REV-M8 — mount the gallery overlay host below the view stack so the
  # 🕘 button can flip it open without disturbing the chrome bar or the
  # preview surface above it.  The host is data-hidden until both
  # ``briefHasHistory`` and ``galleryHostState == ghsOpen`` are true.
  discard design_review_mount_view.mountGalleryHostForEditor[R, E](
    r, centerColumn, vm)

  # Phase K-fix (2026-05-29) — the Notion-style click-to-place comment
  # overlay that previously layered over the preview canvas has been
  # removed per direct user clarification: Notion-style commenting
  # belongs to the spec editor (where text selection drives a
  # range-anchored popover via ``spec_comment_popover`` + the spec
  # pane's TipTap ``onSelectionUpdate`` wiring — see TBAR-M6).  The
  # preview canvas reverts to the pre-Phase-K element-selection comment
  # flow: in ``emComment`` mode the in-iframe ``isonim-preview-comment-
  # added`` bridge in ``component_edit.nim`` dispatches into
  # ``vm.addReviewAnnotation`` through the existing review-annotation
  # pipeline.  No mount call here — the spec-pane / preview-bridge
  # plumbing already covers both surfaces.

  # AIVS-NSO — "Select an item to edit its properties" overlay.
  #
  # Several centre-column surfaces are meaningless without a selected
  # story: the component detail / component edit / page preview
  # views depend on ``vm.selectedStory`` to know what
  # to render, and the Spec pane (View / Comment / Edit) needs a
  # brief to display.  Storyboard is the exception — it shows the
  # whole flow graph regardless of selection — and so is the vector
  # editor, which only opens via an explicit ``openVectorEditor``
  # affordance. The Foundations catalog also works without a story:
  # it presents the workspace's tokens directly.
  #
  # The overlay sits absolute-positioned over the centre column, gated
  # by a single ``createRenderEffect`` that observes ``selectedStory``,
  # ``surfaceSig``, ``editMode``, and ``activeView``.  Its message
  # adapts to the current mode per the user's spec:
  #   * Spec View / Comment / Edit, no story: "Select an item to view
  #     its specification."
  #   * Preview View / Comment / Edit (Component/Page/Foundation
  #     views) without a story: "Select an item to edit its
  #     properties."
  let overlayEl = ui(r):
    tdiv(`data-no-story-overlay` = "true",
         `data-test-id` = "no-story-overlay",
         position = "absolute", top = "0", left = "0",
         right = "0", bottom = "0",
         display = "none",
         align_items = "center", justify_content = "center",
         flex_direction = "column",
         gap = "8px", padding = "32px",
         text_align = "center",
         background_color = "var(--isonim-scrim, rgba(247, 245, 240, 0.86))",
         z_index = "20",
         pointer_events = "auto")
  var overlayHeadingEl: E
  var overlaySubtitleEl: E
  let overlayHeading = ui(r):
    span(ref = overlayHeadingEl,
         font_size = "16px", font_weight = "600",
         color = textPrimary,
         `data-no-story-overlay-heading` = "true"):
      text "Select an item to edit its properties"
  let overlaySubtitle = ui(r):
    span(ref = overlaySubtitleEl,
         font_size = "13px", font_weight = "400",
         color = textSecondary,
         line_height = "1.5",
         max_width = "480px",
         `data-no-story-overlay-subtitle` = "true"):
      text "Pick a Page, Component, or Foundation from the sidebar — the editor surface activates once an item is selected."
  r.appendChild(overlayEl, overlayHeading)
  r.appendChild(overlayEl, overlaySubtitle)
  r.appendChild(centerColumn, overlayEl)

  # PSZ-M2: the floating controls are revealed by the pointer (any move inside
  # the centre column, tested against the reveal zone in Nim) and by focus
  # inside them. Both closures act only in full screen (revealPreviewControlsAt
  # and setPreviewControlsRevealed check it), so the listeners are inert
  # otherwise.
  r.appendChild(centerColumn, fullScreenControlsEl)
  when isDomViewHost(E):
    block:
      let capturedVm = vm
      let pointerAt = proc(x, y, areaWidth: int) {.closure.} =
        capturedVm.revealPreviewControlsAt(x, y, areaWidth)
      let setRevealed = proc(revealed: bool) {.closure.} =
        if capturedVm.previewFullScreenActive():
          capturedVm.setPreviewControlsRevealed(revealed)
      # Listeners register through the nondet listen seam, which returns an
      # idempotent disposer; the box reads go through the measure seam (both
      # wrapped in page_preview.nim). The pointer arithmetic stays in the script.
      # The pointer coordinates are the event payload the listener records; the
      # frame's untransformed size is its client box. Neither is a layout read.
      let listenOn = previewListenOn
      let boxOf = previewBoxOf
      let clientXOf = previewClientX
      let clientYOf = previewClientY
      let frameSizeOf = previewFrameClientSize
      {.emit: ["""
        (function (center, host, pointerAt, setRevealed, listenOn, boxOf, clientXOf, clientYOf, frameSizeOf) {
          if (!center || !host || center.__isonimFsBound) return;
          center.__isonimFsBound = true;
          const disposers = [];
          const onMove = function (event) {
            const rect = boxOf(center);
            pointerAt(Math.round(clientXOf(event) - rect.x),
                      Math.round(clientYOf(event) - rect.y),
                      Math.round(rect.width));
          };
          const onLeave = function () { setRevealed(false); };
          const onFocusIn = function () { setRevealed(true); };
          const onFocusOut = function (event) {
            if (!host.contains(event.relatedTarget)) setRevealed(false);
          };
          disposers.push(listenOn(center, 'pointermove', onMove));
          disposers.push(listenOn(center, 'pointerleave', onLeave));
          disposers.push(listenOn(host, 'focusin', onFocusIn));
          disposers.push(listenOn(host, 'focusout', onFocusOut));
          // The device frame is an iframe. Pointer events over it never reach
          // this document, so the frame's own document is listened to as well.
          // It is same-origin (srcdoc), and its positions are mapped into the
          // window through the frame's on-screen scale. A reload of the frame
          // replaces its document, so the listener is bound again on ``load``.
          const frame = center.querySelector('[data-page-project-frame="true"]');
          const onFrameMove = function (event) {
            const rect = boxOf(frame);
            const frameWidth = frameSizeOf(frame).width;
            const scale = frameWidth ? rect.width / frameWidth : 1;
            const box = boxOf(center);
            pointerAt(Math.round(rect.x + clientXOf(event) * scale - box.x),
                      Math.round(rect.y + clientYOf(event) * scale - box.y),
                      Math.round(box.width));
          };
          // Only the current frame document's listener is kept: a reload
          // replaces the document, and the replaced one is released with it.
          let disposeFrameDoc = null;
          const bindFrame = function () {
            let doc = null;
            try { doc = frame.contentDocument; } catch (e) { doc = null; }
            if (!doc || doc.__isonimFsBound) return;
            doc.__isonimFsBound = true;
            if (disposeFrameDoc) disposeFrameDoc();
            disposeFrameDoc = listenOn(doc, 'pointermove', onFrameMove);
          };
          if (frame) {
            disposers.push(listenOn(frame, 'load', bindFrame));
            bindFrame();
          }
          globalThis.__isonimViewCleanup(center, function () {
            disposers.forEach(function (dispose) { dispose(); });
            if (disposeFrameDoc) disposeFrameDoc();
            disposeFrameDoc = null;
          });
        })(""", centerColumn, ", ", fullScreenControlsEl, ", ", pointerAt, ", ",
        setRevealed, ", ", listenOn, ", ", boxOf, ", ", clientXOf, ", ", clientYOf, ", ", frameSizeOf, ");"].}
      # previewListenOn registers with no owner, so the disposers above run only
      # from the cleanup registered on centerColumn, and that cleanup runs only
      # when the owning view disposes the node. Without this, whole-UI disposal
      # left every full-screen listener registered.
      ownViewResources(centerColumn)

  block:
    let capturedVm = vm
    let captHeading = overlayHeadingEl
    let captSubtitle = overlaySubtitleEl
    # Set backdrop-filter via setStyle so vendor-prefixed values
    # survive the DSL's CSS-property whitelist (which excludes
    # ``backdrop-filter`` / ``-webkit-backdrop-filter`` by default).
    # The setStyle sits inside this createRenderEffect to honour the
    # "no setStyle outside an effect" rule even though the value is
    # static.
    createRenderEffect proc() =
      r.setStyle(overlayEl, "backdrop-filter", "blur(2px)")
      r.setStyle(overlayEl, "-webkit-backdrop-filter", "blur(2px)")
    createRenderEffect proc() =
      let story = capturedVm.selectedStory.val
      let view = capturedVm.activeView.val
      let surface = capturedVm.surfaceSig.val
      let em = capturedVm.editMode.val
      # ``vector editor`` is never reached without an explicit
      # ``openVectorEditor`` affordance so it always has a target;
      # ``storyboard`` renders the whole flow graph and is the
      # default landing surface. Foundations browse workspace tokens
      # independently of story selection. These surfaces are exempt
      # from the preview no-story overlay; Spec always needs a story.
      let surfaceNeedsStory =
        surface == sSpec or
        view in {evComponentDetail, evComponentEdit, evPagePreview}
      let noStory = story.name.len == 0
      let want = surfaceNeedsStory and noStory
      r.setStyle(overlayEl, "display", if want: "flex" else: "none")
      if want:
        # Mode-specific copy.  In Spec surface the call-to-action is
        # to view / comment / edit the brief; in Preview surface the
        # message stays consistent with the user's "select an item to
        # edit its properties" suggestion.
        if surface == sSpec:
          # Phase L: ``emSpec`` is the canonical "spec-editor"
          # selection (the spec is always editable when surface is
          # Spec). When the user is still on one of the legacy
          # View/Comment/Edit modes WHILE the surface is Spec (e.g. a
          # programmatic ``setEditMode`` from the save-success path)
          # the matching read-only / comment copy still applies.
          let heading =
            case em
            of emSpec: "Select an item to edit its specification"
            of emView: "Select an item to view its specification"
            of emComment: "Select an item to comment on its specification"
            of emEdit: "Select an item to edit its specification"
          let subtitle =
            "Pick a Page, Component, or Foundation from the sidebar — " &
            "the spec pane loads the matching brief once an item is " &
            "selected.  Meanwhile the AI Assistant on the right " &
            "remains available for general questions."
          r.setTextContent(captHeading, heading)
          r.setTextContent(captSubtitle, subtitle)
        else:
          let heading =
            case em
            of emSpec: "Select an item to edit its specification"
            of emView: "Select an item to view its preview"
            of emComment: "Select an item to comment on its preview"
            of emEdit: "Select an item to edit its properties"
          let subtitle =
            "Pick a Page, Component, or Foundation from the sidebar — " &
            "the editor surface activates once an item is selected. " &
            "Meanwhile the AI Assistant on the right remains " &
            "available for general questions."
          r.setTextContent(captHeading, heading)
          r.setTextContent(captSubtitle, subtitle)

  # Mount order is the on-screen order (flex row, left to right):
  #   [sidebar | center column (chrome bar + view stack) | tabbed right sidebar]
  r.appendChild(shell, sidebarEl)
  r.appendChild(shell, centerColumn)
  # Phase J (2026-05-28) — Mode-driven right sidebar.
  #
  # The right sidebar's content is driven by the active editing mode:
  #
  #   * ``emEdit``        → ``inspectorEl`` (the section-based inspector)
  #   * ``emSpec`` / ``emView`` / ``emComment`` → ``aiAssistantEl``
  #
  # The two surfaces are mutually-exclusive: only one is in the DOM at
  # a time so the AIVS-NSO invariant ("AI Assistant always reachable")
  # is preserved while the Inspector takes over when the user is
  # actively editing properties. Both surfaces carry
  # ``data-test-id="property-panel"`` so existing e2e selectors keep
  # working; the new ``data-sidebar-content`` attribute distinguishes
  # which one is currently mounted.
  #
  # ``panels.inspector`` (the status-bar Toggle inspector button) is
  # honoured for both surfaces — flipping the panel off collapses the
  # whole right rail regardless of mode. The spec-comment one-shot
  # signal still pulls the sidebar back into view when a brief
  # comment is submitted; today that path also activates Comment mode
  # so the assistant surface is what appears.
  let chatOpenedForSpecComment = createSignal(false)
  block:
    let capturedVm = vm
    let capturedChatFlag = chatOpenedForSpecComment
    # Mounted-state tracking: at most one of (inspector, aiAssistant)
    # is in the shell at any time.
    var mountedKind = ""  # "" | "inspector" | "ai-assistant"
    proc desiredKind(): string =
      let panels = capturedVm.panels.val
      # Observe the one-shot signal so the TBAR-M6 spec-comment
      # handoff still pulls the sidebar back into view.
      discard capturedChatFlag.val
      if not panels.inspector:
        return ""
      # PSZ-M2: full screen shows no right-hand panel.
      if capturedVm.previewFullScreenActive():
        return ""
      # Vector editor has its own Properties + Usage Context panels; hide the
      # shell right rail so the artboard gets spacious studio canvas width.
      if capturedVm.activeView.val == evVectorEditor:
        return ""
      if capturedVm.editMode.val == emEdit:
        "inspector"
      else:
        "ai-assistant"
    createRenderEffect proc() =
      let want = desiredKind()
      if want == mountedKind:
        return
      # Unmount the previous surface first.
      case mountedKind
      of "inspector":
        r.removeChild(shell, inspectorEl)
      of "ai-assistant":
        r.removeChild(shell, aiAssistantEl)
      else: discard
      # Mount the new surface (or none, when ``panels.inspector`` is
      # false).
      case want
      of "inspector":
        r.appendChild(shell, inspectorEl)
      of "ai-assistant":
        r.appendChild(shell, aiAssistantEl)
      else: discard
      mountedKind = want
  # TBAR-M6: mount the Spec Comment popover at shellRoot so its
  # absolute-positioned overlay layers above the spec pane without
  # parent clipping.  Submission routes through
  # ``submitSpecComment`` (which sets the chat input + dispatches
  # ``sendAgentPrompt``) and flips ``chatOpenedForSpecComment`` so
  # the predicate above pulls the chat panel into the shell row.
  let specCommentSubmit: CommentSubmitProc =
    proc(draft: CommentDraft;
         cb: proc(success: bool; reason: string)) {.closure.} =
      let bid = designReviewState.briefId.val
      spec_comment_chat_view.submitSpecComment(vm, bid, draft,
        proc(success: bool; reason: string) =
          if success:
            chatOpenedForSpecComment.val = true
            # Phase J (2026-05-28): the AI assistant lives in the
            # right sidebar now (no slide-out drawer). The comment-
            # to-chat handoff surfaces the transcript by ensuring the
            # editor is NOT in Edit mode — emComment is the natural
            # landing because the user just authored a comment — so
            # the assistant sidebar is the visible surface. The
            # existing active chat is preserved (no chat switch).
            if vm.editMode.val == emEdit:
              vm.setEditMode(emComment)
          if cb != nil:
            cb(success, reason))
  spec_comment_popover_view.mountCommentPopover[R, E](
    r, shellRoot, specPaneVm.commentPopover, specCommentSubmit)

  # Phase E.3 + E.4 (2026-05-28): variable picker + inline editor.
  # Both are mounted at the shell root so their absolute-positioned
  # popovers layer above the inspector + preview without parent
  # clipping. A single instance of each is reused across all property
  # rows (the row's bind-request callback flips ``open`` on the
  # picker state; the picker's per-row Edit affordance opens the
  # inline editor through ``onVariableEdit``).
  #
  # Phase G will wire the property rows' ``onBindRequest`` callback
  # to ``openVariablePicker(state, anchorEl, propertyKey)`` and the
  # chip's ``onVariableNameClick`` to
  # ``openVariableInlineEditor(vm, inlineState, anchorEl, key)``.
  # The states live here so they are reachable from every consumer
  # without piling extra plumbing onto each property row.
  let variablePickerState = editor_widgets.createVariablePickerState()
  let variableInlineEditorState =
    editor_widgets.createVariableInlineEditorState()
  # VBIND-M2: wire the inspector rows' bind affordance → variable picker.
  # ``requestInspectorVariablePicker`` (viewmodels) builds the
  # ``(selectedElementId × canonicalPropertyName)`` key and calls this
  # hook with the row's measured anchor rect; the picker's own per-row
  # click then commits ``bindPropertyToVariable`` and closes. The hook
  # lives on the inspector VM so every section reaches it without extra
  # plumbing, and it is a plain rect callback so ``viewmodels`` stays
  # renderer-agnostic.
  vm.inspector.requestVariablePicker =
    proc(key: PropertyBindingKey; x, y, w, h: float) {.closure.} =
      # VBIND-M4: seed the picker's compatibility filter from the
      # property being linked so the popover lists only type-compatible
      # variables (colour props → colour tokens, spacing props →
      # spacing tokens, …). An unmapped property yields the empty set,
      # which the picker treats as "show all" (backward-compatible).
      variablePickerState.compatibleCategories.val =
        compatibleCategoriesFor(key.propertyName)
      # VBIND-M6: seed the "Previously linked" group from the property's
      # binding history (rehydrated + in-session, most-recent-first,
      # dangling variables dropped). Empty history ⇒ empty seq ⇒ the
      # picker omits the group and renders exactly as VBIND-M4.
      variablePickerState.previouslyLinked.val =
        vm.previouslyLinkedVariables(key)
      openVariablePickerWithRect(variablePickerState, key, x, y, w, h)
  # Popups belong to the selection that invoked them. Changing selection
  # cancels token/value drafts rather than applying them to a new element.
  var popupSelection = (id: vm.inspector.selectedElement.val.id,
    story: vm.selectedStory.val, generation: vm.preview.sourceGeneration.val)
  createRenderEffect proc() =
    let selected = (id: vm.inspector.selectedElement.val.id,
      story: vm.selectedStory.val, generation: vm.preview.sourceGeneration.val)
    if selected != popupSelection:
      popupSelection = selected
      when isDomViewHost(E):
        {.emit: ["if (globalThis.__isonimCloseInspectorPopovers) globalThis.__isonimCloseInspectorPopovers(", shellRoot, ");"].}
      closeVariablePicker(variablePickerState)
      closeVariableInlineEditor(variableInlineEditorState)

  # Wire the picker's per-row Edit affordance into the inline editor.
  # The picker's row knows the variable key; the inline editor opens
  # anchored to the picker by inheriting the picker's anchor rect.
  variablePickerState.onVariableEdit.val =
    proc(variableKey: string) {.closure.} =
      let rect = variablePickerState.anchorRect.val
      openVariableInlineEditorWithRect(vm, variableInlineEditorState,
        variableKey, rect.x, rect.y, rect.w, rect.h)
  discard editor_widgets.mountVariablePicker[R, E](r, shellRoot, vm,
    variablePickerState)
  discard editor_widgets.mountVariableInlineEditor[R, E](r, shellRoot, vm,
    variableInlineEditorState)

  r.appendChild(shellRoot, shell)
  # Phase I/J (2026-05-28): the AI assistant slide-out drawer is
  # removed. Chat sessions live inside the right-sidebar AI assistant
  # panel (``renderAiAssistantPanel``), which is mounted via the
  # mode-driven sidebar swap above instead of as a fixed overlay.
  r.appendChild(shellRoot, renderCommandPalette[R, E](r, vm))
  r.appendChild(shellRoot, renderTelemetryOverlay[R, E](r, vm))
  let statusBarEl = renderStatusBar[R, E](r, vm)
  r.appendChild(shellRoot, statusBarEl)

  # PSZ-M2: the full-screen layout's remaining pieces. The status bar hides and
  # the floating host shows. The page preview takes focus on entry, so F and
  # Escape work at once. A flag left over from the page preview ends when that
  # view stops being shown, so it cannot hide another view's chrome.
  block:
    let capturedVm = vm
    var wasFullScreen = false
    createRenderEffect proc() =
      if capturedVm.previewFullScreen.val and
          not capturedVm.previewFullScreenShown():
        capturedVm.setPreviewFullScreen(false)
        return
      let fullScreen = capturedVm.previewFullScreenActive()
      r.setStyle(statusBarEl, "display", if fullScreen: "none" else: "flex")
      r.setStyle(fullScreenControlsEl, "display",
        if fullScreen: "flex" else: "none")
      # Focus moves to the preview on entry and on exit. On exit the control that
      # had focus (the floating ones) is moved back into the chrome bar or left,
      # so focus would otherwise be lost, and F would stop working.
      if fullScreen != wasFullScreen:
        focusPreviewNode(pagePreviewEl)
      wasFullScreen = fullScreen

  # M-EVP-8: ESC closes the vector editor and routes back to the prior
  # view. We add a single keyboard-event entry-point inside the shell
  # tagged with ``data-shell-escape-key="true"`` that listens for the
  # ``keydown`` event. JS wires ``document.keydown`` (filtered on
  # ``event.key === "Escape"``) to ``fireEvent("keydown")`` on this
  # node, so the same no-arg handler closes the vector editor whether
  # the trigger comes from a real keystroke (production) or a
  # ``node.fireEvent("keydown")`` call (headless tests).
  let escKeyNode = ui(r):
    tdiv(`data-shell-escape-key` = "true",
          position = "absolute", width = "0", height = "0",
          overflow = "hidden", `aria-hidden` = "true")
  r.appendChild(shellRoot, escKeyNode)
  r.addEventListener(escKeyNode, "keydown", proc() =
    if vm.activeView.val == evVectorEditor:
      vm.closeVectorEditor())
  when isDomViewHost(E):
    {.emit: ["""
      (function () {
        const node = """, escKeyNode, """;
        if (!node || node.__isonimEscBound) return;
        node.__isonimEscBound = true;
        function escape(event) {
          if (event.key !== 'Escape') return;
          const ev = new Event('keydown', { bubbles: false });
          node.dispatchEvent(ev);
        }
        document.addEventListener('keydown', escape);
        node.__isonimEscapeCleanup = () => document.removeEventListener('keydown', escape);
      })();
    """].}

    onCleanup proc() =
      {.emit: ["if (", escKeyNode, ".__isonimEscapeCleanup) ", escKeyNode, ".__isonimEscapeCleanup();"].}

    let handleScreenNav = proc(route, storyId, device: cstring) =
      discard vm.openScreenLink($route, $storyId, $device)
    # Registered through the nondet listen seam (`previewListenOn`); the
    # cleanup calls its disposer.
    let screenNavListenOn = previewListenOn
    {.emit: ["""
      (function () {
        const node = """, escKeyNode, """;
        const navigate = """, handleScreenNav, """;
        const listenOn = """, screenNavListenOn, """;
        if (!node || node.__isonimScreenNavBound) return;
        node.__isonimScreenNavBound = true;
        function onMessage(event) {
          const data = event && event.data;
          if (!data || data.type !== 'isonim-open-screen') return;
          if (event.origin && event.origin !== 'null' && event.origin !== window.location.origin) return;
          navigate(String(data.route || ''), String(data.story || ''), String(data.device || ''));
        }
        const dispose = listenOn(window, 'message', onMessage);
        node.__isonimScreenNavCleanup = dispose;
      })();
    """].}

    onCleanup proc() =
      {.emit: ["if (", escKeyNode, ".__isonimScreenNavCleanup) ", escKeyNode, ".__isonimScreenNavCleanup();"].}

  shellRoot
