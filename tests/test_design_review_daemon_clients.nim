## test_design_review_daemon_clients — the review daemon's launch token goes
## to the daemon the client was given and to nothing else.
##
## Every listener is a capture server on 127.0.0.1 (a small Python program
## this test writes and starts) that logs each request it receives: method,
## path and the `X-IsoNim-Review-Token` values. The claims:
##
##   1. A daemon that answers a client's request by pointing it to another
##      listener gets the request, with the token; the other listener gets
##      nothing, and the client fails rather than take the other's answer.
##      Checked for `chat`'s session calls (`createSession`,
##      `cancelSession`), the gallery's native HTTP client
##      (`newEditorHttpClient`) and the reviewer backend (`daemonBackend`),
##      for GET and POST, with each kind of answer that points elsewhere.
##   2. No module but `daemon_token.nim` builds a request with the token
##      itself: every client sends it through `reviewDaemonFetch` (or, for
##      the event streams, `connectReviewDaemon`), so claim 1 covers them all.
##   3. For a daemon URL naming `localhost` a client connects to 127.0.0.1,
##      where the daemon listens, and names it in `Host`: with the daemon on
##      127.0.0.1 and another listener on `::1` at the same port, the daemon
##      gets every request, with the token, and the other gets nothing.
##      (Skipped, saying so, where `::1` cannot be listened on.)

import std/[json, net, os, osproc, sequtils, streams, strutils, tempfiles, unittest]

import isonim/editor/design_review/daemon_token
import isonim/editor/design_review/agent_dispatch
import isonim/editor/design_review/editor_http_client
import ../tools/isonim_review/cmd_chat

const
  RepoRoot = currentSourcePath().parentDir.parentDir
  CaptureServer = """
import http.server, json, socket, sys
host, port, mode, log = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]

class Server(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6 if ':' in host else socket.AF_INET
    daemon_threads = True

class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self):
        length = int(self.headers.get('Content-Length', '0'))
        if length:
            self.rfile.read(length)
        with open(log, 'a') as f:
            f.write(json.dumps({'method': self.command, 'path': self.path,
                                'token': self.headers.get_all('X-IsoNim-Review-Token') or []}) + '\n')
        if mode.startswith(('to:', 'to303:')):
            code = {'GET': 302, 'POST': 307}.get(self.command, 302)
            if mode.startswith('to303:'):
                code = 303
            self.send_response(code)
            self.send_header('Location', mode.split(':', 1)[1] + self.path)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        body = b'{"sessionId":"captured-session"}'
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = do_POST = do_OPTIONS = answer

    def log_message(self, *args):
        pass

server = Server((host, port), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
"""

type Capture = object
  process: Process
  log: string
  port: int

proc startCapture(dir, name, mode: string; host = "127.0.0.1"; port = 0): Capture =
  let helper = dir / "capture_server.py"
  if not fileExists(helper): writeFile(helper, CaptureServer)
  result.log = dir / (name & ".log")
  writeFile(result.log, "")
  result.process = startProcess("python3", args = [helper, host, $port, mode, result.log],
                                options = {poUsePath, poStdErrToStdOut})
  let line = result.process.outputStream.readLine()
  result.port = parseInt(line.strip())

proc stop(c: Capture) =
  c.process.terminate()
  discard c.process.waitForExit()
  c.process.close()

proc requests(c: Capture): seq[JsonNode] =
  for line in readFile(c.log).splitLines():
    if line.len > 0: result.add parseJson(line)

proc tokens(r: JsonNode): seq[string] =
  for t in r["token"]: result.add t.getStr

template withTokenFile(body: untyped) =
  let dir {.inject.} = createTempDir("isonim-daemon-clients-", "")
  defer: removeDir(dir)
  let tokenDir = dir / "run"
  requirePrivateDir(tokenDir)
  let token {.inject.} = mintReviewToken()
  publishReviewToken(tokenDir / "token", token)
  let saved = getEnv(ReviewTokenFileEnv)
  putEnv(ReviewTokenFileEnv, tokenDir / "token")
  defer:
    if saved.len > 0: putEnv(ReviewTokenFileEnv, saved) else: delEnv(ReviewTokenFileEnv)
  body

