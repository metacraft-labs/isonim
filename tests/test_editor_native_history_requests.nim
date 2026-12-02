## What a native-inspector composition sends its source worker for a commit,
## an undo and a redo (strict Node JS; `source_browser` is browser-only).
##
## isonim-pm issues 2026-12-01-native-writes-and-agent-proposals-do-not-
## check-a-priority-changed-since-staging and 2026-12-02-a-native-undo-
## overwrites-a-value-another-author-wrote-after-the-edit; editor spec
## "Saving": an undo restores what its write replaced, a redo what it
## restores, and a change someone else made after the edit was staged --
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

when not defined(js):
  {.error: "Compile with `nim js -d:nodejs`".}

import std/[json, options, unittest]

import isonim/core/[owner, signals]
import isonim/editor
import isonim/editor/source_browser
import isonim/editor/control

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

proc nativeVm(recorder: Recorder; mappingWidth: string): EditorVM =
  let base = workspace()
  result = createEditorVM(base)
  let vm = result
  vm.attachSourceProject(base)
  vm.controlSourceTransport = proc(request: JsonNode;
      done: proc(data: JsonNode) {.closure.}) =
    recorder.requests.add request.copy()
    done(recorder.reply)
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

  test "a shorthand side's undo and redo expect its field value, not the shorthand's text":
    # `padding: 12px` with padding-top set to 5px: the worker wrote the
    # shorthand `5px 12px 12px 12px` (`nativeSourceAfter`), while the field,
    # and the mapping's `values`, hold 5px. The worker compares the expected
    # value with `values`, so expecting the declaration text would refuse
    # every side undo (review round 2, F1).
    createRoot proc(dispose: proc()) =
      let recorder = Recorder(reply: unchangedReply("5px 12px 12px 12px",
        "12px", "normal"))
      let vm = nativeVm(recorder, "5px")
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
      check vm.inspectorSourceHistory(false)
      check recorder.requests.len == 1
      check recorder.requests[0]["property"].getStr() == "padding-top"
      check recorder.requests[0]["value"].getStr() == "12px"
      check recorder.requests[0]["expectedValue"].getStr() == "5px"
      check recorder.requests[0]["sourceValue"].getStr() == "12px"
      # The redo, once the undo put 12px back.
      vm.sourceProjectMappings.val[0]["values"]["padding-top"] = %"12px"
      vm.sourceProjectMappings.val = vm.sourceProjectMappings.val
      recorder.reply = unchangedReply("12px", "5px 12px 12px 12px", "normal")
      check vm.inspector.redoStack.val.len == 1
      check vm.inspectorSourceHistory(true)
      check recorder.requests.len == 2
      check recorder.requests[1]["value"].getStr() == "5px"
      check recorder.requests[1]["expectedValue"].getStr() == "12px"
      check recorder.requests[1]["sourceValue"].getStr() == "5px 12px 12px 12px"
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
