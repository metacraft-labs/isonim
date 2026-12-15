## What the vector inspector reports about a symbol's artwork
## (`isonim/editor/vector_readout`): the paint each shape is drawn with,
## resolved as SVG resolves it (SVG 2 "Painting",
## https://www.w3.org/TR/SVG2/painting.html). Pure text functions over the
## symbol's markup; nothing is mocked. The GUI side, the inspector rows
## beside the canvas, is `tests/test_editor_vector_canvas_edits_gui.mjs`.

import std/[monotimes, strutils, times, unittest]

import isonim/editor/css_color_literal
import isonim/editor/vector_readout

proc svg(markup: string): string =
  "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\">" &
    markup & "</svg>"

proc fill(markup: string): SvgPaint =
  svgReportedPaint(svg(markup), sspFill, initial = svgInitialFill)

proc stroke(markup: string): SvgPaint =
  svgReportedPaint(svg(markup), sspStroke)

suite "vector inspector paint readout":
  test "a line's fill is never drawn, inherited or its own":
    check fill("<g fill=\"red\"><line x1=\"0\" y1=\"0\" x2=\"9\" y2=\"9\"/></g>") ==
      (color: "", implicit: false)
    check fill("<line x1=\"0\" y1=\"0\" x2=\"9\" y2=\"9\" fill=\"#00FF00\"/>") ==
      (color: "", implicit: false)
    check fill("<line x1=\"0\" y1=\"0\" x2=\"9\" y2=\"9\"/>") ==
      (color: "", implicit: false)
    # A line's stroke is drawn, inherited like any other shape's.
    check stroke("<g stroke=\"#112233\"><line x1=\"0\" y1=\"0\" x2=\"9\" y2=\"9\"/></g>") ==
      (color: "#112233", implicit: false)
    # Beside a line, a path inheriting the same fill reports it.
    check fill("<g fill=\"red\"><line x1=\"0\" y1=\"0\" x2=\"9\" y2=\"9\"/>" &
      "<path d=\"M0 0h9v9z\"/></g>") == (color: "#FF0000", implicit: false)

  test "a style declaration wins over the presentation attribute":
    check fill("<path d=\"M0 0h9v9z\" fill=\"#00FF00\" style=\"fill:#0000FF\"/>") ==
      (color: "#0000FF", implicit: false)
    check fill("<path d=\"M0 0h9v9z\" style=\"fill: #0000FF\" fill=\"#00FF00\"/>") ==
      (color: "#0000FF", implicit: false)
    check stroke("<path d=\"M0 0h9v9z\" stroke=\"red\" style=\"opacity:1; stroke: blue !important\"/>") ==
      (color: "#0000FF", implicit: false)
    # The last declaration wins, as in CSS.
    check fill("<path d=\"M0 0h9v9z\" style=\"fill:red;fill:lime\"/>") ==
      (color: "#00FF00", implicit: false)
    # A style `none` wins over an attribute colour.
    check fill("<path d=\"M0 0h9v9z\" fill=\"red\" style=\"fill:none\"/>") ==
      (color: "", implicit: false)
    # And a shape's own style wins over its group's.
    check fill("<g style=\"fill:red\"><path d=\"M0 0h9v9z\" fill=\"lime\"/></g>") ==
      (color: "#00FF00", implicit: false)

  test "currentColor is the shape's color, own, inherited or black":
    check fill("<path d=\"M0 0h9v9z\" fill=\"currentColor\"/>") ==
      (color: "#000000", implicit: false)
    check fill("<g color=\"#FF0000\"><path d=\"M0 0h9v9z\" fill=\"currentColor\"/></g>") ==
      (color: "#FF0000", implicit: false)
    check fill("<path d=\"M0 0h9v9z\" color=\"#00FF00\" fill=\"currentColor\"/>") ==
      (color: "#00FF00", implicit: false)
    check stroke("<path d=\"M0 0h9v9z\" style=\"color:navy\" stroke=\"currentcolor\"/>") ==
      (color: "#000080", implicit: false)
    # The keyword is inherited as a keyword: a shape's own colour applies
    # to a fill of currentColor it inherits (CSS Color 4).
    check fill("<g fill=\"currentColor\" color=\"red\"><path d=\"M0 0h9v9z\" color=\"blue\"/></g>") ==
      (color: "#0000FF", implicit: false)
    # `color: currentColor` is `color: inherit`.
    check fill("<g color=\"red\"><path d=\"M0 0h9v9z\" color=\"currentColor\" fill=\"currentColor\"/></g>") ==
      (color: "#FF0000", implicit: false)
    # `stop-color` is not `color`.
    check fill("<path d=\"M0 0h9v9z\" stop-color=\"red\" fill=\"currentColor\"/>") ==
      (color: "#000000", implicit: false)

  test "named colours are shown as hex, like an explicit hex":
    check namedCssColorHex.len == 148
    for (name, hex) in namedCssColorHex:
      check svgPaintHex(name) == hex
      check svgPaintHex(name.toUpperAscii) == hex
      check fill("<path d=\"M0 0h9v9z\" fill=\"" & name & "\"/>") ==
        (color: hex, implicit: false)
    check svgPaintHex("#2563eb") == "#2563EB"
    check svgPaintHex("#fff") == "#FFFFFF"
    check svgPaintHex("rgb(217, 122, 43)") == "#D97A2B"
    check svgPaintHex("rgba(0, 0, 0, 0.5)") == "#00000080"
    check svgPaintHex("none") == ""
    check svgPaintHex("transparent") == ""
    check svgPaintHex("url(#g)") == "url(#g)"

  test "the default fill and an explicit none, as before":
    check fill("<path d=\"M0 0h9v9z\"/>") == (color: "#000000", implicit: true)
    check fill("<path d=\"M0 0h9v9z\" fill=\"none\"/>") == (color: "", implicit: false)
    check stroke("<path d=\"M0 0h9v9z\"/>") == (color: "", implicit: false)
    check fill("") == (color: "", implicit: false)

  test "an attribute is read by its whole name":
    check svgAttrValue("svg stroke-width=\"2\" width=\"24\"", "width") == "24"
    check svgAttrValue("svg stroke-width=\"2\"", "width") == ""
    check svgAttrValue("path data-fill='x' fill='#123456'", "fill") == "#123456"
    check svgAttrValue("path fill = \"red\"", "fill") == "red"

