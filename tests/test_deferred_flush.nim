## The opt-in deferred flush (`isonim/core/deferred`): a write made through
## `deferFlush` is not seen by effects until the drain (`runPending()` under
## a fake clock) or `flush()`, and then each effect runs once; reads stay
## current meanwhile; inside a batch or a running flush it is a `batch`;
## errors leave with the pending flush closed; a disposed computation does
## not run at the drain; a fake clock swapped under a pending flush still
## drains it; every drain is requested through one place, as one microtask
## that runs before any timer. Without the opt-in every write flushes
## synchronously, as before. (That the drain also runs before the browser's
## next paint is `tests/test_deferred_flush_paint.mjs`.)
##
## MOCK POLICY (workspace rule: every mock justified in the header). Time is
## nim-everywhere's `FakeAsyncContext` (and, in one case, isonim's own test
## clock backend), because the drain is a microtask of the async layer and
## the cases must fire it at a chosen point. One case uses the recording service
## of `helpers/async_recording_service` to count the calls an async value
## makes. The signals, memos, effects, owners and the flush are the real
## ones, and one C case runs the drain on the real asyncdispatch loop.
##
## C under ORC, ARC and refc, and JS.

import std/unittest

import nim_everywhere
import isonim/core/[signals, computation, owner, batch, deferred]
import isonim/core/[clock, nondet]
import isonim/services/async_value

import helpers/async_recording_service

template withFakeClock(ctx, body: untyped) =
  ## Runs `body` with a fresh fake clock installed. Afterwards nothing may be
  ## left pending: a pending flush would hold every later test's flush.
  let ctx = newFakeAsyncContext()
  ctx.install()
  try:
    body
  finally:
    flush()
    ctx.uninstall()
  check not deferredFlushPending()

type Probe = ref object
  ## What one effect saw: how often it ran and the last values it read.
  runs: int
  seen: seq[int]

proc watch(sources: seq[Signal[int]]): (Probe, proc()) =
  ## An effect that reads every signal in `sources` and records their sum.
  let probe = Probe()
  var dispose: proc()
  createRoot proc(d: proc()) =
    dispose = d
    createEffect proc() =
      var sum = 0
      for s in sources: sum += s.val
      inc probe.runs
      probe.seen.add sum
  (probe, dispose)

suite "deferred flush: the opt-in":
  test "a deferred write is not seen by effects until runPending":
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      check probe.runs == 1
      deferFlush proc() = a.val = 5
      check probe.runs == 1
      check deferredFlushPending()
      ctx.runPending()
      check probe.runs == 2
      check probe.seen[^1] == 5
      check not deferredFlushPending()
      dispose()

  test "flush() runs it now, and the drain then does nothing":
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      deferFlush proc() = a.val = 1
      check probe.runs == 1
      flush()
      check probe.runs == 2
      check probe.seen[^1] == 1
      check not deferredFlushPending()
      ctx.runPending()
      check probe.runs == 2
      dispose()

  test "N deferred writes in one turn run the effect once":
    withFakeClock ctx:
      var sources: seq[Signal[int]]
      for i in 0 ..< 10: sources.add createSignal(0)
      let (probe, dispose) = watch(sources)
      for i in 0 ..< 10:
        let s = sources[i]
        deferFlush proc() = s.val = 1
      check probe.runs == 1
      ctx.runPending()
      check probe.runs == 2
      check probe.seen[^1] == 10
      dispose()

  test "every drain is requested through one place":
    withFakeClock ctx:
      let a = createSignal(0)
      let b = createSignal(0)
      let (probe, dispose) = watch(@[a, b])
      let before = deferredDrainRequests()
      deferFlush proc() = a.val = 1
      deferFlush proc() = b.val = 2
      check deferredDrainRequests() - before == 1
      ctx.runPending()
      check probe.runs == 2
      check probe.seen[^1] == 3
      dispose()

  test "the one drain request is one microtask, and no timer":
    withFakeClock ctx:
      let a = createSignal(0)
      let b = createSignal(0)
      let (probe, dispose) = watch(@[a, b])
      let before = deferredDrainRequests()
      deferFlush proc() = a.val = 1
      deferFlush proc() = b.val = 2
      check deferredDrainRequests() - before == 1
      check ctx.microtasks.len == 1
      check ctx.scheduled.len == 0
      ctx.runMicrotasks()         # microtasks only: no timer fires
      check probe.runs == 2
      check probe.seen[^1] == 3
      check not deferredFlushPending()
      dispose()

  test "the drain runs before a 0 ms timer scheduled before the window":
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      var runsSeenByTimer = -1
      discard scheduleAt(0, proc() = runsSeenByTimer = probe.runs)
      deferFlush proc() = a.val = 1
      ctx.runPending()
      check runsSeenByTimer == 2
      check probe.seen[^1] == 1
      dispose()

  test "a plain write and a batch inside the window join it":
    withFakeClock ctx:
      let a = createSignal(0)
      let b = createSignal(0)
      let (probe, dispose) = watch(@[a, b])
      deferFlush()
      check deferredFlushPending()
      a.val = 1
      check probe.runs == 1
      batch proc() = b.val = 2
      check probe.runs == 1
      ctx.runPending()
      check probe.runs == 2
      check probe.seen[^1] == 3
      dispose()

  test "deferredFlushPending is true exactly while a window is open":
    withFakeClock ctx:
      check not deferredFlushPending()
      deferFlush()
      check deferredFlushPending()
      ctx.runPending()
      check not deferredFlushPending()
      deferFlush()
      flush()
      check not deferredFlushPending()

  test "without the opt-in every write flushes synchronously":
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      let before = deferredDrainRequests()
      a.val = 3
      check probe.runs == 2
      batch proc() = a.val = 4
      check probe.runs == 3
      check not deferredFlushPending()
      check deferredDrainRequests() == before
      dispose()

