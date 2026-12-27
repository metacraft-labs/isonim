## isonim/core/computation.nim
##
## Computation — a reactive observer that re-runs when its dependencies change.
## Implements createEffect, createRenderEffect, and createMemo.
##
## Updates are glitch-free: after a write or a batch, a memo or effect runs
## only once every memo it reads is current, so no effect ever sees some
## derived values updated and others not, and an effect runs at most once
## per write or batch. A computation that raises an ordinary error does not
## stop the others: the error goes to the nearest handler on its owner
## chain (see `owner.onError`).
##
## Port of SolidJS signal.ts computation creation and update logic.

import types, graph, batch
when isonimDiagnostics:
  import diagnostics

proc storeReactiveValue[T](dest: var T; value: T) {.inline.} =
  ## Avoid JS backend deep-copy corruption for seqs of value objects stored
  ## in memos. Reactive callers treat memo values as immutable snapshots.
  when defined(js):
    shallowCopy(dest, value)
  else:
    dest = value

type
  MemoSignalState*[T] = ref object of SignalStateBase
    ## A signal that is backed by a computation. When read, it ensures
    ## the computation is up-to-date, then returns the cached value.
    value*: T
      ## The last value the memo produced (the last good one while it is
      ## errored).
    comparator*: EqualityFn[T]
      ## The memo's equality, or nil for `==`: a new value equal to the last
      ## one does not notify the readers.
    error*: ref CatchableError
      ## Set while the memo's last run raised: reading the memo raises it
      ## again (the value is the last good one, or `default(T)`).

  Memo*[T] = object
    ## User-facing memo handle. Reads are tracked like signals.
    signal*: MemoSignalState[T]
      ## The memo's value as a signal: what readers subscribe to.
    computation*: ComputationBase
      ## The computation that produces the value.

proc handleError*(source: ComputationBase; err: ref CatchableError) =
  ## Deliver `err`, raised by `source` (its run or a cleanup of its previous
  ## run), to the nearest handler registered on `source` or one of its
  ## owners (`owner.onError`, an effect's error arm, an error boundary). The
  ## handler runs untracked, with its own owner as the current owner. An
  ## error the handler raises goes on to the next handler above it. With no
  ## handler the error is unhandled.
  ##
  ## With `err` nil, `source` is a computation whose last run had failed and
  ## that has now run successfully: every handler above it is told (an
  ## error boundary shows its content again).
  var err = err
  var o: OwnerBase = source
  while o != nil:
    if not o.contextTable.isNil and errorHandlerKey in o.contextTable:
      let e = err
      let prevListener = Listener
      let prevOwner = Owner
      Listener = nil
      Owner = o
      when isonimDiagnostics:
        # A handler is not part of the run its error came from.
        let prevRunning = runningComputation
        runningComputation = nil
      err = nil
      try:
        ErrorBox(o.contextTable[errorHandlerKey]).handler(e, source)
      except CatchableError as x:
        err = x
      finally:
        Listener = prevListener
        Owner = prevOwner
        when isonimDiagnostics: runningComputation = prevRunning
      # Handled, unless the handler raised; a recovery goes on upwards.
      if e != nil and err == nil: return
    o = o.owner
  if err != nil:
    # Unhandled: inside a flush the first one is kept, and the outermost
    # flush rethrows it, unchanged, once every queued node has run
    # (`batch.flushUpdates`); outside a flush it is raised at once.
    if flushDepth == 0: raise err
    if flushError == nil: flushError = err

proc runOwned(fn: sink proc()) {.inline.} =
  ## Runs `fn` holding a reference of its own for the length of the call.
  ## A run may dispose its own computation (directly, through an owner's
  ## `dispose`, or through a nested flush), and disposal clears `comp.fn`.
  ## Called through the field, the closure's environment, with the captures
  ## the rest of the run still reads, would be freed under it (ARC/ORC) when
  ## the field held the last reference. A `sink` parameter is a counted
  ## reference; a plain `let` copy of the field may be inferred as a borrowed
  ## cursor and is not. See https://nim-lang.org/docs/destructors.html.
  ##
  ## The call goes through a local the parameter is moved into, not through
  ## the parameter itself: when `fn` raises, a `sink` parameter called
  ## directly is not released under ARC/ORC (Nim 2.2.4), and the environment
  ## leaks. The local is released on every exit, the raising one included.
  let held = fn
  held()