proc strokeDetails(markup: string): seq[SvgStrokeDetail] =
  let readout = svgReportedStroke(svg(markup))
  @[readout.width, readout.linecap, readout.linejoin]

suite "vector inspector stroke width, cap and join":
  test "the shape's own values":
    check strokeDetails("<path d=\"M0 0h9v9z\" stroke=\"red\" stroke-width=\"3\" " &
      "stroke-linecap=\"round\" stroke-linejoin=\"bevel\"/>") ==
      @[(value: "3", implicit: false), (value: "Round", implicit: false),
        (value: "Bevel", implicit: false)]
    check svgReportedStroke(svg("<path d=\"M0 0h9v9z\" stroke=\"red\"/>")).paint ==
      (color: "#FF0000", implicit: false)

  test "inherited from a group, a style declaration winning":
    check strokeDetails("<g stroke=\"#7C3AED\" stroke-width=\"2.5\" " &
      "stroke-linecap=\"square\" stroke-linejoin=\"round\"><path d=\"M0 0h9v9z\"/></g>") ==
      @[(value: "2.5", implicit: false), (value: "Square", implicit: false),
        (value: "Round", implicit: false)]
    check strokeDetails("<g style=\"stroke-linejoin:bevel\"><path d=\"M0 0h9v9z\" " &
      "stroke=\"red\" stroke-width=\"2\" style=\"stroke-width:5px;stroke-linecap:round\"/></g>") ==
      @[(value: "5", implicit: false), (value: "Round", implicit: false),
        (value: "Bevel", implicit: false)]

  test "SVG's initial values when nothing specifies them":
    check strokeDetails("<path d=\"M0 0h9v9z\" stroke=\"red\"/>") ==
      @[(value: "1", implicit: true), (value: "Butt", implicit: true),
        (value: "Miter", implicit: true)]

  test "the shape whose stroke is reported gives them":
    # The first path draws no stroke; the second does, and its values are
    # the ones shown, not the first's.
    check strokeDetails("<path d=\"M0 0h9v9z\" stroke-width=\"7\"/>" &
      "<path d=\"M0 0h9v9z\" stroke=\"blue\" stroke-linecap=\"square\"/>") ==
      @[(value: "1", implicit: true), (value: "Square", implicit: false),
        (value: "Miter", implicit: true)]

  test "with no stroke drawn they do not apply":
    for markup in ["<path d=\"M0 0h9v9z\" stroke-width=\"4\" stroke-linecap=\"round\"/>",
        "<path d=\"M0 0h9v9z\" stroke=\"none\" stroke-width=\"4\"/>", ""]:
      let readout = svgReportedStroke(svg(markup))
      check readout.paint == (color: "", implicit: false)
      check strokeDetails(markup) == @[(value: "", implicit: false),
        (value: "", implicit: false), (value: "", implicit: false)]

