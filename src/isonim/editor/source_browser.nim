## Opt-in thin view over a project's native source/build adapter. No compiler or
## filesystem work runs on the browser thread. Only successful compiled catalogs
## replace preview data; build-start acknowledgement is never completion.
when not defined(js): {.error: "Source browser bridge requires JS".}
import std/[json, options, strutils]
import nim_everywhere/async_compat
from nim_everywhere/platform import parseJsonText
from std/jsffi import JsObject, to
import isonim/core/[signals, computation, owner, batch]
import isonim/services/[async_value, actions, deferred]
import isonim/core/nondet as nondet
import isonim/editor/[viewmodels, workspace, source_catalog, control,
  property_labels, refusal_log]

type SourceCatalogService* = proc(): PlatformFuture[cstring] {.closure.}
  ## Reads the project's compiled catalog: the reply's JSON text; nil when
  ## the page has no source project; a reply with a `diagnostic` when the
  ## connection fails. It does not reject: a failure is a reply.

type
  LaneRun = enum
    ## Which of an attach's runs holds the source project's write lane, so
    ## that a write refused because the lane is busy says what it waits for.
    lrNone
      ## None of this attach's runs: the lane is free, or a run an earlier
      ## attach started still holds it (a hot reload).
    lrBuild           ## a project build asked through the command adapter
    lrInspectorWrite  ## an inspector edit or a history step
    lrMetadataSave    ## a binding metadata save

  SourceWrite = object
    ## An inspector edit or a build, asked on the source project's write
    ## lane: `write` sends it and calls `settled` when its reply has been
    ## applied; `refused` answers an ask made while another write runs or a
    ## metadata save waits. `kind` says which it is while it runs.
    kind: LaneRun
    write: proc(settled: proc()) {.closure.}
    refused: proc() {.closure.}

  MetadataSaved = tuple[ok: bool, diagnostic: string]

proc laneBusyRefusal(running: LaneRun): string =
  ## Why an inspector write asked while ``running`` holds the lane is
  ## refused. A run this attach did not start is not named: an earlier
  ## attach's run may be any of them.
  case running
  of lrBuild: "Wait until the project has finished building, then try again."
  of lrMetadataSave: "Wait until your variable changes are saved, then try again."
  of lrInspectorWrite: "Wait until the last change is saved, then try again."
  of lrNone: "Wait a moment, then try again."

const AmbiguousOwnerDetail = "Ambiguous editable source ownership."

proc refusedAtAct(refusal: Refusal; property: string): string =
  ## The text of a refusal of what the user just did, its detail logged.
  logRefusal(refusal.text, refusal.detail, property = property)
  refusal.text

proc fetchSourceCatalog*(): PlatformFuture[cstring] =
  ## The browser's catalog service: the editor server's catalog endpoint
  ## (404 when the page was not opened on a source project).
  {.emit: [result, """ = fetch('/api/editor/source/catalog',{credentials:'omit'}).then(r=>{
      if(r.status===404) return null; return r.text();
    }).catch(()=>'{"diagnostic":"Source catalog connection failed."}');"""].}

proc previewFrameWindow(id: cstring): JsObject {.importjs: """(function (id) {
    var frames = document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      try {
        var doc = frames[i].contentDocument;
        if (!frames[i].getClientRects().length || !doc) continue;
        if (doc.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]') ||
            doc.getElementById(id)) return frames[i].contentWindow;
      } catch (e) {}
    }
    return null;
  })(#)""".}
  ## The window of the visible preview frame that shows element ``id``, or nil.

proc frameSupports(win: JsObject; prelude: cstring): JsObject {.importjs:
  "(function (w, t) { try { return w.CSS.supports(t); } catch (e) { return null; } })(#, #)".}
  ## `CSS.supports` in ``win``: true, false, or null when it cannot answer.

proc conditionPrelude(condition: string): tuple[kind, prelude: string] =
  ## The at-rule (`media` / `supports`, lower case) and prelude of a
  ## condition as the stylesheet writes it (`@media (min-width: 40rem)`);
  ## an empty kind for anything else.
  let text = condition.strip(trailing = false)
  if not text.startsWith('@'): return
  var i = 1
  while i < text.len and text[i] in {'a'..'z', 'A'..'Z', '-', '_', '0'..'9'}: inc i
  let kind = text[1 ..< i].toLowerAscii()
  if kind notin ["media", "supports"]: return
  (kind, text[i .. ^1].strip())

proc previewAnswers(elementId: string; conditions: JsonNode): JsonNode =
  ## The preview's own answers for a declaration's conditions (the worker's
  ## `conditions`: `@media` / `@supports` preludes as the stylesheet writes
  ## them), from the preview frame that shows ``elementId``: its media
  ## queries through the media seam's targeted read
  ## (`nondet.matchMedia(win, query)`) and `CSS.supports` there, as the
  ## preview runtime decides which rule applies. A condition the frame cannot
  ## answer (or no frame) is left out, and the worker then refuses an edit
  ## it decides, with the reason.
  result = newJObject()
  if conditions == nil or conditions.kind != JArray or conditions.len == 0: return
  let win = previewFrameWindow(elementId.cstring)
  if win == nil: return
  for condition in conditions:
    if condition.kind != JString: continue
    let text = condition.getStr()
    let (kind, prelude) = conditionPrelude(text)
    if kind == "media":
      # A detached or cross-origin frame throws; that condition is left out.
      try: result[text] = %nondet.matchMedia(win, prelude)
      except: discard
    elif kind == "supports":
      let answer = frameSupports(win, prelude.cstring)
      if answer != nil: result[text] = %(answer.to(bool))

