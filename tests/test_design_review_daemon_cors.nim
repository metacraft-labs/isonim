## test_design_review_daemon_cors — cross-origin access to the review
## daemon (SEC-972).
##
## The claims:
##
##   1. Without `$ISONIM_REVIEW_ALLOWED_ORIGINS` no origin is granted: a
##      request without `Origin` gets no CORS header, one with any `Origin`
##      is refused.
##   2. With it, exactly the listed origins are granted, each named back
##      exactly (never `*`); every response carries `Vary: Origin`, granted
##      or not. A foreign origin, `null`,
##      an empty one, another port, another scheme, a different case, a
##      trailing slash, two `Origin` values and a comma list are refused and
##      get no CORS header.
##   3. `*`, `null` and malformed entries in the variable grant nothing.
##   4. The real daemon (`isonim-review serve --agent-routes-only`, bound on
##      127.0.0.1) applies it before any route: a refused `Origin` is a 403
##      with no CORS header on every route, the preflight and `/health`
##      included; an allowed one gets its origin back on the preflight
##      (without the launch token) and on the JSON routes (with it); no
##      `Origin` gets no CORS header and is served (with the launch token,
##      `/health` without); every reply carries `Vary: Origin`.
##   5. The CORS headers come from `cors.nim` only: no source writes
##      `Access-Control-Allow-Origin: *`.
##
## Claims 1-3 run the module in-process on constructed requests; claim 4
## runs the daemon built by `just isonim-review-build` with the stand-in
## ACP agent (`just fake-acp-agent-build`), as the agent-route tests do.

import std/[asynchttpserver, net, os, strutils, times, unittest, uri]

import isonim/editor/design_review/cors
import isonim/editor/design_review/daemon_token
import ./helpers/agent_routes_fixture

const
  Page = "http://127.0.0.1:18999"
  OtherPage = "http://localhost:18999"
  RepoRoot = currentSourcePath().parentDir.parentDir

proc request(origins: openArray[string]; meth = HttpGet): Request =
  var headers = newHttpHeaders()
  for origin in origins:
    headers.add("Origin", origin)
  Request(reqMethod: meth, headers: headers, url: parseUri("/api/agent/sessions"))

proc withAllowed(value: string; body: proc ()) =
  let saved = getEnv(AllowedOriginsEnv)
  let had = existsEnv(AllowedOriginsEnv)
  putEnv(AllowedOriginsEnv, value)
  loadAllowedOrigins()
  try: body()
  finally:
    if had: putEnv(AllowedOriginsEnv, saved) else: delEnv(AllowedOriginsEnv)
    loadAllowedOrigins()

const Foreign = [
  @["http://evil.example"], @["null"], @[""], @["http://127.0.0.1:18998"],
  @["https://127.0.0.1:18999"], @["HTTP://127.0.0.1:18999"],
  @["http://127.0.0.1:18999/"], @[Page, Page], @[Page, "http://evil.example"],
  @[Page & ", http://evil.example"], @["*"]]

proc rawExchange(port: int; text: string): string =
  ## One request to 127.0.0.1:`port`; the reply's head and what came with it.
  let sock = newSocket()
  defer: sock.close()
  sock.connect("127.0.0.1", Port(port), timeout = 10_000)
  sock.send(text)
  let deadline = epochTime() + 10
  while "\r\n\r\n" notin result and epochTime() < deadline:
    let chunk = sock.recv(4096, timeout = 10_000)
    if chunk.len == 0: break
    result.add chunk

proc ask(port: int; meth, path: string; origins: openArray[string];
         body = ""; token = ""): string =
  var text = meth & " " & path & " HTTP/1.1\r\nHost: 127.0.0.1:" & $port & "\r\n"
  if token.len > 0:
    text.add ReviewTokenHeader & ": " & token & "\r\n"
  for origin in origins:
    text.add "Origin: " & origin & "\r\n"
  if meth == "OPTIONS":
    text.add "Access-Control-Request-Method: POST\r\n"
  text.add "Content-Type: application/json\r\nContent-Length: " & $body.len &
           "\r\nConnection: close\r\n\r\n" & body
  rawExchange(port, text)

proc status(reply: string): string =
  let line = reply.split("\r\n")[0].split(' ')
  if line.len > 1: line[1] else: ""

proc header(reply, name: string): seq[string] =
  for line in reply.split("\r\n\r\n")[0].split("\r\n")[1 .. ^1]:
    let colon = line.find(':')
    if colon > 0 and line[0 ..< colon].strip.toLowerAscii == name.toLowerAscii:
      result.add line[colon + 1 .. ^1].strip

