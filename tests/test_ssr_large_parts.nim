## A `ui:` block in string mode keeps a part of any length.
##
## Run under both code generators. JS is the one this guards: up to Nim 2.2.4
## it hands a string append to the engine as one argument per byte, and V8
## takes 100,000 of them and refuses 125,000 (fewer in a worker). 1,000,000 is
## far past every engine's limit.

import std/[json, strutils, unittest]
import isonim/content/[fragments, markdown, prose]
import isonim/core/large_text
import isonim/dsl/ui
import isonim/editor/[css_patch, html_classes]
import isonim/ssr/[escape, renderer, serializer, stream]

const Size = 1_000_000

proc numbered(size: int): string =
  ## Text in which a lost, doubled or moved slice shows.
  var i = 0
  while result.len < size:
    result.add $i & " "
    inc i

proc nested(text: string): string =
  ui:
    tdiv(class = "inner"):
      text text

type Marked = distinct string

proc add(res: var string; part: Marked) =
  res.add "[" & string(part) & "]"

suite "a ui: block in string mode, with parts of any length":

  test "a long text child is written whole":
    let long = numbered(Size)
    let html = nested(long)
    check html.startsWith("<div")
    check html.endsWith("</div>")
    check html.count(long) == 1

  test "a long nested block is written whole, between its neighbours":
    let inner = nested(numbered(Size))
    let html = ui do:
      section:
        span: text "before"
        raw inner
        span: text "after"
    check html.count(inner) == 1
    check html.find("before") < html.find(inner)
    check html.find("after") > html.find(inner) + inner.len - 1

  test "a long attribute value is written whole":
    let long = numbered(Size)
    let html = ui do:
      tdiv(title = long)
    check html.count(long) == 1

  test "a long loop body and a long stream write are kept whole":
    let long = numbered(Size)
    let listed = ssrFor(@[1, 2], proc(item: int, index: int): string = long)
    check listed == long & long
    let sink = newStringOutputStream()
    sink.write long
    check sink.getOutput() == long

  test "lengths around the slice size are exact":
    for size in [0, 1, 4_095, 4_096, 4_097, 8_192, 8_193,
        100_000, 125_000]:
      let part = repeat("x", size)
      let html = nested(part)
      check html.count('x') == size

  test "raw takes whatever a string can be extended with":
    let html = ui do:
      tdiv:
        raw cstring"<b>c</b>"
        raw 'x'
        raw Marked("own")
    check html == "<div><b>c</b>x[own]</div>"

  test "many small parts are written whole and in order":
    let html = ui do:
      ul:
        for n in 0 ..< 20_000:
          li: text $n
    check html.count("<li") == 20_000
    check html.find(">19998<") < html.find(">19999<")

suite "the large text helpers equal the standard ones":

  test "replaceLarge":
    for (text, sub, by) in [("", "a", "b"), ("abc", "", "x"), ("aXbXc", "X", "--"),
        ("XX", "X", ""), ("aaa", "aa", "b"), ("no match", "zz", "y"), ("end&", "&", "&amp;")]:
      check text.replaceLarge(sub, by) == text.replace(sub, by)

  test "joinLarge":
    for parts in [newSeq[string](), @["a"], @["a", "", "c"]]:
      check parts.joinLarge("--") == parts.join("--")
      check parts.joinLarge() == parts.join()

  test "text without a match, a long replacement and a long joined part":
    let long = numbered(Size)
    check long.replaceLarge("zz", "y") == long
    check "a|b".replaceLarge("|", long) == "a" & long & "b"
    check @[long, "end"].joinLarge("\n") == long & "\nend"

  test "a string added to itself":
    var text = numbered(10_000)
    let once = text
    text.addLarge text
    check text == once & once

suite "callers that append text of the user's":

  test "long inline styles, class names and list items":
    let long = repeat("x", Size)
    check ssrStyle({"a": long}).count(long) == 1
    check ssrClassList({long: true}).count(long) == 1

  test "a long word in a heading and a long line in an admonition":
    let long = repeat("x", Size)
    check renderProseHtml(parseMarkdownDoc("# " & long & "\n")).count(long) >= 1
    check renderProseHtml(parseMarkdownDoc(":::note\n" & long & "\n:::\n")).count(long) == 1

  test "a long embedded font in a drawing":
    let font = "url(data:application/font-woff;base64," & repeat("A", Size) & ")"
    check rewriteLocalUrls(font, proc(id: string): string = id) == font

  test "a long code block and a long paragraph of Markdown":
    let long = numbered(Size).strip()
    let html = renderProseHtml(parseMarkdownDoc(
      "# Title\n\n```\n" & long & "\n```\n\n" & long & "\n"))
    check html.count(long) == 2

  test "a long CSS token beside a comment":
    let font = "url(data:font/woff2;base64," & repeat("A", Size) & ")"
    check withoutCssComments("a /* x */ " & font).count(font) == 1

  test "ids added to a long document":
    let long = numbered(Size)
    let marked = sourceElementMarkup("<p>" & long & "</p>", "id")
    check marked.html.count(long) == 1

  test "a page's long data":
    let long = numbered(Size)
    check serializeResourceData("key", %long).count(long) == 1
