## A refusal happens when the user acts, never only when the edit is written.
##
## Covered: a consumer corner-radius edit that was previewed and then refused
## only at save, an unsafe undo with a pending same-file edit that was refused
## only at save, and the Foundations-page Undo button that bypassed the shared
## undo timeline and its keystroke-time refusal. Editor spec "Saving" and
## "Planned interaction parity and popup containment" ("A refused source edit
## restores the control and preview and explains the refusal").
##
## Mock justification: the workspace adapter below keeps the project files in
## memory instead of on disk. IsoNim cannot depend on the consumer that owns
## the real writer (metacraft-web), and this test must also execute under the
## strict Node JS backend, which has no filesystem. The adapter implements the
## consumer writer's contract the framework relies on and nothing more: its
## schema owns whole files (`property: ""`) or single named declarations, an
## edit with no expected old value appends one `# isonim-editor <key>
## <prop>=<value>` line, and an expected old value is replaced only where it
## occurs exactly once (more than once is refused as ambiguous). Every other
## part -- EditorVM, the inspector row commit (`commitInspectorValue`,
## `inspectorRowWiring`), the four histories, the journal, the workspace
## transaction and the mounted Foundations page -- is the production code. The
## real browser, write bridge and consumer writer are exercised by the
## consumer GUI case
## `metacraft_unwritable_corner_radius_scope_is_refused_when_chosen_not_at_save`.

import std/[options, strutils, tables, unittest]

import isonim/core/[computation, owner, signals]
import isonim/testing/mock_dom
import isonim/editor/agent_context
import isonim/editor/types
import isonim/editor/refusal_log
import isonim/editor/viewmodels
import isonim/editor/workspace
import isonim/editor/views/foundations_page
import isonim/editor/views/widgets/property_commit

const ComponentFile = "components.nim"
const ThemeFile = "theme.nim"
const TokenFile = "tokens.schema"
const ComponentOriginal = "proc topbar() = discard\ntopbar.gap=4px\n"
const ThemeOriginal = "--radius-md: 8px;\n"
const TokenOriginal = "space.card=16px\n"
const PanelRadiusKey = "fixture.components.panel.radius"

type MemoryProject = ref object
  files: Table[string, string]
  writes: int

proc memoryAdapter(project: MemoryProject): WorkspaceEditAdapter =
  result = WorkspaceEditAdapter(bridgeLabel: "in-memory consumer writer",
    allowMissingExpectedOldValue: true,
    schema: @[
      WorkspaceEditableSchemaEntry(key: "fixture.components",
        kind: wskSourceMap, file: ComponentFile, path: "components",
        property: ""),
      # The theme file is owned one named declaration at a time, like the
      # consumer's token entries: nothing in it owns `border-radius`.
      WorkspaceEditableSchemaEntry(key: "tokens.radius.md", kind: wskToken,
        file: ThemeFile, path: "radius.md", property: "--radius-md"),
      WorkspaceEditableSchemaEntry(key: "fixture.tokens", kind: wskToken,
        file: TokenFile, path: "tokens", property: "")])
  result.readFile = proc(file: string): WorkspaceReadResult =
    WorkspaceReadResult(ok: file in project.files,
      content: project.files.getOrDefault(file))
  result.writeFile = proc(file, content: string): WorkspaceOperationResult =
    project.files[file] = content
    inc project.writes
    WorkspaceOperationResult(ok: true)
  result.patchFile = proc(plan: SourceEditPlan; content: string;
      schema: WorkspaceEditableSchemaEntry): WorkspacePatchResult =
    let file = schema.file
    let hits = if plan.expectedOldValue.len > 0:
        content.count(plan.expectedOldValue) else: 0
    var next = ""
    if hits > 1:
      return WorkspacePatchResult(ok: false, diagnostics: @[
        WorkspaceEditDiagnostic(kind: wedPatchFailed,
          message: "ambiguous expected value in " & file, file: file)])
    elif hits == 1:
      next = content.replace(plan.expectedOldValue, plan.newValue)
    else:
      next = content.strip(leading = false) & "\n# isonim-editor " &
        plan.schemaKey & " " & plan.property & "=" & plan.newValue & "\n"
    WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(file: file,
      beforeContent: content, afterContent: next))

