## The server half of handing async answers over (`isonim/ssr/answers`):
##
## - an operation wrapped by `record` passes its answer through unchanged
##   and records it under its policy; `answersScript` sends every entry once
##   and then only what changed ("" when nothing did);
## - a `client` operation is never called on the server, and its entry says
##   so;
## - `settled()` completes once nothing is in flight, including a question a
##   settle hook asked in the outcome's batch (C backend: on JS the future
##   is a promise, whose callback a synchronous test cannot wait for);
## - a failure is sent without its message unless the operation opts in (a
##   stream's failure too);
## - an operation's `encode` decides what is sent; an answer, or a stream
##   chunk, that cannot be encoded is sent as absent, also when an earlier
##   answer to the same question was sent;
## - a stream's chunks and its end are recorded as they arrive; a stream
##   cancelled before its first chunk is sent as absent; a `client` stream is
##   never started on the server;
## - a call in flight is sent as pending, and as absent by a final script;
## - on the C target, a call whose future has already settled when it
##   returns is never in flight: a page rendered in one pass with
##   `createServerValue` shows the answer and the script written in the same
##   pass sends it as an answer (a failure as a failure), while a future
##   still pending is sent as pending and as its answer once the loop has
##   delivered it; on JS such a call is recorded when the loop delivers it,
##   as the page shows the fallback there;
## - the script is one element, carries the nonce, and no answer, operation
##   name, key or message can end it or appear in it verbatim;
## - the mark the replay puts on what it returned
##   (`isonim/services/replayed`) is taken once, only for that very future
##   or stream, and the key of an answer tells every pair of operation and
##   question apart.
##
## Runs on the C backend (ORC, ARC, refc) and on JS.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## stand-in: the recording service (`helpers/async_recording_service`),
## whose futures and streams are settled by timers on the nim-everywhere
## clock driven by `FakeAsyncContext`, so a test chooses what has answered
## when the script is written, and which records every question asked (what
## "the operation was not called" asserts). The recorder, the async values,
## the reactive core and the serializer are the real ones.

