## The error boundary on a renderer whose detached nodes do not outlive a
## frame: the content it keeps alive while its fallback shows must wait
## where a frame end does not drop it, and come back, the same nodes, when
## the failing computation recovers.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## `FrameRenderer` (`isonim/testing/mock_frames`) is a fake renderer: an
## in-memory tree that drops removed nodes at `endFrame`, as some native
## backends do. No such backend builds in this repository, and the property
## under test is the boundary's use of the renderer's placement step, which
## needs only the tree and the frame rule. The error boundary and the
## reactive core are the real ones.

import std/unittest

import isonim/core/[signals, owner, computation]
import isonim/dsl/components
import isonim/testing/mock_frames

proc label(r: FrameRenderer; text: string): MockNode =
  result = r.createElement("span")
  r.setTextContent(result, text)

type Scene = object
  r: FrameRenderer
  parent, content, fallback: MockNode
  fail: Signal[string]
  bodies, fallbacks: int
  dispose: proc()

proc mountScene(): ref Scene =
  ## `[`, an error boundary whose content shows "content" until `fail` holds
  ## a message, `]`.
  let s = new Scene
  s.r = newFrameRenderer()
  s.parent = s.r.createElement("div")
  s.fail = createSignal("")
  createRoot proc(d: proc()) =
    s.dispose = d
    s.r.appendChild(s.parent, s.r.label("["))
    errorBoundary(s.r, s.parent,
      proc(): MockNode =
        inc s.bodies
        let box = s.r.createElement("section")
        let text = s.r.createElement("span")
        s.r.appendChild(box, text)
        createRenderEffect proc() =
          let msg = s.fail.val
          if msg.len > 0: raise newException(ValueError, msg)
          s.r.setTextContent(text, "content")
        s.content = box
        box,
      proc(err: ref CatchableError): MockNode =
        inc s.fallbacks
        s.fallback = s.r.label("error: " & err.msg)
        s.fallback)
    s.r.appendChild(s.parent, s.r.label("]"))
  s.r.endFrame()
  s

suite "error boundary across frame ends":
  test "the fake drops a removed node at a frame end and refuses it after":
    # The rule the other cases rely on; without it they would prove nothing.
    let r = newFrameRenderer()
    let parent = r.createElement("div")
    let a = r.label("a")
    let kept = r.createElement("span")
    r.appendChild(parent, a)
    r.removeChild(parent, a)
    r.endFrame()
    check r.isDropped(a)
    check not r.isDropped(kept)
    expect DroppedNodeError:
      r.appendChild(parent, a)

  test "content parked while an error shows survives frame ends and comes back":
    let s = mountScene()
    check textContent(s.parent) == "[content]"
    let content = s.content
    s.fail.val = "boom"
    check textContent(s.parent) == "[error: boom]"
    s.r.endFrame()
    s.r.endFrame()
    check not s.r.isDropped(content)
    check not s.r.isDropped(content.children[0])
    check textContent(s.parent) == "[error: boom]"
    let shownFallback = s.fallback
    s.fail.val = ""
    check textContent(s.parent) == "[content]"
    check s.parent.children[1] == content
    check s.bodies == 1
    s.r.endFrame()
    check not s.r.isDropped(content)
    check s.r.isDropped(shownFallback)
    check textContent(s.parent) == "[content]"
    s.dispose()

  test "a later failure and recovery after frame ends":
    let s = mountScene()
    let content = s.content
    s.fail.val = "one"
    s.r.endFrame()
    s.fail.val = ""
    s.r.endFrame()
    check textContent(s.parent) == "[content]"
    s.fail.val = "two"
    check textContent(s.parent) == "[error: two]"
    s.r.endFrame()
    s.fail.val = "three"
    check textContent(s.parent) == "[error: three]"
    s.r.endFrame()
    check not s.r.isDropped(content)
    s.fail.val = ""
    check textContent(s.parent) == "[content]"
    check s.parent.children[1] == content
    check s.bodies == 1
    check s.fallbacks == 3
    s.r.endFrame()
    check textContent(s.parent) == "[content]"
    s.dispose()

  test "disposed while the error shows: nothing writes, parked content is let go":
    let s = mountScene()
    let content = s.content
    s.fail.val = "boom"
    s.r.endFrame()
    s.dispose()
    s.r.endFrame()
    check textContent(s.parent) == "[error: boom]"
    check s.r.isDropped(content)
    s.fail.val = ""
    check textContent(s.parent) == "[error: boom]"
