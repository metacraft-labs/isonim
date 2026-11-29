## Suspense context for IsoNim: a hand-kept count of pending operations.
##
## Superseded by the loading boundary, and kept only for code that still
## uses it; it will be removed. A View that shows a fallback while a value
## is not ready reads the value with `read` (`isonim/services/async_value`)
## under a renderer's `Loading` (`isonim/core/loading`, with the component
## in `isonim/web/loading`, `isonim/ssr/loading` or the renderer's own
## module): the boundary learns what is pending from the reads under it,
## so nothing registers or resolves a count by hand. Code that only needs
## to know whether a value is in flight reads its `loading`, `pending` or
## `inFlight`.
##
## Nothing here is connected to the boundary: a count kept in a
## `SuspenseContext` shows no fallback.

import signals

type
  SuspenseContext* {.deprecated: "use a loading boundary (isonim/core/loading) and `read` of an async value".} = ref object
    ## A count of pending operations, kept by hand.
    pendingCount*: Signal[int]

{.push warning[Deprecated]: off.}

proc newSuspenseContext*(): SuspenseContext {.deprecated: "use a loading boundary (isonim/core/loading) and `read` of an async value".} =
  ## A context with nothing pending.
  SuspenseContext(pendingCount: createSignal(0))

proc registerPending*(ctx: SuspenseContext) {.deprecated: "use a loading boundary (isonim/core/loading): it learns what waits from the reads under it".} =
  ## Increments the pending count.
  ctx.pendingCount.val = ctx.pendingCount.val + 1

proc resolvePending*(ctx: SuspenseContext) {.deprecated: "use a loading boundary (isonim/core/loading): it learns what waits from the reads under it".} =
  ## Decrements the pending count.
  let current = ctx.pendingCount.val
  if current > 0:
    ctx.pendingCount.val = current - 1

proc inSuspense*(ctx: SuspenseContext): bool {.deprecated: "read the async value's `loading`, `pending` or `inFlight`".} =
  ## Returns true if there are pending operations.
  ctx.pendingCount.val > 0

{.pop.}
