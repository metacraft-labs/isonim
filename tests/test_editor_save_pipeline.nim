## Every commit path schedules the automatic write, and a write keeps the
## component-property, foundation-token and vector undo history.
##
## Editor spec "Saving" and "Universal Patterns". A catalog-only composition
## with no edit adapter schedules no write (spec "Native project source
## capabilities"); that case uses no adapter at
## all, and its browser half is `tests/test_editor_inline_preview_gui.mjs`.
##
## Edits written together to a rule that holds every declaration on one line
## undo one by one, in fixed orders, with Resets, and in 400 seeded random
## batches compared byte for byte with writing each edit separately. Those
## suites use no mock writer: the editor example's production adapter
## (`demo_workspace.demoVectorEditAdapter`) writes the example's real
## foundation source held in memory, exactly as `main.nim` mounts it. The
## browser half is `tests/test_editor_undo_batch_gui.mjs`.
##
## Mock justification: the workspace adapter below keeps the project files in
## memory instead of on disk. IsoNim cannot depend on the consumer that owns
## the real writer (metacraft-web), and this test must also execute under the
## strict Node JS backend, which has no filesystem. The adapter implements the
## writer contract the framework relies on and nothing more: a plan with an
## expected old value has that value replaced where it occurs exactly once
## (otherwise the patch is refused), and a plan without one is refused, since
## none of these paths produce one. Every other part -- EditorVM, the four
## histories, the journal, the scheduling generation and the workspace
## transaction -- is the production code. The real browser debounce, write
## bridge and consumer writer are exercised by the consumer GUI cases
## `e2e_component_variant_matrix_state_controls_write_real_schema_files`,
## `e2e_component_text_property_updates_panel_header_live_preview`,
## `e2e_canvas_resize_spacing_reorder_and_inline_text` and
## `e2e_canvas_context_menu_commands_are_selection_safe`.
##
## One proposal case ("a writer that would not refuse a value it no longer
## finds …") wraps the example's production writer so it is asked without
## the expected value -- a stand-in for a project writer that does not
## compare values. The example's writer always refuses a value it no longer
## finds, so without it the editor's own fallback reason is unreachable; the
## wrapped writer still does all the writing, and nothing else is replaced.
##
## Some proposal cases add an entry to the example adapter's schema, as a
## host declares entries for its own sources: a class entry for
## border-radius, a host entry onto the card's class rule, an element-local
## entry with no rule (the example's writer has no element-local target, so
## this stands for one, and the writer then states it cannot write it), and
## a host token entry. The example's production writer handles every one of
## them; nothing is replaced.
##
## The shared-owner cases add host entries the same way, for the example's own
## class rule and for a rule of one element added to the source. The example's
## writer names the rule it writes (`WorkspaceEditAdapter.editRule`), which is
## an optional statement: cases about what an entry states by itself clear it,
## as a project's writer that does not make it leaves it. The writer still
## does all the writing.
##
## Two proposal cases give the example's production adapter a review hook
## (`WorkspaceEditAdapter.review`) that rejects one value, as a host's review
## policy would (a spacing scale); the example's own review always passes,
## so a rejection at acceptance is otherwise unreachable. The hook only
## reads the drafted patches; the writer and everything else are the
## production code.
##
## The component-variant refusal cases give the in-memory writer an
## `editRefusal` statement that refuses the one value it is given, and
## records each plan it is asked about, as a project's writer states what it
## cannot write (a writer of one-line `key=value` entries cannot hold a
## value with a line break). The in-memory writer states nothing, and the
## example's writer states nothing against a component's schema value, so
## without it a writer's refusal of a component-variant edit is
## unreachable. The statement reads only the plan and the schema entry it is
## asked about; the writing and everything else are the production code.
##
## The create-story command case marks the in-memory writer as durable
## source control and gives it a compile and a preview reload that succeed,
## because the command is offered only to such a host. The case's commit is
## refused before either would run, so neither is reached.

import std/[options, random, strutils, tables, unittest]

import isonim/core/[batch, computation, owner, signals]
import isonim/editor/refusal_log
import isonim/editor/types
import isonim/editor/viewmodels
import isonim/editor/workspace
import isonim/editor/demo_workspace
import isonim/editor/views/widgets/property_commit
from isonim/editor/control import nil

const ComponentFile = "components.schema"
const TokenFile = "tokens.schema"
const SymbolFile = "symbols.schema"
const ComponentOriginal =
  "badge.tone=neutral\nbadge.label=Customers\nbadge.loading=false\n" &
  "badge.gap=4px\n"
const TokenOriginal = "space.card=16px\n"

type MemoryProject = ref object
  files: Table[string, string]
  writes: int

proc memoryAdapter(project: MemoryProject): WorkspaceEditAdapter =
  result = WorkspaceEditAdapter(bridgeLabel: "in-memory project writer",
    schema: @[
      WorkspaceEditableSchemaEntry(key: "fixture.components",
        kind: wskComponentVariant, file: ComponentFile, path: "components",
        property: ""),
      WorkspaceEditableSchemaEntry(key: "fixture.tokens", kind: wskToken,
        file: TokenFile, path: "tokens", property: ""),
      WorkspaceEditableSchemaEntry(key: "symbols.safe.svg",
        kind: wskSvgSymbol, file: SymbolFile, path: "symbols.safe.svg",
        property: "svgContent")])
  result.readFile = proc(file: string): WorkspaceReadResult =
    WorkspaceReadResult(ok: file in project.files,
      content: project.files.getOrDefault(file))
  result.writeFile = proc(file, content: string): WorkspaceOperationResult =
    project.files[file] = content
    inc project.writes
    WorkspaceOperationResult(ok: true)
  result.patchFile = proc(plan: SourceEditPlan; content: string;
      schema: WorkspaceEditableSchemaEntry): WorkspacePatchResult =
    let file = if plan.file.len > 0: plan.file else: schema.file
    if plan.expectedOldValue.len == 0 or
        content.count(plan.expectedOldValue) != 1:
      return WorkspacePatchResult(ok: false, diagnostics: @[
        WorkspaceEditDiagnostic(kind: wedSourceConflict,
          message: "expected value is not unique in " & file, file: file)])
    WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(file: file,
      beforeContent: content,
      afterContent: content.replace(plan.expectedOldValue, plan.newValue)))

let badgeStory = StoryRef(group: "Operational components",
  name: "Status badge", kind: skComponent)

proc badgeVariant(): ComponentVariantDefinition =
  proc prop(name: string; kind: ComponentPropertyKind; value: string;
      options: seq[string]; line: int): ComponentPropertyDefinition =
    ComponentPropertyDefinition(name: name, kind: kind, value: value,
      options: options, sourceFile: ComponentFile, sourceLine: line,
      schemaKey: "badge." & name, constructor: "badgeSchema",
      documentation: "Badge " & name & ".", usageGuidance: "Schema-backed.")
  ComponentVariantDefinition(component: "StatusBadge", variantKey: "default",
    story: badgeStory, fixtureName: "badge.default", metadataName: "Default",
    properties: @[
      prop("tone", cpkEnum, "neutral",
        @["neutral", "success", "warning", "danger"], 1),
      prop("label", cpkText, "Customers", @[], 2)],
    stateControls: @[ComponentStateControl(key: "loading", kind: cskLoading,
      label: "loading", value: "false", options: @["false", "true"],
      story: badgeStory, fixtureName: "badge.loading",
      sourceFile: ComponentFile, sourceLine: 3,
      schemaKey: "badge.states.loading")])

const SafeSvg =
  "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 32 32\"><rect id=\"box\" x=\"4\" y=\"4\" width=\"12\" height=\"12\" fill=\"#111827\" /></svg>"

proc newEditor(project: MemoryProject): EditorVM =
  project.files[ComponentFile] = ComponentOriginal
  project.files[TokenFile] = TokenOriginal
  result = createEditorVM(newEditorWorkspace(
    title = "save pipeline",
    storyGroups = @[StoryGroup(name: badgeStory.group, kind: badgeStory.kind,
      expanded: true, items: @[StoryItem(name: badgeStory.name,
        kind: badgeStory.kind, group: badgeStory.group)])],
    componentVariants = @[badgeVariant()],
    foundationTokens = @[FoundationTokenEntry(key: "space.card",
      kind: ftkSpacingScale, value: "16px", sourceFile: TokenFile,
      sourceLine: 1, schemaKey: "tokens.space.card", property: "space.card",
      affectedStories: @[badgeStory])],
    vectorSymbols = @[VectorSymbol(name: "Safe", category: "Icons",
      svgContent: SafeSvg, width: 32, height: 32)],
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: true),
    editAdapter = memoryAdapter(project),
    initialStory = some(badgeStory)))

proc openVector(vm: EditorVM; project: MemoryProject) =
  ## Open the symbol with its file holding what the symbol list holds: the
  ## content the symbol was loaded from (editor spec "Symbols"). An edit
  ## expects that content in the file, and the writer refuses otherwise.
  check vm.selectVectorSymbol(0)
  project.files[SymbolFile] = vm.vectorEditor.symbols.val[0].svgContent

proc save(vm: EditorVM) =
  ## What the browser layer's debounce does when it fires: `eckSave`.
  check vm.inspector.pendingSourceEdits.val.len > 0
  check vm.runEditorCommand(eckSave).status == ecsSucceeded
  check vm.inspector.pendingSourceEdits.val.len == 0
  check vm.workspaceEditDiagnostics.val.len == 0

proc tone(vm: EditorVM): string =
  for prop in vm.variants.variants.val[0].properties:
    if prop.name == "tone":
      return prop.value

proc token(vm: EditorVM): string =
  for t in vm.foundations.tokens.val:
    if t.key == "space.card":
      return t.value

func badgeGap(value: string): PropertyInfo =
  ## A value-verified inspector property: authored in the file, so its plan
  ## carries the old value as its expectation.
  PropertyInfo(name: "gap", value: value, origin: poConstant,
    originDetail: "class:badge", sourceFile: ComponentFile, sourceLine: 4,
    schemaKey: "badge.gap", directStyleAllowed: true)

proc selectBadge(vm: EditorVM) =
  check vm.selectInspectorElement(ElementRef(id: "badge", tag: "span",
    sourceKey: "badge", schemaKey: "badge", sourceFile: ComponentFile,
    sourceLine: 4, properties: @[badgeGap("4px")]))

proc gap(vm: EditorVM): string =
  for prop in vm.inspector.selectedElement.val.properties:
    if prop.name == "gap":
      return prop.value

proc editGap(vm: EditorVM; value: string) =
  let edited = vm.editCssProperty("gap", value, pesLocal)
  check edited.status == pesAccepted
  check edited.sourceEdit.expectedOldValue.len > 0

func topbarPad(value: string): PropertyInfo =
  PropertyInfo(name: "padding-top", value: value, origin: poConstant,
    originDetail: "computed:padding-top", sourceFile: ComponentFile,
    sourceLine: 1, schemaKey: "dom.topbar.padding-top",
    directStyleAllowed: true)

suite "Every commit path schedules the automatic write":
  test "a component property commit schedules a write":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.autoSaveGeneration.val == 0
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.autoSaveGeneration.val == 1
      # And what it schedules writes the value.
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      dispose()

  test "a component state commit schedules a write":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentStateControl("StatusBadge", "default", "loading",
        "true").status == pesAccepted
      check vm.autoSaveGeneration.val == 1
      dispose()

  test "a foundation token commit schedules a write":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      check vm.autoSaveGeneration.val == 1
      dispose()

  test "a vector commit schedules a write":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.openVector(project)
      let before = vm.autoSaveGeneration.val
      check vm.setVectorObjectProperty(VectorPropertyEditRequest(
        objectId: "box", kind: vpkFill, value: "#22C55E")).ok
      check vm.autoSaveGeneration.val == before + 1
      dispose()

  test "a canvas command commit schedules a write":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
        sourceKey: "dom.topbar", schemaKey: "dom.topbar",
        sourceFile: ComponentFile, sourceLine: 1,
        properties: @[topbarPad("0px")]))
      check vm.applyDirectCanvasSpacing("padding-top", "8px").ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.autoSaveGeneration.val == 1
      dispose()

  test "a refused component commit schedules nothing":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "purple").status == pesRejected
      check vm.autoSaveGeneration.val == 0
      dispose()

  test "a commit staged with no adapter ready schedules nothing":
    ## Same rule as the inspector row: the edit is staged and reported where
    ## it was made; a scheduled save would only fail in the status bar.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      # A workspace with an adapter reports ready; this is the state the
      # browser host is in until its write bridge answers.
      vm.sourceAdapterReady.val = false
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.autoSaveGeneration.val == 0
      check vm.sourceNotReadyText() == "The editor can't write to this project."
      dispose()

  test "a preview-only composition with no edit adapter schedules nothing":
    ## A catalog-only host (spec "Native project source capabilities") keeps
    ## preview-only edits and never claims persistence. Its catalog makes the
    ## VM ready, but there is no adapter, so any write the debounce started
    ## could only be refused -- and that refusal is knowable at the act.
    ## Every commit path still admits and stages the edit; none schedules.
    createRoot proc(dispose: proc()) =
      let vm = createEditorVM(newEditorWorkspace(
        title = "catalog only",
        storyGroups = @[StoryGroup(name: badgeStory.group,
          kind: badgeStory.kind, expanded: true, items: @[StoryItem(
            name: badgeStory.name, kind: badgeStory.kind,
            group: badgeStory.group)])],
        permissions = EditorWorkspacePermissions(readSource: true,
          writeSource: true),
        initialStory = some(badgeStory)))
      check vm.workspaceEditAdapter.isNil
      # What `source_browser`'s catalog reply sets for this composition.
      vm.sourceAdapterReady.val = true
      vm.selectBadge()
      let outcome = vm.commitInspectorValue("gap", "8px", sskLocalInstance)
      check outcome.ok
      check vm.gap() == "8px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.inspector.undoStack.val.len == 1
      check vm.autoSaveGeneration.val == 0
      # The other funnel (`scheduleStagedWrite`) gates the same way.
      check vm.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
        sourceKey: "dom.topbar", schemaKey: "dom.topbar",
        sourceFile: ComponentFile, sourceLine: 1,
        properties: @[topbarPad("0px")]))
      check vm.applyDirectCanvasSpacing("padding-top", "8px").ok
      check vm.inspector.pendingSourceEdits.val.len == 2
      check vm.autoSaveGeneration.val == 0
      # Nothing ran, so nothing failed: the stage still says "dirty".
      check vm.workspaceEditStage.val != wesFailed
      check vm.workspaceEditDiagnostics.val.len == 0
      check vm.saveIndicator().state != sisFailed
      dispose()

  test "the same commit with an adapter installed schedules its write":
    ## Positive twin of the case above, so it cannot pass by never
    ## scheduling anything.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      check vm.commitInspectorValue("gap", "8px", sskLocalInstance).ok
      check vm.autoSaveGeneration.val == 1
      vm.save()
      check project.files[ComponentFile].contains("badge.gap=8px")
      dispose()

suite "A write keeps component, foundation and vector history":
  test "component property: undo after the write restores the file":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      let afterEdit = project.files[ComponentFile]
      check afterEdit == ComponentOriginal.replace("tone=neutral",
        "tone=success")
      check vm.variants.undoStack.val.len == 1
      check vm.commandAvailable(eckUndo)

      let generation = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "neutral"
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.inspector.pendingSourceEdits.val[0].restoreWrite.recorded
      # Undoing after a write is itself an edit, so it saves like one.
      check vm.autoSaveGeneration.val == generation + 1
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      check vm.variants.redoStack.val.len == 1

      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.tone == "success"
      vm.save()
      check project.files[ComponentFile] == afterEdit

      # And back again through the redone write.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "component property: undo before the write lands writes nothing":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.tone == "neutral"
      check project.writes == 0
      dispose()

  test "two edits to one property written together undo one at a time":
    ## Both choices are written in history order, each as its own write, as
    ## if each had been written on its own. Undoing the second must not leave
    ## the model showing the first value while the file holds the original.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "warning").status == pesAccepted
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=warning")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "success"
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "neutral"
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "undoing an unwritten edit leaves the one before it staged and scheduled":
    ## Two choices inside the debounce: each keeps its own plan, in history
    ## order. Undoing the second before anything is written withdraws only its
    ## plan; the first stays staged and is written.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "warning").status == pesAccepted
      check vm.inspector.pendingSourceEdits.val.len == 2
      let generation = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "success"
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.inspector.pendingSourceEdits.val[0].newValue == "success"
      check vm.autoSaveGeneration.val > generation
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      dispose()

  test "foundation token: undo after the write restores the file":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n"
      check vm.foundations.undoStack.val.len == 1
      # Kept history is not unsaved work.
      check not vm.foundations.isDirty.val
      let generation = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "16px"
      check vm.autoSaveGeneration.val == generation + 1
      vm.save()
      check project.files[TokenFile] == TokenOriginal
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n"
      dispose()

  test "vector: undo after the write restores the file":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.openVector(project)
      let original = project.files[SymbolFile]
      check vm.setVectorObjectProperty(VectorPropertyEditRequest(
        objectId: "box", kind: vpkFill, value: "#22C55E")).ok
      vm.save()
      let edited = project.files[SymbolFile]
      check edited.contains("#22C55E")
      # The file holds the edited symbol alone, as it is listed: loading it
      # again gives its one shape once, with the edit (editor spec
      # "Symbols"), not the shape beside a copy of the content it replaced.
      check edited == vm.vectorEditor.symbols.val[0].svgContent
      check not edited.contains("<symbol")
      check edited.count("<rect") == 1
      let reloaded = importVectorDocumentSvg(vm.vectorEditor.symbols.val[0],
        edited)
      check reloaded.objects.len == 1
      check reloaded.objects[0].fill == "#22C55E"
      check vm.vectorEditor.undoStack.val.len == 1
      check not vm.vectorEditor.isDirty.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[SymbolFile] == original
      check original == SafeSvg
      check vm.vectorEditor.symbols.val[0].svgContent == original
      check not vm.vectorEditor.document.val.exportVectorDocumentSvg.contains(
        "#22C55E")
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.save()
      check project.files[SymbolFile] == edited
      dispose()

  test "revert discards only what is not written":
    ## Revert used to restore the first history entry and clear the stacks,
    ## which was right only while a write emptied them. With history kept it
    ## would put the model back past a value that is on disk.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "warning").status == pesAccepted
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check vm.editFoundationToken("space.card", "32px").status == pesAccepted
      check vm.runEditorCommand(eckRevert).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.token == "24px"
      check vm.tone == "warning"
      check vm.foundations.undoStack.val.len == 1
      check vm.variants.undoStack.val.len == 2
      check project.files[TokenFile] == "space.card=24px\n"
      dispose()

  test "revert after an unwritten undo puts the written value back":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "neutral"
      # The undo is staged but not written; discarding it leaves the file as
      # it is, so the model must say what the file says.
      check vm.runEditorCommand(eckRevert).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.tone == "success"
      check project.files[ComponentFile].contains("badge.tone=success")
      check vm.variants.undoStack.val.len == 1
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

suite "One undo timeline across the editor's histories":
  test "undo and redo follow recency, not the kind of edit":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      vm.editGap("8px")
      vm.save()
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      # Most recent first: the token, then the inspector edit, then the tone.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "16px"
      check vm.gap == "8px"
      check vm.tone == "success"
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.gap == "4px"
      check vm.tone == "success"
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "neutral"
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      check project.files[TokenFile] == TokenOriginal
      # Redo replays them in the order they were made.
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.tone == "success"
      check vm.gap == "4px"
      vm.save()
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.gap == "8px"
      check vm.token == "16px"
      vm.save()
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.token == "24px"
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      check project.files[ComponentFile].contains("badge.gap=8px")
      check project.files[TokenFile] == "space.card=24px\n"
      dispose()

  test "a new edit of any kind ends redo":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check vm.commandAvailable(eckRedo)
      vm.editGap("8px")
      vm.save()
      check not vm.commandAvailable(eckRedo)
      check vm.runEditorCommand(eckRedo).status != ecsSucceeded
      check vm.tone == "neutral"
      check vm.inspector.pendingSourceEdits.val.len == 0
      # Undo still walks back the inspector edit, then nothing else redoes.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.gap == "4px"
      dispose()

suite "Redo after a write":
  test "component: two choices written together, undone, then redone":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "warning").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      # The earlier choice was written after this edit's undo, so the undo's
      # receipt no longer describes the file. Redo still has to work.
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.tone == "warning"
      vm.save()
      check project.files[ComponentFile] ==
        ComponentOriginal.replace("tone=neutral", "tone=warning")
      # And the history stays walkable both ways.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.save()
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] ==
        ComponentOriginal.replace("tone=neutral", "tone=warning")
      dispose()

  test "inspector: two edits written together, undone, then redone":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.editGap("12px")
      vm.save()
      check project.files[ComponentFile].contains("badge.gap=12px")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check vm.gap == "8px"
      check project.files[ComponentFile].contains("badge.gap=8px")
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.gap == "12px"
      vm.save()
      check project.files[ComponentFile] ==
        ComponentOriginal.replace("gap=4px", "gap=12px")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "a redo whose value is gone is refused at the keystroke":
    ## Someone else changed the line the undo restored. Nothing identifies
    ## where the redo should write, so it is refused before anything moves,
    ## and the reason is shown.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      project.files[ComponentFile] =
        ComponentOriginal.replace("tone=neutral", "tone=danger")
      let refused = vm.runEditorCommand(eckRedo)
      check refused.status == ecsFailed
      check refused.diagnostic.contains("Redo refused")
      check vm.workspaceEditDiagnostics.val.len == 1
      check vm.tone == "neutral"
      check vm.variants.redoStack.val.len == 1
      check vm.inspector.pendingSourceEdits.val.len == 0
      check project.files[ComponentFile] ==
        ComponentOriginal.replace("tone=neutral", "tone=danger")
      dispose()

proc wanderlustVm(foundation: ref string): EditorVM =
  ## The editor example exactly as `main.nim` mounts it: its production
  ## writer over its foundation source, whose `.long-tail-card` rule holds
  ## every declaration on one line.
  let vector = new(string)
  vector[] = "<svg/>"
  result = createEditorVM(newEditorWorkspace(
    title = "Wanderlust batched write",
    storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
      expanded: true, items: @[StoryItem(name: "Default", kind: skComponent,
        group: "DestinationCard")])],
    initialStory = some(StoryRef(group: "DestinationCard", name: "Default",
      kind: skComponent, index: 0)),
    foundationTokens = demoFoundationTokens(),
    designSystemSchema = demoDesignSystemSchema(),
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: true),
    editAdapter = demoVectorEditAdapter(vector, foundation)))
  check result.selectInspectorElement(demoInspectorElement())

func longTailWith(edits: openArray[(string, string)]): string =
  ## The example's source with each `(property, value)` set in the
  ## `.long-tail-card` rule, in place (value "" removes the declaration).
  ## A property is never set again after it is removed here.
  result = DemoFoundationInitialSource
  var current = initTable[string, string]()
  for (p, v) in DemoClassValues:
    current[p] = v
  for (property, value) in edits:
    result = result.replace(" " & property & ": " & current[property] & ";",
      if value.len == 0: "" else: " " & property & ": " & value & ";")
    current[property] = value

template walkBatchedEdits(batch: seq[(string, string)];
    writeEachStep: bool) =
  ## Commit ``edits`` inside one debounce window, write once, then undo each
  ## one and redo each one. Every step must leave the file exactly where
  ## writing each edit separately would.
  ## A template, so its checks belong to the test that expands it.
  let edits = batch
  createRoot proc(dispose: proc()) =
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    let vm = wanderlustVm(foundation)
    for (property, value) in edits:
      let committed = vm.commitInspectorValue(property, value, sskSharedClass)
      check committed.ok
      check committed.message == ""
    vm.save()
    # The file after the first k edits, applied in history order, so a later
    # edit of the same property wins.
    var states: seq[string] = @[]
    for k in 0 .. edits.len:
      states.add longTailWith(edits[0 ..< k])
    check foundation[] == states[^1]
    for k in countdown(edits.len - 1, 0):
      let undone = vm.runEditorCommand(eckUndo)
      check undone.status == ecsSucceeded
      check undone.diagnostic == ""
      if writeEachStep or k == 0:
        vm.save()
        check foundation[] == states[k]
    check foundation[] == DemoFoundationInitialSource
    for k in 1 .. edits.len:
      let redone = vm.runEditorCommand(eckRedo)
      check redone.status == ecsSucceeded
      check redone.diagnostic == ""
      if writeEachStep or k == edits.len:
        vm.save()
        check foundation[] == states[k]
    check foundation[] == states[^1]
    # And the history stays walkable back to the start after the redo.
    for k in countdown(edits.len - 1, 0):
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check foundation[] == states[k]
    check foundation[] == DemoFoundationInitialSource
    dispose()

