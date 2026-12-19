## JSON-RPC delivery registry. Browser leases, connection epochs and credentials
## isolate instances. Only an application acknowledgement completes an operation.
import std/[asyncdispatch, asynchttpserver, json, locks, os, strutils, sysrand, tables, times, monotimes, sets]
import ../../server/constant_time
import ../../i18n/sha256 as digestlib
import ./cors

# Credentials. The bootstrap secret and each browser token are held by value
# and compared with `constantTimeEquals`, never with `==` or `!=`. Agent
# control tokens are not table keys either: each scope is stored under the
# SHA-256 digest of its token, and admission confirms that digest with
# `constantTimeEquals`. An early-exit comparison answers faster the more
# leading bytes of a guess are right, which leaks the secret to a client that
# can time its requests. A hash-table lookup does that comparison on its key,
# so the key is the digest. The raw token is never stored and never logged:
# the registry keeps only its digest, and hands the token to the caller once.


const
  maxEditConditionAnswers* = 64
    ## The most condition answers one native inspector edit may carry.
  maxEditConditionLength* = 512
    ## The longest condition (an at-rule prelude) an answer may name.

proc validEditConditions*(value: JsonNode): string =
  ## Why ``value`` is not a native inspector edit's `conditions` (the
  ## preview's answers for the stylesheet's conditions, {prelude: holds}),
  ## or "" when it is: an object of at most `maxEditConditionAnswers`
  ## booleans, each named by a `@media` or `@supports` prelude of at most
  ## `maxEditConditionLength` bytes. Shared by the control route and the
  ## native worker, so both refuse the same requests.
  if value == nil or value.kind != JObject:
    return "conditions must be an object of answers"
  if value.len > maxEditConditionAnswers:
    return "at most " & $maxEditConditionAnswers & " condition answers, not " & $value.len
  for condition, holds in value:
    if condition.len > maxEditConditionLength:
      return "a condition is at most " & $maxEditConditionLength & " bytes long"
    let lower = condition.strip().toLowerAscii()
    var known = false
    for keyword in ["@media", "@supports"]:
      if lower.startsWith(keyword) and (lower.len == keyword.len or
          lower[keyword.len] notin {'a'..'z', '0'..'9', '-', '_'}):
        known = true
    if not known:
      return "a condition must be a @media or @supports prelude"
    if holds.kind != JBool:
      return "each condition's answer must be true or false"
  ""

proc validNativeRestoreWrite*(value: JsonNode): bool =
  ## The exact shape of a native removal's undo receipt: the file, the offset
  ## and whole lines a removal replaced, whether its lines were unique when
  ## written, and the SHA-1 of the file it left. Shared with the native worker.
  if value == nil or value.kind != JObject or value.len != 6: return false
  for (key, kind) in [("file", JString), ("offset", JInt), ("before", JString),
      ("after", JString), ("unique", JBool), ("afterHash", JString)]:
    if value{key} == nil or value[key].kind != kind: return false
  value["file"].getStr().len > 0 and value["offset"].getInt() >= 0 and
    value["afterHash"].getStr().len == 40

type
  ControlScope* = object
    workspace*, instance*, epoch*, conversation*, token*: string
  IssuedAgentToken = object
    ## An agent credential as the registry keeps it. `digest` is the SHA-256
    ## of the raw token and is the table key; admission confirms it with
    ## `constantTimeEquals`. `scope.token` is always empty: the secret is
    ## handed back to the caller and never kept.
    digest: string
    scope: ControlScope
  ControlInstance = ref object
    scope: ControlScope
    browserToken: string
    touched: MonoTime
    connected: bool
    snapshot: JsonNode
    operations: OrderedTable[string, JsonNode]
    acknowledgedOperations: HashSet[string]
  EditorControlRegistry* = ref object
    lock: Lock
    instances: OrderedTable[string, ControlInstance]
    tokens: Table[string, IssuedAgentToken]
    endpoint*: string
    browserBootstrap: string
  ControlError* = object of CatchableError

const ControlRoute* = "/api/editor/rpc"
const BrowserLeaseSeconds* = 10.0

proc credential(): string =
  for byte in urandom(32): result.add toHex(byte, 2)

