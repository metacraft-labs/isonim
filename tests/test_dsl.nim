## DSL macro tests over the framework's in-memory mock DOM.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## MockRenderer/MockNode (`isonim/testing/mock_dom`) is the framework's
## shipped in-memory `RendererBackend`, not a hand-rolled stub: these
## tests pin macro expansion and tree shape, and the mock DOM is the
## real boundary for that — the same backend contract production
## renderers implement. End-to-end confidence comes from the
## per-renderer suites (web, native, TUI); a real browser or native
## widget here would test the renderer, not the macro.
import unittest
import std/[tables, sugar]
import isonim/core/[signals, computation, owner, batch, graph]
import isonim/testing/mock_dom
import isonim/dsl/ui
import isonim/dsl/components

proc renderAddButton(r: MockRenderer): MockNode =
  ui(r):
    button(class = "add"):
      text "Add"

suite "DSL":
  test "test_dsl_static_html":
    ## ui with static content produces correct MockNode tree
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        tdiv(class = "container"):
          h1: text "Hello"
          p: text "World"

      check root.kind == mnkElement
      check root.tag == "div"
      check root.attributes["class"] == "container"
      check root.children.len == 2

      let h1 = root.children[0]
      check h1.tag == "h1"
      check h1.children.len == 1
      check h1.children[0].kind == mnkText
      check h1.children[0].text == "Hello"

      let p = root.children[1]
      check p.tag == "p"
      check p.children.len == 1
      check p.children[0].kind == mnkText
      check p.children[0].text == "World"

  test "test_dsl_dynamic_text_update":
    ## Signal-dependent text updates MockNode when signal changes
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let count = createSignal(0)

      let root = ui(renderer):
        tdiv:
          span: text $count.val

      let span = root.children[0]
      check span.children.len == 1
      check span.children[0].text == "0"

      count.val = 42
      check span.children[0].text == "42"

  test "test_dsl_dynamic_attribute":
    ## Signal-dependent attribute updates via createRenderEffect
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let cls = createSignal("red")

      let root = ui(renderer):
        tdiv(class = cls.val)

      check root.attributes["class"] == "red"

      cls.val = "blue"
      check root.attributes["class"] == "blue"

  test "test_dsl_event_handler":
    ## onclick registers handler; mock event triggers callback
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var clicked = 0

      let root = ui(renderer):
        button(onclick = proc() = inc clicked):
          text "Click me"

      check clicked == 0
      root.fireEvent("click")
      check clicked == 1
      root.fireEvent("click")
      check clicked == 2

  test "test_for_keyed_reconciliation":
    ## For adds/removes/reorders MockNodes matching array changes
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = createSignal(@["a", "b", "c"])
      let parent = renderer.createElement("div")

      forEachKeyed(renderer, parent,
        proc(): seq[string] = items.val,
        proc(item: proc(): string, index: proc(): int): MockNode =
          let node = renderer.createElement("span")
          createRenderEffect do:
            renderer.setTextContent(node, item())
          node
      )

      check parent.children.len == 3
      check parent.children[0].textContent == "a"
      check parent.children[1].textContent == "b"
      check parent.children[2].textContent == "c"

      # Save references to track identity
      let nodeA = parent.children[0]
      let nodeB = parent.children[1]
      let nodeC = parent.children[2]

      # Remove "b"
      items.val = @["a", "c"]
      check parent.children.len == 2
      check parent.children[0] == nodeA
      check parent.children[1] == nodeC

      # Add "d" and reorder
      items.val = @["c", "a", "d"]
      check parent.children.len == 3
      check parent.children[0] == nodeC
      check parent.children[1] == nodeA
      check parent.children[2].textContent == "d"

  test "test_index_stable_references":
    ## Index keeps stable node refs; updates signal value in-place
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = createSignal(@[10, 20, 30])
      let parent = renderer.createElement("div")

      indexEach(renderer, parent,
        proc(): seq[int] = items.val,
        proc(item: proc(): int, index: int): MockNode =
          let node = renderer.createElement("span")
          createRenderEffect do:
            renderer.setTextContent(node, $item())
          node
      )

      check parent.children.len == 3
      check parent.children[0].textContent == "10"
      check parent.children[1].textContent == "20"
      check parent.children[2].textContent == "30"

      # Save references
      let node0 = parent.children[0]
      let node1 = parent.children[1]
      let node2 = parent.children[2]

      # Update values - nodes should stay the same, content updates
      items.val = @[100, 200, 300]
      check parent.children.len == 3
      check parent.children[0] == node0  # Same reference
      check parent.children[1] == node1  # Same reference
      check parent.children[2] == node2  # Same reference
      check parent.children[0].textContent == "100"
      check parent.children[1].textContent == "200"
      check parent.children[2].textContent == "300"

  test "test_show_conditional":
    ## Show renders content when true, fallback when false
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let visible = createSignal(true)
      let parent = renderer.createElement("div")

      show(renderer, parent,
        proc(): bool = visible.val,
        proc(): MockNode =
          let node = renderer.createElement("span")
          let txt = renderer.createTextNode("visible")
          renderer.appendChild(node, txt)
          node
        ,
        proc(): MockNode =
          let node = renderer.createElement("span")
          let txt = renderer.createTextNode("hidden")
          renderer.appendChild(node, txt)
          node
      )

      check parent.children.len == 1
      check parent.children[0].textContent == "visible"

      visible.val = false
      check parent.children.len == 1
      check parent.children[0].textContent == "hidden"

      visible.val = true
      check parent.children.len == 1
      check parent.children[0].textContent == "visible"

  test "show retains reactive descendants until its branch changes":
    let renderer = MockRenderer()
    let value = createSignal(1)
    let parent = renderer.createElement("div")
    var disposeShow: proc()
    var constructions, cleanups: int
    createRoot proc(dispose: proc()) =
      disposeShow = dispose
      show(renderer, parent,
        proc(): bool = value.val >= 0,
        proc(): MockNode =
          inc constructions
          onCleanup proc() = inc cleanups
          let node = renderer.createElement("span")
          createRenderEffect proc() =
            renderer.setTextContent(node, $value.val)
          node,
        proc(): MockNode =
          inc constructions
          onCleanup proc() = inc cleanups
          let node = renderer.createElement("em")
          createRenderEffect proc() =
            renderer.setTextContent(node, $value.val)
          node)
    let first = parent.children[0]
    value.val = 2
    check parent.children[0] == first
    check first.textContent == "2"
    check constructions == 1
    check cleanups == 0

    value.val = -1
    check cleanups == 1
    check constructions == 2
    let fallback = parent.children[0]
    value.val = -2
    check parent.children[0] == fallback
    check fallback.textContent == "-2"
    check constructions == 2
    check cleanups == 1

    value.val = 3
    check parent.children[0].textContent == "3"
    check constructions == 3
    check cleanups == 2
    let last = parent.children[0]
    disposeShow()
    check cleanups == 3
    value.val = 4
    check last.textContent == "3"

  test "test_error_boundary_catches":
    ## ErrorBoundary renders fallback when child throws
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let parent = renderer.createElement("div")

      errorBoundary(renderer, parent,
        proc(): MockNode =
          raise newException(CatchableError, "boom")
        ,
        proc(err: ref CatchableError): MockNode =
          let node = renderer.createElement("span")
          let txt = renderer.createTextNode("Error: " & err.msg)
          renderer.appendChild(node, txt)
          node
      )

      check parent.children.len == 1
      check parent.children[0].textContent == "Error: boom"

  test "test_dsl_nested_components":
    ## Nested components create proper owner hierarchy
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var outerOwner: OwnerBase
      var innerOwner: OwnerBase

      # Simulate nested component pattern
      let root = ui(renderer):
        tdiv:
          tdiv:
            text "inner"

      # Verify nested structure
      check root.tag == "div"
      check root.children.len == 1
      check root.children[0].tag == "div"
      check root.children[0].children.len == 1
      check root.children[0].children[0].text == "inner"

      # Verify owner hierarchy by creating effects in nested roots
      var outerDispose: proc()
      var innerDispose: proc()
      var outerVal = 0
      var innerVal = 0
      let s = createSignal(0)

      createRoot do (d1: proc()):
        outerDispose = d1
        outerOwner = getOwner()
        createEffect do:
          outerVal = s.val
        createRoot do (d2: proc()):
          innerDispose = d2
          innerOwner = getOwner()
          createEffect do:
            innerVal = s.val

      s.val = 5
      check outerVal == 5
      check innerVal == 5

      # Disposing inner shouldn't affect outer
      innerDispose()
      s.val = 10
      check outerVal == 10
      check innerVal == 5  # Disposed, not updated

      # Verify owner hierarchy
      check innerOwner.owner == outerOwner

  test "test_dsl_appends_helper_proc_result":
    ## Component/helper procs returning nodes compose naturally inside ui blocks.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()

      let root = ui(renderer):
        tdiv:
          renderAddButton(renderer)

      check root.tag == "div"
      check root.children.len == 1
      check root.children[0].tag == "button"
      check root.children[0].attributes["class"] == "add"
      check root.children[0].textContent == "Add"

  test "test_dsl_appends_helper_proc_result_in_if_else_branch":
    ## Helper procs returning nodes also append from natural if/else branches.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let showFallback = true

      let root = ui(renderer):
        tdiv:
          if not showFallback:
            span: text "primary"
          else:
            renderAddButton(renderer)

      check root.tag == "div"
      check root.children.len == 1
      check root.children[0].tag == "button"
      check root.children[0].attributes["class"] == "add"
      check root.children[0].textContent == "Add"

  test "test_dsl_if_true_branch":
    ## if statement inside ui body renders the true branch
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let cond = true
      let root = ui(renderer):
        tdiv:
          if cond:
            span: text "yes"
          else:
            span: text "no"

      check root.children.len == 1
      check root.children[0].tag == "span"
      check root.children[0].textContent == "yes"

  test "test_dsl_if_false_branch":
    ## if statement inside ui body renders the else branch
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let cond = false
      let root = ui(renderer):
        tdiv:
          if cond:
            span: text "yes"
          else:
            span: text "no"

      check root.children.len == 1
      check root.children[0].tag == "span"
      check root.children[0].textContent == "no"

  test "test_dsl_for_loop":
    ## for loop inside ui body creates children for each iteration
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = @["alpha", "beta", "gamma"]
      let root = ui(renderer):
        ul:
          for item in items:
            let s = item  # copy to avoid lent capture
            li: text s

      check root.tag == "ul"
      check root.children.len == 3
      check root.children[0].textContent == "alpha"
      check root.children[1].textContent == "beta"
      check root.children[2].textContent == "gamma"

  test "test_dsl_case_statement":
    ## case statement inside ui body selects the correct branch
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      type Color = enum red, green, blue
      let c = green
      let root = ui(renderer):
        tdiv:
          case c
          of red:
            span: text "RED"
          of green:
            span: text "GREEN"
          of blue:
            span: text "BLUE"

      check root.children.len == 1
      check root.children[0].textContent == "GREEN"

  test "test_dsl_nested_if_for":
    ## if and for can be nested inside each other in the DSL
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let showList = true
      let items = @["x", "y"]
      let root = ui(renderer):
        tdiv:
          if showList:
            for item in items:
              let s = item
              span: text s

      check root.children.len == 2
      check root.children[0].textContent == "x"
      check root.children[1].textContent == "y"

