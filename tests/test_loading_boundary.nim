## The loading boundary (`isonim/core/loading`, the MockRenderer's
## `Loading` in `isonim/testing/mock_loading`) over async values read with
## `read`, under fake time: the fallback shows while a value read under the
## boundary has no answer; the content shows once it has; a new question
## for an answer already shown keeps the content (no fallback is built);
## a failure goes to the enclosing error boundary, not to the loading
## fallback, and each failure (even with the same message as the last)
## reaches it as an error of its own, shared by its readers; the inner of two nested boundaries takes its own waits; and
## after the boundary is disposed nothing writes to the tree. Also: a read
## in the body itself (not in a computation) waits and the body is built
## again once the value answers; a read outside any boundary fails with
## `NotReadyError`; `onError` handlers and error boundaries between the read
## and the loading boundary pass the wait on; a declared placeholder is
## shown rather than the fallback. The last suite drives the core boundary
## (`loadingBoundary`) directly, with string nodes and waits raised by hand:
## the content waits for every computation that waited, a disposed waiter
## does not hold the fallback, and a body that fails shows nothing.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Two
## stand-ins. (1) One recording service (`helpers/async_recording_service`):
## its futures are real `Deferred`s settled by timers on the nim-everywhere
## clock, driven by `FakeAsyncContext` (on JS, futures that answer at the
## next drain, see its header); it also scripts failures and latencies per
## question, which is what these tests need to choose when each value
## answers. (2) `MockRenderer`, the in-memory renderer the framework ships
## for headless tests: the boundary's behaviour is what it puts in the tree,
## and the tree is what the assertions read. The same scenarios run over the
## web renderer in `tests/conformance`. The reactive core, the async value,
## the error boundary and the loading boundary are the real ones.

import std/[options, tables, unittest]

import nim_everywhere
import isonim/core/[signals, owner, computation, graph, loading, batch]
import isonim/services/async_value
import isonim/dsl/components
import isonim/testing/[mock_dom, mock_loading]

import helpers/async_recording_service

type Probe = ref object
  ## What a test watches: the boundary's place and how often each part
  ## was built.
  r: MockRenderer
  parent: MockNode
  fallbacks: int
  bodies: int
  dispose: proc()

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc label(p: Probe; text: string): MockNode =
  result = p.r.createElement("span")
  p.r.setTextContent(result, text)

proc bound(p: Probe; read: proc(): string): MockNode =
  ## A span whose text follows `read`, as a View's text binding does.
  let node = p.r.createElement("span")
  let r = p.r
  createRenderEffect proc() =
    r.setTextContent(node, read())
  node

proc mountLoading(av: AsyncValue[string]): Probe =
  ## A root holding one loading boundary whose content shows `av.read`.
  let p = Probe(r: MockRenderer())
  p.parent = p.r.createElement("div")
  createRoot proc(d: proc()) =
    p.dispose = d
    Loading(p.r, p.parent,
      proc(): MockNode =
        inc p.bodies
        p.bound(proc(): string = av.read),
      proc(): MockNode =
        inc p.fallbacks
        p.label("loading"))
  p

proc text(p: Probe): string = textContent(p.parent)

