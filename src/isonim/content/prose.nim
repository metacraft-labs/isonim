## Semantic HTML for the shared Markdown prose dialect. No theme, filesystem,
## scripts or inline styles. Consumers keep their existing block presentation
## by supplying callbacks to the extension renderer (quotes/figures/endnotes).
import ../core/large_text
import std/[sets, strutils]
from std/unicode import nil
import ./markdown
import ./highlight
import ../ssr/escape

const
  tableScrollClass* = "table-scroll"
    ## Class of the element wrapping every rendered table. A stylesheet gives
    ## it `overflow-x: auto` so a wide table scrolls inside its own box.
  tableRegionLabel* = "Table"
    ## The word every generated table-region name starts with: the name of
    ## an uncaptioned table with no heading before it, and the prefix of
    ## the heading-derived name (`Table: <heading>`).
  tableCaptionIdBase* = "table_caption-"
    ## The generated `id` of a `<caption>` is this base and an ordinal.
    ## Heading anchors are `[a-z0-9-]` slugs and endnote IDs are `fn-…`, so
    ## the underscore keeps the two namespaces apart.
  formulaScrollClass* = "math-scroll"
    ## Class of the element wrapping every display formula. A stylesheet
    ## gives it `overflow-x: auto`, so a formula wider than the column
    ## scrolls inside it instead of widening the page.
  formulaLabel* = "Formula"
    ## The accessible name of that wrapper.

# Wide content scrolls inside its own box rather than widening the page, so
# every box that can scroll must be reachable from the keyboard: WCAG 2.2
# SC 2.1.1 (https://www.w3.org/TR/WCAG22/#keyboard), checked by axe-core's
# `scrollable-region-focusable` rule
# (https://dequeuniversity.com/rules/axe/4.10/scrollable-region-focusable).
# Not every browser makes a scroller focusable by itself, and without script
# the renderer cannot know which blocks will overflow, so every code block
# and every table wrapper carries `tabindex="0"`, as Hugo and Shiki do for
# code. The table wrapper is a named region, so a screen reader announces
# what received focus (the pattern in
# https://adrianroselli.com/2020/11/under-engineered-responsive-tables.html).
#
# A region landmark needs a name, and a page that repeats a landmark role
# needs a different name for each one (WAI-ARIA Authoring Practices,
# https://www.w3.org/WAI/ARIA/apg/practices/landmark-regions/; axe-core's
# `landmark-unique` rule, which compares names case-insensitively). A
# captioned table names its region from the visible caption with
# `aria-labelledby`, as in the pattern above. A table without a caption is
# named with `aria-label` after the nearest heading before it, since its
# region does not begin with that heading (the APG reserves
# `aria-labelledby` for that case). A name already used in the same
# `ProsePageScope` gets an ordinal, `(2)`, `(3)`, ….
#
# MathML Core lays a display formula out on one line and does not break or
# shrink it (https://www.w3.org/TR/mathml-core/), so one wider than the column
# scrolls in a focusable wrapper, as a wide table does, and for the same
# reason (WCAG 2.2 SC 2.1.1). The wrapper is a named `group`, not a
# `region`: a region is a landmark, for content "sufficiently important
# that users will likely want to be able to navigate to the section easily
# and to have it listed in a summary of the page", while a group is "not
# intended to be included in a page summary or table of contents"
# (WAI-ARIA 1.2, https://www.w3.org/TR/wai-aria-1.2/#region and #group).
# A post of many formulas would otherwise fill the landmark list, and the
# names of groups need not differ. It is a `span`, because a display
# formula may stand inside a paragraph (`$$x$$` in running text).
const
  codeBlockOpen = "<pre tabindex=\"0\">"
  formulaScrollOpen = "<span class=\"" & formulaScrollClass &
    "\" role=\"group\" tabindex=\"0\" aria-label=\"" & formulaLabel & "\">"
  tableScrollOpen = "<div class=\"" & tableScrollClass &
    "\" role=\"region\" tabindex=\"0\""

