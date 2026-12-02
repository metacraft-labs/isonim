## The loading boundary's conformance suite, written once over the renderer
## operations and run by every renderer against its own backend.
##
## Every renderer provides a `Loading` component over the shared logic in
## `isonim/core/loading`; this suite checks that a renderer's component
## behaves as that logic says, by what it puts in the renderer's own tree:
##
## - the fallback while a value read under the boundary has no answer, and
##   the content once it has, in the boundary's place among its siblings;
## - a new question for an answer already shown keeps the content, and no
##   fallback is built for it;
## - content already shown that waits again (a second read with no answer
##   yet) gives its place to the fallback and comes back, the same nodes,
##   when the read answers;
## - a failure read under the boundary goes to the enclosing error boundary
##   and never shows the loading fallback;
## - of two nested boundaries, the inner one takes the waits under it;
## - a read in the body itself waits, and the body is built once it answers;
## - after the boundary is disposed, nothing writes to the tree;
## - the error boundary (`isonim/dsl/components`) takes its place through
##   the same placement step: its content stays alive while the error shows
##   and comes back, the same nodes, when the failure recovers.
##
## A renderer whose detached nodes do not outlive a frame (a subtree
## removed from the tree and not re-linked when a frame ends is dropped)
## provides its own `placeIn(renderer, parent)`, which both boundaries use
## in place of the generic one, and passes `endFrame`, which ends one of
## its frames: the suite then ends a frame after building and after each
## step of time, so content kept behind a fallback must survive it.
##
## *What a renderer repository provides.* One test file, for example
## `tests/test_loading_boundary_conformance.nim`, that calls
## `loadingBoundaryConformance` with:
##
## 1. `renderer`, a value of its renderer type `R`, whose node type is `N`,
##    with the tree operations every renderer has: `createElement(tag): N`,
##    `setTextContent(node, text)`, `appendChild(parent, child)`,
##    `insertBefore(parent, child, reference)` and `removeChild(parent,
##    child)`, all taking and returning `N`;
## 2. `loading`, its `Loading` component (`proc(renderer: R; parent: N;
##    body, fallback: proc(): N)`), usually `loadingBoundary(body,
##    fallback, placeIn(renderer, parent))`;
## 3. `textOf`, how to read the text a node shows, its own and its
##    descendants', concatenated in tree order (`textContent` in a DOM);
## 4. optionally `endFrame`, which ends one of its frames, for a renderer
##    that drops detached nodes at a frame's end (see above).
##
## .. code-block:: nim
##   import isonim/testing/loading_boundary_conformance
##   import my_renderer, my_renderer/loading
##
##   loadingBoundaryConformance("my renderer", MyRenderer(), Loading,
##     proc(node: MyNode): string = node.text)
##
## and runs that file in its test list, on every backend it supports
## (`nim c -r` for a native renderer, `nim js` under Node for a web one).
## The suite drives time with `FakeAsyncContext` and installs it itself; the
## values are fed by streams answered by timers on the nim-everywhere
## clock, which behave the same on the C and JS backends. A failure is
## reported through `std/unittest`, as any other test of the repository.
##
## The renderer's own module holds that `Loading`, one line over
## `loadingBoundary` and `placeIn` (`isonim/core/loading`), as
## `isonim/testing/mock_loading` does for MockRenderer.
##
## Server rendering and hydration are not part of this suite: the string
## renderer's boundary (`isonim/ssr/loading`) and the web renderer's
## adoption of it while `hydrate` runs (`isonim/web/loading`) are tested in
## isonim itself. A renderer that neither renders on a server nor hydrates
## has nothing more to run.
##
## Not yet a stable API.

import std/[tables, unittest]

import nim_everywhere
import nim_everywhere/async_compat

import ../core/[signals, owner, computation]
import ../services/[async_value, streams]
import ../dsl/components

type
  ScriptedService = ref object
    ## Answers each question with one chunk after `latencyMs` on the fake
    ## clock (or fails with the scripted message), then finishes. Counts the
    ## times each question was asked, so a re-ask has a new answer.
    latencyMs: int
    failures: Table[string, string]
    counts: Table[string, int]

proc answerFor*(question: string; n = 1): string =
  ## The answer the suite's service gives to the `n`th asking of `question`.
  "answer:" & question & "#" & $n