suite "loading boundary":
  test "the fallback shows while loading, the content once ready":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = mountLoading(av)
    check p.text == "loading"
    check p.fallbacks == 1
    check p.bodies == 1
    check p.parent.children.len == 1
    ctx.step(10)
    check p.text == answerFor("a", 1)
    check p.parent.children.len == 1
    check p.fallbacks == 1
    # The content was built once and kept alive behind the fallback.
    check p.bodies == 1
    p.dispose()
    av.dispose()

  test "a re-ask of an answer already shown keeps the content":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = mountLoading(av)
    ctx.step(10)
    check p.text == answerFor("a", 1)
    # A new question: pending, the old answer stays shown, no fallback.
    q.val = "b"
    check av.pending
    check p.text == answerFor("a", 1)
    check p.fallbacks == 1
    ctx.step(10)
    check p.text == answerFor("b", 1)
    # A refresh that shows the wait: pending as well.
    av.refresh(pending = true)
    check av.pending
    check p.text == answerFor("b", 1)
    ctx.step(10)
    check p.text == answerFor("b", 2)
    # A quiet refresh: ready all along.
    av.refresh()
    check p.text == answerFor("b", 2)
    ctx.step(10)
    check p.text == answerFor("b", 3)
    check p.fallbacks == 1
    check p.bodies == 1
    p.dispose()
    av.dispose()

  test "a first load after nothing was asked shows the fallback again":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal(some("a"))
    let av = createAsync(proc(): Option[string] = q.val,
      proc(question: Option[string]): PlatformFuture[string] =
        svc.fetch(question.get))
    let p = mountLoading(av)
    ctx.step(10)
    check p.text == answerFor("a", 1)
    q.val = none(string)        # idle: nothing to wait for, default value
    check p.text == ""
    q.val = some("b")           # a first load again: no answer to keep
    check av.loading
    check p.text == "loading"
    check p.fallbacks == 2
    ctx.step(10)
    check p.text == answerFor("b", 1)
    p.dispose()
    av.dispose()

  test "a failure goes to the enclosing error boundary, not the fallback":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["a"] = "no such page"
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = Probe(r: MockRenderer())
    p.parent = p.r.createElement("div")
    var caught: seq[ref CatchableError]
    var errorFallbacks = 0
    createRoot proc(d: proc()) =
      p.dispose = d
      errorBoundary(p.r, p.parent,
        proc(): MockNode =
          let box = p.r.createElement("section")
          Loading(p.r, box,
            proc(): MockNode =
              inc p.bodies
              p.bound(proc(): string = av.read),
            proc(): MockNode =
              inc p.fallbacks
              p.label("loading"))
          box,
        proc(err: ref CatchableError): MockNode =
          inc errorFallbacks
          caught.add err
          p.label("error: " & err.msg))
    check p.text == "loading"
    check errorFallbacks == 0
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check p.text == "error: no such page"
    check errorFallbacks == 1
    check caught.len == 1
    check caught[0] of AsyncValueError
    check p.fallbacks == 1      # the loading fallback was not built again
    # A new question recovers once it answers. While it waits, the failed
    # reader has not yet run without failing, so the error stays shown (the
    # error boundary's rule for coming back) and the wait goes to the
    # loading boundary, which is inside the error boundary's content.
    q.val = "b"
    check av.loading
    check p.text == "error: no such page"
    ctx.step(10)
    check p.text == answerFor("b", 1)
    check errorFallbacks == 1
    p.dispose()
    av.dispose()

  test "each failure reaches the error boundary as an error of its own":
    # Two failures in a row with the same message are two failures: each
    # shows the error boundary's fallback again. The readers of one failure
    # share its error, so the boundary shows it once.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["a"] = "no such page"
    svc.failures["b"] = "no such page"
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = Probe(r: MockRenderer())
    p.parent = p.r.createElement("div")
    var caught: seq[ref CatchableError]
    createRoot proc(d: proc()) =
      p.dispose = d
      errorBoundary(p.r, p.parent,
        proc(): MockNode =
          let box = p.r.createElement("section")
          Loading(p.r, box,
            proc(): MockNode =
              let both = p.r.createElement("p")
              p.r.appendChild(both, p.bound(proc(): string = av.read))
              p.r.appendChild(both, p.bound(proc(): string = av.read))
              both,
            proc(): MockNode = p.label("loading"))
          box,
        proc(err: ref CatchableError): MockNode =
          caught.add err
          p.label("error " & $caught.len & ": " & err.msg))
    ctx.step(10)
    check caught.len == 1       # two readers, one failure: one fallback
    check p.text == "error 1: no such page"
    # A new question that fails with the same message.
    q.val = "b"
    ctx.step(10)
    check av.status == AsyncStatus.failed
    check caught.len == 2
    check p.text == "error 2: no such page"
    # The same question asked again, failing again.
    av.refresh(pending = true)
    ctx.step(10)
    check caught.len == 3
    check p.text == "error 3: no such page"
    if caught.len == 3:
      check caught[0] != caught[1]
      check caught[1] != caught[2]
      check caught[0] of AsyncValueError and caught[2] of AsyncValueError
    p.dispose()
    av.dispose()

  test "nested boundaries: the inner one takes its own waits":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let title = createAsync(proc(): string = "t",
      proc(question: string): PlatformFuture[string] = svc.fetch(question),
      known = proc(question: string): Option[string] = some("Title"))
    let q = createSignal("body")
    let body = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = Probe(r: MockRenderer())
    p.parent = p.r.createElement("div")
    var innerFallbacks = 0
    createRoot proc(d: proc()) =
      p.dispose = d
      Loading(p.r, p.parent,
        proc(): MockNode =
          let box = p.r.createElement("article")
          p.r.appendChild(box, p.bound(proc(): string = title.read & "|"))
          Loading(p.r, box,
            proc(): MockNode = p.bound(proc(): string = body.read),
            proc(): MockNode =
              inc innerFallbacks
              p.label("inner loading"))
          box,
        proc(): MockNode =
          inc p.fallbacks
          p.label("outer loading"))
    check p.text == "Title|inner loading"
    check p.fallbacks == 0
    check innerFallbacks == 1
    ctx.step(10)
    check p.text == "Title|" & answerFor("body", 1)
    check p.fallbacks == 0
    check innerFallbacks == 1
    p.dispose()
    title.dispose()
    body.dispose()

  test "after dispose, nothing writes to the tree":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = mountLoading(av)
    check p.text == "loading"
    let shown = p.parent.children[0]
    p.dispose()
    ctx.step(10)                # the answer arrives after the unmount
    check av.ready
    check p.parent.children.len == 1
    check p.parent.children[0] == shown
    check p.text == "loading"
    check textContent(shown) == "loading"
    q.val = "b"
    ctx.step(10)
    check p.text == "loading"
    check p.bodies == 1
    check p.fallbacks == 1
    av.dispose()

  test "a read in the body itself waits, and the body is built once it answers":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = Probe(r: MockRenderer())
    p.parent = p.r.createElement("div")
    createRoot proc(d: proc()) =
      p.dispose = d
      Loading(p.r, p.parent,
        proc(): MockNode =
          inc p.bodies
          p.label("static " & av.read),     # read once, at construction
        proc(): MockNode =
          inc p.fallbacks
          p.label("loading"))
    check p.text == "loading"
    check p.bodies == 1
    ctx.step(10)
    check p.text == "static " & answerFor("a", 1)
    check p.bodies == 2
    check p.fallbacks == 1
    check p.parent.children.len == 1
    # Built: a later question does not rebuild the body (its read was
    # untracked) and shows no fallback.
    q.val = "b"
    ctx.step(10)
    check p.bodies == 2
    check p.fallbacks == 1
    p.dispose()
    av.dispose()

  test "a read with no loading boundary above it fails":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let av = createAsync(proc(): string = "a", svc.fetchOf)
    expect NotReadyError:
      discard av.read
    var stop: proc()
    expect NotReadyError:
      createRoot proc(d: proc()) =
        stop = d
        createEffect proc() =
          discard av.read
    stop()
    ctx.step(10)
    check av.read == answerFor("a", 1)
    av.dispose()

  test "onError and an error boundary inside the loading boundary pass the wait on":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val, svc.fetchOf)
    let p = Probe(r: MockRenderer())
    p.parent = p.r.createElement("div")
    var handled: seq[ref CatchableError]
    var errorFallbacks = 0
    createRoot proc(d: proc()) =
      p.dispose = d
      Loading(p.r, p.parent,
        proc(): MockNode =
          let box = p.r.createElement("section")
          errorBoundary(p.r, box,
            proc(): MockNode =
              # In a root of its own, so that `onError` does not replace
              # the error boundary's handler on the body's root.
              var node: MockNode
              createRoot proc(d: proc()) =
                onError proc(err: ref CatchableError) = handled.add err
                node = p.bound(proc(): string = av.read)
              node,
            proc(err: ref CatchableError): MockNode =
              inc errorFallbacks
              p.label("error"))
          box,
        proc(): MockNode =
          inc p.fallbacks
          p.label("loading"))
    check p.text == "loading"
    check handled.len == 0
    check errorFallbacks == 0
    ctx.step(10)
    check p.text == answerFor("a", 1)
    check handled.len == 0
    check errorFallbacks == 0
    p.dispose()
    av.dispose()

  test "a declared placeholder is shown rather than the fallback":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let av = createAsync(proc(): string = "a", svc.fetchOf,
                         placeholder = some("..."))
    let p = mountLoading(av)
    check av.loading
    check p.text == "..."
    check p.fallbacks == 0
    ctx.step(10)
    check p.text == answerFor("a", 1)
    p.dispose()
    av.dispose()

