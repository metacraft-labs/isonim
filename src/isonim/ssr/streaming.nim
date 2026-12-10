## isonim/ssr/streaming.nim
##
## Streaming SSR: progressive HTML delivery. `renderToStream` renders the
## page's shell and writes it at once; content that is not ready by then
## follows in later chunks, each a `<template>` and a `<script>` that swaps
## it into place.
##
## Port of SolidJS streaming SSR pattern.
##
## Content is streamed after the shell with `streamLoading`: a loading
## boundary whose body waits at the shell sends its fallback with the shell
## and, once the values it waited for answer on the server, sends its content
## in a later chunk, keyed as it would have been in the shell (`<n>c<k>`),
## after the answers the client needs (`StreamOptions.answers`, an
## `AnswerRecorder` of `isonim/ssr/answers`). The browser swaps the content in
## (`$dl`) only while the client has not hydrated the boundary; a client that
## hydrated it first keeps its own tree and takes the answers from the chunk.
## A body that does not wait renders its content in the shell, as `ssrLoading`
## (`isonim/ssr/loading`) does, and nothing is streamed. `finishStream` ends
## the boundaries still waiting: their fallback stays in the page.
##
## Deprecated: the hand-filled slot. `ssrSuspense` emits a fallback with the
## shell and ignores its `content`; the caller sends the replacement markup
## with `resolveBoundary`, and the browser swaps it in (`$df`) without
## hydrating it. `renderToStringAsync` and the `SuspenseBoundary` name belong
## to the same API. Use `streamLoading` instead.

import std/tables
import nim_everywhere/time
import isonim/core/[graph, owner, loading]
import isonim/ssr/stream
import isonim/ssr/markers
import isonim/ssr/answers

type
  StreamOptions* = object
    ## The options of a streamed render.
    onCompleteShell*: proc()
      ## Called once the shell has been written, or nil.
    onCompleteAll*: proc()
      ## Called once every boundary has been resolved or the stream is
      ## finished (`finishStream`), or nil.
    nonce*: string
      ## The response's Content-Security-Policy nonce, carried by every
      ## script the stream writes, or "".
    answers*: AnswerRecorder
      ## The recorder of the services the page's ViewModels use, or nil:
      ## its answers are sent after the shell and in each streamed chunk.

  StreamBoundary = object
    ## A boundary whose fallback went into the shell and whose content is
    ## sent in a later chunk.
    id*: string
      ## The boundary's id in the page (`S:` and a number by default).
    placeholder*: string
      ## The fallback markup sent with the shell.

  SuspenseBoundary* {.deprecated:
      "use streamLoading; the boundary type is internal".} =
    StreamBoundary
    ## The entry type of `StreamContext.boundaries`, from the hand-filled
    ## slot (`ssrSuspense`). Deprecated: stream content with
    ## `streamLoading`; the type itself is internal.

  StreamContext* = ref object
    ## The state of one streamed render.
    output*: OutputStream
      ## Where the shell and the chunks are written.
    shell*: string
      ## The shell's markup, as rendered.
    boundaries*: Table[string, StreamBoundary]
      ## The boundaries whose fallback is in the shell, by id.
    resolvedBoundaries*: Table[string, string]
      ## The markup each resolved boundary sent, by id.
    shellEmitted*: bool
      ## True once the shell has been written.
    allResolved*: bool
      ## True once every boundary is resolved or the stream is finished.
    onCompleteShell*: proc()
      ## See `StreamOptions.onCompleteShell`.
    onCompleteAll*: proc()
      ## See `StreamOptions.onCompleteAll`.
    nonce*: string
      ## See `StreamOptions.nonce`.
    chunks*: seq[string]
      ## Everything written so far, the shell first, one entry per write.
    boundaryCounter: int
    answers*: AnswerRecorder
      ## See `StreamOptions.answers`.
    loadingEnders: seq[proc() {.closure.}]
      ## The roots of the streamed loading boundaries still waiting.
    loadingIds: seq[string]
      ## The streamed loading boundaries that waited at the shell: the
      ## shell carries the swap function `$dl` when there is one.

  StreamResult* = ref object
    ## What `renderToStream` returns, to resolve boundaries and read the
    ## output.
    ctx*: StreamContext
      ## The render's context.

var currentStreamContext* {.threadvar.}: StreamContext
  ## The context of the streamed render started last on this thread.

proc scriptOpenTag(nonce: string): string =
  ## `<script>`, with the response's CSP nonce when there is one.  A page
  ## served under a nonce-based Content-Security-Policy runs only inline
  ## scripts that carry it, so every script the streamer emits needs it.
  if nonce.len > 0: "<script nonce=\"" & nonce & "\">" else: "<script>"

