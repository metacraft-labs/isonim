## A loading boundary in a streamed page (`streamLoading` and `finishStream`
## in `isonim/ssr/streaming`), on the server and through hydration:
##
## - a body that waits at the shell: the shell holds the fallback, keyed
##   `<n>f1`, between markers, the elements after it keep their keys, the
##   shell carries the swap function and the answers (pending); when the
##   value answers on the server, one chunk carries the answers script, then
##   a `<template>` whose content has the keys `<n>c1...`, then the swap;
##   the content is sent once and the boundary ends;
## - a body that does not wait renders its content in the shell exactly as
##   `ssrLoading` does, and nothing is streamed;
## - `finishStream` ends a waiting boundary and sends the pending answers as
##   absent; a failure after the shell sends no markup, while one during the
##   shell propagates; every script carries the nonce; a page whose only
##   boundaries are streamed loading ones carries `$dl` and not `$df`;
## - a shell that shows an answer complete when its call returned
##   (`createServerValue`) sends that answer as an answer in the shell's
##   answers script, and never again;
## - on JS, hydrating after the swap adopts the content with no miss and no
##   client call; hydrating before the chunk keeps the client's nodes (the
##   swap leaves them alone and removes its template) and the content shows
##   from the answer the chunk delivers, with no client call, also for a
##   boundary at the top of the page, whose placeholder hydration leaves in
##   place; a pending
##   answer that arrives absent, or that the document finishes loading
##   without, is asked of the client's service.
##
## The server half runs on the C backend (ORC, ARC, refc); both halves run
## on JS, the JS one built with `-d:isonimHydrateAnswers`.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Two
## stand-ins. (1) The recording service (`helpers/async_recording_service`):
## futures settled by timers on the nim-everywhere clock (on JS, at the next
## drain), driven by `FakeAsyncContext`, so a test chooses when the server's
## answer arrives relative to the shell and to hydration, and the record of
## every question asked ("no client call"). (2) On JS, the DOM shim
## (`helpers/ssr_dom_shim`; Node has no DOM): the streamed chunks parsed and
## their inline scripts run, as a browser would, with templates,
## `getElementById` and `DOMContentLoaded`. The streaming renderer, the
## recorder, the replay, `hydrate`, the web renderer, the loading boundary,
## the async values and the reactive core are the real ones.

when defined(js):
  when not defined(isonimHydrateAnswers):
    {.error: "build this test with -d:isonimHydrateAnswers on JS".}
  import helpers/ssr_dom_shim

import std/[options, strutils, tables]

import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[signals, owner, computation, graph]
import isonim/services/[async_value, deferred]
import isonim/ssr/[renderer, markers, escape, loading, answers, streaming]
import isonim/dsl/ui

import helpers/async_recording_service

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc boundaryBody(av: AsyncValue[string]; cleaned: ref int = nil): proc(): string =
  result = proc(): string =
    if cleaned != nil:
      onCleanup(proc() = inc cleaned[])
    ui:
      span: text av.read

proc boundaryFallback(): string =
  ui:
    span: text "loading"

proc streamPage(av: AsyncValue[string]; options: StreamOptions;
                cleaned: ref int = nil): StreamResult =
  renderToStream(proc(sc: StreamContext): string =
    ui:
      section:
        tdiv:
          raw sc.streamLoading(boundaryBody(av, cleaned), boundaryFallback)
        p: text "after"
  , options)

proc entriesOf(chunk: string): seq[string] =
  ## The answers scripts' entry texts in `chunk`, in order (a rough read for
  ## the assertions: each script's payload, parsed).
  var at = 0
  while true:
    let start = chunk.find("JSON.parse(", at)
    if start < 0: break
    let stop = chunk.find("))</script>", start)
    let text = parseJson(chunk[start + "JSON.parse(".len ..< stop]).getStr
    for _, entry in parseJson(text): result.add entry.getStr
    at = stop

