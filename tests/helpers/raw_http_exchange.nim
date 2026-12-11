## Raw HTTP/1.1 exchanges over loopback sockets, for tests that send what an
## HTTP client library will not (a chunk-size line and no chunk after it) and
## that need to see whether the listener closed the connection.

import std/[net, strutils]

const HugeChunkSize* = "7fffffffffff"
  ## 128 TiB: no allocation of this size can succeed.

type Exchange* = object
  response*: string
  closed*: bool    ## the listener closed the connection after its answer
  refused*: bool   ## nothing accepted the connection

proc freeLoopbackPort*(): int =
  let s = newSocket()
  defer: s.close()
  s.bindAddr(Port(0), "127.0.0.1")
  int(s.getLocalAddr()[1])

proc exchange*(port: int; request: string; timeoutMs = 3000): Exchange =
  ## Sends ``request`` on a new connection and reads until the listener
  ## closes it or stays silent for ``timeoutMs``.
  let s = newSocket()
  defer: s.close()
  try:
    s.connect("127.0.0.1", Port(port), timeout = timeoutMs)
  except OSError, TimeoutError:
    result.refused = true
    return
  try:
    s.send(request)
  except OSError:
    discard  # A listener that already closed; read what it said.
  while true:
    # One byte at a time: ``recv`` with a timeout waits for all of ``size``
    # and drops what it read when the timeout hits first. A buffered socket
    # serves these reads from its buffer, not one system call each.
    var buf = ""
    try:
      if s.recv(buf, 1, timeoutMs) <= 0:
        result.closed = true
        break
    except TimeoutError:
      break
    except OSError:
      result.closed = true
      break
    result.response.add buf

proc status*(e: Exchange): string =
  ## ``HTTP/1.1 411 Length Required`` -> ``411``; ``""`` without an answer.
  let parts = e.response.split("\r\n")[0].split(' ')
  if parts.len >= 2 and parts[0].startsWith("HTTP/"): parts[1] else: ""

proc quoted*(s: string): string =
  ## ``s`` as a Nim string literal, control characters spelled out.
  result.addQuoted(s)

proc describe*(e: Exchange): string =
  if e.refused: "nothing accepted the connection"
  else: "answered " & e.response.quoted &
    (if e.closed: " and closed" else: " and kept the connection open")

proc getRequest*(path: string): string =
  "GET " & path & " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"

proc hugeChunkRequest*(meth, path: string; extraHeader = ""): string =
  ## The header block and a chunk-size line declaring ``HugeChunkSize``
  ## bytes, and no chunk data: a listener that trusts the line allocates
  ## before it reads anything more.
  meth & " " & path & " HTTP/1.1\r\nHost: 127.0.0.1\r\n" &
    "Content-Type: application/json\r\n" & extraHeader &
    "Transfer-Encoding: chunked\r\n\r\n" & HugeChunkSize & "\r\n"

const HugeChunkCases* = [("PUT", ""), ("POST", "Content-Length: 2\r\n"),
                         ("POST", "")]
  ## The method and extra header of each oversized request a test sends:
  ## a PUT, a POST that also declares a ``Content-Length``, and a plain POST
  ## (last, because a listener that trusts the line ends there).
