## The source project's writes run one at a time.
##
## The editor writes to a source project three ways: it saves the binding
## metadata, it commits an inspector edit, and an agent asks for a build.
## None may start while another runs. A metadata save asked meanwhile waits
## for the write in progress and then saves the newest metadata, once,
## however often it was asked; an edit or a build asked meanwhile is
## refused and its caller told why. An inspector history step refused so
## is told what it waits for: the build, the inspector write or the
## metadata save that holds the lane.
##
## Stand-ins: the catalog service answers with a fixed reply, and the
## source transport records each request with its reply callback and
## answers only when the test does. The order of the replies relative to
## the editor's next asks is what is under test, and a real worker cannot
## be made to choose it. Everything between the transport and the
## ViewModel is the production code; the mounted source GUI tests cover
## the real endpoint, worker and transport.
##
## JS only (node): the source browser bridge compiles for the browser.
## A write's reply reaches the next write through a promise, so each step
## awaits the promise callbacks before it checks.

when not defined(js):
  {.error: "The source browser bridge requires JS: compile with nim js.".}

import std/[json, strutils]

import nim_everywhere/async_compat
import isonim/core/[owner, signals]
import isonim/editor
import isonim/editor/[workspace, source_browser, control]

type
  Held = ref object
    ## The requests the transport received, and how to answer each.
    requests: seq[JsonNode]
    replies: seq[proc(data: JsonNode) {.closure.}]

  Scenario = ref object
    name: string
    failures: seq[string]

proc expect(s: Scenario; ok: bool; what: string) =
  if not ok: s.failures.add what

proc report(s: Scenario): bool =
  if s.failures.len == 0:
    echo "  [OK] ", s.name
  else:
    echo "  [FAILED] ", s.name
    for f in s.failures: echo "    Check failed: ", f
  s.failures.len == 0

proc microtaskTurn(): Future[void] =
  newPromise(proc(resolve: proc()) = resolve())

proc settle() {.async.} =
  ## Let the promise callbacks queued so far run, and what they queue.
  for _ in 0 ..< 4:
    drainCallbacks()
    await microtaskTurn()

proc sourceProject(): EditorWorkspace =
  newEditorWorkspace("Project", @[
    StoryGroup(name: "Card", kind: skComponent, items: @[
      StoryItem(group: "Card", name: "Ready", kind: skComponent)])], id = "project",
    permissions = EditorWorkspacePermissions(readSource: true, writeSource: true))

proc catalogReply(): SourceCatalogService =
  let raw = $(%* {"manifest": {"workspace": "project", "fixtures": []},
    "catalog": {"stories": [{"group": "Card", "name": "Compiled", "kind": "component",
      "documentHtml": "<p>Compiled</p>"}]},
    "bindingSidecar": "", "bindingHash": repeat('a', 40)})
  result = proc(): PlatformFuture[cstring] = newCompletedFuture(raw.cstring)

proc attached(): (EditorVM, Held) =
  ## A model on the source project with its first catalog applied, its
  ## transport held.
  let base = sourceProject()
  let vm = createEditorVM(base)
  vm.attachSourceProject(base, catalog = catalogReply())
  drainCallbacks()
  let held = Held()
  vm.controlSourceTransport = proc(request: JsonNode; done: proc(data: JsonNode) {.closure.}) =
    held.requests.add request
    held.replies.add done
  (vm, held)

proc bindColor(vm: EditorVM; property: string) =
  vm.bindPropertyToVariable(PropertyBindingKey(elementId: "action",
    propertyName: property), "color/surface")

