## An async value over a future-returning service call
## (`isonim/services/async_value`), under fake time: a first load is
## loading, not pending; a new question is pending and keeps the old answer
## until its own arrives; an answer to a replaced question never shows, and
## its call is cancelled when the service can stop it; asking the same
## question again is quiet; an error shows as an error and a new question
## recovers; the value ends with its owner; while nothing is asked the
## placeholder is not shown; readiness marks need an element. Also: an
## answer the ViewModel
## already has (`known`) shows in the propagation that asked, with no call;
## a local write (`mutate`) shows as the answer until the next real one,
## and a stream's chunks extend one made before its first chunk;
## completion (`onDone`) runs in the batch that shows the answer; `local`
## tells a local write from the service's answer; `inFlight` and `done` in
## every status (`done` is false while a new question is pending, a View
## never sees a question asked without `inFlight`, and nothing is in flight
## while nothing is asked).
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## recording service (`helpers/async_recording_service`): its futures are
## real `Deferred`s settled by timers on the nim-everywhere clock, driven by
## `FakeAsyncContext`; it also records every question asked, every cancel
## that reached it and its armed timers, which a real service would not
## report and which are what these tests assert. The primitive, its
## signals, effects and owners are the real ones.
##
## On the JS backend a future's callback runs at the next drain of
## platform callbacks rather than after its latency (see the helper's
## header), so the checks between a question and its answer are made right
## after the question, and the checks that depend on one answer arriving
## before another are C-only, marked where they are.

import std/[options, strutils, tables, unittest]

import nim_everywhere
import isonim/core/[signals, owner, computation]
import isonim/services/[async_value, readiness]
import isonim/viewmodel

import helpers/async_recording_service

type Frames = ref object
  ## What a View reading the value saw, one entry per run.
  shown: seq[string]
  status: seq[AsyncStatus]

proc watch(av: AsyncValue[string]): (Frames, proc()) =
  ## An effect that reads the value as a View does.
  let frames = Frames()
  var dispose: proc()
  createRoot proc(d: proc()) =
    dispose = d
    createEffect proc() =
      frames.shown.add av.val
      frames.status.add av.status
  (frames, dispose)

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

