## Request bounds of isonim's development servers.
##
## `std/asynchttpserver` reads a request body sent with
## `Transfer-Encoding: chunked` with no size limit: it allocates each chunk at
## the size its chunk-size line announces, before any handler runs. isonim's
## development servers read requests through
## `isonim/server/bounded_http_server` instead, which holds a chunked body to
## the same `maxBody` as one sized by `Content-Length`.
##
## Each development server is started here through its public entry point,
## as a child process (`serveRouter`, `serveRouterHmr`, `staticDistDevServer`
## and the `examples/streaming_stress` server), and sent a request announcing
## a chunk of `7fffffffffff` bytes: it must answer 413 and go on serving, so a
## plain request succeeds before it (the control) and after it.
## `tests/test_bounded_http_server.nim` checks the reader itself.

import std/[net, os, osproc, streams, strutils, tempfiles, times, unittest]

type Reply = tuple[status, body: string]
  ## A response's status line and body.

const
  CompilerAtBuild = getCurrentCompilerExe()
  Root = currentSourcePath().parentDir.parentDir

let work = createTempDir("isonim_request_bounds_", "")
let nimExe =
  if fileExists(CompilerAtBuild): CompilerAtBuild
  else: findExe("nim")

proc build(source, name: string): string =
  ## Compiles `source` (relative to the checkout) into the work directory and
  ## returns the binary, or "" when it does not compile.
  result = work / name
  let args = @["c", "--hints:off", "--colors:off",
               "--path:" & Root / "src",
               "--path:" & Root.parentDir / "nim-faststreams",
               "--path:" & Root.parentDir / "nim-stew",
               "--nimcache:" & work / ("nimcache_" & name),
               "--out:" & result, Root / source]
  let p = startProcess(nimExe, workingDir = Root, args = args,
                       options = {poStdErrToStdOut})
  let output = p.outputStream.readAll()
  let code = p.waitForExit()
  p.close()
  if code != 0:
    echo "request bounds: `nim ", args.join(" "), "` exited ", code, ":\n", output
    result = ""

proc freePort(): Port =
  let s = newSocket()
  s.bindAddr(Port(0), "127.0.0.1")
  result = s.getLocalAddr()[1]
  s.close()

proc listening(p: Process; port: Port): bool =
  ## Waits up to 30 s for `port` to accept connections while `p` runs.
  let deadline = epochTime() + 30
  while epochTime() < deadline and p.running:
    let s = newSocket()
    try:
      s.connect("127.0.0.1", port, timeout = 500)
      return true
    except OSError, TimeoutError:
      sleep(100)
    finally:
      s.close()
  false

proc exchange(port: Port; raw: string): Reply =
  ## Sends `raw` on a new connection and reads one response. The status is
  ## empty when the connection is refused or closed, or nothing comes in 10 s;
  ## the body is empty when the response's Content-Length is not a number.
  let s = newSocket()
  try:
    s.connect("127.0.0.1", port, timeout = 10_000)
    s.send(raw)
    result.status = s.recvLine(timeout = 10_000)
    var length = 0
    while true:
      let line = s.recvLine(timeout = 10_000)
      if line.len == 0 or line == "\c\L":
        break
      let colon = line.find(':')
      if colon > 0 and cmpIgnoreCase(line[0 ..< colon], "Content-Length") == 0:
        length = parseInt(line[colon + 1 .. ^1].strip)
    if length > 0:
      result.body = s.recv(length, timeout = 10_000)
  except OSError, TimeoutError, ValueError:
    discard
  finally:
    s.close()

type Survival = object
  started: bool    ## the server was listening
  before: Reply    ## a plain request before the oversized chunk: the control
  refusal: string  ## the status the oversized chunk was answered with
  after: Reply     ## the same plain request after it
  running: bool    ## the server process was still running at the end

proc survival(binary: string; args: seq[string]; port: Port;
              target: string): Survival =
  ## Starts `binary args` and sends it a plain `GET target`, a chunked
  ## `POST target` whose chunk-size line announces 7fffffffffff bytes, and
  ## the plain request again.
  if binary.len == 0:
    return
  let p = startProcess(binary, args = args, options = {poParentStreams})
  try:
    result.started = listening(p, port)
    if result.started:
      let plain = "GET " & target & " HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
                  "Connection: close\r\n\r\n"
      result.before = exchange(port, plain)
      result.refusal = exchange(port, "POST " & target & " HTTP/1.1\r\n" &
        "Host: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n" &
        "7fffffffffff\r\n").status
      result.after = exchange(port, plain)
      result.running = p.running
  finally:
    if p.running:
      p.terminate()
    discard p.waitForExit()
    p.close()

let fixture = build("tests/helpers/dev_server_bounds_fixture.nim",
                    "dev_server_bounds_fixture")
let streamingServer = build("examples/streaming_stress/server.nim",
                            "streaming_stress_server")

template checkSurvives(outcome: Survival; expected: string) =
  let s = outcome
  check s.started
  check s.before.status == "HTTP/1.1 200 OK"
  check expected in s.before.body
  check s.refusal.startsWith("HTTP/1.1 413")
  check s.after.status == "HTTP/1.1 200 OK"
  check expected in s.after.body
  check s.running

suite "development servers outlive a chunk size beyond their limit":
  test "serveRouter":
    let port = freePort()
    checkSurvives(survival(fixture, @["router", $port.int], port, "/ok"), "ok")

  test "serveRouterHmr":
    let port = freePort()
    checkSurvives(survival(fixture, @["hmr", $port.int], port, "/ok"), "ok")

  test "staticDistDevServer":
    let dist = work / "dist"
    createDir(dist)
    writeFile(dist / "index.html",
              "<html><body><p>static ok</p></body></html>")
    let port = freePort()
    checkSurvives(survival(fixture, @["static", $port.int, dist], port, "/"),
                  "static ok")

  test "the streaming_stress example server":
    let port = freePort()
    checkSurvives(survival(streamingServer, @[$freePort().int, $port.int],
                           port, "/health"), "ok")

removeDir(work)