type
  ProsePageScope* = ref object
    ## The IDs and table-region names already used on one output page.
    ## Every rendering that ends up on the same page must share one scope:
    ## a listing that joins several excerpts renders them all through it,
    ## and then no two regions share a name and no generated `id` repeats
    ## one that is already on the page. Pass a fresh scope (the
    ## single-argument `renderProseHtml`) for a document that is a page of
    ## its own.
    idPrefix: string
    ids: HashSet[string]
    names: HashSet[string]       ## Case-folded (`nameKey`), as axe compares them.
    nextCaption: int
    heading: string              ## Visible text of the last heading rendered.
    avoid: ProsePageScope        ## Also counted as used, during one call.
    anchorPrefix: string         ## Put before the parser's IDs, during one call.

proc newProsePageScope*(idPrefix = ""): ProsePageScope =
  ## A scope with nothing used yet. `idPrefix` is put in front of every ID
  ## the renderer generates through it, so two scopes whose output may meet
  ## on one page (each post's content, and a scope shared by all excerpts)
  ## cannot generate the same ID.
  ProsePageScope(idPrefix: idPrefix, ids: initHashSet[string](),
    names: initHashSet[string]())

proc reserve*(scope, other: ProsePageScope) =
  ## Count every ID and table-region name `other` has used as used in
  ## `scope` too. This builds one scope a rendering can `avoid` from several
  ## pages: a post's excerpt that a layout may print beside any post's
  ## content avoids a scope that reserves every content scope.
  for id in other.ids: scope.ids.incl id
  for name in other.names: scope.names.incl name

proc addParserId(found: var seq[string]; id: string) =
  if id.len > 0 and id notin found: found.add id

proc spanIds(list: seq[InlineSpan]; found: var seq[string]) =
  for span in list:
    found.addParserId span.referenceId
    spanIds(span.children, found)

proc parserIds(blocks: seq[Block]; found: var seq[string]) =
  ## The IDs the parser assigned (headings, endnotes, references), each once,
  ## in document order. The parser makes them unique within the document.
  for blk in blocks:
    case blk.kind
    of bkHeading:
      found.addParserId blk.headingId
      spanIds(blk.headingSpans, found)
    of bkParagraph: spanIds(blk.spans, found)
    of bkList:
      if blk.itemBlocks.len > 0:
        for itemBlks in blk.itemBlocks: parserIds(itemBlks, found)
      else:
        for item in blk.items: spanIds(item, found)
    of bkTable:
      for header in blk.headerSpans: spanIds(header, found)
      for row in blk.cellSpans:
        for cell in row: spanIds(cell, found)
      spanIds(blk.tableCaption, found)
    of bkAdmonition:
      for paragraph in blk.bodyParagraphs: spanIds(paragraph, found)
    of bkBlockquote: parserIds(blk.quoteBlocks, found)
    of bkTabs:
      for tab in blk.tabs: parserIds(tab.blocks, found)
    of bkFigure: spanIds(blk.caption, found)
    of bkFootnotes:
      for note in blk.footnotes:
        found.addParserId note.id
        for reference in note.referenceIds: found.addParserId reference
        parserIds(note.blocks, found)
    else: discard

proc idUsed(scope: ProsePageScope; id: string): bool

proc reserveIds(scope: ProsePageScope; blocks: seq[Block]) =
  ## Record the IDs the parser assigned, as they will be written (with the
  ## call's anchor prefix), so a generated ID never repeats one, in this
  ## document or an earlier one. A prefixed ID that is already used means
  ## the caller gave two documents of one page the same prefix: that would
  ## repeat an ID and send a link to the wrong document, so it fails.
  var found: seq[string]
  parserIds(blocks, found)
  for id in found:
    let written = scope.anchorPrefix & id
    if scope.anchorPrefix.len > 0 and scope.idUsed(written):
      raise newException(ValueError, "the ID " & written &
        " is already used on this page; give each document its own anchorPrefix")
    scope.ids.incl written

proc nameKey(name: string): string =
  ## The form in which two names are compared. axe-core's `landmark-unique`
  ## lowers the accessible name with JavaScript's `toLowerCase`, which folds
  ## every letter, not only ASCII: "Ärger" and "ärger" are one name to it.
  unicode.toLower(name)

