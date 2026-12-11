## An HTTP/1.1 server with the API of `std/asynchttpserver`'s
## `AsyncHttpServer` whose request reader bounds every body, however it is
## framed.
##
## `std/asynchttpserver` reads a request's body before it calls the handler.
## It refuses a `Content-Length` larger than its `maxBody`, but it reads a
## body sent with `Transfer-Encoding: chunked` with no limit: it allocates
## each chunk at the size its chunk-size line announces, so a single request
## announcing a chunk of `7fffffffffff` bytes ends the process. A handler
## cannot prevent that, because the body is read before the handler runs.
##
## `BoundedHttpServer` reads each request itself and hands the handler the
## same `Request`, through the same callback signature, so the stdlib's
## `respond` helpers work unchanged. Its reader keeps to `RequestLimits`:
##
## * the request line and each header line are at most `maxLine` bytes
##   (413 otherwise), a request has at most `maxHeaders` header lines (400
##   otherwise), and its header lines add up to at most `maxHeaderBytes`
##   bytes (431 otherwise), which also bounds what the parsed fields take in
##   memory (a value is split at every comma);
## * a body sized by `Content-Length` is at most `maxBody` bytes (413);
## * a chunked body (RFC 9112 §7.1) is held to the same `maxBody`: each
##   chunk size is checked against what is left of it before the chunk is
##   read, so the chunks add up to at most `maxBody` bytes (413), and the
##   trailer section after the last chunk is bounded like the header section;
## * a body is read in pieces of at most 64 KiB, so it takes memory only as
##   its bytes arrive: a size that is announced and never sent costs one
##   piece, not the size;
## * a malformed request line, header line (a field name that is not a token,
##   such as one followed by whitespace before its colon) or chunk, a
##   `Content-Length` that is not one decimal number, a repeated
##   `Content-Length` or `Transfer-Encoding` line, and a request carrying both
##   of those fields are 400, a transfer coding other than `chunked` is 501,
##   and a `POST` with neither field is 411, as in `std/asynchttpserver`.
##
## A refused request is answered with `Connection: close` and its connection
## is closed, since the bytes after it cannot be framed; the server goes on
## serving its other connections. So does a transport error on a connection
## (an `OSError` from a read or a send, the handler's `respond` included, such
## as a peer that stopped answering): it closes that connection and is
## reported on stderr. Any other exception from the handler propagates, as
## with `AsyncHttpServer`. A request within the limits reaches the handler as
## `AsyncHttpServer` would hand it over, and the connection is kept open or
## closed afterwards by the same rules.
##
## The procs mirror `AsyncHttpServer`'s (`listen`, `getPort`,
## `shouldAcceptRequest`, `acceptRequest`, `serve`, `close`), so a server
## switches over by its constructor alone:
##
## ```nim
## let server = newBoundedHttpServer()   # was newAsyncHttpServer()
## waitFor server.serve(Port(8080), handler)
## ```

import std/[asyncdispatch, asynchttpserver, asyncnet, httpcore, nativesockets,
            parseutils, strutils, uri]

const
  defaultMaxBody* = 8 * 1024 * 1024
    ## The body limit when none is given: `std/asynchttpserver`'s default
    ## `maxBody`, held here for chunked bodies as well.
  defaultMaxLine* = 8 * 1024
    ## `std/asynchttpserver`'s line limit.
  defaultMaxHeaders* = 10_000
    ## `std/asynchttpserver`'s limit on header lines.
  defaultMaxHeaderBytes* = 64 * 1024
    ## The header-section limit when none is given: room for the large
    ## cookie headers browsers send to `localhost`.

type
  RequestLimits* = object
    ## The most a `BoundedHttpServer` reads of one request.
    maxBody*: int
      ## Largest body, in bytes, whether `Content-Length` sizes it or it
      ## arrives in chunks.
    maxLine*: int
      ## Longest request line, header line, chunk-size line or trailer line,
      ## in bytes.
    maxHeaders*: int
      ## Most header lines of one request, and most trailer lines after a
      ## chunked body.
    maxHeaderBytes*: int
      ## Most bytes of all the header lines of one request together (line
      ## ends not counted).

  RequestCallback* = proc (request: Request): Future[void] {.closure, gcsafe.}
    ## The handler a `BoundedHttpServer` calls: `AsyncHttpServer`'s own.

  BoundedHttpServer* = ref object
    ## A server whose request reader keeps to `limits`.
    socket: AsyncSocket
    reuseAddr: bool
    maxFDs: int
    limits*: RequestLimits

