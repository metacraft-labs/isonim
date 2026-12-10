import std/tables
import unittest
import isonim/layout/flexbox
import isonim/layout/layout_engine
import isonim/testing/mock_dom

suite "Yoga Flexbox - Basic Layout":
  test "root node with fixed dimensions":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    root.calculateLayout(300, 200)
    let layout = root.getLayout()
    check layout.width == 300
    check layout.height == 200
    root.free()

  test "child positioned at origin":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    var child = newFlexNode()
    child.setWidth(100)
    child.setHeight(50)
    root.addChild(child)
    root.calculateLayout(300, 200)
    let cl = child.getLayout()
    check cl.width == 100
    check cl.height == 50
    check cl.x == 0
    check cl.y == 0
    root.free()

  test "column layout (default)":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    var c1 = newFlexNode()
    c1.setHeight(50)
    var c2 = newFlexNode()
    c2.setHeight(50)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 200)
    check c1.getLayout().y == 0
    check c2.getLayout().y == 50  # stacked below c1

  test "row layout":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(100)
    root.setFlexDirection(YGFlexDirection.Row)
    var c1 = newFlexNode()
    c1.setWidth(100)
    var c2 = newFlexNode()
    c2.setWidth(100)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 100)
    check c1.getLayout().x == 0
    check c2.getLayout().x == 100  # beside c1

  test "flex grow distributes space":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(100)
    root.setFlexDirection(YGFlexDirection.Row)
    var c1 = newFlexNode()
    c1.setFlexGrow(1)
    var c2 = newFlexNode()
    c2.setFlexGrow(2)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 100)
    check c1.getLayout().width == 100  # 1/3 of 300
    check c2.getLayout().width == 200  # 2/3 of 300

  test "padding offsets children":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    root.setPaddingAll(20)
    var child = newFlexNode()
    child.setWidth(100)
    child.setHeight(50)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().x == 20
    check child.getLayout().y == 20

  test "justify content center":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    root.setJustifyContent(YGJustify.Center)
    var child = newFlexNode()
    child.setWidth(100)
    child.setHeight(50)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().y == 75  # centered: (200-50)/2

  test "align items center":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    root.setAlignItems(YGAlign.Center)
    var child = newFlexNode()
    child.setWidth(100)
    child.setHeight(50)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().x == 100  # centered: (300-100)/2

  test "gap between children":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    root.setGap(10)
    var c1 = newFlexNode()
    c1.setHeight(50)
    var c2 = newFlexNode()
    c2.setHeight(50)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 200)
    check c1.getLayout().y == 0
    check c2.getLayout().y == 60  # 50 + 10 gap

  test "display none hides element":
    var root = newFlexNode()
    root.setWidth(300)
    root.setHeight(200)
    var c1 = newFlexNode()
    c1.setHeight(50)
    var c2 = newFlexNode()
    c2.setHeight(50)
    c2.setDisplay(YGDisplay.None)
    var c3 = newFlexNode()
    c3.setHeight(50)
    root.addChild(c1)
    root.addChild(c2)
    root.addChild(c3)
    root.calculateLayout(300, 200)
    check c3.getLayout().y == 50  # c2 hidden, c3 at y=50 not 100

suite "LayoutEngine - CSS-like styles":
  test "min-width: 0 removes an earlier minimum, so the item can shrink":
    # A renderer seeds a text view's `min-width` with its measured text
    # width; a view that may be narrower than its text (truncated) sets
    # `min-width: 0` afterwards, which in CSS means no minimum.
    # https://developer.mozilla.org/en-US/docs/Web/CSS/min-width
    let engine = newLayoutEngine()
    discard engine.registerNode(1)   # row
    discard engine.registerNode(2)   # shrinking text
    discard engine.registerNode(3)   # fixed control
    engine.addChild(1, 2)
    engine.addChild(1, 3)
    engine.setLayoutStyle(1, "flex-direction", "row")
    engine.setLayoutStyle(1, "width", "100")
    engine.setLayoutStyle(1, "height", "20")
    engine.setLayoutStyle(2, "flex-grow", "1")
    engine.setLayoutStyle(2, "flex-shrink", "1")
    engine.setLayoutStyle(2, "min-width", "80")
    engine.setLayoutStyle(3, "width", "60")
    engine.calculateLayout(100, 20)
    check engine.getLayout(2).width == 80     # the minimum holds
    engine.setLayoutStyle(2, "min-width", "0")
    engine.calculateLayout(100, 20)
    check engine.getLayout(2).width == 40     # 100 - 60: no minimum now
    check engine.getLayout(3).x == 40
    engine.freeAll()

