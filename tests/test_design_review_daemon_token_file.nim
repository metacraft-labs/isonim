## test_design_review_daemon_token_file — the review daemon's launch token
## file and loopback bind (SEC-972).
##
## The real daemon (`isonim-review serve --agent-routes-only`, no Postgres)
## is started with its output in a file this test reads. Every listener is on
## 127.0.0.1; the non-loopback addresses given are ones this host cannot
## listen on (a TEST-NET address, a documentation IPv6 address, an `.invalid`
## name), so a daemon that failed to refuse one would fail to bind rather
## than listen on a network interface. The claims:
##
##   1. `--token-file` gets the token before `READY`: a regular file, mode
##      0600, 64 lower-case hex digits and a newline, in a 0700 directory;
##      the token is in no output line; it admits a request; the file is
##      removed on a clean exit (SIGTERM); each start writes a new token in
##      a new file, replacing a leftover.
##   2. Without `--token-file`, `$ISONIM_REVIEW_TOKEN_FILE` is used, else
##      `$XDG_RUNTIME_DIR/isonim-review/token-<port>`, whose directory is
##      created at 0700.
##   3. A token file whose directory is not 0700, is a symbolic link, or is
##      not a directory, is refused before binding: exit 2, no `READY`, no
##      file. So is a non-loopback bind, from `--bind` or the config file,
##      with a message saying so.
##   4. `readReviewToken` accepts only a regular file of this user, mode
##      0600, not a symbolic link, holding exactly a token.
##   5. A client reads the token only for a daemon URL whose host is
##      `localhost` or a loopback IP address (`reviewTokenForUrl`,
##      `withReviewToken`); for any other host it raises before reading the
##      file, and the CLI (`campaign list --daemon`) exits 2 with the reason
##      (no trace), without sending a request and without the token in its
##      output. The URL must be `http`, and its host the address as written,
##      with no zone after `%`. The reason names the daemon URL without its
##      user name or password.
##   6. The event-stream clients (`chat`'s prompt stream, `campaign start`)
##      connect through `connectReviewDaemon`, which refuses a URL that is
##      not loopback as written before connecting, and then connects to the
##      host it checked: URLs that resolve to a 127.0.0.1 listener but are
##      not loopback as written raise `ReviewTokenError` and leave no
##      connection waiting; the loopback URL connects (the positive control).

import std/[httpcore, net, os, osproc, posix, strtabs, strutils, tempfiles, times, unittest]

import isonim/editor/design_review/daemon_token
import ../tools/isonim_review/cmd_chat

const
  RepoRoot = currentSourcePath().parentDir.parentDir
  CliPath = RepoRoot / "build" / "bin" / "isonim-review"

type Daemon = object
  process: Process
  log: string
  port: int

proc start(args: seq[string]; env: openArray[(string, string)] = []): Daemon =
  result.log = genTempPath("isonim-review-token-test-", ".log")
  var all = @["-c", "log=$1; shift; exec \"$@\" > \"$log\" 2>&1", "daemon",
              result.log, CliPath, "serve", "--agent-routes-only", "--port", "0"]
  all.add args
  var environment = newStringTable()
  for (k, v) in envPairs(): environment[k] = v
  environment.del(ReviewTokenFileEnv)
  for (k, v) in env: environment[k] = v
  result.process = startProcess("/bin/sh", args = all, env = environment, options = {})

proc output(d: Daemon): string =
  try: readFile(d.log) except IOError: ""

proc waitReady(d: var Daemon): bool =
  let deadline = epochTime() + 30
  while epochTime() < deadline:
    for line in d.output.splitLines:
      if line.startsWith("READY "):
        d.port = parseInt(line[6 .. ^1].strip)
        return true
    if not d.process.running: return false
    sleep 50
  false

proc stop(d: Daemon): int =
  if d.process.running:
    discard kill(d.process.processID.Pid, SIGTERM)
  result = d.process.waitForExit(20_000)
  d.process.close()

proc privateDir(): string =
  result = createTempDir("isonim-review-token-", "")
  setFilePermissions(result, {fpUserRead, fpUserWrite, fpUserExec})

proc mode(path: string): int =
  var st: Stat
  doAssert lstat(path.cstring, st) == 0
  st.st_mode.int and 0o777

proc inode(path: string): Ino =
  var st: Stat
  doAssert lstat(path.cstring, st) == 0
  st.st_ino

proc wrongTokenFor(token: string): string =
  ## A well-formed token that is not `token`.
  result = token
  result[0] = if token[0] == '0': '1' else: '0'

proc readFileOrEmpty(path: string): string =
  try: readFile(path) except IOError: ""

proc get(port: int; token: string): string =
  ## The status of `GET /no/such` with `token`.
  let (o, _) = execCmdEx("curl -s -o /dev/null -w '%{http_code}' -H 'X-IsoNim-Review-Token: " &
    token & "' http://127.0.0.1:" & $port & "/no/such")
  o.strip