suite "vector layers":
  test "a symbol that draws no shapes has no layers":
    check svgLayerNames(svg("")).len == 0
    check svgLayerNames(svg("<!-- nothing drawn --><title>Empty</title>")).len == 0
    check svgLayerNames(svg("<defs><linearGradient id=\"g\"/></defs><g/>")).len == 0
    check svgLayerNames("").len == 0

  test "one row per drawn shape, whole document or bare markup":
    check svgLayerNames(svg("<path d=\"M0 0h9v9z\"/><line x1=\"0\" y1=\"0\" x2=\"9\" y2=\"9\"/>")) ==
      @["Path 1", "Line"]
    check svgLayerNames("<path d=\"M0 0h9v9z\"/>") == @["Path 1"]
    check svgLayerNames(svg("<circle data-name=\"Dial\" r=\"4\"/><rect id=\"frame\" width=\"2\" height=\"2\"/>")) ==
      @["Dial", "frame"]

  test "at most eight rows, in drawing order":
    var markup = ""
    for i in 1 .. 9:
      markup.add "<path d=\"M0 0h" & $i & "v1z\"/>"
    let names = svgLayerNames(svg(markup))
    check names.len == 8
    check names[0] == "Path 1"
    check names[^1] == "Path 8"

suite "vector inspector paint inheritance and transparency":
  test "inherit takes the group's value, as no value would":
    check fill("<g fill=\"red\"><path d=\"M0 0h9v9z\" fill=\"inherit\"/></g>") ==
      (color: "#FF0000", implicit: false)
    check stroke("<g stroke=\"#112233\"><path d=\"M0 0h9v9z\" style=\"stroke: INHERIT\"/></g>") ==
      (color: "#112233", implicit: false)

  test "a closed group's paint does not reach the shapes after it":
    check fill("<g fill=\"red\"></g><path d=\"M0 0h9v9z\"/>") ==
      (color: "#000000", implicit: true)
    check stroke("<g stroke=\"red\"><path d=\"M0 0h9v9z\"/></g>" &
      "<g><path d=\"M0 0h9v9z\"/></g>") == (color: "#FF0000", implicit: false)
    check stroke("<g stroke=\"red\"></g><path d=\"M0 0h9v9z\"/>") ==
      (color: "", implicit: false)

  test "a fully transparent colour paints nothing":
    check svgPaintHex("rgba(255, 0, 0, 0)") == ""
    check svgPaintHex("#FF000000") == ""
    check svgPaintHex("hsl(0 100% 50% / 0%)") == ""
    check stroke("<path d=\"M0 0h9v9z\" stroke=\"rgb(0 0 255 / 0)\"/>") ==
      (color: "", implicit: false)

  test "with two filled shapes the fill is the second, the first being the frame":
    check fill("<rect width=\"24\" height=\"24\" fill=\"#FFFFFF\"/>" &
      "<path d=\"M0 0h9v9z\" fill=\"#2563EB\"/>") ==
      (color: "#2563EB", implicit: false)
    # A stroke is the first shape's.
    check stroke("<rect width=\"24\" height=\"24\" stroke=\"#111111\"/>" &
      "<path d=\"M0 0h9v9z\" stroke=\"#222222\"/>") ==
      (color: "#111111", implicit: false)

