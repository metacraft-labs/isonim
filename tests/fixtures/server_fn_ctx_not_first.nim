## Must not compile: a RequestContext parameter after an argument
## (tests/test_server_functions.nim).
import isonim/server/[pragma, rpc, context]

proc rename(name: string; ctx: RequestContext): Future[bool] {.server.} =
  return true