func requestLimits*(maxBody = defaultMaxBody; maxLine = defaultMaxLine;
                    maxHeaders = defaultMaxHeaders;
                    maxHeaderBytes = defaultMaxHeaderBytes): RequestLimits =
  ## Limits for `newBoundedHttpServer`; a negative value counts as 0.
  RequestLimits(maxBody: max(maxBody, 0), maxLine: max(maxLine, 0),
                maxHeaders: max(maxHeaders, 0),
                maxHeaderBytes: max(maxHeaderBytes, 0))

proc newBoundedHttpServer*(limits = requestLimits();
                           reuseAddr = true): BoundedHttpServer =
  ## A server that is not listening yet; see `listen` and `serve`.
  BoundedHttpServer(limits: limits, reuseAddr: reuseAddr)

# ---------------------------------------------------------------------------
# Reading one request
# ---------------------------------------------------------------------------

const accepted = HttpCode(0)
  ## Not a status: what the body reader returns for a body it has read.

const TokenChars = {'!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^',
                    '_', '`', '|', '~', '0'..'9', 'a'..'z', 'A'..'Z'}
  ## The characters of an HTTP token (RFC 9110 §5.6.2), such as a field name.

type ChunkSize = enum
  csSize       ## a size within the budget
  csTooLarge   ## a size beyond the budget
  csMalformed  ## not a chunk-size line

func parseChunkSize(line: string; budget: int; size: var int): ChunkSize =
  ## Reads the size a chunk-size line announces: hexadecimal digits, then
  ## optionally whitespace and a `;` chunk extension, which is ignored. It
  ## stops at the first digit that takes the size past `budget`, so the size
  ## it computes never exceeds `budget`, however many digits the line has.
  size = 0
  var i = 0
  while i < line.len and line[i] in HexDigits:
    let digit =
      case line[i]
      of '0'..'9': ord(line[i]) - ord('0')
      of 'a'..'f': ord(line[i]) - ord('a') + 10
      else: ord(line[i]) - ord('A') + 10
    # size * 16 + digit > budget, written so that it cannot overflow.
    if digit > budget or size > (budget - digit) div 16:
      return csTooLarge
    size = size * 16 + digit
    inc i
  if i == 0:
    return csMalformed
  while i < line.len and line[i] in {' ', '\t'}:
    inc i
  if i < line.len and line[i] != ';':
    return csMalformed
  csSize

const readPiece = 64 * 1024
  ## The most a body read asks the connection for at once.

proc recvBody(client: AsyncSocket; size: int): Future[string] {.async.} =
  ## Reads `size` bytes in pieces of at most `readPiece`, so the result grows
  ## only as bytes arrive; fewer bytes when the peer closes first.
  var data = ""
  while data.len < size:
    let piece = await client.recv(min(size - data.len, readPiece))
    if piece.len == 0:
      break
    data.add piece
  return data

proc readChunkedBody(client: AsyncSocket; limits: RequestLimits):
    Future[tuple[code: HttpCode, body: string]] {.async.} =
  ## Decodes a chunked body. Each chunk size is checked against what is left
  ## of `limits.maxBody` before the chunk is read, so the body never grows
  ## past it; the trailer section that ends the body is read and dropped.
  var body = ""
  while true:
    let line = await client.recvLine(maxLength = limits.maxLine)
    if line.len > limits.maxLine:
      return (Http413, "")
    var size = 0
    case parseChunkSize(line, max(limits.maxBody - body.len, 0), size)
    of csMalformed: return (Http400, "")
    of csTooLarge: return (Http413, "")
    of csSize: discard
    if size == 0:
      break
    let data = await recvBody(client, size)
    if data.len != size:
      return (Http400, "")
    body.add data
    let lineEnd = await client.recv(2)
    if lineEnd != "\c\L":
      return (Http400, "")
  var trailers = 0
  while true:
    let line = await client.recvLine(maxLength = limits.maxLine)
    if line == "\c\L":
      break
    if line.len == 0:
      return (Http400, "")
    if line.len > limits.maxLine:
      return (Http413, "")
    inc trailers
    if trailers > limits.maxHeaders:
      return (Http400, "")
  return (accepted, body)