# ---------------------------------------------------------------------------
# `std/sugar` interop
#
# These tests pin down which `std/sugar` idioms compose cleanly with the `ui`
# DSL — the answers aren't obvious because the DSL macro inspects AST shapes
# at compile time, and sugar expansions can produce shapes the macro doesn't
# match. The intent is that examples and user code can use sugar's `=>` and
# `capture` wherever they'd reach for a `proc(...) = ...` block.
# ---------------------------------------------------------------------------
suite "DSL — std/sugar interop":
  test "onclick accepts () => stmt closure":
    ## sugar's `=>` produces `proc() = stmt`, which is exactly what `onclick`
    ## consumes (handler: proc() in MockRenderer.addEventListener). The
    ## one-line form should work without a `proc()` wrapper.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var clicked = 0
      let root = ui(renderer):
        button(onclick = () => (inc clicked)):
          text "Click"
      check clicked == 0
      root.fireEvent("click")
      check clicked == 1
      root.fireEvent("click")
      check clicked == 2
      dispose()

  test "onclick accepts () => (stmt; stmt) multi-statement closure":
    ## Multiple statements packed into a tuple-style group. The trailing
    ## value is whatever the last statement returns; for void side
    ## effects this stays a `proc()`.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var trail: seq[int] = @[]
      let root = ui(renderer):
        button(onclick = () => (trail.add 1; trail.add 2; trail.add 3)):
          text "Click"
      root.fireEvent("click")
      check trail == @[1, 2, 3]
      dispose()

  test "onclick closure can write to an enclosing signal":
    ## A common shape — the click handler bumps a signal that the rest of
    ## the tree reacts to. Verifies the `=>` body sees the surrounding
    ## scope and that signal writes through it run through the normal
    ## reactive cascade.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let count = createSignal(0)
      var rendered = -1
      let root = ui(renderer):
        tdiv:
          button(onclick = () => (count.val = count.val + 1)):
            text "+"
          span: text $count.val
      createEffect do:
        rendered = count.val
      check rendered == 0
      root.children[0].fireEvent("click")
      check count.val == 1
      check rendered == 1
      root.children[0].fireEvent("click")
      check count.val == 2
      check rendered == 2
      dispose()

  test "capture creates per-iteration closures for buttons":
    ## The classic loop-closure trap: without `capture`, every handler
    ## sees the final loop value. With `capture i`, each handler keeps
    ## its own `i`. This is one of the headline reasons sugar exists, and
    ## it should compose with the DSL.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let parent = renderer.createElement("div")
      var lastClicked = -1
      for i in 0 ..< 4:
        capture i:
          let btn = ui(renderer):
            button(onclick = () => (lastClicked = i)):
              text $i
          renderer.appendChild(parent, btn)
      check parent.children.len == 4
      parent.children[0].fireEvent("click")
      check lastClicked == 0
      parent.children[2].fireEvent("click")
      check lastClicked == 2
      parent.children[3].fireEvent("click")
      check lastClicked == 3
      dispose()

  test "=> closure works as a builder passed to a helper":
    ## Helpers that accept a `() -> MockNode` builder argument should
    ## also accept the sugar shorthand. Lets users pull DSL fragments
    ## into reusable layout helpers without a `proc():` wrapper at every
    ## call site. Note: a `:` DSL block can't appear inside `=>`'s parens
    ## directly (Nim parser limitation), so the typical pattern is to
    ## name the inner builder and reference it from the `=>` body.
    proc panel(r: MockRenderer; build: () -> MockNode): MockNode =
      let p = r.createElement("div")
      r.setAttribute(p, "class", "panel")
      r.appendChild(p, build())
      p

    proc buildSaveButton(r: MockRenderer): MockNode =
      ui(r):
        button(class = "primary"): text "Save"

    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let p = renderer.panel(() => buildSaveButton(renderer))
      check p.attributes["class"] == "panel"
      check p.children.len == 1
      check p.children[0].tag == "button"
      check p.children[0].attributes["class"] == "primary"
      dispose()

  test "text directive does NOT accept () => closure (documented gap)":
    ## The DSL's `text` directive consumes an *expression* and wraps the
    ## evaluation itself in a render effect — it does not consume a
    ## builder closure. The right shape is `text $signal.val`, not
    ## `text () => $signal.val`. This test pins that in: the working
    ## form must compile and behave reactively.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let count = createSignal(0)
      let root = ui(renderer):
        span: text $count.val
      check root.children[0].text == "0"
      count.val = 42
      check root.children[0].text == "42"
      dispose()

  test "onclick accepts (ev) => stmt closure receiving the event":
    ## A handler that wants to inspect the event uses sugar's
    ## `(ev: MockEvent) => …` form. The renderer's `addEventListener`
    ## now overloads on handler arity: the no-arg overload from earlier
    ## tests, plus this event-arg overload. Nim picks the right one
    ## from the closure's signature.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var seenType = ""
      var seenTarget: MockNode = nil
      let root = ui(renderer):
        button(onclick = (ev: MockEvent) => (seenType = ev.`type`;
                                              seenTarget = ev.target)):
          text "Click"
      root.fireEvent("click")
      check seenType == "click"
      check seenTarget == root
      dispose()

  test "(ev) => preventDefault marks the event as defaultPrevented":
    ## Handlers can call `preventDefault` to flag the event. The mock
    ## records this on the event itself so tests can assert that the
    ## handler ran the prevention path.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        button(onclick = (ev: MockEvent) => ev.preventDefault()):
          text "Submit"
      let ev = MockEvent(`type`: "click", target: root, currentTarget: root)
      root.fireEventWith("click", ev)
      check ev.defaultPrevented
      check not ev.propagationStopped
      dispose()

  test "(ev) => stopPropagation marks the event as propagationStopped":
    ## Symmetric to the preventDefault test — `stopPropagation` flips
    ## a separate flag on the same event object.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        button(onclick = (ev: MockEvent) => ev.stopPropagation()):
          text "Stop"
      let ev = MockEvent(`type`: "click", target: root, currentTarget: root)
      root.fireEventWith("click", ev)
      check ev.propagationStopped
      check not ev.defaultPrevented
      dispose()

  test "no-arg and event-arg handlers can coexist on the same element":
    ## Nim resolves each handler's overload independently from its
    ## closure type. Attaching one handler of each shape to the same
    ## element should run both — fireEvent invokes the no-arg seq,
    ## then synthesises a MockEvent for the event-arg seq.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var noArgRan = 0
      var evArgType = ""
      let root = ui(renderer):
        button(onclick = () => (inc noArgRan)):
          text "A"
      # The DSL only emits a single onclick from one element, so to
      # exercise the coexistence path we register the second handler
      # directly through the renderer overload.
      renderer.addEventListener(root, "click",
          (ev: MockEvent) => (evArgType = ev.`type`))
      root.fireEvent("click")
      check noArgRan == 1
      check evArgType == "click"
      dispose()

  test "event-arg overload applies uniformly to non-click events":
    ## The overload selection is purely on handler arity — it does NOT
    ## look at the event name. This pins down that `oninput`,
    ## `onkeydown`, `onchange`, etc. all accept the same `(ev) => …`
    ## shorthand. If any future change started gating overloads by
    ## event name, this test would fail.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var inputType = ""
      var keydownType = ""
      var changeNoArg = 0
      let root = ui(renderer):
        input(oninput = (ev: MockEvent) => (inputType = ev.`type`),
              onkeydown = (ev: MockEvent) => (keydownType = ev.`type`),
              onchange = () => (inc changeNoArg))
      root.fireEvent("input")
      root.fireEvent("keydown")
      root.fireEvent("change")
      check inputType == "input"
      check keydownType == "keydown"
      check changeNoArg == 1
      dispose()

  test "ev.target identity is the firing node across event types":
    ## `target` should reference the node that fired the event, not the
    ## element the listener was attached to. With `fireEvent` synthesising
    ## the event on `node`, that means target == node for every event.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var clickTarget: MockNode = nil
      var inputTarget: MockNode = nil
      let root = ui(renderer):
        input(onclick = (ev: MockEvent) => (clickTarget = ev.target),
              oninput = (ev: MockEvent) => (inputTarget = ev.target))
      root.fireEvent("click")
      root.fireEvent("input")
      check clickTarget == root
      check inputTarget == root
      dispose()

