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

import std/[strutils, tables]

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
  svgPaintContainers* = ["svg", "g", "a", "switch"]
    ## Container elements whose properties their shapes inherit.
  svgDefinitionTags* = ["defs", "symbol", "clippath", "mask", "pattern"]
    ## Elements whose content is a definition, never drawn where it is
    ## written: shapes inside one are not the symbol's objects (editor spec
    ## "Symbols"; SVG 2 "Structural elements", ``defs`` and ``symbol``,
    ## https://www.w3.org/TR/SVG2/struct.html#DefsElement, clipping paths
    ## and masks, https://www.w3.org/TR/css-masking-1/, and patterns,
    ## https://www.w3.org/TR/SVG2/pservers.html#PatternElement). Names are
    ## compared lower-cased, as ``svgTagName`` gives them.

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

type
  SvgTag = object
    ## One element tag of the markup, as ``svgTags`` reads it.
    raw: string
      ## The text between ``<`` and ``>``, stripped.
    name: string
      ## The element's name, lower-cased.
    closing: bool
      ## An end tag (``</g>``).
    selfClosing: bool
      ## An empty-element tag (``<path/>``).
    inDefinition: bool
      ## The tag is a definition element's own tag, or is inside one.
    start, stop: int
      ## Where the tag is in the markup: its ``<``, and just past its ``>``.

iterator svgTags(svg: string): SvgTag =
  ## The element tags of ``svg``, in document order, each marked whether it
  ## belongs to a definition (``svgDefinitionTags``), so a reader can leave
  ## out what is never drawn where it is written. Comments, processing
  ## instructions and declarations are skipped. Definitions nest (a
  ## ``<pattern>`` inside ``<defs>``), so the depth counts every open
  ## definition element and an end tag of one closes the innermost.
  var pos = 0
  var definitionDepth = 0
  while pos < svg.len:
    let lt = svg.find('<', pos)
    if lt < 0: break
    let gt = svg.find('>', lt + 1)
    if gt < 0: break
    let raw = svg[lt + 1 ..< gt].strip()
    pos = gt + 1
    let start = lt
    if raw.len == 0 or raw[0] in {'!', '?'}: continue
    let closing = raw[0] == '/'
    let name =
      if closing: svgTagName(raw[1 .. ^1].strip())
      else: svgTagName(raw)
    let selfClosing = not closing and raw.endsWith("/")
    let isDefinition = name in svgDefinitionTags
    let inDefinition = isDefinition or definitionDepth > 0
    if isDefinition:
      if closing:
        if definitionDepth > 0: dec definitionDepth
      elif not selfClosing:
        inc definitionDepth
    yield SvgTag(raw: raw, name: name, closing: closing,
      selfClosing: selfClosing, inDefinition: inDefinition, start: start,
      stop: pos)

const
  svgUseDepthLimit = 16
    ## How deep ``<use>`` references are followed, a ``use`` inside the
    ## content a ``use`` draws being followed again. A circular reference
    ## never gets this deep (``drawSvgNodes`` draws nothing for one); this
    ## bounds a deep chain of legal ones.
  svgShapeLimit* = 10_000
    ## The most shapes ``svgShapes`` reads out of one symbol's content. Uses
    ## of uses multiply: ten levels of ten uses each would draw ten billion
    ## shapes, so the readout stops expanding at this count. The inspector
    ## reads paint from the first shapes, which the limit keeps.
  svgUseExpansionLimit* = 10_000
    ## The most ``<use>`` references ``svgShapes`` follows for one symbol's
    ## content, whether or not they end in a shape (a nest of uses of empty
    ## groups, or of an id nothing has, draws nothing).
  svgNodeVisitLimit* = 200_000
    ## The most elements ``svgShapes`` visits for one symbol's content, the
    ## markup's own and those each ``<use>`` draws again: the bound on the
    ## work, as a use of a large group visits all of it. Each visit is of an
    ## element parsed once (``parseSvgNodes``), so the markup is never read
    ## again.
  svgUnrenderedTags = ["defs", "clippath", "mask", "pattern"]
    ## Definitions SVG never renders directly, so a ``<use>`` of one draws
    ## nothing (https://www.w3.org/TR/SVG2/struct.html#UseElement: the
    ## referenced element "is rendered"; these are never rendered on their
    ## own, https://www.w3.org/TR/SVG2/render.html#Rendered-vs-NonRendered).