proc ask(svc: ScriptedService; question: string): ServiceStream[string] =
  let n = svc.counts.getOrDefault(question, 0) + 1
  svc.counts[question] = n
  let failure = svc.failures.getOrDefault(question, "")
  newServiceStream[string](proc(e: StreamEmitter[string]) =
    var timer: TimerHandle
    e.onCancel(proc() =
      if timer != nil:
        cancelTimer(timer)
        timer = nil)
    timer = scheduleAt(svc.latencyMs, proc() =
      timer = nil
      if not e.isActive: return
      if failure.len > 0:
        e.fail(failure)
      else:
        e.emit(answerFor(question, n))
        e.finish()))

proc valueOf(svc: ScriptedService; input: proc(): string): AsyncValue[string] =
  ## An async value whose answer is the last chunk of the service's stream.
  createAsyncStream[string, string, string](input,
    proc(question: string): ServiceStream[string] = svc.ask(question),
    proc(question: string): string = "",
    proc(acc: var string; chunk: string) = acc = chunk)

proc step(ctx: FakeAsyncContext; ms: int) =
  for _ in 0 ..< ms:
    ctx.advance(1)
    ctx.runPending()
    drainPlatformCallbacks()
    ctx.runPending()

proc loadingBoundaryConformance*[R, N](
    backend: string; renderer: R;
    loading: proc(renderer: R; parent: N; body, fallback: proc(): N);
    textOf: proc(node: N): string;
    endFrame: proc() = nil) =
  ## Runs the loading boundary's conformance suite (see the module
  ## documentation) against one renderer: `renderer`, its `Loading`
  ## component `loading`, and `textOf`, which reads the text a node shows.
  ## `backend` names the renderer in the suite's name. `endFrame`, when
  ## given, ends one of the renderer's frames; the suite calls it after
  ## building and after each step of time, so a renderer that drops
  ## detached nodes at a frame's end is tested under that rule.
  mixin createElement, setTextContent, appendChild

  proc label(text: string): N =
    result = renderer.createElement("span")
    renderer.setTextContent(result, text)

  proc bound(read: proc(): string): N =
    ## A node whose text follows `read`, as a View's text binding does.
    let node = renderer.createElement("span")
    createRenderEffect proc() =
      renderer.setTextContent(node, read())
    node

  type Setup = ref object
    ctx: FakeAsyncContext
    svc: ScriptedService
    parent: N
    dispose: proc()
    fallbacks: int

  proc setUp(): Setup =
    result = Setup(ctx: newFakeAsyncContext(),
                   svc: ScriptedService(latencyMs: 10))
    result.ctx.install()
    result.parent = renderer.createElement("div")

  proc frame() =
    if endFrame != nil: endFrame()

  proc advance(s: Setup; ms: int) =
    s.ctx.step(ms)
    frame()

  proc tearDown(s: Setup) =
    if s.dispose != nil: s.dispose()
    s.ctx.uninstall()

  suite "loading boundary conformance: " & backend:
    test "the fallback while loading, the content once ready, in place":
      let s = setUp()
      let q = createSignal("a")
      let av = s.svc.valueOf(proc(): string = q.val)
      createRoot proc(d: proc()) =
        s.dispose = d
        renderer.appendChild(s.parent, label("["))
        loading(renderer, s.parent,
          proc(): N = bound(proc(): string = av.read),
          proc(): N =
            inc s.fallbacks
            label("loading"))
        renderer.appendChild(s.parent, label("]"))
      frame()
      check textOf(s.parent) == "[loading]"
      s.advance(10)
      check textOf(s.parent) == "[" & answerFor("a") & "]"
      check s.fallbacks == 1
      s.tearDown()
      av.dispose()

    test "a re-ask of an answer already shown keeps the content":
      let s = setUp()
      let q = createSignal("a")
      let av = s.svc.valueOf(proc(): string = q.val)
      createRoot proc(d: proc()) =
        s.dispose = d
        loading(renderer, s.parent,
          proc(): N = bound(proc(): string = av.read),
          proc(): N =
            inc s.fallbacks
            label("loading"))
      frame()
      s.advance(10)
      check textOf(s.parent) == answerFor("a")
      # The setter spelled out: in a generic, `q.val = "b"` does not
      # resolve to it.
      `val=`(q, "b")
      check av.pending
      check textOf(s.parent) == answerFor("a")
      s.advance(10)
      check textOf(s.parent) == answerFor("b")
      av.refresh(pending = true)
      check textOf(s.parent) == answerFor("b")
      s.advance(10)
      check textOf(s.parent) == answerFor("b", 2)
      check s.fallbacks == 1
      s.tearDown()
      av.dispose()

    test "content that waits again comes back, its nodes intact, after frames end":
      # Content already shown reads a second value that has no answer yet:
      # the fallback takes the content's place, and the content waits out of
      # the tree. On a renderer that drops detached nodes at a frame's end,
      # it survives only if the renderer's placement step keeps it, so
      # frames end while it waits, and it comes back as the same nodes.
      let s = setUp()
      # Still loading when the content first reads it, long after `first`
      # answered.
      let slow = ScriptedService(latencyMs: 100)
      let first = s.svc.valueOf(proc(): string = "a")
      let second = slow.valueOf(proc(): string = "b")
      let useSecond = createSignal(false)
      var title: N
      var bodies = 0
      createRoot proc(d: proc()) =
        s.dispose = d
        renderer.appendChild(s.parent, label("["))
        loading(renderer, s.parent,
          proc(): N =
            inc bodies
            # A subtree, not one node: what comes back must be all of it.
            let box = renderer.createElement("section")
            title = label("title|")
            renderer.appendChild(box, title)
            renderer.appendChild(box, bound(proc(): string =
              if useSecond.val: second.read else: first.read))
            box,
          proc(): N =
            inc s.fallbacks
            label("loading"))
        renderer.appendChild(s.parent, label("]"))
      frame()
      s.advance(10)
      check textOf(s.parent) == "[title|" & answerFor("a") & "]"
      check s.fallbacks == 1
      check second.loading
      `val=`(useSecond, true)
      check textOf(s.parent) == "[loading]"
      check s.fallbacks == 2
      frame()
      frame()
      check textOf(s.parent) == "[loading]"
      s.advance(100)
      check textOf(s.parent) == "[title|" & answerFor("b") & "]"
      # The node the body built is the one in the tree: a write to it shows.
      renderer.setTextContent(title, "again|")
      check textOf(s.parent) == "[again|" & answerFor("b") & "]"
      frame()
      check textOf(s.parent) == "[again|" & answerFor("b") & "]"
      check bodies == 1
      check s.fallbacks == 2
      s.tearDown()
      first.dispose()
      second.dispose()

    test "a failure goes to the enclosing error boundary":
      let s = setUp()
      s.svc.failures["a"] = "no such page"
      let q = createSignal("a")
      let av = s.svc.valueOf(proc(): string = q.val)
      var errors = 0
      createRoot proc(d: proc()) =
        s.dispose = d
        errorBoundary(renderer, s.parent,
          proc(): N =
            let box = renderer.createElement("section")
            loading(renderer, box,
              proc(): N = bound(proc(): string = av.read),
              proc(): N =
                inc s.fallbacks
                label("loading"))
            box,
          proc(err: ref CatchableError): N =
            inc errors
            label("error: " & err.msg))
      frame()
      check textOf(s.parent) == "loading"
      s.advance(10)
      check textOf(s.parent) == "error: no such page"
      check errors == 1
      check s.fallbacks == 1
      `val=`(q, "b")
      s.advance(10)
      check textOf(s.parent) == answerFor("b")
      check errors == 1
      s.tearDown()
      av.dispose()

    test "nested boundaries: a wait in the outer body shows the outer fallback":
      let s = setUp()
      let outer = s.svc.valueOf(proc(): string = "t")
      let inner = s.svc.valueOf(proc(): string = "a")
      var innerFallbacks = 0
      createRoot proc(d: proc()) =
        s.dispose = d
        loading(renderer, s.parent,
          proc(): N =
            let box = renderer.createElement("article")
            renderer.appendChild(box,
              bound(proc(): string = outer.read & "|"))
            loading(renderer, box,
              proc(): N = bound(proc(): string = inner.read),
              proc(): N =
                inc innerFallbacks
                label("inner"))
            box,
          proc(): N =
            inc s.fallbacks
            label("outer"))
      frame()
      # Both wait: the outer boundary shows its fallback.
      check textOf(s.parent) == "outer"
      s.advance(10)
      check textOf(s.parent) == answerFor("t") & "|" & answerFor("a")
      check s.fallbacks == 1
      s.tearDown()
      outer.dispose()
      inner.dispose()

    test "nested boundaries: the inner one takes the waits under it":
      let s = setUp()
      let ready = s.svc.valueOf(proc(): string = "t")
      s.advance(10)
      check ready.ready
      let inner = s.svc.valueOf(proc(): string = "a")
      var innerFallbacks = 0
      createRoot proc(d: proc()) =
        s.dispose = d
        loading(renderer, s.parent,
          proc(): N =
            let box = renderer.createElement("article")
            renderer.appendChild(box,
              bound(proc(): string = ready.read & "|"))
            loading(renderer, box,
              proc(): N = bound(proc(): string = inner.read),
              proc(): N =
                inc innerFallbacks
                label("inner"))
            box,
          proc(): N =
            inc s.fallbacks
            label("outer"))
      frame()
      check textOf(s.parent) == answerFor("t") & "|inner"
      check s.fallbacks == 0
      check innerFallbacks == 1
      s.advance(10)
      check textOf(s.parent) == answerFor("t") & "|" & answerFor("a")
      check s.fallbacks == 0
      s.tearDown()
      ready.dispose()
      inner.dispose()

    test "a read in the body itself waits, and the body is built once it answers":
      let s = setUp()
      let av = s.svc.valueOf(proc(): string = "a")
      var bodies = 0
      createRoot proc(d: proc()) =
        s.dispose = d
        loading(renderer, s.parent,
          proc(): N =
            inc bodies
            label("built " & av.read),
          proc(): N =
            inc s.fallbacks
            label("loading"))
      frame()
      check textOf(s.parent) == "loading"
      s.advance(10)
      check textOf(s.parent) == "built " & answerFor("a")
      check bodies == 2
      check s.fallbacks == 1
      s.tearDown()
      av.dispose()

    test "an error boundary keeps its content behind the error and brings it back":
      # The error boundary takes its place through the same placement step
      # as the loading boundary (`placeIn`), so a renderer that provides its
      # own step has it used by both: the content stays alive while the
      # error shows, survives the renderer's frame ends, and comes back as
      # the same nodes.
      let s = setUp()
      let failure = createSignal("")
      var bodies, errors = 0
      createRoot proc(d: proc()) =
        s.dispose = d
        renderer.appendChild(s.parent, label("["))
        errorBoundary(renderer, s.parent,
          proc(): N =
            inc bodies
            let box = renderer.createElement("section")
            renderer.appendChild(box, label("built:"))
            renderer.appendChild(box, bound(proc(): string =
              let msg = failure.val
              if msg.len > 0: raise newException(ValueError, msg)
              "content"))
            box,
          proc(err: ref CatchableError): N =
            inc errors
            label("error: " & err.msg))
        renderer.appendChild(s.parent, label("]"))
      frame()
      check textOf(s.parent) == "[built:content]"
      `val=`(failure, "boom")
      check textOf(s.parent) == "[error: boom]"
      frame()
      frame()
      check textOf(s.parent) == "[error: boom]"
      `val=`(failure, "")
      check textOf(s.parent) == "[built:content]"
      frame()
      check textOf(s.parent) == "[built:content]"
      `val=`(failure, "again")
      frame()
      check textOf(s.parent) == "[error: again]"
      `val=`(failure, "")
      frame()
      check textOf(s.parent) == "[built:content]"
      check bodies == 1
      check errors == 2
      s.dispose()
      s.dispose = nil
      frame()
      `val=`(failure, "late")
      check textOf(s.parent) == "[built:content]"
      check errors == 2
      s.tearDown()

    test "after dispose, nothing writes to the tree":
      let s = setUp()
      let q = createSignal("a")
      let av = s.svc.valueOf(proc(): string = q.val)
      createRoot proc(d: proc()) =
        s.dispose = d
        loading(renderer, s.parent,
          proc(): N = bound(proc(): string = av.read),
          proc(): N =
            inc s.fallbacks
            label("loading"))
      frame()
      check textOf(s.parent) == "loading"
      s.dispose()
      s.dispose = nil
      s.advance(10)
      check av.ready
      check textOf(s.parent) == "loading"
      `val=`(q, "b")
      s.advance(10)
      check textOf(s.parent) == "loading"
      check s.fallbacks == 1
      s.tearDown()
      av.dispose()
