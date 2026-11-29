## Optimistic overlays: a write's expected result shown before the service
## answers, taken back if the write fails, and kept until the base value
## shows it.
##
## A ViewModel that sends a write wants the screen to show the expected
## result at once. Writing the guess into the value it reads (`mutate` on an
## `AsyncValue`, or a signal) and keeping a copy to write back on failure
## goes wrong as soon as anything else writes meanwhile: a refresh that lands
## under the guess is overwritten by the copy, and one write's rollback
## erases another write's guess. An overlay keeps the guess *beside* the
## value instead:
##
## .. code-block:: nim
##   # Inside the ViewModel's constructor (`withViewModel`):
##   vm.items = createAsync(proc(): string = vm.listId.val,
##     proc(id: string): PlatformFuture[seq[Item]] = services.load(id))
##   vm.shown = createOverlay(vm.items, proc(): string = vm.listId.val)
##   vm.add = createAction(
##     proc(item: Item): PlatformFuture[Revision] = services.add(item),
##     guess = vm.shown.guessing(
##       proc(item: Item): Edit[seq[Item]] =
##         (proc(items: seq[Item]): seq[Item] = items & @[item]),
##       confirm = proc(item: Item; items: seq[Item]): bool = item in items))
##   # The View reads vm.shown.val (and vm.shown.optimistic to mark it).
##
## *Base and layers.* The overlay reads a *base*: a tracked accessor, or an
## `AsyncValue` with its question. Each *guess* is a *layer*: an `Edit`, a
## function from the base to the value shown. `val` is the base passed
## through the edit of every applied layer, oldest first; with none applied
## it is the base. The overlay never writes the base: an async base keeps its
## status, `local`, `done`, readiness marks and settle hooks exactly as
## without it, so a guess is never reported as an answer. Taking a layer away
## applies the others again over the current base, so a new base that lands
## under a guess is simply edited again, and one write's failure never takes
## another write's guess with it. There is no snapshot to restore.
##
## How it differs from `mutate`: `mutate` is a local fact. Nothing takes it
## back, and the next answer replaces it. A guess goes away when its write
## fails, and stays, over every new answer, until the base confirms it.
##
## *When a layer is applied.* A live guess (`waiting` or `confirming`) is
## applied while
##
## - the overlay's question equals the one it had when the guess was made
##   (the overloads that take a `question`). Changing the question hides the
##   guess without ending it, and coming back shows it again while it lives;
## - for an `AsyncValue` base, the base is `ready`: no layer shows over a
##   placeholder, over `loading` before the first answer, over an older
##   question's answer while `pending`, or over `failed`;
## - and, when it has a `confirm` predicate, the predicate is false over the
##   base. So a guess is never shown together with its own confirmation.
##
## *Lifetime.* `guess` shows the layer in the caller's batch, so it shows in
## the frame of the ask. A guess ends once, in one of these ways:
##
## - `revert` (the write failed, or never started) removes it in the
##   caller's batch, so a failed write's layer is gone in the frame whose
##   hook reports the failure;
## - `succeeded` keeps it until the base confirms it, *confirming*:
##   - with `confirm`, when the predicate holds over the base (for the
##     guess's question, over a `ready` async base);
##   - with no `confirm`, over an `AsyncValue` base (`refreshOnSuccess`, the
##     default): `succeeded` asks the base again with a quiet `refresh`, and
##     the guess is confirmed by the first state after that in which the base
##     is `ready` and not `inFlight` for the guess's question. A read that
##     started before the success was replaced by the refresh, so its answer
##     cannot confirm it. When the guess's question is not the current one,
##     no refresh is made: coming back asks it afresh, and that answer
##     confirms;
##   - with no `confirm` otherwise (a plain base, or `refreshOnSuccess =
##     false`): confirmed at once, for a caller that writes the truth in the
##     same batch.
##   The check is made by the overlay's own computation in the flush, so a
##   truth written in the same batch as `succeeded` ends the guess in that
##   flush;
## - `confirm` removes it at once, as confirmed (the caller wrote the truth);
## - at `timeoutMs` after `succeeded`, a guess still confirming ends
##   *expired*: its layer goes, and `onEnd(expired)` runs. Expiry is not a
##   failure of the write, which did succeed: the action's outcome stays
##   `answered`. It bounds how long a guess can stay up when the base never
##   shows the write (the service dropped it, or the predicate is wrong);
## - a later guess with the same non-empty `key` *supersedes* it, in the
##   batch that shows the new one, so no frame shows neither;
## - the overlay's end *drops* it.
##
## `onEnd` is called once when a guess ends, with how it ended, in the batch
## that removes its layer, untracked; never for `dropped`. An ordinary error
## it raises is an error of the graph: it goes to the nearest error handler
## above the overlay (`onError`), and with none it is raised to the code
## that ended the guess (for an action's run, the code that settled the
## run, and that run's `onSettled` is then not called). A `Defect`
## propagates.
##
## *Writes.* For an action, make it with the `createAction` overload of this
## module, which takes `guess = overlay.guessing(...)` and returns an
## `OptimisticAction` (asked with `call` like any action). It is a separate
## instantiation of the action machinery, so an action made without `guess`
## carries none of this code. Each new run begins a guess in the batch that turns
## `inFlight` true, before the run starts (so a run that fails at once shows
## no frame of its guess); a refused ask begins none; an ask coalesced into
## a waiting run replaces that run's edit in its place; a waiting run dropped
## when its action ends reverts its guess; a settling run settles its guess
## (answered: `succeeded`; otherwise `revert`) first in the batch that runs
## its hook. For any other write, such as a stream, keep the `Guess` and call
## `settle` from its `onSettled`; a stream the ViewModel stops settles
## nothing, so the code that stops it says what happens to the guess.
##
## *Ownership.* The overlay lives in a reactive root under the current owner
## and ends with it (or with `dispose`): its timers are cancelled, its live
## guesses are `dropped` without `onEnd`, a later `guess` returns a guess
## that is already `dropped`, and `val` is the base.
##
## Imported by nothing else in IsoNim: a page that does not use it carries
## none of its code. Not yet a stable API. Works on the C and JS backends;
## time comes from nim-everywhere, so tests drive the timeout with
## `FakeAsyncContext`.