suite "isonim-review daemon: the launch token file (SEC-972)":

  test "test_the_token_file_is_written_private_and_removed":
    let dir = privateDir()
    defer: removeDir(dir)
    let path = dir / "token"
    var tokens: seq[string]
    var inodes: seq[Ino]
    for round in 0 .. 1:
      var d = start(@["--token-file", path])
      check d.waitReady()
      check fileExists(path)
      check mode(path) == 0o600
      check mode(dir) == 0o700
      let text = readFile(path)
      check text.len == 65 and text.endsWith("\n") and isReviewToken(text[0 .. 63])
      let token = readReviewToken(path)
      check token == text[0 .. 63]
      check get(d.port, token) == "404"
      check get(d.port, wrongTokenFor(token)) == "401"
      tokens.add token
      inodes.add inode(path)
      let exit = d.stop()
      check exit == 0
      check token notin d.output
      check not fileExists(path)
      # A leftover at the path is replaced by the next start's file.
      if round == 0: writeFile(path, "leftover\n")
      removeFile(d.log)
    check tokens[0] != tokens[1]
    check inodes[0] != inodes[1]

  test "test_the_default_token_file_is_under_the_runtime_directory":
    let runtime = privateDir()
    defer: removeDir(runtime)
    var d = start(@[], [("XDG_RUNTIME_DIR", runtime)])
    check d.waitReady()
    let path = runtime / "isonim-review" / ("token-" & $d.port)
    check fileExists(path)
    check mode(runtime / "isonim-review") == 0o700
    check mode(path) == 0o600
    check get(d.port, readFileOrEmpty(path).strip) == "404"
    check d.stop() == 0
    check not fileExists(path)
    let named = privateDir()
    defer: removeDir(named)
    var e = start(@[], [("XDG_RUNTIME_DIR", runtime), (ReviewTokenFileEnv, named / "t")])
    check e.waitReady()
    check fileExists(named / "t")
    check not fileExists(runtime / "isonim-review" / ("token-" & $e.port))
    check e.stop() == 0

  test "test_a_token_file_outside_a_private_directory_is_refused_before_binding":
    let base = privateDir()
    defer: removeDir(base)
    let open755 = base / "open"
    createDir(open755)
    setFilePermissions(open755, {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead,
                                 fpGroupExec, fpOthersRead, fpOthersExec})
    let target = base / "target"
    createDir(target)
    setFilePermissions(target, {fpUserRead, fpUserWrite, fpUserExec})
    createSymlink(target, base / "link")
    writeFile(base / "file", "")
    for dir in [open755, base / "link", base / "file"]:
      checkpoint(dir)
      var d = start(@["--token-file", dir / "token"])
      check not d.waitReady()
      check d.stop() == 2
      check "review token file" in d.output
      check "READY" notin d.output
      check not fileExists(dir / "token")
      check not fileExists(target / "token")
      removeFile(d.log)

  test "test_a_non_loopback_bind_is_refused_before_binding":
    let dir = privateDir()
    defer: removeDir(dir)
    for address in ["192.0.2.1", "2001:db8::1", "example.invalid", "10.0.0.1"]:
      checkpoint(address)
      var d = start(@["--bind", address, "--token-file", dir / "token"])
      check not d.waitReady()
      check d.stop() == 2
      check "is not a loopback address" in d.output
      check not fileExists(dir / "token")
      removeFile(d.log)
    let cfg = dir / "cfg.toml"
    writeFile(cfg, "[server]\nbind = \"192.0.2.1\"\n")
    var d = start(@["--config", cfg, "--token-file", dir / "token"])
    check not d.waitReady()
    check d.stop() == 2
    check "is not a loopback address" in d.output
    # Positive control: a loopback address other than the default.
    var ok = start(@["--bind", "localhost", "--token-file", dir / "token"])
    check ok.waitReady()
    check ok.stop() == 0

  test "test_read_review_token_refuses_anything_but_a_private_token_file":
    let dir = privateDir()
    defer: removeDir(dir)
    let good = dir / "good"
    let token = mintReviewToken()
    publishReviewToken(good, token)
    check readReviewToken(good) == token
    check mode(good) == 0o600
    writeFile(dir / "bare", token)
    setFilePermissions(dir / "bare", {fpUserRead, fpUserWrite})
    check readReviewToken(dir / "bare") == token
    createSymlink(good, dir / "link")
    writeFile(dir / "open", token & "\n")
    setFilePermissions(dir / "open", {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead})
    for (name, text) in [("upper", token.toUpperAscii & "\n"), ("short", token[0 .. 62] & "\n"),
                         ("extra", token & "\n\n"), ("empty", "")]:
      writeFile(dir / name, text)
      setFilePermissions(dir / name, {fpUserRead, fpUserWrite})
    createDir(dir / "adir")
    for name in ["link", "open", "upper", "short", "extra", "empty", "adir", "missing"]:
      checkpoint(name)
      expect ReviewTokenError:
        discard readReviewToken(dir / name)
    removeReviewToken()

  test "test_a_client_reads_the_token_only_for_a_loopback_daemon_url":
    let dir = privateDir()
    defer: removeDir(dir)
    let file = dir / "token"
    let token = mintReviewToken()
    publishReviewToken(file, token)
    let saved = getEnv(ReviewTokenFileEnv)
    putEnv(ReviewTokenFileEnv, file)
    defer:
      if saved.len > 0: putEnv(ReviewTokenFileEnv, saved) else: delEnv(ReviewTokenFileEnv)
    # Positive control: every loopback form gets the token.
    for url in ["http://127.0.0.1:8113", "http://localhost:8113", "http://LOCALHOST:8113",
                "http://127.0.0.2:8113", "http://[::1]:8113", "HTTP://127.0.0.1:8113",
                "http://127.0.0.1:8113/base"]:
      checkpoint(url)
      check isLoopbackDaemonUrl(url)
      check reviewTokenForUrl(url) == token
      check withReviewToken(url, [])[ReviewTokenHeader] == token
    # A numeric host that resolves to 127.0.0.1 is still not a loopback
    # address as written, so it gets no token either.
    for url in ["http://192.0.2.1:8113", "http://10.0.2.2:8113", "http://0.0.0.0:8113",
                "http://example.invalid:8113", "http://[2001:db8::1]:8113",
                "http://2130706433:8113", "http://127.0.0.1.example.invalid:8113",
                "http://localhost.example.invalid:8113", "http://:8113", "not a url",
                "http://127.0.0.1%25lo:8113", "http://[2001:db8::1%25lo]:8113",
                "http://[::1%25lo]:8113", "http://[::1%2eexample.invalid]:8113",
                "https://127.0.0.1:8113", "ftp://127.0.0.1:8113", "//127.0.0.1:8113",
                "http://127.0.0.1:99999"]:
      checkpoint(url)
      check not isLoopbackDaemonUrl(url)
      expect ReviewTokenError:
        discard reviewTokenForUrl(url)
      expect ReviewTokenError:
        discard withReviewToken(url, [])
    # The CLI: refused before any request (the address is unroutable TEST-NET,
    # so a request would hang until its timeout rather than fail fast).
    let started = epochTime()
    let (o, code) = execCmdEx(quoteShellCommand([CliPath, "campaign", "list",
      "--daemon", "http://192.0.2.1:8113"]) & " 2>&1")
    check code == 2
    check "not loopback" in o
    check "Traceback" notin o and "unhandled exception" notin o
    check token notin o
    check epochTime() - started < 5
    # The reason names the URL without its user name or password.
    const Secret = "pass-word-marker"
    let withUser = "http://someone:" & Secret & "@192.0.2.1:8113"
    try:
      discard reviewTokenForUrl(withUser)
      check false
    except ReviewTokenError as e:
      check Secret notin e.msg
      check "someone" notin e.msg
      check "192.0.2.1:8113" in e.msg
    let (o2, code2) = execCmdEx(quoteShellCommand([CliPath, "campaign", "list",
      "--daemon", withUser]) & " 2>&1")
    check code2 == 2
    check "not loopback" in o2
    check Secret notin o2

  test "test_the_event_stream_clients_check_before_connecting":
    let dir = privateDir()
    defer: removeDir(dir)
    let file = dir / "token"
    let token = mintReviewToken()
    publishReviewToken(file, token)
    let saved = getEnv(ReviewTokenFileEnv)
    putEnv(ReviewTokenFileEnv, file)
    defer:
      if saved.len > 0: putEnv(ReviewTokenFileEnv, saved) else: delEnv(ReviewTokenFileEnv)
    let listener = newSocket()
    defer: listener.close()
    listener.setSockOpt(OptReuseAddr, true)
    listener.bindAddr(Port(0), "127.0.0.1")
    listener.listen()
    let port = int(listener.getLocalAddr()[1])
    proc waiting(): bool =
      ## Whether a connection is waiting to be accepted (300 ms).
      var fds = [TPollfd(fd: cint(listener.getFd()), events: POLLIN)]
      posix.poll(addr fds[0], 1, 300) > 0
    let ignoreText = proc(chunk: string) {.closure.} = discard
    let ignoreUpdate = proc(event: SseEvent) {.closure.} = discard
    let ignoreEnd = proc(stopReason: string) {.closure.} = discard
    for host in ["127.1", "2130706433", "127.0.0.1%25lo", "[::1%2eexample.invalid]",
                 "[::1%25lo]"]:
      let url = "http://" & host & ":" & $port
      checkpoint(url)
      expect ReviewTokenError:
        discard connectReviewDaemon(url)
      expect ReviewTokenError:
        submitPromptStream(url, "session", "prompt", ignoreText,
                           ignoreUpdate, ignoreEnd)
      check not waiting()
    # Positive control: the loopback URL connects, to the host it names.
    let conn = connectReviewDaemon("http://127.0.0.1:" & $port & "/base/")
    check conn.token == token
    check conn.hostHeader == "127.0.0.1:" & $port
    check conn.basePath == "/base"
    check waiting()
    var accepted: Socket
    listener.accept(accepted)
    accepted.close()
    conn.socket.close()