proc generateDfScript(nonce: string): string =
  ## Returns the $df function definition that replaces the placeholders of
  ## hand-filled slots (`ssrSuspense`) with resolved content on the client.
  result = scriptOpenTag(nonce) &
    """function $df(id){var t=document.getElementById(id);""" &
    """var p=document.getElementById("pl-"+id);""" &
    """if(t&&p){var c=t.content;var r=document.createRange();""" &
    """r.setStartBefore(p);var n=p.nextSibling;""" &
    """while(n&&!(n.nodeType===8&&n.data==="pl-"+id+"-end")){""" &
    """var next=n.nextSibling;n.parentNode.removeChild(n);n=next;}""" &
    """p.parentNode.removeChild(p);if(n)n.parentNode.removeChild(n);""" &
    """r.insertNode(c);t.parentNode.removeChild(t);}}</script>"""

proc generateDlScript(nonce: string): string =
  ## The `$dl` function that swaps a streamed loading boundary's content in:
  ## like `$df`, but only while the page has not been hydrated (`_$HY.done`)
  ## and the boundary's placeholder is still there; either way the chunk's
  ## `<template>` is removed, so a client that hydrated the boundary first
  ## keeps its own tree. Written without `<`, so no HTML parser can read a
  ## tag in it.
  result = scriptOpenTag(nonce) &
    "function $dl(id){var t=document.getElementById(id)," &
    "p=document.getElementById(\"pl-\"+id),h=globalThis._$HY;" &
    "if(t&&p&&!(h&&h.done)){var s=p.parentNode,n=p.nextSibling;" &
    "while(n&&!(n.nodeType===8&&n.data===\"pl-\"+id+\"-end\")){" &
    "var x=n.nextSibling;s.removeChild(n);n=x;}" &
    "var c=t.content,k=c.firstChild;while(k){var y=k.nextSibling;" &
    "s.insertBefore(k,p);k=y;}s.removeChild(p);if(n)s.removeChild(n);}" &
    "if(t&&t.parentNode)t.parentNode.removeChild(t);}</script>"

proc nextBoundaryId*(ctx: StreamContext): string =
  ## Generates the next unique boundary ID.
  inc ctx.boundaryCounter
  result = "S:" & $ctx.boundaryCounter

proc ssrSuspense*(ctx: StreamContext; fallback: string;
    content: proc(): string; boundaryId: string = ""): string {.deprecated:
    "use streamLoading".} =
  ## Renders a hand-filled slot for streaming SSR.
  ## Emits the fallback as a placeholder and registers the boundary
  ## for later resolution (`resolveBoundary`); `content` is not called.
  ## Deprecated: use `streamLoading`, whose content is sent when its values
  ## answer and hydrates (module documentation).
  let id = if boundaryId.len > 0: boundaryId else: ctx.nextBoundaryId()
  let boundary = StreamBoundary(id: id, placeholder: fallback)
  ctx.boundaries[id] = boundary
  # Emit placeholder markers with fallback content
  result = "<template id=\"pl-" & id & "\"></template>" &
    "<!--!$" & id & "-->" & fallback &
    "<!--!$/" & id & "-->" &
    "<!--pl-" & id & "-end-->"

proc emitShell*(ctx: StreamContext) =
  ## Flushes the shell HTML to the output stream.
  if not ctx.shellEmitted:
    ctx.shellEmitted = true
    # Include $df script if there are hand-filled slots (the streamed
    # loading boundaries swap with `$dl`)
    if ctx.boundaries.len > ctx.loadingIds.len:
      ctx.shell.add generateDfScript(ctx.nonce)
    if ctx.loadingIds.len > 0:
      ctx.shell.add generateDlScript(ctx.nonce)
    if ctx.answers != nil:
      ctx.shell.add ctx.answers.answersScript(ctx.nonce)
    ctx.output.write(ctx.shell)
    ctx.chunks.add(ctx.shell)
    ctx.output.flush()
    if ctx.onCompleteShell != nil:
      ctx.onCompleteShell()

proc checkAllResolved(ctx: StreamContext) =
  ## Checks if all boundaries are resolved and fires onCompleteAll if so.
  if ctx.allResolved:
    return
  for id, _ in ctx.boundaries:
    if id notin ctx.resolvedBoundaries:
      return
  ctx.allResolved = true
  if ctx.onCompleteAll != nil:
    ctx.onCompleteAll()

proc resolveBoundary*(ctx: StreamContext; id: string; html: string) {.
    deprecated: "use streamLoading, which sends its content itself".} =
  ## Resolves a hand-filled slot (`ssrSuspense`), emitting the replacement
  ## chunk. The chunk contains a <template> with the resolved content and
  ## a <script> that calls $df to swap the placeholder. Deprecated: use
  ## `streamLoading`, which sends its content when its values answer.
  if id notin ctx.boundaries:
    return
  ctx.resolvedBoundaries[id] = html
  let chunk = "<template id=\"" & id & "\">" & html & "</template>" &
    scriptOpenTag(ctx.nonce) & "$df(\"" & id & "\")</script>"
  ctx.output.write(chunk)
  ctx.chunks.add(chunk)
  ctx.output.flush()
  ctx.checkAllResolved()