suite "Edits written together undo one by one on a one-line rule":
  ## Editor spec "Saving": undoing an edit already written stages an edit that
  ## restores exactly the lines that write replaced, and edits made within one
  ## debounce window undo one by one, as they do when each is written
  ## separately.
  const orders = [
    @[("overflow", "hidden"), ("flex-wrap", "wrap"), ("overflow", "scroll")],
    @[("flex-wrap", "wrap"), ("overflow", "hidden"), ("overflow", "scroll")],
    @[("overflow", "hidden"), ("overflow", "scroll"), ("flex-wrap", "wrap")]]
  for order in orders:
    test "batched " & $order & ", a write after each undo and redo":
      walkBatchedEdits(order, writeEachStep = true)
    test "batched " & $order & ", one write after all undos and redos":
      walkBatchedEdits(order, writeEachStep = false)

  test "a Reset between two edits of the same property, batched":
    walkBatchedEdits(@[("overflow", "hidden"), ("flex-wrap", "wrap"),
      ("overflow", ""), ("aspect-ratio", "4 / 3")], writeEachStep = true)

  test "a Reset replacing a batched edit, then another edit, batched":
    walkBatchedEdits(@[("flex-wrap", "wrap"), ("overflow", "hidden"),
      ("flex-wrap", ""), ("overflow", "scroll")], writeEachStep = true)

  test "later edits that put values back, batched":
    # Review residual R3: the third and fourth edits put back the values the
    # first and second replaced.
    walkBatchedEdits(@[("overflow", "hidden"), ("aspect-ratio", "4 / 3"),
      ("aspect-ratio", "auto"), ("overflow", "visible")], writeEachStep = true)
    walkBatchedEdits(@[("overflow", "hidden"), ("aspect-ratio", "4 / 3"),
      ("aspect-ratio", "auto"), ("overflow", "visible")], writeEachStep = false)

  test "a written Reset, then the property set twice in one batch":
    # Review residual R4: the second value used to be checked against the
    # first, which was never written, and the write was refused.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("aspect-ratio", "", sskSharedClass).ok
      vm.save()
      let reset = DemoFoundationInitialSource.replace(" aspect-ratio: auto;", "")
      check foundation[] == reset
      check vm.commitInspectorValue("aspect-ratio", "4 / 3", sskSharedClass).ok
      check vm.commitInspectorValue("aspect-ratio", "auto", sskSharedClass).ok
      vm.save()
      # Inserted before the rule's closing brace, then rewritten in place,
      # exactly as two separate writes leave it.
      let set = reset.replace(" background-repeat: repeat; }",
        " background-repeat: repeat; aspect-ratio: auto; }")
      check foundation[] == set
      for want in [set.replace("aspect-ratio: auto", "aspect-ratio: 4 / 3"),
          reset, DemoFoundationInitialSource]:
        check vm.runEditorCommand(eckUndo).status == ecsSucceeded
        vm.save()
        check foundation[] == want
      for want in [reset, set.replace("aspect-ratio: auto",
          "aspect-ratio: 4 / 3"), set]:
        check vm.runEditorCommand(eckRedo).status == ecsSucceeded
        vm.save()
        check foundation[] == want
      dispose()

# --- Randomized batches -------------------------------------------------
#
# Ported from the review of this fix (a seeded comparison of batched writes
# against writing each edit separately). Each case commits three to five
# shared-class edits or Resets of four `.long-tail-card` declarations, with
# random writes between them, then undoes every edit and redoes every edit,
# writing after each step or only at the end. The oracle is the same
# commits made and written one at a time, and every step must leave exactly
# its bytes, with no undo, redo, commit or write refused.

const RandomProps = [("overflow", @["hidden", "scroll", "visible", ""]),
  ("flex-wrap", @["wrap", "nowrap", ""]),
  ("aspect-ratio", @["4 / 3", "auto", ""]),
  ("letter-spacing", @["1px", "0px", ""])]

type RandomOutcome = ref object
  counts: CountTable[string]
  failures: seq[string]

proc randomCase(outcome: RandomOutcome; edits: seq[(string, string)];
    cuts: seq[bool]; writeEachStep: bool; tag: string) =
  # The oracle: every edit written on its own. An edit the editor refuses
  # there, or one that leaves the file as it was, is dropped from the case.
  var states: seq[string] = @[]
  var accepted: seq[(string, string)] = @[]
  createRoot proc(dispose: proc()) =
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    let vm = wanderlustVm(foundation)
    states.add foundation[]
    for edit in edits:
      if not vm.commitInspectorValue(edit[0], edit[1], sskSharedClass).ok:
        continue
      if vm.inspector.pendingSourceEdits.val.len > 0:
        discard vm.runEditorCommand(eckSave)
      if foundation[] == states[^1]:
        continue
      accepted.add edit
      states.add foundation[]
    dispose()
  if accepted.len < 2:
    outcome.counts.inc "skipped"
    return
  proc fail(what: string) =
    outcome.failures.add tag & " " & $accepted & " cuts=" & $cuts &
      " writeEachStep=" & $writeEachStep & ": " & what
  proc same(got, want: string; step: string): bool =
    ## Byte for byte: each entry is written in history order, so a batch
    ## leaves exactly the file the separate writes leave.
    if got == want: return true
    fail(step & ": content differs\n  got  " & got & "\n  want " & want)
    false
  createRoot proc(dispose: proc()) =
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    let vm = wanderlustVm(foundation)
    proc write(step: string): bool =
      if vm.inspector.pendingSourceEdits.val.len == 0: return true
      let saved = vm.runEditorCommand(eckSave)
      if saved.status != ecsSucceeded:
        fail(step & ": write refused: " & saved.diagnostic)
        return false
      true
    block walk:
      for i, edit in accepted:
        let committed = vm.commitInspectorValue(edit[0], edit[1], sskSharedClass)
        if not committed.ok:
          fail("commit " & $i & " refused: " & committed.message)
          break walk
        if i < cuts.len and cuts[i] and not write("write after commit " & $i):
          break walk
      if not write("batched write") or
          not same(foundation[], states[^1], "batched write"):
        break walk
      for k in countdown(accepted.len - 1, 0):
        let undone = vm.runEditorCommand(eckUndo)
        if undone.status != ecsSucceeded:
          fail("undo to state " & $k & " refused: " & undone.diagnostic)
          break walk
        if writeEachStep or k == 0:
          if not write("undo to state " & $k) or
              not same(foundation[], states[k], "undo"):
            break walk
      if foundation[] != DemoFoundationInitialSource:
        fail("undoing every edit does not give back the exact original")
        break walk
      for k in 1 .. accepted.len:
        let redone = vm.runEditorCommand(eckRedo)
        if redone.status != ecsSucceeded:
          fail("redo to state " & $k & " refused: " & redone.diagnostic)
          break walk
        if writeEachStep or k == accepted.len:
          if not write("redo to state " & $k) or
              not same(foundation[], states[k], "redo"):
            break walk
      outcome.counts.inc "walked"
    dispose()

suite "Randomized batches undo and redo like separate writes":
  test "seeded batches of edits and Resets on the one-line rule":
    var outcome = RandomOutcome(counts: initCountTable[string]())
    var rng = initRand(20261115)
    for i in 0 ..< 400:
      let length = 3 + rng.rand(2)
      var edits: seq[(string, string)] = @[]
      for j in 0 ..< length:
        let prop = RandomProps[rng.rand(RandomProps.high)]
        edits.add (prop[0], prop[1][rng.rand(prop[1].high)])
      var cuts: seq[bool] = @[]
      for j in 0 ..< length: cuts.add rng.rand(3) == 0
      outcome.randomCase(edits, cuts, writeEachStep = rng.rand(1) == 0,
        tag = "case" & $i)
    echo "    randomized batches: ", outcome.counts
    for failure in outcome.failures:
      echo "    ", failure
    check outcome.failures.len == 0
    check outcome.counts["walked"] > 300

# --- Changes no history entry owns ----------------------------------------

suite "The inspector, the preview and the file agree around an accepted proposal":
  ## Editor spec "Saving": edits, their undo and redo keep the inspector, the
  ## preview and the source in agreement. An accepted agent proposal belongs
  ## to no history entry; it replaces a pending edit to the same declaration,
  ## which is then superseded, and undoing a later edit to that declaration
  ## stages the superseded value again. Through the editor example's
  ## production writer, every step checks the inspector's value, the value
  ## the preview was last asked to show and the file's bytes.
  func overflowIs(value: string): string =
    longTailWith([("overflow", value)])

  proc overflow(vm: EditorVM): string =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == "overflow":
        return prop.value

  proc previewed(vm: EditorVM): (string, string) =
    let request = vm.inspector.previewValueRequest.val
    (request.property, request.value)

  # The helpers that check are templates, so their checks belong to the
  # test that expands them (a check inside a proc does not fail the test).
  template commitOverflow(vm: EditorVM; value: string) =
    block:
      let committed = vm.commitInspectorValue("overflow", value, sskSharedClass)
      check committed.ok
      check committed.message == ""

  proc overflowPlan(value: string): SourceEditPlan =
    ## The plan the inspector's overflow row makes at the shared class
    ## scope, taken from a commit on an identical editor, as an agent
    ## proposal carries it: owned by no history entry.
    let scratch = new(string)
    scratch[] = DemoFoundationInitialSource
    let vm = wanderlustVm(scratch)
    doAssert vm.commitInspectorValue("overflow", value, sskSharedClass).ok
    result = vm.inspector.pendingSourceEdits.val[0]
    result.historyId = 0

  template acceptOverflow(vm: EditorVM; value: string) =
    block:
      var plan = overflowPlan(value)
      plan.oldValue = vm.overflow
      let id = vm.chat.addAgentEditProposal(AgentEditProposal(
        title: "Overflow", summary: "Set overflow to " & value,
        sourceEdits: @[plan], selectedEditIndexes: @[0],
        validity: aepvCurrent))
      let accepted = vm.acceptAgentProposedEdit(id)
      check accepted.ok
      check accepted.diagnostics.len == 0

  template step(vm: EditorVM; command: EditorCommandKind; model: string;
      foundation: ref string; written: string) =
    block:
      let ran = vm.runEditorCommand(command)
      check ran.status == ecsSucceeded
      check ran.diagnostic == ""
      check vm.overflow == model
      check vm.previewed == ("overflow", model)
      if vm.inspector.pendingSourceEdits.val.len > 0:
        vm.save()
      check foundation[] == written
      check vm.overflow == model

  test "a proposal over a pending edit, a later edit, and undo and redo across both":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.commitOverflow("hidden")
      check vm.overflow == "hidden"
      check foundation[] == DemoFoundationInitialSource
      vm.acceptOverflow("scroll")
      check foundation[] == overflowIs("scroll")
      check vm.inspector.undoStack.val[0].superseded
      check vm.overflow == "scroll"
      check vm.previewed == ("overflow", "scroll")
      vm.commitOverflow("auto")
      vm.save()
      check foundation[] == overflowIs("auto")
      check vm.overflow == "auto"
      vm.step(eckUndo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckRedo, "auto", foundation, overflowIs("auto"))
      vm.step(eckUndo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      dispose()

  test "an edit over a written proposal undoes to the proposal's value":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.acceptOverflow("scroll")
      check foundation[] == overflowIs("scroll")
      check vm.overflow == "scroll"
      vm.commitOverflow("hidden")
      vm.save()
      check foundation[] == overflowIs("hidden")
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      dispose()

  test "undoing the superseded edit itself moves no byte and redo writes it over the proposal":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.commitOverflow("hidden")
      vm.acceptOverflow("scroll")
      check vm.overflow == "scroll"
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      check vm.inspector.pendingSourceEdits.val.len == 0
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      dispose()

  test "a Reset after the proposal, undone and redone":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.commitOverflow("hidden")
      vm.acceptOverflow("scroll")
      check vm.overflow == "scroll"
      vm.commitOverflow("")
      vm.save()
      check foundation[] == overflowIs("")
      check vm.overflow == ""
      # Undoing the Reset makes the superseded edit current again.
      vm.step(eckUndo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckRedo, "", foundation, overflowIs(""))
      dispose()

  test "a Reset of a written proposal undoes to the proposal's value":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.acceptOverflow("scroll")
      vm.commitOverflow("")
      vm.save()
      check foundation[] == overflowIs("")
      check vm.overflow == ""
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckRedo, "", foundation, overflowIs(""))
      dispose()

  test "one proposal supersedes two pending edits; redoing both writes them in history order":
    # Each is checked against the value beneath it: the second redo expects
    # the first edit's value, which the first redo wrote, not the
    # proposal's.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.commitOverflow("hidden")
      vm.commitOverflow("scroll")
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.acceptOverflow("auto")
      check foundation[] == overflowIs("auto")
      check vm.overflow == "auto"
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckRedo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckUndo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      dispose()

  test "one proposal supersedes two pending edits; a later edit's undo re-stages them one at a time":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.commitOverflow("hidden")
      vm.commitOverflow("scroll")
      vm.acceptOverflow("auto")
      vm.commitOverflow("visible")
      vm.save()
      check foundation[] == overflowIs("visible")
      vm.step(eckUndo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckUndo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckRedo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckRedo, "visible", foundation, overflowIs("visible"))
      dispose()

  test "a redo of the second superseded edit is checked against history, whatever is selected":
    # Review RV-3: with another element selected the value beneath came
    # from the selection, fell back to the proposal's, and the redo was
    # refused although the file held the first edit's value.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.commitOverflow("hidden")
      vm.commitOverflow("scroll")
      vm.acceptOverflow("auto")
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      vm.step(eckRedo, "hidden", foundation, overflowIs("hidden"))
      check vm.selectInspectorElement(ElementRef(id: "hero", tag: "section",
        sourceKey: "hero", sourceFile: DemoFoundationSource, sourceLine: 1))
      vm.step(eckRedo, "scroll", foundation, overflowIs("scroll"))
      vm.step(eckUndo, "hidden", foundation, overflowIs("hidden"))
      vm.step(eckUndo, "auto", foundation, overflowIs("auto"))
      dispose()

suite "A write tells the preview its source has caught up":
  ## Editor spec "Visual box model" (the preview shows the same values before
  ## the write and after it, and through undo and redo) and "Saving". The
  ## preview keeps the values an inspector commit, an undo or a redo showed,
  ## for a frame rebuilt from a document that predates them. It may forget
  ## them only when that document is recomputed from a source that carries
  ## them, or the next reload puts an older edit back over the file -- and
  ## must NOT forget them on a write that requests no reload, because
  ## `preview.current` still holds the document from before that write and a
  ## rebuild of the frame (View, then Edit) needs them (review of round 1,
  ## V1).
  ##
  ## `EditorVM.previewSourceCaughtUp` is that moment: bumped by a successful
  ## write together with, and before, the reload it requests, and by a native
  ## catalog compiled with nothing pending; not by a write that requests no
  ## reload, a failed write, a staging-only project or a catalog refresh with
  ## edits pending. A canvas gesture keeps no record, so its write always
  ## requests the reload, even together with a commit that showed its value
  ## (review V2). The browser half is
  ## `tests/test_editor_preview_follows_write_gui.mjs`.

  proc caughtUp(vm: EditorVM): int = vm.previewSourceCaughtUp.val

  template seenAtReload(vm: EditorVM): ref seq[int] =
    ## The `previewSourceCaughtUp` value each preview reload request saw:
    ## the bump has to come first, so the reloaded frame finds no record.
    block:
      let seen = new(seq[int])
      var last = vm.livePreviewReloadGeneration.val
      createRenderEffect proc() =
        let generation = vm.livePreviewReloadGeneration.val
        if generation != last:
          last = generation
          seen[].add untrack(proc(): int = vm.previewSourceCaughtUp.val)
      seen

  test "a written commit that showed its value keeps the records":
    # Outside a browser `applyPreviewStyle` reports the value shown, as the
    # preview does for this edit: its write requests no reload, so the
    # preview's document still predates it and nothing may be forgotten.
    # (An undo or a redo is shown by the view's effect on
    # `previewValueRequest`, which a headless VM does not run; the GUI test
    # covers them.)
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let seen = vm.seenAtReload()
      check vm.commitInspectorValue("overflow", "scroll", sskSharedClass).ok
      check vm.previewShowsPendingEdits.val
      vm.save()
      check foundation[].contains("overflow: scroll;")
      check vm.caughtUp == 0
      check seen[].len == 0
      dispose()

  test "a canvas write requests the reload and bumps it first":
    # The canvas handles stage through `applyDirectCanvasOperation` and keep
    # no record; their write is the one whose reload a stale record was put
    # back over.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let seen = vm.seenAtReload()
      let spaced = vm.applyDirectCanvasSpacing("padding", "20px")
      check spaced.ok
      check spaced.diagnostics.len == 0
      check vm.caughtUp == 0
      vm.save()
      check foundation[] != DemoFoundationInitialSource
      check foundation[].contains("20px")
      check vm.caughtUp == 1
      check seen[] == @[1]
      dispose()

  test "a canvas edit written with a commit that showed its value still reloads":
    # Review V2: the commit (or an undo) says the preview is current, but the
    # canvas value is only held by the frame, so the one write that carries
    # both must rebuild the preview's document from the file.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let seen = vm.seenAtReload()
      check vm.commitInspectorValue("overflow", "scroll", sskSharedClass).ok
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.previewShowsPendingEdits.val
      check not vm.previewMissesPendingEdits.val
      check vm.applyDirectCanvasSpacing("padding", "20px").ok
      check vm.previewMissesPendingEdits.val
      vm.save()
      check foundation[].contains("20px")
      check vm.caughtUp == 1
      check seen[] == @[1]
      dispose()

  test "an accepted agent proposal reloads and bumps it":
    createRoot proc(dispose: proc()) =
      let scratch = new(string)
      scratch[] = DemoFoundationInitialSource
      let planner = wanderlustVm(scratch)
      check planner.commitInspectorValue("overflow", "auto", sskSharedClass).ok
      var plan = planner.inspector.pendingSourceEdits.val[0]
      plan.historyId = 0
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let seen = vm.seenAtReload()
      let id = vm.chat.addAgentEditProposal(AgentEditProposal(
        title: "Overflow", summary: "Set overflow to auto",
        sourceEdits: @[plan], selectedEditIndexes: @[0],
        validity: aepvCurrent))
      check vm.acceptAgentProposedEdit(id).ok
      check vm.caughtUp == 1
      check seen[] == @[1]
      dispose()

  test "a failed write does not bump it":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.workspaceEditAdapter.writeFile = proc(file, content: string): WorkspaceOperationResult =
        WorkspaceOperationResult(ok: false, message: "refused")
      check vm.applyDirectCanvasSpacing("padding", "20px").ok
      check vm.runEditorCommand(eckSave).status != ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.caughtUp == 0
      dispose()

  test "a staging-only project does not bump it":
    # Its preview is not rebuilt from what it staged, so the records are
    # still what a rebuilt frame needs -- even for a canvas write.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.workspaceEditAdapter.stagingOnly = true
      check vm.applyDirectCanvasSpacing("padding", "20px").ok
      vm.save()
      check vm.caughtUp == 0
      dispose()

  test "a catalog refresh bumps it only with nothing pending, before its reload":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let seen = vm.seenAtReload()
      var refreshed = newEditorWorkspace(
        title = "Wanderlust batched write",
        storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
          expanded: true, items: @[StoryItem(name: "Default", kind: skComponent,
            group: "DestinationCard")])],
        foundationTokens = demoFoundationTokens(),
        designSystemSchema = demoDesignSystemSchema(),
        permissions = EditorWorkspacePermissions(readSource: true,
          writeSource: true),
        editAdapter = vm.workspaceEditAdapter)
      refreshed.id = vm.workspaceId
      check vm.commitInspectorValue("overflow", "scroll", sskSharedClass).ok
      vm.refreshWorkspaceCatalog(refreshed)
      check vm.caughtUp == 0 # an edit is pending: a rebuilt frame needs it
      check seen[] == @[0]
      vm.save()
      check vm.caughtUp == 0 # written, no reload requested
      vm.refreshWorkspaceCatalog(refreshed)
      check vm.caughtUp == 1
      check seen[] == @[0, 1]
      dispose()

suite "A written removal keeps its preview record":
  ## Editor spec "Visual box model" and "Saving" (Reset is a commit like any
  ## other). A Reset (an empty commit) and an undo that takes a declaration
  ## back out show the removal in the preview, so their write requests no
  ## reload and the preview's document still predates it: the preview must
  ## keep the removal's record (now recorded as the removal from the rule it
  ## was made in, in the browser; `tests/test_editor_reset_rebuild_gui.mjs`).
  ## These cases pin the VM half of that design: such a write neither reloads
  ## nor tells the preview to forget (`previewSourceCaughtUp`), exactly like a
  ## commit of a value.

  test "a written Reset requests no reload and keeps the records":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let reloads = vm.livePreviewReloadGeneration.val
      let reset = vm.commitInspectorValue("overflow", "", sskSharedClass)
      check reset.ok
      check reset.message == ""
      check vm.previewShowsPendingEdits.val
      check not vm.previewMissesPendingEdits.val
      vm.save()
      check not foundation[].contains(" overflow: visible;")
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.previewSourceCaughtUp.val == 0
      dispose()

  test "a written undo of an added declaration requests no reload and keeps the records":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("overflow", "", sskSharedClass).ok
      vm.save()
      check vm.commitInspectorValue("overflow", "hidden", sskSharedClass).ok
      vm.save()
      check foundation[].contains(" overflow: hidden;")
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      # The view's effect on `previewValueRequest` shows the removal (and
      # marks the preview current); a headless VM has no view, so the
      # request is checked instead.
      check vm.inspector.previewValueRequest.val.property == "overflow"
      check vm.inspector.previewValueRequest.val.value == ""
      vm.previewShowsPendingEdits.val = true
      vm.save()
      check not foundation[].contains(" overflow: hidden;")
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.previewSourceCaughtUp.val == 0
      dispose()

const TitleFile = "title.schema"
const TitleOriginal = "title.text=Lisbon by tram\n"
const TitleTextKey = "fixture.title.text"

proc titleEditor(project: MemoryProject): EditorVM =
  ## The save pipeline's editor with a heading selected whose text a story
  ## fixture entry in `TitleFile` owns, so the canvas's inline text gesture
  ## is written there, as a project maps it to its source.
  project.files[ComponentFile] = ComponentOriginal
  project.files[TokenFile] = TokenOriginal
  project.files[TitleFile] = TitleOriginal
  var adapter = memoryAdapter(project)
  adapter.schema.add WorkspaceEditableSchemaEntry(key: TitleTextKey,
    kind: wskStoryFixture, file: TitleFile, path: "title.text",
    story: badgeStory, property: "text")
  let span = SourceSpan(file: TitleFile, line: 1, column: 1, endLine: 1,
    endColumn: TitleOriginal.len)
  result = createEditorVM(newEditorWorkspace(
    title = "save pipeline",
    storyGroups = @[StoryGroup(name: badgeStory.group, kind: badgeStory.kind,
      expanded: true, items: @[StoryItem(name: badgeStory.name,
        kind: badgeStory.kind, group: badgeStory.group)])],
    componentVariants = @[badgeVariant()],
    designSystemSchema = DesignSystemSchema(schemaVersion: 1,
      projectId: "save-pipeline", ownerPackage: "isonim-tests",
      frameworkContract: "isonim-editor-design-schema-v1",
      nodes: @[DesignSchemaNode(key: TitleTextKey, kind: dsnStoryFixture,
        component: "StatusBadge", property: "text", value: "Lisbon by tram",
        sourceSpan: span, stories: @[badgeStory])],
      sourceOwnership: @[DesignSourceOwnership(property: "text",
        schemaKey: TitleTextKey, nodeKey: TitleTextKey, sourceSpan: span)]),
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: true),
    editAdapter = adapter,
    initialStory = some(badgeStory)))
  check result.selectInspectorElement(ElementRef(id: "title", tag: "h1",
    sourceKey: "title", schemaKey: "fixture.title", sourceFile: TitleFile,
    sourceLine: 1, properties: @[PropertyInfo(name: "text",
      value: "Lisbon by tram", origin: poConstant,
      originDetail: "fixture:" & TitleTextKey, sourceFile: TitleFile,
      sourceLine: 1, schemaKey: TitleTextKey, directStyleAllowed: true)]))

