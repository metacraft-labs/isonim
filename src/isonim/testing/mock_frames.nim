## A fake renderer whose detached nodes do not outlive a frame, for testing
## the boundaries against a backend that works that way.
##
## Some native renderers keep a node only while it is in a tree: a subtree
## that was removed from its parent and still has none when a frame ends is
## dropped, with every handle into it, and a later call that names it is
## refused. A node that was created and never linked anywhere is kept. Code
## that takes content out of the tree and puts it back later (a boundary
## showing its fallback in the content's place) loses that content on such a
## backend unless the content waits somewhere that still counts as a tree.
##
## `FrameRenderer` models that over `MockRenderer`'s in-memory tree. It is a
## separate type, so `MockRenderer` behaves as before:
##
## - `endFrame` ends a frame: every node removed since the last frame end
##   that still has no parent is dropped, with its descendants;
## - any tree operation naming a dropped node raises `DroppedNodeError`;
## - `placeIn` for this renderer is the renderer-specific placement step of
##   the boundaries (`isonim/core/loading` has the generic one): the node
##   that leaves the boundary's place waits under a *park*, an element that
##   is never linked into the document, so a frame end does not drop it and
##   it is not part of `parent`'s tree. Only the content of a boundary is
##   ever shown again (a fallback is built anew each time it shows), so when
##   a parked node comes back, the other parked nodes are fallbacks: they
##   leave the park and are dropped at the next frame end. When the owner
##   the step was made under ends, whatever is still parked leaves the park
##   the same way.
##
## Test-only: not a stable API.

import std/sets

import ../core/[owner, loading]
import ./mock_dom

export mock_dom, loading

type
  DroppedNodeError* = object of CatchableError
    ## A tree operation named a node that a frame end dropped.

  FrameRenderer* = ref object
    ## A `MockRenderer` tree whose removed nodes are dropped at a frame end.
    removed: seq[MockNode]
      ## Removed since the last frame end; dropped then unless re-linked.
    dropped: HashSet[int]
      ## The ids of the dropped nodes.

proc newFrameRenderer*(): FrameRenderer =
  FrameRenderer(dropped: initHashSet[int]())

proc isDropped*(r: FrameRenderer; node: MockNode): bool =
  ## Whether a frame end dropped `node`.
  node.id in r.dropped

proc live(r: FrameRenderer; nodes: varargs[MockNode]) =
  for n in nodes:
    if n != nil and r.isDropped(n):
      raise newException(DroppedNodeError,
        "node " & $n.id & " was dropped at the end of a frame")

proc drop(r: FrameRenderer; node: MockNode) =
  r.dropped.incl node.id
  for c in node.children: r.drop(c)

proc endFrame*(r: FrameRenderer) =
  ## Ends a frame: every node removed since the last frame end that still
  ## has no parent is dropped, with its descendants.
  for n in r.removed:
    if n.parent == nil: r.drop(n)
  r.removed.setLen(0)

proc createElement*(r: FrameRenderer; tag: string): MockNode =
  MockRenderer().createElement(tag)

proc setTextContent*(r: FrameRenderer; node: MockNode; text: string) =
  r.live(node)
  MockRenderer().setTextContent(node, text)

proc appendChild*(r: FrameRenderer; parent, child: MockNode) =
  r.live(parent, child)
  MockRenderer().appendChild(parent, child)

proc insertBefore*(r: FrameRenderer; parent, child, reference: MockNode) =
  r.live(parent, child, reference)
  MockRenderer().insertBefore(parent, child, reference)

proc removeChild*(r: FrameRenderer; parent, child: MockNode) =
  r.live(parent, child)
  MockRenderer().removeChild(parent, child)
  r.removed.add child

proc parentNode*(r: FrameRenderer; node: MockNode): MockNode =
  r.live(node)
  node.parent

proc placeIn*(r: FrameRenderer; parent: MockNode): proc(node: MockNode) =
  ## The boundaries' placement step for this renderer (see the module
  ## documentation): a node leaving the boundary's place waits under a park
  ## instead of being removed, so it survives frame ends and comes back, the
  ## same node, when it is shown again.
  let park = r.createElement("park")
  var shown: MockNode

  proc unpark(keep: MockNode) =
    # Every parked node other than `keep` leaves the park, to be dropped at
    # the next frame end.
    var i = park.children.len - 1
    while i >= 0:
      let n = park.children[i]
      if n != keep: r.removeChild(park, n)
      dec i

  onCleanup proc() =
    unpark(nil)

  result = proc(node: MockNode) =
    if shown != nil and node == shown: return
    let returning = node.parent == park
    if shown == nil:
      r.appendChild(parent, node)
    else:
      r.insertBefore(parent, node, shown)
      r.appendChild(park, shown)
    if returning:
      # Only content comes back: the rest of the park, the node that just
      # left included, are fallbacks that will not be shown again.
      unpark(nil)
    shown = node

proc Loading*(r: FrameRenderer; parent: MockNode; body: proc(): MockNode;
              fallback: proc(): MockNode) =
  ## The loading boundary for this renderer: one line over
  ## `loadingBoundary`, with this renderer's `placeIn`.
  loadingBoundary(body, fallback, placeIn(r, parent))
