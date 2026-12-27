## REV-M4 — end-to-end: ``isonim-review serve`` lifecycle against a
## real ``process-compose``-managed cluster.
##
## Boots the cluster via process-compose with an ephemeral PGDATA +
## port (same approach as ``e2e_design_review_cli_init.nim``), starts
## the daemon, curl's ``/health`` for a 200, SIGTERMs the daemon, and
## asserts it exits within 5 s and leaves postgres to its own manager.

import std/[json, net, os, osproc, posix, strtabs, strutils, tempfiles, times, unittest]
import db_connector/db_postgres
import helpers/recorded_process

const RepoRoot = currentSourcePath().parentDir().parentDir()
const ComposeFile = RepoRoot / "process-compose.yaml"
const MigDir = RepoRoot / "db" / "migrations"
const CliPath = RepoRoot / "build" / "bin" / "isonim-review"

proc allocateEphemeralPorts(n: int): seq[int] =
  ## Atomically obtain ``n`` DISTINCT genuinely-free loopback ports.  We
  ## hold a ``127.0.0.1:0`` bind open for every port simultaneously
  ## while reading each kernel-assigned number, so no two of them can
  ## alias, then close them all so the daemon / postgres / process-compose
  ## can take them.  This replaces the old ``pg_isready`` / ``curl``
  ## fixed-range scans, which had a check-then-use TOCTOU window (a
  ## sibling or unrelated host process could grab the "free" port between
  ## the probe and the actual bind) and were the source of the
  ## ``Address already in use`` port-collision flakes.
  var socks: seq[Socket] = @[]
  try:
    for _ in 0 ..< n:
      let s = newSocket()
      s.bindAddr(Port(0), "127.0.0.1")
      socks.add s
      let (_, p) = s.getLocalAddr()
      result.add int(p)
  finally:
    for s in socks: s.close()

proc waitForReady(port: int; timeoutSeconds = 60): bool =
  let deadline = epochTime() + timeoutSeconds.float
  while epochTime() < deadline:
    let r = execCmdEx("pg_isready -h 127.0.0.1 -p " & $port & " -q")
    if r.exitCode == 0: return true
    sleep(400)
  false

proc waitForMigrated(port: int; timeoutSeconds = 60): bool =
  let deadline = epochTime() + timeoutSeconds.float
  while epochTime() < deadline:
    var conn: DbConn
    var ok = false
    try:
      conn = open("", "", "",
        "host=127.0.0.1 port=" & $port &
          " dbname=isonim_design_review user=design_review_migrator " &
          "connect_timeout=2")
      let v = conn.getValue(sql"""
        SELECT count(*) FROM public.schema_migrations""")
      if parseInt(v) >= 3:
        ok = true
      conn.close()
    except DbError:
      ok = false
    if ok: return true
    sleep(400)
  false