suite "An undone value the preview cannot show reloads the preview":
  ## Every edit is undoable, and undo puts back exactly what the edit
  ## replaced: undoing a written edit stages a write that restores it, and
  ## undoing a pending one withdraws it. An undone or redone edit leaves the
  ## preview, not only the file, as it was. An undo or a redo shows the
  ## value it restores through the preview's declaration path; an inline
  ## text edit's `text` is no declaration, so the preview answers that it
  ## could not show it, and is then rebuilt from the source: by the write the
  ## command staged, or, when the command leaves nothing to write, at once.
  ##
  ## The preview view applies `previewValueRequest` and reports whether it
  ## could show the value (`EditorVM.notePreviewValueApplied`). A headless VM
  ## runs no view, so these cases make that report themselves, with the
  ## answer the browser's frame gives -- `text` is not shown, a CSS
  ## declaration is; the browser half, where the frame gives it, is
  ## `tests/test_editor_inline_text_undo_gui.mjs`.

  test "an undone inline text edit is written and its write reloads the preview":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      check vm.applyDirectCanvasInlineText("Porto by river").ok
      vm.save()
      check project.files[TitleFile] == "title.text=Porto by river\n"
      let reloads = vm.livePreviewReloadGeneration.val
      let saves = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.previewValueRequest.val.property == "text"
      check vm.inspector.previewValueRequest.val.value == "Lisbon by tram"
      vm.notePreviewValueApplied(shown = false)
      # A write is coming, and it is what reloads the preview.
      check vm.previewMissesPendingEdits.val
      check vm.autoSaveGeneration.val == saves + 1
      check vm.livePreviewReloadGeneration.val == reloads
      vm.save()
      check project.files[TitleFile] == TitleOriginal
      check vm.livePreviewReloadGeneration.val == reloads + 1
      # And the redo, the same way forwards.
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.inspector.previewValueRequest.val.value == "Porto by river"
      vm.notePreviewValueApplied(shown = false)
      check vm.livePreviewReloadGeneration.val == reloads + 1
      vm.save()
      check project.files[TitleFile] == "title.text=Porto by river\n"
      check vm.livePreviewReloadGeneration.val == reloads + 2
      dispose()

  test "an inline text edit undone before its write reloads the preview at once":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      check vm.applyDirectCanvasInlineText("Faro by sea").ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      let reloads = vm.livePreviewReloadGeneration.val
      let saves = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.previewValueRequest.val.property == "text"
      vm.notePreviewValueApplied(shown = false)
      # Nothing is left to write, so no write would reload the preview: it
      # is reloaded now, from the file the edit never reached.
      check vm.livePreviewReloadGeneration.val == reloads + 1
      check vm.autoSaveGeneration.val == saves
      check not vm.previewMissesPendingEdits.val
      check not vm.previewShowsPendingEdits.val
      check project.files[TitleFile] == TitleOriginal
      check project.writes == 0
      dispose()

  test "with another edit still pending the write reloads the preview":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.applyDirectCanvasInlineText("Faro by sea").ok
      check vm.inspector.pendingSourceEdits.val.len == 2
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 1
      vm.notePreviewValueApplied(shown = false)
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.previewMissesPendingEdits.val
      vm.save()
      check project.files[ComponentFile].contains("badge.tone=success")
      check project.files[TitleFile] == TitleOriginal
      check vm.livePreviewReloadGeneration.val == reloads + 1
      dispose()

  test "a project that only stages edits releases the preview's held values instead":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      vm.workspaceEditAdapter.stagingOnly = true
      check vm.applyDirectCanvasInlineText("Faro by sea").ok
      let reloads = vm.livePreviewReloadGeneration.val
      let releases = vm.previewHoldRelease.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.notePreviewValueApplied(shown = false)
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.previewHoldRelease.val == releases + 1
      dispose()

  test "a CSS value the preview shows is not reloaded, written or withdrawn":
    # Control: the undo of a declaration keeps the declaration path's fast
    # route. Its write requests no reload, and a withdrawn pending edit
    # schedules nothing and reloads nothing.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.previewValueRequest.val.property == "gap"
      vm.notePreviewValueApplied(shown = true)
      check vm.previewShowsPendingEdits.val
      check not vm.previewMissesPendingEdits.val
      vm.save()
      check project.files[ComponentFile].contains("badge.gap=4px")
      check vm.livePreviewReloadGeneration.val == reloads
      vm.editGap("12px")
      let saves = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      vm.notePreviewValueApplied(shown = true)
      check vm.autoSaveGeneration.val == saves
      check vm.livePreviewReloadGeneration.val == reloads
      dispose()

  test "an undo that withdraws the last pending edit leaves no flag for the next write":
    # With nothing left to write, a value the preview showed no longer
    # describes any write. Left set, it told the next write that sets
    # neither flag -- a foundation token edit's, which nothing shows before
    # its write's reload -- that the preview was current, and that write
    # skipped the reload.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      # As the row's commit records a value the preview showed.
      vm.previewShowsPendingEdits.val = true
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      vm.notePreviewValueApplied(shown = true)
      check not vm.previewShowsPendingEdits.val
      check not vm.previewMissesPendingEdits.val
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n"
      check vm.livePreviewReloadGeneration.val == reloads + 1
      dispose()

suite "Revert and Discard show the file in the preview":
  ## Revert and Discard throw away the work that is not written: every
  ## pending edit, and an undo that was staged but not written. Afterwards
  ## the model and the preview show what the file holds, as after undoing
  ## each pending edit -- an undo that withdraws a pending edit shows the
  ## value the file holds, through the preview's declaration path, or by
  ## reloading the preview when that path cannot show it.
  ##
  ## The preview had already been shown each withdrawn edit, and keeps that
  ## value for a frame rebuilt later. Nothing took it back: the preview kept
  ## showing the withdrawn edit, and a rebuilt frame (View, then Edit) showed
  ## a withdrawn CSS value again. Now the inspector asks the preview to show
  ## the value each withdrawn edit leaves, in one request
  ## (`PreviewValueRequest.andThen`), the latest edit's first.
  ##
  ## A headless VM runs no preview view, so these cases answer the request
  ## themselves (`EditorVM.notePreviewValueApplied`) as the browser's frame
  ## does: a CSS declaration is shown, an inline text edit's `text` is not.
  ## The browser half is `tests/test_editor_revert_discard_preview_gui.mjs`.

  test "a pending CSS edit is withdrawn and its value is shown in place":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      # As the row's commit records a value the preview showed.
      vm.previewShowsPendingEdits.val = true
      let generation = vm.inspector.previewValueRequest.val.generation
      let reloads = vm.livePreviewReloadGeneration.val
      let saves = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.gap == "4px"
      let request = vm.inspector.previewValueRequest.val
      check request.generation == generation + 1
      check request.elementId == "badge"
      check request.property == "gap"
      check request.value == "4px"
      check request.andThen.len == 0
      # The declaration path shows it: no reload, nothing written, and no
      # flag left for the next write.
      vm.notePreviewValueApplied(shown = true)
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.autoSaveGeneration.val == saves
      check not vm.previewShowsPendingEdits.val
      check not vm.previewMissesPendingEdits.val
      check project.files[ComponentFile] == ComponentOriginal
      check project.writes == 0
      # The next write that sets no flag of its own still reloads the
      # preview, which alone shows a foundation token edit.
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check vm.livePreviewReloadGeneration.val == reloads + 1
      dispose()

  test "a CSS edit left pending by a failed write is withdrawn the same way":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.workspaceEditAdapter.writeFile = proc(file,
          content: string): WorkspaceOperationResult =
        WorkspaceOperationResult(ok: false, message: "Could not write " &
          file & ": the disk is full.")
      vm.editGap("8px")
      vm.previewShowsPendingEdits.val = true
      check vm.runEditorCommand(eckSave).status == ecsFailed
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.saveIndicator().state == sisFailed
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckRevert).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.saveIndicator().state == sisClean
      check vm.gap == "4px"
      check vm.inspector.previewValueRequest.val.property == "gap"
      check vm.inspector.previewValueRequest.val.value == "4px"
      vm.notePreviewValueApplied(shown = true)
      check vm.livePreviewReloadGeneration.val == reloads
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "a pending inline text edit is withdrawn and the preview reloaded":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      check vm.applyDirectCanvasInlineText("Faro by sea").ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      let reloads = vm.livePreviewReloadGeneration.val
      let saves = vm.autoSaveGeneration.val
      check vm.runEditorCommand(eckRevert).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      let request = vm.inspector.previewValueRequest.val
      check request.elementId == "title"
      check request.property == "text"
      check request.value == "Lisbon by tram"
      # `text` is no declaration, so the preview is rebuilt from the file
      # the edit never reached -- at once, since no write is coming.
      vm.notePreviewValueApplied(shown = false)
      check vm.livePreviewReloadGeneration.val == reloads + 1
      check vm.autoSaveGeneration.val == saves
      check not vm.previewShowsPendingEdits.val
      check not vm.previewMissesPendingEdits.val
      check project.files[TitleFile] == TitleOriginal
      check project.writes == 0
      dispose()

  test "a project that only stages edits has the preview's held values released instead":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      vm.workspaceEditAdapter.stagingOnly = true
      check vm.applyDirectCanvasInlineText("Faro by sea").ok
      let reloads = vm.livePreviewReloadGeneration.val
      let releases = vm.previewHoldRelease.val
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.previewValueRequest.val.property == "text"
      vm.notePreviewValueApplied(shown = false)
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.previewHoldRelease.val == releases + 1
      dispose()

  test "every withdrawn edit is in one request, the latest first":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = titleEditor(project)
      check vm.applyDirectCanvasInlineText("Faro by sea").ok
      vm.selectBadge()
      vm.editGap("8px")
      vm.editGap("12px")
      check vm.inspector.undoStack.val.len == 3
      let generation = vm.inspector.previewValueRequest.val.generation
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.undoStack.val.len == 0
      let request = vm.inspector.previewValueRequest.val
      check request.generation == generation + 1
      # The 12px edit found 8px, the 8px edit 4px, and the text edit the
      # title the file holds: undone one by one, the preview ends on the
      # file.
      check (request.elementId, request.property, request.value) ==
        ("badge", "gap", "8px")
      check request.andThen.len == 2
      if request.andThen.len == 2:
        check (request.andThen[0].elementId, request.andThen[0].property,
          request.andThen[0].value) == ("badge", "gap", "4px")
        check (request.andThen[1].elementId, request.andThen[1].property,
          request.andThen[1].value) == ("title", "text", "Lisbon by tram")
      # One of them cannot be shown in place, so the preview is reloaded,
      # once.
      vm.notePreviewValueApplied(shown = false)
      check vm.livePreviewReloadGeneration.val == reloads + 1
      check project.files[ComponentFile] == ComponentOriginal
      check project.files[TitleFile] == TitleOriginal
      dispose()

  test "an undo that was not written is put back, in the model and the preview":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      check project.files[ComponentFile].contains("badge.gap=8px")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.gap == "4px"
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      # The file still holds the edit, so the model does, and so does the
      # history: it is undoable again, not lost.
      check vm.gap == "8px"
      check vm.inspector.undoStack.val.len == 1
      check vm.inspector.redoStack.val.len == 0
      let request = vm.inspector.previewValueRequest.val
      check (request.property, request.value) == ("gap", "8px")
      check request.andThen.len == 0
      vm.notePreviewValueApplied(shown = true)
      check vm.livePreviewReloadGeneration.val == reloads
      check project.files[ComponentFile].contains("badge.gap=8px")
      # Undone again, by a write that restores the lines its write replaced.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      check vm.gap == "4px"
      dispose()

  test "two undos that were not written are put back in the order of their edits":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      vm.editGap("12px")
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 2
      check vm.gap == "4px"
      check vm.runEditorCommand(eckRevert).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.gap == "12px"
      check vm.inspector.undoStack.val.len == 2
      # The 8px edit first, then the 12px one, as redoing them would: the
      # preview ends on the file's 12px.
      let request = vm.inspector.previewValueRequest.val
      check (request.property, request.value) == ("gap", "8px")
      check request.andThen.len == 1
      if request.andThen.len == 1:
        check (request.andThen[0].property, request.andThen[0].value) ==
          ("gap", "12px")
      check project.files[ComponentFile].contains("badge.gap=12px")
      # Both are still undone one at a time, each by its own write.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile].contains("badge.gap=8px")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "control: written work is kept, and nothing is asked of the preview":
    # Discard is available here only because the foundation token history
    # holds a written edit; nothing is pending anywhere.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      let generation = vm.inspector.previewValueRequest.val.generation
      let reloads = vm.livePreviewReloadGeneration.val
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.previewValueRequest.val.generation == generation
      check vm.livePreviewReloadGeneration.val == reloads
      check vm.gap == "8px"
      check vm.token == "24px"
      check vm.inspector.undoStack.val.len == 1
      check project.files[ComponentFile].contains("badge.gap=8px")
      check project.files[TokenFile] == "space.card=24px\n"
      dispose()

suite "Revert and Discard put back an unwritten undo once a later edit ended redo":
  ## Editor spec "Saving": an undo that was staged but not written is
  ## discarded so the model again matches the file, and a new edit of any
  ## kind ends every redo. Ending redo does not write the undo: its plan
  ## stays pending, Revert and Discard drop it, and the file keeps the edit
  ## it undid. So the model shows that edit afterwards, and the edit is in
  ## the history again, as when no later edit was made.
  ##
  ## Revert and Discard used to find an unwritten undo only on the redo
  ## stack, which the later edit had emptied. The model kept the undone
  ## value while the file kept the edit, and Undo had nothing to undo.

  test "inspector: an edit after the undo, then Discard":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.gap == "4px"
      vm.editGap("12px")
      check vm.inspector.redoStack.val.len == 0
      check vm.inspector.pendingSourceEdits.val.len == 2
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check project.files[ComponentFile].contains("badge.gap=8px")
      check vm.gap == "8px"
      check vm.inspector.undoStack.val.len == 1
      # The 12px edit is withdrawn to the 4px it found, then the 8px edit
      # put back, as undoing and redoing them would: the preview ends on
      # the file.
      let request = vm.inspector.previewValueRequest.val
      check (request.property, request.value) == ("gap", "4px")
      check request.andThen.len == 1
      if request.andThen.len == 1:
        check (request.andThen[0].property, request.andThen[0].value) ==
          ("gap", "8px")
      # The edit is undoable again, by a write that restores its lines.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.gap == "4px"
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "foundation token: an edit after the undo, then Revert":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "16px"
      check vm.editFoundationToken("space.card", "32px").status == pesAccepted
      check vm.runEditorCommand(eckRevert).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check project.files[TokenFile] == "space.card=24px\n"
      check vm.token == "24px"
      check vm.foundations.undoStack.val.len == 1
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[TokenFile] == TokenOriginal
      check vm.token == "16px"
      dispose()

  test "component property: an edit after the undo, then Discard":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.tone == "neutral"
      check vm.editComponentProperty("StatusBadge", "default", "label",
        "Clients").status == pesAccepted
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check project.files[ComponentFile].contains("badge.tone=success")
      check vm.tone == "success"
      check vm.variants.undoStack.val.len == 1
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      check vm.tone == "neutral"
      dispose()

  test "vector: an edit after the undo, then Discard":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.openVector(project)
      let original = project.files[SymbolFile]
      check vm.setVectorObjectProperty(VectorPropertyEditRequest(
        objectId: "box", kind: vpkFill, value: "#22C55E")).ok
      vm.save()
      let edited = project.files[SymbolFile]
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check not vm.vectorEditor.document.val.exportVectorDocumentSvg.contains(
        "#22C55E")
      check vm.setVectorObjectProperty(VectorPropertyEditRequest(
        objectId: "box", kind: vpkStroke, value: "#EF4444")).ok
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check project.files[SymbolFile] == edited
      let shown = vm.vectorEditor.document.val.exportVectorDocumentSvg
      check shown.contains("#22C55E")
      check not shown.contains("#EF4444")
      check vm.vectorEditor.undoStack.val.len == 1
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[SymbolFile] == original
      dispose()

  test "an edit in another history, then Undo, then Discard":
    ## The token edit ends the inspector's redo at the next Undo
    ## (`pruneCutOffRedo`), which withdraws the token edit.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "16px"
      check vm.inspector.redoStack.val.len == 0
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check project.files[ComponentFile].contains("badge.gap=8px")
      check project.files[TokenFile] == TokenOriginal
      check vm.gap == "8px"
      check vm.token == "16px"
      check vm.inspector.undoStack.val.len == 1
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "control: an undo written before the later edit stays undone":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[ComponentFile] == ComponentOriginal
      vm.editGap("12px")
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.gap == "4px"
      check vm.inspector.undoStack.val.len == 0
      check project.files[ComponentFile] == ComponentOriginal
      dispose()

  test "control: a redo that withdrew the undo leaves nothing to put back":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.selectBadge()
      vm.editGap("8px")
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.gap == "8px"
      vm.editGap("12px")
      check vm.runEditorCommand(eckDiscard).status == ecsSucceeded
      check vm.gap == "8px"
      check vm.inspector.undoStack.val.len == 1
      check project.files[ComponentFile].contains("badge.gap=8px")
      dispose()