proc newEditorControlRegistry*(browserBootstrap = getEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP")): EditorControlRegistry =
  result = EditorControlRegistry(instances: initOrderedTable[string, ControlInstance](),
    tokens: initTable[string, IssuedAgentToken](), browserBootstrap: browserBootstrap)
  initLock(result.lock)

proc rpcError(id: JsonNode; code: int; message: string): JsonNode =
  let responseId = if id == nil: newJNull() else: id
  %* {"jsonrpc": "2.0", "id": responseId, "error": {"code": code, "message": message}}

proc connected(instance: ControlInstance): bool =
  instance.connected and (getMonoTime() - instance.touched).inMilliseconds < int64(BrowserLeaseSeconds * 1000)

proc publishSnapshot(instance: ControlInstance; snapshot: JsonNode) =
  # Poll and application ACK requests can arrive in either order. Never replace
  # an acknowledged newer view with an older in-flight poll snapshot.
  if snapshot != nil and snapshot.kind == JObject and
      (instance.snapshot == nil or snapshot{"revision"}.getInt(-1) >= instance.snapshot{"revision"}.getInt(-1)):
    instance.snapshot = snapshot

proc requireInstance(reg: EditorControlRegistry; params: JsonNode;
    allowExpiredLease = false): ControlInstance =
  let id = params{"instance"}.getStr()
  if id.len == 0: raise newException(ControlError, "ambiguous_target: explicit instance required")
  if not reg.instances.hasKey(id): raise newException(ControlError, "stale_instance")
  result = reg.instances[id]
  if params{"workspace"}.getStr() != result.scope.workspace:
    raise newException(ControlError, "wrong_workspace")
  if params{"epoch"}.getStr() != result.scope.epoch:
    raise newException(ControlError, "stale_connection_epoch")
  if not result.connected or (not allowExpiredLease and not result.connected()):
    raise newException(ControlError, "disconnected_instance")

proc browserAuthorized(instance: ControlInstance; token: string) =
  if token.len == 0 or not constantTimeEquals(token, instance.browserToken):
    raise newException(ControlError, "browser_credential_required")

proc tokenDigest(token: string): string =
  ## Lower-hex SHA-256 of an agent control token. Registry keys are this
  ## digest; the raw token is never stored and never logged.
  digestlib.toHex(digestlib.sha256(token))

proc rememberAgent(reg: EditorControlRegistry; digest: string; scope: ControlScope) =
  ## Stores ``scope`` under ``digest``, the digest of its token, without the
  ## token itself.
  var kept = scope
  kept.token = ""
  reg.tokens[digest] = IssuedAgentToken(digest: digest, scope: kept)

proc storedAgent(reg: EditorControlRegistry; digest: string): IssuedAgentToken =
  ## The grant keyed by ``digest`` (the digest of a presented token),
  ## confirmed in constant time. A miss or a mismatched digest yields an
  ## empty `digest`, which callers reject.
  var issued = reg.tokens.getOrDefault(digest)
  if not constantTimeEquals(digest, issued.digest):
    issued = IssuedAgentToken()
  result = issued

const AgentRpcMethods* = ["editor.state", "editor.capabilities", "editor.stories",
    "editor.elements", "editor.instances", "editor.command", "editor.wait"]
  ## The RPC methods an agent control credential may call without the
  ## daemon's launch token (SEC-972): an explicit allow-list. Every other
  ## method (`editor.register`, which mints credentials, and the browser
  ## methods) and every other route need the launch token, which agents
  ## never hold.

proc agentRpcAdmitted*(reg: EditorControlRegistry; body, credential: string): bool {.gcsafe.} =
  ## Whether a `/api/editor/rpc` request without the launch token is admitted:
  ## its body is one JSON-RPC call of a method in `AgentRpcMethods` and
  ## `credential` (its `X-IsoNim-Control`) is an agent credential this
  ## registry issued, found by its digest and confirmed in constant time. The
  ## RPC's own per-method checks still run afterwards.
  if credential.len == 0: return false
  var request: JsonNode
  try: request = parseJson(body)
  except CatchableError: return false
  if request.kind != JObject or request{"method"} == nil or
     request{"method"}.kind != JString or
     request{"method"}.getStr() notin AgentRpcMethods:
    return false
  {.cast(gcsafe).}:
    acquire(reg.lock)
    try: result = reg.storedAgent(tokenDigest(credential)).digest.len > 0
    finally: release(reg.lock)

proc agentAuthorized(reg: EditorControlRegistry; instance: ControlInstance;
    token: string): ControlScope =
  ## The scope of the agent credential ``token`` (its `token` field empty),
  ## admitted for ``instance``. The token is hashed once, before the table
  ## is touched.
  let issued = reg.storedAgent(tokenDigest(token))
  if issued.digest.len == 0: raise newException(ControlError, "invalid_control_credential")
  result = issued.scope
  if result.workspace != instance.scope.workspace or result.instance != instance.scope.instance or
      result.epoch != instance.scope.epoch:
    raise newException(ControlError, "credential_scope_mismatch")

proc validateBrowserScope*(reg: EditorControlRegistry; node: JsonNode; token: string;
    renewLease = false): ControlScope =
  ## Admits a browser-originated agent route for the tab that holds ``node``'s
  ## instance. By default the tab's lease must be live.
  ##
  ## ``renewLease`` is for session admission only (``handleSessions``): a
  ## request carrying the tab's exact browser credential is as much proof of a
  ## live, mounted tab as its poll, so it renews an expired lease the way
  ## ``editor.poll`` does. Renewal happens only after the workspace, epoch and
  ## browser credential all match, and never for an explicitly disconnected,
  ## replaced or retired instance. An agent or another tab's credential is
  ## refused before the lease is touched. Other browser routes must not pass it.
  acquire(reg.lock)
  try:
    let instance = reg.requireInstance(node, allowExpiredLease = renewLease)
    instance.browserAuthorized(token)
    if renewLease: instance.touched = getMonoTime()
    result = instance.scope
  finally: release(reg.lock)

proc retire(reg: EditorControlRegistry; instance: ControlInstance) =
  ## Revokes an instance for good: it can no longer be polled, renewed or
  ## targeted, and every agent credential scoped to it is withdrawn.
  instance.connected = false
  var digests: seq[string]
  for digest, issued in reg.tokens:
    if issued.scope.instance == instance.scope.instance: digests.add digest
  for digest in digests: reg.tokens.del(digest)

proc retireReplaced(reg: EditorControlRegistry; replaced: JsonNode) =
  ## A tab that re-registers names the identity it leaves (``replaces``), with
  ## that identity's browser credential. Retiring it here makes the switch
  ## final even if the tab's fire-and-forget ``editor.disconnect`` was lost, so
  ## the tab cannot later renew an identity it has left. Only the exact
  ## credential retires an instance; anything else is ignored rather than
  ## refused, so a stale or unknown identity never blocks the new registration.
  if replaced == nil or replaced.kind != JObject: return
  let id = replaced{"instance"}.getStr()
  if id.len == 0 or not reg.instances.hasKey(id): return
  let instance = reg.instances[id]
  let token = replaced{"browserToken"}.getStr()
  if token.len == 0 or not constantTimeEquals(token, instance.browserToken) or
      replaced{"workspace"}.getStr() != instance.scope.workspace or
      replaced{"epoch"}.getStr() != instance.scope.epoch: return
  reg.retire(instance)

proc bindConversation*(reg: EditorControlRegistry; scope: ControlScope; conversation: string): ControlScope =
  acquire(reg.lock)
  try:
    if not reg.instances.hasKey(scope.instance): raise newException(ControlError, "stale_instance")
    let instance = reg.instances[scope.instance]
    if not instance.connected() or instance.scope.epoch != scope.epoch:
      raise newException(ControlError, "disconnected_instance")
    result = scope
    result.conversation = conversation
    result.token = credential()
    reg.rememberAgent(tokenDigest(result.token), result)
  finally: release(reg.lock)

proc rebindConversation*(reg: EditorControlRegistry; scope: ControlScope; conversation: string): ControlScope =
  acquire(reg.lock)
  try:
    let digest = tokenDigest(scope.token)
    if reg.storedAgent(digest).digest.len == 0:
      raise newException(ControlError, "revoked_control_scope")
    result = scope
    result.conversation = conversation
    reg.rememberAgent(digest, result)
  finally: release(reg.lock)

proc revokeConversation*(reg: EditorControlRegistry; conversation: string) {.gcsafe.} =
  {.cast(gcsafe).}:
    acquire(reg.lock)
    try:
      var digests: seq[string]
      for digest, issued in reg.tokens:
        if issued.scope.conversation == conversation: digests.add digest
      for digest in digests: reg.tokens.del(digest)
      for instance in reg.instances.values:
        for id, operation in instance.operations.mpairs:
          if operation{"request", "conversation"}.getStr() == conversation and
              operation{"status"}.getStr() in ["queued", "pending", "approved", "running"]:
            operation["status"] = %"rejected"
            operation["error"] = %"conversation_closed"
    finally: release(reg.lock)

proc renewsBrowserLease*(methodName: string; params: JsonNode): bool =
  ## The browser RPCs that renew an expired lease, each only for the tab's
  ## exact browser credential (checked by the caller before renewing).
  ##
  ## The poll, and the source writes the tab starts: the inspector edit or
  ## undo admission (``editor.inspector-source``), the binding-metadata
  ## admission (``editor.bindings-source``), and the source authorization the
  ## launcher makes as any tab-started write begins (``editor.source-authorize``
  ## without ``admit``). That authorization covers those inspector and binding
  ## writes and also the tab applying an agent-queued create-story or build,
  ## which the tab starts with its own credential after the agent queued it.
  ## Each request carries the tab's exact browser credential when the tab sent
  ## it, so it proves a live tab as well as a poll does, and a tab that stalled
  ## past the lease must not lose that write. The launcher's second authorization, after it has waited for
  ## the project lock (``admit: true``), does not renew: the wait may have
  ## outlived the tab, so the write is admitted only while the lease is live,
  ## which the first authorization or the tab's resumed polling keeps it.
  ## Every other method requires a live lease.
  case methodName
  of "editor.poll", "editor.inspector-source", "editor.bindings-source": true
  of "editor.source-authorize": params{"admit"} == nil or params{"admit"}.kind == JBool and not params{"admit"}.getBool()
  else: false

proc rpcDispatch*(reg: EditorControlRegistry; request: JsonNode; token: string): JsonNode =
  if request == nil or request.kind != JObject:
    return rpcError(newJNull(), -32600, "invalid_request")
  let id = request{"id"}
  if id != nil and id.kind notin {JString, JInt, JNull}:
    return rpcError(newJNull(), -32600, "invalid_request")
  if request{"jsonrpc"}.getStr() != "2.0" or id == nil or
      (request{"method"} == nil or request{"method"}.kind != JString) or
      (request{"params"} == nil or request{"params"}.kind != JObject):
    return rpcError(id, -32600, "invalid_request")
  let methodName = request["method"].getStr()
  let params = request["params"]
  acquire(reg.lock)
  try:
    var output: JsonNode
    var agentScope: ControlScope  # set once, by the one agent admission below
    if methodName == "editor.register":
      if reg.browserBootstrap.len == 0 or not constantTimeEquals(token, reg.browserBootstrap):
        raise newException(ControlError, "browser_bootstrap_required")
      let workspace = params{"workspace"}.getStr()
      if workspace.len == 0: raise newException(ControlError, "missing_workspace")
      reg.retireReplaced(params{"replaces"})
      var scope = ControlScope(workspace: workspace, instance: credential(), epoch: credential())
      scope.token = credential()
      let browserToken = credential()
      let instance = ControlInstance(scope: scope, browserToken: browserToken,
        connected: true, touched: getMonoTime(), snapshot: params{"state"},
        operations: initOrderedTable[string, JsonNode](), acknowledgedOperations: initHashSet[string]())
      reg.instances[scope.instance] = instance
      reg.rememberAgent(tokenDigest(scope.token), scope)
      output = %* {"workspace": scope.workspace, "instance": scope.instance, "epoch": scope.epoch,
        "browserToken": browserToken, "controlToken": scope.token, "leaseSeconds": BrowserLeaseSeconds}
    else:
      # A still-mounted tab may renew an expired transport lease with its exact
      # browser credential: by poll, by the source writes the tab starts (see
      # ``renewsBrowserLease``), and by session admission (``validateBrowserScope``
      # with ``renewLease``). No other browser method renews an expired lease;
      # ``editor.ack`` only refreshes a live one. Explicit disconnect/replacement
      # remains revoked; agents cannot renew leases and remain denied until the
      # tab renews it.
      let renews = renewsBrowserLease(methodName, params)
      let instance = reg.requireInstance(params, allowExpiredLease = renews)
      if methodName in ["editor.poll", "editor.ack", "editor.disconnect", "editor.preference", "editor.approve", "editor.source-authorize", "editor.inspector-source", "editor.bindings-source"]:
        instance.browserAuthorized(token)
        # Only after the exact browser credential matched.
        if renews: instance.touched = getMonoTime()
      else: agentScope = reg.agentAuthorized(instance, token)
      case methodName
      of "editor.state", "editor.capabilities", "editor.stories", "editor.elements":
        # The tab's last state, which only the tab writes (at registration
        # any JSON, later only an object): each method reads only what that
        # state holds, and answers an error, never a result it does not have.
        let snapshot = instance.snapshot
        if snapshot == nil or snapshot.kind != JObject:
          raise newException(ControlError, "instance_not_ready")
        if methodName == "editor.state":
          output = snapshot
        else:
          # `capabilities`, `stories` and `elements` are arrays.
          let key = methodName["editor.".len .. ^1]
          let value = snapshot{key}
          if value == nil or value.kind != JArray:
            raise newException(ControlError, "instance_state_incomplete: " & key)
          output = value
      of "editor.instances":
        # Discovery remains credential-scoped; no other tab's state or credential leaks.
        output = %* [{"workspace": instance.scope.workspace, "instance": instance.scope.instance,
          "epoch": instance.scope.epoch, "connected": instance.connected()}]
      of "editor.poll":
        instance.touched = getMonoTime()
        instance.publishSnapshot(params{"state"})
        var commands = newJArray()
        for operation in instance.operations.values:
          if operation{"sourceKind"}.getStr() == "inspector": continue
          if operation{"status"}.getStr() in ["queued", "pending", "approved", "running"] or
              (operation{"status"}.getStr() in ["rejected", "failed"] and
                operation{"operationId"}.getStr() notin instance.acknowledgedOperations): commands.add operation
        output = %* {"commands": commands}
      of "editor.inspector-source", "editor.bindings-source":
        instance.browserAuthorized(token)
        instance.publishSnapshot(params{"state"})
        let request = params{"request"}
        if request == nil or request.kind != JObject:
          raise newException(ControlError, "invalid_inspector_source_request")
        if methodName == "editor.bindings-source":
          for key, value in request:
            if key notin ["commandId", "command", "storyId", "target", "bindingSidecar", "expectedBindingHash", "expectedRevision", "viewportWidth"]:
              raise newException(ControlError, "unknown_binding_source_field")
            if key in ["expectedRevision", "viewportWidth"]:
              if value.kind != JInt: raise newException(ControlError, "invalid_binding_source_field_type")
            elif value.kind != JString:
              raise newException(ControlError, "invalid_binding_source_field_type")
          for key in ["commandId", "command", "storyId", "target", "bindingSidecar", "expectedBindingHash", "expectedRevision", "viewportWidth"]:
            if request{key} == nil: raise newException(ControlError, "missing_binding_source_field")
          if request{"command"}.getStr() != "bindings-save" or request{"commandId"}.getStr().len == 0 or
              request{"expectedBindingHash"}.getStr().len != 40 or request{"viewportWidth"}.getInt() < 1:
            raise newException(ControlError, "invalid_binding_source_request")
        else:
          for key, value in request:
            if key notin ["commandId", "command", "storyId", "target", "schemaKey", "property", "value", "expectedValue", "expectedSourceHash", "expectedRevision", "viewportWidth", "sourceValue", "restoreWrite", "conditions", "expectedPriority"]:
              raise newException(ControlError, "unknown_inspector_source_field")
            if key in ["expectedRevision", "viewportWidth"]:
              if value.kind != JInt: raise newException(ControlError, "invalid_inspector_source_field_type")
            elif key == "expectedPriority":
              # Whether the declaration an undo or redo writes carried an
              # `!important` when its edit was written, as the worker
              # reported it then; the worker refuses a change since.
              if value.kind != JString or value.getStr() notin ["important", "normal"]:
                raise newException(ControlError, "invalid_inspector_source_field_type")
            elif key == "conditions":
              # The preview's answers for the stylesheet's conditions
              # ({prelude: holds}); the worker writes with them and checks
              # them again (`css_patch.validEditConditions`).
              if validEditConditions(value).len > 0:
                raise newException(ControlError, "invalid_inspector_source_conditions")
            elif key == "restoreWrite":
              # Undo of a removal (Reset / Fill Delete): the removal's line
              # receipt, in exactly the shape the native worker accepts
              # (tools/isonim_review/cmd_source_project.nim). The worker, not
              # this admission, decides whether it restores only that line.
              if not validNativeRestoreWrite(value):
                raise newException(ControlError, "invalid_inspector_source_field_type")
            elif value.kind != JString:
              raise newException(ControlError, "invalid_inspector_source_field_type")
          for key in ["commandId", "command", "storyId", "target", "schemaKey", "property", "value", "expectedValue", "expectedSourceHash", "expectedRevision", "viewportWidth"]:
            if request{key} == nil: raise newException(ControlError, "missing_inspector_source_field")
          if request{"viewportWidth"}.getInt() < 1:
            raise newException(ControlError, "invalid_inspector_viewport")
          if request{"command"}.getStr() != "inspector-edit" or
              request{"commandId"}.getStr().len == 0 or request{"schemaKey"}.getStr().len == 0:
            raise newException(ControlError, "invalid_inspector_source_request")
        if not instance.snapshot{"permissions", "writeSource"}.getBool():
          raise newException(ControlError, "source_permission_denied")
        if request{"expectedRevision"}.getInt(-1) != instance.snapshot{"revision"}.getInt(-2) or
            request{"storyId"}.getStr() != instance.snapshot{"storyId"}.getStr() or
            request{"target"}.getStr() != instance.snapshot{"selection"}.getStr() or
            request{"viewportWidth"}.getInt() != instance.snapshot{"viewportWidth"}.getInt(-1):
          raise newException(ControlError, "stale_inspector_source_target")
        let id = request{"commandId"}.getStr()
        if instance.operations.hasKey(id):
          if instance.operations[id]["request"] != request:
            raise newException(ControlError, "command_id_collision")
          output = instance.operations[id]
        else:
          let operation = %* {"operationId": id, "status": "running", "request": request,
            "sourceKind": "inspector", "revision": instance.snapshot{"revision"}}
          instance.operations[id] = operation
          output = operation
      of "editor.source-authorize":
        instance.browserAuthorized(token)
        let id = params{"operationId"}.getStr()
        if not instance.operations.hasKey(id): raise newException(ControlError, "unknown_operation")
        let operation = instance.operations[id]
        if operation{"status"}.getStr() notin ["queued", "running"] or
            (operation{"request", "command"}.getStr() notin ["create-story", "build"] and not
              (operation{"sourceKind"}.getStr() == "inspector" and
                operation{"request", "command"}.getStr() in ["inspector-edit", "bindings-save"])):
          raise newException(ControlError, "source_operation_not_running")
        if not instance.snapshot{"permissions", "writeSource"}.getBool() or
            (operation{"request", "command"}.getStr() == "create-story" and
              not instance.snapshot{"permissions", "createStory"}.getBool()):
          raise newException(ControlError, "source_permission_denied")
        if operation{"sourceKind"}.getStr() == "inspector" and operation{"sourcePhase"}.getStr() != "admitted":
          if operation{"request", "target"}.getStr() != instance.snapshot{"selection"}.getStr() or
              operation{"request", "storyId"}.getStr() != instance.snapshot{"storyId"}.getStr() or
              operation{"request", "viewportWidth"}.getInt(-1) != instance.snapshot{"viewportWidth"}.getInt(-2):
            raise newException(ControlError, "stale_inspector_source_target")
        if params{"admit"} != nil and params["admit"].kind != JBool:
          raise newException(ControlError, "invalid_source_admission")
        if params{"admit"}.getBool():
          operation["sourcePhase"] = %"admitted"
        elif operation{"sourcePhase"}.getStr() != "admitted":
          operation["sourcePhase"] = %"waiting"
        output = operation["request"]
      of "editor.command":
        let scope = agentScope
        let commandId = params{"commandId"}.getStr()
        if commandId.len == 0: raise newException(ControlError, "missing_command_id")
        for key, value in params:
          if key notin ["workspace", "instance", "epoch", "commandId", "command", "storyId", "target", "viewport", "select", "focus", "highlight", "component", "variantKey", "stateKey", "expectedRevision"]:
            raise newException(ControlError, "unknown_command_field")
          if key in ["select", "focus", "highlight"] and value.kind != JBool:
            raise newException(ControlError, "invalid_command_field_type")
          if key == "expectedRevision" and value.kind != JInt:
            raise newException(ControlError, "invalid_command_field_type")
          if key notin ["select", "focus", "highlight", "expectedRevision"] and value.kind != JString:
            raise newException(ControlError, "invalid_command_field_type")
        var command = params.copy()
        command["conversation"] = %scope.conversation
        if instance.operations.hasKey(commandId):
          let previous = instance.operations[commandId]
          if previous["request"] != command:
            raise newException(ControlError, "command_id_collision")
          output = previous
        else:
          output = %* {"operationId": commandId, "status": "queued", "request": command}
          instance.operations[commandId] = output
      of "editor.wait":
        let commandId = params{"operationId"}.getStr()
        if not instance.operations.hasKey(commandId): raise newException(ControlError, "unknown_operation")
        let scope = agentScope
        output = instance.operations[commandId]
        if output{"request", "conversation"}.getStr() != scope.conversation:
          raise newException(ControlError, "operation_scope_mismatch")
      of "editor.ack":
        let operation = params{"operation"}
        let commandId = operation{"operationId"}.getStr()
        if not instance.operations.hasKey(commandId): raise newException(ControlError, "unknown_operation")
        let previous = instance.operations[commandId]
        if previous["request"] != operation{"request"}:
          raise newException(ControlError, "acknowledgement_request_mismatch")
        if operation{"status"}.getStr() notin ["pending", "running", "applied", "failed", "rejected"]:
          raise newException(ControlError, "invalid_application_status")
        # Revocation or a previous final ack cannot be overwritten by a late browser.
        if previous{"status"}.getStr() in ["applied", "failed", "rejected"] or
            (previous{"status"}.getStr() == "approved" and operation{"status"}.getStr() == "pending"):
          output = previous
        else:
          output = operation.copy()
          if previous{"approvalDecision"} != nil:
            output["approvalDecision"] = previous["approvalDecision"]
          if previous{"sourcePhase"} != nil:
            output["sourcePhase"] = previous["sourcePhase"]
          instance.operations[commandId] = output
        # A late contradictory ACK cannot acknowledge a revocation the browser
        # has not consumed. Stop terminal redelivery only after matching the
        # authoritative stored status/error, without losing that outcome.
        if operation{"status"}.getStr() in ["applied", "failed", "rejected"] and
            operation{"status"}.getStr() == output{"status"}.getStr() and
            operation{"error"}.getStr() == output{"error"}.getStr():
          instance.acknowledgedOperations.incl(commandId)
          output = instance.operations[commandId]
        instance.touched = getMonoTime()
        instance.publishSnapshot(params{"state"})
      of "editor.disconnect":
        reg.retire(instance)
        output = %* {"disconnected": true}
      # These methods are intentionally UI-only. Delivery of approved state still
      # goes through the same browser ACK path; an agent token cannot call either.
      of "editor.approve":
        let operationId = params{"operationId"}.getStr()
        if not instance.operations.hasKey(operationId): raise newException(ControlError, "unknown_operation")
        var operation = instance.operations[operationId]
        if params{"approve"} == nil or params{"approve"}.kind != JBool:
          raise newException(ControlError, "invalid_approval_decision")
        let decision = params["approve"].getBool()
        if operation{"approvalDecision"} != nil:
          if operation["approvalDecision"].getBool() != decision:
            raise newException(ControlError, "approval_decision_conflict")
          output = operation
          return %* {"jsonrpc": "2.0", "id": id, "result": output}
        if operation{"status"}.getStr() != "pending":
          raise newException(ControlError, "operation_not_pending")
        operation["approvalDecision"] = %decision
        if decision:
          operation["status"] = %"approved"
        else:
          operation["status"] = %"rejected"
          operation["error"] = %"denied"
        instance.operations[operationId] = operation
        output = operation
      of "editor.preference":
        raise newException(ControlError, "use_visible_editor_controls")
      else: return rpcError(id, -32601, "method_not_found")
    result = %* {"jsonrpc": "2.0", "id": id, "result": output}
  except ControlError as error:
    result = rpcError(id, -32000, error.msg)
  except CatchableError:
    result = rpcError(id, -32602, "invalid_params")
  finally: release(reg.lock)

proc makeControlHandler*(reg: EditorControlRegistry): proc(req: Request): Future[void] {.gcsafe.} =
  result = proc(req: Request): Future[void] {.async, gcsafe.} =
    if req.reqMethod != HttpPost:
      await req.respond(Http405, "{}", req.withCors([]))
      return
    var output: JsonNode
    {.cast(gcsafe).}:
      try: output = reg.rpcDispatch(parseJson(req.body), req.headers.getOrDefault("X-IsoNim-Control"))
      except CatchableError: output = rpcError(newJNull(), -32700, "parse_error")
    await req.respond(Http200, $output, req.withCors([
      ("Content-Type", "application/json"), ("Cache-Control", "no-store")]))
