import unittest
import std/[strutils, tables]
import isonim/ssr/stream
import isonim/ssr/streaming
import isonim/ssr/renderer
import isonim/core/clock
import isonim/testing/test_utils

suite "Streaming SSR":
  test "test_stream_shell_first":
    ## renderToStream emits shell before Suspense resolves.
    var shellReceived = false
    var allReceived = false

    let options = StreamOptions(
      onCompleteShell: proc() = shellReceived = true,
      onCompleteAll: proc() = allReceived = true,
    )

    # Render with one pending Suspense boundary
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ssrElement("div", children =
        ssrElement("h1", children = "Page Title") &
        ctx.ssrSuspense(
          fallback = "<p>Loading...</p>",
          content = proc(): string =
            # Content not available yet -- return empty, will resolve later
            return "<p>Loaded data</p>",
          boundaryId = "b1",
        )
      )
    , options)

    # Shell was emitted immediately
    check shellReceived
    # Not all done yet (boundary b1 is still pending)
    check not allReceived

    # Shell contains the placeholder markup
    let shell = sr.ctx.chunks[0]
    check "<h1>Page Title</h1>" in shell
    check "pl-b1" in shell
    check "<p>Loading...</p>" in shell
    check "<!--!$b1-->" in shell
    check "$df" in shell  # $df script included

  test "test_stream_suspense_fill":
    ## After resource resolves, replacement script fills placeholder.
    var shellReceived = false
    var allReceived = false

    let options = StreamOptions(
      onCompleteShell: proc() = shellReceived = true,
      onCompleteAll: proc() = allReceived = true,
    )

    let sr = renderToStream(proc(ctx: StreamContext): string =
      ssrElement("div", children =
        ctx.ssrSuspense(
          fallback = "<span>Loading user...</span>",
          content = proc(): string =
            return "<span>User content</span>",
          boundaryId = "user-1",
        )
      )
    , options)

    check shellReceived
    check not allReceived

    # Resolve the boundary with actual content
    sr.ctx.resolveBoundary("user-1", "<span>Alice, age 30</span>")

    check allReceived

    # The replacement chunk should contain template + script
    let fullOutput = sr.getFullOutput()
    check "<template id=\"user-1\"><span>Alice, age 30</span></template>" in fullOutput
    check "<script>$df(\"user-1\")</script>" in fullOutput

  test "test_stream_multiple_suspense":
    ## Multiple Suspense boundaries fill independently.
    var shellReceived = false
    var allReceived = false
    let options = StreamOptions(
      onCompleteShell: proc() = shellReceived = true,
      onCompleteAll: proc() =
        allReceived = true,
    )

    let sr = renderToStream(proc(ctx: StreamContext): string =
      ssrElement("div", children =
        ctx.ssrSuspense(
          fallback = "<p>Loading A...</p>",
          content = proc(): string = "<p>Content A</p>",
          boundaryId = "a",
        ) &
        ctx.ssrSuspense(
          fallback = "<p>Loading B...</p>",
          content = proc(): string = "<p>Content B</p>",
          boundaryId = "b",
        ) &
        ctx.ssrSuspense(
          fallback = "<p>Loading C...</p>",
          content = proc(): string = "<p>Content C</p>",
          boundaryId = "c",
        )
      )
    , options)

    check shellReceived
    check not allReceived
    check sr.ctx.boundaries.len == 3

    # Resolve in non-sequential order
    sr.ctx.resolveBoundary("b", "<p>Resolved B</p>")
    check not allReceived  # Still waiting for a and c

    sr.ctx.resolveBoundary("a", "<p>Resolved A</p>")
    check not allReceived  # Still waiting for c

    sr.ctx.resolveBoundary("c", "<p>Resolved C</p>")
    check allReceived  # All done!

    # Verify each boundary got its own replacement chunk
    let fullOutput = sr.getFullOutput()
    check "<template id=\"b\"><p>Resolved B</p></template>" in fullOutput
    check "<script>$df(\"b\")</script>" in fullOutput
    check "<template id=\"a\"><p>Resolved A</p></template>" in fullOutput
    check "<script>$df(\"a\")</script>" in fullOutput
    check "<template id=\"c\"><p>Resolved C</p></template>" in fullOutput
    check "<script>$df(\"c\")</script>" in fullOutput

  test "test_render_to_string_async_timeout":
    ## renderToStringAsync returns partial result after timeout.
    ## Since we use callback-based resolution (no real async),
    ## unresolved boundaries keep their fallback content.
    withFakeTime:
      let html = renderToStringAsync(proc(ctx: StreamContext): string =
        ssrElement("div", children =
          ssrElement("p", children = "Static content") &
          ctx.ssrSuspense(
            fallback = "<p>Still loading...</p>",
            content = proc(): string = "<p>Async content</p>",
            boundaryId = "timeout-1",
          )
        )
      , timeoutMs = 1000.0)

      # The result contains the shell with fallback content
      check "<p>Static content</p>" in html
      check "<p>Still loading...</p>" in html
      # The fallback is present since boundary was never resolved
      check "<!--!$timeout-1-->" in html

  test "verify_streaming_ttfb":
    ## Time-to-first-byte measured and recorded.
    ## Verifies that the shell callback fires before boundaries resolve,
    ## demonstrating that TTFB only depends on shell rendering time.
    var events: seq[string] = @[]
    var shellTime: float64 = 0.0
    var allTime: float64 = 0.0

    withFakeTime:
      let options = StreamOptions(
        onCompleteShell: proc() =
          shellTime = tc.currentTime
          events.add("shell"),
        onCompleteAll: proc() =
          allTime = tc.currentTime
          events.add("all"),
      )

      let sr = renderToStream(proc(ctx: StreamContext): string =
        ssrElement("div", children =
          ssrElement("header", children = "Fast shell") &
          ctx.ssrSuspense(
            fallback = "<p>Loading data...</p>",
            content = proc(): string = "<p>Data</p>",
            boundaryId = "ttfb-1",
          )
        )
      , options)

      # Shell fires immediately at time 0
      check events == @["shell"]
      check shellTime == 0.0

      # Simulate data arriving after 200ms
      tc.advance(200.0)
      sr.ctx.resolveBoundary("ttfb-1", "<p>Real data loaded</p>")

      check events == @["shell", "all"]
      # allTime is recorded as the time when the boundary resolved
      # (advance moved time to 200ms before resolveBoundary was called)
      check allTime == 200.0

      # TTFB = shellTime = 0, total time = 200ms
      # This proves shell is delivered before async data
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
      ## faststreams-backed OutputStream works with the streaming SSR pipeline.
      var shellReceived = false
      var allReceived = false

      let options = StreamOptions(
        onCompleteShell: proc() = shellReceived = true,
        onCompleteAll: proc() = allReceived = true,
      )

      # Patch the stream context to use faststreams
      let sr = renderToStream(proc(ctx: StreamContext): string =
        ctx.output = newFastOutputStream()
        ssrElement("div", children =
          ctx.ssrSuspense(
            fallback = "<p>Loading...</p>",
            content = proc(): string = "<p>Content</p>",
            boundaryId = "fast-1",
          )
        )
      , options)

      check shellReceived
      sr.ctx.resolveBoundary("fast-1", "<p>Fast resolved</p>")
      check allReceived
      let fullOutput = sr.getFullOutput()
      check "<template id=\"fast-1\"><p>Fast resolved</p></template>" in fullOutput

  test "stream_scripts_carry_the_csp_nonce":
    ## Under a nonce-based CSP only nonced inline scripts run, so the $df
    ## definition and every boundary's $df call carry StreamOptions.nonce.
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ssrElement("div", children =
        ctx.ssrSuspense(fallback = "<p>Loading</p>",
          content = proc(): string = "", boundaryId = "n1") &
        ctx.ssrSuspense(fallback = "<p>Loading</p>",
          content = proc(): string = "", boundaryId = "n2"))
    , StreamOptions(nonce: "Zm9vYmFyYmF6"))
    sr.ctx.resolveBoundary("n1", "<p>one</p>")
    sr.ctx.resolveBoundary("n2", "<p>two</p>")
    let output = sr.getFullOutput()
    check output.count("<script") == 3
    check output.count("<script nonce=\"Zm9vYmFyYmF6\">") == 3
    check "<script nonce=\"Zm9vYmFyYmF6\">function $df(id)" in output
    check "<script nonce=\"Zm9vYmFyYmF6\">$df(\"n2\")</script>" in output

  test "stream_scripts_without_nonce_have_no_nonce_attribute":
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "<p>Loading</p>",
        content = proc(): string = "", boundaryId = "m1"))
    sr.ctx.resolveBoundary("m1", "<p>one</p>")
    let output = sr.getFullOutput()
    check output.count("<script>") == 2
    check "nonce=" notin output

  test "no_suspense_completes_immediately":
    ## When there are no Suspense boundaries, both shell and all
    ## complete callbacks fire during renderToStream.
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
    # No $df script needed when no Suspense boundaries
    check "$df" notin output

