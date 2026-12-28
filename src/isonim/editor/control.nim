## Shared typed editor command/control host. Owns validation, revision tracking,
## deduplication and user approval; renderer and HTTP layers only deliver requests.
## No browser script evaluation and no synthetic source-operation success.
import std/[json, options, strutils, tables]
import isonim/core/signals
import isonim/editor/[types, viewmodels]
import isonim/editor/streaming_preview
from nim_everywhere/platform import parseJsonText

export types

proc hasDurableSourceControl(vm: EditorVM): bool =
  vm.controlAsyncCommandAdapter != nil or
    (vm.workspaceEditAdapter != nil and vm.workspaceEditAdapter.durableSourceControl and
      vm.workspaceEditAdapter.compile != nil and vm.workspaceEditAdapter.reloadPreview != nil)

const
  ## Refusals the browser transport raises itself, in the same form as the
  ## service's own codes, so both pass through `sourceRefusalText`.
  sourceNotConnected* = "source_not_connected"
  sourceConnectionFailed* = "source_connection_failed"
  sourceReplyInvalid* = "source_reply_invalid"
  sourceAdmissionFailed* = "source_admission_failed"

proc isRefusalCode(diagnostic: string): bool =
  ## A bare code of the service (`unknown_operation`), as opposed to a
  ## message written for people.
  '_' in diagnostic and diagnostic.allCharsInSet({'a'..'z', '0'..'9', '_'})

proc sourceRefusalText*(diagnostic: string): string =
  ## The status-bar text for a source write the control service refused.
  ## The service reports bare codes; Saving requires an actionable
  ## diagnostic, so a code is explained in plain words and never shown
  ## itself (`shownSourceReply` keeps it). Any other diagnostic (a compiler or
  ## worker message, already written for people) is returned unchanged.
  case diagnostic
  of "disconnected_instance":
    "This tab lost its connection to the editor service. Reload the page, then make the change again."
  of "stale_instance", "stale_connection_epoch", "wrong_workspace":
    "This tab's editor session was replaced, for example by a newer tab or a project switch. Reload the page, then make the change again."
  of "browser_credential_required", "ambiguous_target: explicit instance required":
    "This tab is not authorized to write source. Reload the page, then make the change again."
  of "source_permission_denied":
    "This project does not allow this change."
  of "stale_inspector_source_target":
    "The selection, story or viewport changed before the change was saved. Make the change again."
  of sourceNotConnected:
    "The editor is not connected right now. Try again in a moment; if it fails again, reload the page."

  of sourceConnectionFailed:
    # The request may have arrived: only its answer is known to be lost.
    "The connection was lost before the editor could confirm this change. Reload the page to check it."
  of sourceReplyInvalid:
    "The editor could not confirm this change. Reload the page to check it."
  else:
    if diagnostic.isRefusalCode:
      "The request could not be completed. Try again; if it fails again, reload the page."
    else: diagnostic

proc readSourceReply*(raw: string): JsonNode =
  ## The service's answer to a source request. Anything that is not a JSON
  ## object, such as a proxy's error page, reads as a refusal, so the request
  ## always settles and never keeps the source project's write lane.
  # Not `parseJson`: in the browser its error escapes `except CatchableError`.
  try: result = parseJsonText(raw)
  except JsonParsingError: result = nil
  if result == nil or result.kind != JObject:
    result = %* {"ok": false, "diagnostic": sourceReplyInvalid}

proc shownSourceReply*(reply: JsonNode): JsonNode =
  ## A refused source reply as the editor shows it: the diagnostic in plain
  ## words and, when that replaced a code, the code in a field of its own, for
  ## the log and for the agent that asked. Any other reply is returned as is.
  result = reply
  if reply{"ok"}.getBool() or reply{"diagnostic"} == nil or
      reply{"diagnostic"}.kind != JString:
    return
  let diagnostic = reply{"diagnostic"}.getStr()
  let shown = sourceRefusalText(diagnostic)
  if shown != diagnostic:
    result = reply.copy()
    result["diagnostic"] = %shown
    result["code"] = %diagnostic

proc controlStoryId*(story: StoryRef): string =
  storyIdFor(story)

