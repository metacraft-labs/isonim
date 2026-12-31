## Pure scanner integration tests. The recording callbacks deliberately inspect
## scanner boundaries/provenance; real renderer execution is covered separately
## by test_content_math and test_content_diagrams, never replaced here.
import std/[unittest, strutils]
import isonim/content/[markdown, directives, prose]

type Seen = tuple[text: string, display: bool, line: int]
var seen: seq[Seen]
let recording = ContentRenderers(math:
  proc(tex: string; display: bool; location: SourceLocation): ContentFragment =
    doAssert location.path == "page.md"
    seen.add (tex, display, location.line)
    mathFragment("<math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mi>x</mi></math>"))
proc parse(body: string; firstLine = 1): MarkdownDoc =
  seen = @[]
  parseMarkdownDocWithHooks(@[ParseHooks(renderers: recording)], body,
    sourceRelPath = "page.md", firstLine = firstLine)

suite "content extension scanner":
  test "math is opt in and ordinary output remains literal":
    check renderProseHtml(parseMarkdownDoc("cost $x$")) == "<p>cost $x$</p>"
  test "inline display and fenced math use the shared parser":
    let doc = parse("before $x$ and $$y$$\n\n$$\nz^2\n$$\n\n```math\nw\n```", 10)
    check seen == @[("x", false, 10), ("y", true, 10), ("z^2", true, 12), ("w", true, 16)]
    check renderProseHtml(doc).count("<math ") == 4
  test "code escapes unmatched dollars links and images stay literal":
    discard parse("`$x$` \\$a$ $ dangling [link](https://a/$x$) ![$y$](a.png)\n\n```nim\n$x$\n```\n\n$ good$ $bad $ $ok$")
    check seen == @[("ok", false, 7)]
  test "provenance survives quotes footnotes tabs lists captions admonitions":
    discard parse("> # $a$\n> paragraph\n> $b$\n\n- $c$\n\n![a](a.png)\n*$d$*\n\n:::note\nfirst\n$e$\n:::\n\n:::tabs\n@tab One\n$f$\n:::\n\n[^n]: $g$\n    $h$\n\nuse[^n]")
    check seen == @[("a", false, 1), ("b", false, 3), ("c", false, 5), ("d", false, 8), ("e", false, 12), ("f", false, 17), ("g", false, 20), ("h", false, 21)]
  test "strikes and multiline inline math preserve source coordinates":
    discard parse("first\n~~$a$~~ then $b\n+c$", 30)
    check seen == @[("a", false, 31), ("b\n+c", false, 31)]
  test "a display opener interrupts a paragraph and nested fences keep locations":
    discard parse("intro\n$$x$$\n\n> ```math\n> y\n> ```")
    check seen == @[("x", true, 2), ("y", true, 4)]
  test "empty configured renderer output is an error":
    let empty = ContentRenderers(math: proc(t: string; d: bool; l: SourceLocation): ContentFragment = ContentFragment())
    expect ValueError:
      discard parseMarkdownDoc("$x$", renderers = empty)
  test "escaped dollars inside TeX do not close expressions":
    discard parse(r"price $x + \$5$ then $z$")
    check seen == @[(r"x + \$5", false, 1), ("z", false, 1)]
  test "table cells and explicit link labels use inline math":
    let doc = parse("| $h$ | value |\n| --- | --- |\n| $x$ | [$y$](https://example.test/$no$) |")
    check seen == @[("h", false, 1), ("x", false, 3), ("y", false, 3)]
    check renderProseHtml(doc).count("<math ") == 3
  test "directive bodies retain source lines":
    discard parse(":::cards\n:::card title=\"a\"\n$x$\n\n$y$\n:::\n\n:::faq\n:::q title=\"q\"\n$z$\n:::")
    check seen == @[("x", false, 3), ("y", false, 5), ("z", false, 10)]
  test "fragment constructors reject active malformed and foreign markup":
    for payload in ["<script>alert(1)</script>",
        "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mi onclick=\"bad()\">x</mi></math>",
        "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"><mi>x</math>",
        "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"></math><script/>"]:
      expect ValueError: discard mathFragment(payload)
    for payload in ["<svg><script/></svg>", "<svg onload=\"bad()\"/>",
        "<svg><foreignObject><div/></foreignObject></svg>",
        "<svg><use href=\"https://example.test/a.svg#x\"/></svg>",
        "<svg><path mask=\"url(#absent)\"/></svg>",
        "<svg><style>@import 'https://example.test/x.css';</style></svg>",
        "<svg><g id=\"x\"/><g id=\"x\"/></svg>"]:
      expect ValueError: discard diagramFragment(payload)
  test "TeX stays opaque inside strike and tables":
    let strike = parse("~~before $x~~y$ after~~")
    check seen == @[("x~~y", false, 1)]
    check strike.blocks[0].spans[0].kind == ikStrike
    let table = parse("| absolute | value |\n| --- | --- |\n| $|x|$ | $y$ |")
    check seen == @[("|x|", false, 3), ("y", false, 3)]
    check table.blocks[0].rows[0].len == 2
  test "a formula in an excess table cell is ignored with the cell":
    # GFM example 204 (https://github.github.com/gfm/#tables-extension-):
    # the excess cells of a row are ignored, so a formula in one is never
    # rendered; a formula's own pipes do not count as cells.
    let table = parse("| A | B |\n| - | - |\n| $|a|$ | $b$ | $c$ |\n| $|d|$ |", 5)
    check seen == @[("|a|", false, 7), ("b", false, 7), ("|d|", false, 8)]
    check table.blocks[0].rows == @[@["$|a|$", "$b$"], @["$|d|$", ""]]
    check renderProseHtml(table).count("<math ") == 3
    check renderProseHtml(table).count("<td>") == 4
  test "a table without formulas parses and renders the same with maths on or off":
    # Turning maths on must not change a site's other tables: cells are
    # inline content either way, and only a formula keeps its pipes.
    let source = "| A `code` | [link](https://example.test/a) |\n| --- | --- |\n" &
      "| a \\| b | `\\|` and `x|y` |\n| <https://example.test/b> | `$a|b$` |"
    let off = parseMarkdownDoc(source)
    let on = parse(source)
    check seen.len == 0
    check on.blocks[0].rows == off.blocks[0].rows
    # The pipes inside the backticks end cells either way; the third cell
    # each makes is ignored, as GFM ignores a row's excess cells (example 204).
    check off.blocks[0].rows[0] == @["a | b", "`|` and `x"]
    check off.blocks[0].rows[1] == @["<https://example.test/b>", "`$a"]
    check renderProseHtml(on) == renderProseHtml(off)
    check "<td><code>|</code> and `x</td></tr>" in renderProseHtml(off)
  test "a display formula scrolls in a focusable, named group; inline maths and diagrams do not":
    # MathML does not break a wide formula, so the page would scroll
    # sideways at a narrow width; a scrolling box must be focusable
    # (axe-core's scrollable-region-focusable, WCAG 2.2 SC 2.1.1).
    const ns = "xmlns=\"http://www.w3.org/1998/Math/MathML\""
    let shaped = ContentRenderers(math:
      proc(tex: string; display: bool; location: SourceLocation): ContentFragment =
        mathFragment("<math " & (if display: "display=\"block\" " else: "") & ns &
          "><mi>" & tex & "</mi></math>"))
    let html = renderProseHtml(parseMarkdownDocWithHooks(@[ParseHooks(renderers: shaped)],
      "Inline $a$ and $$b$$ in text.\n\n$$\nc\n$$\n\n```math\nd\n```\n\n> $$e$$"))
    const open = "<span class=\"math-scroll\" role=\"group\" tabindex=\"0\" aria-label=\"Formula\">"
    check formulaScrollClass == "math-scroll"
    check formulaLabel == "Formula"
    check html == "<p>Inline <math " & ns & "><mi>a</mi></math> and " & open &
      "<math display=\"block\" " & ns & "><mi>b</mi></math></span> in text.</p>" &
      open & "<math display=\"block\" " & ns & "><mi>c</mi></math></span>" &
      open & "<math display=\"block\" " & ns & "><mi>d</mi></math></span>" &
      "<blockquote>" & open & "<math display=\"block\" " & ns & "><mi>e</mi></math></span></blockquote>"
    check isDisplayMath(mathFragment("<math display=\"block\" " & ns & "><mi>x</mi></math>"))
    # `dir` is written before `display`; the root is still a display formula.
    check isDisplayMath(mathFragment("<math dir=\"ltr\" display=\"block\" " & ns & "><mi>x</mi></math>"))
    check not isDisplayMath(mathFragment("<math " & ns & "><mi>x</mi></math>"))
    # HTML allows no descendant with a tabindex in a link, which is the tab
    # stop already: a display formula in a link's text is not wrapped.
    check renderProseHtml(parseMarkdownDocWithHooks(@[ParseHooks(renderers: shaped)],
      "See [the $$f$$ formula](https://example.test/) or ~~$$g$$~~.")) ==
      "<p>See <a href=\"https://example.test/\">the <math display=\"block\" " & ns &
      "><mi>f</mi></math> formula</a> or <del>" & open & "<math display=\"block\" " & ns &
      "><mi>g</mi></math></span></del>.</p>"
    check not isDisplayMath(diagramFragment("<svg><g></g></svg>"))
  test "an inline formula's outer row splits where TeX breaks a line, and nowhere else":
    # MathML does not break an inline formula, so a long one would widen a
    # narrow column; the rows let a stylesheet wrap it after a relation or
    # a binary operation (The TeXbook, p. 173). The markup is KaTeX's.
    const ns = "xmlns=\"http://www.w3.org/1998/Math/MathML\""
    proc broken(row: string; attrs = ""): string =
      compactXml(breakInlineMath(strictXml("<math " & attrs & ns & "><mrow>" & row & "</mrow></math>")))
    proc rows(parts: varargs[string]): string =
      result = "<math " & ns & ">"
      for part in parts: result.add "<mrow>" & part & "</mrow>"
      result.add "</math>"
    proc unchanged(row: string): string = rows(row)
    # f(x) = a_0 + b x: after the relation and the binary operation. The
    # operator ends its row, where MathML would infer it postfix, so it keeps
    # the infix form it had (https://www.w3.org/TR/mathml-core/#dfn-form).
    check broken("<mi>f</mi><mo stretchy=\"false\">(</mo><mi>x</mi><mo stretchy=\"false\">)</mo>" &
      "<mo>=</mo><msub><mi>a</mi><mn>0</mn></msub><mo>+</mo><mi>b</mi><mi>x</mi>") == rows(
      "<mi>f</mi><mo stretchy=\"false\">(</mo><mi>x</mi><mo stretchy=\"false\">)</mo><mo form=\"infix\">=</mo>",
      "<msub><mi>a</mi><mn>0</mn></msub><mo form=\"infix\">+</mo>", "<mi>b</mi><mi>x</mi>")
    # Glue after the operator (`\,`, `\quad`) stays on its line; an explicit
    # form is kept.
    check broken("<mi>a</mi><mo form=\"prefix\">+</mo><mtext> </mtext><mi>b</mi><mo>→</mo>" &
      "<mspace width=\"1em\"></mspace><mi>c</mi>") == rows(
      "<mi>a</mi><mo form=\"prefix\">+</mo><mtext> </mtext>",
      "<mi>b</mi><mo form=\"infix\">→</mo><mspace width=\"1em\"></mspace>", "<mi>c</mi>")
    # Not inside delimiters; not after punctuation, a sign, a large operator,
    # a factorial or a delimiter; not before a sign (starting a row, it
    # would be inferred prefix, not infix, and spaced differently); not
    # beside a tie (`~`); not at either end.
    for row in [
        "<mo stretchy=\"false\">(</mo><mi>a</mi><mo>+</mo><mi>b</mi><mo stretchy=\"false\">)</mo>",
        "<mi>a</mi><mo separator=\"true\">,</mo><mi>b</mi>",
        "<mo>−</mo><mi>x</mi>",
        "<mo>(</mo><mo>−</mo><mi>x</mi><mo>)</mo>",
        "<mn>2</mn><mo>∫</mo><mi>f</mi>",
        "<mn>2</mn><mo movablelimits=\"true\">⋃</mo><mi>A</mi>",
        "<mi>n</mi><mo stretchy=\"false\">!</mo><mi>m</mi>",
        "<mi>a</mi><mo>=</mo><mo>−</mo><mi>b</mi>",
        "<mi>a</mi><mtext> </mtext><mo>=</mo><mi>b</mi>",
        "<mi>a</mi><mo>=</mo><mtext> </mtext><mi>b</mi>",
        "<mi>a</mi><mo>=</mo>",
        "<mi>a</mi><mo>≤</mo><mtext> </mtext>",
        "<mi>a</mi><mo><mi>x</mi></mo><mi>b</mi>",
        "<mi>a</mi><mo>mod</mo><mi>b</mi>"]:
      checkpoint row
      check broken(row) == unchanged(row)
    # A closing fence ends an operand: `(a) = (b)` breaks after `=`. An
    # opening fence or a large operator may start a row: the operator
    # dictionary lists them only in prefix form, so their spacing is the same.
    check broken("<mo>(</mo><mi>a</mi><mo>)</mo><mo>=</mo><mo>(</mo><mi>b</mi><mo>)</mo>") ==
      rows("<mo>(</mo><mi>a</mi><mo>)</mo><mo form=\"infix\">=</mo>", "<mo>(</mo><mi>b</mi><mo>)</mo>")
    check broken("<mi>a</mi><mo>=</mo><msub><mo>∑</mo><mi>i</mi></msub><mi>i</mi>") ==
      rows("<mi>a</mi><mo form=\"infix\">=</mo>", "<msub><mo>∑</mo><mi>i</mi></msub><mi>i</mi>")
    check broken("<mi>a</mi><mo>=</mo><msub><mo form=\"prefix\">−</mo><mi>i</mi></msub>") ==
      unchanged("<mi>a</mi><mo>=</mo><msub><mo form=\"prefix\">−</mo><mi>i</mi></msub>")
    # Display formulas scroll in their wrapper instead; a root that is not a
    # single attribute-free row is left as it is.
    for source in [
        "<math display=\"block\" " & ns & "><mrow><mi>a</mi><mo>=</mo><mi>b</mi></mrow></math>",
        "<math " & ns & "><mi>a</mi><mo>=</mo><mi>b</mi></math>",
        "<math " & ns & "><mrow dir=\"rtl\"><mi>a</mi><mo>=</mo><mi>b</mi></mrow></math>",
        "<math " & ns & "><mi>a</mi></math>"]:
      checkpoint source
      check compactXml(breakInlineMath(strictXml(source))) == compactXml(strictXml(source))
    # The rows are valid MathML Core for the fragment validator.
    check "</mrow><mrow>" in fragmentHtml(mathFragment(broken("<mi>a</mi><mo>=</mo><mi>b</mi>")))
  test "passive SVG grammar refuses remote CSS forms and unsupported selectors":
    for css in ["background-image:image-set('https://example.test/x' 1x)",
        "behavior:none", "fill:red", "--diagram-mask-visible:black"]:
      expect ValueError: discard diagramFragment("<svg><style>svg{" & css & "}</style></svg>")
    for selector in ["path:has(a)", "path > rect", "[href]", "@media screen"]:
      expect ValueError: discard diagramFragment("<svg><style>" & selector & "{fill:none}</style></svg>")
  test "passive SVG stylesheet text is exactly the bytes a page hash covers":
    # In inline SVG the HTML parser decodes references and CDATA in a
    # <style>, so validated text holds no &, < or > (nor NUL), is never
    # CDATA, and holds no element; comments are refused as well.
    check fragmentHtml(diagramFragment("<svg><style>svg{text-decoration:underline}</style></svg>")) ==
      "<svg><style>svg{text-decoration:underline}</style></svg>"
    for payload in ["<svg><style>svg{font-family:\"A&amp;B\"}</style></svg>",
        "<svg><style>svg{font-family:\"A&gt;B\"}</style></svg>",
        "<svg><style>svg{font-family:\"A&#0;B\"}</style></svg>",
        "<svg><style><![CDATA[svg{fill:none}]]></style></svg>",
        "<svg><style>svg{fill:none}<g></g></style></svg>",
        "<svg><style>svg{/* x */fill:none}</style></svg>"]:
      checkpoint payload
      expect ValueError: discard diagramFragment(payload)
    let style = strictXml("<style>a{b:c}<!-- note --><![CDATA[d{e:f}]]></style>")
    check stylesheetText(style) == "a{b:c}d{e:f}"
  test "quoted local URLs and accessible labels retain validation":
    let fragment = diagramFragment("<svg aria-labelledby=\"label\"><title id=\"label\">a</title><defs><path id=\"shape\"></path></defs><use href=\"#shape\" fill=\"url('#shape')\"></use><style>use{fill:url('#shape')}</style></svg>")
    check "aria-labelledby=\"label\"" in fragmentHtml(fragment)
    expect ValueError: discard diagramFragment("<svg aria-labelledby=\"missing\"></svg>")
  test "a local paint URL must occupy the complete paint value":
    expect ValueError:
      discard diagramFragment("<svg><defs><path id=\"shape\"/></defs><use href=\"#shape\"/><style>use{fill:url(#shape) garbage()}</style></svg>")
    expect ValueError:
      discard diagramFragment("<svg><defs><path id=\"shape\"/></defs><use href=\"#shape\" fill=\"url(#shape) garbage()\"/></svg>")
  test "a style attribute is refused, even one with valid declarations":
    # A Content-Security-Policy without 'unsafe-inline' ignores style
    # attributes, so passive SVG carries its declarations in a stylesheet.
    check fragmentHtml(diagramFragment("<svg><style>svg{fill:none}</style></svg>")) ==
      "<svg><style>svg{fill:none}</style></svg>"
    for payload in ["<svg style=\"fill:none\"></svg>", "<svg><g style=\"stroke-width:2\"></g></svg>",
        "<svg><text style=\"fill:var(--diagram-foreground, currentColor)\">a</text></svg>"]:
      expect ValueError: discard diagramFragment(payload)
  test "math in link labels preserves literal syntax without nested anchors":
    let doc = parse("[outer [inner](target.md) [[sym:Missing]] ~~text~~ `$literal$` $x$](outer.md)")
    check seen == @[("x", false, 1)]
    let output = renderProseHtml(doc)
    check output.count("<a ") == 1
    check "[inner](target.md)" in output
    check "[[sym:Missing]]" in output
    check "~~text~~" in output
    check "`$literal$`" in output
    check output.count("<math ") == 1

  test "a '$$' line with text after the formula stays a paragraph":
    let doc = parse("$$x$$ and more")
    check seen == @[("x", true, 1)]
    let html = renderProseHtml(doc)
    check html.startsWith("<p>")
    check html.endsWith(" and more</p>")
  test "a '$$' line ends the paragraph above it":
    let doc = parse("intro\n$$x$$")
    check seen == @[("x", true, 2)]
    check renderProseHtml(doc).startsWith("<p>intro</p>")
    check renderProseHtml(doc).count("<p>") == 1
  test "a caption below a table reports its own source line":
    seen = @[]
    discard parseMarkdownDocWithHooks(@[ParseHooks(renderers: recording)],
      "| A |\n| - |\n| 1 |\n\nTable: $x$", sourceRelPath = "page.md",
      firstLine = 3, tableCaptions = true)
    check seen == @[("x", false, 7)]
  test "math fragments: only display=block is display math, text stays escaped":
    const ns = "xmlns=\"http://www.w3.org/1998/Math/MathML\""
    check not isDisplayMath(mathFragment("<math display=\"inline\" " & ns & "><mi>x</mi></math>"))
    check isDisplayMath(mathFragment("<math display=\"block\" " & ns & "><mi>x</mi></math>"))
    # Attributes are written in one stable (sorted) order, whatever the
    # order of the source, and text is escaped again on the way out.
    check fragmentHtml(mathFragment("<math " & ns & " display=\"block\" dir=\"rtl\" " &
      "mathcolor=\"red\" scriptlevel=\"1\"><mo>&lt;</mo><mtext>a &amp; b</mtext></math>")) ==
      "<math dir=\"rtl\" display=\"block\" mathcolor=\"red\" scriptlevel=\"1\" " & ns &
      "><mo>&lt;</mo><mtext>a &amp; b</mtext></math>"
  test "a second root element is refused":
    const ns = "xmlns=\"http://www.w3.org/1998/Math/MathML\""
    expect ValueError: discard strictXml("<a/><b/>")
    expect ValueError:
      discard mathFragment("<math " & ns & "><mi>x</mi></math><math " & ns & "><mi>y</mi></math>")
    check strictXml("<!-- c --> <a/> ") != nil

static:
  doAssert not compiles(ContentFragment(markup: "<script/>"))