proc updateComputation*(comp: ComputationBase) =
  ## Re-executes a computation: cleans old dependencies, sets Listener,
  ## calls fn, collects new dependencies.
  ##
  ## A `CatchableError` from the run, or from a cleanup of the previous run,
  ## does not escape: it goes to `handleError`, so the rest of the flush
  ## still runs. A failing cleanup does not stop the run (every cleanup has
  ## run by then; `cleanNode` raises the first failure afterwards). A memo's
  ## own errors are its value, not a failure: see `createMemo`.
  ##
  ## A `Defect` (and, on JS, an exception that is not a Nim exception) is
  ## not caught here: it leaves the computation and abandons the rest of the
  ## flush (see `batch.flushUpdates`).
  ##
  ## A computation whose run is marked running (`markRunning`) is left as
  ## it is, neither cleaned nor run: a re-run is recorded instead, and the
  ## code that marked the run performs it once the run returns (see
  ## `runFinished`). Every re-run, from the flush, the owner walk or a memo
  ## read, comes through here, so this is the only test of the mark.
  if comp.fn == nil:
    return
  if comp.runMark != 0:
    comp.runMark = 2
    return
  var err: ref CatchableError
  # Clean old dependencies and run cleanup callbacks. A Defect from a
  # cleanup propagates, as before (see `batch.flushUpdates`).
  try:
    cleanNode(comp)
  except CatchableError as e:
    err = e
  comp.state = csClean

  let prevListener = Listener
  let prevOwner = Owner
  Listener = comp
  Owner = comp
  when isonimDiagnostics:
    # The run, not the cleanups above, is what a diagnostic attributes to
    # this computation.
    let prevRunning = runningComputation
    runningComputation = comp
  try:
    # nil: a cleanup above disposed this computation (through an owner's
    # `dispose`), so it does not run again.
    if not comp.fn.isNil: runOwned(comp.fn)
  except CatchableError as e:
    if err == nil: err = e
  finally:
    Listener = prevListener
    Owner = prevOwner
    when isonimDiagnostics: runningComputation = prevRunning

  # A failure, or the first success after one (`errored` is set only
  # while the last run failed, so the common case costs one test).
  if err != nil or comp.errored:
    comp.errored = err != nil
    handleError(comp, err)

proc markRunning*(comp: ComputationBase) {.inline.} =
  ## Marks the run of `comp` that is in progress as running (provisional
  ## API, for the code that runs as `comp.fn`): until `runFinished`, the
  ## core does not run `comp` again from inside this run. A write to
  ## something `comp` read still marks and queues it as usual, but when a
  ## nested flush, the owner walk or a memo read would re-run it, it is left
  ## as it is (its sources, cleanups and children stay, and it does not
  ## run), and one re-run is recorded however many writes reach it.
  ##
  ## Only the code running as `fn` sets the mark, for the length of its
  ## run; a computation that never sets it behaves as if this did not
  ## exist. That code must end the run with `runFinished`, on every exit
  ## (also when the run raises), because while the mark is set the core
  ## never runs `comp`.
  comp.runMark = 1

proc runFinished*(comp: ComputationBase): bool =
  ## Clears the mark `markRunning` set and returns whether a re-run was
  ## recorded during the run, and `comp` was not disposed by it. On true,
  ## the caller re-runs `comp` once, now, on the current values, by the
  ## steps of `updateComputation`: `cleanNode(comp)`, then `comp.state =
  ## csClean`, then `markRunning(comp)` and the run again.
  ##
  ## False does not mean `comp` is clean: a write made while the run was
  ## inside a `batch` (or a pending deferred flush) that did not flush
  ## during the run left it marked and queued as usual, and that flush runs
  ## it. So the caller must not set it clean itself.
  result = comp.runMark == 2 and comp.fn != nil
  comp.runMark = 0

proc refresh(comp: ComputationBase) =
  ## Bring `comp` up to date. A stale computation re-runs. A pending one first
  ## refreshes the memos it read, in the order it read them; a memo that ends
  ## up with a new value marks `comp` stale, and only then does `comp` re-run.
  ## A pending computation whose memo inputs are all unchanged becomes clean
  ## without running. This is what keeps every run glitch-free: a computation
  ## never runs before the memos it reads are current.
  if comp.state == csPending:
    # `comp` stays pending while its sources are refreshed, so a memo that
    # changes marks it stale without queueing it again. By index, without
    # copying the seq: refreshing a source re-runs that source, not `comp`.
    var i = 0
    while i < comp.sources.len:
      let upstream = comp.sources[i].memoComputation
      if upstream != nil and upstream.state != csClean:
        refresh(upstream)
        if comp.state == csStale: break
      inc i
    if comp.state == csPending: comp.state = csClean
  if comp.state == csStale:
    updateComputation(comp)