# ---------------------------------------------------------------------------
# FlexNode setters: each one reaches the computed layout
# ---------------------------------------------------------------------------

proc fixedRoot(width, height: float;
               dir = YGFlexDirection.Column): FlexNode =
  result = newFlexNode()
  result.setWidth(width)
  result.setHeight(height)
  result.setFlexDirection(dir)

proc sizedNode(width, height: float): FlexNode =
  result = newFlexNode()
  if width > 0: result.setWidth(width)
  if height > 0: result.setHeight(height)

suite "Yoga Flexbox - FlexNode API":
  test "addChild appends in order and records the child":
    var root = fixedRoot(300, 200)
    var c1 = sizedNode(0, 50)
    var c2 = sizedNode(0, 50)
    var c3 = sizedNode(0, 50)
    root.addChild(c1)
    root.addChild(c2)
    root.addChild(c3)
    check root.childCount == 3
    check root.children.len == 3
    root.calculateLayout(300, 200)
    check c1.getLayout().y == 0
    check c2.getLayout().y == 50
    check c3.getLayout().y == 100

  test "min and max width bound a growing or fixed item":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    var grown = newFlexNode()
    grown.setFlexGrow(1)
    grown.setMaxWidth(120)
    var small = sizedNode(10, 0)
    small.setMinWidth(50)
    root.addChild(grown)
    root.addChild(small)
    root.calculateLayout(300, 100)
    check grown.getLayout().width == 120
    check small.getLayout().width == 50
    check small.getLayout().x == 120

  test "min and max height bound a growing or fixed item":
    var root = fixedRoot(100, 300)
    var grown = newFlexNode()
    grown.setFlexGrow(1)
    grown.setMaxHeight(40)
    var small = sizedNode(0, 10)
    small.setMinHeight(30)
    root.addChild(grown)
    root.addChild(small)
    root.calculateLayout(100, 300)
    check grown.getLayout().height == 40
    check small.getLayout().height == 30
    check small.getLayout().y == 40

  test "percent width and height are fractions of the parent":
    var root = fixedRoot(200, 80)
    var child = newFlexNode()
    child.setWidthPercent(50)
    child.setHeightPercent(25)
    root.addChild(child)
    root.calculateLayout(200, 80)
    check child.getLayout().width == 100
    check child.getLayout().height == 20

  test "align-self overrides the parent's align-items":
    var root = fixedRoot(300, 200)
    var child = sizedNode(100, 50)
    child.setAlignSelf(YGAlign.Center)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().x == 100

  test "flex-wrap moves an overflowing item to a new line, align-content places the lines":
    var root = fixedRoot(300, 200, YGFlexDirection.Row)
    root.setFlexWrap(YGWrap.Wrap)
    root.setAlignContent(YGAlign.Center)
    var c1 = sizedNode(200, 50)
    var c2 = sizedNode(200, 50)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 200)
    check c2.getLayout().x == 0
    check c1.getLayout().y == 50    # two 50-high lines centred in 200
    check c2.getLayout().y == 100

  test "an absolutely positioned item leaves the flow":
    var root = fixedRoot(300, 200)
    var floating = sizedNode(50, 50)
    floating.setPositionType(YGPositionType.Absolute)
    var inFlow = sizedNode(0, 50)
    root.addChild(floating)
    root.addChild(inFlow)
    root.calculateLayout(300, 200)
    check inFlow.getLayout().y == 0

  test "setPadding on one edge pads that edge only":
    var root = fixedRoot(300, 200)
    root.setPadding(YGEdge.Left, 30)
    var child = sizedNode(100, 50)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().x == 30
    check child.getLayout().y == 0

  test "setMargin on one edge and setMarginAll offset the item":
    var root = fixedRoot(300, 200)
    var top = sizedNode(100, 50)
    top.setMargin(YGEdge.Top, 10)
    var all = sizedNode(100, 50)
    all.setMarginAll(5)
    root.addChild(top)
    root.addChild(all)
    root.calculateLayout(300, 200)
    check top.getLayout().x == 0
    check top.getLayout().y == 10
    check all.getLayout().x == 5
    check all.getLayout().y == 65   # 10 + 50 + 5

  test "setGap(value) spaces items along a row too":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    root.setGap(10)
    var c1 = sizedNode(50, 0)
    var c2 = sizedNode(50, 0)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 100)
    check c2.getLayout().x == 60

  test "setGap with the row gutter leaves a single-line row unspaced":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    root.setGap(YGGutter.Row, 10)
    var c1 = sizedNode(50, 0)
    var c2 = sizedNode(50, 0)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(300, 100)
    check c2.getLayout().x == 50

  test "flex-shrink shrinks overflowing items":
    var root = fixedRoot(100, 50, YGFlexDirection.Row)
    var c1 = sizedNode(80, 0)
    c1.setFlexShrink(1)
    var c2 = sizedNode(80, 0)
    c2.setFlexShrink(1)
    root.addChild(c1)
    root.addChild(c2)
    root.calculateLayout(100, 50)
    check c1.getLayout().width == 50
    check c2.getLayout().width == 50

  test "setFlex makes an item take the free space":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    var flexible = newFlexNode()
    flexible.setFlex(1)
    var fixed = sizedNode(100, 0)
    root.addChild(flexible)
    root.addChild(fixed)
    root.calculateLayout(300, 100)
    check flexible.getLayout().width == 200
    check fixed.getLayout().x == 200

  test "a border offsets the children":
    var root = fixedRoot(300, 200)
    root.setBorderWidth(YGEdge.Left, 5)
    var child = sizedNode(100, 50)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().x == 5

  test "setDirection RTL lays a row out from the right":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    root.setDirection(YGDirection.RTL)
    var child = sizedNode(100, 0)
    root.addChild(child)
    root.calculateLayout(300, 100)
    check child.getLayout().x == 200

  test "calculateLayout honours the direction it is given":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    var child = sizedNode(100, 0)
    root.addChild(child)
    root.calculateLayout(300, 100, YGDirection.RTL)
    check child.getLayout().x == 200
    root.calculateLayout(300, 100)
    check child.getLayout().x == 0

  test "getLayout reports x and y separately":
    var root = fixedRoot(300, 200)
    var child = sizedNode(100, 50)
    child.setMargin(YGEdge.Left, 10)
    child.setMargin(YGEdge.Top, 30)
    root.addChild(child)
    root.calculateLayout(300, 200)
    check child.getLayout().x == 10
    check child.getLayout().y == 30