proc streamLoading*(ctx: StreamContext; body: proc(): string;
                    fallback: proc(): string): string =
  ## A loading boundary for a streamed page: its markup for the shell. Call
  ## it where its markup goes, inline (`raw ctx.streamLoading(...)` in a
  ## `ui:` block), so that it takes its key in document order.
  ##
  ## If `body` does not wait (its values have answers, or placeholders),
  ## the content is rendered in the shell, keyed `<n>c<k>`, as `ssrLoading`
  ## renders it, and nothing is streamed. If it waits, the shell gets the
  ## fallback, keyed `<n>f<k>`, between markers; the boundary stays alive
  ## and, when the values it waited for answer on the server, its content
  ## is built again with the keys it would have had in the shell and sent
  ## once, as one chunk: the answers recorded since the last chunk (when
  ## the stream has an `answers` recorder), the markup in a `<template>`,
  ## and the swap. The browser swaps it in only while the page has not been
  ## hydrated; a client that hydrated the boundary first keeps its own
  ## nodes, and its replay takes the answers from the chunk. A failure read
  ## after the shell sends no markup: the fallback stays. `finishStream`
  ## ends the boundaries still waiting. Not yet a stable API.
  var slot = ""
  if hydrationKeysActive():
    slot = nextHydrationKey()
  proc keyed(tag: string; build: proc(): string): proc(): string =
    # The content is built in the shell, or later, outside it: either way
    # with the keys `<slot><tag><k>`.
    if slot.len == 0: return build
    let prefix = slot & tag
    result = proc(): string =
      if hydrationKeysActive():
        withHydrationKeyNamespace(prefix):
          result = build()
      else:
        withHydrationKeys(prefix):
          result = build()
  let id = ctx.nextBoundaryId()
  var inShell = true
  var html = ""
  var contentHtml = ""
  var contentBuilt = false
  var sent = false
  var ender: proc() {.closure.}
  let contentPart = keyed("c", body)
  let content = proc(): string =
    contentBuilt = false
    result = contentPart()
    contentHtml = result
    contentBuilt = true
  proc finishBoundary() =
    if ender != nil:
      # `move`, not a `let` copy: ARC and ORC make a copy of a captured
      # variable a borrowed cursor, which clearing the variable can free
      # before the call.
      let e = move(ender)
      e()
  proc display(node: string) =
    let isContent = contentBuilt and node == contentHtml
    if inShell:
      html = node
      return
    if sent or not isContent: return
    sent = true
    var chunk = ""
    if ctx.answers != nil:
      chunk.add ctx.answers.answersScript(ctx.nonce)
    chunk.add "<template id=\"" & id & "\">" & node & "</template>" &
      scriptOpenTag(ctx.nonce) & "$dl(\"" & id & "\")</script>"
    ctx.output.write(chunk)
    ctx.chunks.add(chunk)
    ctx.output.flush()
    ctx.resolvedBoundaries[id] = node
    # Ended at the next turn: this runs inside the boundary's own
    # computation, which is not disposed while it runs.
    discard scheduleAt(0, proc() = finishBoundary())
    ctx.checkAllResolved()
  var dispose: proc() {.closure.}
  createDetachedRoot proc(d: proc()) =
    dispose = d
    # A failure read after the shell (the content's rebuild raised) is not
    # this page's error: no markup is sent, the fallback stays, and the
    # boundary ends at the next turn (not inside the computation raising).
    setErrorBox(getOwner(), ErrorBox(handler:
      proc(err: ref CatchableError; source: ComputationBase) =
        if err == nil: return
        if inShell: raise err
        if sent: return
        sent = true
        discard scheduleAt(0, proc() = finishBoundary())))
    loadingBoundary(content, keyed("f", fallback), display)
  inShell = false
  if contentBuilt and html == contentHtml:
    dispose()
    return html
  # Waiting: the fallback goes in the shell, and the boundary lives until
  # its content is sent or the stream is finished.
  ctx.loadingIds.add id
  ctx.boundaries[id] = StreamBoundary(id: id, placeholder: html)
  ender = dispose
  ctx.loadingEnders.add proc() = finishBoundary()
  result = "<template id=\"pl-" & id & "\"></template>" &
    "<!--!$" & id & "-->" & html & "<!--!$/" & id & "-->" &
    "<!--pl-" & id & "-end-->"