func marker(edge, value: string): string =
  "# isonim-editor dom.component-topbar.padding-" & edge & " padding-" & edge &
    "=" & value & "\n"

func pad(edge, value: string): PropertyInfo =
  PropertyInfo(name: "padding-" & edge, value: value, origin: poConstant,
    originDetail: "computed:padding-" & edge, sourceFile: ComponentFile,
    sourceLine: 1, schemaKey: "dom.component-topbar.padding-" & edge,
    directStyleAllowed: true)

func radius(value: string): PropertyInfo =
  ## Mapped by its own schema key to a component-token schema node, which is
  ## therefore the default scope while it is considered writable. (The
  ## consumer's captured topbar corner radius reached `panel.radius` only
  ## through the former first-node-of-the-property fallback, and is now
  ## offered no component token at all; this fixture keeps the owned but
  ## unrepresentable case the consumer report was about.)
  PropertyInfo(name: "border-radius", value: value, origin: poThemeToken,
    originDetail: "panel radius capped for operational UI",
    sourceFile: ComponentFile, sourceLine: 1,
    schemaKey: PanelRadiusKey, directStyleAllowed: true)

func gap(value: string): PropertyInfo =
  ## A value-verified inspector property: authored in the file, so its plan
  ## carries the old value as its expectation.
  PropertyInfo(name: "gap", value: value, origin: poConstant,
    originDetail: "class:topbar", sourceFile: ComponentFile, sourceLine: 2,
    schemaKey: "topbar.gap", directStyleAllowed: true)

func corner(name: string): PropertyInfo =
  ## A corner captured off the rendered DOM, as the consumer's are.
  PropertyInfo(name: "border-" & name & "-radius", value: "8px",
    origin: poConstant, originDetail: "computed:border-" & name & "-radius",
    sourceFile: ComponentFile, sourceLine: 1,
    schemaKey: "dom.component-topbar.border-" & name & "-radius",
    directStyleAllowed: true)

let topbarStory = StoryRef(group: "Operational components", name: "Topbar",
  kind: skComponent)

proc themeSchema(): DesignSystemSchema =
  DesignSystemSchema(schemaVersion: 1, projectId: "act-time-refusals",
    ownerPackage: "fixture", nodes: @[
      DesignSchemaNode(key: PanelRadiusKey, kind: dsnComponentToken,
        name: "Panel radius", component: "Panel", property: "border-radius",
        value: "8px", sourceSpan: SourceSpan(file: ThemeFile, line: 1,
          column: 1, endLine: 1, endColumn: 20),
        stories: @[topbarStory], components: @["Panel"], usageCount: 6)])

proc newEditor(project: MemoryProject): EditorVM =
  project.files[ComponentFile] = ComponentOriginal
  project.files[ThemeFile] = ThemeOriginal
  project.files[TokenFile] = TokenOriginal
  result = createEditorVM(newEditorWorkspace(
    title = "act-time refusals",
    storyGroups = @[StoryGroup(name: topbarStory.group,
      kind: topbarStory.kind, expanded: true, items: @[StoryItem(
        name: topbarStory.name, kind: topbarStory.kind,
        group: topbarStory.group)])],
    foundationTokens = @[FoundationTokenEntry(key: "space.card",
      kind: ftkSpacingScale, value: "16px", sourceFile: TokenFile,
      sourceLine: 1, schemaKey: "tokens.space.card", property: "space.card",
      affectedStories: @[topbarStory])],
    designSystemSchema = themeSchema(),
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: true),
    editAdapter = memoryAdapter(project),
    initialStory = some(topbarStory)))
  check result.selectInspectorElement(ElementRef(id: "topbar", tag: "header",
    sourceKey: "dom.component-topbar", schemaKey: "dom.component-topbar",
    sourceFile: ComponentFile, sourceLine: 1,
    properties: @[pad("top", "0px"), pad("right", "0px"),
      pad("bottom", "0px"), pad("left", "0px"), radius("8px"),
      corner("top-left"), corner("top-right"), corner("bottom-right"),
      corner("bottom-left"), gap("4px")]))

