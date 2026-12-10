## Async answers handed from the server's render to the client's hydration
## (`isonim/ssr/answers` on the server, `isonim/web/answers` on the client,
## and the async value's synchronous take under `-d:isonimHydrateAnswers`):
##
## - a question the server answered is not asked again on the client: the
##   value is `ready` in the propagation that asks it, the loading boundary
##   adopts the server's content (the same nodes) and never builds its
##   fallback, `hydrate` counts no miss, the replay counts none, the settle
##   hook and the readiness mark run once; a View that reads `val` without a
##   boundary keeps the server's text;
## - `hybrid`: answered from the page, then asked again once, quietly, when
##   the replay closes; a value that has ended before is not;
## - `client`: not asked on the server (its boundary renders the fallback),
##   asked once on the client, with no miss;
## - a question the server did not send, or an entry that does not decode,
##   is asked of the service and counted as a miss, with no error out of
##   `hydrate`; after `close` every question goes to the service; a
##   ViewModel's own known answer comes first and the replay is not called;
## - a failure without its message is asked again on the client; with it
##   (`replayFailures`), the value fails with the server's message at once;
## - a finished stream (also with a fold) is replayed while subscribed, with
##   no call; an unfinished one shows its chunks so far and is asked again
##   when the replay closes, the client's first chunk replacing them;
## - the data in the page is inert: a payload of script terminators runs
##   nothing and comes back unchanged, and `_$HY.r` keeps its prototype;
## - a pending entry that arrives without an answer falls back to the
##   service as a direct call does: a service that raises, or returns nil,
##   fails the value with its message (futures and streams), nothing
##   escapes the `DOMContentLoaded` listener, and inside an answers script
##   the entries after the failing one are still stored and taken;
## - a value first answered from a pending entry that is not hybrid, then
##   from a hybrid answer in the same window, is refreshed at close.
##
## JS backend, under Node, built with `-d:isonimHydrateAnswers`.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Two
## stand-ins. (1) The recording service (`helpers/async_recording_service`),
## one for the server and one for the client: futures that answer at the
## next drain of platform callbacks (driven by `FakeAsyncContext`), and the
## record of every question asked, which is what "not asked again" asserts.
## (2) The DOM shim (`helpers/ssr_dom_shim`; Node has no DOM): the server's
## markup parsed into a tree and its inline scripts run, as a browser would,
## which is all `hydrate`, the web renderer and the replay read. The server
## renderer, the recorder, the replay, `hydrate`, the web renderer, the
## loading boundary, the async values and the reactive core are the real
## ones.

when not defined(js):
  {.error: "test_answer_handoff runs on the JS backend".}
when not defined(isonimHydrateAnswers):
  {.error: "build this test with -d:isonimHydrateAnswers".}

import helpers/ssr_dom_shim

