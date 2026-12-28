## The streaming renderer's shared plumbing (`renderToStream` in
## `isonim/ssr/streaming`), driven by streamed loading boundaries
## (`streamLoading`): the shell is written first and once, `onCompleteShell`
## runs when it is written and `onCompleteAll` once every boundary that
## waited at the shell has sent its content, boundaries are numbered
## `S:1`, `S:2`, ... in document order, each sent boundary is one chunk
## after the shell, every script carries the response's nonce, and the
## `OutputStream`s the chunks are written to. The boundary's own behaviour
## (keys, answers, hydration, failures) is `tests/test_stream_loading.nim`.
##
## C target only: the streaming renderer is server code.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## stand-in, the recording service (`helpers/async_recording_service`): its
## futures are settled by timers on the nim-everywhere clock, driven by
## `FakeAsyncContext`, so a test chooses when each boundary's value answers
## and so when, and in which order, its chunk is sent. The streaming
## renderer, the loading boundary, the async values and the reactive core
## are the real ones.

import unittest
import std/[strutils, tables]
import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/owner
import isonim/services/async_value
import isonim/ssr/stream
import isonim/ssr/streaming
import isonim/ssr/renderer

import helpers/async_recording_service

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc valueOf(svc: RecordingService; question: string): AsyncValue[string] =
  ## An async value asking `svc` the one question `question`.
  createAsync(proc(): string = question, svc.fetchOf)

proc shows(av: AsyncValue[string]; tag = "p"): proc(): string =
  ## A body that waits until `av` answers, then shows the answer in a
  ## `tag` element. Plain markup, so its chunk can be compared whole.
  result = proc(): string = "<" & tag & ">" & av.read & "</" & tag & ">"

proc markup(html: string): proc(): string =
  ## A fallback: `html` as it is.
  result = proc(): string = html

template withServer(body: untyped) =
  ## Runs `body` on the fake clock, inside a root that is disposed after
  ## it: `ctx` is the clock, `svc` a recording service answering each
  ## question after 10 ms unless `svc.latencies` says otherwise.
  let ctx {.inject.} = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let svc {.inject.} = newRecordingService()
  createRoot proc(dispose: proc()) =
    body
    dispose()