suite "async value over a future":
  test "a first load is loading, not pending":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    check av.status == AsyncStatus.loading
    check av.loading
    check not av.pending
    check not av.ready
    check av.val == ""
    check svc.asks == @["a"]
    ctx.step(10)
    check av.status == AsyncStatus.ready
    check av.ready
    check av.val == answerFor("a", 1)
    check av.done
    av.dispose()

  test "a new question is pending and keeps the old answer until its own":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    ctx.step(10)
    let (frames, stopWatching) = watch(av)
    q.val = "b"
    check av.status == AsyncStatus.pending
    check av.pending
    check not av.loading
    check av.val == answerFor("a", 1)
    check svc.asks == @["a", "b"]
    when not defined(js):
      ctx.step(5)
      check av.pending
      check av.val == answerFor("a", 1)
    ctx.step(10)
    check av.ready
    check av.val == answerFor("b", 1)
    check frames.shown == @[answerFor("a", 1), answerFor("a", 1),
                            answerFor("b", 1)]
    check frames.status == @[AsyncStatus.ready, AsyncStatus.pending,
                             AsyncStatus.ready]
    stopWatching()
    av.dispose()

  test "without keepPrevious a new question is a first load":
    # The older answer belongs to another subject: it is not shown under
    # the new question, which loads as a first question does; a refresh of
    # the same question still keeps its answer.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
                         placeholder = some("..."), keepPrevious = false)
    ctx.step(10)
    check av.ready and av.val == answerFor("a", 1)
    let (frames, stopWatching) = watch(av)
    q.val = "b"
    check av.status == AsyncStatus.loading
    check not av.pending
    check av.val == "..."
    check av.provisional
    check svc.asks == @["a", "b"]
    ctx.step(10)
    check av.ready
    check av.val == answerFor("b", 1)
    check frames.shown == @[answerFor("a", 1), "...", answerFor("b", 1)]
    check frames.status == @[AsyncStatus.ready, AsyncStatus.loading,
                             AsyncStatus.ready]
    av.refresh(pending = true)
    check av.pending
    check av.val == answerFor("b", 1)
    ctx.step(10)
    check av.ready
    # Back to an earlier question: still a first load.
    q.val = "a"
    check av.loading and av.val == "..."
    ctx.step(10)
    check av.ready and av.val == answerFor("a", 2)
    stopWatching()
    av.dispose()

  test "without keepPrevious a failed new question shows no older answer":
    # With the default, a failure keeps the older answer on screen; here
    # the older answer belongs to another subject and never comes back.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["b"] = "no such document"
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
                         placeholder = some("..."), keepPrevious = false)
    ctx.step(10)
    check av.ready and av.val == answerFor("a", 1)
    q.val = "b"
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check av.error == "no such document"
    check av.val == "..."
    check av.provisional
    expect AsyncValueError:
      discard av.read
    # Asking again, with the wait shown: still a first load, not pending.
    svc.failures.del("b")
    av.refresh(pending = true)
    check av.status == AsyncStatus.loading
    check av.val == "..."
    ctx.step(10)
    check av.ready and av.val == answerFor("b", 2)
    av.dispose()

  test "an answer to a replaced question never shows":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    # The replaced question is answered first (C: "a" at 10 ms, "b" at
    # 30 ms), which is the order in which a stale answer would show.
    svc.latencies["b"] = 30
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let (frames, stopWatching) = watch(av)
    q.val = "b"
    ctx.step(40)
    check av.val == answerFor("b", 1)
    check av.ready
    # The service did answer "a"; the value never showed it.
    check answerFor("a", 1) in svc.answered
    for shown in frames.shown:
      check shown != answerFor("a", 1)
    check frames.shown == @["", answerFor("b", 1)]
    stopWatching()
    av.dispose()

  test "an answer to a replaced question that arrives last never shows":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.latencies["a"] = 30   # C: "b" at 10 ms, the stale "a" at 30 ms
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let (frames, stopWatching) = watch(av)
    q.val = "b"
    ctx.step(40)
    check av.val == answerFor("b", 1)
    check answerFor("a", 1) in svc.answered
    check frames.shown == @["", answerFor("b", 1)]
    stopWatching()
    av.dispose()

  test "a replaced call is cancelled when the service can stop it":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      cancel = proc(question: string) = svc.cancelFetch(question))
    q.val = "b"
    check svc.cancels == @["a"]
    ctx.step(20)
    check av.val == answerFor("b", 1)
    when not defined(js):
      # The cancelled call's timer was stopped: "a" was never answered.
      check svc.answered == @[answerFor("b", 1)]
      check svc.armedTimers == 0
    # A call that has answered is not cancelled by the next question.
    q.val = "c"
    ctx.step(20)
    check svc.cancels == @["a"]
    check av.val == answerFor("c", 1)
    av.dispose()

  test "refresh asks the same question again without showing pending":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val.strip, svc.fetchOf)
    ctx.step(10)
    let (frames, stopWatching) = watch(av)
    av.refresh()
    check svc.asks == @["a", "a"]
    check av.ready
    check not av.pending
    check not av.loading
    check av.val == answerFor("a", 1)
    ctx.step(10)
    check av.val == answerFor("a", 2)
    # An input change that asks the same question is not a new question.
    q.val = " a "
    check svc.asks == @["a", "a"]
    check av.ready
    check frames.status == @[AsyncStatus.ready, AsyncStatus.ready]
    check frames.shown == @[answerFor("a", 1), answerFor("a", 2)]
    # The caller may say the refresh affects what is shown.
    av.refresh(pending = true)
    check av.pending
    check av.val == answerFor("a", 2)
    ctx.step(10)
    check av.ready
    check av.val == answerFor("a", 3)
    stopWatching()
    av.dispose()

  test "an error shows as an error and a new question recovers":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["bad"] = "boom"
    let q = createSignal("bad")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check av.error == "boom"
    check av.val == ""
    check not av.done
    q.val = "a"
    check av.loading          # no answer is held, so this is a first load
    check av.error == ""
    ctx.step(10)
    check av.ready
    check av.error == ""
    check av.val == answerFor("a", 1)
    # A failure after an answer keeps the answer as the value.
    q.val = "bad"
    check av.pending
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check av.error == "boom"
    check av.val == answerFor("a", 1)
    q.val = "b"
    check av.pending
    ctx.step(10)
    check av.ready
    check av.val == answerFor("b", 1)
    av.dispose()

  test "a call that raises is a failed question":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let q = createSignal(1)
    let av = createAsync(proc(): int = q.val,
      proc(n: int): PlatformFuture[string] =
        if n == 1: raise newException(ValueError, "no such item")
        newCompletedFuture("item " & $n))
    check av.status == AsyncStatus.failed
    check av.error == "no such item"
    q.val = 2
    ctx.step(1)
    check av.ready
    check av.val == "item 2"
    av.dispose()

  test "an Option input asks nothing while it is none":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal(none(string))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get))
    check av.status == AsyncStatus.idle
    check svc.asks.len == 0
    q.val = some("a")
    check av.loading
    ctx.step(10)
    check av.val == answerFor("a", 1)
    # Back to nothing: the answer is no longer shown, and the next question
    # is a first load again, not a new question over an old answer.
    q.val = none(string)
    check av.status == AsyncStatus.idle
    check av.val == ""
    q.val = some("a")
    check av.loading
    check av.val == ""
    ctx.step(10)
    check av.val == answerFor("a", 2)
    av.dispose()

  test "while nothing is asked the placeholder is not shown":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal(none(string))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get),
      placeholder = some("placeholder"))
    check av.status == AsyncStatus.idle
    check av.val == ""
    check not av.provisional
    q.val = some("a")
    check av.val == "placeholder"
    check av.provisional
    ctx.step(10)
    check av.val == answerFor("a", 1)
    check not av.provisional
    q.val = none(string)
    check av.val == ""
    check not av.provisional
    av.dispose()

  test "readiness marks need an element as well as the recorder":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let marks = newReadinessMarks()
    marks.beginLoad()
    let av = createAsync(proc(): string = "a", svc.fetchOf, marks = marks)
    ctx.step(10)
    check av.ready
    check marks.marks.value.len == 0
    av.dispose()

  test "the value ends with the ViewModel that created it":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    type ItemVM = ref object of ViewModel
      id: Signal[string]
      item: AsyncValue[string]
    let vm = withViewModel proc(dispose: proc()): ItemVM =
      let vm = ItemVM(id: createSignal("a"))
      vm.item = createAsync(proc(): string = vm.id.val, svc.fetchOf,
        cancel = proc(question: string) = svc.cancelFetch(question))
      vm
    let (frames, stopWatching) = watch(vm.item)
    vm.dispose()
    check vm.item.isDisposed
    check svc.cancels == @["a"]
    ctx.step(20)
    check frames.shown == @[""]
    check vm.item.val == ""
    # Nothing more is asked after dispose.
    vm.id.val = "b"
    vm.item.refresh()
    check svc.asks == @["a"]
    when not defined(js):
      check svc.armedTimers == 0
    stopWatching()

