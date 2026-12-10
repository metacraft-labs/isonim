## What the vector inspector reports about a symbol's artwork
## (`isonim/editor/vector_readout`): the paint each shape is drawn with,
## resolved as SVG resolves it (SVG 2 "Painting",
## https://www.w3.org/TR/SVG2/painting.html). Pure text functions over the
## symbol's markup; nothing is mocked. The GUI side, the inspector rows
## beside the canvas, is `tests/test_editor_vector_canvas_edits_gui.mjs`.

import std/[strutils, unittest]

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