import std/[json, jsffi, options, sequtils, strutils, tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[signals, owner, computation, graph]
import isonim/services/[async_value, readiness]
import isonim/ssr/[renderer, markers, escape, loading, answers]
import isonim/dsl/ui
import isonim/rxcore
import isonim/web/[dom_api, web_renderer, hydration]
import isonim/web/loading as webLoading
import isonim/web/answers as webAnswers

import helpers/async_recording_service

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc streamOf(svc: RecordingService): proc(q: string): ServiceStream[string] =
  result = proc(q: string): ServiceStream[string] = svc.stream(q)

proc serverPage(av: AsyncValue[string]): string =
  ## A boundary between keyed siblings; the body reads the value as a View.
  let body = proc(): string =
    ui:
      span: text av.read
  let fallback = proc(): string =
    ui:
      span: text "loading"
  renderToString(proc(): string =
    ui:
      section:
        tdiv:
          raw ssrLoading(body, fallback)
        p: text "after")

proc clientPage(r: WebRenderer; av: AsyncValue[string];
                fallbacks: ref int): Element =
  ## The client's build of `serverPage`, element for element; counts the
  ## fallbacks it builds.
  let body = proc(): Element =
    ui(r):
      span: text av.read
  let fallback = proc(): Element =
    inc fallbacks[]
    ui(r):
      span: text "loading"
  var host: Element
  ui(r):
    section:
      tdiv(ref = host):
        block:
          webLoading.Loading(r, host, body, fallback)
      p: text "after"

proc hydratePage(container: Element; build: proc(r: WebRenderer): Element): proc() =
  let r = WebRenderer()
  var stop: proc()
  createRoot proc(d: proc()) =
    stop = d
    hydrate(proc(): Node = Node(build(r)), container)
  stop

proc loadPage(html: string): Element =
  ## The page as the browser has it before the client runs: parsed, with
  ## its scripts (the answers) run.
  startHydration()
  result = document.createElement("div")
  discard loadHtml(result, html)

type ServerSide = object
  html: string
  svc: RecordingService

proc renderServer(ctx: FakeAsyncContext; op = "load"; question = "a";
                  policy = HydrationPolicy.server;
                  failure = ""; replayFailures = false): ServerSide =
  ## The server's page for `question`, its answers sent after it.
  result.svc = newRecordingService()
  if failure.len > 0: result.svc.failures[question] = failure
  let rec = newAnswerRecorder()
  let load = rec.record(op, result.svc.fetchOf, policy,
                        replayFailures = replayFailures)
  var html = ""
  createRoot proc(dispose: proc()) =
    let av = createAsync(proc(): string = question, load)
    ctx.step(20)
    try:
      html = serverPage(av)
    except AsyncValueError:
      html = "<section data-hk=\"1\"><div data-hk=\"2\"></div>" &
        "<p data-hk=\"4\">after</p></section>"
    dispose()
  # The bootstrap that `generateHydrationScript` writes before the answers
  # is what `startHydration` sets up here (`loadPage`).
  result.html = html & rec.answersScript()

suite "handing answers over: futures":
  test "a question the server answered is not asked again on the client":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx)
    check server.svc.asks == @["a"]
    let container = loadPage(server.html)
    let section = container.Node.firstChild
    let tdivNode = section.child(0)
    let serverContent = tdivNode.firstChild
    check $Node(serverContent).textContent == answerFor("a", 1)

    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    let marks = newReadinessMarks()
    marks.beginLoad()
    var dones = 0
    let fallbacks = new int
    var stop: proc()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           rp.replay("load", clientSvc.fetchOf),
                           marks = marks, element = "item",
                           onDone = proc(q: string; v: string) = inc dones)
      check av.ready
      check av.done
      check not av.local
      check not av.provisional
      check av.val == answerFor("a", 1)
      let statuses = new seq[AsyncStatus]
      createEffect proc() = statuses[].add av.status
      stop = hydratePage(container, proc(r: WebRenderer): Element =
        clientPage(r, av, fallbacks))
      rp.close()
      ctx.step(20)
      check statuses[] == @[AsyncStatus.ready]
      check fallbacks[] == 0
      check tdivNode.firstChild == serverContent
      check ($Node(container).textContent).startsWith(answerFor("a", 1) & "after")
      check hydrationMismatches() == 0
      check rp.misses == 0
      check dones == 1
      check marks.has("item")
      stop()
      dispose()
    check clientSvc.asks.len == 0

  test "a View that reads val without a boundary keeps the server's text":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    let load = rec.record("load", svc.fetchOf)
    var html = ""
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", load)
      ctx.step(20)
      html = renderToString(proc(): string =
        ui:
          p: text av.val)
      dispose()
    let container = loadPage(html & rec.answersScript())
    let rp = openAnswerReplay()
    let clientSvc = newRecordingService()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           rp.replay("load", clientSvc.fetchOf))
      let shown = new seq[string]
      createEffect proc() = shown[].add av.val
      let stop = hydratePage(container, proc(r: WebRenderer): Element =
        ui(r):
          p: text av.val)
      rp.close()
      check shown[] == @[answerFor("a", 1)]
      check $Node(container.Node.firstChild).textContent == answerFor("a", 1)
      check hydrationMismatches() == 0
      stop()
      dispose()
    check clientSvc.asks.len == 0

  test "hybrid: answered from the page, then asked again once, quietly":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx, policy = HydrationPolicy.hybrid)
    let container = loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    var dones = 0
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           rp.replay("load", clientSvc.fetchOf),
                           onDone = proc(q: string; v: string) = inc dones)
      let ended = createAsync(proc(): string = "a",
                              rp.replay("load", clientSvc.fetchOf))
      async_value.dispose(ended)
      let statuses = new seq[AsyncStatus]
      createEffect proc() = statuses[].add av.status
      let fallbacks = new int
      let stop = hydratePage(container, proc(r: WebRenderer): Element =
        clientPage(r, av, fallbacks))
      check clientSvc.asks.len == 0
      rp.close()
      check clientSvc.asks == @["a"]
      check av.ready
      check av.inFlight
      check av.val == answerFor("a", 1)       # the server's (same text)
      ctx.step(20)
      check av.val == answerFor("a", 1)
      check not av.inFlight
      check dones == 2
      check statuses[].allIt(it == AsyncStatus.ready)
      check fallbacks[] == 0
      stop()
      dispose()
    check clientSvc.asks == @["a"]

  test "client: not asked on the server, asked once on the client, no miss":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx, policy = HydrationPolicy.client)
    check server.svc.asks.len == 0
    check "<span data-hk=\"3f1\">loading</span>" in server.html
    let container = loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           rp.replay("load", clientSvc.fetchOf))
      check av.loading
      let fallbacks = new int
      let stop = hydratePage(container, proc(r: WebRenderer): Element =
        clientPage(r, av, fallbacks))
      rp.close()
      check clientSvc.asks == @["a"]
      check rp.misses == 0
      check hydrationMismatches() == 0
      ctx.step(20)
      check av.ready
      stop()
      dispose()

  test "a question the server did not send is asked and counted as a miss":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx)
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let other = createAsync(proc(): string = "b",
                              rp.replay("load", clientSvc.fetchOf))
      let renamed = createAsync(proc(): string = "a",
                                rp.replay("other", clientSvc.fetchOf))
      check other.loading
      check renamed.loading
      check rp.misses == 2
      check clientSvc.asks == @["b", "a"]
      rp.close()
      dispose()

  test "an entry that does not decode is a miss, not an error":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx)
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        rp.replay("load", clientSvc.fetchOf,
                  decode = proc(j: JsonNode): string =
                    raise newException(ValueError, "not mine")))
      check av.loading
      check rp.misses == 1
      check clientSvc.asks == @["a"]
      rp.close()
      dispose()

  test "after close every question goes to the service":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx)
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    let q = createSignal("a")
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = q.val,
                           rp.replay("load", clientSvc.fetchOf))
      check av.ready
      rp.close()
      av.refresh()
      check clientSvc.asks == @["a"]
      q.val = "b"
      check clientSvc.asks == @["a", "b"]
      dispose()

  test "a known answer comes first and the replay is not called":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx)
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    let replayed = rp.replay("load", clientSvc.fetchOf)
    var replayCalls = 0
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        proc(q: string): PlatformFuture[string] =
          inc replayCalls
          replayed(q),
        known = proc(q: string): Option[string] = some("mine"))
      check av.val == "mine"
      check replayCalls == 0
      rp.close()
      dispose()

  test "a failure without its message is asked again on the client":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx, failure = "db at 10.0.0.7 refused")
    check "10.0.0.7" notin server.html
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           rp.replay("load", clientSvc.fetchOf))
      check av.loading
      check clientSvc.asks == @["a"]
      check rp.misses == 0
      rp.close()
      dispose()

  test "a failure with its message fails on the client at once":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx, failure = "no such page",
                              replayFailures = true)
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    var outcomes: seq[OutcomeKind]
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        rp.replay("load", clientSvc.fetchOf),
        onSettled = proc(q: string; o: Outcome[string]) = outcomes.add o.kind)
      check av.status == AsyncStatus.failed
      check av.error == "no such page"
      check outcomes == @[OutcomeKind.failed]
      var raised = ""
      try:
        discard av.read
      except AsyncValueError as e:
        raised = e.msg
      check raised == "no such page"
      check clientSvc.asks.len == 0
      rp.close()
      dispose()

