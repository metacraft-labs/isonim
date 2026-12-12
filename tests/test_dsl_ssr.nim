## Tests for the bare `ui:` form (SSR mode DSL) and isomorphicUi.
## Verifies that the same DSL syntax generates correct HTML strings
## for server-side rendering.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## The string-mode tests use no mocks (pure `ui:` → HTML). The single
## `isomorphicUi` client-mode test builds its tree with MockRenderer,
## the framework's shipped in-memory `RendererBackend`
## (`isonim/testing/mock_dom`) — the real boundary for asserting tree
## shape; a production renderer here would test the renderer, not the
## client/server mode split.

import unittest
import std/[os, osproc, strutils, tables]
import isonim/core/[signals, owner]
import isonim/dsl/ui
import isonim/ssr/escape
import isonim/ssr/markers
import isonim/ssr/stream
import isonim/testing/mock_dom
import isonim/ssr/renderer
import fixtures/ssr_key_order
import isonim/dsl/[isomorphic, iso_view]

# `uiIsomorphic` and `{.isoView.}` declare procs, so their fixtures live at
# the top level. Each opens with a doc comment: documentation for the
# generated procs, never a DSL node.
uiIsomorphic greetingSection:
  ## The greeting: one root.
  tdiv(class = "greet"):
    h1: text "Hi"

uiIsomorphic pairSection:
  ## Two roots, wrapped as any multi-root block is.
  p: text "a"
  p: text "b"

proc cardView(r: IsoRenderer; title: string): IsoNode {.isoView.} =
  ## A card: one root.
  tdiv(class = "card"):
    h2: text title

proc pairView(r: IsoRenderer): IsoNode {.isoView.} =
  ## Two roots.
  p: text "a"
  p: text "b"

suite "ui (SSR string mode)":
  test "static_elements":
    ## Basic static HTML generation
    let html = ui:
      tdiv(class = "container"):
        h1: text "Hello"
        p: text "World"

    check "<div" in html
    check "class=\"container\"" in html
    check "<h1>Hello</h1>" in html
    check "<p>World</p>" in html
    check "</div>" in html

  test "nested_elements":
    ## Deeply nested element generation
    let html = ui:
      tdiv:
        section:
          article:
            p: text "Deep"

    check "<div>" in html
    check "<section>" in html
    check "<article>" in html
    check "<p>Deep</p>" in html

  test "void_elements":
    ## Self-closing void elements (br, input, img, etc.)
    let html = ui:
      tdiv:
        input(ttype = "text", placeholder = "Enter text")
        br()
        img(src = "photo.jpg", alt = "Photo")

    check "<input" in html
    check "/>" in html
    check "<br />" in html
    check "<img" in html
    check "src=\"photo.jpg\"" in html

  test "dynamic_text":
    ## Dynamic expressions evaluated inline, no effects
    createRoot do (dispose: proc()):
      let count = createSignal(42)
      let html = ui:
        span: text $count.val

      check "<span>42</span>" in html
      dispose()

  test "dynamic_attribute":
    ## Dynamic attributes evaluated inline
    createRoot do (dispose: proc()):
      let cls = createSignal("active")
      let html = ui:
        tdiv(class = cls.val)

      check "class=\"active\"" in html
      dispose()

  test "event_handlers_ignored":
    ## Event handlers are silently ignored in SSR mode
    var clicked = 0
    let html = ui:
      button(onclick = proc() = inc clicked):
        text "Click"

    check "<button>Click</button>" in html
    # Handler was not invoked
    check clicked == 0

  test "html_escaping":
    ## Special characters are escaped in text and attributes
    let html = ui:
      tdiv(title = "a\"b&c"):
        text "<script>alert('xss')</script>"

    check "&lt;script&gt;" in html
    check "a&quot;b&amp;c" in html
    check "<script>" notin html  # raw script tag not present

  test "multiple_attributes":
    ## Multiple attributes rendered correctly
    let html = ui:
      a(href = "/page", class = "link", target = "_blank"):
        text "Link"

    check "href=\"/page\"" in html
    check "class=\"link\"" in html
    check "target=\"_blank\"" in html
    check "<a" in html
    check "</a>" in html

  test "empty_element":
    ## Element with no children
    let html = ui:
      tdiv(class = "empty")

    check "<div class=\"empty\"></div>" == html

  test "hydration_key":
    ## Elements with hydrate=true get data-hk attributes
    resetHydrationCounter()
    let html = ui:
      tdiv(hydrate = true):
        text "hydrated"

    check "data-hk=" in html

  test "mixed_static_and_dynamic":
    ## Mix of static and dynamic content in one tree
    createRoot do (dispose: proc()):
      let name = createSignal("World")
      let html = ui:
        tdiv:
          h1: text "Hello"
          p: text $("Welcome, " & name.val)
          footer: text "Static footer"

      check "<h1>Hello</h1>" in html
      check "Welcome, World" in html
      check "<footer>Static footer</footer>" in html
      dispose()

suite "isomorphicUi":
  test "client_mode":
    ## isomorphicUi produces element tree in client mode (no -d:isServer)
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let root = isomorphicUi(renderer):
        tdiv(class = "app"):
          h1: text "IsoNim"

      # In client mode (default), returns a MockNode
      when not defined(isServer):
        check root.kind == mnkElement
        check root.tag == "div"
        check root.attributes["class"] == "app"
        check root.children[0].tag == "h1"
        check root.children[0].children[0].text == "IsoNim"
      dispose()

