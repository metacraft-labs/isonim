## isonim/core/deferred.nim
##
## Opt-in deferred flush. By default the flush is synchronous: a write made
## outside a batch has run its effects when it returns (see `batch`). Code
## that wants several writes coalesced across one turn of the event loop,
## such as writes made from separate service callbacks, opts in where it
## writes, with `deferFlush`.
##
## *The window.* The first deferred write opens a window, which lasts until
## its *drain*: a microtask queued on nim-everywhere's async layer
## (`scheduleMicrotask`). While the window is open, the whole thread is inside
## a batch:
##
## - every write and every `batch` of the thread, including code that did
##   not opt in, marks and queues without flushing;
## - a read sees the write before it: a signal returns the written value
##   and a memo is brought up to date on read, so derived values are
##   current;
## - effects, and the signals a `createComputed` or an effect writes, wait
##   for the drain. At the drain each queued effect runs once, on a
##   consistent state, exactly as at the end of a batch.
##
## `flush()` runs the window's flush now, before the drain: call it before
## reading something an effect produces (the DOM, for instance) in the same
## synchronous code. Under nim-everywhere's `FakeAsyncContext`,
## `runMicrotasks()`, `runPending()` or `advance` fires the drain.
##
## Inside a running `batch`, or inside a flush (an effect, a memo, an error
## handler), `deferFlush` is `batch`: deferral never delays work that would
## already run before the current outermost write, batch or flush returns.
##
## *Errors.* An exception raised by the function given to `deferFlush`
## propagates at once; the writes it made before raising stay queued for the
## drain. An error raised in the drain's flush that no handler takes is
## raised, after the whole flush, by whatever ran the drain: `flush()`,
## `runPending()` under a fake clock, or the async layer itself (on JS an
## unhandled promise rejection, on C out of the dispatcher's `poll`). So an
## app that opts in wants an error handler (`onError`, an error boundary) at
## its root. The window is always closed before such an error leaves, so the
## next write flushes synchronously again.
##
## *Timing.* The drain is a microtask of the async layer: it runs when the
## synchronous code that opened the window returns to the event loop, after
## the microtasks queued before it and before any timer, including a 0 ms
## timer scheduled earlier. On JS that is `queueMicrotask`, so the browser
## cannot paint, or run a `requestAnimationFrame` callback, between a
## deferred write and its effects. On C it is the front of the dispatcher's
## run-soon queue (the next poll). Under a platform hook that drives time
## (isonim's `TestClock`), it is that clock's 0 ms timer. Where nothing can
## schedule a callback (a C build with `-d:asyncBackend=none` and no fake
## clock or platform hook), `deferFlush` is `batch`.
##
## The models are Solid's `flush()`, React's automatic batching and Vue's
## `nextTick`; unlike Solid, a read inside the window is never the old value.
##
## This module is not imported by the reactive core, the DSL, the renderers
## or the services: an app that does not import it carries none of its code.
## Not yet a stable API.

import batch
import nim_everywhere/time
when not defined(js) and asyncBackend == "none":
  # Only a build without an event loop asks whether a hook can schedule.
  import nim_everywhere/backend

var held {.threadvar.}: bool
  ## A window is open: `batchDepth` carries one extra level (the hold) that
  ## the drain or `flush()` releases.
var generation {.threadvar.}: int
  ## Bumped when a window closes. A drain carries the generation it was
  ## scheduled for, so a drain of a window already closed does nothing.
var drainTimer {.threadvar.}: TimerHandle
  ## The handle of the window's latest drain (a microtask), cancelled by
  ## `flush()`.
var drainContext {.threadvar.}: FakeAsyncContext
  ## The fake clock that was installed when the latest drain was scheduled
  ## (nil for none), so that a deferral made under another one schedules a
  ## drain where scheduling goes now.
var drainRequests {.threadvar.}: int
  ## How many drains `requestDrain` has scheduled in this thread.

