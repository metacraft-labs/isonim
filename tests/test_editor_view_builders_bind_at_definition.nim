## The editor's exported generic view builders bind their own identifiers.
##
## A Nim generic leaves an identifier that its body does not declare open and
## resolves it where the generic is instantiated. A builder that styles itself
## with a theme token (`borderFaint`, `textSecondary`, ...) without declaring
## or importing it therefore still compiles inside the editor, because every
## caller there happens to declare a token of the same name, and the builder
## silently takes the caller's value. A module without such a token cannot
## instantiate it at all.
##
## This module declares no theme tokens of its own -- no `border*`, `text*`,
## `bg*`, `accent*`, `surface*` or `fg*` constants or variables -- and imports
## no module that exports them (such as `chat_theme` or `shell`). Each test
## below instantiates one exported builder, so a builder whose body uses an
## identifier it does not declare makes this module fail to compile, naming
## that identifier. Keep it that way: adding a token here, or importing a
## module that exports one, hides exactly the defect this test exists to find.
##
## It imports no `isonim/core/computation` of its own: the `ui` blocks in
## these builders bind their render effects where they are written, which
## `test_ui_block_effects_bind_at_definition` checks directly.
##
## Each call carries one cheap assertion that it produced a node, so the
## instantiation is used and the test is not vacuous.
##
## The large views that need a full `EditorVM` or a workspace are not
## instantiated here; they are compiled by their callers and by the suites
## that build a view model.
##
## Mock use: `MockRenderer` / `MockNode` (`isonim/testing/mock_dom`) stand in
## for a renderer, because what is under test is whether the production
## builders compile against a renderer that supplies no tokens, not how a
## particular backend draws them. The builders themselves are the production
## code, unchanged.
import std/[options, tables, unittest]
import isonim/core/[owner, signals]
import isonim/testing/mock_dom
import isonim/editor/types
import isonim/editor/user_project_vms
import isonim/components/task_manager
import isonim/editor/views/choice_row
import isonim/editor/views/controls
import isonim/editor/views/task_views
import isonim/editor/views/preview_chrome
import isonim/editor/views/spec_comment_popover
import isonim/editor/views/spec_editor_toolbar
import isonim/editor/views/widgets/advanced_controls
import isonim/editor/views/widgets/choice_group
import isonim/editor/views/widgets/color_popover
import isonim/editor/views/widgets/property_actions
import isonim/editor/views/widgets/property_commit
import isonim/editor/views/widgets/property_row
import isonim/editor/views/widgets/variable_chip

type R = MockRenderer
type N = MockNode

proc host(r: R): N = r.createElement("div")

proc sampleOptions(): seq[CompactChoiceOption] =
  @[CompactChoiceOption(label: "One", enabled: true, onChoose: proc() = discard),
    CompactChoiceOption(label: "Two", enabled: true, onChoose: proc() = discard),
    CompactChoiceOption(label: "Three", enabled: false)]

suite "Compact choice builders":
  test "row, static and reactive":
    createRoot do (dispose: proc()):
      let r = R()
      check renderCompactChoiceRow[R, N](r, "Label", "Choices",
        sampleOptions(), visibleLimit = 1).root != nil
      check renderCompactChoiceRow[R, N](r, "Label", "Choices",
        proc(): seq[CompactChoiceOption] = sampleOptions(), visibleLimit = 1).root != nil
      dispose()

  test "column, static and reactive":
    createRoot do (dispose: proc()):
      let r = R()
      check renderCompactChoiceColumn[R, N](r, "Choices", sampleOptions(),
        visibleLimit = 1).root != nil
      check renderCompactChoiceColumn[R, N](r, "Choices",
        proc(): seq[CompactChoiceOption] = sampleOptions(), visibleLimit = 1).root != nil
      dispose()

  test "keyboard activation":
    createRoot do (dispose: proc()):
      let r = R()
      let node = r.host()
      var calls = 0
      bindChoiceKeyboard[R, N](r, node, true, proc() = inc calls)
      node.fireEventWith("keydown", MockEvent(key: "Enter"))
      check calls == 1
      dispose()

