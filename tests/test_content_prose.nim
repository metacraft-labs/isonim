## Real parser and HTML renderer on C and JS. No doubles; exact HTML and
## independent AST assertions prevent one layer from hiding another's error.
import std/[unittest, strutils]
import isonim/content/[markdown, prose]

suite "long-form prose":
  test "double-backtick spans retain embedded ticks and trim one surrounding space":
    check parseInlineSpans("Use `` `tick` `` here.") == @[
      InlineSpan(kind: ikText, text: "Use "), InlineSpan(kind: ikCode, text: "`tick`"),
      InlineSpan(kind: ikText, text: " here.")]
    check renderProseHtml(parseMarkdownDoc("Use `` `tick` `` here.")) ==
      "<p>Use <code>`tick`</code> here.</p>"

  test "code-span delimiters match whole runs and unmatched runs remain literal":
    check parseInlineSpans("``a ` b ``` c``") == @[InlineSpan(kind: ikCode, text: "a ` b ``` c")]
    check parseInlineSpans("a `` b ``` c") == @[InlineSpan(kind: ikText, text: "a `` b ``` c")]
    check parseInlineSpans("`foo``bar`") == @[InlineSpan(kind: ikCode, text: "foo``bar")]
    check parseInlineSpans("````") == @[InlineSpan(kind: ikText, text: "````")]

  test "code-span whitespace follows CommonMark without collapsing interior spaces":
    for pair in [("`  a  `", " a "), ("`   `", "   "), ("` a`", " a"),
                 ("`a `", "a "), ("`` a\r\nb\rc\nd ``", "a b c d"), ("`\ta\t`", "\ta\t")]:
      check parseInlineSpans(pair[0]) == @[InlineSpan(kind: ikCode, text: pair[1])]

  test "nested and adjacent quotes preserve block structure":
    let doc = parseMarkdownDoc("> outer\n>\n> > inner `x`\n>\n> final\n\n> separate")
    check doc.blocks.len == 2
    check doc.blocks[0].kind == bkBlockquote
    check doc.blocks[0].quoteBlocks.len == 3
    check doc.blocks[0].quoteBlocks[1].kind == bkBlockquote
    check doc.blocks[0].quoteBlocks[1].quoteBlocks[0].spans[1].text == "x"
    check renderProseHtml(doc) == "<blockquote><p>outer</p><blockquote><p>inner <code>x</code></p></blockquote><p>final</p></blockquote><blockquote><p>separate</p></blockquote>"

  test "footnotes use reference order and unique backlinks for repeated occurrences":
    let doc = parseMarkdownDoc("B[^b], A[^a], B[^b].\n\n[^a]: Alpha & <a>\n[^b]: Beta `code`")
    check doc.blocks.len == 2
    check doc.blocks[0].spans[1].footnoteNumber == 1
    check doc.blocks[0].spans[3].footnoteNumber == 2
    check doc.blocks[0].spans[5].referenceId == "fnref-1-2"
    check doc.blocks[1].footnotes[0].label == "b"
    check doc.blocks[1].footnotes[0].referenceIds == @["fnref-1", "fnref-1-2"]
    check renderProseHtml(doc) == "<p>B<sup id=\"fnref-1\"><a href=\"#fn-1\" role=\"doc-noteref\">1</a></sup>, A<sup id=\"fnref-2\"><a href=\"#fn-2\" role=\"doc-noteref\">2</a></sup>, B<sup id=\"fnref-1-2\"><a href=\"#fn-1\" role=\"doc-noteref\">1</a></sup>.</p><section class=\"footnotes\" role=\"doc-endnotes\"><ol><li id=\"fn-1\"><p>Beta <code>code</code></p><a href=\"#fnref-1\" role=\"doc-backlink\" aria-label=\"Back to reference 1\">↩</a> <a href=\"#fnref-1-2\" role=\"doc-backlink\" aria-label=\"Back to reference 1 (2)\">↩</a></li><li id=\"fn-2\"><p>Alpha &amp; &lt;a&gt;</p><a href=\"#fnref-2\" role=\"doc-backlink\" aria-label=\"Back to reference 2\">↩</a></li></ol></section>"

  test "definitions may precede use and continue in paragraphs with references":
    let doc = parseMarkdownDoc("[^one]: first\n\n    second[^two]\n\n[^two]: end\n\n> Use[^one].\n\nMissing[^none].")
    check doc.blocks[0].quoteBlocks[0].spans[1].footnoteNumber == 1
    check spansText(doc.blocks[1].spans) == "Missing[^none]."
    check doc.blocks[^1].footnotes.len == 2
    check doc.blocks[^1].footnotes[0].blocks.len == 2
    check doc.blocks[^1].footnotes[1].number == 2
    check renderProseHtml(doc).contains("<p>second<sup")

  test "unused and duplicate definitions do not emit duplicate anchors":
    let doc = parseMarkdownDoc("[^unused]: unused\n[^a]: first\n[^a]: second\n\nUse[^a].")
    check doc.blocks[^1].footnotes.len == 1
    check renderProseHtml(doc).contains("<p>first</p>")
    check not renderProseHtml(doc).contains("second")

  test "image and italic caption form an escaped figure":
    let doc = parseMarkdownDoc("![A & B](plot.png \"A title\")\n\n*Caption <one> & `two`.*", "notes/post.md")
    check doc.blocks.len == 1
    check doc.blocks[0].kind == bkFigure
    check doc.blocks[0].figureImage.href == "/notes/plot.png"
    check doc.blocks[0].figureImage.title == "A title"
    check renderProseHtml(doc) == "<figure><img src=\"/notes/plot.png\" alt=\"A &amp; B\" title=\"A title\"><figcaption>Caption &lt;one&gt; &amp; <code>two</code>.</figcaption></figure>"

  test "figure directive and plain standalone image remain distinct":
    let doc = parseMarkdownDoc(":::figure\n![alt](https://example.test/a.png)\nCaption ~~old~~\n:::\n\n![alone](a.png)")
    check doc.blocks.len == 2
    check doc.blocks[0].kind == bkFigure
    check doc.blocks[1].kind == bkParagraph
    check renderProseHtml(doc).contains("<figcaption>Caption <del>old</del></figcaption>")
    check renderProseHtml(doc).endsWith("<p><img src=\"/a.png\" alt=\"alone\"></p>")

  test "tasks distinguish checked unchecked ordinary and malformed items":
    let doc = parseMarkdownDoc("- [ ] pending\n- [x] complete\n- [X] also complete\n- ordinary\n- [xy] literal")
    check doc.blocks[0].tasks == @[tsUnchecked, tsChecked, tsChecked, tsNone, tsNone]
    check spansText(doc.blocks[0].items[0]) == "pending"
    check spansText(doc.blocks[0].items[4]) == "[xy] literal"
    # Each task's own text labels its checkbox; ordinary items get no label.
    check renderProseHtml(doc) == "<ul><li><label><input type=\"checkbox\" disabled> pending</label></li><li><label><input type=\"checkbox\" disabled checked> complete</label></li><li><label><input type=\"checkbox\" disabled checked> also complete</label></li><li>ordinary</li><li>[xy] literal</li></ul>"
    # Inline markup inside a task stays inside its label.
    check renderProseHtml(parseMarkdownDoc("- [x] see [the plan](https://example.test/plan) `now`")) ==
      "<ul><li><label><input type=\"checkbox\" disabled checked> see <a href=\"https://example.test/plan\">the plan</a> <code>now</code></label></li></ul>"

  test "strike parses children but code stays literal":
    let doc = parseMarkdownDoc("~~old `x` & [link](https://example.test)~~ and `~~literal~~`")
    check doc.blocks[0].spans[0].kind == ikStrike
    check doc.blocks[0].spans[0].children[1].kind == ikCode
    check renderProseHtml(doc) == "<p><del>old <code>x</code> &amp; <a href=\"https://example.test\">link</a></del> and <code>~~literal~~</code></p>"

  test "autolinks respect delimiters and balanced URL parentheses":
    let doc = parseMarkdownDoc("<https://example.test/a?x=1&y=2> <a@example.test> (https://example.test/a_(b)). www.example.test/path, a@example.test!")
    check renderProseHtml(doc) == "<p><a href=\"https://example.test/a?x=1&amp;y=2\">https://example.test/a?x=1&amp;y=2</a> <a href=\"mailto:a@example.test\">a@example.test</a> (<a href=\"https://example.test/a_(b)\">https://example.test/a_(b)</a>). <a href=\"http://www.example.test/path\">www.example.test/path</a>, <a href=\"mailto:a@example.test\">a@example.test</a>!</p>"
    check renderProseHtml(parseMarkdownDoc("<not a link> xhttps://example.test `https://example.test`")) == "<p>&lt;not a link&gt; xhttps://example.test <code>https://example.test</code></p>"

  test "link titles stay separate from balanced destinations":
    for src in ["[link](docs.md \"A title\")", "[link](docs.md 'A title')", "[link](docs.md (A title))"]:
      let s = parseInlineSpans(src, "guide/page.md")[0]
      check s.href == "/guide/docs"
      check s.title == "A title"
      check s.isRelative
    check parseInlineSpans("[x](https://example.test/a_(b))")[0].href == "https://example.test/a_(b)"
    check parseInlineSpans("[x](<a b.md> \"say \\\"hi\\\"\")")[0].title == "say \"hi\""

  test "fence attributes preserve code and record line decorations":
    let b = parseMarkdownDoc("```nim {3,1-2,2} title=\"Example & code\" diff\n+added\n-removed\n keep\n```").blocks[0]
    check b.lang == "nim"
    check b.code == "+added\n-removed\n keep"
    check b.fenceAttrs.title == "Example & code"
    check b.fenceAttrs.highlightLines == @[1, 2, 3]
    check b.fenceAttrs.diff
    check b.fenceAttrs.diffLines == @[DiffLine(line: 1, kind: dlAdded), DiffLine(line: 2, kind: dlRemoved)]
    check renderProseHtml(@[b]) == "<div class=\"code-block\"><div class=\"code-title\">Example &amp; code</div><pre tabindex=\"0\"><code class=\"language-nim\"><span class=\"code-line code-line-highlight code-line-added\">+added</span>\n<span class=\"code-line code-line-highlight code-line-removed\">-removed</span>\n<span class=\"code-line code-line-highlight\"> keep</span></code></pre></div>"

  test "code blocks are keyboard-focusable scroll boxes, with or without a language":
    # A long line scrolls inside the block; tabindex lets a keyboard user
    # reach and scroll it (WCAG 2.2 SC 2.1.1, axe scrollable-region-focusable).
    check renderProseHtml(parseMarkdownDoc("```\nplain <code> & text\n```")) ==
      "<pre tabindex=\"0\"><code>plain &lt;code&gt; &amp; text</code></pre>"
    check renderProseHtml(parseMarkdownDoc("```sh\necho \"" & repeat('x', 200) & "\"\n```")) ==
      "<pre tabindex=\"0\"><code class=\"language-sh\">echo <span class=\"tok-string\">\"" & repeat('x', 200) & "\"</span></code></pre>"
    # Inline code is not a scroll box and stays a bare <code>.
    check renderProseHtml(parseMarkdownDoc("Use `x`.")) == "<p>Use <code>x</code>.</p>"

  test "tables sit in a focusable, named scroll region":
    let doc = parseMarkdownDoc("| A | B |\n| --- | --- |\n| 1 & 2 | <x> |")
    check tableScrollClass == "table-scroll"
    check tableRegionLabel == "Table"
    check renderProseHtml(doc) ==
      "<div class=\"table-scroll\" role=\"region\" tabindex=\"0\" aria-label=\"Table\">" &
      "<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody>" &
      "<tr><td>1 &amp; 2</td><td>&lt;x&gt;</td></tr>" &
      "</tbody></table></div>"

  test "table cells hold inline content, as GFM specifies, with no extension on":
    # https://github.github.com/gfm/#tables-extension-: cells are inline
    # content; a pipe escaped with a backslash is a literal pipe, also inside
    # a code span (example 200), and an unescaped one ends the cell, even
    # inside backticks.
    let doc = parseMarkdownDoc("| Syntax | Example |\n| --- | --- |\n" &
      "| code | `[^label]` |\n| link | [a link](https://example.org/y) and https://example.org/x |\n" &
      "| escaped | a \\| b, `\\|` |\n| split | `a|b` |\n| ~~gone~~ | x \\\\|")
    let table = doc.blocks[0]
    check table.rows[2] == @["escaped", "a | b, `|`"]
    # The unescaped pipe in the backticks makes a third cell, which the
    # two-column table ignores (GFM example 204).
    check table.rows[3] == @["split", "`a"]
    check table.rows[4] == @["~~gone~~", "x \\\\"]
    check table.headerSpans.len == 2
    check table.cellSpans.len == table.rows.len
    let html = renderProseHtml(doc)
    check "<th>Syntax</th><th>Example</th>" in html
    check "<td>code</td><td><code>[^label]</code></td>" in html
    check "<td>link</td><td><a href=\"https://example.org/y\">a link</a> and " &
      "<a href=\"https://example.org/x\">https://example.org/x</a></td>" in html
    check "<td>escaped</td><td>a | b, <code>|</code></td>" in html
    check "<tr><td>split</td><td>`a</td></tr>" in html
    check "<td><del>gone</del></td><td>x \\</td>" in html
    # Links in cells are seen by the reference traversal consumers use to
    # check them.
    var hrefs: seq[string]
    visitInlineSpans(doc.blocks, proc(span: InlineSpan) =
      if span.kind == ikLink: hrefs.add span.href)
    check hrefs == @["https://example.org/y", "https://example.org/x"]

  test "every table row has the header's cell count, as GFM specifies":
    # https://github.github.com/gfm/#tables-extension-, example 204: the
    # header row sets the number of columns; a row with fewer cells is padded
    # with empty cells and the excess cells of a longer row are ignored. The
    # cells are counted after the row is split, so an escaped pipe stays in
    # its cell and an unescaped one inside backticks still ends one.
    let region = "<div class=\"table-scroll\" role=\"region\" tabindex=\"0\" aria-label=\"Table\">"
    check renderProseHtml(parseMarkdownDoc("| A | B | C |\n| - | - | - |\n| 1 |")) ==
      region & "<table><thead><tr><th>A</th><th>B</th><th>C</th></tr></thead><tbody>" &
      "<tr><td>1</td><td></td><td></td></tr></tbody></table></div>"
    check renderProseHtml(parseMarkdownDoc("| A |\n| - |\n| 1 | 2 | 3 |")) ==
      region & "<table><thead><tr><th>A</th></tr></thead><tbody>" &
      "<tr><td>1</td></tr></tbody></table></div>"
    let doc = parseMarkdownDoc("| L | C | R |\n| :-- | :-: | --: |\n" &
      "| a \\| b | `c\\|d` |\n| `e|f` | g | h | `i|j` |\n| \\| | | |")
    let table = doc.blocks[0]
    check table.rows == @[@["a | b", "`c|d`", ""], @["`e", "f`", "g"], @["|", "", ""]]
    check table.cellSpans.len == 3
    for row in table.cellSpans: check row.len == 3
    check renderProseHtml(doc) ==
      region & "<table><thead><tr><th>L</th><th>C</th><th>R</th></tr></thead><tbody>" &
      "<tr><td>a | b</td><td><code>c|d</code></td><td></td></tr>" &
      "<tr><td>`e</td><td>f`</td><td>g</td></tr>" &
      "<tr><td>|</td><td></td><td></td></tr></tbody></table></div>"
    # A caption and its region name are unaffected by the fitting.
    let captioned = parseMarkdownBlocks("| A | B |\n| - | - |\n| 1 | 2 | 3 |\n\nTable: Fitted",
      tableCaptions = true)
    check captioned[0].rows == @[@["1", "2"]]
    check renderProseHtml(captioned) ==
      "<div class=\"table-scroll\" role=\"region\" tabindex=\"0\" aria-labelledby=\"table_caption-1\">" &
      "<table><caption id=\"table_caption-1\">Fitted</caption>" &
      "<thead><tr><th>A</th><th>B</th></tr></thead><tbody>" &
      "<tr><td>1</td><td>2</td></tr></tbody></table></div>"

  test "nested tables and code blocks get the same scroll boxes":
    # Quotes and footnotes render their bodies through the same renderer.
    let html = renderProseHtml(parseMarkdownDoc(
      "> | A |\n> | - |\n> | 1 |\n>\n> ```\n> code\n> ```\n\nNote[^n].\n\n[^n]: See:\n\n    ```\n    in note\n    ```"))
    check html.startsWith("<blockquote><div class=\"table-scroll\" role=\"region\" tabindex=\"0\" aria-label=\"Table\"><table>")
    check html.count("<pre tabindex=\"0\">") == html.count("<pre")
    check html.count("<pre") == 2
    check html.count("<table>") == 1
    check html.count("</table></div>") == 1

  test "table captions use Pandoc's syntax, above or below, only when enabled":
    let table = "| A |\n| - |\n| 1 |"
    proc caption(source: string): string =
      let blocks = parseMarkdownBlocks(source, tableCaptions = true)
      for blk in blocks:
        if blk.kind == bkTable: return headingLabel(blk.tableCaption)
      "<no table>"
    check caption("Table: Above\n\n" & table) == "Above"
    check caption("table: Lower-case marker\n\n" & table) == "Lower-case marker"
    check caption(": Bare marker, directly on top\n" & table) == "Bare marker, directly on top"
    check caption(table & "\n\n: Below, over\ntwo lines") == "Below, over two lines"
    check caption(table & "\nTable: Directly below") == "Directly below"
    # Not captions: an empty caption, an emoji shortcode, a directive.
    check caption("Table:\n\n" & table) == ""
    check caption(":smile: happy\n\n" & table) == ""
    check caption(table & "\n\n:::note\nAn aside.\n:::") == ""
    # The caption paragraph is consumed, never also rendered as text.
    let both = parseMarkdownBlocks("Table: Above\n\n" & table & "\n\n: Not this one", tableCaptions = true)
    check both.len == 2
    check headingLabel(both[0].tableCaption) == "Above"
    check both[1].kind == bkParagraph
    check headingLabel(both[1].spans) == ": Not this one"
    # A caption paragraph between two tables belongs to the first (as in
    # Pandoc, a table looks for its trailing caption before the next table
    # can claim a leading one).
    let between = parseMarkdownBlocks(table & "\n\n: Middle\n\n" & table, tableCaptions = true)
    check between.len == 2
    check headingLabel(between[0].tableCaption) == "Middle"
    check between[1].tableCaption.len == 0
    # A caption-like paragraph that is not next to a table stays a paragraph.
    let alone = parseMarkdownBlocks("Table: no table here\n\nText.", tableCaptions = true)
    check alone.len == 2
    check alone[0].kind == bkParagraph
    # Nor does one above lines that start no table: a delimiter row with
    # fewer cells than the header makes them a paragraph (GFM example 203).
    let noTable = parseMarkdownBlocks("Table: Cap\n\n| a | b |\n| --- |\n| 1 | 2 |",
      tableCaptions = true)
    check noTable.len == 2
    check noTable[0].kind == bkParagraph
    check headingLabel(noTable[0].spans) == "Table: Cap"
    check noTable[1].kind == bkParagraph
    # Prose that merely starts with ": " keeps its text when no table is
    # next to it, including when a table follows after other blocks.
    let colon = parseMarkdownBlocks(": just prose\n\n## Heading\n\n" & table, tableCaptions = true)
    check colon.len == 3
    check colon[0].kind == bkParagraph
    check headingLabel(colon[0].spans) == ": just prose"
    check colon[2].tableCaption.len == 0
    # Off by default: the paragraph keeps its meaning for every consumer
    # that does not render captions.
    let plain = parseMarkdownBlocks("Table: Above\n\n" & table)
    check plain.len == 2
    check plain[0].kind == bkParagraph
    check plain[1].tableCaption.len == 0
    # The caption is inline prose: markup and footnote references resolve.
    let doc = parseMarkdownDoc("Table: Totals in `x`[^n]\n\n" & table & "\n\n[^n]: A note.",
      tableCaptions = true)
    check doc.blocks[0].tableCaption[1].kind == ikCode
    check doc.blocks[0].tableCaption[2].footnoteNumber == 1
    check doc.blocks[^1].kind == bkFootnotes

  test "a captioned table names its region from the caption":
    let doc = parseMarkdownDoc("| A |\n| - |\n| 1 & 2 |\n\n: Totals & <sums> in `x`",
      tableCaptions = true)
    check renderProseHtml(doc) ==
      "<div class=\"table-scroll\" role=\"region\" tabindex=\"0\" aria-labelledby=\"table_caption-1\">" &
      "<table><caption id=\"table_caption-1\">Totals &amp; &lt;sums&gt; in <code>x</code></caption>" &
      "<thead><tr><th>A</th></tr></thead><tbody><tr><td>1 &amp; 2</td></tr></tbody></table></div>"

  test "tables without a caption are named after the heading before them, uniquely":
    let table = "| A |\n| - |\n| 1 |"
    let html = renderProseHtml(parseMarkdownDoc(
      table & "\n\n" & table & "\n\n## Lists & `code`\n\n" & table & "\n\n" & table &
      "\n\n## Results\n\n" & table & "\n\nTable: Results\n\n" & table & "\n\n: RESULTS\n\n" & table &
      "\n\n> " & table.replace("\n", "\n> ") & "\n\nNote[^n].\n\n[^n]: In a note:\n\n    " &
      table.replace("\n", "\n    "), tableCaptions = true))
    var names: seq[string]
    const marker = "role=\"region\" tabindex=\"0\" "
    var at = html.find(marker)
    while at >= 0:
      let start = at + marker.len
      names.add html[start ..< html.find('>', start)]
      at = html.find(marker, start)
    check names == @["aria-label=\"Table\"", "aria-label=\"Table (2)\"",
      "aria-label=\"Table: Lists &amp; code\"", "aria-label=\"Table: Lists &amp; code (2)\"",
      # The first table under "Results" takes the caption paragraph after it
      # (Pandoc's order), and a caption names its region through the
      # caption itself...
      "aria-labelledby=\"table_caption-1\"",
      # ...unless its text already names a region on the page: then the
      # region gets a numbered name and the caption keeps its text. Names
      # compare case-insensitively, as axe-core's landmark-unique rule does.
      "aria-label=\"RESULTS (2)\"",
      "aria-label=\"Table: Results\"",
      # Quotes and endnotes are rendered in document order, under the last
      # heading before them.
      "aria-label=\"Table: Results (2)\"", "aria-label=\"Table: Results (3)\""]
    check html.count("<caption id=\"table_caption-1\">Results</caption>") == 1
    check html.count("<caption>RESULTS</caption>") == 1
    # Case folding covers every letter, as JavaScript's toLowerCase does
    # in axe-core, not only ASCII.
    let folded = renderProseHtml(parseMarkdownDoc(
      "Table: Ärger\n\n" & table & "\n\nTable: ärger\n\n" & table, tableCaptions = true))
    check "aria-labelledby=\"table_caption-1\"" in folded
    check "aria-label=\"ärger (2)\"" in folded

  test "generated caption IDs never repeat an ID the parser assigned":
    var blocks = parseMarkdownBlocks("## Heading\n\nText[^n].\n\nTable: First\n\n| A |\n| - |\n| 1 |" &
      "\n\n[^n]: Note.", tableCaptions = true)
    # A heading whose ID was set to the generated form (as a directive may).
    blocks[0].headingId = tableCaptionIdBase & "1"
    let html = renderProseHtml(blocks)
    check html.count("id=\"table_caption-1\"") == 1
    check "aria-labelledby=\"table_caption-2\"" in html
    check "<caption id=\"table_caption-2\">First</caption>" in html

  test "one scope keeps names and IDs unique across documents joined on one page":
    # A listing page joins several excerpts; each is parsed alone, so each
    # has its own parser IDs, but they share the page.
    let first = parseMarkdownDoc("## Results\n\n| A |\n| - |\n| 1 |\n\nTable: Totals\n\n| B |\n| - |\n| 2 |",
      tableCaptions = true)
    let second = parseMarkdownDoc("| C |\n| - |\n| 3 |\n\n## Results\n\n| D |\n| - |\n| 4 |\n\n: Totals\n\n| E |\n| - |\n| 5 |",
      tableCaptions = true)
    let alone = renderProseHtml(first) & renderProseHtml(second)
    # Without a shared scope the joined page repeats names and caption IDs:
    # the defect the scope exists to prevent.
    check alone.count("aria-label=\"Table: Results\"") == 2
    check alone.count("id=\"table_caption-1\"") == 2
    let scope = newProsePageScope()
    let page = renderProseHtml(first, scope) & renderProseHtml(second, scope)
    check page.count("aria-label=\"Table: Results\"") == 1
    check page.count("aria-label=\"Table: Results (2)\"") == 1
    # The second document's first table has no heading of its own before
    # it: names never carry over from the previous document.
    check page.count("aria-label=\"Table\"") == 1
    check page.count("aria-labelledby=\"table_caption-1\"") == 1
    check page.count("id=\"table_caption-1\"") == 1
    # The second "Totals" caption repeats a name, so it is numbered.
    check page.count("aria-label=\"Totals (2)\"") == 1
    # Every aria-labelledby target exists exactly once.
    var at = 0
    while true:
      at = page.find("aria-labelledby=\"", at)
      if at < 0: break
      let id = page[at + 17 ..< page.find("\"", at + 17)]
      check page.count("id=\"" & id & "\"") == 1
      inc at
    # Scopes whose output may meet on one page keep apart by prefix.
    let excerpts = newProsePageScope("excerpt_")
    check "<caption id=\"excerpt_table_caption-1\">Totals</caption>" in renderProseHtml(first, excerpts)

  test "a document can avoid a second scope's names without adding to it":
    # A post's excerpt shares a listing with the other excerpts (its own
    # scope) and may share the post's page with its content (avoided).
    let doc = parseMarkdownDoc("## Results\n\n| A |\n| - |\n| 1 |\n\nTable: Totals\n\n| B |\n| - |\n| 2 |",
      tableCaptions = true)
    let content = newProsePageScope()
    let page = renderProseHtml(doc, content)
    check "aria-label=\"Table: Results\"" in page
    check "aria-labelledby=\"table_caption-1\"" in page
    let excerpts = newProsePageScope("excerpt_")
    let excerpt = renderProseHtml(doc, excerpts, content)
    check "aria-label=\"Table: Results (2)\"" in excerpt
    check "aria-label=\"Totals (2)\"" in excerpt
    check "id=\"table_caption-1\"" notin excerpt
    # What the excerpt used went to its own scope only.
    check "aria-label=\"Table: Results (2)\"" in renderProseHtml(doc, content)
    # ...and the avoided names were not copied into it.
    check "aria-label=\"Table: Results\"" in renderProseHtml(doc, excerpts)

  test "an anchor prefix keeps a second rendering's IDs apart, and its links its own":
    # A post page that shows the excerpt beside the content renders the
    # start of one document twice; a listing joins several documents whose
    # parser IDs (heading slugs, fn-1, fnref-1) are the same.
    proc ids(html: string): seq[string] =
      var at = 0
      while true:
        at = html.find(" id=\"", at)
        if at < 0: break
        result.add html[at + 5 ..< html.find("\"", at + 5)]
        inc at
    proc fragments(html: string): seq[string] =
      var at = 0
      while true:
        at = html.find("href=\"#", at)
        if at < 0: break
        result.add html[at + 7 ..< html.find("\"", at + 7)]
        inc at
    proc unique(list: seq[string]): bool =
      for n, item in list:
        if item in list[n + 1 .. ^1]: return false
      true
    let source = "## Background\n\nIt starts with a note[^n] and [a link](#background).\n\n" &
      "<!--more-->\n\nMore[^m].\n\n[^n]: The first note.\n\n[^m]: The second."
    let doc = parseMarkdownDoc(source)
    let other = parseMarkdownDoc(source.replace("note[^n]", "note[^n] and the same again[^n]"))
    let content = newProsePageScope()
    let page = renderProseHtml(doc, content)
    check ids(page) == @["background", "fnref-1", "fnref-2", "fn-1", "fn-2"]
    let excerpts = newProsePageScope("excerpt_")
    let first = renderProseHtml(doc.excerpt, excerpts, content, anchorPrefix = "excerpt.a_")
    let second = renderProseHtml(other.excerpt, excerpts, anchorPrefix = "excerpt.b_")
    check first == "<h2 id=\"excerpt.a_background\">Background</h2>" &
      "<p>It starts with a note<sup id=\"excerpt.a_fnref-1\"><a href=\"#excerpt.a_fn-1\" " &
      "role=\"doc-noteref\">1</a></sup> and <a href=\"#background\">a link</a>.</p>" &
      "<section class=\"footnotes\" role=\"doc-endnotes\"><ol><li id=\"excerpt.a_fn-1\">" &
      "<p>The first note.</p><a href=\"#excerpt.a_fnref-1\" role=\"doc-backlink\" " &
      "aria-label=\"Back to reference 1\">↩</a></li></ol></section>"
    # Each rendering's note references and back-links lead into itself; the
    # authored link keeps naming the content's heading.
    for html in [page, first, second]:
      for target in fragments(html):
        check target in ids(html) or (html != page and target == "background")
    check unique(ids(page & first)) and unique(ids(first & second))
    check ids(second) == @["excerpt.b_background", "excerpt.b_fnref-1", "excerpt.b_fnref-1-2", "excerpt.b_fn-1"]
    # Without a prefix the second rendering repeats every parser ID.
    let plain = renderProseHtml(doc.excerpt, newProsePageScope("excerpt_"), content)
    check ids(plain) == @["background", "fnref-1", "fn-1"]
    # One prefix for two documents of one page would repeat an ID: refused.
    expect ValueError:
      discard renderProseHtml(other.excerpt, excerpts, anchorPrefix = "excerpt.a_")
    # The prefix lasts one call: the same scope renders unprefixed after it.
    check ids(renderProseHtml(parseMarkdownDoc("## Later"), excerpts)) == @["later"]

  test "a scope can reserve what other scopes used, for a rendering that avoids them all":
    # A layout may print any post's excerpt beside any post's content.
    # Post A has two tables under "Results"; post B, whose excerpt is all
    # of it, has one.
    let a = parseMarkdownDoc("## Results\n\n| A |\n| - |\n| 1 |\n\n| B |\n| - |\n| 2 |")
    let b = parseMarkdownDoc("## Results\n\n| C |\n| - |\n| 3 |")
    let contentA = newProsePageScope()
    let contentB = newProsePageScope()
    let pageA = renderProseHtml(a, contentA)
    discard renderProseHtml(b, contentB)
    check "aria-label=\"Table: Results\"" in pageA
    check "aria-label=\"Table: Results (2)\"" in pageA
    # Avoiding only its own post's content, B's excerpt takes a name that
    # post A's page already has: the gap `reserve` closes.
    let ownOnly = renderProseHtml(b, newProsePageScope("excerpt_"), contentB, anchorPrefix = "excerpt.b_")
    check "aria-label=\"Table: Results (2)\"" in ownOnly
    let contents = newProsePageScope()
    contents.reserve(contentA)
    contents.reserve(contentB)
    let excerpts = newProsePageScope("excerpt_")
    let excerptB = renderProseHtml(b, excerpts, contents, anchorPrefix = "excerpt.b_")
    check "aria-label=\"Table: Results (3)\"" in excerptB
    # Avoiding does not write back: the excerpt's "(3)" is not in
    # `contents`, so another rendering avoiding it gets "(3)" again.
    check "aria-label=\"Table: Results (3)\"" in renderProseHtml(b, newProsePageScope(), contents)
    # Reserving copies: the reserved scopes are unchanged.
    check "aria-label=\"Table: Results (2)\"" in renderProseHtml(b, newProsePageScope(), contentB)

  test "a table before the document's first heading can take the page's heading":
    # A listing shows each excerpt under its post's title.
    let doc = parseMarkdownDoc("| A |\n| - |\n| 1 |\n\n## Later\n\n| B |\n| - |\n| 2 |")
    let scope = newProsePageScope()
    let html = renderProseHtml(doc, scope, heading = "A post\n  title")
    check "aria-label=\"Table: A post title\"" in html
    check "aria-label=\"Table: Later\"" in html
    # The next document starts from its own page heading, or from none.
    check "aria-label=\"Table (2)\"" notin renderProseHtml(doc, scope)
    check "aria-label=\"Table\"" in renderProseHtml(doc, newProsePageScope(), newProsePageScope())

  test "long fences protect shorter fences and marker-like code":
    let doc = parseMarkdownDoc("````text\n```\n<!--more-->\n[^a]: code\n> quote\n````\n\nreal")
    check doc.blocks.len == 2
    check doc.blocks[0].code == "```\n<!--more-->\n[^a]: code\n> quote"
    check doc.excerpt.len == 1
    check spansText(doc.excerpt[0].spans) == "real"
    check doc.blocks[^1].kind != bkFootnotes

  test "excerpt uses the marker or first paragraph and ignores inline code":
    let doc = parseMarkdownDoc("## Intro\n\nFirst.\n\n<!--more-->\n\nSecond.")
    check doc.excerpt.len == 2
    check renderProseHtml(doc.excerpt) == "<h2 id=\"intro\">Intro</h2><p>First.</p>"
    check not renderProseHtml(doc).contains("more")
    check renderProseHtml(parseMarkdownDoc("Literal `<!--more-->` stays.").excerpt) == "<p>Literal <code>&lt;!--more--&gt;</code> stays.</p>"

  test "ToC and heading IDs share visible labels and collision-free document scope":
    let doc = parseMarkdownDoc("## A `word`\n\n> ### [A word](https://example.test)\n\n## A word\n\n## A word-2")
    check doc.headingTree[0].id == "a-word"
    check doc.headingTree[0].children[0].id == "a-word-2"
    check doc.headingTree[1].id == "a-word-3"
    check doc.headingTree[2].id == "a-word-2-2"
    check renderTocHtml(doc.headingTree) == "<ul><li><a href=\"#a-word\">A word</a><ul><li><a href=\"#a-word-2\">A word</a></li></ul></li><li><a href=\"#a-word-3\">A word</a></li><li><a href=\"#a-word-2-2\">A word-2</a></li></ul>"

  test "code-span whitespace survives paragraph line collection and quote prefixes":
    check parseMarkdownDoc("`a  \n  b`").blocks[0].spans[0].text == "a     b"
    check parseMarkdownDoc("> ```\n> a  \n> ```").blocks[0].quoteBlocks[0].code == "a  "

  test "escaped markers malformed strikes and angle autolinks stay distinct":
    check renderProseHtml(parseMarkdownDoc("\\~~plain~~ ~~~literal~~~ ~~ spaced ~~")) ==
      "<p>~~plain~~ ~~~literal~~~ ~~ spaced ~~</p>"
    check renderProseHtml(parseMarkdownDoc("<HTTPS://example.test> <a@localhost>")) ==
      "<p><a href=\"HTTPS://example.test\">HTTPS://example.test</a> <a href=\"mailto:a@localhost\">a@localhost</a></p>"

  test "fence metadata ignores braces inside titles and malformed highlight ranges":
    let b = parseMarkdownBlocks("```text title=\"A {2}\" {0,-1,2-1,999999999999999999999,1} diff\n+one\n```")[0]
    check b.fenceAttrs.title == "A {2}"
    check b.fenceAttrs.highlightLines == @[1]
    check b.code == "+one"
    check parseMarkdownBlocks("~~~text\nliteral ```\n~~~")[0].code == "literal ```"

  test "endnote IDs avoid headings and excerpt notes have no dangling backlinks":
    let doc = parseMarkdownDoc("# fn-1\n\n> Earlier[^a].\n\nSummary[^b].\n\nLater[^b].\n\n[^a]: A\n[^b]: B")
    check doc.blocks[^1].footnotes[0].id == "fn-1-2"
    check doc.excerpt[^1].footnotes.len == 1
    check doc.excerpt[^1].footnotes[0].number == 2
    check doc.excerpt[^1].footnotes[0].referenceIds == @["fnref-2"]
    let html = renderProseHtml(doc.excerpt)
    check html.contains("<li id=\"fn-2\" value=\"2\">")
    check not html.contains("fnref-2-2")

  test "code and links suppress footnote and strike syntax":
    let doc = parseMarkdownDoc("`[^a] ~~x~~ <!--more-->` [^unknown]\n\n[^a]: unused")
    check doc.blocks.len == 1
    check doc.blocks[0].spans[0].kind == ikCode
    check renderProseHtml(doc) == "<p><code>[^a] ~~x~~ &lt;!--more--&gt;</code> [^unknown]</p>"
    check parseMarkdownBlocks("before\n<!--more-->\nafter").len == 3

  test "literal heading punctuation preserves old slugs and visible ToC labels":
    let doc = parseMarkdownDoc("## foo_bar\n\n## a*b\n\n## \\*\\*literal\\*\\*\n\n## **strong** and *em*")
    check doc.blocks[0].headingId == "foo-bar"
    check doc.blocks[1].headingId == "a-b"
    check doc.blocks[2].headingId == "literal"
    check doc.blocks[3].headingId == "strong-and-em"
    check doc.headingTree[0].text == "foo_bar"
    check doc.headingTree[1].text == "a*b"
    check doc.headingTree[2].text == "**literal**"
    check doc.headingTree[3].text == "strong and em"
    check renderTocHtml(doc.headingTree) ==
      "<ul><li><a href=\"#foo-bar\">foo_bar</a></li><li><a href=\"#a-b\">a*b</a></li>" &
      "<li><a href=\"#literal\">**literal**</a></li><li><a href=\"#strong-and-em\">strong and em</a></li></ul>"
    check "<h2 id=\"strong-and-em\"><strong>strong</strong> and <em>em</em></h2>" in renderProseHtml(doc)

  test "heading HTML retains document link symbol and footnote resolution":
    let doc = parseMarkdownDoc("## [Guide](guide.md) [[sym:Thing]][^note]\n\n[^note]: detail", "posts/article.md",
      resolveSymbol = proc(sym: string): string = "/api#" & sym)
    check doc.blocks[0].headingSpans[0].href == "/posts/guide"
    check doc.blocks[0].headingSpans[2].href == "/api#Thing"
    check doc.blocks[0].headingSpans[3].footnoteNumber == 1
    check doc.headingTree[0].text == "Guide Thing"
    check renderProseHtml(doc).startsWith("<h2 id=\"guide-thing\"><a href=\"/posts/guide\">Guide</a> <a href=\"/api#Thing\"><code>Thing</code></a><sup id=\"fnref-1\"><a href=\"#fn-1\" role=\"doc-noteref\">1</a></sup></h2>")

  test "backticks bind more tightly than link brackets":
    check renderProseHtml(parseMarkdownDoc("[not a `link](/foo`)")) ==
      "<p>[not a <code>link](/foo</code>)</p>"
    check parseInlineSpans("`foo\\`bar`") == @[
      InlineSpan(kind: ikCode, text: "foo\\"), InlineSpan(kind: ikText, text: "bar`")]
    check parseMarkdownBlocks("```diff\n+added\n```")[0].lang == "diff"

  test "strike ignores delimiters inside complete links images and opaque spans":
    check renderProseHtml(parseMarkdownDoc("~~one [link](https://example.test/~~) two~~")) ==
      "<p><del>one <a href=\"https://example.test/~~\">link</a> two</del></p>"
    check renderProseHtml(parseMarkdownDoc("~~one [link](https://example.test \"a ~~ title\") two~~")) ==
      "<p><del>one <a href=\"https://example.test\" title=\"a ~~ title\">link</a> two</del></p>"
    check renderProseHtml(parseMarkdownDoc("~~one ![alt](https://example.test/~~.png \"a ~~ title\") two~~")) ==
      "<p><del>one <img src=\"https://example.test/~~.png\" alt=\"alt\" title=\"a ~~ title\"> two</del></p>"
    check renderProseHtml(parseMarkdownDoc("~~one `a~~b` two~~")) ==
      "<p><del>one <code>a~~b</code> two</del></p>"
    check renderProseHtml(parseMarkdownDoc("~~one <https://example.test/~~> two~~")) ==
      "<p><del>one <a href=\"https://example.test/~~\">https://example.test/~~</a> two</del></p>"
    check renderProseHtml(parseMarkdownDoc("~~one [[sym:A~~B]] two~~")) ==
      "<p><del>one <code>A~~B</code> two</del></p>"
    check renderProseHtml(parseMarkdownDoc("~~https://example.test~~")) ==
      "<p><del><a href=\"https://example.test\">https://example.test</a></del></p>"
    check renderProseHtml(parseMarkdownDoc("~~one https://example.test/a~~b two~~")) ==
      "<p><del>one <a href=\"https://example.test/a~~b\">https://example.test/a~~b</a> two</del></p>"

  test "incomplete link or image syntax cannot hide an outer strike closer":
    check renderProseHtml(parseMarkdownDoc("~~one [link](broken~~ after")) ==
      "<p><del>one [link](broken</del> after</p>"
    check renderProseHtml(parseMarkdownDoc("~~one ![alt](broken \"title~~ after")) ==
      "<p><del>one ![alt](broken \"title</del> after</p>"

  test "unresolved heading notes keep literal anchors and defined notes stay annotations":
    let doc = parseMarkdownDoc("## Missing[^none]\n\n## Missing[^none]\n\n## Defined[^known]\n\n[^known]: detail")
    check doc.blocks[0].headingId == "missing-none"
    check doc.blocks[1].headingId == "missing-none-2"
    check doc.headingTree[0].text == "Missing[^none]"
    check doc.blocks[2].headingId == "defined"
    check doc.headingTree[2].text == "Defined"
    check renderProseHtml(doc).contains("<h2 id=\"missing-none\">Missing[^none]</h2>")
    check renderTocHtml(doc.headingTree).contains("href=\"#missing-none\">Missing[^none]</a>")
    let unused = parseMarkdownDoc("[^unused]: ## Topic\n\n## Topic")
    check unused.blocks[0].headingId == "topic"
    check parseMarkdownBlocks("## Missing[^none]", footnotes = false)[0].headingId == "missing-none"

  test "resolved heading note IDs remain unique across nested headings and notes":
    let doc = parseMarkdownDoc("# fn-1\n\n> ## fnref-1\n\n## Missing[^none]\n\n## Defined[^a]\n\n[^a]: ### fn-1\n\n    Again[^a].")
    check doc.blocks[0].headingId == "fn-1"
    check doc.blocks[1].quoteBlocks[0].headingId == "fnref-1"
    check doc.blocks[2].headingId == "missing-none"
    check doc.blocks[3].headingId == "defined"
    let note = doc.blocks[^1].footnotes[0]
    check note.blocks[0].headingId == "fn-1-2"
    check note.id == "fn-1-3"
    check note.referenceIds == @["fnref-1-2", "fnref-1-3"]
    let html = renderProseHtml(doc)
    for id in ["fn-1", "fnref-1", "missing-none", "defined", "fn-1-2", "fn-1-3", "fnref-1-2", "fnref-1-3"]:
      check html.count("id=\"" & id & "\"") == 1

  test "link origins and authored label sources survive the AST boundary":
    let explicit = parseInlineSpans("[mailto:literal \\*stars\\*](https://example.test)")[0]
    check explicit.linkOrigin == loExplicit
    check explicit.labelSource == "mailto:literal \\*stars\\*"
    check explicit.text == "mailto:literal *stars*"
    let angle = parseInlineSpans("<mailto:user@example.test>")[0]
    check angle.linkOrigin == loAngleAutolink
    check angle.text == "mailto:user@example.test"
    check angle.labelSource == ""
    check parseInlineSpans("https://example.test")[0].linkOrigin == loBareAutolink