suite "An accepted proposal asks the questions its commit would":
  ## Editor spec "Saving": "a commit" means every path that stages a source
  ## edit, and a refusal the editor can know at the act is made at the act.
  ## Accepting a proposal asks what an inspector commit or Reset of the same
  ## edit asks before anything moves -- writable workspace, schema admission
  ## (a removal only where the entry states its writer can remove the
  ## declaration), the writer's own statement, and for a removal that the
  ## write finds the one declaration -- and refuses with that reason on the
  ## proposal, staging nothing. Plans are made on a scratch editor whose token
  ## entries are removable (as an agent's proposal carries them, owned by no
  ## history entry); the editor under test uses the example's production
  ## writer and schema.

  proc scratchPlan(property, value: string; scope: SourceScopeChoiceKind):
      SourceEditPlan =
    let scratch = new(string)
    scratch[] = DemoFoundationInitialSource
    let vector = new(string)
    vector[] = "<svg/>"
    var adapter = demoVectorEditAdapter(vector, scratch)
    for entry in adapter.schema.mitems:
      if entry.kind == wskToken: entry.removable = true
    adapter.editRefusal = nil
    let vm = createEditorVM(newEditorWorkspace(title = "scratch",
      storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
        expanded: true, items: @[StoryItem(name: "Default",
          kind: skComponent, group: "DestinationCard")])],
      initialStory = some(StoryRef(group: "DestinationCard", name: "Default",
        kind: skComponent, index: 0)),
      foundationTokens = demoFoundationTokens(),
      designSystemSchema = demoDesignSystemSchema(),
      permissions = EditorWorkspacePermissions(readSource: true,
        writeSource: true),
      editAdapter = adapter))
    doAssert vm.selectInspectorElement(demoInspectorElement())
    let made = vm.editSharedDesignProperty(property, value, scope)
    doAssert made.status == pesAccepted, (if made.diagnostics.len > 0:
      made.diagnostics[0].message else: "no plan")
    result = vm.inspector.pendingSourceEdits.val[^1]
    result.historyId = 0

  proc propose(vm: EditorVM; plan: SourceEditPlan): string =
    vm.chat.addAgentEditProposal(AgentEditProposal(title: "Proposal",
      summary: "Proposal", sourceEdits: @[plan], selectedEditIndexes: @[0],
      validity: aepvCurrent))

  proc refusalOf(vm: EditorVM; id: string): string =
    for proposal in vm.chat.proposedEdits.val:
      if proposal.id == id: return proposal.refusal

  proc statusOf(vm: EditorVM; id: string): AgentEditProposalStatus =
    for proposal in vm.chat.proposedEdits.val:
      if proposal.id == id: return proposal.status

  template refusedUnchanged(vm: EditorVM; foundation: ref string;
      id: string; reason: string; why = "") =
    block:
      # Once: a caller may pass the call that makes the proposal.
      let proposal = id
      let before = foundation[]
      let accepted = vm.acceptAgentProposedEdit(proposal)
      check not accepted.ok
      check accepted.diagnostics.len == 1
      check accepted.diagnostics[0].message == reason & " Nothing was changed."
      if why.len > 0: check accepted.diagnostics[0].detail == why
      check vm.refusalOf(proposal) == reason
      check vm.statusOf(proposal) == aepsProposed
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.workspaceEditStage.val != wesFailed
      check foundation[] == before

  template refusedAcceptedAgain(vm: EditorVM; foundation: ref string;
      id: string; written: string) =
    block:
      let again = vm.acceptAgentProposedEdit(id)
      check not again.ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == written

  test "a token removal its entry does not state is refused at acceptance with the Reset's reason":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let reason = vm.propertyResetRefusal("padding", sskComponentToken)
      check reason == "Can't remove the --wl-space-card token here."
      let id = vm.propose(scratchPlan("padding", "", sskComponentToken))
      vm.refusedUnchanged(foundation, id, reason)
      dispose()

  test "a proposal in a read-only workspace is refused at acceptance":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.workspacePermissions.val = EditorWorkspacePermissions(
        readSource: true, writeSource: false)
      let id = vm.propose(scratchPlan("overflow", "scroll", sskSharedClass))
      vm.refusedUnchanged(foundation, id,
        "This project is view-only, so changes cannot be saved.")
      dispose()

  test "a proposal the writer states it cannot write is refused at acceptance":
    createRoot proc(dispose: proc()) =
      # The example's writer refuses a class rule shared by a selector list.
      let shared = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card, .shared-card { padding: 18px; }")
      let foundation = new(string)
      foundation[] = shared
      let vm = wanderlustVm(foundation)
      let plan = scratchPlan("padding", "20px", sskSharedClass)
      var entry: WorkspaceEditableSchemaEntry
      for candidate in vm.workspaceEditAdapter.schema:
        if candidate.key == plan.schemaKey: entry = candidate
      let statement = vm.workspaceEditAdapter.editRefusal(plan, entry)
      check statement.len > 0
      let id = vm.propose(plan)
      vm.refusedUnchanged(foundation, id, statement)
      dispose()

  test "a removal the write could not make is refused at acceptance":
    createRoot proc(dispose: proc()) =
      # Two `padding` declarations in the card's rule: the writer cannot tell
      # which it owns. (Another rule's `padding` is not the card rule's, and
      # does not make the Reset ambiguous: resolver3 round 2.)
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px; padding: 2px; }")
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("padding", "", sskSharedClass))
      let accepted = vm.acceptAgentProposedEdit(id)
      check not accepted.ok
      check vm.refusalOf(id).contains("2 padding declarations")
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[].contains(".destination-card { padding: 18px; padding: 2px; }")
      dispose()

  test "an admitted proposal is written and its refusal cleared":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("overflow", "scroll", sskSharedClass))
      vm.workspacePermissions.val = EditorWorkspacePermissions(
        readSource: true, writeSource: false)
      check not vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id).len > 0
      vm.workspacePermissions.val = EditorWorkspacePermissions(
        readSource: true, writeSource: true)
      check vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id) == ""
      check vm.statusOf(id) == aepsAccepted
      check foundation[].contains(" overflow: scroll;")
      dispose()

  test "a removable token's removal is written as the variable's removal":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      for entry in vm.workspaceEditAdapter.schema.mitems:
        if entry.kind == wskToken: entry.removable = true
      let id = vm.propose(scratchPlan("padding", "", sskComponentToken))
      check vm.acceptAgentProposedEdit(id).ok
      check not foundation[].contains("--wl-space-card:")
      check foundation[].contains(".destination-card { padding: 18px; }")
      dispose()

  test "the example's writer refuses a removal its entry does not state":
    # Defense in depth: a caller that did not ask the act-time question.
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    let vector = new(string)
    vector[] = "<svg/>"
    let adapter = demoVectorEditAdapter(vector, foundation)
    var token: WorkspaceEditableSchemaEntry
    for entry in adapter.schema:
      if entry.key == "wanderlust.foundation.space.card": token = entry
    check token.kind == wskToken
    check not token.removable
    let patched = adapter.patchFile(SourceEditPlan(property: "padding",
      schemaKey: token.key, file: token.file, planKind: cspPropertyRemoval),
      foundation[], token)
    check not patched.ok
    check patched.diagnostics.len == 1
    check patched.diagnostics[0].message.contains("does not state that its declaration can be removed")

  # Accepting and reverting a proposal: the preview reload, what a Revert puts
  # back, and an accept or a Revert made out of turn.

  test "a proposal accepted while a shown inspector edit is pending reloads the preview":
    # PE1: the inspector edit showed its value, so the joined write would
    # request no reload; the proposal's edit is shown by nothing.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("overflow", "scroll", sskSharedClass).ok
      check vm.previewShowsPendingEdits.val
      let reloads = vm.livePreviewReloadGeneration.val
      let caught = vm.previewSourceCaughtUp.val
      let id = vm.propose(scratchPlan("padding", "", sskSharedClass))
      check vm.acceptAgentProposedEdit(id).ok
      check foundation[].contains(" overflow: scroll;")
      check not foundation[].contains(".destination-card { padding: 18px; }")
      check vm.livePreviewReloadGeneration.val == reloads + 1
      check vm.previewSourceCaughtUp.val == caught + 1
      dispose()

  test "Revert of an accepted removal puts back exactly the removed declaration":
    # PE2: the reversal swapped values but stayed a removal, which the
    # writer refused, and it stayed journaled.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("padding", "", sskSharedClass))
      check vm.acceptAgentProposedEdit(id).ok
      check foundation[].contains(".destination-card { }")
      let reverted = vm.revertAgentProposedEdit(id)
      check reverted.ok
      check reverted.diagnostics.len == 0
      check vm.statusOf(id) == aepsReverted
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "Revert of an accepted token removal puts back the variable":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      for entry in vm.workspaceEditAdapter.schema.mitems:
        if entry.kind == wskToken: entry.removable = true
      let id = vm.propose(scratchPlan("padding", "", sskComponentToken))
      check vm.acceptAgentProposedEdit(id).ok
      check not foundation[].contains("--wl-space-card:")
      check vm.revertAgentProposedEdit(id).ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "Revert puts back only the proposal's edit, not an inspector edit written with it":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("overflow", "scroll", sskSharedClass).ok
      let id = vm.propose(scratchPlan("padding", "", sskSharedClass))
      check vm.acceptAgentProposedEdit(id).ok
      check vm.revertAgentProposedEdit(id).ok
      check foundation[].contains(".destination-card { padding: 18px; }")
      check foundation[].contains(" overflow: scroll;")
      dispose()

  test "a Revert the write could not make is refused at the act, nothing journaled":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("padding", "", sskSharedClass))
      check vm.acceptAgentProposedEdit(id).ok
      # The file moves on in a way that loses the place the removal was
      # made (another writer, outside the editor).
      foundation[] = foundation[].replace(".destination-card { }",
        ".destination-card { margin: 1px; }")
      let before = foundation[]
      let reverted = vm.revertAgentProposedEdit(id)
      check not reverted.ok
      check vm.refusalOf(id).startsWith("Revert refused")
      check vm.statusOf(id) == aepsAccepted
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == before
      dispose()

  test "accepting an accepted proposal is refused, and it stays accepted":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("overflow", "scroll", sskSharedClass))
      check vm.acceptAgentProposedEdit(id).ok
      let written = foundation[]
      vm.refusedAcceptedAgain(foundation, id, written)
      check vm.refusalOf(id) == "This proposal is already accepted."
      check vm.statusOf(id) == aepsAccepted
      dispose()

  test "a proposal that is not accepted cannot be reverted":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("overflow", "scroll", sskSharedClass))
      let reverted = vm.revertAgentProposedEdit(id)
      check not reverted.ok
      check vm.refusalOf(id) == "Only an accepted proposal can be reverted."
      check vm.statusOf(id) == aepsProposed
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      dispose()

  # Editor spec "Planned interaction parity": every exposed editable property
  # uses the same validation, and invalid or non-finite values are rejected
  # without changing source. A proposal's value is judged as a typed value of
  # the same row is, before anything moves; the acceptance is one commit, so
  # an invalid value refuses it whole, naming the property, and deselecting
  # that edit accepts the rest.

  proc typedReason(vm: EditorVM; property, value: string): string =
    ## Why the inspector's row refuses ``value`` typed into it, or "".
    let typed = vm.inspector.preparePropertyEdit(PropertyEditRequest(
      property: property, newValue: value, kind: pekCss, scope: pesShared,
      origin: peoInspector))
    if typed.outcome.status != pesAccepted and
        typed.outcome.diagnostics.len > 0:
      result = typed.outcome.diagnostics[0].message

  proc withValue(plan: SourceEditPlan; value: string): SourceEditPlan =
    ## ``plan`` as an agent would send it with ``value`` instead.
    result = plan
    result.newValue = value
    result.previewAfter = plan.property & ": " & value

  test "a proposal value its row refuses is refused at acceptance with the row's reason, nothing written":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let valid = scratchPlan("padding", "20px", sskSharedClass)
      for (value, what) in [("sideways", "invalid"),
          ("infpx", "no number"), ("token(nowhere)", "undefined token"),
          ("$nowhere", "undefined token, $ spelling"),
          ("20px; color: red", "a second declaration")]:
        checkpoint what
        let reason = vm.typedReason("padding", value)
        check reason.len > 0
        let id = vm.propose(valid.withValue(value))
        vm.refusedUnchanged(foundation, id, "The proposed value of padding, `" &
          value & "`, is refused: " & reason)
      dispose()

  test "a proposal value is judged as the proposal carries it, not evaluated first":
    # A typed `10/2px` is evaluated to `5px` before it is planned; a
    # proposal's value is written as it is, so it is judged as it is.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("padding", "20px",
        sskSharedClass).withValue("10/2px"))
      check not vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id).startsWith(
        "The proposed value of padding, `10/2px`, is refused: ")
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "an invalid value refuses the whole acceptance; deselecting it accepts the rest":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let good = scratchPlan("overflow", "scroll", sskSharedClass)
      let bad = scratchPlan("padding", "20px", sskSharedClass).withValue("-4px")
      check vm.typedReason("padding", "-4px").len > 0
      let id = vm.chat.addAgentEditProposal(AgentEditProposal(
        title: "Two edits", summary: "Two edits", sourceEdits: @[good, bad],
        selectedEditIndexes: @[0, 1], validity: aepvCurrent))
      let refused = vm.acceptAgentProposedEdit(id)
      check not refused.ok
      check vm.refusalOf(id).startsWith(
        "The proposed value of padding, `-4px`, is refused: ")
      check vm.statusOf(id) == aepsProposed
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      check vm.acceptAgentProposedEdit(id, @[0]).ok
      check vm.refusalOf(id) == ""
      check vm.statusOf(id) == aepsPartiallyAccepted
      check foundation[].contains(" overflow: scroll;")
      check foundation[].contains(".destination-card { padding: 18px; }")
      dispose()

  test "a valid proposal value, a defined token and a var() reference are still accepted":
    for (value, written) in [("24px", ".destination-card { padding: 24px; }"),
        ("token(space.card)", ".destination-card { padding: token(space.card); }"),
        ("var(--anything, 3px)", ".destination-card { padding: var(--anything, 3px); }")]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        check vm.typedReason("padding", value) == ""
        let id = vm.propose(scratchPlan("padding", "20px",
          sskSharedClass).withValue(value))
        let accepted = vm.acceptAgentProposedEdit(id)
        check accepted.ok
        check vm.refusalOf(id) == ""
        check vm.statusOf(id) == aepsAccepted
        check foundation[].contains(written)
        dispose()

  proc scratchTokenPlan(key, value: string): SourceEditPlan =
    ## The plan the Foundations page makes for ``key``, as an agent's
    ## proposal carries it: owned by no history entry.
    let scratch = new(string)
    scratch[] = DemoFoundationInitialSource
    let vm = wanderlustVm(scratch)
    doAssert vm.editFoundationToken(key, value).status == pesAccepted
    result = vm.inspector.pendingSourceEdits.val[^1]
    result.historyId = 0

  test "a Foundations token value is judged as the Foundations page judges it":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let plan = scratchTokenPlan("semantic.action.primary", "#123456")
      check plan.planKind == cspTokenUpdate
      for value in ["token(nowhere)", "not-a-colour"]:
        checkpoint value
        let typed = vm.editFoundationToken("semantic.action.primary", value)
        check typed.status == pesRejected
        check typed.diagnostics.len > 0
        let id = vm.propose(plan.withValue(value))
        vm.refusedUnchanged(foundation, id, "The proposed value of the " &
          "semantic.action.primary token, `" & value & "`, is refused: " &
          typed.diagnostics[0].message)
      let id = vm.propose(plan)
      check vm.acceptAgentProposedEdit(id).ok
      check foundation[].contains("--wl-action-primary: #123456;")
      dispose()

  test "an empty or blank proposal value is refused, as a typed row and the Foundations page refuse it":
    # Review C1: written as `padding: ;` and as a blank token. Typed into a
    # row an empty value is a Reset, which plans a removal; the Foundations
    # page refuses a blank token value.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let valid = scratchPlan("padding", "20px", sskSharedClass)
      check valid.planKind != cspPropertyRemoval
      for value in ["", "   "]:
        checkpoint "[" & value & "]"
        let id = vm.propose(valid.withValue(value))
        vm.refusedUnchanged(foundation, id, "The proposed value of padding, " &
          "``, is refused: A value cannot be empty: typed into its row, an " &
          "empty value is a Reset, which removes the declaration, and a " &
          "proposal states that as a removal.")
      let token = scratchTokenPlan("space.card", "20px")
      let typed = vm.editFoundationToken("space.card", "")
      check typed.status == pesRejected
      for value in ["", "  "]:
        checkpoint "token [" & value & "]"
        let id = vm.propose(token.withValue(value))
        vm.refusedUnchanged(foundation, id, "The proposed value of the " &
          "space.card token, ``, is refused: " & typed.diagnostics[0].message)
      dispose()

  test "a Foundations token value is accepted exactly when the Foundations page accepts it":
    # Review L4/R7: what the page accepts is not judged again as CSS.
    for value in ["20px", "-4px", "1.5rem", "token(nowhere)", "sideways"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let typedSource = new(string)
        typedSource[] = DemoFoundationInitialSource
        let typedVm = wanderlustVm(typedSource)
        let typed = typedVm.editFoundationToken("space.card", value)
        let vm = wanderlustVm(foundation)
        let id = vm.propose(scratchTokenPlan("space.card", "20px").withValue(value))
        let accepted = vm.acceptAgentProposedEdit(id)
        check accepted.ok == (typed.status == pesAccepted)
        if accepted.ok:
          check foundation[].contains("--wl-space-card: " & value & ";")
        else:
          check vm.refusalOf(id) == "The proposed value of the space.card " &
            "token, `" & value & "`, is refused: " &
            typed.diagnostics[0].message
        dispose()

  test "a number of any size is a Foundations length, as on a row":
    # Editor spec "Value validation": a number is not refused for its size.
    # Every length unit is one, as in the inspector's padding row.
    for value in ["1e999px", "1e999rem", "1E999%", "2cqw", "1pt", "0"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        check vm.typedReason("padding", value) == ""
        check vm.editFoundationToken("space.card", value).status == pesAccepted
        dispose()

  test "a Foundations length that is no CSS length is refused by the page and by a proposal, nothing written":
    # Editor spec "Planned interaction parity": every exposed editable
    # property uses the same validation, typed on the Foundations page or
    # proposed by an agent.
    for value in ["infpx", "nanpx", "4", "4s", "4 px", "px"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        check vm.typedReason("padding", value).len > 0
        let pendingBefore = vm.inspector.pendingSourceEdits.val.len
        let typed = vm.editFoundationToken("space.card", value)
        check typed.status == pesRejected
        check typed.diagnostics.len > 0
        if typed.diagnostics.len > 0:
          check typed.diagnostics[0].message ==
            "Spacing tokens must use a CSS length or token alias."
        check vm.inspector.pendingSourceEdits.val.len == pendingBefore
        check foundation[] == DemoFoundationInitialSource
        let id = vm.propose(scratchTokenPlan("space.card", "20px").withValue(value))
        let accepted = vm.acceptAgentProposedEdit(id)
        check not accepted.ok
        if typed.diagnostics.len > 0:
          check vm.refusalOf(id) == "The proposed value of the space.card " &
            "token, `" & value & "`, is refused: " &
            typed.diagnostics[0].message
        check foundation[] == DemoFoundationInitialSource
        dispose()

  test "a proposal value is judged with the row's own property record where the inspector shows it":
    # Review L3: the row says its value comes from a theme token, which a
    # bare record does not; a typed literal colour there is token drift.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let reason = vm.typedReason("border-radius", "#123456")
      check reason == "Theme-token properties must stay on token values " &
        "instead of literal colors."
      let id = vm.propose(SourceEditPlan(file: DemoFoundationSource, line: 5,
        property: "border-radius", oldValue: "14px", newValue: "#123456",
        schemaKey: "wanderlust.foundation.radius.card", scope: pesShared,
        sourceScope: sskSemanticToken, expectedOldValue: "14px"))
      vm.refusedUnchanged(foundation, id,
        "The proposed value of border-radius, `#123456`, is refused: " & reason)
      dispose()

  test "a proposal into ViewModel-owned source is refused as a typed edit there is":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      var plan = scratchPlan("padding", "20px", sskSharedClass)
      plan.file = "src/card_viewmodel.nim"
      let id = vm.propose(plan)
      vm.refusedUnchanged(foundation, id, "The proposed value of padding, " &
        "`20px`, is refused: CSS and layout edits cannot be applied from " &
        "ViewModel-owned source.")
      dispose()

  test "a row of the same property under another schema key is not the plan's row":
    # Review round 2, F2: the plan writes another owner's declaration, so
    # the shown row's statements (here: its value comes from a theme token)
    # are not the plan's. A class entry for border-radius, as a project may
    # declare one, and the token row the inspector shows.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.workspaceEditAdapter.schema.add WorkspaceEditableSchemaEntry(
        key: "classes.destination-card.border-radius", kind: wskSourceMap,
        file: DemoFoundationSource, path: "classes.destination-card.border-radius",
        property: "border-radius", removable: true)
      let plan = SourceEditPlan(file: DemoFoundationSource,
        property: "border-radius", oldValue: "14px", newValue: "#123456",
        schemaKey: "classes.destination-card.border-radius", scope: pesShared,
        sourceScope: sskSharedClass, expectedOldValue: "14px")
      let shared = PropertyInfo(name: "border-radius", directStyleAllowed: true,
        sharedCount: 1)
      let grammar = shared.validateCssPropertyValue(PropertyEditRequest(
        property: "border-radius", newValue: "#123456", kind: pekCss,
        scope: pesShared, origin: peoAgent),
        parseCssPropertyValue("border-radius", "#123456"))
      check grammar.len > 0
      check not grammar[0].message.startsWith("Theme-token")
      let id = vm.propose(plan)
      vm.refusedUnchanged(foundation, id, "The proposed value of " &
        "border-radius, `#123456`, is refused: " & grammar[0].message)
      dispose()

  test "the row is found whatever the case of the property name, as CSS reads it":
    # CSS property names are ASCII case-insensitive (CSS Syntax 3, CSS 2.1
    # §4.1.3): `Border-Radius` is the token row's declaration.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(SourceEditPlan(file: DemoFoundationSource, line: 5,
        property: "Border-Radius", oldValue: "14px", newValue: "#123456",
        schemaKey: "wanderlust.foundation.radius.card", scope: pesShared,
        sourceScope: sskSemanticToken, expectedOldValue: "14px"))
      vm.refusedUnchanged(foundation, id, "The proposed value of " &
        "Border-Radius, `#123456`, is refused: Theme-token properties must " &
        "stay on token values instead of literal colors.")
      dispose()

  test "a plan that names a local scope but writes a shared class rule is judged as shared":
    # Review round 2, F3: `display: contents` was written into the shared
    # class rule because the plan's own scope said local. Where it writes
    # decides: its source scope, or the schema entry's class definition.
    # The third writes through an entry the design schema does not describe
    # (as a host may add one): only its source scope says it is a class's.
    # The fourth names a key no entry has (review round 3, K1): the writer
    # resolves it by file and property to the class entry, and that entry
    # is where it writes.
    for (scope, sourceScope, key) in [
        (pesLocal, sskSharedClass, "classes.destination-card.display"),
        (pesLocal, sskLocalInstance, "classes.destination-card.display"),
        (pesLocal, sskSharedClass, "host.card-rule.display"),
        (pesLocal, sskLocalInstance, "destination-card.root.display")]:
      checkpoint $scope & " " & $sourceScope & " " & key
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        vm.workspaceEditAdapter.schema.add WorkspaceEditableSchemaEntry(
          key: "host.card-rule.display", kind: wskSourceMap,
          file: DemoFoundationSource, path: "classes.destination-card.display",
          property: "display", removable: true)
        let id = vm.propose(SourceEditPlan(file: DemoFoundationSource,
          property: "display", oldValue: "block", newValue: "contents",
          schemaKey: key, scope: scope,
          sourceScope: sourceScope, expectedOldValue: "block"))
        vm.refusedUnchanged(foundation, id, "The proposed value of display, " &
          "`contents`, is refused: Shared display: contents edits are not " &
          "allowed because descendants lose layout ownership.")
        dispose()

  test "a plan into a token entry is judged as shared, whatever its scope says":
    # A token's declaration is shared by every use of the token, also when
    # the design schema does not describe the entry (a host's token).
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.workspaceEditAdapter.schema.add WorkspaceEditableSchemaEntry(
        key: "host.token.display", kind: wskToken,
        file: DemoFoundationSource, property: "display")
      let id = vm.propose(SourceEditPlan(file: DemoFoundationSource,
        property: "display", oldValue: "block", newValue: "contents",
        schemaKey: "host.token.display", scope: pesLocal,
        sourceScope: sskLocalInstance, expectedOldValue: "block"))
      vm.refusedUnchanged(foundation, id, "The proposed value of display, " &
        "`contents`, is refused: Shared display: contents edits are not " &
        "allowed because descendants lose layout ownership.")
      dispose()

  test "a plan into an element-local entry is not judged as shared":
    # The example's writer has no element-local target: every entry it
    # writes is a class rule or a token. A host entry with no rule and no
    # design-schema node stands for one (an inline style, a component's own
    # declaration). `display: contents` is not refused as shared there; the
    # plan reaches the writer, which states it cannot write this entry.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.workspaceEditAdapter.schema.add WorkspaceEditableSchemaEntry(
        key: "host.card-inline.display", kind: wskSourceMap,
        file: DemoFoundationSource, property: "display")
      let id = vm.propose(SourceEditPlan(file: DemoFoundationSource,
        property: "display", oldValue: "block", newValue: "contents",
        schemaKey: "host.card-inline.display", scope: pesLocal,
        sourceScope: sskLocalInstance, expectedOldValue: "block"))
      let before = foundation[]
      check not vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id).startsWith("Refused to set display: the " &
        "host.card-inline.display entry is neither a class rule's " &
        "declaration nor a token's")
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == before
      dispose()

  # Whose declaration a host's entry writes (`WorkspaceEditableSchemaEntry.
  # owner`), for entries the design schema does not describe.

  const SharedContents = "Shared display: contents edits are not allowed " &
    "because descendants lose layout ownership."
  const SharedContentsProposal = "The proposed value of display, " &
    "`contents`, is refused: " & SharedContents
  const HostKey = "host.alias.display"
  const OneCardRule = ".one-card { display: block; }\n"

  proc hostVm(foundation: ref string; owner: WorkspaceEntryOwner;
      path = "classes.long-tail-card.display"; key = HostKey;
      namesRule = false; overrides = false): EditorVM =
    ## The example with a host entry for ``path``. ``namesRule`` keeps the
    ## writer's `editRule`.
    result = wanderlustVm(foundation)
    result.workspaceEditAdapter.schema.add WorkspaceEditableSchemaEntry(
      key: key, kind: wskSourceMap, file: DemoFoundationSource, path: path,
      property: "display", removable: true, breakpointOverrides: overrides,
      owner: owner)
    if not namesRule: result.workspaceEditAdapter.editRule = nil

  proc hostPlan(value: string; key = HostKey; old = "block"): SourceEditPlan =
    SourceEditPlan(file: DemoFoundationSource, property: "display",
      oldValue: old, newValue: value, schemaKey: key, scope: pesLocal,
      sourceScope: sskLocalInstance, expectedOldValue: old)

  proc showDisplayRow(vm: EditorVM; value = "block"; key = HostKey) =
    ## The selected element shows ``display`` as a preview capture reports
    ## it: nothing on the row says how many elements share the value.
    var element = demoInspectorElement()
    element.properties.add PropertyInfo(name: "display", value: value,
      origin: poTailwindClass, originDetail: "class:long-tail-card",
      sourceFile: DemoFoundationSource, sourceLine: 10, schemaKey: key,
      directStyleAllowed: true)
    vm.inspector.selectedElement.val = element

  proc displayRow(vm: EditorVM): string =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == "display": return prop.value

  template refusedTyped(vm: EditorVM; foundation: ref string;
      value = "contents") =
    ## A typed `display: contents` at the local scope moves nothing.
    block:
      let before = foundation[]
      let undoable = vm.inspector.undoStack.val.len
      check vm.propertyValueCommitRefusal("display", value,
        sskLocalInstance).text == SharedContents
      let typed = vm.commitInspectorValue("display", value, sskLocalInstance)
      check not typed.ok
      check typed.message == SharedContents & " Nothing was changed."
      check vm.displayRow == "block"
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.undoStack.val.len == undoable
      check foundation[] == before

  test "an entry that states a shared owner refuses display: contents, and takes an ordinary value":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoShared)
      vm.refusedUnchanged(foundation, vm.propose(hostPlan("contents")),
        SharedContentsProposal)
      let ordinary = vm.propose(hostPlan("flex"))
      check vm.acceptAgentProposedEdit(ordinary).ok
      check vm.refusalOf(ordinary) == ""
      check foundation[] == longTailWith([("display", "flex")])
      dispose()

  test "an entry that states no owner is shared where the project says it writes a rule":
    for (what, namesRule, overrides) in [("the writer names the rule", true, false),
        ("the entry writes the rule's overrides", false, true)]:
      checkpoint what
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = hostVm(foundation, weoUnstated, namesRule = namesRule,
          overrides = overrides)
        vm.refusedUnchanged(foundation, vm.propose(hostPlan("contents")),
          SharedContentsProposal)
        check vm.acceptAgentProposedEdit(vm.propose(hostPlan("flex"))).ok
        check foundation[] == longTailWith([("display", "flex")])
        dispose()

  test "an entry nothing says is shared keeps the edit's own scope":
    # A project that says nothing at all keeps its local edits: its entry may
    # well be one element's.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoUnstated)
      let id = vm.propose(hostPlan("contents"))
      check vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id) == ""
      check foundation[] == longTailWith([("display", "contents")])
      dispose()
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoUnstated)
      vm.showDisplayRow()
      check vm.commitInspectorValue("display", "contents", sskLocalInstance).ok
      vm.save()
      check foundation[] == longTailWith([("display", "contents")])
      dispose()

  test "an entry that states it is one element's takes display: contents":
    # Its rule can match only that element, so the writer naming the rule
    # does not make it shared.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource & OneCardRule
      let vm = hostVm(foundation, weoElement, namesRule = true,
        path = "classes.one-card.display")
      let id = vm.propose(hostPlan("contents"))
      check vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id) == ""
      check foundation[] == DemoFoundationInitialSource &
        OneCardRule.replace("block", "contents")
      dispose()

  test "a statement that an entry is one element's does not overrule what says it is shared":
    # The design schema's class definition, and an edit that names a class.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      const ClassKey = "classes.destination-card.display"
      for entry in vm.workspaceEditAdapter.schema.mitems:
        if entry.key == ClassKey: entry.owner = weoElement
      vm.refusedUnchanged(foundation,
        vm.propose(hostPlan("contents", key = ClassKey)), SharedContentsProposal)
      dispose()
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoElement)
      var plan = hostPlan("contents")
      plan.sourceScope = sskSharedClass
      vm.refusedUnchanged(foundation, vm.propose(plan), SharedContentsProposal)
      dispose()

  test "a proposal is judged as shared also where the inspector shows its row":
    # The row does not count who shares the value; the entry says so.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoShared)
      vm.showDisplayRow()
      vm.refusedUnchanged(foundation, vm.propose(hostPlan("contents")),
        SharedContentsProposal)
      dispose()

  test "a typed local edit that lands in a shared rule is refused as a proposal is":
    for (what, key, owner) in [("the entry states it", HostKey, weoShared),
        ("the design schema states it", "classes.destination-card.display",
          weoUnstated)]:
      checkpoint what
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = hostVm(foundation, owner)
        for entry in vm.workspaceEditAdapter.schema.mitems:
          if entry.key == key: entry.owner = owner
        vm.showDisplayRow(key = key)
        vm.refusedTyped(foundation)
        check vm.commitInspectorValue("display", "flex", sskLocalInstance).ok
        vm.save()
        check foundation[] == longTailWith([("display", "flex")])
        dispose()

  test "a typed display: contents is refused however CSS lets it be written":
    # CSS reads a keyword in any case and drops the comments around it.
    for value in ["CONTENTS", "Contents", "contents/**/", "/* k */ contents",
        "/* k */ CONTENTS /* k */"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = hostVm(foundation, weoShared)
        vm.showDisplayRow()
        vm.refusedTyped(foundation, value)
        dispose()

  test "a proposed display: contents is refused however CSS lets it be written":
    for value in ["CONTENTS", "Contents", "contents/**/", "/* k */ CONTENTS"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = hostVm(foundation, weoShared)
        vm.refusedUnchanged(foundation, vm.propose(hostPlan(value)),
          "The proposed value of display, `" & value & "`, is refused: " &
          SharedContents)
        dispose()

  test "an escaped keyword and a typed priority are refused by the row's own validation":
    # `c\6f ntents` spells `contents` to CSS too, but no field takes an
    # escape in a display keyword, or a priority.
    for value in ["c\\6fntents", "c\\6f ntents", "\\63 ontents",
        "contents !important", "contents!important",
        "contents/**/!important", "CONTENTS ! IMPORTANT"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = hostVm(foundation, weoShared)
        vm.showDisplayRow()
        check not vm.commitInspectorValue("display", value,
          sskLocalInstance).ok
        check not vm.acceptAgentProposedEdit(vm.propose(hostPlan(value))).ok
        check vm.displayRow == "block"
        check vm.inspector.pendingSourceEdits.val.len == 0
        check foundation[] == DemoFoundationInitialSource
        dispose()

  test "a typed responsive override of a shared rule does not take display: contents":
    # Committed as the responsive group commits it, for a row read off the
    # preview. Which reason it is refused with is not asserted: the shared
    # scope an override is written at takes no display value yet.
    for value in ["contents", "CONTENTS"]:
      checkpoint value
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        vm.responsiveBreakpoints.val =
          demoResponsiveBreakpoints(DemoFoundationInitialSource)
        vm.showDisplayRow(key = "classes.destination-card.display")
        let target = vm.responsiveOverrideTarget("mobile")
        check target.refusal == ""
        let undoable = vm.inspector.undoStack.val.len
        let outcome = vm.commitResponsiveOverride("display", value, "", target)
        check not outcome.ok
        check outcome.message.len > 0
        check vm.displayRow == "block"
        check vm.inspector.pendingSourceEdits.val.len == 0
        check vm.inspector.undoStack.val.len == undoable
        check foundation[] == DemoFoundationInitialSource
        dispose()

  test "a responsive override of a shared rule is refused as the rule's own edit is":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoShared, overrides = true)
      proc overridePlan(value: string): SourceEditPlan =
        result = hostPlan(value, old = "")
        result.breakpointCondition = DemoCompactCondition
      vm.refusedUnchanged(foundation, vm.propose(overridePlan("contents")),
        SharedContentsProposal)
      check vm.acceptAgentProposedEdit(vm.propose(overridePlan("flex"))).ok
      check foundation[].contains("display: flex;")
      check foundation[].contains(" display: block;")
      dispose()

  test "the entry's statement is read when the edit is asked about":
    # A project that changes what an entry writes replaces the entry; a
    # proposal that arrived before is judged by the entry as it is now.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = hostVm(foundation, weoUnstated)
      vm.showDisplayRow()
      let id = vm.propose(hostPlan("contents"))
      check vm.propertyValueCommitRefusal("display", "contents",
        sskLocalInstance).len == 0
      vm.workspaceEditAdapter.schema[^1].owner = weoShared
      vm.refusedUnchanged(foundation, id, SharedContentsProposal)
      vm.refusedTyped(foundation)
      dispose()

  test "undo, redo and revert put back a display: contents the shared rule already had":
    # The author's own declaration, not an edit's: undo gives back exact bytes.
    let authored = longTailWith([("display", "contents")])
    let edited = longTailWith([("display", "flex")])
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = authored
      let vm = hostVm(foundation, weoShared)
      vm.showDisplayRow("contents")
      check vm.commitInspectorValue("display", "flex", sskLocalInstance).ok
      vm.save()
      check foundation[] == edited
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check foundation[] == authored
      check vm.displayRow == "contents"
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.save()
      check foundation[] == edited
      dispose()
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = authored
      let vm = hostVm(foundation, weoShared)
      let id = vm.propose(hostPlan("flex", old = "contents"))
      check vm.acceptAgentProposedEdit(id).ok
      check foundation[] == edited
      check vm.revertAgentProposedEdit(id).ok
      check foundation[] == authored
      dispose()

  test "the example states that each of its class-rule entries is shared":
    let vector = new(string)
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    var classes = 0
    for entry in demoVectorEditAdapter(vector, foundation).schema:
      if entry.kind != wskSourceMap: continue
      checkpoint entry.key
      check entry.owner == weoShared
      inc classes
    check classes == DemoClassValues.len + 1

  test "a custom property row is the plan's only under its exact name":
    # CSS Variables 1 §2: custom property names are case-sensitive, so a
    # `--Wl-Accent` row (here a theme-token row) is not `--wl-accent`'s.
    for (named, refused) in [("--Wl-Accent", true), ("--wl-accent", false)]:
      checkpoint named
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        element.properties.add PropertyInfo(name: "--Wl-Accent",
          value: "token(color.blue.600)", origin: poThemeToken,
          originDetail: "token:color.blue.600",
          sourceFile: DemoFoundationSource, sourceLine: 5,
          schemaKey: "wanderlust.foundation.radius.card",
          tokenName: "color.blue.600", sharedCount: 2,
          directStyleAllowed: true)
        vm.inspector.selectedElement.val = element
        let id = vm.propose(SourceEditPlan(file: DemoFoundationSource,
          line: 5, property: named, oldValue: "14px", newValue: "#123456",
          schemaKey: "wanderlust.foundation.radius.card", scope: pesShared,
          sourceScope: sskSemanticToken, expectedOldValue: "14px"))
        let accepted = vm.acceptAgentProposedEdit(id)
        if refused:
          check not accepted.ok
          check vm.refusalOf(id) == "The proposed value of " & named &
            ", `#123456`, is refused: Theme-token properties must stay on " &
            "token values instead of literal colors."
        else:
          check accepted.ok
          check vm.refusalOf(id) == ""
        dispose()

  test "a writer that would not refuse a value it no longer finds gets the editor's reason":
    # See the header: the production writer asked without the expected value.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let inner = vm.workspaceEditAdapter.patchFile
      vm.workspaceEditAdapter.patchFile = proc(plan: SourceEditPlan;
          content: string; entry: WorkspaceEditableSchemaEntry):
          WorkspacePatchResult =
        var loose = plan
        loose.expectedOldValue = ""
        inner(loose, content, entry)
      let id = vm.propose(scratchPlan("padding", "20px", sskSharedClass))
      foundation[] = foundation[].replace(".destination-card { padding: 18px; }",
        ".destination-card { padding: 22px; }")
      let before = foundation[]
      check not vm.acceptAgentProposedEdit(id).ok
      check vm.refusalOf(id) == DemoFoundationSource & " no longer holds " &
        "the padding value `18px` this proposal was made against; re-run " &
        "the proposal against the source as it is now."
      check vm.statusOf(id) == aepsProposed
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == before
      dispose()

  # Editor spec "Saving": what the write refuses the whole journal for is a
  # fact of the plan (or of the composition), so acceptance refuses it, in the
  # journal's own words, and nothing is journaled to block the user's later
  # writes.

  test "a proposal with no owner key is refused at acceptance, and the next edit is written":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(SourceEditPlan(file: DemoFoundationSource,
        property: "display", oldValue: "block", newValue: "flex",
        scope: pesLocal, sourceScope: sskLocalInstance,
        expectedOldValue: "block"))
      vm.refusedUnchanged(foundation, id,
        "It is not known what this change applies to, so it can't be saved.",
        "Pending source edit is missing a stable source owner key.")
      check vm.commitInspectorValue("overflow", "hidden", sskSharedClass).ok
      vm.save()
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.workspaceEditStage.val != wesFailed
      check foundation[].contains(" overflow: hidden;")
      dispose()

  test "a proposal whose second plan has no owner key is refused at acceptance":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.chat.addAgentEditProposal(AgentEditProposal(
        title: "Two edits", summary: "Two edits",
        sourceEdits: @[scratchPlan("overflow", "scroll", sskSharedClass),
          SourceEditPlan(file: DemoFoundationSource, property: "display",
            oldValue: "block", newValue: "flex", scope: pesLocal,
            sourceScope: sskLocalInstance, expectedOldValue: "block")],
        selectedEditIndexes: @[0, 1], validity: aepvCurrent))
      vm.refusedUnchanged(foundation, id,
        "It is not known what this change applies to, so it can't be saved.",
        "Pending source edit is missing a stable source owner key.")
      dispose()

  test "a proposal with no ownership scope is refused at acceptance, whatever its validity says":
    # A host may publish proposals itself (`proposedEdits` is a signal), so
    # the scope is asked at the act, not only when a proposal is added.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      var plan = scratchPlan("overflow", "scroll", sskSharedClass)
      plan.scope = pesUnspecified
      vm.chat.proposedEdits.val = @[AgentEditProposal(id: "host-1",
        title: "Overflow", sourceEdits: @[plan], selectedEditIndexes: @[0],
        validity: aepvCurrent, status: aepsProposed)]
      vm.refusedUnchanged(foundation, "host-1",
        "It is not known what this change applies to, so it can't be saved.",
        "Pending source edit must use an explicit ownership scope.")
      dispose()

  # A proposal the workspace review rejects is refused at acceptance, not left
  # pending to block later writes: the write runs the project's review over
  # the drafted patches; acceptance drafts them, so it asks the review too
  # (see the header for the hook).

  proc rejectsPadding20(vm: EditorVM; also = "") =
    vm.workspaceEditAdapter.review = proc(patches: seq[WorkspaceFilePatch]):
        WorkspaceReviewResult =
      for patch in patches:
        if "padding: 20px" in patch.afterContent:
          return WorkspaceReviewResult(ok: false, diagnostics: @[
            WorkspaceEditDiagnostic(kind: wedReviewFailed,
              message: "Review: padding 20px is not on the spacing scale.")])
        if also.len > 0 and also in patch.afterContent:
          return WorkspaceReviewResult(ok: false, diagnostics: @[
            WorkspaceEditDiagnostic(kind: wedReviewFailed,
              message: "Review: " & also & " is not allowed.")])
      WorkspaceReviewResult(ok: true)

  test "a proposal the project's review rejects is refused at acceptance, and the next edit is written":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      vm.rejectsPadding20()
      let id = vm.propose(scratchPlan("padding", "20px", sskSharedClass))
      vm.refusedUnchanged(foundation, id,
        "Review: padding 20px is not on the spacing scale.")
      check vm.commitInspectorValue("overflow", "hidden", sskSharedClass).ok
      vm.save()
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.workspaceEditStage.val != wesFailed
      check foundation[].contains(" overflow: hidden;")
      # One the review accepts is written.
      let ok = vm.propose(scratchPlan("padding", "24px", sskSharedClass))
      check vm.acceptAgentProposedEdit(ok).ok
      check foundation[].contains(".destination-card { padding: 24px; }")
      dispose()

  test "a review that rejects a pending edit without the proposal is the write's to report":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("overflow", "hidden", sskSharedClass).ok
      vm.rejectsPadding20(also = "overflow: hidden")
      let id = vm.propose(scratchPlan("padding", "24px", sskSharedClass))
      let accepted = vm.acceptAgentProposedEdit(id)
      check not accepted.ok
      check vm.refusalOf(id) == ""
      check vm.statusOf(id) == aepsFailed
      dispose()

  test "a proposal in a composition with no edit adapter is refused at acceptance":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let plan = scratchPlan("overflow", "scroll", sskSharedClass)
      vm.workspaceEditAdapter = nil
      let id = vm.propose(plan)
      vm.refusedUnchanged(foundation, id,
        "No workspace edit adapter is configured.")
      dispose()

  test "a shared-scope proposal no row shows is judged as shared: no shared display: contents":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      proc displayPlan(scope: PropertyEditScope): SourceEditPlan =
        SourceEditPlan(file: DemoFoundationSource, property: "display",
          oldValue: "block", newValue: "contents",
          schemaKey: "classes.destination-card.display", scope: scope,
          sourceScope: sskSharedClass, expectedOldValue: "block")
      let id = vm.propose(displayPlan(pesShared))
      vm.refusedUnchanged(foundation, id, "The proposed value of display, " &
        "`contents`, is refused: Shared display: contents edits are not " &
        "allowed because descendants lose layout ownership.")
      dispose()

  test "a plan into no CSS declaration carries no CSS value to judge":
    # The vector symbol's markup is the whole file, not a CSS value.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(SourceEditPlan(
        file: "examples/wanderlust/design-system/vector-symbols.svg",
        property: "svgContent", oldValue: "<svg/>",
        newValue: "<svg><title>x; y</title></svg>",
        schemaKey: "symbols.compass.svg", scope: pesShared,
        sourceScope: sskSharedClass, expectedOldValue: "<svg/>"))
      let accepted = vm.acceptAgentProposedEdit(id)
      check accepted.ok
      check vm.refusalOf(id) == ""
      dispose()

  # Editor spec "Saving": a change someone else made to the source after an
  # edit was staged is refused by the write. A proposal is staged when it
  # arrives: each plan records the priority of the declaration it targets
  # then, as an inspector commit records it, and the write refuses a priority
  # that appeared or disappeared before the proposal was accepted.

  proc stagedOnly(plan: SourceEditPlan): SourceEditPlan =
    ## ``plan`` as an agent sends it: stating no priority.
    result = plan
    result.expectedPriority = dpUnknown

  proc priorityOf(vm: EditorVM; id: string): DeclarationPriority =
    for proposal in vm.chat.proposedEdits.val:
      if proposal.id == id: return proposal.sourceEdits[0].expectedPriority

  const Normal = ".destination-card { padding: 18px; }"
  const Important = ".destination-card { padding: 18px !important; }"

  type PriorityCase = object
    recorded: DeclarationPriority
    result: WorkspaceEditResult
    before, after: string
    refusal: string
    status: AgentEditProposalStatus
    pending: int

  proc priorityCase(staged, accepted, value: string;
      expects = true): PriorityCase =
    ## A proposal setting (``value``) or removing ("") the card's padding,
    ## proposed while the rule reads ``staged`` and accepted once it reads
    ## ``accepted``.
    var outcome: PriorityCase
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(Normal, staged)
      let vm = wanderlustVm(foundation)
      var plan = scratchPlan("padding", (if value.len > 0: "20px" else: ""),
        sskSharedClass)
      # As a shared-scope edit of a row read off the preview is planned in
      # the browser: expecting no value.
      if not expects: plan.expectedOldValue = ""
      let id = vm.propose(
        (if value.len > 0: plan.withValue(value) else: plan).stagedOnly)
      outcome.recorded = vm.priorityOf(id)
      foundation[] = foundation[].replace(staged, accepted)
      outcome.before = foundation[]
      outcome.result = vm.acceptAgentProposedEdit(id)
      outcome.after = foundation[]
      outcome.refusal = vm.refusalOf(id)
      outcome.status = vm.statusOf(id)
      outcome.pending = vm.inspector.pendingSourceEdits.val.len
      dispose()
    outcome

  test "a proposal records the priority of the declaration it targets when it arrives":
    for (staged, recorded) in [(Normal, dpNormal), (Important, dpImportant)]:
      for value in ["", "20px"]:
        checkpoint staged & " " & value
        let outcome = priorityCase(staged, staged, value)
        check outcome.recorded == recorded

  test "a proposal whose declaration gained or lost its !important since it arrived is refused at acceptance, nothing staged":
    # The acceptance writes at once, so the change is known at the act: the
    # writer's reason is shown on the proposal, which stays proposed, and
    # nothing is journaled (editor spec "Saving"), for a value write and a
    # removal alike.
    const File = "examples/wanderlust/design-system/foundations.css"
    for value in ["", "20px"]:
      let what = if value.len > 0: "set" else: "reset"
      checkpoint what
      for (staged, accepted, reason) in [
          (Normal, Important, File & " declares padding: 18px !important, " &
            "which gained an `!important` since this edit was made."),
          (Important, Normal, File & " declares padding: 18px, which lost " &
            "its `!important` since this edit was made.")]:
        checkpoint staged & " -> " & accepted
        let outcome = priorityCase(staged, accepted, value)
        check not outcome.result.ok
        check outcome.after == outcome.before
        check outcome.refusal == "Refused to " & what & " padding: " &
          reason & " No source was changed."
        check outcome.result.diagnostics.len == 1
        check outcome.result.diagnostics[0].message ==
          outcome.refusal & " Nothing was changed."
        check outcome.status == aepsProposed
        check outcome.pending == 0

  test "a proposal refused for a changed priority leaves the user's next edit writable":
    # Review C2: refused only by the write, the plan stayed pending and every
    # later write of the user's own edits failed with its reason.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("padding", "20px",
        sskSharedClass).stagedOnly)
      foundation[] = foundation[].replace(Normal, Important)
      check not vm.acceptAgentProposedEdit(id).ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.commitInspectorValue("overflow", "hidden", sskSharedClass).ok
      vm.save()
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.workspaceEditStage.val != wesFailed
      check foundation[].contains(" overflow: hidden;")
      check foundation[].contains(Important)
      dispose()

  test "a value the writer no longer finds is refused at acceptance, not left pending":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      let id = vm.propose(scratchPlan("padding", "20px", sskSharedClass))
      foundation[] = foundation[].replace(Normal,
        ".destination-card { padding: 22px; }")
      let before = foundation[]
      check not vm.acceptAgentProposedEdit(id).ok
      # The writer's own reason, as for a changed priority (review round 2,
      # F4): not the write's "pending edit ... reload or rebase", since
      # nothing of the proposal is pending.
      check vm.refusalOf(id) == "Refused to set padding: " &
        DemoFoundationSource & " declares padding: 22px, not 18px. No " &
        "source was changed."
      check vm.statusOf(id) == aepsProposed
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == before
      dispose()

  test "a pending edit the write cannot make is still the write's to report, not the proposal's":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("overflow", "scroll", sskSharedClass).ok
      # Another author changes what the pending edit expects.
      foundation[] = foundation[].replace("overflow: visible", "overflow: auto")
      let id = vm.propose(scratchPlan("padding", "20px", sskSharedClass))
      let accepted = vm.acceptAgentProposedEdit(id)
      check not accepted.ok
      check vm.refusalOf(id) == ""
      check vm.statusOf(id) == aepsFailed
      dispose()

  test "a proposal whose declaration kept its priority is written, the priority kept":
    for staged in [Normal, Important]:
      checkpoint staged
      let set = priorityCase(staged, staged, "20px")
      check set.result.ok
      check set.after == set.before.replace(staged,
        staged.replace("18px", "20px"))
      let reset = priorityCase(staged, staged, "")
      check reset.result.ok
      check reset.after == reset.before.replace(staged, ".destination-card { }")

  test "a proposal that expects no value records the priority too, and its change is refused":
    for value in ["", "20px"]:
      checkpoint value
      let kept = priorityCase(Normal, Normal, value, expects = false)
      check kept.recorded == dpNormal
      check kept.result.ok
      let gained = priorityCase(Normal, Important, value, expects = false)
      check gained.recorded == dpNormal
      check not gained.result.ok
      check gained.after == gained.before
      check gained.result.diagnostics.len > 0
      check gained.result.diagnostics[0].message.contains(
        "which gained an `!important` since this edit was made.")

  test "a priority the agent states that the file contradicts when it arrives needs a rebase, with that reason":
    # Review L1: refused at acceptance as "lost its `!important` since this
    # edit was made", which nobody did; the agent proposed against another
    # source.
    for (stated, file, reason) in [
        (dpImportant, Normal, " without the `!important` this proposal expects"),
        (dpNormal, Important, " with an `!important` this proposal does not expect")]:
      checkpoint $stated
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource.replace(Normal, file)
        let vm = wanderlustVm(foundation)
        var plan = scratchPlan("padding", "20px", sskSharedClass)
        plan.expectedPriority = stated
        let id = vm.propose(plan)
        check vm.priorityOf(id) == stated
        var proposal: AgentEditProposal
        for candidate in vm.chat.proposedEdits.val:
          if candidate.id == id: proposal = candidate
        check proposal.validity == aepvNeedsRebase
        let said = DemoFoundationSource & " declares padding" & reason &
          ", as it stood when the proposal arrived."
        check proposal.validityDiagnostics.len == 1
        check proposal.validityDiagnostics[0].message == said
        let accepted = vm.acceptAgentProposedEdit(id)
        check not accepted.ok
        check vm.refusalOf(id) == "Agent edit proposal must be rebased or " &
          "re-run before acceptance. " & said
        check vm.inspector.pendingSourceEdits.val.len == 0
        check foundation[] == DemoFoundationInitialSource.replace(Normal, file)
        dispose()

  test "a priority the agent states that the file agrees with is kept and written":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(Normal, Important)
      let vm = wanderlustVm(foundation)
      var plan = scratchPlan("padding", "20px", sskSharedClass)
      plan.expectedPriority = dpImportant
      let id = vm.propose(plan)
      check vm.priorityOf(id) == dpImportant
      check vm.acceptAgentProposedEdit(id).ok
      check foundation[].contains(".destination-card { padding: 20px !important; }")
      dispose()

  test "a proposal in a chat opened later is staged the same way":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(Normal, Important)
      let vm = wanderlustVm(foundation)
      vm.createNewChat()
      let id = vm.propose(scratchPlan("padding", "20px",
        sskSharedClass).stagedOnly)
      check vm.priorityOf(id) == dpImportant
      dispose()