import nim_everywhere/time

import isonim/core/[signals, computation, owner, batch, graph]
import ./async_value
# The private run machinery of the action module, instantiated here for
# actions whose runs guess; nothing else in IsoNim instantiates it.
import ./actions {.all.}

export OutcomeKind, Outcome

type
  Edit*[T] = proc(base: T): T
    ## A layer: the value shown, computed from the base (or from the layers
    ## below it). Called whenever the overlay recomputes while the layer is
    ## applied, so it must be a function of its argument; it returns a new
    ## value and does not change its argument.

  GuessState* {.pure.} = enum
    ## Where a guess is. The first two are live (the layer may be applied);
    ## the rest are ends, each reached once.
    waiting,    ## Shown; the write it stands for has not settled.
    confirming, ## The write succeeded (or may have reached the service):
                ## shown until the base confirms it or the timeout.
    confirmed,  ## Ended: the base shows it.
    reverted,   ## Ended: the write failed or never started, or `revert`.
    expired,    ## Ended: no confirmation within the timeout.
    superseded, ## Ended: a later guess with the same key replaced it.
    dropped     ## Ended: the overlay ended (its owner, or `dispose`).

  Overlay*[T] = ref object
    ## A base value with guesses layered over it (see the module
    ## documentation). `val`, `base`, `optimistic` and `liveGuesses` are
    ## tracked reads. Not yet a stable API.
    baseFn: proc(): T
    readyFn: proc(): bool     ## nil: a plain base, always ready.
    inFlightFn: proc(): bool  ## nil: a plain base, never in flight.
    refreshFn: proc()         ## nil: nothing to ask again on success.
    question: Memo[int]       ## The current question's number.
    hasQuestion: bool         ## False: no question, every number is 0.
    guesses: seq[Guess[T]]    ## The live guesses, in the order made.
    layers: Signal[int]       ## Bumped when a layer is added, removed or
                              ## re-edited.
    live: Signal[int]         ## `guesses.len`, for `liveGuesses`.
    confirming: Signal[int]   ## Bumped when a guess starts confirming.
    shown: T                  ## The last value `stamp` computed.
    applied: int              ## How many layers `shown` has.
    stamp: Memo[int]          ## Changes when `shown` or `applied` does.
    optimisticMemo: Memo[bool]
    source: ComputationBase
      ## The overlay's own computation: an `onEnd` error is reported as its
      ## error, so it reaches the handlers above the overlay.
    disposeRoot: proc() {.closure.}
    disposed: bool

  Guess*[T] = ref object
    ## One guess of an overlay (see the module documentation). `state` and
    ## `ended` are tracked reads. Not yet a stable API.
    overlay: Overlay[T]
    edit: Edit[T]
    confirmFn: proc(base: T): bool
    onEnd: proc(state: GuessState)
    key: string
    question: int             ## The overlay's question number when made.
    timeoutMs: int
    timer: TimerHandle
    stateSignal: Signal[GuessState]