suite "image alt text and decorative images":
  test "{decorative} after an image marks it and renders alt=\"\"; elsewhere it stays text":
    let spans = parseInlineSpans("![](rule.png){decorative} and {decorative}")
    check spans.len == 2
    check spans[0].kind == ikImage and spans[0].decorative and spans[0].text == ""
    check spans[1] == InlineSpan(kind: ikText, text: " and {decorative}")
    check renderProseHtml(parseMarkdownDoc("![](rule.png){decorative}")) ==
      "<p><img src=\"/rule.png\" alt=\"\"></p>"
    # Negative control: without the marker the image is not decorative.
    let plain = parseInlineSpans("![](rule.png)")
    check plain.len == 1 and not plain[0].decorative
    # A link is never decorative; the marker after it is text.
    let link = parseInlineSpans("[x](y){decorative}")
    check link[0].kind == ikLink and not link[0].decorative
    check link[1].text == "{decorative}"
    # A decorative image renders alt="" whatever its brackets hold.
    check renderProseHtml(parseMarkdownDoc("![words](a.png){decorative}")) ==
      "<p><img src=\"/a.png\" alt=\"\"></p>"

  test "a decorative image can be a figure, and keeps its marker in the tree renderer's alt":
    let doc = parseMarkdownDoc("![](plot.png){decorative}\n*A caption*")
    check doc.blocks[0].kind == bkFigure
    check doc.blocks[0].figureImage.decorative
    check renderProseHtml(doc) ==
      "<figure><img src=\"/plot.png\" alt=\"\"><figcaption>A caption</figcaption></figure>"

  test "image spans carry their source line, offset by firstLine":
    let body = "Intro.\n\n![One](a.png)\n\n- item ![Two](b.png)\n\n> ![Three](c.png)\n\n" &
      ":::figure\n![Four](d.png)\nCaption\n:::\n\n![Five](e.png)\n*Caption*\n\n" &
      "Text ~~![Six](f.png)~~ end.\n\nNote[^n].\n\n[^n]: ![Seven](g.png)\n"
    let doc = parseMarkdownDoc(body, firstLine = 10)
    var found: seq[string]
    for image in proseImages(doc.blocks): found.add image.text & "@" & $image.line
    check found == @["One@12", "Two@14", "Three@16", "Four@19", "Five@23", "Six@26", "Seven@30"]

  test "proseImages finds images in every prose block, in document order":
    let doc = parseMarkdownDoc("# Title ![h](h.png)\n\n:::note\n![n](n.png)\n:::\n\nlast ![](z.png)")
    var found: seq[string]
    for image in proseImages(doc.blocks): found.add image.href
    check found == @["/h.png", "/n.png", "/z.png"]

