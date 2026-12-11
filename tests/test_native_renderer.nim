## Tests for the native GUI renderer prototype (M29).
##
## Validates that NativeRenderer implements RendererBackend,
## renders correctly, and produces identical behavior as other renderers
## when given the same component logic; and that `checkRendererBackend`
## (`isonim/renderers/abstract_renderer`) refuses a backend that lacks one
## of the operations it requires.

import unittest
import std/[algorithm, sequtils, tables, strutils]
import isonim/renderers/[abstract_renderer, native]
import isonim/renderers/terminal_demo as terminal
import isonim/testing/mock_dom
import isonim/core/[signals, computation, owner]

# ---- Generic test component (works with any renderer) ----

proc createCounter*[R, N](renderer: R): N =
  ## A counter component that works with any RendererBackend.
  let count = createSignal(0)
  let container = renderer.createElement("div")
  let label = renderer.createTextNode("")
  let incBtn = renderer.createElement("button")
  let decBtn = renderer.createElement("button")

  renderer.appendChild(incBtn, renderer.createTextNode("+"))
  renderer.appendChild(decBtn, renderer.createTextNode("-"))
  renderer.appendChild(container, label)
  renderer.appendChild(container, incBtn)
  renderer.appendChild(container, decBtn)

  renderer.addEventListener(incBtn, "click", proc() =
    count.val = count.val + 1
  )
  renderer.addEventListener(decBtn, "click", proc() =
    count.val = count.val - 1
  )

  createRenderEffect do:
    renderer.setTextContent(label, "Count: " & $count.val)

  return container

proc createTaskList*[R, N](renderer: R; items: seq[string]): N =
  ## A list component that works with any RendererBackend.
  let ul = renderer.createElement("ul")
  for item in items:
    let li = renderer.createElement("li")
    let span = renderer.createElement("span")
    renderer.setTextContent(span, item)
    renderer.appendChild(li, span)
    renderer.appendChild(ul, li)
  return ul

suite "Native Renderer - Basic Operations":
  test "createElement produces correct widget kinds":
    let r = NativeRenderer()
    check r.createElement("div").kind == nwkPanel
    check r.createElement("button").kind == nwkButton
    check r.createElement("input").kind == nwkInput
    check r.createElement("span").kind == nwkLabel
    check r.createElement("h1").kind == nwkLabel
    check r.createElement("ul").kind == nwkList
    check r.createElement("li").kind == nwkListItem
    check r.createElement("img").kind == nwkImage

  test "createTextNode produces text widget":
    let r = NativeRenderer()
    let t = r.createTextNode("hello")
    check t.kind == nwkText
    check t.text == "hello"

  test "appendChild builds tree":
    let r = NativeRenderer()
    let parent = r.createElement("div")
    let child = r.createElement("span")
    r.appendChild(parent, child)
    check parent.children.len == 1
    check parent.children[0] == child
    check child.parent == parent

  test "removeChild removes from tree":
    let r = NativeRenderer()
    let parent = r.createElement("div")
    let child = r.createElement("span")
    r.appendChild(parent, child)
    r.removeChild(parent, child)
    check parent.children.len == 0
    check child.parent == nil

  test "insertBefore inserts at correct position":
    let r = NativeRenderer()
    let parent = r.createElement("div")
    let a = r.createElement("span")
    let b = r.createElement("span")
    let c = r.createElement("span")
    r.appendChild(parent, a)
    r.appendChild(parent, c)
    r.insertBefore(parent, b, c)
    check parent.children.len == 3
    check parent.children[0] == a
    check parent.children[1] == b
    check parent.children[2] == c

  test "setAttribute maps to native properties":
    let r = NativeRenderer()
    let node = r.createElement("input")
    r.setAttribute(node, "disabled", "")
    check node.enabled == false
    r.removeAttribute(node, "disabled")
    check node.enabled == true

  test "setStyle maps CSS to native layout":
    let r = NativeRenderer()
    let node = r.createElement("div")
    check node.layout == ldVertical
    r.setStyle(node, "flex-direction", "row")
    check node.layout == ldHorizontal
    r.setStyle(node, "display", "none")
    check node.visible == false

  test "tree navigation works":
    let r = NativeRenderer()
    let parent = r.createElement("div")
    let a = r.createElement("span")
    let b = r.createElement("span")
    r.appendChild(parent, a)
    r.appendChild(parent, b)
    check r.firstChild(parent) == a
    check r.nextSibling(a) == b
    check r.nextSibling(b) == nil
    check r.parentNode(a) == parent

