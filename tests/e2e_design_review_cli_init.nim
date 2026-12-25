## REV-M4 — end-to-end: ``isonim-review init`` against a real
## ``process-compose``-managed cluster.
##
## We do *not* run ``just dev-pg-start`` directly because that target
## binds the developer-default ``$PGDATA`` path (``$PWD/.dev/postgres``)
## and would clobber the user's local cluster.  Instead we drive
## ``process-compose`` against the milestone's ``process-compose.yaml``
## with an ephemeral ``ISONIM_REVIEW_PGDATA`` + ``ISONIM_REVIEW_PGPORT``
## — the same trick ``e2e_design_review_pg_process_compose.nim``
## uses for REV-M3.
##
## The acceptance gate is the post-condition the milestone spells out
## — ``SELECT count(*) FROM public.schema_migrations`` returns the
## number of migration files we ship (REV-M3's 001+002 plus REV-M7's
## 003) between init and stop.

import std/[os, osproc, posix, streams, strtabs, strutils, tempfiles, times, unittest]
import db_connector/db_postgres
import helpers/recorded_process

const RepoRoot = currentSourcePath().parentDir().parentDir()
const ComposeFile = RepoRoot / "process-compose.yaml"
const MigDir = RepoRoot / "db" / "migrations"

proc shippedMigrationCount(): int =
  ## The numbered migrations in ``MigDir`` (``NNN_*.sql``; ``lib.sql`` is
  ## shared helpers, not a migration).
  for kind, path in walkDir(MigDir):
    let name = path.extractFilename
    if kind == pcFile and name.endsWith(".sql") and name.len > 3 and
        name[0 .. 2].allCharsInSet(Digits):
      inc result

let ShippedMigrations = shippedMigrationCount()
const CliPath = RepoRoot / "build" / "bin" / "isonim-review"

proc pickFreePort(): int =
  ## Same heuristic the REV-M3 e2e uses — try 5500..5599 and skip
  ## anything already responding to ``pg_isready``.
  let now = epochTime()
  let seed = int(now * 1000) mod 100
  for offset in 0..99:
    let candidate = 5500 + ((seed + offset) mod 100)
    let probe = execCmdEx("pg_isready -h 127.0.0.1 -p " & $candidate &
        " -t 1 -q")
    if probe.exitCode != 0:
      return candidate
  return 5599

proc waitForReady(port: int; timeoutSeconds = 60): bool =
  let deadline = epochTime() + timeoutSeconds.float
  while epochTime() < deadline:
    let r = execCmdEx("pg_isready -h 127.0.0.1 -p " & $port & " -q")
    if r.exitCode == 0: return true
    sleep(400)
  false

