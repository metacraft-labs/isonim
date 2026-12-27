## The loading boundary for `WebRenderer`: the renderer's `Loading`
## component, a thin wrapper over `isonim/core/loading`, which holds the
## logic every renderer shares (see its module documentation). Imported on
## its own, so a page that does not use a loading boundary does not carry
## it.
##
## *Hydration.* While `hydrate` runs, the boundary takes the key the
## server's boundary took (`isonim/ssr/loading`) and builds each of its two
## parts under that key's namespace: the part the server sent (its first
## element's key is in the page) adopts the server's elements; the other is
## built anew, outside hydration, so it is not counted as a miss. So a page
## rendered with the fallback hydrates without a miss and shows the content
## once the value answers on the client; a page rendered with the content
## adopts it when the client has the answer too. After hydration the
## boundary behaves as it does in a page rendered on the client.

when not defined(js):
  {.error: "isonim/web/loading requires the JS backend".}

import isonim/core/loading
import isonim/rxcore
import isonim/web/dom_api
import isonim/web/web_renderer

export loading

proc keyedPart(prefix: string; build: proc(): Element): proc(): Element =
  ## `build` counted under `prefix` while `hydrate` runs: adopting the
  ## server's elements when the server sent this part (its first key is in
  ## the page), built anew otherwise. Outside hydration, `build` as it is.
  result = proc(): Element =
    let outer = sharedConfig.context
    if outer == nil:
      return build()
    let sent = sharedConfig.registry != nil and
      sharedConfig.registry.has(cstring(prefix & "1"))
    sharedConfig.context =
      if sent: HydrationContext(id: prefix, count: 0) else: nil
    try:
      result = build()
    finally:
      sharedConfig.context = outer

proc Loading*(r: WebRenderer; parent: Element; body: proc(): Element;
              fallback: proc(): Element) =
  ## A loading boundary appended to `parent`: shows `fallback` while a read
  ## under `body` waits for a value (an async value's `read` while it is
  ## loading), and `body`'s content otherwise; a new question for an
  ## answer already shown keeps the content. A failure read under it goes
  ## to the enclosing error boundary. Called while `hydrate` runs, it adopts
  ## what the server's boundary rendered (see the module documentation).
  ## Call it under an owner; it ends with it. Not yet a stable API.
  if isHydrating():
    let slot = $getHydrationKey()
    loadingBoundary(keyedPart(slot & "c", body), keyedPart(slot & "f", fallback),
                    placeIn(r, parent))
  else:
    loadingBoundary(body, fallback, placeIn(r, parent))
