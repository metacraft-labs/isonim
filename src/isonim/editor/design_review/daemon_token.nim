## The review daemon's launch token (SEC-972).
##
## `isonim-review serve` mints a token when it starts: 32 bytes from the
## operating system's CSPRNG, written as 64 lower-case hexadecimal digits.
## Every request but `GET /health` and an allowed origin's preflight must
## carry it as `X-IsoNim-Review-Token` (`cmd_serve.dispatch`). The token is
## never logged and never sent in a response; the daemon hands it to its
## clients through its token file:
##
## * `--token-file <path>`, else `$ISONIM_REVIEW_TOKEN_FILE`, else
##   `<runtime>/isonim-review/token-<port>`, where `<runtime>` is
##   `$XDG_RUNTIME_DIR`, else `~/.isonim/run`, and `<port>` the daemon's
##   bound port;
## * in a private directory: created at 0700 if missing, and refused unless
##   it is a directory (not a symbolic link) of this user with mode 0700;
## * written to a fresh file beside it (`O_CREAT|O_EXCL|O_NOFOLLOW`, 0600 set
##   on the descriptor before any byte), synced, and renamed over the path,
##   so the path never holds a partly written token;
## * removed on a clean exit if it is still the file the daemon wrote.
##
## A reader (`readReviewToken`: the front proxies, the command-line clients,
## tools, tests) opens it without following a symbolic link and uses it only
## if it is a regular file of the reader's user with mode 0600 holding
## exactly the 64 digits and an optional newline.

import std/[httpclient, httpcore, net, os, oserrors, posix, strtabs, strutils, sysrand, uri]
import ../../server/constant_time

const
  ReviewTokenHeader* = "X-IsoNim-Review-Token"
  ReviewTokenFileEnv* = "ISONIM_REVIEW_TOKEN_FILE"
  ReviewTokenHexLen* = 64
  WithheldFromChildren* = [ReviewTokenFileEnv, "ISONIM_EDITOR_BROWSER_BOOTSTRAP"]
    ## What no process the daemon or a command-line client starts (an agent,
    ## the Harbor runtime and what it runs) may inherit: the variable that
    ## names the daemon's token file, and the browser's bootstrap credential.

proc childEnvironment*(): StringTableRef =
  ## This process's environment without `WithheldFromChildren`, for a child
  ## process.
  result = newStringTable(modeCaseSensitive)
  for key, value in envPairs(): result[key] = value
  for key in WithheldFromChildren: result.del(key)

var chosenReviewTokenFile: string
  ## The token file a command-line client was pointed at, kept in the process
  ## instead of its environment.

proc keepReviewTokenFile*(explicit: string): string =
  ## `explicit`, else `$ISONIM_REVIEW_TOKEN_FILE`; the variable is then removed
  ## from this process's environment, so that nothing this process starts
  ## inherits it. Returns the path ("" when neither names one), which
  ## `reviewTokenFileFor` uses from then on. Call it once, at startup, before
  ## any thread or child process is started.
  result = if explicit.len > 0: explicit else: getEnv(ReviewTokenFileEnv)
  delEnv(ReviewTokenFileEnv)
  chosenReviewTokenFile = result

type
  ReviewTokenError* = object of CatchableError
    ## The token file cannot be written or read. The message names the path
    ## and the reason, never the token.

var O_NOFOLLOW {.importc, header: "<fcntl.h>".}: cint
proc c_rename(oldpath, newpath: cstring): cint {.importc: "rename", header: "<stdio.h>".}

var written: tuple[path: string, dev: Dev, ino: Ino]
  ## The file this process wrote, for `removeReviewToken`.

proc refuse(path, why: string) {.noreturn.} =
  raise newException(ReviewTokenError, "the review token file " & path & ": " & why)

proc toHexLower(bytes: openArray[byte]): string =
  for b in bytes: result.add toHex(int(b), 2).toLowerAscii()

