## ``isonim-review serve`` reads only request bodies that declare their
## length.
##
## WHAT THIS CHECKS, against the real daemon binary (``build/bin/isonim-review
## serve --agent-routes-only``: no PostgreSQL, an OS-assigned port read from
## the READY handshake):
##
##   1. ordinary requests are served as before (the control): a CORS
##      preflight, and a POST to ``/api/agent/close`` whose ``Content-Length``
##      JSON body names an unknown session, which only a handler that was
##      handed the body answers ``404 unknown_session`` (an empty body is
##      ``400 invalid_json``);
##   2. a request whose chunk-size line declares ``7fffffffffff`` bytes, as a
##      PUT, as a POST that also declares a ``Content-Length`` and as a plain
##      POST, is answered ``411 Length Required`` and the connection closes,
##      with no byte of the body read;
##   3. the daemon is still running afterwards and answers the next request.
##
## WHY.  ``std/asynchttpserver`` allocates whatever a chunk-size line declares
## before it reads the chunk, and its ``maxBody`` bounds ``Content-Length``
## bodies only, so one such request ends the daemon before its dispatch, or
## any route's own checks, run. The daemon reads requests through
## ``isonim/server/request_bounds`` instead.
##
## Build the daemon first (``just isonim-review-build``).

import std/[os, osproc, posix, strtabs, strutils, times, unittest]
import helpers/[daemon_ready_handshake, raw_http_exchange]

const
  RepoRoot = currentSourcePath().parentDir().parentDir()
  CliPath = RepoRoot / "build" / "bin" / "isonim-review"
  CloseRoute = "/api/agent/close"

proc preflight(path: string): string =
  "OPTIONS " & path & " HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
    "Origin: http://127.0.0.1\r\nAccess-Control-Request-Method: POST\r\n" &
    "Connection: close\r\n\r\n"

proc closeUnknownSession(): string =
  const body = """{"sessionId":"request-bounds-control"}"""
  "POST " & CloseRoute & " HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
    "Content-Type: application/json\r\nContent-Length: " & $body.len &
    "\r\nConnection: close\r\n\r\n" & body

proc stderrTail(d: DaemonStderrDrainer): string =
  ## The end of the daemon's stderr so far, for a failure message.
  let all = try: readFile(d.capturePath) except IOError, OSError: ""
  if all.len > 2000: all[^2000 .. ^1] else: all

suite "isonim-review serve reads only bodies that declare their length":
  test "an oversized chunk-size line is refused and the daemon keeps serving":
    require fileExists(CliPath)
    var env = newStringTable(modeCaseSensitive)
    for kv in envPairs():
      env[kv.key] = kv.value
    env["ISONIM_REVIEW_PORT"] = "0"
    let daemon = startProcess(CliPath,
      args = @["serve", "--agent-routes-only", "--bind", "127.0.0.1",
               "--port", "0"],
      env = env, options = {poUsePath})
    let drainer = startStderrDrainer(daemon)
    defer:
      if daemon.running():
        discard kill(daemon.processID.Pid, SIGTERM)
        let deadline = epochTime() + 2.0
        while daemon.running() and epochTime() < deadline: sleep(40)
        if daemon.running():
          discard kill(daemon.processID.Pid, SIGKILL)
      discard daemon.waitForExit()
      closeAfterDrainer(daemon, drainer)
    let port = waitForReady(drainer, timeoutSecs = 15.0)

    let pre = exchange(port, preflight(CloseRoute))
    checkpoint("the preflight was " & pre.describe)
    require pre.status == "204"
    let control = exchange(port, closeUnknownSession())
    checkpoint("a Content-Length body was " & control.describe)
    check control.status == "404"
    check "unknown_session" in control.response

    for (meth, extra) in HugeChunkCases:
      let e = exchange(port, hugeChunkRequest(meth, CloseRoute, extra))
      checkpoint("a " & meth & " declaring a " & HugeChunkSize &
        "-byte chunk" & (if extra.len > 0: " and " & extra.strip else: "") &
        " was " & e.describe)
      check e.status == "411"
      check e.closed

    sleep(200)
    checkpoint("the end of the daemon's stderr: " & drainer.stderrTail.quoted)
    check daemon.running()
    let after = exchange(port, closeUnknownSession())
    checkpoint("the next request was " & after.describe)
    check after.status == "404"