suite "handing answers over: streams":
  test "a finished stream is replayed while subscribed, with no call":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10, chunkCount = 3)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf)
    createRoot proc(dispose: proc()) =
      discard createAsyncStream(proc(): string = "f", feed)
      ctx.step(50)
      dispose()
    discard loadPage(rec.answersScript())
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let chunks = createAsyncStream(proc(): string = "f",
                                     rp.replayStream("feed", clientSvc.streamOf))
      let folded = createAsyncStream(proc(): string = "f",
        rp.replayStream("feed", clientSvc.streamOf),
        init = proc(q: string): string = "",
        fold = proc(acc: var string; chunk: string) = acc.add chunk & ";")
      check chunks.ready
      check chunks.done
      check chunks.val == @[chunkFor("f", 1), chunkFor("f", 2), chunkFor("f", 3)]
      check folded.done
      check folded.val == chunkFor("f", 1) & ";" & chunkFor("f", 2) & ";" &
        chunkFor("f", 3) & ";"
      rp.close()
      check clientSvc.asks.len == 0
      dispose()

  test "an unfinished stream shows its chunks, then is asked again at close":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10, chunkCount = 3)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf)
    var script = ""
    createRoot proc(dispose: proc()) =
      discard createAsyncStream(proc(): string = "f", feed)
      ctx.step(10)
      script = rec.answersScript()
      dispose()
    discard loadPage(script)
    let clientSvc = newRecordingService(intervalMs = 10, chunkCount = 2)
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsyncStream(proc(): string = "f",
                                 rp.replayStream("feed", clientSvc.streamOf))
      check av.ready
      check not av.done
      check av.val == @[chunkFor("f", 1)]
      check clientSvc.asks.len == 0
      rp.close()
      check clientSvc.asks == @["f"]
      check av.val == @[chunkFor("f", 1)]
      ctx.step(10)
      check av.val == @[chunkFor("f", 1)]   # the client's first chunk replaced it
      ctx.step(20)
      check av.done
      check av.val == @[chunkFor("f", 1), chunkFor("f", 2)]
      dispose()