proc mintReviewToken*(): string =
  ## A new launch token: 32 bytes from the OS CSPRNG, as 64 hex digits.
  var bytes: array[32, byte]
  if not urandom(bytes):
    raise newException(ReviewTokenError, "no random bytes for a launch token")
  toHexLower(bytes)

proc isReviewToken*(text: string): bool =
  ## Exactly `ReviewTokenHexLen` lower-case hexadecimal digits.
  if text.len != ReviewTokenHexLen: return false
  for c in text:
    if c notin {'0'..'9', 'a'..'f'}: return false
  true

proc reviewRuntimeDir*(): string =
  ## `$XDG_RUNTIME_DIR/isonim-review`, else `~/.isonim/run/isonim-review`.
  let runtime = getEnv("XDG_RUNTIME_DIR")
  let base = if runtime.len > 0: runtime else: getHomeDir() / ".isonim" / "run"
  base / "isonim-review"

proc defaultReviewTokenFile*(port: int): string =
  ## The token file of a daemon on `port` that was given no path.
  reviewRuntimeDir() / ("token-" & $port)

proc reviewTokenFileFor*(explicit: string; port: int): string =
  ## `explicit`, else the path `keepReviewTokenFile` kept, else
  ## `$ISONIM_REVIEW_TOKEN_FILE`, else the default for `port`.
  var kept: string
  {.cast(gcsafe).}:
    kept = chosenReviewTokenFile
  if explicit.len > 0: explicit
  elif kept.len > 0: kept
  elif getEnv(ReviewTokenFileEnv).len > 0: getEnv(ReviewTokenFileEnv)
  else: defaultReviewTokenFile(port)

proc requirePrivateDir*(dir: string) =
  ## Create `dir` (and any missing parent) at 0700 if it is missing; raise
  ## `ReviewTokenError` unless it is then a directory, not a symbolic link,
  ## of this user with mode 0700.
  if dir.len == 0: refuse(dir, "no directory")
  var st: Stat
  if lstat(dir.cstring, st) != 0:
    let parent = dir.parentDir
    if parent.len > 0 and parent != dir and lstat(parent.cstring, st) != 0:
      requirePrivateDir(parent)
    if mkdir(dir.cstring, Mode(0o700)) != 0 and osLastError() != OSErrorCode(EEXIST):
      refuse(dir, "cannot create it (" & osErrorMsg(osLastError()) & ")")
    if lstat(dir.cstring, st) != 0:
      refuse(dir, osErrorMsg(osLastError()))
  if not S_ISDIR(st.st_mode):
    refuse(dir, "its directory is not a directory (or is a symbolic link)")
  if st.st_uid != geteuid():
    refuse(dir, "its directory belongs to another user")
  if (st.st_mode.int and 0o777) != 0o700:
    refuse(dir, "its directory is not mode 0700")

proc checkReviewTokenDir*(path: string) =
  ## `requirePrivateDir` for the directory of the token file `path`.
  requirePrivateDir(path.parentDir)

proc publishReviewToken*(path, token: string) =
  ## Write `token` and a newline to `path` as the module comment describes.
  ## Raises `ReviewTokenError`, leaving `path` as it was.
  requirePrivateDir(path.parentDir)
  var nonce: array[8, byte]
  if not urandom(nonce): refuse(path, "no random bytes for a temporary name")
  let temp = path & "." & toHexLower(nonce) & ".tmp"
  let fd = posix.open(temp.cstring,
    O_WRONLY or O_CREAT or O_EXCL or O_NOFOLLOW or O_CLOEXEC or O_NOCTTY, Mode(0o600))
  if fd < 0:
    refuse(path, "cannot create a file beside it (" & osErrorMsg(osLastError()) & ")")
  proc fail(why: string) {.noreturn.} =
    discard posix.close(fd)
    discard posix.unlink(temp.cstring)
    refuse(path, why)
  # 0600 before the first byte, whatever the umask left.
  if fchmod(fd, Mode(0o600)) != 0: fail(osErrorMsg(osLastError()))
  let text = token & "\n"
  var off = 0
  while off < text.len:
    let w = posix.write(fd, unsafeAddr text[off], text.len - off)
    if w < 0:
      if osLastError() == OSErrorCode(EINTR): continue
      fail("cannot write it")
    off += int(w)
  if fsync(fd) != 0: fail("cannot sync it")
  var st: Stat
  if fstat(fd, st) != 0: fail(osErrorMsg(osLastError()))
  if posix.close(fd) != 0:
    discard posix.unlink(temp.cstring)
    refuse(path, "cannot close it")
  if c_rename(temp.cstring, path.cstring) != 0:
    let err = osLastError()
    discard posix.unlink(temp.cstring)
    refuse(path, osErrorMsg(err))
  written = (path, st.st_dev, st.st_ino)

