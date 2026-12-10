## Optimistic overlays and optimistic actions (`isonim/services/optimistic`:
## the overlay, and the `createAction` overload that takes `guess`), under
## fake time.
##
## `tests/test_actions.nim` (suite `actions_lane_policies`) covers how
## actions run on lanes: the policies, outcomes, disposal and hooks. This
## file covers what an action, or any other write, shows *before* its
## answer: a guess layered over a base value and never written into it. A
## guess shows in the frame its ask makes; a failed write removes it in the
## frame whose hook reports the failure; a successful one keeps it until
## the base confirms it (a predicate over the base, or an answer fetched
## after the success), or until its timeout, which ends it `expired` and is
## not a failure; guesses stack in ask order and removing one keeps the
## others over the current base; a guess applies only for the question it
## was made over and only over a `ready` async base; a key supersedes; the
## policies (refuse, coalesce, a waiting run dropped at disposal) begin,
## re-edit and revert guesses; a stream settles one from its hook; the
## overlay ends with its owner; an `onEnd` that raises is an error of the
## graph. Scenarios 18 to 21 cover the defaults a caller overrides: the
## overlay's timeout as the default of its guesses, `onTimeout` (keep the
## guess, ask the base once more, or expire), `showWhileLoading`, and a
## guess's own choice of the quiet refresh.
##
## Every scenario records, with a View effect, each value the overlay shows
## and asserts on those frames, so "in the same frame" and "never shown"
## are checked as a renderer would see them. The outcome of `call` and the
## service's answers travel through platform futures, which on JS are
## promises whose callbacks run on a microtask, so each case is an
## asynchronous scenario on both backends (the shape of
## `tests/test_actions.nim`); each reports its own `[OK]` / `[FAILED]`
## line, and the process fails unless every scenario reported success.
##
## MOCK POLICY (workspace rule: every mock justified in the header). One
## recording list service, `Store`: it keeps a list of items per list id,
## answers a read with the list as it was when the read was made, and
## answers a write after a chosen latency, recording the item into the list
## on success when told to, or failing on cue. It reports every read it
## received, which a real service would not and which the default
## confirmation tests assert ("one refresh after the success"). Its futures
## are real `Deferred`s settled by timers on the nim-everywhere clock,
## driven by `FakeAsyncContext`. The stream scenario uses the shared
## recording stream service (`helpers/async_recording_service`) for the
## same reason. Two cases use an inline `run` that raises or returns nil,
## because that exact behaviour is their point. The overlay, the action
## module, the async value, the signals, effects, owners, error handlers
## and futures are the real ones.

import std/[options, sequtils, strutils, tables]

import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[signals, owner, computation, batch, graph]
import isonim/services/[actions, async_value, deferred, optimistic,
                        readiness]

import helpers/async_recording_service

type
  Items = seq[string]

  Store = ref object
    ## The service's side of the lists.
    lists: Table[string, Items]
    readLatencyMs: int
    writeLatencyMs: int
    writeLatencies: Table[string, int]   ## Per item.
    writeFailures: Table[string, string] ## Items whose write fails.
    recordWrites: bool                   ## A successful write adds its item.
    target: string                       ## The list writes go to.
    reads: seq[string]                   ## Every read, as "list@time".

  Fx = ref object
    ## One overlay over an async list, with a View effect that records
    ## every frame.
    ctx: FakeAsyncContext
    store: Store
    listId: Signal[string]
    items: AsyncValue[Items]
    o: Overlay[Items]
    marks: ReadinessMarks
    doneCount: int
    errors: Signal[string]
    ends: ref seq[string]
    frames: seq[string]
    stop: proc()
    stopRecord: proc()
    owner: OwnerBase

  Scenario = ref object
    name: string
    failures: seq[string]

proc expect(s: Scenario; ok: bool; what: string) =
  if not ok: s.failures.add what

proc report(s: Scenario): bool =
  if s.failures.len == 0:
    echo "  [OK] ", s.name
  else:
    echo "  [FAILED] ", s.name
    for f in s.failures: echo "    Check failed: ", f
  s.failures.len == 0

when not defined(js):
  proc stepAsync(ctx: FakeAsyncContext; ms: int) {.async.} =
    ## On C a future's callback runs at the next poll, which `step` does.
    ctx.step(ms)

proc newStore(): Store =
  Store(lists: {"L1": @["a"], "L2": @["c"]}.toTable, readLatencyMs: 5,
        writeLatencyMs: 10, target: "L1")

proc read(store: Store; ctx: FakeAsyncContext; list: string):
    PlatformFuture[Items] =
  ## The list as it is now, answered after the read latency.
  store.reads.add list & "@" & $ctx.now
  let snapshot = store.lists.getOrDefault(list)
  let d = newDeferred[Items]("read")
  discard scheduleAt(store.readLatencyMs, proc() = d.resolve(snapshot))
  d.future

proc write(store: Store; item: string): PlatformFuture[string] =
  ## Answers "saved:<item>" after the item's latency, adding it to the
  ## target list first when writes are recorded; or fails on cue.
  let d = newDeferred[string]("write")
  let failure = store.writeFailures.getOrDefault(item, "")
  discard scheduleAt(store.writeLatencies.getOrDefault(item,
                                                        store.writeLatencyMs),
    proc() =
      if failure.len > 0:
        d.reject(failure)
      else:
        if store.recordWrites:
          store.lists.mgetOrPut(store.target, @[]).add item
        d.resolve("saved:" & item))
  d.future

proc writer(store: Store): proc(item: string): PlatformFuture[string] =
  result = proc(item: string): PlatformFuture[string] = store.write(item)

proc appendEdit(x: string): Edit[Items] =
  result = proc(base: Items): Items = base & @[x]

proc appendOf(x: string): Edit[Items] = appendEdit(x)

proc holds(x: string; base: Items): bool = x in base

proc holdsOf(x: string): proc(base: Items): bool =
  result = proc(base: Items): bool = x in base

proc endLog(ends: ref seq[string]): proc(arg: string; state: GuessState) =
  result = proc(arg: string; state: GuessState) =
    ends[].add arg & ": " & $state

proc endOf(ends: ref seq[string]; name: string): proc(state: GuessState) =
  result = proc(state: GuessState) = ends[].add name & ": " & $state

proc describe(o: Outcome[string]): string =
  case o.kind
  of OutcomeKind.answered: "answered " & o.value
  of OutcomeKind.failed: "failed " & o.error
  of OutcomeKind.interrupted: "interrupted"
  of OutcomeKind.refused: "refused"