suite "prose block rendering and scopes":
  test "ordered lists, admonition paragraphs and one-letter fence languages":
    check renderProseHtml(parseMarkdownDoc("1. a\n2. b")) == "<ol><li>a</li><li>b</li></ol>"
    check renderProseHtml(parseMarkdownDoc(":::note\nA\n\nB\n:::")) == "<aside><p>A</p><p>B</p></aside>"
    check renderProseHtml(parseMarkdownDoc("```c\nint x;\n```")) ==
      "<pre tabindex=\"0\"><code class=\"language-c\"><span class=\"tok-keyword\">int</span> x;</code></pre>"

  test "a caption with no text of its own is still rendered":
    let html = renderProseHtml(parseMarkdownDoc("Table: ![](x.png)\n\n| A |\n| - |\n| 1 |",
      tableCaptions = true))
    check "<caption><img src=\"/x.png\" alt=\"\"></caption>" in html
    check "aria-label=\"Table\"" in html

  test "a generated ID is not one an avoided scope used, directly or reserved":
    let content = newProsePageScope()
    check "id=\"table_caption-1\"" in renderProseHtml(
      parseMarkdownDoc("| A |\n| - |\n| 1 |\n\nTable: Totals", tableCaptions = true), content)
    let other = parseMarkdownDoc("| B |\n| - |\n| 2 |\n\nTable: Other", tableCaptions = true)
    # Both scopes generate unprefixed IDs: only the avoided one keeps them apart.
    let direct = renderProseHtml(other, newProsePageScope(), content)
    check "id=\"table_caption-2\"" in direct
    check "table_caption-1" notin direct
    let contents = newProsePageScope()
    contents.reserve(content)
    let reserved = renderProseHtml(other, newProsePageScope(), contents)
    check "id=\"table_caption-2\"" in reserved
    check "table_caption-1" notin reserved

  test "an anchor prefix already used in an avoided scope, directly or reserved, is refused":
    let doc = parseMarkdownDoc("## Setup\n\nText.")
    let content = newProsePageScope()
    discard renderProseHtml(doc, content, anchorPrefix = "p_")
    expect ValueError:
      discard renderProseHtml(doc, newProsePageScope(), content, anchorPrefix = "p_")
    let contents = newProsePageScope()
    contents.reserve(content)
    expect ValueError:
      discard renderProseHtml(doc, newProsePageScope(), contents, anchorPrefix = "p_")
    # Another prefix is fine.
    check "id=\"q_setup\"" in renderProseHtml(doc, newProsePageScope(), contents, anchorPrefix = "q_")

