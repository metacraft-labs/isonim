## The five statements an async value guarantees about what the View shows
## (`isonim/services/async_value`), each checked on every frame a View
## would render, under fake time:
##
## 1. What the View shows is a real answer, a declared placeholder or an
##    error, and a placeholder is never reported as an answer.
## 2. A new question never shows an older answer as the new one without
##    being pending.
## 3. Asking the same question again never shows loading or pending on its
##    own.
## 4. A replaced question never changes what the View shows after its
##    replacement was asked.
## 5. After dispose, nothing a ViewModel started writes to it.
##
## A "frame" is one run of an effect that reads the question and the value
## as a View does; the statements are checked on all of them, so a frame
## that a renderer would have shown for a moment counts as much as the
## last one.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## recording service (`helpers/async_recording_service`): real `Deferred`
## futures and `newServiceStream` streams on the nim-everywhere clock,
## driven by `FakeAsyncContext`, which also records the questions, the
## answers it delivered, the cancels that reached it and its armed timers:
## the statements are about those (an answer shown must be one the service
## gave; nothing may be written after dispose), so the producer keeps them.
## The primitive, the ViewModel, signals and effects are the real ones. On
## the JS backend a future answers at the next drain rather than after its
## latency (see the helper's header); every statement holds on both.
##
## The last suite checks statement 4 inside a batch that changes the
## question, where the replaced flight is still live until the batch ends
## and the call for the new question has not started yet. Its streams are
## `fromCallbacks` producers whose callbacks the test holds and calls
## inside the batch, which is what a host that delivers a held answer
## does: no mock beyond the recording service above, which its future case
## uses.

import std/[options, strutils, tables, unittest]

import nim_everywhere
import isonim/core/[signals, owner, computation, batch]
import isonim/services/[async_value, callbacks, readiness]
import isonim/viewmodel

import helpers/async_recording_service

const Placeholder = "(placeholder)"

type
  Frame = object
    question: string
    shown: string
    status: AsyncStatus
    provisional: bool
    error: string

  Screen = ref object
    frames: seq[Frame]
    stop: proc()

proc watch(q: Signal[string]; av: AsyncValue[string]): Screen =
  let screen = Screen()
  createRoot proc(d: proc()) =
    screen.stop = d
    createEffect proc() =
      screen.frames.add Frame(question: q.val.strip, shown: av.val,
        status: av.status, provisional: av.provisional, error: av.error)
  screen

proc watch(q: Signal[string]; av: AsyncValue[seq[string]]): Screen =
  let screen = Screen()
  createRoot proc(d: proc()) =
    screen.stop = d
    createEffect proc() =
      screen.frames.add Frame(question: q.val.strip, shown: av.val.join(" "),
        status: av.status, provisional: av.provisional, error: av.error)
  screen

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc streamOf(svc: RecordingService): proc(q: string): ServiceStream[string] =
  result = proc(q: string): ServiceStream[string] = svc.stream(q)

proc lastChunkQuestion(shown: string): string =
  ## The question the last chunk of a joined stream value belongs to.
  if shown.len == 0: return ""
  questionOf(shown.split(' ')[^1])

proc exercise(ctx: FakeAsyncContext; svc: RecordingService;
              q: Signal[string]; refresh: proc(); stepMs: int) =
  ## One script for every statement: first load, a new question, a quick
  ## replacement (the replaced answer arrives first on C), a same-question
  ## input change, a refresh, a failure, recovery.
  ctx.step(stepMs)
  q.val = "b"
  ctx.step(stepMs)
  q.val = "c"
  q.val = "d"
  ctx.step(stepMs * 4)
  q.val = " d "
  refresh()
  ctx.step(stepMs * 4)
  q.val = "bad"
  ctx.step(stepMs * 4)
  q.val = "e"
  ctx.step(stepMs * 4)