suite "Streaming SSR - boundary lifecycle":
  test "a suspense placeholder is the fallback between its markers":
    ## `$df` removes everything from the placeholder template up to the end
    ## comment, so the shell carries both around the fallback.
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "<p>Loading</p>",
        content = proc(): string = "", boundaryId = "b1"))
    check sr.ctx.chunks[0].startsWith(
      "<template id=\"pl-b1\"></template><!--!$b1--><p>Loading</p>" &
      "<!--!$/b1--><!--pl-b1-end-->")

  test "boundaries without an id are numbered S:1, S:2, ...":
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "a", content = proc(): string = "") &
      ctx.ssrSuspense(fallback = "b", content = proc(): string = ""))
    check "<!--!$S:1-->a" in sr.ctx.chunks[0]
    check "<!--!$S:2-->b" in sr.ctx.chunks[0]

  test "the shell is written once":
    var shells = 0
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "<p>Loading</p>",
        content = proc(): string = "", boundaryId = "b1")
    , StreamOptions(onCompleteShell: proc() = inc shells))
    let before = sr.getFullOutput()
    sr.ctx.emitShell()
    check shells == 1
    check sr.ctx.chunks.len == 1
    check sr.getFullOutput() == before

  test "each resolved boundary is one chunk, recorded in order":
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "a", content = proc(): string = "",
        boundaryId = "x") &
      ctx.ssrSuspense(fallback = "b", content = proc(): string = "",
        boundaryId = "y"))
    sr.ctx.resolveBoundary("y", "<i>Y</i>")
    sr.ctx.resolveBoundary("x", "<i>X</i>")
    check sr.ctx.chunks.len == 3
    check sr.ctx.chunks[1] == "<template id=\"y\"><i>Y</i></template><script>$df(\"y\")</script>"
    check sr.ctx.chunks[2] == "<template id=\"x\"><i>X</i></template><script>$df(\"x\")</script>"
    check sr.ctx.chunks.join("") == sr.getFullOutput()

  test "resolving an unknown boundary writes nothing":
    var all = 0
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "a", content = proc(): string = "",
        boundaryId = "x")
    , StreamOptions(onCompleteAll: proc() = inc all))
    let before = sr.getFullOutput()
    sr.ctx.resolveBoundary("nope", "<i>?</i>")
    check sr.getFullOutput() == before
    check sr.ctx.chunks.len == 1
    check "nope" notin sr.ctx.resolvedBoundaries
    check all == 0

  test "onCompleteAll runs once, even if a boundary is resolved again":
    var all = 0
    let sr = renderToStream(proc(ctx: StreamContext): string =
      ctx.ssrSuspense(fallback = "a", content = proc(): string = "",
        boundaryId = "x")
    , StreamOptions(onCompleteAll: proc() = inc all))
    sr.ctx.resolveBoundary("x", "<i>1</i>")
    sr.ctx.resolveBoundary("x", "<i>2</i>")
    check all == 1
    sr.ctx.finishStream()
    check all == 1

  test "renderToStream makes its context the current one":
    let sr = renderToStream(proc(ctx: StreamContext): string = "<p></p>")
    check currentStreamContext == sr.ctx

  test "renderToStringAsync with no boundaries leaves its render complete":
    let html = renderToStringAsync(proc(ctx: StreamContext): string = "<p>done</p>")
    check html == "<p>done</p>"
    check currentStreamContext.allResolved
