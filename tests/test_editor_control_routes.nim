## Production JSON-RPC registry contract tests. No mocked registry/dispatcher:
## actual credentials, instance leases, scoped conversation tokens, queues and ACK
## state are exercised directly. Test-authored JSON acknowledgements isolate the
## transport registry; they do not prove browser application. The separately
## registered full GUI/CLI acceptance supplies that real application boundary.
import std/[json, os, strutils, unittest]
import isonim/editor/design_review/control_routes
import isonim/core/[signals, owner]
import isonim/editor/[control, viewmodels]

proc rpc(reg: EditorControlRegistry; name: string; params: JsonNode; token: string): JsonNode =
  reg.rpcDispatch(%* {"jsonrpc": "2.0", "id": 1, "method": name, "params": params}, token)
proc register(reg: EditorControlRegistry; workspace = "work"): JsonNode =
  rpc(reg, "editor.register", %* {"workspace": workspace, "state": {"revision": 0}}, "browser-bootstrap")["result"]
proc target(registration: JsonNode): JsonNode =
  %* {"workspace": registration["workspace"], "instance": registration["instance"], "epoch": registration["epoch"]}
proc scopeOf(registration: JsonNode): ControlScope =
  ControlScope(workspace: registration["workspace"].getStr, instance: registration["instance"].getStr,
    epoch: registration["epoch"].getStr)
proc refusal(body: proc()): string =
  ## The ControlError message ``body`` raises, or "" when it is admitted.
  try: body()
  except ControlError as error: return error.msg
proc command(registration: JsonNode; id = "op1"): JsonNode =
  result = target(registration)
  result["command"] = %"viewport"
  result["viewport"] = %"phone"
  result["commandId"] = %id
  result["expectedRevision"] = %0

