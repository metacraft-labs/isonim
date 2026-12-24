## test_faststreams_ssr.nim
##
## Tests for rendering SSR output to faststreams OutputStreams: a page
## rendered at once, and a streamed page (`renderToStream` over an external
## faststreams stream) whose shell is written first and whose streamed
## loading boundaries (`streamLoading`) write their chunks after it.
## Compile with: nim c -r -d:useFaststreams -d:isServer tests/test_faststreams_ssr.nim
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## stand-in, the recording service (`helpers/async_recording_service`): its
## futures are settled by timers on the nim-everywhere clock, driven by
## `FakeAsyncContext`, so a test chooses when a boundary's value answers,
## that is when its chunk is written after the shell. The faststreams
## streams, the streaming renderer, the loading boundary and the async
## values are the real ones.

import unittest
import std/[os, strutils, tables]
import faststreams/outputs as fsOutputs
import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/owner
import isonim/services/async_value
import isonim/ssr/stream
import isonim/ssr/renderer
import isonim/ssr/streaming

import helpers/async_recording_service

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc valueOf(svc: RecordingService; question: string): AsyncValue[string] =
  ## An async value asking `svc` the one question `question`.
  createAsync(proc(): string = question, svc.fetchOf)

proc shows(av: AsyncValue[string]): proc(): string =
  ## A body that waits until `av` answers, then shows it in a `<p>`.
  result = proc(): string = "<p>" & av.read & "</p>"

proc markup(html: string): proc(): string =
  ## A fallback: `html` as it is.
  result = proc(): string = html

template withServer(body: untyped) =
  ## Runs `body` on the fake clock, inside a root disposed after it: `ctx`
  ## is the clock, `svc` a recording service answering after 10 ms unless
  ## `svc.latencies` says otherwise.
  let ctx {.inject.} = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let svc {.inject.} = newRecordingService()
  createRoot proc(dispose: proc()) =
    body
    dispose()

suite "renderToOutputStream":
  test "renders_html_to_memory_output":
    ## renderToOutputStream writes HTML to a faststreams memoryOutput.
    let handle = fsOutputs.memoryOutput()
    renderToOutputStream(handle.s,
      proc(): string = "<div><h1>Hello</h1></div>",
      hydration = false)
    let output = fsOutputs.getOutput(handle.s, string)
    check output == "<div><h1>Hello</h1></div>"

  test "matches_render_to_string":
    ## renderToOutputStream produces the same output as renderToString.
    let fn = proc(): string =
      ssrElement("div", children =
        ssrElement("h1", children = "Title") &
        ssrElement("p", children = "Body"))

    let stringResult = renderToString(fn)

    let handle = fsOutputs.memoryOutput()
    renderToOutputStream(handle.s, fn, hydration = false)
    let streamResult = fsOutputs.getOutput(handle.s, string)

    check streamResult == stringResult

  test "appends_hydration_script_when_enabled":
    ## renderToOutputStream appends the hydration script when hydration=true.
    let handle = fsOutputs.memoryOutput()
    renderToOutputStream(handle.s,
      proc(): string = "<div>App</div>",
      hydration = true)
    let output = fsOutputs.getOutput(handle.s, string)
    check "<div>App</div>" in output
    check "window._$HY" in output
    check "<!--xs-->" in output

  test "no_hydration_script_when_disabled":
    ## renderToOutputStream omits hydration script when hydration=false.
    let handle = fsOutputs.memoryOutput()
    renderToOutputStream(handle.s,
      proc(): string = "<div>App</div>",
      hydration = false)
    let output = fsOutputs.getOutput(handle.s, string)
    check output == "<div>App</div>"
    check "window._$HY" notin output

  test "hydration_script_includes_nonce":
    ## renderToOutputStream includes nonce attribute when provided.
    let handle = fsOutputs.memoryOutput()
    renderToOutputStream(handle.s,
      proc(): string = "<div>App</div>",
      hydration = true,
      nonce = "abc123")
    let output = fsOutputs.getOutput(handle.s, string)
    check "nonce=\"abc123\"" in output

  test "large_output_works":
    ## renderToOutputStream handles large HTML output.
    let handle = fsOutputs.memoryOutput()
    let bigContent = 'x'.repeat(128 * 1024)
    renderToOutputStream(handle.s,
      proc(): string = "<div>" & bigContent & "</div>",
      hydration = false)
    let output = fsOutputs.getOutput(handle.s, string)
    check output == "<div>" & bigContent & "</div>"

suite "wrapFastStream":
  test "wraps_external_stream":
    ## wrapFastStream creates an isonim OutputStream backed by an external
    ## faststreams OutputStream.
    let handle = fsOutputs.memoryOutput()
    let wrapped = wrapFastStream(handle.s)
    wrapped.write("hello ")
    wrapped.write("world")
    wrapped.flush()
    let output = fsOutputs.getOutput(handle.s, string)
    check output == "hello world"

  test "wrapped_stream_used_in_streaming_ssr":
    ## A wrapped faststreams OutputStream works with the streaming SSR
    ## pipeline: the shell and the chunk after it both reach it.
    withServer:
      let handle = fsOutputs.memoryOutput()
      let wrapped = wrapFastStream(handle.s)
      var shellReceived = false
      var allReceived = false
      let options = StreamOptions(
        onCompleteShell: proc() = shellReceived = true,
        onCompleteAll: proc() = allReceived = true,
      )
      let data = svc.valueOf("wrap")
      # Manually point the stream context at the wrapped output
      let sr = renderToStream(proc(sc: StreamContext): string =
        sc.output = wrapped
        ssrElement("div", children =
          sc.streamLoading(data.shows, markup("<p>Loading...</p>")))
      , options)

      check shellReceived
      check not allReceived
      ctx.step(20)
      check allReceived

      let fullOutput = fsOutputs.getOutput(handle.s, string)
      check fullOutput == sr.ctx.chunks.join("")
      check "<template id=\"S:1\"><p>" & answerFor("wrap", 1) &
        "</p></template>" in fullOutput
      check "<script>$dl(\"S:1\")</script>" in fullOutput