suite "DSL — inline event-handler attributes":
  ## An `on*` attribute whose value has type `string` is an HTML attribute,
  ## set with `setAttribute`, and gets no listener; a proc value is a
  ## listener exactly as before.
  test "a string literal is set as the attribute, without a listener":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        form(action = "/x", onsubmit = "return confirm('a\"&b')"):
          text "f"
      check root.attributes["onsubmit"] == "return confirm('a\"&b')"
      check root.attributes["action"] == "/x"
      check root.eventListeners.len == 0
      check root.eventHandlers.len == 0
      dispose()

  test "a string variable is set as the attribute, without a listener":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let script = "go(this.dataset.url)"
      let root = ui(renderer):
        button(`data-url` = "/u", onclick = script):
          text "b"
      check root.attributes["onclick"] == script
      check "click" notin root.eventListeners
      check root.eventHandlers.len == 0
      dispose()

  test "a string expression is reactive, as any dynamic attribute":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let script = createSignal("a()")
      let root = ui(renderer):
        button(onclick = script.val):
          text "b"
      check root.attributes["onclick"] == "a()"
      script.val = "b()"
      check root.attributes["onclick"] == "b()"
      check root.eventListeners.len == 0
      dispose()

  test "string and proc handlers on one element":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var clicked = 0
      let root = ui(renderer):
        input(`type` = "checkbox", onchange = "this.form.submit()",
              onclick = proc() = inc clicked)
      check root.attributes["onchange"] == "this.form.submit()"
      check "onclick" notin root.attributes
      check "change" notin root.eventListeners
      root.fireEvent("click")
      check clicked == 1
      dispose()

  test "a proc variable and an event-taking lambda stay listeners":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var clicked = 0
      var seen = ""
      let handler = proc() = inc clicked
      let root = ui(renderer):
        button(onclick = handler, onkeydown = (ev: MockEvent) => (seen = ev.`type`)):
          text "b"
      check "onclick" notin root.attributes
      check "onkeydown" notin root.attributes
      root.fireEvent("click")
      root.fireEvent("keydown")
      check clicked == 1
      check seen == "keydown"
      dispose()

