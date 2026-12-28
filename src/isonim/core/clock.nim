## Clock abstraction for pluggable time in IsoNim.
##
## RealClock uses actual system/monotonic time.
## TestClock allows manual time advancement for deterministic testing.

import std/[algorithm, sequtils, tables, math, json, random]
import nim_everywhere/time as neTime
import nim_everywhere/platform
when not defined(js):
  import std/monotimes

type
  ScheduledCallback = object
    id: int
    time: float64      ## Absolute time in ms when callback should fire
    callback: proc()
    when defined(isonimRecordable):
      maintenance: bool

  ClockKind = enum
    ## Which of this module's clocks an object is, readable without its
    ## runtime type (see `adoptReloadedClock`).
    ckOther, ckReal, ckTest

  ClockBase* = ref object of RootObj
    ## Base type for all clocks.
    dispatchSequence*: uint64
      ## How many dispatches this clock has delivered: each timer callback,
      ## animation frame, fetch settlement and event delivered through
      ## `listen` counts one; a microtask belongs to the dispatch that queued it.
    when defined(isonimRecordable):
      randomDrawCount*: uint64
        ## How many `random`/`randomFloat` draws were taken from this backend.
      checkpointDispatch*: proc()
        ## Called by `beginDispatch` after each count, when set: the hook of
        ## the checkpoint session observing this clock, nil otherwise.
    lastTimerId: int
    kind: ClockKind
    ## Boundary backend state shared by RealClock and TestClock.
    when defined(isonimNondetCoverage):
      seamCalls*: Table[string, int] ## Explicit test coverage instrumentation only.
    scripted*: bool
      ## True for a test backend: read seams answer from `reads`, never from
      ## the browser or the OS.
    reads*: Table[string, seq[JsonNode]]
      ## Scripted answers per seam name; each read consumes the first.
    randomState*: Rand
      ## The seeded generator `random` and `randomFloat` draw from.
    bootEnv*: JsonNode
      ## The boot environment snapshot `env` returns copies of; nil until read.
    storage*: Table[string, string]
      ## `storageSet`'s writes on a scripted backend, key to value.
    nativeLocation*: string
      ## The last URL `pushState`/`replaceState` passed on a scripted backend.
    nextHandle*: int
      ## The last handle issued by `scheduleAt`, `scheduleEvery` or
      ## `requestFrame`.
    seamTimers*: Table[int, int]
      ## Pending seam timers: handle to this clock's timer id.
    frameCancels*: Table[int, proc()]
      ## Pending animation frames: handle to the proc that cancels the frame.
    fetchResponse*: proc(request: HttpRequest): neTime.PlatformFuture[HttpResponse]
      ## When set, answers `fetch` instead of the network; a scripted backend
      ## must set it before fetching, and its JS `browserFetch` uses it too.

  RealClock* = ref object of ClockBase
    ## Production clock using real system time.
    platformTimers: Table[int, neTime.TimerHandle]

  TestClock* = ref object of ClockBase
    ## Deterministic clock for testing.
    ## Time only advances via explicit advance() or setTime() calls.
    currentTime*: float64
      ## The clock's time in milliseconds; moved by `advance` and `setTime`.
    scheduled: seq[ScheduledCallback]  ## Sorted by time
    nextId: int

# Current global clock (thread-local)
var currentClock* {.threadvar.}: ClockBase
  ## The clock (and nondet backend) selected on this thread; nil until one
  ## is installed.

when defined(isonimRecordable):
  template beginDispatch*(clock: ClockBase) =
    ## Count one dispatch on `clock` and call its `checkpointDispatch` hook
    ## when set. Only in builds with `-d:isonimRecordable`.
    inc clock.dispatchSequence
    if clock.checkpointDispatch != nil: clock.checkpointDispatch()

method now*(clock: ClockBase): float64 {.base.} =
  ## The clock's time in milliseconds. The base raises `ValueError`: a clock
  ## type without a time source of its own cannot answer.
  raise newException(ValueError, "clock backend has no time source")

proc rawClockNow(): float64 {.tags: [neTime.RawNondet].} =
  ## Private Real backend primitive; components use nondet.now instead.
  {.cast(tags: []).}:
    when defined(js):
      {.emit: [result, " = performance.now();"].}
    else:
      let t = getMonoTime()
      result = t.ticks.float64 / 1_000_000.0

method now*(clock: RealClock): float64 =
  ## Returns current real time in milliseconds.
  rawClockNow()

method now*(clock: TestClock): float64 =
  ## Returns the fake clock's current time.
  clock.currentTime

method schedule*(clock: ClockBase; callback: proc(); delayMs: float64): int {.base.} =
  ## Run `callback` after `delayMs`; returns an id for `cancel`. The base
  ## raises `ValueError`: a clock type without a timer source cannot schedule.
  raise newException(ValueError, "clock backend has no timer source")

method cancel*(clock: ClockBase; id: int) {.base.} =
  ## Cancel the pending callback `id`. The base raises `ValueError`: a clock
  ## type without a timer source has nothing to cancel.
  raise newException(ValueError, "clock backend has no cancellation source")

method schedule*(clock: RealClock; callback: proc(); delayMs: float64): int =
  ## Always asynchronous, including zero-delay timers. Raw delegation avoids
  ## recursion when this clock is installed as the platform hook.
  inc clock.lastTimerId
  let id = clock.lastTimerId
  clock.platformTimers[id] = neTime.scheduleAtRaw(neTime.rawBackendAccess, max(0, ceil(delayMs).int), proc() =
    clock.platformTimers.del(id)
    when defined(isonimRecordable): beginDispatch(clock)
    else: inc clock.dispatchSequence
    callback())
  id