suite "SSR + renderToString integration":
  test "ui_in_renderToString":
    ## uiString works inside renderToString
    let html = renderToString(proc(): string =
      ui:
        tdiv(class = "page"):
          header:
            h1: text "My App"
          main:
            p: text "Content here"
          footer:
            p: text "Footer"
    )

    # A hydratable render: every element carries its key, numbered in
    # document order (IsoNim.md § Hydration).
    check html == "<div data-hk=\"1\" class=\"page\">" &
      "<header data-hk=\"2\"><h1 data-hk=\"3\">My App</h1></header>" &
      "<main data-hk=\"4\"><p data-hk=\"5\">Content here</p></main>" &
      "<footer data-hk=\"6\"><p data-hk=\"7\">Footer</p></footer></div>"

  test "hydration_keys_follow_document_order_through_control_flow":
    ## Keys through `for`, `if`, `case`, void elements and nested blocks
    ## are numbered as the client's createElement calls are: pre-order.
    let items = @["a", "b"]
    let html = renderToString(proc(): string =
      ui:
        ul(class = "list"):
          for it in items:
            li:
              span: text it
          if items.len > 1:
            li(class = "more"):
              br
          case items.len
          of 2:
            li: text "two"
          else:
            li: text "other"
    )
    check html == "<ul data-hk=\"1\" class=\"list\">" &
      "<li data-hk=\"2\"><span data-hk=\"3\">a</span></li>" &
      "<li data-hk=\"4\"><span data-hk=\"5\">b</span></li>" &
      "<li data-hk=\"6\" class=\"more\"><br data-hk=\"7\" /></li>" &
      "<li data-hk=\"8\">two</li></ul>"

  test "hydration_keys_on_a_multi_root_block_start_at_its_wrapper":
    ## Several top-level nodes are wrapped in a div on both sides; the
    ## wrapper is the first element the client creates.
    let html = renderToString(proc(): string =
      ui:
        p: text "x"
        hr
    )
    check html == "<div data-hk=\"1\"><p data-hk=\"2\">x</p><hr data-hk=\"3\" /></div>"

  test "no_hydration_keys_outside_a_hydratable_render":
    ## An e-mail body or a fragment built with `ui:` is not hydrated.
    let html = ui:
      tdiv(class = "x"):
        p: text "y"
    check html == "<div class=\"x\"><p>y</p></div>"
    check not hydrationKeysActive()

  test "with_hydration_keys_prefixes_and_restores":
    ## `withHydrationKeys` makes a render hydratable for a renderer that
    ## does not go through renderToString; the render id prefixes the keys,
    ## and the enclosing state comes back afterwards.
    var html = ""
    withHydrationKeys("r1-"):
      html = ui:
        tdiv:
          p: text "z"
    check html == "<div data-hk=\"r1-1\"><p data-hk=\"r1-2\">z</p></div>"
    check not hydrationKeysActive()
    let after = ui:
      p: text "plain"
    check after == "<p>plain</p>"

  test "ref_is_ignored_on_the_server":
    ## `ref = x` binds the client's element; the server renders nothing for it.
    var el: int
    let html = renderToString(proc(): string =
      ui:
        tdiv(class = "a", ref = el):
          text "r"
    )
    check html == "<div data-hk=\"1\" class=\"a\">r</div>"

  test "ui_with_signals_in_renderToString":
    ## Signals work correctly in SSR context
    let html = renderToString(proc(): string =
      let count = createSignal(5)
      let label = createSignal("tasks")
      ui:
        tdiv:
          span: text $count.val & " " & label.val
    )

    check "5 tasks" in html

  test "ui_with_loop":
    ## Use ssrFor with uiString for list items
    let items = @["Apple", "Banana", "Cherry"]
    let html = ui:
      ul:
        raw ssrFor(items, proc(item: string, index: int): string =
          ui:
            li: text item
        )

    check "<ul>" in html
    check "<li>Apple</li>" in html
    check "<li>Banana</li>" in html
    check "<li>Cherry</li>" in html

  test "ui_with_conditional":
    ## Use ssrShow with uiString
    let loggedIn = true
    let bodyFn = proc(): string =
      ui:
        span: text "Welcome!"
    let fallbackFn = proc(): string =
      ui:
        span: text "Please log in"
    let html = ui:
      tdiv:
        raw ssrShow(loggedIn, bodyFn, fallbackFn)

    check "Welcome!" in html
    check "Please log in" notin html

# An `of`, `elif` or `else` that follows a one-line `tag: children` at the
# same indentation is attached by Nim's parser to that call. A `case` takes
# the `of` and `else` sections back as its branches; an element call that
# still carries one refuses it (the client's side is in `test_dsl.nim`).

const stringOneLineIfElseRejected = not compiles(
  block:
    proc probe(shown: bool): string =
      ui:
        tdiv:
          if shown: span: text "A"
          else: span: text "B"
    discard probe(false)
)

const streamOneLineIfElseRejected = not compiles(
  block:
    proc probe(shown: bool): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          if shown: span: text "A"
          else: span: text "B"
      output.getOutput()
    discard probe(false)
)

const streamOneLineCaseElifRejected = not compiles(
  block:
    proc probe(n: int): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          case n
          of 1: span: text "one"
          elif n > 5: span: text "big"
          else: span: text "other"
      output.getOutput()
    discard probe(9)
)

const serverIndentedIfElseCompiles = compiles(
  block:
    proc probe(shown: bool): string =
      let html = ui:
        tdiv:
          if shown:
            span: text "A"
          else:
            span: text "B"
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          if shown:
            span: text "A"
          else:
            span: text "B"
      html & output.getOutput()
    discard probe(false)
)