proc controlState*(vm: EditorVM; includeElements = true): JsonNode =
  var stories = newJArray()
  for group in vm.sidebar.groups.val:
    for index, item in group.items:
      let story = StoryRef(group: item.group, name: item.name, kind: item.kind, index: index)
      stories.add(%* {"id": controlStoryId(story), "group": story.group,
        "name": story.name, "kind": $story.kind})
  var elements = newJArray()
  if includeElements:
    let layerRows = vm.inspector.layers.val
    for i in 0 ..< layerRows.len:
      elements.add(%* {"id": layerRows[i].id, "parentId": layerRows[i].parentId,
        "label": layerRows[i].label, "tag": layerRows[i].tag,
        "sourceFile": layerRows[i].sourceFile, "sourceLine": layerRows[i].sourceLine})
  var capabilities = %*["state", "stories", "elements", "open-story", "viewport",
    "open-panel", "close-panel", "select", "command", "wait"]
  if vm.controlFocusAdapter != nil: capabilities.add %"focus"
  if vm.controlHighlightAdapter != nil: capabilities.add %"highlight"
  # Typed source creation/build require an explicitly durable host boundary.
  if vm.workspacePermissions.val.writeSource and vm.workspaceEditAdapter != nil:
    capabilities.add %"save"
    capabilities.add %"revert"
    capabilities.add %"undo"
    capabilities.add %"redo"
  if vm.hasDurableSourceControl() and vm.workspacePermissions.val.writeSource:
    capabilities.add %"build"
    if vm.workspacePermissions.val.createStory: capabilities.add %"create-story"
  if vm.controlCaptureAdapter != nil and vm.platform.val == pbWeb: capabilities.add %"capture-preview"
  var fixtures = newJArray()
  for variant in vm.controlSourceFixtures:
    for state in variant.stateControls:
      fixtures.add(%* {"component": variant.component, "variant": variant.variantKey, "state": state.key, "sourceFile": state.sourceFile})
  var conversations = newJArray()
  for session in vm.chats.val:
    conversations.add(%* {"id": session.id, "title": session.title.val,
      "backendSessionId": session.vm.controlConversationId.val,
      "active": session.id == vm.activeChatId.val,
      "state": session.vm.connectionState.val})
  %* {"workspace": vm.workspaceId, "permissions": %vm.workspacePermissions.val, "instance": vm.controlInstanceId,
    "revision": vm.controlRevision, "storyId": controlStoryId(vm.selectedStory.val),
    "view": $vm.activeView.val, "mode": $vm.editMode.val,
    "panels": %vm.panels.val, "surface": $vm.surfaceSig.val,
    "rightSidebarTab": $vm.rightSidebarTab.val,
    "selection": vm.inspector.selectedElement.val.id,
    "focus": vm.controlFocusTarget.val, "highlight": vm.controlHighlightTarget.val,
    "viewport": vm.viewport.val.slug, "viewportWidth": vm.viewport.val.width, "approvalRequired": vm.agentControlApproval.val,
    "buildStage": $vm.workspaceEditStage.val,
    "previewGeneration": vm.livePreviewReloadGeneration.val,
    "fixtures": fixtures, "buildDiagnostics": %vm.workspaceEditDiagnostics.val,
    "conversations": conversations, "capabilities": capabilities, "stories": stories, "elements": elements}