proc editPad(vm: EditorVM; edge, value: string) =
  let edited = vm.editCssProperty("padding-" & edge, value, pesLocal)
  check edited.status == pesAccepted
  check edited.sourceEdit.expectedOldValue == ""

proc save(vm: EditorVM) =
  let saved = vm.applyWorkspaceFileEdits()
  check saved.ok
  check vm.inspector.pendingSourceEdits.val.len == 0

proc stacks(vm: EditorVM): (int, int) =
  (vm.inspector.undoStack.val.len, vm.inspector.redoStack.val.len)

proc value(vm: EditorVM; name: string): string =
  for prop in vm.inspector.selectedElement.val.properties:
    if prop.name == name:
      return prop.value

proc token(vm: EditorVM): string =
  for t in vm.foundations.tokens.val:
    if t.key == "space.card":
      return t.value

proc choice(vm: EditorVM; kind: SourceScopeChoiceKind): SourceScopeChoice =
  for prop in vm.inspector.selectedElement.val.properties:
    if prop.name == "border-radius":
      for candidate in vm.sourceScopeChoices(prop):
        if candidate.kind == kind:
          return candidate

proc findByAttr(node: MockNode; name, value: string): MockNode =
  if node.kind == mnkElement and name in node.attributes and
      node.attributes[name] == value:
    return node
  for child in node.children:
    let found = findByAttr(child, name, value)
    if found != nil:
      return found

when defined(js):
  proc consoleWarnings(act: proc()): seq[string] =
    ## What ``act`` writes to the console with `console.warn`.
    var count = 0
    var joined: cstring
    {.emit: """const warned = [], original = console.warn;
      console.warn = function() { warned.push(Array.from(arguments).join(' ')); };
      try {""".}
    act()
    {.emit: [""" } finally { console.warn = original; }
      """, count, """ = warned.length; """, joined, """ = warned.join('\n');"""].}
    if count > 0: result = ($joined).split('\n')
    check result.len == count