suite "handing answers over: the data is inert":
  test "a payload of script terminators runs nothing and comes back unchanged":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    const payload = "</script><script>globalThis.injected=1</script><!--  "
    let rec = newAnswerRecorder()
    let load = rec.record("load",
      proc(q: string): PlatformFuture[string] = newCompletedFuture(payload),
      questionKey = proc(q: string): string = payload)
    createRoot proc(dispose: proc()) =
      discard createAsync(proc(): string = "a", load)
      ctx.step(5)
      dispose()
    let page = generateHydrationScript() & rec.answersScript(nonce = "n0")
    var ran = 0
    startHydration()
    let container = document.createElement("div")
    ran = loadHtml(container, page.split("<!--xs-->", 1)[1])
    check ran == 1
    var injected, protoKept: bool
    {.emit: [injected, " = globalThis.injected !== undefined;"].}
    {.emit: [protoKept, " = Object.getPrototypeOf(globalThis._$HY.r) === Object.prototype;"].}
    check not injected
    check protoKept
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
        rp.replay("load",
          proc(q: string): PlatformFuture[string] = newCompletedFuture("client"),
          questionKey = proc(q: string): string = payload))
      check av.val == payload
      check rp.misses == 0
      rp.close()
      dispose()

from isonim/services/replayed import answerEntryKey