suite "Streaming SSR":
  test "test_stream_shell_first":
    ## renderToStream writes the shell, with the fallback in place, before
    ## the boundary's value answers.
    withServer:
      var shellReceived = false
      var allReceived = false
      let options = StreamOptions(
        onCompleteShell: proc() = shellReceived = true,
        onCompleteAll: proc() = allReceived = true,
      )
      let data = svc.valueOf("data")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          ssrElement("h1", children = "Page Title") &
          sc.streamLoading(data.shows, markup("<p>Loading...</p>")))
      , options)

      check shellReceived
      check not allReceived
      check sr.ctx.chunks.len == 1
      let shell = sr.ctx.chunks[0]
      check "<h1>Page Title</h1>" in shell
      check "pl-S:1" in shell
      check "<p>Loading...</p>" in shell
      check "<!--!$S:1-->" in shell
      check "function $dl(" in shell
      check answerFor("data", 1) notin shell
      ctx.step(20)

  test "test_stream_loading_fill":
    ## Once the value answers, one chunk carries the content in a template
    ## and the swap that puts it in place of the fallback.
    withServer:
      var allReceived = false
      let user = svc.valueOf("user")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          sc.streamLoading(user.shows("span"),
                           markup("<span>Loading user...</span>")))
      , StreamOptions(onCompleteAll: proc() = allReceived = true))

      check not allReceived
      ctx.step(20)
      check allReceived
      let fullOutput = sr.getFullOutput()
      check "<template id=\"S:1\"><span>" & answerFor("user", 1) &
        "</span></template>" in fullOutput
      check "<script>$dl(\"S:1\")</script>" in fullOutput

  test "test_stream_multiple_boundaries":
    ## Several boundaries send their content independently, in the order
    ## their values answer, and onCompleteAll waits for the last one.
    withServer:
      svc.latencies["a"] = 20
      svc.latencies["b"] = 10
      svc.latencies["c"] = 30
      var allReceived = false
      let a = svc.valueOf("a")
      let b = svc.valueOf("b")
      let c = svc.valueOf("c")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          sc.streamLoading(a.shows, markup("<p>Loading A...</p>")) &
          sc.streamLoading(b.shows, markup("<p>Loading B...</p>")) &
          sc.streamLoading(c.shows, markup("<p>Loading C...</p>")))
      , StreamOptions(onCompleteAll: proc() = allReceived = true))

      check not allReceived
      check sr.ctx.chunks.len == 1
      for id in ["S:1", "S:2", "S:3"]:
        check "<!--!$" & id & "-->" in sr.ctx.chunks[0]

      ctx.step(15)
      check sr.ctx.chunks.len == 2
      check "<template id=\"S:2\">" in sr.ctx.chunks[1]
      check not allReceived  # Still waiting for a and c

      ctx.step(10)
      check sr.ctx.chunks.len == 3
      check "<template id=\"S:1\">" in sr.ctx.chunks[2]
      check not allReceived  # Still waiting for c

      ctx.step(10)
      check sr.ctx.chunks.len == 4
      check "<template id=\"S:3\">" in sr.ctx.chunks[3]
      check allReceived

      let fullOutput = sr.getFullOutput()
      for (id, q) in [("S:1", "a"), ("S:2", "b"), ("S:3", "c")]:
        checkpoint id
        check "<template id=\"" & id & "\"><p>" & answerFor(q, 1) &
          "</p></template>" in fullOutput
        check "<script>$dl(\"" & id & "\")</script>" in fullOutput

  test "verify_streaming_ttfb":
    ## The shell callback runs before any value answers: the first byte
    ## depends only on rendering the shell, not on the data.
    withServer:
      svc.latencyMs = 200
      var events: seq[string] = @[]
      var shellTime = -1'i64
      var allTime = -1'i64
      let data = svc.valueOf("data")
      let options = StreamOptions(
        onCompleteShell: proc() =
          shellTime = ctx.now
          events.add("shell"),
        onCompleteAll: proc() =
          allTime = ctx.now
          events.add("all"),
      )
      discard renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          ssrElement("header", children = "Fast shell") &
          sc.streamLoading(data.shows, markup("<p>Loading data...</p>")))
      , options)

      # The shell is written at once, at time 0.
      check events == @["shell"]
      check shellTime == 0

      ctx.step(190)
      check events == @["shell"]
      # The value answers at 200 ms; its chunk follows within a few turns.
      ctx.step(20)
      check events == @["shell", "all"]
      check allTime >= 200
      check allTime < 210
      check shellTime < allTime

