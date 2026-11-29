## The loading boundary for `MockRenderer`: the renderer's `Loading`
## component, a thin wrapper over `isonim/core/loading`, which holds the
## logic every renderer shares (see its module documentation). Imported on
## its own, so code that does not use a loading boundary does not carry it.

import ../core/loading
import ./mock_dom

export loading

proc Loading*(r: MockRenderer; parent: MockNode; body: proc(): MockNode;
              fallback: proc(): MockNode) =
  ## A loading boundary appended to `parent`: shows `fallback` while a read
  ## under `body` waits for a value (an async value's `read` while it is
  ## loading), and `body`'s content otherwise; a new question for an
  ## answer already shown keeps the content. A failure read under it goes
  ## to the enclosing error boundary. Call it under an owner; it ends with
  ## it. Not yet a stable API.
  loadingBoundary(body, fallback, placeIn(r, parent))