# A fragment cannot be the root of `ui(renderer):` (a renderer has no
# fragment node), and `doctype` has no client form. The probes are written
# so that they COMPILE on a macro that does not know the two nodes (there a
# `fragment:` is an element and `doctype()` a helper call): they
# discriminate.

const clientRootFragmentRejected = not compiles(
  block:
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        fragment:
          p: text "a"
    discard probe(MockRenderer())
)

const clientNestedFragmentCompiles = compiles(
  block:
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        tdiv:
          fragment:
            p: text "a"
    discard probe(MockRenderer())
)

const clientDoctypeRejected = not compiles(
  block:
    proc doctype(r: MockRenderer): MockNode = r.createElement("x")
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        tdiv:
          doctype(r)
    discard probe(MockRenderer())
)

const clientHelperCallCompiles = compiles(
  block:
    proc helper(r: MockRenderer): MockNode = r.createElement("x")
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        tdiv:
          helper(r)
    discard probe(MockRenderer())
)

proc tagsAndTexts(n: MockNode): seq[string] =
  for c in n.children:
    result.add c.tag & ":" & c.textContent

suite "DSL — fragments":
  test "a fragment's children are appended to the enclosing element, in order":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = @["b", "c"]
      let root = ui(renderer):
        ul:
          li: text "a"
          fragment:
            for it in items:
              let shown = it
              li: text shown
            fragment:
              li: text "d"
          li: text "e"
      check root.tag == "ul"
      check root.tagsAndTexts == @["li:a", "li:b", "li:c", "li:d", "li:e"]
      dispose()

  test "a fragment in a branch, with statements at its top level":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let show = true
      let root = ui(renderer):
        tdiv:
          if show:
            fragment:
              let label = "x"
              span: text label
              span: text "y"
          else:
            span: text "hidden"
      check root.tagsAndTexts == @["span:x", "span:y"]
      dispose()

  test "a fragment cannot be the root of a client block":
    check clientRootFragmentRejected
    check clientNestedFragmentCompiles

  test "doctype has no client form":
    check clientDoctypeRejected
    check clientHelperCallCompiles

