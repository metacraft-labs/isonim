## What a native-inspector composition sends its source worker for a commit,
## an undo and a redo (strict Node JS; `source_browser` is browser-only).
##
## Editor spec "Saving": an undo restores what its write replaced, a redo
## what it restores, and a change someone else made after the edit was staged --
## another value, an `!important` that appeared or disappeared -- is refused
## by the write. The worker refuses a request whose expected value or
## priority the file no longer holds (tests/test_editor_inspector_source.py,
## against the real worker); this suite checks that the editor asks it the
## right question: an undo expects the value its edit wrote and the priority
## the worker reported, a redo the value the edit replaced, and the priority
## a write reports is recorded on the edit.
##
## Mock justification: `controlSourceTransport` is replaced by a recording
## callback that answers as the native worker answers (`ok`, `sourceEdit`
## with `before`/`after`/`unchanged`/`priority`, and for a commit a catalog
## and manifest). It stands for the authenticated HTTP bridge and the native
## worker, a separate process that `attachSourceProject` does not own; the
## request it receives is exactly what the bridge would forward, and the
## worker's handling of that request is tested for real in
## tests/test_editor_inspector_source.py. The editable-style mapping is
## published as the worker's catalog read publishes it
## (`sourceProjectMappings`). Everything else -- EditorVM, the inspector
## histories, `attachSourceProject`'s commit, undo and redo -- is the
## production code. The browser end to end (real worker, real files, real
## refresh) is tests/test_editor_inspector_source_gui.mjs.
##
## The last suite asks history steps one after another. Every source write
## runs on the source project's write lane, which a write frees only once its
## settling has run, on a later turn than its reply: those scenarios await
## the promise callbacks (`settle`) between steps, and check what a step asked
## before that is told. For the held-reply scenario the recorder keeps the
## reply until the scenario gives it, which a real worker cannot be made to
## do on cue.

when not defined(js):
  {.error: "Compile with `nim js -d:nodejs`".}

import std/[json, options, strutils, unittest]

import nim_everywhere/async_compat
import isonim/core/[owner, signals]
import isonim/editor
import isonim/editor/source_browser
import isonim/editor/control
import isonim/editor/views/widgets/[advanced_controls, property_commit]

const Story = StoryRef(group: "Card", name: "default ready",
  kind: skComponent, index: 0)

proc workspace(): EditorWorkspace =
  newEditorWorkspace(title = "Native history requests",
    storyGroups = @[StoryGroup(name: "Card", kind: skComponent,
      expanded: true, items: @[StoryItem(name: "default ready",
        kind: skComponent, group: "Card")])],
    initialStory = some(Story),
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: true))

proc actionElement(width: string): ElementRef =
  ElementRef(id: "action", tag: "button", sourceFile: "stories.nim",
    sourceLine: 1, properties: @[PropertyInfo(name: "width", value: width,
      origin: poConstant, sourceFile: "stories.nim", sourceLine: 1,
      directStyleAllowed: true)])

type Recorder = ref object
  requests: seq[JsonNode]
  reply: JsonNode
  hold: bool
    ## Keep each reply callback in `waiting` instead of answering at once.
  waiting: seq[proc(data: JsonNode) {.closure.}]

proc nativeVm(recorder: Recorder; mappingWidth: string): EditorVM =
  let base = workspace()
  result = createEditorVM(base)
  let vm = result
  vm.attachSourceProject(base)
  vm.controlSourceTransport = proc(request: JsonNode;
      done: proc(data: JsonNode) {.closure.}) =
    recorder.requests.add request.copy()
    if recorder.hold: recorder.waiting.add done
    else: done(recorder.reply)
  vm.sourceProjectMappings.val = %*[{"key": "style.action",
    "elementId": "action", "storyId": controlStoryId(vm.selectedStory.val),
    "file": "stories.nim", "values": {"width": mappingWidth},
    "removals": {"width": ""}, "edits": {"width": ""},
    "sourceHash": "0123456789012345678901234567890123456789"}]
  vm.inspector.selectedElement.val = actionElement(mappingWidth)

