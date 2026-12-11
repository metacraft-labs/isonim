## The request reader of `isonim/server/bounded_http_server`, in process,
## with a 16-byte body limit: chunked bodies are decoded within `maxBody`
## (each chunk size checked against what is left of it before the chunk is
## read), `Content-Length` bodies are held to the same limit, and malformed
## or unsupported framing is refused. Every refusal closes its connection and
## never reaches the handler; the server goes on serving.
##
## `tests/test_dev_server_request_bounds.nim` checks the development servers
## that read their requests through it.

import std/[asyncdispatch, asynchttpserver, asyncnet, strutils, unittest]
import isonim/server/bounded_http_server

var handled = 0
  ## Requests that reached the handler.

proc echoBody(req: Request) {.async, gcsafe.} =
  inc handled
  await req.respond(Http200, "got:" & req.body)

let local = newBoundedHttpServer(
  requestLimits(maxBody = 16, maxLine = 64, maxHeaders = 8))
local.listen(Port(0), "127.0.0.1")
let localPort = local.getPort

proc acceptForEver() {.async.} =
  while true:
    await local.acceptRequest(echoBody)

asyncCheck acceptForEver()

type Reply = tuple[status, body: string]
  ## A response's status line and body.

proc readReply(s: AsyncSocket): Future[Reply] {.async.} =
  ## One response: its status line and its body (sized by Content-Length).
  var reply: Reply
  reply.status = await s.recvLine()
  var length = 0
  while true:
    let line = await s.recvLine()
    if line.len == 0 or line == "\c\L":
      break
    let colon = line.find(':')
    if colon > 0 and cmpIgnoreCase(line[0 ..< colon], "Content-Length") == 0:
      length = parseInt(line[colon + 1 .. ^1].strip)
  if length > 0:
    reply.body = await s.recv(length)
  return reply

proc askAsync(s: AsyncSocket; raw: string): Future[Reply] {.async.} =
  await s.send(raw)
  return await readReply(s)

proc ask(s: AsyncSocket; raw: string): Reply =
  ## Sends `raw` on `s` and waits (at most 5 s) for one response.
  let reply = askAsync(s, raw)
  if not waitFor(reply.withTimeout(5000)):
    return ("(no reply within 5 s)", "")
  reply.read

proc connectLocal(): AsyncSocket =
  result = newAsyncSocket()
  waitFor result.connect("127.0.0.1", localPort)

proc closedByPeer(s: AsyncSocket): bool =
  ## Whether the server has closed `s`: a read then returns nothing.
  let rest = s.recv(1)
  if not waitFor(rest.withTimeout(5000)):
    return false
  rest.read == ""

proc askAlone(raw: string): Reply =
  ## Sends `raw` on a connection of its own and reads one response.
  let s = connectLocal()
  result = s.ask(raw)
  s.close()

const head = "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\n"
const chunkedHead = head & "Transfer-Encoding: chunked\r\n\r\n"

suite "bounded_http_server: the request reader":
  test "a chunked body within the limit reaches the handler, and the connection is kept":
    let s = connectLocal()
    let r = s.ask(chunkedHead & "5\r\nhello\r\n6;name=value\r\n world\r\n" &
                   "0\r\nX-Trailer: t\r\n\r\n")
    check r.status == "HTTP/1.1 200 OK"
    check r.body == "got:hello world"
    let again = s.ask("GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
    check again.status == "HTTP/1.1 200 OK"
    check again.body == "got:"
    s.close()

  test "chunks adding up to more than maxBody are refused before the excess is read":
    let before = handled
    let s = connectLocal()
    # 10 bytes are read; the next chunk's 7 would make 17 > 16.
    let r = s.ask(chunkedHead & "a\r\n0123456789\r\n7\r\n")
    check r.status.startsWith("HTTP/1.1 413")
    check s.closedByPeer
    s.close()
    check handled == before

  test "a chunk size far beyond the limit is refused, and the server goes on":
    let before = handled
    for size in ["7fffffffffff", "ffffffffffffffffffffffffffffffff", "11"]:
      check askAlone(chunkedHead & size & "\r\n").status.startsWith("HTTP/1.1 413")
    check handled == before
    check askAlone(chunkedHead & "0\r\n\r\n") == ("HTTP/1.1 200 OK", "got:")

  test "a chunk exactly at the limit is accepted":
    check askAlone(chunkedHead & "10\r\n0123456789abcdef\r\n0\r\n\r\n") ==
      ("HTTP/1.1 200 OK", "got:0123456789abcdef")

  test "malformed chunks, both framing fields, and other codings are refused":
    check askAlone(chunkedHead & "zz\r\n").status.startsWith("HTTP/1.1 400")
    check askAlone(chunkedHead & "\r\n").status.startsWith("HTTP/1.1 400")
    check askAlone(chunkedHead & "5\r\nhelloXX").status.startsWith("HTTP/1.1 400")
    check askAlone(head & "Content-Length: 5\r\nTransfer-Encoding: chunked\r\n\r\n" &
               "5\r\nhello\r\n0\r\n\r\n").status.startsWith("HTTP/1.1 400")
    check askAlone(head & "Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked\r\n\r\n" &
               "0\r\n\r\n").status.startsWith("HTTP/1.1 400")
    check askAlone(head & "Transfer-Encoding: gzip\r\n\r\n").status.startsWith("HTTP/1.1 501")
    check askAlone(head & "Transfer-Encoding: gzip, chunked\r\n\r\n" &
               "0\r\n\r\n").status.startsWith("HTTP/1.1 501")

  test "a Content-Length body is held to the same limit":
    check askAlone(head & "Content-Length: 5\r\n\r\nhello") == ("HTTP/1.1 200 OK", "got:hello")
    check askAlone(head & "Content-Length: 17\r\n\r\n").status.startsWith("HTTP/1.1 413")
    check askAlone(head & "Content-Length: 99999999999999999999999\r\n\r\n").status.startsWith("HTTP/1.1 413")
    check askAlone(head & "Content-Length: 5, 5\r\n\r\nhello").status.startsWith("HTTP/1.1 400")
    check askAlone(head & "Content-Length: -5\r\n\r\n").status.startsWith("HTTP/1.1 400")
    check askAlone(head & "\r\n").status.startsWith("HTTP/1.1 411")

  test "over-long lines and too many header lines are refused":
    check askAlone(head & "X-Long: " & "a".repeat(80) & "\r\n\r\n").status.startsWith("HTTP/1.1 413")
    check askAlone(chunkedHead & "5;" & "a".repeat(80) & "\r\n").status.startsWith("HTTP/1.1 413")
    var many = "GET /echo HTTP/1.1\r\n"
    for i in 1 .. 9:
      many.add "X-" & $i & ": v\r\n"
    check askAlone(many & "\r\n").status.startsWith("HTTP/1.1 400")
    check askAlone("BREW /echo HTTP/1.1\r\n\r\n").status.startsWith("HTTP/1.1 400")
