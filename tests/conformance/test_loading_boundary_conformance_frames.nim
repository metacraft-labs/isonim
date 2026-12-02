## The loading boundary's conformance suite
## (`isonim/testing/loading_boundary_conformance`) run against
## `FrameRenderer` (`isonim/testing/mock_frames`), a renderer whose detached
## nodes are dropped at the end of a frame, with a frame ended after each
## build and each step of time. It checks that both boundaries take their
## place through the renderer's own placement step, so content kept behind
## a fallback survives the frame ends.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## `FrameRenderer` is a fake: an in-memory tree with the frame rule of some
## native backends, none of which builds in this repository. The suite's
## service is a stream answered by timers on the nim-everywhere clock,
## driven by `FakeAsyncContext`; the async value, the reactive core and the
## boundaries are the real ones.

import isonim/testing/[loading_boundary_conformance, mock_frames]

let renderer = newFrameRenderer()
loadingBoundaryConformance("FrameRenderer", renderer, Loading,
  proc(node: MockNode): string = textContent(node),
  proc() = renderer.endFrame())