suite "what an async value shows":
  test "what the View shows is a real answer, a declared placeholder or an error, and a placeholder is never reported as an answer":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(latencyMs = 10)
    svc.latencies["d"] = 30
    svc.failures["bad"] = "offline"
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val.strip, svc.fetchOf,
                         placeholder = some(Placeholder))
    let screen = watch(q, av)
    exercise(ctx, svc, q, proc() = av.refresh(), 10)
    check screen.frames.len >= 6
    check screen.frames[0].provisional
    for f in screen.frames:
      if f.provisional:
        check f.shown == Placeholder
        check f.status in {AsyncStatus.loading, AsyncStatus.failed}
      else:
        check f.shown != Placeholder
        check f.shown in svc.answered
      if f.status in {AsyncStatus.ready, AsyncStatus.pending}:
        check not f.provisional
      if f.status == AsyncStatus.loading:
        check f.provisional
      if f.status == AsyncStatus.failed:
        check f.error == "offline"
      else:
        check f.error == ""
    screen.stop()
    av.dispose()

  test "a new question never shows an older answer as the new one without being pending":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(latencyMs = 10, intervalMs = 10)
    svc.latencies["d"] = 30
    svc.failures["bad"] = "offline"
    svc.streamFailAfter["bad"] = 1
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val.strip, svc.fetchOf)
    let stream = createAsyncStream(proc(): string = q.val.strip, svc.streamOf)
    let screen = watch(q, av)
    let streamScreen = watch(q, stream)
    exercise(ctx, svc, q, proc() =
      av.refresh()
      stream.refresh(), 10)
    var pendingFrames = 0
    for f in screen.frames:
      if f.status == AsyncStatus.ready:
        check questionOf(f.shown) == f.question
      elif f.shown.len > 0 and questionOf(f.shown) != f.question:
        check f.status in {AsyncStatus.pending, AsyncStatus.failed}
        if f.status == AsyncStatus.pending: inc pendingFrames
    for f in streamScreen.frames:
      if f.status == AsyncStatus.ready:
        check lastChunkQuestion(f.shown) == f.question
      elif f.shown.len > 0 and lastChunkQuestion(f.shown) != f.question:
        check f.status in {AsyncStatus.pending, AsyncStatus.failed}
        if f.status == AsyncStatus.pending: inc pendingFrames
    # The script does ask new questions over old answers.
    check pendingFrames >= 4
    screen.stop()
    streamScreen.stop()
    av.dispose()
    stream.dispose()

  test "asking the same question again never shows loading or pending on its own":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(latencyMs = 10)
    let streams = newRecordingService(intervalMs = 10, chunkCount = 2)
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val.strip, svc.fetchOf)
    let stream = createAsyncStream(proc(): string = q.val.strip,
                                   streams.streamOf)
    ctx.step(40)
    check av.ready
    check stream.done
    let screen = watch(q, av)
    let streamScreen = watch(q, stream)
    for round in 0 ..< 3:
      av.refresh()
      stream.refresh()
      q.val = (if round mod 2 == 0: " a" else: "a ")
      ctx.step(5)
      av.refresh()
      ctx.step(40)
    check svc.asks.len == 7          # each refresh asked again
    check streams.asks.len == 4
    check av.val == answerFor("a", 7)
    check stream.done
    for f in screen.frames & streamScreen.frames:
      check f.status == AsyncStatus.ready
    screen.stop()
    streamScreen.stop()
    av.dispose()
    stream.dispose()

  test "a replaced question never changes what the View shows after its replacement was asked":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(latencyMs = 10)
    let streams = newRecordingService(intervalMs = 10)
    svc.latencies["b"] = 30     # C: "a" answers while "b" is in flight
    svc.latencies["c"] = 40     # C: "c" answers after "d"
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let stream = createAsyncStream(proc(): string = q.val, streams.streamOf)
    let screen = watch(q, av)
    let streamScreen = watch(q, stream)
    ctx.step(5)
    q.val = "b"
    let afterB = screen.frames.len
    let streamAfterB = streamScreen.frames.len
    ctx.step(40)
    q.val = "c"
    ctx.step(5)
    q.val = "d"
    let afterD = screen.frames.len
    let streamAfterD = streamScreen.frames.len
    ctx.step(60)
    check answerFor("a", 1) in svc.answered
    check answerFor("c", 1) in svc.answered
    check av.val == answerFor("d", 1)
    check stream.val == @[chunkFor("d", 1), chunkFor("d", 2), chunkFor("d", 3)]
    for f in screen.frames[afterB .. ^1]:
      check questionOf(f.shown) != "a"
    for f in screen.frames[afterD .. ^1]:
      check questionOf(f.shown) notin ["a", "c"]
    for f in streamScreen.frames[streamAfterB .. ^1]:
      check "a." notin f.shown
    for f in streamScreen.frames[streamAfterD .. ^1]:
      check "a." notin f.shown
      check "c." notin f.shown
    check streams.cancels == @["a", "c"]   # the two replaced streams
    screen.stop()
    streamScreen.stop()
    av.dispose()
    stream.dispose()

  test "after dispose, nothing a ViewModel started writes to it":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(latencyMs = 20, intervalMs = 10)
    type PageVM = ref object of ViewModel
      q: Signal[string]
      item: AsyncValue[string]
      reply: AsyncValue[seq[string]]
    let vm = withViewModel proc(dispose: proc()): PageVM =
      let vm = PageVM(q: createSignal("a"))
      vm.item = createAsync(proc(): string = vm.q.val, svc.fetchOf)
      vm.reply = createAsyncStream(proc(): string = vm.q.val, svc.streamOf)
      vm
    let screen = watch(vm.q, vm.item)
    let streamScreen = watch(vm.q, vm.reply)
    # Both are in flight: the stream's producer has a timer armed, the
    # item's answer is on its way.
    when not defined(js):
      check svc.armedTimers == 2
    let frames = screen.frames.len
    let streamFrames = streamScreen.frames.len
    vm.dispose()
    check svc.cancels == @["a"]    # the stream, at the producer
    ctx.step(100)                  # the item's answer arrives meanwhile
    check answerFor("a", 1) in svc.answered
    vm.item.refresh()
    vm.reply.refresh()
    ctx.step(100)
    check screen.frames.len == frames
    check streamScreen.frames.len == streamFrames
    check vm.item.val == ""
    check vm.reply.val.len == 0
    check svc.asks == @["a", "a"]
    when not defined(js):
      check svc.armedTimers == 0
    screen.stop()
    streamScreen.stop()

