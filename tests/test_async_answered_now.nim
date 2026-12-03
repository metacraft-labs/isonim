## The async value's synchronous take of a replayed answer
## (`isonim/services/replayed`, compiled into `isonim/services/async_value`
## only with `-d:isonimHydrateAnswers`):
##
## - a future the replay marked answers in the propagation that asked: no
##   `loading` frame, `ready` and `done`, the readiness mark recorded, the
##   settle hooks called once, `local` and `provisional` false;
## - an unmarked future that has already settled still shows a `loading`
##   frame and answers at the next drain (the documented timing);
## - a mark that names another future, or a mark left from before the call,
##   is not taken;
## - a marked failure fails in the asking propagation;
## - a value registers its quiet refresh with the replay once, however
##   often it is answered from it; the refresh keeps the answer `ready`
##   until the service's answer replaces it, and does nothing once the value
##   has ended;
## - a pending replayed future registers its refresh and answers when it
##   settles;
## - a marked stream delivers while subscribed and registers its refresh.
##
## Runs on the C backend (ORC, ARC, refc) and on JS, built with
## `-d:isonimHydrateAnswers`.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Two
## stand-ins. (1) The recording service (`helpers/async_recording_service`),
## for the service a value asks once the replay is closed: it records every
## question, which is what "the service was not asked" asserts. (2) A
## hand-made replay: the tests mark the futures and streams themselves
## (`markReplayed`), as the client's answer replay does, because the
## subject here is the async value's take of a mark, on both backends, and
## the real replay (`isonim/web/answers`) exists only on JS; its own tests
## run it end to end (`tests/test_answer_handoff.nim`). The async value,
## the reactive core, the futures and the fake clock are the real ones.

when not defined(isonimHydrateAnswers):
  {.error: "build this test with -d:isonimHydrateAnswers".}

import std/[options, unittest]

import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[signals, owner, computation]
import isonim/services/[async_value, readiness, deferred, replayed, streams]

import helpers/async_recording_service

proc settled[T](value: T): PlatformFuture[T] =
  ## A future that has already answered. On JS its callback runs at the next
  ## drain of platform callbacks, which `step` performs.
  newCompletedFuture(value)

proc failed[T](message: string): PlatformFuture[T] =
  newFailedFuture[T](message)

type Replay = ref object
  ## A hand-made replay: while `open`, it answers from `answers` and marks
  ## what it returns; afterwards it asks the service.
  open: bool
  svc: RecordingService
  registered: seq[proc() {.closure.}]
  hybrid: bool

proc call(rp: Replay): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] =
    if not rp.open: return rp.svc.fetch(q)
    let box = ReplayedFuture[string](value: "server:" & q)
    box.future = settled(box.value)
    if rp.hybrid:
      box.onTaken = proc(refresh: proc()) = rp.registered.add refresh
    markReplayed(box)
    box.future

proc ensureDispatcher() =
  ## On the C backend a future that has already settled calls back at once
  ## while no dispatcher exists yet (`callSoon` runs the callback directly),
  ## and later only once the dispatcher runs. Draining creates it, so every
  ## test sees the documented timing whatever test ran before it.
  drainPlatformCallbacks()

proc statusTrail[T](av: AsyncValue[T]): ref seq[AsyncStatus] =
  ## Every status a View effect over `av` renders.
  let trail = new seq[AsyncStatus]
  createEffect proc() = trail[].add av.status
  trail