proc svgOwnValues(rawTag: string): array[SvgShapeProp, string] =
  ## The values ``rawTag``'s element specifies itself, "" for each it
  ## leaves to inheritance.
  for prop in SvgShapeProp:
    let own = svgSpecifiedValue(rawTag, $prop)
    # `color: currentColor` is `color: inherit`
    # (https://www.w3.org/TR/css-color-4/#resolving-other-colors).
    if own.len > 0 and not (prop == sspColor and
        own.toLowerAscii == "currentcolor"):
      result[prop] = own

proc inheriting(own, parent: array[SvgShapeProp, string]):
    array[SvgShapeProp, string] =
  ## ``own``'s values, else ``parent``'s.
  for prop in SvgShapeProp:
    result[prop] = if own[prop].len > 0: own[prop] else: parent[prop]

proc svgUseReference(rawTag: string): string =
  ## The id a ``<use>`` refers to (``href``, else ``xlink:href``), or ""
  ## for a reference that is not to an element of the same markup.
  var href = svgAttrValue(rawTag, "href").strip()
  if href.len == 0:
    href = svgAttrValue(rawTag, "xlink:href").strip()
  if href.len > 1 and href[0] == '#': href[1 .. ^1] else: ""

type
  SvgNode = object
    ## One element of the markup, as ``parseSvgNodes`` reads it.
    name: string
      ## Its name, lower-cased.
    own: array[SvgShapeProp, string]
      ## The values it specifies itself (``svgOwnValues``).
    reference: string
      ## For a ``<use>``, the id it refers to (``svgUseReference``).
    stop: int
      ## The index just past its last descendant: its descendants are the
      ## nodes after it, up to this one.

  SvgDocument = object
    ## The markup's elements, in document order, and where each id is.
    nodes: seq[SvgNode]
    ids: Table[string, int]
      ## The node each id names: the first with that id, as
      ## ``getElementById`` finds it.

  SvgExpansion = object
    ## What ``drawSvgNodes`` has followed so far, across its calls.
    expanding: seq[int]
      ## The nodes whose content is being drawn for a ``<use>``, the
      ## outermost first.
    uses: int
      ## The ``<use>`` references followed (``svgUseExpansionLimit``).
    visits: int
      ## The elements visited (``svgNodeVisitLimit``).

proc parseSvgNodes(svg: string): SvgDocument =
  ## Reads ``svg``'s elements once. An end tag closes the innermost open
  ## element of its name (and any left open inside it); one that closes
  ## nothing is ignored, and elements left open end with the markup.
  ##
  ## The work is linear in the markup, malformed or not: each element is
  ## pushed on ``open`` and on its name's stack once and taken off each at
  ## most once, so a run of end tags that close nothing costs one lookup
  ## each, not a walk of every open element.
  # The open elements, innermost last.
  var open: seq[int] = @[]
  # For each name, the elements of that name pushed so far, innermost last.
  # An element closed because an outer one was ends up marked in `closed`
  # and is dropped from its name's stack when next found on top.
  var openByName = initTable[string, seq[int]]()
  var closed: seq[bool] = @[]
  for tag in svgTags(svg):
    if tag.closing:
      openByName.withValue(tag.name, named):
        while named[].len > 0 and closed[named[][^1]]:
          named[].setLen(named[].len - 1)
        if named[].len > 0:
          let target = named[][^1]
          named[].setLen(named[].len - 1)
          # `target` is open, so it is on `open`; it and every element
          # opened after it close here.
          while true:
            let index = open.pop()
            result.nodes[index].stop = result.nodes.len
            closed[index] = true
            if index == target: break
      continue
    let index = result.nodes.len
    var node = SvgNode(name: tag.name, own: svgOwnValues(tag.raw),
      stop: index + 1)
    if tag.name == "use":
      node.reference = svgUseReference(tag.raw)
    result.nodes.add node
    let id = svgAttrValue(tag.raw, "id")
    if id.len > 0 and id notin result.ids:
      result.ids[id] = index
    closed.add tag.selfClosing
    if not tag.selfClosing:
      open.add index
      openByName.mgetOrPut(tag.name, @[]).add index
  for index in open:
    result.nodes[index].stop = result.nodes.len

