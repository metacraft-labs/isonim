## The loading boundary on the server and in hydration
## (`isonim/ssr/loading`'s `ssrLoading`, the web renderer's `Loading` in
## `isonim/web/loading`):
##
## - `renderToString` emits the boundary's fallback while the value read in
##   its body has no answer, and the content when the answer (or a declared
##   placeholder) is known at render time; a failure is not rendered as the
##   fallback, it propagates; the hydration keys of what follows the
##   boundary do not depend on which of the two it rendered; outside a
##   hydratable render it emits no keys.
## - On the JS backend, `hydrate` adopts the server's fallback without a
##   miss (`hydrationMismatches`), the elements after the boundary too, and
##   swaps in the content when the value answers on the client; it adopts
##   the server's content when both sides have the answer; and when the
##   server sent the fallback but the client already has the answer, the
##   content is built without a miss and the server's fallback is dropped;
##   and when the server sent the content but the client has no answer yet,
##   the fallback is built without a miss and the server's content dropped.
##   A positive control shows the miss count does see a boundary that does
##   not take the server's keys.
##
## Runs on the C backend (the server half) and on JS under Node (both).
##
## MOCK POLICY (workspace rule: every mock justified in the header). Two
## stand-ins. (1) The recording service (`helpers/async_recording_service`):
## futures settled by timers on the nim-everywhere clock, driven by
## `FakeAsyncContext` (on JS, futures that answer at the next drain), so a
## test chooses whether a value has its answer when the page is rendered and
## when it is hydrated. (2) On JS, Node has no DOM, so a minimal DOM shim
## (`helpers/ssr_dom_shim`, imported before anything uses `document`):
## elements, text and comment nodes with the tree operations, attributes,
## `querySelectorAll` for the one selector hydration uses (`*[data-hk]`), a
## `textContent` that reads the subtree in tree order, and a small HTML
## parser for the server's markup, which is all `hydrate` and the web
## renderer call here. The server renderer, `hydrate`, the web renderer, the
## async value, the reactive core and the boundary are the real ones.

import std/[options, strutils, tables, unittest]

import nim_everywhere
import isonim/core/[signals, owner, computation, graph]
import isonim/services/async_value
import isonim/ssr/[renderer, markers, escape, loading]
import isonim/dsl/ui

import helpers/async_recording_service

when defined(js):
  import helpers/ssr_dom_shim

  import std/jsffi
  import isonim/rxcore
  import isonim/web/[dom_api, web_renderer, hydration]
  import isonim/web/loading as webLoading

proc fetchOf(svc: RecordingService): proc(q: string): PlatformFuture[string] =
  result = proc(q: string): PlatformFuture[string] = svc.fetch(q)

proc knownAs(answer: string): proc(q: string): Option[string] =
  result = proc(q: string): Option[string] = some(answer)

proc serverPage(av: AsyncValue[string]): string =
  ## The page every test renders: a boundary between keyed siblings. The
  ## body reads the value as a View does when it renders it.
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

suite "loading boundary: renderToString":
  test "renderToString emits the fallback while the value has no answer":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let av = createAsync(proc(): string = "a", svc.fetchOf)
    check av.loading
    let html = serverPage(av)
    # The boundary takes one key of the page's count (3); its parts are
    # keyed under it ("3f" for the fallback, "3c" for the content), so the
    # element after it has the same key whichever part was rendered.
    check html == "<section data-hk=\"1\"><div data-hk=\"2\">" &
      "<span data-hk=\"3f1\">loading</span></div>" &
      "<p data-hk=\"4\">after</p></section>"
    av.dispose()

  test "renderToString emits the content when the answer is known":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let av = createAsync(proc(): string = "a", svc.fetchOf,
                         known = knownAs("Hi"))
    check av.ready
    check serverPage(av) == "<section data-hk=\"1\"><div data-hk=\"2\">" &
      "<span data-hk=\"3c1\">Hi</span></div>" &
      "<p data-hk=\"4\">after</p></section>"
    av.dispose()

  test "a declared placeholder renders as the content":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let av = createAsync(proc(): string = "a", svc.fetchOf,
                         placeholder = some("..."))
    check av.loading
    check "<span data-hk=\"3c1\">...</span>" in serverPage(av)
    av.dispose()

  test "a failure is not rendered as the fallback":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    svc.failures["a"] = "no such page"
    let av = createAsync(proc(): string = "a", svc.fetchOf)
    ctx.step(10)
    check av.status == AsyncStatus.failed
    var failure = ""
    try:
      discard serverPage(av)
    except AsyncValueError as e:
      failure = e.msg
    check failure == "no such page"
    av.dispose()

  test "outside a hydratable render the boundary emits no keys":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let av = createAsync(proc(): string = "a", svc.fetchOf)
    var html = ""
    let body = proc(): string =
      ui:
        span: text av.read
    let fallback = proc(): string =
      ui:
        span: text "loading"
    createRoot proc(d: proc()) =
      html = ssrLoading(body, fallback)
      d()
    check html == "<span>loading</span>"
    check not hydrationKeysActive()
    av.dispose()