when not defined(js):
  import std/unittest
  import isonim/server/server_value

  suite "streamLoading on the server":
    test "a body that waits: the fallback with the shell, the content once, later":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let rec = newAnswerRecorder()
      var allDone = false
      let cleaned = new int
      createRoot proc(dispose: proc()) =
        let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
        let sr = streamPage(av, StreamOptions(answers: rec,
          onCompleteAll: proc() = allDone = true), cleaned)
        let shell = sr.ctx.chunks[0]
        check "<span data-hk=\"3f1\">loading</span>" in shell
        check "<p data-hk=\"4\">after</p>" in shell
        check "<!--!$S:1-->" in shell
        check "<!--pl-S:1-end-->" in shell
        check "function $dl(" in shell
        check "\"k\":\"p\"" in shell.entriesOf.join(" ")
        check sr.ctx.chunks.len == 1
        check not allDone
        ctx.step(12)
        check sr.ctx.chunks.len == 2
        let chunk = sr.ctx.chunks[1]
        let answersAt = chunk.find("JSON.parse(")
        let templateAt = chunk.find("<template id=\"S:1\">")
        let swapAt = chunk.find("$dl(\"S:1\")")
        check answersAt >= 0
        check answersAt < templateAt
        check templateAt < swapAt
        check "<span data-hk=\"3c1\">" & answerFor("a", 1) & "</span>" in chunk
        check "\"k\":\"a\"" in chunk.entriesOf.join(" ")
        check allDone
        ctx.step(2)
        check cleaned[] >= 1
        av.refresh(pending = true)
        ctx.step(20)
        check sr.ctx.chunks.len == 2
        dispose()

    test "a body that does not wait renders as ssrLoading does, and streams nothing":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      var allDone = false
      createRoot proc(dispose: proc()) =
        let av = createAsync(proc(): string = "a", svc.fetchOf,
                             known = proc(q: string): Option[string] = some("Hi"))
        let sr = streamPage(av, StreamOptions(
          onCompleteAll: proc() = allDone = true))
        let expected = renderToString(proc(): string =
          ui:
            section:
              tdiv:
                raw ssrLoading(boundaryBody(av), boundaryFallback)
              p: text "after")
        check sr.ctx.chunks[0] == expected
        check allDone
        ctx.step(20)
        check sr.ctx.chunks.len == 1
        dispose()

    test "finishStream ends a waiting boundary and sends pending answers as absent":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService(latencyMs = 100)
      let rec = newAnswerRecorder()
      var allDone = false
      createRoot proc(dispose: proc()) =
        let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
        let sr = streamPage(av, StreamOptions(answers: rec,
          onCompleteAll: proc() = allDone = true))
        sr.ctx.finishStream()
        check allDone
        check sr.ctx.chunks.len == 2
        check sr.ctx.chunks[1].entriesOf == @["{\"k\":\"x\"}"]
        ctx.step(200)
        check sr.ctx.chunks.len == 2
        dispose()

    test "a shell showing an answer complete on return sends it once, as an answer":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let rec = newAnswerRecorder()
      var calls = 0
      let load = rec.record("load", proc(q: string): PlatformFuture[string] =
        inc calls
        newCompletedFuture("seven"))
      createRoot proc(dispose: proc()) =
        let av = createServerValue(proc(): string = "a", load)
        let sr = streamPage(av, StreamOptions(answers: rec))
        let shell = sr.ctx.chunks[0]
        check ">seven</span>" in shell
        check ">loading</span>" notin shell
        check sr.ctx.chunks.len == 1
        check shell.entriesOf == @["{\"p\":\"s\",\"k\":\"a\",\"v\":\"seven\"}"]
        ctx.step(20)
        sr.ctx.finishStream()
        check sr.getFullOutput().entriesOf.len == 1
        check calls == 1
        dispose()

    test "a failure after the shell sends no markup":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      svc.failures["a"] = "no such page"
      let rec = newAnswerRecorder()
      createRoot proc(dispose: proc()) =
        let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
        let sr = streamPage(av, StreamOptions(answers: rec))
        ctx.step(20)
        check av.status == AsyncStatus.failed
        check sr.ctx.chunks.len == 1
        check "no such page" notin sr.getFullOutput()
        dispose()

    test "every script of a streamed page carries the nonce":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let rec = newAnswerRecorder()
      createRoot proc(dispose: proc()) =
        let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
        let sr = streamPage(av, StreamOptions(answers: rec, nonce: "n1"))
        ctx.step(20)
        sr.ctx.finishStream()
        let all = sr.getFullOutput()
        check all.count("<script") >= 4
        check all.count("<script") == all.count("<script nonce=\"n1\">")
        dispose()

    test "a page whose only boundaries are streamed loading ones carries $dl, not $df":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      createRoot proc(dispose: proc()) =
        let av = createAsync(proc(): string = "a", svc.fetchOf)
        let sr = streamPage(av, StreamOptions())
        let shell = sr.ctx.chunks[0]
        check "function $dl(" in shell
        check "function $df(" notin shell
        ctx.step(20)
        sr.ctx.finishStream()
        dispose()

    test "a failure in the body's effects while the shell is rendered propagates":
      # As in `ssrLoading`, a failure is the page's error, not a wait: it is
      # not swallowed by the boundary during the shell.
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      var failure = ""
      createRoot proc(dispose: proc()) =
        let av = createServerValue(proc(): string = "a",
          proc(q: string): PlatformFuture[string] =
            newFailedFuture[string]("no such page"))
        try:
          discard renderToStream(proc(sc: StreamContext): string =
            sc.streamLoading(proc(): string =
              createEffect(proc() = discard av.read)
              "<b>shown</b>", boundaryFallback)
          , StreamOptions())
        except CatchableError as e:
          failure = e.msg
        dispose()
      check failure == "no such page"

