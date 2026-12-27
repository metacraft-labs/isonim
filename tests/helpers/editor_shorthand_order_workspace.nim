## Browser host for `tests/test_editor_shorthand_order_gui.mjs`: the editor
## example (`src/isonim/editor/main.nim`) with its real writer
## (`demoVectorEditAdapter`), real preview document and real browser
## selection bridge, plus project schema entries for the card's padding and
## margin sides -- the same `classes.destination-card.<side>` entries
## `tests/test_editor_section_box_model.nim` appends. The shipped example maps
## only the `padding` shorthand, so a side cannot be written there at all.
##
## The card rule the page starts from is read from
## `window.__isonimShorthandCardRule`, and CSS appended after the
## foundation's rules from `window.__isonimShorthandExtraCss` (both set by the
## test's page before this script), so each case starts from the
## declaration order it is about.
##
## The card is given the id `window.__isonimShorthandCardId` names, when
## it names one, for the cases about a rule that selects it by id, and the
## extra class `window.__isonimShorthandCardClass` names (`2xl`, which
## Chromium serialises in a selector as `.\32 xl`).
##
## `window.__isonimShorthandSourceReplace` holds `from<TAB>to` lines replaced
## in the foundation source before the page starts (the canvas resize GUI's
## percentage gap, written in the long-tail rule the writer writes `gap` to).
##
## `window.__isonimShorthandReadOnly` set to `1` makes the workspace read-only
## for source changes (the canvas resize GUI's read-only cases); unset, the
## workspace is writable as before. `window.__isonimShorthandSetWriteSource`
## (defined by this script) changes that while the page runs.
## `window.__isonimShorthandVectorSymbols` set gives the workspace the editor
## example's source-backed Compass symbol (the vector refusal GUI); unset,
## the workspace has no vector symbols, as before. With it, the symbol file's
## starting content is in `window.__isonimDemoSources` from the start.
## `window.__isonimShorthandVectorSymbolSvg` set as well gives that symbol
## its file's whole `<svg>` document as its content, instead of the bare
## `<path>`, as a sidebar SVG symbol row's "Edit" opens it. Either way the
## canvas draws the symbol on its artboard.
## `window.__isonimShorthandVectorSymbolEmpty` set as well gives the Compass
## symbol no content at all, and its file an empty `<svg>`: the canvas then
## draws its demo canvas, with the sample shapes (card, check path, badge,
## title) the move, drag-cancel and canvas-edit GUIs act on. A symbol with
## content never shows those shapes.
## `window.__isonimShorthandVectorPinSymbol` set as well adds a second
## symbol, Pin, whose content is a bare `<path>` (`PinSymbolPath`), mapped
## to the same vector file, and a sidebar group of vector-symbol stories
## naming both, so that each row's "Edit" opens its symbol in the vector
## view (the canvas-edits GUI's switch from an `<svg>` symbol to a
## bare-path one). Unset, the sidebar and the symbols are as before.
## `window.__isonimShorthandVectorSymbolFill` set as well gives the Compass
## symbol's path that `fill` attribute (`none`, or a colour), in its file and
## in its content (the canvas-edits GUI's inspector fill cases). Unset, the
## path has no `fill`, as before. `window.__isonimShorthandVectorSymbolStroke`
## does the same for its `stroke` (the inspector stroke cases).
## `window.__isonimShorthandVectorSymbolMarkup` set as well replaces the
## Compass symbol's path with that markup, in its file and in its content:
## any shapes and groups, or a comment alone for a symbol that draws
## nothing (the canvas-edits GUI's inspector readout cases). Unset, the
## symbol is the one path, as before.
##
## `window.__isonimShorthandPageCard` set makes every page story render the
## card's document (the page view's case of reading the selection again);
## unset, page stories render as in the example.
##
## Further properties of the card rule are mapped when
## `window.__isonimShorthandMapped` names them (comma-separated): the canvas
## resize handle's cases (`tests/test_editor_canvas_resize_gui.mjs`,
## `tests/test_editor_canvas_at_rest_gui.mjs`) map `width`.
##
## The card's corners are mapped too, and the example document's inline
## `border-radius:8px` is left out of the preview unless
## `window.__isonimShorthandKeepInlineRadius` is set: an inline declaration
## outranks every rule, so with it no rule order could show on the corners
## (the case that keeps it asserts exactly that the inline corners hold).
##
## `window.__isonimShorthandTitleText` set gives the card's title a source of
## its own (`TitleSource`, holding that text and nothing else): the preview
## renders the title from it, and a story-fixture schema entry maps the
## title's text to it, so the canvas's inline text gesture writes the title
## there (`tests/test_editor_inline_text_undo_gui.mjs`). Its writer sets the
## whole file to the edited text, and only over the text the edit found
## there. Unset, the title is the story's and nothing is mapped, as before.