suite "Editor JSON-RPC scopes and acknowledgement":
  test "real queued command revoked before first VM delivery has no effects":
    createRoot proc(dispose: proc()) =
      let reg = newEditorControlRegistry("browser-bootstrap")
      let vm = createEditorVM()
      vm.workspaceId = "work"
      let browser = register(reg)
      vm.controlInstanceId = browser["instance"].getStr()
      let scope = reg.bindConversation(reg.validateBrowserScope(target(browser), browser["browserToken"].getStr()), "undelivered-chat")
      var queuedCommand = command(browser, "closed-before-delivery")
      queuedCommand["expectedRevision"] = vm.controlSnapshot()["revision"]
      check rpc(reg, "editor.command", queuedCommand, scope.token)["result"]["status"].getStr == "queued"
      let before = vm.controlState()
      reg.revokeConversation("undelivered-chat")
      let notification = rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"][0]
      let closed = vm.deliverControlOperation(notification)
      check closed["error"].getStr == "conversation_closed"
      check vm.controlState() == before
      check vm.viewport.val.slug == "desktop"
      check vm.deliverControlOperation(notification) == closed
      var ack = target(browser)
      var contradictory = closed.copy()
      contradictory["status"] = %"applied"
      contradictory.delete("error")
      ack["operation"] = contradictory
      check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["error"].getStr == "conversation_closed"
      check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 1
      ack["operation"] = closed
      check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["error"].getStr == "conversation_closed"
      check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 0
      check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["error"].getStr == "conversation_closed"
      ack["operation"] = contradictory
      check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["error"].getStr == "conversation_closed"
      check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 0
      check vm.controlState() == before
      dispose()

  test "approval survives response loss until application ACK and decisions are idempotent":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let queued = rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["result"]
    var pending = queued.copy()
    pending["status"] = %"pending"
    var ack = target(browser)
    ack["operation"] = pending
    discard rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())
    var decision = target(browser)
    decision["operationId"] = %"op1"
    decision["approve"] = %true
    let approved = rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["result"]
    check approved["status"].getStr == "approved"
    check rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["result"] == approved
    for index in 0 .. 1:
      let delivery = rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"]
      check delivery.len == 1
      check delivery[0] == approved
    decision["approve"] = %false
    check rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["error"]["message"].getStr == "approval_decision_conflict"
    var applied = pending.copy()
    applied["status"] = %"applied"
    ack["operation"] = applied
    let completed = rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]
    check completed["status"].getStr == "applied"
    check completed["approvalDecision"].getBool()
    check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 0
    decision["approve"] = %true
    check rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["result"] == completed
    check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"] == completed

  test "rejected decisions redeliver and revoked approval cannot recover into application":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let scope = reg.bindConversation(reg.validateBrowserScope(target(browser), browser["browserToken"].getStr()), "chat")
    for id in ["deny", "close"]:
      let queued = rpc(reg, "editor.command", command(browser, id), scope.token)["result"]
      var pending = queued.copy()
      pending["status"] = %"pending"
      var ack = target(browser)
      ack["operation"] = pending
      discard rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())
      var decision = target(browser)
      decision["operationId"] = %id
      decision["approve"] = %(id == "close")
      let decided = rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["result"]
      check rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["result"] == decided
      if id == "deny":
        check decided["error"].getStr == "denied"
        let delivery = rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"]
        check delivery.len == 1
        check delivery[0] == decided
        decision["approve"] = %true
        check rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["error"]["message"].getStr == "approval_decision_conflict"
        pending["status"] = %"rejected"
        pending["error"] = %"denied"
        ack["operation"] = pending
        discard rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())
      else:
        reg.revokeConversation("chat")
        check rpc(reg, "editor.approve", decision, browser["browserToken"].getStr())["result"]["error"].getStr == "conversation_closed"
        let delivered = rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"]
        check delivered.len == 1
        check delivered[0]["status"].getStr == "rejected"
        check delivered[0]["error"].getStr == "conversation_closed"
        pending["status"] = %"applied"
        ack["operation"] = pending
        check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["error"].getStr == "conversation_closed"
        # The late applied ACK cannot suppress a closure notification it did
        # not consume. A matching browser rejection ACK terminates redelivery.
        check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 1
        ack["operation"] = delivered[0]
        let acknowledged = rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]
        check acknowledged["status"].getStr == "rejected"
        check acknowledged["error"].getStr == "conversation_closed"
        check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 0
  test "agent and absent credentials cannot register or gain browser authority":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    for token in ["", browser["controlToken"].getStr(), "bad"]:
      check rpc(reg, "editor.register", %* {"workspace": "work"}, token)["error"]["message"].getStr == "browser_bootstrap_required"
    for methodName in ["editor.poll", "editor.ack", "editor.disconnect", "editor.approve", "editor.preference"]:
      check rpc(reg, methodName, target(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "browser_credential_required"

  test "queue is observable without being applied and lost ACK retry deduplicates":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let request = command(browser)
    let queued = rpc(reg, "editor.command", request, browser["controlToken"].getStr())["result"]
    check queued["status"].getStr == "queued"
    check rpc(reg, "editor.command", request, browser["controlToken"].getStr())["result"] == queued
    var poll = target(browser)
    poll["state"] = %* {"revision": 0}
    let delivery = rpc(reg, "editor.poll", poll, browser["browserToken"].getStr())["result"]["commands"]
    check delivery.len == 1
    var completed = delivery[0].copy()
    completed["status"] = %"applied"
    completed["revision"] = %1
    var ack = target(browser)
    ack["operation"] = completed
    ack["state"] = %* {"revision": 1}
    check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"] == completed
    check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"] == completed
    check rpc(reg, "editor.command", request, browser["controlToken"].getStr())["result"] == completed
    check rpc(reg, "editor.state", target(browser), browser["controlToken"].getStr())["result"]["revision"].getInt == 1
    # A poll sent before the ACK may arrive afterwards; its older snapshot must
    # not make the next CLI command target a superseded revision.
    discard rpc(reg, "editor.poll", poll, browser["browserToken"].getStr())
    check rpc(reg, "editor.state", target(browser), browser["controlToken"].getStr())["result"]["revision"].getInt == 1

  test "changed duplicate payload and forged ACK are rejected":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    var request = command(browser)
    let queued = rpc(reg, "editor.command", request, browser["controlToken"].getStr())["result"]
    request["viewport"] = %"tablet"
    check rpc(reg, "editor.command", request, browser["controlToken"].getStr())["error"]["message"].getStr == "command_id_collision"
    var ack = target(browser)
    var bad = queued.copy()
    bad["request"]["viewport"] = %"tablet"
    bad["status"] = %"applied"
    ack["operation"] = bad
    check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["error"]["message"].getStr == "acknowledgement_request_mismatch"

  test "instance identity epoch and credentials cannot cross tabs":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let first = register(reg)
    let second = register(reg)
    check first["instance"] != second["instance"]
    check rpc(reg, "editor.command", command(second), first["controlToken"].getStr())["error"]["message"].getStr == "credential_scope_mismatch"
    var stale = command(first)
    stale["epoch"] = second["epoch"]
    check rpc(reg, "editor.command", stale, first["controlToken"].getStr())["error"]["message"].getStr == "stale_connection_epoch"
    stale = command(first)
    stale["workspace"] = %"other"
    check rpc(reg, "editor.command", stale, first["controlToken"].getStr())["error"]["message"].getStr == "wrong_workspace"
    stale.delete("instance")
    check rpc(reg, "editor.command", stale, first["controlToken"].getStr())["error"]["message"].getStr == "ambiguous_target: explicit instance required"

  test "conversation credentials cannot observe another chat operation":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let scope = reg.validateBrowserScope(target(browser), browser["browserToken"].getStr())
    let chatA = reg.bindConversation(scope, "chatA")
    let chatB = reg.bindConversation(scope, "chatB")
    check rpc(reg, "editor.command", command(browser), chatA.token)["result"]["status"].getStr == "queued"
    var wait = target(browser)
    wait["operationId"] = %"op1"
    check rpc(reg, "editor.wait", wait, chatA.token)["result"]["request"]["conversation"].getStr == "chatA"
    check rpc(reg, "editor.wait", wait, chatB.token)["error"]["message"].getStr == "operation_scope_mismatch"
    reg.revokeConversation("chatA")
    check rpc(reg, "editor.command", command(browser, "later"), chatA.token)["error"]["message"].getStr == "invalid_control_credential"

  test "disconnection revokes old epoch and does not target replacement tab":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let old = register(reg)
    check rpc(reg, "editor.disconnect", target(old), old["browserToken"].getStr())["result"]["disconnected"].getBool
    check rpc(reg, "editor.poll", target(old), old["browserToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    let replacement = register(reg)
    check rpc(reg, "editor.command", command(old), old["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.poll", target(replacement), replacement["browserToken"].getStr())["result"]["commands"].len == 0

  test "real lease timeout denies agents and only exact mounted browser can resume":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.poll", target(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "browser_credential_required"
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 0
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["result"]["status"].getStr == "queued"

  test "the exact tab's session admission renews its expired lease":
    # A stalled tab's first request after the stall may be a chat session
    # rather than a poll. Its browser credential renews the lease just as a
    # poll does, with the same identity and scoped agent authority.
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    let scope = reg.validateBrowserScope(target(browser), browser["browserToken"].getStr(), renewLease = true)
    check scope.instance == browser["instance"].getStr and scope.epoch == browser["epoch"].getStr
    check reg.bindConversation(scope, "chat").token.len > 0
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["result"]["status"].getStr == "queued"

  test "another tab, an agent or a stale identity cannot renew or use an expired lease":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let first = register(reg)
    let second = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    # The second tab is live again; its credential still has no authority over the first.
    check rpc(reg, "editor.poll", target(second), second["browserToken"].getStr())["result"]["commands"].len == 0
    check refusal(proc() = discard reg.validateBrowserScope(target(first), second["browserToken"].getStr(), renewLease = true)) == "browser_credential_required"
    check refusal(proc() = discard reg.validateBrowserScope(target(first), first["controlToken"].getStr(), renewLease = true)) == "browser_credential_required"
    check refusal(proc() = discard reg.validateBrowserScope(target(first), "", renewLease = true)) == "browser_credential_required"
    check refusal(proc() = discard reg.validateBrowserScope(target(second), first["browserToken"].getStr(), renewLease = true)) == "browser_credential_required"
    var crossed = target(first)
    crossed["epoch"] = second["epoch"]
    check refusal(proc() = discard reg.validateBrowserScope(crossed, first["browserToken"].getStr(), renewLease = true)) == "stale_connection_epoch"
    crossed = target(first)
    crossed["workspace"] = %"other"
    check refusal(proc() = discard reg.validateBrowserScope(crossed, first["browserToken"].getStr(), renewLease = true)) == "wrong_workspace"
    crossed = target(first)
    crossed["instance"] = %"forged"
    check refusal(proc() = discard reg.validateBrowserScope(crossed, first["browserToken"].getStr(), renewLease = true)) == "stale_instance"
    # None of those attempts renewed the first tab's lease.
    check rpc(reg, "editor.command", command(first), first["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check refusal(proc() = discard reg.bindConversation(scopeOf(first), "chat")) == "disconnected_instance"

  test "a gone tab stays refused: no renewal keeps it expired and disconnection is final":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let silent = register(reg)
    let closed = register(reg)
    check rpc(reg, "editor.disconnect", target(closed), closed["browserToken"].getStr())["result"]["disconnected"].getBool
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    # A tab that sends nothing renews nothing: agents and new chats are refused.
    check rpc(reg, "editor.command", command(silent), silent["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check refusal(proc() = discard reg.bindConversation(scopeOf(silent), "chat")) == "disconnected_instance"
    # A disconnected tab cannot be revived by its own exact browser credential.
    check refusal(proc() = discard reg.validateBrowserScope(target(closed), closed["browserToken"].getStr(), renewLease = true)) == "disconnected_instance"
    check refusal(proc() = discard reg.bindConversation(scopeOf(closed), "chat")) == "disconnected_instance"

  test "a non-renewing browser route still refuses an expired lease and does not renew it":
    # Renewal is opt-in for session admission. Any other caller of
    # validateBrowserScope keeps requiring a live lease.
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check refusal(proc() = discard reg.validateBrowserScope(target(browser), browser["browserToken"].getStr())) == "disconnected_instance"
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check refusal(proc() = discard reg.bindConversation(scopeOf(browser), "chat")) == "disconnected_instance"

  test "re-registration retires the identity it replaces even when the disconnect was lost":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let old = register(reg, "a")
    let chat = reg.bindConversation(reg.validateBrowserScope(target(old), old["browserToken"].getStr()), "chat")
    # The workspace switch's disconnect never arrives; the new registration names the old identity.
    var replaces = target(old)
    replaces["browserToken"] = old["browserToken"]
    let fresh = rpc(reg, "editor.register", %* {"workspace": "b", "state": {"revision": 0}, "replaces": replaces},
      "browser-bootstrap")["result"]
    check fresh["instance"] != old["instance"]
    check refusal(proc() = discard reg.validateBrowserScope(target(old), old["browserToken"].getStr(), renewLease = true)) == "disconnected_instance"
    check rpc(reg, "editor.poll", target(old), old["browserToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.command", command(old), chat.token)["error"]["message"].getStr == "disconnected_instance"
    # Its scoped agent credentials are withdrawn, as by an explicit disconnect.
    check refusal(proc() = discard reg.rebindConversation(chat, "resurrected")) == "revoked_control_scope"
    check rpc(reg, "editor.poll", target(fresh), fresh["browserToken"].getStr())["result"]["commands"].len == 0

  test "only the replaced identity's exact credential retires it; a bad claim never blocks registration":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let victim = register(reg)
    let other = register(reg)
    let exact = victim["browserToken"].getStr()
    # Only an exact, whole credential retires: empty, missing, truncated, a
    # prefix and a non-string are each a bad claim. An agent can hold the
    # bootstrap and its tab's identity, so this comparison is what keeps it
    # from retiring that tab.
    for (field, value) in [("browserToken", other["browserToken"]), ("browserToken", victim["controlToken"]),
        ("browserToken", %""), ("browserToken", %exact[0 ..< exact.len - 1]), ("browserToken", %exact[0 ..< 1]),
        ("browserToken", %(exact & "0")), ("browserToken", %0), ("browserToken", newJNull()),
        ("epoch", other["epoch"]), ("workspace", %"elsewhere")]:
      var claim = target(victim)
      claim["browserToken"] = victim["browserToken"]
      claim[field] = value
      let fresh = rpc(reg, "editor.register", %* {"workspace": "work", "state": {"revision": 0}, "replaces": claim},
        "browser-bootstrap")
      check fresh{"result"}{"instance"}.getStr.len > 0
    block missingToken:
      let claim = target(victim)
      let fresh = rpc(reg, "editor.register", %* {"workspace": "work", "state": {"revision": 0}, "replaces": claim},
        "browser-bootstrap")
      check fresh{"result"}{"instance"}.getStr.len > 0
    for claim in [%"not-an-object", %* {"instance": "unknown", "browserToken": "x"}]:
      check rpc(reg, "editor.register", %* {"workspace": "work", "state": {"revision": 0}, "replaces": claim},
        "browser-bootstrap"){"result"}{"instance"}.getStr.len > 0
    check rpc(reg, "editor.poll", target(victim), victim["browserToken"].getStr())["result"]["commands"].len == 0
    check rpc(reg, "editor.command", command(victim), victim["controlToken"].getStr())["result"]["status"].getStr == "queued"

  test "unknown request fields never enter stored operation activity":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    var bad = command(browser)
    bad["credential"] = %"private-marker"
    check rpc(reg, "editor.command", bad, browser["controlToken"].getStr())["error"]["message"].getStr == "unknown_command_field"
    check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"].len == 0

  test "malformed envelopes never raise native defects":
    let reg = newEditorControlRegistry("browser-bootstrap")
    for request in [newJNull(), %1, %"scalar", newJArray(), newJObject(),
        %* {"jsonrpc": "2.0", "id": 1},
        %* {"jsonrpc": "2.0", "id": 1, "method": nil, "params": {}},
        %* {"jsonrpc": "2.0", "id": 1, "method": "editor.register", "params": nil},
        %* {"jsonrpc": "2.0", "id": [], "method": "editor.register", "params": {}},
        %* {"jsonrpc": "2.0", "id": 1, "method": 4, "params": {}},
        %* {"jsonrpc": "2.0", "id": 1, "method": "editor.register", "params": []}]:
      check reg.rpcDispatch(request, "browser-bootstrap")["error"]["code"].getInt == -32600
    let browser = register(reg)
    for key in ["workspace", "instance", "epoch", "commandId", "command", "viewport", "target", "expectedRevision", "focus", "highlight", "select"]:
      var bad = command(browser)
      bad[key] = newJArray()
      check rpc(reg, "editor.command", bad, browser["controlToken"].getStr()).hasKey("error")
    check rpc(reg, "editor.state", target(browser), browser["controlToken"].getStr()).hasKey("result")

  test "closed pending approval cannot obtain application authorization":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let scope = reg.validateBrowserScope(target(browser), browser["browserToken"].getStr())
    let chat = reg.bindConversation(scope, "chat")
    var operation = rpc(reg, "editor.command", command(browser), chat.token)["result"]
    operation["status"] = %"pending"
    var ack = target(browser)
    ack["operation"] = operation
    check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["status"].getStr == "pending"
    reg.revokeConversation("chat")
    var approve = target(browser)
    approve["operationId"] = %"op1"
    approve["approve"] = %true
    check rpc(reg, "editor.approve", approve, browser["browserToken"].getStr())["error"]["message"].getStr == "operation_not_pending"
    check rpc(reg, "editor.poll", target(browser), browser["browserToken"].getStr())["result"]["commands"][0]["error"].getStr == "conversation_closed"

suite "Source transaction authorization":
  test "only matching browser operation with current source permissions can run a producer":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    var build = target(browser)
    build["commandId"] = %"source-build"
    build["command"] = %"build"
    build["expectedRevision"] = %0
    let queued = rpc(reg, "editor.command", build, browser["controlToken"].getStr())["result"]
    var authorization = target(browser)
    authorization["operationId"] = %"source-build"
    check rpc(reg, "editor.source-authorize", authorization, browser["controlToken"].getStr())["error"]["message"].getStr() == "browser_credential_required"
    check rpc(reg, "editor.source-authorize", authorization, browser["browserToken"].getStr())["error"]["message"].getStr() == "source_permission_denied"
    var ack = target(browser)
    var running = queued.copy()
    running["status"] = %"running"
    ack["operation"] = running
    ack["state"] = %* {"revision":1, "permissions":{"writeSource":true,"createStory":true}}
    check rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())["result"]["status"].getStr() == "running"
    check rpc(reg, "editor.source-authorize", authorization, browser["browserToken"].getStr())["result"] == queued["request"]
    var query = target(browser)
    query["operationId"] = %"source-build"
    check rpc(reg, "editor.wait", query, browser["controlToken"].getStr())["result"]["sourcePhase"].getStr() == "waiting"
    authorization["admit"] = %true
    check rpc(reg, "editor.source-authorize", authorization, browser["browserToken"].getStr())["result"] == queued["request"]
    check rpc(reg, "editor.wait", query, browser["controlToken"].getStr())["result"]["sourcePhase"].getStr() == "admitted"
    discard rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())
    check rpc(reg, "editor.wait", query, browser["controlToken"].getStr())["result"]["sourcePhase"].getStr() == "admitted"
    running["status"] = %"failed"
    ack["operation"] = running
    discard rpc(reg, "editor.ack", ack, browser["browserToken"].getStr())
    check rpc(reg, "editor.source-authorize", authorization, browser["browserToken"].getStr())["error"]["message"].getStr() == "source_operation_not_running"

  test "typed creation fields cannot carry scalar or null values":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    for invalid in [%42, newJNull(), %true]:
      var request = command(browser, "bad-creation")
      request["command"] = %"create-story"
      request["component"] = invalid
      check rpc(reg, "editor.command", request, browser["controlToken"].getStr())["error"]["message"].getStr() == "invalid_command_field_type"

proc inspectorSource(browser: JsonNode; id = "inspector-1"; revision = 4): JsonNode =
  result = target(browser)
  result["state"] = %* {"revision": revision, "storyId": "Card / ready", "selection": "action", "viewportWidth":1440, "permissions": {"writeSource": true}}
  result["request"] = %* {"commandId": id, "command": "inspector-edit", "storyId": "Card / ready",
    "target": "action", "schemaKey": "style.action", "property": "width", "value": "150px",
    "expectedValue": "120px", "expectedSourceHash": "0123456789012345678901234567890123456789",
    "expectedRevision": revision, "viewportWidth": 1440}

suite "browser-origin inspector source admission":
  test "only the current browser credential can submit; exact replay is idempotent":
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let submission = inspectorSource(browser)
    for invalid in ["", "wrong", browser["controlToken"].getStr()]:
      check rpc(registry,"editor.inspector-source",submission,invalid)["error"]["message"].getStr() == "browser_credential_required"
    let accepted = rpc(registry,"editor.inspector-source",submission,browser["browserToken"].getStr())["result"]
    check accepted["status"].getStr() == "running"
    check rpc(registry,"editor.inspector-source",submission,browser["browserToken"].getStr())["result"] == accepted
    check rpc(registry,"editor.poll",target(browser),browser["browserToken"].getStr())["result"]["commands"].len == 0
    let collision = submission.copy()
    collision["request"]["value"] = %"160px"
    check rpc(registry,"editor.inspector-source",collision,browser["browserToken"].getStr())["error"]["message"].getStr() == "command_id_collision"

  test "unknown paths, missing fields and malformed field types cannot be admitted":
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let unknown = inspectorSource(browser)
    unknown["request"]["file"] = %"../other.nim"
    check rpc(registry,"editor.inspector-source",unknown,browser["browserToken"].getStr())["error"]["message"].getStr() == "unknown_inspector_source_field"
    for key in ["commandId","command","storyId","target","schemaKey","property","value","expectedValue","expectedSourceHash","expectedRevision","viewportWidth"]:
      let missing = inspectorSource(browser)
      missing["request"].delete(key)
      check rpc(registry,"editor.inspector-source",missing,browser["browserToken"].getStr())["error"]["message"].getStr() == "missing_inspector_source_field"
      for malformed in [newJNull(), %true, newJArray(), newJObject()]:
        let request = inspectorSource(browser)
        request["request"][key] = malformed
        check rpc(registry,"editor.inspector-source",request,browser["browserToken"].getStr())["error"]["message"].getStr() == "invalid_inspector_source_field_type"
    let viewport = inspectorSource(browser)
    viewport["request"]["viewportWidth"] = %0
    check rpc(registry,"editor.inspector-source",viewport,browser["browserToken"].getStr())["error"]["message"].getStr() == "invalid_inspector_viewport"

  test "an undo's expected priority is admitted as important or normal only":
    # A priority changed since staging is checked: an undo or redo of a
    # native edit sends the priority its write reported; the worker refuses a
    # change since. Anything else is refused at admission.
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let credential = browser["browserToken"].getStr()
    for (id, priority) in [("priority-1", "important"), ("priority-2", "normal")]:
      let admitted = inspectorSource(browser, id)
      admitted["request"]["expectedPriority"] = %priority
      let reply = rpc(registry,"editor.inspector-source",admitted,credential)
      check reply{"error"} == nil
      check reply{"result", "status"}.getStr() == "running"
    for malformed in [%"IMPORTANT", %"", %1, newJNull(), %true]:
      let refused = inspectorSource(browser, "priority-bad")
      refused["request"]["expectedPriority"] = malformed
      check rpc(registry,"editor.inspector-source",refused,credential)["error"]["message"].getStr() == "invalid_inspector_source_field_type"

  test "a removal's undo receipt is admitted only in its exact shape":
    # Reset / Fill Delete remove a declaration (empty value); undo hands the
    # native writer the removal's line receipt (editor spec "Universal
    # Patterns": undo puts back exactly the line it removed).
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let credential = browser["browserToken"].getStr()
    let removal = inspectorSource(browser, "removal-1")
    removal["request"]["value"] = %""
    let removalReply = rpc(registry,"editor.inspector-source",removal,credential)
    check removalReply{"error"} == nil
    check removalReply{"result", "status"}.getStr() == "running"
    proc receipt(): JsonNode =
      %* {"file": "stories.nim", "offset": 12, "before": "#action { width:120px; }\n",
        "after": "#action { }\n", "unique": true,
        "afterHash": "0123456789012345678901234567890123456789"}
    let restore = inspectorSource(browser, "restore-1")
    restore["request"]["expectedValue"] = %""
    restore["request"]["restoreWrite"] = receipt()
    let restoreReply = rpc(registry,"editor.inspector-source",restore,credential)
    check restoreReply{"error"} == nil
    check restoreReply{"result", "status"}.getStr() == "running"
    var malformed: seq[JsonNode] = @[%"stories.nim", newJNull(), newJArray()]
    for (key, value) in [("file", %1), ("offset", %"12"), ("offset", %(-1)),
        ("before", %1), ("after", newJNull()), ("unique", %"true"),
        ("afterHash", %"short"), ("extra", %"field")]:
      var shape = receipt()
      shape[key] = value
      malformed.add shape
    var missing = receipt()
    missing.delete("afterHash")
    malformed.add missing
    for index, shape in malformed:
      let request = inspectorSource(browser, "restore-bad-" & $index)
      request["request"]["restoreWrite"] = shape
      check rpc(registry,"editor.inspector-source",request,credential)["error"]["message"].getStr() == "invalid_inspector_source_field_type"

  test "the preview's condition answers are admitted only bounded and well formed":
    # The edit target at a width honours the preview's conditions: an edit
    # carries the preview's matchMedia / CSS.supports answers ({prelude:
    # holds}); the native worker checks the same bounds again
    # (`validEditConditions`).
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let credential = browser["browserToken"].getStr()
    let good = inspectorSource(browser, "conditions-good")
    good["request"]["conditions"] = %*{"@media (prefers-color-scheme: dark)": true,
      "@SUPPORTS (display: grid)": false}
    check rpc(registry,"editor.inspector-source",good,credential){"error"} == nil
    var many = newJObject()
    for index in 0 ..< maxEditConditionAnswers: many["@media (min-width: " & $index & "px)"] = %true
    let atCap = inspectorSource(browser, "conditions-cap")
    atCap["request"]["conditions"] = many
    check rpc(registry,"editor.inspector-source",atCap,credential){"error"} == nil
    var tooMany = many.copy()
    tooMany["@media (min-width: 9999px)"] = %false
    var bad: seq[JsonNode] = @[%"@media print", newJArray(), tooMany,
      %*{"@layer base": true}, %*{"@container (min-width: 1px)": true},
      %*{"@mediafoo (x)": true}, %*{"(max-width: 1px)": true},
      %*{"@media print": "true"}, %*{"@media print": 1}]
    var long = newJObject()
    long["@media " & "(min-width: 1px) and ".repeat(30)] = %true
    check long.len == 1
    bad.add long
    for index, conditions in bad:
      let request = inspectorSource(browser, "conditions-bad-" & $index)
      request["request"]["conditions"] = conditions
      check rpc(registry,"editor.inspector-source",request,credential)["error"]["message"].getStr() ==
        "invalid_inspector_source_conditions"
    check validEditConditions(tooMany).contains("at most 64")
    check validEditConditions(%*{"@layer base": true}).contains("@media or @supports")
    check validEditConditions(long).contains("512 bytes")

  test "selection, story and revision changes prevent admission":
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    for (key, value) in [("target", "other"), ("storyId", "Other / story")]:
      let request = inspectorSource(browser)
      request["request"][key] = %value
      check rpc(registry,"editor.inspector-source",request,browser["browserToken"].getStr())["error"]["message"].getStr() == "stale_inspector_source_target"
    let request = inspectorSource(browser)
    request["request"]["expectedRevision"] = %3
    check rpc(registry,"editor.inspector-source",request,browser["browserToken"].getStr())["error"]["message"].getStr() == "stale_inspector_source_target"

  test "waiting viewport changes refuse admission while admitted work keeps original viewport":
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let credential = browser["browserToken"].getStr()
    let submitted = inspectorSource(browser)
    discard rpc(registry,"editor.inspector-source",submitted,credential)
    let authorization = target(browser)
    authorization["operationId"] = %"inspector-1"
    authorization["admit"] = %false
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"] == submitted["request"]
    let poll = target(browser)
    poll["state"] = submitted["state"].copy()
    poll["state"]["viewportWidth"] = %720
    discard rpc(registry,"editor.poll",poll,credential)
    authorization["admit"] = %true
    check rpc(registry,"editor.source-authorize",authorization,credential)["error"]["message"].getStr() == "stale_inspector_source_target"
    poll["state"]["viewportWidth"] = %1440
    discard rpc(registry,"editor.poll",poll,credential)
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"] == submitted["request"]
    poll["state"]["viewportWidth"] = %720
    discard rpc(registry,"editor.poll",poll,credential)
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"]["viewportWidth"].getInt() == 1440

  test "waiting source work rechecks selection; admitted work retains its captured original target":
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let credential = browser["browserToken"].getStr()
    let submitted = inspectorSource(browser)
    discard rpc(registry,"editor.inspector-source",submitted,credential)
    let authorization = target(browser)
    authorization["operationId"] = %"inspector-1"
    authorization["admit"] = %false
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"] == submitted["request"]
    let poll = target(browser)
    poll["state"] = %* {"revision":5,"storyId":"Card / ready","selection":"other","permissions":{"writeSource":true}}
    discard rpc(registry,"editor.poll",poll,credential)
    authorization["admit"] = %true
    check rpc(registry,"editor.source-authorize",authorization,credential)["error"]["message"].getStr() == "stale_inspector_source_target"
    let second = inspectorSource(browser,"inspector-2",6)
    discard rpc(registry,"editor.inspector-source",second,credential)
    authorization["operationId"] = %"inspector-2"
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"] == second["request"]
    poll["state"]["revision"] = %7
    discard rpc(registry,"editor.poll",poll,credential)
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"]["target"].getStr() == "action"
    authorization["operationId"] = %"unregistered"
    check rpc(registry,"editor.source-authorize",authorization,credential)["error"]["message"].getStr() == "unknown_operation"

suite "browser-origin binding metadata admission":
  test "sidecar writes require browser credential current target and permission again at admission":
    let registry = newEditorControlRegistry("browser-bootstrap")
    let browser = register(registry)
    let credential = browser["browserToken"].getStr()
    var submission = inspectorSource(browser, "bindings-1")
    submission["request"] = %* {"commandId": "bindings-1", "command": "bindings-save",
      "storyId": "Card / ready", "target": "action", "viewportWidth": 1440,
      "expectedRevision": 4, "expectedBindingHash": "0123456789012345678901234567890123456789",
      "bindingSidecar": "{\"version\":1,\"variableBindings\":[],\"variableBindingHistory\":[]}"}
    for invalid in ["", "wrong", browser["controlToken"].getStr()]:
      check rpc(registry,"editor.bindings-source",submission,invalid)["error"]["message"].getStr() == "browser_credential_required"
    var denied = submission.copy()
    denied["state"]["permissions"]["writeSource"] = %false
    check rpc(registry,"editor.bindings-source",denied,credential)["error"]["message"].getStr() == "source_permission_denied"
    let accepted = rpc(registry,"editor.bindings-source",submission,credential)["result"]
    check accepted["status"].getStr() == "running"
    check rpc(registry,"editor.bindings-source",submission,credential)["result"] == accepted
    var collision = submission.copy()
    collision["request"]["bindingSidecar"] = %"different metadata"
    check rpc(registry,"editor.bindings-source",collision,credential)["error"]["message"].getStr() == "command_id_collision"
    var staleRevision = submission.copy()
    staleRevision["request"]["commandId"] = %"bindings-stale"
    staleRevision["request"]["expectedRevision"] = %3
    check rpc(registry,"editor.bindings-source",staleRevision,credential)["error"]["message"].getStr() == "stale_inspector_source_target"
    var unknown = submission.copy()
    unknown["request"]["file"] = %"../outside.json"
    check rpc(registry,"editor.bindings-source",unknown,credential)["error"]["message"].getStr() == "unknown_binding_source_field"
    for field in ["expectedBindingHash", "bindingSidecar", "expectedRevision"]:
      var missing = submission.copy()
      missing["request"].delete(field)
      check rpc(registry,"editor.bindings-source",missing,credential)["error"]["message"].getStr() == "missing_binding_source_field"
    var authorization = target(browser)
    authorization["operationId"] = %"bindings-1"
    authorization["admit"] = %false
    check rpc(registry,"editor.source-authorize",authorization,credential)["result"] == submission["request"]
    var poll = target(browser)
    poll["state"] = submission["state"].copy()
    poll["state"]["revision"] = %5
    poll["state"]["permissions"]["writeSource"] = %false
    discard rpc(registry,"editor.poll",poll,credential)
    authorization["admit"] = %true
    check rpc(registry,"editor.source-authorize",authorization,credential)["error"]["message"].getStr() == "source_permission_denied"
    poll["state"]["permissions"]["writeSource"] = %true
    poll["state"]["selection"] = %"another-element"
    discard rpc(registry,"editor.poll",poll,credential)
    check rpc(registry,"editor.source-authorize",authorization,credential)["error"]["message"].getStr() == "stale_inspector_source_target"

# Reviewer-authored adversarial checks for session-admission renewal (UX-M3
# lease review), adopted unchanged except that the session-admission calls
# now opt into renewal explicitly.
suite "reviewer: lease renewal at session admission":
  test "a conversation-bound agent token cannot renew an expired lease":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let tab = register(reg)
    let bound = reg.bindConversation(reg.validateBrowserScope(target(tab), tab["browserToken"].getStr(), renewLease = true), "chat")
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check refusal(proc() = discard reg.validateBrowserScope(target(tab), bound.token, renewLease = true)) == "browser_credential_required"
    check rpc(reg, "editor.command", command(tab), bound.token)["error"]["message"].getStr == "disconnected_instance"

  test "bootstrap credential cannot renew an expired lease":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let tab = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check refusal(proc() = discard reg.validateBrowserScope(target(tab), "browser-bootstrap", renewLease = true)) == "browser_credential_required"
    check rpc(reg, "editor.command", command(tab), tab["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"

  test "workspace switch: old identity disconnected, new one live; old creds cannot revive old":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let old = register(reg, "a")
    check rpc(reg, "editor.disconnect", target(old), old["browserToken"].getStr())["result"]["disconnected"].getBool
    let fresh = register(reg, "b")
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check refusal(proc() = discard reg.validateBrowserScope(target(old), old["browserToken"].getStr(), renewLease = true)) == "disconnected_instance"
    # The old tab credential cannot reach the new identity either.
    check refusal(proc() = discard reg.validateBrowserScope(target(fresh), old["browserToken"].getStr(), renewLease = true)) == "browser_credential_required"
    var mixed = target(fresh)
    mixed["workspace"] = %"a"
    check refusal(proc() = discard reg.validateBrowserScope(mixed, fresh["browserToken"].getStr(), renewLease = true)) == "wrong_workspace"
    # The new tab's own credential renews only its own identity.
    discard reg.validateBrowserScope(target(fresh), fresh["browserToken"].getStr(), renewLease = true)
    check rpc(reg, "editor.command", command(fresh), fresh["controlToken"].getStr())["result"]["status"].getStr == "queued"

  test "disconnect landing between admission and binding refuses the binding":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let tab = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    let scope = reg.validateBrowserScope(target(tab), tab["browserToken"].getStr(), renewLease = true)
    check rpc(reg, "editor.disconnect", target(tab), tab["browserToken"].getStr())["result"]["disconnected"].getBool
    check refusal(proc() = discard reg.bindConversation(scope, "chat")) == "disconnected_instance"
    check refusal(proc() = discard reg.validateBrowserScope(target(tab), tab["browserToken"].getStr(), renewLease = true)) == "disconnected_instance"

  test "renewal does not extend other browser RPCs past expiry by itself (ack still needs live lease or renewal)":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let tab = register(reg)
    sleep(int(BrowserLeaseSeconds * 1000) + 100)
    check rpc(reg, "editor.preference", target(tab), tab["browserToken"].getStr()){"error"}{"message"}.getStr == "disconnected_instance"
    discard reg.validateBrowserScope(target(tab), tab["browserToken"].getStr(), renewLease = true)
    check rpc(reg, "editor.preference", target(tab), tab["browserToken"].getStr()){"error"}{"message"}.getStr != "disconnected_instance"

# A tab whose poll loop stalled past the lease still owns its source writes:
# the edit or undo it starts carries its exact browser credential, which
# renews the lease the way its poll would. Real registry, real credentials and
# a real lease expiry (waited out, not edited).
proc sourceAuthorization(browser: JsonNode; id: string; admit: JsonNode = %false): JsonNode =
  result = target(browser)
  result["operationId"] = %id
  if admit != nil: result["admit"] = admit
proc undoOf(browser: JsonNode; id: string): JsonNode =
  result = inspectorSource(browser, id)
  result["request"]["value"] = %"120px"
  result["request"]["expectedValue"] = %"150px"
  result["request"]["restoreWrite"] = %* {"file": "stories.nim", "offset": 10, "before": "  width:120px;\n",
    "after": "", "unique": true, "afterHash": "0123456789012345678901234567890123456789"}
proc bindingsSave(browser: JsonNode; id: string): JsonNode =
  result = inspectorSource(browser, id)
  result["request"] = %* {"commandId": id, "command": "bindings-save",
    "storyId": "Card / ready", "target": "action", "viewportWidth": 1440,
    "expectedRevision": 4, "expectedBindingHash": "0123456789012345678901234567890123456789",
    "bindingSidecar": "{\"version\":1,\"variableBindings\":[],\"variableBindingHistory\":[]}"}
proc expire() = sleep(int(BrowserLeaseSeconds * 1000) + 100)

suite "source writes after a stall past the browser lease":
  test "a stalled tab's edit, then its undo, are admitted and renew the lease":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let credential = browser["browserToken"].getStr()
    for (id, submission) in [("edit-1", inspectorSource(browser, "edit-1")), ("undo-1", undoOf(browser, "undo-1"))]:
      expire()
      check rpc(reg, "editor.command", command(browser, "agent-" & id), browser["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
      # The edit's admission, then the launcher's authorization and, after the
      # project lock, its admission, all as /api/editor/source/operation makes them.
      check rpc(reg, "editor.inspector-source", submission, credential)["result"]["status"].getStr == "running"
      check rpc(reg, "editor.source-authorize", sourceAuthorization(browser, id), credential)["result"] == submission["request"]
      check rpc(reg, "editor.source-authorize", sourceAuthorization(browser, id, %true), credential)["result"] == submission["request"]
      check rpc(reg, "editor.command", command(browser, "agent-" & id), browser["controlToken"].getStr())["result"]["status"].getStr == "queued"

  test "a stalled tab's binding metadata save is admitted and renews the lease":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    expire()
    check rpc(reg, "editor.bindings-source", bindingsSave(browser, "bindings-1"), browser["browserToken"].getStr())["result"]["status"].getStr == "running"
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["result"]["status"].getStr == "queued"

  test "another tab, an agent, an empty token or a disconnected tab cannot renew through a source write":
    let reg = newEditorControlRegistry("browser-bootstrap")
    let tab = register(reg)
    let other = register(reg)
    let closed = register(reg)
    let chat = reg.bindConversation(reg.validateBrowserScope(target(tab), tab["browserToken"].getStr()), "chat")
    # An operation the tab registered while live, for the authorization probes.
    check rpc(reg, "editor.inspector-source", inspectorSource(tab, "live-1"), tab["browserToken"].getStr())["result"]["status"].getStr == "running"
    check rpc(reg, "editor.disconnect", target(closed), closed["browserToken"].getStr())["result"]["disconnected"].getBool
    expire()
    check rpc(reg, "editor.poll", target(other), other["browserToken"].getStr())["result"]["commands"].len == 0
    for token in [other["browserToken"].getStr(), tab["controlToken"].getStr(), chat.token, "browser-bootstrap", ""]:
      check rpc(reg, "editor.inspector-source", inspectorSource(tab, "foreign-1"), token)["error"]["message"].getStr == "browser_credential_required"
      check rpc(reg, "editor.bindings-source", bindingsSave(tab, "foreign-2"), token)["error"]["message"].getStr == "browser_credential_required"
      check rpc(reg, "editor.source-authorize", sourceAuthorization(tab, "live-1"), token)["error"]["message"].getStr == "browser_credential_required"
    # None of them renewed the tab's lease.
    check rpc(reg, "editor.command", command(tab), tab["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.ack", target(tab), tab["browserToken"].getStr())["error"]["message"].getStr == "disconnected_instance"
    # A disconnected tab stays refused even with its own exact credential.
    let closedToken = closed["browserToken"].getStr()
    check rpc(reg, "editor.inspector-source", inspectorSource(closed, "closed-1"), closedToken)["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.bindings-source", bindingsSave(closed, "closed-2"), closedToken)["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.source-authorize", sourceAuthorization(closed, "closed-1"), closedToken)["error"]["message"].getStr == "disconnected_instance"
    # A stale epoch or forged instance is refused before anything is renewed.
    var crossed = inspectorSource(tab, "crossed-1")
    crossed["epoch"] = other["epoch"]
    check rpc(reg, "editor.inspector-source", crossed, tab["browserToken"].getStr())["error"]["message"].getStr == "stale_connection_epoch"
    check rpc(reg, "editor.command", command(tab), tab["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"

  test "the admission after the project lock never renews an expired lease":
    # The launcher's second authorization may follow a long wait for the
    # project lock, which the tab may not have outlived; it needs a live lease.
    let reg = newEditorControlRegistry("browser-bootstrap")
    let browser = register(reg)
    let credential = browser["browserToken"].getStr()
    check rpc(reg, "editor.inspector-source", inspectorSource(browser, "edit-1"), credential)["result"]["status"].getStr == "running"
    expire()
    for admit in [%true, %"yes", %1]:
      check rpc(reg, "editor.source-authorize", sourceAuthorization(browser, "edit-1", admit), credential)["error"]["message"].getStr == "disconnected_instance"
    check rpc(reg, "editor.command", command(browser), browser["controlToken"].getStr())["error"]["message"].getStr == "disconnected_instance"

  test "renewal is opt-in per browser method":
    for name in ["editor.poll", "editor.inspector-source", "editor.bindings-source"]:
      check renewsBrowserLease(name, newJObject())
    check renewsBrowserLease("editor.source-authorize", %* {"admit": false})
    check renewsBrowserLease("editor.source-authorize", newJObject())
    for params in [%* {"admit": true}, %* {"admit": "false"}, %* {"admit": nil}]:
      check not renewsBrowserLease("editor.source-authorize", params)
    for name in ["editor.ack", "editor.disconnect", "editor.preference", "editor.approve", "editor.command",
        "editor.state", "editor.wait", "editor.register", "editor.unknown"]:
      check not renewsBrowserLease(name, newJObject())

  test "a refused source write reads as an action, without the code":
    for (code, text) in {
        "disconnected_instance": "This tab lost its connection to the editor service. Reload the page, then make the change again.",
        "stale_instance": "This tab's editor session was replaced, for example by a newer tab or a project switch. Reload the page, then make the change again.",
        "browser_credential_required": "This tab is not authorized to write source. Reload the page, then make the change again.",
        "source_permission_denied": "This project does not allow this change.",
        "stale_inspector_source_target": "The selection, story or viewport changed before the change was saved. Make the change again.",
        sourceNotConnected: "The editor is not connected right now. Try again in a moment; if it fails again, reload the page.",
        sourceConnectionFailed: "The connection was lost before the editor could confirm this change. Reload the page to check it.",
        sourceReplyInvalid: "The editor could not confirm this change. Reload the page to check it.",
        # Codes without a sentence of their own never show either.
        sourceAdmissionFailed: "The request could not be completed. Try again; if it fails again, reload the page.",
        "unknown_operation": "The request could not be completed. Try again; if it fails again, reload the page."}:
      check sourceRefusalText(code) == text
    for code in ["stale_connection_epoch", "wrong_workspace"]:
      check sourceRefusalText(code) == sourceRefusalText("stale_instance")
    for passthrough in ["Source changed before the pending edit could be applied.", "Project compiler exceeded 120 seconds",
        "src/my_card.nim(3, 5) Error: undeclared identifier: 'my_name'", "Timeout", ""]:
      check sourceRefusalText(passthrough) == passthrough

  test "a refused source reply keeps the code beside the text":
    let refused = %* {"ok": false, "diagnostic": "disconnected_instance", "detail": 7}
    let shown = shownSourceReply(refused)
    check shown["code"].getStr == "disconnected_instance"
    check shown["diagnostic"].getStr == sourceRefusalText("disconnected_instance")
    check shown["detail"].getInt == 7
    # The reply itself is left alone: the ACK sends it.
    check refused == %* {"ok": false, "diagnostic": "disconnected_instance", "detail": 7}
    for same in [%* {"ok": true, "diagnostic": "disconnected_instance"}, %* {"ok": false},
        %* {"ok": false, "diagnostic": "Type mismatch in line 3."}, %* {"ok": false, "diagnostic": 4}]:
      check shownSourceReply(same) == same
