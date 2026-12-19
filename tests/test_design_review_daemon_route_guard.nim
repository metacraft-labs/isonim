## test_design_review_daemon_route_guard — the review daemon's guards on
## every route (SEC-972).
##
## The real daemon (`isonim-review serve`, every route mounted, Postgres from
## the fixture, bound on 127.0.0.1) is asked, route by route, from a table
## that must name exactly the routes its router registered (the `ROUTES`
## line it prints before `READY`), so a route added later without a row here
## fails this test. The claims:
##
##   1. The table and the router agree.
##   2. Every route but `/health`, and an unknown path, refuses with `401` a
##      request with no launch token, a wrong one, and a list of two, with
##      each method; the token admits it (the positive control).
##   3. Every request with another `Host` (another name, another port, a
##      list, none) is `421` before anything else, `/health` included; the
##      daemon's own names in any letter case are answered.
##   4. `/api/editor/rpc` is "token or agent credential": without the token,
##      an agent control credential the daemon issued admits exactly the
##      agent methods (`AgentRpcMethods`, checked against the list below);
##      a wrong control credential, another method (`editor.register` and
##      every browser method included), a GET, or an agent credential next to
##      a wrong token is refused with `401`.
##   5. An agent credential admits no other route: campaign, session,
##      layout, brief and every other route refuse it with `401`.
##   6. The token is compared by `constantTimeEquals` (`reviewTokenMatches`),
##      and the dispatcher compares it nowhere else.

import std/[json, net, os, sets, strutils, times, unittest]

import isonim/editor/design_review/control_routes
import isonim/editor/design_review/daemon_token
import ./helpers/design_review_http_fixture

const
  RepoRoot = currentSourcePath().parentDir.parentDir
  Bootstrap = "b0075742a9b0075742a9b0075742a9b0075742a9b0075742a9b0075742a9b007"
  WrongToken = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

type
  Guard = enum gToken, gTokenOrAgent

# Every route the daemon registers, with its guard. `/health` is the
# dispatcher's own and needs no token (claim 2's exemption).
const RouteTable = [
  ("/api/design-review/list-history", gToken),
  ("/api/design-review/fetch-run", gToken),
  ("/api/design-review/get-capture-png", gToken),
  ("/api/design-review/brief-has-history", gToken),
  ("/api/design-review/save-layout", gToken),
  ("/api/design-review/promote-layout", gToken),
  ("/api/design-review/list-layouts", gToken),
  ("/api/design-review/save-brief", gToken),
  ("/api/design-review/_test/brief-index", gToken),
  ("/api/campaign/start", gToken),
  ("/api/campaign/tick", gToken),
  ("/api/campaign/stop", gToken),
  ("/api/campaign/list", gToken),
  ("/api/campaign/fetch", gToken),
  ("/api/campaign/events", gToken),
  ("/api/campaign/inject", gToken),
  ("/api/campaign/refresh-doc", gToken),
  ("/api/editor/rpc", gTokenOrAgent),
  ("/api/agent/sessions", gToken),
  ("/api/agent/prompts", gToken),
  ("/api/agent/cancel", gToken),
  ("/api/agent/close", gToken),
]

const ExpectedAgentMethods = ["editor.state", "editor.capabilities",
  "editor.stories", "editor.elements", "editor.instances", "editor.command",
  "editor.wait"]

const OtherRpcMethods = ["editor.register", "editor.poll", "editor.ack",
  "editor.disconnect", "editor.preference", "editor.approve",
  "editor.source-authorize", "editor.inspector-source",
  "editor.bindings-source", "editor.no-such-method"]

proc exchange(port: int; text: string): string =
  let sock = newSocket()
  defer: sock.close()
  sock.connect("127.0.0.1", Port(port), timeout = 10_000)
  sock.send(text)
  let deadline = epochTime() + 10
  while "\r\n\r\n" notin result and epochTime() < deadline:
    let chunk = sock.recv(4096, timeout = 10_000)
    if chunk.len == 0: break
    result.add chunk

proc ask(port: int; meth, path: string; headers: openArray[(string, string)];
         body = ""; host = "default"): string =
  var text = meth & " " & path & " HTTP/1.1\r\n"
  if host == "default": text.add "Host: 127.0.0.1:" & $port & "\r\n"
  elif host.len > 0: text.add "Host: " & host & "\r\n"
  for (name, value) in headers:
    text.add name & ": " & value & "\r\n"
  text.add "Content-Type: application/json\r\nContent-Length: " & $body.len &
           "\r\nConnection: close\r\n\r\n" & body
  exchange(port, text)

proc status(reply: string): string =
  let line = reply.split("\r\n")[0].split(' ')
  if line.len > 1: line[1] else: ""

proc rpcBody(meth: string; params: JsonNode): string =
  $(%* {"jsonrpc": "2.0", "id": 1, "method": meth, "params": params})

proc routerRoutes(f: ServeFixture): seq[string] =
  for line in f.drainer.preReadyLines:
    if line.startsWith("ROUTES "):
      return line["ROUTES ".len .. ^1].splitWhitespace()

