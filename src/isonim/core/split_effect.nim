## isonim/core/split_effect.nim
##
## An effect written as two functions: `compute`, which reads what the
## effect depends on, and `apply`, which acts on the value compute returned.
## The model is Solid 2.0's split `createEffect(compute, apply)`. The
## one-function `createEffect` is unchanged; this is a separate procedure,
## so an app that does not call it links none of it.
##
## What the split gives an effect:
##
## - *Compute is tracked; apply is not.* compute subscribes the effect to
##   what it reads. apply runs untracked, so a signal it reads or writes
##   never makes the effect run again (no `untrack` needed around the work).
## - *Apply runs only with a ready value.* When compute raises, apply does
##   not run, and whatever the last apply did stays in place.
## - *A wait in compute shows the loading fallback.* A read that has no
##   value yet (`read` of an async value that is loading) raises a wait; the
##   nearest loading boundary shows its fallback, and the effect runs again
##   when the value answers: compute, then apply with the answer, then the
##   boundary shows its content. There is no retry of the effect's own: the
##   read is tracked, and the boundary hears of the run that succeeds.
## - *An error in compute goes to the nearest handler* (the effect's own
##   arm when it is made with `createSplitEffectWithErrorArm`, then
##   `onError` handlers and error boundaries above), and apply does not
##   run; the rest of the flush still runs.
## - *No run inside a run.* While the effect runs, a change to what compute
##   read (made by compute, by apply, by the cleanup apply returned, or by
##   anything they start) does not start the effect again inside the run:
##   the run finishes first, then the effect runs once more on the current
##   values (inside a `batch`, the batch's flush runs it). So apply and its
##   cleanup never run inside each other, and apply never acts on a value
##   that is already out of date.
##
## It is one effect: one call adds exactly one computation to the current
## owner, like `createEffect`, and it runs in the flush's effect phase,
## after every memo it reads is current. Apply runs right after its own
## compute, not after every compute of the flush.

import types, graph, batch, owner, computation

type
  EffectCleanup* = proc() {.closure.}
    ## What `apply` returns: a procedure the effect runs immediately before
    ## the next apply, and when the effect is disposed. nil: nothing to run.

const SplitApplyWaitMessage* =
  "apply of a split effect read a value that is not ready; read it in compute"
  ## The message of the `ValueError` that a wait raised by `apply` becomes
  ## (see `createSplitEffect`).