proc written(vm: EditorVM; before, after: string;
    priority: DeclarationPriority): CSSPropertyEditTransaction =
  ## A native value edit of the action's width from ``before`` to
  ## ``after``, written, with the priority its write reported.
  CSSPropertyEditTransaction(saved: true,
    beforeElement: actionElement(before), afterElement: actionElement(after),
    sourceEdit: SourceEditPlan(file: "stories.nim", property: "width",
      oldValue: before, newValue: after, scope: pesLocal,
      originDetail: controlStoryId(vm.selectedStory.val),
      nativeSourceBefore: before, nativeSourceAfter: after,
      expectedPriority: priority))

proc unchangedReply(before, after, priority: string): JsonNode =
  %*{"ok": true, "sourceEdit": {"before": before, "after": after,
    "unchanged": true, "priority": priority}}

suite "A native undo or redo asks the worker about the value its edit wrote":
  test "an undo expects the value the edit wrote, not the one the refreshed mapping shows":
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("240px", "120px", "normal"))
      # Another author wrote 300px after the edit; a refresh shows it.
      let vm = nativeVm(recorder, "300px")
      vm.inspector.undoStack.val = @[vm.written("120px", "240px", dpNormal)]
      check vm.inspectorSourceHistory(false)
      check recorder.requests.len == 1
      let request = recorder.requests[0]
      check request["value"].getStr() == "120px"
      check request["expectedValue"].getStr() == "240px"
      check request["sourceValue"].getStr() == "120px"
      check request["expectedPriority"].getStr() == "normal"
      dispose()

  test "a redo expects the value the edit replaced":
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("120px", "240px", "important"))
      let vm = nativeVm(recorder, "333px")
      vm.inspector.redoStack.val = @[vm.written("120px", "240px", dpImportant)]
      check vm.inspectorSourceHistory(true)
      check recorder.requests.len == 1
      let request = recorder.requests[0]
      check request["value"].getStr() == "240px"
      check request["expectedValue"].getStr() == "120px"
      check request["sourceValue"].getStr() == "240px"
      check request["expectedPriority"].getStr() == "important"
      # The step moved, keeping the priority the worker reported.
      check vm.inspector.undoStack.val.len == 1
      check vm.inspector.undoStack.val[0].sourceEdit.expectedPriority == dpImportant
      dispose()

  test "a step the worker refuses does not move, and an unknown priority is not sent":
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: %*{"ok": false,
        "diagnostic": "Authored property changed before this edit."})
      let vm = nativeVm(recorder, "300px")
      vm.inspector.undoStack.val = @[vm.written("120px", "240px", dpUnknown)]
      check vm.inspectorSourceHistory(false)
      check recorder.requests.len == 1
      check recorder.requests[0]{"expectedPriority"} == nil
      check vm.inspector.undoStack.val.len == 1
      check vm.inspector.redoStack.val.len == 0
      check vm.workspaceEditStage.val == wesFailed
      check vm.workspaceEditDiagnostics.val.len == 1
      check vm.workspaceEditDiagnostics.val[0].message ==
        "Authored property changed before this edit."
      dispose()

proc startWarnings() {.importjs: """(globalThis.__warned = [],
  globalThis.__warn = console.warn,
  console.warn = (...parts) => globalThis.__warned.push(parts.join(" ")))""".}
proc stopWarnings() {.importjs: "(console.warn = globalThis.__warn)".}
proc warnings(): cstring {.importjs: "globalThis.__warned.join('\\n')".}

template recordingWarnings(body: untyped) =
  ## Keeps what ``body`` writes to the console for `warnings`.
  startWarnings()
  try: body
  finally: stopWarnings()