proc nameUsed(scope: ProsePageScope; name: string): bool =
  let key = nameKey(name)
  key in scope.names or (scope.avoid != nil and key in scope.avoid.names)

proc idUsed(scope: ProsePageScope; id: string): bool =
  id in scope.ids or (scope.avoid != nil and id in scope.avoid.ids)

proc uniqueName(scope: ProsePageScope; base: string): string =
  ## `base`, or `base (n)` with the smallest n >= 2 not used yet.
  result = base
  var n = 1
  while scope.nameUsed(result):
    inc n
    result = base & " (" & $n & ")"
  scope.names.incl nameKey(result)

proc captionId(scope: ProsePageScope): string =
  while true:
    inc scope.nextCaption
    result = scope.idPrefix & tableCaptionIdBase & $scope.nextCaption
    if not scope.idUsed(result): break
  scope.ids.incl result

proc plainText(spans: seq[InlineSpan]): string =
  ## Visible text with runs of whitespace collapsed: the accessible name a
  ## browser computes from the same content, near enough to compare.
  headingLabel(spans).splitWhitespace().joinLarge(" ")

proc titleAttribute*(title: string): string =
  if title.len > 0: " title=\"" & escapeAttr(title) & "\"" else: ""

type CodeLine* = object
  ## One-based, lossless line view over a single whole-block tokenization.
  number*: int
  tokens*: seq[Token]
  newline*: string

proc codeLines*(lang, code: string): seq[CodeLine] =
  ## Split *after* lexing so multiline comments and strings retain their kind.
  if code.len == 0: return @[]
  result = @[CodeLine(number: 1)]
  var previousCr = false
  for token in tokenize(lang, code):
    var start = 0
    for n, c in token.text:
      if c == '\n' and previousCr:
        # CR and LF can belong to different tokens (line-oriented lexers).
        # Keep the pair outside the span so HTML normalizes it only once.
        result[^2].newline.add '\n'
        start = n + 1
      elif c in {'\r', '\n'}:
        if n > start: result[^1].tokens.add Token(kind: token.kind, text: token.text[start ..< n])
        result[^1].newline = $c
        result.add CodeLine(number: result.len + 1)
        start = n + 1
      previousCr = c == '\r'
    if start < token.text.len:
      result[^1].tokens.add Token(kind: token.kind, text: token.text[start .. ^1])
  if result[^1].tokens.len == 0 and result[^1].newline.len == 0: result.setLen(result.len - 1)

proc codeLineClass*(attrs: FenceAttributes; number: int): string =
  result = "code-line"
  if number in attrs.highlightLines: result.add " code-line-highlight"
  if attrs.diff:
    for line in attrs.diffLines:
      if line.line == number:
        result.add (if line.kind == dlAdded: " code-line-added" else: " code-line-removed")

proc tokenHtml(token: Token): string =
  let text = escapeHtml(token.text)
  if token.kind == tkPlain: text
  else: "<span class=\"" & tokenClass(token.kind) & "\">" & text & "</span>"

proc codeContentHtml*(lang, code: string; attrs = FenceAttributes()): string =
  ## Token classes and optional line decorations, with no inline style/script.
  let decorated = attrs.highlightLines.len > 0 or attrs.diff
  # HTML normalizes CRLF before parsing tags. A lexer may place CR in a
  # comment and LF in plain text; never put markup between those bytes.
  # Keep the established whole-token markup for ordinary LF-only code.
  if not decorated and '\r' notin code:
    for token in tokenize(lang, code): result.addLarge tokenHtml(token)
  else:
    for line in codeLines(lang, code):
      if decorated: result.add "<span class=\"" & codeLineClass(attrs, line.number) & "\">"
      for token in line.tokens: result.addLarge tokenHtml(token)
      if decorated: result.add "</span>"
      result.add line.newline

proc codeTitleHtml*(title: string): string =
  if title.len > 0: "<div class=\"code-title\">" & escapeHtml(title) & "</div>" else: ""