proc refreshOwners(node: OwnerBase) =
  ## Refresh the out-of-date computations among `node` and its owners,
  ## outermost first.
  if node == nil: return
  refreshOwners(node.owner)
  if isComputationNode(node):
    let c = asComputation(node)
    if c.state != csClean and c.fn != nil: refresh(c)

proc runTop*(comp: ComputationBase) =
  ## Process one queued computation. Owners first: when an owning
  ## computation is itself out of date, it is brought up to date before its
  ## child, because re-running it may dispose the child (a branch that is no
  ## longer shown), which then must not run at all.
  if comp.state == csClean or comp.fn == nil: return
  if ownerMarked: refreshOwners(comp.owner)
  if comp.fn != nil and comp.state != csClean:
    refresh(comp)

proc createComputation(fn: proc(); pure: bool; initial: bool = true) =
  ## Internal: creates a computation node attached to current Owner.
  when isonimDiagnostics:
    if Owner == nil: diagnoseNoOwner("an effect")
  let comp = ComputationBase(
    sources: @[],
    sourceSlots: @[],
    owned: @[],
    cleanups: @[],
    owner: Owner,
    state: csStale,
    pure: pure,
    fn: fn,
    memoSignal: nil,
    contextTable: nil,
  )
  when isonimDiagnostics: inheritLifetime(comp, Owner)
  if Owner != nil:
    Owner.owned.add(comp)
  if initial:
    updateComputation(comp)

proc createEffect*(fn: proc()) =
  ## Creates an effect that tracks dependencies and re-runs on change.
  ## Effects are non-pure computations.
  ##
  ## It runs once immediately, then once per write or batch that changes
  ## what it read, after every memo it reads is current: it never sees some
  ## derived values updated and others not. The flush that runs it is synchronous,
  ## at the end of the outermost write or batch. A signal written inside an
  ## effect starts a nested flush, which re-runs readers of that signal that
  ## already ran in the outer one; prefer deriving the value with a memo.
  ## The order in which the effects of one flush run is not guaranteed, so
  ## code must not depend on it.
  ##
  ## A `CatchableError` it raises goes to the nearest handler on its owner
  ## chain (`owner.onError`, an error boundary), and the rest of the flush
  ## still runs; a `Defect` is not routed (see `owner.onError`).
  ##
  ## In a development build (see `core/diagnostics`), an effect that writes
  ## a signal it read earlier in the same run, directly or through a memo,
  ## is recorded as `EFFECT_WRITES_OWN_SOURCE` (the write runs it again),
  ## and one created with no current owner as `NO_OWNER` (nothing would
  ## dispose it). Recording one never changes what runs.
  createComputation(fn, pure = false, initial = true)

proc createEffectWithErrorArm*(fn: proc(); onError: ErrorHandler) =
  ## An effect with an error arm (provisional API): a `CatchableError` raised
  ## by a run of `fn`, by one of its cleanups, or by a computation it owns
  ## goes to `onError` instead of the handlers above the effect. The effect
  ## stays subscribed to what it read before it failed, so a later change
  ## runs it again.
  ##
  ## The arm is the nearest handler, so it gets the effect's errors before
  ## any `onError` or error boundary above it; an error the arm raises goes
  ## on to the handlers above. It also takes the errors of the computations
  ## the effect owns. A nil `onError` makes it a plain `createEffect`. Only
  ## ordinary errors reach it: a `Defect` is not routed (see
  ## `owner.onError`).
  #
  # A separate name, not an overload of `createEffect`: with an overload,
  # `createEffect do: ...` blocks that capture locals stop compiling (the
  # compiler reports "environment misses"), and a default parameter would
  # make every page carry the arm's code.
  #
  # The arm is registered on the effect at the start of its first run (the
  # effect is the current owner then), so `createComputation` stays as small
  # as before for every page that does not use it.
  if onError == nil:
    createEffect(fn)
    return
  let box = errorBox(onError)
  createEffect proc() =
    if Owner.contextTable.isNil: setErrorBox(Owner, box)
    fn()

proc createRenderEffect*(fn: proc()) =
  ## Like createEffect but runs synchronously during render.
  ## Same as createEffect for now.
  createComputation(fn, pure = false, initial = true)

proc createComputed*(fn: proc()) =
  ## Creates a computation that runs immediately. It is pure: in a flush it
  ## is queued with the memos and runs before the effects.
  createComputation(fn, pure = true, initial = true)

