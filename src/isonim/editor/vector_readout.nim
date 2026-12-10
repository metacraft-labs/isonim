## What the vector inspector reports about a symbol's artwork.
##
## A symbol's content is SVG markup; its drawn shapes are its objects. The
## inspector reports the paint those shapes are drawn with, which is what
## SVG renders: a shape's own value of a property, else the value it
## inherits from its enclosing elements, else the property's initial value
## (SVG 2 "Painting", https://www.w3.org/TR/SVG2/painting.html). A value
## from the ``style`` attribute wins over a presentation attribute of the
## same name, which counts as an author rule of the lowest specificity
## (https://www.w3.org/TR/SVG2/styling.html#PresentationAttributes).
##
## These procs read markup as text, as the inspector's other readouts do;
## they do not need a DOM, so they run in the editor's JS build and in
## native unit tests alike.

import std/strutils

import isonim/editor/css_color_literal

type
  SvgShapeProp* = enum
    ## The properties the inspector resolves for each shape. Every one of
    ## them is inherited in SVG.
    sspFill = "fill"
    sspStroke = "stroke"
    sspColor = "color"
      ## The colour ``currentColor`` names
      ## (https://www.w3.org/TR/css-color-4/#currentcolor-color).
    sspStrokeWidth = "stroke-width"
    sspStrokeLinecap = "stroke-linecap"
    sspStrokeLinejoin = "stroke-linejoin"

  SvgShape* = object
    ## One drawn shape of the content, with each property's value as the
    ## shape specifies or inherits it; "" when neither, so the initial
    ## value applies.
    tag*: string
    values*: array[SvgShapeProp, string]

  SvgPaint* = tuple
    ## A paint the vector inspector reports: ``color`` is a hex colour (or
    ## a paint the editor does not decode, as written), or empty for no
    ## paint; ``implicit`` marks the SVG initial value, drawn because
    ## neither the shape nor an ancestor specifies the property.
    color: string
    implicit: bool

  SvgStrokeDetail* = tuple
    ## One of the stroke's width, line cap and line join as the inspector
    ## shows it, or empty when no stroke is drawn; ``implicit`` marks the
    ## SVG initial value.
    value: string
    implicit: bool

  SvgStrokeReadout* = object
    ## The stroke the inspector reports: its paint, and the width, cap and
    ## join it is drawn with -- all of one shape, the first drawn with a
    ## stroke. With no stroke drawn the paint is empty, and so are the
    ## details, which do not apply.
    paint*: SvgPaint
    width*, linecap*, linejoin*: SvgStrokeDetail

const
  svgInitialFill* = "#000000"
    ## The initial value of ``fill``: black
    ## (https://www.w3.org/TR/SVG2/painting.html#FillProperty).
  svgInitialColor* = "#000000"
    ## The initial value of ``color`` in a standalone SVG document: the
    ## user agent's ``CanvasText``, black
    ## (https://www.w3.org/TR/css-color-4/#the-color-property).
  svgInitialStrokeWidth* = "1"
    ## The initial values of ``stroke-width``, ``stroke-linecap`` and
    ## ``stroke-linejoin``
    ## (https://www.w3.org/TR/SVG2/painting.html#StrokeWidth,
    ## https://www.w3.org/TR/SVG2/painting.html#LineCaps,
    ## https://www.w3.org/TR/SVG2/painting.html#LineJoin).
  svgInitialStrokeLinecap* = "butt"
  svgInitialStrokeLinejoin* = "miter"
  svgShapeTags* = ["rect", "path", "circle", "ellipse", "line", "polygon",
    "polyline"]
    ## The elements the vector editor loads as shapes (editor spec
    ## "Symbols").
  svgPaintContainers* = ["svg", "g", "a", "symbol", "switch"]
    ## Container elements whose properties their shapes inherit.

proc svgAttrValue*(tag, attrName: string): string =
  ## The value of ``attrName`` on ``tag`` (the text between ``<`` and
  ## ``>``), in either quotes, or "". The name is matched whole: ``width``
  ## is not read out of ``stroke-width``, nor ``color`` out of
  ## ``stop-color``.
  var pos = 0
  while pos < tag.len:
    let at = tag.find(attrName, pos)
    if at < 0: return ""
    pos = at + 1
    if at == 0 or tag[at - 1] notin Whitespace: continue
    var i = at + attrName.len
    while i < tag.len and tag[i] in Whitespace: inc i
    if i >= tag.len or tag[i] != '=': continue
    inc i
    while i < tag.len and tag[i] in Whitespace: inc i
    if i >= tag.len or tag[i] notin {'"', '\''}: continue
    let quote = tag[i]
    let closing = tag.find(quote, i + 1)
    if closing < 0: return ""
    return tag[i + 1 ..< closing]
  ""