suite "A native-inspector composition refuses at the act what it cannot write":
  ## Editor spec "Saving": a refusal the editor can know at the act is made at
  ## the act, so a refused change never reaches the preview, the history or
  ## the journal first.
  ##
  ## A native-inspector composition writes only through its native worker,
  ## from the inspector's property fields; it has no workspace edit adapter,
  ## so nothing can write an edit staged in the journal. Every other path
  ## that stages one -- canvas gestures and context commands, component
  ## properties and states, foundation tokens, vector edits -- refuses it at
  ## the act with the reason, staging nothing and recording no history.
  ##
  ## Stand-in, justified: the composition is reached by setting what
  ## `source_browser.attachSourceProject` sets for it (`hasAsyncSourceProject`
  ## with no edit adapter). The real attachment needs the browser and the
  ## native worker's control transport, which a headless suite does not have;
  ## the GUI half, `tests/test_editor_native_dirty_gui.mjs`, uses the real one.
  ## Everything else is the production VM.
  proc nativeEditor(project: MemoryProject): EditorVM =
    result = newEditor(project)
    result.workspaceEditAdapter = nil
    result.hasAsyncSourceProject = true
    result.sourceAdapterReady.val = true

  const reason = "This project's native source writer changes source only " &
    "through the inspector's property fields; this edit cannot be written. " &
    "Nothing was changed."

  template nothingStaged(vm: EditorVM) =
    check vm.inspector.pendingSourceEdits.val.len == 0
    check vm.inspector.undoStack.val.len == 0
    check vm.autoSaveGeneration.val == 0
    check vm.workspaceEditStage.val != wesDirty

  test "a canvas resize, spacing or inline text edit is refused":
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      check vm.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
        sourceKey: "dom.topbar", schemaKey: "dom.topbar",
        sourceFile: ComponentFile, sourceLine: 1,
        properties: @[topbarPad("0px")]))
      let before = vm.inspector.selectedElement.val
      for result in [vm.applyDirectCanvasSpacing("padding-top", "8px"),
          vm.applyDirectCanvasResize("width", "80px"),
          vm.applyDirectCanvasInlineText("Hello")]:
        check not result.ok
        check result.diagnostics.len == 1
        check result.diagnostics[0].message == reason
      check vm.inspector.selectedElement.val == before
      vm.nothingStaged()
      dispose()

  test "a canvas reorder is refused":
    ## D1-47: the reorder is refused at the act like the other canvas
    ## gestures, and its order stays where it was.
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      check vm.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
        sourceKey: "dom.topbar", schemaKey: "dom.topbar",
        sourceFile: ComponentFile, sourceLine: 1,
        properties: @[topbarPad("0px"), PropertyInfo(name: "order",
          value: "0", sourceFile: ComponentFile, sourceLine: 1,
          schemaKey: "dom.topbar.order", directStyleAllowed: true)]))
      let before = vm.inspector.selectedElement.val
      let reordered = vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokReorder, property: "order", oldValue: "0", value: "2",
        fromIndex: 0, toIndex: 2, sourceKey: "dom.topbar",
        measurement: "order=2"))
      check not reordered.ok
      check reordered.diagnostics.len == 1
      if reordered.diagnostics.len == 1:
        check reordered.diagnostics[0].message == reason
      check vm.inspector.selectedElement.val == before
      vm.nothingStaged()
      dispose()

  test "a canvas context command that stages is refused; one that stages nothing is not":
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      check vm.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
        sourceKey: "dom.topbar", schemaKey: "dom.topbar",
        sourceFile: ComponentFile, sourceLine: 1,
        properties: @[topbarPad("4px")]))
      let reset = vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokContextCommand, command: dcccReset, property: "padding-top"))
      check not reset.ok
      check reset.diagnostics[0].message == reason
      let copied = vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokContextCommand, command: dcccCopyStyles))
      check copied.ok
      vm.nothingStaged()
      dispose()

  test "a component property or state edit is refused":
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      let tone = vm.tone()
      let edited = vm.editComponentProperty("StatusBadge", "default", "tone", "success")
      check edited.status == pesRejected
      check edited.diagnostics[0].message == reason
      check vm.tone() == tone
      let state = vm.editComponentStateControl("StatusBadge", "default", "loading", "true")
      check state.status == pesRejected
      check vm.variants.undoStack.val.len == 0
      vm.nothingStaged()
      dispose()

  test "a foundation token edit is refused":
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      let edited = vm.editFoundationToken("space.card", "24px")
      check edited.status == pesRejected
      check edited.diagnostics[0].message == reason
      check vm.token() == "16px"
      check vm.foundations.undoStack.val.len == 0
      vm.nothingStaged()
      dispose()

  test "a vector edit is refused":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = nativeEditor(project)
      check vm.selectVectorSymbol(0)
      let before = vm.vectorEditor.document.val.exportVectorDocumentSvg
      # The export holds the objects, not the symbol's content, so the
      # content is compared too: a refused edit changes neither.
      let content = vm.vectorEditor.document.val.symbols[0].svgContent
      let edited = vm.setVectorObjectProperty(VectorPropertyEditRequest(
        objectId: "box", kind: vpkFill, value: "#22C55E"))
      check not edited.ok
      check edited.diagnostics[0].message == reason
      check vm.vectorEditor.document.val.exportVectorDocumentSvg == before
      check vm.vectorEditor.document.val.symbols[0].svgContent == content
      check vm.vectorEditor.symbols.val[0].svgContent == content
      check vm.vectorEditor.undoStack.val.len == 0
      vm.nothingStaged()
      dispose()

  test "a browser vector snapshot is refused":
    # The vector canvas's second entry point (`commitBrowserVectorSvg` ->
    # `commitVectorSourceSnapshot`), from the review of round 1 (FX3).
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      check vm.selectVectorSymbol(0)
      let before = vm.vectorEditor.document.val.exportVectorDocumentSvg
      # The export holds the objects, not the symbol's content, so the
      # content is compared too: a refused edit changes neither.
      let content = vm.vectorEditor.document.val.symbols[0].svgContent
      let edited = vm.commitBrowserVectorSvg(
        "<svg viewBox=\"0 0 24 24\"><path d=\"M1 1h22v22H1z\" /></svg>")
      check not edited.ok
      check edited.diagnostics.len > 0 and edited.diagnostics[0].message == reason
      check vm.vectorEditor.document.val.exportVectorDocumentSvg == before
      check vm.vectorEditor.document.val.symbols[0].svgContent == content
      check vm.vectorEditor.symbols.val[0].svgContent == content
      vm.nothingStaged()
      dispose()

  test "accepting an agent proposal is refused":
    # Native-followup (a): the proposal's plans would be journaled and could
    # never be written; refused at acceptance, nothing staged, the stage not
    # failed, the reason on the proposal, which stays proposed.
    createRoot proc(dispose: proc()) =
      let vm = nativeEditor(MemoryProject())
      let id = vm.chat.addAgentEditProposal(AgentEditProposal(
        title: "Gap", summary: "Set gap to 8px",
        sourceEdits: @[SourceEditPlan(file: ComponentFile, line: 4,
          property: "gap", oldValue: "4px", newValue: "8px",
          expectedOldValue: "4px", schemaKey: "badge.gap", scope: pesLocal)],
        selectedEditIndexes: @[0], validity: aepvCurrent))
      let accepted = vm.acceptAgentProposedEdit(id)
      check not accepted.ok
      check accepted.diagnostics.len == 1
      check accepted.diagnostics[0].message == "This project's native " &
        "source writer changes source only through the inspector's " &
        "property fields; this proposal cannot be written. Nothing was changed."
      var proposal: AgentEditProposal
      for candidate in vm.chat.proposedEdits.val:
        if candidate.id == id: proposal = candidate
      check proposal.status == aepsProposed
      check proposal.refusal.startsWith("This project's native source writer")
      check vm.workspaceEditStage.val != wesFailed
      vm.nothingStaged()
      dispose()

  test "a catalog-only composition still keeps its preview-only canvas edit":
    # Not refused: it claims no persistence (spec "Native project source
    # capabilities"); unchanged by this rule.
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      vm.workspaceEditAdapter = nil
      vm.sourceAdapterReady.val = true
      check vm.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
        sourceKey: "dom.topbar", schemaKey: "dom.topbar",
        sourceFile: ComponentFile, sourceLine: 1,
        properties: @[topbarPad("0px")]))
      check vm.applyDirectCanvasSpacing("padding-top", "8px").ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      dispose()