proc removeReviewToken*() =
  ## Remove the file `publishReviewToken` wrote, if `path` still names it.
  if written.path.len == 0: return
  var st: Stat
  if lstat(written.path.cstring, st) == 0 and st.st_dev == written.dev and
     st.st_ino == written.ino:
    discard posix.unlink(written.path.cstring)
  written.path = ""

proc readReviewToken*(path: string): string =
  ## The token in the file at `path`, checked as the module comment
  ## describes. Raises `ReviewTokenError`.
  let fd = posix.open(path.cstring,
    O_RDONLY or O_NOFOLLOW or O_NONBLOCK or O_NOCTTY or O_CLOEXEC)
  if fd < 0: refuse(path, "cannot open it (" & osErrorMsg(osLastError()) & ")")
  defer: discard posix.close(fd)
  var st: Stat
  if fstat(fd, st) != 0 or not S_ISREG(st.st_mode):
    refuse(path, "it is not a regular file")
  if st.st_uid != geteuid(): refuse(path, "it belongs to another user")
  if (st.st_mode.int and 0o777) != 0o600: refuse(path, "it is not mode 0600")
  var buf = newString(ReviewTokenHexLen + 2)
  var n = 0
  while n < buf.len:
    let r = posix.read(fd, addr buf[n], buf.len - n)
    if r < 0:
      if osLastError() == OSErrorCode(EINTR): continue
      refuse(path, "cannot read it")
    if r == 0: break
    n += int(r)
  buf.setLen(n)
  if buf.endsWith("\n"): buf.setLen(buf.len - 1)
  if not isReviewToken(buf): refuse(path, "it does not hold a launch token")
  buf

proc daemonUrlPort*(daemonUrl: string): int =
  ## The port of `daemonUrl` (`http://127.0.0.1:8113`): explicit, else the
  ## scheme's.
  let parsed = parseUri(daemonUrl)
  if parsed.port.len > 0: parseInt(parsed.port)
  elif parsed.scheme == "https": 443
  else: 80

proc isLoopbackAddress*(address: string): bool =
  ## An IP address in `127.0.0.0/8` or `::1`, written as one. A zone after
  ## `%` is accepted on the IPv6 address only.
  let parts = address.split('%', maxsplit = 1)
  try:
    let ip = parseIpAddress(parts[0])
    case ip.family
    of IpAddressFamily.IPv4: parts.len == 1 and ip.address_v4[0] == 127
    of IpAddressFamily.IPv6: ip == parseIpAddress("::1")
  except ValueError:
    false

proc isLoopbackDaemonUrl*(daemonUrl: string): bool =
  ## Whether `daemonUrl`'s host is `localhost` or a loopback IP address. The
  ## daemon listens on loopback only, and its launch token is sent to no
  ## other host.
  let host = parseUri(daemonUrl).hostname
  host.toLowerAscii == "localhost" or isLoopbackAddress(host)

proc displayDaemonUrl*(daemonUrl: string): string =
  ## `daemonUrl` for a message: without any user name or password.
  var parsed = parseUri(daemonUrl)
  if parsed.username.len == 0 and parsed.password.len == 0: return daemonUrl
  parsed.username = ""
  parsed.password = ""
  $parsed