suite "SSR natural control flow":
  test "ui_if_true":
    ## Natural if/else in SSR mode renders correct branch
    let loggedIn = true
    let html = ui:
      tdiv:
        if loggedIn:
          p: text "Welcome"
        else:
          p: text "Please log in"

    check "<p>Welcome</p>" in html
    check "Please log in" notin html

  test "ui_if_false":
    ## Natural if/else in SSR mode renders else branch
    let loggedIn = false
    let html = ui:
      tdiv:
        if loggedIn:
          p: text "Welcome"
        else:
          p: text "Please log in"

    check "Welcome" notin html
    check "<p>Please log in</p>" in html

  test "ui_if_no_else":
    ## Natural if without else renders nothing when false
    let show = false
    let html = ui:
      tdiv:
        if show:
          p: text "shown"

    check "<div></div>" == html

  test "ui_case_else_branch":
    ## A value no `of` branch names renders the `else` branch, in string
    ## mode and in stream mode alike
    proc render(status: string): string =
      ui:
        tdiv:
          case status
          of "ok":
            p: text "OK"
          else:
            text "other: " & status
    check render("ok") == "<div><p>OK</p></div>"
    check render("zzz") == "<div>other: zzz</div>"
    proc write(status: string): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          case status
          of "ok":
            p: text "OK"
          else:
            text "other: " & status
      output.getOutput()
    check write("ok") == "<div><p>OK</p></div>"
    check write("zzz") == "<div>other: zzz</div>"

  test "ui_case_one_line_branches":
    ## The README's one-line `case`: Nim's parser attaches each later `of`
    ## or `else` to the `span:` that ends the branch before it, and each is
    ## still a branch of the `case`, in string mode and in stream mode alike
    proc render(status: string): string =
      ui:
        tdiv:
          case status
          of "ok": span: text "OK"
          of "error": span: text "Error"
          else: span: text "Unknown"
    check render("ok") == "<div><span>OK</span></div>"
    check render("error") == "<div><span>Error</span></div>"
    check render("zzz") == "<div><span>Unknown</span></div>"
    proc write(status: string): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          case status
          of "ok": span: text "OK"
          of "error": span: text "Error"
          else: span: text "Unknown"
      output.getOutput()
    check write("ok") == "<div><span>OK</span></div>"
    check write("error") == "<div><span>Error</span></div>"
    check write("zzz") == "<div><span>Unknown</span></div>"

  test "ui_section_left_on_an_element_is_refused":
    ## A one-line `if`'s `else` stays attached to the element before it, and
    ## so does a one-line `case`'s `elif` (no backend's `case` renders one);
    ## the element refuses it in string mode and in stream mode. The indented
    ## `if` compiles
    check stringOneLineIfElseRejected
    check streamOneLineIfElseRejected
    check streamOneLineCaseElifRejected
    check serverIndentedIfElseCompiles

  test "stream_mode_escapes_dynamic_text_and_forces_requested_keys":
    ## uiWrite escapes a dynamic text value as the string mode does, and
    ## `hydrate = true` asks for a key outside a hydratable render there too
    let name = "<b>Tom & Jerry</b>"
    let output = newStringOutputStream()
    uiWrite(output):
      p: text name
    check output.getOutput() == "<p>&lt;b&gt;Tom &amp; Jerry&lt;/b&gt;</p>"
    let html = ui:
      p: text name
    check html == "<p>&lt;b&gt;Tom &amp; Jerry&lt;/b&gt;</p>"
    resetHydrationCounter()
    let keyed = newStringOutputStream()
    uiWrite(keyed):
      tdiv(hydrate = true):
        text "hydrated"
    check "data-hk=" in keyed.getOutput()
    let plain = newStringOutputStream()
    uiWrite(plain):
      tdiv:
        text "plain"
    check "data-hk=" notin plain.getOutput()

  test "ui_for_loop":
    ## Natural for loop in SSR mode renders list items
    let items = @["Apple", "Banana", "Cherry"]
    let html = ui:
      ul:
        for item in items:
          li: text item

    check "<ul>" in html
    check "<li>Apple</li>" in html
    check "<li>Banana</li>" in html
    check "<li>Cherry</li>" in html

  test "ui_case_statement":
    ## Natural case statement in SSR mode selects correct branch
    type Color = enum red, green, blue
    let c = green
    let html = ui:
      tdiv:
        case c
        of red:
          span: text "RED"
        of green:
          span: text "GREEN"
        of blue:
          span: text "BLUE"

    check "<span>GREEN</span>" in html
    check "RED" notin html
    check "BLUE" notin html

  test "ui_nested_if_for":
    ## Nested if and for in SSR mode
    let showList = true
    let items = @["x", "y"]
    let html = ui:
      tdiv:
        if showList:
          for item in items:
            span: text item

    check "<span>x</span>" in html
    check "<span>y</span>" in html

# ---------------------------------------------------------------------------
# Top-level control flow: rejected at compile time, not silently dropped
# ---------------------------------------------------------------------------
#
# Regression guard for the defect that made `stepCard` in
# `isonim-platform/dashboard/src/onboarding_pages.nim` render a blank card in
# the product: a `case` (or `if`, `for`, …) at the TOP level of a `ui:` block
# compiled to an empty `block:`, which left the enclosing string proc's
# `result` at "" with no error and no warning.
#
# THE SHAPE OF THESE PROBES IS LOAD-BEARING. The obvious probe —
#
#     check(not compiles(block: (let html = ui: (case s ...)); html))
#
# passes against the UNFIXED macro too, because the empty `block:` it emits is
# of type void and the assignment fails to compile for a reason that has
# nothing to do with the rejection. Measured, not assumed: that form printed
# "REJECTED" against both the fixed source and the pinned unfixed source.
#
# The form below — a `string` proc whose body IS the `ui:` block, which is
# exactly how `stepCard` was written — compiles cleanly on the unfixed macro
# and returns "". Against the pinned unfixed source it reports ACCEPTED and
# renders []; against this source it reports REJECTED. That is the only shape
# that discriminates, so it is the shape used.
#
# Every negative below is paired with a positive control: the same markup,
# nested one level inside an element, must still compile AND still render.

type ProbeStep = enum probeOne, probeTwo