proc runEndToEnd() =
  let port = pickFreePort()
  # A directory of this run alone: `down` below stops whichever cluster answers
  # on the socket in it. The name is short because a socket path is limited to
  # about 100 bytes.
  let tmpRoot = createTempDir("isonim-pc-", "")
  let dataDir = tmpRoot / ("pg-" & $port & "-" &
      $((int(epochTime() * 1000)) mod 1000000))
  createDir(dataDir)
  let pcPort = $(port + 200)
  let sock = (tmpRoot / "pc.sock").quoteShell

  putEnv("ISONIM_REVIEW_PGDATA", dataDir)
  putEnv("ISONIM_REVIEW_PGPORT", $port)
  putEnv("ISONIM_REVIEW_MIGRATIONS_DIR", MigDir)

  let upCmd = "process-compose up --detached --config " &
      ComposeFile.quoteShell &
      " --port " & pcPort &
      " --unix-socket " & sock &
      " >/dev/null 2>&1"
  discard execShellCmd(upCmd)

  let ready = waitForReady(port, 60)
  check ready
  # The server's own pid file, read while it runs: teardown may only signal
  # this one process. Without a record it signals nothing.
  var postgres: RecordedProcess
  try: postgres = recordProcess(dataDir / "postmaster.pid")
  except IOError as error:
    checkpoint(error.msg)
    fail()

  # process-compose runs ``postgres-create-roles`` →
  # ``postgres-create-db`` → ``postgres-migrate`` *after* the database
  # is ready; ``pg_isready`` returning ok doesn't imply the migrate
  # step has finished.  Wait until ``schema_migrations`` reports every
  # shipped migration before invoking the CLI — that's the natural
  # barrier.
  proc migratorReady(): bool =
    var conn: DbConn
    try:
      conn = open("", "", "",
        "host=127.0.0.1 port=" & $port &
          " dbname=isonim_design_review user=design_review_migrator " &
          "connect_timeout=2")
    except DbError:
      return false
    defer: conn.close()
    try:
      let v = conn.getValue(sql"""
        SELECT count(*) FROM public.schema_migrations""")
      # Every shipped migration, not a prefix of them: ``init`` below must
      # run after the ``postgres-migrate`` step has finished, or the two
      # apply the later migrations concurrently and ``init`` fails on a
      # half-applied schema (observed: exit 7 with 11 of 12 rows).
      return parseInt(v) >= ShippedMigrations
    except DbError:
      return false
  let migrateDeadline = epochTime() + 60.0
  var migrateOk = false
  while epochTime() < migrateDeadline:
    if migratorReady():
      migrateOk = true
      break
    sleep(400)
  check migrateOk

  # Now run the CLI's ``init`` against the running cluster.  The
  # process-compose ``postgres-migrate`` step has already applied every
  # migration via the bash script, so this run is the idempotent
  # re-apply.  The CLI should converge to the same row count without
  # re-running any migration.
  var environ = newStringTable(modeCaseSensitive)
  for kv in envPairs():
    environ[kv.key] = kv.value
  environ["ISONIM_REVIEW_PGHOST"] = "127.0.0.1"
  environ["ISONIM_REVIEW_PGPORT"] = $port

  let p = startProcess(CliPath,
    args = @["init", "--migrations", MigDir],
    env = environ,
    options = {poStdErrToStdOut, poUsePath})
  let outText = p.outputStream.readAll()
  let initRc = p.waitForExit()
  p.close()
  check initRc == 0
  check ("apply 001" in outText) or ("skip 001" in outText)
  check ("apply 002" in outText) or ("skip 002" in outText)
  check ("apply 003" in outText) or ("skip 003" in outText)
  check ("apply 004" in outText) or ("skip 004" in outText)

  # Post-condition: schema_migrations contains every version we ship.
  let conn = open("", "", "",
    "host=127.0.0.1 port=" & $port & " dbname=isonim_design_review " &
    "user=design_review_migrator")
  let countStr = conn.getValue(sql"""
    SELECT count(*) FROM public.schema_migrations""")
  conn.close()
  # REV-M8 added migration 004 (``fetch_layout``); CMP-M2 added 005 +
  # 006 (campaigns + campaign routines); CMP-M2.1 added 007 (round
  # counter routines); CMP-M4 added 008 (campaign doc refresh); CMP-M7
  # added 009 (campaign restart); the REV-M6 follow-up added 010
  # (multi-agent report); the REV-M5 workspace-pin follow-up added 011
  # (workspace pins); the campaign-pin follow-up added 012 (campaign
  # pins).
  check parseInt(countStr) == 12

  # A server that came up too late to be recorded above still has to be
  # stopped. The directory is this run's own, so the pid file can only name it.
  if postgres.pid == 0:
    try: postgres = recordProcess(dataDir / "postmaster.pid", 1_000)
    except IOError: discard             # Still not running.
  check postgres.isRunning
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

suite "REV-M4 e2e isonim-review init":
  test "e2e_cli_init_against_process_compose":
    if findExe("process-compose").len == 0:
      skip()
    else:
      check fileExists(CliPath)
      runEndToEnd()
