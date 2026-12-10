import unittest
import isonim/layout/flexbox
import isonim/layout/layout_engine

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
# FlexNode API: every style setter reaches the computed layout.
# ---------------------------------------------------------------------------

proc fixedRoot(w, h: float; dir = YGFlexDirection.Column): FlexNode =
  result = newFlexNode()
  result.setWidth(w)
  result.setHeight(h)
  result.setFlexDirection(dir)

proc sizedChild(w, h: float): FlexNode =
  result = newFlexNode()
  if w >= 0: result.setWidth(w)
  if h >= 0: result.setHeight(h)

suite "Yoga Flexbox - FlexNode setters":
  test "addChild keeps the children in order and counts them":
    var root = fixedRoot(300, 200)
    let c1 = sizedChild(10, 10)
    let c2 = sizedChild(20, 20)
    root.addChild(c1)
    root.addChild(c2)
    check root.childCount == 2
    check root.children.len == 2
    check root.children[0].ygNode == c1.ygNode
    check root.children[1].ygNode == c2.ygNode
    root.free()

  test "min and max sizes bound the given size":
    var root = fixedRoot(300, 300)
    root.setAlignItems(YGAlign.FlexStart)
    let grows = sizedChild(50, 20)
    grows.setMinWidth(100)
    let capped = sizedChild(200, 20)
    capped.setMaxWidth(120)
    let tall = sizedChild(20, 10)
    tall.setMinHeight(40)
    let short = sizedChild(20, 90)
    short.setMaxHeight(30)
    for c in [grows, capped, tall, short]: root.addChild(c)
    root.calculateLayout(300, 300)
    check grows.getLayout().width == 100
    check capped.getLayout().width == 120
    check tall.getLayout().height == 40
    check short.getLayout().height == 30
    root.free()

  test "percent sizes are relative to the parent":
    var root = fixedRoot(300, 200)
    root.setAlignItems(YGAlign.FlexStart)
    let c = newFlexNode()
    c.setWidthPercent(50)
    c.setHeightPercent(25)
    root.addChild(c)
    root.calculateLayout(300, 200)
    check c.getLayout().width == 150
    check c.getLayout().height == 50
    root.free()

  test "align-self overrides the parent's align-items":
    var root = fixedRoot(300, 200)
    let c = sizedChild(100, 50)
    c.setAlignSelf(YGAlign.Center)
    root.addChild(c)
    root.calculateLayout(300, 200)
    check c.getLayout().x == 100
    root.free()

  test "flex-wrap moves an overflowing item to the next line":
    var root = fixedRoot(300, 200, YGFlexDirection.Row)
    root.setFlexWrap(YGWrap.Wrap)
    let a = sizedChild(120, 50)
    let b = sizedChild(120, 50)
    let c = sizedChild(120, 50)
    for n in [a, b, c]: root.addChild(n)
    root.calculateLayout(300, 200)
    check c.getLayout().x == 0
    check c.getLayout().y == 50
    root.free()

  test "flex-wrap reverse stacks the lines from the cross end":
    var root = fixedRoot(300, 200, YGFlexDirection.Row)
    root.setFlexWrap(YGWrap.WrapReverse)
    let a = sizedChild(120, 50)
    let b = sizedChild(120, 50)
    let c = sizedChild(120, 50)
    for n in [a, b, c]: root.addChild(n)
    root.calculateLayout(300, 200)
    check a.getLayout().y == 150
    check c.getLayout().y == 100
    root.free()

  test "align-content places the wrapped lines":
    var root = fixedRoot(300, 200, YGFlexDirection.Row)
    root.setFlexWrap(YGWrap.Wrap)
    root.setAlignContent(YGAlign.FlexEnd)
    let a = sizedChild(120, 50)
    let b = sizedChild(120, 50)
    let c = sizedChild(120, 50)
    for n in [a, b, c]: root.addChild(n)
    root.calculateLayout(300, 200)
    check a.getLayout().y == 100
    check c.getLayout().y == 150
    root.free()

  test "an absolutely positioned child takes no room in the flow":
    var root = fixedRoot(300, 200)
    let a = sizedChild(100, 50)
    a.setPositionType(YGPositionType.Absolute)
    let b = sizedChild(100, 50)
    root.addChild(a)
    root.addChild(b)
    root.calculateLayout(300, 200)
    check b.getLayout().y == 0
    root.free()

  test "setPadding pads only the given edge":
    var root = fixedRoot(300, 200)
    root.setPadding(YGEdge.Top, 20)
    let c = sizedChild(100, 50)
    root.addChild(c)
    root.calculateLayout(300, 200)
    check c.getLayout().x == 0
    check c.getLayout().y == 20
    root.free()

  test "setPadding(Left) pads the left edge":
    var root = fixedRoot(300, 200)
    root.setPadding(YGEdge.Left, 15)
    let c = sizedChild(100, 50)
    root.addChild(c)
    root.calculateLayout(300, 200)
    check c.getLayout().x == 15
    check c.getLayout().y == 0
    root.free()

  test "setMargin offsets only the given edge; setMarginAll every edge":
    var root = fixedRoot(300, 200)
    root.setAlignItems(YGAlign.FlexStart)
    let a = sizedChild(100, 50)
    a.setMargin(YGEdge.Left, 10)
    let b = sizedChild(100, 50)
    b.setMarginAll(7)
    root.addChild(a)
    root.addChild(b)
    root.calculateLayout(300, 200)
    check a.getLayout().x == 10
    check a.getLayout().y == 0
    check b.getLayout().x == 7
    check b.getLayout().y == 57
    root.free()

  test "setGap applies to its gutter only, and to both without one":
    var rowGapOnly = fixedRoot(300, 100, YGFlexDirection.Row)
    rowGapOnly.setGap(YGGutter.Row, 10)
    let a1 = sizedChild(100, 50)
    let a2 = sizedChild(100, 50)
    rowGapOnly.addChild(a1)
    rowGapOnly.addChild(a2)
    rowGapOnly.calculateLayout(300, 100)
    check a2.getLayout().x == 100   # row-gap does not separate items of a row

    var colGap = fixedRoot(300, 100, YGFlexDirection.Row)
    colGap.setGap(YGGutter.Column, 10)
    let b1 = sizedChild(100, 50)
    let b2 = sizedChild(100, 50)
    colGap.addChild(b1)
    colGap.addChild(b2)
    colGap.calculateLayout(300, 100)
    check b2.getLayout().x == 110

    var both = fixedRoot(300, 100, YGFlexDirection.Row)
    both.setGap(10)
    let c1 = sizedChild(100, 50)
    let c2 = sizedChild(100, 50)
    both.addChild(c1)
    both.addChild(c2)
    both.calculateLayout(300, 100)
    check c2.getLayout().x == 110
    rowGapOnly.free()
    colGap.free()
    both.free()

  test "setFlexShrink shrinks overflowing items":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    let a = sizedChild(200, 50)
    a.setFlexShrink(1)
    let b = sizedChild(200, 50)
    b.setFlexShrink(1)
    root.addChild(a)
    root.addChild(b)
    root.calculateLayout(300, 100)
    check a.getLayout().width == 150
    check b.getLayout().width == 150
    root.free()

  test "setFlex grows from a zero basis, unlike flex-grow alone":
    var root = fixedRoot(300, 100, YGFlexDirection.Row)
    let a = sizedChild(100, 50)
    a.setFlex(1)
    let b = sizedChild(-1, 50)
    b.setFlex(1)
    root.addChild(a)
    root.addChild(b)
    root.calculateLayout(300, 100)
    check a.getLayout().width == 150
    check b.getLayout().width == 150
    root.free()

  test "a border offsets the content like padding":
    var root = fixedRoot(300, 200)
    root.setBorderWidth(YGEdge.Left, 10)
    let c = sizedChild(100, 50)
    root.addChild(c)
    root.calculateLayout(300, 200)
    check c.getLayout().x == 10
    root.free()

  test "RTL direction lays a row out from the right":
    var byArg = fixedRoot(300, 100, YGFlexDirection.Row)
    let a = sizedChild(100, 50)
    byArg.addChild(a)
    byArg.calculateLayout(300, 100, YGDirection.RTL)
    check a.getLayout().x == 200

    var byStyle = fixedRoot(300, 100, YGFlexDirection.Row)
    byStyle.setDirection(YGDirection.RTL)
    let b = sizedChild(100, 50)
    byStyle.addChild(b)
    byStyle.calculateLayout(300, 100)
    check b.getLayout().x == 200
    byArg.free()
    byStyle.free()

  test "a root without a size fills the available width and height":
    var root = newFlexNode()
    root.calculateLayout(300, 200)
    check root.getLayout().width == 300
    check root.getLayout().height == 200
    root.free()