const topLevelCaseRejected = not compiles(
  block:
    proc probe(s: ProbeStep): string =
      ui:
        case s
        of probeOne:
          tdiv(class = "a"): text "A"
        of probeTwo:
          tdiv(class = "b"): text "B"
    discard probe(probeOne)
)

const topLevelIfRejected = not compiles(
  block:
    proc probe(show: bool): string =
      ui:
        if show:
          p: text "shown"
        else:
          p: text "hidden"
    discard probe(true)
)

const topLevelForRejected = not compiles(
  block:
    proc probe(items: seq[string]): string =
      ui:
        for item in items:
          li: text item
    discard probe(@["x"])
)

const topLevelIfAmongSiblingsRejected = not compiles(
  block:
    proc probe(show: bool): string =
      ui:
        h1: text "title"
        if show:
          p: text "shown"
    discard probe(true)
)

const plainSiblingsStillCompile = compiles(
  block:
    proc probe(): string =
      ui:
        h1: text "title"
        p: text "body"
    discard probe()
)

suite "SSR top-level control flow is rejected, not silently dropped":
  test "top_level_case_is_rejected":
    check topLevelCaseRejected

  test "top_level_case_positive_control_nested_still_renders":
    ## The control: identical branches, one level in. If this stopped
    ## compiling, the negative above would pass for the wrong reason.
    let s = probeOne
    let html = ui:
      tdiv(class = "host"):
        case s
        of probeOne:
          tdiv(class = "a"): text "A"
        of probeTwo:
          tdiv(class = "b"): text "B"
    check html == "<div class=\"host\"><div class=\"a\">A</div></div>"

  test "top_level_if_is_rejected":
    check topLevelIfRejected

  test "top_level_if_positive_control_nested_still_renders":
    let show = true
    let html = ui:
      tdiv:
        if show:
          p: text "shown"
        else:
          p: text "hidden"
    check html == "<div><p>shown</p></div>"

  test "top_level_for_is_rejected":
    check topLevelForRejected

  test "top_level_for_positive_control_nested_still_renders":
    let items = @["x", "y"]
    let html = ui:
      ul:
        for item in items:
          li: text item
    check html == "<ul><li>x</li><li>y</li></ul>"

  test "top_level_control_flow_among_siblings_is_rejected":
    ## The multi-root form dropped the branch into a `<div>` wrapper instead of
    ## returning "" — a quieter version of the same bug.
    check topLevelIfAmongSiblingsRejected

  test "plain_elements_among_siblings_positive_control":
    ## Control for the test above: the multi-root form is still legal for plain
    ## elements, so the rejection is of control flow and not of multi-root
    ## blocks generally.
    check plainSiblingsStillCompile
    let html = ui:
      h1: text "title"
      p: text "body"
    check html == "<div><h1>title</h1><p>body</p></div>"

# ---------------------------------------------------------------------------
# The stream backend (`uiWrite`) rejects top-level control flow too
# ---------------------------------------------------------------------------
#
# The same rule on the other server backend. The probes have the shape of the
# ones above, for the same reason: a `string` proc that writes the block and
# returns what was written. A stream backend without the check compiles each
# of them, dropping the control flow (the proc returns "", or the wrapper
# `div` without the branch), so they discriminate. Each refusal is paired
# with a positive control: the same markup inside `fragment:`, which writes
# it.

const streamTopLevelCaseRejected = not compiles(
  block:
    proc probe(s: ProbeStep): string =
      let output = newStringOutputStream()
      uiWrite(output):
        case s
        of probeOne:
          tdiv(class = "a"): text "A"
        of probeTwo:
          tdiv(class = "b"): text "B"
      output.getOutput()
    discard probe(probeOne)
)

const streamTopLevelIfRejected = not compiles(
  block:
    proc probe(show: bool): string =
      let output = newStringOutputStream()
      uiWrite(output):
        if show:
          p: text "shown"
        else:
          p: text "hidden"
      output.getOutput()
    discard probe(true)
)

const streamTopLevelForRejected = not compiles(
  block:
    proc probe(items: seq[string]): string =
      let output = newStringOutputStream()
      uiWrite(output):
        for item in items:
          li: text item
      output.getOutput()
    discard probe(@["x"])
)

const streamTopLevelIfAmongSiblingsRejected = not compiles(
  block:
    proc probe(show: bool): string =
      let output = newStringOutputStream()
      uiWrite(output):
        h1: text "title"
        if show:
          p: text "shown"
      output.getOutput()
    discard probe(true)
)

const streamTopLevelStatementRejected = not compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        h1: text "title"
        discard "not markup"
      output.getOutput()
    discard probe()
)

const streamCommentOnlyRejected = not compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        ## Only a comment: no markup to write.
      output.getOutput()
    discard probe()
)

const stringCommentOnlyRejected = not compiles(
  block:
    proc probe(): string =
      ui:
        ## Only a comment: no markup to write.
    discard probe()
)

const streamCommentBesideMarkupCompiles = compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        ## A comment beside markup is fine.
        p: text "body"
      output.getOutput()
    discard probe()
)

const streamPlainSiblingsStillCompile = compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        h1: text "title"
        p: text "body"
      output.getOutput()
    discard probe()
)

