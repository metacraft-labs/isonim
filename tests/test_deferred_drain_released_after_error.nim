## A deferred flush's drain is released when an error leaves it.
##
## Property: a drain microtask that the deferred flush scheduled
## (`deferFlush` -> `scheduleDrain` -> `requestDrain` -> nim-everywhere's
## `scheduleMicrotask`) is freed once it has run, whatever its flush raised.
## The window closes before the error leaves the drain (`deferred.nim`), and
## nothing of it may stay allocated afterwards: not the microtask's closure,
## not its `TimerHandle`, not the drain's own closure.
##
## The hostile input: an effect that raises (an `AssertionDefect`, or a
## `ValueError` with the `catchable` argument) in the flush of a window that
## nim-everywhere's `FakeAsyncContext` drains (`runPending()`), so that the
## error leaves the drain microtask while the fake clock is running it. The
## test then closes everything down as an app would: the error is caught,
## the input is reset, the root is disposed, the microtask queue is run to
## empty and the fake clock is uninstalled.
##
## The check is LeakSanitizer's: this file is meant to run under
## AddressSanitizer with ORC, with the same flags as the other ASan lines of
## `just test-c` (from the checkout root):
##
##   nim c --hints:off --mm:orc -d:useMalloc --debugger:native \
##     --passC:-fsanitize=address --passC:-fno-omit-frame-pointer \
##     --passL:-fsanitize=address --passL:-static-libasan \
##     --out:build/tests/test_deferred_drain_released_after_error_asan_orc \
##     tests/test_deferred_drain_released_after_error.nim
##   ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
##     LSAN_OPTIONS=suppressions=tests/asan/lsan.supp \
##     build/tests/test_deferred_drain_released_after_error_asan_orc
##
## A leak report whose allocation stack names `requestDrain` /
## `scheduleDrain` (or nim-everywhere's `guarded` / `scheduleMicrotaskRaw`)
## is this property violated. The `doAssert`s below only show that the
## scenario happened as intended (the error left the drain once, the window
## is closed, the queue is empty); they hold either way.
##
## Control: the argument `control` drains the same window with `flush()`
## instead of the fake clock, everything else equal; it must be clean. A red
## default run with a clean control cannot come from the setup.
##
## Why `GC_fullCollect()` before exit: a reference lost while ORC holds the
## object as a cycle candidate stays "reachable" for LeakSanitizer through
## ORC's root buffer until a collection runs; a program that exits before
## one hides the leak. A suite that runs further cases after this one
## collects on its own, which is why the leak can look tied to the cases
## around it.
##
## MOCK POLICY (every mock justified here). One stand-in:
## nim-everywhere's `FakeAsyncContext`, which is the async layer's own
## deterministic clock and runs the drain microtask on its own queue
## (`runMicrotasks`); it is the path under test, not a replacement for it.
## The signals, the effect, the root, the batch, the flush and the deferred
## flush are the real ones.

import std/os
import nim_everywhere
import isonim/core/[signals, computation, owner, deferred]

proc scrubStack(depth: int): int {.noinline.} =
  ## Overwrites dead stack below the caller, so that a stale pointer left
  ## there by the scenario cannot keep a lost object reachable for
  ## LeakSanitizer's conservative scan.
  var pad: array[512, int]
  for i in 0 ..< pad.len: pad[i] = depth xor i
  if depth > 0: result = scrubStack(depth - 1) + pad[depth mod pad.len]
  else: result = pad[7]

proc drainAfterAnError(drainByFlush, catchable: bool) =
  ## One window whose flush raises, drained by the fake clock (or, for the
  ## control, by `flush()`). Every closure is made in this proc, so what it
  ## captures lives in heap environments once it returns.
  let ctx = newFakeAsyncContext()
  ctx.install()
  let boom = createSignal(false)
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    createEffect proc() =
      if boom.val:
        if catchable: raise newException(ValueError, "effect error")
        else: raise newException(AssertionDefect, "effect defect")
  var raised = 0
  deferFlush proc() = boom.val = true   # opens the window, queues the drain
  doAssert deferredFlushPending()
  doAssert ctx.microtasks.len == 1
  try:
    if drainByFlush: flush()
    else: ctx.runPending()             # the drain microtask raises
  except AssertionDefect, ValueError:
    inc raised
  boom.val = false
  disposeRoot()
  ctx.runMicrotasks()
  ctx.uninstall()
  doAssert raised == 1, "the effect's error left the drain once"
  doAssert not deferredFlushPending(), "the window is closed"
  doAssert ctx.microtasks.len == 0, "no microtask is left queued"

let arg = if paramCount() > 0: paramStr(1) else: ""
drainAfterAnError(drainByFlush = arg == "control",
                  catchable = arg == "catchable")
GC_fullCollect()
discard scrubStack(64)
echo "drain released after an error: scenario ran (",
  (if arg.len > 0: arg else: "defect"), "); LeakSanitizer decides"