suite "A native project says in plain words what it cannot change":
  # Every text is shown on the row; what a programmer needs goes to the
  # console when a change is tried, and never because a row is drawn.
  proc offerOnlyHeight(vm: EditorVM) =
    ## The project's entry for the element, without its width.
    let rows = vm.sourceProjectMappings.val.copy()
    for field in ["values", "removals", "edits"]:
      rows[0][field] = %*{"height": ""}
    vm.sourceProjectMappings.val = rows
    vm.inspector.selectedElement.val = actionElement("120px")

  # A template: `check` in a proc outside the test would print a failure and
  # leave the test passed.
  template refusedBoth(prepare: proc(vm: EditorVM); text, detail: string) =
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("120px", "240px", "normal"))
      let vm = nativeVm(recorder, "120px")
      vm.sourceAdapterReady.val = true
      prepare(vm)
      let row = vm.inspectorRowWiring("width")
      var told, shown, drawn, tried, throughRow, atRow = ""
      recordingWarnings:
        shown = row.readOnlyReason()
        drawn = $warnings()
        vm.inspectorSourceCommit(vm.inspector.selectedElement.val, "width",
          "240px", sskLocalInstance, proc(ok: bool; diagnostic: string) =
            told = (if ok: "accepted" else: diagnostic))
        tried = $warnings()
      # As the user does it: the row refuses before the project is asked.
      recordingWarnings:
        atRow = commitCompoundValue(vm, "width", row, "240px").message
        throughRow = $warnings()
      check drawn == ""
      check atRow == text
      check throughRow.count("IsoNim editor:") == 1
      check detail in throughRow
      check shown == text
      checkpoint "told: " & told
      check told.len > 0 and text.startsWith(told)
      check tried.count("IsoNim editor:") == 1
      check detail in tried
      check detail notin shown & told
      check recorder.requests.len == 0
      dispose()

  test "a value no declaration of the project owns":
    proc prepare(vm: EditorVM) = vm.offerOnlyHeight()
    refusedBoth(prepare,
      "Can't change the width on this element.",
      "No editable source declaration in this project owns width.")

  test "the same, where the preview says what sets it":
    proc prepare(vm: EditorVM) =
      vm.offerOnlyHeight()
      vm.inspector.selectedElement.update proc(e: ElementRef): ElementRef =
        result = e
        result.properties[0].cascadeDecider = "main #action"
    refusedBoth(prepare,
      "Can't change the width on this element. It is set by `main #action`.",
      "No editable source declaration in this project owns width.")

  test "a value written on the element itself":
    proc prepare(vm: EditorVM) =
      vm.inspector.selectedElement.update proc(e: ElementRef): ElementRef =
        result = e
        result.properties[0].origin = poSetStyle
    refusedBoth(prepare,
      "Can't change the width on this element.",
      "The native source writer cannot edit this inline declaration.")

  test "a value that can be changed is not refused":
    createRoot proc(dispose: proc()) =
      let vm = nativeVm(Recorder(reply: unchangedReply("120px", "240px",
        "normal")), "120px")
      vm.sourceAdapterReady.val = true
      check vm.inspectorRowWiring("width").readOnlyReason() == ""
      dispose()

  test "a removal the project says nothing about":
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("120px", "", "normal"))
      let vm = nativeVm(recorder, "120px")
      vm.sourceProjectMappings.update proc(rows: JsonNode): JsonNode =
        result = rows.copy()
        result[0].delete "removals"
      var told, shown, drawn, tried = ""
      recordingWarnings:
        shown = vm.inspectorSourceRemovalRefusal(
          vm.inspector.selectedElement.val, "width", sskLocalInstance)
        drawn = $warnings()
        vm.inspectorSourceCommit(vm.inspector.selectedElement.val, "width", "",
          sskLocalInstance, proc(ok: bool; diagnostic: string) =
            told = (if ok: "accepted" else: diagnostic))
        tried = $warnings()
      check tried.count("IsoNim editor:") == 1
      check drawn == ""
      check shown == "Can't remove the width here."
      check told == shown
      check "does not state whether its writer can remove width" in tried
      check recorder.requests.len == 0
      dispose()

  test "a value of a shared style or token, asked for one element alone":
    for (token, words) in [(false, "a shared style"), (true, "a shared token")]:
      createRoot proc(dispose: proc()) =
        let recorder = Recorder(reply: unchangedReply("120px", "240px", "normal"))
        let vm = nativeVm(recorder, "120px")
        var element = vm.inspector.selectedElement.val
        element.properties[0].nativeSourceShared = true
        element.properties[0].nativeSourceToken = token
        var told, tried = ""
        recordingWarnings:
          vm.inspectorSourceCommit(element, "width", "240px", sskLocalInstance,
            proc(ok: bool; diagnostic: string) =
              told = (if ok: "accepted" else: diagnostic))
          tried = $warnings()
        check told == "This value comes from " & words &
          ", so it can't be changed for this element alone."
        check "asked for the scope Local instance" in tried
        check recorder.requests.len == 0
        dispose()

  test "an element that is no longer selected":
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("120px", "240px", "normal"))
      let vm = nativeVm(recorder, "120px")
      var element = vm.inspector.selectedElement.val
      element.id = "another"
      var told = ""
      vm.inspectorSourceCommit(element, "width", "240px", sskLocalInstance,
        proc(ok: bool; diagnostic: string) =
          told = (if ok: "accepted" else: diagnostic))
      check told == "The selection has changed. Select the element again, then try again."
      check recorder.requests.len == 0
      dispose()

  test "a refused undo keeps its detail for the assistant and logs it once":
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("240px", "120px", "normal"))
      let vm = nativeVm(recorder, "240px")
      vm.offerOnlyHeight()
      vm.inspector.undoStack.val = @[vm.written("120px", "240px", dpNormal)]
      var tried = ""
      recordingWarnings:
        check vm.inspectorSourceHistory(false)
        tried = $warnings()
      let shown = vm.workspaceEditDiagnostics.val
      check shown.len == 1
      check shown[^1].message.startsWith("Can't change the width")
      check shown[^1].detail ==
        "No editable source declaration in this project owns width."
      check tried.count("IsoNim editor:") == 1
      check vm.inspector.undoStack.val.len == 1
      check recorder.requests.len == 0
      dispose()