suite "Native Renderer - Tags, ids and initial state":
  test "each HTML-like tag maps to its widget kind, and unknown tags to a panel":
    let r = NativeRenderer()
    for tag in ["div", "section", "article", "main", "aside", "nav", "header",
                "footer", "form", "details", "summary", "x-unknown"]:
      check (tag, r.createElement(tag).kind) == (tag, nwkPanel)
    for tag in ["span", "p", "h1", "h2", "h3", "h4", "h5", "h6", "label",
                "strong", "em"]:
      check (tag, r.createElement(tag).kind) == (tag, nwkLabel)
    for tag in ["ul", "ol"]:
      check (tag, r.createElement(tag).kind) == (tag, nwkList)
    check r.createElement("li").kind == nwkListItem

  test "a tag's semantics set the widget's starting layout direction":
    let r = NativeRenderer()
    for tag in ["header", "footer", "nav", "span"]:
      check (tag, r.createElement(tag).layout) == (tag, ldHorizontal)
    for tag in ["div", "section", "article", "main", "ul", "ol", "form",
                "details", "li", "p", "button", "x-unknown"]:
      check (tag, r.createElement(tag).layout) == (tag, ldVertical)

  test "every widget gets an id no other widget has":
    let r = NativeRenderer()
    let panel = r.createElement("div")
    let label = r.createElement("span")
    let first = r.createTextNode("first")
    let second = r.createTextNode("second")
    r.setTextContent(panel, "panel text")
    r.setTextContent(label, "label text")
    let ids = @[panel.id, label.id, first.id, second.id,
                panel.children[0].id, label.children[0].id]
    check ids.deduplicate.len == ids.len

  test "a new widget starts visible and enabled":
    let r = NativeRenderer()
    for node in [r.createElement("div"), r.createElement("button"),
                 r.createElement("input"), r.createTextNode("text")]:
      check node.visible
      check node.enabled

suite "Native Renderer - Tree edges":
  test "insertBefore the first child puts the new child first, under the parent":
    let r = NativeRenderer()
    let parent = r.createElement("div")
    let a = r.createElement("span")
    let b = r.createElement("span")
    r.appendChild(parent, a)
    r.insertBefore(parent, b, a)
    check parent.children == @[b, a]
    check r.parentNode(b) == parent
    check r.nextSibling(b) == a

  test "insertBefore with a nil reference appends, as the DOM's does":
    let r = NativeRenderer()
    let parent = r.createElement("div")
    let a = r.createElement("span")
    let b = r.createElement("span")
    r.appendChild(parent, a)
    r.insertBefore(parent, b, nil)
    check parent.children == @[a, b]
    check r.parentNode(b) == parent

  test "navigation past the ends of the tree answers nil":
    let r = NativeRenderer()
    let lone = r.createElement("div")
    check r.firstChild(lone) == nil
    check r.nextSibling(lone) == nil
    check r.parentNode(lone) == nil

  test "setTextContent leaves one text widget, parented to the element":
    let r = NativeRenderer()
    let panel = r.createElement("div")
    r.appendChild(panel, r.createElement("span"))
    r.appendChild(panel, r.createElement("span"))
    r.setTextContent(panel, "replaced")
    check panel.children.len == 1
    let text = r.firstChild(panel)
    check text.kind == nwkText
    check text.text == "replaced"
    check r.parentNode(text) == panel