suite "the synchronous take of a replayed answer":
  test "a marked future answers in the propagation that asks":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    let rp = Replay(open: true, svc: newRecordingService())
    let marks = newReadinessMarks()
    marks.beginLoad()
    var dones = 0
    var settles = 0
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", rp.call,
                           marks = marks, element = "item",
                           onDone = (proc(q: string; v: string) = inc dones),
                           onSettled = (proc(q: string; o: Outcome[string]) =
                             inc settles))
      check av.ready
      check av.done
      check av.val == "server:a"
      check not av.local
      check not av.provisional
      check not av.inFlight
      check dones == 1
      check settles == 1
      check marks.has("item")
      let trail = av.statusTrail
      ctx.step(20)
      check trail[] == @[AsyncStatus.ready]
      check dones == 1
      check rp.svc.asks.len == 0
      dispose()

  test "control: an unmarked settled future shows a loading frame first":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           proc(q: string): PlatformFuture[string] =
                             settled("plain:" & q))
      check av.loading
      ctx.step(1)
      check av.ready
      check av.val == "plain:a"
      dispose()

  test "a mark that names another future is not taken":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        proc(q: string): PlatformFuture[string] =
          let box = ReplayedFuture[string](value: "marked")
          box.future = settled("marked")
          markReplayed(box)
          settled("returned:" & q))
      check av.loading
      ctx.step(1)
      check av.val == "returned:a"
      dispose()

  test "a mark left from before the call is not taken":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    let stale = ReplayedFuture[string](value: "stale")
    stale.future = settled("stale")
    markReplayed(stale)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        proc(q: string): PlatformFuture[string] = stale.future)
      check av.loading
      ctx.step(1)
      check av.ready
      dispose()

  test "a marked failure fails in the propagation that asks":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    var outcomes: seq[OutcomeKind]
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        proc(q: string): PlatformFuture[string] =
          let box = ReplayedFuture[string](failed: true, message: "gone")
          box.future = failed[string]("gone")
          markReplayed(box)
          box.future,
        onSettled = proc(q: string; o: Outcome[string]) = outcomes.add o.kind)
      check av.status == AsyncStatus.failed
      check av.error == "gone"
      check outcomes == @[OutcomeKind.failed]
      ctx.step(5)
      check outcomes == @[OutcomeKind.failed]
      dispose()

  test "a value refreshes once, quietly, however often it registered":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    let rp = Replay(open: true, svc: newRecordingService(), hybrid: true)
    var dones = 0
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", rp.call,
                           onDone = proc(q: string; v: string) = inc dones)
      check av.ready
      check rp.registered.len == 1
      # Answered from the replay again (a refresh while it is open): it
      # offers its refresh again, and the refresh still runs once.
      av.refresh()
      check av.ready
      check rp.registered.len == 2
      check dones == 2
      let trail = av.statusTrail
      rp.open = false
      for refresh in rp.registered: refresh()
      check rp.svc.asks == @["a"]
      check av.ready
      check av.inFlight
      check av.val == "server:a"
      ctx.step(20)
      check av.val == answerFor("a", 1)
      check dones == 3
      check AsyncStatus.loading notin trail[]
      check AsyncStatus.pending notin trail[]
      dispose()

  test "a call that replaces its own question settles nothing for it":
    # A `call` that writes the input before it returns the replay's future:
    # the flight it ran for is replaced, so its answer and its hooks do not
    # reach the value, as on the `onComplete` path.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    let q = createSignal("a")
    var dones: seq[string]
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = q.val,
        proc(question: string): PlatformFuture[string] =
          if question == "a": q.val = "b"
          let box = ReplayedFuture[string](value: "server:" & question)
          box.future = settled(box.value)
          markReplayed(box)
          box.future,
        onDone = proc(question: string; v: string) = dones.add question)
      ctx.step(5)
      check dones == @["b"]
      check av.val == "server:b"
      dispose()

  test "a value that has ended refreshes nothing":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    let rp = Replay(open: true, svc: newRecordingService(), hybrid: true)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", rp.call)
      check rp.registered.len == 1
      async_value.dispose(av)
      dispose()
    rp.open = false
    for refresh in rp.registered: refresh()
    ctx.step(20)
    check rp.svc.asks.len == 0

  test "a pending replayed future registers its refresh and answers later":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    var registered: seq[proc() {.closure.}]
    let d = newDeferred[string]("pending")
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        proc(q: string): PlatformFuture[string] =
          let box = ReplayedFuture[string](pending: true, future: d.future)
          box.onTaken = proc(refresh: proc()) = registered.add refresh
          markReplayed(box)
          box.future)
      check av.loading
      check registered.len == 1
      when not defined(js):
        # On JS the deferred's callback runs on a microtask, which this
        # synchronous test cannot wait for; the take is what is under test.
        d.resolve("late")
        ctx.step(1)
        check av.ready
        check av.val == "late"
      dispose()

  test "a marked stream delivers while subscribed and registers its refresh":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    ensureDispatcher()
    var registered: seq[proc() {.closure.}]
    createRoot proc(dispose: proc()) =
      let av = createAsyncStream(proc(): string = "a",
        proc(q: string): ServiceStream[string] =
          let box = ReplayedStream[string]()
          box.stream = newServiceStream[string](proc(e: StreamEmitter[string]) =
            e.emit(q & ".1")
            e.emit(q & ".2"))
          box.onTaken = proc(refresh: proc()) = registered.add refresh
          markReplayed(box)
          box.stream)
      check av.ready
      check av.val == @["a.1", "a.2"]
      check not av.done
      check registered.len == 1
      dispose()