suite "handing answers over: misses and the end of the window":
  proc warnCount(): int {.importjs: "(globalThis.__isonimWarns || 0)".}
  proc countWarns() {.importjs: """(function() {
    globalThis.__isonimWarns = 0;
    globalThis.__isonimRealWarn = console.warn;
    console.warn = function() { globalThis.__isonimWarns++; };
  })()""".}
  proc restoreWarn() {.importjs: "(console.warn = globalThis.__isonimRealWarn)".}

  test "an entry that is not a JSON object is a miss, not an error":
    startHydration()
    {.emit: ["globalThis._$HY.r.$a = {}; globalThis._$HY.r.$a[",
             cstring(answerEntryKey("load", $(%"a"))), "] = '42';"].}
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a",
                           rp.replay("load", clientSvc.fetchOf))
      check av.loading
      check rp.misses == 1
      check clientSvc.asks == @["a"]
      rp.close()
      dispose()

  test "stream chunks that do not decode are a miss, and the stream is asked":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService(intervalMs = 10, chunkCount = 2)
    let rec = newAnswerRecorder()
    let feed = rec.recordStream("feed", svc.streamOf)
    createRoot proc(dispose: proc()) =
      discard createAsyncStream(proc(): string = "f", feed)
      ctx.step(50)
      dispose()
    discard loadPage(rec.answersScript())
    let clientSvc = newRecordingService(intervalMs = 10, chunkCount = 2)
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsyncStream(proc(): string = "f",
        rp.replayStream("feed", clientSvc.streamOf,
                        decode = proc(j: JsonNode): string =
                          raise newException(ValueError, "not mine")))
      check not av.done
      check rp.misses == 1
      check clientSvc.asks == @["f"]
      rp.close()
      dispose()

  test "a second close does nothing: the misses are reported once":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let server = renderServer(ctx)
    discard loadPage(server.html)
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    countWarns()
    try:
      createRoot proc(dispose: proc()) =
        discard createAsync(proc(): string = "b",
                            rp.replay("load", clientSvc.fetchOf))
        check rp.misses == 1
        rp.close()
        rp.close()
        dispose()
      check warnCount() == 1
    finally:
      restoreWarn()

# --- A pending entry's fallback, and the refresh of a later hybrid answer ---
#
# A pending answer settles on a promise, whose callback a synchronous test
# cannot wait for, so these run as asynchronous scenarios after the suites
# above (`stepAsync` lets the promise callbacks run between steps of the
# fake clock). Each scenario reports [OK] or [FAILED] with its checks.

import isonim/services/[deferred, replayed]

type Scenario = ref object
  name: string
  failures: seq[string]

proc expect(s: Scenario; ok: bool; what: string) =
  if not ok: s.failures.add what

proc report(s: Scenario): bool =
  if s.failures.len == 0:
    echo "  [OK] ", s.name
  else:
    echo "  [FAILED] ", s.name
    for f in s.failures: echo "    Check failed: ", f
  s.failures.len == 0

proc neverAnswers(q: string): PlatformFuture[string] =
  newDeferred[string]("never").future

proc pendingPage(ctx: FakeAsyncContext): Element =
  ## A page whose server sent the answer to "a" as pending (its call never
  ## settled), loaded while the document is still being parsed.
  let rec = newAnswerRecorder()
  let load = rec.record("load", neverAnswers)
  var script = ""
  createRoot proc(dispose: proc()) =
    discard createAsync(proc(): string = "a", load)
    script = rec.answersScript()
    dispose()
  setDocumentLoading(true)
  result = loadPage(script)

proc raising(q: string): PlatformFuture[string] =
  raise newException(IOError, "service raised")

proc returnsNil(q: string): PlatformFuture[string] = nil

proc raisingStream(q: string): ServiceStream[string] =
  raise newException(IOError, "service raised")

proc nilStream(q: string): ServiceStream[string] = nil

proc fallbackFails(s: Scenario; call: proc(q: string): PlatformFuture[string];
                   message: string) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  discard pendingPage(ctx)
  let rp = openAnswerReplay()
  var stop: proc()
  var av: AsyncValue[string]
  createRoot proc(dispose: proc()) =
    stop = dispose
    av = createAsync(proc(): string = "a", rp.replay("load", call))
  s.expect(av.loading, "the value waits for the server's entry")
  rp.close()
  fireDocument("DOMContentLoaded")
  setDocumentLoading(false)
  let errors = takePageErrors()
  s.expect(errors.len == 0, "nothing escaped the listener: " & $errors)
  await ctx.stepAsync(2)
  s.expect(av.status == AsyncStatus.failed, "the value failed: " & $av.status)
  s.expect(av.error == message, "with the service's message: " & av.error)
  stop()

