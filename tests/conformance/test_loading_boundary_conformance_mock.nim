## The loading boundary's conformance suite
## (`isonim/testing/loading_boundary_conformance`) run against
## `MockRenderer` and its `Loading` (`isonim/testing/mock_loading`). This
## is the one file a renderer repository adds for its own backend.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## `MockRenderer` is the in-memory renderer under test here, not a stand-in
## for one. The suite's service is a stream answered by timers on the
## nim-everywhere clock, driven by `FakeAsyncContext`, so the test chooses
## when each value answers; the async value, the reactive core and the
## boundaries are the real ones.

import isonim/testing/[loading_boundary_conformance, mock_dom, mock_loading]

loadingBoundaryConformance("MockRenderer", MockRenderer(), Loading,
  proc(node: MockNode): string = textContent(node))