suite "uiWrite top-level control flow is rejected, not silently dropped":
  test "a top-level case is rejected":
    check streamTopLevelCaseRejected

  test "positive control: the same case inside fragment: is written":
    let s = probeTwo
    let output = newStringOutputStream()
    uiWrite(output):
      fragment:
        case s
        of probeOne:
          tdiv(class = "a"): text "A"
        of probeTwo:
          tdiv(class = "b"): text "B"
    check output.getOutput() == "<div class=\"b\">B</div>"

  test "a top-level if is rejected":
    check streamTopLevelIfRejected

  test "positive control: the same if inside fragment: is written":
    let show = false
    let output = newStringOutputStream()
    uiWrite(output):
      fragment:
        if show:
          p: text "shown"
        else:
          p: text "hidden"
    check output.getOutput() == "<p>hidden</p>"

  test "a top-level for is rejected":
    check streamTopLevelForRejected

  test "positive control: the same for inside fragment: is written":
    let items = @["x", "y"]
    let output = newStringOutputStream()
    uiWrite(output):
      fragment:
        for item in items:
          li: text item
    check output.getOutput() == "<li>x</li><li>y</li>"

  test "control flow among top-level siblings is rejected":
    check streamTopLevelIfAmongSiblingsRejected

  test "positive control: the same siblings inside fragment: are written":
    let show = true
    let output = newStringOutputStream()
    uiWrite(output):
      fragment:
        h1: text "title"
        if show:
          p: text "shown"
    check output.getOutput() == "<h1>title</h1><p>shown</p>"

  test "any other statement at the top level is rejected":
    check streamTopLevelStatementRejected

  test "a block holding only a comment is rejected, as in string mode":
    check streamCommentOnlyRejected
    check stringCommentOnlyRejected

  test "positive control: a comment beside markup compiles and writes":
    check streamCommentBesideMarkupCompiles
    let output = newStringOutputStream()
    uiWrite(output):
      ## A comment beside markup is fine.
      p: text "body"
    let html = ui:
      ## A comment beside markup is fine.
      p: text "body"
    check "<p>body</p>" in html
    check output.getOutput() == html

  test "positive control: plain top-level siblings still compile and write":
    check streamPlainSiblingsStillCompile
    let output = newStringOutputStream()
    uiWrite(output):
      h1: text "title"
      p: text "body"
    check output.getOutput() == "<div><h1>title</h1><p>body</p></div>"

  test "a bare void element at the top level is written, as in string mode":
    let output = newStringOutputStream()
    uiWrite(output):
      h1: text "title"
      hr
    check output.getOutput() == "<div><h1>title</h1><hr /></div>"
    let html = ui:
      h1: text "title"
      hr
    check html == output.getOutput()

# ---------------------------------------------------------------------------
# Inline event-handler attributes: a string `on*` value is an HTML attribute
# ---------------------------------------------------------------------------
#
# An `on*` attribute whose value has type `string` is written as the
# attribute, escaped like any other (`"` and `&`); a proc value is still a
# client listener and writes nothing here. The decision is by type, so a
# string expression is an attribute as a literal is.

proc confirmScript(what: string): string =
  ## A string-valued call: an inline handler whose value is computed.
  "return confirm('Delete " & what & "?')"

suite "ui: inline event-handler attributes on the server":
  test "a string literal is written as the attribute, escaped":
    let html = ui:
      form(action = "/x", onsubmit = "return go(\"a&b<c>'d\")"):
        text "f"
    check html == "<form action=\"/x\" onsubmit=\"return go(&quot;a&amp;b<c>'d&quot;)\">f</form>"

  test "a string variable is written as the attribute, escaped":
    let script = "go(\"x&y<z>'w\")"
    let html = ui:
      button(onclick = script): text "b"
    check html == "<button onclick=\"go(&quot;x&amp;y<z>'w&quot;)\">b</button>"

  test "a string-valued call is written as the attribute":
    let html = ui:
      form(onsubmit = confirmScript("app")): text "f"
    check html == "<form onsubmit=\"return confirm('Delete app?')\">f</form>"

  test "a proc handler still writes nothing":
    var clicked = 0
    let handler = proc() = inc clicked
    let html = ui:
      button(onclick = handler, ondblclick = proc() = inc clicked): text "b"
    check html == "<button>b</button>"
    check clicked == 0

  test "string and proc handlers on one element, in authored order":
    var clicked = 0
    let html = renderToString(proc(): string =
      ui:
        input(`type` = "checkbox", onchange = "this.form.submit()", name = "m",
              onclick = (proc() = inc clicked)))
    check html == "<input data-hk=\"1\" type=\"checkbox\" onchange=\"this.form.submit()\" name=\"m\" />"
    check clicked == 0

  test "data in a data attribute, a constant handler":
    ## The recommended form for data: the value is only ever an
    ## attribute value, never part of the script.
    let url = "postgres://u:p@h/db?x=\"1\"&y='2'"
    let html = ui:
      button(`data-url` = url,
             onclick = "navigator.clipboard.writeText(this.dataset.url)"):
        text "Copy"
    check html == "<button data-url=\"postgres://u:p@h/db?x=&quot;1&quot;&amp;y='2'\" " &
      "onclick=\"navigator.clipboard.writeText(this.dataset.url)\">Copy</button>"

  test "the stream backend writes the same bytes":
    let script = "go(\"x&y\")"
    var clicked = 0
    let output = newStringOutputStream()
    uiWrite(output):
      tdiv:
        form(onsubmit = "return go(\"a&b<c>'d\")"):
          button(onclick = script, ondblclick = proc() = inc clicked): text "b"
          button(onclick = confirmScript("x")): text "c"
    let stringHtml = ui:
      tdiv:
        form(onsubmit = "return go(\"a&b<c>'d\")"):
          button(onclick = script, ondblclick = proc() = inc clicked): text "b"
          button(onclick = confirmScript("x")): text "c"
    check output.getOutput() == stringHtml
    check stringHtml == "<div><form onsubmit=\"return go(&quot;a&amp;b<c>'d&quot;)\">" &
      "<button onclick=\"go(&quot;x&amp;y&quot;)\">b</button>" &
      "<button onclick=\"return confirm('Delete x?')\">c</button></form></div>"
    check clicked == 0

