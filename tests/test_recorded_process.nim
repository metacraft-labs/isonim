## Which process a test may signal when it knows it from a pid file. Real
## `sleep` children and real pid files; no mock objects.
import std/[os, osproc, posix, strutils, tempfiles, unittest]
import helpers/recorded_process

proc startSleeper(): Process =
  startProcess("sleep", args = ["60"], options = {poUsePath})

template withSleeper(sleeper, body: untyped) =
  let sleeper = startSleeper()
  try: body
  finally:
    if sleeper.running: sleeper.kill()
    discard sleeper.waitForExit()
    sleeper.close()

template withPidFile(path, body: untyped) =
  let directory = createTempDir("isonim-recorded-process-", "")
  let path = directory / "daemon.pid"
  try: body
  finally: removeDir(directory)

suite "a process known from its pid file":
  test "only one plain number above 1 is a pid":
    for text in ["", " ", "0", "1", "-1", "-0", "+5", "00", "01", "12 13",
                 "12\n13", "12x", "0x10", "2147483648",
                 "99999999999999999999999"]:
      checkpoint(text.escape)
      check parsePid(text) == 0
    check parsePid("2") == 2
    check parsePid(" 4711\n") == 4711
    check parsePid("2147483647") == 2147483647

  test "the process the file names is recorded and stopped":
    withPidFile(path):
      withSleeper(sleeper):
        # postgres writes more lines after the pid.
        writeFile(path, $sleeper.processID & "\n/data\n")
        let process = recordProcess(path, 2_000)
        check process.pid == sleeper.processID
        check process.isRunning
        check not process.waitUntilGone(50)
        check process.signal(SIGTERM)
        # Before anybody waits for the child: an ended process is gone.
        check process.waitUntilGone(5_000)
        check sleeper.waitForExit() == 128 + SIGTERM

  test "a file that names no running process is an error":
    withPidFile(path):
      expect IOError: discard recordProcess(path, 50)
      # Without its line end the number may still be being written.
      for content in ["", "\n", "0\n", "1\n", "-1\n", "12 13\n",
                      $getCurrentProcessId()]:
        writeFile(path, content)
        checkpoint(content.escape)
        expect IOError: discard recordProcess(path, 50)

  test "a later process with the same pid is not signalled":
    withSleeper(sleeper):
      let other = RecordedProcess(pid: sleeper.processID,
        startTime: startTimeOf(sleeper.processID) & "0")
      check not other.isRunning
      check not other.signal(SIGKILL)
      check other.waitUntilGone(0)
      check sleeper.running

  test "a record of nothing signals nothing":
    var nothing: RecordedProcess
    check not nothing.isRunning
    # Signal 0 only asks, so a wrong answer here harms nobody.
    for pid in [-1, 0, 1]:
      check not RecordedProcess(pid: pid, startTime: "1").signal(0)
      check startTimeOf(pid) == ""
    check not nothing.signal(0)