const DefaultConfirmTimeoutMs* = 10_000
  ## How long a successful write's guess waits for the base to confirm it
  ## by default: five round trips of the slowest profile of IsoNim's network
  ## simulator (2 000 ms of latency each).

proc isLive(state: GuessState): bool {.inline.} =
  state <= GuessState.confirming

proc currentQuestion[T](o: Overlay[T]): int =
  ## The current question's number (tracked); 0 with no question.
  if o.hasQuestion: o.question.val else: 0

proc runOnEnd[T](o: Overlay[T]; hook: proc(state: GuessState);
                 state: GuessState) =
  ## Run an `onEnd` hook, untracked. An ordinary error it raises is an error
  ## of the graph, reported as the error of the overlay's own computation; a
  ## `Defect` is not caught.
  try:
    untrack(proc() = hook(state))
  except CatchableError as e:
    if o.source != nil: handleError(o.source, e)
    else: raise e

proc bump(s: Signal[int]) {.inline.} =
  s.val = s.value + 1

proc finish[T](g: Guess[T]; state: GuessState) =
  ## End a live guess with `state`: remove its layer, cancel its timer and
  ## call its hook, in one batch.
  if not g.stateSignal.value.isLive: return
  let o = g.overlay
  if g.timer != nil:
    cancelTimer(g.timer)
    g.timer = nil
  let at = o.guesses.find(g)
  if at >= 0: o.guesses.delete(at)
  batch proc() =
    g.stateSignal.val = state
    o.layers.bump()
    o.live.val = o.guesses.len
    if g.onEnd != nil and state != GuessState.dropped:
      o.runOnEnd(g.onEnd, state)

proc endOverlay[T](o: Overlay[T]) =
  ## The overlay's owner ended (or `dispose`): drop every live guess, with
  ## no hook, and cancel their timers.
  if o.disposed: return
  o.disposed = true
  o.source = nil
  let live = o.guesses
  o.guesses = @[]
  batch proc() =
    for g in live:
      if g.timer != nil:
        cancelTimer(g.timer)
        g.timer = nil
      g.stateSignal.val = GuessState.dropped
    o.live.val = 0