suite "async value: known answers, local writes and completion":
  test "an answer the ViewModel already has shows at once, with no call":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let knownAnswers = {"k": "known:k"}.toTable
    var completed: seq[(string, string)]
    let q = createSignal("k")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      known = proc(question: string): Option[string] =
        if question in knownAnswers: some(knownAnswers[question])
        else: none(string),
      onDone = proc(question, value: string) =
        completed.add (question, value))
    # Created over a question it knows: ready at once, nothing asked.
    check av.ready
    check av.done
    check av.val == "known:k"
    check svc.asks.len == 0
    check completed == @[("k", "known:k")]
    q.val = "a"
    check av.pending
    ctx.step(10)
    check av.val == answerFor("a", 1)
    let (frames, stopWatching) = watch(av)
    q.val = "k"
    # Shown in the propagation that asked it: no pending frame, no call.
    check av.ready
    check av.val == "known:k"
    check svc.asks == @["a"]
    check frames.shown == @[answerFor("a", 1), "known:k"]
    check frames.status == @[AsyncStatus.ready, AsyncStatus.ready]
    check completed == @[("k", "known:k"), ("a", answerFor("a", 1)),
                         ("k", "known:k")]
    # A refresh asks the service, quietly.
    av.refresh()
    check av.ready
    check av.val == "known:k"
    check svc.asks == @["a", "k"]
    ctx.step(10)
    check av.val == answerFor("k", 1)
    stopWatching()
    av.dispose()

  test "a known answer replaces a question in flight, whose answer never shows":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      cancel = proc(question: string) = svc.cancelFetch(question),
      known = proc(question: string): Option[string] =
        if question == "k": some("known:k") else: none(string))
    let (frames, stopWatching) = watch(av)
    q.val = "k"
    check av.ready
    check svc.cancels == @["a"]
    ctx.step(20)
    check av.val == "known:k"
    check frames.shown == @["", "known:k"]
    check frames.status == @[AsyncStatus.loading, AsyncStatus.ready]
    stopWatching()
    av.dispose()

  test "a known answer that raises is a failed question":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      known = proc(question: string): Option[string] =
        if question == "x": raise newException(KeyError, "no cache for x")
        none(string))
    ctx.step(10)
    q.val = "x"
    check av.status == AsyncStatus.failed
    check av.error == "no cache for x"
    check av.val == answerFor("a", 1)
    check svc.asks == @["a"]
    av.dispose()

  test "a local write shows as the answer until the next real answer":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let marks = newReadinessMarks()
    marks.beginLoad()
    var completed: seq[string]
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      placeholder = some("(loading)"), marks = marks, element = "item",
      onDone = proc(question, value: string) = completed.add value)
    # During the first load: shown as an answer, the call goes on.
    av.mutate("local:1")
    check av.ready
    check av.done
    check not av.provisional
    check av.val == "local:1"
    # A local value is not the service's answer: no mark, no completion.
    check not marks.has("item:first")
    check not marks.has("item")
    check completed.len == 0
    ctx.step(10)
    check av.val == answerFor("a", 1)
    check completed == @[answerFor("a", 1)]
    check marks.has("item")
    # After the answer: a quiet refresh keeps the local value until the
    # new answer replaces it.
    av.mutate("local:2")
    check av.ready
    check av.val == "local:2"
    av.refresh()
    check av.ready
    check av.val == "local:2"
    ctx.step(10)
    check av.val == answerFor("a", 2)
    # Over a failure: ready, with no error.
    svc.failures["b"] = "offline"
    q.val = "b"
    ctx.step(10)
    check av.status == AsyncStatus.failed
    av.mutate("local:3")
    check av.ready
    check av.error == ""
    check av.val == "local:3"
    # After dispose it writes nothing.
    av.dispose()
    av.mutate("late")
    check av.value == "local:3"

  test "a local write while nothing is asked does nothing":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal(none(string))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get))
    av.mutate("local")
    check av.status == AsyncStatus.idle
    check av.val == ""
    q.val = some("a")
    check av.loading
    check av.val == ""
    ctx.step(10)
    check av.val == answerFor("a", 1)
    av.dispose()

  test "completion runs in the batch that shows the answer":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["c"] = "offline"
    let seen = createSignal("")
    var completed: seq[string]
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      onDone = proc(question, value: string) =
        completed.add question
        seen.val = "seen " & value)
    var frames: seq[(string, string)]
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      createEffect proc() = frames.add (av.val, seen.val)
    ctx.step(10)
    q.val = "b"
    ctx.step(10)
    check frames[^1] == (answerFor("b", 1), "seen " & answerFor("b", 1))
    # Every frame that shows an answer shows what completion wrote for it.
    for f in frames:
      check f == ("", "") or f[1] == "seen " & f[0]
    # Not called for a failure, nor for a replaced question.
    q.val = "c"
    ctx.step(10)
    q.val = "d"
    q.val = "e"
    ctx.step(10)
    check completed == @["a", "b", "e"]
    check seen.value == "seen " & answerFor("e", 1)
    stop()
    av.dispose()

  test "local is true from a local write until an answer or a new question":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      known = proc(question: string): Option[string] =
        if question == "k": some("known:k") else: none(string))
    # What a View reading the value and the flag saw, one entry per run.
    var frames: seq[(string, bool)]
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      createEffect proc() = frames.add (av.val, av.local)
    # Never written: not local, neither loading nor answered.
    check not av.local
    ctx.step(10)
    check av.val == answerFor("a", 1)
    check not av.local
    # Written during a load: local until the answer replaces it.
    av.refresh()
    av.mutate("local:1")
    check av.local
    check av.ready
    ctx.step(10)
    check av.val == answerFor("a", 2)
    check not av.local
    # A quiet refresh, and one that shows the wait, keep it local until
    # their answer arrives.
    av.mutate("local:2")
    check av.local
    av.refresh()
    check av.local
    av.refresh(pending = true)
    check av.pending
    check av.local
    check av.val == "local:2"
    ctx.step(10)
    check av.val == answerFor("a", 4)
    check not av.local
    # A failure leaves the local value shown, and so still local.
    av.mutate("local:3")
    svc.failures["a"] = "offline"
    av.refresh()
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check av.val == "local:3"
    check av.local
    svc.failures.del "a"
    # A new question ends it in the propagation that asks, while the local
    # value is still shown under pending.
    q.val = "b"
    check av.pending
    check av.val == "local:3"
    check not av.local
    ctx.step(10)
    check av.val == answerFor("b", 1)
    check not av.local
    # A known answer is an answer.
    av.mutate("local:4")
    check av.local
    q.val = "k"
    check av.val == "known:k"
    check not av.local
    # Every frame that showed the flag showed a value written locally.
    for f in frames:
      if f[1]: check f[0].startsWith("local:")
    check ("local:1", true) in frames
    check ("local:3", false) in frames
    # After dispose a write changes nothing.
    av.dispose()
    av.mutate("late")
    check av.value == "known:k"
    check not av.local
    stop()

  test "a local write before a stream's first chunk is what its chunks extend":
    var e: StreamEmitter[string]
    let av = createAsyncStream(proc(): string = "a",
      proc(question: string): ServiceStream[string] =
        newServiceStream[string](proc(em: StreamEmitter[string]) = e = em))
    check av.loading
    av.mutate(@["mine"])
    check av.val == @["mine"]
    check av.local
    check not av.done                 # the stream is still delivering
    e.emit("a.1")
    check av.val == @["mine", "a.1"]
    check not av.local
    e.finish()
    check av.done
    check av.val == @["mine", "a.1"]
    av.dispose()

  test "local stays false while nothing is asked":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal(none(string))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get))
    av.mutate("local")
    check not av.local
    q.val = some("a")
    check not av.local
    av.mutate("local")
    check av.local
    # Back to nothing asked: no longer local, and the next question starts
    # without it.
    q.val = none(string)
    check not av.local
    q.val = some("a")
    check av.loading
    check not av.local
    ctx.step(10)
    check not av.local
    av.dispose()

