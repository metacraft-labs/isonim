## Bounded request reading for ``std/asynchttpserver`` listeners.
##
## ``std/asynchttpserver`` reads a ``Transfer-Encoding: chunked`` request body
## by trusting each chunk-size line: it allocates the size a line declares
## before reading the chunk, and no limit applies (the server's ``maxBody``
## bounds ``Content-Length`` bodies only). One request whose chunk-size line
## reads ``7fffffffffff`` makes the listener allocate that much, and the
## process ends before any route handler runs. The read happens inside the
## stdlib's private request loop, so no route handler can bound it.
##
## This module is that request loop with the body framing decided before any
## body byte is read. ``acceptBoundedRequest`` and ``serveBounded`` replace
## ``acceptRequest`` and ``serve`` for the same ``AsyncHttpServer`` and hand
## the callback the same ``Request``:
##
## * A request that carries a ``Transfer-Encoding`` header, chunked or any
##   other coding, declares no length that can be checked before its body is
##   read. It is refused with ``411 Length Required`` and its connection is
##   closed; the body is never read, and no callback runs.
## * A ``Content-Length`` body is read as before, up to the server's
##   ``maxBody`` (``413`` above it).
## * The request line, the header limits, ``Expect: 100-continue``,
##   keep-alive and upgraded connections follow the stdlib loop this
##   replaces, so a handler sees the same requests it saw before, apart from
##   the refused ones.
##
## The listeners IsoNim ships on ``std/asynchttpserver`` (the dev servers in
## this directory and ``isonim-review serve``) accept their connections
## through this module; ``tests/test_server_request_bounds.nim`` and
## ``tests/test_design_review_serve_request_bounds.nim`` hold each of them to
## it.

import std/[asyncdispatch, asynchttpserver, asyncnet, importutils, parseutils,
            strutils, uri]
from std/httpcore import parseHeader
from std/nativesockets import AF_INET, Domain, Port

const
  maxRequestLine = 8 * 1024
    ## The longest request line, header line or leading blank line read, as
    ## in the stdlib loop; a longer one is answered with ``413``.

type
  RequestCallback* = proc (request: Request): Future[void] {.closure, gcsafe.}
    ## The callback type ``acceptRequest`` and ``serve`` take.

proc listenerSocket(server: AsyncHttpServer): AsyncSocket =
  ## The socket ``listen`` opened. ``AsyncHttpServer`` keeps it private, and
  ## the stdlib accepts from it only inside its own request loop.
  privateAccess(AsyncHttpServer)
  server.socket

proc bodyLimit(server: AsyncHttpServer): int =
  ## The ``maxBody`` the server was created with.
  privateAccess(AsyncHttpServer)
  server.maxBody

proc sendStatusOnly(client: AsyncSocket; code: HttpCode): Future[void] =
  ## The stdlib loop's bare error answer: the status as its own body.
  let content = $code
  client.send("HTTP/1.1 " & content & "\c\LContent-Length: " &
    $content.len & "\c\L\c\L" & content)

proc refuseUndeclaredLength(client: AsyncSocket): Future[void] =
  ## ``411`` for a request whose body has no declared length. The body is
  ## still unread on the connection, so the answer says it closes.
  const content = "Length Required: send the request body with a " &
    "Content-Length header; Transfer-Encoding bodies are not read.\n"
  client.send("HTTP/1.1 " & $Http411 & "\c\L" &
    "Content-Type: text/plain; charset=utf-8\c\L" &
    "Connection: close\c\L" &
    "Content-Length: " & $content.len & "\c\L\c\L" & content)

proc parseProtocol(protocol: string): tuple[orig: string, major, minor: int] =
  ## ``HTTP/1.1`` -> ``(orig: "HTTP/1.1", major: 1, minor: 1)``.
  var i = protocol.skipIgnoreCase("HTTP/")
  if i != 5:
    raise newException(ValueError, "Invalid request protocol. Got: " &
      protocol)
  result.orig = protocol
  i.inc protocol.parseSaturatedNatural(result.major, i)
  i.inc # Skip the dot.
  i.inc protocol.parseSaturatedNatural(result.minor, i)