proc fold[T](o: Overlay[T]; value: var T): int =
  ## Fold the base through the applied layers into `value`; returns how
  ## many were applied. Tracked: the base, the question and readiness.
  let base = o.baseFn()
  if o.guesses.len == 0 or (o.readyFn != nil and not o.readyFn()):
    value = base
    return 0
  let question = o.currentQuestion()
  for g in o.guesses:
    if g.question != question: continue
    # The predicate reads the base without any layer: a guess cannot
    # confirm itself, and one that the base already shows is not applied.
    if g.confirmFn != nil and g.confirmFn(base): continue
    if result == 0: value = g.edit(base)
    else: value = g.edit(value)
    inc result
  if result == 0: value = base

proc checkConfirmations[T](o: Overlay[T]) =
  ## The body of the overlay's own computation: end every confirming guess
  ## the base now confirms. Tracks the base only while a guess is
  ## confirming.
  if o.source == nil and not o.disposed:
    o.source = ComputationBase(getOwner())
  discard o.confirming.val
  var waiting = false
  for g in o.guesses:
    if g.stateSignal.value == GuessState.confirming:
      waiting = true
      break
  if not waiting: return
  let question = o.currentQuestion()
  if o.readyFn != nil and not o.readyFn(): return
  let inFlight = o.inFlightFn != nil and o.inFlightFn()
  let base = o.baseFn()
  var confirmed: seq[Guess[T]]
  for g in o.guesses:
    if g.stateSignal.value != GuessState.confirming or
        g.question != question:
      continue
    if g.confirmFn != nil:
      if g.confirmFn(base): confirmed.add g
    elif not inFlight:
      # No predicate: `succeeded` asked the base again, so the first answer
      # with no call running is one fetched after the success.
      confirmed.add g
  if confirmed.len > 0:
    untrack proc() =
      batch proc() =
        for g in confirmed: g.finish(GuessState.confirmed)

proc newOverlay[T](base: proc(): T; ready, inFlight: proc(): bool;
                   refresh: proc(); question: proc(o: Overlay[T]): Memo[int]):
    Overlay[T] =
  let o = Overlay[T](baseFn: base, readyFn: ready, inFlightFn: inFlight,
                     refreshFn: refresh)
  o.layers = createSignal(0)
  o.live = createSignal(0)
  o.confirming = createSignal(0)
  createRoot proc(dispose: proc()) =
    o.disposeRoot = dispose
    if question != nil:
      o.question = question(o)
      o.hasQuestion = true
    var stamp = 0
    var first = true
    o.stamp = createMemo(proc(): int =
      discard o.layers.val
      var value: T
      let applied = o.fold(value)
      when compiles(value == value):
        if not first and applied == o.applied and value == o.shown:
          return stamp
      first = false
      o.shown = value
      o.applied = applied
      inc stamp
      stamp)
    o.optimisticMemo = createMemo(proc(): bool =
      discard o.stamp.val
      o.applied > 0)
    # The overlay's own computation. It is pure, so in a flush it runs with
    # the memos, before any effect, and a guess the flush confirms has ended
    # before a View reads the overlay.
    createComputed proc() = o.checkConfirmations()
    onCleanup proc() = o.endOverlay()
  o

proc questionNumbers[T, Q](question: proc(): Q): proc(o: Overlay[T]): Memo[int] =
  ## The memo that numbers the questions the overlay sees. An equal question
  ## gets its number back while a live guess was made over it; a question no
  ## live guess refers to is forgotten when another one is asked.
  result = proc(o: Overlay[T]): Memo[int] =
    var seen: seq[(Q, int)]
    var next = 0
    createMemo(proc(): int =
      let q = question()
      for entry in seen:
        if entry[0] == q: return entry[1]
      var kept: seq[(Q, int)]
      for entry in seen:
        for g in o.guesses:
          if g.question == entry[1]:
            kept.add entry
            break
      inc next
      kept.add((q, next))
      seen = kept
      next)