suite "CommonMark 0.31.2 prose subset":
  test "inline emphasis and strong emphasis follow CommonMark delimiter-run rules":
    check renderProseHtml(parseMarkdownDoc("*italic* and _also italic_ and **bold** and __also bold__")) ==
      "<p><em>italic</em> and <em>also italic</em> and <strong>bold</strong> and <strong>also bold</strong></p>"
    check renderProseHtml(parseMarkdownDoc("***bold italic*** and ___both___")) ==
      "<p><em><strong>bold italic</strong></em> and <em><strong>both</strong></em></p>"
    check renderProseHtml(parseMarkdownDoc("**bold *and italic* text** and *italic **and bold** text*")) ==
      "<p><strong>bold <em>and italic</em> text</strong> and <em>italic <strong>and bold</strong> text</em></p>"
    check renderProseHtml(parseMarkdownDoc("**bold and *italic*** and foo*bar*baz and (_paren_) and _\"quoted\"_")) ==
      "<p><strong>bold and <em>italic</em></strong> and foo<em>bar</em>baz and (<em>paren</em>) and <em>\"quoted\"</em></p>"
    # Cross-span emphasis over code, links, footnotes, and emphasis inside link labels.
    check renderProseHtml(parseMarkdownDoc("**see `code` and [link](https://example.test)** and [*em* link](https://example.test)")) ==
      "<p><strong>see <code>code</code> and <a href=\"https://example.test\">link</a></strong> and <a href=\"https://example.test\"><em>em</em> link</a></p>"
    let withNote = parseMarkdownDoc("**important[^n]**\n\n[^n]: *detail*")
    check renderProseHtml(withNote).startsWith(
      "<p><strong>important<sup id=\"fnref-1\"><a href=\"#fn-1\" role=\"doc-noteref\">1</a></sup></strong></p>")
    check "<p><em>detail</em></p>" in renderProseHtml(withNote)

  test "unmatched delimiters, intraword underscores, rule-of-3, escapes, and code stay literal":
    check renderProseHtml(parseMarkdownDoc("foo_bar_baz and foo_bar_ and _foo_bar and a__b__c")) ==
      "<p>foo_bar_baz and foo_bar_ and _foo_bar and a__b__c</p>"
    check renderProseHtml(parseMarkdownDoc("2 * 3 * 4 and *not closed and **also open and a_\"foo\"_")) ==
      "<p>2 * 3 * 4 and *not closed and **also open and a_\"foo\"_</p>"
    check renderProseHtml(parseMarkdownDoc("foo**bar*baz and \\*escaped\\* and \\_also\\_ and `*code* __bold__`")) ==
      "<p>foo**bar*baz and *escaped* and _also_ and <code>*code* __bold__</code></p>"

  test "nested bullet and ordered lists preserve indentation, task labels, and tight/loose handling":
    let nested = parseMarkdownDoc(
      "- Outer 1\n" &
      "  - Inner A\n" &
      "  - Inner B\n" &
      "    1. Deep 1\n" &
      "    2. Deep 2\n" &
      "- Outer 2")
    check renderProseHtml(nested) ==
      "<ul><li>Outer 1<ul><li>Inner A</li><li>Inner B<ol><li>Deep 1</li><li>Deep 2</li></ol></li></ul></li><li>Outer 2</li></ul>"
    let orderedNested = parseMarkdownDoc(
      "3. Third\n" &
      "   + Plus child\n" &
      "4. Fourth")
    check renderProseHtml(orderedNested) ==
      "<ol start=\"3\"><li>Third<ul><li>Plus child</li></ul></li><li>Fourth</li></ol>"
    # Nested task lists keep accessible <label> wrapping each checkbox's own text.
    let nestedTasks = parseMarkdownDoc(
      "- [x] Parent task\n" &
      "  - [ ] Child todo\n" &
      "  - [x] Child *done*\n" &
      "- [ ] Sibling")
    check renderProseHtml(nestedTasks) ==
      "<ul><li><label><input type=\"checkbox\" disabled checked> Parent task</label>" &
      "<ul><li><label><input type=\"checkbox\" disabled> Child todo</label></li>" &
      "<li><label><input type=\"checkbox\" disabled checked> Child <em>done</em></label></li></ul></li>" &
      "<li><label><input type=\"checkbox\" disabled> Sibling</label></li></ul>"
    # Loose lists wrap item paragraphs in <p>.
    let loose = parseMarkdownDoc("- First\n\n- Second\n\n  Continuation")
    check renderProseHtml(loose) ==
      "<ul><li><p>First</p></li><li><p>Second</p><p>Continuation</p></li></ul>"
    # Images and footnotes inside nested lists remain discoverable.
    let nestedAssets = parseMarkdownDoc("- Top\n  - See ![pic](a.png) and note[^n]\n\n[^n]: Body", firstLine = 10)
    check proseImages(nestedAssets.blocks).len == 1
    check proseImages(nestedAssets.blocks)[0].line == 11
    check "<sup id=\"fnref-1\">" in renderProseHtml(nestedAssets)

  test "reference-style links resolve full, collapsed, and shortcut forms and omit definitions":
    let doc = parseMarkdownDoc(
      "Read [the *guide*][Guide Ref], [Collapsed][], and [Shortcut].\n" &
      "Also [angle][Angle] and [paren][Paren] and [relative][Rel].\n\n" &
      "[guide   ref]: https://example.test/guide \"Guide Title\"\n" &
      "[guide ref]: https://example.test/ignored \"Duplicate\"\n" &
      "[collapsed]: https://example.test/col 'Single Title'\n" &
      "[shortcut]: https://example.test/short\n" &
      "[angle]: <https://example.test/a b> \"Spaced\"\n" &
      "[paren]: https://example.test/paren\n" &
      "  (Next Line Title)\n" &
      "[rel]: ./other.md\n",
      sourceRelPath = "posts/entry.md")
    check doc.blocks.len == 1
    check renderProseHtml(doc) ==
      "<p>Read <a href=\"https://example.test/guide\" title=\"Guide Title\">the <em>guide</em></a>, " &
      "<a href=\"https://example.test/col\" title=\"Single Title\">Collapsed</a>, and " &
      "<a href=\"https://example.test/short\">Shortcut</a>. " &
      "Also <a href=\"https://example.test/a b\" title=\"Spaced\">angle</a> and " &
      "<a href=\"https://example.test/paren\" title=\"Next Line Title\">paren</a> and " &
      "<a href=\"/posts/other\">relative</a>.</p>"
    # Negative controls: undefined references stay literal, full-ref failure does not
    # fall back to shortcut, definitions cannot interrupt paragraphs, and fences stay code.
    let neg = parseMarkdownDoc(
      "Keep [unknown][missing], [nope][], [defined][missing], and [bare].\n\n" &
      "Paragraph\n[notdef]: https://example.test/no\n\n" &
      "```\n[fenced]: https://example.test/fenced\n```\n\n" &
      "[defined]: https://example.test/ok")
    let negHtml = renderProseHtml(neg)
    check "<p>Keep [unknown][missing], [nope][], [defined][missing], and [bare].</p>" in negHtml
    check "<p>Paragraph [notdef]: <a href=\"https://example.test/no\">https://example.test/no</a></p>" in negHtml
    check "[fenced]: https://example.test/fenced" in negHtml

  test "thematic breaks render <hr> and stay distinct from setext headings and indented lines":
    let doc = parseMarkdownDoc(
      "Main Title\n===\n\n" &
      "Sub Heading\n---\n\n" &
      "Before\n\n---\n\n***\n\n___\n\n   - - -\n\nAfter\n***\n\n    ---\n\n" &
      "```\n---\n```")
    check renderProseHtml(doc) ==
      "<h1 id=\"main-title\">Main Title</h1>" &
      "<h2 id=\"sub-heading\">Sub Heading</h2>" &
      "<p>Before</p><hr><hr><hr><hr>" &
      "<p>After</p><hr>" &
      "<p>---</p>" &
      "<pre tabindex=\"0\"><code>---</code></pre>"
    # A thematic break directly under an image is <hr>, not an italic figure caption.
    check renderProseHtml(parseMarkdownDoc("![alt](a.png)\n* * *")) ==
      "<p><img src=\"/a.png\" alt=\"alt\"></p><hr>"

  test "raw HTML tags stay strictly escaped by default":
    let doc = parseMarkdownDoc(
      "<script>alert(1)</script>\n\n" &
      "Inline <div onclick=\"alert(1)\">hi</div> and <img src=x onerror=alert(1)> and <b>bold</b>.")
    check renderProseHtml(doc) ==
      "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>" &
      "<p>Inline &lt;div onclick=\"alert(1)\"&gt;hi&lt;/div&gt; and " &
      "&lt;img src=x onerror=alert(1)&gt; and &lt;b&gt;bold&lt;/b&gt;.</p>"

  test "review edge cases: wide list padding, non-text flanking, empty tasks, footnote-off, shortcut fallback":
    # >4 columns after a list marker must not recurse infinitely.
    check renderProseHtml(parseMarkdownDoc("-     wide\n-\t\ttabbed")) ==
      "<ul><li>wide</li><li>tabbed</li></ul>"
    # Emphasis flanking adjacent to inline code / links follows CommonMark punctuation rules.
    check renderProseHtml(parseMarkdownDoc("`code`_foo_ and _bar_`code` and [a](https://example.test)_baz_")) ==
      "<p><code>code</code><em>foo</em> and <em>bar</em><code>code</code> and <a href=\"https://example.test\">a</a><em>baz</em></p>"
    check renderProseHtml(parseMarkdownDoc("a*`code`* and *`code`*")) ==
      "<p>a*<code>code</code>* and <em><code>code</code></em></p>"
    # Empty task items still emit their labelled checkbox.
    check renderProseHtml(parseMarkdownDoc("- [x]\n- [ ] next")) ==
      "<ul><li><label><input type=\"checkbox\" disabled checked></label></li>" &
      "<li><label><input type=\"checkbox\" disabled> next</label></li></ul>"
    # footnotes = false keeps [^label]: definitions literal rather than dropping them as link defs.
    let noFoot = parseMarkdownBlocks("[^n]: https://example.test\n\nSee [^n].", footnotes = false)
    check noFoot.len == 2
    check noFoot[0].kind == bkParagraph
    # Failed explicit link falls back to shortcut reference; definitions inside component bodies are ignored.
    let refEdge = parseMarkdownDoc(
      "[defined](not a valid url) and [inside]\n\n" &
      "<Note>\n[inside]: https://example.test/no\n</Note>\n\n" &
      "[defined]: https://example.test/ok")
    check refEdge.blocks.len == 2
    check refEdge.blocks[1].kind == bkComponent
    check proseSpansHtml(refEdge.blocks[0].spans) ==
      "<a href=\"https://example.test/ok\">defined</a>(not a valid url) and [inside]"