# Control flow inside an element. A `when` keeps its compile-time choice of
# branch on the client (the branches not taken are not compiled), as on the
# server backends (`test_dsl_ssr.nim`). Markup inside a `while`, a `try` or a
# `block` renders on no backend, and is refused with one error naming the
# construct; the error's text is checked by `nim check` over the fixtures in
# `tests/dsl/control_flow/` (`test_dsl_ssr.nim`).

const clientWhileMarkupRejected = not compiles(
  block:
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        tdiv:
          var n = 0
          while n < 1:
            inc n
            p: text "inside"
    discard probe(MockRenderer())
)

const clientTryMarkupRejected = not compiles(
  block:
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        tdiv:
          try:
            p: text "inside"
          except CatchableError:
            discard
    discard probe(MockRenderer())
)

const clientBlockMarkupRejected = not compiles(
  block:
    proc probe(r: MockRenderer): MockNode =
      ui(r):
        tdiv:
          block:
            p: text "inside"
    discard probe(MockRenderer())
)

suite "DSL — control flow inside an element":
  test "a when renders the branch chosen at compile time, in place":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        tdiv:
          h1: text "t"
          when false:
            p: text notDeclaredAnywhere
          elif true:
            p:
              span: text "inside"
          else:
            p: text "never"
          hr
      check root.tagsAndTexts == @["h1:t", "p:inside", "hr:"]
      check root.children[1].children.len == 1
      check root.children[1].children[0].tag == "span"
      dispose()

  test "a when with no branch taken adds nothing":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        ul:
          li: text "a"
          when false:
            li: text notDeclaredAnywhere
          li: text "c"
      check root.tagsAndTexts == @["li:a", "li:c"]
      dispose()

  test "markup inside a while, a try or a block is refused":
    check clientWhileMarkupRejected
    check clientTryMarkupRejected
    check clientBlockMarkupRejected

  test "positive control: the same constructs without markup compile and render":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var n = 0
      let root = ui(renderer):
        tdiv:
          while n < 2:
            inc n
          try:
            n = n * 10
          except CatchableError:
            discard
          block:
            inc n
          p: text "shown"
      check n == 21
      check root.tagsAndTexts == @["p:shown"]
      dispose()