proc createOverlay*[T](base: proc(): T): Overlay[T] =
  ## An overlay over the tracked accessor `base`, with no question: every
  ## live guess is applied (unless its predicate holds). A guess with no
  ## `confirm` is confirmed by `succeeded` at once. The overlay ends with
  ## the current owner. Not yet a stable API.
  newOverlay[T](base, nil, nil, nil, nil)

proc createOverlay*[T, Q](base: proc(): T; question: proc(): Q): Overlay[T] =
  ## An overlay over the tracked accessor `base`, bound to the tracked
  ## `question`: a guess is applied only while `question` equals (`==`) what
  ## it returned when the guess was made. Not yet a stable API.
  newOverlay[T](base, nil, nil, nil, questionNumbers[T, Q](question))

proc createOverlay*[T, Q](base: AsyncValue[T]; question: proc(): Q;
                          refreshOnSuccess = true): Overlay[T] =
  ## An overlay over the async value `base`, bound to `question`, which is
  ## the input function `base` was made with (an `AsyncValue` does not
  ## expose its question). A guess is applied only while `base` is `ready`
  ## for the question it was made over. With `refreshOnSuccess`, a guess
  ## with no `confirm` is confirmed by an answer fetched after its write
  ## succeeded (`succeeded` refreshes `base` quietly); without it, by
  ## `succeeded` at once. Not yet a stable API.
  let av = base
  newOverlay[T](proc(): T = av.val, proc(): bool = av.ready,
                proc(): bool = av.inFlight,
                (if refreshOnSuccess: (proc() = av.refresh()) else: nil),
                questionNumbers[T, Q](question))

proc val*[T](o: Overlay[T]): T =
  ## What the View shows (tracked): the base passed through the edit of
  ## every applied layer, oldest first; the base when none is applied, and
  ## after the overlay ended.
  if o.disposed: return o.baseFn()
  discard o.stamp.val
  o.shown

proc value*[T](o: Overlay[T]): T =
  ## `val`, untracked.
  untrack(proc(): T = o.val)

proc base*[T](o: Overlay[T]): T =
  ## The base, without any layer (tracked).
  o.baseFn()

proc optimistic*[T](o: Overlay[T]): bool =
  ## A layer is applied to `val` (tracked): what `val` shows is, at least in
  ## part, a guess.
  if o.disposed: return false
  o.optimisticMemo.val

proc liveGuesses*[T](o: Overlay[T]): int =
  ## The guesses that have not ended, applied or not (tracked).
  o.live.val

proc isDisposed*[T](o: Overlay[T]): bool =
  ## True once `o` has ended, by `dispose` or with its owner.
  o.disposed

proc dispose*[T](o: Overlay[T]) =
  ## End `o` before its owner does: its live guesses are `dropped` without
  ## `onEnd`, their timers cancelled. Calling it again does nothing.
  if o.disposeRoot != nil:
    # Call, then clear (a local copy could be freed by the clear first
    # under ARC/ORC).
    o.disposeRoot()
    o.disposeRoot = nil

proc guess*[T](o: Overlay[T]; edit: Edit[T];
               confirm: proc(base: T): bool = nil;
               timeoutMs = DefaultConfirmTimeoutMs;
               key = "";
               onEnd: proc(state: GuessState) = nil): Guess[T] =
  ## Show `edit` as a new layer over the base, above the existing ones, in
  ## the caller's batch. `confirm` is a predicate over the base (without the
  ## layers): while it holds the layer is not applied, and once the write has
  ## succeeded it ends the guess `confirmed`. `timeoutMs` bounds the wait for
  ## confirmation after `succeeded`; it must be at least 1, or `ValueError`
  ## is raised. A non-empty `key` supersedes every live guess of the overlay
  ## with the same key, in the same batch. `onEnd` is called once when the
  ## guess ends (never for `dropped`). The guess is bound to the overlay's
  ## current question. On an overlay that has ended, the guess returned is
  ## already `dropped`. Not yet a stable API.
  if timeoutMs < 1:
    raise newException(ValueError,
                       "a guess's timeoutMs must be at least 1, got " &
                       $timeoutMs)
  let g = Guess[T](overlay: o, edit: edit, confirmFn: confirm, onEnd: onEnd,
                   key: key, timeoutMs: timeoutMs)
  if o.disposed:
    g.stateSignal = createSignal(GuessState.dropped)
    return g
  g.stateSignal = createSignal(GuessState.waiting)
  g.question = untrack(proc(): int = o.currentQuestion())
  var replaced: seq[Guess[T]]
  if key.len > 0:
    for h in o.guesses:
      if h.key == key: replaced.add h
  batch proc() =
    for h in replaced: h.finish(GuessState.superseded)
    o.guesses.add g
    o.layers.bump()
    o.live.val = o.guesses.len
  g

