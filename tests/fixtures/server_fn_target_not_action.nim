## Must not compile: `target` on a server function that is not an action
## (tests/test_server_functions.nim).
import isonim/server/[pragma, rpc]

proc save(name: string): Future[bool] {.server(target = "/done").} =
  return true