suite "isonim-review daemon: cross-origin access (SEC-972)":

  test "test_no_origin_is_granted_by_default":
    withAllowed("") do ():
      check corsHeaders(request([])).len == 0
      check not originRefused(request([]))
      for origins in [@[Page], @["http://evil.example"]]:
        check originRefused(request(origins))
        check corsHeaders(request(origins)).len == 0

  test "test_only_the_listed_origins_are_granted_exactly":
    withAllowed(Page & ", " & OtherPage) do ():
      for origin in [Page, OtherPage]:
        let req = request([origin])
        check not originRefused(req)
        let headers = corsHeaders(req)
        check ("Access-Control-Allow-Origin", origin) in headers
        check ("Vary", "Origin") in responseHeaders(req)
        for (name, value) in headers:
          check value != "*"
      for origins in Foreign:
        checkpoint($origins)
        let req = request(origins)
        check originRefused(req)
        check corsHeaders(req).len == 0
        check responseHeaders(req) == @[("Vary", "Origin")]
        check corsHeaderLines(req) == "Vary: Origin\r\n"

  test "test_a_wildcard_or_malformed_entry_grants_nothing":
    withAllowed("* null http://ok.example/path ftp://x.example http://") do ():
      check allowedOrigins().len == 0
      for origins in [@["http://evil.example"], @["*"], @["null"]]:
        check originRefused(request(origins))
        check corsHeaders(request(origins)).len == 0

  test "test_the_daemon_refuses_a_foreign_origin_before_any_route":
    let fixture = startAgentDaemon(
      extraEnv = [(AllowedOriginsEnv, Page & " " & OtherPage)])
    defer: fixture.shutdown()
    let port = fixture.port
    let token = reviewTokenForUrl(fixture.baseUrl)
    const rpc = """{"jsonrpc":"2.0","id":1,"method":"editor.poll","params":{}}"""
    let routes = [("GET", "/health", ""), ("OPTIONS", "/api/agent/sessions", ""),
                  ("OPTIONS", "/api/editor/rpc", ""),
                  ("POST", "/api/editor/rpc", rpc),
                  ("POST", "/api/agent/sessions", "{}"),
                  ("POST", "/api/agent/cancel", "{}"),
                  ("POST", "/api/agent/close", "{}"),
                  ("GET", "/api/design-review/list-history", ""),
                  ("GET", "/no/such/route", "")]
    for (meth, path, body) in routes:
      for origins in Foreign:
        # The daemon's HTTP parser keeps the last of repeated header lines,
        # so two identical allowed ones reach it as one (a browser sends one
        # `Origin`, and cannot add another); two different ones are covered.
        if origins == @[Page, Page]: continue
        checkpoint(meth & " " & path & " " & $origins)
        let reply = ask(port, meth, path, origins, body, token)
        check status(reply) == "403"
        check "access-control" notin reply.toLowerAscii
        check header(reply, "Vary") == @["Origin"]
    # An allowed origin is named back exactly, with Vary.
    for origin in [Page, OtherPage]:
      let preflight = ask(port, "OPTIONS", "/api/agent/sessions", [origin])
      check status(preflight) == "204"
      check header(preflight, "Access-Control-Allow-Origin") == @[origin]
      check "Origin" in header(preflight, "Vary")
      let control = ask(port, "POST", "/api/editor/rpc", [origin], rpc, token)
      check status(control) == "200"
      check header(control, "Access-Control-Allow-Origin") == @[origin]
      check header(control, "Vary") == @["Origin"]
    # No Origin: served, no CORS header.
    for (meth, path, body) in [("GET", "/health", ""),
                               ("OPTIONS", "/api/agent/sessions", ""),
                               ("POST", "/api/editor/rpc", rpc)]:
      let reply = ask(port, meth, path, [], body, if path == "/health": "" else: token)
      check status(reply) in ["200", "204", "503"]
      check "access-control" notin reply.toLowerAscii
      check header(reply, "Vary") == @["Origin"]

  test "test_cors_headers_come_only_from_the_allow_list":
    var offenders: seq[string]
    for dir in ["src", "tools"]:
      for path in walkDirRec(RepoRoot / dir):
        if not path.endsWith(".nim"): continue
        let text = readFile(path)
        for line in text.splitLines:
          let compact = line.replace(" ", "")
          if ("Access-Control-Allow-Origin" in line and "\"*\"" in compact) or
             "Access-Control-Allow-Origin:*" in compact:
            offenders.add path.relativePath(RepoRoot)
    check offenders.len == 0
    checkpoint($offenders)