suite "A refusal says what the user can do, and its detail goes to the log":
  const
    Unavailable = "Not available for this property."
    Unmapped = "No project schema owner is currently mapped for this scope."

  test "a commit at a scope nothing owns: plain on the row, detail once in the console":
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      var outcome: PropertyCommitOutcome
      proc act() =
        outcome = vm.commitInspectorValue("border-radius", "12px",
          sskGlobalPrimitiveToken)
      when defined(js):
        let warned = consoleWarnings(act)
        check warned.len == 1
        check Unmapped in warned[0]
        check "property border-radius" in warned[0]
        # Working out the choices is no act and logs nothing.
        check consoleWarnings(proc() =
          discard vm.choice(sskGlobalPrimitiveToken)).len == 0
      else:
        act()
      check not outcome.ok
      check outcome.message == Unavailable
      check vm.choice(sskGlobalPrimitiveToken).detail == Unmapped
      check vm.inspector.pendingSourceEdits.val.len == 0
      dispose()

  test "a save of an edit that names no owner: plain in the status, detail for the assistant":
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      const detail = "Pending source edit is missing a stable source owner key."
      vm.inspector.journalSourceEdit(SourceEditPlan(file: ComponentFile,
        property: "opacity", oldValue: "1", newValue: "0.8", scope: pesLocal))
      let saved = vm.applyWorkspaceFileEdits()
      check not saved.ok
      require saved.diagnostics.len == 1
      check saved.diagnostics[0].message ==
        "It is not known what this change applies to, so it can't be saved."
      check saved.diagnostics[0].detail == detail
      let told = diagnosticsToAcpContentBlocks(
        vm.buildAgentPromptContext().diagnostics)
      require told.len == 1
      check detail in told[0].text
      dispose()

  test "a writer's refusal of a scope keeps no detail of another reason":
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      var element = vm.inspector.selectedElement.val
      for prop in element.properties.mitems:
        if prop.name == "border-radius": prop.tokenName = "primitive.radius"
      check vm.selectInspectorElement(element)
      check vm.choice(sskGlobalPrimitiveToken).editable
      check vm.choice(sskGlobalPrimitiveToken).detail == ""
      vm.workspaceEditAdapter.editRefusal = proc(plan: SourceEditPlan;
          schema: WorkspaceEditableSchemaEntry): string = "The writer says no."
      let choice = vm.choice(sskGlobalPrimitiveToken)
      check not choice.editable
      check choice.reason == "The writer says no."
      check choice.detail == ""
      dispose()

  test "an undo refused over a pending edit with no owner keeps the detail":
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      vm.editPad("top", "6px"); vm.save()
      vm.inspector.journalSourceEdit(SourceEditPlan(file: ComponentFile,
        property: "opacity", oldValue: "1", newValue: "0.8", scope: pesLocal))
      var refused: EditorCommandState
      proc act() = refused = vm.runEditorCommand(eckUndo)
      when defined(js):
        let warned = consoleWarnings(act)
        check warned.len == 1
        check "missing a stable source owner key" in warned[0]
      else:
        act()
      check refused.status == ecsFailed
      check "It is not known what this change applies to" in refused.diagnostic
      check "owner key" notin refused.diagnostic
      require vm.inspector.editDiagnostics.val.len == 1
      check vm.inspector.editDiagnostics.val[0].detail ==
        "Pending source edit is missing a stable source owner key."
      dispose()

  test "a canvas gesture the project cannot save keeps the detail":
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      # The project states who owns its values, and nothing for this one.
      var schema = vm.designSystemSchema.val
      schema.sourceOwnership = @[DesignSourceOwnership(
        elementSourceKey: "another.element", property: "gap",
        nodeKey: PanelRadiusKey)]
      vm.designSystemSchema.val = schema
      let moved = vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokResize, property: "gap", value: "40px", oldValue: "4px"))
      check not moved.ok
      require moved.diagnostics.len > 0
      check moved.diagnostics[0].message ==
        "Can't change the gap on this element."
      check moved.diagnostics[0].detail ==
        "No source ownership edge maps property 'gap' to the project schema."
      dispose()

  test "a refused component edit and a refused suggestion are each logged once":
    createRoot proc(dispose: proc()) =
      let vm = newEditor(MemoryProject())
      const Unowned = "unowned.schema"
      vm.variants.variants.val = @[ComponentVariantDefinition(
        component: "Badge", variantKey: "default",
        properties: @[ComponentPropertyDefinition(name: "tone", kind: cpkEnum,
          value: "info",
          options: @["info", "success"], sourceFile: Unowned, sourceLine: 1,
          schemaKey: "badge.tone")])]
      let id = vm.chat.addAgentEditProposal(AgentEditProposal(
        title: "Fade", summary: "Fade", sourceEdits: @[SourceEditPlan(
          file: Unowned, property: "opacity", oldValue: "1", newValue: "0.8",
          scope: pesLocal, sourceScope: sskLocalInstance,
          schemaKey: "badge.opacity")],
        selectedEditIndexes: @[0], validity: aepvCurrent))
      var component: ComponentVariantEditResult
      var suggestion: WorkspaceEditResult
      proc editComponent() =
        component = vm.editComponentProperty("Badge", "default", "tone",
          "success")
      proc acceptSuggestion() = suggestion = vm.acceptAgentProposedEdit(id)
      when defined(js):
        for act in [editComponent, acceptSuggestion]:
          let warned = consoleWarnings(act)
          check warned.len == 1
          check "safely represent" in warned[0]
      else:
        editComponent()
        acceptSuggestion()
      check component.status == pesRejected
      require component.diagnostics.len == 1
      check component.diagnostics[0].message ==
        "Can't change the tone here. Nothing was changed."
      check not suggestion.ok
      require suggestion.diagnostics.len == 1
      check suggestion.diagnostics[0].message ==
        "Can't change the opacity here. Nothing was changed."
      check "safely represent" in suggestion.diagnostics[0].detail
      dispose()

  test "the log line names where to look, and is empty without a detail":
    check refusalLogLine("Not saved.", "") == ""
    check refusalLogLine("Not saved.", "No key.") ==
      "IsoNim editor: Not saved. Detail: No key."
    check refusalLogLine("Not saved.", "No key.", "theme.css", 4, "gap", "k") ==
      "IsoNim editor: Not saved. Detail: No key. " &
      "[property gap, file theme.css:4, key k]"

