## test_mock_dom.nim
##
## `MockRenderer` (`isonim/testing/mock_dom`) is the in-memory renderer the
## framework's tests, and its consumers' tests, render into. A test that
## passes against it is only as good as its likeness to the browser DOM, so
## this file holds that likeness to what the module documents: the tree
## operations follow `Node.appendChild` / `insertBefore` / `removeChild`
## (a move detaches the node first, focus survives a move and is lost with
## a removal), the content setters replace children the way their browser
## counterparts do, every registered handler is called, and the synthesised
## and caller-supplied events carry what handlers read.
##
## `tests/test_renderer_element_nav.nim` holds the element-navigation and
## form-state calls; this file holds the rest of the renderer and the test
## helpers (`fireEvent`, `fireEventWith`, `textContent`).

import std/[tables, unittest]

import isonim/testing/mock_dom

proc kids(n: MockNode): seq[MockNode] = n.children

suite "MockRenderer tree operations":
  setup:
    let r = MockRenderer()
    r.focus(nil)

  test "createElement and createTextNode give distinct nodes of their kind":
    let a = r.createElement("div")
    let b = r.createElement("div")
    let t = r.createTextNode("hi")
    check a.kind == mnkElement
    check a.tag == "div"
    check t.kind == mnkText
    check t.text == "hi"
    check a.id != b.id
    check t.id != a.id and t.id != b.id
    # Usable as table keys, one entry per node.
    var seen = initTable[MockNode, string]()
    seen[a] = "a"
    seen[b] = "b"
    seen[t] = "t"
    check seen.len == 3
    check seen[a] == "a" and seen[b] == "b" and seen[t] == "t"

  test "appendChild appends at the end and links the parent":
    let p = r.createElement("ul")
    let a = r.createElement("li")
    let b = r.createElement("li")
    r.appendChild(p, a)
    r.appendChild(p, b)
    check p.kids == @[a, b]
    check a.parent == p and b.parent == p
    check r.parentNode(b) == p

  test "appendChild moves a node that already has a parent":
    let p = r.createElement("ul")
    let q = r.createElement("ol")
    let a = r.createElement("li")
    let b = r.createElement("li")
    r.appendChild(p, a)
    r.appendChild(p, b)
    # Within the same parent: to the end, not duplicated.
    r.appendChild(p, a)
    check p.kids == @[b, a]
    # To another parent: gone from the first one.
    r.appendChild(q, b)
    check p.kids == @[a]
    check q.kids == @[b]
    check b.parent == q

  test "appendChild keeps the focus of the node it moves":
    let p = r.createElement("div")
    let q = r.createElement("div")
    let input = r.createElement("input")
    r.appendChild(p, input)
    r.focus(input)
    r.appendChild(q, input)
    check r.activeElement == input

  test "insertBefore puts the node in the reference's slot":
    let p = r.createElement("ul")
    let a = r.createElement("li")
    let b = r.createElement("li")
    let c = r.createElement("li")
    r.appendChild(p, a)
    r.appendChild(p, c)
    r.insertBefore(p, b, c)
    check p.kids == @[a, b, c]
    check b.parent == p

  test "insertBefore appends when the reference is not a child":
    let p = r.createElement("ul")
    let a = r.createElement("li")
    let b = r.createElement("li")
    let stranger = r.createElement("li")
    r.appendChild(p, a)
    r.insertBefore(p, b, stranger)
    check p.kids == @[a, b]
    check b.parent == p
    let c = r.createElement("li")
    r.insertBefore(p, c, nil)
    check p.kids == @[a, b, c]

  test "insertBefore moves a node that already has a parent, keeping focus":
    let p = r.createElement("ul")
    let q = r.createElement("ol")
    let a = r.createElement("li")
    let b = r.createElement("li")
    let c = r.createElement("li")
    for n in [a, b, c]: r.appendChild(p, n)
    r.focus(c)
    # Within the same parent: c moves before a, not duplicated.
    r.insertBefore(p, c, a)
    check p.kids == @[c, a, b]
    check r.activeElement == c
    # From another parent.
    let x = r.createElement("li")
    r.appendChild(q, x)
    r.insertBefore(p, x, b)
    check q.kids.len == 0
    check p.kids == @[c, a, x, b]
    check x.parent == p

  test "removeChild unlinks the child and clears its parent":
    let p = r.createElement("ul")
    let a = r.createElement("li")
    let b = r.createElement("li")
    r.appendChild(p, a)
    r.appendChild(p, b)
    r.removeChild(p, a)
    check p.kids == @[b]
    check a.parent == nil
    check r.parentNode(a) == nil

  test "removeChild clears the focus of the removed node only":
    let p = r.createElement("div")
    let a = r.createElement("input")
    let b = r.createElement("input")
    r.appendChild(p, a)
    r.appendChild(p, b)
    r.focus(b)
    r.removeChild(p, a)
    check r.activeElement == b
    r.removeChild(p, b)
    check r.activeElement == nil

  test "focus records the active element":
    let a = r.createElement("input")
    check r.activeElement == nil
    r.focus(a)
    check r.activeElement == a

  test "clearChildren empties the node, unlinks the children, drops focus":
    let p = r.createElement("div")
    let a = r.createElement("input")
    let t = r.createTextNode("x")
    r.appendChild(p, a)
    r.appendChild(p, t)
    r.focus(a)
    r.clearChildren(p)
    check p.kids.len == 0
    check a.parent == nil and t.parent == nil
    check r.activeElement == nil

  test "clearChildren keeps the focus of a node outside it":
    let p = r.createElement("div")
    let outside = r.createElement("input")
    r.appendChild(p, r.createElement("span"))
    r.focus(outside)
    r.clearChildren(p)
    check r.activeElement == outside

  test "firstChild and nextSibling walk every child, text nodes included":
    let p = r.createElement("p")
    let t = r.createTextNode("lead")
    let s = r.createElement("span")
    r.appendChild(p, t)
    r.appendChild(p, s)
    check r.firstChild(p) == t
    check r.nextSibling(t) == s
    check r.nextSibling(s) == nil
    check r.firstChild(s) == nil
    check r.nextSibling(p) == nil   # detached: no siblings