# ---------------------------------------------------------------------------
# LayoutEngine: tree edits, CSS-like styles and computed frames.
# ---------------------------------------------------------------------------

proc engineWith(handles: openArray[int64]): LayoutEngine =
  result = newLayoutEngine()
  for h in handles: discard result.registerNode(h)

proc ys(engine: LayoutEngine; handles: openArray[int64]): seq[float] =
  for h in handles: result.add engine.getLayout(h).y

proc xs(engine: LayoutEngine; handles: openArray[int64]): seq[float] =
  for h in handles: result.add engine.getLayout(h).x

proc column(engine: LayoutEngine; root: int64; kids: openArray[int64];
            w = 300.0; h = 200.0; kidW = 100.0; kidH = 50.0) =
  engine.setLayoutStyle(root, "width", $w)
  engine.setLayoutStyle(root, "height", $h)
  for k in kids:
    engine.setLayoutStyle(k, "width", $kidW)
    engine.setLayoutStyle(k, "height", $kidH)
    engine.addChild(root, k)

proc row(engine: LayoutEngine; root: int64; kids: openArray[int64];
         w = 300.0; h = 100.0; kidW = 50.0; kidH = 50.0) =
  engine.column(root, kids, w, h, kidW, kidH)
  engine.setLayoutStyle(root, "flex-direction", "row")