func parseRequestLine(line: string; request: var Request): bool =
  ## Reads `METHOD target HTTP/major.minor` into `request`.
  let parts = line.split(' ')
  if parts.len != 3:
    return false
  case parts[0]
  of "GET": request.reqMethod = HttpGet
  of "POST": request.reqMethod = HttpPost
  of "HEAD": request.reqMethod = HttpHead
  of "PUT": request.reqMethod = HttpPut
  of "DELETE": request.reqMethod = HttpDelete
  of "PATCH": request.reqMethod = HttpPatch
  of "OPTIONS": request.reqMethod = HttpOptions
  of "CONNECT": request.reqMethod = HttpConnect
  of "TRACE": request.reqMethod = HttpTrace
  else: return false
  try:
    parseUri(parts[1], request.url)
  except ValueError:
    return false
  let protocol = parts[2]
  if not protocol.startsWith("HTTP/"):
    return false
  let version = protocol[5 .. ^1].split('.')
  if version.len != 2:
    return false
  var major, minor = 0
  if version[0].len == 0 or version[1].len == 0 or
      parseSaturatedNatural(version[0], major) != version[0].len or
      parseSaturatedNatural(version[1], minor) != version[1].len:
    return false
  request.protocol = (orig: protocol, major: major, minor: minor)
  true

func onlyChunked(codings: HttpHeaderValues): bool =
  ## Whether a `Transfer-Encoding` field names one coding, `chunked`.
  let names = seq[string](codings)
  names.len == 1 and cmpIgnoreCase(names[0].strip, "chunked") == 0

proc refuse(client: AsyncSocket; code: HttpCode) {.async.} =
  ## Answers `code` and closes the connection: the bytes after a refused
  ## request cannot be framed, so nothing more is read from it.
  let content = $code
  try:
    await client.send("HTTP/1.1 " & content & "\c\L" &
                      "Content-Length: " & $content.len & "\c\L" &
                      "Connection: close\c\L\c\L" & content)
  except CatchableError:
    discard # the peer has gone; there is nobody left to answer
  client.close()

proc continueIfExpected(request: Request) {.async.} =
  ## Sends the interim `100 Continue` a client waits for before its body.
  if "100-continue" in request.headers.getOrDefault("Expect"):
    await request.client.send("HTTP/1.1 100 Continue\c\L\c\L")

proc serveRequest(client: AsyncSocket; address: string; limits: RequestLimits;
                  callback: RequestCallback): Future[bool] {.async.} =
  ## Reads one request from `client` within `limits` and hands it to
  ## `callback`. Returns whether the connection carries on to another one.
  var request = Request(client: client, hostname: address,
                        headers: newHttpHeaders(), url: initUri())

  # The request line, after at most one empty line (RFC 9112 §2.2).
  var line = ""
  for _ in 0 .. 1:
    line = await client.recvLine(maxLength = limits.maxLine)
    if line.len == 0:
      return false # the peer closed the connection
    if line != "\c\L":
      break
  if line.len > limits.maxLine:
    await refuse(client, Http413)
    return false
  if not parseRequestLine(line, request):
    await refuse(client, Http400)
    return false

  # The header section.
  var headerLines, headerBytes = 0
  while true:
    line = await client.recvLine(maxLength = limits.maxLine)
    if line.len == 0:
      return false
    if line.len > limits.maxLine:
      await refuse(client, Http413)
      return false
    if line == "\c\L":
      break
    inc headerLines
    if headerLines > limits.maxHeaders:
      await refuse(client, Http400)
      return false
    headerBytes += line.len
    if headerBytes > limits.maxHeaderBytes:
      await refuse(client, Http431)
      return false
    # A field name is a token right before its colon (RFC 9112 §5.1).
    let colon = line.find(':')
    if colon <= 0 or not line[0 ..< colon].allCharsInSet(TokenChars):
      await refuse(client, Http400)
      return false
    let (key, value) = parseHeader(line)
    if request.headers.hasKey(key) and
        (cmpIgnoreCase(key, "Content-Length") == 0 or
         cmpIgnoreCase(key, "Transfer-Encoding") == 0):
      await refuse(client, Http400)
      return false
    request.headers[key] = value

  # The body, framed by Transfer-Encoding or Content-Length, never both.
  let chunked = request.headers.hasKey("Transfer-Encoding")
  let sized = request.headers.hasKey("Content-Length")
  if chunked and sized:
    await refuse(client, Http400)
    return false
  if chunked:
    if not onlyChunked(request.headers["Transfer-Encoding"]):
      await refuse(client, Http501)
      return false
    await continueIfExpected(request)
    let (code, body) = await readChunkedBody(client, limits)
    if code != accepted:
      await refuse(client, code)
      return false
    request.body = body
  elif sized:
    let values = seq[string](request.headers["Content-Length"])
    let digits = if values.len == 1: values[0].strip else: ""
    if digits.len == 0 or not digits.allCharsInSet(Digits):
      await refuse(client, Http400)
      return false
    var length = 0
    discard parseSaturatedNatural(digits, length)
    if length > limits.maxBody:
      await refuse(client, Http413)
      return false
    if length > 0:
      await continueIfExpected(request)
      request.body = await recvBody(client, length)
      if request.body.len != length:
        return false # the peer closed the connection mid-body
  elif request.reqMethod == HttpPost:
    await refuse(client, Http411)
    return false

  await callback(request)

  # Keep the connection by asynchttpserver's rules.
  if "upgrade" in request.headers.getOrDefault("connection"):
    return false
  let connection = request.headers.getOrDefault("connection")
  return (request.protocol == HttpVer11 and
          cmpIgnoreCase(connection, "close") != 0) or
         (request.protocol == HttpVer10 and
          cmpIgnoreCase(connection, "keep-alive") == 0)