suite "deferred flush: reads and nesting":
  test "reads see the write: signals and memos":
    withFakeClock ctx:
      let a = createSignal(1)
      let doubled = createMemo(proc(): int = a.val * 2)
      deferFlush proc() = a.val = 4
      check a.val == 4
      check doubled.val == 8

  test "a createComputed output waits for the drain":
    withFakeClock ctx:
      let a = createSignal(1)
      let copy = createSignal(0)
      createRoot proc(d: proc()) =
        createComputed proc() = copy.val = a.val * 10
      check copy.val == 10
      deferFlush proc() = a.val = 2
      check copy.val == 10
      ctx.runPending()
      check copy.val == 20

  test "an async value's call starts at the drain; its status is current before":
    withFakeClock ctx:
      let svc = newRecordingService(latencyMs = 5)
      let question = createSignal("q1")
      var av: AsyncValue[string]
      createRoot proc(d: proc()) =
        av = createAsync(proc(): string = question.val,
          proc(q: string): PlatformFuture[string] = svc.fetch(q))
      check svc.asks == @["q1"]
      step(ctx, 10)
      check av.ready
      deferFlush proc() = question.val = "q2"
      check av.pending
      check svc.asks == @["q1"]
      ctx.runPending()
      check svc.asks == @["q1", "q2"]
      step(ctx, 10)

  test "inside a batch, deferFlush flushes when the batch ends":
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      batch proc() =
        deferFlush proc() = a.val = 1
        check probe.runs == 1
      check probe.runs == 2
      check not deferredFlushPending()
      dispose()

  test "inside an effect, deferFlush flushes before it returns":
    withFakeClock ctx:
      let trigger = createSignal(0)
      let b = createSignal(0)
      let (probe, dispose) = watch(@[b])
      var seenInside = -1
      var pendingInside = true
      createRoot proc(d: proc()) =
        createEffect proc() =
          let t = trigger.val
          if t > 0:
            deferFlush proc() = b.val = t
            seenInside = probe.runs
            pendingInside = deferredFlushPending()
      trigger.val = 1
      check seenInside == 2
      check not pendingInside
      check not deferredFlushPending()
      dispose()

  test "an effect created in the window runs its first run at once":
    withFakeClock ctx:
      var runs = 0
      deferFlush proc() =
        createRoot proc(d: proc()) =
          createEffect proc() = inc runs
      check runs == 1

