## test_dsl_helper_calls.nim
##
## A call inside a `ui` block that is not an element is a helper: its value
## is the child node, appended where the call appears. Two spellings used
## to vanish from the generated code without a diagnostic:
##
## - a generic instantiation, `renderRow[R, N](r, item)` — its head is a
##   bracket expression, not a name;
## - ANY helper call inside a generic proc — the generic pre-pass binds the
##   helper's name to a symbol before the macro reads it, and only
##   identifier heads were recognised.
##
## Both now render, and a helper returning nothing is a compile error
## instead of a dropped statement. Driven through `MockRenderer`.

import std/[tables, unittest]

import isonim/core/[signals, computation]
import isonim/dsl/ui
import isonim/testing/mock_dom

proc genericChild[R, N](r: R; label: string): N =
  ui(r):
    span(class = "generic-child"):
      text label

proc plainChild(r: MockRenderer; label: string): MockNode =
  ui(r):
    span(class = "plain-child"):
      text label

proc nothing(r: MockRenderer) = discard

proc genericParent[R, N](r: R): N =
  ui(r):
    tdiv(class = "parent"):
      genericChild[R, N](r, "generic")
      plainChild(r, "plain")

proc plainParent(r: MockRenderer): MockNode =
  ui(r):
    tdiv(class = "parent"):
      genericChild[MockRenderer, MockNode](r, "generic")
      plainChild(r, "plain")

proc childClasses(node: MockNode): seq[string] =
  for c in node.children:
    result.add c.attributes.getOrDefault("class")

suite "ui helper calls":

  test "a generic proc renders generic and plain helper children":
    let r = MockRenderer()
    check childClasses(genericParent[MockRenderer, MockNode](r)) ==
      @["generic-child", "plain-child"]

  test "a plain proc renders an explicitly instantiated generic child":
    let r = MockRenderer()
    check childClasses(plainParent(r)) == @["generic-child", "plain-child"]

  test "a helper returning nothing does not compile as a child":
    let r = MockRenderer()
    template voidChild(): untyped =
      ui(r):
        tdiv:
          nothing(r)
    template nodeChild(): untyped =
      ui(r):
        tdiv:
          plainChild(r, "x")
    check not compiles(voidChild())
    check compiles(nodeChild())

# ---------------------------------------------------------------------------
# Nodes built elsewhere, with children; `closureScope:`; statements
# ---------------------------------------------------------------------------

proc appShell(r: MockRenderer; title: string): MockNode =
  ## A container another module builds: it already has a header.
  ui(r):
    tdiv(class = "shell"):
      h1: text title

proc emptyShell(r: MockRenderer): MockNode =
  ui(r):
    tdiv(class = "empty-shell")

proc taskRow(r: MockRenderer; label: string): MockNode =
  ui(r):
    span(class = "row"):
      text label

proc tags(node: MockNode): seq[string] =
  for c in node.children:
    result.add c.tag & "." & c.attributes.getOrDefault("class")

suite "ui nodes built elsewhere":

  test "a component call takes a child block appended to its node":
    let r = MockRenderer()
    let rows = @["a", "b"]
    let root = ui(r):
      tdiv(class = "page"):
        appShell(r, "Tasks"):
          for label in rows:
            taskRow(r, label)
          p(class = "footer"): text "end"
        appShell r, "Again":
          span(class = "command-form")
    check tags(root) == @["div.shell", "div.shell"]
    let shell = root.children[0]
    check tags(shell) == @["h1.", "span.row", "span.row", "p.footer"]
    check shell.textContent == "Tasksabend"
    check tags(root.children[1]) == @["h1.", "span.command-form"]

  test "a component call with a child block can be the root of a block":
    let r = MockRenderer()
    let root = ui(r):
      appShell(r, "Root"):
        span(class = "child")
    check root.attributes["class"] == "shell"
    check tags(root) == @["h1.", "span.child"]

  test "place puts an already-built node in as itself":
    let r = MockRenderer()
    let prebuilt = taskRow(r, "built before")
    let viaRaw = taskRow(r, "raw")
    let root = ui(r):
      tdiv(class = "page"):
        place prebuilt
        raw viaRaw
    check root.children.len == 2
    check root.children[0] == prebuilt
    check root.children[1] == viaRaw
    check root.textContent == "built beforeraw"

  test "place takes a child block too, for any node expression":
    let r = MockRenderer()
    let container = taskRow(r, "head")
    let root = ui(r):
      tdiv(class = "page"):
        place container:
          span(class = "added")
        place emptyShell(r):
          span(class = "inside")
    check root.children[0] == container
    check tags(container) == @[".", "span.added"]  # its text node, then the child
    check container.textContent == "head"
    check tags(root.children[1]) == @["span.inside"]

  test "an element call with attributes or no positional argument stays an element":
    let r = MockRenderer()
    let root = ui(r):
      tdiv(class = "page"):
        section(class = "s"):
          span(class = "x")
    check tags(root) == @["section.s"]

  test "closureScope renders its children where it stands, per iteration":
    let r = MockRenderer()
    var clicked: seq[int]
    let root = ui(r):
      ul(class = "list"):
        for i in 0 ..< 3:
          closureScope:
            let n = i * 10
            li(class = "item", onclick = proc() = clicked.add n):
              text $n
    check tags(root) == @["li.item", "li.item", "li.item"]
    check root.textContent == "01020"
    for child in root.children:
      child.fireEvent("click")
    check clicked == @[0, 10, 20]

  test "a statement that does work is written in a block, not as a child":
    let r = MockRenderer()
    var made: seq[MockNode]
    let root = ui(r):
      tdiv(class = "page"):
        for label in ["x", "y"]:
          let n = taskRow(r, label)
          block: made.add n
          place n
    check made.len == 2
    check root.children == made
    template statementAsChild(): untyped =
      ui(r):
        tdiv:
          made.add taskRow(r, "z")
    check not compiles(statementAsChild())

proc place(label: string): MockNode =
  ## A caller's own helper that happens to be named `place`: `place` is
  ## recognised by its argument's type, so a label reaches this proc.
  let r = MockRenderer()
  result = r.createElement("em")
  r.appendChild(result, r.createTextNode(label))

suite "ui place is decided by its argument's type":

  test "a helper named place still works for an argument that is not a node":
    let r = MockRenderer()
    let built = taskRow(r, "built")
    let root = ui(r):
      tdiv(class = "page"):
        place "from helper"
        place built
        place "helper with children":
          span(class = "appended")
    check tags(root) == @["em.", "span.row", "em."]
    check root.children[0].textContent == "from helper"
    check root.children[1] == built
    check tags(root.children[2]) == @[".", "span.appended"]

  test "an argument that is neither a node nor taken by a helper does not compile":
    let r = MockRenderer()
    template notANode(): untyped =
      ui(r):
        tdiv:
          place 42
    check not compiles(notANode())