proc appendCodeContent*[R, E](r: R; parent: E; lang, code: string;
                              attrs = FenceAttributes()) =
  ## Tree renderer counterpart; source only enters text nodes.
  proc appendTokens(target: E; tokens: seq[Token]) =
    for token in tokens:
      if token.kind == tkPlain: r.appendChild(target, r.createTextNode(token.text))
      else:
        let span = r.createElement("span")
        r.setAttribute(span, "class", tokenClass(token.kind))
        r.appendChild(span, r.createTextNode(token.text))
        r.appendChild(target, span)
  let decorated = attrs.highlightLines.len > 0 or attrs.diff
  if not decorated and '\r' notin code:
    appendTokens(parent, tokenize(lang, code))
  else:
    for line in codeLines(lang, code):
      if decorated:
        let span = r.createElement("span")
        r.setAttribute(span, "class", codeLineClass(attrs, line.number))
        appendTokens(span, line.tokens)
        r.appendChild(parent, span)
      else:
        appendTokens(parent, line.tokens)
      if line.newline.len > 0: r.appendChild(parent, r.createTextNode(line.newline))

proc imageAlt*(span: InlineSpan): string =
  ## The `alt` an image span is rendered with: empty for one marked
  ## `{decorative}`, whatever its brackets hold, else its alt text.
  if span.decorative: "" else: span.text

proc proseImages*(blocks: seq[Block]): seq[InlineSpan] =
  ## Every image span of the prose subset `renderProseHtml` renders, in
  ## document order: in headings, paragraphs, list items,
  ## table cells, admonitions, quotes, figures and footnotes, and inside
  ## struck-through text. A consumer checks them against its own alt-text
  ## policy with `InlineSpan.line` for the location.
  proc spans(list: seq[InlineSpan]; found: var seq[InlineSpan]) =
    for span in list:
      if span.kind == ikImage: found.add span
      spans(span.children, found)
  for blk in blocks:
    case blk.kind
    of bkHeading: spans(blk.headingSpans, result)
    of bkParagraph: spans(blk.spans, result)
    of bkList:
      if blk.itemBlocks.len > 0:
        for itemBlks in blk.itemBlocks: result.add proseImages(itemBlks)
      else:
        for item in blk.items: spans(item, result)
    of bkTable:
      for header in blk.headerSpans: spans(header, result)
      for row in blk.cellSpans:
        for cell in row: spans(cell, result)
      spans(blk.tableCaption, result)
    of bkAdmonition:
      for paragraph in blk.bodyParagraphs: spans(paragraph, result)
    of bkBlockquote: result.add proseImages(blk.quoteBlocks)
    of bkFigure:
      spans(@[blk.figureImage], result)
      spans(blk.caption, result)
    of bkFootnotes:
      for note in blk.footnotes: result.add proseImages(note.blocks)
    else: discard

proc footnoteBackLabel*(note: Footnote; occurrence: int): string =
  "Back to reference " & $note.number &
    (if occurrence == 0: "" else: " (" & $(occurrence + 1) & ")")

proc generatedHtml(fragment: ContentFragment; inLink: bool): string =
  ## A build-time fragment as the page shows it: a display formula in its
  ## focusable scroll wrapper, anything else (inline maths, a diagram) as is.
  ## Inside a link the formula stays unwrapped: HTML allows no descendant
  ## with a `tabindex` in an `<a>`
  ## (https://html.spec.whatwg.org/multipage/text-level-semantics.html#the-a-element),
  ## and the link is already the tab stop.
  if fragment.isDisplayMath and not inLink:
    formulaScrollOpen & fragmentHtml(fragment) & "</span>"
  else: fragmentHtml(fragment)

proc anchorHref(href, anchorPrefix: string): string =
  ## A link to an ID the parser assigned, as `spansHtml` writes it.
  if anchorPrefix.len > 0 and href.startsWith("#"): "#" & anchorPrefix & href[1 .. ^1]
  else: href