type HeldCall = object
  ## One call of a held producer: its question, and the callbacks that
  ## answer it (one chunk, then the end, in a batch) or fail it, or that
  ## deliver one chunk alone or the end alone.
  question: string
  deliver: proc(answer: string)
  breakOff: proc(message: string)
  chunkOnly: proc(chunk: string)
  endOnly: proc()

proc heldProducer(held: ref seq[HeldCall]):
    proc(question: string): ServiceStream[string] =
  ## A stream service that answers only when the test calls back.
  result = proc(question: string): ServiceStream[string] =
    fromCallbacks(proc(sink: Sink[string]): Uninstall =
      held[].add HeldCall(question: question,
        deliver: sink.wrap(proc(answer: string) =
          batch proc() =
            sink.emit(answer)
            sink.finish()),
        breakOff: sink.wrap(proc(message: string) = sink.fail(message)),
        chunkOnly: sink.wrap(proc(chunk: string) = sink.emit(chunk)),
        endOnly: sink.wrap(proc() = sink.finish()))
      nil)

proc heldValue(q: Signal[string]; held: ref seq[HeldCall];
               marks: ReadinessMarks = nil;
               onSettled: proc(question: string;
                               outcome: Outcome[string]) = nil):
    AsyncValue[string] =
  ## The value of the held producer: the accumulator is the last chunk.
  createAsyncStream[string, string, string](
    proc(): string = q.val, heldProducer(held),
    proc(question: string): string = "",
    proc(acc: var string; chunk: string) = acc = chunk,
    marks = marks, element = (if marks == nil: "" else: "item"),
    onSettled = onSettled)