suite "OutputStream":
  test "string_output_stream":
    let s = newStringOutputStream()
    s.write("hello ")
    s.write("world")
    check s.getOutput() == "hello world"

  test "callback_output_stream":
    var received: seq[string] = @[]
    let s = newCallbackOutputStream(proc(data: string) =
      received.add(data)
    )
    s.write("chunk1")
    s.write("chunk2")
    check received == @["chunk1", "chunk2"]
    # Also accumulates in buffer
    check s.getOutput() == "chunk1chunk2"

  when defined(useFaststreams):
    test "fast_output_stream_write":
      ## faststreams-backed OutputStream accumulates written data.
      let s = newFastOutputStream()
      s.write("hello ")
      s.write("world")
      check s.getOutput() == "hello world"

    test "fast_output_stream_flush":
      ## flush on a faststreams-backed stream does not lose data.
      let s = newFastOutputStream()
      s.write("before flush")
      s.flush()
      s.write(" after flush")
      check "before flush" in s.getOutput()

    test "fast_output_stream_empty":
      ## Empty faststreams-backed OutputStream returns empty string.
      let s = newFastOutputStream()
      check s.getOutput() == ""

    test "fast_output_stream_large_write":
      ## faststreams handles writes larger than a single page.
      let s = newFastOutputStream()
      let bigChunk = 'x'.repeat(64 * 1024)  # 64 KiB
      s.write(bigChunk)
      check s.getOutput() == bigChunk

    test "fast_output_stream_streaming_ssr":
      ## faststreams-backed OutputStream works with the streaming SSR
      ## pipeline: the chunk sent after the shell lands in it.
      withServer:
        var shellReceived = false
        var allReceived = false
        let options = StreamOptions(
          onCompleteShell: proc() = shellReceived = true,
          onCompleteAll: proc() = allReceived = true,
        )
        let data = svc.valueOf("fast")
        # Patch the stream context to use faststreams
        let sr = renderToStream(proc(sc: StreamContext): string =
          sc.output = newFastOutputStream()
          ssrElement("div", children =
            sc.streamLoading(data.shows, markup("<p>Loading...</p>")))
        , options)

        check shellReceived
        check not allReceived
        ctx.step(20)
        check allReceived
        let fullOutput = sr.getFullOutput()
        check "<template id=\"S:1\"><p>" & answerFor("fast", 1) &
          "</p></template>" in fullOutput

  test "stream_scripts_carry_the_csp_nonce":
    ## Under a nonce-based CSP only nonced inline scripts run, so the $dl
    ## definition and every boundary's $dl call carry StreamOptions.nonce.
    withServer:
      let one = svc.valueOf("one")
      let two = svc.valueOf("two")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          sc.streamLoading(one.shows, markup("<p>Loading</p>")) &
          sc.streamLoading(two.shows, markup("<p>Loading</p>")))
      , StreamOptions(nonce: "Zm9vYmFyYmF6"))
      ctx.step(20)
      let output = sr.getFullOutput()
      check sr.ctx.chunks.len == 3
      check output.count("<script") == 3
      check output.count("<script nonce=\"Zm9vYmFyYmF6\">") == 3
      check "<script nonce=\"Zm9vYmFyYmF6\">function $dl(id)" in output
      check "<script nonce=\"Zm9vYmFyYmF6\">$dl(\"S:2\")</script>" in output

  test "stream_scripts_escape_the_nonce_as_an_attribute_value":
    ## The nonce is written inside a double-quoted attribute, so a `"` or
    ## `&` in it is escaped there: it cannot end the attribute early and add
    ## another one. The same nonce must reach all three scripts escaped.
    withServer:
      let one = svc.valueOf("one")
      let two = svc.valueOf("two")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          sc.streamLoading(one.shows, markup("<p>Loading</p>")) &
          sc.streamLoading(two.shows, markup("<p>Loading</p>")))
      , StreamOptions(nonce: "n0\" data-x=\"1&"))
      ctx.step(20)
      let output = sr.getFullOutput()
      check output.count("<script") == 3
      check output.count(
        "<script nonce=\"n0&quot; data-x=&quot;1&amp;\">") == 3
      check "<script nonce=\"n0&quot; data-x=&quot;1&amp;\">function $dl(id)" in output
      check "<script nonce=\"n0&quot; data-x=&quot;1&amp;\">$dl(\"S:2\")</script>" in output
      check "data-x=\"" notin output

  test "stream_scripts_without_nonce_have_no_nonce_attribute":
    withServer:
      let one = svc.valueOf("one")
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(one.shows, markup("<p>Loading</p>")))
      ctx.step(20)
      let output = sr.getFullOutput()
      check sr.ctx.chunks.len == 2
      check output.count("<script>") == 2
      check "nonce=" notin output

  test "no_boundary_completes_immediately":
    ## When no boundary waits at the shell, both the shell and the
    ## complete callbacks run during renderToStream.
    var shellReceived = false
    var allReceived = false

    let options = StreamOptions(
      onCompleteShell: proc() = shellReceived = true,
      onCompleteAll: proc() = allReceived = true,
    )

    let sr = renderToStream(proc(ctx: StreamContext): string =
      ssrElement("div", children =
        ssrElement("p", children = "Just static content"))
    , options)

    check shellReceived
    check allReceived
    check sr.ctx.allResolved
    let output = sr.getFullOutput()
    check "<p>Just static content</p>" in output
    # No swap function when nothing is streamed
    check "<script" notin output