suite "MockRenderer attributes, text and content":
  setup:
    let r = MockRenderer()

  test "getAttribute is empty when absent; removeAttribute removes":
    let n = r.createElement("a")
    check r.getAttribute(n, "href") == ""
    r.setAttribute(n, "href", "/x")
    check r.getAttribute(n, "href") == "/x"
    r.removeAttribute(n, "href")
    check r.getAttribute(n, "href") == ""
    check "href" notin n.attributes

  test "the value attribute is the control's text; other attributes are not":
    let n = r.createElement("input")
    r.setAttribute(n, "placeholder", "type here")
    check n.text == ""
    r.setAttribute(n, "value", "typed")
    check n.text == "typed"
    check r.inputValue(n) == "typed"

  test "inputValue falls back to the node's text":
    let n = r.createElement("textarea")
    n.text = "body"
    check r.inputValue(n) == "body"

  test "setInputValue sets the value over an earlier value attribute":
    let n = r.createElement("input")
    r.setAttribute(n, "value", "old")
    r.setInputValue(n, "new")
    check r.inputValue(n) == "new"
    check r.getAttribute(n, "value") == "new"
    check n.text == "new"

  test "setTextContent on a text node changes its text":
    let p = r.createElement("p")
    let t = r.createTextNode("a")
    r.appendChild(p, t)
    r.setTextContent(t, "b")
    check t.text == "b"
    check p.kids == @[t]
    check textContent(p) == "b"

  test "setTextContent on an element replaces its children with one text node":
    let p = r.createElement("p")
    r.appendChild(p, r.createElement("span"))
    r.appendChild(p, r.createTextNode("old"))
    r.setTextContent(p, "new")
    check p.kids.len == 1
    check p.kids[0].kind == mnkText
    check p.kids[0].text == "new"
    check p.kids[0].parent == p
    check textContent(p) == "new"

  test "setInnerHtml replaces the children with the markup, verbatim":
    let p = r.createElement("div")
    let old = r.createElement("span")
    r.appendChild(p, old)
    r.setInnerHtml(p, "<b>x</b>")
    check old.parent == nil
    check p.kids.len == 1
    check p.kids[0].kind == mnkText
    check p.kids[0].parent == p
    check textContent(p) == "<b>x</b>"
    check r.getAttribute(p, "data-inner-html") == "<b>x</b>"

  test "appendRawHtml records the fragment after the existing children":
    let p = r.createElement("div")
    r.appendChild(p, r.createTextNode("a"))
    r.appendRawHtml(p, "<i>b</i>")
    check p.kids.len == 2
    check textContent(p) == "a<i>b</i>"

  test "textContent concatenates the descendants' text in tree order":
    let p = r.createElement("div")
    let s = r.createElement("span")
    r.appendChild(p, r.createTextNode("a"))
    r.appendChild(p, s)
    r.appendChild(s, r.createTextNode("b"))
    r.appendChild(s, r.createTextNode("c"))
    r.appendChild(p, r.createTextNode("d"))
    check textContent(p) == "abcd"
    check textContent(s) == "bc"

  test "setStyle records the property":
    let n = r.createElement("div")
    r.setStyle(n, "color", "red")
    check n.styles["color"] == "red"

  test "enableDragScroll marks the node":
    let n = r.createElement("div")
    r.enableDragScroll(n)
    check r.getAttribute(n, "data-drag-scroll") == "enabled"