method scheduleMicrotask*(clock: ClockBase; callback: proc()): int {.base.} =
  ## Queues `callback` to run soon, after the current synchronous code and
  ## before any timer; `cancel(id)` stops it. A clock that drives time
  ## itself (TestClock) takes it as a 0 ms timer, so its `advance(0)` fires
  ## it like any other callback it owns.
  clock.schedule(callback, 0.0)

method scheduleMicrotask*(clock: RealClock; callback: proc()): int =
  ## The platform's microtask queue (`queueMicrotask` on JS). A microtask
  ## belongs to the dispatch that queued it, so it counts no dispatch of its
  ## own. Raw delegation avoids recursion when this clock is installed as
  ## the platform hook.
  inc clock.lastTimerId
  let id = clock.lastTimerId
  clock.platformTimers[id] = neTime.scheduleMicrotaskRaw(neTime.rawBackendAccess, proc() =
    clock.platformTimers.del(id)
    callback())
  id

method cancel*(clock: RealClock; id: int) =
  ## Cancel a pending platform timer or microtask by its id; an id that
  ## already ran or was cancelled is ignored.
  if id in clock.platformTimers:
    neTime.cancelTimer(clock.platformTimers[id])
    clock.platformTimers.del(id)

method schedule*(clock: TestClock; callback: proc(); delayMs: float64): int =
  ## Schedules callback at currentTime + delayMs.
  ## Does NOT fire until advance() is called.
  let id = clock.nextId
  inc clock.nextId
  let targetTime = clock.currentTime + delayMs
  clock.scheduled.add(ScheduledCallback(id: id, time: targetTime, callback: callback))
  # Keep sorted by time
  clock.scheduled.sort(proc(a, b: ScheduledCallback): int = (if a.time == b.time: cmp(a.id, b.id) else: cmp(a.time, b.time)))
  return id

method cancel*(clock: TestClock; id: int) =
  ## Cancels a scheduled callback by ID.
  clock.scheduled.keepIf(proc(s: ScheduledCallback): bool = s.id != id)

proc advance*(clock: TestClock; durationMs: float64) =
  ## Advances time by durationMs. Fires all callbacks scheduled
  ## before the new time, in chronological order.
  ## This is instant -- no real time passes.
  let targetTime = clock.currentTime + durationMs
  while clock.scheduled.len > 0 and clock.scheduled[0].time <= targetTime:
    let cb = clock.scheduled[0]
    clock.scheduled.delete(0)
    clock.currentTime = cb.time
    when defined(isonimRecordable):
      if not cb.maintenance: beginDispatch(clock)
    else:
      inc clock.dispatchSequence
    cb.callback()
  clock.currentTime = targetTime

proc setTime*(clock: TestClock; t: float64) =
  ## Sets absolute time. Fires all due callbacks.
  let delta = t - clock.currentTime
  if delta > 0:
    advance(clock, delta)
  else:
    clock.currentTime = t

proc newTestClock*(startTime: float64 = 0.0): TestClock =
  ## A scripted test clock at `startTime` ms, with no pending callbacks;
  ## its timer ids start at 1.
  TestClock(kind: ckTest, scripted: true, currentTime: startTime, scheduled: @[], nextId: 1)

proc newRealClock*(): RealClock =
  ## A clock on the platform's monotonic time and timers (not scripted).
  RealClock(kind: ckReal)

when defined(js) and not defined(isonimDirectNondet):
  proc takeTypeOf(clock, fresh: ClockBase) {.importjs: "(#.m_type = #.m_type)".}

  proc adoptReloadedClock() =
    ## A hot reload evaluates the page's bundle again in the same page.
    ## `currentClock` keeps its object, but the second evaluation creates new
    ## runtime type objects, and Nim's method dispatch compares those by
    ## identity. Without this, no method matches the kept clock and every call
    ## returns 0 without an error: timers never run and the time stands at 0.
    ## Giving the clock the new type object of its own kind keeps it, its
    ## timers and their ids working. A clock this module did not make
    ## (`ckOther`) is left as it is, so it still stops working.
    ##
    ## Limit: the global's name holds a number that depends on the whole
    ## bundle. A source edit can change it, and then the reload installs a new
    ## clock. One-shot timers of the old clock still run, once. They can no
    ## longer be cancelled, and a repeating timer stops after its next run.
    ## The new clock counts its ids from 1 again, so an id kept from before the
    ## reload can name one of the new timers: do not carry ids across a reload.
    if currentClock == nil: return
    case currentClock.kind
    of ckReal: takeTypeOf(currentClock, newRealClock())
    of ckTest: takeTypeOf(currentClock, newTestClock())
    of ckOther: discard

  adoptReloadedClock()

when defined(isonimRecordable):
  proc scheduleCheckpointMaintenance*(clock: ClockBase; cb: proc(); delayMs: float64): proc() =
    ## Private scheduler lane: never a real dispatch and never instrumented.
    if clock of TestClock:
      let test = TestClock(clock)
      let id = test.schedule(cb, delayMs)
      for scheduled in test.scheduled.mitems:
        if scheduled.id == id: scheduled.maintenance = true
      result = proc() = test.cancel(id)
    elif clock of RealClock:
      let handle = neTime.scheduleAtRaw(neTime.rawBackendAccess, max(0, ceil(delayMs).int), cb)
      result = proc() = neTime.cancelTimer(handle)
    else:
      raise newException(ValueError, "checkpoint maintenance requires RealClock or TestClock")
