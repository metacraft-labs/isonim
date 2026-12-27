## test_design_review_agent_methods_fail_cleanly — the editor RPC methods an
## agent control credential may call (`AgentRpcMethods`) answer a JSON-RPC
## error, and the daemon keeps serving, whatever their inputs or the tab
## state they read lack (SEC-972).
##
## The claims, against the real daemon (`isonim-review serve
## --agent-routes-only`, bound on 127.0.0.1), every call made with an agent
## control credential and no launch token, as an agent makes it:
##
##   1. `editor.state`: a tab registered without a state, or with a state
##      that is null, an array, a number or a string, is answered
##      `instance_not_ready`; an object state is returned as it is.
##   2. `editor.capabilities`, `editor.stories`, `editor.elements`: the same
##      states are answered `instance_not_ready`, and an object state whose
##      key is missing, null, an object or a string is answered
##      `instance_state_incomplete: <key>`; an array is returned as it is.
##   3. `editor.instances`, `editor.command`, `editor.wait`: a missing or
##      mistyped target is answered an error; `editor.command` without a
##      `commandId`, with a mistyped one, with an unknown field or a
##      mistyped field, and `editor.wait` without an `operationId`, with a
##      mistyped or an unknown one, are answered an error.
##   4. Each of the seven, called without `params` or with `params` that is
##      null, an array or a string, is answered `invalid_request`.
##
## One test per method. After every refused call the daemon still answers a
## good one (the positive control of each test), so a refusal never ends the
## daemon.

import std/[httpclient, json, net, strutils, unittest]

import isonim/editor/design_review/daemon_token
import ./helpers/agent_routes_fixture

const
  Bootstrap = "agent-methods-browser-bootstrap"
  ListKeys = ["capabilities", "stories", "elements"]

proc post(port: int; body: string;
          headers: openArray[(string, string)]): JsonNode =
  ## The JSON-RPC reply to `body`, or nil when the daemon sent none (its
  ## connection ended without an answer).
  let client = newHttpClient(timeout = 10_000)
  defer: client.close()
  client.headers = newHttpHeaders({"Content-Type": "application/json"})
  for (name, value) in headers: client.headers[name] = value
  try:
    let reply = client.request("http://127.0.0.1:" & $port & "/api/editor/rpc",
      httpMethod = HttpPost, body = body)
    result = parseJson(reply.body)
  except CatchableError:
    result = nil

proc call(meth: string; params: JsonNode): string =
  ## A JSON-RPC call; `params` nil leaves the member out.
  var request = %* {"jsonrpc": "2.0", "id": 1, "method": meth}
  if params != nil: request["params"] = params
  $request

proc register(f: AgentRoutesFixture; state: JsonNode; withState = true): JsonNode =
  ## A tab registered through the browser path (the launch token and the
  ## browser bootstrap): its target and agent control credential.
  var params = %* {"workspace": "agent-methods"}
  if withState: params["state"] = state
  let reply = post(f.port, call("editor.register", params),
    [(ReviewTokenHeader, reviewTokenForUrl(f.baseUrl)),
     ("X-IsoNim-Control", Bootstrap)])
  if reply == nil:
    raise newException(IOError, "the daemon sent no reply to editor.register")
  if reply{"result"} == nil:
    raise newException(IOError, "editor.register was refused: " & $reply)
  reply["result"]

proc target(tab: JsonNode): JsonNode =
  %* {"workspace": tab["workspace"], "instance": tab["instance"],
      "epoch": tab["epoch"]}

proc agent(f: AgentRoutesFixture; tab: JsonNode; meth: string;
           params: JsonNode): JsonNode =
  ## `meth` called as an agent calls it: the tab's agent control credential,
  ## no launch token.
  post(f.port, call(meth, params), [("X-IsoNim-Control", tab["controlToken"].getStr())])

proc errorOf(reply: JsonNode): string =
  ## The error message of a JSON-RPC error reply; "" for anything else
  ## (a result, or no reply).
  if reply == nil or reply.kind != JObject or reply{"error"} == nil: return ""
  reply["error"]{"message"}.getStr()

proc withTarget(tab: JsonNode; extra: JsonNode): JsonNode =
  result = target(tab)
  for key, value in extra: result[key] = value

const
  Full = """{"revision": 0, "capabilities": ["state"], "stories": [],
             "elements": []}"""

proc nonObjectStates(): seq[(string, JsonNode, bool)] =
  ## (label, state, withState): the registrations whose tab has no state.
  @[("no state", newJNull(), false), ("a null state", newJNull(), true),
    ("an array state", %* [], true), ("a number state", %5, true),
    ("a string state", %"ready", true)]

proc refusesNonObjectParams(f: AgentRoutesFixture; tab: JsonNode; meth: string) =
  for (label, params) in [("no params", JsonNode(nil)), ("null params", newJNull()),
                          ("array params", %* []), ("string params", %"x")]:
    checkpoint meth & " " & label
    check errorOf(f.agent(tab, meth, params)) == "invalid_request"