suite "A native commit records the priority the worker reports":
  test "a commit sends no expected priority and records the reported one for its undo":
    for (said, recorded) in [("important", dpImportant), ("normal", dpNormal),
        ("", dpUnknown)]:
      checkpoint said
      createRoot proc(dispose: proc()) =
        var edit = %*{"before": "120px", "after": "240px"}
        if said.len > 0: edit["priority"] = %said
        let recorder = Recorder()
        let vm = nativeVm(recorder, "120px")
        recorder.reply = %*{"ok": true, "sourceEdit": edit,
          "catalog": {"stories": []},
          "manifest": {"workspace": vm.workspaceId, "fixtures": []}}
        var outcome = (called: false, ok: false, diagnostic: "")
        vm.inspectorSourceCommit(vm.inspector.selectedElement.val, "width",
          "240px", sskLocalInstance, proc(ok: bool; diagnostic: string) =
            outcome = (true, ok, diagnostic))
        check outcome.called
        check outcome.ok
        check outcome.diagnostic == ""
        check recorder.requests.len == 1
        check recorder.requests[0]{"expectedPriority"} == nil
        check recorder.requests[0]["expectedValue"].getStr() == "120px"
        check vm.inspector.undoStack.val.len == 1
        check vm.inspector.undoStack.val[^1].sourceEdit.expectedPriority == recorded
        dispose()

# The async scenarios below. A failing check is reported as "Check failed:"
# under "[FAILED]", which the JS test runner treats as a failure, and the
# process exit code stays 1 unless every scenario passed.

type Scenario = ref object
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

const WriteRunning = "Wait until the last change is saved, then try again."
  ## What a step asked while an inspector write holds the lane is told.