proc spansHtml(spans: seq[InlineSpan]; anchorPrefix: string; inLink = false): string =
  ## Escape every source-derived value, including destinations and titles.
  ## `anchorPrefix` goes before every endnote reference's ID and the link to
  ## its note (see `renderProseHtml`); authored links are written as given.
  ## `inLink`: the spans are a link's text.
  for span in spans:
    if not span.generated.isEmpty:
      result.addLarge generatedHtml(span.generated, inLink)
      continue
    case span.kind
    of ikText: result.addLarge escapeHtml(span.text)
    of ikCode: result.addLarge "<code>" & escapeHtml(span.text) & "</code>"
    of ikLink:
      result.addLarge "<a href=\"" & escapeAttr(span.href) & "\"" & titleAttribute(span.title) & ">" & (if span.children.len > 0: spansHtml(span.children, anchorPrefix, inLink = true) else: escapeHtml(span.text)) & "</a>"
    of ikImage:
      result.addLarge "<img src=\"" & escapeAttr(span.href) & "\" alt=\"" & escapeAttr(imageAlt(span)) & "\"" & titleAttribute(span.title) & ">"
    of ikSymRef:
      if span.href.len > 0: result.addLarge "<a href=\"" & escapeAttr(span.href) & "\">"
      result.addLarge "<code>" & escapeHtml(span.text) & "</code>"
      if span.href.len > 0: result.add "</a>"
    of ikStrike: result.addLarge "<del>" & spansHtml(span.children, anchorPrefix, inLink) & "</del>"
    of ikEm: result.addLarge "<em>" & spansHtml(span.children, anchorPrefix, inLink) & "</em>"
    of ikStrong: result.addLarge "<strong>" & spansHtml(span.children, anchorPrefix, inLink) & "</strong>"
    of ikFootnoteRef:
      if span.footnoteNumber == 0:
        result.addLarge escapeHtml("[^" & span.text & "]")
      else:
        result.addLarge "<sup id=\"" & escapeAttr(anchorPrefix & span.referenceId) & "\"><a href=\"" &
          escapeAttr(anchorHref(span.href, anchorPrefix)) & "\" role=\"doc-noteref\">" & $span.footnoteNumber & "</a></sup>"

proc proseSpansHtml*(spans: seq[InlineSpan]): string =
  ## Escape every source-derived value, including destinations and titles.
  spansHtml(spans, "")

proc extensionHtml(blk: Block;
    renderBlocks: proc(blocks: seq[Block]): string {.closure.};
    renderSpans: proc(spans: seq[InlineSpan]): string {.closure.};
    anchorPrefix: string): string =
  case blk.kind
  of bkBlockquote:
    result = "<blockquote>" & renderBlocks(blk.quoteBlocks) & "</blockquote>"
  of bkFigure:
    result = "<figure>" & proseSpansHtml(@[blk.figureImage]) & "<figcaption>" &
      renderSpans(blk.caption) & "</figcaption></figure>"
  of bkFootnotes:
    result = "<section class=\"footnotes\" role=\"doc-endnotes\"><ol>"
    for index, note in blk.footnotes:
      let value = if note.number == index + 1: "" else: " value=\"" & $note.number & "\""
      result.addLarge "<li id=\"" & escapeAttr(anchorPrefix & note.id) & "\"" & value & ">" & renderBlocks(note.blocks)
      for n, reference in note.referenceIds:
        if n > 0: result.add " "
        result.addLarge "<a href=\"#" & escapeAttr(anchorPrefix & reference) & "\" role=\"doc-backlink\" aria-label=\"" &
          escapeAttr(footnoteBackLabel(note, n)) & "\">↩</a>"
      result.add "</li>"
    result.add "</ol></section>"
  of bkExcerptBreak: result = ""
  of bkThematicBreak: result = "<hr>"
  else: raise newException(ValueError, "Not a prose extension: " & $blk.kind)

proc renderProseExtensionHtml*(blk: Block;
    renderBlocks: proc(blocks: seq[Block]): string {.closure.};
    renderSpans: proc(spans: seq[InlineSpan]): string {.closure.}): string =
  ## Callback seam: a quote's body uses the caller's normal heading, code and
  ## component rendering, without a second parser or a docs dependency here.
  extensionHtml(blk, renderBlocks, renderSpans, "")