# ---------------------------------------------------------------------------
# A `$`-prefixed literal attribute value
# ---------------------------------------------------------------------------
#
# `$"p-4"` is a string expression like any other attribute value, and
# `isDynamic` calls it static, as it calls the bare literal. The stream
# backend writes the bytes string mode renders for it, and writes it as it
# writes the bare literal; a `$` over a literal that is not a string (`$5`,
# `$'c'`) is printed at run time, as string mode prints it.

type WriteLog = ref object
  ## A writer that keeps the bytes of each `write` call apart.
  writes: seq[string]

proc write(log: WriteLog; s: string) = log.writes.add s

suite "uiWrite: a `$`-prefixed literal attribute":
  test "stream mode writes what string mode renders, class and others":
    let output = newStringOutputStream()
    uiWrite(output):
      tdiv(class = $"card p-4", title = $"Tom & \"Jerry\"", id = $5, lang = $'c'):
        a(href = $"/x?a=1&b=2", class = $"link"): text "go"
    let html = ui:
      tdiv(class = $"card p-4", title = $"Tom & \"Jerry\"", id = $5, lang = $'c'):
        a(href = $"/x?a=1&b=2", class = $"link"): text "go"
    check output.getOutput() == html
    check html == "<div class=\"card p-4\" title=\"Tom &amp; &quot;Jerry&quot;\" " &
      "id=\"5\" lang=\"c\"><a href=\"/x?a=1&amp;b=2\" class=\"link\">go</a></div>"

  test "it is written as the bare literal is, in the same writes":
    let dollar = WriteLog()
    uiWrite(dollar):
      p(class = $"card p-4", title = $"a & b"): text "x"
    let bare = WriteLog()
    uiWrite(bare):
      p(class = "card p-4", title = "a & b"): text "x"
    check dollar.writes == bare.writes
    check dollar.writes.join == "<p class=\"card p-4\" title=\"a &amp; b\">x</p>"

# ---------------------------------------------------------------------------
# `fragment:` (several roots, no wrapper) and `doctype`
# ---------------------------------------------------------------------------

type FragmentKind = enum fkNone, fkSome

proc fragmentPage(items: seq[string]; kind: FragmentKind): string =
  ## A root fragment with control flow and statements at its top level.
  ui:
    fragment:
      let title = "Items"
      h2: text title
      if items.len == 0:
        p: text "none"
      else:
        for it in items:
          li: text it
      case kind
      of fkNone:
        p: text "kind none"
      of fkSome:
        p: text "kind some"

# The refusals. Each probe is a `string` proc whose body is the block, and a
# local `doctype` helper proc is in scope, so that the same source COMPILES
# on a macro that does not know the two nodes (a `fragment(...)` call is an
# element there, and `doctype()` a helper call): the probes discriminate.

const fragmentWithAttributesRejected = not compiles(
  block:
    proc probe(): string =
      ui:
        fragment(class = "x"):
          p: text "a"
    discard probe()
)

const doctypeInsideAnElementRejected = not compiles(
  block:
    proc doctype(): string = "<!-- helper -->"
    proc probe(): string =
      ui:
        tdiv:
          doctype()
          p: text "a"
    discard probe()
)

const doctypeAfterMarkupRejected = not compiles(
  block:
    proc doctype(): string = "<!-- helper -->"
    proc probe(): string =
      ui:
        fragment:
          p: text "a"
          doctype()
    discard probe()
)

const doctypeInNestedFragmentRejected = not compiles(
  block:
    proc doctype(): string = "<!-- helper -->"
    proc probe(): string =
      ui:
        tdiv:
          fragment:
            doctype()
            p: text "a"
    discard probe()
)

const doctypeWithArgumentRejected = not compiles(
  block:
    proc doctype(kind: string): string = "<!-- " & kind & " -->"
    proc probe(): string =
      ui:
        fragment:
          doctype("html")
          p: text "a"
    discard probe()
)

const doctypeInStreamElementRejected = not compiles(
  block:
    proc doctype(): string = "<!-- helper -->"
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          doctype()
      output.getOutput()
    discard probe()
)

const rootFragmentWithDoctypeCompiles = compiles(
  block:
    proc probe(): string =
      ui:
        fragment:
          doctype()
          p: text "a"
    discard probe()
)