suite "Streaming SSR - boundary lifecycle":
  test "a waiting boundary's placeholder is the fallback between its markers":
    ## `$dl` removes everything from the placeholder template up to the end
    ## comment, so the shell carries both around the fallback.
    withServer:
      let one = svc.valueOf("one")
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(one.shows, markup("<p>Loading</p>")))
      check sr.ctx.chunks[0].startsWith(
        "<template id=\"pl-S:1\"></template><!--!$S:1--><p>Loading</p>" &
        "<!--!$/S:1--><!--pl-S:1-end-->")
      ctx.step(20)

  test "boundaries are numbered S:1, S:2, ... in document order":
    withServer:
      let a = svc.valueOf("a")
      let b = svc.valueOf("b")
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(a.shows, markup("a")) &
        sc.streamLoading(b.shows, markup("b")))
      check "<!--!$S:1-->a" in sr.ctx.chunks[0]
      check "<!--!$S:2-->b" in sr.ctx.chunks[0]
      check sr.ctx.chunks[0].find("<!--!$S:1-->") <
        sr.ctx.chunks[0].find("<!--!$S:2-->")
      ctx.step(20)

  test "the shell is written once":
    withServer:
      var shells = 0
      let one = svc.valueOf("one")
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(one.shows, markup("<p>Loading</p>"))
      , StreamOptions(onCompleteShell: proc() = inc shells))
      let before = sr.getFullOutput()
      sr.ctx.emitShell()
      check shells == 1
      check sr.ctx.chunks.len == 1
      check sr.getFullOutput() == before
      ctx.step(20)
      check shells == 1
      check sr.ctx.chunks[0] == before

  test "each sent boundary is one chunk, recorded in order":
    withServer:
      svc.latencies["x"] = 20
      svc.latencies["y"] = 10
      let x = svc.valueOf("x")
      let y = svc.valueOf("y")
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(x.shows("i"), markup("a")) &
        sc.streamLoading(y.shows("i"), markup("b")))
      ctx.step(30)
      check sr.ctx.chunks.len == 3
      check sr.ctx.chunks[1] == "<template id=\"S:2\"><i>" & answerFor("y", 1) &
        "</i></template><script>$dl(\"S:2\")</script>"
      check sr.ctx.chunks[2] == "<template id=\"S:1\"><i>" & answerFor("x", 1) &
        "</i></template><script>$dl(\"S:1\")</script>"
      check sr.ctx.chunks.join("") == sr.getFullOutput()

  test "onCompleteAll runs once, also when the stream is finished after":
    withServer:
      var all = 0
      let one = svc.valueOf("one")
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(one.shows, markup("a"))
      , StreamOptions(onCompleteAll: proc() = inc all))
      check all == 0
      ctx.step(20)
      check all == 1
      sr.ctx.finishStream()
      check all == 1

  test "a boundary that does not wait is not counted":
    ## Its content is in the shell, so onCompleteAll does not wait for it.
    withServer:
      var all = 0
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(markup("<p>now</p>"), markup("<p>Loading</p>"))
      , StreamOptions(onCompleteAll: proc() = inc all))
      check sr.ctx.chunks[0] == "<p>now</p>"
      check all == 1
      ctx.step(20)
      check sr.ctx.chunks.len == 1

  test "renderToStream makes its context the current one":
    let sr = renderToStream(proc(ctx: StreamContext): string = "<p></p>")
    check currentStreamContext == sr.ctx