import std/[json, options, strutils, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[signals, owner, computation]
import isonim/services/[async_value, deferred, replayed]
import isonim/ssr/[answers, loading]
import isonim/server/server_value

import helpers/async_recording_service

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc streamOf(svc: RecordingService): proc(q: string): ServiceStream[string] =
  result = proc(q: string): ServiceStream[string] = svc.stream(q)

proc payloadOf(script: string): JsonNode =
  ## The entries a script carries: entry key to the entry's JSON.
  result = newJObject()
  if script.len == 0: return
  let start = script.rfind("JSON.parse(") + "JSON.parse(".len
  let stop = script.rfind("))</script>")
  let text = parseJson(script[start ..< stop]).getStr
  for key, entry in parseJson(text):
    result[key] = parseJson(entry.getStr)

proc keyOf(op, question: string): string =
  answerEntryKey(op, $(%question))

proc onePassPage(rec: AnswerRecorder;
                 call: proc(q: string): PlatformFuture[string]): string =
  ## A page rendered in one synchronous pass, with nothing driving the event
  ## loop: the recorded call's answer held by `createServerValue` under a
  ## loading boundary.
  let recorded = rec.record("count", call)
  var html = ""
  createRoot proc(dispose: proc()) =
    defer: dispose()
    let v = createServerValue(proc(): string = "q", recorded)
    html = ssrLoading(proc(): string = "<b>" & v.read & "</b>",
                      proc(): string = "<i>loading</i>")
  html

suite "the answer recorder":
  test "an answer is passed through and recorded under its policy":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("load", svc.fetchOf, HydrationPolicy.hybrid)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", load)
      ctx.step(20)
      check av.ready
      check av.val == answerFor("a", 1)
      dispose()
    check svc.asks == @["a"]
    let entries = rec.answersScript().payloadOf
    check entries.len == 1
    check entries[keyOf("load", "a")] ==
      %*{"p": "h", "k": "a", "v": answerFor("a", 1)}

  test "each script sends only what changed since the previous one":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("load", svc.fetchOf)
    let q = createSignal("a")
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = q.val, load)
      ctx.step(20)
      check rec.answersScript().payloadOf.len == 1
      check rec.answersScript() == ""
      q.val = "b"
      ctx.step(20)
      let second = rec.answersScript().payloadOf
      check second.len == 1
      check second.hasKey(keyOf("load", "b"))
      check av.val == answerFor("b", 1)
      dispose()

  test "a client operation is never called on the server":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("inbox", svc.fetchOf, HydrationPolicy.client)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "me", load)
      ctx.step(50)
      check av.loading
      dispose()
    check svc.asks.len == 0
    check rec.answersScript().payloadOf[keyOf("inbox", "me")] ==
      %*{"p": "c", "k": "n"}

  when not defined(js):
    test "settled waits for every call, including one a settle hook asks":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let rec = newAnswerRecorder()
      let load = rec.record("load", svc.fetchOf)
      let next = createSignal(none(string))
      var done = false
      createRoot proc(dispose: proc()) =
        let first = createAsync(proc(): string = "a", load,
          onDone = proc(q: string; v: string) = next.val = some("b"))
        let second = createAsync(proc(): Option[string] = next.val,
          proc(q: Option[string]): PlatformFuture[string] = load(q.get))
        rec.settled().onComplete((proc() = done = true),
                                 (proc(m: string) = discard))
        ctx.step(12)
        check first.ready
        check second.loading
        check not done
        ctx.step(20)
        check second.ready
        check done
        dispose()
      check rec.answersScript().payloadOf.len == 2

  test "a failure is sent without its message unless the operation opts in":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["a"] = "connect to db at 10.0.0.7 refused"
    svc.failures["b"] = "no such user"
    let rec = newAnswerRecorder()
    let quiet = rec.record("quiet", svc.fetchOf)
    let told = rec.record("told", svc.fetchOf, replayFailures = true)
    createRoot proc(dispose: proc()) =
      let a = createAsync(proc(): string = "a", quiet)
      let b = createAsync(proc(): string = "b", told)
      ctx.step(20)
      check a.status == AsyncStatus.failed
      check b.error == "no such user"
      dispose()
    let script = rec.answersScript()
    check "10.0.0.7" notin script
    let entries = script.payloadOf
    check entries[keyOf("quiet", "a")] == %*{"p": "s", "k": "f"}
    check entries[keyOf("told", "b")] ==
      %*{"p": "s", "k": "f", "e": "no such user"}

  test "a stream's chunks and its end are recorded as they arrive":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10, chunkCount = 3)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf)
    createRoot proc(dispose: proc()) =
      let av = createAsyncStream(proc(): string = "f", feed)
      ctx.step(10)
      check av.val == @[chunkFor("f", 1)]
      check rec.answersScript().payloadOf[keyOf("feed", "f")] ==
        %*{"p": "s", "k": "s", "c": [chunkFor("f", 1)], "d": false}
      ctx.step(40)
      check av.done
      check rec.answersScript().payloadOf[keyOf("feed", "f")] ==
        %*{"p": "s", "k": "s",
           "c": [chunkFor("f", 1), chunkFor("f", 2), chunkFor("f", 3)],
           "d": true}
      dispose()

  test "a call in flight is sent as pending, and as absent by a final script":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("load", svc.fetchOf, HydrationPolicy.hybrid)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", load)
      check av.loading
      check rec.answersScript().payloadOf[keyOf("load", "a")] ==
        %*{"p": "h", "k": "p"}
      check rec.answersScript(final = true).payloadOf[keyOf("load", "a")] ==
        %*{"k": "x"}
      dispose()

  when not defined(js):
    test "an answer complete on return is sent as an answer in the same pass":
      let rec = newAnswerRecorder()
      let html = rec.onePassPage(proc(q: string): PlatformFuture[string] =
        newCompletedFuture("seven"))
      check html == "<b>seven</b>"
      check rec.answersScript().payloadOf[keyOf("count", "q")] ==
        %*{"p": "s", "k": "a", "v": "seven"}
      # Recorded once: the loop delivers nothing more for it.
      drainPlatformCallbacks()
      check rec.answersScript() == ""
      check rec.answersScript(final = true) == ""

    test "a failure complete on return is sent as a failure in the same pass":
      let rec = newAnswerRecorder()
      let load = rec.record("count",
        proc(q: string): PlatformFuture[string] =
          newFailedFuture[string]("no such count"),
        replayFailures = true)
      let future = load("q")
      check future.finished
      check future.failed
      check future.readError.msg == "no such count"
      check rec.answersScript().payloadOf[keyOf("count", "q")] ==
        %*{"p": "s", "k": "f", "e": "no such count"}
      drainPlatformCallbacks()
      check rec.answersScript(final = true) == ""

    test "a future pending on return stays pending until the loop answers it":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let rec = newAnswerRecorder()
      let html = rec.onePassPage(svc.fetchOf)
      check html == "<i>loading</i>"
      check rec.answersScript().payloadOf[keyOf("count", "q")] ==
        %*{"p": "s", "k": "p"}
      ctx.step(12)
      check rec.answersScript().payloadOf[keyOf("count", "q")] ==
        %*{"p": "s", "k": "a", "v": answerFor("q", 1)}
      check svc.asks == @["q"]
  else:
    test "on JS an answer complete on return is recorded when the loop delivers it":
      let rec = newAnswerRecorder()
      let html = rec.onePassPage(proc(q: string): PlatformFuture[string] =
        newCompletedFuture("seven"))
      check html == "<i>loading</i>"
      check rec.answersScript().payloadOf[keyOf("count", "q")] ==
        %*{"p": "s", "k": "p"}
      drainPlatformCallbacks()
      check rec.answersScript().payloadOf[keyOf("count", "q")] ==
        %*{"p": "s", "k": "a", "v": "seven"}

  test "the script is one element that nothing in it can end":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    const payload = "</script><script>globalThis.injected=1</script><!--  "
    let rec = newAnswerRecorder()
    let load = rec.record(payload,
      proc(q: string): PlatformFuture[string] = newCompletedFuture(payload),
      questionKey = proc(q: string): string = payload)
    let fail = rec.record("__proto__",
      proc(q: string): PlatformFuture[string] =
        newFailedFuture[string](payload),
      replayFailures = true)
    createRoot proc(dispose: proc()) =
      discard createAsync(proc(): string = "a", load)
      discard createAsync(proc(): string = "b", fail)
      ctx.step(20)
      dispose()
    let script = rec.answersScript(nonce = "n0")
    check script.startsWith("<script nonce=\"n0\">")
    check script.count("</script>") == 1
    check script.count("<script") == 1
    check "<!--" notin script
    check " " notin script
    check " " notin script
    check payload notin script
    let entries = script.payloadOf
    check entries[answerEntryKey(payload, payload)]["v"].getStr == payload
    check entries[answerEntryKey("__proto__", $(%"b"))]["e"].getStr == payload
    check rec.answersScript(nonce = "n0") == ""

  test "an operation's encode decides what is sent":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("load", svc.fetchOf,
      encode = proc(v: string): JsonNode = %v.len)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", load)
      ctx.step(20)
      check av.val == answerFor("a", 1)
      dispose()
    check rec.answersScript().payloadOf[keyOf("load", "a")] ==
      %*{"p": "s", "k": "a", "v": answerFor("a", 1).len}

  test "an answer that cannot be encoded is sent as absent, also after a refresh":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("load", svc.fetchOf,
      encode = proc(v: string): JsonNode =
        if v.endsWith("#2"): raise newException(ValueError, "too large")
        %v)
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", load)
      check rec.answersScript().payloadOf[keyOf("load", "a")] ==
        %*{"p": "s", "k": "p"}
      ctx.step(20)
      check rec.answersScript().payloadOf[keyOf("load", "a")] ==
        %*{"p": "s", "k": "a", "v": answerFor("a", 1)}
      av.refresh()
      ctx.step(20)
      check av.val == answerFor("a", 2)
      check rec.answersScript().payloadOf[keyOf("load", "a")] == %*{"k": "x"}
      dispose()

  test "a stream with a chunk that cannot be encoded is sent as absent":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10, chunkCount = 3)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf,
      encode = proc(c: string): JsonNode =
        if c == chunkFor("f", 2): raise newException(ValueError, "too large")
        %c)
    createRoot proc(dispose: proc()) =
      let av = createAsyncStream(proc(): string = "f", feed)
      ctx.step(10)
      check rec.answersScript().payloadOf[keyOf("feed", "f")] ==
        %*{"p": "s", "k": "s", "c": [chunkFor("f", 1)], "d": false}
      ctx.step(40)
      check av.done
      check av.val == @[chunkFor("f", 1), chunkFor("f", 2), chunkFor("f", 3)]
      check rec.answersScript().payloadOf[keyOf("feed", "f")] == %*{"k": "x"}
      dispose()

  test "a stream's failure is sent without its message unless the operation opts in":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10)
    svc.streamFailAfter["f"] = 1
    svc.streamFailAfter["g"] = 1
    let rec = newAnswerRecorder()
    let quiet = rec.recordStream("quiet", svc.streamOf)
    let told = rec.recordStream("told", svc.streamOf, replayFailures = true)
    createRoot proc(dispose: proc()) =
      discard createAsyncStream(proc(): string = "f", quiet)
      discard createAsyncStream(proc(): string = "g", told)
      ctx.step(30)
      dispose()
    let entries = rec.answersScript().payloadOf
    check entries[keyOf("quiet", "f")] == %*{"p": "s", "k": "f"}
    check entries[keyOf("told", "g")] ==
      %*{"p": "s", "k": "f", "e": "stream g broke off"}

  test "a stream cancelled before its first chunk is sent as absent":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf)
    createRoot proc(dispose: proc()) =
      discard createAsyncStream(proc(): string = "f", feed)
      check rec.answersScript().payloadOf[keyOf("feed", "f")] ==
        %*{"p": "s", "k": "p"}
      dispose()
    check svc.cancels == @["f"]
    check rec.answersScript().payloadOf[keyOf("feed", "f")] == %*{"k": "x"}

  test "a client stream operation is never started on the server":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf, HydrationPolicy.client)
    createRoot proc(dispose: proc()) =
      let av = createAsyncStream(proc(): string = "me", feed)
      ctx.step(50)
      check av.val.len == 0
      check not av.done
      dispose()
    check svc.asks.len == 0
    check rec.answersScript().payloadOf[keyOf("feed", "me")] ==
      %*{"p": "c", "k": "n"}