suite "isonim-review daemon: every route's guard (SEC-972)":
  var f: ServeFixture
  var token, control: string
  var scope: JsonNode

  setup:
    f = startServeAndSeed(extraEnv = [("ISONIM_EDITOR_BROWSER_BOOTSTRAP", Bootstrap)])
    token = reviewTokenForUrl(f.baseUrl)
    # An agent control credential, minted through the launch-token path.
    let registered = parseJson(ask(f.port, "POST", ControlRoute,
      [(ReviewTokenHeader, token), ("X-IsoNim-Control", Bootstrap)],
      rpcBody("editor.register", %* {"workspace": "guard", "state": {"revision": 0,
        "capabilities": {}, "stories": [], "elements": []}})
    ).split("\r\n\r\n", 1)[1])
    control = registered["result"]["controlToken"].getStr()
    scope = %* {"workspace": registered["result"]["workspace"],
                "instance": registered["result"]["instance"],
                "epoch": registered["result"]["epoch"]}
    check control.len > 0

  teardown:
    f.shutdown()

  test "test_the_route_table_names_exactly_the_router_s_routes":
    let routes = routerRoutes(f)
    check routes.len > 0
    var tabled: HashSet[string]
    for (path, _) in RouteTable: tabled.incl path
    check routes.toHashSet == tabled
    checkpoint("router: " & $routes)

  test "test_every_route_refuses_a_missing_or_wrong_launch_token":
    for (path, _) in @RouteTable & @[("/no/such/path", gToken),
        ("/api/design-review/no-such", gToken)]:
      for meth in ["GET", "POST", "OPTIONS"]:
        for presented in [@[], @[(ReviewTokenHeader, WrongToken)],
                          @[(ReviewTokenHeader, token & ", " & token)],
                          @[(ReviewTokenHeader, "")],
                          @[(ReviewTokenHeader, token.toUpperAscii)]]:
          checkpoint(meth & " " & path & " " & $presented.len)
          let reply = ask(f.port, meth, path, presented, "{}")
          check status(reply) == "401"
          check token notin reply
        # Positive control: the token admits it to the route itself.
        let admitted = status(ask(f.port, meth, path, [(ReviewTokenHeader, token)], "{}"))
        check admitted notin ["401", "421", "403"]
    # /health needs none.
    check status(ask(f.port, "GET", "/health", [])) in ["200", "503"]

  test "test_every_request_with_another_host_is_421":
    for (path, _) in @RouteTable & @[("/health", gToken)]:
      for host in ["evil.example:" & $f.port, "127.0.0.1:" & $(f.port + 1),
                   "127.0.0.1:" & $f.port & ", evil.example", "",
                   "127.0.0.2:" & $f.port, "[::1]:" & $f.port]:
        checkpoint(path & " Host " & host)
        let reply = ask(f.port, "POST", path, [(ReviewTokenHeader, token)], "{}", host)
        check status(reply) == "421"
    for host in ["localhost:" & $f.port, "LocalHost:" & $f.port, "127.0.0.1:" & $f.port]:
      check status(ask(f.port, "GET", "/health", [], host = host)) in ["200", "503"]

  test "test_rpc_admits_an_agent_credential_only_for_the_agent_methods":
    check @AgentRpcMethods == @ExpectedAgentMethods
    let state = rpcBody("editor.state", scope)
    # Positive control: an agent method with the agent credential, no token.
    let admitted = ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", control)], state)
    check status(admitted) == "200"
    check "\"result\"" in admitted
    for meth in ExpectedAgentMethods:
      checkpoint("agent method " & meth)
      check status(ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", control)],
                       rpcBody(meth, scope))) == "200"
    # No credential, a wrong one, another method, a GET, a wrong token next
    # to it, a batch.
    check status(ask(f.port, "POST", ControlRoute, [], state)) == "401"
    check status(ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", WrongToken)], state)) == "401"
    check status(ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", Bootstrap)], state)) == "401"
    for meth in OtherRpcMethods:
      checkpoint(meth)
      check status(ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", control)],
                       rpcBody(meth, scope))) == "401"
    check status(ask(f.port, "GET", ControlRoute, [("X-IsoNim-Control", control)], state)) == "401"
    check status(ask(f.port, "POST", ControlRoute,
      [("X-IsoNim-Control", control), (ReviewTokenHeader, WrongToken)], state)) == "401"
    check status(ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", control)],
                     "[" & state & "]")) == "401"
    # editor.register needs the launch token even with the bootstrap secret.
    check status(ask(f.port, "POST", ControlRoute, [("X-IsoNim-Control", Bootstrap)],
      rpcBody("editor.register", %* {"workspace": "x", "state": {}}))) == "401"

  test "test_an_agent_credential_admits_no_other_route":
    for (path, guard) in RouteTable:
      if guard == gTokenOrAgent: continue
      for meth in ["GET", "POST", "OPTIONS"]:
        checkpoint(meth & " " & path)
        check status(ask(f.port, meth, path, [("X-IsoNim-Control", control)],
                         rpcBody("editor.state", scope))) == "401"

  test "test_the_token_is_compared_in_constant_time_only":
    let tokenSource = readFile(RepoRoot / "src/isonim/editor/design_review/daemon_token.nim")
    let matches = tokenSource[tokenSource.find("proc reviewTokenMatches*") .. ^1]
    check "constantTimeEquals(presented[0], token)" in matches
    check "presented[0] == token" notin matches
    let serve = readFile(RepoRoot / "tools/isonim_review/cmd_serve.nim")
    check "reviewTokenMatches(" in serve
    let compact = serve.replace(" ", "")
    check "==srv.launchToken" notin compact
    check "srv.launchToken==" notin compact
    check "constantTimeEquals" notin serve