proc reviewTokenForUrl*(daemonUrl: string): string =
  ## The launch token of the daemon at `daemonUrl`, from
  ## `$ISONIM_REVIEW_TOKEN_FILE`, else the default file for its port.
  ## Raises `ReviewTokenError`, without reading any file, when `daemonUrl`
  ## is not a loopback URL (`isLoopbackDaemonUrl`).
  if not isLoopbackDaemonUrl(daemonUrl):
    raise newException(ReviewTokenError, "daemon URL " &
      displayDaemonUrl(daemonUrl) &
      " is not loopback; the review daemon's launch token is sent only to a loopback daemon")
  readReviewToken(reviewTokenFileFor("", daemonUrlPort(daemonUrl)))

type
  DaemonConnection* = object
    ## A connection `connectReviewDaemon` opened.
    socket*: Socket
    hostHeader*: string  ## The `Host` value: host (IPv6 in brackets) and port.
    basePath*: string    ## The URL's path without a trailing `/`; "" for none.
    token*: string       ## The daemon's launch token.

proc connectReviewDaemon*(daemonUrl: string;
                          timeoutMs = 5_000): DaemonConnection =
  ## Open a connection to the daemon at `daemonUrl` for a request written by
  ## hand (the event-stream clients). The token is read first, so a URL that
  ## is not loopback raises `ReviewTokenError` before any connection; the
  ## connection then goes to the host `isLoopbackDaemonUrl` checked (one
  ## parse of the URL, `parseUri`). Raises `OSError` when the connection
  ## fails.
  result.token = reviewTokenForUrl(daemonUrl)
  let parsed = parseUri(daemonUrl)
  let host = parsed.hostname
  let port = daemonUrlPort(daemonUrl)
  let v6 = ':' in host
  result.hostHeader = (if v6: "[" & host & "]" else: host) & ":" & $port
  result.basePath =
    if parsed.path.len == 0 or parsed.path == "/": ""
    elif parsed.path.endsWith("/"): parsed.path[0 .. ^2]
    else: parsed.path
  let socket = newSocket(if v6: Domain.AF_INET6 else: Domain.AF_INET)
  try:
    socket.connect(host, Port(port), timeoutMs)
  except CatchableError as e:
    socket.close()
    raise e
  result.socket = socket

proc withReviewToken*(daemonUrl: string;
                      headers: openArray[(string, string)]): HttpHeaders =
  ## `headers` plus the launch token of the daemon at `daemonUrl`.
  var all = @headers
  all.add (ReviewTokenHeader, reviewTokenForUrl(daemonUrl))
  newHttpHeaders(all)

type
  ReviewDaemonAnswer* = tuple[code: int, body: string]
    ## The daemon's answer to `reviewDaemonFetch`: its status code (0 when
    ## the status line has none) and its body.

proc reviewDaemonFetch*(url: string; httpMethod: HttpMethod; body = "";
                        headers: openArray[(string, string)] = [];
                        timeoutMs = 10_000): ReviewDaemonAnswer =
  ## Send one request, with the launch token (`withReviewToken`), to the
  ## daemon at `url` (its base URL and the path), and return the daemon's
  ## answer as it came. No other request follows, whatever the answer: one
  ## that points to another URL is returned as it is, so the token goes to
  ## `url`'s daemon and nowhere else. Every command-line and library client
  ## that sends the token sends it through here (`connectReviewDaemon` for
  ## the event streams). Raises `ReviewTokenError` as `withReviewToken` does,
  ## before any connection, and what the HTTP client raises.
  let all = withReviewToken(url, headers)
  let client = newHttpClient(maxRedirects = 0, timeout = timeoutMs)
  defer: client.close()
  let resp = client.request(url, httpMethod = httpMethod, body = body, headers = all)
  let code = try: parseInt(resp.status.split(' ')[0]) except ValueError: 0
  (code: code, body: resp.body)

proc reviewTokenMatches*(presented: openArray[string]; token: string): bool =
  ## Whether `presented` (the request's values of `X-IsoNim-Review-Token`)
  ## is exactly one value equal to `token`, compared in constant time.
  presented.len == 1 and token.len == ReviewTokenHexLen and
    constantTimeEquals(presented[0], token)
