## The IsoNim listeners on ``std/asynchttpserver`` read only request bodies
## that declare their length.
##
## WHAT THIS CHECKS, for each listener: ``serveRouter`` and ``serveRouterHmr``
## (``isonim/server/dev_server``), the static-site dev server
## (``isonim/server/static_dist_dev_server``) and the streaming example
## (``examples/streaming_stress/server.nim``):
##
##   1. an ordinary request is served as before (the control), including a
##      ``Content-Length`` body where the listener takes one;
##   2. a request whose chunk-size line declares ``7fffffffffff`` bytes, as a
##      PUT, as a POST that also declares a ``Content-Length`` and as a plain
##      POST, is answered ``411 Length Required`` and the connection closes,
##      with no byte of the body read;
##   3. the listener's process is still running afterwards and answers the
##      next request.
##
## WHY.  ``std/asynchttpserver`` allocates whatever a chunk-size line declares
## before it reads the chunk, and its ``maxBody`` bounds ``Content-Length``
## bodies only, so one such request ends the listener's process before any
## route handler runs. The listeners read requests through
## ``isonim/server/request_bounds`` instead.
##
## HOW.  Each listener runs in a child process, so a listener that allocates
## what the line declares ends its own process, not this test: the library
## listeners in this binary re-run as ``serve <listener> <port> [<dir>]``, the
## example in its own binary, compiled here by the compiler that built this
## test. NO MOCKS: the real listeners on loopback sockets.

import std/[os, osproc, strutils, tempfiles, times, unittest]
import faststreams/inputs
import isonim/server/[dev_server, handler, http_types, static_dist_dev_server]
import helpers/raw_http_exchange

const
  SelfSource = currentSourcePath()
  CompilerAtBuild = getCurrentCompilerExe()

# --- Child mode: one listener, until the process ends ---------------------

proc answer(resp: HttpResponse; body: string) =
  resp.statusCode = 200
  resp.writeHeader("content-type", "text/plain; charset=utf-8")
  resp.writeBody(body)

proc bodyText(req: HttpRequest): string =
  let input = req.body
  while input.readable:
    result.add char(input.read)

proc controlRouter(): Router =
  result = newRouter()
  result.get "/", proc(req: HttpRequest, resp: HttpResponse) =
    resp.answer("router ok\n")
  result.post "/echo", proc(req: HttpRequest, resp: HttpResponse) =
    let text = req.bodyText
    resp.answer("echo " & $text.len & ": " & text & "\n")

proc runListener(kind: string; port: int; dir: string) =
  case kind
  of "router":
    serveRouter(controlRouter(), port)
  of "hmr":
    let hmr = newHmrServer(rebuildCommand = @["true"],
      bundleFile = dir / "main.js", bundlePath = "/main.js")
    serveRouterHmr(controlRouter(), hmr, port = port, enableWatcher = false)
  of "static":
    staticDistDevServer(rebuildCommand = @["true"], distDir = dir / "dist",
      watchRoots = @[dir / "src"], port = port, host = "127.0.0.1")
  else:
    quit("unknown listener: " & kind, 2)

if paramCount() >= 3 and paramStr(1) == "serve":
  runListener(paramStr(2), parseInt(paramStr(3)),
    if paramCount() >= 4: paramStr(4) else: "")
  quit(0)

# --- Driver ---------------------------------------------------------------

type Listener = object
  name: string
  process: Process
  port: int
  control: string   ## the path an ordinary GET is answered 200 on
  ready: bool       ## the control GET was answered 200

proc awaitControl(l: Listener; deadlineSecs = 30.0): bool =
  let deadline = epochTime() + deadlineSecs
  while epochTime() < deadline:
    if not l.process.running(): return false
    if exchange(l.port, getRequest(l.control), timeoutMs = 1000).status == "200":
      return true
    sleep(100)

proc stop(l: Listener) =
  if l.process == nil: return
  if l.process.running():
    l.process.kill()
  discard l.process.waitForExit()
  l.process.close()