proc runLifecycle() =
  # Allocate all three loopback ports atomically + distinct: postgres,
  # the daemon's HTTP port, and process-compose's own admin port.
  let ports = allocateEphemeralPorts(3)
  let pgPort = ports[0]
  let httpPort = ports[1]
  let pcAdminPort = ports[2]
  # A directory of this run alone: `down` below stops whichever cluster answers
  # on the socket in it. The name is short because a socket path is limited to
  # about 100 bytes.
  let tmpRoot = createTempDir("isonim-pc-", "")
  let dataDir = tmpRoot / ("pg-" & $pgPort & "-" &
      $((int(epochTime() * 1000)) mod 1000000))
  createDir(dataDir)
  let pcPort = $pcAdminPort
  let sock = (tmpRoot / "pc.sock").quoteShell

  putEnv("ISONIM_REVIEW_PGDATA", dataDir)
  putEnv("ISONIM_REVIEW_PGPORT", $pgPort)
  putEnv("ISONIM_REVIEW_MIGRATIONS_DIR", MigDir)

  let upCmd = "process-compose up --detached --config " &
      ComposeFile.quoteShell &
      " --port " & pcPort &
      " --unix-socket " & sock &
      " >/dev/null 2>&1"
  discard execShellCmd(upCmd)
  check waitForReady(pgPort, 60)
  # The server's own pid file, read while it runs: teardown may only signal
  # this one process. Without a record it signals nothing.
  var postgres: RecordedProcess
  try: postgres = recordProcess(dataDir / "postmaster.pid")
  except IOError as error:
    checkpoint(error.msg)
    fail()
  check waitForMigrated(pgPort, 60)

  # Spawn the daemon from this run's own copy of the CLI, outside any checkout.
  let ownCli = tmpRoot / ("cli-" & $getCurrentProcessId()) / "isonim-review"
  createDir(ownCli.parentDir)
  copyFileWithPermissions(CliPath, ownCli)
  var environ = newStringTable(modeCaseSensitive)
  for kv in envPairs():
    environ[kv.key] = kv.value
  environ["ISONIM_REVIEW_PGHOST"] = "127.0.0.1"
  environ["ISONIM_REVIEW_PGPORT"] = $pgPort
  environ["ISONIM_REVIEW_PORT"] = $httpPort
  # The daemon starts a second copy of itself only to prepare a local Agent
  # Harbor. This test is not about that, so switch it off.
  environ["ISONIM_LOCAL_HARBOR"] = "0"
  let daemon = startProcess(ownCli,
    args = @["serve", "--migrations", MigDir],
    env = environ,
    options = {poStdErrToStdOut, poUsePath})
  let daemonRecord = RecordedProcess(pid: daemon.processID,
    startTime: startTimeOf(daemon.processID))

  # Wait for /health to answer 200.
  let curl = findExe("curl")
  var healthOk = false
  var healthBody = ""
  let bootDeadline = epochTime() + 10.0
  while epochTime() < bootDeadline:
    let r = execCmdEx(curl & " -s --max-time 1 -w '|%{http_code}' " &
        "http://127.0.0.1:" & $httpPort & "/health")
    if r.exitCode == 0 and r.output.contains("|200"):
      let idx = r.output.rfind('|')
      healthBody = r.output[0 ..< idx]
      healthOk = true
      break
    sleep(150)
  check healthOk

  if healthOk:
    let j = parseJson(healthBody)
    check j["postgres_reachable"].getBool

  # Both recorded processes run now, so what is found below says something.
  check daemonRecord.isRunning
  check postgres.isRunning

  # SIGTERM the daemon, assert exit within 5 s.
  let shutdownStart = epochTime()
  discard kill(daemon.processID.Pid, SIGTERM)
  var exited = false
  let shutdownDeadline = epochTime() + 5.0
  while epochTime() < shutdownDeadline:
    if not daemon.running():
      exited = true
      break
    sleep(80)
  let exitCode =
    if exited: daemon.waitForExit()
    else:
      discard kill(daemon.processID.Pid, SIGKILL)
      daemon.waitForExit()
  let elapsed = epochTime() - shutdownStart
  daemon.close()
  check exited
  check elapsed < 5.0
  check exitCode == 0 or exitCode == 143

  # The daemon is gone, and postgres, which process-compose owns, is not.
  # Only recorded processes are looked at: a further copy of the CLI that
  # nobody recorded would not be noticed here.
  check daemonRecord.waitUntilGone(5_000)
  check postgres.isRunning

  # Tear the cluster down.
  # A server that came up too late to be recorded above still has to be
  # stopped. The directory is this run's own, so the pid file can only name it.
  if postgres.pid == 0:
    try: postgres = recordProcess(dataDir / "postmaster.pid", 1_000)
    except IOError: discard             # Still not running.
  let downCmd = "process-compose down --unix-socket " & sock & " >/dev/null 2>&1"
  check execShellCmd(downCmd) == 0
  # `down` has to have stopped postgres. If it did not, that is a failure, and
  # this one server is asked for an immediate shutdown, which also ends its own
  # children, so that nothing stays behind.
  let stoppedByDown = postgres.waitUntilGone(10_000)
  check stoppedByDown
  if not stoppedByDown:
    postgres.signal(SIGQUIT)
    if not postgres.waitUntilGone(5_000): postgres.signal(SIGKILL)
    check postgres.waitUntilGone(5_000)
  try: removeDir(tmpRoot)
  except OSError: discard

suite "REV-M4 e2e isonim-review serve":
  test "e2e_cli_serve_lifecycle":
    if findExe("process-compose").len == 0:
      skip()
    elif findExe("curl").len == 0:
      skip()
    else:
      check fileExists(CliPath)
      runLifecycle()