proc finishStream*(ctx: StreamContext) =
  ## Ends the stream's loading boundaries that are still waiting (their
  ## fallback stays in the page), sends a last answers script that marks
  ## the calls still pending on the server as absent, so the client asks
  ## for them itself, and runs `onCompleteAll` if it has not run. Not yet a
  ## stable API.
  var enders: seq[proc() {.closure.}]
  swap(enders, ctx.loadingEnders)
  for e in enders: e()
  if ctx.answers != nil:
    let last = ctx.answers.answersScript(ctx.nonce, final = true)
    if last.len > 0:
      ctx.output.write(last)
      ctx.chunks.add(last)
      ctx.output.flush()
  if not ctx.allResolved:
    ctx.allResolved = true
    if ctx.onCompleteAll != nil:
      ctx.onCompleteAll()

proc newStreamContext*(options: StreamOptions = StreamOptions()): StreamContext =
  ## Creates a new streaming context.
  StreamContext(
    output: newStringOutputStream(),
    shell: "",
    boundaries: initTable[string, StreamBoundary](),
    resolvedBoundaries: initTable[string, string](),
    shellEmitted: false,
    allResolved: false,
    onCompleteShell: options.onCompleteShell,
    onCompleteAll: options.onCompleteAll,
    nonce: options.nonce,
    chunks: @[],
    boundaryCounter: 0,
    answers: options.answers,
  )

when defined(useFaststreams):
  import faststreams/outputs as fsOutputs

  proc newStreamContext*(fsOutput: fsOutputs.OutputStream;
                          options: StreamOptions = StreamOptions()): StreamContext =
    ## Creates a streaming context with an external faststreams OutputStream.
    ## Writes go directly through the provided stream, enabling zero-copy
    ## integration with any faststreams backend (nginx, chronos, etc.).
    StreamContext(
      output: wrapFastStream(fsOutput),
      shell: "",
      boundaries: initTable[string, StreamBoundary](),
      resolvedBoundaries: initTable[string, string](),
      shellEmitted: false,
      allResolved: false,
      onCompleteShell: options.onCompleteShell,
      onCompleteAll: options.onCompleteAll,
      nonce: options.nonce,
      chunks: @[],
      boundaryCounter: 0,
      answers: options.answers,
    )

  proc renderToStream*(fn: proc(ctx: StreamContext): string;
      fsOutput: fsOutputs.OutputStream;
      options: StreamOptions = StreamOptions()): StreamResult =
    ## Streaming SSR writing directly to a faststreams OutputStream.
    ## Shell HTML is flushed immediately. Streamed boundaries
    ## (`streamLoading`) flush as they resolve. No intermediate string copy
    ## beyond what the component tree produces.
    let ctx = newStreamContext(fsOutput, options)
    currentStreamContext = ctx

    # Render the shell synchronously
    withHydrationKeys(""):
      ctx.shell = fn(ctx)

    # Emit shell immediately
    ctx.emitShell()

    # If no boundaries, everything is done
    if ctx.boundaries.len == 0:
      ctx.allResolved = true
      if ctx.onCompleteAll != nil:
        ctx.onCompleteAll()

    result = StreamResult(ctx: ctx)

proc renderToStream*(fn: proc(ctx: StreamContext): string;
    options: StreamOptions = StreamOptions()): StreamResult =
  ## Streaming SSR entry point. Renders the component tree, emitting
  ## the shell HTML first. Returns a StreamResult, whose context keeps
  ## receiving chunks as the streamed boundaries (`streamLoading`) resolve;
  ## `finishStream` ends the ones still waiting.
  let ctx = newStreamContext(options)
  currentStreamContext = ctx

  # Render the shell synchronously
  withHydrationKeys(""):
    ctx.shell = fn(ctx)

  # Emit shell immediately
  ctx.emitShell()

  # If no boundaries, everything is done
  if ctx.boundaries.len == 0:
    ctx.allResolved = true
    if ctx.onCompleteAll != nil:
      ctx.onCompleteAll()

  result = StreamResult(ctx: ctx)

proc renderToStringAsync*(fn: proc(ctx: StreamContext): string;
    timeoutMs: float64 = 5000.0;
    options: StreamOptions = StreamOptions()): string {.deprecated:
    "use renderToStream with streamLoading and finishStream".} =
  ## Renders the shell, emits it, and returns the output at once, with every
  ## boundary's fallback in place. It does not wait for any boundary, and
  ## `timeoutMs` is not read.
  ##
  ## Deprecated: use `renderToStream` with `streamLoading` and
  ## `finishStream`.
  let ctx = newStreamContext(options)
  currentStreamContext = ctx

  # Render shell
  withHydrationKeys(""):
    ctx.shell = fn(ctx)
  ctx.emitShell()

  # If no boundaries, done
  if ctx.boundaries.len == 0:
    ctx.allResolved = true

  # Return the accumulated output
  result = ctx.output.getOutput()

proc getFullOutput*(sr: StreamResult): string =
  ## Returns the full accumulated output (shell + all resolved chunks).
  sr.ctx.output.getOutput()