suite "deferred flush: errors, owners and clocks":
  test "an unhandled error leaves runPending after the whole flush":
    withFakeClock ctx:
      let a = createSignal(0)
      let boom = newException(ValueError, "boom")
      var otherRuns = 0
      createRoot proc(d: proc()) =
        createEffect proc() =
          if a.val == 5: raise boom
        createEffect proc() =
          discard a.val
          inc otherRuns
      deferFlush proc() = a.val = 5
      var caught: ref ValueError
      try:
        ctx.runPending()
      except ValueError as e:
        caught = e
      check caught == boom
      check otherRuns == 2
      check not deferredFlushPending()
      a.val = 6
      check otherRuns == 3

  test "an unhandled error leaves flush() too":
    withFakeClock ctx:
      let a = createSignal(0)
      createRoot proc(d: proc()) =
        createEffect proc() =
          if a.val == 5: raise newException(ValueError, "boom")
      deferFlush proc() = a.val = 5
      expect ValueError:
        flush()
      check not deferredFlushPending()

  test "a Defect at the drain leaves the window closed":
    withFakeClock ctx:
      let a = createSignal(0)
      var runs = 0
      createRoot proc(d: proc()) =
        createEffect proc() =
          inc runs
          if a.val == 5: raise newException(AssertionDefect, "defect")
      deferFlush proc() = a.val = 5
      var caught = false
      try:
        ctx.runPending()
      except AssertionDefect:
        caught = true
      check caught
      check not deferredFlushPending()
      a.val = 6
      check runs == 3

  test "an exception from fn propagates; earlier writes run at the drain":
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      expect ValueError:
        deferFlush proc() =
          a.val = 1
          raise newException(ValueError, "fn")
      check probe.runs == 1
      check deferredFlushPending()
      ctx.runPending()
      check probe.runs == 2
      check probe.seen[^1] == 1
      dispose()

  test "a computation disposed before the drain does not run at it":
    # Also passes with a synchronous flush (nothing is pending then); it
    # guards against the drain running a disposed computation.
    withFakeClock ctx:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      deferFlush proc() = a.val = 1
      let before = probe.runs
      dispose()
      ctx.runPending()
      check probe.runs == before

  test "a new fake clock drains a window an old one holds":
    let a = createSignal(0)
    let (probe, dispose) = watch(@[a])
    let first = newFakeAsyncContext()
    first.install()
    deferFlush proc() = a.val = 1
    first.uninstall()
    let second = newFakeAsyncContext()
    second.install()
    deferFlush proc() = a.val = 2
    second.runPending()
    check probe.runs == 2
    check probe.seen[^1] == 2
    check not deferredFlushPending()
    flush()
    second.uninstall()
    dispose()

  test "a drain of a closed window does nothing to a later one":
    let a = createSignal(0)
    let (probe, dispose) = watch(@[a])
    let first = newFakeAsyncContext()
    first.install()
    deferFlush proc() = a.val = 1
    first.uninstall()
    let second = newFakeAsyncContext()
    second.install()
    deferFlush proc() = a.val = 2
    flush()                      # closes the window; first's drain stays queued
    check probe.runs == 2
    deferFlush proc() = a.val = 3
    first.runPending()           # the old drain fires: it must not drain this one
    check probe.runs == 2
    check deferredFlushPending()
    second.runPending()
    check probe.runs == 3
    check probe.seen[^1] == 3
    flush()
    second.uninstall()
    dispose()

  test "isonim's test clock backend fires the drain on advance":
    let testBackend = newTestBackend()
    nondet.install(testBackend)
    try:
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      deferFlush proc() = a.val = 1
      check probe.runs == 1
      TestClock(testBackend).advance(0)
      check probe.runs == 2
      check not deferredFlushPending()
      dispose()
    finally:
      flush()
      nondet.install(NondetBackend(nil))

  when not defined(js) and asyncBackend in ["", "asyncdispatch"]:
    test "on asyncdispatch with no fake clock the drain runs at the next poll":
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      deferFlush proc() = a.val = 1
      check probe.runs == 1
      var polls = 0
      while probe.runs == 1 and polls < 100:
        drainPlatformCallbacks()
        inc polls
      check probe.runs == 2
      check not deferredFlushPending()
      flush()
      dispose()

    test "on asyncdispatch with no fake clock the drain runs before a 0 ms timer":
      let a = createSignal(0)
      let (probe, dispose) = watch(@[a])
      var runsSeenByTimer = -1
      discard scheduleAt(0, proc() = runsSeenByTimer = probe.runs)
      deferFlush proc() = a.val = 1
      var polls = 0
      while runsSeenByTimer == -1 and polls < 100:
        drainPlatformCallbacks()
        inc polls
      check runsSeenByTimer == 2
      check not deferredFlushPending()
      flush()
      dispose()