proc createMemo*[T](fn: proc(): T; equals: EqualityFn[T] = nil): Memo[T] =
  ## Creates a memoized computation that caches its result.
  ## Acts as both a signal (has observers, can be read with tracking)
  ## and a computation (has sources, re-runs when dependencies change).
  ## When `fn` raises a `CatchableError` (on the first run too), the memo
  ## keeps the error and reading it raises it (see `val`).
  ##
  ## `fn` runs once immediately. After that a memo never runs its readers
  ## itself: when it produces a new value (not equal to the last one by
  ## `equals`, or `==`), it marks them, and they run when the flush reaches
  ## them, once every memo they read is current. So an effect that reads
  ## several memos of one write runs once, on a consistent combination.
  ##
  ## An error is the memo's state, like a value: its readers are told it
  ## changed, re-run, and raise the same error object when they read it, so
  ## each reader's nearest handler sees it (one handler call per failing
  ## reader). A later successful run clears it and tells the readers again,
  ## even when the value equals the last good one. A `Defect` is not kept
  ## and is not routed (see `owner.onError`).
  ##
  ## `fn` is meant to derive a value: in a development build (see
  ## `core/diagnostics`) a signal written while it runs is recorded as
  ## `WRITE_IN_COMPUTE`. Derive the value with another memo, or write from
  ## an effect, an event handler or `createComputed`.
  let memoSig = MemoSignalState[T](
    observers: @[],
    observerSlots: @[],
    comparator: equals,
  )

  var comp: ComputationBase

  let wrappedFn = proc() =
    # An error is the memo's state, like a value: it is kept, and readers
    # are told that the memo changed, so each re-runs and raises it again
    # when it reads the memo (and the nearest handler of each sees it). A
    # later run that succeeds replaces it, and readers are told again.
    let newVal =
      try: fn()
      except CatchableError as e:
        memoSig.error = e
        if memoSig.observers.len > 0:
          runUpdates proc() =
            markMemoChanged(memoSig)
        return
    if memoSig.error != nil:
      memoSig.error = nil
    elif memoSig.comparator != nil:
      if memoSig.comparator(memoSig.value, newVal):
        return
    elif memoSig.value == newVal:
      return
    storeReactiveValue(memoSig.value, newVal)
    # Readers were marked pending (and queued) when this memo was marked;
    # now they are stale. They run when the flush reaches them, after every
    # memo they read is current -- never from here, which would let a reader
    # run before its other inputs are refreshed.
    if memoSig.observers.len > 0:
      runUpdates proc() =
        markMemoChanged(memoSig)

  comp = ComputationBase(
    sources: @[],
    sourceSlots: @[],
    owned: @[],
    cleanups: @[],
    owner: Owner,
    state: csStale,
    pure: true,
    fn: wrappedFn,
    memoSignal: memoSig,
    contextTable: nil,
  )
  memoSig.memoComputation = comp
  when isonimDiagnostics: inheritLifetime(comp, Owner)

  if Owner != nil:
    Owner.owned.add(comp)

  # Initial execution — capture the first value
  # We need to set fn to the wrapper that stores the initial value
  let initialFn = proc() =
    try:
      storeReactiveValue(memoSig.value, fn())
    except CatchableError as e:
      memoSig.error = e

  let prevListener = Listener
  let prevOwner = Owner
  Listener = comp
  Owner = comp
  cleanNode(comp)
  comp.state = csClean
  try:
    # Through a procedure, not a local: a local declared in this generic
    # body would be numbered even where the branch is compiled out.
    when isonimDiagnostics: runAsRunning(comp, initialFn)
    else: initialFn()
  finally:
    Listener = prevListener
    Owner = prevOwner

  result = Memo[T](signal: memoSig, computation: comp)

proc val*[T](m: Memo[T]): T =
  ## Reads the memo's cached value (tracked).
  ## If the memo is stale or pending, brings it up to date first (see
  ## `refresh`), so a read right after a write is current even inside a batch.
  ## A memo whose last run raised raises that error again, the same object,
  ## after the read is tracked, so the reader re-runs when the memo does.
  if m.computation.state != csClean:
    refresh(m.computation)
  trackRead(m.signal)
  if m.signal.error != nil: raise m.signal.error
  m.signal.value

proc onMount*(fn: proc()) =
  ## Runs fn once after the current reactive root is fully set up.
  ## SolidJS equivalent: onMount(() => { ... })
  ##
  ## Implemented as createEffect(() => untrack(fn)) — creates an effect
  ## that runs once. Because fn is called inside untrack, no signal reads
  ## inside fn create subscriptions, so the effect never re-executes.
  createEffect(proc() = untrack(fn))

# Register runTop as the callback through which batch.nim's flush processes
# each queued computation.
runTopCb = runTop