suite "literal colour channels":
  ## `css_color_literal.literalColorChannels`: the hex, rgb() and hsl()
  ## colours the inspector decodes to channels (CSS Color 4 §5, §7).
  test "a unitless hue is in degrees, and every angle unit converts":
    check literalColorChannels("hsl(120, 100%, 50%)") == (true, 0, 255, 0, 255)
    check literalColorChannels("hsl(120deg 100% 50%)") == (true, 0, 255, 0, 255)
    check literalColorChannels("hsl(100grad 100% 50%)") == (true, 128, 255, 0, 255)
    check literalColorChannels("hsl(3.14159rad 100% 50%)") == (true, 0, 255, 255, 255)
    check literalColorChannels("hsl(0.5turn 100% 50%)") == (true, 0, 255, 255, 255)

  test "each hue sector puts chroma on its own channel":
    check literalColorChannels("hsl(30 100% 50%)") == (true, 255, 128, 0, 255)
    check literalColorChannels("hsl(90 100% 50%)") == (true, 128, 255, 0, 255)
    check literalColorChannels("hsl(150 100% 50%)") == (true, 0, 255, 128, 255)
    check literalColorChannels("hsl(210 100% 50%)") == (true, 0, 128, 255, 255)
    check literalColorChannels("hsl(270 100% 50%)") == (true, 128, 0, 255, 255)
    check literalColorChannels("hsl(330 100% 50%)") == (true, 255, 0, 128, 255)

  test "alpha is clamped to the opaque end":
    check literalColorChannels("rgb(0 0 0 / 1.5)").alpha == 255
    check literalColorChannels("rgba(0, 0, 0, 150%)").alpha == 255
    check literalColorChannels("rgb(0 0 0 / -1)").alpha == 0

suite "vector layers skip definitions":
  test "shapes inside a definition are not layers":
    # Editor spec "Symbols": shapes inside `<defs>` or `<symbol>` are
    # definitions, not objects. Clip paths, masks and patterns hold
    # shapes that are never drawn where they are written either.
    for (open, close) in [("<defs>", "</defs>"), ("<symbol id=\"s\">", "</symbol>"),
        ("<clipPath id=\"c\">", "</clipPath>"), ("<mask id=\"m\">", "</mask>"),
        ("<pattern id=\"p\" width=\"4\" height=\"4\">", "</pattern>")]:
      check svgLayerNames(svg(open & "<rect id=\"hidden\" width=\"2\" height=\"2\"/>" &
        "<g><circle r=\"1\"/></g>" & close &
        "<path id=\"drawn\" d=\"M0 0h9v9z\"/>")) == @["drawn"]
      check svgLayerNames(open & "<path d=\"M0 0h1v1z\"/>" & close).len == 0
    # Definitions nest, and an empty definition element opens nothing.
    check svgLayerNames(svg("<defs><pattern id=\"p\"><rect width=\"1\" height=\"1\"/>" &
      "</pattern><rect id=\"after-pattern\" width=\"1\" height=\"1\"/></defs>" &
      "<defs/><circle data-name=\"Dial\" r=\"4\"/>")) == @["Dial"]
    # The generated names count only drawn shapes: the drawn path is the
    # first path, and the first drawn rect is the frame.
    check svgLayerNames(svg("<defs><path d=\"M0 0h1v1z\"/><rect width=\"1\" height=\"1\"/>" &
      "</defs><rect width=\"9\" height=\"9\"/><path d=\"M0 0h9v9z\"/>")) ==
      @["Artboard Frame", "Path 1"]