suite "An edit the project cannot write is refused when it is committed":
  test "the unwritable component-token scope is disabled, with its reason, and is not the default":
    ## The consumer's Corner radius row defaulted to a component token its
    ## writer has no entry for; the edit was previewed, journaled and put in
    ## history, then refused by the automatic write.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      let token = vm.choice(sskComponentToken)
      check token.kind == sskComponentToken
      check not token.editable
      check token.reason == "Can't change the corner radius on this element."
      check "safely represent" in token.detail
      let local = vm.choice(sskLocalInstance)
      check local.editable
      let wiring = vm.inspectorRowWiring("border-radius")
      # The default is a scope the project can write, not the refused one.
      check wiring.selectedSourceScope().isSome
      check wiring.selectedSourceScope().get.kind != sskComponentToken
      check wiring.selectedSourceScope().get.editable
      dispose()

  test "committing at the unwritable scope is refused before anything moves":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      let generation = vm.autoSaveGeneration.val
      let outcome = vm.commitInspectorValue("border-radius", "12px", sskComponentToken)
      check not outcome.ok
      check outcome.message == "Can't change the corner radius on this element."
      check "safely represent" in vm.inspector.editDiagnostics.val[0].detail
      check vm.value("border-radius") == "8px"
      check vm.stacks == (0, 0)
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.autoSaveGeneration.val == generation
      check vm.workspaceEditStage.val != wesFailed
      check project.files[ThemeFile] == ThemeOriginal
      check project.writes == 0
      dispose()

  test "a local edit whose source no schema entry owns is refused at the commit":
    ## Same rule for the local route: a plan naming a file the project does
    ## not own (and not captured off the DOM) can never be written.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      var element = vm.inspector.selectedElement.val
      for prop in element.properties.mitems:
        if prop.name == "padding-top":
          prop.sourceFile = "vendor/unowned.css"
          prop.originDetail = "class:vendor"
      check vm.selectInspectorElement(element)
      let edited = vm.editCssProperty("padding-top", "6px", pesLocal)
      check edited.status != pesAccepted
      check edited.diagnostics.len == 1
      check edited.diagnostics[0].message ==
        "Can't change the top padding on this element. Nothing was changed."
      check "safely represent" in edited.diagnostics[0].detail
      check vm.value("padding-top") == "0px"
      check vm.stacks == (0, 0)
      check vm.inspector.pendingSourceEdits.val.len == 0
      dispose()

  test "the writable local route commits, writes and keeps one history entry":
    ## Positive control for the three refusals above.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      let generation = vm.autoSaveGeneration.val
      let outcome = vm.commitInspectorValue("border-radius", "12px", sskLocalInstance)
      check outcome.ok
      check vm.value("border-radius") == "12px"
      check vm.stacks == (1, 0)
      check vm.autoSaveGeneration.val == generation + 1
      vm.save()
      check "border-radius=12px" in project.files[ComponentFile]
      dispose()

  test "a shared scope is re-checked with the value actually committed":
    ## Review R2. The semantic-token scope is admitted on the current value
    ## (its token resolves), but a token reference in the committed value
    ## changes the plan's identity to a token no schema entry owns. That plan
    ## used to be journaled and refused by the write.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      var element = vm.inspector.selectedElement.val
      for prop in element.properties.mitems:
        if prop.name == "border-radius":
          prop.tokenName = "tokens.radius.md"
          prop.sourceFile = ThemeFile
      check vm.selectInspectorElement(element)
      check vm.choice(sskSemanticToken).editable
      let refused = vm.commitInspectorValue("border-radius", "var(--nope)",
        sskSemanticToken)
      check not refused.ok
      check refused.message ==
        "Can't change the corner radius on this element. Nothing was changed."
      check "safely represent" in vm.inspector.editDiagnostics.val[0].detail
      check vm.value("border-radius") == "8px"
      check vm.stacks == (0, 0)
      check vm.inspector.pendingSourceEdits.val.len == 0
      # The same scope with a value its plan can carry is written.
      check vm.commitInspectorValue("border-radius", "10px", sskSemanticToken).ok
      vm.save()
      dispose()

  test "the corner rows follow a committed corner-radius shorthand":
    ## Same issue, second half: after Corner radius 12 the TL/TR/BR/BL rows
    ## still read the captured 8px (0 in the consumer) while the shorthand
    ## and the preview said 12px, before and after the write.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.commitInspectorValue("border-radius", "12px", sskLocalInstance).ok
      for name in ["top-left", "top-right", "bottom-right", "bottom-left"]:
        check vm.value("border-" & name & "-radius") == "12px"
      vm.save()
      check vm.value("border-top-left-radius") == "12px"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      for name in ["top-left", "top-right", "bottom-right", "bottom-left"]:
        check vm.value("border-" & name & "-radius") == "8px"
      dispose()