# ---------------------------------------------------------------------------
# Loop iterations keep their own values
#
# A `for` inside `ui(r)` is a plain Nim loop, and every closure created in a
# Nim loop body shares the one environment of the enclosing proc. The render
# effects the DSL emits for dynamic attributes and text are such closures: if
# they captured the loop's variables (and the element they write to) from that
# shared environment, every effect would see the LAST iteration's values once
# it re-ran, so the earlier elements would stay stale after a signal write.
# ---------------------------------------------------------------------------
iterator labelledRows(): (string, string) =
  ## Yields copies, unlike `items` over a `seq`, which yields `lent` values.
  for row in [("alpha", "1"), ("beta", "2"), ("gamma", "3")]:
    yield row

suite "DSL — loop iterations keep their own values":
  test "text and attributes update every iteration after construction":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let suffix = createSignal("before")
      let root = ui(r):
        tdiv:
          for i, label in ["alpha", "beta", "gamma"]:
            span(title = label & suffix.val):
              text $i & label & suffix.val
      for value in ["before", "after", "again"]:
        suffix.val = value
        for i, label in ["alpha", "beta", "gamma"]:
          check root.children[i].attributes["title"] == label & value
          check root.children[i].children[0].text == $i & label & value
      dispose()

  test "tuple-destructured loop variables":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let selected = createSignal("")
      let root = ui(r):
        tdiv:
          for (label, value) in labelledRows():
            span(title = label & value & (if selected.val == label: "*" else: "")):
              text value
      check root.children.len == 3
      for pick in ["alpha", "gamma", ""]:
        selected.val = pick
        var i = 0
        for (label, value) in labelledRows():
          let mark = if pick == label: "*" else: ""
          check root.children[i].attributes["title"] == label & value & mark
          check root.children[i].children[0].text == value
          inc i
      dispose()

  test "a loop variable yielded as lent can drive an effect":
    # `items` over a `seq` yields `lent` values, which no closure may
    # capture; each effect gets its own copy instead.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let suffix = createSignal("before")
      let rows = @[("alpha", "1"), ("beta", "2"), ("gamma", "3")]
      let root = ui(r):
        tdiv:
          for (label, value) in rows:
            span(title = label & value & suffix.val)
      for s in ["before", "after"]:
        suffix.val = s
        for i, (label, value) in rows:
          check root.children[i].attributes["title"] == label & value & s
      dispose()

  test "body-local values and nested loops":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let suffix = createSignal("a")
      let root = ui(r):
        table:
          for row in 0 .. 1:
            let rowName = "r" & $row
            tr(title = rowName & suffix.val):
              for col in 0 .. 2:
                td(title = rowName & "c" & $col & suffix.val):
                  text $(row * 10 + col) & suffix.val
      for value in ["a", "b"]:
        suffix.val = value
        for row in 0 .. 1:
          let tr = root.children[row]
          check tr.attributes["title"] == "r" & $row & value
          check tr.children.len == 3
          for col in 0 .. 2:
            check tr.children[col].attributes["title"] == "r" & $row & "c" & $col & value
            check tr.children[col].children[0].text == $(row * 10 + col) & value
      dispose()

  test "break and continue still steer the loop":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let suffix = createSignal("x")
      let root = ui(r):
        tdiv:
          for i in 0 .. 9:
            if i == 1:
              continue
            if i == 4:
              break
            span(title = $i & suffix.val)
      check root.children.len == 3
      for value in ["x", "y"]:
        suffix.val = value
        for k, i in [0, 2, 3]:
          check root.children[k].attributes["title"] == $i & value
      dispose()

