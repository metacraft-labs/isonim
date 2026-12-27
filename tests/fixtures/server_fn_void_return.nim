## Must not compile: a server function returning Future[void]
## (tests/test_server_functions.nim).
import isonim/server/[pragma, rpc]

proc ping(): Future[void] {.server.} =
  discard
