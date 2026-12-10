## test_mock_frames.nim
##
## `FrameRenderer` (`isonim/testing/mock_frames`) is the fake renderer the
## boundaries are tested against when detached nodes must not outlive a
## frame. The boundary tests (`tests/test_error_boundary_frames.nim`, the
## conformance suite over it) prove something only while the fake keeps the
## rule its module documents, so this file holds that rule on its own:
##
## - `endFrame` drops each node removed since the last frame end that still
##   has no parent, with its descendants, and keeps a node that was
##   re-linked, or created and never linked;
## - every tree operation that names a dropped node raises
##   `DroppedNodeError`;
## - `placeIn` parks the node that leaves the boundary's place, so it
##   survives frame ends and comes back the same node; when content comes
##   back, and when the owner ends, the other parked nodes leave the park
##   and are dropped at the next frame end.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## `FrameRenderer` is the fake under test here, not a stand-in. The owner
## that `placeIn` registers its cleanup on is the real reactive core's.

import std/unittest

import isonim/core/owner
import isonim/testing/mock_frames

proc label(r: FrameRenderer; text: string): MockNode =
  result = r.createElement("span")
  r.setTextContent(result, text)

suite "FrameRenderer frame ends":
  test "a removed node is dropped at the frame end, with its descendants":
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    let box = r.createElement("section")
    let inner = r.label("inner")
    r.appendChild(box, inner)
    r.appendChild(parent, box)
    r.removeChild(parent, box)
    check not r.isDropped(box)          # not before the frame ends
    r.endFrame()
    check r.isDropped(box)
    check r.isDropped(inner)
    check r.isDropped(inner.children[0])
    check not r.isDropped(parent)

  test "a removed node linked again before the frame end is kept":
    let r = newFrameRenderer()
    let a = r.createElement("div")
    let b = r.createElement("div")
    let n = r.label("moved")
    r.appendChild(a, n)
    r.removeChild(a, n)
    r.appendChild(b, n)
    r.endFrame()
    check not r.isDropped(n)
    check n.parent == b
    r.setTextContent(n, "still usable")
    check textContent(b) == "still usable"

  test "a node created and never linked is kept":
    let r = newFrameRenderer()
    let n = r.createElement("div")
    r.endFrame()
    r.endFrame()
    check not r.isDropped(n)

  test "every tree operation refuses a dropped node":
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    let other = r.createElement("div")
    let kept = r.createElement("span")
    r.appendChild(parent, kept)
    let gone = r.createElement("span")
    r.appendChild(parent, gone)
    r.removeChild(parent, gone)
    r.endFrame()
    expect DroppedNodeError: r.setTextContent(gone, "x")
    expect DroppedNodeError: r.appendChild(other, gone)
    expect DroppedNodeError: r.appendChild(gone, other)
    expect DroppedNodeError: r.insertBefore(parent, gone, kept)
    expect DroppedNodeError: r.insertBefore(parent, other, gone)
    expect DroppedNodeError: r.removeChild(gone, other)
    expect DroppedNodeError: discard r.parentNode(gone)
    # The live nodes still work.
    check r.parentNode(kept) == parent
    r.insertBefore(parent, other, kept)
    check parent.children == @[other, kept]

suite "FrameRenderer placement step":
  test "the node that leaves the place is parked and comes back, the same node":
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    var dispose: proc()
    var place: proc(node: MockNode)
    createRoot proc(d: proc()) =
      dispose = d
      place = r.placeIn(parent)
    r.appendChild(parent, r.label("["))
    let content = r.label("content")
    place(content)
    r.appendChild(parent, r.label("]"))
    check textContent(parent) == "[content]"
    let fallback = r.label("wait")
    place(fallback)
    check textContent(parent) == "[wait]"
    check content.parent != nil and content.parent != parent
    r.endFrame()
    check not r.isDropped(content)
    place(content)
    check textContent(parent) == "[content]"
    check content.parent == parent
    dispose()

  test "placing the node already shown changes nothing":
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    var dispose: proc()
    var place: proc(node: MockNode)
    createRoot proc(d: proc()) =
      dispose = d
      place = r.placeIn(parent)
    r.appendChild(parent, r.label("["))
    let content = r.label("content")
    place(content)
    r.appendChild(parent, r.label("]"))
    place(content)
    check textContent(parent) == "[content]"
    check content.parent == parent
    r.endFrame()
    check not r.isDropped(content)
    dispose()

  test "when content comes back, the parked fallbacks are dropped":
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    var dispose: proc()
    var place: proc(node: MockNode)
    createRoot proc(d: proc()) =
      dispose = d
      place = r.placeIn(parent)
    let content = r.label("content")
    place(content)
    let first = r.label("wait 1")
    place(first)
    let second = r.label("wait 2")
    place(second)                     # `first` is parked now, with content
    r.endFrame()
    check not r.isDropped(first)
    place(content)                    # `second` leaves; both fallbacks go
    r.endFrame()
    check textContent(parent) == "content"
    check r.isDropped(first)
    check r.isDropped(second)
    check not r.isDropped(content)
    dispose()

  test "when the owner ends, what is still parked is dropped":
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    var dispose: proc()
    var place: proc(node: MockNode)
    createRoot proc(d: proc()) =
      dispose = d
      place = r.placeIn(parent)
    let content = r.label("content")
    place(content)
    place(r.label("wait"))
    r.endFrame()
    check not r.isDropped(content)
    dispose()
    r.endFrame()
    check r.isDropped(content)