suite "isonim-review daemon: agent methods fail cleanly (SEC-972)":
  var f: AgentRoutesFixture

  setup:
    f = startAgentDaemon(extraEnv = [("ISONIM_EDITOR_BROWSER_BOOTSTRAP", Bootstrap)])

  teardown:
    f.shutdown()

  test "test_editor_state_answers_an_error_for_a_tab_without_an_object_state":
    f.refusesNonObjectParams(f.register(parseJson(Full)), "editor.state")
    for (label, state, withState) in nonObjectStates():
      checkpoint label
      let tab = f.register(state, withState)
      check errorOf(f.agent(tab, "editor.state", target(tab))) == "instance_not_ready"
    # Positive control, after every refusal: an object state is returned.
    let tab = f.register(parseJson(Full))
    let reply = f.agent(tab, "editor.state", target(tab))
    check reply != nil and reply{"result"} == parseJson(Full)

  for key in ListKeys:
    let meth = "editor." & key
    test "test_" & meth.replace(".", "_") & "_answers_an_error_for_missing_state":
      f.refusesNonObjectParams(f.register(parseJson(Full)), meth)
      for (label, state, withState) in nonObjectStates():
        checkpoint label
        let tab = f.register(state, withState)
        check errorOf(f.agent(tab, meth, target(tab))) == "instance_not_ready"
      for (label, value) in [("missing", JsonNode(nil)), ("null", newJNull()),
                             ("an object", %* {}), ("a string", %"x")]:
        checkpoint key & " " & label
        var state = parseJson(Full)
        state.delete(key)
        if value != nil: state[key] = value
        let tab = f.register(state)
        check errorOf(f.agent(tab, meth, target(tab))) ==
          "instance_state_incomplete: " & key
      # Positive control: the array is returned.
      let tab = f.register(parseJson(Full))
      let reply = f.agent(tab, meth, target(tab))
      check reply != nil and reply{"result"} == parseJson(Full)[key]

  test "test_editor_instances_answers_an_error_for_a_missing_target":
    let tab = f.register(parseJson(Full))
    f.refusesNonObjectParams(tab, "editor.instances")
    for (label, params) in [
        ("no instance", %* {"workspace": tab["workspace"], "epoch": tab["epoch"]}),
        ("a number instance", withTarget(tab, %* {"instance": 5})),
        ("another workspace", withTarget(tab, %* {"workspace": "other"})),
        ("no epoch", %* {"workspace": tab["workspace"], "instance": tab["instance"]})]:
      checkpoint label
      check errorOf(f.agent(tab, "editor.instances", params)).len > 0
    let reply = f.agent(tab, "editor.instances", target(tab))
    check reply != nil and reply{"result"} != nil and reply["result"].len == 1

  test "test_editor_command_answers_an_error_for_missing_or_mistyped_fields":
    let tab = f.register(parseJson(Full))
    f.refusesNonObjectParams(tab, "editor.command")
    for (label, params, message) in [
        ("no commandId", withTarget(tab, %* {"command": "open-story"}), "missing_command_id"),
        ("a number commandId", withTarget(tab, %* {"commandId": 5}), "missing_command_id"),
        ("an unknown field", withTarget(tab, %* {"commandId": "c1", "other": "x"}),
         "unknown_command_field"),
        ("an object target", withTarget(tab, %* {"commandId": "c1", "target": {}}),
         "invalid_command_field_type"),
        ("a string select", withTarget(tab, %* {"commandId": "c1", "select": "yes"}),
         "invalid_command_field_type"),
        ("no instance", %* {"workspace": tab["workspace"], "epoch": tab["epoch"],
                            "commandId": "c1"}, "")]:
      checkpoint label
      let got = errorOf(f.agent(tab, "editor.command", params))
      if message.len > 0: check got == message
      else: check got.len > 0
    let reply = f.agent(tab, "editor.command",
      withTarget(tab, %* {"commandId": "c1", "command": "open-story"}))
    check reply != nil and reply{"result"}{"status"}.getStr() == "queued"

  test "test_editor_wait_answers_an_error_for_a_missing_operation":
    let tab = f.register(parseJson(Full))
    f.refusesNonObjectParams(tab, "editor.wait")
    for (label, params) in [
        ("no operationId", target(tab)),
        ("an object operationId", withTarget(tab, %* {"operationId": {}})),
        ("an unknown operationId", withTarget(tab, %* {"operationId": "none"})),
        ("no instance", %* {"workspace": tab["workspace"], "epoch": tab["epoch"],
                            "operationId": "none"})]:
      checkpoint label
      check errorOf(f.agent(tab, "editor.wait", params)).len > 0
    discard f.agent(tab, "editor.command",
      withTarget(tab, %* {"commandId": "w1", "command": "open-story"}))
    let reply = f.agent(tab, "editor.wait", withTarget(tab, %* {"operationId": "w1"}))
    check reply != nil and reply{"result"}{"operationId"}.getStr() == "w1"
