## The editor's exported generic view builders that take an `EditorVM` bind
## their own identifiers.
##
## A Nim generic leaves an identifier that its body does not declare open and
## resolves it where the generic is instantiated. A builder that styles itself
## with a theme token (`borderFaint`, `textSecondary`, ...) without declaring
## or importing it therefore still compiles inside the editor, because every
## caller there happens to declare a token of the same name, and the builder
## silently takes the caller's value. A module without such a token cannot
## instantiate it at all.
##
## `test_editor_view_builders_bind_at_definition` covers the builders that need
## no view model. This module covers the ones that take an `EditorVM`: it
## builds one with `createEditorVM()` and instantiates each of them against it.
##
## This module declares no theme tokens of its own -- no `border*`, `text*`,
## `bg*`, `accent*`, `surface*` or `fg*` constants or variables. Several view
## modules do export tokens (`shell`, `canvas_mount`, `chat_theme`), so every
## view module is brought in with `from ... import`, naming only the builders
## and the types needed to call them. Nothing a view module exports is then
## visible here unqualified, and a builder whose body uses an identifier it
## does not declare makes this module fail to compile, naming that
## identifier. Keep it that way: adding a token here, or importing a view
## module whole, hides exactly the defect this test exists to find.
##
## `isonim/core/computation` is imported because the `ui` DSL expands into
## calls to `createRenderEffect` that resolve where a builder is
## instantiated, so every instantiating module needs it; it exports no theme
## tokens.
##
## Each call carries one cheap assertion that it produced or mounted a node,
## so the instantiation is used and the test is not vacuous. The assertions say
## nothing about what the builders draw; their own suites cover that.
##
## Not instantiated here:
##
## * `installPreviewSelectionBridge` (`component_edit`): it installs listeners
##   on a live preview frame document, which only a browser provides; it is
##   compiled by `renderComponentEditView`, which this module instantiates.
##
## Mock use: `MockRenderer` / `MockNode` (`isonim/testing/mock_dom`) stand in
## for a renderer, because what is under test is whether the production
## builders compile against a renderer that supplies no tokens, not how a
## particular backend draws them. The builders and the view model are the
## production code, unchanged.
import std/unittest
import isonim/core/[computation, owner, signals]
import isonim/testing/mock_dom
import isonim/editor/types
import isonim/editor/viewmodels
from isonim/editor/views/canvas_mount import CanvasMount, renderCanvasMount,
  bindCanvasOverlayEffect
from isonim/editor/views/chat_panel import renderChatPanel
from isonim/editor/views/component_detail import renderComponentDetail
from isonim/editor/views/component_edit import renderComponentEditView
from isonim/editor/views/design_review_mount import mountHistoryButtonForEditor,
  mountSidebarHistoryButtonForEditor, mountGalleryHostForEditor
from isonim/editor/views/foundations_page import renderFoundationsPage
from isonim/editor/views/inspector_sections import renderLayoutSection,
  renderFillSection, renderEffectsSection, renderStrokeSection,
  renderTransitionsSection
from isonim/editor/views/page_preview import renderPagePreview
from isonim/editor/views/shell import renderSceneGraphPanel, renderSidebar,
  renderPreviewLeftEdge, renderPreviewRightEdge, renderPreviewPane,
  renderInspectorPanel, renderPreviewChromeBar, renderAiAssistantPanel,
  renderEditorShell
from isonim/editor/views/storyboard import renderStoryboardCanvas
from isonim/editor/views/vector_editor import renderVectorEditor
from isonim/editor/views/widgets/property_commit import InspectorRowWiring
from isonim/editor/views/widgets/advanced_controls import mountAdvancedDisclosure
from isonim/editor/views/widgets/exposed_css_rows import mountExposedCssRow,
  mountExposedCssRows
from isonim/editor/views/widgets/gradient_editor import mountGradientContents,
  mountGradientEditor