suite "LayoutEngine - tree":
  test "registerNode returns the node's index":
    let engine = newLayoutEngine()
    check engine.registerNode(10) == 0
    check engine.registerNode(20) == 1
    check engine.registerNode(30) == 2
    engine.freeAll()

  test "addChild and the tree edits ignore handles that are not registered":
    let engine = engineWith([1'i64, 2])
    engine.column(1, [2'i64])
    engine.addChild(1, 99)
    engine.addChild(99, 2)
    engine.removeChild(1, 99)
    engine.removeChild(99, 2)
    engine.insertChildBefore(99, 2, 2)
    engine.calculateLayout(300, 200)
    check engine.getLayout(2).y == 0
    check engine.nodes[0].children == @[1]
    engine.freeAll()

  test "parentIndex follows addChild and is -1 for the root":
    let engine = engineWith([1'i64, 2, 3])
    engine.addChild(1, 2)
    engine.addChild(2, 3)
    check engine.parentIndex(0) == -1
    check engine.parentIndex(1) == 0
    check engine.parentIndex(2) == 1
    engine.freeAll()

  test "removeChild takes the child out of the flow and the tree":
    let engine = engineWith([1'i64, 2, 3, 4])
    engine.column(1, [2'i64, 3, 4])
    engine.removeChild(1, 3)
    engine.calculateLayout(300, 200)
    check engine.ys([2'i64, 4]) == @[0.0, 50.0]
    check engine.nodes[0].children == @[1, 3]
    check engine.parentIndex(2) == -1
    engine.freeAll()

  test "removeChild of the first child keeps the others in order":
    let engine = engineWith([1'i64, 2, 3, 4])
    engine.column(1, [2'i64, 3, 4])
    engine.removeChild(1, 2)
    engine.calculateLayout(300, 200)
    check engine.ys([3'i64, 4]) == @[0.0, 50.0]
    check engine.nodes[0].children == @[2, 3]
    engine.freeAll()

  test "insertChildBefore places the child before the reference":
    let engine = engineWith([1'i64, 2, 3, 4, 5])
    engine.column(1, [2'i64, 3])
    engine.setLayoutStyle(4, "height", "50")
    engine.setLayoutStyle(5, "height", "50")
    engine.insertChildBefore(1, 4, 3)   # 2, 4, 3
    engine.insertChildBefore(1, 5, 3)   # 2, 4, 5, 3
    engine.calculateLayout(300, 200)
    check engine.ys([2'i64, 4, 5, 3]) == @[0.0, 50.0, 100.0, 150.0]
    check engine.nodes[0].children == @[1, 3, 4, 2]
    check engine.parentIndex(4) == 0
    engine.freeAll()

  test "insertChildBefore before the first child puts it first":
    let engine = engineWith([1'i64, 2, 3])
    engine.column(1, [2'i64])
    engine.setLayoutStyle(3, "height", "50")
    engine.insertChildBefore(1, 3, 2)
    engine.calculateLayout(300, 200)
    check engine.ys([3'i64, 2]) == @[0.0, 50.0]
    engine.freeAll()

  test "insertChildBefore appends when the reference is not a child":
    let engine = engineWith([1'i64, 2, 3, 4, 5])
    engine.column(1, [2'i64, 3])
    engine.setLayoutStyle(4, "height", "50")
    engine.setLayoutStyle(5, "height", "50")
    engine.insertChildBefore(1, 4, 5)    # registered, but not a child of 1
    engine.insertChildBefore(1, 5, 999)  # not registered at all
    engine.calculateLayout(300, 200)
    check engine.ys([2'i64, 3, 4, 5]) == @[0.0, 50.0, 100.0, 150.0]
    check engine.nodes[0].children == @[1, 2, 3, 4]
    engine.freeAll()

  test "freeAll forgets every node, and the engine can be used again":
    let engine = engineWith([1'i64, 2])
    engine.column(1, [2'i64])
    engine.calculateLayout(300, 200)
    engine.freeAll()
    check engine.nodes.len == 0
    check engine.allLayouts().len == 0
    discard engine.registerNode(7)
    discard engine.registerNode(8)
    engine.column(7, [8'i64], w = 120, h = 80, kidW = 30, kidH = 20)
    engine.setLayoutStyle(1, "width", "999")   # a forgotten handle: no effect
    engine.calculateLayout(400, 400)
    check engine.getLayout(7).width == 120
    check engine.getLayout(8).width == 30
    check engine.getLayout(1) == LayoutResult()
    engine.freeAll()

suite "LayoutEngine - results":
  test "calculateLayout on an empty engine does nothing":
    let engine = newLayoutEngine()
    engine.calculateLayout(300, 200)
    check engine.allLayouts().len == 0

  test "the root fills the available size when it has none of its own":
    let engine = engineWith([1'i64])
    engine.calculateLayout(300, 200)
    check engine.getLayout(1).width == 300
    check engine.getLayout(1).height == 200
    engine.freeAll()

  test "getLayout of an unknown handle is all zero":
    let engine = engineWith([1'i64])
    engine.calculateLayout(300, 200)
    check engine.getLayout(42) == LayoutResult()
    engine.freeAll()

  test "allLayouts lists every view with its handle and frame":
    let engine = engineWith([1'i64, 2, 3])
    engine.column(1, [2'i64, 3], kidW = 100, kidH = 40)
    engine.calculateLayout(300, 200)
    let all = engine.allLayouts()
    check all.len == 3
    check all[0].handle == 1
    check all[0].layout == LayoutResult(x: 0, y: 0, width: 300, height: 200)
    check all[1].handle == 2
    check all[1].layout == LayoutResult(x: 0, y: 0, width: 100, height: 40)
    check all[2].handle == 3
    check all[2].layout == LayoutResult(x: 0, y: 40, width: 100, height: 40)
    engine.freeAll()

  test "allLayoutsFlipped measures y up from the bottom of the parent":
    # A 300x200 root in an 844-high window, a 100x40 child 10 from the root's
    # top, and a 20x10 grandchild 5 from the child's top.
    let engine = engineWith([1'i64, 2, 3])
    engine.setLayoutStyle(1, "width", "300")
    engine.setLayoutStyle(1, "height", "200")
    engine.setLayoutStyle(1, "padding-top", "10")
    engine.setLayoutStyle(2, "width", "100")
    engine.setLayoutStyle(2, "height", "40")
    engine.setLayoutStyle(2, "padding-top", "5")
    engine.setLayoutStyle(3, "width", "20")
    engine.setLayoutStyle(3, "height", "10")
    engine.addChild(1, 2)
    engine.addChild(2, 3)
    engine.calculateLayout(300, 844)
    let flipped = engine.allLayoutsFlipped(844)
    check flipped.len == 3
    check flipped[0].handle == 1
    check flipped[0].layout == LayoutResult(x: 0, y: 644, width: 300, height: 200)
    check flipped[1].handle == 2
    check flipped[1].layout == LayoutResult(x: 0, y: 150, width: 100, height: 40)
    check flipped[2].handle == 3
    check flipped[2].layout == LayoutResult(x: 0, y: 25, width: 20, height: 10)
    engine.freeAll()