suite "A native inspector with an edit adapter commits a browser vector snapshot like any vector edit":
  ## Editor spec "Saving": an edit the editor accepts is one change on the
  ## one timeline, undone by Undo, journalled and written through the
  ## project's writer, and a refusal known at the act is made at the act.
  ## A browser snapshot of the vector canvas (`commitBrowserVectorSvg`) in a
  ## native-inspector composition that also has a workspace edit adapter --
  ## so the writer does not refuse it -- is committed through the same path
  ## as every other vector source edit: it gets an undo entry, ends redo,
  ## is journalled and schedules the automatic write, and content the
  ## symbol's file cannot keep is refused at the act.
  ##
  ## Stand-in, as in the suite above: the composition is reached by setting
  ## what `source_browser.attachSourceProject(..., inspectorEditing = true)`
  ## sets (`hasAsyncSourceProject`), here keeping the edit adapter.
  proc nativeEditorWithAdapter(project: MemoryProject): EditorVM =
    result = newEditor(project)
    check not result.workspaceEditAdapter.isNil
    result.hasAsyncSourceProject = true
    result.sourceAdapterReady.val = true

  const Snapshot =
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 32 32\"><path d=\"M4 4h24v24H4z\" fill=\"#22C55E\" /></svg>"

  test "the snapshot is one undoable, journalled edit that ends redo":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = nativeEditorWithAdapter(project)
      vm.openVector(project)
      let original = vm.vectorEditor.symbols.val[0].svgContent
      # An edit undone, so a redo is available for the snapshot to end.
      check vm.setVectorObjectProperty(VectorPropertyEditRequest(
        objectId: "box", kind: vpkFill, value: "#EF4444")).ok
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.commandAvailable(eckRedo)
      check vm.inspector.pendingSourceEdits.val.len == 0
      let undoDepth = vm.vectorEditor.undoStack.val.len
      let generation = vm.autoSaveGeneration.val

      let committed = vm.commitBrowserVectorSvg(Snapshot)
      check committed.ok
      check vm.vectorEditor.symbols.val[0].svgContent.contains("#22C55E")
      check vm.vectorEditor.undoStack.val.len == undoDepth + 1
      check vm.vectorEditor.redoStack.val.len == 0
      check not vm.commandAvailable(eckRedo)
      let pending = vm.inspector.pendingSourceEdits.val
      check pending.len == 1
      if pending.len == 1:
        check pending[0].schemaKey == "symbols.safe.svg"
        check pending[0].oldValue == original
        check pending[0].newValue.contains("#22C55E")
      check vm.autoSaveGeneration.val == generation + 1
      check vm.workspaceEditStage.val == wesDirty

      # Undo takes the snapshot back: the content and the journal both.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.vectorEditor.symbols.val[0].svgContent == original
      check vm.vectorEditor.document.val.symbols[0].svgContent == original
      check vm.inspector.pendingSourceEdits.val.len == 0
      dispose()

  test "content the symbol's file cannot keep is refused at the act":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = nativeEditorWithAdapter(project)
      vm.openVector(project)
      let content = vm.vectorEditor.symbols.val[0].svgContent
      let refused = vm.commitBrowserVectorSvg(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 32 32\"><defs><mask id=\"m\"><rect width=\"32\" height=\"32\" fill=\"#fff\" /></mask></defs><rect id=\"box\" x=\"4\" y=\"4\" width=\"12\" height=\"12\" mask=\"url(#m)\" /></svg>")
      check not refused.ok
      check refused.diagnostics.len > 0
      check vm.vectorEditor.symbols.val[0].svgContent == content
      check vm.vectorEditor.document.val.symbols[0].svgContent == content
      check vm.vectorEditor.undoStack.val.len == 0
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.autoSaveGeneration.val == 0
      dispose()

suite "A component-variant edit the project's writer refuses is refused at the act":
  ## A project's writer may state, without a write, why it cannot write an
  ## edit (`WorkspaceEditAdapter.editRefusal`), and the editor asks it when
  ## an edit is committed. A component variant's field, property or state
  ## edit the writer refuses is refused there, with the writer's reason, as
  ## a Foundations token edit is ("a Foundations edit of a token declared
  ## twice is refused at the act", below): nothing is staged, previewed,
  ## journaled or written. The statement is the stand-in the header
  ## describes. The positive control makes the same edits, with the same
  ## values, where the writer accepts them.
  const SampleOriginal = ComponentOriginal & "badge.sampleLabel=Weekly report\n"

  type StatingWriter = ref object
    refuses: string
      ## The one value the writer states it cannot write; "" refuses none.
    asked: seq[SourceEditPlan]
      ## Each plan the editor asked it about, in order.

  func statement(file, property: string): string =
    ## What the writer states against the value it refuses.
    file & " cannot hold this " & property & " value."

  proc statingEditor(project: MemoryProject; writer: StatingWriter): EditorVM =
    ## The pipeline's editor and writer, with a sample-data field on the
    ## badge, on a line of its own in the file, and the writer's statement.
    result = newEditor(project)
    project.files[ComponentFile] = SampleOriginal
    var badge = badgeVariant()
    badge.fields = @[ComponentVariantField(name: "sampleLabel",
      kind: cvfkSampleData, value: "Weekly report",
      sourceFile: ComponentFile, sourceLine: 5,
      schemaKey: "badge.sampleLabel")]
    result.variants.variants.val = @[badge]
    result.workspaceEditAdapter.editRefusal = proc(plan: SourceEditPlan;
        schema: WorkspaceEditableSchemaEntry): string =
      writer.asked.add plan
      if writer.refuses.len > 0 and plan.newValue == writer.refuses:
        statement(schema.file, plan.property)
      else:
        ""

  template refusedByTheWriter(vm: EditorVM; writer: StatingWriter;
      edited: ComponentVariantEditResult; planProperty: string;
      sourceLine: int) =
    ## Refused, where the edit was made, with what the writer stated about
    ## this edit's plan. (The parameters are not named after the fields
    ## read here: a template substitutes its parameters after a dot too.)
    check edited.status == pesRejected
    check writer.asked.len == 1
    if writer.asked.len == 1:
      check writer.asked[0].property == planProperty
      check writer.asked[0].newValue == writer.refuses
    check edited.diagnostics.len == 1
    if edited.diagnostics.len == 1:
      check edited.diagnostics[0].message ==
        statement(ComponentFile, planProperty) & " Nothing was changed."
      check edited.diagnostics[0].field == planProperty
      check edited.diagnostics[0].file == ComponentFile
      check edited.diagnostics[0].line == sourceLine
    check vm.variants.diagnostics.val == edited.diagnostics

  template nothingMoved(vm: EditorVM; project: MemoryProject;
      variantsBefore: seq[ComponentVariantDefinition]) =
    ## Nothing previewed (the variant the preview renders is as it was),
    ## journaled, put in history, scheduled or written.
    check vm.variants.variants.val == variantsBefore
    check vm.inspector.sourcePreviews.val.len == 0
    check vm.chat.accumulatedEdits.val.len == 0
    check vm.inspector.pendingSourceEdits.val.len == 0
    check vm.variants.undoStack.val.len == 0
    check vm.autoSaveGeneration.val == 0
    check vm.workspaceEditStage.val != wesDirty
    check project.writes == 0
    check project.files[ComponentFile] == SampleOriginal

  test "a variant field value the writer refuses is refused, nothing staged":
    # A sample label pasted with a line break, which a writer of one-line
    # `key=value` entries cannot hold.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter(refuses: "Weekly\nreport")
      let vm = statingEditor(project, writer)
      let before = vm.variants.variants.val
      let edited = vm.editComponentVariantField("StatusBadge", "default",
        "sampleLabel", "Weekly\nreport")
      vm.refusedByTheWriter(writer, edited, "sampleLabel", 5)
      vm.nothingMoved(project, before)
      dispose()

  test "a component property value the writer refuses is refused, nothing staged":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter(refuses: "All\ncustomers")
      let vm = statingEditor(project, writer)
      let before = vm.variants.variants.val
      let edited = vm.editComponentProperty("StatusBadge", "default", "label",
        "All\ncustomers")
      vm.refusedByTheWriter(writer, edited, "label", 2)
      vm.nothingMoved(project, before)
      dispose()

  test "a component state value the writer refuses is refused, nothing staged":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter(refuses: "true")
      let vm = statingEditor(project, writer)
      let before = vm.variants.variants.val
      let edited = vm.editComponentStateControl("StatusBadge", "default",
        "loading", "true")
      vm.refusedByTheWriter(writer, edited, "state.loading", 3)
      vm.nothingMoved(project, before)
      dispose()

  test "the same edits are staged and written where the writer accepts them":
    # The positive control: the writer is asked about each edit's plan, as
    # above, and states nothing against it.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter()
      let vm = statingEditor(project, writer)
      check vm.editComponentVariantField("StatusBadge", "default",
        "sampleLabel", "Weekly\nreport").status == pesAccepted
      check vm.editComponentProperty("StatusBadge", "default", "label",
        "All\ncustomers").status == pesAccepted
      check vm.editComponentStateControl("StatusBadge", "default", "loading",
        "true").status == pesAccepted
      var asked: seq[string]
      for plan in writer.asked:
        asked.add plan.property & "=" & plan.newValue
      check asked == @["sampleLabel=Weekly\nreport", "label=All\ncustomers",
        "state.loading=true"]
      check vm.variants.diagnostics.val.len == 0
      let badge = vm.variants.variants.val[0]
      check badge.fields[0].value == "Weekly\nreport"
      check badge.properties[1].value == "All\ncustomers"
      check badge.stateControls[0].value == "true"
      check vm.inspector.pendingSourceEdits.val.len == 3
      check vm.variants.undoStack.val.len == 3
      check vm.autoSaveGeneration.val == 3
      vm.save()
      check project.files[ComponentFile] == SampleOriginal
        .replace("badge.sampleLabel=Weekly report",
          "badge.sampleLabel=Weekly\nreport")
        .replace("badge.label=Customers", "badge.label=All\ncustomers")
        .replace("badge.loading=false", "badge.loading=true")
      dispose()

suite "Every component-variant commit asks the schema and the writer at the act":
  ## Every path that stages a source edit is a commit (editor spec
  ## "Saving"), creating a story for a component state included, and a
  ## refusal the editor can know at the act is made at the act: an edit no
  ## project schema entry represents, and an edit the project's writer
  ## states it cannot write (`WorkspaceEditAdapter.editRefusal`), are refused
  ## when they are committed, with the reason, and nothing is previewed,
  ## journaled, put in history, scheduled or written. The writer's statement
  ## is the stand-in the header describes; the variant whose source file no
  ## schema entry owns is a component declared in a file the project's
  ## writer does not own, which the in-memory writer's schema (one entry for
  ## `components.schema`) cannot represent. The positive controls make the
  ## same commits where the schema represents them and the writer accepts.
  const UnownedFile = "unowned.schema"
  const
    UnrepresentableDetail =
      "No project schema or source map entry can safely represent this edit."
    ValueUnrepresentable = "Can't change this value here. Nothing was changed."

  type StatingWriter = ref object
    refuses: string
      ## The one value the writer states it cannot write; "" refuses none.
    asked: seq[SourceEditPlan]
      ## Each plan the editor asked it about, in order.

  func statement(file, property: string): string =
    ## What the writer states against the value it refuses.
    file & " cannot hold this " & property & " value."

  proc unownedVariant(): ComponentVariantDefinition =
    ## The badge, declared in a file no schema entry owns, with a
    ## sample-data field.
    result = badgeVariant()
    result.variantKey = "unowned"
    for prop in result.properties.mitems: prop.sourceFile = UnownedFile
    for state in result.stateControls.mitems: state.sourceFile = UnownedFile
    result.fields = @[ComponentVariantField(name: "sampleLabel",
      kind: cvfkSampleData, value: "Weekly report",
      sourceFile: UnownedFile, sourceLine: 5,
      schemaKey: "badge.sampleLabel")]

  proc statingEditor(project: MemoryProject; writer: StatingWriter): EditorVM =
    ## The pipeline's editor and writer, with the writer's statement, the
    ## badge and the badge declared in a file no schema entry owns.
    result = newEditor(project)
    result.variants.variants.val = @[badgeVariant(), unownedVariant()]
    result.workspaceEditAdapter.editRefusal = proc(plan: SourceEditPlan;
        schema: WorkspaceEditableSchemaEntry): string =
      writer.asked.add plan
      if writer.refuses.len > 0 and plan.newValue == writer.refuses:
        statement(schema.file, plan.property)
      else:
        ""

  template nothingMoved(vm: EditorVM; project: MemoryProject;
      variantsBefore: seq[ComponentVariantDefinition]) =
    ## Nothing previewed (the variants the preview renders are as they were),
    ## journaled, put in history, scheduled or written.
    check vm.variants.variants.val == variantsBefore
    check vm.inspector.sourcePreviews.val.len == 0
    check vm.chat.accumulatedEdits.val.len == 0
    check vm.inspector.pendingSourceEdits.val.len == 0
    check vm.variants.undoStack.val.len == 0
    check vm.autoSaveGeneration.val == 0
    check vm.workspaceEditStage.val != wesDirty
    check project.writes == 0
    check project.files[ComponentFile] == ComponentOriginal

  template refusedWith(vm: EditorVM; commit: ComponentVariantEditResult;
      reason, planProperty, planFile: string) =
    ## Refused where the commit was made, with ``reason``. ``commit`` is
    ## made once (a template substitutes its argument at every use).
    let edited = commit
    check edited.status == pesRejected
    check edited.diagnostics.len == 1
    if edited.diagnostics.len == 1:
      check edited.diagnostics[0].message == reason
      check edited.diagnostics[0].field == planProperty
      check edited.diagnostics[0].file == planFile
    check vm.variants.diagnostics.val == edited.diagnostics

  test "a story for a state the writer refuses is refused, nothing staged":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      # The story the command creates is named "<variant> <state>".
      let writer = StatingWriter(refuses: "default loading")
      let vm = statingEditor(project, writer)
      let before = vm.variants.variants.val
      let created = vm.createStoryForComponentState("StatusBadge", "default",
        "loading")
      vm.refusedWith(created,
        statement(ComponentFile, "story.loading") & " Nothing was changed.",
        "story.loading", ComponentFile)
      check writer.asked.len == 1
      if writer.asked.len == 1:
        check writer.asked[0].property == "story.loading"
      check vm.variants.variants.val[0].stateControls[0].story == badgeStory
      vm.nothingMoved(project, before)
      dispose()

  test "the create-story command reports the writer's reason, nothing staged":
    # The editor command writes at once; a commit refused at the act is
    # reported with its reason, not as an unknown component or state.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter(refuses: "default loading")
      let vm = statingEditor(project, writer)
      var permissions = vm.workspacePermissions.val
      permissions.createStory = true
      vm.workspacePermissions.val = permissions
      vm.workspaceEditAdapter.durableSourceControl = true
      vm.workspaceEditAdapter.compile = proc(stories: seq[StoryRef]):
          WorkspaceOperationResult = WorkspaceOperationResult(ok: true)
      vm.workspaceEditAdapter.reloadPreview = proc(stories: seq[StoryRef];
          force: bool): WorkspaceOperationResult =
        WorkspaceOperationResult(ok: true)
      let before = vm.variants.variants.val
      let ran = control.runEditorCommand(vm, EditorCommandRequest(
        kind: eckCreateStory, component: "StatusBadge", variantKey: "default",
        stateKey: "loading"))
      check ran.status == ecsFailed
      check ran.diagnostic.strip() ==
        statement(ComponentFile, "story.loading") & " Nothing was changed."
      vm.nothingMoved(project, before)
      dispose()

  test "a component commit no schema entry represents is refused, nothing staged":
    # Each of the four commits, of the badge declared in a file the
    # project's schema does not own. The writer is not asked: it states
    # nothing about a plan the schema cannot resolve.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter()
      let vm = statingEditor(project, writer)
      let before = vm.variants.variants.val
      vm.refusedWith(vm.editComponentVariantField("StatusBadge", "unowned",
        "sampleLabel", "Monthly report"), ValueUnrepresentable, "sampleLabel",
        UnownedFile)
      check vm.variants.diagnostics.val[0].detail == UnrepresentableDetail
      vm.nothingMoved(project, before)
      vm.refusedWith(vm.editComponentProperty("StatusBadge", "unowned",
        "tone", "success"), "Can't change the tone here. Nothing was changed.", "tone", UnownedFile)
      vm.nothingMoved(project, before)
      vm.refusedWith(vm.editComponentStateControl("StatusBadge", "unowned",
        "loading", "true"), ValueUnrepresentable, "state.loading", UnownedFile)
      vm.nothingMoved(project, before)
      vm.refusedWith(vm.createStoryForComponentState("StatusBadge",
        "unowned", "loading"), ValueUnrepresentable, "story.loading", UnownedFile)
      vm.nothingMoved(project, before)
      check writer.asked.len == 0
      dispose()

  test "the same commits are staged where the schema and the writer accept them":
    # The positive control: the badge the schema owns, and a writer that
    # states nothing against any of it.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let writer = StatingWriter()
      let vm = statingEditor(project, writer)
      check vm.editComponentProperty("StatusBadge", "default", "tone",
        "success").status == pesAccepted
      check vm.editComponentStateControl("StatusBadge", "default", "loading",
        "true").status == pesAccepted
      let created = vm.createStoryForComponentState("StatusBadge", "default",
        "loading")
      check created.status == pesAccepted
      var asked: seq[string]
      for plan in writer.asked:
        asked.add plan.property & "=" & plan.newValue
      check asked == @["tone=success", "state.loading=true",
        "story.loading=default loading"]
      check vm.variants.diagnostics.val.len == 0
      check vm.variants.variants.val[0].stateControls[0].story.name ==
        "default loading"
      check vm.inspector.pendingSourceEdits.val.len == 3
      check vm.variants.undoStack.val.len == 3
      check vm.autoSaveGeneration.val == 3
      dispose()