from isonim/editor/views/widgets/section_appearance import mountSectionAppearance
from isonim/editor/views/widgets/section_box_model import mountSectionBoxModel
from isonim/editor/views/widgets/section_component_props import
  mountSectionComponentProps
from isonim/editor/views/widgets/section_effects import mountSectionEffects
from isonim/editor/views/widgets/section_export import mountSectionExport
from isonim/editor/views/widgets/section_fill import mountSectionFill
from isonim/editor/views/widgets/section_layout import mountSectionLayout
from isonim/editor/views/widgets/section_layout_controls import
  newLayoutControlsFocus, mountLayoutModeExtras, mountLayoutConstraintButton,
  mountLayoutControls
from isonim/editor/views/widgets/section_position import mountSectionPosition
from isonim/editor/views/widgets/section_raw_css import
  createInspectorSectionCss, mountSectionRawCss
from isonim/editor/views/widgets/section_selection_colors import
  mountSectionSelectionColors
from isonim/editor/views/widgets/section_source import mountSectionSource
from isonim/editor/views/widgets/section_state import mountSectionState
from isonim/editor/views/widgets/section_stroke import mountSectionStroke
from isonim/editor/views/widgets/section_typography import
  mountSectionTypography
from isonim/editor/views/widgets/shadow_editor import mountShadowContents,
  mountShadowEditor
from isonim/editor/views/widgets/timing_editor import mountTimingContents,
  mountTimingEditor
from isonim/editor/views/widgets/variable_inline_editor import
  createVariableInlineEditorState, mountVariableInlineEditor
from isonim/editor/views/widgets/variable_picker import
  createVariablePickerState, mountVariablePicker

type R = MockRenderer
type N = MockNode

proc host(r: R): N = r.createElement("div")

# One view model serves every instantiation: the builders read it, and what
# they render from it is not under test.
let vm = createEditorVM()

suite "Shell views":
  test "editor shell and its panes":
    createRoot do (dispose: proc()):
      let r = R()
      check renderEditorShell[R, N](r, vm) != nil
      check renderSidebar[R, N](r, vm) != nil
      check renderSceneGraphPanel[R, N](r, vm) != nil
      check renderInspectorPanel[R, N](r, vm) != nil
      check renderAiAssistantPanel[R, N](r, vm) != nil
      dispose()

  test "preview pane, edges and chrome bar":
    createRoot do (dispose: proc()):
      let r = R()
      check renderPreviewPane[R, N](r, vm) != nil
      check renderPreviewChromeBar[R, N](r, vm) != nil
      discard renderPreviewLeftEdge[R, N](r, vm)
      discard renderPreviewRightEdge[R, N](r, vm)
      dispose()

suite "Page views":
  test "component edit, component detail, foundations and page preview":
    createRoot do (dispose: proc()):
      let r = R()
      check renderComponentEditView[R, N](r, vm) != nil
      check renderComponentDetail[R, N](r, vm) != nil
      check renderFoundationsPage[R, N](r, vm) != nil
      check renderPagePreview[R, N](r, vm) != nil
      dispose()

  test "storyboard, vector editor and chat panel":
    createRoot do (dispose: proc()):
      let r = R()
      check renderStoryboardCanvas[R, N](r, vm) != nil
      check renderVectorEditor[R, N](r, vm) != nil
      check renderChatPanel[R, N](r, vm) != nil
      dispose()

  test "canvas overlay effect":
    createRoot do (dispose: proc()):
      let r = R()
      let mount = renderCanvasMount[R, N](r)
      bindCanvasOverlayEffect[R, N](r, vm, mount)
      check mount.wrapper != nil
      dispose()

suite "Design review mounts":
  test "history buttons and gallery host":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      mountHistoryButtonForEditor[R, N](r, parent, vm)
      mountSidebarHistoryButtonForEditor[R, N](r, parent, vm)
      check parent.children.len > 0
      check mountGalleryHostForEditor[R, N](r, r.host(), vm) != nil
      dispose()