suite "Native Renderer - Attributes, styles and events":
  test "the hidden attribute hides a widget until it is removed":
    let r = NativeRenderer()
    let node = r.createElement("div")
    r.setAttribute(node, "hidden", "")
    check not node.visible
    r.removeAttribute(node, "hidden")
    check node.visible

  test "an input's value attribute becomes its text":
    let r = NativeRenderer()
    let input = r.createElement("input")
    r.setAttribute(input, "value", "typed")
    check input.text == "typed"

  test "removeAttribute deletes the attribute":
    let r = NativeRenderer()
    let node = r.createElement("div")
    r.setAttribute(node, "class", "card")
    r.removeAttribute(node, "class")
    check "class" notin node.attributes

  test "setStyle records the property and maps layout and display both ways":
    let r = NativeRenderer()
    let node = r.createElement("div")
    r.setStyle(node, "color", "red")
    check node.styles["color"] == "red"
    r.setStyle(node, "flex-direction", "row")
    check node.layout == ldHorizontal
    r.setStyle(node, "flex-direction", "column")
    check node.layout == ldVertical
    r.setStyle(node, "display", "none")
    check not node.visible
    r.setStyle(node, "display", "flex")
    check node.visible

  test "every listener registered for an event runs, in both callback forms":
    let r = NativeRenderer()
    let button = r.createElement("button")
    var calls: seq[string]
    r.addEventListener(button, "click", proc() = calls.add "first")
    r.addEventListener(button, "click", proc() = calls.add "second")
    r.addEventListener(button, "click", proc(ev: NativeEvent) =
      calls.add "first with event")
    r.addEventListener(button, "click", proc(ev: NativeEvent) =
      calls.add "second with event")
    button.fireEvent("click")
    check calls.sorted == @["first", "first with event", "second",
                            "second with event"]

  test "fireEvent hands an event-argument handler a fresh event":
    let r = NativeRenderer()
    let input = r.createElement("input")
    var seen: seq[NativeEvent]
    r.addEventListener(input, "keydown", proc(ev: NativeEvent) = seen.add ev)
    input.fireEvent("keydown")
    require seen.len == 1
    require seen[0] != nil
    check seen[0].key == ""
    check not seen[0].defaultPrevented

suite "Native Renderer - Reactive":
  test "reactive counter works with NativeRenderer":
    createRoot do (dispose: proc()):
      let r = NativeRenderer()
      let counter = createCounter[NativeRenderer, NativeWidget](r)

      check native.textContent(counter) == "Count: 0+-"

      # Click increment
      let incBtn = counter.children[1]
      incBtn.fireEvent("click")
      check native.textContent(counter) == "Count: 1+-"

      incBtn.fireEvent("click")
      incBtn.fireEvent("click")
      check native.textContent(counter) == "Count: 3+-"

      # Click decrement
      let decBtn = counter.children[2]
      decBtn.fireEvent("click")
      check native.textContent(counter) == "Count: 2+-"

      dispose()

  test "task list renders with NativeRenderer":
    let r = NativeRenderer()
    let list = createTaskList[NativeRenderer, NativeWidget](r,
      @["Buy groceries", "Write code", "Test app"])

    check list.kind == nwkList
    check list.children.len == 3
    check list.children[0].kind == nwkListItem
    check native.textContent(list.children[0]) == "Buy groceries"
    check native.textContent(list.children[1]) == "Write code"
    check native.textContent(list.children[2]) == "Test app"

  test "reactive signal updates native widget":
    createRoot do (dispose: proc()):
      let r = NativeRenderer()
      let name = createSignal("World")
      let label = r.createElement("span")

      createRenderEffect do:
        r.setTextContent(label, "Hello, " & name.val & "!")

      check native.textContent(label) == "Hello, World!"
      name.val = "IsoNim"
      check native.textContent(label) == "Hello, IsoNim!"

      dispose()