proc tableOpen(blk: Block; scope: ProsePageScope): tuple[open, caption: string] =
  ## The region's start tag, named uniquely within `scope`, and the
  ## table's `<caption>` element ("" when it has none).
  let captionText = plainText(blk.tableCaption)
  if captionText.len > 0:
    let name = scope.uniqueName(captionText)
    if name == captionText:
      let id = scope.captionId()
      return (tableScrollOpen & " aria-labelledby=\"" & escapeAttr(id) & "\">",
        "<caption id=\"" & escapeAttr(id) & "\">" & spansHtml(blk.tableCaption, scope.anchorPrefix) & "</caption>")
    # The caption's text already names a region on this page: the caption
    # stays as written, and the region gets the numbered name.
    return (tableScrollOpen & " aria-label=\"" & escapeAttr(name) & "\">",
      "<caption>" & spansHtml(blk.tableCaption, scope.anchorPrefix) & "</caption>")
  let base = if scope.heading.len > 0: tableRegionLabel & ": " & scope.heading
             else: tableRegionLabel
  result.open = tableScrollOpen & " aria-label=\"" & escapeAttr(scope.uniqueName(base)) & "\">"
  if blk.tableCaption.len > 0:
    result.caption = "<caption>" & spansHtml(blk.tableCaption, scope.anchorPrefix) & "</caption>"

proc renderBlocks(blocks: seq[Block]; scope: ProsePageScope): string =
  for blk in blocks:
    case blk.kind
    of bkHeading:
      let tag = "h" & $blk.level
      result.addLarge "<" & tag & " id=\"" & escapeAttr(scope.anchorPrefix & blk.headingId) & "\">" &
        (if blk.headingSpans.len > 0: spansHtml(blk.headingSpans, scope.anchorPrefix)
         else: escapeHtml(blk.headingText)) & "</" & tag & ">"
      scope.heading =
        if blk.headingSpans.len > 0: plainText(blk.headingSpans)
        else: headingLabel(blk.headingText).splitWhitespace().joinLarge(" ")
    of bkParagraph: result.addLarge "<p>" & spansHtml(blk.spans, scope.anchorPrefix) & "</p>"
    of bkList:
      let tag = if blk.listKind == lkOrdered: "ol" else: "ul"
      let startAttr =
        if blk.listKind == lkOrdered and blk.hasListStart and blk.listStart != 1:
          " start=\"" & $blk.listStart & "\""
        else: ""
      result.add "<" & tag & startAttr & ">"
      if blk.itemBlocks.len > 0:
        for n, itemBlks in blk.itemBlocks:
          result.add "<li>"
          let task = if n < blk.tasks.len: blk.tasks[n] else: tsNone
          if itemBlks.len == 0 and task != tsNone:
            let checked = if task == tsChecked: " checked" else: ""
            result.add "<label><input type=\"checkbox\" disabled" & checked & "></label>"
          for idx, child in itemBlks:
            if idx == 0 and task != tsNone:
              let checked = if task == tsChecked: " checked" else: ""
              if child.kind == bkParagraph:
                if blk.loose:
                  result.addLarge "<p><label><input type=\"checkbox\" disabled" & checked & "> " &
                    spansHtml(child.spans, scope.anchorPrefix) & "</label></p>"
                else:
                  result.addLarge "<label><input type=\"checkbox\" disabled" & checked & "> " &
                    spansHtml(child.spans, scope.anchorPrefix) & "</label>"
              else:
                result.add "<label><input type=\"checkbox\" disabled" & checked & "></label>"
                result.addLarge renderBlocks(@[child], scope)
            elif not blk.loose and child.kind == bkParagraph:
              result.addLarge spansHtml(child.spans, scope.anchorPrefix)
            else:
              result.addLarge renderBlocks(@[child], scope)
          result.add "</li>"
      else:
        for n, item in blk.items:
          result.add "<li>"
          if n < blk.tasks.len and blk.tasks[n] != tsNone:
            # The item's text labels its checkbox: a <label> wrapping the
            # input gives it a programmatic accessible name (WCAG 2.2 SC 4.1.2,
            # https://www.w3.org/TR/WCAG22/#name-role-value; HTML label
            # element, https://html.spec.whatwg.org/multipage/forms.html#the-label-element).
            # Adjacent text alone does not name a control, disabled or not.
            result.add "<label><input type=\"checkbox\" disabled"
            if blk.tasks[n] == tsChecked: result.add " checked"
            result.addLarge "> " & spansHtml(item, scope.anchorPrefix) & "</label></li>"
          else:
            result.addLarge spansHtml(item, scope.anchorPrefix) & "</li>"
      result.add "</" & tag & ">"
    of bkCodeFence:
      if not blk.generated.isEmpty:
        result.addLarge generatedHtml(blk.generated, inLink = false)
        continue
      let language = if blk.lang.len > 0: " class=\"language-" & escapeAttr(blk.lang) & "\"" else: ""
      if blk.fenceAttrs.title.len > 0:
        result.addLarge "<div class=\"code-block\">" & codeTitleHtml(blk.fenceAttrs.title)
      result.addLarge codeBlockOpen & "<code" & language & ">" &
        codeContentHtml(blk.lang, blk.code, blk.fenceAttrs) & "</code></pre>"
      if blk.fenceAttrs.title.len > 0: result.add "</div>"
    of bkTable:
      let (open, caption) = tableOpen(blk, scope)
      result.addLarge open & "<table>" & caption & "<thead><tr>"
      for n, header in blk.headers:
        result.addLarge "<th>" & (if n < blk.headerSpans.len: spansHtml(blk.headerSpans[n], scope.anchorPrefix) else: escapeHtml(header)) & "</th>"
      result.add "</tr></thead><tbody>"
      for n, row in blk.rows:
        result.add "<tr>"
        for c, cell in row:
          result.addLarge "<td>" & (if n < blk.cellSpans.len and c < blk.cellSpans[n].len: spansHtml(blk.cellSpans[n][c], scope.anchorPrefix) else: escapeHtml(cell)) & "</td>"
        result.add "</tr>"
      result.add "</tbody></table></div>"
    of bkAdmonition:
      result.add "<aside>"
      for para in blk.bodyParagraphs: result.addLarge "<p>" & spansHtml(para, scope.anchorPrefix) & "</p>"
      result.add "</aside>"
    of bkBlockquote, bkFigure, bkFootnotes, bkExcerptBreak, bkThematicBreak:
      let nested = proc(children: seq[Block]): string = renderBlocks(children, scope)
      let spans = proc(list: seq[InlineSpan]): string = spansHtml(list, scope.anchorPrefix)
      result.addLarge extensionHtml(blk, nested, spans, scope.anchorPrefix)
    else: raise newException(ValueError, "A consumer renderer is required for " & $blk.kind)

