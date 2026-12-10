## Probe for `tests/test_ssr_streaming_deprecations.nim`; not a test itself.
##
## Uses, from outside `isonim/ssr/streaming`, each of its deprecated names
## (`ssrSuspense`, `resolveBoundary`, `renderToStringAsync` and the
## `SuspenseBoundary` type) and the supported `streamLoading`, so that the
## test can run `nim check` on this file and read which uses the compiler
## reports as deprecated. Each use sits on its own line. Nothing here is run,
## and the procs are never called.

import std/tables
import isonim/ssr/streaming

proc usesSsrSuspense(ctx: StreamContext): string =
  ctx.ssrSuspense(fallback = "<p>wait</p>",
                  content = proc(): string = "<p>done</p>")

proc usesResolveBoundary(ctx: StreamContext) =
  ctx.resolveBoundary("S:1", "<p>done</p>")

proc usesRenderToStringAsync(): string =
  renderToStringAsync(proc(ctx: StreamContext): string = "<main></main>")

proc usesSuspenseBoundary(ctx: StreamContext): string =
  let b: SuspenseBoundary = ctx.boundaries["S:1"]
  b.id & b.placeholder

proc usesStreamLoading(ctx: StreamContext): string =
  ctx.streamLoading(proc(): string = "<p>done</p>",
                    proc(): string = "<p>wait</p>")