proc serveConnection*(client: AsyncSocket; address: string;
                      limits: RequestLimits;
                      callback: RequestCallback) {.async.} =
  ## Serves the requests of one accepted connection, each read within
  ## `limits`, until the connection closes. For a server with an accept loop
  ## of its own; `BoundedHttpServer` calls it for every connection.
  ##
  ## An `OSError` on the connection, from a read or a send (the handler's
  ## `respond` included), closes it and is reported on stderr instead of
  ## failing the returned future: under `asyncCheck` that would end the
  ## process. Other exceptions from `callback` propagate.
  while not client.isClosed:
    var carryOn = false
    try:
      carryOn = await serveRequest(client, address, limits, callback)
    except OSError as e:
      stderr.writeLine "bounded_http_server: closed the connection from ",
        address, ": ", e.msg.split('\n')[0]
    if not carryOn:
      if not client.isClosed:
        client.close()
      break

# ---------------------------------------------------------------------------
# The server: AsyncHttpServer's procs
# ---------------------------------------------------------------------------

proc listen*(server: BoundedHttpServer; port: Port; address = "";
             domain = AF_INET) =
  ## Binds and listens on `address`:`port` (`Port(0)` picks a free port;
  ## `getPort` reads it back).
  when declared(maxDescriptors):
    server.maxFDs =
      try: maxDescriptors()
      except OSError: nimMaxDescriptorsFallback
  else:
    server.maxFDs = nimMaxDescriptorsFallback
  server.socket = newAsyncSocket(domain)
  if server.reuseAddr:
    server.socket.setSockOpt(OptReuseAddr, true)
  server.socket.bindAddr(port, address)
  server.socket.listen()

proc getPort*(server: BoundedHttpServer): Port =
  ## The port `server` listens on.
  getLocalAddr(server.socket)[1]

proc shouldAcceptRequest*(server: BoundedHttpServer;
                          assumedDescriptorsPerRequest = 5): bool =
  ## Whether the process has the file descriptors left for one more
  ## connection, as `AsyncHttpServer.shouldAcceptRequest` decides it.
  assumedDescriptorsPerRequest < 0 or
    activeDescriptors() + assumedDescriptorsPerRequest < server.maxFDs

proc acceptRequest*(server: BoundedHttpServer;
                    callback: RequestCallback) {.async.} =
  ## Accepts one connection and serves its requests in the background.
  let (address, client) = await server.socket.acceptAddr()
  asyncCheck serveConnection(client, address, server.limits, callback)

proc serve*(server: BoundedHttpServer; port: Port; callback: RequestCallback;
            address = ""; assumedDescriptorsPerRequest = -1;
            domain = AF_INET) {.async.} =
  ## Listens on `address`:`port` and serves every connection, for ever.
  server.listen(port, address, domain)
  while true:
    if server.shouldAcceptRequest(assumedDescriptorsPerRequest):
      let (clientAddress, client) = await server.socket.acceptAddr()
      asyncCheck serveConnection(client, clientAddress, server.limits,
                                 callback)
    else:
      poll()

proc close*(server: BoundedHttpServer) =
  ## Stops listening; connections already accepted are served to their end.
  server.socket.close()