suite "A foundation token edit writes only the token's own declaration":
  # Editor spec "Native project source capabilities" (editing a token changes
  # its owner declaration and keeps the use-site `var()` binding) and "Saving"
  # (an edit changes exactly the one owning declaration). The example's
  # production writer and save, over its real foundation source, in which
  # `--wl-type-body-size` and `--wl-space-card` are both `16px`. No mock
  # writer.

  func tokenText(source, name: string): string =
    ## The text after `name:` up to its `;`, as written.
    let at = source.find(name & ":")
    doAssert at >= 0, name
    let stop = source.find(';', at)
    source[at + name.len + 1 ..< stop].strip()

  proc writeFoundation(vm: EditorVM): WorkspaceEditResult =
    ## One save of everything pending, as the debounce's `eckSave` writes it.
    vm.applyWorkspaceFileEdits()

  test "a single edit leaves a token with the same value untouched":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      vm.save()
      check foundation[] == DemoFoundationInitialSource.replace(
        "--wl-space-card: 16px;", "--wl-space-card: 20px;")
      check foundation[].tokenText("--wl-type-body-size") == "16px"
      dispose()

  test "two sequential edits of tokens with the same value both save":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("type.body.size", "18px").status == pesAccepted
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.save()
      check foundation[] == DemoFoundationInitialSource
        .replace("--wl-type-body-size: 16px;", "--wl-type-body-size: 18px;")
        .replace("--wl-space-card: 16px;", "--wl-space-card: 20px;")
      dispose()

  test "the same in the other order, written one at a time":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      vm.save()
      check vm.editFoundationToken("type.body.size", "18px").status == pesAccepted
      vm.save()
      check foundation[] == DemoFoundationInitialSource
        .replace("--wl-type-body-size: 16px;", "--wl-type-body-size: 18px;")
        .replace("--wl-space-card: 16px;", "--wl-space-card: 20px;")
      dispose()

  test "a token whose declaration changed underneath is refused, nothing written":
    # The other `16px` is still in the file, so only the writer's check of
    # the token's own declaration can tell the edit is stale.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      let underneath = DemoFoundationInitialSource.replace(
        "--wl-space-card: 16px;", "--wl-space-card: 12px;")
      foundation[] = underneath
      let saved = vm.writeFoundation()
      check not saved.ok
      check saved.diagnostics.len == 1
      if saved.diagnostics.len == 1:
        check saved.diagnostics[0].kind == wedSourceConflict
        check saved.diagnostics[0].message.contains(
          "declares --wl-space-card: 12px, not 16px")
      check foundation[] == underneath
      dispose()

  test "a token whose value is gone from the file is refused, nothing written":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("radius.card", "20px").status == pesAccepted
      let underneath = DemoFoundationInitialSource.replace(
        "--wl-radius-card: 14px;", "--wl-radius-card: 10px;")
      foundation[] = underneath
      check not vm.writeFoundation().ok
      check foundation[] == underneath
      dispose()

  test "alias values: an alias edit leaves a same-valued alias untouched":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("space.card", "token(radius.card)").status == pesAccepted
      check foundation[].tokenText("--wl-type-body-size") == "16px"
      check vm.editFoundationToken("type.body.size", "token(radius.card)").status == pesAccepted
      vm.save()
      check foundation[].tokenText("--wl-space-card") == "token(radius.card)"
      check foundation[].tokenText("--wl-type-body-size") == "token(radius.card)"
      # Both now hold the same alias; changing one changes only that one.
      check vm.editFoundationToken("space.card", "token(shadow.card)").status == pesAccepted
      vm.save()
      check foundation[].tokenText("--wl-space-card") == "token(shadow.card)"
      check foundation[].tokenText("--wl-type-body-size") == "token(radius.card)"
      check foundation[].tokenText("--wl-action-primary") == "token(color.blue.600)"
      dispose()

  test "alias values: the semantic alias is rewritten in its own declaration":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource & ".alias-copy { --x: token(color.blue.600); }\n"
      let before = foundation[]
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("semantic.action.primary", "#1D4ED8").status == pesAccepted
      vm.save()
      check foundation[] == before.replace(
        "--wl-action-primary: token(color.blue.600);",
        "--wl-action-primary: #1D4ED8;")
      dispose()

  test "a multi-line declaration keeps its layout, and the other lines stay":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource
        .replace("--wl-space-card: 16px;", "--wl-space-card:\n  16px\n;")
        .replace("--wl-shadow-card: 0 12px 28px #0F172A;",
          "--wl-shadow-card\n  : 0 12px 28px #0F172A;")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("type.body.size", "18px").status == pesAccepted
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      check vm.editFoundationToken("shadow.card", "0 4px 8px #0F172A").status == pesAccepted
      vm.save()
      check foundation[] == source
        .replace("--wl-type-body-size: 16px;", "--wl-type-body-size: 18px;")
        .replace("--wl-space-card:\n  16px\n;", "--wl-space-card:\n  20px\n;")
        .replace("--wl-shadow-card\n  : 0 12px 28px #0F172A;",
          "--wl-shadow-card\n  : 0 4px 8px #0F172A;")
      dispose()

  test "a var() use site of the token keeps its binding":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: var(--wl-space-card); margin: 16px; }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      vm.save()
      check foundation[] == source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 20px;")
      dispose()

  test "a token edit at a bound inspector row's token scope writes the token's declaration":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        "--wl-shadow-card: 0 12px 28px #0F172A;",
        "--wl-shadow-card: 0 14px 28px #0F172A;")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      # `border-radius` is bound to `radius.card` (14px); `14px` also
      # appears in the shadow above.
      check vm.editSharedDesignProperty("border-radius", "20px",
        sskComponentToken).status == pesAccepted
      vm.save()
      check foundation[] == source.replace("--wl-radius-card: 14px;",
        "--wl-radius-card: 20px;")
      dispose()

  proc rowValue(vm: EditorVM; property: string): string =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == property: return prop.value

  proc scopeChoice(vm: EditorVM; property: string;
      kind: SourceScopeChoiceKind): SourceScopeChoice =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == property:
        for choice in vm.sourceScopeChoices(prop):
          if choice.kind == kind: return choice

  test "a row the token does not set: its token scope is disabled with the reason, refused at the act":
    # The example's padding row is the class rule's 18px; the schema names
    # `space.card` (16px) as the component's padding token. Writing the
    # token would not change the card's padding, and writing the class rule
    # would reroute the edit (editor spec "Saving"). The scope is shown
    # disabled with the writer's reason and a commit is refused before
    # anything is previewed, journaled or written.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      const reason = "The --wl-space-card token holds 16px, not 18px, so it " &
        "does not set this element's padding."
      let chip = vm.scopeChoice("padding", sskComponentToken)
      check chip.kind == sskComponentToken
      check not chip.editable
      check chip.reason == reason
      let committed = vm.commitInspectorValue("padding", "20px",
        sskComponentToken)
      check not committed.ok
      check vm.rowValue("padding") == "18px"
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      # Nothing is left pending to block a later edit's write.
      check vm.editFoundationToken("radius.card", "20px").status == pesAccepted
      vm.save()
      check foundation[] == DemoFoundationInitialSource.replace(
        "--wl-radius-card: 14px;", "--wl-radius-card: 20px;")
      dispose()

  test "two token-scope edits of a bound row before the write are both admitted":
    # The second edit expects the first's unwritten value; the writer is
    # asked about it against the file as it is now.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("border-radius", "20px",
        sskComponentToken).ok
      check vm.scopeChoice("border-radius", sskComponentToken).editable
      check vm.commitInspectorValue("border-radius", "24px",
        sskComponentToken).ok
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.save()
      check foundation[] == DemoFoundationInitialSource.replace(
        "--wl-radius-card: 14px;", "--wl-radius-card: 24px;")
      dispose()

  test "a row whose declaration is the token's var() edits the token at its scope":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: var(--wl-space-card); }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.value = "var(--wl-space-card)"
      check vm.selectInspectorElement(element)
      check vm.scopeChoice("padding", sskComponentToken).editable
      check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
      vm.save()
      check foundation[] == source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 20px;")
      dispose()

  test "a row whose declaration is the token's var() is read past a block nested in its rule (resolver3)":
    # A nested block's `padding` is another rule's, not the element's own
    # declaration, so the token still sets this element's padding.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: var(--wl-space-card); & .x { padding: 3px; } }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.value = "var(--wl-space-card)"
      check vm.selectInspectorElement(element)
      let chip = vm.scopeChoice("padding", sskComponentToken)
      check chip.editable
      check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
      vm.save()
      check foundation[] == source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 20px;")
      dispose()

  test "a preview capture of the padding row (no provenance): token scope refused at the act":
    # A click on the preview selects the row as a capture (`computed:` or
    # `iframe-dom:`), whose plan expects nothing. The element's own
    # declaration -- `.destination-card { padding: 18px; }` -- decides.
    for detail in ["computed:padding", "iframe-dom:padding"]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        for prop in element.properties.mitems:
          if prop.name == "padding": prop.originDetail = detail
        check vm.selectInspectorElement(element)
        let chip = vm.scopeChoice("padding", sskComponentToken)
        check not chip.editable
        check chip.reason == "The --wl-space-card token holds 16px, not " &
          "18px, so it does not set this element's padding."
        check not vm.commitInspectorValue("padding", "18px",
          sskComponentToken).ok
        check not vm.commitInspectorValue("padding", "22px",
          sskComponentToken).ok
        check vm.rowValue("padding") == "18px"
        check vm.inspector.pendingSourceEdits.val.len == 0
        check foundation[] == DemoFoundationInitialSource
        # The class scope still writes the class rule only.
        check vm.commitInspectorValue("padding", "22px", sskSharedClass).ok
        vm.save()
        check foundation[] == DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }",
          ".destination-card { padding: 22px; }")
        dispose()

  test "a preview capture of a row whose rule uses var(--token) edits the token":
    for detail in ["computed:padding", "iframe-dom:padding"]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }",
          ".destination-card { padding: var(--wl-space-card); }")
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.originDetail = detail
            prop.value = "16px"
        check vm.selectInspectorElement(element)
        check vm.scopeChoice("padding", sskComponentToken).editable
        check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
        vm.save()
        check foundation[] == source.replace("--wl-space-card: 16px;",
          "--wl-space-card: 20px;")
        dispose()

  test "a rule holding the token's value, not its var(), is refused at its scope":
    # Same value, no reference: the token still does not set this element.
    for detail in ["class:destination-card", "computed:padding"]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }",
          ".destination-card { padding: 16px; }")
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.value = "16px"
            prop.originDetail = detail
        check vm.selectInspectorElement(element)
        let chip = vm.scopeChoice("padding", sskComponentToken)
        check not chip.editable
        check chip.reason == "This element's padding is declared 16px in " &
          "the .destination-card rule, not as var(--wl-space-card), so the " &
          "--wl-space-card token does not set it."
        check not vm.commitInspectorValue("padding", "20px",
          sskComponentToken).ok
        check foundation[] == source
        dispose()

  test "a row bound to another token's var() is refused at this token's scope":
    # border-radius has no class rule of its own here, so only its value
    # can tell: var(--wl-space-card) is not the --wl-radius-card token.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "border-radius": prop.value = "var(--wl-space-card)"
      check vm.selectInspectorElement(element)
      let chip = vm.scopeChoice("border-radius", sskComponentToken)
      check not chip.editable
      check chip.reason == "The --wl-radius-card token holds 14px, not " &
        "var(--wl-space-card), so it does not set this element's border-radius."
      check not vm.commitInspectorValue("border-radius", "20px",
        sskComponentToken).ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "a pending Foundations edit does not admit a row the token does not set":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      # The unbound padding row (its rule says 18px).
      check not vm.scopeChoice("padding", sskComponentToken).editable
      check not vm.commitInspectorValue("padding", "24px",
        sskComponentToken).ok
      # A row with no rule of its own, whose value (10px) is neither the
      # token's on disk (14px) nor the pending edit's.
      check vm.editFoundationToken("radius.card", "20px").status == pesAccepted
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "border-radius": prop.value = "10px"
      check vm.selectInspectorElement(element)
      check not vm.scopeChoice("border-radius", sskComponentToken).editable
      check not vm.commitInspectorValue("border-radius", "24px",
        sskComponentToken).ok
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.save()
      check foundation[] == DemoFoundationInitialSource
        .replace("--wl-space-card: 16px;", "--wl-space-card: 20px;")
        .replace("--wl-radius-card: 14px;", "--wl-radius-card: 20px;")
      dispose()

  test "a token-scope edit after a written edit's undo, before the undo is written, is admitted":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = wanderlustVm(foundation)
      check vm.commitInspectorValue("border-radius", "20px",
        sskComponentToken).ok
      vm.save()
      check foundation[].tokenText("--wl-radius-card") == "20px"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.rowValue("border-radius") == "14px"
      check vm.scopeChoice("border-radius", sskComponentToken).editable
      check vm.commitInspectorValue("border-radius", "24px",
        sskComponentToken).ok
      vm.save()
      check foundation[] == DemoFoundationInitialSource.replace(
        "--wl-radius-card: 14px;", "--wl-radius-card: 24px;")
      dispose()

  test "a var() row's token edit is refused at save when the token changed underneath":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: var(--wl-space-card); }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.value = "var(--wl-space-card)"
      check vm.selectInspectorElement(element)
      check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
      let underneath = source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 12px;")
      foundation[] = underneath
      let saved = vm.applyWorkspaceFileEdits()
      check not saved.ok
      check saved.diagnostics.len == 1
      if saved.diagnostics.len == 1:
        check saved.diagnostics[0].kind == wedSourceConflict
        check saved.diagnostics[0].message.contains(
          "declares --wl-space-card: 12px, not 16px")
      check foundation[] == underneath
      dispose()

  test "a var() row's token edit is refused at save when its use site changed underneath":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: var(--wl-space-card); }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.value = "var(--wl-space-card)"
      check vm.selectInspectorElement(element)
      check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
      let underneath = source.replace("padding: var(--wl-space-card);",
        "padding: 16px;")
      foundation[] = underneath
      let saved = vm.applyWorkspaceFileEdits()
      check not saved.ok
      check foundation[] == underneath
      dispose()

  const varRule = ".destination-card { padding: var(--wl-space-card); }"

  proc cascadeElement(decider: string; conditions = "";
      extraRules: seq[string] = @[]): ElementRef =
    ## The card as a click on the preview captures it: padding read without
    ## provenance, and the preview cascade's answer for it.
    result = demoInspectorElement()
    result.matchedRules = @[".destination-card", ".long-tail-card"] & extraRules
    for prop in result.properties.mitems:
      if prop.name == "padding":
        prop.originDetail = "computed:padding"
        prop.value = "18px"
        prop.cascadeDecider = decider
        prop.cascadeConditions = conditions

  test "a token-scope row edit is refused where another declaration decides the property":
    # The element's rule carries the token (var()), but the preview's
    # cascade says another declaration decides padding for this element:
    # writing the token would change only the token's other uses.
    for (decider, conditions, extraCss, extraRules) in [
        ("#card-x", "", "#card-x { padding: 18px; }\n", @["#card-x"]),
        ("style", "", "", newSeq[string]()),
        ("@media (min-width: 1px) .destination-card", "@media (min-width: 1px)",
          "@media (min-width: 1px) {\n  .destination-card { padding: 18px; }\n}\n",
          @["@media (min-width: 1px) .destination-card"]),
        (".card-b", "", ".card-b { padding: 18px; }\n", @[".card-b"])]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule) & extraCss
        foundation[] = source
        let vm = wanderlustVm(foundation)
        check vm.selectInspectorElement(cascadeElement(decider, conditions,
          extraRules))
        let chip = vm.scopeChoice("padding", sskComponentToken)
        check not chip.editable
        let deciding = if decider == "style": "The element's inline style"
          else: "`" & decider & "`"
        check chip.reason == deciding & " decides padding for this element " &
          "ahead of `.destination-card`, whose var() carries the token, so " &
          "changing the token would not change what this element renders; " &
          "it would change only the token's other uses."
        check not vm.commitInspectorValue("padding", "18px",
          sskComponentToken).ok
        check vm.inspector.pendingSourceEdits.val.len == 0
        check foundation[] == source
        dispose()

  test "a token-scope row edit is admitted where the element's var() rule decides":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", varRule)
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = cascadeElement(".destination-card")
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.value = "16px"
      check vm.selectInspectorElement(element)
      check vm.scopeChoice("padding", sskComponentToken).editable
      check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
      vm.save()
      check foundation[] == source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 20px;")
      dispose()

  test "a token-scope row edit follows the resolver's stated deciders":
    # The resolver's whole answer (`cascadeStated`): a token's `var()` in
    # the element's rule renders where that rule decides one of the
    # property's longhands at rest (`cascadeDeciders`), whatever the edit's
    # homes; an animation deciding every longhand leaves it nothing.
    for (deciders, admitted) in [
        (@[".destination-card", "#card-x"], true),
        (@["@animation rvgrow"], false),
        (@["#card-x"], false)]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule) &
          "#card-x { padding-top: 18px; }\n"
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = cascadeElement("", extraRules = @["#card-x"])
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.value = "16px"
            prop.cascadeStated = true
            prop.cascadeDeciders = deciders
            prop.cascadeDecider = if deciders.len == 1: deciders[0] else: ""
            # Homes never admit a token edit: it writes no declaration.
            prop.cascadeHomes = @[".destination-card"]
        check vm.selectInspectorElement(element)
        let chip = vm.scopeChoice("padding", sskComponentToken)
        check chip.editable == admitted
        if not admitted:
          check "whose var() carries the token, so changing the token " &
            "would not change what this element renders" in chip.reason
          if deciders == @["@animation rvgrow"]:
            check chip.reason.startsWith("The CSS animation `rvgrow` decides padding")
        check vm.commitInspectorValue("padding", "20px",
          sskComponentToken).ok == admitted
        dispose()

  test "a token-scope edit where a rule of the writer's name decides, told apart by place":
    # The resolver names a deciding rule with its place (`name @in place`)
    # only where another rule of its name declares the property too: then
    # which of them carries the token's var() cannot be told, and the token
    # edit is refused saying so (never "ahead of" a rule of the writer's own
    # name). Named plainly, the deciding rule is the writer's, also where the
    # capture matches its name twice (a later twin that sets only `color`),
    # and the token edit is admitted.
    for (deciders, matched, admitted) in [
        (@[".destination-card @in rule 1 of the style sheet imported by " &
          "rule 1 of style sheet 2"], 1, false),
        (@[".destination-card @in rule 2 of style sheet 1"], 2, false),
        (@[".destination-card"], 2, true)]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule)
        let vm = wanderlustVm(foundation)
        var element = cascadeElement("")
        for i in 1 ..< matched: element.matchedRules.add ".destination-card"
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.value = "16px"
            prop.cascadeStated = true
            prop.cascadeDeciders = deciders
            prop.cascadeDecider = deciders[0]
        check vm.selectInspectorElement(element)
        let chip = vm.scopeChoice("padding", sskComponentToken)
        check chip.editable == admitted
        if not admitted:
          check chip.reason.startsWith("The preview cannot tell whether " &
            "changing padding through the token would change what this " &
            "element renders")
          check "ahead of" notin chip.reason
        check vm.commitInspectorValue("padding", "20px",
          sskComponentToken).ok == admitted
        dispose()

  test "two top-level rules for the element's class: token scope refused at the act":
    # Reviewer case K1: which of the rules owns padding cannot be told.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        varRule & "\n.destination-card { padding: 18px; }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.originDetail = "computed:padding"
      check vm.selectInspectorElement(element)
      let chip = vm.scopeChoice("padding", sskComponentToken)
      check not chip.editable
      check chip.reason == "This element's own padding declaration cannot " &
        "be identified (the source has 2 .destination-card rules), so " &
        "whether the --wl-space-card token sets it cannot be told."
      check not vm.commitInspectorValue("padding", "18px",
        sskComponentToken).ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == source
      dispose()

  test "a var() row's token edit is refused at save when its owner can no longer be identified":
    # Changes made underneath after the edit was staged (reviewer V4, V5,
    # V9-V12): the rule or its declaration removed, duplicated, renamed or
    # moved into @media. An unrelated change does not stop the write.
    let staged = DemoFoundationInitialSource.replace(
      ".destination-card { padding: 18px; }", varRule)
    for (name, underneath, refused) in [
        ("rule removed", staged.replace(varRule & "\n", ""), true),
        ("declaration removed", staged.replace(varRule,
          ".destination-card { }"), true),
        ("second declaration added", staged.replace(varRule,
          ".destination-card { padding: var(--wl-space-card); padding: 18px; }"), true),
        ("rule duplicated", staged.replace(varRule, varRule & "\n" & varRule), true),
        ("selector renamed", staged.replace(varRule,
          ".card-x { padding: var(--wl-space-card); }"), true),
        ("rule moved into @media", staged.replace(varRule & "\n", "") &
          "@media (min-width: 1px) {\n  .destination-card { padding: 18px; }\n}\n", true),
        ("unrelated change", staged.replace("--wl-motion-fast: 120ms;",
          "--wl-motion-fast: 150ms;"), false)]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = staged
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        for prop in element.properties.mitems:
          if prop.name == "padding": prop.value = "var(--wl-space-card)"
        check vm.selectInspectorElement(element)
        check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
        foundation[] = underneath
        let saved = vm.applyWorkspaceFileEdits()
        if refused:
          checkpoint name
          check not saved.ok
          check foundation[] == underneath
        else:
          checkpoint name
          check saved.ok
          check foundation[] == underneath.replace("--wl-space-card: 16px;",
            "--wl-space-card: 20px;")
        dispose()

  test "an !important var() use site edits the token at its scope":
    # The priority says how the declaration competes, not what it
    # references (round-4 review N2).
    for (detail, rowValue) in [("class:destination-card",
        "var(--wl-space-card) !important"), ("computed:padding", "16px")]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }",
          ".destination-card { padding: var(--wl-space-card) !important; }")
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = cascadeElement(".destination-card")
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.originDetail = detail
            prop.value = rowValue
        check vm.selectInspectorElement(element)
        let chip = vm.scopeChoice("padding", sskComponentToken)
        check chip.editable
        check chip.reason != "The --wl-space-card token holds 16px, not " &
          "var(--wl-space-card) !important, so it does not set this " &
          "element's padding."
        check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
        vm.save()
        check foundation[] == source.replace("--wl-space-card: 16px;",
          "--wl-space-card: 20px;")
        dispose()

  test "an !important var() row's token edit is refused at save when the token changed underneath":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: var(--wl-space-card) !important; }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = demoInspectorElement()
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.value = "var(--wl-space-card) !important"
      check vm.selectInspectorElement(element)
      check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
      let underneath = source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 12px;")
      foundation[] = underneath
      let saved = vm.applyWorkspaceFileEdits()
      check not saved.ok
      check foundation[] == underneath
      dispose()

  test "a captured var() row's token edit is refused at save when the token changed underneath":
    # A click on the preview captures the row without provenance, so its
    # plan expects nothing; once admitted (the element's rule is a direct
    # var() of the token) it expects the token's value (round-5 review N3).
    for rule in ["padding: var(--wl-space-card);",
        "padding: var(--wl-space-card) !important;"]:
      for detail in ["computed:padding", "iframe-dom:padding"]:
        createRoot proc(dispose: proc()) =
          let foundation = new(string)
          let source = DemoFoundationInitialSource.replace(
            ".destination-card { padding: 18px; }",
            ".destination-card { " & rule & " }")
          foundation[] = source
          let vm = wanderlustVm(foundation)
          var element = cascadeElement(".destination-card")
          for prop in element.properties.mitems:
            if prop.name == "padding":
              prop.originDetail = detail
              prop.value = "16px"
          check vm.selectInspectorElement(element)
          check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
          let pending = vm.inspector.pendingSourceEdits.val
          check pending.len == 1
          if pending.len == 1:
            check pending[0].expectedOldValue == "16px"
          let underneath = source.replace("--wl-space-card: 16px;",
            "--wl-space-card: 12px;")
          foundation[] = underneath
          let saved = vm.applyWorkspaceFileEdits()
          checkpoint rule & " " & detail
          check not saved.ok
          if saved.diagnostics.len == 1:
            check saved.diagnostics[0].message.contains(
              "declares --wl-space-card: 12px, not 16px")
          check foundation[] == underneath
          dispose()

  test "a var() use site with a comment before its !important edits the token":
    # Round-5 review N4: the comment is not part of the reference.
    for (detail, rowValue) in [("class:destination-card",
        "var(--wl-space-card) /* keep */ !important"),
        ("computed:padding", "16px")]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }",
          ".destination-card { padding: var(--wl-space-card) /* keep */ !important; }")
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = cascadeElement(".destination-card")
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.originDetail = detail
            prop.value = rowValue
        check vm.selectInspectorElement(element)
        check vm.scopeChoice("padding", sskComponentToken).editable
        check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
        # It expects the token's value, so a change underneath is refused.
        let pending = vm.inspector.pendingSourceEdits.val
        check pending.len == 1
        if pending.len == 1:
          check pending[0].expectedOldValue == "16px"
        vm.save()
        check foundation[] == source.replace("--wl-space-card: 16px;",
          "--wl-space-card: 20px;")
        dispose()

  test "a use site that wraps the token's var() in calc() is refused at its scope":
    # Round-5 review N5: only a direct var() reference exposes the token.
    for detail in ["class:destination-card", "computed:padding"]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }",
          ".destination-card { padding: calc(var(--wl-space-card) + 2px); }")
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = cascadeElement(".destination-card")
        for prop in element.properties.mitems:
          if prop.name == "padding":
            prop.originDetail = detail
            prop.value = if detail.startsWith("class:"):
              "calc(var(--wl-space-card) + 2px)" else: "18px"
        check vm.selectInspectorElement(element)
        check not vm.scopeChoice("padding", sskComponentToken).editable
        check not vm.commitInspectorValue("padding", "20px",
          sskComponentToken).ok
        check vm.inspector.pendingSourceEdits.val.len == 0
        check foundation[] == source
        dispose()

  proc capturedVarVm(foundation: ref string; source: string): EditorVM =
    ## The example over ``source``, its card selected as a click on the
    ## preview captures it (padding read without provenance).
    foundation[] = source
    result = wanderlustVm(foundation)
    var element = cascadeElement(".destination-card")
    for prop in element.properties.mitems:
      if prop.name == "padding": prop.value = "16px"
    check result.selectInspectorElement(element)

  test "a captured row's token edit on a stale model is refused at the act as a source change":
    # Round-6 review N6/N9: the token was changed in the file before the
    # act, while the editor still shows 16px.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let vm = foundation.capturedVarVm(DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", varRule))
      let changed = foundation[].replace("--wl-space-card: 16px;",
        "--wl-space-card: 12px;")
      foundation[] = changed
      let committed = vm.commitInspectorValue("padding", "24px",
        sskComponentToken)
      check not committed.ok
      check committed.message == "The --wl-space-card declaration now holds " &
        "12px in the source, not the 16px the editor shows: the source " &
        "changed under the editor. Reload it, then retry. Nothing was changed."
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == changed
      dispose()

  test "a var() with a comment inside it is a direct reference":
    # Round-6 review N8: a comment inside var() is whitespace.
    for rule in ["padding: var(/* c */--wl-space-card);",
        "padding: var(--wl-space-card /* d */);"]:
      for detail in ["class:destination-card", "computed:padding"]:
        createRoot proc(dispose: proc()) =
          let foundation = new(string)
          let source = DemoFoundationInitialSource.replace(
            ".destination-card { padding: 18px; }",
            ".destination-card { " & rule & " }")
          foundation[] = source
          let vm = wanderlustVm(foundation)
          var element = cascadeElement(".destination-card")
          for prop in element.properties.mitems:
            if prop.name == "padding":
              prop.originDetail = detail
              prop.value = if detail.startsWith("class:"):
                rule["padding: ".len ..< rule.len - 1] else: "16px"
          check vm.selectInspectorElement(element)
          checkpoint rule & " " & detail
          check vm.scopeChoice("padding", sskComponentToken).editable
          check vm.commitInspectorValue("padding", "20px", sskComponentToken).ok
          let pending = vm.inspector.pendingSourceEdits.val
          check pending.len == 1
          if pending.len == 1:
            check pending[0].expectedOldValue == "16px"
          vm.save()
          check foundation[] == source.replace("--wl-space-card: 16px;",
            "--wl-space-card: 20px;")
          dispose()

  test "a Foundations undo a later row edit of the token depends on is refused when called directly":
    # Round-6 review N7: `undoFoundationTokenEdit` called outside the history
    # timeline. Nothing changes, and the save writes both edits.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", varRule)
      let vm = foundation.capturedVarVm(source)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      check vm.commitInspectorValue("padding", "24px", sskComponentToken).ok
      check not vm.undoFoundationTokenEdit()
      check vm.foundations.diagnostics.val.len == 1
      check vm.token == "20px"
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.save()
      check foundation[] == source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 24px;")
      dispose()

  test "the editor's Undo takes the row edit back before the Foundations edit it depends on":
    # The UI path (one timeline, eckUndo): newest first, so no pending plan
    # is ever left expecting a value nothing writes.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", varRule)
      let vm = foundation.capturedVarVm(source)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      check vm.commitInspectorValue("padding", "24px", sskComponentToken).ok
      check vm.nextHistoryKind(redo = false) == ehkInspector
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.nextHistoryKind(redo = false) == ehkFoundation
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "16px"
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == source
      dispose()

  test "an !important literal rule is still refused at the token's scope":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px !important; }")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      var element = cascadeElement(".destination-card")
      check vm.selectInspectorElement(element)
      let chip = vm.scopeChoice("padding", sskComponentToken)
      check not chip.editable
      check chip.reason == "The --wl-space-card token holds 16px, not " &
        "18px !important, so it does not set this element's padding."
      check not vm.commitInspectorValue("padding", "20px",
        sskComponentToken).ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == source
      dispose()

  test "a Foundations edit of a token declared twice is refused at the act":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource &
        ".compact { --wl-space-card: 16px; }\n"
      foundation[] = source
      let vm = wanderlustVm(foundation)
      let edited = vm.editFoundationToken("space.card", "20px")
      check edited.status == pesRejected
      check edited.diagnostics.len == 1
      if edited.diagnostics.len == 1:
        check edited.diagnostics[0].message ==
          DemoFoundationSource & " has 2 --wl-space-card declarations, so " &
          "the one this edit owns cannot be identified. Nothing was changed."
      check vm.token == "16px"
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.foundations.undoStack.val.len == 0
      # A later edit of another token is written.
      check vm.editFoundationToken("type.body.size", "18px").status == pesAccepted
      vm.save()
      check foundation[] == source.replace("--wl-type-body-size: 16px;",
        "--wl-type-body-size: 18px;")
      dispose()

  test "a Foundations edit of a token with no declaration is refused at the act":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        "--wl-motion-fast: 120ms;\n", "")
      foundation[] = source
      let vm = wanderlustVm(foundation)
      let edited = vm.editFoundationToken("motion.fast", "200ms")
      check edited.status == pesRejected
      check edited.diagnostics.len == 1
      if edited.diagnostics.len == 1:
        check edited.diagnostics[0].message.contains(
          "has no --wl-motion-fast declaration")
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == source
      dispose()

  test "a duplicated token declaration is refused, nothing written":
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource &
      "@media (min-width: 900px) {\n  --wl-space-card: 16px;\n}\n"
    let vector = new(string)
    vector[] = "<svg/>"
    let adapter = demoVectorEditAdapter(vector, foundation)
    var token: WorkspaceEditableSchemaEntry
    for entry in adapter.schema:
      if entry.key == "wanderlust.foundation.space.card": token = entry
    let patched = adapter.patchFile(SourceEditPlan(property: "--wl-space-card",
      schemaKey: token.key, file: token.file, newValue: "20px",
      expectedOldValue: "16px", planKind: cspTokenUpdate), foundation[], token)
    check not patched.ok
    check patched.diagnostics.len == 1
    check patched.diagnostics[0].message.contains(
      "2 --wl-space-card declarations")

  test "the writer replaces nothing by text outside a token or class entry":
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    let vector = new(string)
    vector[] = "<svg><path/></svg><svg><path/></svg>"
    let adapter = demoVectorEditAdapter(vector, foundation)
    var symbol: WorkspaceEditableSchemaEntry
    for entry in adapter.schema:
      if entry.kind == wskSvgSymbol: symbol = entry
    # The symbol's markup twice: which copy is the symbol cannot be told.
    let twice = adapter.patchFile(SourceEditPlan(property: "svgContent",
      schemaKey: symbol.key, file: symbol.file, newValue: "<svg/>",
      expectedOldValue: "<svg><path/></svg>"), vector[], symbol)
    check not twice.ok
    check twice.diagnostics.len == 1
    # Once: replaced where it stands.
    let once = adapter.patchFile(SourceEditPlan(property: "svgContent",
      schemaKey: symbol.key, file: symbol.file, newValue: "<svg/>",
      expectedOldValue: "<svg><path/></svg>"), "<svg><path/></svg>\n", symbol)
    check once.ok
    check once.patch.afterContent == "<svg/>\n"
    # An entry that is neither a class rule's declaration nor a token's.
    let other = WorkspaceEditableSchemaEntry(key: "fixture.other",
      kind: wskSourceMap, file: DemoFoundationSource, path: "fixture.other",
      property: "margin")
    let refused = adapter.patchFile(SourceEditPlan(property: "margin",
      schemaKey: other.key, file: other.file, newValue: "20px",
      expectedOldValue: "16px"), foundation[], other)
    check not refused.ok

  # Editor spec "Saving": a refusal the editor can know at the act is made at
  # the act.
  test "a direct Foundations undo a written row edit of the token depends on is refused at the act":
    for separateSaves in [false, true]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule)
        let vm = foundation.capturedVarVm(source)
        check vm.editFoundationToken("space.card", "20px").status == pesAccepted
        if separateSaves: vm.save()
        check vm.commitInspectorValue("padding", "24px", sskComponentToken).ok
        vm.save()
        let written = source.replace("--wl-space-card: 16px;",
          "--wl-space-card: 24px;")
        check foundation[] == written
        let tokenBefore = vm.token
        check not vm.undoFoundationTokenEdit()
        check vm.foundations.diagnostics.val.len == 1
        if vm.foundations.diagnostics.val.len == 1:
          check vm.foundations.diagnostics.val[0].message ==
            "Undo refused: a later, written edit of the space.card token " &
            "depends on this one. Undo that edit first. Nothing was changed."
        # Nothing staged, nothing moved, nothing left for a save to refuse.
        check vm.inspector.pendingSourceEdits.val.len == 0
        check vm.foundations.undoStack.val.len == 1
        check vm.foundations.redoStack.val.len == 0
        check vm.token == tokenBefore
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok
        check foundation[] == written
        dispose()

  test "the editor's Undo takes back a written row edit and then the Foundations edit it depended on, in one save":
    # The row edit's undo is pending when the Foundations undo is asked for:
    # it is the dependent edit being taken back, not a later edit in effect.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", varRule)
      let vm = foundation.capturedVarVm(source)
      check vm.editFoundationToken("space.card", "20px").status == pesAccepted
      check vm.commitInspectorValue("padding", "24px", sskComponentToken).ok
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.nextHistoryKind(redo = false) == ehkFoundation
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.foundations.diagnostics.val.len == 0
      check vm.foundations.undoStack.val.len == 0
      check vm.token == "16px"
      let saved = vm.applyWorkspaceFileEdits()
      check saved.ok
      check foundation[] == source
      # And forward again.
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.save()
      check foundation[] == source.replace("--wl-space-card: 16px;",
        "--wl-space-card: 24px;")
      dispose()

  test "a direct Foundations undo is admitted once the dependent row edit is undone, written or not":
    for saveBetween in [false, true]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule)
        let vm = foundation.capturedVarVm(source)
        check vm.editFoundationToken("space.card", "20px").status == pesAccepted
        check vm.commitInspectorValue("padding", "24px", sskComponentToken).ok
        vm.save()
        check vm.runEditorCommand(eckUndo).status == ecsSucceeded
        if saveBetween: vm.save()
        check vm.undoFoundationTokenEdit()
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok
        check foundation[] == source
        check vm.inspector.pendingSourceEdits.val.len == 0
        dispose()

  # Editor spec "Saving": an undo or redo whose write would be refused is
  # refused at the keystroke, with the reason in the status bar, and nothing
  # moves; one that is not refused moves.
  proc foundationsSaid(vm: EditorVM): string =
    for d in vm.foundations.diagnostics.val: result.add d.message

  proc play(vm: EditorVM; ops: string) =
    ## F: a Foundations edit of the token (20px, 22px, ...); R: the row's
    ## edit at the token's scope (24px, 26px, ...); S: a save; U: the
    ## editor's Undo. Each step must be accepted.
    var fv = 20
    var rv = 24
    for op in ops:
      case op
      of 'F':
        check vm.editFoundationToken("space.card", $fv & "px").status ==
          pesAccepted
        inc fv, 2
      of 'R':
        check vm.commitInspectorValue("padding", $rv & "px",
          sskComponentToken).ok
        inc rv, 2
      of 'S': vm.save()
      of 'U': check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      else: doAssert false, "unknown step " & op

  test "the editor's Undo takes back a Foundations edit past an undone edit whose redo a later edit cut off":
    # The first Undo's restoration of the second edit is still pending when
    # a later edit ends that edit's redo. The restoration is that edit being
    # taken back, not a later edit in effect: it puts back the value the
    # first edit gave the token, which the first edit's undo then expects.
    # The Undo used to report success, change nothing and say "a later,
    # unwritten edit ... depends on this one", naming no edit there was.
    for (prefix, value) in [("FFSUFU", "20px"), ("FFSURU", "20px"),
        ("FRSUFU", "20px")]:
      checkpoint prefix
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule)
        let vm = foundation.capturedVarVm(source)
        vm.play(prefix)
        check vm.token == value
        check vm.nextHistoryKind(redo = false) == ehkFoundation
        let undone = vm.runEditorCommand(eckUndo)
        check undone.status == ecsSucceeded
        check undone.diagnostic == ""
        check vm.token == "16px"
        check vm.foundations.undoStack.val.len == 0
        check vm.foundationsSaid == ""
        check vm.saveIndicator.state == sisDirty
        vm.save()
        check foundation[] == source
        # Redo walks forward again, the Foundations edit first.
        let redone = vm.runEditorCommand(eckRedo)
        check redone.status == ecsSucceeded
        check vm.token == "20px"
        check vm.foundationsSaid == ""
        vm.save()
        check foundation[] == source.replace("--wl-space-card: 16px;",
          "--wl-space-card: 20px;")
        dispose()

  test "an editor Undo the Foundations history refuses is refused at the keystroke, with its reason":
    # The one timeline reaches a refusing Foundations undo only when a later
    # edit in effect sits below an entry with no timeline id (ties keep the
    # old order, `nextHistoryKind`): a later edit is otherwise newer and
    # undone first. So the state is set up here: the row's pending edit at
    # the token's scope depends on the Foundations edit, and an inspector
    # entry without an id sits above it. What is under test is that the
    # editor's Undo reports the Foundations history's verdict instead of
    # discarding it.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let source = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", varRule)
      let vm = foundation.capturedVarVm(source)
      vm.play("FR")
      var entries = vm.inspector.undoStack.val
      require entries.len == 1
      var unnumbered = entries[^1]
      unnumbered.sourceEdit = SourceEditPlan()
      entries.add unnumbered
      vm.inspector.undoStack.val = entries
      check vm.nextHistoryKind(redo = false) == ehkFoundation
      let tokenBefore = vm.token
      let journalBefore = vm.inspector.pendingSourceEdits.val
      let refused = vm.runEditorCommand(eckUndo)
      const reason = "Undo refused: a later, unwritten edit of the " &
        "space.card token depends on this one. Undo that edit first. " &
        "Nothing was changed."
      check refused.status == ecsFailed
      check refused.diagnostic == reason
      # In the status bar.
      let indicator = vm.saveIndicator
      check indicator.state == sisFailed
      check indicator.detail == reason
      # Nothing moved.
      check vm.token == tokenBefore
      check vm.foundations.undoStack.val.len == 1
      check vm.foundations.redoStack.val.len == 0
      check vm.inspector.pendingSourceEdits.val == journalBefore
      check foundation[] == source
      # Pressed again: refused again, with the same reason -- not a success,
      # and not a generic text because the reason did not change.
      let again = vm.runEditorCommand(eckUndo)
      check again.status == ecsFailed
      check again.diagnostic == reason
      check vm.saveIndicator.state == sisFailed
      check vm.saveIndicator.detail == reason
      check vm.token == tokenBefore
      check vm.foundations.undoStack.val.len == 1
      check vm.inspector.pendingSourceEdits.val == journalBefore
      dispose()

  # A value's layout in the source (a token value written over several lines)
  # is not a source change (editor spec "Planned interaction parity and popup
  # containment": an edit is written, or refused with a reason that explains
  # it).
  proc shadowCase(declared, shown, newValue: string): tuple[ok: bool;
      file, message: string; status: PropertyEditStatus] =
    ## The shadow token declared as ``declared`` while the editor shows
    ## ``shown``, edited to ``newValue`` and saved.
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource.replace(
      "--wl-shadow-card: 0 12px 28px #0F172A;", declared)
    var tokens = demoFoundationTokens()
    for t in tokens.mitems:
      if t.key == "shadow.card": t.value = shown
    let vector = new(string)
    vector[] = "<svg/>"
    let vm = createEditorVM(newEditorWorkspace(title = "multi-line token",
      storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
        expanded: true, items: @[StoryItem(name: "Default", kind: skComponent,
          group: "DestinationCard")])],
      initialStory = some(StoryRef(group: "DestinationCard", name: "Default",
        kind: skComponent, index: 0)),
      foundationTokens = tokens, designSystemSchema = demoDesignSystemSchema(),
      permissions = EditorWorkspacePermissions(readSource: true,
        writeSource: true),
      editAdapter = demoVectorEditAdapter(vector, foundation)))
    result.status = vm.editFoundationToken("shadow.card", newValue).status
    let saved = vm.applyWorkspaceFileEdits()
    result.ok = saved.ok
    for d in saved.diagnostics: result.message.add d.message
    result.file = foundation[]

  test "a token value spread over lines, tabs, CR LF or comments is written in place":
    const Shown = "0 12px 28px #0F172A"
    const Next = "0 4px 8px #0F172A"
    for (declared, expected) in [
        ("--wl-shadow-card: 0 12px 28px\n  #0F172A;", "--wl-shadow-card: " & Next & ";"),
        ("--wl-shadow-card:\n      0\n      12px\n      28px\n      #0F172A\n  ;",
          "--wl-shadow-card:\n      " & Next & "\n  ;"),
        ("--wl-shadow-card: 0\t12px\t\t28px #0F172A;", "--wl-shadow-card: " & Next & ";"),
        ("--wl-shadow-card: 0 12px 28px\n\t#0F172A;", "--wl-shadow-card: " & Next & ";"),
        ("--wl-shadow-card: 0 12px 28px\r\n  #0F172A;", "--wl-shadow-card: " & Next & ";"),
        ("--wl-shadow-card: 0 12px /* lift\n card */\n  28px #0F172A;",
          "--wl-shadow-card: " & Next & ";"),
        ("--wl-shadow-card: /* elevation 2 */\n  0 12px 28px\n  #0F172A;",
          "--wl-shadow-card: /* elevation 2 */\n  " & Next & ";"),
        ("--wl-shadow-card: 0 12px 28px\n  #0F172A\n  !important;",
          "--wl-shadow-card: " & Next & "\n  !important;")]:
      createRoot proc(dispose: proc()) =
        checkpoint declared
        let outcome = shadowCase(declared, Shown, Next)
        check outcome.status == pesAccepted
        check outcome.ok
        check outcome.message == ""
        check outcome.file == DemoFoundationInitialSource.replace(
          "--wl-shadow-card: 0 12px 28px #0F172A;", expected)
        dispose()

  test "inside strings and url() a token value is compared as written":
    const Next = "0 4px 8px #0F172A"
    for (declared, shown, admitted) in [
        ("--wl-shadow-card: 0 12px 28px\n  #0F172A \"a\\\n  b\";",
          "0 12px 28px #0F172A \"a\\\n  b\"", true),
        ("--wl-shadow-card: 0 12px 28px\n  #0F172A \"/* x */\";",
          "0 12px 28px #0F172A \"/* x */\"", true),
        ("--wl-shadow-card: 0 12px\n 28px #0F172A url(\"img/a\\\nb.png\");",
          "0 12px 28px #0F172A url(\"img/a\\\nb.png\")", true),
        ("--wl-shadow-card: 0 12px 28px\n  #0F172A url(img/a.png);",
          "0 12px 28px #0F172A url(img/a.png)", true),
        ("--wl-shadow-card: 0 12px 28px\n  #0F172A \"a  b\";",
          "0 12px 28px #0F172A \"a b\"", false),
        ("--wl-shadow-card: 0 12px 28px #0F172A \"a\\\n  b\";",
          "0 12px 28px #0F172A \"a\\ b\"", false),
        ("--wl-shadow-card: 0 12px 28px #0F172A url(\n  img/a.png\n);",
          "0 12px 28px #0F172A url( img/a.png )", false)]:
      createRoot proc(dispose: proc()) =
        checkpoint declared & " shown as " & shown
        let source = DemoFoundationInitialSource.replace(
          "--wl-shadow-card: 0 12px 28px #0F172A;", declared)
        let outcome = shadowCase(declared, shown, Next)
        check outcome.ok == admitted
        if admitted:
          check outcome.file == source.replace(declared,
            "--wl-shadow-card: " & Next & ";")
        else:
          check outcome.file == source
          check outcome.message.startsWith("Source changed before the pending edit")
        dispose()

  test "a genuine change under a multi-line token value is still refused; a reflow alone is not":
    const Declared = "--wl-shadow-card: 0 12px 28px\n  #0F172A;"
    const Next = "0 4px 8px #0F172A"
    for (underneath, written) in [
        ("--wl-shadow-card: 0 12px 30px\n  #0F172A;", ""),
        ("--wl-shadow-card: 0 12px28px\n  #0F172A;", ""),
        ("--wl-shadow-card: 0 12px 28px\n  #111111;", ""),
        ("", ""),
        ("--wl-shadow-card:\n    0 12px 28px #0F172A;",
          "--wl-shadow-card:\n    " & Next & ";"),
        ("--wl-shadow-card: 0 12px 28px #0F172A;", "--wl-shadow-card: " & Next & ";")]:
      createRoot proc(dispose: proc()) =
        checkpoint "underneath: " & underneath
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          "--wl-shadow-card: 0 12px 28px #0F172A;", Declared)
        foundation[] = source
        let vm = wanderlustVm(foundation)
        check vm.editFoundationToken("shadow.card", Next).status == pesAccepted
        let changed =
          if underneath.len == 0: source.replace(Declared & "\n", "")
          else: source.replace(Declared, underneath)
        foundation[] = changed
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok == (written.len > 0)
        if written.len > 0:
          check foundation[] == changed.replace(underneath, written)
        else:
          check foundation[] == changed
          check vm.inspector.pendingSourceEdits.val.len == 1
        dispose()

  test "a class value spread over lines, tabs or comments is written; Reset of one too":
    for (declared, shown, next, expected) in [
        (".destination-card {\n  padding: 8px\n    12px;\n}", "8px 12px", "20px",
          ".destination-card {\n  padding: 20px;\n}"),
        (".destination-card { padding: 8px\t12px; }", "8px 12px", "20px",
          ".destination-card { padding: 20px; }"),
        (".destination-card {\r\n  padding: 8px\r\n    12px;\r\n}", "8px 12px", "20px",
          ".destination-card {\r\n  padding: 20px;\r\n}"),
        (".destination-card {\n  padding\n    :\n    8px 12px\n    ;\n}", "8px 12px",
          "20px", ".destination-card {\n  padding\n    :\n    20px\n    ;\n}"),
        (".destination-card { padding: 8px /* v */ 12px; }", "8px 12px", "20px",
          ".destination-card { padding: 20px; }"),
        (".destination-card { padding: 18px ; }", "18px", "20px",
          ".destination-card { padding: 20px; }"),
        (".destination-card { padding: 8px\t12px; }", "8px 12px", "",
          ".destination-card { }"),
        (".destination-card {\n  margin: 0;\n  padding: 8px\n    12px;\n}", "8px 12px", "",
          ".destination-card {\n  margin: 0;\n}")]:
      createRoot proc(dispose: proc()) =
        checkpoint declared & " -> " & next
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", declared)
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        for prop in element.properties.mitems:
          if prop.name == "padding": prop.value = shown
        check vm.selectInspectorElement(element)
        let committed = vm.commitInspectorValue("padding", next, sskSharedClass)
        check committed.ok
        check committed.message == ""
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok
        check foundation[] == source.replace(declared, expected)
        dispose()

  test "a genuine change under a multi-line class value is still refused":
    for next in ["20px", ""]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        let declared = ".destination-card {\n  padding: 8px\n    12px;\n}"
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", declared)
        foundation[] = source
        let vm = wanderlustVm(foundation)
        var element = demoInspectorElement()
        for prop in element.properties.mitems:
          if prop.name == "padding": prop.value = "8px 12px"
        check vm.selectInspectorElement(element)
        let committed = vm.commitInspectorValue("padding", next, sskSharedClass)
        let changed = source.replace("12px;", "14px;")
        foundation[] = changed
        let saved = vm.applyWorkspaceFileEdits()
        check not (committed.ok and saved.ok)
        check foundation[] == changed
        dispose()

  test "the CSS tokenizer's distinctions are still a change: a vertical tab, a glued comment":
    # A vertical tab is not CSS whitespace, and a comment with no whitespace
    # beside it separates two parts without the whitespace a space is. Shown
    # with a space, such a value is not the one in the file, and the save
    # refuses it with nothing written, as before this reading existed.
    const Next = "0 4px 8px #0F172A"
    for (declared, shown) in [
        ("--wl-shadow-card: 0 12px\v28px #0F172A;", "0 12px 28px #0F172A"),
        ("--wl-shadow-card: 0 12px/**/28px #0F172A;", "0 12px 28px #0F172A"),
        ("--wl-shadow-card: 0 12px/* lift */28px\n  #0F172A;", "0 12px 28px #0F172A")]:
      createRoot proc(dispose: proc()) =
        checkpoint declared
        let source = DemoFoundationInitialSource.replace(
          "--wl-shadow-card: 0 12px 28px #0F172A;", declared)
        let outcome = shadowCase(declared, shown, Next)
        check not outcome.ok
        check outcome.file == source
        dispose()
    # A space replaced by a glued comment underneath is a genuine change.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let declared = "--wl-shadow-card: 0 12px 28px\n  #0F172A;"
      let source = DemoFoundationInitialSource.replace(
        "--wl-shadow-card: 0 12px 28px #0F172A;", declared)
      foundation[] = source
      let vm = wanderlustVm(foundation)
      check vm.editFoundationToken("shadow.card", Next).status == pesAccepted
      let changed = source.replace(declared,
        "--wl-shadow-card: 0 12px/**/28px\n  #0F172A;")
      foundation[] = changed
      check not vm.applyWorkspaceFileEdits().ok
      check foundation[] == changed
      dispose()

  test "the editor's Undo takes back two written Foundations edits of one token, in one save":
    # Undoing written Foundations edits of one token in turn: the second
    # edit's pending undo is that edit being taken back, not a later edit
    # in effect, so the first edit's undo is not refused (at 4686c79 it
    # reported success and did nothing).
    for edits in [@["20px", "22px"], @["20px", "22px", "24px"]]:
      createRoot proc(dispose: proc()) =
        checkpoint $edits
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        for value in edits:
          check vm.editFoundationToken("space.card", value).status == pesAccepted
        vm.save()
        check foundation[] == DemoFoundationInitialSource.replace(
          "--wl-space-card: 16px;", "--wl-space-card: " & edits[^1] & ";")
        for _ in edits:
          check vm.nextHistoryKind(redo = false) == ehkFoundation
          check vm.runEditorCommand(eckUndo).status == ecsSucceeded
          check vm.foundations.diagnostics.val.len == 0
        check vm.foundations.undoStack.val.len == 0
        check vm.token == "16px"
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok
        check foundation[] == DemoFoundationInitialSource
        check vm.inspector.pendingSourceEdits.val.len == 0
        dispose()

  test "a direct Foundations redo the history has cut off is refused at the act":
    # A row edit at the token's scope made after the Foundations edit was
    # undone cuts that edit off the timeline; the editor's Redo no longer
    # offers it, and `redoFoundationTokenEdit` called directly refuses it
    # rather than stage a plan the write would refuse and leave pending.
    for (directUndo, saveBetween) in [(false, false), (false, true),
        (true, false), (true, true)]:
      createRoot proc(dispose: proc()) =
        checkpoint "directUndo=" & $directUndo & " saveBetween=" & $saveBetween
        let foundation = new(string)
        let source = DemoFoundationInitialSource.replace(
          ".destination-card { padding: 18px; }", varRule)
        let vm = foundation.capturedVarVm(source)
        check vm.editFoundationToken("space.card", "20px").status == pesAccepted
        if directUndo: check vm.undoFoundationTokenEdit()
        else: check vm.runEditorCommand(eckUndo).status == ecsSucceeded
        check vm.commitInspectorValue("padding", "24px", sskComponentToken).ok
        if saveBetween: vm.save()
        let pendingBefore = vm.inspector.pendingSourceEdits.val
        let tokenBefore = vm.token
        check vm.foundations.redoStack.val.len == 1
        check not vm.redoFoundationTokenEdit()
        check vm.foundations.diagnostics.val.len == 1
        if vm.foundations.diagnostics.val.len == 1:
          check vm.foundations.diagnostics.val[0].message ==
            "Redo refused: a later edit was made after this edit of the " &
            "space.card token was undone, so it can no longer be redone. " &
            "Nothing was changed."
        check vm.inspector.pendingSourceEdits.val == pendingBefore
        check vm.token == tokenBefore
        check vm.foundations.redoStack.val.len == 1
        check vm.foundations.undoStack.val.len == 0
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok
        check vm.inspector.pendingSourceEdits.val.len == 0
        check foundation[] == source.replace("--wl-space-card: 16px;",
          "--wl-space-card: 24px;")
        dispose()

  test "a direct Foundations redo nothing has cut off is still made":
    for saveBetween in [false, true]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = wanderlustVm(foundation)
        check vm.editFoundationToken("space.card", "20px").status == pesAccepted
        if saveBetween: vm.save()
        check vm.undoFoundationTokenEdit()
        if saveBetween: vm.save()
        check vm.redoFoundationTokenEdit()
        check vm.foundations.diagnostics.val.len == 0
        check vm.token == "20px"
        let saved = vm.applyWorkspaceFileEdits()
        check saved.ok
        check foundation[] == DemoFoundationInitialSource.replace(
          "--wl-space-card: 16px;", "--wl-space-card: 20px;")
        dispose()

  proc overrideCase(declared, previous, next, underneath: string):
      tuple[committed, saved: bool; file, source, message: string;
        pending: int] =
    ## A `.long-tail-card` gap override inside the example's compact
    ## breakpoint declared as ``declared``; ``next`` committed for the mobile
    ## mode over ``previous`` (an empty ``next`` removes it), the file
    ## replaced by ``underneath`` when one is given, then saved.
    let foundation = new(string)
    let source = DemoFoundationInitialSource.replace(
      "  .destination-card { font-size: 13px; }\n",
      "  .destination-card { font-size: 13px; }\n" & declared)
    foundation[] = source
    let vector = new(string)
    vector[] = "<svg/>"
    # As `main.nim` mounts the example: its breakpoints read from its own
    # stylesheet.
    let vm = createEditorVM(newEditorWorkspace(title = "override layout",
      storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
        expanded: true, items: @[StoryItem(name: "Default", kind: skComponent,
          group: "DestinationCard")])],
      initialStory = some(StoryRef(group: "DestinationCard", name: "Default",
        kind: skComponent, index: 0)),
      foundationTokens = demoFoundationTokens(),
      designSystemSchema = demoDesignSystemSchema(),
      responsiveBreakpoints = demoResponsiveBreakpoints(source),
      permissions = EditorWorkspacePermissions(readSource: true,
        writeSource: true),
      editAdapter = demoVectorEditAdapter(vector, foundation)))
    var element = demoInspectorElement()
    for (property, value) in DemoLayoutValues:
      element.properties.add PropertyInfo(name: property, value: value,
        origin: poTailwindClass, originDetail: "class:long-tail-card",
        sourceFile: DemoFoundationSource, sourceLine: 10,
        schemaKey: "classes.destination-card." & property,
        sharedCount: 4, directStyleAllowed: true)
    check vm.selectInspectorElement(element)
    let target = vm.responsiveOverrideTarget("mobile")
    let committed = vm.commitResponsiveOverride("gap", next, previous, target)
    result.committed = committed.ok
    result.message = committed.message
    if underneath.len > 0:
      foundation[] = source.replace(declared, underneath)
    result.saved = vm.applyWorkspaceFileEdits().ok
    result.file = foundation[]
    result.source = source
    result.pending = vm.inspector.pendingSourceEdits.val.len

  test "a responsive override value spread over lines, tabs or comments is written; its removal too":
    for (declared, next, expected) in [
        ("  .long-tail-card { gap: 4px\n      8px; }\n", "12px",
          "  .long-tail-card { gap: 12px; }\n"),
        ("  .long-tail-card { gap: 4px\t/* x */ 8px; }\n", "12px",
          "  .long-tail-card { gap: 12px; }\n"),
        ("  .long-tail-card { gap: 4px\n      8px; }\n", "",
          "  .long-tail-card { }\n")]:
      createRoot proc(dispose: proc()) =
        checkpoint declared & " -> " & next
        let outcome = overrideCase(declared, "4px 8px", next, "")
        checkpoint outcome.message
        check outcome.committed
        check outcome.saved
        check outcome.pending == 0
        check outcome.file == outcome.source.replace(declared, expected)
        dispose()

  test "a genuine change under a multi-line responsive override is still refused":
    createRoot proc(dispose: proc()) =
      let declared = "  .long-tail-card { gap: 4px\n      8px; }\n"
      let underneath = "  .long-tail-card { gap: 4px\n      9px; }\n"
      let outcome = overrideCase(declared, "4px 8px", "12px", underneath)
      check outcome.committed
      check not outcome.saved
      check outcome.pending == 1
      check outcome.file == outcome.source.replace(declared, underneath)
      dispose()