proc saveWaitsForABuild(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  var built: seq[bool] = @[]
  vm.controlAsyncCommandAdapter(%* {"command": "build"},
    proc(ok: bool; data: JsonNode) = built.add ok)
  s.expect(held.requests.len == 1 and vm.sourceProjectBuildInFlight,
    "the build is sent")
  vm.bindColor("background-color")
  s.expect(held.requests.len == 1, "the save waits: " & $held.requests.len)
  s.expect(vm.sourceBindingMetadataDirty.val, "unsaved while it waits")
  s.expect(not vm.sourceBindingMetadataSaving, "not saving while it waits")
  s.expect(vm.sourceBindingMetadataSaveAgain, "the save is marked waiting")
  held.replies[0](%* {"ok": false, "diagnostic": "Build failed."})
  await settle()
  s.expect(built == @[false], "the build was answered: " & $built)
  s.expect(held.requests.len == 2 and
    held.requests[1]{"command"}.getStr() == "bindings-save",
    "the save is sent after the build: " & $held.requests.len)
  s.expect(vm.sourceBindingMetadataSaving, "saving")
  s.expect(not vm.sourceBindingMetadataSaveAgain, "no longer waiting once it starts")
  if held.replies.len == 2:
    held.replies[1](%* {"ok": true, "bindingHash": repeat('c', 40)})
  await settle()
  s.expect(held.requests.len == 2, "nothing more is sent")
  s.expect(not vm.sourceBindingMetadataSaving and
    not vm.sourceBindingMetadataDirty.val, "saved")
  s.expect(vm.sourceBindingMetadataHash == repeat('c', 40),
    "the new revision is kept: " & vm.sourceBindingMetadataHash)
  vm.sourceProjectMappingDispose()
  stop()

proc changedDuringASaveIsSavedAfter(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  vm.bindColor("background-color")
  s.expect(held.requests.len == 1, "the first save is sent")
  s.expect(not vm.sourceBindingMetadataSaveAgain,
    "a save on a free lane starts at once, so it is not marked waiting")
  let first = if held.requests.len > 0: held.requests[0]{"bindingSidecar"}.getStr() else: ""
  var answers: seq[bool] = @[]
  vm.bindColor("color")
  vm.sourceBindingMetadataSave(proc(ok: bool; diagnostic: string) = answers.add ok)
  s.expect(held.requests.len == 1, "two more asks wait: " & $held.requests.len)
  s.expect(vm.sourceBindingMetadataSaveAgain, "the next save is marked waiting")
  held.replies[0](%* {"ok": true, "bindingHash": repeat('c', 40)})
  await settle()
  s.expect(held.requests.len == 2, "one more save is sent: " & $held.requests.len)
  if held.requests.len == 2:
    s.expect(held.requests[1]{"bindingSidecar"}.getStr() != first,
      "it carries the newer metadata")
    s.expect(held.requests[1]{"expectedBindingHash"}.getStr() == repeat('c', 40),
      "against the revision the first save made")
  s.expect(vm.sourceBindingMetadataDirty.val, "unsaved until it answers")
  s.expect(not vm.sourceBindingMetadataSaveAgain, "the waiting save has started")
  if held.replies.len == 2:
    held.replies[1](%* {"ok": true, "bindingHash": repeat('d', 40)})
  await settle()
  s.expect(held.requests.len == 2, "nothing more is sent: " & $held.requests.len)
  s.expect(answers == @[true], "the waiting asker is answered once: " & $answers)
  s.expect(not vm.sourceBindingMetadataDirty.val, "saved")
  s.expect(vm.sourceBindingMetadataHash == repeat('d', 40),
    "the newest revision is kept: " & vm.sourceBindingMetadataHash)
  vm.sourceProjectMappingDispose()
  stop()

proc buildRefusedWhileAWriteRuns(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  var outcomes: seq[string] = @[]
  proc build(name: string) =
    vm.controlAsyncCommandAdapter(%* {"command": "build"},
      proc(ok: bool; data: JsonNode) =
        outcomes.add name & ":" & $ok & ":" & data{"diagnostic"}.getStr())
  build("first")
  build("second")
  s.expect(held.requests.len == 1, "one build is sent: " & $held.requests.len)
  s.expect(outcomes == @["second:false:Complete the pending project save before building."],
    "the second is refused at once: " & $outcomes)
  held.replies[0](%* {"ok": false, "diagnostic": "Build failed."})
  await settle()
  s.expect(outcomes.len == 2 and outcomes[1] == "first:false:Build failed.",
    "the first is answered: " & $outcomes)
  s.expect(held.requests.len == 1, "the refused build is not sent later")
  build("third")
  s.expect(held.requests.len == 2 and vm.sourceProjectBuildInFlight,
    "a build asked after the first settled is sent: " & $held.requests.len)
  vm.sourceProjectMappingDispose()
  stop()

proc reattachDropsTheWaitingSave(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  vm.controlAsyncCommandAdapter(%* {"command": "build"},
    proc(ok: bool; data: JsonNode) = discard)
  vm.bindColor("background-color")
  s.expect(held.requests.len == 1 and vm.sourceBindingMetadataSaveAgain,
    "the save waits behind the build")
  # A hot reload attaches the same model again: the earlier attach ends,
  # and the save it kept waiting with it.
  createRoot proc(dispose: proc()) =
    let previous = stop
    stop = proc() =
      dispose()
      previous()
    vm.attachSourceProject(sourceProject(), catalog = catalogReply())
  drainCallbacks()
  s.expect(not vm.sourceBindingMetadataSaveAgain,
    "the re-attach clears the waiting mark")
  held.replies[0](%* {"ok": false, "diagnostic": "Build failed."})
  await settle()
  s.expect(held.requests.len == 1,
    "the dropped save is not sent after the build: " & $held.requests.len)
  vm.sourceProjectMappingDispose()
  stop()

proc undoable(vm: EditorVM) =
  ## A written native edit of the action's width, 120px to 240px, on the
  ## undo stack, with the editable-style mapping that offers it.
  let story = controlStoryId(vm.selectedStory.val)
  vm.sourceProjectMappings.val = %*[{"key": "style.action",
    "elementId": "action", "storyId": story, "file": "stories.nim",
    "values": {"width": "240px"}, "removals": {"width": ""}, "edits": {"width": ""},
    "sourceHash": repeat('0', 40)}]
  proc action(width: string): ElementRef =
    ElementRef(id: "action", tag: "button", properties: @[PropertyInfo(
      name: "width", value: width, origin: poConstant)])
  vm.inspector.undoStack.val = @[CSSPropertyEditTransaction(saved: true,
    beforeElement: action("120px"), afterElement: action("240px"),
    sourceEdit: SourceEditPlan(file: "stories.nim", property: "width",
      oldValue: "120px", newValue: "240px", scope: pesLocal, originDetail: story,
      nativeSourceBefore: "120px", nativeSourceAfter: "240px"))]

proc shown(vm: EditorVM): seq[string] =
  for diagnostic in vm.workspaceEditDiagnostics.val: result.add diagnostic.message

proc refusedUndo(s: Scenario; vm: EditorVM; held: Held; reason: string) =
  ## An undo asked now is refused before any request, stays on the undo
  ## stack, and the workspace says ``reason``.
  let sent = held.requests.len
  s.expect(vm.inspectorSourceHistory(false), "the undo is answered")
  s.expect(held.requests.len == sent, "the refused undo sends nothing: " & $held.requests.len)
  s.expect(vm.inspector.undoStack.val.len == 1 and vm.inspector.redoStack.val.len == 0,
    "the refused undo moves nothing")
  let messages = vm.shown
  s.expect(messages.len > 0 and messages[^1] == reason, "it says why: " & $messages)

proc undoIsSent(s: Scenario; vm: EditorVM; held: Held) =
  let sent = held.requests.len
  s.expect(vm.inspectorSourceHistory(false), "the undo is taken")
  s.expect(held.requests.len == sent + 1 and
    held.requests[^1]{"command"}.getStr() == "inspector-edit",
    "the undo is sent once the lane is free: " & $held.requests.len)

proc stepRefusedWhileABuildRuns(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  vm.undoable()
  vm.controlAsyncCommandAdapter(%* {"command": "build"},
    proc(ok: bool; data: JsonNode) = discard)
  s.expect(held.requests.len == 1, "the build is sent")
  s.refusedUndo(vm, held, "Wait until the project has finished building, then try again.")
  held.replies[0](%* {"ok": false, "diagnostic": "Build failed."})
  await settle()
  s.undoIsSent(vm, held)
  vm.sourceProjectMappingDispose()
  stop()

proc stepRefusedWhileAnInspectorWriteRuns(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  vm.undoable()
  s.undoIsSent(vm, held)
  s.refusedUndo(vm, held, "Wait until the last change is saved, then try again.")
  # Answered in this turn: the write still holds the lane until it settles.
  held.replies[0](%* {"ok": false, "diagnostic": "Authored property changed before this edit."})
  s.expect(vm.shown == @["Authored property changed before this edit."],
    "the worker's refusal is shown once: " & $vm.shown)
  s.refusedUndo(vm, held, "Wait until the last change is saved, then try again.")
  await settle()
  s.undoIsSent(vm, held)
  vm.sourceProjectMappingDispose()
  stop()

proc stepRefusedWhileAMetadataSaveSettles(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  var held: Held
  createRoot proc(dispose: proc()) =
    stop = dispose
    (vm, held) = attached()
  vm.undoable()
  vm.bindColor("background-color")
  s.expect(held.requests.len == 1 and
    held.requests[0]{"command"}.getStr() == "bindings-save", "the save is sent")
  # Saved, answered in this turn: the metadata is clean, but the save holds
  # the lane until it settles.
  held.replies[0](%* {"ok": true, "bindingHash": repeat('c', 40)})
  s.expect(not vm.sourceBindingMetadataDirty.val, "the metadata is saved")
  s.refusedUndo(vm, held, "Wait until your variable changes are saved, then try again.")
  await settle()
  s.undoIsSent(vm, held)
  vm.sourceProjectMappingDispose()
  stop()

{.emit: "process.exitCode = 1;".}

proc main() {.async.} =
  var ok = true
  proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
    let s = Scenario(name: name)
    await body(s)
    if not s.report(): ok = false
  echo "[Suite] Source project writes, one at a time"
  await run("a metadata save asked while a build runs waits for it",
    proc(s: Scenario): Future[void] = saveWaitsForABuild(s))
  await run("metadata changed while a save runs is saved once more, after it",
    proc(s: Scenario): Future[void] = changedDuringASaveIsSavedAfter(s))
  await run("a build asked while another write runs is refused, not queued",
    proc(s: Scenario): Future[void] = buildRefusedWhileAWriteRuns(s))
  await run("a re-attach drops the save the earlier attach kept waiting",
    proc(s: Scenario): Future[void] = reattachDropsTheWaitingSave(s))
  await run("a history step asked while a build runs is refused with the build as the reason",
    proc(s: Scenario): Future[void] = stepRefusedWhileABuildRuns(s))
  await run("a history step asked while an inspector write runs is refused with the write as the reason",
    proc(s: Scenario): Future[void] = stepRefusedWhileAnInspectorWriteRuns(s))
  await run("a history step asked before a metadata save settled is refused with the save as the reason",
    proc(s: Scenario): Future[void] = stepRefusedWhileAMetadataSaveSettles(s))
  if ok:
    {.emit: "process.exitCode = 0;".}

discard main()