proc streamFallbackFails(s: Scenario; call: proc(q: string): ServiceStream[string];
                         message: string) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  discard pendingPage(ctx)
  let rp = openAnswerReplay()
  var stop: proc()
  var av: AsyncValue[seq[string]]
  createRoot proc(dispose: proc()) =
    stop = dispose
    av = createAsyncStream(proc(): string = "a", rp.replayStream("load", call))
  s.expect(av.loading, "the value waits for the server's entry")
  rp.close()
  fireDocument("DOMContentLoaded")
  setDocumentLoading(false)
  let errors = takePageErrors()
  s.expect(errors.len == 0, "nothing escaped the listener: " & $errors)
  await ctx.stepAsync(2)
  s.expect(av.status == AsyncStatus.failed, "the value failed: " & $av.status)
  s.expect(av.error == message, "with the service's message: " & av.error)
  stop()

proc laterEntriesStored(s: Scenario) {.async.} =
  # The fallback runs inside the answers script that brings its entry: a
  # service that raises there must not stop the script from storing, and
  # waking, the entries after it.
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let svc = newRecordingService()
  svc.failures["a"] = "the server's own failure"
  let rec = newAnswerRecorder()
  let load = rec.record("load", proc(q: string): PlatformFuture[string] = svc.fetch(q))
  var shell, last = ""
  createRoot proc(dispose: proc()) =
    discard createAsync(proc(): string = "a", load)
    discard createAsync(proc(): string = "b", load)
    shell = rec.answersScript()
    ctx.step(1)
    last = rec.answersScript()
    dispose()
  setDocumentLoading(true)
  let container = loadPage(shell)
  let clientSvc = newRecordingService()
  let rp = openAnswerReplay()
  let client = proc(q: string): PlatformFuture[string] =
    if q == "a": raise newException(IOError, "service raised")
    clientSvc.fetch(q)
  var stop: proc()
  var a, b: AsyncValue[string]
  createRoot proc(dispose: proc()) =
    stop = dispose
    a = createAsync(proc(): string = "a", rp.replay("load", client))
    b = createAsync(proc(): string = "b", rp.replay("load", client))
  s.expect(a.loading and b.loading, "both wait for the server's entries")
  rp.close()
  discard loadHtml(container, last)
  let errors = takePageErrors()
  s.expect(errors.len == 0, "the answers script ran to its end: " & $errors)
  var bStored: bool
  {.emit: [bStored, " = Object.prototype.hasOwnProperty.call(globalThis._$HY.r.$a, ", cstring(answerEntryKey("load", $(%"b"))), ") && JSON.parse(globalThis._$HY.r.$a[", cstring(answerEntryKey("load", $(%"b"))), "]).k === 'a';"].}
  s.expect(bStored, "the entry after the failing one was stored")
  setDocumentLoading(false)
  await ctx.stepAsync(2)
  s.expect(a.status == AsyncStatus.failed and a.error == "service raised",
           "the failing fallback failed its value: " & $a.status & " " & a.error)
  s.expect(b.ready and b.val == answerFor("b", 1),
           "the next value took the server's answer: " & $b.status & " " & b.val)
  s.expect(clientSvc.asks.len == 0, "no client call for b: " & $clientSvc.asks)
  stop()