suite "Inspector sections":
  test "legacy section renderers":
    createRoot do (dispose: proc()):
      let r = R()
      check renderLayoutSection[R, N](r, vm) != nil
      check renderFillSection[R, N](r, vm) != nil
      check renderEffectsSection[R, N](r, vm) != nil
      check renderStrokeSection[R, N](r, vm) != nil
      check renderTransitionsSection[R, N](r, vm) != nil
      dispose()

  test "section widgets":
    createRoot do (dispose: proc()):
      let r = R()
      template mounts(body: untyped) =
        block:
          let parent {.inject.} = r.host()
          body
          check parent.children.len > 0
      mounts: mountSectionAppearance[R, N](r, parent, vm)
      mounts: mountSectionComponentProps[R, N](r, parent, vm)
      mounts: mountSectionEffects[R, N](r, parent, vm)
      mounts: mountSectionExport[R, N](r, parent, vm)
      mounts: mountSectionFill[R, N](r, parent, vm)
      mounts: mountSectionLayout[R, N](r, parent, vm)
      mounts: mountSectionPosition[R, N](r, parent, vm)
      mounts: mountSectionSelectionColors[R, N](r, parent, vm)
      mounts: mountSectionSource[R, N](r, parent, vm)
      mounts: mountSectionState[R, N](r, parent, vm)
      mounts: mountSectionStroke[R, N](r, parent, vm)
      mounts: mountSectionTypography[R, N](r, parent, vm)
      mounts: mountSectionBoxModel[R, N](r, parent, vm,
        [InspectorRowWiring(), InspectorRowWiring(), InspectorRowWiring(),
         InspectorRowWiring()])
      dispose()

  test "layout controls":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      let focus = newLayoutControlsFocus()
      let layoutMode = createSignal("flex")
      mountLayoutModeExtras[R, N](r, parent, vm, layoutMode,
        createSignal(""), InspectorRowWiring(), focus)
      mountLayoutConstraintButton[R, N](r, parent, vm, focus)
      mountLayoutControls[R, N](r, parent, vm, layoutMode,
        InspectorRowWiring(), focus)
      check parent.children.len > 0
      dispose()

  test "raw CSS and exposed CSS rows":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      let rows = r.host()
      mountSectionRawCss[R, N](r, parent, rows, vm,
        createInspectorSectionCss(), isLayout, "layout", "Layout")
      mountExposedCssRow[R, N](r, parent, vm, "width", InspectorRowWiring())
      mountExposedCssRows[R, N](r, parent, vm, ["width", "height"])
      check parent.children.len > 0
      dispose()

suite "Inspector editors":
  test "advanced disclosure":
    createRoot do (dispose: proc()):
      let r = R()
      check mountAdvancedDisclosure[R, N](r, r.host(), vm, "box-shadow",
        "Shadow", "shadow", proc(panel: N) = discard) != nil
      dispose()

  test "gradient, shadow and timing editors":
    createRoot do (dispose: proc()):
      let r = R()
      let wiring = InspectorRowWiring()
      let parent = r.host()
      mountGradientContents[R, N](r, r.host(), vm, wiring, wiring, wiring)
      mountGradientEditor[R, N](r, parent, vm, wiring)
      mountShadowContents[R, N](r, r.host(), vm, wiring)
      mountShadowEditor[R, N](r, parent, vm, wiring)
      mountTimingContents[R, N](r, r.host(), vm, wiring)
      mountTimingEditor[R, N](r, parent, vm, wiring)
      check parent.children.len > 0
      dispose()

  test "variable picker and inline editor":
    createRoot do (dispose: proc()):
      let r = R()
      check mountVariablePicker[R, N](r, r.host(), vm,
        createVariablePickerState()) != nil
      check mountVariableInlineEditor[R, N](r, r.host(), vm,
        createVariableInlineEditorState()) != nil
      dispose()