suite "the review daemon's clients":
  test "test_a_client_sends_the_token_to_the_daemon_and_follows_it_nowhere":
    withTokenFile:
      let other = startCapture(dir, "other", "ok")
      defer: stop(other)
      let elsewhere = "http://127.0.0.1:" & $other.port
      for mode in ["to:" & elsewhere, "to303:" & elsewhere]:
        checkpoint(mode)
        let daemon = startCapture(dir, "daemon-" & mode[0 ..< 5], mode)
        defer: stop(daemon)
        let base = "http://127.0.0.1:" & $daemon.port
        var failures = 0
        try: discard createSession(base)
        except CatchableError: inc failures
        cancelSession(base, "a-session")
        let gallery = newEditorHttpClient(base)
        var codes: seq[int]
        gallery.httpGet("/api/design-review/runs/r1",
          proc(r: HttpCallbackResult) = codes.add r.statusCode)
        gallery.httpPost("/api/design-review/layouts", "{}",
          proc(r: HttpCallbackResult) = codes.add r.statusCode)
        try: discard daemonBackend(base, "a-session", 5_000)("a prompt", @[])
        except CatchableError: inc failures
        try: discard daemonBackend(base, "", 5_000)("a prompt", @[])
        except CatchableError: inc failures
        # The client took no answer from the other listener.
        check failures == 3
        check codes.len == 2
        for code in codes: check code notin 200..299
        # The daemon got every request, each with exactly the token.
        let paths = daemon.requests.mapIt(it["path"].getStr)
        for path in ["/api/agent/sessions", "/api/agent/cancel",
                     "/api/design-review/runs/r1", "/api/design-review/layouts",
                     "/api/agent/prompts"]:
          checkpoint(path)
          check path in paths
        for r in daemon.requests: check r.tokens == @[token]
        # The other listener got nothing at all.
        check other.requests.len == 0
        for r in other.requests:
          checkpoint($r)
          check token notin r.tokens

  test "test_localhost_is_the_address_the_daemon_listens_on":
    withTokenFile:
      let daemon = startCapture(dir, "daemon-v4", "ok")
      defer: stop(daemon)
      var other: Capture
      var listening = true
      try: other = startCapture(dir, "other-v6", "ok", "::1", daemon.port)
      except CatchableError: listening = false
      if not listening:
        checkpoint("no listener on [::1]:" & $daemon.port & " here")
        skip()
      else:
        defer: stop(other)
        let base = "http://localhost:" & $daemon.port
        check createSession(base) == "captured-session"
        var code = 0
        newEditorHttpClient(base).httpGet("/api/design-review/runs/r1",
          proc(r: HttpCallbackResult) = code = r.statusCode)
        check code == 200
        let conn = connectReviewDaemon(base)
        check conn.hostHeader == "127.0.0.1:" & $daemon.port
        conn.socket.send("GET /api/agent/health-of-the-stream HTTP/1.1\c\LHost: " &
                         conn.hostHeader & "\c\L" & ReviewTokenHeader & ": " &
                         conn.token & "\c\LConnection: close\c\L\c\L")
        discard conn.socket.recv(1, 5_000)
        conn.socket.close()
        let paths = daemon.requests.mapIt(it["path"].getStr)
        check paths == @["/api/agent/sessions", "/api/design-review/runs/r1",
                         "/api/agent/health-of-the-stream"]
        for r in daemon.requests: check r.tokens == @[token]
        check other.requests.len == 0

  test "test_only_daemon_token_builds_a_request_with_the_token":
    var builders: seq[string]
    for dir in [RepoRoot / "src", RepoRoot / "tools"]:
      for path in walkDirRec(dir):
        if not path.endsWith(".nim") or path.endsWith("daemon_token.nim"): continue
        if "withReviewToken(" in readFile(path):
          builders.add path.relativePath(RepoRoot)
    checkpoint($builders)
    check builders.len == 0