proc canSchedule(): bool =
  ## Whether a drain can be scheduled at all. Only a C build without an
  ## event loop (`-d:asyncBackend=none`) may lack one, when no fake clock and
  ## no platform hook is installed: its `scheduleMicrotask` would raise.
  when defined(js) or asyncBackend != "none":
    true
  else:
    currentFakeContext() != nil or
      (currentBackendHook != nil and (currentBackendHook.microtask != nil or
        currentBackendHook.schedule != nil))

proc closeWindow() =
  ## Release the hold. The caller then flushes, or leaves the flush to the
  ## batch that is still open.
  held = false
  inc generation
  dec batchDepth

proc drain(gen: int) =
  ## The scheduled end of a window: close it first, so that an error leaving
  ## the flush leaves no window behind, then flush unless a batch is open
  ## (that batch flushes when it ends).
  if not held or gen != generation: return
  drainTimer = nil
  closeWindow()
  if batchDepth == 0:
    flushUpdates()

proc requestDrain(run: proc()): TimerHandle =
  ## The one place that decides when a drain runs: every drain request goes
  ## through here, and nowhere else schedules one. It is a microtask of
  ## nim-everywhere's async layer (a fake clock's microtask queue first, then
  ## the platform hook, then the real backend), so it runs after the current
  ## synchronous turn and before any timer; on JS before the next paint.
  inc drainRequests
  scheduleMicrotask(run)

proc scheduleDrain() =
  let gen = generation
  drainContext = currentFakeContext()
  drainTimer = requestDrain(proc() = drain(gen))

proc deferFlush*(fn: proc()) =
  ## Runs `fn` now. The flush of the writes it makes runs at the drain (a
  ## microtask: after the current synchronous turn, before any timer and, on
  ## JS, before the next paint), or earlier through `flush()`, and not before
  ## `deferFlush` returns. Until then every write and batch of the
  ## thread joins the same pending flush; reads of signals and memos stay
  ## current. Inside a `batch` or a running flush it is `batch`.
  ##
  ## An exception from `fn` propagates; the writes made before it run at the
  ## drain.
  if flushDepth > 0 or batchDepth > ord(held) or not canSchedule():
    batch(fn)
    return
  if not held:
    # Scheduled before the hold is taken, so that a failure to schedule
    # leaves no window open.
    scheduleDrain()
    held = true
    inc batchDepth
  elif currentFakeContext() != drainContext:
    # The fake clock the drain waits on is no longer the installed one: it
    # may never fire. Schedule a drain where scheduling goes now; the first
    # drain to fire closes the window and the others do nothing.
    scheduleDrain()
  fn()

proc deferFlush*() =
  ## Opens a pending flush with no write of its own, so that every write the
  ## thread makes before the drain waits for it (a test uses it before
  ## writing several inputs one by one). Inside a `batch` or a running flush,
  ## or where nothing can schedule, it does nothing.
  deferFlush(proc() = discard)

proc flush*() =
  ## Runs the pending flush now: when it returns, every effect the deferred
  ## writes queued has run, and the drain that fires later does nothing.
  ## Inside a `batch` the pending writes flush when the outermost batch
  ## ends; inside a running flush nothing more is started. With nothing
  ## pending it does nothing. An error that no handler takes is raised from
  ## here, after the whole flush.
  if not held: return
  let timer = drainTimer
  drainTimer = nil
  closeWindow()
  cancelTimer(timer)
  if batchDepth == 0 and flushDepth == 0:
    flushUpdates()

proc deferredFlushPending*(): bool =
  ## True while a deferred flush is pending (between the first deferred
  ## write and the drain or `flush()`). A test's teardown can check it, so a
  ## pending flush does not leak into the next test.
  held

proc deferredDrainRequests*(): int =
  ## How many drains this thread has scheduled. Every drain is requested in
  ## one place; tests use the count to show that no other path schedules
  ## one.
  drainRequests