proc drawSvgNodes(result: var seq[SvgShape]; doc: SvgDocument;
    first, stop: int; base: array[SvgShapeProp, string];
    state: var SvgExpansion) =
  ## Adds the shapes the nodes ``first ..< stop`` of ``doc`` draw, their
  ## values inheriting from ``base``; stops at ``svgShapeLimit`` shapes,
  ## ``svgUseExpansionLimit`` references followed or ``svgNodeVisitLimit``
  ## elements visited, in all. A definition (``svgDefinitionTags``) draws
  ## nothing where it is written. A ``<use>`` draws the element it refers
  ## to as its child, which inherits the ``use``'s values, its own winning
  ## (SVG 2 "The 'use' element",
  ## https://www.w3.org/TR/SVG2/struct.html#UseElement); a referenced
  ## ``<symbol>`` draws its content, which inherits the ``symbol``'s own
  ## values, and a referenced ``svgUnrenderedTags`` element draws nothing.
  ## A reference to an element whose content is being drawn for a ``use``
  ## (``state.expanding``), or to an element the ``use`` is inside, is
  ## circular -- an error in SVG -- and draws nothing.
  # The open containers, innermost last: the node just past each one's
  # content, and the values it has.
  var containers: seq[tuple[stop: int, values: array[SvgShapeProp, string]]] = @[]
  var index = first
  while index < stop:
    if result.len >= svgShapeLimit or state.visits >= svgNodeVisitLimit:
      return
    inc state.visits
    while containers.len > 0 and containers[^1].stop <= index:
      containers.setLen(containers.len - 1)
    let node = doc.nodes[index]
    if node.name in svgDefinitionTags:
      index = node.stop
      continue
    let isContainer = node.name in svgPaintContainers
    if not isContainer and node.name notin svgShapeTags and node.name != "use":
      inc index
      continue
    let values = inheriting(node.own,
      if containers.len > 0: containers[^1].values else: base)
    if node.name == "use":
      if state.uses >= svgUseExpansionLimit: return
      inc state.uses
      let target = doc.ids.getOrDefault(node.reference, -1)
      if target >= 0 and target notin state.expanding and
          not (target < index and index < doc.nodes[target].stop) and
          state.expanding.len < svgUseDepthLimit and
          doc.nodes[target].name notin svgUnrenderedTags:
        let referenced = doc.nodes[target]
        state.expanding.add target
        if referenced.name == "symbol":
          result.drawSvgNodes(doc, target + 1, referenced.stop,
            inheriting(referenced.own, values), state)
        else:
          result.drawSvgNodes(doc, target, referenced.stop, values, state)
        state.expanding.setLen(state.expanding.len - 1)
      # A use's own content draws nothing (SVG 2 "The 'use' element").
      index = node.stop
      continue
    if isContainer:
      containers.add (stop: node.stop, values: values)
    else:
      result.add SvgShape(tag: node.name, values: values)
    inc index

proc svgShapes*(svg: string): seq[SvgShape] =
  ## The drawn shapes of ``svg``, in drawing order (at most
  ## ``svgShapeLimit``, within the limits ``drawSvgNodes`` keeps), with the
  ## values of the inspector's properties each specifies or inherits from
  ## its container elements. ``svg`` may be a whole ``<svg>`` document or
  ## bare markup. Shapes inside a definition (``svgDefinitionTags``) are
  ## not drawn where they are written; a ``<use>`` draws the shapes of what
  ## it refers to there. The markup is read once (``parseSvgNodes``).
  let doc = parseSvgNodes(svg)
  var none: array[SvgShapeProp, string]
  var state = SvgExpansion()
  result.drawSvgNodes(doc, 0, doc.nodes.len, none, state)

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
  ## empty. Shapes inside a definition (``svgDefinitionTags``) are
  ## definitions, not objects, and have no row; each ``<use>`` outside one
  ## is a symbol use (editor spec "Symbols"), one row named "Symbol Use"
  ## unless it has a name of its own.
  var pathIdx = 0
  var rectIdx = 0
  var lineIdx = 0
  var circleIdx = 0
  var useIdx = 0
  for tag in svgTags(svg):
    if tag.closing or tag.inDefinition or
        (tag.name notin svgShapeTags and tag.name != "use"):
      continue
    let rawTag = tag.raw
    let tagName = tag.name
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
      of "use":
        inc useIdx
        result.add (if useIdx == 1: "Symbol Use" else: "Symbol Use " & $useIdx)
      else:
        result.add tagName.capitalizeAscii
    if result.len >= 8: break
