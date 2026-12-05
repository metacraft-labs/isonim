## String-mode `ui:` blocks whose control flow follows an earlier sibling,
## each rendered as a hydratable render, and the markup each must write.
##
## Imported by `tests/test_dsl_ssr.nim` (C) and
## `tests/test_hydration_dsl_markup.nim` (JS), which assert the same bytes:
## keys follow document order on both code generators. Under JS a block
## that the string backend built as one `&` expression took a loop's keys
## (or a branch's) before those of the enclosing element and of the
## siblings in front of it, because the JS code generator evaluates a
## statement-list expression inside the chain first.
##
## NO MOCKS: the real DSL and the real `renderToString`.

import isonim/dsl/ui
import isonim/ssr/[escape, renderer]

type KeyOrderKind* = enum kokFirst, kokSecond

proc loopAfterSibling*(items: seq[string]): string =
  ## A loop after an earlier sibling, and a sibling after it.
  renderToString(proc(): string =
    ui:
      ul:
        li: text "a"
        for it in items:
          li: text it
        li: text "e")

const loopAfterSiblingMarkup* =
  "<ul data-hk=\"1\"><li data-hk=\"2\">a</li><li data-hk=\"3\">b</li>" &
  "<li data-hk=\"4\">c</li><li data-hk=\"5\">e</li></ul>"

proc ifAfterSibling*(show: bool): string =
  ## An `if` (taken or not) between siblings, with a nested element.
  renderToString(proc(): string =
    ui:
      tdiv:
        h1: text "t"
        if show:
          p:
            span: text "yes"
        else:
          p: text "no"
        hr)

const ifTakenMarkup* =
  "<div data-hk=\"1\"><h1 data-hk=\"2\">t</h1><p data-hk=\"3\">" &
  "<span data-hk=\"4\">yes</span></p><hr data-hk=\"5\" /></div>"
const ifElseMarkup* =
  "<div data-hk=\"1\"><h1 data-hk=\"2\">t</h1><p data-hk=\"3\">no</p>" &
  "<hr data-hk=\"4\" /></div>"

proc caseAfterSibling*(kind: KeyOrderKind; items: seq[string]): string =
  ## A `case` between siblings, one branch holding a loop with a `let`.
  renderToString(proc(): string =
    ui:
      section:
        h2: text "s"
        case kind
        of kokFirst:
          p: text "first"
        of kokSecond:
          for it in items:
            let shown = it & "!"
            p: text shown
        footer: text "f")

const caseFirstMarkup* =
  "<section data-hk=\"1\"><h2 data-hk=\"2\">s</h2><p data-hk=\"3\">first</p>" &
  "<footer data-hk=\"4\">f</footer></section>"
const caseSecondMarkup* =
  "<section data-hk=\"1\"><h2 data-hk=\"2\">s</h2><p data-hk=\"3\">b!</p>" &
  "<p data-hk=\"4\">c!</p><footer data-hk=\"5\">f</footer></section>"

proc rootFragmentLoop*(items: seq[string]): string =
  ## A root fragment: a loop after an earlier sibling, at its top level.
  renderToString(proc(): string =
    ui:
      fragment:
        h1: text "T"
        for it in items:
          li: text it
        hr)

const rootFragmentLoopMarkup* =
  "<h1 data-hk=\"1\">T</h1><li data-hk=\"2\">b</li><li data-hk=\"3\">c</li>" &
  "<hr data-hk=\"4\" />"

proc fragmentInList*(items: seq[string]): string =
  ## Fragments inside an element, one holding a loop; the markup
  ## `test_hydration_dsl_markup.nim` hydrates with the same block compiled
  ## for the client.
  renderToString(proc(): string =
    ui:
      ul:
        li: text "a"
        fragment:
          for it in items:
            let shown = it
            li: text shown
          fragment:
            li: text "d"
        li: text "e")

const fragmentInListMarkup* =
  "<ul data-hk=\"1\"><li data-hk=\"2\">a</li><li data-hk=\"3\">b</li>" &
  "<li data-hk=\"4\">c</li><li data-hk=\"5\">d</li><li data-hk=\"6\">e</li></ul>"

proc whenAfterSibling*(): string =
  ## A `when` between siblings: the branch chosen at compile time renders
  ## in place, with a nested element. The branches not taken are not
  ## compiled: the first names an identifier declared nowhere.
  renderToString(proc(): string =
    ui:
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

const whenAfterSiblingMarkup* =
  "<div data-hk=\"1\"><h1 data-hk=\"2\">t</h1><p data-hk=\"3\">" &
  "<span data-hk=\"4\">inside</span></p><hr data-hk=\"5\" /></div>"