suite "async value: inFlight and done":
  test "inFlight and done in every status of a future":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["bad"] = "boom"
    let q = createSignal(none(string))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get))
    # idle: nothing is asked.
    check av.status == AsyncStatus.idle
    check not av.inFlight
    check not av.done
    # loading: asked, no answer yet.
    q.val = some("a")
    check av.loading
    check av.inFlight
    check not av.done
    ctx.step(10)
    # ready: answered, nothing running.
    check av.ready
    check not av.inFlight
    check av.done
    # pending: the old answer is complete, but it is not the current
    # question's, so done is false.
    q.val = some("b")
    check av.pending
    check av.inFlight
    check not av.done
    check av.val == answerFor("a", 1)
    ctx.step(10)
    check av.ready
    check not av.inFlight
    check av.done
    # A quiet refresh: still ready with the current question's answer, and
    # a call is running.
    av.refresh()
    check av.ready
    check av.inFlight
    check av.done
    check av.val == answerFor("b", 1)
    ctx.step(10)
    check av.val == answerFor("b", 2)
    check not av.inFlight
    check av.done
    # A refresh that shows the wait.
    av.refresh(pending = true)
    check av.pending
    check av.inFlight
    check not av.done
    ctx.step(10)
    check av.ready
    check not av.inFlight
    # failed: settled, nothing running, no complete answer to the question.
    q.val = some("bad")
    check av.pending
    check av.inFlight
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check not av.inFlight
    check not av.done
    check av.val == answerFor("b", 3)
    # Back to idle.
    q.val = none(string)
    check not av.inFlight
    check not av.done
    av.dispose()

  test "inFlight is false while nothing is asked, with a call still running":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal(none(string))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get))
    check not av.inFlight
    q.val = some("a")
    check av.inFlight
    q.val = none(string)              # the call for "a" runs on at the service
    check av.status == AsyncStatus.idle
    check not av.inFlight
    ctx.step(10)
    check not av.inFlight
    check av.val == ""
    av.dispose()

  test "a View never sees a new question without inFlight, or done while pending":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    var frames: seq[(AsyncStatus, bool, bool)]
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      createEffect proc() = frames.add (av.status, av.inFlight, av.done)
    ctx.step(10)
    q.val = "b"
    ctx.step(10)
    q.val = "c"
    q.val = "d"
    ctx.step(10)
    check frames[0] == (AsyncStatus.loading, true, false)
    check frames[^1] == (AsyncStatus.ready, false, true)
    var sawPending = false
    for f in frames:
      if f[0] in {AsyncStatus.loading, AsyncStatus.pending}:
        check f[1]
        check not f[2]
      if f[0] == AsyncStatus.pending: sawPending = true
      if f[2]: check f[0] == AsyncStatus.ready
    check sawPending
    stop()
    av.dispose()

  test "a local write leaves the call in flight; a known answer is not in flight":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf,
      known = proc(question: string): Option[string] =
        if question == "k": some("known:k") else: none(string))
    av.mutate("local:a")
    check av.ready
    check av.inFlight                 # the call for "a" is still running
    ctx.step(10)
    check av.val == answerFor("a", 1)
    check not av.inFlight
    av.mutate("local:a2")
    check not av.inFlight             # nothing was asked by the write
    q.val = "k"
    check av.ready
    check not av.inFlight
    check av.done
    check svc.asks == @["a"]
    av.dispose()