suite "a replaced question inside the batch that replaces it":
  test "an answer the replaced flight delivers inside the batch writes nothing, marks nothing and settles nothing":
    let held = new seq[HeldCall]
    let marks = newReadinessMarks()
    var settled: seq[string]
    let q = createSignal("a")
    let av = heldValue(q, held, marks,
      proc(question: string; outcome: Outcome[string]) =
        settled.add question)
    check held[].len == 1
    batch proc() =
      marks.beginLoad()                   # the load of the new question
      q.val = "b"
      held[][0].deliver("answer of a")    # the flight for "a" is still live
    # No answer was ever given for this value: "loading", showing nothing.
    check av.status == AsyncStatus.loading
    check av.val == ""
    check held[].len == 2                 # "b" was asked when the batch ended
    check settled.len == 0
    check marks.firstAt("item") == -1
    check marks.completeAt("item") == -1
    held[][1].deliver("answer of b")
    check av.ready
    check av.val == "answer of b"
    check settled == @["b"]
    av.dispose()

  test "a failure the replaced flight delivers inside the batch settles nothing":
    let held = new seq[HeldCall]
    var settled: seq[string]
    let q = createSignal("a")
    let av = heldValue(q, held, onSettled =
      proc(question: string; outcome: Outcome[string]) =
        settled.add question & ": " & $outcome.kind)
    batch proc() =
      q.val = "b"
      held[][0].breakOff("a broke")
    check settled.len == 0
    check av.status == AsyncStatus.loading
    check av.error == ""
    av.dispose()

  test "a future the replaced question asked, answering or failing inside the batch, writes and settles nothing":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(latencyMs = 10)
    svc.failures["x"] = "x broke"
    var settled: seq[string]
    # What each call delivered, recorded by a second subscriber to its
    # future, and what had been delivered when each batch below ended its
    # body: the positive control that the replaced call did deliver
    # inside the batch, so the checks after it are not vacuous.
    var delivered, insideBatch: seq[string]
    let fetch = proc(question: string): PlatformFuture[string] =
      let future = svc.fetch(question)
      future.onComplete(
        proc(value: string) = delivered.add(question & ": answered"),
        proc(message: string) = delivered.add(question & ": failed"))
      future
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, fetch,
      onSettled = proc(question: string; outcome: Outcome[string]) =
        settled.add question & ": " & $outcome.kind)
    batch proc() =
      q.val = "b"
      ctx.step(20)                        # "a" answers inside the batch
      insideBatch = delivered
    check answerFor("a", 1) in svc.answered
    check "a: answered" in insideBatch
    check settled.len == 0
    check av.status == AsyncStatus.loading
    check av.val == ""
    ctx.step(20)
    check av.val == answerFor("b", 1)
    check settled == @["b: answered"]
    q.val = "x"                           # asked now; it will fail
    batch proc() =
      q.val = "y"
      ctx.step(20)                        # "x" fails inside the batch
      insideBatch = delivered
    check "x: failed" in insideBatch
    check "x: failed" notin settled
    check av.error == ""
    ctx.step(20)
    check settled[^1] == "y: answered"
    batch proc() =
      q.val = "c"
      av.refresh()                        # asks "c" now, so "c" is current
      q.val = "d"
      ctx.step(20)                        # "c" answers inside the batch
      insideBatch = delivered
    check "c: answered" in insideBatch
    check "c: answered" notin settled
    # "y"'s answer is shown while "d" is asked.
    check av.status == AsyncStatus.pending
    ctx.step(20)
    check av.val == answerFor("d", 1)
    check settled[^1] == "d: answered"
    av.dispose()

  test "the end of a replaced stream delivered inside the batch writes nothing and settles nothing":
    # The end alone: a stream with no chunk, and a stream whose chunks all
    # came before the batch. Neither is stopped by a dropped chunk first.
    let held = new seq[HeldCall]
    var settled: seq[string]
    let q = createSignal("a")
    let av = heldValue(q, held, onSettled =
      proc(question: string; outcome: Outcome[string]) =
        settled.add question & ": " & $outcome.kind)
    batch proc() =
      q.val = "b"
      held[][0].endOnly()                  # "a" ends with no chunk
    check settled.len == 0
    check av.status == AsyncStatus.loading
    check held[].len == 2
    held[][1].chunkOnly("chunk of b")         # before the next batch
    check av.ready
    check not av.done
    batch proc() =
      q.val = "c"
      held[][1].endOnly()                  # "b" ends after its chunks
    check settled.len == 0
    check av.status == AsyncStatus.pending
    check av.val == "chunk of b"
    check not av.done
    check held[].len == 3
    held[][2].deliver("answer of c")
    check settled == @["c: answered"]
    av.dispose()

  test "a local write for the new question survives the replaced flight's answer in the same batch":
    let held = new seq[HeldCall]
    let q = createSignal("a")
    let av = heldValue(q, held)
    batch proc() =
      q.val = "b"
      av.mutate("local for b")            # belongs to "b"
      held[][0].deliver("answer of a")
    check av.val == "local for b"
    check av.local
    check av.ready
    av.dispose()

  test "a question moved away and back inside one batch, with its answer delivered between, ends answered":
    # Guards the move away and back: the dropped answer must be replaced by
    # a new call, never by a value left loading with no call to answer it.
    let held = new seq[HeldCall]
    let q = createSignal("a")
    let av = heldValue(q, held)
    batch proc() =
      q.val = "b"
      held[][0].deliver("answer of a")
      q.val = "a"
    for call in held[][1 .. ^1]:
      call.deliver("answer of " & call.question & ", asked again")
    check av.ready
    check av.val.startsWith("answer of a")
    av.dispose()

  test "the same move away and back, with the value read between, asks again":
    # Reading the value inside the batch (as a View's status or a local
    # write does) numbers the question in between, so "a" is asked anew.
    let held = new seq[HeldCall]
    let q = createSignal("a")
    let av = heldValue(q, held)
    batch proc() =
      q.val = "b"
      discard av.status
      held[][0].deliver("answer of a")
      q.val = "a"
    check held[].len == 2
    check held[][1].question == "a"
    held[][1].deliver("answer of a, asked again")
    check av.ready
    check av.val == "answer of a, asked again"
    av.dispose()