proc shorthandSideVm(recorder: Recorder): EditorVM =
  ## `padding: 12px` with padding-top set to 5px: the worker wrote the
  ## shorthand `5px 12px 12px 12px` (`nativeSourceAfter`), while the field,
  ## and the mapping's `values`, hold 5px. The worker compares the expected
  ## value with `values`, so expecting the declaration text would refuse
  ## every side undo. The edit is on the undo stack.
  result = nativeVm(recorder, "5px")
  let vm = result
  vm.sourceProjectMappings.val = %*[{"key": "style.action",
    "elementId": "action", "storyId": controlStoryId(vm.selectedStory.val),
    "file": "stories.nim", "values": {"padding-top": "5px"},
    "removals": {"padding-top": ""}, "edits": {"padding-top": ""},
    "sourceHash": "0123456789012345678901234567890123456789"}]
  var side = vm.written("12px", "5px", dpNormal)
  side.sourceEdit.property = "padding-top"
  side.sourceEdit.nativeSourceBefore = "12px"
  side.sourceEdit.nativeSourceAfter = "5px 12px 12px 12px"
  vm.inspector.undoStack.val = @[side]

proc undoPutBack(vm: EditorVM; recorder: Recorder) =
  ## The undo put 12px back: the refreshed mapping shows it, and the redo's
  ## write will answer with the shorthand it writes again.
  vm.sourceProjectMappings.val[0]["values"]["padding-top"] = %"12px"
  vm.sourceProjectMappings.val = vm.sourceProjectMappings.val
  recorder.reply = unchangedReply("12px", "5px 12px 12px 12px", "normal")

proc shown(vm: EditorVM): seq[string] =
  for diagnostic in vm.workspaceEditDiagnostics.val: result.add diagnostic.message

proc tells(vm: EditorVM; message: string): bool =
  ## The workspace's last diagnostic carries ``message``.
  let diagnostics = vm.workspaceEditDiagnostics.val
  diagnostics.len > 0 and diagnostics[^1].message == message

proc expectUndoRequest(s: Scenario; recorder: Recorder) =
  ## The undo asks for the field's value back and expects the field value
  ## it wrote; the literal it restores is the side's own.
  s.expect(recorder.requests.len >= 1, "the undo is sent: " & $recorder.requests.len)
  if recorder.requests.len < 1: return
  let undo = recorder.requests[0]
  s.expect(undo["property"].getStr() == "padding-top", "undo property: " & $undo["property"])
  s.expect(undo["value"].getStr() == "12px", "undo value: " & $undo["value"])
  s.expect(undo["expectedValue"].getStr() == "5px", "undo expectedValue: " & $undo["expectedValue"])
  s.expect(undo["sourceValue"].getStr() == "12px", "undo sourceValue: " & $undo["sourceValue"])

proc expectRedoRequest(s: Scenario; recorder: Recorder) =
  ## The redo writes the side's value again, expects the field value the
  ## undo put back, and restores the shorthand text the edit wrote.
  s.expect(recorder.requests.len == 2, "the redo is sent: " & $recorder.requests.len)
  if recorder.requests.len < 2: return
  let redo = recorder.requests[1]
  s.expect(redo["value"].getStr() == "5px", "redo value: " & $redo["value"])
  s.expect(redo["expectedValue"].getStr() == "12px", "redo expectedValue: " & $redo["expectedValue"])
  s.expect(redo["sourceValue"].getStr() == "5px 12px 12px 12px", "redo sourceValue: " & $redo["sourceValue"])