else:
  import std/jsffi
  import isonim/rxcore
  import isonim/web/[dom_api, web_renderer, hydration]
  import isonim/web/loading as webLoading
  import isonim/web/answers as webAnswers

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

  proc clientPage(r: WebRenderer; av: AsyncValue[string]): Element =
    let body = proc(): Element =
      ui(r):
        span: text av.read
    let fallback = proc(): Element =
      ui(r):
        span: text "loading"
    var host: Element
    ui(r):
      section:
        tdiv(ref = host):
          block:
            webLoading.Loading(r, host, body, fallback)
        p: text "after"

  proc hydratePage(container: Element; av: AsyncValue[string]): proc() =
    let r = WebRenderer()
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      hydrate(proc(): Node = Node(clientPage(r, av)), container)
    stop

  proc textOf(n: Node): string = $n.textContent

  proc spansOf(container: Element): seq[string] =
    ## The text of each `<span>` child of `container` (the page's own
    ## elements, not the text of its inline scripts).
    var n = container.Node.firstChild
    while not n.isNil:
      var isSpan: bool
      {.emit: [isSpan, " = (", n, ".nodeType === 1 && ", n, ".localName === 'span');"].}
      if isSpan: result.add n.textOf
      n = n.nextSibling

  proc hasElement(id: string): bool =
    {.emit: [result, " = document.getElementById(", cstring(id), ") != null;"].}

  proc afterTheSwap(s: Scenario) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    var shell, chunk = ""
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
      let sr = streamPage(av, StreamOptions(answers: rec))
      ctx.step(2)
      s.expect(sr.ctx.chunks.len == 2, "the content was streamed")
      shell = sr.ctx.chunks[0]
      if sr.ctx.chunks.len == 2: chunk = sr.ctx.chunks[1]
      dispose()
    startHydration()
    setDocumentLoading(true)
    let container = document.createElement("div")
    discard loadHtml(container, shell)
    discard loadHtml(container, chunk)
    setDocumentLoading(false)
    let section = container.Node.firstChild
    let tdivNode = section.child(0)
    let served = tdivNode.firstChild
    s.expect(served.textOf == answerFor("a", 1), "the swap put the content in: " & served.textOf)
    s.expect(not hasElement("S:1"), "the swap removed its template")
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    createRoot proc(dispose: proc()) =
      let av = createAsync(proc(): string = "a", rp.replay("load", clientSvc.fetchOf))
      s.expect(av.ready, "the client's value is ready at once")
      let stop = hydratePage(container, av)
      rp.close()
      s.expect(hydrationMismatches() == 0, "no miss: " & $hydrationMismatches())
      s.expect(tdivNode.firstChild == served, "the streamed content was adopted")
      s.expect(clientSvc.asks.len == 0, "no client call: " & $clientSvc.asks)
      stop()
      dispose()

  proc beforeTheChunk(s: Scenario) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    var sr: StreamResult
    var serverRoot: proc()
    createRoot proc(dispose: proc()) =
      serverRoot = dispose
      let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
      sr = streamPage(av, StreamOptions(answers: rec))
    startHydration()
    setDocumentLoading(true)
    let container = document.createElement("div")
    discard loadHtml(container, sr.ctx.chunks[0])
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    var clientRoot: proc()
    var av: AsyncValue[string]
    var stop: proc()
    createRoot proc(dispose: proc()) =
      clientRoot = dispose
      av = createAsync(proc(): string = "a", rp.replay("load", clientSvc.fetchOf))
      s.expect(av.loading, "the client waits for the server's answer")
      stop = hydratePage(container, av)
    rp.close()
    s.expect(hydrationMismatches() == 0, "the fallback adopted without a miss")
    let section = container.Node.firstChild
    let tdivNode = section.child(0)
    s.expect(tdivNode.firstChild.textOf == "loading", "the fallback shows")
    ctx.step(2)
    s.expect(sr.ctx.chunks.len == 2, "the content was streamed")
    discard loadHtml(container, sr.ctx.chunks[^1])
    await ctx.stepAsync(2)
    s.expect(av.ready, "the client took the server's answer from the chunk")
    s.expect(container.Node.firstChild == section, "the client's nodes are kept")
    s.expect(section.child(0) == tdivNode, "the client's nodes are kept")
    s.expect(tdivNode.textOf == answerFor("a", 1), "the content shows: " & tdivNode.textOf)
    s.expect(not hasElement("S:1"), "the chunk's template was removed")
    s.expect(clientSvc.asks.len == 0, "no client call: " & $clientSvc.asks)
    setDocumentLoading(false)
    stop()
    clientRoot()
    serverRoot()

  proc topLevelBoundary(s: Scenario) {.async.} =
    # The boundary is a child of the hydrated container itself, which
    # hydration does not adopt, so its placeholder survives hydration: only
    # the page's hydrated state keeps the swap off the client's nodes.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let rec = newAnswerRecorder()
    var sr: StreamResult
    var serverRoot: proc()
    createRoot proc(dispose: proc()) =
      serverRoot = dispose
      let av = createAsync(proc(): string = "a", rec.record("load", svc.fetchOf))
      sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(boundaryBody(av), boundaryFallback)
      , StreamOptions(answers: rec))
    startHydration()
    setDocumentLoading(true)
    let container = document.createElement("div")
    discard loadHtml(container, sr.ctx.chunks[0])
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    var clientRoot: proc()
    var av: AsyncValue[string]
    createRoot proc(dispose: proc()) =
      clientRoot = dispose
      av = createAsync(proc(): string = "a", rp.replay("load", clientSvc.fetchOf))
      let r = WebRenderer()
      let value = av
      let body = proc(): Element =
        ui(r):
          span: text value.read
      let fallback = proc(): Element =
        ui(r):
          span: text "loading"
      hydrate(proc(): Node =
        webLoading.Loading(r, container, body, fallback)
        container.Node.firstChild, container)
    rp.close()
    s.expect(hasElement("pl-S:1"), "the placeholder survived hydration")
    ctx.step(2)
    discard loadHtml(container, sr.ctx.chunks[^1])
    await ctx.stepAsync(2)
    s.expect(av.ready, "the client took the server's answer from the chunk")
    s.expect(not hasElement("S:1"), "the chunk's template was removed")
    s.expect(spansOf(container) == @[answerFor("a", 1)],
             "the content shows once, and no fallback: " & $spansOf(container))
    s.expect(clientSvc.asks.len == 0, "no client call: " & $clientSvc.asks)
    setDocumentLoading(false)
    clientRoot()
    serverRoot()

  proc pendingThenAbsent(s: Scenario; byFinish: bool) {.async.} =
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let rec = newAnswerRecorder()
    let never = rec.record("load", proc(q: string): PlatformFuture[string] =
      newDeferred[string]("never").future)
    var sr: StreamResult
    var serverRoot: proc()
    createRoot proc(dispose: proc()) =
      serverRoot = dispose
      let av = createAsync(proc(): string = "a", never)
      sr = streamPage(av, StreamOptions(answers: rec))
    startHydration()
    setDocumentLoading(true)
    let container = document.createElement("div")
    discard loadHtml(container, sr.ctx.chunks[0])
    let clientSvc = newRecordingService()
    let rp = openAnswerReplay()
    var clientRoot: proc()
    var av: AsyncValue[string]
    createRoot proc(dispose: proc()) =
      clientRoot = dispose
      av = createAsync(proc(): string = "a", rp.replay("load", clientSvc.fetchOf))
    rp.close()
    s.expect(clientSvc.asks.len == 0, "the client waits")
    if byFinish:
      sr.ctx.finishStream()
      discard loadHtml(container, sr.ctx.chunks[^1])
    else:
      fireDocument("DOMContentLoaded")
    setDocumentLoading(false)
    s.expect(clientSvc.asks == @["a"], "the client asks: " & $clientSvc.asks)
    await ctx.stepAsync(2)
    s.expect(av.ready, "the client's own answer shows")
    clientRoot()
    serverRoot()

  {.emit: "process.exitCode = 1;".}

  proc main() {.async.} =
    var ok = true
    proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
      let s = Scenario(name: name)
      await body(s)
      if not s.report(): ok = false
    await run("hydrating after the swap adopts the content, with no miss and no call",
      proc(s: Scenario): Future[void] = afterTheSwap(s))
    await run("hydrating before the chunk keeps the client's nodes and takes its answer",
      proc(s: Scenario): Future[void] = beforeTheChunk(s))
    await run("a boundary at the top of the page: the swap leaves the hydrated nodes alone",
      proc(s: Scenario): Future[void] = topLevelBoundary(s))
    await run("a pending answer sent absent by finishStream is asked of the client's service",
      proc(s: Scenario): Future[void] = pendingThenAbsent(s, true))
    await run("a pending answer the document finished loading without is asked",
      proc(s: Scenario): Future[void] = pendingThenAbsent(s, false))
    if ok:
      {.emit: "process.exitCode = 0;".}

  discard main()
