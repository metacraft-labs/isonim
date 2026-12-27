## Must compile: the negative control of server_fn_sync_return.nim,
## server_fn_csrf_none.nim, server_fn_void_return.nim,
## server_fn_target_not_action.nim and server_fn_ctx_not_first.nim
## (tests/test_server_functions.nim).
import isonim/server/[pragma, rpc, context]

proc getCount(): Future[int] {.server.} =
  return 42

proc setName(name: string): Future[bool] {.server(csrf = csrfAnon).} =
  return true

proc save(name: string): Future[bool] {.action(target = "/done").} =
  return true

proc rename(ctx: RequestContext; name: string): Future[bool] {.server.} =
  return true