# ---------------------------------------------------------------------------
# LayoutEngine: the tree, the CSS-like style mapping and the read-outs
# ---------------------------------------------------------------------------

proc engineWith(count: int): LayoutEngine =
  ## An engine with views 1..count registered; view 1 is the root.
  result = newLayoutEngine()
  for h in 1 .. count:
    discard result.registerNode(int64(h))

proc styleAll(engine: LayoutEngine; handle: int64;
              styles: openArray[(string, string)]) =
  for (prop, value) in styles:
    engine.setLayoutStyle(handle, prop, value)

suite "LayoutEngine - tree":
  test "registerNode returns consecutive indices":
    let engine = newLayoutEngine()
    check engine.registerNode(10) == 0
    check engine.registerNode(20) == 1
    check engine.registerNode(30) == 2
    engine.freeAll()

  test "addChild appends in order and records the parent":
    let engine = engineWith(3)
    engine.styleAll(1, {"width": "100", "height": "200"})
    engine.styleAll(2, {"height": "50"})
    engine.styleAll(3, {"height": "50"})
    engine.addChild(1, 2)
    engine.addChild(1, 3)
    engine.calculateLayout(100, 200)
    check engine.getLayout(2).y == 0
    check engine.getLayout(3).y == 50
    check engine.nodes[0].children == @[1, 2]
    check engine.parentIndex(2) == 0
    check engine.parentIndex(0) == -1
    engine.freeAll()

  test "addChild with an unregistered view does nothing":
    let engine = engineWith(2)
    engine.addChild(1, 99)
    engine.addChild(99, 2)
    check engine.nodes[0].children.len == 0
    check engine.parentIndex(1) == -1
    engine.freeAll()

  test "removeChild takes the view out of the layout and the tree":
    let engine = engineWith(3)
    engine.styleAll(1, {"width": "100", "height": "200"})
    engine.styleAll(2, {"height": "50"})
    engine.styleAll(3, {"height": "50"})
    engine.addChild(1, 2)
    engine.addChild(1, 3)
    engine.removeChild(1, 2)
    engine.calculateLayout(100, 200)
    check engine.getLayout(3).y == 0
    check engine.nodes[0].children == @[2]
    check engine.parentIndex(1) == -1
    engine.freeAll()

  test "insertChildBefore puts the view before the reference":
    let engine = engineWith(4)
    engine.styleAll(1, {"width": "100", "height": "200"})
    for h in 2'i64 .. 4'i64:
      engine.styleAll(h, {"height": "50"})
    engine.addChild(1, 2)
    engine.addChild(1, 3)
    engine.insertChildBefore(1, 4, 3)
    engine.calculateLayout(100, 200)
    check engine.getLayout(2).y == 0
    check engine.getLayout(4).y == 50
    check engine.getLayout(3).y == 100
    check engine.nodes[0].children == @[1, 3, 2]
    engine.freeAll()

  test "insertChildBefore appends when the reference is not a child":
    let engine = engineWith(5)
    engine.styleAll(1, {"width": "100", "height": "200"})
    for h in 2'i64 .. 4'i64:
      engine.styleAll(h, {"height": "50"})
    engine.addChild(1, 2)
    engine.insertChildBefore(1, 3, 99)  # reference never registered
    engine.insertChildBefore(1, 4, 5)   # reference registered, elsewhere
    engine.calculateLayout(100, 200)
    check engine.getLayout(2).y == 0
    check engine.getLayout(3).y == 50
    check engine.getLayout(4).y == 100
    check engine.nodes[0].children == @[1, 2, 3]
    engine.freeAll()

  test "calculateLayout on an empty engine does nothing":
    let engine = newLayoutEngine()
    engine.calculateLayout(100, 100)
    check engine.allLayouts().len == 0

  test "getLayout of an unregistered view is all zero":
    let engine = engineWith(1)
    engine.styleAll(1, {"width": "100", "height": "100"})
    engine.calculateLayout(100, 100)
    check engine.getLayout(42) == LayoutResult()
    engine.freeAll()

  test "getLayout and allLayouts report each view's frame":
    let engine = engineWith(2)
    engine.styleAll(1, {"width": "300", "height": "200"})
    engine.styleAll(2, {"width": "100", "height": "50",
                        "margin-left": "10", "margin-top": "30"})
    engine.addChild(1, 2)
    engine.calculateLayout(300, 200)
    let expected = LayoutResult(x: 10, y: 30, width: 100, height: 50)
    check engine.getLayout(2) == expected
    let all = engine.allLayouts()
    check all.len == 2
    check all[0].handle == 1
    check all[0].layout == LayoutResult(x: 0, y: 0, width: 300, height: 200)
    check all[1].handle == 2
    check all[1].layout == expected
    engine.freeAll()

  test "allLayoutsFlipped measures y from the bottom of the parent":
    let engine = engineWith(3)
    engine.styleAll(1, {"width": "100", "height": "200"})
    engine.styleAll(2, {"height": "50", "padding-top": "10"})
    engine.styleAll(3, {"height": "20"})
    engine.addChild(1, 2)
    engine.addChild(2, 3)
    engine.calculateLayout(100, 200)
    let flipped = engine.allLayoutsFlipped(500)
    check flipped.len == 3
    check flipped[0].handle == 1
    check flipped[0].layout.y == 300   # 500 - 0 - 200, in the window
    check flipped[1].handle == 2
    check flipped[1].layout.y == 150   # 200 - 0 - 50
    check flipped[2].handle == 3
    check flipped[2].layout.y == 20    # 50 - 10 - 20
    check flipped[2].layout.height == 20
    engine.freeAll()

  test "freeAll empties the engine, which can be used again":
    let engine = engineWith(3)
    engine.addChild(1, 2)
    engine.freeAll()
    check engine.registerNode(7) == 0
    check engine.allLayouts().len == 1
    check engine.getLayout(1) == LayoutResult()
    engine.freeAll()