when defined(js):
  proc clientPage(r: WebRenderer; av: AsyncValue[string];
                  boundary: proc(r: WebRenderer; parent: Element;
                                 body, fallback: proc(): Element)): Element =
    ## The client's build of `serverPage`, element for element.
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
            boundary(r, host, body, fallback)
        p: text "after"

  proc hydratePage(container: Element; av: AsyncValue[string];
                   boundary = webLoading.Loading): proc() =
    ## Hydrates `container` with `clientPage`; returns the disposer.
    let r = WebRenderer()
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      hydrate(proc(): Node = Node(clientPage(r, av, boundary)), container)
    stop

  suite "loading boundary: hydrate":
    test "hydrate adopts the server's fallback without a miss, then shows the content":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let serverValue = createAsync(proc(): string = "a", svc.fetchOf)
      let container = makeServerContainer(serverPage(serverValue))
      serverValue.dispose()
      let section = container.Node.firstChild
      let tdivNode = section.child(0)
      let serverFallback = tdivNode.firstChild
      let after = section.child(1)
      check $Node(serverFallback).textContent == "loading"

      startHydration()
      let clientValue = createAsync(proc(): string = "a",
                                    newRecordingService().fetchOf)
      check clientValue.loading
      let stop = hydratePage(container, clientValue)
      check hydrationMismatches() == 0
      # The server's nodes, adopted: the same section, fallback and sibling.
      check container.Node.firstChild == section
      check tdivNode.firstChild == serverFallback
      check section.child(1) == after
      check $Node(container).textContent == "loadingafter"
      ctx.step(10)
      check clientValue.ready
      check $Node(tdivNode).textContent == answerFor("a", 1)
      check tdivNode.firstChild != serverFallback
      check section.child(1) == after
      check $Node(container).textContent == answerFor("a", 1) & "after"
      stop()
      clientValue.dispose()

    test "hydrate adopts the server's content when both sides have the answer":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let serverValue = createAsync(proc(): string = "a", svc.fetchOf,
                                    known = knownAs("Hi"))
      let container = makeServerContainer(serverPage(serverValue))
      serverValue.dispose()
      let section = container.Node.firstChild
      let tdivNode = section.child(0)
      let serverContent = tdivNode.firstChild
      let after = section.child(1)

      startHydration()
      let clientValue = createAsync(proc(): string = "a",
                                    newRecordingService().fetchOf,
                                    known = knownAs("Hi"))
      let stop = hydratePage(container, clientValue)
      check hydrationMismatches() == 0
      check tdivNode.firstChild == serverContent
      check section.child(1) == after
      check $Node(container).textContent == "Hiafter"
      stop()
      clientValue.dispose()

    test "the server sent the fallback, the client has the answer: content, no miss":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let serverValue = createAsync(proc(): string = "a", svc.fetchOf)
      let container = makeServerContainer(serverPage(serverValue))
      serverValue.dispose()
      let section = container.Node.firstChild
      let tdivNode = section.child(0)
      let after = section.child(1)

      startHydration()
      let clientValue = createAsync(proc(): string = "a",
                                    newRecordingService().fetchOf,
                                    known = knownAs("Hi"))
      let stop = hydratePage(container, clientValue)
      check hydrationMismatches() == 0
      check section.child(1) == after
      # The content in the boundary's place; the server's fallback is gone.
      check $Node(tdivNode).textContent == "Hi"
      check tdivNode.firstChild.nextSibling.isNil
      stop()
      clientValue.dispose()

    test "positive control: a boundary that does not take the server's keys misses":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let serverValue = createAsync(proc(): string = "a", svc.fetchOf)
      let container = makeServerContainer(serverPage(serverValue))
      serverValue.dispose()

      startHydration()
      let clientValue = createAsync(proc(): string = "a",
                                    newRecordingService().fetchOf)
      let unkeyed = proc(r: WebRenderer; parent: Element;
                         body, fallback: proc(): Element) =
        loadingBoundary(body, fallback, placeIn(r, parent))
      let stop = hydratePage(container, clientValue, unkeyed)
      check hydrationMismatches() > 0
      stop()
      clientValue.dispose()

    test "the server sent the content, the client is loading: fallback, no miss":
      # The client has no answer yet (the server's was not handed over): the
      # boundary shows its fallback, built anew, the server's content is
      # dropped, and the content comes back once the value answers.
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let svc = newRecordingService()
      let serverValue = createAsync(proc(): string = "a", svc.fetchOf,
                                    known = knownAs("Hi"))
      let container = makeServerContainer(serverPage(serverValue))
      serverValue.dispose()
      let section = container.Node.firstChild
      let tdivNode = section.child(0)
      let serverContent = tdivNode.firstChild
      let after = section.child(1)
      check $Node(serverContent).textContent == "Hi"

      startHydration()
      let clientValue = createAsync(proc(): string = "a",
                                    newRecordingService().fetchOf)
      check clientValue.loading
      let stop = hydratePage(container, clientValue)
      check hydrationMismatches() == 0
      check section.child(1) == after
      check $Node(tdivNode).textContent == "loading"
      check tdivNode.firstChild != serverContent
      check tdivNode.firstChild.nextSibling.isNil
      ctx.step(10)
      check clientValue.ready
      check $Node(tdivNode).textContent == answerFor("a", 1)
      check tdivNode.firstChild.nextSibling.isNil
      check section.child(1) == after
      stop()
      clientValue.dispose()