proc svgStyleValue*(tag, propName: string): string =
  ## The value the ``style`` attribute of ``tag`` declares for
  ## ``propName``, or "". The last declaration wins, as in CSS; an
  ## ``!important`` flag is dropped.
  let styleAttr = svgAttrValue(tag, "style")
  if styleAttr.len == 0: return ""
  let wanted = propName.toLowerAscii
  for decl in styleAttr.split(';'):
    let colon = decl.find(':')
    if colon > 0 and decl[0 ..< colon].strip().toLowerAscii == wanted:
      var value = decl[colon + 1 .. ^1].strip()
      let bang = value.find('!')
      if bang >= 0 and value[bang + 1 .. ^1].strip().toLowerAscii == "important":
        value = value[0 ..< bang].strip()
      result = value

proc svgSpecifiedValue*(tag, propName: string): string =
  ## The value ``tag`` itself specifies for ``propName``: its ``style``
  ## declaration, which wins over a presentation attribute of the same
  ## name, else that attribute; "" when it specifies none. The ``inherit``
  ## keyword is the same as leaving the property out, these properties
  ## being inherited anyway.
  result = svgStyleValue(tag, propName)
  if result.len == 0:
    result = svgAttrValue(tag, propName).strip()
  if result.toLowerAscii == "inherit":
    result = ""

proc svgTagName(rawTag: string): string =
  let spaceIdx = rawTag.find({' ', '\t', '\n', '\r', '/'})
  (if spaceIdx >= 0: rawTag[0 ..< spaceIdx] else: rawTag).toLowerAscii

proc svgShapes*(svg: string): seq[SvgShape] =
  ## The drawn shapes of ``svg``, in drawing order, with the values of the
  ## inspector's properties each specifies or inherits from its container
  ## elements. ``svg`` may be a whole ``<svg>`` document or bare markup.
  var pos = 0
  # The values each open container specifies or inherits.
  var inherited: seq[array[SvgShapeProp, string]] = @[]
  while pos < svg.len:
    let lt = svg.find('<', pos)
    if lt < 0: break
    let gt = svg.find('>', lt + 1)
    if gt < 0: break
    let rawTag = svg[lt + 1 ..< gt].strip()
    pos = gt + 1
    if rawTag.len == 0 or rawTag[0] in {'!', '?'}: continue
    if rawTag[0] == '/':
      if rawTag[1 .. ^1].strip().toLowerAscii in svgPaintContainers and
          inherited.len > 0:
        inherited.setLen(inherited.len - 1)
      continue
    let tagName = svgTagName(rawTag)
    let isContainer = tagName in svgPaintContainers
    if not isContainer and tagName notin svgShapeTags:
      continue
    var values: array[SvgShapeProp, string]
    if inherited.len > 0:
      values = inherited[^1]
    for prop in SvgShapeProp:
      let own = svgSpecifiedValue(rawTag, $prop)
      # `color: currentColor` is `color: inherit`
      # (https://www.w3.org/TR/css-color-4/#resolving-other-colors).
      if own.len > 0 and not (prop == sspColor and
          own.toLowerAscii == "currentcolor"):
        values[prop] = own
    if isContainer:
      if not rawTag.endsWith("/"):
        inherited.add values
      continue
    result.add SvgShape(tag: tagName, values: values)

proc svgPaintHex*(raw: string): string =
  ## A paint value as the inspector shows a colour: ``#RRGGBB`` (with an
  ## alpha byte when it is not opaque) for a hex, named, ``rgb()`` or
  ## ``hsl()`` colour (named colours:
  ## https://www.w3.org/TR/css-color-4/#named-colors); "" for ``none``,
  ## ``transparent`` or a fully transparent colour, which paint nothing;
  ## any other paint (a gradient reference, say) as written.
  let c = raw.strip()
  let lc = c.toLowerAscii
  if c.len == 0 or lc in ["none", "transparent"]: return ""
  let channels = decodedColorChannels(c)
  if not channels.valid: return c
  if channels.alpha == 0: return ""
  result = "#" & toHex(channels.red, 2) & toHex(channels.green, 2) &
    toHex(channels.blue, 2)
  if channels.alpha < 255:
    result.add toHex(channels.alpha, 2)