const noStyles: seq[(string, string)] = @[]

proc rowOfTwo(rootStyles, firstStyles,
              secondStyles: openArray[(string, string)]): LayoutEngine =
  ## View 1 (300 x 100) holding views 2 and 3, laid out at 300 x 100.
  result = engineWith(3)
  result.styleAll(1, {"width": "300", "height": "100"})
  result.styleAll(1, rootStyles)
  result.styleAll(2, firstStyles)
  result.styleAll(3, secondStyles)
  result.addChild(1, 2)
  result.addChild(1, 3)
  result.calculateLayout(300, 100)

suite "LayoutEngine - style values":
  test "px and dp units are stripped":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"width": "100px"}, {"width": "40dp"})
    check engine.getLayout(2).width == 100
    check engine.getLayout(3).width == 40
    engine.freeAll()

  test "a leading + or . still parses as a number":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"width": "+100"}, {"flex-grow": ".5"})
    check engine.getLayout(2).width == 100
    check engine.getLayout(3).width == 100   # .5 of the 200 left, alone
    engine.freeAll()

  test "a value that is not a number leaves the earlier value":
    # Empty, a keyword, `inf` and a number with trailing junk are all
    # rejected, so the padding and minimum set before stay in force.
    for bad in ["", "auto", "inf", "1o"]:
      let engine = engineWith(2)
      engine.styleAll(1, {"width": "300", "height": "100",
                          "flex-direction": "row", "padding": "10"})
      engine.styleAll(2, {"width": "20", "min-width": "50"})
      engine.addChild(1, 2)
      engine.setLayoutStyle(1, "padding", bad)
      engine.setLayoutStyle(2, "min-width", bad)
      engine.setLayoutStyle(1, "width", bad)
      engine.calculateLayout(300, 100)
      checkpoint "value: '" & bad & "'"
      check engine.getLayout(1).width == 300
      check engine.getLayout(2).x == 10
      check engine.getLayout(2).y == 10
      check engine.getLayout(2).width == 50
      engine.freeAll()

  test "a style for an unregistered view is ignored":
    let engine = engineWith(1)
    engine.setLayoutStyle(99, "width", "10")
    engine.setLayoutStyle(1, "width", "100")
    engine.setLayoutStyle(1, "height", "100")
    engine.calculateLayout(300, 300)
    check engine.getLayout(1).width == 100
    engine.freeAll()

  test "visual-only properties do not change the layout":
    let engine = rowOfTwo({"flex-direction": "row"},
      {"width": "100", "border-radius": "8", "background-color": "red",
       "color": "blue", "font-size": "20", "border-color": "green",
       "font-weight": "bold", "text-decoration": "underline",
       "opacity": "0.5"},
      {"width": "50"})
    check engine.getLayout(2) == LayoutResult(x: 0, y: 0, width: 100, height: 100)
    check engine.getLayout(3).x == 100
    engine.freeAll()

