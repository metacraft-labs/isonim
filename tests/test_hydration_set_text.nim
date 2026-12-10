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

  test "text equal to the server's, set through the node overload, stays":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("p")
      r.setTextContent(Node(result), "x"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    check serverP.childCount == 1
    stop()

suite "hydrate: adopting server elements through the web renderer":
  test "an element of another tag is not adopted, and counts as a miss":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    startHydration()
    var made: Node
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("div")
      made = Node(result))
    check hydrationMismatches() == 1
    check $Element(made).tagName == "DIV"
    check made.parentNode == container.Node
    stop()

  test "a server child appended through the node overload stays, stale nodes before it go":
    let container = makeServerContainer(
      "<div data-hk=\"1\">stale<b data-hk=\"2\"></b></div>")
    let serverDiv = container.Node.firstChild
    let serverB = serverDiv.firstChild.nextSibling
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("div")
      let b = r.createElement("b")
      r.appendChild(Node(result), Node(b)))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverDiv
    check serverDiv.firstChild == serverB
    check serverB.nextSibling.isNil
    stop()

# `raw` markup while hydrating parses through a template element and compares
# the server's nodes with `isEqualNode`; the shim gains both for this suite.
{.emit: """
(function() {
  var proto = Object.getPrototypeOf(document.createElement('p'));
  if (proto.isEqualNode) return;
  var make = document.createElement;
  document.createElement = function(tag) {
    var el = make.call(document, tag);
    if (String(tag).toLowerCase() === 'template') {
      el.content = make.call(document, '#fragment');
      Object.defineProperty(el, 'innerHTML', {
        set: function(html) { globalThis.__isonimParseInto(el.content, html); }
      });
    }
    return el;
  };
  function equal(a, b) {
    if (!a || !b || a.nodeType !== b.nodeType) return false;
    if (a.nodeType !== 1) return a.data === b.data;
    if (a.localName !== b.localName) return false;
    if (JSON.stringify(a.attributes) !== JSON.stringify(b.attributes)) return false;
    if (a.childNodes.length !== b.childNodes.length) return false;
    for (var i = 0; i < a.childNodes.length; i++)
      if (!equal(a.childNodes[i], b.childNodes[i])) return false;
    return true;
  }
  proto.isEqualNode = function(other) { return equal(this, other); };
  var text = Object.getPrototypeOf(document.createTextNode(''));
  text.isEqualNode = function(other) { return equal(this, other); };
})();
""".}

suite "hydrate: raw markup in an adopted element":
  test "markup equal to the server's keeps the server's nodes, without a miss":
    let container = makeServerContainer(
      "<div data-hk=\"1\"><b>rich</b> text</div>")
    let serverDiv = container.Node.firstChild
    let serverB = serverDiv.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("div")
      r.appendRawHtml(result, "<b>rich</b> text"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverDiv
    check serverDiv.firstChild == serverB
    check $serverDiv.textContent == "rich text"
    check serverDiv.childCount == 2
    stop()

  test "markup that differs replaces the server's nodes and counts a miss":
    let container = makeServerContainer(
      "<div data-hk=\"1\"><b>old</b></div>")
    let serverDiv = container.Node.firstChild
    let serverB = serverDiv.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("div")
      r.appendRawHtml(result, "<b>new</b>"))
    check hydrationMismatches() == 1
    check container.Node.firstChild == serverDiv
    check serverDiv.firstChild != serverB
    check $serverDiv.textContent == "new"
    check serverDiv.childCount == 1
    stop()