proc checkBounded(l: Listener) =
  ## Steps 2 and 3 of the module comment, against a listener whose control
  ## request was just answered.
  for (meth, extra) in HugeChunkCases:
    let e = exchange(l.port, hugeChunkRequest(meth, l.control, extra))
    checkpoint(l.name & ": a " & meth & " declaring a " & HugeChunkSize &
      "-byte chunk" & (if extra.len > 0: " and " & extra.strip else: "") &
      " was " & e.describe)
    check e.status == "411"
    check e.closed
  sleep(200)
  check l.process.running()
  let after = exchange(l.port, getRequest(l.control))
  checkpoint(l.name & ": the next request was " & after.describe)
  check after.status == "200"

proc startListener(name, control: string;
    spawn: proc (port: int): Process): Listener =
  ## Starts the listener on a free port and waits for its control answer.
  ## The port is free when probed, but another process can take it before
  ## the child binds it; a child that exits without answering is started
  ## again on another port.
  for attempt in 1 .. 3:
    let port = freeLoopbackPort()
    result = Listener(name: name, port: port, control: control,
                      process: spawn(port))
    result.ready = result.awaitControl()
    if result.ready or result.process.running():
      return
    checkpoint(name & ": exited before answering on port " & $port &
      " (attempt " & $attempt & " of 3)")
    result.stop()
    result.process = nil

proc selfSpawn(name: string; dir = ""): proc (port: int): Process =
  ## This binary in child mode, serving ``name`` on the given port.
  result = proc (port: int): Process =
    startProcess(getAppFilename(), args = @["serve", name, $port, dir],
                 options = {poParentStreams})

suite "the dev servers read only bodies that declare their length":
  test "serveRouter":
    let l = startListener("serveRouter", "/", selfSpawn("router"))
    defer: l.stop()
    require l.ready
    let echoed = exchange(l.port, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
      "Content-Type: text/plain\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello")
    checkpoint("serveRouter: a Content-Length body was " & echoed.describe)
    check echoed.status == "200"
    check echoed.response.endsWith("echo 5: hello\n")
    l.checkBounded()

  test "serveRouterHmr":
    let dir = createTempDir("isonim-request-bounds-hmr-", "")
    defer: removeDir(dir)
    let l = startListener("serveRouterHmr", "/", selfSpawn("hmr", dir))
    defer: l.stop()
    require l.ready
    l.checkBounded()

  test "staticDistDevServer":
    let dir = createTempDir("isonim-request-bounds-static-", "")
    defer: removeDir(dir)
    createDir(dir / "dist")
    createDir(dir / "src")
    writeFile(dir / "dist" / "index.html", "<html><body>home</body></html>\n")
    let l = startListener("staticDistDevServer", "/", selfSpawn("static", dir))
    defer: l.stop()
    require l.ready
    l.checkBounded()

suite "the streaming example reads only bodies that declare their length":
  test "examples/streaming_stress/server.nim":
    let root = SelfSource.parentDir.parentDir
    let nimExe =
      if fileExists(CompilerAtBuild): CompilerAtBuild
      else: findExe("nim")
    require nimExe.len > 0
    let dir = createTempDir("isonim-request-bounds-example-", "")
    defer: removeDir(dir)
    let binary = dir / "streaming_stress_server"
    let build = execCmdEx(quoteShellCommand([nimExe, "c", "--hints:off",
      "--out:" & binary, root / "examples" / "streaming_stress" / "server.nim"]),
      workingDir = root)
    checkpoint("building the example: " & build.output)
    require build.exitCode == 0
    # The mock DB is not running: only /health is asked for, which needs none.
    let l = startListener("streaming example", "/health",
      proc (port: int): Process =
        startProcess(binary, args = @["1", $port], options = {poParentStreams}))
    defer: l.stop()
    require l.ready
    l.checkBounded()