type
  Slot = ref object
  Handle = distinct Slot
    ## A node handle without `==` of its own, as Cocoa's and UIKit's are
    ## (there a distinct Objective-C object pointer; a distinct ref here,
    ## so the test runs on the JS backend too).
  HandleRenderer = ref object
    ## Children of the one parent, in order.
    children: seq[Slot]

proc appendChild(r: HandleRenderer; parent, child: Handle) =
  r.children.add Slot(child)

proc insertBefore(r: HandleRenderer; parent, child, reference: Handle) =
  # A node is in the tree at most once: inserting one that is already there
  # moves it, as a view or DOM node does.
  let was = r.children.find(Slot(child))
  if was >= 0: r.children.delete(was)
  let at = r.children.find(Slot(reference))
  r.children.insert(Slot(child), if at < 0: r.children.len else: at)

proc removeChild(r: HandleRenderer; parent, child: Handle) =
  let at = r.children.find(Slot(child))
  if at >= 0: r.children.delete(at)

suite "placeIn":
  ## `placeIn` is the `display` a renderer hands to `loadingBoundary`, and
  ## any boundary-like code of a renderer or an application may use it too,
  ## so it is checked on its own: a node taking its own place keeps it.
  proc tags(parent: MockNode): seq[string] =
    for c in parent.children: result.add c.tag

  test "displaying the node already shown keeps it in its place":
    let r = MockRenderer()
    let parent = r.createElement("div")
    r.appendChild(parent, r.createElement("i"))
    let display = placeIn(r, parent)
    display(r.createElement("span"))          # the first node is appended
    r.appendChild(parent, r.createElement("b"))
    check tags(parent) == @["i", "span", "b"]
    let content = r.createElement("p")
    display(content)
    check tags(parent) == @["i", "p", "b"]
    display(content)
    check tags(parent) == @["i", "p", "b"]
    check content.parent == parent
    # The node still shown is the one in the tree, so the next display
    # takes its place among the siblings rather than going after them.
    let next = r.createElement("em")
    display(next)
    check tags(parent) == @["i", "em", "b"]
    check content.parent.isNil

  test "a fallback that is the content node itself is shown once":
    # A boundary whose fallback and content are the same node: showing one
    # after the other is that node taking its own place.
    let r = MockRenderer()
    let parent = r.createElement("div")
    let display = placeIn(r, parent)
    let same = r.createElement("span")
    display(same)        # the fallback
    display(same)        # the content, the very same node
    check parent.children.len == 1 and parent.children[0] == same
    check same.parent == parent

  test "a node handle without == of its own is compared by identity":
    let r = HandleRenderer()
    let parent = Handle(Slot())
    let a = Handle(Slot())
    let b = Handle(Slot())
    let display = placeIn(r, parent)
    display(a)
    display(a)
    check r.children.len == 1 and r.children[0] == Slot(a)
    display(b)
    check r.children.len == 1 and r.children[0] == Slot(b)