when not defined(js):
  {.error: "Compile with `nim js`".}

import std/strutils

import examples/wanderlust/stories as wanderlust
import isonim/editor
import isonim/editor/browser
import isonim/editor/demo_workspace
import isonim/core/signals

const
  TitleSource = "examples/wanderlust/design-system/destination-card-title.txt"
    ## The card title's own source (`window.__isonimShorthandTitleText`).
  TitleSchemaKey = "copy.destination-card.title"
    ## Declared on the preview's title (`data-isonim-schema-key`), so its
    ## captured `text` property is keyed `TitleTextKey`.
  TitleTextKey = TitleSchemaKey & ".text"

const MappedSides = ["padding-top", "padding-right", "padding-bottom",
  "padding-left", "margin-top", "margin-right", "margin-bottom", "margin-left",
  "margin", "border-radius", "border-top-left-radius",
  "border-top-right-radius", "border-bottom-right-radius",
  "border-bottom-left-radius"]

const PinSymbolPath* = "<path d=\"M 22 30 L 32 40 L 42 30\" />"
  ## The Pin symbol's content: a bare path, which the vector view draws on
  ## its artboard, read in the 64 x 64 space bare markup has: scaled by 4.5
  ## into the artboard at (46, 46), its nodes are drawn at (145, 181),
  ## (190, 226) and (235, 181) on the canvas, each segment 45 wide and 45
  ## high.

proc startingRule(): string =
  var rule: cstring = ""
  {.emit: [rule, " = (typeof window !== 'undefined' && window.__isonimShorthandCardRule) || '';"].}
  $rule

proc pageString(name: string): string =
  ## A string the test's page set on `window` before this script, or "".
  var value: cstring = ""
  let key: cstring = name
  {.emit: [value, " = (typeof window !== 'undefined' && window[", key, "]) || '';"].}
  $value

proc orderless(): bool =
  ## `window.__isonimShorthandOrderless`: the writer reports no rule order
  ## and does not name the rule it writes, a host with neither writer order
  ## nor native catalog statements.
  var drop = false
  {.emit: [drop, " = !!(typeof window !== 'undefined' && window.__isonimShorthandOrderless);"].}
  drop

proc keepInlineRadius(): bool =
  var keep = false
  {.emit: [keep, " = !!(typeof window !== 'undefined' && window.__isonimShorthandKeepInlineRadius);"].}
  keep

proc extraCss(): string =
  var css: cstring = ""
  {.emit: [css, " = (typeof window !== 'undefined' && window.__isonimShorthandExtraCss) || '';"].}
  $css

proc compassSymbolPath(): string =
  ## The Compass symbol's path, with the `fill` and `stroke` attributes
  ## `window.__isonimShorthandVectorSymbolFill` and
  ## `window.__isonimShorthandVectorSymbolStroke` name, if any; or the
  ## markup `window.__isonimShorthandVectorSymbolMarkup` gives instead.
  if pageString("__isonimShorthandVectorSymbolEmpty").len > 0:
    return ""
  let markup = pageString("__isonimShorthandVectorSymbolMarkup")
  if markup.len > 0:
    return markup
  result = "<path d=\"M12 2l4 14-4-2-4 2 4-14z\""
  for (attr, key) in [("fill", "__isonimShorthandVectorSymbolFill"),
      ("stroke", "__isonimShorthandVectorSymbolStroke")]:
    let value = pageString(key)
    if value.len > 0:
      result.add " " & attr & "=\"" & value & "\""
  result.add " />"