proc laterHybridRefreshes(s: Scenario) {.async.} =
  # A value first answered from a pending entry that is not hybrid, then,
  # still in the window, from a hybrid answer: it is refreshed at close.
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let svc = newRecordingService()
  let rec = newAnswerRecorder()
  let pendingLoad = rec.record("load", neverAnswers)
  let hybridLoad = rec.record("load",
    proc(q: string): PlatformFuture[string] = svc.fetch(q), HydrationPolicy.hybrid)
  var script = ""
  createRoot proc(dispose: proc()) =
    discard createAsync(proc(): string = "a", pendingLoad)
    discard createAsync(proc(): string = "b", hybridLoad)
    ctx.step(1)
    script = rec.answersScript()
    dispose()
  setDocumentLoading(true)
  discard loadPage(script)
  let clientSvc = newRecordingService()
  let rp = openAnswerReplay()
  let q = createSignal("a")
  var stop: proc()
  var av: AsyncValue[string]
  createRoot proc(dispose: proc()) =
    stop = dispose
    av = createAsync(proc(): string = q.val, rp.replay("load", clientSvc.fetchOf))
  s.expect(av.loading, "a waits for its pending entry")
  q.val = "b"
  s.expect(av.ready and av.val == answerFor("b", 1), "b answered from the page: " & av.val)
  s.expect(clientSvc.asks.len == 0, "nothing asked before close")
  rp.close()
  s.expect(clientSvc.asks == @["b"], "b refreshed once at close: " & $clientSvc.asks)
  setDocumentLoading(false)
  await ctx.stepAsync(2)
  stop()

proc pendingHybridAfterClose(s: Scenario) {.async.} =
  # A hybrid answer that was pending when the page was sent, and arrives
  # after the replay has closed: it is asked again as soon as it is shown.
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let svc = newRecordingService()
  let rec = newAnswerRecorder()
  let load = rec.record("load",
    proc(q: string): PlatformFuture[string] = svc.fetch(q), HydrationPolicy.hybrid)
  var shell, last = ""
  createRoot proc(dispose: proc()) =
    discard createAsync(proc(): string = "a", load)
    shell = rec.answersScript()
    ctx.step(1)
    last = rec.answersScript()
    dispose()
  setDocumentLoading(true)
  let container = loadPage(shell)
  let clientSvc = newRecordingService()
  let rp = openAnswerReplay()
  var stop: proc()
  var av: AsyncValue[string]
  createRoot proc(dispose: proc()) =
    stop = dispose
    av = createAsync(proc(): string = "a", rp.replay("load", clientSvc.fetchOf))
  s.expect(av.loading, "a waits for its pending entry")
  rp.close()
  s.expect(clientSvc.asks.len == 0, "nothing asked at close: " & $clientSvc.asks)
  discard loadHtml(container, last)
  setDocumentLoading(false)
  await ctx.stepAsync(2)
  s.expect(clientSvc.asks == @["a"], "a refreshed once it was shown: " & $clientSvc.asks)
  stop()

{.emit: "process.exitCode = 1;".}

proc main() {.async.} =
  var ok = true
  proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
    let s = Scenario(name: name)
    await body(s)
    if not s.report(): ok = false
  await run("a pending answer's fallback that raises fails the value with its message",
    proc(s: Scenario): Future[void] = fallbackFails(s, raising, "service raised"))
  await run("a pending answer's fallback that returns nil fails the value",
    proc(s: Scenario): Future[void] =
      fallbackFails(s, returnsNil, "the service returned no future"))
  await run("a pending stream's fallback that raises fails the value with its message",
    proc(s: Scenario): Future[void] =
      streamFallbackFails(s, raisingStream, "service raised"))
  await run("a pending stream's fallback that returns nil fails the value",
    proc(s: Scenario): Future[void] =
      streamFallbackFails(s, nilStream, "the service returned no stream"))
  await run("a fallback that raises inside the answers script leaves the later entries stored",
    proc(s: Scenario): Future[void] = laterEntriesStored(s))
  await run("a later hybrid answer in the window is refreshed after a pending one",
    proc(s: Scenario): Future[void] = laterHybridRefreshes(s))
  await run("a pending hybrid answer shown after close is refreshed at once",
    proc(s: Scenario): Future[void] = pendingHybridAfterClose(s))
  if ok:
    {.emit: "process.exitCode = 0;".}

discard main()