suite "the replay mark":
  test "an answer's key tells every pair of operation and question apart":
    check answerEntryKey("a:b", "c") != answerEntryKey("a", "b:c")
    check answerEntryKey("ab", "c") != answerEntryKey("a", "bc")
    check answerEntryKey("1:a", "") != answerEntryKey("1", ":a")
    check answerEntryKey("load", "q") == answerEntryKey("load", "q")

  test "a marked future is taken once, and only for that future":
    let marked = newDeferred[string]("marked").future
    let other = newDeferred[string]("other").future
    let box = ReplayedFuture[string](future: marked, value: "answer")
    markReplayed(box)
    check takeReplayed(marked) == box
    check takeReplayed(marked).isNil
    markReplayed(box)
    check takeReplayed(other).isNil
    check takeReplayed(marked).isNil
    markReplayed(box)
    clearReplayed()
    check takeReplayed(marked).isNil

  test "a marked stream is taken once, and only for that stream":
    let marked = newServiceStream[string](proc(e: StreamEmitter[string]) =
      e.finish())
    let other = newServiceStream[string](proc(e: StreamEmitter[string]) =
      e.finish())
    let box = ReplayedStream[string](stream: marked)
    markReplayed(box)
    check takeReplayedStream(marked) == box
    check takeReplayedStream(marked).isNil
    markReplayed(box)
    check takeReplayedStream(other).isNil
    check takeReplayedStream(marked).isNil
    markReplayed(box)
    check takeReplayed(newDeferred[string]("a future").future).isNil
    check takeReplayedStream(marked).isNil
