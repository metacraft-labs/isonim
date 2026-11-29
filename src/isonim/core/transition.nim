## Transitions for IsoNim: stand-ins that batch, kept only for code that
## still uses them; they will be removed.
##
## They never deferred anything: `startTransition` is `batch`, and the
## `pending` of `useTransition` is false again before `start` returns. What
## a transition was meant to give, keeping the shown content while new data
## loads, is what an async value and a loading boundary do: a new question
## for a value that shows an answer is `pending`, its `read` returns the
## answer shown, and a loading boundary (`isonim/core/loading`) keeps its
## content for it instead of showing the fallback. Code that writes several
## signals at once uses `batch`; code that shows a busy state reads the
## value's `pending` or `inFlight`.

import signals, batch

type
  TransitionState* {.deprecated: "read the async value's `pending` or `inFlight`".} = object
    ## Unused by the procs below.
    pending*: Signal[bool]

proc startTransition*(fn: proc()) {.deprecated: "use `batch`; a loading boundary keeps shown content for a re-ask by itself".} =
  ## Runs `fn` in a batch: the same as `batch(fn)`.
  batch proc() =
    fn()

proc useTransition*(): tuple[pending: proc(): bool, start: proc(fn: proc())] {.deprecated: "use `batch`, and the async value's `pending` or `inFlight` for a busy state".} =
  ## A `pending` accessor and a `start` that runs its function in a batch;
  ## `pending` is true only while that batch runs, so a View never sees it
  ## true.
  let pendingSig = createSignal(false)
  let pending = proc(): bool = pendingSig.val
  let start = proc(fn: proc()) =
    pendingSig.val = true
    batch proc() =
      fn()
      pendingSig.val = false
  (pending, start)