suite "LayoutEngine - box properties":
  test "height sets the view height":
    let engine = rowOfTwo({"flex-direction": "row", "align-items": "flex-start"},
                          {"width": "50", "height": "30"}, {"width": "50"})
    check engine.getLayout(2).height == 30
    engine.freeAll()

  test "width: 0 replaces an earlier width, as in CSS":
    # 0 is a valid width in CSS, as it is a valid min-width: it must not be
    # dropped like a value that is not a number, which would leave the view
    # at its earlier width.
    # https://developer.mozilla.org/en-US/docs/Web/CSS/width
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"width": "100"}, {"width": "50"})
    check engine.getLayout(2).width == 100
    check engine.getLayout(3).x == 100
    engine.setLayoutStyle(2, "width", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).width == 0
    check engine.getLayout(3).x == 0
    engine.freeAll()

  test "height: 0 replaces an earlier height, as in CSS":
    let engine = rowOfTwo(noStyles, {"height": "30"}, {"height": "20"})
    check engine.getLayout(2).height == 30
    check engine.getLayout(3).y == 30
    engine.setLayoutStyle(2, "height", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).height == 0
    check engine.getLayout(3).y == 0
    engine.freeAll()

  test "min-height holds, and min-height: 0 removes it":
    let engine = rowOfTwo(noStyles, {"height": "10", "min-height": "30"},
                          {"height": "10"})
    check engine.getLayout(2).height == 30
    check engine.getLayout(3).y == 30
    engine.setLayoutStyle(2, "min-height", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).height == 10
    engine.freeAll()

  test "max-width and max-height cap a growing view":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"flex-grow": "1", "max-width": "120"},
                          {"flex-grow": "1", "max-height": "40"})
    check engine.getLayout(2).width == 120
    check engine.getLayout(3).height == 40
    engine.freeAll()

  test "max-width: 0 caps a growing view at 0, as in CSS":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"flex-grow": "1", "max-width": "120"},
                          {"width": "50"})
    check engine.getLayout(2).width == 120
    check engine.getLayout(3).x == 120
    engine.setLayoutStyle(2, "max-width", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).width == 0
    check engine.getLayout(3).x == 0
    engine.freeAll()

  test "max-height: 0 caps a growing view at 0, as in CSS":
    let engine = rowOfTwo(noStyles, {"flex-grow": "1", "max-height": "40"},
                          {"height": "20"})
    check engine.getLayout(2).height == 40
    check engine.getLayout(3).y == 40
    engine.setLayoutStyle(2, "max-height", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).height == 0
    check engine.getLayout(3).y == 0
    engine.freeAll()

  test "padding on all edges, and padding: 0 removes it":
    let engine = rowOfTwo({"padding": "10"}, {"height": "20"}, noStyles)
    check engine.getLayout(2) == LayoutResult(x: 10, y: 10, width: 280, height: 20)
    engine.setLayoutStyle(1, "padding", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2) == LayoutResult(x: 0, y: 0, width: 300, height: 20)
    # -0 is zero too.
    engine.setLayoutStyle(1, "padding", "10")
    engine.setLayoutStyle(1, "padding", "-0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2) == LayoutResult(x: 0, y: 0, width: 300, height: 20)
    engine.freeAll()

  test "each padding edge pads only its own side":
    let engine = rowOfTwo({"padding-left": "5", "padding-right": "15",
                           "padding-top": "7", "padding-bottom": "13"},
                          {"height": "20"}, {"height": "30"})
    # Content box: x 5 .. 285, y 7 .. 87.
    check engine.getLayout(2) == LayoutResult(x: 5, y: 7, width: 280, height: 20)
    check engine.getLayout(3) == LayoutResult(x: 5, y: 27, width: 280, height: 30)
    # Packed at the end, the stack of 50 ends at 87.
    engine.setLayoutStyle(1, "justify-content", "flex-end")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).y == 37
    check engine.getLayout(3).y == 57
    engine.freeAll()

  test "margin on all edges, and margin: 0 removes it":
    let engine = rowOfTwo(noStyles, {"height": "20", "margin": "10"}, {"height": "20"})
    check engine.getLayout(2) == LayoutResult(x: 10, y: 10, width: 280, height: 20)
    check engine.getLayout(3).y == 40
    engine.setLayoutStyle(2, "margin", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2) == LayoutResult(x: 0, y: 0, width: 300, height: 20)
    engine.freeAll()

  test "each margin edge offsets only its own side":
    let engine = rowOfTwo(noStyles,
                          {"height": "20", "margin-left": "5",
                           "margin-right": "15", "margin-top": "7",
                           "margin-bottom": "13"},
                          {"height": "30"})
    check engine.getLayout(2) == LayoutResult(x: 5, y: 7, width: 280, height: 20)
    check engine.getLayout(3).y == 40   # 7 + 20 + 13
    # Packed at the end, the stack (7 + 20 + 13 + 30 = 70) ends at 100.
    engine.setLayoutStyle(1, "justify-content", "flex-end")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).y == 37
    check engine.getLayout(3).y == 70
    engine.freeAll()

  test "gap spaces the items of a row":
    let engine = rowOfTwo({"flex-direction": "row", "gap": "10"},
                          {"width": "50"}, {"width": "50"})
    check engine.getLayout(3).x == 60
    engine.freeAll()

  test "gap spaces the items of a column":
    let engine = rowOfTwo({"gap": "10"}, {"height": "20"}, {"height": "20"})
    check engine.getLayout(3).y == 30
    engine.freeAll()