proc editCase(mapping: JsonNode; property: string; answers: JsonNode;
    width: int): tuple[value: JsonNode; edit: string] =
  ## The value an edit of ``property`` would replace, and why it would be
  ## refused ("" when it would not), for the preview's ``answers`` and its
  ## ``width``: the worker's case for them (`describeEditableStyles`; a
  ## case's `minWidth .. maxWidth` is the range of preview widths it covers,
  ## `maxWidth` -1 for no bound). Without cases, the declaration's one value
  ## and statement.
  result = (mapping{"values", property}, mapping{"edits", property}.getStr())
  let rows = mapping{"cases", property}
  if rows == nil or rows.kind != JArray: return
  for row in rows:
    var matches = true
    for condition, holds in row{"answers"}:
      if answers{condition} == nil or answers[condition].getBool() != holds.getBool():
        matches = false
        break
    if matches and row{"minWidth"} != nil:
      matches = width >= row["minWidth"].getInt() and
        (row{"maxWidth"}.getInt(-1) < 0 or width <= row["maxWidth"].getInt())
    if matches: return (row{"value"}, row{"edit"}.getStr())
  var names: seq[string] = @[]
  for condition in mapping{"conditions", property}:
    if answers{condition.getStr()} == nil: names.add condition.getStr()
  # No case: no value is shown, since which rule's value renders is not told.
  result.value = %""
  result.edit = if names.len > 0:
      "Which rule decides " & property & " depends on " & names.join(", ") &
        ", which the preview could not answer; edit the stylesheet directly."
    else:
      "Which rule decides " & property & " at this preview width is not described; " &
        "edit the stylesheet directly."