proc createSplitEffect*[T](compute: proc(): T;
                           apply: proc(value: T): EffectCleanup;
                           skipInitial = false) =
  ## Creates one effect that runs `compute` tracked and then `apply`
  ## untracked with the value compute returned, in the same run. It runs
  ## once at once, then once per write or batch that changes what compute
  ## read. Not yet a stable API.
  ##
  ## **Limit, read first: two lifetimes.** The cleanup `apply` returns is
  ## held until the next apply, or until the effect is disposed: a run whose
  ## compute waits or fails keeps it, so what apply set up stays in place.
  ## But what apply creates with the reactive core itself (a root, a
  ## computation, an `onCleanup`) belongs to the effect's current run, as in
  ## `createEffect`, and ends before compute next runs, also when that
  ## compute then waits or fails. So a view that apply builds in a root is
  ## torn down while compute waits. Release what apply sets up through the
  ## cleanup it returns.
  ##
  ## - `compute` is tracked and may raise. A wait (`NotReadyError`, from
  ##   `read` of an async value with no answer yet) goes to the nearest
  ##   loading boundary, which shows its fallback; the effect runs again
  ##   when the value answers, apply runs with the answer, and the boundary
  ##   then shows its content. With no loading boundary above, the wait is
  ##   an unhandled error. An ordinary error goes to the nearest handler
  ##   above. In both cases apply does not run.
  ## - `apply` runs untracked, with the effect as the current owner, every
  ##   time compute returns, also with a value equal to the last one: the
  ##   effect compares nothing. A memo read in compute stops an equal value
  ##   there. First the cleanup the previous apply returned runs; one that
  ##   raises does not stop apply, and its error is routed after apply
  ##   (instead of an error apply raised). An error apply raises goes to the
  ##   nearest handler, and no cleanup is held from it.
  ## - *No run inside a run.* A change to what compute read, made while the
  ##   effect runs (by compute, apply, the cleanup apply returned, or a
  ##   flush one of them starts), does not run the effect again inside the
  ##   run. When the run's work is done the effect runs once more, at once,
  ##   on the current values. Inside a `batch` or a pending deferred flush
  ##   that does not flush during the run, the change only marks the effect,
  ##   and that flush runs it once. Apply is skipped in a run whose value is
  ##   already out of date when apply would start (compute, or the cleanup
  ##   that runs before apply, changed what compute read): the run that
  ##   follows applies the current value. So every cleanup apply returns
  ##   runs exactly once, before the next apply or when the effect is
  ##   disposed, and apply and its cleanup never run inside each other.
  ##   When anything disposes the effect, during a run (apply disposing its
  ##   owner) or between runs (a cleanup of the last run, as the effect is
  ##   cleaned to run again), what is held runs then, once, and the effect
  ##   does not run again. An error raised in a run that is followed by
  ##   another goes to the handlers then, as the error of a run of its own.
  ##   One that no handler takes (outside a flush, which is only the run on
  ##   creation) is raised once, by `createSplitEffect`, after the last run;
  ##   when the last run fails too and no handler takes its error either,
  ##   that error is the one raised. An apply that always changes what
  ##   compute reads never settles, as an effect that always writes what it
  ##   reads never does.
  ## - A wait raised by `apply` is not a wait: apply is untracked, so
  ##   nothing would run it again when the value answers, and a loading
  ##   boundary would keep its fallback. It is routed as a `ValueError` with
  ##   the message "apply of a split effect read a value that is not ready;
  ##   read it in compute" (`SplitApplyWaitMessage`).
  ## - An error arm of the effect's own is `createSplitEffectWithErrorArm`.
  ## - With `skipInitial`, apply does not run in the effect's first run;
  ##   compute does, and subscribes. Apply runs from the second run on.
  ## - A `Defect` is not routed (see `owner.onError`): it leaves apply
  ##   un-run when compute raises it.
  ##
  ## Inside a pending deferred flush (`core/deferred`) compute and apply run
  ## together, at the drain.
  var held: EffectCleanup
    # The cleanup the last apply returned, until the next apply or disposal.
  var node: ComputationBase
    # The effect's computation, known from its first run on.
  var first = true
  var unhandled: ref CatchableError
    # An error of an earlier round that no handler took. `handleError`
    # raises one only outside a flush, and the effect runs outside a flush
    # only on creation: it is raised once, below, after that run.
  proc release() =
    # Runs what is held once the effect is disposed. The core clears `fn`
    # when it disposes a computation, and only then.
    if node.fn.isNil:
      # Taken with `move`: a plain `let c = held` is inferred as a borrowed
      # view of the captured variable, so clearing `held` would free the
      # closure before the call.
      let c = move(held)
      if not c.isNil: c()
    else:
      # Not disposed yet, but a cleanup registered after this one in the
      # same clean (by a cleanup that ran after `watch`) may still dispose
      # the effect: `cleanNode` moves each cleanup out of its slot before
      # running it, so a slot that is still set is one it has yet to run.
      # Then this check goes to the end again, so it stays the clean's last
      # cleanup. It is added again only for a cleanup that runs before it,
      # so the clean ends.
      for pending in node.cleanups:
        if not pending.isNil:
          node.cleanups.add release
          break
  let watch = proc() =
    # Added to the effect's cleanups at the end of a run that leaves a
    # cleanup held, so it runs when the core cleans the effect: before its
    # next run, or when it disposes it. A cleanup after this one in the same
    # clean may still dispose the effect, so `release` reads `fn` once the
    # clean's last cleanup has run: it goes to the end of the list the clean
    # is walking, and goes there again while cleanups are added after it.
    node.cleanups.add release
  proc outOfDate(): bool =
    # Whether compute's value is already out of date: the effect is marked.
    # A re-run the core recorded while the run was marked running leaves it
    # stale (`updateComputation` returns before it sets it clean), and a
    # write inside a batch or a pending deferred flush that does not flush
    # now leaves it stale or pending. A computation that may have changed
    # (`csPending`: a memo it read has an input that changed) brings those
    # memos up to date first, as the flush would; a memo that ends with a
    # new value marks it stale.
    if node.state == csPending:
      var i = 0
      while i < node.sources.len and node.state == csPending:
        let upstream = node.sources[i].memoComputation
        if upstream != nil and upstream.state != csClean: runTop(upstream)
        inc i
      if node.state == csPending: node.state = csClean
    node.state != csClean
  createEffect proc() =
    if node.isNil: node = asComputation(getOwner())
    # The run is marked running (`computation.markRunning`): until
    # `runFinished`, a write to what compute read, and a flush one starts,
    # does not run the effect inside the run; the core records that one
    # re-run is wanted, and the run performs it when its work is done.
    markRunning(node)
    var err: ref CatchableError
    try:
      while true:
        try:
          let isFirst = first
          first = false
          when isonimDiagnostics:
            # A write while compute runs is a write in a derivation.
            node.diagCompute = true
            let value = (try: compute() finally: node.diagCompute = false)
          else:
            let value = compute()
          if not (isFirst and skipInitial) and not node.fn.isNil and
              not outOfDate():
            var cleanupError: ref CatchableError
            untrack proc() =
              let c = move(held) # see `release`: not a borrowed view
              if not c.isNil:
                try:
                  c()
                except CatchableError as e:
                  cleanupError = e
                # The cleanup changed what compute read, or disposed the
                # effect: the value is out of date, so it is not applied.
                if node.fn.isNil or outOfDate(): return
              var returned: EffectCleanup
              try:
                returned = apply(value)
              except NotReadyError:
                if cleanupError.isNil:
                  raise newException(ValueError, SplitApplyWaitMessage)
              except CatchableError:
                if cleanupError.isNil: raise
              # Held also when apply disposed the effect: the end of the
              # run releases it then.
              held = returned
            if not cleanupError.isNil: raise cleanupError
        except CatchableError as e:
          if err.isNil: err = e
        # False when no re-run was recorded, when the effect was disposed,
        # and when the write was made inside a batch or a pending deferred
        # flush: that flush runs the effect, so the run leaves it marked.
        if not runFinished(node): break
        # Something compute read changed during the run: run again, once,
        # now, marked from here on, so that a flush a handler or a cleanup
        # starts does not run the effect inside the run either. An error of
        # the round that ends here goes to the handlers first, as a run's
        # error does; the effect then counts as failed, so the core reports
        # a recovery if the next run succeeds.
        markRunning(node)
        if not err.isNil:
          try:
            handleError(node, err)
          except CatchableError as e:
            # No handler took it: the next round still runs.
            if unhandled.isNil: unhandled = e
          node.errored = true
          err = nil
        try:
          cleanNode(node)
        except CatchableError as e:
          err = e
        if node.fn.isNil: break
        node.state = csClean
        markRunning(node) # the round starts with no re-run recorded
    finally:
      # Every exit, also a `Defect`: the mark is cleared, and a disposed
      # effect releases what is held, once (a `Defect` keeps the graph
      # usable, see `batch.flushUpdates`). Otherwise what is held waits for
      # the next apply, or for the disposal `watch` hears of.
      discard runFinished(node)
      if node.fn.isNil:
        try:
          release()
        except CatchableError as e:
          if err.isNil: err = e
      elif not held.isNil:
        node.cleanups.add watch
    if not err.isNil: raise err
  # The core routed the last run's error; an earlier round's error that no
  # handler took is raised here, once, so that it is not routed again.
  if not unhandled.isNil: raise unhandled

proc createSplitEffectWithErrorArm*[T](compute: proc(): T;
                                       apply: proc(value: T): EffectCleanup;
                                       onError: ErrorHandler;
                                       skipInitial = false) =
  ## A split effect with an error arm (see `createSplitEffect`; not yet a
  ## stable API): a `CatchableError` raised by `compute`, by `apply`, by
  ## the cleanup apply returned, or by a computation the effect owns goes to
  ## `onError` instead of the handlers above the effect. A wait from compute
  ## passes the arm untouched, to the nearest loading boundary. An error the
  ## arm raises goes on to the handlers above. A nil `onError` makes it a
  ## plain `createSplitEffect`. It is still one effect: one computation is
  ## added to the current owner.
  #
  # A separate procedure, as `createEffectWithErrorArm` is beside
  # `createEffect`: a parameter would link the arm's code into every page
  # that uses a split effect. The arm is registered on the effect at the
  # start of its first run, before compute (the effect is the current owner
  # then).
  if onError.isNil:
    createSplitEffect(compute, apply, skipInitial)
    return
  let box = errorBox(onError)
  createSplitEffect(
    proc(): T =
      let owner = getOwner()
      if owner.contextTable.isNil: setErrorBox(owner, box)
      compute(),
    apply, skipInitial)
