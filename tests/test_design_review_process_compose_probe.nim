## ``isonim-review db-health``'s process-compose probe asks this checkout's
## own process-compose over its unix socket, so a process-compose of anyone
## else is never counted as ours.
##
## A real ``process-compose`` (from PATH, as in the dev shell) is started as
## this test's own child with a trivial one-process config; no PostgreSQL is
## needed. Nothing is mocked. The test stops it through its own socket
## (``process-compose down -u``) and, failing that, through the one pid it
## started and has not reaped.

import std/[os, osproc, strutils, tempfiles, times, unittest]

import tools/isonim_review/cmd_db_health

const Config = """version: "0.5"
processes:
  sleeper:
    command: "sleep 60"
"""

proc startCompose(dir: string): Process =
  ## A process-compose of this test's own, on ``dir/pc.sock``. The socket is
  ## relative to ``dir`` to stay within the unix socket path limit.
  writeFile(dir / "pc.yaml", Config)
  result = startProcess(findExe("process-compose"), workingDir = dir,
    args = @["up", "-f", "pc.yaml", "-u", "pc.sock", "--tui=false",
      "-L", "pc.log"], options = {poStdErrToStdOut})
  # fileExists is false for a socket; ask for the entry itself.
  let deadline = epochTime() + 15
  while true:
    try:
      discard getFileInfo(dir / "pc.sock", followSymlink = false)
      break
    except OSError: discard
    if epochTime() > deadline or not result.running:
      raise newException(IOError, "process-compose did not open its socket")
    sleep 50

proc stopCompose(p: Process; dir: string) =
  let down = execCmdEx(quoteShellCommand([findExe("process-compose"), "down",
    "-u", "pc.sock", "-L", "pc-client.log"]), workingDir = dir)
  discard down
  let deadline = epochTime() + 15
  while p.running and epochTime() < deadline: sleep 50
  if p.running: p.kill()  # Our own unreaped child.
  discard p.waitForExit()
  p.close()

suite "process-compose probe":

  test "a process-compose of someone else's is not ours":
    if findExe("process-compose").len == 0:
      skip()
    else:
      # Socket paths are relative to one private directory, so they stay
      # within the unix socket path limit wherever TMPDIR is.
      let parent = createTempDir("isonim-pc-", "")
      let previous = getCurrentDir()
      setCurrentDir(parent)
      createDir("foreign")
      createDir("own")
      defer:
        setCurrentDir(previous)
        removeDir(parent)
      let foreign = startCompose(parent / "foreign")
      try:
        # Only the foreign one runs. Our own socket does not exist.
        check probeProcessCompose("own" / "pc.sock") == (false, "")
        # The default, from the environment, is our own socket too.
        putEnv("ISONIM_REVIEW_PC_SOCKET", "own" / "pc.sock")
        check processComposeSocket() == "own" / "pc.sock"
        check probeProcessCompose() == (false, "")
        # Asked on its own socket, the running one answers.
        check probeProcessCompose("foreign" / "pc.sock") == (true, "")
      finally:
        delEnv("ISONIM_REVIEW_PC_SOCKET")
        stopCompose(foreign, parent / "foreign")
      check probeProcessCompose("foreign" / "pc.sock").ok == false

  test "a socket path too long to connect to is an error, not an answer":
    let long = "/" & "x".repeat(120) & "/pc.sock"
    let answer = probeProcessCompose(long)
    check answer.ok == false
    check "too long" in answer.err

  test "the default socket is the checkout's .dev/process-compose/pc.sock":
    delEnv("ISONIM_REVIEW_PC_SOCKET")
    check processComposeSocket() ==
      getCurrentDir() / ".dev" / "process-compose" / "pc.sock"