suite "renderToStream with faststreams OutputStream":
  test "shell_emitted_to_external_stream":
    ## renderToStream with a faststreams OutputStream emits the shell
    ## directly to the provided stream, before any value answers.
    withServer:
      let handle = fsOutputs.memoryOutput()
      var shellReceived = false
      var allReceived = false
      let options = StreamOptions(
        onCompleteShell: proc() = shellReceived = true,
        onCompleteAll: proc() = allReceived = true,
      )
      let data = svc.valueOf("fs")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          ssrElement("h1", children = "Streamed") &
          sc.streamLoading(data.shows, markup("<p>Loading...</p>")))
      , handle.s, options)

      check shellReceived
      check not allReceived

      # The shell is in the faststreams output
      let shellOutput = fsOutputs.getOutput(handle.s, string)
      check shellOutput == sr.ctx.chunks[0]
      check "<h1>Streamed</h1>" in shellOutput
      check "pl-S:1" in shellOutput
      check "function $dl(" in shellOutput
      check answerFor("fs", 1) notin shellOutput
      ctx.step(20)

  test "chunk_after_the_shell_writes_to_external_stream":
    ## A boundary's chunk, sent after the shell, goes to the faststreams
    ## stream, which then holds exactly what was sent, in order.
    withServer:
      let handle = fsOutputs.memoryOutput()
      var allReceived = false
      let data = svc.valueOf("fs-resolve")
      let sr = renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          sc.streamLoading(data.shows, markup("<p>Loading...</p>")))
      , handle.s, StreamOptions(onCompleteAll: proc() = allReceived = true))

      let shell = sr.ctx.chunks[0]
      ctx.step(20)
      check allReceived
      check sr.ctx.chunks.len == 2
      let chunk = "<template id=\"S:1\"><p>" & answerFor("fs-resolve", 1) &
        "</p></template><script>$dl(\"S:1\")</script>"
      check sr.ctx.chunks[1] == chunk
      check fsOutputs.getOutput(handle.s, string) == shell & chunk

  test "no_boundary_completes_immediately":
    ## When no boundary waits at the shell, both callbacks fire during
    ## render.
    let handle = fsOutputs.memoryOutput()

    var shellReceived = false
    var allReceived = false
    let options = StreamOptions(
      onCompleteShell: proc() = shellReceived = true,
      onCompleteAll: proc() = allReceived = true,
    )

    let sr = renderToStream(proc(ctx: StreamContext): string =
      ssrElement("div", children =
        ssrElement("p", children = "Static content"))
    , handle.s, options)

    check shellReceived
    check allReceived
    check sr.ctx.allResolved

    let output = fsOutputs.getOutput(handle.s, string)
    check "<p>Static content</p>" in output
    check "<script" notin output

  test "multiple_boundaries_write_to_external_stream":
    ## Several boundaries each write their chunk to the stream, in the
    ## order their values answer.
    withServer:
      svc.latencies["a"] = 20
      svc.latencies["b"] = 10
      let handle = fsOutputs.memoryOutput()
      var allReceived = false
      let a = svc.valueOf("a")
      let b = svc.valueOf("b")
      discard renderToStream(proc(sc: StreamContext): string =
        ssrElement("div", children =
          sc.streamLoading(a.shows, markup("<p>Loading A...</p>")) &
          sc.streamLoading(b.shows, markup("<p>Loading B...</p>")))
      , handle.s, StreamOptions(onCompleteAll: proc() = allReceived = true))

      check not allReceived
      ctx.step(15)
      check not allReceived
      ctx.step(10)
      check allReceived

      let fullOutput = fsOutputs.getOutput(handle.s, string)
      let atA = fullOutput.find("<template id=\"S:1\"><p>" & answerFor("a", 1) &
        "</p></template>")
      let atB = fullOutput.find("<template id=\"S:2\"><p>" & answerFor("b", 1) &
        "</p></template>")
      check atB > 0
      check atA > atB

suite "faststreams-backed OutputStream flush":
  test "flush_hands_buffered_output_to_the_backend":
    ## `flush` delegates to the faststreams stream, so a file-backed output
    ## holds what was written once it is flushed, before it is closed.
    let path = getTempDir() / "isonim_faststreams_flush.html"
    defer: removeFile(path)
    let s = wrapFastStream(fsOutputs.fileOutput(path))
    s.write("<p>shell</p>")
    s.flush()
    check readFile(path) == "<p>shell</p>"
    s.write("<p>chunk</p>")
    s.flush()
    check readFile(path) == "<p>shell</p><p>chunk</p>"
    s.close()

  test "stream_scripts_to_external_stream_carry_the_nonce":
    ## The context built over an external stream keeps StreamOptions.nonce
    ## for the $dl definition and each boundary's swap.
    withServer:
      let handle = fsOutputs.memoryOutput()
      let one = svc.valueOf("one")
      discard renderToStream(proc(sc: StreamContext): string =
        sc.streamLoading(one.shows, markup("<p>Loading</p>"))
      , handle.s, StreamOptions(nonce: "Zm9v"))
      ctx.step(20)
      let output = fsOutputs.getOutput(handle.s, string)
      check output.count("<script") == 2
      check output.count("<script nonce=\"Zm9v\">") == 2
      check "<script nonce=\"Zm9v\">$dl(\"S:1\")</script>" in output