# The core boundary driven directly, with string nodes and a wait raised by
# hand: a read that is not ready raises `NotReadyError` after reading its
# signal, so the computation runs again when it turns ready (what an async
# value's `read` does).

proc waitFor(ready: Signal[bool]) =
  if not ready.val: raise newException(NotReadyError, "not ready")

type Shown = ref object
  ## Every node the boundary displayed, in order.
  nodes: seq[string]
  fallbacks: int

proc displayInto(s: Shown): proc(node: string) =
  result = proc(node: string) = s.nodes.add node

proc fallbackOf(s: Shown): proc(): string =
  result = proc(): string =
    inc s.fallbacks
    "fallback"

suite "loading boundary core":
  test "the content waits for every computation that waited":
    let r1 = createSignal(false)
    let r2 = createSignal(false)
    let shown = Shown()
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      loadingBoundary(
        proc(): string =
          createRenderEffect proc() = waitFor(r1)
          createRenderEffect proc() = waitFor(r2)
          "content",
        shown.fallbackOf, shown.displayInto)
    check shown.nodes == @["fallback"]
    r1.val = true
    check shown.nodes == @["fallback"]
    r2.val = true
    check shown.nodes == @["fallback", "content"]
    dispose()

  test "a waiting computation that is disposed does not hold the fallback":
    # Its branch is removed while it waits; once the other waiting
    # computation runs without waiting, the content shows.
    let branch = createSignal(true)
    let r1 = createSignal(false)
    let r2 = createSignal(false)
    let shown = Shown()
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      loadingBoundary(
        proc(): string =
          createRenderEffect proc() =
            if branch.val:
              createRenderEffect proc() = waitFor(r1)
          createRenderEffect proc() = waitFor(r2)
          "content",
        shown.fallbackOf, shown.displayInto)
    check shown.nodes == @["fallback"]
    branch.val = false
    check shown.nodes == @["fallback"]
    r2.val = true
    check shown.nodes == @["fallback", "content"]
    dispose()

  test "a body that fails after a read waited shows nothing":
    # The construction error propagates; the boundary's place gets neither
    # the content nor the fallback.
    let ready = createSignal(false)
    let shown = Shown()
    var caught: ref CatchableError
    createRoot proc(d: proc()) =
      try:
        loadingBoundary(
          proc(): string =
            createRenderEffect proc() = waitFor(ready)
            raise newException(ValueError, "construction failed"),
          shown.fallbackOf, shown.displayInto)
      except ValueError as e:
        caught = e
      d()
    check caught != nil
    check caught.msg == "construction failed"
    check shown.nodes.len == 0
    check shown.fallbacks == 0

  test "a second wait while the fallback shows does not build it again":
    let gate = createSignal(false)
    let r1 = createSignal(false)
    let r2 = createSignal(false)
    let shown = Shown()
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      loadingBoundary(
        proc(): string =
          createRenderEffect proc() = waitFor(r1)
          createRenderEffect proc() =
            if gate.val: waitFor(r2)
          "content",
        shown.fallbackOf, shown.displayInto)
    check shown.nodes == @["fallback"]
    gate.val = true
    check shown.fallbacks == 1
    check shown.nodes == @["fallback"]
    r1.val = true
    r2.val = true
    check shown.nodes == @["fallback", "content"]
    dispose()

  test "the fallback is disposed when the content shows":
    let ready = createSignal(false)
    let shown = Shown()
    var fallbackCleanups = 0
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      loadingBoundary(
        proc(): string =
          createRenderEffect proc() = waitFor(ready)
          "content",
        proc(): string =
          onCleanup proc() = inc fallbackCleanups
          "fallback",
        shown.displayInto)
    check shown.nodes == @["fallback"]
    check fallbackCleanups == 0
    ready.val = true
    check shown.nodes == @["fallback", "content"]
    check fallbackCleanups == 1
    dispose()
    check fallbackCleanups == 1

  test "a body built again after its own wait forgets the reads of the first build":
    # The first build waits twice: in a computation, then in the body itself.
    # That build is discarded, so once both values are ready the second build
    # shows its content.
    let r1 = createSignal(false)
    let r2 = createSignal(false)
    let shown = Shown()
    var bodies = 0
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      loadingBoundary(
        proc(): string =
          inc bodies
          createRenderEffect proc() = waitFor(r1)
          if not r2.val:
            let wait = newException(NotReadyError, "body waits")
            wait.waiting = proc(): bool = not r2.val
            raise wait
          "content",
        shown.fallbackOf, shown.displayInto)
    check shown.nodes == @["fallback"]
    check bodies == 1
    batch proc() =
      r1.val = true
      r2.val = true
    check bodies == 2
    check shown.nodes == @["fallback", "content"]
    dispose()