suite "Editing controls":
  test "scrub input, colour picker, bezier, shadow, radius and dial":
    createRoot do (dispose: proc()):
      let r = R()
      check renderScrubInput[R, N](r, "W", "10", "px") != nil
      check renderColorPicker[R, N](r, "#112233") != nil
      check renderBezierEditor[R, N](r, 0.25, 0.1, 0.25, 1.0) != nil
      check renderShadowEditor[R, N](r, "0", "1", "2", "0", "#000000") != nil
      check renderBorderRadiusEditor[R, N](r, "1", "2", "3", "4") != nil
      check renderRotationDial[R, N](r, "45") != nil
      dispose()

suite "Toolbar widgets":
  test "segmented and chevron choice groups":
    createRoot do (dispose: proc()):
      let r = R()
      let segmented = r.host()
      mountSegmentedChoice[R, N](r, segmented,
        createSegmentedChoiceVM(@["View", "Edit"]), proc(i: int) = discard)
      check segmented.children.len > 0
      let chevron = r.host()
      mountChevronChoice[R, N](r, chevron,
        createChevronChoiceVM(@["A", "B"], initialIndex = 0),
        proc(i: int) = discard)
      check chevron.children.len > 0
      dispose()

  test "history button":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      mountHistoryButton[R, N](r, parent, createHistoryButtonVM(),
        proc() = discard)
      check parent.children.len > 0
      dispose()

suite "Inspector widgets":
  test "variable chip":
    createRoot do (dispose: proc()):
      let r = R()
      let binding = VariableBinding(state: vbsBound,
        variableKey: "color/surface", resolvedValue: "#0F172A")
      check mountVariableChip[R, N](r, r.host(),
        variableChipConfig(binding = binding)) != nil
      dispose()

  test "property row, singly and paired":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      check mountPropertyRow[R, N](r, parent, propertyRowColor("Fill",
        createSignal("#112233"), createSignal(1.0))) != nil
      let pair = mountPropertyRowPair[R, N](r, parent,
        propertyRowColor("Left", createSignal("#000000"), createSignal(1.0)),
        propertyRowColor("Right", createSignal("#FFFFFF"), createSignal(1.0)))
      check pair.left != nil and pair.right != nil
      let input = r.createElement("input")
      attachNumericKeySteps[R, N](r, input, 1.0)
      check parent.children.len > 0
      dispose()

  test "property actions menu":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      let menu = mountPropertyActionsMenu[R, N](r, parent, r.host(),
        PropertyActionsConfig(name: "Fill"))
      check menu.root != nil
      dispose()

  test "colour popover":
    createRoot do (dispose: proc()):
      let r = R()
      check mountColorPopover[R, N](r, r.host(), r.host(),
        createColorPopoverState(), proc(): string = "#112233",
        proc(value: string): bool = true) != nil
      dispose()

  test "advanced-control status, scope note, availability and number field":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      mountEditorStatus[R, N](r, parent, newCompoundEditorStatus(),
        "data-status")
      mountScopeNote[R, N](r, parent, "width", InspectorRowWiring(), "Width")
      check parent.children.len == 2
      let button = r.createElement("button")
      setButtonAvailability[R, N](r, button, "Not now", "Apply")
      check button.attributes.getOrDefault("aria-disabled") == "true"
      check mountCompoundNumberField[R, N](r, parent, CompoundNumberField(
        label: "X", ariaLabel: "X offset", unit: "px", step: 1.0,
        shown: proc(): string = "0px",
        commit: proc(text: string): bool = true,
        reason: proc(): string = "",
        generation: proc(): int = 0)) != nil
      dispose()

suite "Spec pane chrome":
  test "comment popover and formatting toolbar":
    createRoot do (dispose: proc()):
      let r = R()
      let parent = r.host()
      mountCommentPopover[R, N](r, parent, createCommentPopoverVM(),
        proc(draft: CommentDraft; cb: proc(success: bool; reason: string)) =
          cb(true, ""))
      mountSpecEditorToolbar[R, N](r, parent, createSpecEditorToolbarVM(), nil)
      check parent.children.len == 2
      dispose()

suite "Preview task views":
  test "task row and task app":
    createRoot do (dispose: proc()):
      let r = R()
      check renderTaskRow[R, N](r, createTaskRowVM(TaskData(id: 1,
        text: "Task", completed: false)), proc() = discard,
        proc() = discard) != nil
      check renderTaskApp[R, N](r, createTaskAppVM()) != nil
      dispose()
