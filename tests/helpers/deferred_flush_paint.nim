## The page `tests/test_deferred_flush_paint.mjs` loads into a real browser:
## the deferred flush's drain must run before the next paint.
##
## A browser runs the `requestAnimationFrame` callbacks of one frame back to
## back in its rendering step and paints after the last one; between two of
## them it runs only microtasks, never a timer. So the first case makes the
## deferred write in one frame callback and reads the effect's output in the
## next callback of the same frame: the effects have run there exactly when
## the drain runs before that frame is painted. The second case makes the
## write in an ordinary task and reads in a frame callback queued in the same
## turn.
##
## With `-d:deferredPaintWithNondet` the page also imports isonim's
## nondeterminism seam, which installs its clock backend as nim-everywhere's
## platform hook, as an app does: the drain must still be a microtask there.
##
## The page sets `window.__deferredPaint` to the observations when both cases
## are done. No part of the browser or of the reactive core is replaced.

import isonim/core/[signals, computation, owner, deferred]
when defined(deferredPaintWithNondet):
  import isonim/core/nondet

proc requestFrame(cb: proc()) {.importjs: "requestAnimationFrame(#)".}
proc setTimeoutJs(cb: proc(); ms: int) {.importjs: "setTimeout(#, #)".}
proc publish(frameWrite, frameNext, turnFrame, runs: int; pending: bool) {.importjs:
  "window.__deferredPaint = {frameWrite: #, frameNext: #, turnFrame: #, runs: #, pendingAtEnd: #}".}

createRoot proc(dispose: proc()) =
  let count = createSignal(0)
  var shown = -1   # what the effect last rendered
  var runs = 0
  createEffect proc() =
    shown = count.val
    inc runs
  var frameWrite, frameNext, turnFrame = -2

  proc turnCase() =
    # A task: the write, and a frame callback queued in the same turn.
    deferFlush proc() = count.val = 2
    requestFrame proc() =
      turnFrame = shown
      publish(frameWrite, frameNext, turnFrame, runs, deferredFlushPending())

  # Two callbacks of the same frame: the write in the first, the read in the
  # second.
  requestFrame proc() =
    deferFlush proc() = count.val = 1
    frameWrite = shown          # still the old value: the write is deferred
  requestFrame proc() =
    frameNext = shown           # the drain ran between the two callbacks
    setTimeoutJs(turnCase, 0)