suite "An unsafe undo is refused at the keystroke while another edit is pending":
  test "a pending non-history edit to the same file does not defer the check to the write":
    ## Reviewer probe P5b (sibling-undo review, round 2). The undo used to
    ## succeed -- history (1, 1), model 0px -- and the write then refused the
    ## whole transaction with both plans left pending.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.editPad("top", "6px"); vm.save()
      vm.editPad("left", "6px"); vm.save()
      project.files[ComponentFile] = project.files[ComponentFile] &
        marker("left", "6px")
      let external = project.files[ComponentFile]
      vm.inspector.journalSourceEdit(SourceEditPlan(file: ComponentFile,
        property: "padding-bottom", oldValue: "0px", newValue: "6px",
        scope: pesLocal, schemaKey: "dom.component-topbar.padding-bottom"))
      let refused = vm.runEditorCommand(eckUndo)
      check refused.status == ecsFailed
      check refused.diagnostic.contains("Undo refused")
      check vm.stacks == (2, 0)
      check vm.value("padding-left") == "6px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.workspaceEditDiagnostics.val.len == 1
      check project.files[ComponentFile] == external
      dispose()

  test "the same undo with nothing unsafe is staged and written with the pending edit":
    ## Positive control: the pending edit is simulated, not a reason to refuse.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.editPad("top", "6px"); vm.save()
      vm.editPad("left", "6px"); vm.save()
      vm.inspector.journalSourceEdit(SourceEditPlan(file: ComponentFile,
        property: "padding-bottom", oldValue: "0px", newValue: "6px",
        scope: pesLocal, schemaKey: "dom.component-topbar.padding-bottom"))
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.value("padding-left") == "0px"
      vm.save()
      check project.files[ComponentFile] ==
        ComponentOriginal & marker("top", "6px") &
          "# isonim-editor dom.component-topbar.padding-bottom padding-bottom=6px\n"
      dispose()

  test "an undo that would join a transaction that cannot be written is refused":
    ## The write is one transaction. A pending edit that cannot be written
    ## takes the restoration down with it, so the undo is refused while that
    ## edit is pending, and says which one.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      vm.editPad("left", "6px"); vm.save()
      # A pending edit whose expected value is ambiguous in the file.
      project.files[ComponentFile] = project.files[ComponentFile] &
        "# note gap=3px\n# note gap=3px\n"
      let external = project.files[ComponentFile]
      vm.inspector.journalSourceEdit(SourceEditPlan(file: ComponentFile,
        property: "gap", oldValue: "3px", newValue: "4px",
        expectedOldValue: "gap=3px", scope: pesLocal, schemaKey: "dom.component-topbar.gap"))
      let refused = vm.runEditorCommand(eckUndo)
      check refused.status == ecsFailed
      check refused.diagnostic.contains("Undo refused")
      check refused.diagnostic.contains("gap")
      check vm.stacks == (1, 0)
      check vm.value("padding-left") == "6px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      check project.files[ComponentFile] == external
      dispose()

  test "foundation: edits written together undo one at a time past an external change":
    ## An undo after a batched write to a single-line rule is not refused.
    ## 16px -> 24px -> 32px inside the debounce used to collapse into one
    ## write, and the undo re-staged the 24px plan expecting 16px, which an
    ## external comment quoting 16px made ambiguous. Now each edit is its own
    ## write, in history order: the undo restores exactly the line the 32px
    ## write replaced, stages nothing else, and leaves the comment alone.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      check vm.editFoundationToken("space.card", "32px").status == pesAccepted
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.save()
      check project.files[TokenFile] == "space.card=32px\n"
      project.files[TokenFile] = project.files[TokenFile] & "# was space.card=16px\n"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "24px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n# was space.card=16px\n"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[TokenFile] == "space.card=16px\n# was space.card=16px\n"
      dispose()

  test "foundation: the same undo with nothing outside is written alone":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      check vm.editFoundationToken("space.card", "32px").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.token == "24px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n"
      dispose()

  test "inspector: edits written together undo one at a time past an external change":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      let first = vm.editCssProperty("gap", "8px", pesLocal)
      check first.status == pesAccepted
      check first.sourceEdit.expectedOldValue.len > 0
      check vm.editCssProperty("gap", "12px", pesLocal).status == pesAccepted
      check vm.inspector.pendingSourceEdits.val.len == 2
      vm.save()
      check "topbar.gap=12px" in project.files[ComponentFile]
      project.files[ComponentFile] = project.files[ComponentFile] &
        "# was topbar.gap=4px\n"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.value("gap") == "8px"
      check vm.stacks == (1, 1)
      vm.save()
      check project.files[ComponentFile] ==
        ComponentOriginal.replace("gap=4px", "gap=8px") & "# was topbar.gap=4px\n"
      dispose()

  test "inspector: the same undo with nothing outside is written alone":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editCssProperty("gap", "8px", pesLocal).status == pesAccepted
      check vm.editCssProperty("gap", "12px", pesLocal).status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.value("gap") == "8px"
      vm.save()
      check project.files[ComponentFile] ==
        ComponentOriginal.replace("gap=4px", "gap=8px")
      dispose()

  test "a redo is checked against the journal it joins, including the plans below it":
    ## The check computes the journal exactly as the command leaves it. A
    ## redo no longer withdraws the pending plan of the edit below it: that
    ## plan is written first, and the redo's receipt was written on top of
    ## what it writes. So a pending plan below that cannot be written
    ## refuses the redo at the keystroke, with nothing moved, like any
    ## command whose write would be refused.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check vm.editFoundationToken("space.card", "32px").status == pesAccepted
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n"
      project.files[TokenFile] = project.files[TokenFile] & "# 16px 16px\n"
      # The edit below is staged again (for instance by an accepted proposal)
      # and cannot be written: its expected 16px is ambiguous now.
      vm.inspector.journalSourceEdit(vm.foundations.undoStack.val[^1].sourceEdit)
      let external = project.files[TokenFile]
      let refused = vm.runEditorCommand(eckRedo)
      check refused.status == ecsFailed
      check refused.diagnostic.contains("Redo refused")
      check refused.diagnostic.count("refused") == 1 # said once
      check vm.token == "24px"
      check vm.foundations.redoStack.val.len == 1
      check vm.inspector.pendingSourceEdits.val.len == 1
      check project.files[TokenFile] == external
      dispose()

  test "an undo that only withdraws an unwritten edit is never refused":
    ## Review round 2, probe P3. A pending edit that cannot be written does
    ## not block an undo that only withdraws another pending edit: the
    ## command adds nothing the write could refuse.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      project.files[ComponentFile] = project.files[ComponentFile] &
        "# note gap=3px\n# note gap=3px\n"
      vm.inspector.journalSourceEdit(SourceEditPlan(file: ComponentFile,
        property: "gap", oldValue: "3px", newValue: "4px",
        expectedOldValue: "gap=3px", scope: pesLocal,
        schemaKey: "dom.component-topbar.gap"))
      vm.editPad("left", "6px")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.value("padding-left") == "0px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      dispose()

  test "an inspector redo is refused by an unwritable plan below it":
    ## Review round 2, probe P4, revisited: the redo of a written edit keeps
    ## the pending forward plan of the edit below it for the same slot (it is
    ## written first), so that plan being unwritable refuses the redo at the
    ## keystroke, and nothing moves.
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      project.files[ComponentFile] = project.files[ComponentFile] &
        "topbar.radius=8px\n"
      check vm.commitInspectorValue("border-radius", "12px", sskLocalInstance).ok
      vm.save()
      check vm.commitInspectorValue("border-radius", "16px", sskLocalInstance).ok
      vm.save()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.save()
      project.files[ComponentFile] = project.files[ComponentFile] &
        "# dup\n# dup\n"
      var below = vm.inspector.undoStack.val[^1].sourceEdit
      below.expectedOldValue = "# dup"
      vm.inspector.journalSourceEdit(below)
      let external = project.files[ComponentFile]
      check vm.inspector.inspectorHistoryStep(redo = true).kind == ihsRestoreWrite
      let refused = vm.runEditorCommand(eckRedo)
      check refused.status == ecsFailed
      check refused.diagnostic.contains("Redo refused")
      check refused.diagnostic.count("refused") == 1 # said once
      check vm.value("border-radius") == "12px"
      check vm.inspector.pendingSourceEdits.val.len == 1
      check project.files[ComponentFile] == external
      dispose()

