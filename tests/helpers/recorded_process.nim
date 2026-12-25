## Stopping a process that a test knows only from a pid file.
##
## A pid file is text that can be empty, stale or wrong, and `kill` gives 0 and
## the negative numbers a meaning far wider than one process
## (https://man7.org/linux/man-pages/man2/kill.2.html). The kernel also reuses
## a pid once its process has ended. So the pid is read once, when the process
## is known to run, together with the process's start time, and every later
## signal is sent only while a process with that pid AND that start time exists.
##
## The check and the signal are two steps: a pid reused between them would be
## signalled. That window is a few system calls on Linux and one short `ps` on
## macOS, where the start time is known to the second only, against the whole
## life of the test for a pid that is read from the file at the end.
import std/[monotimes, os, parseutils, posix, strutils, times]
when not defined(linux):
  import std/[osproc, streams]

type RecordedProcess* = object
  ## One process: its pid and the start time that tells it from a later
  ## process with the same pid. The empty value names no process.
  pid*: int
  startTime*: string

proc parsePid*(text: string): int =
  ## The pid `text` holds, or 0 unless it is one plain decimal number above 1
  ## (surrounding white space is allowed) that fits a `Pid`.
  let digits = text.strip()
  if digits.len == 0 or not digits.allCharsInSet(Digits): return 0
  var value: BiggestUInt
  try:
    if parseBiggestUInt(digits, value) != digits.len: return 0
  except ValueError:
    return 0
  if value <= 1 or value > BiggestUInt(high(int32)): 0 else: int(value)

proc startTimeOf*(pid: int): string =
  ## The start time of the running process `pid`; "" when there is none, or
  ## when it has ended and only waits for its parent to collect it.
  if pid <= 1: return ""
  when defined(linux):
    # /proc/<pid>/stat: field 3 is the state and field 22 the start time in
    # clock ticks since boot. Field 2 is the program's name in parentheses and
    # may hold spaces and parentheses, so count from the last ')'.
    # https://man7.org/linux/man-pages/man5/proc_pid_stat.5.html
    let stat =
      try: readFile("/proc/" & $pid & "/stat")
      except IOError: return ""
    let nameEnd = stat.rfind(')')
    if nameEnd < 0: return ""
    let fields = stat[nameEnd + 1 .. ^1].splitWhitespace()
    if fields.len < 20 or fields[0] in ["Z", "X"]: return ""
    fields[19]
  else:
    # `ps` of this one pid: its state and its start time, to the second.
    let ps = startProcess("/bin/ps",
      args = ["-o", "state=", "-o", "lstart=", "-p", $pid], options = {})
    defer: ps.close()
    let output = ps.outputStream.readAll().strip()
    if ps.waitForExit() != 0 or output.len == 0 or output[0] == 'Z': return ""
    let stateEnd = output.find(' ')
    if stateEnd < 0: "" else: output[stateEnd + 1 .. ^1].strip()

proc isRunning*(process: RecordedProcess): bool =
  ## Whether the recorded process, and not a later one with its pid, runs.
  process.pid > 1 and process.startTime.len > 0 and
    startTimeOf(process.pid) == process.startTime

proc recordProcess*(pidFile: string; timeoutMs = 10_000): RecordedProcess =
  ## Records the running process whose pid is the first line of `pidFile`,
  ## waiting for the file, which a daemon may write a moment after it answers.
  ## Raises IOError when the file names no running process in time.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while true:
    let content =
      try: readFile(pidFile)
      except IOError: ""
    # A line without its end may be a number that is still being written.
    if '\n' in content:
      let pid = parsePid(content[0 ..< content.find('\n')])
      let startTime = startTimeOf(pid)
      if startTime.len > 0:
        return RecordedProcess(pid: pid, startTime: startTime)
    if getMonoTime() >= deadline:
      raise newException(IOError, pidFile & " names no running process")
    sleep(20)

proc signal*(process: RecordedProcess; signum: cint): bool {.discardable.} =
  ## Sends `signum` to the recorded process; false, and nothing is sent, when
  ## it no longer runs.
  process.isRunning and posix.kill(Pid(process.pid), signum) == 0

proc waitUntilGone*(process: RecordedProcess; timeoutMs: int): bool =
  ## Whether the recorded process ends within `timeoutMs`.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while process.isRunning:
    if getMonoTime() >= deadline: return false
    sleep(20)
  true