proc newFx(ctx: FakeAsyncContext; readLatencyMs = 5;
           refreshOnSuccess = true; timeoutMs = DefaultConfirmTimeoutMs;
           showWhileLoading = false): Fx =
  ## The base: the list `listId` names, read from the store; the overlay
  ## over it, bound to the same question, with the overlay's options. When
  ## every option has the value the module documents as its default, the
  ## overlay is made without them, so a scenario that overrides nothing runs
  ## on the module's own defaults rather than on this helper's copy of them.
  let fx = Fx(ctx: ctx, store: newStore(), ends: new seq[string])
  fx.store.readLatencyMs = readLatencyMs
  fx.marks = newReadinessMarks()
  createRoot proc(d: proc()) =
    fx.stop = d
    fx.owner = getOwner()
    fx.listId = createSignal("L1")
    fx.errors = createSignal("")
    fx.items = createAsync(proc(): string = fx.listId.val,
      proc(list: string): PlatformFuture[Items] = fx.store.read(ctx, list),
      marks = fx.marks, element = "list",
      onDone = proc(list: string; value: Items) = inc fx.doneCount)
    if refreshOnSuccess and timeoutMs == DefaultConfirmTimeoutMs and
        not showWhileLoading:
      fx.o = createOverlay(fx.items, proc(): string = fx.listId.val)
    else:
      fx.o = createOverlay(fx.items, proc(): string = fx.listId.val,
                           refreshOnSuccess = refreshOnSuccess,
                           timeoutMs = timeoutMs,
                           showWhileLoading = showWhileLoading)
  fx

proc shown(fx: Fx): string = fx.o.value.join(",")

proc record(fx: Fx; extra: proc(): string = nil) =
  ## A View effect: one frame per change of what it reads, "items|opt|extra"
  ## ("-" when no layer is applied).
  createRoot proc(d: proc()) =
    fx.stopRecord = d
    createEffect proc() =
      var frame = fx.o.val.join(",") & "|" &
                  (if fx.o.optimistic: "opt" else: "-")
      if extra != nil: frame.add "|" & extra()
      fx.frames.add frame

proc itemsOf(frame: string): Items =
  let shown = frame.split('|')[0]
  if shown.len == 0: @[] else: shown.split(',')

proc countIn(frame, item: string): int = frame.itemsOf.count(item)

proc everyFrameSince(fx: Fx; start: int; item: string; times: int): bool =
  ## Every frame recorded from index `start` shows `item` exactly `times`
  ## times.
  for k in start ..< fx.frames.len:
    if fx.frames[k].countIn(item) != times: return false
  true

proc finish(fx: Fx) =
  if fx.stopRecord != nil: fx.stopRecord()
  fx.stop()

# --------------------------------------------------------------------------
# 1. Shows at once, and the base is never written.
# --------------------------------------------------------------------------

proc showsAtOnce(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  s.expect(fx.items.ready and fx.shown == "a", "the base answered: " & fx.shown)
  let marksBefore = fx.marks.marks.value.len
  let doneBefore = fx.doneCount
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
  fx.record(proc(): string = $save.inFlight)
  s.expect(fx.frames == @["a|-|false"], "the first frame: " & $fx.frames)
  discard save.call("b")
  s.expect(fx.frames == @["a|-|false", "a,b|opt|true"],
           "the guess and inFlight show in one frame: " & $fx.frames)
  s.expect(fx.o.optimistic and fx.o.liveGuesses == 1, "optimistic, one live")
  s.expect(fx.o.base == @["a"] and fx.items.value == @["a"],
           "the base is not written: " & $fx.items.value)
  s.expect(fx.items.status == AsyncStatus.ready and not fx.items.local and
           fx.items.done and not fx.items.inFlight,
           "the base's status, local, done and inFlight are unchanged")
  s.expect(fx.marks.marks.value.len == marksBefore and
           fx.doneCount == doneBefore,
           "no readiness mark and no onDone from the guess")
  await ctx.stepAsync(20)
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 2. Success keeps it until the predicate confirms it.
# --------------------------------------------------------------------------

proc successKeepsUntilConfirmed(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx, readLatencyMs = 10)
  await ctx.stepAsync(10)
  fx.store.recordWrites = true
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
  fx.record()
  let start = fx.frames.len
  var outcome = ""
  save.call("b").onComplete(proc(o: Outcome[string]) = outcome = o.describe,
                            proc(m: string) = outcome = "future failed")
  await ctx.stepAsync(10)
  s.expect(outcome == "answered saved:b", "the run answered: " & outcome)
  s.expect(fx.o.liveGuesses == 1 and fx.o.optimistic and fx.shown == "a,b",
           "after success the layer stays: " & fx.shown)
  s.expect(fx.ends[].len == 0, "not ended yet: " & $fx.ends[])
  await ctx.stepAsync(10)
  fx.items.refresh()            # answers at +30 with the stored item
  await ctx.stepAsync(9)
  s.expect(fx.o.liveGuesses == 1, "still confirming before the answer")
  await ctx.stepAsync(1)
  s.expect(fx.ends[] == @["b: confirmed"], "confirmed by the answer: " &
           $fx.ends[])
  s.expect(fx.o.liveGuesses == 0 and not fx.o.optimistic and
           fx.shown == "a,b", "the base shows it: " & fx.shown)
  s.expect(fx.everyFrameSince(start, "b", 1),
           "no frame shows b twice or not at all: " & $fx.frames)
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 3. Default confirmation over an async value: a refresh after success.
# --------------------------------------------------------------------------

proc defaultConfirmation(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx, readLatencyMs = 10)
  await ctx.stepAsync(10)
  fx.store.recordWrites = true
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, onEnd = fx.ends.endLog))
  fx.record()
  let start = fx.frames.len
  discard save.call("b")              # answers at +10
  await ctx.stepAsync(5)
  fx.items.refresh()                  # a read started before the success
  let readsBefore = fx.store.reads.len
  await ctx.stepAsync(5)              # the success: one quiet refresh
  s.expect(fx.store.reads.len == readsBefore + 1,
           "one read asked by the success: " & $fx.store.reads)
  await ctx.stepAsync(5)              # the earlier read would answer now
  s.expect(fx.o.liveGuesses == 1 and fx.shown == "a,b" and
           fx.ends[].len == 0,
           "the read from before the success does not confirm: " &
           fx.shown & " " & $fx.ends[])
  await ctx.stepAsync(5)              # the refresh answers
  s.expect(fx.ends[] == @["b: confirmed"], "the refresh's answer confirms: " &
           $fx.ends[])
  s.expect(fx.shown == "a,b" and not fx.o.optimistic, "the base shows it")
  s.expect(fx.everyFrameSince(start, "b", 1),
           "no frame shows b twice or not at all: " & $fx.frames)
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 4. Failure reverts in the frame that reports it.
# --------------------------------------------------------------------------

proc failureReverts(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  fx.store.writeFailures["b"] = "conflict"
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog),
    onSettled = proc(item: string; o: Outcome[string]) =
      if o.kind == OutcomeKind.failed: fx.errors.val = o.error)
  fx.record(proc(): string = fx.errors.val)
  var outcome = ""
  save.call("b").onComplete(proc(o: Outcome[string]) = outcome = o.describe,
                            proc(m: string) = outcome = "future failed")
  s.expect(fx.frames[^1] == "a,b|opt|", "shown at once: " & $fx.frames)
  await ctx.stepAsync(10)
  var firstError = ""
  for f in fx.frames:
    if f.endsWith("|conflict"):
      firstError = f
      break
  s.expect(firstError == "a|-|conflict",
           "the frame that first shows the error shows the base without the " &
           "edit: " & $fx.frames)
  s.expect(fx.ends[] == @["b: reverted"], "reverted: " & $fx.ends[])
  s.expect(outcome == "failed conflict", "the asker got the failure: " & outcome)
  s.expect(fx.o.liveGuesses == 0 and not fx.o.optimistic, "nothing live")
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 5. Stacked: one write's failure keeps the other's layer.
# --------------------------------------------------------------------------