suite "Native Renderer - Widget Tree Rendering":
  test "renderWidgetTree produces ASCII output":
    let r = NativeRenderer()
    let root = r.createElement("div")
    r.setAttribute(root, "class", "app")
    let h1 = r.createElement("h1")
    r.setTextContent(h1, "Task Manager")
    let ul = r.createElement("ul")
    let li1 = r.createElement("li")
    r.setTextContent(li1, "Task 1")
    let li2 = r.createElement("li")
    r.setTextContent(li2, "Task 2")
    r.appendChild(ul, li1)
    r.appendChild(ul, li2)
    r.appendChild(root, h1)
    r.appendChild(root, ul)

    let output = renderWidgetTree(root)
    check "Panel(app)" in output
    check "Label(H1: Task Manager)" in output
    check "Task 1" in output
    check "Task 2" in output

  test "renderWidgetTree draws every kind a tag maps to, two spaces a level":
    let r = NativeRenderer()
    let root = r.createElement("div")
    r.setAttribute(root, "class", "app")
    let inbox = r.createElement("h3")
    r.setTextContent(inbox, "Inbox")
    let today = r.createElement("h4")
    r.setTextContent(today, "Today")
    let list = r.createElement("ul")
    for item in ["Write tests", "Ship"]:
      let li = r.createElement("li")
      r.setTextContent(li, item)
      r.appendChild(list, li)
    let save = r.createElement("button")
    r.setTextContent(save, "Save")
    r.setAttribute(save, "disabled", "")
    let search = r.createElement("input")
    r.setAttribute(search, "placeholder", "Search")
    let name = r.createElement("input")
    r.setAttribute(name, "placeholder", "Name")
    r.setAttribute(name, "value", "Ada")
    r.setAttribute(name, "disabled", "")
    let logo = r.createElement("img")
    r.setAttribute(logo, "src", "logo.png")
    let broken = r.createElement("img")
    let toolbar = r.createElement("nav")
    r.appendChild(toolbar, r.createTextNode("Home"))
    let drawer = r.createElement("aside")
    r.setAttribute(drawer, "hidden", "")
    let locked = r.createElement("form")
    r.setAttribute(locked, "disabled", "")
    for child in [inbox, today, list, save, search, name, logo, broken,
                  toolbar, drawer, locked]:
      r.appendChild(root, child)

    check renderWidgetTree(root) == """
Panel(app) v
  Label(H3: Inbox)
  Label(Today)
  List(ul) v
    ListItem(li) v
      "Write tests"
    ListItem(li) v
      "Ship"
  Button(Save) [disabled]
  Input[Search]
  Input[Ada] [disabled]
  Image(logo.png)
  Image(?)
  Panel(nav) ->
    "Home"
  Panel(aside) v [hidden]
  Panel(form) v [disabled]
"""

  test "renderWidgetTree draws window and checkbox widgets a backend builds":
    ## No tag maps to a window or a checkbox (`input` is always an Input),
    ## so a toolkit backend builds those widgets itself.
    let r = NativeRenderer()
    let window = NativeWidget(kind: nwkWindow, tag: "window", visible: true,
                              enabled: true)
    let agreed = NativeWidget(kind: nwkCheckbox, tag: "checkbox",
                              visible: true, enabled: true)
    r.setAttribute(agreed, "checked", "")
    let subscribed = NativeWidget(kind: nwkCheckbox, tag: "checkbox",
                                  visible: true, enabled: true)
    r.appendChild(window, agreed)
    r.appendChild(window, subscribed)
    check renderWidgetTree(window) ==
      "Window(window) v\n  Checkbox [x]\n  Checkbox [ ]\n"

suite "Cross-Renderer Compatibility":
  test "same counter component works across all three renderers":
    ## Proves the reactive core is truly decoupled from rendering.
    createRoot do (dispose: proc()):
      let nr = NativeRenderer()
      let tr = TerminalRenderer()
      let mr = MockRenderer()

      let nativeCounter = createCounter[NativeRenderer, NativeWidget](nr)
      let terminalCounter = createCounter[TerminalRenderer, TerminalNode](tr)
      let mockCounter = createCounter[MockRenderer, MockNode](mr)

      # All start at 0
      check native.textContent(nativeCounter) == "Count: 0+-"
      check terminal.textContent(terminalCounter) == "Count: 0+-"
      check mock_dom.textContent(mockCounter) == "Count: 0+-"

      # Increment native
      nativeCounter.children[1].fireEvent("click")
      check native.textContent(nativeCounter) == "Count: 1+-"

      # Increment terminal
      terminalCounter.children[1].fireEvent("click")
      check terminal.textContent(terminalCounter) == "Count: 1+-"

      # Increment mock
      mockCounter.children[1].fireEvent("click")
      check mock_dom.textContent(mockCounter) == "Count: 1+-"

      # All three produce same structure
      check nativeCounter.children.len == terminalCounter.children.len
      check nativeCounter.children.len == mockCounter.children.len

      dispose()

  test "same task list works across all three renderers":
    let nr = NativeRenderer()
    let tr = TerminalRenderer()
    let mr = MockRenderer()
    let items = @["Alpha", "Beta", "Gamma"]

    let nList = createTaskList[NativeRenderer, NativeWidget](nr, items)
    let tList = createTaskList[TerminalRenderer, TerminalNode](tr, items)
    let mList = createTaskList[MockRenderer, MockNode](mr, items)

    # Same child count
    check nList.children.len == 3
    check tList.children.len == 3
    check mList.children.len == 3

    # Same text content
    for i in 0..2:
      check native.textContent(nList.children[i]) == items[i]
      check terminal.textContent(tList.children[i]) == items[i]
      check mock_dom.textContent(mList.children[i]) == items[i]

# ---- checkRendererBackend: what it accepts and what it refuses ----

type
  ProbeNode = ref object
    ## Element handle of the probe backends below.
  ProbeEvent = ref object
    ## Event of a probe backend's event-argument listeners.

