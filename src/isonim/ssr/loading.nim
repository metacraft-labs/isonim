## isonim/ssr/loading.nim
##
## The loading boundary for server rendering: `ssrLoading`, the string
## renderer's `Loading`, over the logic every renderer shares
## (`isonim/core/loading`, whose module documentation says what a boundary
## shows when). The page is rendered once, synchronously: a boundary whose
## body reads a value that has no answer yet (`read` of an async value that
## is loading, with no answer and no placeholder) renders its fallback; one
## whose value has an answer, or a declared placeholder, renders its content.
## A failure read in the body is not rendered as the fallback: it propagates,
## as any error of a component's construction does.
##
## *Hydration.* Inside a hydratable render (`renderToString` and friends,
## see `markers`), the boundary takes one key of the page's count, and its
## content and its fallback are keyed under that key (`<key>c<n>` and
## `<key>f<n>`, `withHydrationKeyNamespace`). So the elements after the
## boundary have the same keys whichever of the two was rendered, and the
## client can tell which one the server sent. The web renderer's `Loading`
## (`isonim/web/loading`) takes the same key while `hydrate` runs: it adopts
## the server's fallback, or its content, without a miss, builds the other
## part anew, and shows the content once the value answers on the client.
## Outside a hydratable render the boundary emits no keys.
##
## *And the streaming placeholder.* `ssrSuspense` in `isonim/ssr/streaming`
## is a different tool: an out-of-order streaming slot whose fallback is
## sent with the page's shell and replaced, in the browser, by markup the
## server sends later (`resolveBoundary`), with no reactive value behind it
## and no hydration of what it inserts. `ssrLoading` does not stream: it
## renders what is known when the page is rendered, and the client takes it
## from there. In a streamed page, `streamLoading` (`isonim/ssr/streaming`)
## is the loading boundary that sends its content after the shell, keyed as
## here, so that it hydrates.
##
## Imported on its own, so a page that does not use a loading boundary does
## not carry it. Not yet a stable API.

import ../core/loading
import ./markers

proc ssrLoading*(body: proc(): string; fallback: proc(): string): string =
  ## A loading boundary rendered to a string: `fallback`'s markup while a
  ## read in `body` waits for a value (an async value's `read` while it is
  ## loading), `body`'s otherwise (see the module documentation). Call it
  ## where its markup goes, inline (for example `raw ssrLoading(...)` in a
  ## `ui:` block), so that it takes its keys in document order. Call it
  ## under an owner (`renderToString` has one). Not yet a stable API.
  var slot = ""
  if hydrationKeysActive():
    slot = nextHydrationKey()
  proc keyed(tag: string; build: proc(): string): proc(): string =
    if slot.len == 0: return build
    let prefix = slot & tag
    result = proc(): string =
      withHydrationKeyNamespace(prefix):
        result = build()
  var html = ""
  loadingBoundary(keyed("c", body), keyed("f", fallback),
                  proc(node: string) = html = node)
  html