proc succeeded*[T](g: Guess[T]) =
  ## The write succeeded: keep the layer until the base confirms it, or end
  ## it `expired` after its timeout (see the module documentation). With no
  ## `confirm` over an async base made with `refreshOnSuccess`, asks the base
  ## again quietly when the guess's question is the current one; with no
  ## `confirm` otherwise, ends it `confirmed` at once. Does nothing unless
  ## the guess is `waiting`.
  if g.stateSignal.value != GuessState.waiting: return
  let o = g.overlay
  if g.confirmFn == nil and o.refreshFn == nil:
    g.finish(GuessState.confirmed)
    return
  batch proc() =
    g.stateSignal.val = GuessState.confirming
    g.timer = scheduleAt(g.timeoutMs, proc() =
      if g.stateSignal.value == GuessState.confirming:
        g.finish(GuessState.expired))
    if g.confirmFn == nil and
        g.question == untrack(proc(): int = o.currentQuestion()):
      # Replaces a read in flight, whose answer may predate the write.
      o.refreshFn()
    o.confirming.bump()

proc revert*[T](g: Guess[T]) =
  ## Remove the layer now, in the caller's batch: the guess ends `reverted`.
  ## Does nothing once it has ended.
  g.finish(GuessState.reverted)

proc confirm*[T](g: Guess[T]) =
  ## Remove the layer now, as `confirmed`: the caller has written the truth
  ## into the base. Does nothing once it has ended.
  g.finish(GuessState.confirmed)

proc settleKind[T](g: Guess[T]; kind: OutcomeKind) =
  if kind == OutcomeKind.answered: g.succeeded()
  else: g.revert()

proc settle*[T, R](g: Guess[T]; outcome: Outcome[R]) =
  ## Settle the guess by the outcome of its write: `answered` is
  ## `succeeded`; `failed`, `interrupted` and `refused` are `revert`. For a
  ## write that is not an action, such as a stream: call it from the
  ## write's `onSettled`.
  g.settleKind(outcome.kind)

proc replace*[T](g: Guess[T]; edit: Edit[T]) =
  ## Change the edit of a live guess, keeping its place among the layers.
  ## Does nothing once it has ended.
  if not g.stateSignal.value.isLive: return
  g.edit = edit
  g.overlay.layers.bump()

proc state*[T](g: Guess[T]): GuessState =
  ## Where the guess is (tracked).
  g.stateSignal.val

proc ended*[T](g: Guess[T]): bool =
  ## The guess has ended, one way or another (tracked).
  not g.stateSignal.val.isLive