suite "LayoutEngine - flex properties":
  test "flex-direction row, row-reverse, column-reverse and column":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"width": "50", "height": "20"},
                          {"width": "50", "height": "20"})
    check engine.getLayout(3).x == 50
    engine.setLayoutStyle(1, "flex-direction", "row-reverse")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 250
    check engine.getLayout(3).x == 200
    engine.setLayoutStyle(1, "flex-direction", "column-reverse")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).y == 80
    check engine.getLayout(3).y == 60
    engine.setLayoutStyle(1, "flex-direction", "column")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2) == LayoutResult(x: 0, y: 0, width: 50, height: 20)
    check engine.getLayout(3) == LayoutResult(x: 0, y: 20, width: 50, height: 20)
    engine.freeAll()

  test "flex makes a view take the free space":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"flex": "1"}, {"width": "100"})
    check engine.getLayout(2).width == 200
    engine.freeAll()

  test "flex: 0 replaces an earlier flex, so the view takes no free space":
    # In CSS `flex: 0` is `flex: 0 1 0%`: the view does not grow.
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"flex": "1"}, {"width": "100"})
    check engine.getLayout(2).width == 200
    check engine.getLayout(3).x == 200
    engine.setLayoutStyle(2, "flex", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).width == 0
    check engine.getLayout(3).x == 0
    engine.freeAll()

  test "flex-shrink shrinks, and flex-shrink: 0 stops it":
    let engine = rowOfTwo({"flex-direction": "row"},
                          {"width": "200", "flex-shrink": "1"},
                          {"width": "200", "flex-shrink": "1"})
    check engine.getLayout(2).width == 150
    engine.setLayoutStyle(2, "flex-shrink", "0")
    engine.setLayoutStyle(3, "flex-shrink", "0")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).width == 200
    check engine.getLayout(3).x == 200
    engine.freeAll()

  test "flex-wrap wrap, then nowrap":
    let engine = rowOfTwo({"flex-direction": "row", "flex-wrap": "wrap"},
                          {"width": "200", "height": "30"},
                          {"width": "200", "height": "30"})
    check engine.getLayout(3).x == 0
    check engine.getLayout(3).y == 30
    engine.setLayoutStyle(1, "flex-wrap", "nowrap")
    engine.calculateLayout(300, 100)
    check engine.getLayout(3).x == 200
    check engine.getLayout(3).y == 0
    engine.freeAll()

  test "align-items: center, start, end, stretch":
    let engine = rowOfTwo({"align-items": "center"},
                          {"width": "100", "height": "20"}, {"height": "20"})
    check engine.getLayout(2).x == 100
    check engine.getLayout(3).width == 0
    engine.setLayoutStyle(1, "align-items", "end")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 200
    engine.setLayoutStyle(1, "align-items", "start")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 0
    engine.setLayoutStyle(1, "align-items", "stretch")
    engine.calculateLayout(300, 100)
    check engine.getLayout(3).width == 300
    engine.freeAll()

  test "align-self: center, end, auto":
    let engine = rowOfTwo({"align-items": "flex-start"},
                          {"width": "100", "height": "20", "align-self": "center"},
                          {"width": "100", "height": "20", "align-self": "end"})
    check engine.getLayout(2).x == 100
    check engine.getLayout(3).x == 200
    engine.setLayoutStyle(2, "align-self", "auto")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 0
    engine.freeAll()

  test "justify-content: center, end and the space-* distributions":
    let engine = rowOfTwo({"flex-direction": "row", "justify-content": "center"},
                          {"width": "60"}, {"width": "60"})
    check engine.getLayout(2).x == 90
    engine.setLayoutStyle(1, "justify-content", "end")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 180
    engine.setLayoutStyle(1, "justify-content", "space-between")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 0
    check engine.getLayout(3).x == 240
    engine.setLayoutStyle(1, "justify-content", "space-around")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 45    # 180 / 4 on each side of each item
    engine.setLayoutStyle(1, "justify-content", "space-evenly")
    engine.calculateLayout(300, 100)
    check engine.getLayout(2).x == 60    # 180 / 3 between and around
    engine.freeAll()

  test "display: none hides a view, display: flex shows it again":
    let engine = rowOfTwo(noStyles, {"height": "20", "display": "none"},
                          {"height": "20"})
    check engine.getLayout(3).y == 0
    engine.setLayoutStyle(2, "display", "flex")
    engine.calculateLayout(300, 100)
    check engine.getLayout(3).y == 20
    engine.freeAll()

  test "position: absolute takes a view out of the flow, relative puts it back":
    let engine = rowOfTwo(noStyles, {"height": "20", "position": "absolute"},
                          {"height": "20"})
    check engine.getLayout(3).y == 0
    engine.setLayoutStyle(2, "position", "relative")
    engine.calculateLayout(300, 100)
    check engine.getLayout(3).y == 20
    engine.freeAll()

suite "LayoutEngine - renderer helpers":
  test "styledElement, styledTextNode and styledAppend drive both trees":
    let r = MockRenderer()
    let engine = newLayoutEngine()
    let root = styledElement[MockRenderer, MockNode](r, "div", engine,
      {"width": "200", "height": "100", "padding": "10"})
    let label = styledTextNode[MockRenderer, MockNode](r, "hello", engine,
      {"height": "30"})
    styledAppend[MockRenderer, MockNode](r, root, label, engine)
    check root.styles["padding"] == "10"
    check label.styles["height"] == "30"
    check root.children.len == 1
    check root.children[0] == label
    engine.calculateLayout(200, 100)
    let handle = cast[int64](cast[pointer](label))
    check engine.getLayout(handle) ==
      LayoutResult(x: 10, y: 10, width: 180, height: 30)
    engine.freeAll()