proc main() =
  let groups = wanderlust.buildWanderlustStoryboard()
  let vectorSource = new(string)
  let foundationSource = new(string)
  vectorSource[] =
    if pageString("__isonimShorthandVectorSymbols").len > 0:
      "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\">" &
        compassSymbolPath() & "</svg>"
    else: "<svg/>"
  let rule = startingRule()
  foundationSource[] =
    if rule.len > 0:
      DemoFoundationInitialSource.replace(".destination-card { padding: 18px; }",
        ".destination-card { " & rule & " }")
    else: DemoFoundationInitialSource
  foundationSource[].add extraCss()
  # `window.__isonimShorthandSourceReplace`: `from<TAB>to` lines applied to
  # the foundation source, for a case that needs another value in a rule the
  # example already has (the long-tail rule's `gap`, say). In the replacement
  # `\n` stands for a line break, for a declaration spread over lines.
  for line in pageString("__isonimShorthandSourceReplace").splitLines():
    let tab = line.find('\t')
    if tab > 0:
      foundationSource[] = foundationSource[].replace(line[0 ..< tab],
        line[tab + 1 .. ^1].replace("\\n", "\n"))
  # Text placed at the start of the preview's stylesheet, before every rule
  # (`window.__isonimShorthandPrefixCss`; added to the document, not to the
  # foundation source, whose first `.destination-card` the example's page
  # splits at), and a stylesheet the preview links from another origin
  # (`window.__isonimShorthandLink`), for the cases about what the capture
  # can read.
  let prefix = pageString("__isonimShorthandPrefixCss")
  let link = pageString("__isonimShorthandLink")
  # A script run right after the preview's stylesheet, before the editor's
  # preview runtime (`window.__isonimShorthandAfterStyleScript`): a page
  # script whose CSSOM edits the runtime cannot have seen.
  let afterStyle = pageString("__isonimShorthandAfterStyleScript")
  let cardId = pageString("__isonimShorthandCardId")
  let cardClass = pageString("__isonimShorthandCardClass")
  let stripInline = not keepInlineRadius()
  exposeDemoSource(DemoFoundationSource, foundationSource[])
  let story = StoryRef(group: "DestinationCard", name: "Default",
    kind: skComponent, index: 0)
  var schema = demoDesignSystemSchema()
  var adapter = demoVectorEditAdapter(vectorSource, foundationSource)
  # The vector file's starting content is published (in
  # `window.__isonimDemoSources`) before any edit reads it, so a write receipt
  # compares against what the file held: the adapter otherwise publishes a
  # file on its first read, which would look like a write.
  if pageString("__isonimShorthandVectorSymbols").len > 0:
    for entry in adapter.schema:
      if entry.key == "symbols.compass.svg":
        exposeDemoSource(entry.file, vectorSource[])
  # `window.__isonimShorthandVectorPinSymbol`: the Pin symbol's edits are
  # written to the same vector file, as the Compass symbol's are.
  let pinSymbol = pageString("__isonimShorthandVectorSymbols").len > 0 and
    pageString("__isonimShorthandVectorPinSymbol").len > 0
  if pinSymbol:
    for entry in adapter.schema:
      if entry.key == "symbols.compass.svg":
        var pin = entry
        pin.key = "symbols.pin.svg"
        pin.path = "symbols.pin.svg"
        adapter.schema.add pin
        break
  if orderless():
    adapter.ruleDeclarations = nil
    adapter.editRule = nil
  # `window.__isonimShorthandSilentDeclares`: the writer names its rule but
  # does not say whether it declares the edited property (a writer other
  # than the example's).
  if pageString("__isonimShorthandSilentDeclares").len > 0:
    adapter.editRuleDeclares = nil
  # `window.__isonimShorthandTitleText`: the title's own source, its schema
  # node, the ownership edge from the title's captured `text` to it, and its
  # writer, ahead of the example's for every other file.
  let titleSource = new(string)
  titleSource[] = pageString("__isonimShorthandTitleText")
  let titleMapped = titleSource[].len > 0
  if titleMapped:
    exposeDemoSource(TitleSource, titleSource[])
    let span = SourceSpan(file: TitleSource, line: 1, column: 1, endLine: 1,
      endColumn: titleSource[].len + 1)
    schema.nodes.add DesignSchemaNode(key: TitleTextKey,
      kind: dsnStoryFixture, name: "destination-card title",
      component: "DestinationCard", property: "text", value: titleSource[],
      sourceSpan: span, stories: @[story], components: @["DestinationCard"],
      usageCount: 1)
    schema.sourceOwnership.add DesignSourceOwnership(property: "text",
      schemaKey: TitleTextKey, nodeKey: TitleTextKey, sourceSpan: span)
    adapter.schema.add WorkspaceEditableSchemaEntry(key: TitleTextKey,
      kind: wskStoryFixture, file: TitleSource, path: TitleSchemaKey,
      story: story, property: "text")
    let readOther = adapter.readFile
    adapter.readFile = proc(file: string): WorkspaceReadResult =
      if file != TitleSource: return readOther(file)
      WorkspaceReadResult(ok: true, content: titleSource[])
    let writeOther = adapter.writeFile
    adapter.writeFile = proc(file, content: string): WorkspaceOperationResult =
      if file != TitleSource: return writeOther(file, content)
      titleSource[] = content
      exposeDemoSource(file, content)
      WorkspaceOperationResult(ok: true)
    let patchOther = adapter.patchFile
    adapter.patchFile = proc(plan: SourceEditPlan; content: string;
        schema: WorkspaceEditableSchemaEntry): WorkspacePatchResult =
      if schema.key != TitleTextKey: return patchOther(plan, content, schema)
      # The file is the title: the edited text replaces it whole, and only
      # the text the edit was made over (the title as the preview showed it).
      if content != plan.oldValue:
        return WorkspacePatchResult(ok: false, diagnostics: @[
          WorkspaceEditDiagnostic(kind: wedSourceConflict,
            message: "Refused to set the title: " & TitleSource &
              " no longer holds \"" & plan.oldValue & "\". No source was " &
              "changed.", file: TitleSource, schemaKey: plan.schemaKey,
            property: plan.property)])
      WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(
        file: TitleSource, beforeContent: content, afterContent: plan.newValue,
        affectedStory: story, fullReload: true))
  # `window.__isonimShorthandStagingOnly`: a project that only stages edits
  # (the write does not reload the preview); `window.__isonimShorthandFailWrites`:
  # every file write fails, as a full disk or a locked file would.
  if pageString("__isonimShorthandStagingOnly").len > 0:
    adapter.stagingOnly = true
  if pageString("__isonimShorthandFailWrites").len > 0:
    adapter.writeFile = proc(file, content: string): WorkspaceOperationResult =
      WorkspaceOperationResult(ok: false, message: "Could not write " & file &
        ": the test host refuses every write.")
  # `window.__isonimShorthandMapped`: more of the card rule's properties to
  # map, comma-separated (`width` for the canvas resize handle's cases).
  var mapped = @MappedSides
  for extra in pageString("__isonimShorthandMapped").split(','):
    if extra.strip().len > 0: mapped.add extra.strip()
  var mappedEntries: seq[WorkspaceEditableSchemaEntry] = @[]
  for property in mapped:
    schema.nodes.add DesignSchemaNode(
      key: "classes.destination-card." & property,
      kind: dsnClassDefinition, name: "destination-card",
      component: "DestinationCard", property: property, value: "",
      sourceSpan: SourceSpan(file: DemoFoundationSource, line: 9, column: 1,
        endLine: 9, endColumn: 80),
      stories: @[story], components: @["DestinationCard"], usageCount: 4)
    mappedEntries.add WorkspaceEditableSchemaEntry(
      key: "classes.destination-card." & property, kind: wskSourceMap,
      file: DemoFoundationSource,
      path: "classes.destination-card." & property, story: story,
      property: property, removable: true)
  adapter.schema.add mappedEntries
  # `window.__isonimShorthandRemovableTokens`: the token definitions state
  # that their writer can remove them (the example's state that it cannot),
  # for the cases about a written token removal
  # (`tests/test_editor_proposal_token_gui.mjs`). Unset, the example's
  # entries are as they are.
  let removableTokens = pageString("__isonimShorthandRemovableTokens").len > 0
  if removableTokens:
    for entry in adapter.schema.mitems:
      if entry.kind == wskToken: entry.removable = true
  let workspace = newEditorWorkspace(
    title = "Wanderlust shorthand order",
    # With the Pin symbol, a sidebar group of the two symbols' stories, each
    # row carrying the "Edit" action that opens its symbol.
    storyGroups = (if pinSymbol:
      groups & @[StoryGroup(name: "Vector Symbols", kind: skVectorSymbol,
        expanded: true, items: @[
          StoryItem(name: "Compass", kind: skVectorSymbol,
            group: "Vector Symbols"),
          StoryItem(name: "Pin", kind: skVectorSymbol,
            group: "Vector Symbols")])]
      else: groups),
    canvasItems = wanderlust.wanderlustCanvasItems(groups),
    flowSteps = wanderlust.wanderlustFlowSteps(groups),
    foundationTokens = demoFoundationTokens(),
    designSystemSchema = schema,
    # `window.__isonimShorthandVectorSymbols` set: the editor example's
    # Compass symbol, source-backed by the example's vector writer, opened
    # first in the vector view (the vector refusal GUI). Unset: no symbols,
    # as before.
    vectorSymbols = (if pageString("__isonimShorthandVectorSymbols").len > 0:
      @[VectorSymbol(name: "Compass", category: "Icons",
        svgContent:
          if pageString("__isonimShorthandVectorSymbolSvg").len > 0: vectorSource[]
          else: compassSymbolPath(),
        tags: @["travel", "navigation"], width: 24, height: 24)] &
        (if pinSymbol:
          @[VectorSymbol(name: "Pin", category: "Icons",
            svgContent: PinSymbolPath, tags: @["travel"], width: 24,
            height: 24)]
        else: @[])
      else: @[]),
    initialVectorSymbol = (if pageString("__isonimShorthandVectorSymbols").len > 0:
      some(0) else: none(int)),
    initialInspectorElement = some(demoInspectorElement()),
    responsiveBreakpoints = demoResponsiveBreakpoints(foundationSource[]),
    previewHook = proc(story: StoryRef; platform: Platform): ProjectPreview =
      result = wanderlust.wanderlustPreviewHook(story, platform)
      if (story.kind == skComponent and story.group == "DestinationCard") or
          (story.kind == skPage and
            pageString("__isonimShorthandPageCard").len > 0):
        result.documentHtml = demoComponentDocument(foundationSource[],
          if titleMapped: titleSource[] else: result.title,
          result.bodyText).replace("border-radius:8px;",
            if stripInline: "" else: "border-radius:8px;")
        if titleMapped:
          result.documentHtml = result.documentHtml.replace("<h1 style=",
            "<h1 data-isonim-schema-key=\"" & TitleSchemaKey & "\" style=")
        if afterStyle.len > 0:
          result.documentHtml = result.documentHtml.replace("</style>",
            "</style><script>" & afterStyle & "</script>")
        if cardId.len > 0:
          result.documentHtml = result.documentHtml.replace(
            "<article class=\"destination-card",
            "<article id=\"" & cardId & "\" class=\"destination-card")
        if cardClass.len > 0:
          result.documentHtml = result.documentHtml.replace(
            "class=\"destination-card long-tail-card\"",
            "class=\"destination-card long-tail-card " & cardClass & "\"")
        if prefix.len > 0:
          result.documentHtml = result.documentHtml.replace("<head><style>",
            "<head><style>" & prefix)
        if link.len > 0:
          result.documentHtml = result.documentHtml.replace("<head>",
            "<head><link rel=\"stylesheet\" href=\"" & link & "\">"),
    id = "wanderlust-shorthand-order",
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: pageString("__isonimShorthandReadOnly") != "1"),
    editAdapter = adapter)
  let vm = mountEditor(workspace)
  # `window.__isonimShorthandSetWriteSource(on)`: grant or withdraw source
  # writes while the page runs (the vector canvas's case of a refusal after
  # accepted edits). Unused, it changes nothing.
  let setWriteSource = proc(on: bool) =
    var permissions = vm.workspacePermissions.val
    permissions.writeSource = on
    vm.workspacePermissions.val = permissions
  {.emit: ["window.__isonimShorthandSetWriteSource = function (on) { ", setWriteSource, "(!!on); };"].}
  # `window.__isonimShorthandProposals` set: `window.__isonimShorthandPropose(
  # property, scope, value, sent)` adds an agent proposal that removes
  # ``property`` at ``scope`` (a `SourceScopeChoiceKind` name) for the
  # selected element -- or, with ``value``, sets it to ``value``, and with
  # ``sent`` as well, the same plan carrying ``sent`` instead, as an agent
  # might send a value no row would accept -- as an agent's proposal
  # carries it, stating no priority: the plan an identical editor's commit
  # makes, owned by no history entry, staged nowhere. That editor is a
  # scratch one over a copy of the source whose token definitions are
  # removable, whose writer states nothing against an edit and which may
  # write, so the plan can be made even where this editor would refuse it --
  # which is what an acceptance has to ask again. Returns the
  # proposal id, or "refused: <why>". Unset, nothing is installed.
  if pageString("__isonimShorthandProposals").len > 0:
    let propose = proc(property, scopeName, value, sent: cstring): cstring =
      let scratchFoundation = new(string)
      scratchFoundation[] = foundationSource[]
      let scratchVector = new(string)
      scratchVector[] = vectorSource[]
      var scratchAdapter = demoVectorEditAdapter(scratchVector, scratchFoundation)
      scratchAdapter.schema.add mappedEntries
      for entry in scratchAdapter.schema.mitems:
        if entry.kind == wskToken: entry.removable = true
      # And the writer states nothing against the edit, and the workspace is
      # writable: the questions acceptance asks are this editor's, not the
      # scratch one's.
      scratchAdapter.editRefusal = nil
      var scratchWorkspace = workspace
      scratchWorkspace.editAdapter = scratchAdapter
      scratchWorkspace.permissions.writeSource = true
      let scratch = createEditorVM(scratchWorkspace)
      discard scratch.selectInspectorElement(vm.inspector.selectedElement.val)
      var scope = sskSharedClass
      for kind in SourceScopeChoiceKind:
        if $kind == $scopeName: scope = kind
      let made = scratch.editSharedDesignProperty($property, $value, scope)
      if made.status != pesAccepted or scratch.inspector.pendingSourceEdits.val.len == 0:
        return cstring("refused: " & (if made.diagnostics.len > 0:
          made.diagnostics[0].message else: "no plan"))
      var plan = scratch.inspector.pendingSourceEdits.val[^1]
      plan.historyId = 0
      plan.expectedPriority = dpUnknown
      if sent.len > 0: plan.newValue = $sent
      cstring(vm.chat.addAgentEditProposal(AgentEditProposal(
        title: (if value.len > 0: "Set " else: "Remove ") & $property,
        summary: (if value.len > 0: "Set " else: "Remove ") & $property,
        sourceEdits: @[plan], selectedEditIndexes: @[0],
        validity: aepvCurrent)))
    {.emit: ["window.__isonimShorthandPropose = function (p, s, v, t) { return ", propose, "(p, s, v || '', t || ''); };"].}
    # `window.__isonimShorthandSetSource(text)`: another author rewrites the
    # foundation source while the page runs (a proposal staged before it and
    # accepted after).
    let setSource = proc(text: cstring) =
      foundationSource[] = $text
      exposeDemoSource(DemoFoundationSource, foundationSource[])
    {.emit: ["window.__isonimShorthandSetSource = function (t) { ", setSource, "(t); };"].}

main()
