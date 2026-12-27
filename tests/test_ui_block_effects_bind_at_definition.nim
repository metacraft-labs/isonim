## A `ui` block in a generic view builder binds its render effects where the
## block is written.
##
## A Nim generic resolves an identifier its body leaves open at the place it
## is instantiated, and a `ui` block inside a generic expands as part of that
## body. If the macro emitted the reactive core's routines as plain
## identifiers, a builder would compile only in a module that happens to have
## the core in scope: the module that instantiates it, not the one that wrote
## it. The macro binds them instead, so an instantiating module needs nothing
## beyond the builder and its renderer.
##
## This module therefore does NOT import `isonim/core/computation`, and must
## not: importing it, or a module that re-exports it, hides exactly the defect
## this test exists to find. `signals` is imported because the test owns the
## signal it passes in, and `owner` for `createRoot`; neither provides
## `createRenderEffect`. The builder lives in `helpers/ui_effects_builder`,
## which imports the core as an author would.
##
## Compiling is half of it. Each test then writes the signal and checks that
## the attribute, the styles and the text followed, so the effects the macro
## emitted are shown to run, not merely to resolve.
##
## Mock use: `MockRenderer` / `MockNode` (`isonim/testing/mock_dom`) stand in
## for a renderer, because what is under test is where the `ui` macro's output
## resolves its identifiers and whether its effects run, not how a particular
## backend draws an element. The builder and the macro are the production
## code, unchanged.
import std/[tables, unittest]
import isonim/core/[owner, signals]
import isonim/testing/mock_dom
import helpers/ui_effects_builder

type R = MockRenderer
type N = MockNode

suite "ui block effects in a generic builder":
  test "a dynamic attribute, style and text follow their signal":
    createRoot do (dispose: proc()):
      let r = R()
      let count = createSignal(0)
      let node = renderCounter[R, N](r, count)
      check node != nil
      check node.attributes["title"] == "count 0"
      check node.styles["color"] == "blue"
      check node.styles["opacity"] == "0.5"
      check node.textContent == "0"

      count.val = 3
      check node.attributes["title"] == "count 3"
      check node.styles["color"] == "red"
      check node.styles["opacity"] == "1"
      check node.textContent == "3"
      dispose()