proc guessing*[A, T](o: Overlay[T]; edit: proc(arg: A): Edit[T];
                     confirm: proc(arg: A; base: T): bool = nil;
                     timeoutMs = DefaultConfirmTimeoutMs;
                     onEnd: proc(arg: A; state: GuessState) = nil):
    Optimistic[A] =
  ## The `guess` option of `createAction`: each run of the action makes a
  ## guess over `o` whose layer is `edit(arg)`, confirmed by
  ## `confirm(arg, base)` (or, with none, as `guess` says), with
  ## `timeoutMs` and `onEnd(arg, state)`. When an ask is coalesced into a
  ## waiting run, the run's guess takes the new argument: its layer becomes
  ## `edit(newArg)` in the same place, and `confirm` and `onEnd` receive the
  ## new argument. `timeoutMs` must be at least 1, or `ValueError` is raised
  ## here. Not yet a stable API.
  if timeoutMs < 1:
    raise newException(ValueError,
                       "a guess's timeoutMs must be at least 1, got " &
                       $timeoutMs)
  # Untracked: an ask made from an effect must not make what `edit` reads a
  # dependency of that effect. The action calls these as they are.
  result.begin = proc(arg: A): GuessRun[A] =
    let current = new(A)
    current[] = arg
    var check: proc(base: T): bool
    if confirm != nil:
      check = proc(base: T): bool = confirm(current[], base)
    var hook: proc(state: GuessState)
    if onEnd != nil:
      hook = proc(state: GuessState) = onEnd(current[], state)
    let g = untrack(proc(): Guess[T] =
      o.guess(edit(arg), check, timeoutMs, "", hook))
    GuessRun[A](
      settle: proc(kind: OutcomeKind) = g.settleKind(kind),
      reedit: proc(arg: A) =
        current[] = arg
        untrack(proc() = g.replace(edit(arg))))

type
  OptimisticAction*[A, R] = distinct Action[A, R]
    ## An action whose runs show guesses over an overlay (see the module
    ## documentation), made by `createAction` with `guess`. It is not an
    ## `Action[A, R]`, so it cannot be asked through the plain `call` by
    ## mistake. Not yet a stable API.

proc createAction*[A, R](run: proc(arg: A): PlatformFuture[R];
                         lane: Lane = nil;
                         whenBusy = WhenBusy.queue;
                         onSettled: proc(arg: A;
                                         outcome: Outcome[R]) = nil;
                         guess: Optimistic[A]): OptimisticAction[A, R] =
  ## An action like the one `createAction` of `isonim/services/actions`
  ## makes from the same arguments, whose runs also show guesses: `guess`
  ## (made by `guessing`) begins a guess for each new run in the batch that
  ## turns `inFlight` true, before the run starts; a refused ask begins
  ## none; an ask coalesced into a waiting run re-edits that run's guess in
  ## its place; a waiting run dropped when its action or lane ends reverts
  ## its guess; a settling run settles its guess first in the batch that
  ## runs `onSettled` (answered: kept until confirmed; otherwise reverted),
  ## also after the action ended. Not yet a stable API.
  if guess.begin == nil:
    raise newException(ValueError,
                       "an optimistic action needs a guess (see `guessing`)")
  OptimisticAction[A, R](createGuessedAction(run, lane, whenBusy, onSettled,
                                             guess))

proc call*[A, R](action: OptimisticAction[A, R]; arg: A):
    PlatformFuture[Outcome[R]] =
  ## Ask for a run with `arg`, showing its guess (see `call` of
  ## `isonim/services/actions`, whose outcome rules it follows). Not yet a
  ## stable API.
  callGuessed(Action[A, R](action), arg)

proc inFlight*[A, R](action: OptimisticAction[A, R]): bool =
  ## A run of `action` is running or waiting (tracked).
  Action[A, R](action).inFlight

proc lane*[A, R](action: OptimisticAction[A, R]): Lane =
  ## The lane `action` runs on.
  Action[A, R](action).lane

proc isDisposed*[A, R](action: OptimisticAction[A, R]): bool =
  ## True once `action` has ended, by `dispose` or with its owner.
  Action[A, R](action).isDisposed

proc dispose*[A, R](action: OptimisticAction[A, R]) =
  ## End `action` before its owner does (see `dispose` of
  ## `isonim/services/actions`): its waiting runs are dropped and their
  ## guesses reverted; a running run still settles its guess.
  Action[A, R](action).dispose()