proc svgShapePaint*(shape: SvgShape; prop: SvgShapeProp;
    initial = ""): SvgPaint =
  ## The paint ``shape`` is drawn with for ``prop`` (``fill`` or
  ## ``stroke``): its own or inherited value, ``currentColor`` taking the
  ## shape's ``color`` (own, inherited, else black), else ``initial``,
  ## marked implicit. A ``<line>`` encloses no area, so its fill is never
  ## drawn, whatever it specifies or inherits.
  if prop == sspFill and shape.tag == "line":
    return (color: "", implicit: false)
  let value = shape.values[prop]
  if value.len == 0:
    return (color: initial, implicit: initial.len > 0)
  if value.toLowerAscii == "currentcolor":
    let color = shape.values[sspColor]
    return (color: svgPaintHex(if color.len > 0: color else: svgInitialColor),
      implicit: false)
  (color: svgPaintHex(value), implicit: false)

proc svgReportedPaint*(svg: string; prop: SvgShapeProp;
    initial = ""): SvgPaint =
  ## The paint the inspector reports for ``prop`` of the symbol's artwork:
  ## of the shapes that are drawn with one, the first, or for the fill the
  ## second when there are several (the first is then the background frame
  ## behind the artwork). No paint when no shape is drawn with one.
  var candidates: seq[SvgPaint] = @[]
  for shape in svgShapes(svg):
    let paint = svgShapePaint(shape, prop, initial)
    if paint.color.len > 0:
      candidates.add paint
  if candidates.len >= 2 and prop == sspFill:
    return candidates[1]
  if candidates.len > 0:
    return candidates[0]
  (color: "", implicit: false)

proc svgStrokeDetail(shape: SvgShape; prop: SvgShapeProp;
    initial: string): SvgStrokeDetail =
  ## The value of ``prop`` ``shape`` is stroked with, as the inspector
  ## shows it: a width without its ``px`` (the editor's only unit), a cap
  ## or join keyword capitalized; ``initial`` when the shape neither
  ## specifies nor inherits one.
  let raw = shape.values[prop].strip()
  let implicit = raw.len == 0
  var value = (if implicit: initial else: raw).toLowerAscii
  if prop == sspStrokeWidth:
    if value.endsWith("px"):
      value = value[0 ..< value.len - 2].strip()
  else:
    value = value.capitalizeAscii
  (value: value, implicit: implicit)

proc svgReportedStroke*(svg: string): SvgStrokeReadout =
  ## The stroke the inspector reports for the symbol's artwork: that of
  ## the first shape drawn with a stroke (``svgReportedPaint``'s choice),
  ## with the width, line cap and line join it is drawn with -- its own,
  ## inherited, else SVG's initial ``1``, ``butt`` and ``miter``. With no
  ## shape drawn with a stroke, nothing is reported.
  for shape in svgShapes(svg):
    let paint = svgShapePaint(shape, sspStroke)
    if paint.color.len > 0:
      return SvgStrokeReadout(paint: paint,
        width: svgStrokeDetail(shape, sspStrokeWidth, svgInitialStrokeWidth),
        linecap: svgStrokeDetail(shape, sspStrokeLinecap,
          svgInitialStrokeLinecap),
        linejoin: svgStrokeDetail(shape, sspStrokeLinejoin,
          svgInitialStrokeLinejoin))
  SvgStrokeReadout()

proc svgLayerNames*(svg: string): seq[string] =
  ## The Layers panel's rows for the symbol's content: one per drawn shape,
  ## in drawing order (at most eight), named by its ``data-name`` or ``id``,
  ## else by its kind. ``svg`` may be a whole ``<svg>`` document or bare
  ## markup. Content that draws no shape has no layers, and the list is
  ## empty.
  var pos = 0
  var pathIdx = 0
  var rectIdx = 0
  var lineIdx = 0
  var circleIdx = 0
  while pos < svg.len:
    let lt = svg.find('<', pos)
    if lt < 0: break
    let gt = svg.find('>', lt + 1)
    if gt < 0: break
    let rawTag = svg[lt + 1 ..< gt].strip()
    pos = gt + 1
    if rawTag.len == 0 or rawTag[0] in {'/', '!', '?'}: continue
    let tagName = svgTagName(rawTag)
    if tagName notin svgShapeTags:
      continue
    let dn = svgAttrValue(rawTag, "data-name")
    let explicitName = if dn.len > 0: dn else: svgAttrValue(rawTag, "id")
    if explicitName.len > 0:
      result.add explicitName
    else:
      case tagName
      of "rect":
        inc rectIdx
        result.add (if rectIdx == 1: "Artboard Frame" else: "Rectangle " & $rectIdx)
      of "path":
        inc pathIdx
        result.add "Path " & $pathIdx
      of "circle", "ellipse":
        inc circleIdx
        result.add (if circleIdx == 1: "Circle" else: "Circle " & $circleIdx)
      of "line":
        inc lineIdx
        result.add (if lineIdx == 1: "Line" else: "Line " & $lineIdx)
      else:
        result.add tagName.capitalizeAscii
    if result.len >= 8: break