proc hashMixStr(h1, h2: var uint32; s: string) {.inline.} =
  # Fast dual 32-bit FNV-1a mixer (avoids 64-bit BigInt emulation on JS and
  # avoids allocating a multi-megabyte JSON string for control fingerprinting).
  when defined(js):
    var a = cast[int32](h1)
    var b = cast[int32](h2)
    let n = s.len
    var i = 0
    while i < n:
      {.emit: [
        a, " = Math.imul(", a, " ^ ", s, "[", i, "], 16777619) | 0;",
        b, " = Math.imul(", b, " ^ (", s, "[", i, "] + 31), 2246822519) | 0;"
      ].}
      inc i
    {.emit: [a, " = Math.imul(", a, " ^ 0xff, 16777619) | 0;"].}
    h1 = cast[uint32](a)
    h2 = cast[uint32](b)
  else:
    for ch in s:
      let v = uint32(ord(ch))
      h1 = (h1 xor v) * 16777619'u32
      h2 = (h2 xor (v + 31'u32)) * 2246822519'u32
    h1 = (h1 xor 0xff'u32) * 16777619'u32

proc hashMixInt(h1, h2: var uint32; v: int) {.inline.} =
  let u = uint32(v)
  when defined(js):
    var a = cast[int32](h1)
    var b = cast[int32](h2)
    let x = cast[int32](u)
    {.emit: [
      a, " = Math.imul(", a, " ^ ", x, ", 16777619) | 0;",
      b, " = Math.imul(", b, " ^ (", x, " ^ 0x9e3779b9), 2246822519) | 0;"
    ].}
    h1 = cast[uint32](a)
    h2 = cast[uint32](b)
  else:
    h1 = (h1 xor u) * 16777619'u32
    h2 = (h2 xor (u xor 0x9e3779b9'u32)) * 2246822519'u32

proc hashMixJson(h1, h2: var uint32; node: JsonNode) =
  if node == nil:
    hashMixInt(h1, h2, 0)
    return
  hashMixInt(h1, h2, ord(node.kind) + 1)
  case node.kind
  of JNull: discard
  of JBool: hashMixInt(h1, h2, if node.bval: 1 else: 0)
  of JInt: hashMixInt(h1, h2, int(node.num))
  of JFloat: hashMixStr(h1, h2, $node.fnum)
  of JString: hashMixStr(h1, h2, node.str)
  of JArray:
    hashMixInt(h1, h2, node.elems.len)
    for item in node.elems:
      hashMixJson(h1, h2, item)
  of JObject:
    hashMixInt(h1, h2, node.fields.len)
    for k, v in node.fields:
      hashMixStr(h1, h2, k)
      hashMixJson(h1, h2, v)

proc computeControlFingerprint(vm: EditorVM; state: JsonNode): string =
  ## The identity of what an agent can see of this tab. Every caller gets the
  ## same value for the same tab, whether its `state` carries the elements or
  ## not: the elements are read from the layer rows, in the fields that
  ## `controlState` publishes. A hovered or expanded row is not a change.
  var h1: uint32 = 2166136261'u32
  var h2: uint32 = 3735928559'u32
  for k, v in state.fields:
    if k in ["revision", "conversations", "elements"]:
      continue
    hashMixStr(h1, h2, k)
    hashMixJson(h1, h2, v)
  hashMixStr(h1, h2, "elements")
  # Read without subscribing: `controlState` subscribes its caller to the rows
  # when it returns them.
  let layerRows = vm.inspector.layers.value
  hashMixInt(h1, h2, layerRows.len)
  for i in 0 ..< layerRows.len:
    hashMixStr(h1, h2, layerRows[i].id)
    hashMixStr(h1, h2, layerRows[i].parentId)
    hashMixStr(h1, h2, layerRows[i].label)
    hashMixStr(h1, h2, layerRows[i].tag)
    hashMixStr(h1, h2, layerRows[i].sourceFile)
    hashMixInt(h1, h2, layerRows[i].sourceLine)
  hashMixStr(h1, h2, "adapterReady")
  hashMixInt(h1, h2, if vm.sourceAdapterReady.val: 1 else: 0)
  hashMixStr(h1, h2, "pendingEdits")
  hashMixJson(h1, h2, %vm.inspector.pendingSourceEdits.val)
  hashMixStr(h1, h2, "selectedElement")
  hashMixJson(h1, h2, %vm.inspector.selectedElement.val)
  $h1 & ":" & $h2

proc updateControlRevision(vm: EditorVM; state: JsonNode) =
  let fingerprint = computeControlFingerprint(vm, state)
  if vm.controlFingerprint.len == 0:
    vm.controlFingerprint = fingerprint
  elif vm.controlFingerprint != fingerprint:
    inc vm.controlRevision
    vm.controlFingerprint = fingerprint

proc refreshControlRevision*(vm: EditorVM): int =
  ## Read production signals on every admission/application/approval. Human UI
  ## actions share these signals, so a request cannot rely on an old RPC-only counter.
  vm.updateControlRevision(vm.controlState(includeElements = false))
  vm.controlRevision

proc controlSnapshot*(vm: EditorVM; includeElements = true): JsonNode =
  result = vm.controlState(includeElements = includeElements)
  vm.updateControlRevision(result)
  result["revision"] = %vm.controlRevision

proc validateCommandPayload(node: JsonNode) =
  if node == nil or node.kind != JObject:
    raise newException(ValueError, "Command object required.")
  for key, value in node:
    if key notin ["workspace", "instance", "epoch", "conversation", "commandId", "command", "storyId", "target", "viewport", "select", "focus", "highlight", "component", "variantKey", "stateKey", "expectedRevision"]:
      raise newException(ValueError, "Unknown command field: " & key)
    if key in ["select", "focus", "highlight"] and value.kind != JBool:
      raise newException(ValueError, "Boolean command field required: " & key)
    if key == "expectedRevision" and value.kind != JInt:
      raise newException(ValueError, "Integer revision required.")
    if key notin ["select", "focus", "highlight", "expectedRevision"] and value.kind != JString:
      raise newException(ValueError, "String command field required: " & key)

proc commandRequest*(node: JsonNode): EditorCommandRequest =
  validateCommandPayload(node)
  let operation = node{"command"}.getStr()
  case operation
  of "create-story": result.kind = eckCreateStory
  of "build": result.kind = eckBuildProject
  of "capture-preview": result.kind = eckCapturePreview
  of "open-story": result.kind = eckOpenStory
  of "viewport": result.kind = eckSetViewport
  of "open-panel": result.kind = eckOpenPanel
  of "close-panel": result.kind = eckClosePanel
  of "select": result.kind = eckSelectItem
  of "focus": result.kind = eckFocusTarget
  of "highlight": result.kind = eckHighlightItem
  of "save": result.kind = eckSave
  of "revert": result.kind = eckRevert
  of "undo": result.kind = eckUndo
  of "redo": result.kind = eckRedo
  of "view": result.kind = eckInspect
  of "edit": result.kind = eckEdit
  of "comment": result.kind = eckComment
  else: raise newException(ValueError, "Unsupported editor command: " & operation)
  result.component = node{"component"}.getStr()
  result.variantKey = node{"variantKey"}.getStr()
  result.stateKey = node{"stateKey"}.getStr()
  result.storyId = node{"storyId"}.getStr()
  result.target = node{"target"}.getStr()
  result.viewportSlug = node{"viewport"}.getStr()
  result.select = node{"select"}.getBool(operation == "select")
  result.focus = node{"focus"}.getBool(operation == "focus")
  result.highlight = node{"highlight"}.getBool(operation == "highlight")

proc findControlStory(vm: EditorVM; id: string): Option[StoryRef] =
  for group in vm.sidebar.groups.val:
    for index, item in group.items:
      let story = StoryRef(group: item.group, name: item.name, kind: item.kind, index: index)
      if controlStoryId(story) == id: return some(story)

proc evaluateCommand*(vm: EditorVM; request: EditorCommandRequest): EditorCommandState =
  var failure = ""
  case request.kind
  of eckCreateStory, eckBuildProject:
    if not vm.workspacePermissions.val.writeSource or
        (request.kind == eckCreateStory and not vm.workspacePermissions.val.createStory):
      failure = "This workspace does not permit source creation/build."
    elif not vm.hasDurableSourceControl():
      failure = "No explicitly durable source/build adapter is available."
    elif request.kind == eckCreateStory and (request.component.len == 0 or request.variantKey.len == 0 or request.stateKey.len == 0):
      failure = "Component, variant and state are required."
  of eckCapturePreview:
    if vm.controlCaptureAdapter == nil or vm.platform.val != pbWeb: failure = "This renderer cannot capture an HTML preview."
  of eckOpenStory:
    if vm.findControlStory(request.storyId).isNone: failure = "Unknown story ID."
  of eckSetViewport:
    var found = false
    for viewport in allBuiltinViewports():
      if viewport.slug == request.viewportSlug: found = true
    if not found: failure = "Unknown viewport."
  of eckOpenPanel:
    if request.target notin ["assistant", "inspector", "sidebar", "preview"]:
      failure = "Unknown panel."
  of eckClosePanel:
    if request.target notin ["assistant", "inspector", "sidebar"]:
      failure = "Unknown panel."
  of eckFocusTarget:
    if vm.controlFocusAdapter == nil: failure = "This host has no focus renderer."
    elif request.target notin ["composer", "sidebar-search", "preview", "inspector-search"]:
      failure = "Unknown focus target."
  of eckSelectItem, eckHighlightItem:
    var found = false
    for row in vm.inspector.layers.val:
      if row.id == request.target: found = true
    if not found: failure = "Unknown element ID."
    if request.highlight and vm.controlHighlightAdapter == nil:
      failure = "This host has no highlight renderer."
    if request.focus and vm.controlSelectionAdapter == nil:
      failure = "This host has no element focus renderer."
  of eckSave, eckRevert, eckUndo, eckRedo:
    if not vm.workspacePermissions.val.writeSource:
      failure = "This project is view-only, so changes cannot be saved."
    elif vm.workspaceEditAdapter == nil:
      failure = "No durable workspace edit adapter is available."
    else: return vm.evaluateCommand(request.kind)
  of eckEdit, eckComment, eckInspect:
    return vm.evaluateCommand(request.kind)
  else: failure = "Unsupported capability."
  EditorCommandState(kind: request.kind, label: commandLabel(request.kind),
    status: if failure.len == 0: ecsAvailable else: ecsDisabled, diagnostic: failure)

proc runEditorCommand*(vm: EditorVM; request: EditorCommandRequest): EditorCommandState =
  result = vm.evaluateCommand(request)
  if result.status != ecsAvailable: return
  case request.kind
  of eckCreateStory, eckBuildProject:
    if vm.controlAsyncCommandAdapter != nil:
      result.status = ecsRunning
      return
    if request.kind == eckBuildProject:
      # General authored edits are already on disk. Completion includes publication,
      # but a failed build must not undo those independent edits or the old preview.
      vm.workspaceEditDiagnostics.val = @[]
      var completed: seq[WorkspaceOperationResult]
      for stage in [wesCompiling, wesReloading]:
        vm.workspaceEditStage.val = stage
        var operation: WorkspaceOperationResult
        try:
          operation = if stage == wesCompiling: vm.workspaceEditAdapter.compile(@[])
            else: vm.workspaceEditAdapter.reloadPreview(@[], false)
        except CatchableError as error:
          operation = WorkspaceOperationResult(ok: false, message: error.msg)
        if not operation.ok:
          let kind = if stage == wesCompiling: wedCompileFailed else: wedReloadFailed
          var diagnostics = operation.diagnostics
          if operation.message.len > 0 or diagnostics.len == 0:
            diagnostics.add WorkspaceEditDiagnostic(kind: kind, message:
              if operation.message.len > 0: operation.message
              elif stage == wesCompiling: "Workspace compilation failed."
              else: "Workspace preview publication failed.")
          vm.workspaceEditStage.val = wesFailed
          vm.workspaceEditDiagnostics.val = diagnostics
          result.status = ecsFailed
          for diagnostic in diagnostics: result.diagnostic.add diagnostic.message & "\n"
          return
        completed.add operation
      vm.workspaceEditGeneratedArtifacts.val = completed[0].generatedArtifacts & completed[1].generatedArtifacts
      vm.workspaceEditRequiredTestCommands.val = completed[0].requiredTestCommands & completed[1].requiredTestCommands
      vm.workspaceEditReviewDiagnostics.val = completed[0].reviewDiagnostics & completed[1].reviewDiagnostics
      vm.workspaceEditStage.val = wesClean
      vm.livePreviewReloadGeneration.val = vm.livePreviewReloadGeneration.val + 1
      result.status = ecsSucceeded
      return
    let variants = vm.variants.variants.val
    let undo = vm.variants.undoStack.val
    let redo = vm.variants.redoStack.val
    let selected = vm.variants.selectedVariant.val
    let variantDiagnostics = vm.variants.diagnostics.val
    let stateDiagnostics = vm.variants.stateDiagnostics.val
    let accumulated = vm.chat.accumulatedEdits.val
    let sourcePreviews = vm.inspector.sourcePreviews.val
    let editDiagnostics = vm.inspector.editDiagnostics.val
    let conflicts = vm.inspector.conflicts.val
    let plans = vm.inspector.pendingSourceEdits.val
    let staged = vm.createStoryForComponentState(request.component, request.variantKey, request.stateKey)
    if staged.status != pesAccepted:
      # The reason the commit was refused for (an unknown state, a plan no
      # schema entry represents, the writer's statement), not a fixed text
      # that names only the first of them.
      result.status = ecsFailed
      for diagnostic in staged.diagnostics:
        result.diagnostic.add diagnostic.message & "\n"
      if result.diagnostic.len == 0:
        result.diagnostic = "Unknown component/state fixture."
      return
    var applied: WorkspaceEditResult
    try:
      applied = vm.applyWorkspaceFileEdits()
    except CatchableError as error:
      applied = WorkspaceEditResult(ok: false, stage: wesFailed,
        diagnostics: @[WorkspaceEditDiagnostic(kind: wedWriteFailed, message: error.msg)])
      vm.workspaceEditStage.val = wesFailed
      vm.workspaceEditDiagnostics.val = applied.diagnostics
    if not applied.ok:
      vm.variants.variants.val = variants
      vm.variants.undoStack.val = undo
      vm.variants.redoStack.val = redo
      vm.variants.selectedVariant.val = selected
      vm.variants.diagnostics.val = variantDiagnostics
      vm.variants.stateDiagnostics.val = stateDiagnostics
      vm.chat.accumulatedEdits.val = accumulated
      vm.inspector.sourcePreviews.val = sourcePreviews
      vm.inspector.editDiagnostics.val = editDiagnostics
      vm.inspector.conflicts.val = conflicts
      vm.inspector.pendingSourceEdits.val = plans
      result.status = ecsFailed
      for diagnostic in applied.diagnostics: result.diagnostic.add diagnostic.message & "\n"
      return
  of eckCapturePreview: discard
  of eckOpenStory:
    let story = vm.findControlStory(request.storyId).get
    discard vm.selectStory(story)
    vm.revealControlStory(story)
  of eckSetViewport:
    vm.changeViewport(builtinViewportFromSlug(request.viewportSlug))
  of eckOpenPanel:
    let panels = vm.panels.val
    if request.target == "sidebar":
      vm.panels.val = PanelVisibility(sidebar: true, inspector: panels.inspector)
    elif request.target == "assistant":
      vm.panels.val = PanelVisibility(sidebar: panels.sidebar, inspector: true)
      vm.setEditMode(emView)
    elif request.target == "inspector":
      vm.panels.val = PanelVisibility(sidebar: panels.sidebar, inspector: true)
      vm.setEditMode(emEdit)
    else: vm.surfaceSig.val = sPreview
  of eckClosePanel:
    let panels = vm.panels.val
    if request.target == "sidebar":
      vm.panels.val = PanelVisibility(sidebar: false, inspector: panels.inspector)
    elif request.target in ["assistant", "inspector"]:
      vm.panels.val = PanelVisibility(sidebar: panels.sidebar, inspector: false)
  of eckFocusTarget:
    if vm.controlFocusAdapter != nil and not vm.controlFocusAdapter(request.target):
      result.status = ecsFailed
      result.diagnostic = "The requested focus target is not mounted or visible."
      return
    vm.controlFocusTarget.val = request.target
  of eckSelectItem, eckHighlightItem:
    # Validate rendering before changing selection; failed highlighting is atomic.
    if request.focus and not vm.controlSelectionAdapter(request.target, request.focus, request.highlight):
      result.status = ecsFailed
      result.diagnostic = "The requested selection/focus target is not rendered."
      return
    if request.highlight and not request.focus and vm.controlHighlightAdapter != nil and
        not vm.controlHighlightAdapter(request.target):
      result.status = ecsFailed
      result.diagnostic = "The requested highlight target is not rendered."
      return
    if request.select and not vm.selectInspectorElementById(request.target):
      result.status = ecsFailed
      result.diagnostic = "Element selection failed."
      return
    if request.highlight: vm.controlHighlightTarget.val = request.target
    if request.focus: vm.controlFocusTarget.val = "element:" & request.target
  else:
    return vm.runEditorCommand(request.kind)
  result.status = ecsSucceeded
  discard vm.refreshControlRevision()

proc recordControlOperation(vm: EditorVM; id: string; record: JsonNode) =
  vm.controlOperations[id] = record
  var activity: seq[JsonNode]
  for existing in vm.controlActivity.val:
    if existing{"operationId"}.getStr() != id: activity.add existing
  activity.add record
  vm.controlActivity.val = activity

proc applyControlOperation(vm: EditorVM; record: JsonNode): JsonNode =
  let request = record["request"]
  let revision = vm.refreshControlRevision()
  result = record.copy()
  if request{"expectedRevision"}.getInt(-1) != revision:
    result["status"] = %"failed"
    result["error"] = %"revision_conflict"
  else:
    try:
      let applied = vm.runEditorCommand(commandRequest(request))
      result["status"] = %(if applied.status == ecsSucceeded: "applied" elif applied.status == ecsRunning: "running" else: "failed")
      if applied.status == ecsRunning:
        let operation = result.copy()
        vm.recordControlOperation(record["operationId"].getStr(), operation)
        vm.controlAsyncCommandAdapter(request, proc(ok: bool; data: JsonNode) =
          let id = operation["operationId"].getStr()
          if not vm.controlOperations.hasKey(id) or vm.controlOperations[id]{"status"}.getStr() != "running": return
          var finished = operation.copy()
          finished["status"] = %(if ok: "applied" else: "failed")
          finished["result"] = data
          if not ok:
            finished["error"] = %"source_build_failed"
            finished["diagnostic"] = %data{"diagnostic"}.getStr("Source build failed.")
          finished["revision"] = %vm.refreshControlRevision()
          finished["state"] = vm.controlState()
          vm.recordControlOperation(id, finished))
        return vm.controlOperations[record["operationId"].getStr()]
      if applied.status == ecsSucceeded and commandRequest(request).kind == eckCapturePreview:
        result["result"] = vm.controlCaptureAdapter()
        if result["result"]{"ready"}.getBool() == false:
          result["status"] = %"failed"
          result["error"] = %"preview_not_ready"
      if applied.status notin {ecsSucceeded, ecsRunning}:
        result["error"] = %"capability_or_permission"
        result["diagnostic"] = %applied.diagnostic
    except ValueError as error:
      result["status"] = %"failed"
      result["error"] = %"unsupported_capability"
      result["diagnostic"] = %error.msg
    except CatchableError as error:
      result["status"] = %"failed"
      result["error"] = %"source_build_failed"
      result["diagnostic"] = %error.msg
  result["revision"] = %vm.refreshControlRevision()
  result["state"] = vm.controlState()
  vm.recordControlOperation(record["operationId"].getStr(), result)

proc validateControlRequest(vm: EditorVM; request: JsonNode): JsonNode =
  # Validate before retaining a payload in observable activity/history. Unknown
  # fields (including accidental credentials) must never be echoed or stored.
  try:
    validateCommandPayload(request)
  except ValueError as error:
    return %* {"status": "failed", "error": "unsupported_capability", "diagnostic": error.msg}
  let id = request{"commandId"}.getStr()
  if id.len == 0: return %* {"status": "failed", "error": "missing_command_id"}
  if request{"workspace"}.getStr() != vm.workspaceId or
      request{"instance"}.getStr() != vm.controlInstanceId:
    return %* {"operationId": id, "status": "failed", "error": "stale_target"}
  if vm.controlOperations.hasKey(id):
    let previous = vm.controlOperations[id]
    if previous["request"] != request:
      return %* {"operationId": id, "status": "failed", "error": "command_id_collision"}

proc admitControlOperation*(vm: EditorVM; request: JsonNode): JsonNode =
  result = vm.validateControlRequest(request)
  if result != nil: return
  let id = request["commandId"].getStr()
  if vm.controlOperations.hasKey(id): return vm.controlOperations[id]
  let revision = vm.refreshControlRevision()
  result = %* {"operationId": id, "request": request, "revision": revision,
    "status": "queued"}
  if request{"expectedRevision"}.getInt(-1) != revision:
    result["status"] = %"failed"
    result["error"] = %"revision_conflict"
    vm.recordControlOperation(id, result)
    return
  try:
    let typed = commandRequest(request)
    let evaluated = vm.evaluateCommand(typed)
    if evaluated.status != ecsAvailable:
      result["status"] = %"failed"
      result["error"] = %"capability_or_permission"
      result["diagnostic"] = %evaluated.diagnostic
    elif vm.agentControlApproval.val and typed.kind in
        {eckOpenStory, eckSetViewport, eckOpenPanel, eckClosePanel, eckFocusTarget, eckSelectItem, eckHighlightItem}:
      result["status"] = %"pending"
    else:
      return vm.applyControlOperation(result)
  except ValueError as error:
    result["status"] = %"failed"
    result["error"] = %"unsupported_capability"
    result["diagnostic"] = %error.msg
  vm.recordControlOperation(id, result)

proc resolveControlApproval*(vm: EditorVM; id: string; approve: bool): JsonNode =
  if not vm.controlOperations.hasKey(id):
    return %* {"status": "failed", "error": "unknown_operation"}
  let record = vm.controlOperations[id]
  if not vm.controlConnected:
    return %* {"status": "failed", "error": "disconnected_instance"}
  if record{"status"}.getStr() != "pending": return record
  if approve: return vm.applyControlOperation(record)
  result = record.copy()
  result["status"] = %"rejected"
  result["error"] = %"denied"
  result["revision"] = %vm.refreshControlRevision()
  vm.recordControlOperation(id, result)

proc revokeControlConversation*(vm: EditorVM; conversation: string) =
  var ids: seq[string]
  for id, record in vm.controlOperations:
    if record{"request", "conversation"}.getStr() == conversation and
        record{"status"}.getStr() in ["queued", "pending", "running"]: ids.add id
  for id in ids:
    var record = vm.controlOperations[id].copy()
    record["status"] = %"rejected"
    record["error"] = %"conversation_closed"
    vm.recordControlOperation(id, record)

proc deliverControlOperation*(vm: EditorVM; operation: JsonNode): JsonNode =
  ## Consume an authenticated browser delivery. Durable server decisions reuse
  ## normal admission/deduplication and approval-time validation; delivery is
  ## never itself proof of application. Repeated deliveries return the same final
  ## VM result without repeating effects.
  let request = operation{"request"}
  result = vm.validateControlRequest(request)
  if result != nil: return
  let id = request["commandId"].getStr()
  # Authoritative denials/revocations must never pass through admission: under
  # automatic policy, admission can execute an unseen command immediately.
  if operation{"status"}.getStr() in ["rejected", "failed"]:
    if operation{"error"}.getStr() == "conversation_closed":
      vm.revokeControlConversation(request{"conversation"}.getStr())
    let notification = operation.copy()
    if notification{"error"} == nil and notification{"approvalDecision"} != nil and
        not notification["approvalDecision"].getBool(): notification["error"] = %"denied"
    notification["operationId"] = %id
    notification["revision"] = %vm.refreshControlRevision()
    if not vm.controlOperations.hasKey(id) or
        vm.controlOperations[id]{"status"}.getStr() in ["queued", "pending", "running"]:
      vm.recordControlOperation(id, notification)
    let previous = vm.controlOperations[id]
    if previous{"status"} == notification{"status"} and previous{"error"} == notification{"error"}:
      return previous
    # A local terminal outcome may have raced revocation. Acknowledge the
    # authoritative server notification without replaying or rewriting effects.
    return notification
  result = vm.admitControlOperation(request)
  if result{"status"}.getStr() != "pending": return
  if operation{"status"}.getStr() == "approved" and operation{"approvalDecision"}.getBool():
    return vm.resolveControlApproval(id, true)
  if operation{"status"}.getStr() == "rejected" and operation{"approvalDecision"} != nil and
      not operation["approvalDecision"].getBool():
    return vm.resolveControlApproval(id, false)

proc normalizeScreenRoute*(raw: string): string =
  let trimmed = raw.strip()
  if trimmed.len == 0:
    return ""
  var r = trimmed
  let qIdx = r.find('?')
  if qIdx >= 0:
    r = r[0 ..< qIdx]
  let hIdx = r.find('#')
  if hIdx >= 0:
    r = r[0 ..< hIdx]
  if not r.startsWith("/"):
    r = "/" & r
  while r.len > 1 and r.endsWith("/"):
    r.setLen(r.len - 1)
  r.toLowerAscii()

proc resolveScreenViewportSlug*(raw: string): string =
  case raw.strip().toLowerAscii()
  of "mobile", "phone": "phone"
  of "phone-sm", "phonesm": "phone-sm"
  of "phone-xl", "phonexl": "phone-xl"
  of "tablet": "tablet"
  of "laptop": "laptop"
  of "desktop": "desktop"
  of "wide": "wide"
  of "ultrawide": "ultrawide"
  else: ""

proc findStoryForRoute*(vm: EditorVM; route: string): Option[StoryRef] =
  let norm = normalizeScreenRoute(route)
  if norm.len == 0:
    return none(StoryRef)
  # Pass 1: exact explicit `StoryItem.route` match, preferring skPage.
  var fallback = none(StoryRef)
  for group in vm.sidebar.groups.val:
    for index, item in group.items:
      if item.route.len > 0 and normalizeScreenRoute(item.route) == norm:
        let candidate = StoryRef(group: item.group, name: item.name, kind: item.kind, index: index)
        if item.kind == skPage:
          return some(candidate)
        if fallback.isNone:
          fallback = some(candidate)
  if fallback.isSome:
    return fallback
  # Pass 2: convention-based fallback for pages without an explicit `route`.
  let slug = if norm == "/": "home" else: norm[1 .. ^1].replace("/", "-").replace("_", "-")
  for group in vm.sidebar.groups.val:
    for index, item in group.items:
      if item.kind != skPage:
        continue
      let itemSlug = item.name.toLowerAscii().replace(" ", "-").replace("_", "-")
      if itemSlug == slug or (norm == "/" and itemSlug in ["home", "index", "storefront"]) or
          (slug.len > 0 and slug in itemSlug):
        return some(StoryRef(group: item.group, name: item.name, kind: item.kind, index: index))
  none(StoryRef)

proc openScreenLink*(vm: EditorVM; route, storyId, device: string): bool {.discardable.} =
  ## Navigate the live Preview pane to an app screen (by explicit storyId or
  ## normalized route path) and optionally switch the viewport preset (e.g.
  ## `mobile`/`phone` or `desktop`). Safe and generic across all IsoNim apps.
  var target = none(StoryRef)
  if storyId.strip().len > 0:
    target = vm.findControlStory(storyId.strip())
  if target.isNone and route.strip().len > 0:
    target = vm.findStoryForRoute(route)
  if target.isNone:
    return false
  let story = target.get
  discard vm.selectStory(story)
  vm.revealControlStory(story)
  let vpSlug = resolveScreenViewportSlug(device)
  if vpSlug.len > 0:
    vm.changeViewport(builtinViewportFromSlug(vpSlug))
  discard vm.refreshControlRevision()
  true
