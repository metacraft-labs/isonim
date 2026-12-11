## Runs one of isonim's development servers through its public entry point,
## for `tests/test_dev_server_request_bounds.nim`, which starts it as a child
## process and checks that it outlives a chunked request it must refuse:
##
##   dev_server_bounds_fixture router <port>             serveRouter
##   dev_server_bounds_fixture hmr <port>                serveRouterHmr
##   dev_server_bounds_fixture static <port> <dist dir>  staticDistDevServer
##   dev_server_bounds_fixture export-ok                 exits 0: the static
##                                                       server's export command
##
## The router answers `GET /ok` with `ok`; the static server serves the
## `index.html` the test writes into the dist directory.

import std/[os, strutils]
import isonim/server/[dev_server, handler, http_types, static_dist_dev_server]

proc okRouter(): Router =
  result = newRouter()
  result.get("/ok", proc (req: HttpRequest; resp: HttpResponse) =
    resp.writeHeader("Content-Type", "text/plain")
    resp.writeBody("ok"))

proc main() =
  let mode = if paramCount() >= 1: paramStr(1) else: ""
  case mode
  of "export-ok":
    quit(0)
  of "router":
    serveRouter(okRouter(), port = parseInt(paramStr(2)))
  of "hmr":
    let hmr = newHmrServer(rebuildCommand = @[getAppFilename(), "export-ok"],
                           bundleFile = getTempDir() / "no-bundle.js")
    serveRouterHmr(okRouter(), hmr, port = parseInt(paramStr(2)),
                   enableWatcher = false)
  of "static":
    staticDistDevServer(
      rebuildCommand = @[getAppFilename(), "export-ok"],
      distDir = paramStr(3),
      watchRoots = @[],
      port = parseInt(paramStr(2)))
  else:
    quit("usage: dev_server_bounds_fixture router|hmr|static <port> [dist dir]", 2)

main()