proc stacked(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  block firstFails:
    let fx = newFx(ctx, readLatencyMs = 10)
    await ctx.stepAsync(10)
    fx.store.recordWrites = true
    fx.store.writeFailures["x"] = "conflict"
    let save = createAction(fx.store.writer, whenBusy = WhenBusy.queue,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
    fx.record()
    discard save.call("x")
    discard save.call("y")
    s.expect(fx.shown == "a,x,y", "A then B: " & fx.shown)
    let start = fx.frames.len
    await ctx.stepAsync(10)                   # x fails, y starts
    s.expect(fx.shown == "a,y" and fx.o.liveGuesses == 1,
             "A's layer goes, B's stays: " & fx.shown)
    await ctx.stepAsync(10)                   # y answers
    fx.items.refresh()
    await ctx.stepAsync(10)                   # the base holds y
    s.expect(fx.ends[] == @["x: reverted", "y: confirmed"],
             "A reverted, B confirmed: " & $fx.ends[])
    s.expect(fx.shown == "a,y" and not fx.o.optimistic, "the base: " & fx.shown)
    s.expect(fx.everyFrameSince(start - 1, "y", 1),
             "B never lost or doubled: " & $fx.frames)
    save.dispose()
    fx.finish()
  block secondFails:
    let fx = newFx(ctx, readLatencyMs = 10)
    await ctx.stepAsync(10)
    fx.store.writeFailures["y"] = "conflict"
    let save = createAction(fx.store.writer, whenBusy = WhenBusy.queue,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
    fx.record()
    discard save.call("x")
    discard save.call("y")
    let start = fx.frames.len
    await ctx.stepAsync(10)                   # x answers: confirming
    s.expect(fx.shown == "a,x,y" and fx.o.liveGuesses == 2,
             "both still applied: " & fx.shown)
    await ctx.stepAsync(10)                   # y fails
    s.expect(fx.shown == "a,x" and fx.o.liveGuesses == 1 and
             fx.ends[] == @["y: reverted"],
             "B's layer goes, A's stays while confirming: " & fx.shown & " " &
             $fx.ends[])
    s.expect(fx.everyFrameSince(start, "x", 1),
             "A never lost: " & $fx.frames)
    save.dispose()
    fx.finish()

# --------------------------------------------------------------------------
# 6. Rebase: a new base under a live guess.
# --------------------------------------------------------------------------

proc rebase(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  fx.store.writeLatencies["b"] = 100
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
  fx.record()
  discard save.call("b")
  fx.store.lists["L1"].add "z"
  fx.items.refresh()
  await ctx.stepAsync(5)
  s.expect(fx.o.base == @["a", "z"], "the new base: " & $fx.o.base)
  s.expect(fx.shown == "a,z,b" and fx.o.optimistic,
           "the edit over the new base: " & fx.shown)
  s.expect(fx.frames == @["a|-", "a,b|opt", "a,z,b|opt"],
           "frames: " & $fx.frames)
  await ctx.stepAsync(100)
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 7. Timeout: an unconfirmed success expires, and the write answered.
# --------------------------------------------------------------------------

proc timeout(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, timeoutMs = 100,
                          onEnd = fx.ends.endLog))
  fx.record()
  var outcome = ""
  save.call("b").onComplete(proc(o: Outcome[string]) = outcome = o.describe,
                            proc(m: string) = outcome = "future failed")
  await ctx.stepAsync(10)                     # success
  await ctx.stepAsync(99)
  s.expect(fx.shown == "a,b" and fx.o.liveGuesses == 1,
           "applied at timeoutMs - 1: " & fx.shown)
  await ctx.stepAsync(1)
  s.expect(fx.shown == "a" and fx.o.liveGuesses == 0 and
           fx.ends[] == @["b: expired"],
           "gone at timeoutMs, expired: " & fx.shown & " " & $fx.ends[])
  await ctx.stepAsync(500)
  s.expect(fx.ends[] == @["b: expired"], "onEnd once: " & $fx.ends[])
  s.expect(outcome == "answered saved:b", "the asker's outcome: " & outcome)
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 8. Question binding.
# --------------------------------------------------------------------------

proc questionBinding(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, timeoutMs = 100,
                          onEnd = fx.ends.endLog))
  fx.record()
  discard save.call("b")                      # over L1
  await ctx.stepAsync(10)                     # success at +10
  fx.listId.val = "L2"
  s.expect(not fx.o.optimistic and fx.frames[^1].countIn("b") == 0,
           "hidden in the frame the question changes: " & $fx.frames)
  await ctx.stepAsync(5)
  s.expect(fx.shown == "c" and not fx.o.optimistic and
           fx.o.liveGuesses == 1, "hidden over L2, still live: " & fx.shown)
  await ctx.stepAsync(5)
  fx.listId.val = "L1"
  await ctx.stepAsync(5)
  s.expect(fx.shown == "a,b" and fx.o.optimistic,
           "shown again on L1: " & fx.shown)
  await ctx.stepAsync(5)
  fx.listId.val = "L2"
  await ctx.stepAsync(85)                     # past the timeout, 100 ms after the success
  s.expect(fx.ends[] == @["b: expired"],
           "the timeout runs from the success regardless: " & $fx.ends[])
  fx.listId.val = "L1"
  await ctx.stepAsync(5)
  s.expect(fx.shown == "a" and not fx.o.optimistic, "gone: " & fx.shown)
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 9. Before the first answer.
# --------------------------------------------------------------------------

proc beforeFirstAnswer(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx, readLatencyMs = 20)
  fx.record()
  s.expect(fx.items.loading, "loading")
  let g = fx.o.guess(appendEdit("b"))
  s.expect(not fx.o.optimistic and fx.shown == "" and fx.o.liveGuesses == 1,
           "not applied while loading, but live: " & fx.shown)
  s.expect(g.state == GuessState.waiting, "waiting")
  await ctx.stepAsync(20)
  s.expect(fx.shown == "a,b" and fx.o.optimistic,
           "applied when the first answer arrives: " & fx.shown)
  s.expect(fx.frames == @["|-", "a,b|opt"], "no frame of the base alone: " &
           $fx.frames)
  g.revert()
  s.expect(fx.shown == "a" and g.state == GuessState.reverted and g.ended,
           "reverted: " & fx.shown)
  fx.finish()

# --------------------------------------------------------------------------
# 10. Policies: refuse, coalesce, and a waiting run dropped at disposal.
# --------------------------------------------------------------------------

proc policies(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  block refuse:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    var hooks: seq[string]
    let build = createAction(fx.store.writer, whenBusy = WhenBusy.refuse,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog),
      onSettled = proc(item: string; o: Outcome[string]) =
        hooks.add item & ": " & o.describe)
    fx.record()
    discard build.call("x")
    discard build.call("r")
    s.expect(fx.o.liveGuesses == 1 and fx.shown == "a,x",
             "a refused ask makes no guess: " & fx.shown)
    s.expect(fx.frames.allIt(it.countIn("r") == 0), "r never shown: " &
             $fx.frames)
    s.expect(hooks == @["r: refused"], "refused: " & $hooks)
    await ctx.stepAsync(20)
    s.expect(fx.ends[].allIt(not it.startsWith("r")), "no end for r: " &
             $fx.ends[])
    build.dispose()
    fx.finish()
  block coalesce:
    let fx = newFx(ctx, readLatencyMs = 10)
    await ctx.stepAsync(10)
    fx.store.recordWrites = true
    let workspace = newLane()
    let save = createAction(fx.store.writer, lane = workspace,
      whenBusy = WhenBusy.coalesce,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
    let other = createAction(fx.store.writer, lane = workspace,
      whenBusy = WhenBusy.queue,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
    fx.record()
    discard save.call("x")                    # runs
    discard save.call("y")                    # waits
    discard other.call("w")                   # waits after it
    s.expect(fx.shown == "a,x,y,w", "three layers in ask order: " & fx.shown)
    discard save.call("z")                    # joins y's run
    s.expect(fx.shown == "a,x,z,w",
             "the coalesced ask replaces the edit in its place: " & fx.shown)
    s.expect(fx.o.liveGuesses == 3, "no new guess: " & $fx.o.liveGuesses)
    s.expect(fx.frames.allIt(it.countIn("y") + it.countIn("z") <= 1),
             "never y and z together: " & $fx.frames)
    await ctx.stepAsync(30)                   # x, z, w answer
    fx.items.refresh()
    await ctx.stepAsync(10)
    s.expect(fx.ends[] == @["x: confirmed", "z: confirmed", "w: confirmed"],
             "each confirmed by its own (latest) argument: " & $fx.ends[])
    s.expect(fx.shown == "a,x,z,w" and not fx.o.optimistic, fx.shown)
    save.dispose()
    other.dispose()
    fx.finish()
  block dropped:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    let save = createAction(fx.store.writer, whenBusy = WhenBusy.queue,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
    fx.record()
    var outcomes: seq[string]
    save.call("x").onComplete(proc(o: Outcome[string]) = outcomes.add(o.describe),
                              proc(m: string) = discard)
    save.call("y").onComplete(proc(o: Outcome[string]) = outcomes.add(o.describe),
                              proc(m: string) = discard)
    s.expect(fx.shown == "a,x,y", fx.shown)
    save.dispose()
    s.expect(fx.ends[] == @["y: reverted"] and fx.shown == "a,x",
             "the dropped waiting run reverts its guess: " & $fx.ends[] & " " &
             fx.shown)
    await ctx.stepAsync(10)                   # x still settles
    s.expect(outcomes.len == 2 and "answered saved:x" in outcomes and
             "interrupted" in outcomes, "outcomes: " & $outcomes)
    s.expect(fx.o.liveGuesses == 1 and fx.shown == "a,x",
             "the running run's guess is confirming: " & fx.shown)
    fx.finish()

# --------------------------------------------------------------------------
# 11. Supersession by key.
# --------------------------------------------------------------------------

proc supersession(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  fx.record()
  let g1 = fx.o.guess(appendEdit("t1"), key = "title",
                      onEnd = fx.ends.endOf("g1"))
  let other = fx.o.guess(appendEdit("n"), onEnd = fx.ends.endOf("n"))
  let start = fx.frames.len
  let g2 = fx.o.guess(appendEdit("t2"), key = "title",
                      onEnd = fx.ends.endOf("g2"))
  s.expect(fx.frames.len == start + 1 and fx.frames[^1] == "a,n,t2|opt",
           "the new one replaces the old in one frame: " & $fx.frames)
  s.expect(g1.state == GuessState.superseded and
           fx.ends[] == @["g1: superseded"], "superseded: " & $fx.ends[])
  s.expect(other.state == GuessState.waiting, "another key is untouched")
  let framesBefore = fx.frames.len
  g1.settle(Outcome[string](kind: OutcomeKind.failed, error: "late"))
  g1.revert()
  g1.succeeded()
  s.expect(fx.frames.len == framesBefore and fx.shown == "a,n,t2" and
           fx.ends[] == @["g1: superseded"] and
           g1.state == GuessState.superseded,
           "the earlier write's later outcome changes nothing: " & $fx.frames)
  g2.revert()
  other.revert()
  fx.finish()

# --------------------------------------------------------------------------
# 12. A stream settles its guess from its hook.
# --------------------------------------------------------------------------

proc streamGuess(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let svc = newRecordingService(intervalMs = 10, chunkCount = 2)
  svc.streamFailAfter["p1"] = 1
  let ends = new seq[string]
  var frames: seq[string]
  var stop: proc()
  var transcript: Signal[Items]
  var prompt: Signal[Option[string]]
  var o: Overlay[Items]
  var reply: AsyncValue[seq[string]]
  var current: Guess[Items]
  createRoot proc(d: proc()) =
    stop = d
    transcript = createSignal[Items](@["hello"])
    prompt = createSignal(none(string))
    o = createOverlay(proc(): Items = transcript.val)
    reply = createAsyncStream(proc(): Option[string] = prompt.val,
      proc(p: Option[string]): ServiceStream[string] = svc.stream(p.get),
      onSettled = proc(p: Option[string]; outcome: Outcome[seq[string]]) =
        current.settle(outcome))
    createEffect proc() =
      frames.add $reply.status & "|" & o.val.join(",")
  proc send(p: string) =
    batch proc() =
      current = o.guess(appendEdit(p), confirm = holdsOf(p),
                        onEnd = ends.endOf(p))
      prompt.val = some(p)
  send("p1")
  s.expect(frames[^1] == "loading|hello,p1", "shown with the ask: " & $frames)
  await ctx.stepAsync(20)                     # one chunk, then the failure
  var firstFailed = ""
  for f in frames:
    if f.startsWith("failed"):
      firstFailed = f
      break
  s.expect(firstFailed == "failed|hello",
           "reverted in the frame that shows the stream failed: " & $frames)
  s.expect(ends[] == @["p1: reverted"], $ends[])
  send("p2")
  await ctx.stepAsync(30)                     # two chunks, then done
  s.expect(reply.done and current.state == GuessState.confirming and
           o.val == @["hello", "p2"],
           "answered starts confirming: " & $current.state & " " & $frames)
  transcript.val = @["hello", "p2"]
  s.expect(current.state == GuessState.confirmed and
           ends[] == @["p1: reverted", "p2: confirmed"] and
           o.val == @["hello", "p2"] and frames[^1] == "ready|hello,p2",
           "the truth confirms it: " & $ends[] & " " & $frames)
  s.expect(frames.allIt(it.countIn("p2") <= 1), "p2 never twice: " & $frames)
  stop()

# --------------------------------------------------------------------------
# 13. A run that fails at once shows no frame of its guess.
# --------------------------------------------------------------------------

proc failsAtOnce(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  proc failing(item: string): PlatformFuture[string] =
    ## Raises for "b", returns no future for anything else.
    if item == "b": raise newException(ValueError, "offline")
    result = nil
  let save = createAction(failing,
    guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog),
    onSettled = proc(item: string; o: Outcome[string]) =
      if o.kind == OutcomeKind.failed: fx.errors.val = item & " " & o.error)
  fx.record(proc(): string = fx.errors.val)
  discard save.call("b")
  discard save.call("c")
  s.expect(fx.frames.allIt(it.countIn("b") == 0 and it.countIn("c") == 0),
           "no frame shows either guess: " & $fx.frames)
  s.expect(fx.ends[] == @["b: reverted", "c: reverted"], $fx.ends[])
  s.expect(fx.frames[^1] == "a|-|c the action returned no future",
           "the failures are reported: " & $fx.frames)
  s.expect(fx.o.liveGuesses == 0, "nothing live")
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 14. A predicate reads the base without the layers.
# --------------------------------------------------------------------------

proc predicateReadsTheBase(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  let save = createAction(fx.store.writer,
    guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
  fx.record()
  discard save.call("b")
  await ctx.stepAsync(11)
  s.expect(fx.o.liveGuesses == 1 and fx.o.optimistic and fx.shown == "a,b" and
           fx.ends[].len == 0,
           "its own edit does not confirm it: " & $fx.ends[])
  let g = fx.o.guess(appendEdit("q"), confirm = holdsOf("q"))
  g.succeeded()
  s.expect(g.state == GuessState.confirming and fx.shown == "a,b,q",
           "direct: still confirming: " & $g.state)
  g.revert()
  # A waiting guess whose predicate already holds over the base is not
  # applied (the base shows it), and it stays waiting.
  let start = fx.frames.len
  let shownAlready = fx.o.guess(appendEdit("a"), confirm = holdsOf("a"))
  s.expect(fx.shown == "a,b" and fx.everyFrameSince(start, "a", 1),
           "not applied while the base shows it: " & $fx.frames)
  s.expect(shownAlready.state == GuessState.waiting, "still waiting")
  shownAlready.revert()
  save.dispose()
  fx.finish()

# --------------------------------------------------------------------------
# 15. The overlay ends with its owner.
# --------------------------------------------------------------------------

proc ownership(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  var o: Overlay[Items]
  var stopOverlay: proc()
  runWithOwner(fx.owner, proc() =
    createRoot proc(d: proc()) =
      stopOverlay = d
      o = createOverlay(fx.items, proc(): string = fx.listId.val))
  let waiting = o.guess(appendEdit("w"), onEnd = fx.ends.endOf("w"))
  let confirming = o.guess(appendEdit("c"), confirm = holdsOf("c"),
                           timeoutMs = 50, onEnd = fx.ends.endOf("c"))
  confirming.succeeded()
  s.expect(o.val == @["a", "w", "c"], "both applied: " & $o.val)
  stopOverlay()
  s.expect(o.isDisposed, "disposed with its owner")
  s.expect(waiting.state == GuessState.dropped and
           confirming.state == GuessState.dropped, "live guesses dropped")
  s.expect(o.val == @["a"] and not o.optimistic and o.liveGuesses == 0,
           "val is the base: " & $o.val)
  await ctx.stepAsync(200)
  s.expect(fx.ends[].len == 0, "no onEnd, no timer fired: " & $fx.ends[])
  let late = o.guess(appendEdit("l"), onEnd = fx.ends.endOf("l"))
  s.expect(late.state == GuessState.dropped and late.ended and
           o.val == @["a"], "a later guess is already dropped")
  late.revert()
  s.expect(fx.ends[].len == 0, "still no onEnd: " & $fx.ends[])
  # `dispose` ends one the same way.
  var o2: Overlay[Items]
  runWithOwner(fx.owner, proc() =
    o2 = createOverlay(fx.items, proc(): string = fx.listId.val))
  let g = o2.guess(appendEdit("x"), onEnd = fx.ends.endOf("x"))
  o2.dispose()
  o2.dispose()
  s.expect(o2.isDisposed and g.state == GuessState.dropped and
           fx.ends[].len == 0 and o2.val == @["a"], "dispose ends it")
  fx.finish()

# --------------------------------------------------------------------------
# 16. An onEnd that raises is an error of the graph.
# --------------------------------------------------------------------------

proc raisingOnEnd(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  var handled: seq[string]
  var o, plain: Overlay[Items]
  var truth: Signal[Items]
  var stop: proc()
  runWithOwner(fx.owner, proc() =
    createRoot proc(d: proc()) =
      stop = d
      onError proc(e: ref CatchableError) = handled.add e.msg
      truth = createSignal[Items](@[])
      o = createOverlay(fx.items, proc(): string = fx.listId.val)
      plain = createOverlay(proc(): Items = truth.val))
  proc raising(what: string): proc(state: GuessState) =
    result = proc(state: GuessState) =
      raise newException(ValueError, what & " " & $state)
  let g = o.guess(appendEdit("r"), onEnd = raising("r"))
  g.revert()
  s.expect(handled == @["r reverted"], "revert: once: " & $handled)
  s.expect(g.state == GuessState.reverted and o.liveGuesses == 0,
           "ended anyway")
  let e = o.guess(appendEdit("e"), confirm = holdsOf("e"), timeoutMs = 10,
                  onEnd = raising("e"))
  e.succeeded()
  await ctx.stepAsync(10)
  s.expect(handled == @["r reverted", "e expired"], "expiry: once: " & $handled)
  s.expect(e.state == GuessState.expired, "expired anyway")
  let k = plain.guess(appendEdit("k"), confirm = holdsOf("k"),
                      onEnd = raising("k"))
  k.succeeded()
  truth.val = @["k"]
  s.expect(handled == @["r reverted", "e expired", "k confirmed"],
           "confirmation in the flush: once: " & $handled)
  s.expect(k.state == GuessState.confirmed, "confirmed anyway")
  stop()
  fx.finish()

# --------------------------------------------------------------------------
# 17. The plain overloads, `replace`, `refreshOnSuccess = false`, and the
# timeout check.
# --------------------------------------------------------------------------

proc plainOverloads(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let ends = new seq[string]
  var stop: proc()
  var base: Signal[Items]
  var question: Signal[int]
  var o, bound: Overlay[Items]
  createRoot proc(d: proc()) =
    stop = d
    base = createSignal[Items](@["a"])
    question = createSignal(1)
    o = createOverlay(proc(): Items = base.val)
    bound = createOverlay(proc(): Items = base.val,
                          proc(): int = question.val)
  # A plain base with no predicate: `succeeded` confirms at once.
  let g = o.guess(appendEdit("b"), onEnd = ends.endOf("b"))
  s.expect(o.val == @["a", "b"] and o.optimistic, $o.val)
  g.succeeded()
  s.expect(g.state == GuessState.confirmed and ends[] == @["b: confirmed"] and
           o.val == @["a"], "confirmed by succeeded: " & $ends[])
  # `replace` keeps the layer's place.
  let first = o.guess(appendEdit("1"))
  let second = o.guess(appendEdit("2"))
  first.replace(appendEdit("1'"))
  s.expect(o.val == @["a", "1'", "2"], "same place: " & $o.val)
  first.revert()
  s.expect(o.val == @["a", "2"], "the other stays: " & $o.val)
  second.confirm()
  s.expect(second.state == GuessState.confirmed and o.val == @["a"],
           "confirm removes it")
  # A plain base bound to a question.
  let q = bound.guess(appendEdit("q"))
  question.val = 2
  s.expect(bound.val == @["a"] and not bound.optimistic and
           bound.liveGuesses == 1, "hidden on another question")
  question.val = 1
  s.expect(bound.val == @["a", "q"] and bound.optimistic, "shown again")
  q.revert()
  # The timeout must be positive.
  var raised = 0
  try: discard o.guess(appendEdit("t"), timeoutMs = 0)
  except ValueError: inc raised
  try: discard o.guessing(appendOf, timeoutMs = 0)
  except ValueError: inc raised
  try:
    discard createAction(proc(x: string): PlatformFuture[string] = nil,
                         guess = default(Optimistic[string]))
  except ValueError: inc raised
  s.expect(raised == 3 and o.liveGuesses == 0,
           "timeoutMs below 1, or an optimistic action with no guess, raises")
  stop()
  # An async base with `refreshOnSuccess = false`: confirmed at once.
  let fx = newFx(ctx, refreshOnSuccess = false)
  await ctx.stepAsync(5)
  let readsBefore = fx.store.reads.len
  let a = fx.o.guess(appendEdit("b"))
  a.succeeded()
  s.expect(a.state == GuessState.confirmed and
           fx.store.reads.len == readsBefore, "no refresh, confirmed")
  fx.finish()

# --------------------------------------------------------------------------
# 18. The overlay's timeout is the default of its guesses.
# --------------------------------------------------------------------------

proc overlayTimeout(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  block defaults:
    let fx = newFx(ctx)
    s.expect(fx.o.confirmTimeoutMs == DefaultConfirmTimeoutMs,
             "an overlay's default is DefaultConfirmTimeoutMs: " &
             $fx.o.confirmTimeoutMs)
    fx.finish()
  block overridden:
    let fx = newFx(ctx, timeoutMs = 50)
    await ctx.stepAsync(5)
    s.expect(fx.o.confirmTimeoutMs == 50, "the overlay's timeout: " &
             $fx.o.confirmTimeoutMs)
    var outcome = ""
    let save = createAction(fx.store.writer,
      guess = fx.o.guessing(appendOf, confirm = holds, onEnd = fx.ends.endLog))
    fx.record()
    save.call("b").onComplete(proc(o: Outcome[string]) = outcome = o.describe,
                              proc(m: string) = outcome = "future failed")
    await ctx.stepAsync(10)                   # b succeeds
    let own = fx.o.guess(appendEdit("c"), confirm = holdsOf("c"),
                         timeoutMs = 80, onEnd = fx.ends.endOf("c"))
    let plain = fx.o.guess(appendEdit("d"), confirm = holdsOf("d"),
                           onEnd = fx.ends.endOf("d"))
    own.succeeded()
    plain.succeeded()
    await ctx.stepAsync(49)
    s.expect(fx.shown == "a,b,c,d" and fx.ends[].len == 0,
             "all three applied at 49 ms: " & fx.shown & " " & $fx.ends[])
    await ctx.stepAsync(1)
    s.expect(fx.shown == "a,c" and fx.ends[] == @["b: expired", "d: expired"],
             "the overlay's 50 ms ends b (guessing) and d (guess): " &
             fx.shown & " " & $fx.ends[])
    await ctx.stepAsync(29)
    s.expect(fx.shown == "a,c", "c's own 80 ms: still applied at 79 ms: " &
             fx.shown)
    await ctx.stepAsync(1)
    s.expect(fx.shown == "a" and
             fx.ends[] == @["b: expired", "d: expired", "c: expired"],
             "c expires at its own 80 ms: " & fx.shown & " " & $fx.ends[])
    s.expect(outcome == "answered saved:b", "the write answered: " & outcome)
    save.dispose()
    fx.finish()
  block checked:
    var raised = 0
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      let base = createSignal[Items](@[])
      let av = createAsync(proc(): int = 1,
        proc(x: int): PlatformFuture[Items] = newDeferred[Items]("r").future)
      try: discard createOverlay(proc(): Items = base.val, timeoutMs = 0)
      except ValueError: inc raised
      try:
        discard createOverlay(proc(): Items = base.val, proc(): int = 1,
                              timeoutMs = 0)
      except ValueError: inc raised
      try: discard createOverlay(av, proc(): int = 1, timeoutMs = 0)
      except ValueError: inc raised
    s.expect(raised == 3, "an overlay's timeoutMs below 1 raises: " & $raised)
    stop()

# --------------------------------------------------------------------------
# 19. What a timeout does: `onTimeout`.
# --------------------------------------------------------------------------

proc timeoutChoice(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  block keep:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    var calls: seq[int]
    let g = fx.o.guess(appendEdit("b"), confirm = holdsOf("b"),
      timeoutMs = 20, onEnd = fx.ends.endOf("b"),
      onTimeout = proc(timeouts: int): AtTimeout =
        calls.add timeouts
        AtTimeout.keep)
    fx.record()
    g.succeeded()
    await ctx.stepAsync(60)                   # three timeouts
    s.expect(calls == @[1, 2, 3], "asked at every timeout, counted: " &
             $calls)
    s.expect(g.state == GuessState.confirming and fx.ends[].len == 0 and
             fx.shown == "a,b", "kept, confirming: " & fx.shown)
    s.expect(fx.frames == @["a,b|opt"], "never a frame without it: " &
             $fx.frames)
    fx.store.lists["L1"].add "b"
    fx.items.refresh()
    await ctx.stepAsync(5)
    s.expect(fx.ends[] == @["b: confirmed"] and not fx.o.optimistic,
             "confirmed later by the base: " & $fx.ends[])
    await ctx.stepAsync(100)
    s.expect(calls == @[1, 2, 3], "no timeout after the end: " & $calls)
    fx.finish()
  block refreshOnceConfirms:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    var hooks: seq[string]
    let save = createAction(fx.store.writer,
      guess = fx.o.guessing(appendOf, confirm = holds, timeoutMs = 50,
        onEnd = fx.ends.endLog,
        onTimeout = proc(item: string; timeouts: int): AtTimeout =
          hooks.add item & " " & $timeouts
          if timeouts == 1:
            fx.items.refresh()
            AtTimeout.keep
          else:
            AtTimeout.expire))
    fx.record()
    let start = fx.frames.len
    discard save.call("b")                    # answers at 15, not recorded
    await ctx.stepAsync(30)
    fx.store.lists["L1"].add "b"              # the service records it late
    let readsBefore = fx.store.reads.len
    await ctx.stepAsync(30)                   # 65: the first timeout
    s.expect(hooks == @["b 1"] and fx.store.reads.len == readsBefore + 1,
             "the hook asked the base again: " & $hooks & " " &
             $fx.store.reads)
    s.expect(fx.o.liveGuesses == 1 and fx.ends[].len == 0, "kept")
    await ctx.stepAsync(5)                    # the read answers
    s.expect(fx.ends[] == @["b: confirmed"] and hooks == @["b 1"],
             "that answer confirms it: " & $fx.ends[])
    s.expect(fx.everyFrameSince(start, "b", 1),
             "no frame shows b twice or not at all: " & $fx.frames)
    save.dispose()
    fx.finish()
  block refreshOnceThenExpire:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    var hooks: seq[string]
    let save = createAction(fx.store.writer,
      guess = fx.o.guessing(appendOf, confirm = holds, timeoutMs = 50,
        onEnd = fx.ends.endLog,
        onTimeout = proc(item: string; timeouts: int): AtTimeout =
          hooks.add item & " " & $timeouts
          if timeouts == 1:
            fx.items.refresh()
            AtTimeout.keep
          else:
            AtTimeout.expire))
    fx.record()
    discard save.call("x")                    # answers at 15, never recorded
    await ctx.stepAsync(10)
    let readsBefore = fx.store.reads.len
    await ctx.stepAsync(99)                   # 114: one ms before the second
    s.expect(hooks == @["x 1"] and fx.shown == "a,x" and
             fx.store.reads.len == readsBefore + 1,
             "kept past the first timeout, one read: " & $hooks & " " &
             fx.shown)
    await ctx.stepAsync(1)                    # 115: the second timeout
    s.expect(hooks == @["x 1", "x 2"] and fx.ends[] == @["x: expired"] and
             fx.shown == "a",
             "expired at the second: " & $hooks & " " & $fx.ends[])
    s.expect(fx.store.reads.len == readsBefore + 1, "no further read")
    save.dispose()
    fx.finish()
  block raising:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    var handled: seq[string]
    var o: Overlay[Items]
    var stop: proc()
    runWithOwner(fx.owner, proc() =
      createRoot proc(d: proc()) =
        stop = d
        onError proc(e: ref CatchableError) = handled.add e.msg
        o = createOverlay(fx.items, proc(): string = fx.listId.val))
    let g = o.guess(appendEdit("r"), confirm = holdsOf("r"), timeoutMs = 10,
      onEnd = fx.ends.endOf("r"),
      onTimeout = proc(timeouts: int): AtTimeout =
        raise newException(ValueError, "timeout " & $timeouts))
    g.succeeded()
    await ctx.stepAsync(10)
    s.expect(handled == @["timeout 1"], "the error reaches the handler: " &
             $handled)
    s.expect(g.state == GuessState.expired and fx.ends[] == @["r: expired"],
             "and the guess expires, the default: " & $fx.ends[])
    stop()
    fx.finish()

# --------------------------------------------------------------------------
# 20. Shown over loading, when the overlay says so.
# --------------------------------------------------------------------------

proc showOverLoading(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  block hiddenByDefault:
    let fx = newFx(ctx, readLatencyMs = 20)
    fx.record()
    s.expect(fx.items.loading, "loading, by default")
    let g = fx.o.guess(appendEdit("b"), confirm = holdsOf("b"),
                       onEnd = fx.ends.endOf("b"))
    s.expect(fx.shown == "" and not fx.o.optimistic and
             fx.o.liveGuesses == 1,
             "by default hidden while loading, and live: " & fx.shown)
    await ctx.stepAsync(20)
    s.expect(fx.shown == "a,b" and fx.o.optimistic and
             g.state == GuessState.waiting,
             "shown with the first answer: " & fx.shown & " " & $g.state)
    s.expect(fx.frames == @["|-", "a,b|opt"],
             "never over the placeholder: " & $fx.frames)
    g.revert()
    fx.finish()
  let fx = newFx(ctx, readLatencyMs = 20, showWhileLoading = true)
  fx.record()
  s.expect(fx.items.loading, "loading")
  let g = fx.o.guess(appendEdit("b"), confirm = holdsOf("b"),
                     onEnd = fx.ends.endOf("b"))
  s.expect(fx.shown == "b" and fx.o.optimistic,
           "applied over the placeholder while loading: " & fx.shown)
  s.expect(fx.frames == @["|-", "b|opt"], "in the frame of the ask: " &
           $fx.frames)
  g.succeeded()
  await ctx.stepAsync(20)
  s.expect(fx.shown == "a,b" and fx.o.optimistic and
           g.state == GuessState.confirming,
           "over the first answer: " & fx.shown & " " & $g.state)
  s.expect(fx.frames == @["|-", "b|opt", "a,b|opt"],
           "no frame without it: " & $fx.frames)
  fx.store.lists["L1"].add "b"
  fx.items.refresh()
  await ctx.stepAsync(20)
  s.expect(fx.ends[] == @["b: confirmed"] and fx.shown == "a,b" and
           not fx.o.optimistic,
           "confirmed as without the option: " & fx.shown & " " & $fx.ends[])
  fx.listId.val = "L2"                        # pending: L1's answer shown
  let p = fx.o.guess(appendEdit("p"), onEnd = fx.ends.endOf("p"))
  s.expect(fx.items.pending and fx.shown == "a,b" and not fx.o.optimistic,
           "never over pending: " & fx.shown)
  await ctx.stepAsync(20)
  s.expect(fx.shown == "c,p" and fx.o.optimistic,
           "applied over L2's answer: " & fx.shown)
  p.revert()
  fx.finish()

# --------------------------------------------------------------------------
# 21. A guess's own quiet refresh.
# --------------------------------------------------------------------------

proc guessRefresh(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  block optOut:
    let fx = newFx(ctx)
    await ctx.stepAsync(5)
    s.expect(fx.o.refreshOnSuccess, "the overlay refreshes by default")
    let readsBefore = fx.store.reads.len
    let g = fx.o.guess(appendEdit("b"), refreshOnSuccess = false,
                       onEnd = fx.ends.endOf("b"))
    g.succeeded()
    s.expect(g.state == GuessState.confirmed and
             fx.store.reads.len == readsBefore,
             "a guess that opts out is confirmed at once, no read: " &
             $g.state & " " & $fx.store.reads)
    let save = createAction(fx.store.writer,
      guess = fx.o.guessing(appendOf, refreshOnSuccess = false,
                            onEnd = fx.ends.endLog))
    discard save.call("x")
    await ctx.stepAsync(10)
    s.expect(fx.ends[] == @["b: confirmed", "x: confirmed"] and
             fx.store.reads.len == readsBefore,
             "guessing too: " & $fx.ends[] & " " & $fx.store.reads)
    save.dispose()
    fx.finish()
  block optIn:
    let fx = newFx(ctx, refreshOnSuccess = false)
    await ctx.stepAsync(5)
    s.expect(not fx.o.refreshOnSuccess, "the overlay does not refresh")
    fx.store.recordWrites = true
    let save = createAction(fx.store.writer,
      guess = fx.o.guessing(appendOf, refreshOnSuccess = true,
                            onEnd = fx.ends.endLog))
    let readsBefore = fx.store.reads.len
    discard save.call("b")
    await ctx.stepAsync(10)                   # the success: one read
    s.expect(fx.store.reads.len == readsBefore + 1 and
             fx.o.liveGuesses == 1 and fx.ends[].len == 0,
             "a guess that opts in asks again and waits: " &
             $fx.store.reads & " " & $fx.ends[])
    await ctx.stepAsync(5)
    s.expect(fx.ends[] == @["b: confirmed"] and fx.shown == "a,b",
             "confirmed by that answer: " & $fx.ends[])
    save.dispose()
    fx.finish()
  block plainBase:
    var stop: proc()
    var o: Overlay[Items]
    createRoot proc(d: proc()) =
      stop = d
      let base = createSignal[Items](@["a"])
      o = createOverlay(proc(): Items = base.val)
    s.expect(not o.refreshOnSuccess, "a plain base has nothing to ask")
    let g = o.guess(appendEdit("b"), refreshOnSuccess = true)
    g.succeeded()
    s.expect(g.state == GuessState.confirmed, "so it confirms at once")
    stop()

when defined(js):
  {.emit: "process.exitCode = 1;".}

# --------------------------------------------------------------------------
# 22. A predicate confirms only over a ready base of the guess's question.
# --------------------------------------------------------------------------

proc confirmOnlyOverReady(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx, readLatencyMs = 20)
  await ctx.stepAsync(20)
  s.expect(fx.items.ready and fx.shown == "a", "L1 answered: " & fx.shown)
  fx.listId.val = "L2"                        # pending: L1's answer shown
  let g = fx.o.guess(appendEdit("a"), confirm = holdsOf("a"),
                     onEnd = fx.ends.endOf("a"))
  g.succeeded()
  s.expect(fx.items.pending and g.state == GuessState.confirming,
           "an older question's answer does not confirm it: " & $g.state)
  await ctx.stepAsync(20)
  s.expect(fx.items.ready and fx.shown == "c,a" and fx.o.optimistic and
           g.state == GuessState.confirming,
           "L2's answer lacks it: still confirming, and shown: " & fx.shown &
           " " & $g.state)
  s.expect(fx.ends[].len == 0, "not ended: " & $fx.ends[])
  g.revert()
  fx.finish()

# --------------------------------------------------------------------------
# 23. A success under another question asks nothing; coming back confirms.
# --------------------------------------------------------------------------

proc successUnderAnotherQuestion(s: Scenario) {.async.} =
  let ctx = newFakeAsyncContext()
  ctx.install()
  defer: ctx.uninstall()
  let fx = newFx(ctx)
  await ctx.stepAsync(5)
  let g = fx.o.guess(appendEdit("b"), onEnd = fx.ends.endOf("b"))
  s.expect(fx.shown == "a,b", "shown over L1: " & fx.shown)
  fx.listId.val = "L2"
  await ctx.stepAsync(5)
  s.expect(fx.items.ready and fx.shown == "c", "L2 shown, without the " &
           "guess: " & fx.shown)
  let reads = fx.store.reads
  g.succeeded()
  await ctx.stepAsync(1)
  s.expect(fx.store.reads == reads,
           "no refresh for another question: " & $fx.store.reads)
  s.expect(g.state == GuessState.confirming, "confirming: " & $g.state)
  fx.store.lists["L1"].add "b"
  fx.listId.val = "L1"
  await ctx.stepAsync(5)
  s.expect(fx.ends[] == @["b: confirmed"] and fx.shown == "a,b" and
           not fx.o.optimistic,
           "coming back asks afresh, and that answer confirms: " & fx.shown &
           " " & $fx.ends[])
  fx.finish()

proc main() {.async.} =
  var ok = true
  proc run(name: string; body: proc(s: Scenario): Future[void]) {.async.} =
    let s = Scenario(name: name)
    await body(s)
    if not s.report(): ok = false
  echo "[Suite] action_optimistic"
  await run("1. a guess shows in the frame of the ask; the base is not written",
    proc(s: Scenario): Future[void] = showsAtOnce(s))
  await run("2. on success it stays until the predicate confirms it",
    proc(s: Scenario): Future[void] = successKeepsUntilConfirmed(s))
  await run("3. with no predicate, an answer fetched after the success confirms it",
    proc(s: Scenario): Future[void] = defaultConfirmation(s))
  await run("4. on failure it reverts in the frame that reports the error",
    proc(s: Scenario): Future[void] = failureReverts(s))
  await run("5. a stacked second action does not lose the first's guess",
    proc(s: Scenario): Future[void] = stacked(s))
  await run("6. a new base under a live guess is edited again",
    proc(s: Scenario): Future[void] = rebase(s))
  await run("7. an unconfirmed success expires at its timeout, not as a failure",
    proc(s: Scenario): Future[void] = timeout(s))
  await run("8. a guess applies only for its question, and its timeout runs regardless",
    proc(s: Scenario): Future[void] = questionBinding(s))
  await run("9. a guess before the first answer shows with the answer",
    proc(s: Scenario): Future[void] = beforeFirstAnswer(s))
  await run("10. refuse makes no guess, coalesce re-edits in place, a dropped run reverts",
    proc(s: Scenario): Future[void] = policies(s))
  await run("11. a guess with the same key supersedes the earlier one",
    proc(s: Scenario): Future[void] = supersession(s))
  await run("12. a stream settles its guess from its hook",
    proc(s: Scenario): Future[void] = streamGuess(s))
  await run("13. a run that fails at once shows no frame of its guess",
    proc(s: Scenario): Future[void] = failsAtOnce(s))
  await run("14. a predicate reads the base, not its own edit",
    proc(s: Scenario): Future[void] = predicateReadsTheBase(s))
  await run("15. the overlay ends with its owner: dropped, no onEnd, no timer",
    proc(s: Scenario): Future[void] = ownership(s))
  await run("16. an onEnd that raises reaches the handler above once",
    proc(s: Scenario): Future[void] = raisingOnEnd(s))
  await run("17. plain overloads, replace, refreshOnSuccess = false, the timeout check",
    proc(s: Scenario): Future[void] = plainOverloads(s))
  await run("18. the overlay's timeout is every guess's default; a guess overrides it",
    proc(s: Scenario): Future[void] = overlayTimeout(s))
  await run("19. at the timeout, onTimeout keeps the guess, refreshes once more, or expires",
    proc(s: Scenario): Future[void] = timeoutChoice(s))
  await run("20. showWhileLoading shows a guess over loading, never over pending",
    proc(s: Scenario): Future[void] = showOverLoading(s))
  await run("21. a guess chooses its own quiet refresh on success",
    proc(s: Scenario): Future[void] = guessRefresh(s))
  await run("22. a predicate confirms only over a ready base of the guess's question",
    proc(s: Scenario): Future[void] = confirmOnlyOverReady(s))
  await run("23. a success under another question asks nothing; coming back confirms",
    proc(s: Scenario): Future[void] = successUnderAnotherQuestion(s))
  when defined(js):
    if ok:
      {.emit: "process.exitCode = 0;".}
  else:
    if not ok: quit(1)

when defined(js):
  discard main()
else:
  waitFor main()