template probeBackend(B: untyped; variant: static string) =
  ## Declares a backend `B` over `ProbeNode` with every RendererBackend
  ## operation, except as `variant` says: "complete", "no <operation>",
  ## "createElement returns int", or "event-argument addEventListener only".
  type B = object
  when variant == "createElement returns int":
    proc createElement(r: B; tag: string): int = 0
  elif variant != "no createElement":
    proc createElement(r: B; tag: string): ProbeNode = ProbeNode()
  when variant != "no createTextNode":
    proc createTextNode(r: B; text: string): ProbeNode = ProbeNode()
  when variant != "no appendChild":
    proc appendChild(r: B; parent, child: ProbeNode) = discard
  when variant != "no insertBefore":
    proc insertBefore(r: B; parent, child, reference: ProbeNode) = discard
  when variant != "no removeChild":
    proc removeChild(r: B; parent, child: ProbeNode) = discard
  when variant != "no setAttribute":
    proc setAttribute(r: B; node: ProbeNode; name, value: string) = discard
  when variant != "no removeAttribute":
    proc removeAttribute(r: B; node: ProbeNode; name: string) = discard
  when variant != "no setTextContent":
    proc setTextContent(r: B; node: ProbeNode; text: string) = discard
  when variant != "no setStyle":
    proc setStyle(r: B; node: ProbeNode; prop, value: string) = discard
  when variant == "event-argument addEventListener only":
    proc addEventListener(r: B; node: ProbeNode; event: string;
                          handler: proc(ev: ProbeEvent)) = discard
  elif variant != "no addEventListener":
    proc addEventListener(r: B; node: ProbeNode; event: string;
                          handler: proc()) = discard
  when variant != "no firstChild":
    proc firstChild(r: B; node: ProbeNode): ProbeNode = nil
  when variant != "no nextSibling":
    proc nextSibling(r: B; node: ProbeNode): ProbeNode = nil
  when variant != "no parentNode":
    proc parentNode(r: B; node: ProbeNode): ProbeNode = nil

probeBackend(CompleteBackend, "complete")
probeBackend(NoCreateElement, "no createElement")
probeBackend(NoCreateTextNode, "no createTextNode")
probeBackend(NoAppendChild, "no appendChild")
probeBackend(NoInsertBefore, "no insertBefore")
probeBackend(NoRemoveChild, "no removeChild")
probeBackend(NoSetAttribute, "no setAttribute")
probeBackend(NoRemoveAttribute, "no removeAttribute")
probeBackend(NoSetTextContent, "no setTextContent")
probeBackend(NoSetStyle, "no setStyle")
probeBackend(NoAddEventListener, "no addEventListener")
probeBackend(NoFirstChild, "no firstChild")
probeBackend(NoNextSibling, "no nextSibling")
probeBackend(NoParentNode, "no parentNode")
probeBackend(IntElements, "createElement returns int")
probeBackend(EventArgListenersOnly, "event-argument addEventListener only")

template passesCheck(B: typedesc): bool =
  compiles(checkRendererBackend[B, ProbeNode]())

const
  completeBackendPasses = passesCheck(CompleteBackend)
  faultyBackendsThatPass = block:
    var passed: seq[string]
    if passesCheck(NoCreateElement): passed.add "no createElement"
    if passesCheck(NoCreateTextNode): passed.add "no createTextNode"
    if passesCheck(NoAppendChild): passed.add "no appendChild"
    if passesCheck(NoInsertBefore): passed.add "no insertBefore"
    if passesCheck(NoRemoveChild): passed.add "no removeChild"
    if passesCheck(NoSetAttribute): passed.add "no setAttribute"
    if passesCheck(NoRemoveAttribute): passed.add "no removeAttribute"
    if passesCheck(NoSetTextContent): passed.add "no setTextContent"
    if passesCheck(NoSetStyle): passed.add "no setStyle"
    if passesCheck(NoAddEventListener): passed.add "no addEventListener"
    if passesCheck(NoFirstChild): passed.add "no firstChild"
    if passesCheck(NoNextSibling): passed.add "no nextSibling"
    if passesCheck(NoParentNode): passed.add "no parentNode"
    if passesCheck(IntElements): passed.add "createElement returns int"
    if passesCheck(EventArgListenersOnly):
      passed.add "event-argument addEventListener only"
    passed

suite "RendererBackend conformance check":
  test "a backend with all thirteen operations passes checkRendererBackend":
    check completeBackendPasses

  test "a backend missing an operation, or with a mistyped one, fails it":
    check faultyBackendsThatPass == newSeq[string]()