proc shorthandSideUndoThenRedo(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  let recorder = Recorder(reply: unchangedReply("5px 12px 12px 12px", "12px", "normal"))
  createRoot proc(dispose: proc()) =
    stop = dispose
    vm = shorthandSideVm(recorder)
  s.expect(vm.inspectorSourceHistory(false), "the undo is taken")
  s.expect(recorder.requests.len == 1, "one request for the undo: " & $recorder.requests.len)
  s.expectUndoRequest(recorder)
  vm.undoPutBack(recorder)
  s.expect(vm.inspector.redoStack.val.len == 1, "the undo moved to the redo stack")
  # The undo's reply came back in this turn, but its write holds the lane
  # until its settling runs on a later turn: a redo asked now is refused,
  # leaves the history where it is, and says why.
  s.expect(vm.inspectorSourceHistory(true), "the same-turn redo is answered")
  s.expect(recorder.requests.len == 1,
    "the same-turn redo sends nothing: " & $recorder.requests.len)
  s.expect(vm.inspector.redoStack.val.len == 1 and vm.inspector.undoStack.val.len == 0,
    "the same-turn redo moves nothing: undo " & $vm.inspector.undoStack.val.len &
      ", redo " & $vm.inspector.redoStack.val.len)
  s.expect(vm.tells(WriteRunning), "the same-turn redo says why: " & $vm.shown)
  await settle()
  # The redo, once the undo has settled.
  s.expect(vm.inspectorSourceHistory(true), "the redo is taken")
  s.expectRedoRequest(recorder)
  s.expect(vm.inspector.redoStack.val.len == 0 and vm.inspector.undoStack.val.len == 1,
    "the redo moved back to the undo stack: undo " & $vm.inspector.undoStack.val.len &
      ", redo " & $vm.inspector.redoStack.val.len)
  vm.sourceProjectMappingDispose()
  stop()

proc stepWhileAnUndoAwaitsItsReply(s: Scenario) {.async.} =
  var stop: proc()
  var vm: EditorVM
  let recorder = Recorder(hold: true,
    reply: unchangedReply("5px 12px 12px 12px", "12px", "normal"))
  createRoot proc(dispose: proc()) =
    stop = dispose
    vm = shorthandSideVm(recorder)
  s.expect(vm.inspectorSourceHistory(false), "the undo is taken")
  s.expect(recorder.requests.len == 1, "one request for the undo: " & $recorder.requests.len)
  s.expectUndoRequest(recorder)
  s.expect(vm.inspector.undoStack.val.len == 1 and vm.inspector.redoStack.val.len == 0,
    "the undo does not move before its reply")
  # The undo's write runs: a second step is refused and says why.
  s.expect(vm.inspectorSourceHistory(false), "the second step is answered")
  s.expect(recorder.requests.len == 1,
    "the second step sends nothing: " & $recorder.requests.len)
  s.expect(vm.inspector.undoStack.val.len == 1 and vm.inspector.redoStack.val.len == 0,
    "the second step moves nothing: undo " & $vm.inspector.undoStack.val.len &
      ", redo " & $vm.inspector.redoStack.val.len)
  s.expect(vm.tells(WriteRunning), "the second step says why: " & $vm.shown)
  await settle()
  s.expect(recorder.requests.len == 1, "nothing more is sent while the undo runs")
  recorder.hold = false
  if recorder.waiting.len == 1:
    recorder.waiting[0](recorder.reply)
  vm.undoPutBack(recorder)
  s.expect(vm.inspector.undoStack.val.len == 0 and vm.inspector.redoStack.val.len == 1,
    "the undo moved on its reply")
  await settle()
  s.expect(vm.inspectorSourceHistory(true), "the redo is taken")
  s.expectRedoRequest(recorder)
  s.expect(vm.inspector.redoStack.val.len == 0 and vm.inspector.undoStack.val.len == 1,
    "the redo moved back to the undo stack: undo " & $vm.inspector.undoStack.val.len &
      ", redo " & $vm.inspector.redoStack.val.len)
  vm.sourceProjectMappingDispose()
  stop()

{.emit: "process.exitCode = 1;".}

proc main() {.async.} =
  var ok = true
  proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
    let s = Scenario(name: name)
    await body(s)
    if not s.report(): ok = false
  echo "[Suite] A history step asked while a source write runs"
  await run("a shorthand side's undo and redo expect its field value, not the shorthand's text; a redo asked before the undo settled is refused with the reason",
    proc(s: Scenario): Future[void] = shorthandSideUndoThenRedo(s))
  await run("a step asked while an undo awaits its reply is refused with the reason, and taken after it settled",
    proc(s: Scenario): Future[void] = stepWhileAnUndoAwaitsItsReply(s))
  if ok:
    {.emit: "process.exitCode = 0;".}

discard main()
