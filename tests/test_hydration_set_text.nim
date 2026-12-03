## Setting an adopted element's text while `hydrate` runs (the web
## renderer's `setTextContent` on an element `hydrate` took over from the
## server's markup):
##
## - text equal to the server's leaves that text in the element after
##   hydration, on the server's element, with no miss
##   (`hydrationMismatches`);
## - different text replaces the server's;
## - an element the server sent empty takes the client's text, and stays
##   empty when the client sets empty text;
## - the `ui(r):` DSL's `text`, which creates a text node, still ends with
##   the client's text in place of the server's.
##
## JS backend only (under Node).
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node
## has no DOM, so `hydration_dom_shim` installs a minimal one before
## anything uses `document` (its header lists what it provides). That is
## all `hydrate` and the web renderer call here; `hydrate`, the web renderer
## and the reactive core are the real ones.

when not defined(js):
  {.error: "test_hydration_set_text must be compiled with the JS backend".}

import hydration_dom_shim

import std/unittest
import isonim/rxcore
import isonim/dsl/ui
import isonim/web/[dom_api, web_renderer, hydration]

proc makeServerContainer(html: string): Element =
  result = document.createElement("div")
  {.emit: ["globalThis.__isonimParseInto(", result, ", ", cstring(html), ");"].}

proc startHydration() =
  ## What the server's hydration script leaves for `hydrate`.
  sharedConfig.context = nil
  sharedConfig.registry = nil
  sharedConfig.done = false
  {.emit: "globalThis._$HY = {events: [], completed: new WeakSet(), r: {}, fe: function() {}};".}

proc hydrateWith(container: Element; build: proc(r: WebRenderer): Element): proc() =
  ## Hydrates `container` with `build`; returns the disposer.
  let r = WebRenderer()
  var stop: proc()
  createRoot proc(d: proc()) =
    stop = d
    hydrate(proc(): Node = Node(build(r)), container)
  stop

proc setTextClient(text: string): proc(r: WebRenderer): Element =
  ## A client that creates the `p` and sets its text by hand, as a binding
  ## or a renderer component does.
  result = proc(r: WebRenderer): Element =
    result = r.createElement("p")
    r.setTextContent(result, text)

proc childCount(n: Node): int =
  var c = n.firstChild
  while not c.isNodeNil:
    inc result
    c = c.nextSibling

suite "hydrate: setTextContent on an adopted element":
  test "text equal to the server's stays after hydration, without a miss":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient("x"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    check serverP.childCount == 1
    stop()

  test "text equal to the server's, then a child appended: both stay":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("p")
      r.setTextContent(result, "x")
      r.appendChild(result, r.createTextNode("!")))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x!"
    stop()

  test "different text replaces the server's":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient("y"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "y"
    check serverP.childCount == 1
    stop()

  test "an element the server sent empty takes the client's text":
    let container = makeServerContainer("<p data-hk=\"1\"></p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient("x"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    stop()

  test "an element the server sent empty stays empty with empty text":
    let container = makeServerContainer("<p data-hk=\"1\"></p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient(""))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check serverP.childCount == 0
    stop()

  test "the DSL's text replaces the server's text node with the client's":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    let serverText = serverP.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      ui(r):
        p: text "x")
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    check serverP.childCount == 1
    check serverP.firstChild != serverText
    stop()
