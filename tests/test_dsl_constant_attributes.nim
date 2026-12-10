## test_dsl_constant_attributes.nim
##
## A `ui` attribute whose value is a `const` (a design token) or a constant
## expression (`"1px solid " & BorderColor`) is set once while the element is
## built, with no computation. Such a value cannot change, so a render effect
## for it is one computation with no sources per attribute and per row:
## measured on a 500-row story, a leaf written with its tokens instead of
## literals made 5 527 render effects where the literal spelling made 1 511.
##
## A value that does not fold at compile time (a signal read, a `let`, a
## parameter) keeps its render effect, and updates as before.
##
## The tests count the computations the leaf leaves under its root. Driven
## through `MockRenderer`, IsoNim's in-memory `RendererBackend`: the count is
## a property of the code the macro emits, not of any one renderer.

import std/[tables, unittest]

import isonim/core/[computation, owner, signals]
import isonim/dsl/ui
import isonim/testing/mock_dom

const
  ColorSurface = "#fafafa"
  ColorSurfaceBorder = "#d0d0d0"
  RowLabel = "row"
  RowHeight = 24
  Border = "1px solid " & ColorSurfaceBorder
  RowClass = "task-row"
  OnRowClick = "return false"

proc tokenLeaf(r: MockRenderer): MockNode =
  ui(r):
    tdiv(class = RowClass, title = RowLabel, `data-height` = $RowHeight,
         background_color = ColorSurface, border = Border,
         border_bottom = "2px solid " & ColorSurfaceBorder,
         onclick = OnRowClick):
      span(`aria-label` = RowLabel & " label"):
        text "x"

proc literalLeaf(r: MockRenderer): MockNode =
  ui(r):
    tdiv(class = "task-row", title = "row", `data-height` = "24",
         background_color = "#fafafa", border = "1px solid #d0d0d0",
         border_bottom = "2px solid #d0d0d0",
         onclick = "return false"):
      span(`aria-label` = "row label"):
        text "x"

proc computationsOf(build: proc(): MockNode): (int, MockNode) =
  ## The computations `build` leaves under a fresh root, and its node.
  var count = 0
  var node: MockNode
  createRoot proc(dispose: proc()) =
    node = build()
    count = getOwner().owned.len
    dispose()
  (count, node)

suite "ui constant attributes":

  test "const token attributes are set once, with no computation":
    let r = MockRenderer()
    let (literalCount, literal) = computationsOf(proc(): MockNode = literalLeaf(r))
    let (tokenCount, token) = computationsOf(proc(): MockNode = tokenLeaf(r))
    check literalCount == 0
    check tokenCount == 0
    check token.attributes == literal.attributes
    check token.styles == literal.styles
    check token.children[0].attributes["aria-label"] == "row label"
    check token.attributes["data-height"] == "24"
    check token.styles["border"] == "1px solid #d0d0d0"

  test "a value that does not fold at compile time keeps its effect":
    let r = MockRenderer()
    let tone = createSignal("red")
    let label = "runtime"  # a `let`: known only when the proc runs
    var node: MockNode
    var count = 0
    createRoot proc(dispose: proc()) =
      node = ui(r):
        tdiv(title = label, background_color = tone.val,
             border = Border):
          text "y"
      count = getOwner().owned.len
      check node.styles["background-color"] == "red"
      tone.val = "blue"
      check node.styles["background-color"] == "blue"
      check node.attributes["title"] == "runtime"
      check node.styles["border"] == "1px solid #d0d0d0"
      dispose()
    check count == 2