proc attachSourceProject*(vm: EditorVM; base: EditorWorkspace; inspectorEditing = true;
    catalog: SourceCatalogService = nil) =
  ## Native inspector writes are the default. Catalog-only consumers retain
  ## preview edits and native agent commands without claiming source persistence.
  ## An installed native inspector cannot be downgraded during its VM lifetime.
  ## ``catalog`` reads the first catalog (default: `fetchSourceCatalog`).
  if not inspectorEditing and vm.hasAsyncSourceProject:
    raise newException(ValueError, "Native inspector editing is already installed.")
  # Retained models can predate these fields. Check their stable JS slots
  # instead of RTTI, preserving every already-installed transaction's state.
  {.emit: ["""
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceProjectMappings')) """, vm, """.sourceProjectMappings = null;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceProjectMappingDispose')) """, vm, """.sourceProjectMappingDispose = null;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceProjectOperationSerial')) """, vm, """.sourceProjectOperationSerial = 0;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceCatalogReadWithdraw')) """, vm, """.sourceCatalogReadWithdraw = null;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceCatalogMissed')) """, vm, """.sourceCatalogMissed = null;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceProjectBuildInFlight')) """, vm, """.sourceProjectBuildInFlight = false;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceBindingMetadataDirty')) """, vm, """.sourceBindingMetadataDirty = null;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceBindingMetadataHash')) """, vm, """.sourceBindingMetadataHash = [];
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceBindingMetadataSaved')) """, vm, """.sourceBindingMetadataSaved = [];
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceBindingMetadataSaving')) """, vm, """.sourceBindingMetadataSaving = false;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceBindingMetadataSaveAgain')) """, vm, """.sourceBindingMetadataSaveAgain = false;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'sourceWriteLane')) """, vm, """.sourceWriteLane = null;
    if (!Object.prototype.hasOwnProperty.call(""", vm, """, 'inspectorSourceRemovalRefusal')) """, vm, """.inspectorSourceRemovalRefusal = null;
  """].}
  vm.inspector.ensureBindingRevision()
  vm.hasAsyncSourceProject = inspectorEditing
  if vm.sourceProjectMappings == nil:
    vm.sourceProjectMappings = createSignal(newJArray())
  let editableStyles = vm.sourceProjectMappings
  if vm.sourceProjectMappingDispose != nil:
    vm.sourceProjectMappingDispose()
    vm.sourceProjectMappingDispose = nil
    # Ending the earlier attach dropped its waiting save, if it had one.
    vm.sourceBindingMetadataSaveAgain = false
  if inspectorEditing and vm.sourceBindingMetadataDirty == nil:
    vm.sourceBindingMetadataDirty = createSignal(false)
  if vm.sourceWriteLane == nil:
    # The model's own lane, kept by later attaches (a hot reload), so a
    # write still in flight from an earlier attach holds back the next.
    createDetachedRoot proc(dispose: proc()) = vm.sourceWriteLane = newLane()
  # The writes of this attach, created in its root below: they end with it,
  # and a write already running keeps the lane busy until it settles.
  var saves: Action[bool, MetadataSaved]
  var writes: Action[SourceWrite, bool]
  # The run of this attach that holds the lane: set when the run starts and
  # cleared when it settles, which is when the lane is freed (the reply
  # comes first, and the settling on a later turn). Each attach keeps its
  # own: a later attach starts with `lrNone`.
  var laneRun = lrNone
  proc metadataDirty(): bool =
    vm.sourceBindingMetadataDirty != nil and vm.sourceBindingMetadataDirty.val
  # The first catalog read asks for this workspace's catalog until the
  # editor changes the project or its bindings itself, or opens a
  # workspace: from then on the replies of its own writes are newer, and
  # the read's answer, should it still arrive, is not wanted (`none` asks
  # nothing).
  let catalogQuestion = createSignal(some(vm.workspaceId))
  if vm.sourceCatalogMissed == nil:
    vm.sourceCatalogMissed = createSignal(false)
  else:
    vm.sourceCatalogMissed.val = false
  proc withdrawCatalogRead() =
    catalogQuestion.val = none(string)
    # Also once the catalog is in: opening another workspace withdraws the
    # read and then makes the loaded project not ready again.
    vm.sourceCatalogMissed.val = true
  vm.sourceCatalogReadWithdraw = withdrawCatalogRead
  proc bindingFailure(message: string; metadata = false) =
    vm.workspaceEditStage.val = wesFailed
    var diagnostics: seq[WorkspaceEditDiagnostic] = @[]
    if metadata:
      for diagnostic in vm.workspaceEditDiagnostics.val:
        if diagnostic.file != bindingSidecarRelPath: diagnostics.add diagnostic
    diagnostics.add WorkspaceEditDiagnostic(kind: wedWriteFailed, message: message,
      file: if metadata: bindingSidecarRelPath else: "")
    vm.workspaceEditDiagnostics.val = diagnostics
  proc saveMetadata(done: proc(ok: bool; diagnostic: string) {.closure.}) =
    ## Save the live binding metadata. Asked while another write runs, it
    ## waits for it; asked again while waiting, the one waiting save takes
    ## the newest metadata (it collects it when it starts) and answers both.
    batch proc() =
      # Unsaved while it waits; the save clears it if nothing changed.
      vm.sourceBindingMetadataDirty.val = true
      # Waiting until the save starts (`saveNow` clears it): at once when
      # the lane is free, so it stays set only behind a running write. An
      # ended action starts nothing, so nothing waits.
      vm.sourceBindingMetadataSaveAgain = not saves.isDisposed
      let outcome = saves.call(true)
      if done != nil:
        outcome.onComplete(proc(o: Outcome[MetadataSaved]) =
            if o.kind == OutcomeKind.answered: done(o.value.ok, o.value.diagnostic)
            else: done(false, "Your variable changes were not saved."),
          proc(message: string) = done(false, message))
  proc saveNow(settled: proc(ok: bool; diagnostic: string)) =
    vm.sourceBindingMetadataSaveAgain = false
    let metadata = vm.collectWorkspaceBindingMetadata()
    let raw = bindingSidecarJson(metadata.bindings, metadata.history)
    if raw == vm.sourceBindingMetadataSaved:
      vm.sourceBindingMetadataDirty.val = false
      var failures: seq[WorkspaceEditDiagnostic] = @[]
      for diagnostic in vm.workspaceEditDiagnostics.val:
        if diagnostic.file != bindingSidecarRelPath: failures.add diagnostic
      vm.workspaceEditDiagnostics.val = failures
      vm.workspaceEditStage.val = if failures.len > 0: wesFailed
        elif vm.inspector.pendingSourceEdits.val.len > 0: wesDirty else: wesClean
      settled(true, "")
      return
    vm.sourceBindingMetadataDirty.val = true
    if not vm.workspacePermissions.val.writeSource or vm.sourceBindingMetadataHash.len == 0 or vm.controlSourceTransport == nil:
      let diagnostic = if not vm.workspacePermissions.val.writeSource:
        "This project is view-only, so changes cannot be saved."
        elif vm.controlSourceTransport == nil:
          "The editor is not connected right now. Try again in a moment; if it fails again, reload the page."
        elif not vm.sourceAdapterReady.val: vm.sourceNotReadyText()
        # Its catalog came, its metadata did not: that read is not repeated.
        else: "The project is not loaded. Reload the page, then try again."
      bindingFailure(diagnostic, metadata = true)
      settled(false, diagnostic)
      return
    var sourceFailures: seq[WorkspaceEditDiagnostic] = @[]
    for diagnostic in vm.workspaceEditDiagnostics.val:
      if diagnostic.file != bindingSidecarRelPath: sourceFailures.add diagnostic
    vm.sourceBindingMetadataSaving = true
    vm.workspaceEditStage.val = wesApplying
    withdrawCatalogRead()
    inc vm.sourceProjectOperationSerial
    let selected = vm.inspector.selectedElement.val
    let request = %* {"command": "bindings-save",
      "commandId": vm.controlInstanceId & "-bindings-" & $vm.sourceProjectOperationSerial,
      "bindingSidecar": raw, "expectedBindingHash": vm.sourceBindingMetadataHash,
      "storyId": controlStoryId(vm.selectedStory.val), "target": selected.id,
      "viewportWidth": vm.viewport.val.width}
    vm.controlSourceTransport(request, proc(reply: JsonNode) =
      vm.sourceBindingMetadataSaving = false
      if reply{"ok"}.getBool():
        vm.sourceBindingMetadataSaved = raw
        vm.sourceBindingMetadataHash = reply{"bindingHash"}.getStr()
        let latest = vm.collectWorkspaceBindingMetadata()
        vm.sourceBindingMetadataDirty.val = bindingSidecarJson(latest.bindings, latest.history) != raw
        if vm.sourceBindingMetadataDirty.val:
          # Changed while this save ran: the next save takes it.
          saveMetadata(nil)
        else:
          vm.workspaceEditDiagnostics.val = sourceFailures
          vm.workspaceEditStage.val = if sourceFailures.len > 0: wesFailed
            elif vm.inspector.pendingSourceEdits.val.len > 0: wesDirty else: wesClean
      else:
        # Preserve live metadata as pending. Save retries the same guarded
        # consumer; a revision conflict requires reload rather than blind overwrite.
        bindingFailure("Your variable changes were not saved. " & reply{"diagnostic"}.getStr("Write failed."), metadata = true)
      settled(reply{"ok"}.getBool(),
        if not reply{"ok"}.getBool(): reply{"diagnostic"}.getStr("Your variable changes were not saved.") else: ""))
  # An inspector edit or a build asked while another write runs, or while a
  # metadata save waits, is refused (`refused`), never queued behind it.
  proc runWrite(kind: LaneRun; write: proc(settled: proc()) {.closure.}; refused: proc() {.closure.}) =
    discard writes.call(SourceWrite(kind: kind, write: write, refused: refused))
  if inspectorEditing:
    vm.sourceBindingMetadataSave = saveMetadata
    vm.inspector.onBindingsChanged = proc() =
      withdrawCatalogRead()
      saveMetadata(nil)
  proc applyCatalog(reply: JsonNode) =
    let manifest = reply{"manifest"}
    if manifest == nil or manifest{"workspace"}.getStr() != vm.workspaceId:
      raise newException(ValueError, "Source project workspace mismatch.")
    let compiled = sourceCatalogWorkspace(reply["catalog"], manifest, base)
    vm.refreshWorkspaceCatalog(compiled)
    vm.controlSourceFixtures = sourceFixtures(manifest)
    if reply{"editableStyles"} != nil: editableStyles.val = reply["editableStyles"]
    vm.sourceAdapterReady.val = true
  proc receiveInitial(raw: cstring)
  let readCatalog = if catalog != nil: catalog else: SourceCatalogService(fetchSourceCatalog)
  # Detached: the first catalog read and, with inspector editing, the
  # mapping live as long as the installed source project
  # (`sourceProjectMappingDispose`), not as long as the caller's owner. A
  # later attach ends them, so the read of a replaced attach writes nothing.
  createDetachedRoot proc(dispose: proc()) =
    vm.sourceProjectMappingDispose = dispose
    # A save's argument carries nothing: it collects the metadata when it
    # starts, so the one that waits saves the newest.
    saves = createAction(
      proc(unused: bool): PlatformFuture[MetadataSaved] =
        let saved = newDeferred[MetadataSaved]("bindings-save")
        laneRun = lrMetadataSave
        saveNow(proc(ok: bool; diagnostic: string) = saved.resolve((ok, diagnostic)))
        saved.future,
      lane = vm.sourceWriteLane, whenBusy = WhenBusy.coalesce,
      # A save is never refused; a dropped one never started.
      onSettled = proc(unused: bool; outcome: Outcome[MetadataSaved]) = laneRun = lrNone)
    writes = createAction(
      proc(write: SourceWrite): PlatformFuture[bool] =
        let settled = newDeferred[bool]("source write")
        laneRun = write.kind
        write.write(proc() = settled.resolve(true))
        settled.future,
      lane = vm.sourceWriteLane, whenBusy = WhenBusy.refuse,
      onSettled = proc(write: SourceWrite; outcome: Outcome[bool]) =
        # A refused ask never held the lane: the run that does still runs.
        if outcome.kind == OutcomeKind.refused: write.refused()
        else: laneRun = lrNone)
    discard createAsync(proc(): Option[string] = catalogQuestion.val,
      proc(workspace: Option[string]): PlatformFuture[cstring] = readCatalog(),
      onDone = proc(workspace: Option[string]; raw: cstring) =
        if raw.isNil: vm.sourceCatalogMissed.val = true
        else: receiveInitial(raw),
      onSettled = proc(workspace: Option[string]; outcome: Outcome[cstring]) =
        if outcome.kind == OutcomeKind.failed: vm.sourceCatalogMissed.val = true)
    if inspectorEditing:
      # Bumped shortly after the preview changes width, so the conditions a
      # declaration depends on are asked again once the frame has its size.
      let answersTick = createSignal(0)
      var answeredWidth = -1
      createRenderEffect proc() =
        let element = vm.inspector.selectedElement.val
        let storyId = controlStoryId(vm.selectedStory.val)
        discard answersTick.val
        let width = vm.viewport.val.width
        if width != answeredWidth:
          answeredWidth = width
          # The timer seam: the re-ask is a later dispatch slot.
          discard nondet.scheduleAt(300, proc() = answersTick.val = answersTick.val + 1)
        var selected = element
        var changed = false
        # Offered and stated only while a current mapping offers the property
        # for this element and story; cleared when it no longer does (another
        # story, a refreshed catalog without it, an inline owner).
        var offered: seq[string]
        # One read: each read of a signal in an effect is another observer.
        let mappings = editableStyles.val
        for mapping in mappings:
          if mapping{"elementId"}.getStr() != element.id or mapping{"storyId"}.getStr() != storyId: continue
          for property in selected.properties:
            if property.origin != poSetStyle and mapping{"values", property.name} != nil and
                property.name notin offered:
              offered.add property.name
        for property in selected.properties.mitems:
          let isOffered = property.name in offered
          if property.nativeSourceOffered != isOffered:
            property.nativeSourceOffered = isOffered
            changed = true
          if not isOffered and property.withoutNativeStatements() != property:
            property = property.withoutNativeStatements()
            changed = true
        for mapping in mappings:
          if mapping{"elementId"}.getStr() != element.id or mapping{"storyId"}.getStr() != storyId: continue
          for property in selected.properties.mitems:
            # This native capability owns const CSS declarations, never the
            # winning inline/DSL setStyle value reported by real provenance.
            # A matching lower stylesheet declaration is not its source owner.
            if property.origin == poSetStyle: continue
            if mapping{"values", property.name} == nil: continue
            # The case the preview's answers select, when which rule an edit
            # writes depends on the stylesheet's conditions.
            let chosen = mapping.editCase(property.name,
              previewAnswers(element.id, mapping{"conditions", property.name}), width)
            let authored = chosen.value.getStr()
            let token = mapping{"scope"}.getStr() == "semantic-token"
            let shared = token or mapping{"scope"}.getStr() == "shared-class"
            if shared and (property.schemaKey != mapping{"key"}.getStr() or
                property.sharedCount != mapping{"sharedCount"}.getInt()):
              property.nativeSourceShared = true
              property.nativeSourceToken = token
              property.tokenName = if token: mapping{"tokenName"}.getStr() else: ""
              property.schemaKey = mapping{"key"}.getStr()
              property.sourceFile = mapping{"file"}.getStr()
              property.origin = if token: poThemeToken else: poConstant
              property.originDetail = if token: "Shared token " & property.tokenName else: "Shared rule " & mapping{"selector"}.getStr()
              property.sharedCount = mapping{"sharedCount"}.getInt()
              property.directStyleAllowed = false
              changed = true
            if property.authoredValue != authored or property.authoredFromCapture:
              property.authoredValue = authored
              property.authoredFromCapture = false
              changed = true
            # Which declaration decides it in its rule: the side's own, or a
            # later shorthand (the producer reads declaration order). A
            # shorthand edit moves exactly the sides it owns (`withShorthandSides`).
            let owner = nativeSideOwner(mapping, property.name)
            if property.sourceOwner != owner:
              property.sourceOwner = owner
              changed = true
            # For a simple shorthand, the sides it decides in the rule its
            # edit writes, as the writer states them (`decides`).
            let decides = mapping{"decides", property.name}
            let sidesStated = decides != nil and decides.kind == JArray
            var sides: seq[string] = @[]
            if sidesStated:
              for side in decides: sides.add side.getStr()
            if property.nativeShorthandSidesStated != sidesStated or
                property.nativeShorthandSides != sides:
              property.nativeShorthandSidesStated = sidesStated
              property.nativeShorthandSides = sides
              changed = true
            # The worker's removal statement for this declaration rides on the
            # property, as its authored value does, so Reset and Fill Delete
            # read it with the selection and never subscribe to the mappings.
            let statement = mapping{"removals", property.name}
            let stated = statement != nil and statement.kind == JString
            let refusal = if stated: statement.getStr() else: ""
            if property.nativeRemovalStated != stated or property.nativeRemovalRefusal != refusal:
              property.nativeRemovalStated = stated
              property.nativeRemovalRefusal = refusal
              changed = true
            # Likewise its statement against any edit (a declaration shared
            # by a selector list): the row shows it as its read-only reason.
            let editRefusal = chosen.edit
            if property.nativeEditRefusal != editRefusal:
              property.nativeEditRefusal = editRefusal
              changed = true
        if changed: vm.inspector.selectedElement.val = selected

  proc transactNow(element: ElementRef; property, value, storyId, schemaKey: string;
      done: proc(ok: bool; refusal: Refusal; sourceBefore, sourceAfter: string; unchanged: bool;
        edit: JsonNode) {.closure.}; restoreLiteral: string; restoreWrite: JsonNode;
      expectedPriority: DeclarationPriority; expectedWritten: Option[string]) =
    if not vm.workspacePermissions.val.writeSource:
      done(false, refused("This project is view-only, so changes cannot be saved."), "", "", false, nil)
      return
    if vm.controlSourceTransport == nil:
      done(false, refused("The editor is not connected right now. Try again in a moment; if it fails again, reload the page."), "", "", false, nil)
      return
    # An undo may be of an element that is not the selected one.
    let cannotChange =
      if element.id == vm.inspector.selectedElement.val.id: cannotChangeText(property)
      else: cannotChangeHereText(property)
    var mappingKey, sourceHash: string
    var expected: JsonNode
    var answers = newJObject()
    if restoreWrite != nil:
      # Undo of a removal: the entry may be gone with its only declaration,
      # so it is named by the key the removal was written through. The
      # worker checks the restoration against the project, not this mapping.
      for entry in editableStyles.val:
        if entry{"file"}.getStr() == restoreWrite{"file"}.getStr():
          sourceHash = entry{"sourceHash"}.getStr()
      if schemaKey.len == 0 or sourceHash.len == 0:
        done(false, refused("Undo refused: the removed declaration's source is no longer offered for editing. No source was changed."), "", "", false, nil)
        return
      mappingKey = schemaKey
      expected = %""
    else:
      var mapping: JsonNode
      for entry in editableStyles.val:
        if entry{"elementId"}.getStr() == element.id and entry{"storyId"}.getStr() == storyId and
            (schemaKey.len == 0 or entry{"key"}.getStr() == schemaKey) and entry{"values", property} != nil:
          if mapping != nil:
            done(false, refused(cannotChange,
              AmbiguousOwnerDetail), "", "", false, nil)
            return
          mapping = entry
      if mapping == nil or mapping{"values", property} == nil:
        done(false, refused(cannotChange,
          noDeclarationDetail(property)), "", "", false, nil)
        return
      mappingKey = mapping{"key"}.getStr()
      sourceHash = mapping{"sourceHash"}.getStr()
      # Asked again now: the edit is written for the preview as it is.
      answers = previewAnswers(element.id, mapping{"conditions", property})
      # An undo or redo expects the value its own edit wrote (or found), not
      # whatever the mapping shows now: a value another author wrote since,
      # which a catalog refresh shows, is then refused by the worker with
      # nothing written, instead of being overwritten (editor spec "Saving":
      # an undo restores what its write replaced; a change made after the
      # edit is refused by the write).
      expected =
        if expectedWritten.isSome: %expectedWritten.get
        else: mapping.editCase(property, answers, vm.viewport.val.width).value
    vm.sourceProjectBuildInFlight = true
    withdrawCatalogRead()
    inc vm.sourceProjectOperationSerial
    vm.workspaceEditStage.val = wesCompiling
    let request = %* {"command": "inspector-edit",
      "commandId": vm.controlInstanceId & "-inspector-" & $vm.sourceProjectOperationSerial,
      "storyId": storyId, "target": element.id, "schemaKey": mappingKey,
      "property": property, "value": value, "expectedValue": expected,
      "expectedSourceHash": sourceHash,
      "viewportWidth": vm.viewport.val.width}
    if answers.len > 0: request["conditions"] = answers
    if restoreLiteral.len > 0: request["sourceValue"] = %restoreLiteral
    if restoreWrite != nil: request["restoreWrite"] = restoreWrite
    # An undo or redo expects the priority its edit's write reported
    # (`reportedPriority`); the worker refuses one that appeared or
    # disappeared since (editor spec "Saving"). A commit sends none: it is
    # made against the mapping it sends the source hash of, and the worker
    # refuses any change to the file since that mapping.
    elif expectedPriority != dpUnknown:
      request["expectedPriority"] =
        %(if expectedPriority == dpImportant: "important" else: "normal")
    vm.controlSourceTransport(request, proc(reply: JsonNode) =
      vm.sourceProjectBuildInFlight = false
      if reply{"ok"}.getBool():
        try:
          let unchanged = reply{"sourceEdit", "unchanged"}.getBool()
          if not unchanged: applyCatalog(reply)
          vm.workspaceEditStage.val = wesClean
          vm.workspaceEditDiagnostics.val = @[]
          done(true, Refusal(), reply{"sourceEdit", "before"}.getStr(), reply{"sourceEdit", "after"}.getStr(), unchanged,
            reply{"sourceEdit"})
        except CatchableError as error:
          vm.workspaceEditStage.val = wesFailed
          done(false, refused("Source catalog could not be applied: " & error.msg), "", "", false, nil)
      else:
        let diagnostic = reply{"diagnostic"}.getStr("Source edit failed.")
        vm.workspaceEditStage.val = wesFailed
        vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(kind: wedCompileFailed, message: diagnostic)]
        done(false, refused(diagnostic), "", "", false, nil))

  proc transact(element: ElementRef; property, value, storyId, schemaKey: string;
      done: proc(ok: bool; refusal: Refusal; sourceBefore, sourceAfter: string; unchanged: bool;
        edit: JsonNode) {.closure.}; restoreLiteral = ""; restoreWrite: JsonNode = nil;
      expectedPriority = dpUnknown; expectedWritten = none(string)) =
    if metadataDirty():
      done(false, refused("Save your variable changes first, then try again."), "", "", false, nil)
      return
    runWrite(lrInspectorWrite, proc(settled: proc()) =
      transactNow(element, property, value, storyId, schemaKey,
        proc(ok: bool; refusal: Refusal; sourceBefore, sourceAfter: string; unchanged: bool; edit: JsonNode) =
          settled()
          done(ok, refusal, sourceBefore, sourceAfter, unchanged, edit),
        restoreLiteral, restoreWrite, expectedPriority, expectedWritten),
      # Read when refused: the reason names the run that holds the lane.
      proc() = done(false, refused(laneBusyRefusal(laneRun)), "", "", false, nil))

  proc reportedPriority(edit: JsonNode): DeclarationPriority =
    ## The priority of the declaration the worker's write matched
    ## (`sourceEdit.priority`), or `dpUnknown` when it does not say.
    let said = if edit == nil: "" else: edit{"priority"}.getStr()
    if said == "important": dpImportant
    elif said == "normal": dpNormal
    else: dpUnknown

  proc nativeReceipt(edit: JsonNode): SourceWriteReceipt =
    ## A removal's line receipt as the worker returned it (no file content:
    ## the worker that restores it reads the file and compares hashes).
    let receipt = if edit == nil: nil else: edit{"receipt"}
    if receipt == nil or receipt.kind != JObject: return SourceWriteReceipt()
    SourceWriteReceipt(recorded: true, file: receipt{"file"}.getStr(),
      offset: receipt{"offset"}.getInt(), before: receipt{"before"}.getStr(),
      after: receipt{"after"}.getStr(), uniqueWhenWritten: receipt{"unique"}.getBool(),
      afterHash: receipt{"afterHash"}.getStr())

  proc receiptJson(receipt: SourceWriteReceipt): JsonNode =
    %* {"file": receipt.file, "offset": receipt.offset, "before": receipt.before,
      "after": receipt.after, "unique": receipt.uniqueWhenWritten, "afterHash": receipt.afterHash}

  proc ownMapping(element: ElementRef; property, storyId: string): tuple[entry: JsonNode, refusal: Refusal] =
    ## The one editable declaration that owns `property` on `element`.
    for entry in editableStyles.val:
      if entry{"elementId"}.getStr() == element.id and entry{"storyId"}.getStr() == storyId and
          entry{"values", property} != nil:
        if result.entry != nil: return (nil,
          refused(cannotChangeText(property), AmbiguousOwnerDetail))
        result.entry = entry
    if result.entry == nil:
      result.refusal = refused(cannotChangeText(property), noDeclarationDetail(property))

  if inspectorEditing:
    proc ownershipRefusal(element: ElementRef; property: string; scope: SourceScopeChoiceKind): Refusal =
      for currentProperty in vm.inspector.selectedElement.val.properties:
        if currentProperty.name == property and currentProperty.origin == poSetStyle:
          return refused(cannotChangeText(property),
            InlineDeclarationDetail)
      var shared = false
      var token = false
      for candidate in element.properties:
        if candidate.name == property:
          shared = candidate.nativeSourceShared
          token = candidate.nativeSourceToken
      if element.id != vm.inspector.selectedElement.val.id:
        return refused("The selection has changed. Select the element again, then try again.")
      let own = if not shared: sskLocalInstance
                elif token: sskSemanticToken
                else: sskSharedClass
      if scope != own:
        return refused(
          (if scope == sskLocalInstance: sharedValueText(token)
           else: cannotChangeHereText(property)),
          "The change was asked for the scope " & scope.sourceScopeChoiceLabel() &
            "; the declaration's scope is " & own.sourceScopeChoiceLabel() & ".")

    proc removalRefusal(element: ElementRef; property: string;
        scope: SourceScopeChoiceKind): Refusal =
      ## The worker's statement for the one declaration that owns `property`
      ## (editor spec "Universal Patterns"), from the editable-style metadata
      ## it refreshes after every write. Reads no file.
      result = ownershipRefusal(element, property, scope)
      if result.len > 0: return
      # Ownership is asked of the mappings untracked: a control that shows
      # this reactively follows the selection, which hydration refreshes
      # whenever the mappings change.
      let storyId = controlStoryId(vm.selectedStory.val)
      let owned = untrack(proc(): tuple[entry: JsonNode, refusal: Refusal] =
        ownMapping(element, property, storyId))
      if owned.entry == nil: return owned.refusal
      for candidate in vm.inspector.selectedElement.val.properties:
        if candidate.name == property and candidate.nativeRemovalStated:
          return refused(candidate.nativeRemovalRefusal)
      result = refused(cannotRemoveHereText(property),
        "This source entry does not state whether its writer can remove " & property & ".")

    vm.inspectorSourceRemovalRefusal = proc(element: ElementRef; property: string;
        scope: SourceScopeChoiceKind): string =
      ## What Reset shows and asks before it acts. Logs nothing.
      removalRefusal(element, property, scope).text

    vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
        scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
      let ownership = ownershipRefusal(element, property, scope)
      if ownership.len > 0:
        done(false, refusedAtAct(ownership, property))
        return
      # A declaration the worker states it cannot change for this element
      # alone is refused here, at the act and before any request.
      for candidate in vm.inspector.selectedElement.val.properties:
        if candidate.name == property and candidate.nativeEditRefusal.len > 0:
          done(false, candidate.nativeEditRefusal)
          return
      # Reset and Fill Delete commit an empty value: remove the declaration.
      # Refused here, at the act and before any request, where the entry
      # states that its writer cannot remove it (editor spec "Saving").
      let removal = value.strip().len == 0
      # A shorthand whose every side its rule declares after it moves no
      # side: the write would change nothing that renders, so it is refused
      # here, at the act, as the reverse case is (editor spec "Visual box
      # model": a shorthand edit moves the sides the shorthand decides).
      if not removal:
        let overridden = vm.inspector.selectedElement.val.nativeShorthandOverridden(property)
        if overridden.len > 0:
          done(false, overridden)
          return
      var removalKey = ""
      if removal:
        let refusal = removalRefusal(element, property, scope)
        if refusal.len > 0:
          done(false, refusedAtAct(refusal, property))
          return
        removalKey = ownMapping(element, property, controlStoryId(vm.selectedStory.val)).entry{"key"}.getStr()
      var shared = false
      for candidate in element.properties:
        if candidate.name == property: shared = candidate.nativeSourceShared
      let prepared = vm.inspector.preparePropertyEdit(PropertyEditRequest(
        property: property, newValue: value, scope: if shared: pesShared else: pesLocal, origin: peoInspector, kind: pekCss))
      if prepared.outcome.status != pesAccepted:
        let why =
          if prepared.outcome.diagnostics.len > 0: prepared.outcome.diagnostics[0]
          else: PropertyEditDiagnostic(message: cannotChangeText(property),
            detail: "Property edit rejected.")
        done(false, refusedAtAct(refused(why.message, why.detail), property))
        return
      let storyId = controlStoryId(vm.selectedStory.val)
      var authoredBefore = prepared.outcome.sourceEdit.oldValue
      for mapping in editableStyles.val:
        if mapping{"elementId"}.getStr() == element.id and mapping{"storyId"}.getStr() == storyId and mapping{"values", property} != nil:
          authoredBefore = mapping.editCase(property,
            previewAnswers(element.id, mapping{"conditions", property}),
            vm.viewport.val.width).value.getStr()
      transact(element, property, prepared.outcome.sourceEdit.newValue, storyId, removalKey,
        proc(ok: bool; refusal: Refusal; sourceBefore, sourceAfter: string; unchanged: bool; edit: JsonNode) =
          if ok and not unchanged:
            var confirmed = prepared
            confirmed.transaction.sourceEdit.originDetail = storyId
            confirmed.transaction.sourceEdit.oldValue = authoredBefore
            confirmed.transaction.sourceEdit.nativeSourceBefore = sourceBefore
            confirmed.transaction.sourceEdit.nativeSourceAfter = sourceAfter
            confirmed.transaction.sourceEdit.expectedPriority = reportedPriority(edit)
            if removal:
              # Undo puts back exactly the removed line through this receipt.
              confirmed.transaction.sourceEdit.planKind = cspPropertyRemoval
              confirmed.transaction.sourceEdit.nativeSchemaKey = removalKey
              confirmed.transaction.lastWrite = nativeReceipt(edit)
            # The refreshed catalog owns selected properties/authoring metadata.
            # A prior snapshot must never replace another story with the same ID.
            vm.inspector.acceptPreparedPropertyEdit(confirmed, saved = true, applySelection = false)
            vm.chat.accumulatedEdits.update proc(previous: seq[EditRecord]): seq[EditRecord] =
              result = previous
              result.add confirmed.outcome.record
          done(ok, refusedAtAct(refusal, property)))

    vm.inspectorSourceDetach = proc(key: PropertyBindingKey; value: string) =
      let element = vm.inspector.selectedElement.val
      let story = controlStoryId(vm.selectedStory.val)
      let revision = vm.inspector.bindingRevision
      let binding = vm.propertyBindingFor(key)
      if key.elementId != element.id or binding.isNone or value.len == 0:
        bindingFailure("The linked value is unavailable or the selected target changed; binding retained.")
        return
      if vm.sourceBindingMetadataDirty.val or vm.sourceBindingMetadataSaving:
        bindingFailure("Save your variable changes first, then try again.")
        return
      let token = binding.get.variableKey
      vm.inspectorSourceCommit(element, key.propertyName, value, sskLocalInstance,
        proc(ok: bool; diagnostic: string) =
          if not ok:
            bindingFailure("Unlink was not saved; binding retained: " & diagnostic)
            return
          let current = vm.propertyBindingFor(key)
          if revision != vm.inspector.bindingRevision or key.elementId != vm.inspector.selectedElement.val.id or
              story != controlStoryId(vm.selectedStory.val) or current.isNone or current.get.variableKey != token:
            bindingFailure("Source literal was saved, but the binding target changed; current binding retained.")
            return
          vm.detachPropertyBinding(key, value, sourceConfirmed = true))

    vm.inspectorSourceHistory = proc(redo: bool): bool =
      let stack = if redo: vm.inspector.redoStack.val else: vm.inspector.undoStack.val
      if stack.len == 0: return false
      let transaction = stack[^1]
      if not transaction.saved: return false
      let storyId = transaction.sourceEdit.originDetail
      if storyId != controlStoryId(vm.selectedStory.val):
        vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(kind: wedSourceConflict,
          message: "Open the edited story before undoing its source change.")]
        return true
      let element = if redo: transaction.afterElement else: transaction.beforeElement
      discard vm.selectInspectorElementById(element.id)
      let value = if redo: transaction.sourceEdit.newValue else: transaction.sourceEdit.oldValue
      let removal = transaction.sourceEdit.planKind == cspPropertyRemoval and
        transaction.sourceEdit.nativeSchemaKey.len > 0
      if removal and not redo and not transaction.lastWrite.recorded:
        vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(kind: wedSourceConflict,
          message: "Undo refused: no record of the source lines this removal wrote. No source was changed.")]
        return true
      # Undo of a removal restores the removed line through its receipt; redo
      # is the same single-match removal again, with a fresh receipt.
      transact(element, transaction.sourceEdit.property, value, storyId,
        (if removal: transaction.sourceEdit.nativeSchemaKey else: ""),
        proc(ok: bool; refusal: Refusal; sourceBefore, sourceAfter: string; unchanged: bool; edit: JsonNode) =
          if not ok:
            # The step did not happen, so the history stays where it is,
            # and the editor says why, as for the refusals above: a step
            # refused before any request (a write still holds the lane,
            # unsaved binding metadata, no connection) records nothing
            # otherwise. A refusal the worker answered is already recorded
            # by `transactNow`, and is not recorded twice.
            let shown = vm.workspaceEditDiagnostics.val
            discard refusedAtAct(refusal, transaction.sourceEdit.property)
            if shown.len == 0 or shown[^1].message != refusal.text:
              vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(kind: wedSourceConflict,
                message: refusal.text, detail: refusal.detail)]
            return
          var moved = transaction
          if removal and redo: moved.lastWrite = nativeReceipt(edit)
          let reported = reportedPriority(edit)
          if reported != dpUnknown: moved.sourceEdit.expectedPriority = reported
          if redo:
            vm.inspector.redoStack.val = stack[0 ..< stack.len - 1]
            vm.inspector.undoStack.update proc(previous: seq[CSSPropertyEditTransaction]): seq[CSSPropertyEditTransaction] =
              result = previous
              result.add moved
          else:
            vm.inspector.undoStack.val = stack[0 ..< stack.len - 1]
            vm.inspector.redoStack.update proc(previous: seq[CSSPropertyEditTransaction]): seq[CSSPropertyEditTransaction] =
              result = previous
              result.add moved
          # Catalog hydration owns current selection, including cross-story IDs.
          discard,
        restoreLiteral = (if removal: "" elif redo: transaction.sourceEdit.nativeSourceAfter else: transaction.sourceEdit.nativeSourceBefore),
        restoreWrite = (if removal and not redo: receiptJson(transaction.lastWrite) else: nil),
        expectedPriority = transaction.sourceEdit.expectedPriority,
        # Undo expects the value the edit wrote; redo the value it replaced,
        # which the undo put back. Field values, as the mapping shows them
        # (`values`), not the declaration text (`nativeSource*`), which for
        # one side of a shorthand is the whole shorthand. An undone removal
        # is restored through its receipt and expects nothing.
        expectedWritten = (if removal and not redo: none(string)
          elif redo: some(transaction.sourceEdit.oldValue)
          else: some(transaction.sourceEdit.newValue)))
      true

  proc receiveInitial(raw: cstring) =
    try:
      # `parseJson` lets the browser's own error escape the handler below.
      let reply = parseJsonText($raw)
      if reply{"diagnostic"} != nil: raise newException(ValueError, reply["diagnostic"].getStr())
      applyCatalog(reply)
      if inspectorEditing:
        let raw = reply{"bindingSidecar"}.getStr()
        let incomingHash = reply{"bindingHash"}.getStr()
        if incomingHash.len != 40: raise newException(ValueError, "Binding metadata revision unavailable.")
        if not vm.sourceBindingMetadataDirty.val and not vm.sourceBindingMetadataSaving:
          vm.sourceBindingMetadataHash = incomingHash
          var hydrated = base
          hydrated.loadBindingSidecar(raw)
          vm.rehydratePropertyBindings(hydrated.variableBindings, hydrated.variableBindingHistory)
          let metadata = vm.collectWorkspaceBindingMetadata()
          vm.sourceBindingMetadataSaved = bindingSidecarJson(metadata.bindings, metadata.history)
      proc buildNow(request: JsonNode; done: proc(ok: bool; data: JsonNode) {.closure.}) =
        if vm.controlSourceTransport == nil:
          done(false, %* {"diagnostic": "Source transport unavailable."})
          return
        vm.sourceProjectBuildInFlight = true
        vm.workspaceEditStage.val = wesCompiling
        vm.controlSourceTransport(request, proc(data: JsonNode) =
          vm.sourceProjectBuildInFlight = false
          if data{"ok"}.getBool():
            try:
              applyCatalog(data)
              vm.workspaceEditStage.val = wesClean
              vm.workspaceEditDiagnostics.val = @[]
              # The full catalog stays in the applied preview workspace. Public
              # operation completion describes the build, without copying every
              # compiled document into the agent's tool response.
              done(true, %* {"ok": true, "storyId": data{"storyId"}.getStr(),
                "compiledStoryCount": data["catalog"]["stories"].len})
            except CatchableError as error:
              vm.workspaceEditStage.val = wesFailed
              done(false, %* {"diagnostic": error.msg})
          else:
            vm.workspaceEditStage.val = wesFailed
            vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(kind: wedCompileFailed,
              message: data{"diagnostic"}.getStr("Project build failed."))]
            done(false, data))
      vm.controlAsyncCommandAdapter = proc(request: JsonNode; done: proc(ok: bool; data: JsonNode) {.closure.}) =
        let busy = proc() = done(false, %* {"diagnostic": "Complete the pending project save before building."})
        if metadataDirty():
          busy()
          return
        runWrite(lrBuild, proc(settled: proc()) =
          buildNow(request, proc(ok: bool; data: JsonNode) =
            settled()
            done(ok, data)),
          busy)
    except CatchableError as error:
      vm.sourceCatalogMissed.val = true
      vm.workspaceEditStage.val = wesFailed
      vm.workspaceEditDiagnostics.val = @[WorkspaceEditDiagnostic(kind: wedMissingAdapter,
        message: "Source project unavailable: " & error.msg)]