suite "vector inspector readout skips definitions":
  test "a shape inside a definition is not the shape the paint is read from":
    for (open, close) in [("<defs>", "</defs>"), ("<symbol id=\"s\">", "</symbol>"),
        ("<clipPath id=\"c\">", "</clipPath>"), ("<mask id=\"m\">", "</mask>"),
        ("<pattern id=\"p\" width=\"4\" height=\"4\">", "</pattern>")]:
      let markup = open & "<path d=\"M0 0h1v1z\" fill=\"#FF0000\" stroke=\"#00FF00\" " &
        "stroke-width=\"7\"/>" & close &
        "<path d=\"M0 0h9v9z\" fill=\"#0000FF\" stroke=\"#112233\"/>"
      check fill(markup) == (color: "#0000FF", implicit: false)
      check stroke(markup) == (color: "#112233", implicit: false)
      check strokeDetails(markup)[0] == (value: "1", implicit: true)
      # Content that draws only inside a definition draws nothing.
      let hidden = open & "<path d=\"M0 0h1v1z\" fill=\"#FF0000\" stroke=\"#00FF00\"/>" & close
      check fill(hidden) == (color: "", implicit: false)
      check stroke(hidden) == (color: "", implicit: false)

    # A group that opens and closes inside a definition leaves out only
    # what it holds: the drawn shape after it inherits from its own group.
    check fill("<g fill=\"#00FF00\"><defs><g fill=\"#FF0000\"><path d=\"M0 0h1v1z\"/></g>" &
      "</defs><path d=\"M0 0h9v9z\"/></g>") == (color: "#00FF00", implicit: false)

suite "vector readout draws a symbol use":
  ## Editor spec "Symbols": each `use` is a symbol use, a drawn object,
  ## while what it refers to inside `<defs>` or `<symbol>` is a definition.
  ## The use draws the referenced content as its own child, which inherits
  ## the use's properties (SVG 2 "The 'use' element",
  ## https://www.w3.org/TR/SVG2/struct.html#UseElement).
  test "a use of a symbol in defs is one layer, painted as the symbol draws":
    let markup = "<defs><symbol id=\"s\"><path d=\"M0 0h9v9z\" fill=\"#FF0000\"/>" &
      "</symbol></defs><use href=\"#s\"/>"
    check svgLayerNames(svg(markup)) == @["Symbol Use"]
    check fill(markup) == (color: "#FF0000", implicit: false)
    # `xlink:href` (SVG 1.1) refers as `href` does, and a symbol written
    # outside `<defs>` is a definition all the same.
    let xlink = "<symbol id=\"s\"><path d=\"M0 0h9v9z\" fill=\"#00FF00\" " &
      "stroke=\"#112233\" stroke-width=\"3\"/></symbol><use xlink:href=\"#s\"/>"
    check svgLayerNames(xlink) == @["Symbol Use"]
    check fill(xlink) == (color: "#00FF00", implicit: false)
    check stroke(xlink) == (color: "#112233", implicit: false)
    check strokeDetails(xlink)[0] == (value: "3", implicit: false)
    # Each use is its own row; a name of its own names it.
    check svgLayerNames(svg("<defs><path id=\"p\" d=\"M0 0h1v1z\"/></defs>" &
      "<use href=\"#p\"/><use href=\"#p\" x=\"4\"/><use data-name=\"Mark\" href=\"#p\"/>" &
      "<path d=\"M0 0h9v9z\"/>")) == @["Symbol Use", "Symbol Use 2", "Mark", "Path 1"]

  test "the referenced content inherits the use's paint, its own and the symbol's winning":
    # The symbol sets the fill: it wins over the use's.
    check fill("<defs><symbol id=\"s\" fill=\"#00FF00\"><path d=\"M0 0h9v9z\"/></symbol>" &
      "</defs><use href=\"#s\" fill=\"#FF0000\"/>") == (color: "#00FF00", implicit: false)
    # The symbol sets none: the path takes the use's fill and stroke, ...
    let fromUse = "<defs><symbol id=\"s\"><path d=\"M0 0h9v9z\"/></symbol></defs>" &
      "<use href=\"#s\" fill=\"#FF0000\" style=\"stroke: #0000FF\"/>"
    check fill(fromUse) == (color: "#FF0000", implicit: false)
    check stroke(fromUse) == (color: "#0000FF", implicit: false)
    # ... or what the use inherits from its group, ...
    check fill("<defs><symbol id=\"s\"><path d=\"M0 0h9v9z\"/></symbol></defs>" &
      "<g fill=\"#ABCDEF\"><use href=\"#s\"/></g>") == (color: "#ABCDEF", implicit: false)
    # ... else the initial black; and a fill of the path's own wins over all.
    check fill("<defs><symbol id=\"s\"><path d=\"M0 0h9v9z\"/></symbol></defs>" &
      "<use href=\"#s\"/>") == (color: svgInitialFill, implicit: true)
    check fill("<defs><symbol id=\"s\" fill=\"#00FF00\"><path d=\"M0 0h9v9z\" " &
      "fill=\"#123456\"/></symbol></defs><use href=\"#s\" fill=\"#FF0000\"/>") ==
      (color: "#123456", implicit: false)

  test "a use that refers to nothing draws nothing, and a reference cycle ends":
    let missing = "<use href=\"#nowhere\" fill=\"#FF0000\"/>"
    check svgLayerNames(missing) == @["Symbol Use"]
    check fill(missing) == (color: "", implicit: false)
    check fill("<g id=\"a\"><use href=\"#a\"/></g>") == (color: "", implicit: false)
    check fill("<g id=\"a\"><use href=\"#a\"/><path d=\"M0 0h1v1z\" fill=\"#FF0000\"/></g>") ==
      (color: "#FF0000", implicit: false)