suite "MockRenderer events":
  setup:
    let r = MockRenderer()

  test "every handler registered for an event is called, in order":
    let n = r.createElement("button")
    var calls: seq[string]
    r.addEventListener(n, "click", proc() = calls.add "plain 1")
    r.addEventListener(n, "click", proc() = calls.add "plain 2")
    r.addEventListener(n, "click", proc(ev: MockEvent) = calls.add "event 1")
    r.addEventListener(n, "click", proc(ev: MockEvent) = calls.add "event 2")
    r.addEventListener(n, "input", proc() = calls.add "other")
    fireEvent(n, "click")
    check calls == @["plain 1", "plain 2", "event 1", "event 2"]

  test "fireEvent synthesises an event naming the node":
    let n = r.createElement("button")
    var got: MockEvent
    r.addEventListener(n, "click", proc(ev: MockEvent) = got = ev)
    fireEvent(n, "click")
    check got != nil
    check got.`type` == "click"
    check got.target == n
    check got.currentTarget == n
    check not got.defaultPrevented
    check not got.propagationStopped

  test "fireEventWith hands over the caller's event and its changes":
    let n = r.createElement("a")
    r.addEventListener(n, "click", proc(ev: MockEvent) =
      ev.preventDefault()
      ev.stopPropagation())
    let ev = MockEvent(`type`: "click", target: n, currentTarget: n)
    fireEventWith(n, "click", ev)
    check ev.defaultPrevented
    check ev.propagationStopped

  test "fireEventWith calls the no-arg listeners too":
    let n = r.createElement("button")
    var plain = 0
    var withEvent = 0
    r.addEventListener(n, "keydown", proc() = inc plain)
    r.addEventListener(n, "keydown", proc(ev: MockEvent) = inc withEvent)
    fireEventWith(n, "keydown", MockEvent(`type`: "keydown", key: "Escape"))
    check plain == 1
    check withEvent == 1

  test "pointer handlers get the event's position and modifiers":
    let n = r.createElement("div")
    var got: seq[(float, float, bool, bool)]
    r.addPointerListener(n, "mousemove", proc(x, y: float; shift, alt: bool) =
      got.add (x, y, shift, alt))
    r.addPointerListener(n, "mousemove", proc(x, y: float; shift, alt: bool) =
      got.add (-x, -y, shift, alt))
    fireEventWith(n, "mousemove",
      MockEvent(`type`: "mousemove", clientX: 3.0, clientY: 7.0, shiftKey: true))
    check got == @[(3.0, 7.0, true, false), (-3.0, -7.0, true, false)]
    got.setLen(0)
    fireEventWith(n, "mousemove",
      MockEvent(`type`: "mousemove", clientX: 1.0, clientY: 2.0, altKey: true))
    check got == @[(1.0, 2.0, false, true), (-1.0, -2.0, false, true)]

  test "clearEventListeners removes every kind of handler":
    let n = r.createElement("div")
    var calls = 0
    r.addEventListener(n, "click", proc() = inc calls)
    r.addEventListener(n, "click", proc(ev: MockEvent) = inc calls)
    r.addPointerListener(n, "click", proc(x, y: float; shift, alt: bool) =
      inc calls)
    r.clearEventListeners(n)
    fireEvent(n, "click")
    fireEventWith(n, "click", MockEvent(`type`: "click"))
    check calls == 0
