## The page `tests/test_nondet_reload_gui.mjs` loads into a real browser: the
## timer and clock seams alone, on the default real backend. Loading this same
## bundle a second time into the page is what an editor hot reload does.
##
## `window.__seam` is set again by every load, so after a reload it calls the
## newly loaded code. `loads` counts the loads and `fired` keeps the names of
## the timers that ran, in both cases across reloads.
##
## With `-d:nondetReloadEdited` the page imports one more module first. That
## shifts the numbers in the generated names, as an edit to the source can.

when defined(nondetReloadEdited):
  import std/sets
  var edited = initHashSet[int]()
  edited.incl 1
import std/json
import isonim/core/nondet

{.emit: "window.__seamLog = window.__seamLog || { loads: 0, fired: [] }; window.__seamLog.loads++;".}

proc fired(name: cstring) {.importjs: "window.__seamLog.fired.push(#)".}

proc arm(name: cstring; ms: float): int = scheduleAt(ms, proc() = fired(name))
proc armFrame(name: cstring): int = requestFrame(proc() = fired(name))
proc armEvery(name: cstring; ms: float): int = scheduleEvery(ms, proc() = fired(name))
proc stop(id: int) = cancel(id)
proc readNow(): float = nowMs()
proc useTestClock(startMs: float) =
  # Loading the page reads the boot environment through the installed clock,
  # and a test clock refuses a read it was given no value for.
  let clock = newTestBackend(startMs)
  clock.bootEnv = newJObject()
  install(clock)
proc advanceTestClock(ms: float) = TestClock(currentClock).advance(ms)

{.emit: ["window.__seam = { arm: ", arm, ", armFrame: ", armFrame, ", armEvery: ",
  armEvery, ", stop: ", stop, ", now: ", readNow,
  ", useTestClock: ", useTestClock,
  ", advance: ", advanceTestClock, " };"].}