proc processBoundedRequest(server: AsyncHttpServer; client: AsyncSocket;
    address: string; callback: RequestCallback): Future[bool] {.async.} =
  ## Reads one request and runs ``callback`` on it. ``true`` keeps the
  ## connection for the next request, ``false`` closes it.
  var request = Request(client: client, hostname: address,
                        headers: newHttpHeaders(), url: initUri())

  # At most one empty line may precede the request line (RFC 9112 §2.2).
  var line = ""
  for _ in 0 .. 1:
    line = await client.recvLine(maxLength = maxRequestLine)
    if line == "":
      client.close()
      return false
    if line.len > maxRequestLine:
      await client.sendStatusOnly(Http413)
      client.close()
      return false
    if line != "\c\L":
      break

  # The request line: METHOD target HTTP/x.y
  var part = 0
  for linePart in line.split(' '):
    case part
    of 0:
      case linePart
      of "GET": request.reqMethod = HttpGet
      of "POST": request.reqMethod = HttpPost
      of "HEAD": request.reqMethod = HttpHead
      of "PUT": request.reqMethod = HttpPut
      of "DELETE": request.reqMethod = HttpDelete
      of "PATCH": request.reqMethod = HttpPatch
      of "OPTIONS": request.reqMethod = HttpOptions
      of "CONNECT": request.reqMethod = HttpConnect
      of "TRACE": request.reqMethod = HttpTrace
      else:
        asyncCheck client.sendStatusOnly(Http400)
        return true
    of 1:
      try:
        parseUri(linePart, request.url)
      except ValueError:
        asyncCheck client.sendStatusOnly(Http400)
        return true
    of 2:
      try:
        request.protocol = parseProtocol(linePart)
      except ValueError:
        asyncCheck client.sendStatusOnly(Http400)
        return true
    else:
      await client.sendStatusOnly(Http400)
      return true
    inc part

  # The header block, up to the empty line that ends it.
  while true:
    line = await client.recvLine(maxLength = maxRequestLine)
    if line == "":
      client.close()
      return false
    if line.len > maxRequestLine:
      await client.sendStatusOnly(Http413)
      client.close()
      return false
    if line == "\c\L":
      break
    let (key, value) = parseHeader(line)
    request.headers[key] = value
    if request.headers.len > headerLimit:
      await client.send("HTTP/1.1 400 Bad Request\c\L\c\L")
      client.close()
      return false

  # The body framing is decided here, before any body byte is read. A
  # transfer-coded body has no declared length to check, so it is refused
  # and never read; the connection closes because the body is still on it.
  if request.headers.hasKey("Transfer-Encoding"):
    await client.refuseUndeclaredLength()
    client.close()
    return false

  if request.reqMethod == HttpPost and request.headers.hasKey("Expect"):
    if "100-continue" in request.headers["Expect"]:
      await client.send("HTTP/1.1 100 Continue\c\L\c\L")
    else:
      await client.send("HTTP/1.1 417 Expectation Failed\c\L\c\L")

  if request.headers.hasKey("Content-Length"):
    var contentLength = 0
    if parseSaturatedNatural(request.headers["Content-Length"],
        contentLength) == 0:
      await request.respond(Http400, "Bad Request. Invalid Content-Length.")
      return true
    if contentLength > server.bodyLimit:
      await client.sendStatusOnly(Http413)
      return false
    request.body = await client.recv(contentLength)
    if request.body.len != contentLength:
      await request.respond(Http400,
        "Bad Request. Content-Length does not match actual.")
      return true
  elif request.reqMethod == HttpPost:
    await request.respond(Http411, "Content-Length required.")
    return true

  await callback(request)

  if "upgrade" in request.headers.getOrDefault("connection"):
    return false

  # HTTP/1.1 keeps the connection unless the client closes it; HTTP/1.0
  # closes it unless the client asks to keep it.
  if (request.protocol == HttpVer11 and
      cmpIgnoreCase(request.headers.getOrDefault("connection"), "close") != 0) or
     (request.protocol == HttpVer10 and
      cmpIgnoreCase(request.headers.getOrDefault("connection"),
        "keep-alive") == 0):
    return true
  client.close()
  return false

proc processBoundedClient(server: AsyncHttpServer; client: AsyncSocket;
    address: string; callback: RequestCallback) {.async.} =
  while not client.isClosed:
    let keep = await processBoundedRequest(server, client, address, callback)
    if not keep:
      client.close()
      break

proc acceptBoundedRequest*(server: AsyncHttpServer;
    callback: RequestCallback) {.async.} =
  ## ``acceptRequest`` with bounded request bodies: accepts one connection on
  ## the socket ``listen`` opened and serves its requests through ``callback``.
  ## Loop around it as around ``acceptRequest``.
  let (address, client) = await server.listenerSocket.acceptAddr()
  asyncCheck processBoundedClient(server, client, address, callback)

proc serveBounded*(server: AsyncHttpServer; port: Port;
    callback: RequestCallback; address = "";
    assumedDescriptorsPerRequest = -1; domain = AF_INET) {.async.} =
  ## ``serve`` with bounded request bodies: listens on ``address``:``port``
  ## and serves every connection through ``callback`` until the process
  ## ends.
  listen server, port, address, domain
  while true:
    if shouldAcceptRequest(server, assumedDescriptorsPerRequest):
      await server.acceptBoundedRequest(callback)
    else:
      poll()