suite "ui: fragment and doctype":
  test "a root fragment renders its children without a wrapper":
    let html = ui:
      fragment:
        h1: text "T"
        p: text "a"
        hr
    check html == "<h1>T</h1><p>a</p><hr />"

  test "control flow and statements at the top level of a fragment":
    check fragmentPage(@["a", "b"], fkSome) ==
      "<h2>Items</h2><li>a</li><li>b</li><p>kind some</p>"
    check fragmentPage(@[], fkNone) == "<h2>Items</h2><p>none</p><p>kind none</p>"

  test "keys are those of the same children inside one parent":
    ## The single-parent form takes the parent's key first; the fragment's
    ## children take theirs in the same order, so started one later the
    ## fragment writes exactly the parent's inner markup.
    let items = @["a", "b"]
    let parent = renderToString(proc(): string =
      ui:
        tdiv:
          h1: text "T"
          for it in items:
            li:
              span: text it
          hr)
    check parent == "<div data-hk=\"1\"><h1 data-hk=\"2\">T</h1>" &
      "<li data-hk=\"3\"><span data-hk=\"4\">a</span></li>" &
      "<li data-hk=\"5\"><span data-hk=\"6\">b</span></li><hr data-hk=\"7\" /></div>"
    let root = renderToString(proc(): string =
      ui:
        fragment:
          h1: text "T"
          for it in items:
            li:
              span: text it
          hr)
    check root == "<h1 data-hk=\"1\">T</h1>" &
      "<li data-hk=\"2\"><span data-hk=\"3\">a</span></li>" &
      "<li data-hk=\"4\"><span data-hk=\"5\">b</span></li><hr data-hk=\"6\" />"
    var shifted = ""
    withHydrationKeysFrom("", 2):
      shifted = ui:
        fragment:
          h1: text "T"
          for it in items:
            li:
              span: text it
          hr
    check "<div data-hk=\"1\">" & shifted & "</div>" == parent

  test "nested fragments and a fragment inside an element or a branch":
    let show = true
    let html = renderToString(proc(): string =
      ui:
        ul:
          li: text "0"
          fragment:
            li: text "1"
            fragment:
              li: text "2"
          if show:
            fragment:
              li: text "3"
              li: text "4"
          li: text "5")
    check html == "<ul data-hk=\"1\"><li data-hk=\"2\">0</li><li data-hk=\"3\">1</li>" &
      "<li data-hk=\"4\">2</li><li data-hk=\"5\">3</li><li data-hk=\"6\">4</li>" &
      "<li data-hk=\"7\">5</li></ul>"

  test "the markup the hydration test adopts":
    ## `test_hydration_dsl_markup.nim` renders the same block under JS,
    ## checks the same bytes and hydrates them with the block compiled for
    ## the client (`fixtures/ssr_key_order.nim`).
    check fragmentInList(@["b", "c"]) == fragmentInListMarkup

  test "doctype starts a root fragment, with no key":
    let html = renderToString(proc(): string =
      ui:
        fragment:
          ## The page.
          doctype
          html(lang = "en"):
            body:
              p: text "x")
    check html == "<!DOCTYPE html><html data-hk=\"1\" lang=\"en\">" &
      "<body data-hk=\"2\"><p data-hk=\"3\">x</p></body></html>"
    let called = ui:
      fragment:
        doctype()
        p: text "y"
    check called == "<!DOCTYPE html><p>y</p>"

  test "the stream backend writes the same bytes":
    let items = @["a", "b"]
    let output = newStringOutputStream()
    uiWrite(output):
      fragment:
        doctype
        h1: text "T"
        for it in items:
          li: text it
        ul:
          fragment:
            li: text "n"
    check output.getOutput() == "<!DOCTYPE html><h1>T</h1><li>a</li><li>b</li><ul><li>n</li></ul>"

  test "several roots without a fragment are still wrapped":
    let html = ui:
      p: text "a"
      fragment:
        p: text "b"
    check html == "<div><p>a</p><p>b</p></div>"

  test "refusals: attributes on a fragment, a misplaced doctype":
    check fragmentWithAttributesRejected
    check doctypeInsideAnElementRejected
    check doctypeAfterMarkupRejected
    check doctypeInNestedFragmentRejected
    check doctypeWithArgumentRejected
    check doctypeInStreamElementRejected

  test "refusals: positive control":
    ## The same shape, correctly placed, compiles; if it stopped compiling,
    ## the refusals above would pass for the wrong reason.
    check rootFragmentWithDoctypeCompiles

suite "ui: keys in document order after an earlier sibling":
  ## The blocks and the bytes are `fixtures/ssr_key_order.nim`'s, which
  ## `test_hydration_dsl_markup.nim` asserts under JS: one expected markup
  ## for both code generators.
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
    ## The branch is chosen at compile time: the first one names an
    ## identifier declared nowhere, which compiles only because it is not
    ## taken.
    check whenAfterSibling() == whenAfterSiblingMarkup

# ---------------------------------------------------------------------------
# Control flow inside an element. A `when` renders on the server backends as
# on the client: its branch is chosen at compile time and renders in place.
# Markup inside a `while`, a `try` or a `block` renders on no backend, and is
# refused with one error that names the construct (the client's side of both
# is in `test_dsl.nim`).

const stringWhileMarkupRejected = not compiles(
  block:
    proc probe(): string =
      ui:
        tdiv:
          var n = 0
          while n < 1:
            inc n
            p: text "inside"
    discard probe()
)

const stringTryMarkupRejected = not compiles(
  block:
    proc probe(): string =
      ui:
        tdiv:
          try:
            p: text "inside"
          except CatchableError:
            discard
    discard probe()
)

const stringBlockMarkupRejected = not compiles(
  block:
    proc probe(): string =
      ui:
        fragment:
          block:
            p: text "inside"
    discard probe()
)

const streamWhileMarkupRejected = not compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          var n = 0
          while n < 1:
            inc n
            p: text "inside"
      output.getOutput()
    discard probe()
)

const streamTryMarkupRejected = not compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          try:
            p: text "inside"
          except CatchableError:
            discard
      output.getOutput()
    discard probe()
)

const streamBlockMarkupRejected = not compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        fragment:
          block:
            p: text "inside"
      output.getOutput()
    discard probe()
)

const serverMarkuplessControlFlowCompiles = compiles(
  block:
    proc probe(): string =
      let output = newStringOutputStream()
      uiWrite(output):
        tdiv:
          var n = 0
          while n < 1:
            inc n
          try:
            inc n
          except CatchableError:
            discard
          block:
            inc n
          p: text $n
      output.getOutput()
    discard probe()
)

suite "ui: a when inside an element, on the server backends":
  test "stream mode writes the string mode's bytes, keys included":
    ## The block of `fixtures/ssr_key_order.nim`'s `whenAfterSibling`,
    ## written by `uiWrite` inside the same hydratable render.
    let html = renderToString(proc(): string =
      let output = newStringOutputStream()
      uiWrite(output):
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
      output.getOutput())
    check html == whenAfterSiblingMarkup

  test "in a fragment, both backends write the same bytes":
    let html = ui:
      fragment:
        h1: text "a"
        when not declared(notDeclaredAnywhere):
          p: text "b"
          when false:
            p: text notDeclaredAnywhere
        hr
    let output = newStringOutputStream()
    uiWrite(output):
      fragment:
        h1: text "a"
        when not declared(notDeclaredAnywhere):
          p: text "b"
          when false:
            p: text notDeclaredAnywhere
        hr
    check html == "<h1>a</h1><p>b</p><hr />"
    check output.getOutput() == html

  test "a when with no branch taken renders nothing in its place":
    let html = ui:
      ul:
        li: text "a"
        when false:
          li: text notDeclaredAnywhere
        li: text "c"
    check html == "<ul><li>a</li><li>c</li></ul>"