proc renderProseHtml*(blocks: seq[Block]; scope: ProsePageScope;
    heading = ""; anchorPrefix = ""): string =
  ## Render the semantic prose subset as one document of a page whose IDs
  ## and table-region names `scope` tracks (see `ProsePageScope`).
  ## `heading` is the visible text of the page's heading just before the
  ## document, if the layout puts one there (a listing's post title above
  ## an excerpt): a table before the document's own first heading is named
  ## after it. Docs-specific components require the owning consumer
  ## renderer; unsupported kinds fail visibly, never vanish.
  ##
  ## `anchorPrefix` goes before every ID the parser assigned (heading
  ## anchors, endnotes `fn-…` and references `fnref-…`) and into the
  ## links between them, so the endnote references and back-links of this
  ## rendering lead to its own endnotes and references. Parser IDs are
  ## unique within one document only, so a page that shows a second
  ## rendering of a document (an excerpt beside its post's content), or
  ## several documents (the excerpts of a listing), gives each of them but
  ## one its own prefix, as markdown-it-footnote's `env.docId`
  ## (https://github.com/markdown-it/markdown-it-footnote) and Goldmark's
  ## `WithFootnoteIDPrefix` (https://github.com/yuin/goldmark) do for
  ## footnotes. Authored links (`[see](#setup)`) are written unchanged. A
  ## prefixed ID already used in `scope` (or in an `avoid` scope) raises
  ## `ValueError`: two documents were given the same prefix.
  scope.anchorPrefix = anchorPrefix
  try:
    scope.reserveIds(blocks)
    # A table is named after a heading of its own document, or of the page
    # just before it, never after one of an earlier document.
    scope.heading = heading.splitWhitespace().joinLarge(" ")
    result = renderBlocks(blocks, scope)
  finally: scope.anchorPrefix = ""

