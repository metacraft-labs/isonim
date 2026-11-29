## The loading boundary for `WebRenderer`: the renderer's `Loading`
## component, a thin wrapper over `isonim/core/loading`, which holds the
## logic every renderer shares (see its module documentation). Imported on
## its own, so a page that does not use a loading boundary does not carry
## it.

when not defined(js):
  {.error: "isonim/web/loading requires the JS backend".}

import isonim/core/loading
import isonim/web/dom_api
import isonim/web/web_renderer

export loading

proc Loading*(r: WebRenderer; parent: Element; body: proc(): Element;
              fallback: proc(): Element) =
  ## A loading boundary appended to `parent`: shows `fallback` while a read
  ## under `body` waits for a value (an async value's `read` while it is
  ## loading), and `body`'s content otherwise; a new question for an
  ## answer already shown keeps the content. A failure read under it goes
  ## to the enclosing error boundary. Call it under an owner; it ends with
  ## it. Not yet a stable API.
  loadingBoundary(body, fallback, placeIn(r, parent))