suite "vector readout bounds a symbol use's expansion":
  ## A `use` draws what it refers to, and that may hold uses again. A
  ## circular reference is an error in SVG and draws nothing; legal uses of
  ## uses multiply, so the readout stops at `svgShapeLimit` shapes. Each
  ## case is timed: the readout runs on every change of the open symbol.
  proc timedShapes(markup: string): tuple[count: int, seconds: float] =
    let started = getMonoTime()
    let count = svgShapes(svg(markup)).len
    (count: count, seconds: (getMonoTime() - started).inMilliseconds.float / 1000)

  test "a use of an element it is inside, or of one being drawn, draws nothing":
    # Two uses of their own group: the group's one path, and nothing more.
    let selfUse = timedShapes("<g id=\"a\"><path d=\"M0 0h9v9z\"/>" &
      "<use href=\"#a\"/><use href=\"#a\"/></g>")
    check selfUse.count == 1
    check selfUse.seconds < 1.0
    # Two groups that use each other: each is drawn, and each use of the
    # other draws it once, without the use that leads back.
    let mutual = timedShapes("<g id=\"a\"><use href=\"#b\"/></g>" &
      "<g id=\"b\"><path d=\"M0 0h9v9z\"/><use href=\"#a\"/></g>")
    check mutual.count == 3
    check mutual.seconds < 1.0

  test "uses of uses six levels deep stop at the limit, quickly":
    # Level 0 is one path; each level above is ten uses of the one below,
    # so drawing level 6 would draw a million paths.
    var defs = "<defs><path id=\"l0\" d=\"M0 0h1v1z\" fill=\"#FF0000\"/>"
    for level in 1 .. 6:
      defs.add "<g id=\"l" & $level & "\">"
      for _ in 1 .. 10:
        defs.add "<use href=\"#l" & $(level - 1) & "\"/>"
      defs.add "</g>"
    defs.add "</defs>"
    let nested = timedShapes(defs & "<use href=\"#l6\"/>")
    # The references followed (`svgUseExpansionLimit`) or the shapes drawn
    # (`svgShapeLimit`), whichever runs out first, end the expansion.
    check nested.count > 0 and nested.count <= svgShapeLimit
    check nested.seconds < 1.0
    check fill(defs & "<use href=\"#l6\"/>") == (color: "#FF0000", implicit: false)

  test "a use of a clip path, mask, pattern or defs draws nothing":
    for (open, close) in [("<clipPath id=\"t\">", "</clipPath>"),
        ("<mask id=\"t\">", "</mask>"),
        ("<pattern id=\"t\" width=\"4\" height=\"4\">", "</pattern>"),
        ("<defs id=\"t\">", "</defs>")]:
      let markup = "<defs>" & open & "<rect width=\"9\" height=\"9\" fill=\"#FF0000\"/>" &
        close & "</defs><use href=\"#t\"/>"
      check fill(markup) == (color: "", implicit: false)
      check svgShapes(svg(markup)).len == 0

  test "uses that end in nothing drawn stop at the limit, quickly":
    # Each level is ten uses of the one below, and the innermost draws
    # nothing: an empty group, or an id nothing has. No shape is drawn, so
    # only the count of references followed ends the expansion.
    for levels in [6, 7]:
      for leaf in ["<g id=\"g" & $levels & "\"/>", ""]:
        var defs = "<defs>"
        for level in 0 ..< levels:
          defs.add "<g id=\"g" & $level & "\">"
          for _ in 1 .. 10:
            defs.add "<use href=\"#g" & $(level + 1) & "\"/>"
          defs.add "</g>"
        defs.add leaf & "</defs>"
        let nest = timedShapes(defs & "<use href=\"#g0\"/>")
        check nest.count == 0
        check nest.seconds < 1.0

  test "many uses in one wide file read it once, quickly":
    # Each lookup and each use's content is read from the markup parsed
    # once, so thousands of uses cost little, wherever the definition is.
    let path = "<path id=\"p\" d=\"M0 0h1v1z\" fill=\"#FF0000\"/>"
    for count in [2_000, 20_000]:
      let uses = repeat("<use href=\"#p\"/>", count)
      let drawn = min(count, svgShapeLimit)
      let defLast = timedShapes(uses & "<defs>" & path & "</defs>")
      check defLast.count == drawn
      check defLast.seconds < 1.0
      let defFirst = timedShapes("<defs>" & path & "</defs>" & uses)
      check defFirst.count == drawn
      check defFirst.seconds < 1.0
      let missing = timedShapes(repeat("<use href=\"#nowhere\"/>", count))
      check missing.count == 0
      check missing.seconds < 1.0
    # Uses of a large group that draws nothing: each use visits the whole
    # group, so the visits, not the shapes, end the expansion.
    for count in [2_000, 5_000]:
      let big = timedShapes("<defs><g id=\"big\">" & repeat("<g/>", 5_000) &
        "</g></defs>" & repeat("<use href=\"#big\"/>", count))
      check big.count == 0
      check big.seconds < 1.0

  test "end tags that close nothing cost nothing, quickly":
    # Malformed markup: many groups left open, then as many end tags that
    # close no open element, then a shape. Each such end tag is ignored at
    # once; the shape is still drawn, inside every group.
    for count in [30_000, 100_000]:
      let markup = repeat("<g>", count) & repeat("</x>", count) &
        "<path d=\"M0 0h9v9z\" fill=\"#FF0000\"/>"
      let started = getMonoTime()
      let shapes = svgShapes(svg(markup))
      check shapes.len == 1
      check fill(markup) == (color: "#FF0000", implicit: false)
      check stroke(markup) == (color: "", implicit: false)
      check svgLayerNames(svg(markup)) == @["Path 1"]
      let seconds = (getMonoTime() - started).inMilliseconds.float / 1000
      check seconds < 1.0