# Which loop-local names an effect receives: only those declared BEFORE it in
# a scope that encloses it, and never a name in a field or key position.
type
  LoopRow = object
    name, label: string
    pinned: bool
    cells: seq[string]
  RowConfig = object
    label: string
  TokenHolder = object
    token: string

iterator copies[T](s: seq[T]): T =
  for x in s:
    yield x

proc tokenTag(token: int): string = "t" & $token

let loopRows = @[
  LoopRow(name: "r0", label: "zero", pinned: true, cells: @["a", "b"]),
  LoopRow(name: "r1", label: "one", pinned: false, cells: @["c"])]

suite "DSL — loop effects read only the names in scope":
  test "a name declared after the effect, in its element's children":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let s = createSignal("x")
      let config = RowConfig(label: "cfg")
      let root = ui(r):
        ul:
          for i in 0 .. 1:
            li(title = config.label & s.val):
              let label = "row" & $i
              text label
      for value in ["x", "y"]:
        s.val = value
        for i in 0 .. 1:
          check root.children[i].attributes["title"] == "cfg" & value
          check root.children[i].children[0].text == "row" & $i
      dispose()

  test "a name an inner loop declares, read as a field outside it":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let s = createSignal("x")
      let root = ui(r):
        table:
          for row in copies(loopRows):
            tr(title = row.name & s.val):
              for name in copies(row.cells):
                td: text name & s.val
      for value in ["x", "y"]:
        s.val = value
        for i, row in loopRows:
          let tr = root.children[i]
          check tr.attributes["title"] == row.name & value
          check tr.children.len == row.cells.len
          for j, cell in row.cells:
            check tr.children[j].children[0].text == cell & value
      dispose()

  test "a name a sibling branch declares":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let suffix = createSignal("x")
      var label = "outer1"
      let root = ui(r):
        tdiv:
          for row in loopRows:
            if row.pinned:
              let label = row.label
              b: text label & suffix.val
            span(title = row.label & suffix.val)
            i(title = label & suffix.val)
      check root.children.len == 5
      for value in ["x", "y"]:
        if value == "y":
          label = "outer2"
        suffix.val = value
        check root.children[0].children[0].text == "zero" & value
        check root.children[1].attributes["title"] == "zero" & value
        check root.children[3].attributes["title"] == "one" & value
        # The `label` the branch declared is out of scope here: this is the
        # outer variable, read live.
        check root.children[2].attributes["title"] == label & value
        check root.children[4].attributes["title"] == label & value
      dispose()

  test "an outer variable read before the body declares its name stays live":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let s = createSignal("x")
      var label = "outer1"
      let root = ui(r):
        tdiv:
          for row in copies(loopRows):
            span(title = row.label & "/" & label & s.val)
            let label = "inner" & row.name
            p: text label
      check root.children[0].attributes["title"] == "zero/outer1x"
      label = "outer2"
      s.val = "y"
      check root.children[0].attributes["title"] == "zero/outer2y"
      check root.children[2].attributes["title"] == "one/outer2y"
      check root.children[1].children[0].text == "innerr0"
      check root.children[3].children[0].text == "innerr1"
      dispose()

  test "field, tuple-field and named-argument names are not reads":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let s = createSignal("x")
      var holder = TokenHolder(token: "h")
      let root = ui(r):
        tdiv:
          for i in 0 .. 1:
            let token = "local" & $i
            span(title = holder.token & $(token: i) & tokenTag(token = i) & s.val):
              text token
      check root.children[0].attributes["title"] == "h" & $(token: 0) & "t0x"
      for value in ["y", "z"]:
        holder.token = "h" & value
        s.val = value
        for i in 0 .. 1:
          check root.children[i].attributes["title"] ==
            "h" & value & $(token: i) & "t" & $i & value
          check root.children[i].children[0].text == "local" & $i
      dispose()

  test "a body var is copied when its effect is created":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let s = createSignal("x")
      let root = ui(r):
        tdiv:
          for i in 0 .. 1:
            var tag = "early" & $i
            span(title = tag & s.val)
            tag = "late" & $i
      check root.children[0].attributes["title"] == "early0x"
      check root.children[1].attributes["title"] == "early1x"
      s.val = "y"
      check root.children[0].attributes["title"] == "early0y"
      check root.children[1].attributes["title"] == "early1y"
      dispose()
