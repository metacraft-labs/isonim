## The PG fixture's root sweep (tests/helpers/owned_cli_pg_fixture.nim,
## sweepRootChildren) against real processes. No mocks: this test process is
## the root, a real child subreaper, and every helper is a real Python process
## that records each signal it receives. The sweep may end only the root's own
## children: a child in a session of its own, and a grandchild the kernel
## reparented to the root; a child the test holds through startOwnedChild,
## and a stranger below it, are never signalled. Helpers end by themselves
## when their folder is gone or after two minutes, so a failing test leaves
## nothing behind. Linux only: the fixture is Linux-only, so it is imported
## only there, and elsewhere this program only says so.
when defined(linux):
  import std/[os, osproc, posix, strutils, tempfiles, times, monotimes, unittest]
  import helpers/owned_cli_pg_fixture

  proc prctl(option: cint): cint {.importc, varargs, header: "<sys/prctl.h>".}

  const Recorder = """
import os, signal, sys, time
from pathlib import Path
out = Path(sys.argv[1])
mode = sys.argv[2] if len(sys.argv) > 2 else ""
if "setsid" in mode:
    os.setsid()
def note(signum, frame):
    with open(str(out) + ".signals", "a") as f:
        f.write(f"{signum}\n")
    if "ignore" not in mode:
        raise SystemExit(0)
for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
    signal.signal(s, note)
tmp = Path(str(out) + ".tmp"); tmp.write_text(str(os.getpid())); tmp.replace(out)
end = time.monotonic() + 120
while time.monotonic() < end and out.parent.is_dir():
    time.sleep(0.05)
"""

  proc waitPid(path: string): int =
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while getMonoTime() < deadline:
      try: return parseInt(readFile(path).strip())
      except IOError, ValueError: sleep(20)
    raise newException(IOError, "never recorded: " & path)

  proc alive(pid: int): bool =
    ## A check, not a signal: kill(pid, 0) delivers nothing. A zombie counts
    ## as gone.
    if posix.kill(Pid(pid), 0) != 0: return false
    try: return not readFile("/proc/" & $pid & "/stat").rsplit(")", 1)[1].strip().startsWith("Z")
    except IOError: return false

  proc signalled(path: string): bool = fileExists(path & ".signals")

  suite "PG fixture root sweep":
    let python = findExe("python3")
    var enabled: cint
    require prctl(36, 1.culong, 0.culong, 0.culong, 0.culong) == 0
    require prctl(37, addr enabled, 0.culong, 0.culong, 0.culong) == 0 and enabled == 1
    var root: string
    var recorder: string

    setup:
      root = createTempDir("isonim-pg-root-sweep-", "")
      recorder = root / "recorder.py"
      writeFile(recorder, Recorder)

    teardown:
      removeDir(root) # Helpers end by themselves once their folder is gone.

    test "own children end; a held child and a stranger below it are never signalled":
      # A child of the root in a session of its own.
      let session = root / "session"
      let child = startProcess(python, args = @[recorder, session, "setsid"], options = {})
      let sessionPid = waitPid(session)
      require sessionPid == child.processID
      # A grandchild whose parent exits at once: the kernel makes it the root's.
      let orphan = root / "orphan"
      let middle = startProcess(python, args = @["-c",
        "import os, subprocess, sys; subprocess.Popen([sys.executable] + sys.argv[1:]); os._exit(0)",
        recorder, orphan, "setsid"], options = {})
      discard middle.waitForExit()
      middle.close()
      let orphanPid = waitPid(orphan)
      # A child the test holds, which runs a stranger below it and ends it
      # when asked to stop.
      let stranger = root / "stranger"
      let holder = startOwnedChild(python, args = @["-c",
        "import signal, subprocess, sys, time\n" &
        "s = subprocess.Popen([sys.executable] + sys.argv[1:])\n" &
        "def stop(*_):\n    s.terminate(); s.wait(); sys.exit(0)\n" &
        "signal.signal(signal.SIGTERM, stop)\n" &
        "end = time.monotonic() + 120\n" &
        "while time.monotonic() < end: time.sleep(0.05)\n",
        recorder, stranger], options = {})
      let strangerPid = waitPid(stranger)
      let report = sweepRootChildren(2000, 2000)
      check report.complete
      check sessionPid in report.ended
      check orphanPid in report.ended
      check report.held == @[holder.processID]
      check not alive(sessionPid)
      check not alive(orphanPid)
      check signalled(session)
      check signalled(orphan)
      check alive(strangerPid)
      check not signalled(stranger)
      check holder.running()
      # The test ends its own held child; it ends the stranger itself.
      signalOwnedChild(holder, SIGTERM)
      check holder.waitForExit() == 0
      holder.close()
      child.close()
      check not alive(strangerPid)

    test "a child that ignores SIGTERM ends after the deadline":
      let stubborn = root / "stubborn"
      let child = startProcess(python, args = @[recorder, stubborn, "ignore"], options = {})
      let pid = waitPid(stubborn)
      let started = getMonoTime()
      let report = sweepRootChildren(1000, 3000)
      let elapsed = (getMonoTime() - started).inMilliseconds
      check report.complete
      check pid in report.ended
      check elapsed >= 1000
      check elapsed < 4000
      check not alive(pid)
      check readFile(stubborn & ".signals").strip() == $SIGTERM
      child.close()

    test "the sweep refuses to run unless the root is a subreaper":
      require prctl(36, 0.culong, 0.culong, 0.culong, 0.culong) == 0
      try:
        expect IOError:
          discard sweepRootChildren(100, 100)
      finally:
        require prctl(36, 1.culong, 0.culong, 0.culong, 0.culong) == 0

    test "this kernel lists a thread's children":
      check kernelListsChildren()
else:
  echo "The PG fixture's root sweep is Linux-only; nothing to test here."