proc renderProseHtml*(blocks: seq[Block]; scope, avoid: ProsePageScope;
    heading = ""; anchorPrefix = ""): string =
  ## Like `renderProseHtml(blocks, scope, heading, anchorPrefix)`, but the
  ## names and IDs used in `avoid` count as used too, while what this call
  ## uses is recorded in `scope` only. For a document that may share a page
  ## with each of two groups: a post's excerpt sits beside the other
  ## excerpts on a listing (`scope`) and may also sit beside a post's
  ## content (`avoid`, which `reserve` can fill from several scopes).
  scope.avoid = avoid
  try: result = renderProseHtml(blocks, scope, heading, anchorPrefix)
  finally: scope.avoid = nil

proc renderProseHtml*(blocks: seq[Block]): string =
  ## Render a document that is a page of its own (a fresh scope).
  renderProseHtml(blocks, newProsePageScope())

proc renderProseHtml*(doc: MarkdownDoc; scope: ProsePageScope;
    heading = ""; anchorPrefix = ""): string =
  renderProseHtml(doc.blocks, scope, heading, anchorPrefix)

proc renderProseHtml*(doc: MarkdownDoc; scope, avoid: ProsePageScope;
    heading = ""; anchorPrefix = ""): string =
  renderProseHtml(doc.blocks, scope, avoid, heading, anchorPrefix)

proc renderProseHtml*(doc: MarkdownDoc): string = renderProseHtml(doc.blocks)

proc renderTocHtml*(headings: seq[HeadingNode]): string =
  ## The ToC uses the parser's IDs, never a second slug calculation.
  if headings.len == 0: return ""
  result = "<ul>"
  for heading in headings:
    result.addLarge "<li><a href=\"#" & escapeAttr(heading.id) & "\">" &
      escapeHtml(heading.text) & "</a>" & renderTocHtml(heading.children) & "</li>"
  result.add "</ul>"

proc renderProseExtension*[R, E](r: R; blk: Block;
    renderBlock: proc(blk: Block; index: int): E {.closure.};
    appendSpans: proc(parent: E; spans: seq[InlineSpan]) {.closure.}): E =
  ## Tree counterpart for browser and MockRenderer consumers. Source text is
  ## passed through text nodes and attributes, never raw HTML insertion.
  case blk.kind
  of bkBlockquote:
    let el = r.createElement("blockquote")
    for n, child in blk.quoteBlocks: r.appendChild(el, renderBlock(child, n))
    result = el
  of bkFigure:
    let el = r.createElement("figure")
    let img = r.createElement("img")
    r.setAttribute(img, "src", blk.figureImage.href)
    r.setAttribute(img, "alt", imageAlt(blk.figureImage))
    if blk.figureImage.title.len > 0: r.setAttribute(img, "title", blk.figureImage.title)
    r.appendChild(el, img)
    let caption = r.createElement("figcaption")
    appendSpans(caption, blk.caption)
    r.appendChild(el, caption)
    result = el
  of bkFootnotes:
    let el = r.createElement("section")
    r.setAttribute(el, "class", "footnotes")
    r.setAttribute(el, "role", "doc-endnotes")
    let list = r.createElement("ol")
    var childIndex = 0
    for index, note in blk.footnotes:
      let item = r.createElement("li")
      r.setAttribute(item, "id", note.id)
      if note.number != index + 1: r.setAttribute(item, "value", $note.number)
      for child in note.blocks:
        r.appendChild(item, renderBlock(child, childIndex))
        inc childIndex
      for n, reference in note.referenceIds:
        if n > 0: r.appendChild(item, r.createTextNode(" "))
        let link = r.createElement("a")
        r.setAttribute(link, "href", "#" & reference)
        r.setAttribute(link, "role", "doc-backlink")
        r.setAttribute(link, "aria-label", footnoteBackLabel(note, n))
        r.appendChild(link, r.createTextNode("↩"))
        r.appendChild(item, link)
      r.appendChild(list, item)
    r.appendChild(el, list)
    result = el
  of bkExcerptBreak: result = r.createTextNode("")
  of bkThematicBreak: result = r.createElement("hr")
  else: raise newException(ValueError, "Not a prose extension: " & $blk.kind)