suite "The Foundations page Undo button is the shared undo command":
  test "an unsafe foundation undo from the button is refused before anything moves":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      let r = MockRenderer()
      let page = renderFoundationsPage[MockRenderer, MockNode](r, vm)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.save()
      check project.files[TokenFile] == "space.card=24px\n"
      # Someone else duplicates the written line: the write can no longer be
      # identified, so restoring it would be a guess.
      project.files[TokenFile] = "space.card=24px\nspace.card=24px\n"
      let external = project.files[TokenFile]
      let undo = findByAttr(page, "aria-label", "Undo foundation token edit")
      check undo != nil
      check undo.attributes.getOrDefault("aria-disabled") == "false"
      undo.fireEvent("click")
      check vm.token == "24px"
      check vm.foundations.undoStack.val.len == 1
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.workspaceEditDiagnostics.val.len == 1
      check vm.workspaceEditDiagnostics.val[0].message.contains("Undo refused")
      check vm.applyWorkspaceFileEdits().ok
      check project.files[TokenFile] == external
      dispose()

  test "the button follows the one timeline: it does not reach past a newer edit":
    createRoot proc(dispose: proc()) =
      let project = MemoryProject()
      let vm = newEditor(project)
      let r = MockRenderer()
      let page = renderFoundationsPage[MockRenderer, MockNode](r, vm)
      check vm.editFoundationToken("space.card", "24px").status == pesAccepted
      vm.editPad("top", "6px")
      let undo = findByAttr(page, "aria-label", "Undo foundation token edit")
      check undo != nil
      check undo.attributes.getOrDefault("aria-disabled") == "true"
      undo.fireEvent("click")
      check vm.token == "24px"
      check vm.value("padding-top") == "6px"
      check vm.foundations.undoStack.val.len == 1
      # Mod+Z takes the newer inspector edit; then the button is the next undo.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.value("padding-top") == "0px"
      check undo.attributes.getOrDefault("aria-disabled") == "false"
      undo.fireEvent("click")
      check vm.token == "16px"
      check vm.foundations.undoStack.val.len == 0
      check undo.attributes.getOrDefault("aria-disabled") == "true"
      dispose()