suite "ui: markup inside a while, a try or a block is refused":
  test "string mode refuses each":
    check stringWhileMarkupRejected
    check stringTryMarkupRejected
    check stringBlockMarkupRejected

  test "stream mode refuses each":
    check streamWhileMarkupRejected
    check streamTryMarkupRejected
    check streamBlockMarkupRejected

  test "positive control: the same constructs without markup compile and render":
    check serverMarkuplessControlFlowCompiles
    let html = ui:
      tdiv:
        var n = 0
        while n < 2:
          inc n
        var parsed = 0
        try:
          parsed = parseInt("12")
        except ValueError:
          discard
        block:
          inc parsed
        p: text $n & "/" & $parsed
    check html == "<div><p>2/13</p></div>"
    let output = newStringOutputStream()
    uiWrite(output):
      tdiv:
        var n = 0
        while n < 2:
          inc n
        var parsed = 0
        try:
          parsed = parseInt("12")
        except ValueError:
          discard
        block:
          inc parsed
        p: text $n & "/" & $parsed
    check output.getOutput() == html

  test "positive control: names of void elements and nested blocks are not markup":
    ## A void element's name used as an identifier in a condition or a
    ## label, and a nested `ui:` / `uiWrite` block inside a `block` or a
    ## `try`, which renders its own markup: none of them is refused.
    var nested = ""
    let html = ui:
      tdiv:
        var col = 0
        let input = "ab"
        while col < input.len:
          inc col
        block link:
          inc col
        block:
          nested = ui:
            p: text "nested"
        p: text $col
    check html == "<div><p>3</p></div>"
    check nested == "<p>nested</p>"
    let output = newStringOutputStream()
    uiWrite(output):
      tdiv:
        try:
          uiWrite(output):
            p: text "nested"
        except CatchableError:
          discard
    check output.getOutput() == "<div><p>nested</p></div>"

const testsDir = parentDir(currentSourcePath())
const repoRoot = parentDir(testsDir)

proc nimCheck(path: string): tuple[output: string, exitCode: int] =
  ## `nim check` of one fixture, from the repository root (its config).
  let nim = findExe("nim")
  doAssert nim.len > 0, "nim not on PATH (run under the dev shell)"
  execCmdEx(nim & " check --hints:off " & quoteShell(path) & " 2>&1",
    workingDir = repoRoot)

proc fixtureExpect(path: string): tuple[wants: seq[string], line: int] =
  ## The `# expect:` texts and the `# expect-line:` of a fixture.
  for line in lines(path):
    if line.startsWith("# expect:"):
      result.wants.add line[len("# expect:") .. ^1].strip()
    elif line.startsWith("# expect-line:"):
      result.line = parseInt(line[len("# expect-line:") .. ^1].strip())
  doAssert result.wants.len > 0 and result.line > 0,
    path & ": missing '# expect:' or '# expect-line:'"

suite "markup inside a while, a try or a block: one error on every backend":
  test "each fixture fails with one error naming its construct":
    ## `tests/dsl/control_flow/compile_fail/<backend>_<construct>.nim`, for
    ## the string, stream and client backends and `while`, `try`, `block`.
    var count = 0
    for path in walkFiles(testsDir / "dsl" / "control_flow" / "compile_fail" /
        "*.nim"):
      checkpoint extractFilename(path)
      let exp = fixtureExpect(path)
      let (output, exitCode) = nimCheck(path)
      checkpoint output
      check exitCode != 0
      var errors: seq[string]
      for line in output.splitLines:
        if " Error: " in line:
          errors.add line
      check errors.len == 1
      if errors.len > 0:
        check errors[0].startsWith(path & "(" & $exp.line & ", ")
        for want in exp.wants:
          check want in errors[0]
      check "undeclared routine" notin output
      inc count
    check count == 9

  test "positive control: the same shapes without markup pass nim check":
    let path = testsDir / "dsl" / "control_flow" / "compile_ok" /
      "all_backends.nim"
    let (output, exitCode) = nimCheck(path)
    checkpoint output
    check exitCode == 0

suite "uiIsomorphic and isoView: one source, both arms":
  test "uiIsomorphic: the string proc renders the section, docs excluded":
    check greetingSection() == "<div class=\"greet\"><h1>Hi</h1></div>"
    check pairSection() == "<div><p>a</p><p>b</p></div>"

  test "uiIsomorphic: the mount proc appends the same tree to the parent":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let host = r.createElement("main")
      greetingSectionMount(r, host)
      check host.children.len == 1
      let root = host.children[0]
      check root.tag == "div"
      check root.attributes["class"] == "greet"
      check root.children.len == 1
      check root.children[0].tag == "h1"
      check root.children[0].textContent == "Hi"
      pairSectionMount(r, host)
      check host.children.len == 2
      check host.children[1].tag == "div"
      check host.children[1].children.len == 2
      check host.children[1].textContent == "ab"
      dispose()

  test "isoView: the server arm renders the body, docs excluded":
    check cardView(isoServer, "T") == "<div class=\"card\"><h2>T</h2></div>"
    check cardView(isoServer, "<b>") ==
      "<div class=\"card\"><h2>&lt;b&gt;</h2></div>"
    check pairView(isoServer) == "<div><p>a</p><p>b</p></div>"
