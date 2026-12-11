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

# An `of`, `elif` or `else` that follows a one-line `tag: children` at the
# same indentation is attached by Nim's parser to that call. A `case` takes
# the `of` and `else` sections back as its branches (the README's one-line
# form); an element call that still carries one, such as the `else` of a
# one-line `if`, is refused rather than dropped with its markup.

const clientOneLineIfElseRejected = not compiles(
  block:
    proc probe(r: MockRenderer; shown: bool): MockNode =
      ui(r):
        tdiv:
          if shown: span: text "A"
          else: span: text "B"
    discard probe(MockRenderer(), false)
)

const clientIndentedIfElseCompiles = compiles(
  block:
    proc probe(r: MockRenderer; shown: bool): MockNode =
      ui(r):
        tdiv:
          if shown:
            span: text "A"
          else:
            span: text "B"
    discard probe(MockRenderer(), false)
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

  test "a one-line case renders the branch its value selects":
    ## The README's one-line form. Nim's parser attaches each later `of` or
    ## `else` to the call that ends the branch before it (`of "error"` to
    ## the `span:` of `of "ok"`, `else` to the `span:` of `of "error"`);
    ## each is still a branch of the `case`, as on the server backends.
    proc statusBadge(r: MockRenderer; status: string): MockNode =
      ui(r):
        tdiv:
          case status
          of "ok": span: text "OK"
          of "error": span: text "Error"
          else: span: text "Unknown"
    proc nestedBadge(r: MockRenderer; status: string): MockNode =
      # The section goes to the innermost call on the line, the `span:`.
      ui(r):
        tdiv:
          case status
          of "ok": p: span: text "OK"
          else: p: span: text "Other"
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      check r.statusBadge("ok").tagsAndTexts == @["span:OK"]
      check r.statusBadge("error").tagsAndTexts == @["span:Error"]
      check r.statusBadge("zzz").tagsAndTexts == @["span:Unknown"]
      check r.nestedBadge("ok").tagsAndTexts == @["p:OK"]
      check r.nestedBadge("zzz").tagsAndTexts == @["p:Other"]
      dispose()

  test "an else attached to an element outside a case is refused":
    check clientOneLineIfElseRejected
    check clientIndentedIfElseCompiles

suite "DSL — tag names, event names and style routing":
  test "a keyword-safe alias creates the HTML tag it stands for":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        tdiv:
          tspan: text "a"
          taside: text "b"
          ttemplate: text "c"
      check root.tag == "div"
      check root.children.len == 3
      check root.children[0].tag == "span"
      check root.children[1].tag == "aside"
      check root.children[2].tag == "template"
      dispose()

  test "an on* attribute listens to the lowercased event":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      var clicks = 0
      let root = ui(renderer):
        button(onClick = proc() = inc clicks):
          text "go"
      check "click" in root.eventListeners
      check "Click" notin root.eventListeners
      root.fireEvent("click")
      check clicks == 1
      dispose()

  test "style properties become styles, named with dashes for underscores":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        tdiv(pointer_events = "none", min_width = "10px",
             background_color = "red", title = "t"):
          text "x"
      check root.styles.getOrDefault("pointer-events") == "none"
      check root.styles.getOrDefault("min-width") == "10px"
      check root.styles.getOrDefault("background-color") == "red"
      check "pointer-events" notin root.attributes
      check "pointer_events" notin root.attributes
      check "min-width" notin root.attributes
      check "background_color" notin root.attributes
      # Not a style property: an attribute.
      check root.attributes.getOrDefault("title") == "t"
      check "title" notin root.styles
      dispose()

  test "a `$`-prefixed literal class is set and styled as the bare literal":
    # `$"p-4"` is a string expression, and a static one, as `"p-4"` is
    # (`isDynamic`): on a native target its Tailwind utilities expand as
    # the bare literal's do (to nothing when the loaded map does not list
    # them); under JS the class is set alone.
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let bare = ui(renderer):
        tdiv(class = "p-4"):
          discard
      let prefixed = ui(renderer):
        tdiv(class = $"p-4"):
          discard
      check prefixed.attributes.getOrDefault("class") == "p-4"
      check prefixed.styles == bare.styles
      dispose()

proc labelledSpan(renderer: MockRenderer; label: proc(): string): MockNode =
  ## A span whose text follows `label`, in a render effect.
  let node = renderer.createElement("span")
  createRenderEffect do:
    renderer.setTextContent(node, label())
  node

suite "DSL — list and conditional components":
  test "forEachKeyed: a moved row keeps its node and reads its new index":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = createSignal(@["a", "b", "c"])
      let parent = renderer.createElement("div")
      forEachKeyed(renderer, parent,
        proc(): seq[string] = items.val,
        proc(item: proc(): string, index: proc(): int): MockNode =
          labelledSpan(renderer, proc(): string = item() & $index()))
      check parent.textContent == "a0b1c2"
      let (nodeA, nodeB, nodeC) =
        (parent.children[0], parent.children[1], parent.children[2])
      items.val = @["c", "a", "b"]
      check parent.children == @[nodeC, nodeA, nodeB]
      check parent.textContent == "c0a1b2"
      dispose()

  test "forEachKeyed: a removed row's effects stop, a kept row's keep running":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = createSignal(@["a", "b"])
      let tick = createSignal(0)
      let parent = renderer.createElement("div")
      var runs = initTable[string, int]()
      forEachKeyed(renderer, parent,
        proc(): seq[string] = items.val,
        proc(item: proc(): string, index: proc(): int): MockNode =
          let name = item()
          createRenderEffect do:
            discard tick.val
            runs[name] = runs.getOrDefault(name) + 1
          renderer.createElement("span"))
      check runs == {"a": 1, "b": 1}.toTable
      items.val = @["a"]
      tick.val = 1
      check runs == {"a": 2, "b": 1}.toTable
      check parent.children.len == 1
      dispose()

  test "indexEach: a shorter list removes the trailing nodes":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let items = createSignal(@[1, 2, 3])
      let parent = renderer.createElement("div")
      indexEach(renderer, parent,
        proc(): seq[int] = items.val,
        proc(item: proc(): int, index: int): MockNode =
          labelledSpan(renderer, proc(): string = $index & ":" & $item()))
      check parent.textContent == "0:11:22:3"
      let first = parent.children[0]
      items.val = @[7]
      check parent.children.len == 1
      check parent.children[0] == first
      check parent.textContent == "0:7"
      items.val = @[7, 8]
      check parent.children.len == 2
      check parent.textContent == "0:71:8"
      dispose()

  test "show: a condition that starts false renders the fallback at once":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let visible = createSignal(false)
      let parent = renderer.createElement("div")
      show(renderer, parent,
        proc(): bool = visible.val,
        proc(): MockNode = labelledSpan(renderer, proc(): string = "visible"),
        proc(): MockNode = labelledSpan(renderer, proc(): string = "hidden"))
      check parent.children.len == 1
      check parent.textContent == "hidden"
      visible.val = true
      check parent.children.len == 1
      check parent.textContent == "visible"
      dispose()

# A renderer's typed paint setter (see `paintOnlyProperties` in `dsl/ui`):
# the DSL writes a dynamic paint-only style through it when the renderer
# has one. This one records the write and applies it as `setStyle` would,
# so every other test in this file renders as before.
var paintWrites: seq[string]
proc setPaintStyle(r: MockRenderer; node: MockNode; prop, value: string) =
  paintWrites.add prop & "=" & value
  r.setStyle(node, prop, value)

suite "DSL — typed setters and hydration flags":
  test "a dynamic paint-only style goes through the typed paint setter":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let bg = createSignal("red")
      let w = createSignal("10px")
      paintWrites = @[]
      let root = ui(renderer):
        tdiv(background_color = bg.val, opacity = "0.5", width = w.val):
          text "x"
      # Dynamic and paint-only: the typed setter. Static, or a layout
      # property: the contract operation.
      check paintWrites == @["background-color=red"]
      check root.styles.getOrDefault("background-color") == "red"
      check root.styles.getOrDefault("opacity") == "0.5"
      check root.styles.getOrDefault("width") == "10px"
      bg.val = "blue"
      w.val = "20px"
      check paintWrites == @["background-color=red", "background-color=blue"]
      check root.styles.getOrDefault("background-color") == "blue"
      check root.styles.getOrDefault("width") == "20px"
      dispose()

  test "hydrate and needsId are server directives, not client attributes":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = ui(renderer):
        tdiv(hydrate = true, class = "c"):
          span(needsId = true): text "x"
      check root.attributes.getOrDefault("class") == "c"
      check "hydrate" notin root.attributes
      check "needsId" notin root.children[0].attributes
      check root.textContent == "x"
      dispose()

suite "DSL — errorBoundary recovery":
  test "the content comes back only when every failing computation recovers":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let parent = renderer.createElement("div")
      let a = createSignal(0)
      let b = createSignal(0)
      errorBoundary(renderer, parent,
        proc(): MockNode =
          let node = renderer.createElement("p")
          renderer.appendChild(node, renderer.createTextNode("content"))
          createRenderEffect do:
            if a.val == 1: raise newException(ValueError, "a failed")
          createRenderEffect do:
            if b.val == 1: raise newException(ValueError, "b failed")
          node,
        proc(err: ref CatchableError): MockNode =
          labelledSpan(renderer, proc(): string = err.msg))
      check parent.textContent == "content"
      a.val = 1
      check parent.textContent == "a failed"
      b.val = 1
      check parent.textContent == "b failed"
      a.val = 0
      # `b`'s computation still fails: the fallback stays.
      check parent.children.len == 1
      check parent.textContent == "b failed"
      b.val = 0
      check parent.children.len == 1
      check parent.textContent == "content"
      dispose()

# A renderer's typed text setter: the DSL writes dynamic text through it
# when the renderer has one. Recorded, then applied as `setTextContent`.
var textWrites: seq[string]
proc setNodeText(r: MockRenderer; node: MockNode; text: string) =
  textWrites.add text
  r.setTextContent(node, text)

suite "DSL — text, raw and typed text":
  test "dynamic text goes through the typed text setter; static text does not":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let n = createSignal(1)
      textWrites = @[]
      let root = ui(renderer):
        tdiv:
          span: text "static"
          span: text $n.val
      check textWrites == @["1"]
      check root.textContent == "static1"
      n.val = 2
      check textWrites == @["1", "2"]
      check root.textContent == "static2"
      dispose()

  test "raw markup goes to appendRawHtml; a raw node is appended as a child":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let made = renderer.createElement("em")
      let root = ui(renderer):
        tdiv:
          raw "<b>bold</b>"
          raw made
      check root.children.len == 2
      check root.children[0].kind == mnkText
      check root.children[0].text == "<b>bold</b>"
      check root.children[1] == made
      dispose()
