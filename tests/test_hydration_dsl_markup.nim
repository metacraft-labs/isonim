## Hydrating markup the `ui:` DSL wrote with an inline event-handler
## attribute or a `fragment:`, with the same block compiled for the client
## (`ui(r):`):
##
## - a string `on*` attribute stays on the adopted element with the
##   server's value, gets no listener, and costs no miss;
## - a proc `on*` value is still a listener after hydration, also next to an
##   inline handler on the same element;
## - a fragment's children (nested fragments, a loop inside one) are
##   adopted in order, without a miss, as the children of the element
##   around the fragment;
## - the string backend, compiled to JS, takes keys in document order when
##   a loop or a branch follows an earlier sibling: it writes the same bytes
##   as under C (`fixtures/ssr_key_order.nim`, also asserted by
##   `test_dsl_ssr.nim`).
## - a `when` inside an element renders the branch chosen at compile time on
##   both sides, so the client adopts the server's elements without a miss.
##
## JS backend only (under Node).
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node
## has no DOM, so `hydration_dom_shim` installs a minimal one (see its
## header); it records which events got a listener instead of dispatching
## them. `hydrate`, the web renderer, the server renderer and the reactive
## core are the real ones.

when not defined(js):
  {.error: "test_hydration_dsl_markup must be compiled with the JS backend".}

import hydration_dom_shim
import std/unittest
import isonim/rxcore
import isonim/dsl/ui
import isonim/ssr/[renderer, escape]
import isonim/web/[dom_api, web_renderer, hydration]
import fixtures/ssr_key_order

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

proc listenerTypes(n: Node): seq[string] =
  ## The events the shim saw a listener added for, in order.
  var count: int
  {.emit: [count, " = (", n, ".__isonimListenerTypes || []).length;"].}
  for i in 0 ..< count:
    var t: cstring
    {.emit: [t, " = ", n, ".__isonimListenerTypes[", i, "];"].}
    result.add $t

proc attr(n: Node; name: string): string =
  let v = Element(n).getAttribute(cstring(name))
  if v.isNil: "<absent>" else: $v

proc children(n: Node): seq[Node] =
  var c = n.firstChild
  while not c.isNodeNil:
    result.add c
    c = c.nextSibling

proc formServer(): string =
  renderToString(proc(): string =
    ui:
      form(action = "/delete", onsubmit = "return confirm('Sure?')"):
        button(`type` = "submit"): text "Delete")

proc formClient(r: WebRenderer): Element =
  ui(r):
    form(action = "/delete", onsubmit = "return confirm('Sure?')"):
      button(`type` = "submit"): text "Delete"

suite "hydrate: inline event-handler attributes":
  test "a string literal stays the server's attribute, without a listener or a miss":
    let html = formServer()
    check html == "<form data-hk=\"1\" action=\"/delete\" onsubmit=\"return confirm('Sure?')\">" &
      "<button data-hk=\"2\" type=\"submit\">Delete</button></form>"
    let container = makeServerContainer(html)
    let serverForm = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, formClient)
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverForm
    check serverForm.attr("onsubmit") == "return confirm('Sure?')"
    check serverForm.listenerTypes.len == 0
    stop()

  test "a string expression is an attribute on both sides, not a listener":
    let target = "/apps/a"
    let script = "go(this.dataset.target)"
    let html = renderToString(proc(): string =
      ui:
        button(`data-target` = target, onclick = script): text "Go")
    check html == "<button data-hk=\"1\" data-target=\"/apps/a\" onclick=\"go(this.dataset.target)\">Go</button>"
    let container = makeServerContainer(html)
    let serverButton = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      ui(r):
        button(`data-target` = target, onclick = script): text "Go")
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverButton
    check serverButton.attr("onclick") == "go(this.dataset.target)"
    check serverButton.listenerTypes.len == 0
    stop()

  test "a proc value is still a listener, also beside an inline handler":
    var clicks = 0
    let html = renderToString(proc(): string =
      ui:
        input(`type` = "checkbox", onchange = "this.form.submit()",
              onclick = proc() = inc clicks))
    check html == "<input data-hk=\"1\" type=\"checkbox\" onchange=\"this.form.submit()\" />"
    let container = makeServerContainer(html)
    let serverInput = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      ui(r):
        input(`type` = "checkbox", onchange = "this.form.submit()",
              onclick = proc() = inc clicks))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverInput
    check serverInput.attr("onchange") == "this.form.submit()"
    check serverInput.attr("onclick") == "<absent>"
    check serverInput.listenerTypes == @["click"]
    stop()

suite "hydrate: fragments":
  test "a fragment's children are adopted in order as the parent's children":
    ## The server's markup is rendered here, under JS, by the same block as
    ## `test_dsl_ssr.nim` renders under C ("the markup the hydration test
    ## adopts"); both check the same bytes.
    let items = @["b", "c"]
    let html = fragmentInList(items)
    check html == fragmentInListMarkup
    let container = makeServerContainer(html)
    let serverList = container.Node.firstChild
    let serverItems = serverList.children
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      ui(r):
        ul:
          li: text "a"
          fragment:
            for it in items:
              let shown = it
              li: text shown
            fragment:
              li: text "d"
          li: text "e")
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverList
    check serverList.children == serverItems
    var texts: seq[string]
    for li in serverList.children: texts.add $li.textContent
    check texts == @["a", "b", "c", "d", "e"]
    stop()

suite "renderToString under JS: keys in document order":
  ## The same blocks and bytes as `test_dsl_ssr.nim` under C.
  test "a loop after a sibling":
    check loopAfterSibling(@["b", "c"]) == loopAfterSiblingMarkup

  test "an if after a sibling, either branch":
    check ifAfterSibling(true) == ifTakenMarkup
    check ifAfterSibling(false) == ifElseMarkup

  test "a case after a sibling, a branch holding a loop":
    check caseAfterSibling(kokFirst, @["b", "c"]) == caseFirstMarkup
    check caseAfterSibling(kokSecond, @["b", "c"]) == caseSecondMarkup

  test "a loop after a sibling in a root fragment":
    check rootFragmentLoop(@["b", "c"]) == rootFragmentLoopMarkup

  test "a loop in a fragment inside an element":
    check fragmentInList(@["b", "c"]) == fragmentInListMarkup

  test "a when after a sibling":
    check whenAfterSibling() == whenAfterSiblingMarkup

suite "hydrate: a when inside an element":
  test "the branch chosen at compile time is adopted without a miss":
    ## The server's markup is the string backend's, rendered here under JS
    ## by the block `test_dsl_ssr.nim` renders under C; the client block is
    ## the same, compiled for the client.
    let html = whenAfterSibling()
    check html == whenAfterSiblingMarkup
    let container = makeServerContainer(html)
    let serverDiv = container.Node.firstChild
    let serverChildren = serverDiv.children
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      ui(r):
        tdiv:
          h1: text "t"
          when false:
            p: text notDeclaredAnywhere
          elif true:
            p:
              span: text "inside"
          else:
            p: text "never"
          hr)
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverDiv
    check serverDiv.children == serverChildren
    check $serverDiv.textContent == "tinside"
    stop()
