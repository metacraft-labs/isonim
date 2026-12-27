## The split effect (`isonim/core/split_effect`, and `rxcore.splitEffect`):
## compute runs tracked and apply untracked with its value, in one run of
## one effect; apply runs only when compute returned; a wait in compute shows
## the loading fallback and the effect runs again when the value answers,
## with the content shown after apply; an error in compute goes to the
## nearest handler (the effect's own arm first) and apply does not run;
## apply's cleanup runs before the next apply and at disposal, and is held
## across a compute that waits or fails, while what apply creates with the
## core ends before the next compute; a wait raised by apply is reported as
## a `ValueError`; `skipInitial` skips the first apply; one call adds one
## computation to its owner; a pending deferred flush runs compute and apply
## together; a change to what compute read made during a run (by compute,
## apply or the cleanup) never runs the effect inside the run, but once
## after it (inside a batch, at the batch's flush), so apply and its cleanup
## never run inside each other and the last apply has the current value; an
## effect disposed during its own run never runs again, what is held runs
## once however the effect is disposed, and an error no handler takes is
## raised once and routed once. Two cases set a hand-written effect of a common shape beside
## the same effect written split (a router that follows the current page,
## and a value-history view that resets on a new stop) and require the same
## observable behaviour.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Three
## stand-ins. (1) A recording error box on a root (`underErrorLog`): it takes
## every error, wait and recovery the effect reports, so the cases can see
## what reached the handler above the effect without a renderer; the routing
## itself is the core's. (2) For the loading boundary case, the recording
## service of `helpers/async_recording_service` under nim-everywhere's
## `FakeAsyncContext` (its futures answer when the fake clock is stepped)
## and `MockRenderer`, the in-memory renderer the framework ships for
## headless tests, with its real `Loading`. (3) `FakeAsyncContext` for the
## pending deferred flush, whose drain is a timer of the async layer. The
## signals, memos, effects, owners, the flush, the async value and the
## loading boundary are the real ones.
##
## C under ORC, ARC and refc, and JS.

import std/unittest

import nim_everywhere
import isonim/core/[types, graph, signals, computation, owner, batch, deferred]
import isonim/core/split_effect
import isonim/rxcore
import isonim/services/async_value
import isonim/testing/[mock_dom, mock_loading]

import helpers/async_recording_service

type
  ErrorLog = ref object
    ## What reached the handler above the effect.
    errors: seq[ref CatchableError]
    recoveries: int

proc underErrorLog(body: proc()): (ErrorLog, proc()) =
  ## Runs `body` in a root whose error box records every error, wait and
  ## recovery reported by the computations under it.
  let s = ErrorLog()
  var dispose: proc()
  createRoot proc(d: proc()) =
    dispose = d
    setErrorBox(getOwner(), ErrorBox(handler: proc(err: ref CatchableError;
                                                    source: ComputationBase) =
      if err.isNil: inc s.recoveries
      else: s.errors.add err))
    body()
  (s, dispose)

proc failIf(condition: bool; message: string) =
  if condition: raise newException(ValueError, message)

proc notReady(): ref NotReadyError =
  newException(NotReadyError, "not yet")

type
  Runs = ref object
    ## What the applies and cleanups of one split effect did: the values
    ## applied and cleaned, and how many of them were running at once.
    active, maxActive: int
    applied, cleaned: seq[int]

proc enter(r: Runs) =
  inc r.active
  r.maxActive = max(r.maxActive, r.active)

proc logged(r: Runs; v: int; inApply: proc() = nil;
            inCleanup: proc() = nil): EffectCleanup =
  ## An apply of `v` that records itself, runs `inApply`, and returns a
  ## cleanup that records itself and runs `inCleanup`.
  r.enter
  r.applied.add v
  if inApply != nil: inApply()
  dec r.active
  result = proc() =
    r.enter
    r.cleaned.add v
    if inCleanup != nil: inCleanup()
    dec r.active

suite "split effect: compute and apply":
  test "apply runs with compute's value at creation and on every rerun, also with an equal value":
    let a = createSignal(1)
    let b = createSignal(0)
    var applied: seq[int]
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          discard b.val
          a.val,
        proc(v: int): EffectCleanup =
          applied.add v)
    check applied == @[1]
    a.val = 2
    check applied == @[1, 2]
    b.val = 1
    check applied == @[1, 2, 2]
    dispose()

  test "a read in apply does not run the effect again":
    let a = createSignal(1)
    let x = createSignal(10)
    var computes = 0
    var applied: seq[int]
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          inc computes
          a.val,
        proc(v: int): EffectCleanup =
          applied.add v + x.val)
    check applied == @[11]
    x.val = 20
    check computes == 1
    check applied == @[11]
    a.val = 2
    check applied == @[11, 22]
    dispose()

  test "compute reading two memos of one write runs once, and apply once":
    let a = createSignal(1)
    var computes = 0
    var applied: seq[int]
    let (_, dispose) = underErrorLog proc() =
      let double = createMemo(proc(): int = a.val * 2)
      let triple = createMemo(proc(): int = a.val * 3)
      createSplitEffect(
        proc(): int =
          inc computes
          double.val + triple.val,
        proc(v: int): EffectCleanup =
          applied.add v)
    a.val = 2
    check computes == 2
    check applied == @[5, 10]
    dispose()

  test "a wait in compute shows the fallback; on the answer apply runs once, then the content shows":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let svc = newRecordingService()
    let q = createSignal("a")
    let av = createAsync(proc(): string = q.val,
      proc(question: string): PlatformFuture[string] = svc.fetch(question))
    let r = MockRenderer()
    let parent = r.createElement("div")
    var applied: seq[string]
    var shownAtApply: seq[string]
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      Loading(r, parent,
        proc(): MockNode =
          let span = r.createElement("span")
          createSplitEffect(
            proc(): string = av.read,
            proc(v: string): EffectCleanup =
              shownAtApply.add textContent(parent)
              applied.add v
              r.setTextContent(span, v))
          span,
        proc(): MockNode =
          let n = r.createElement("span")
          r.setTextContent(n, "loading")
          n)
    check textContent(parent) == "loading"
    check applied.len == 0
    ctx.step(10)
    check applied == @[answerFor("a", 1)]
    # Apply ran while the fallback still showed; the content came after.
    check shownAtApply == @["loading"]
    check textContent(parent) == answerFor("a", 1)
    disposeRoot()
    av.dispose()

  test "an ordinary error in compute goes to the handler, apply does not run, the flush completes":
    let a = createSignal(1)
    let fail = createSignal(false)
    var applied: seq[int]
    var others = 0
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          if fail.val: raise newException(ValueError, "compute failed")
          a.val,
        proc(v: int): EffectCleanup =
          applied.add v)
      createEffect proc() =
        discard fail.val
        inc others
    batch proc() =
      fail.val = true
      a.val = 2
    check applied == @[1]
    check others == 2
    check errs.errors.len == 1
    check errs.errors[0].msg == "compute failed"
    fail.val = false
    check applied == @[1, 2]
    check errs.recoveries == 1
    dispose()

  test "a Defect in compute leaves apply un-run, propagates as the same object, and the effect still runs later":
    let crash = createSignal(false)
    let defect = newException(AssertionDefect, "programming error")
    var applied = 0
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): bool =
          if crash.val: raise defect
          crash.val,
        proc(v: bool): EffectCleanup =
          inc applied)
    var caught: ref Defect
    try:
      crash.val = true
    except AssertionDefect as e:
      caught = e
    check caught == defect
    check applied == 1
    # The run the Defect abandoned gave the effect back: a later change
    # runs it again.
    crash.val = false
    check applied == 2
    dispose()

proc disposalCleanups(waiting: bool): seq[int] =
  ## How many times apply's cleanup has run: before disposal, after it, and
  ## after a second dispose; with compute waiting at disposal when `waiting`.
  let ready = createSignal(true)
  var cleanups = 0
  let (_, dispose) = underErrorLog proc() =
    createSplitEffect(
      proc(): bool =
        if not ready.val: raise notReady()
        true,
      proc(v: bool): EffectCleanup =
        result = proc() = inc cleanups)
  if waiting: ready.val = false
  result.add cleanups
  dispose()
  result.add cleanups
  dispose()
  result.add cleanups

suite "split effect: cleanup and errors":
  test "apply's cleanup runs before the next apply":
    let a = createSignal(1)
    var log: seq[string]
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          log.add "apply " & $v
          result = proc() = log.add "cleanup " & $v)
    a.val = 2
    check log == @["apply 1", "cleanup 1", "apply 2"]
    dispose()

  test "apply's cleanup is held across a compute that waits, and one that fails":
    let a = createSignal(1)
    let state = createSignal(0) # 0 ready, 1 waits, 2 fails
    var log: seq[string]
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          if state.val == 1: raise notReady()
          failIf(state.val == 2, "failed")
          a.val,
        proc(v: int): EffectCleanup =
          log.add "apply " & $v
          result = proc() = log.add "cleanup " & $v)
    state.val = 1
    check log == @["apply 1"]
    state.val = 2
    check log == @["apply 1"]
    check errs.errors.len == 2
    a.val = 3
    state.val = 0
    check log == @["apply 1", "cleanup 1", "apply 3"]
    dispose()

  test "apply's cleanup runs once at disposal, also while compute waits":
    check disposalCleanups(waiting = false) == @[0, 1, 1]
    check disposalCleanups(waiting = true) == @[0, 1, 1]

  test "a failing cleanup does not stop apply, and its error reaches the handler after it":
    let a = createSignal(1)
    var log: seq[string]
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          log.add "apply " & $v
          result = proc() =
            if v == 1: raise newException(ValueError, "cleanup " & $v))
    a.val = 2
    check log == @["apply 1", "apply 2"]
    check errs.errors.len == 1
    check errs.errors[0].msg == "cleanup 1"
    dispose()

  test "an error raised by apply reaches the handler and holds no cleanup":
    let a = createSignal(1)
    var log: seq[string]
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          if v == 2: raise newException(ValueError, "apply 2 failed")
          log.add "apply " & $v
          result = proc() = log.add "cleanup " & $v)
    a.val = 2
    check errs.errors.len == 1
    check errs.errors[0].msg == "apply 2 failed"
    a.val = 3
    check log == @["apply 1", "cleanup 1", "apply 3"]
    dispose()

  test "a wait raised by apply reaches the handler as a ValueError, never as a wait":
    let a = createSignal(1)
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          if v == 2: raise notReady())
    a.val = 2
    check errs.errors.len == 1
    check not (errs.errors[0] of NotReadyError)
    check errs.errors[0] of ValueError
    check errs.errors[0].msg == SplitApplyWaitMessage
    check SplitApplyWaitMessage ==
      "apply of a split effect read a value that is not ready; read it in compute"
    dispose()

  test "the arm takes compute's and apply's errors before the handlers above; a wait passes it":
    let state = createSignal(0) # 0 ready, 1 compute fails, 2 apply fails, 3 waits
    var arm: seq[string]
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffectWithErrorArm(
        proc(): int =
          if state.val == 1: raise newException(ValueError, "compute")
          if state.val == 3: raise notReady()
          state.val,
        proc(v: int): EffectCleanup =
          failIf(v == 2, "apply"),
        proc(err: ref CatchableError) = arm.add err.msg)
    state.val = 1
    state.val = 2
    check arm == @["compute", "apply"]
    check errs.errors.len == 0
    state.val = 3
    check arm == @["compute", "apply"]
    check errs.errors.len == 1
    check errs.errors[0] of NotReadyError
    dispose()

  test "an apply that disposes its own effect: the cleanup it returns runs at once":
    let a = createSignal(1)
    var log: seq[string]
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          log.add "apply " & $v
          if v == 2: disposeRoot()
          result = proc() = log.add "cleanup " & $v)
    a.val = 2
    check log == @["apply 1", "cleanup 1", "apply 2", "cleanup 2"]
    disposeRoot()
    check log == @["apply 1", "cleanup 1", "apply 2", "cleanup 2"]

  test "the arm takes the errors of apply's cleanup and of a computation the effect owns":
    let a = createSignal(1)
    let b = createSignal(false)
    var arm: seq[string]
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffectWithErrorArm(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          # A computation the effect owns (made under it, by apply).
          createEffect proc() =
            failIf(b.val, "owned " & $v)
          result = proc() =
            failIf(v == 1, "cleanup " & $v),
        proc(err: ref CatchableError) = arm.add err.msg)
    b.val = true
    check arm == @["owned 1"]
    b.val = false
    a.val = 2
    check arm == @["owned 1", "cleanup 1"]
    check errs.errors.len == 0
    dispose()

  test "skipInitial: no apply in the first run, apply from the second":
    let a = createSignal(1)
    var computes = 0
    var applied: seq[int]
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          inc computes
          a.val,
        proc(v: int): EffectCleanup =
          applied.add(v),
        skipInitial = true)
    check computes == 1
    check applied.len == 0
    a.val = 2
    check applied == @[2]
    dispose()

  test "what apply creates with the core ends before the next compute, while its returned cleanup is held":
    let ready = createSignal(true)
    let a = createSignal(1)
    var log: seq[string]
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          if not ready.val: raise notReady()
          a.val,
        proc(v: int): EffectCleanup =
          log.add "apply " & $v
          createRoot proc(d: proc()) =
            onCleanup proc() = log.add "root " & $v
          onCleanup proc() = log.add "onCleanup " & $v
          result = proc() = log.add "returned " & $v)
    ready.val = false
    check log == @["apply 1", "root 1", "onCleanup 1"]
    a.val = 2
    ready.val = true
    check log == @["apply 1", "root 1", "onCleanup 1", "returned 1", "apply 2"]
    dispose()

suite "split effect: no run inside a run":
  test "a compute that writes what it reads: only the current value is applied":
    let a = createSignal(1)
    let r = Runs()
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          let v = a.val
          if v < 3: a.val = v + 1
          v,
        proc(v: int): EffectCleanup = r.logged(v))
    check a.val == 3
    check r.applied == @[3]
    check r.maxActive == 1
    dispose()
    check r.cleaned == @[3]

  test "an apply that writes what compute reads: the next run follows it, and every cleanup runs once":
    let a = createSignal(1)
    let r = Runs()
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            if v == 1: a.val = 2))
    check r.applied == @[1, 2]
    check r.applied[^1] == a.val
    check r.cleaned == @[1]
    check r.maxActive == 1
    dispose()
    check r.cleaned == @[1, 2]

  test "a cleanup that writes what compute reads: the current value is applied, every cleanup runs once":
    let a = createSignal(1)
    let r = Runs()
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inCleanup = proc() =
            if v == 1: a.val = 3))
    a.val = 2
    # The cleanup of 1 wrote 3 before 2 was applied: 2 is out of date and
    # is not applied; the run that follows applies 3.
    check a.val == 3
    check r.applied == @[1, 3]
    check r.applied[^1] == a.val
    check r.cleaned == @[1]
    check r.maxActive == 1
    dispose()
    check r.cleaned == @[1, 3]

  test "an apply that writes what compute reads and then disposes its effect: no run after it":
    let a = createSignal(1)
    let r = Runs()
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            if v == 2:
              a.val = 3
              disposeRoot()))
    a.val = 2
    check r.applied == @[1, 2]
    check r.cleaned == @[1, 2]
    check r.maxActive == 1
    disposeRoot()
    a.val = 4
    check r.applied == @[1, 2]
    check r.cleaned == @[1, 2]

  test "a cleanup run at disposal that writes what compute read: no run after it":
    let a = createSignal(1)
    let r = Runs()
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inCleanup = proc() = a.val = 10 + v))
    dispose()
    check a.val == 11
    check r.applied == @[1]
    check r.cleaned == @[1]
    check r.maxActive == 1

  test "an apply that writes what compute reads and raises: the error reaches the handler, then the next run":
    let a = createSignal(1)
    let r = Runs()
    let (errs, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.enter
          r.applied.add v
          if v == 1:
            a.val = 2
            dec r.active
            raise newException(ValueError, "apply 1")
          dec r.active)
    check r.applied == @[1, 2]
    check r.maxActive == 1
    check errs.errors.len == 1
    check errs.errors[0].msg == "apply 1"
    # The run that followed succeeded: the handler hears of the recovery.
    check errs.recoveries == 1
    dispose()

  test "inside a batch, the run asked for during a run is the batch's: its flush runs the effect once":
    let a = createSignal(1)
    let r = Runs()
    var dispose: proc()
    batch proc() =
      createRoot proc(d: proc()) =
        dispose = d
        createSplitEffect(
          proc(): int = a.val,
          proc(v: int): EffectCleanup =
            r.logged(v, inApply = proc() =
              if v == 1: a.val = 2))
      check r.applied == @[1]
    check r.applied == @[1, 2]
    check r.cleaned == @[1]
    check r.maxActive == 1
    a.val = 3
    check r.applied == @[1, 2, 3]
    dispose()

  test "inside a batch, an apply that changes a memo compute reads: the batch's flush applies the memo's new value":
    let a = createSignal(1)
    let doubled = createMemo(proc(): int = a.val * 2)
    let r = Runs()
    var dispose: proc()
    batch proc() =
      createRoot proc(d: proc()) =
        dispose = d
        createSplitEffect(
          proc(): int = doubled.val,
          proc(v: int): EffectCleanup =
            r.logged(v, inApply = proc() =
              if v == 2: a.val = 5))
      check r.applied == @[2]
    check r.applied == @[2, 10]
    check r.maxActive == 1
    a.val = 6
    check r.applied == @[2, 10, 12]
    dispose()
    check r.cleaned == @[2, 10, 12]

suite "split effect: disposal and errors during a run":
  test "a cleanup of the run disposes the effect while the run cleans it: no run after it, every cleanup once":
    let a = createSignal(1)
    let r = Runs()
    var once = false
    var computes = 0
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int =
          inc computes
          a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            if v == 2:
              # Runs when the effect is cleaned for the run a = 3 asks for.
              onCleanup proc() =
                if not once:
                  once = true
                  disposeRoot()
              a.val = 3))
    a.val = 2
    check r.applied == @[1, 2]
    check r.cleaned == @[1, 2]
    check r.maxActive == 1
    # No compute after the disposal: the run ended with the clean.
    check computes == 2
    a.val = 7
    check r.applied == @[1, 2]
    check r.cleaned == @[1, 2]
    check computes == 2

  test "a root apply made disposes the effect while the run cleans it: no run after it, every cleanup once":
    let a = createSignal(1)
    let r = Runs()
    var once = false
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            if v == 2:
              createRoot proc(d: proc()) =
                onCleanup proc() =
                  if not once:
                    once = true
                    disposeRoot()
              a.val = 3))
    a.val = 2
    check r.applied == @[1, 2]
    check r.cleaned == @[1, 2]
    check r.maxActive == 1
    a.val = 7
    check r.applied == @[1, 2]
    check r.cleaned == @[1, 2]

  test "a compute that disposes its effect and then raises a Defect: the effect never runs again":
    let a = createSignal(1)
    let b = createSignal(0)
    let defect = newException(AssertionDefect, "programming error")
    var computes = 0
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int =
          inc computes
          let v = a.val
          if v == 2:
            disposeRoot()
            discard b.val # read after the disposal
            raise defect
          v,
        proc(v: int): EffectCleanup = discard)
    var caught: ref Defect
    try:
      a.val = 2
    except AssertionDefect as e:
      caught = e
    check caught == defect
    check computes == 2
    var again = false
    try:
      b.val = 1
    except AssertionDefect:
      again = true
    check not again
    check computes == 2

  test "an error no handler takes, at creation, in a run another follows: the next run happens, the error is raised once":
    let a = createSignal(1)
    var applied: seq[int]
    var raised: seq[string]
    try:
      createRoot proc(d: proc()) =
        createSplitEffect(
          proc(): int = a.val,
          proc(v: int): EffectCleanup =
            applied.add v
            if v == 1:
              a.val = 2
              raise newException(ValueError, "apply 1"))
    except ValueError as e:
      raised.add e.msg
    check raised == @["apply 1"]
    check applied == @[1, 2]
    check applied[^1] == a.val

  test "a memo compute reads whose input changes but whose value does not: no new run":
    let a = createSignal(1)
    let tens = createMemo(proc(): int = a.val div 10)
    var computes = 0
    let r = Runs()
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          inc computes
          tens.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            # The memo is marked as possibly changed, and keeps its value.
            if a.val == 1: a.val = 5))
    check r.applied == @[0]
    check computes == 1
    a.val = 7
    check r.applied == @[0]
    a.val = 25
    check r.applied == @[0, 2]
    check r.maxActive == 1
    dispose()
    check r.cleaned == @[0, 2]

template cleanupOfLastRunDisposes(viaRoot: bool) =
  # The effect is idle; a write runs it again, and a cleanup its last apply
  # registered (on the effect, or on a root apply made) disposes the effect
  # while the core cleans it for that run. A template, so that its checks
  # belong to the test that expands it.
  let a = createSignal(1)
  let r = Runs()
  var once = false
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    createSplitEffect(
      proc(): int = a.val,
      proc(v: int): EffectCleanup =
        r.logged(v, inApply = proc() =
          if v == 1:
            let disposer = proc() =
              if not once:
                once = true
                disposeRoot()
            if viaRoot:
              createRoot proc(d2: proc()) = onCleanup disposer
            else:
              onCleanup disposer))
  a.val = 2
  check r.applied == @[1]
  check r.cleaned == @[1]
  a.val = 3
  disposeRoot()
  check r.applied == @[1]
  check r.cleaned == @[1]
  check r.maxActive == 1

suite "split effect: disposal outside a run, and errors at creation":
  test "a cleanup of the last run disposes the effect as the core cleans it for the next: what is held runs once":
    cleanupOfLastRunDisposes(viaRoot = false)

  test "a root the last apply made disposes the effect as the core cleans it for the next: what is held runs once":
    cleanupOfLastRunDisposes(viaRoot = true)

  test "at creation, a handler that passes an error on sees it once, then the recovery of the run that follows":
    let a = createSignal(1)
    var applied: seq[int]
    var seen, raised: seq[string]
    var node: ComputationBase
    try:
      createRoot proc(d: proc()) =
        # An error box, not `onError`: it also hears of the recovery.
        setErrorBox(getOwner(), ErrorBox(handler: proc(err: ref CatchableError;
                                                        source: ComputationBase) =
          seen.add(if err.isNil: "recovery" else: err.msg)
          if not err.isNil: raise err))
        createSplitEffect(
          proc(): int =
            if node.isNil: node = asComputation(getOwner())
            a.val,
          proc(v: int): EffectCleanup =
            applied.add v
            if v == 1:
              a.val = 2
              raise newException(ValueError, "apply 1"))
    except ValueError as e:
      raised.add e.msg
    check raised == @["apply 1"]
    check seen == @["apply 1", "recovery"]
    check applied == @[1, 2]
    check not node.errored
    a.val = 3
    check applied == @[1, 2, 3]
    check seen == @["apply 1", "recovery"]

  test "another effect's Defect in a pending deferred flush that a cleanup drains: every applied value is cleaned once":
    let ctx = newFakeAsyncContext()
    ctx.install()
    let a = createSignal(1)
    let boom = createSignal(false)
    let r = Runs()
    var disposeRoot: proc()
    var defects = 0
    template guarded(body: untyped) =
      try:
        body
      except AssertionDefect:
        inc defects
    guarded:
      deferFlush proc() =
        createRoot proc(d: proc()) =
          disposeRoot = d
          createEffect proc() =
            if boom.val: raise newException(AssertionDefect, "effect defect")
          createSplitEffect(
            proc(): int = a.val,
            proc(v: int): EffectCleanup =
              r.logged(v, inApply = proc() =
                if v == 1:
                  boom.val = true  # the other effect, queued in the window
                  a.val = 2        # this effect, queued after it
                  # Drains the window when the effect is cleaned.
                  onCleanup proc() = flush()))
    # The window drains here, by an explicit flush (the drain microtask is
    # run below, with nothing left to do).
    guarded: flush()
    guarded: boom.val = false
    guarded: a.val = 9
    guarded: disposeRoot()
    guarded: flush()
    # The explicit flushes leave the window's drain microtask queued (it no
    # longer has anything to do): run it, so that the fake context holds no
    # callback when it is uninstalled.
    guarded: ctx.runMicrotasks()
    ctx.uninstall()
    check defects >= 1
    check r.applied.len >= 1
    check r.cleaned == r.applied
    check r.maxActive == 1

  test "a cleanup added to the effect after its run disposes it as the core cleans it: what is held runs once":
    let a = createSignal(1)
    let r = Runs()
    var node: OwnerBase
    var once = false
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            if v == 1: node = getOwner()))
    # Registered on the effect after its run, so after everything the run
    # registered on it.
    runWithOwner node, proc() =
      onCleanup proc() =
        if not once:
          once = true
          disposeRoot()
    a.val = 2
    check r.applied == @[1]
    check r.cleaned == @[1]
    a.val = 3
    check r.applied == @[1]
    check r.cleaned == @[1]

  test "a cleanup that a later cleanup registers during the clean disposes the effect: what is held runs once":
    # The cleanup added after the run registers one more on the effect
    # while the core cleans it, after the disposal check the run left: the
    # check must still see the disposal that last one makes.
    let a = createSignal(1)
    let r = Runs()
    var node: OwnerBase
    var once = false
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createSplitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          r.logged(v, inApply = proc() =
            if v == 1: node = getOwner()))
    runWithOwner node, proc() =
      onCleanup proc() =
        if not once:
          once = true
          runWithOwner node, proc() =
            onCleanup proc() = disposeRoot()
    a.val = 2
    check r.applied == @[1]
    check r.cleaned == @[1]
    a.val = 3
    check r.applied == @[1]
    check r.cleaned == @[1]

  test "cleanups that register cleanups in a chain during the clean: the clean ends, what is held runs once":
    # Each cleanup of the chain registers the next on the effect while the
    # core cleans it; the last disposes the effect. The disposal check goes
    # to the end once per cleanup that runs before it, so the clean ends.
    # Without a disposal, the chain ends and the effect runs again.
    const chain = 50
    for disposeAtEnd in [true, false]:
      let a = createSignal(1)
      let r = Runs()
      var node: OwnerBase
      var links = 0
      var started = false
      var disposeRoot: proc()
      createRoot proc(d: proc()) =
        disposeRoot = d
        createSplitEffect(
          proc(): int = a.val,
          proc(v: int): EffectCleanup =
            r.logged(v, inApply = proc() =
              if v == 1: node = getOwner()))
      var link: proc()
      link = proc() =
        inc links
        if links < chain:
          runWithOwner node, proc() = onCleanup link
        elif disposeAtEnd:
          disposeRoot()
      runWithOwner node, proc() =
        onCleanup proc() =
          if not started:
            started = true
            link()
      a.val = 2
      check links == chain
      if disposeAtEnd:
        check r.applied == @[1]
        check r.cleaned == @[1]
        a.val = 3
        check r.applied == @[1]
        check r.cleaned == @[1]
      else:
        check r.applied == @[1, 2]
        check r.cleaned == @[1]
        disposeRoot()
        check r.cleaned == @[1, 2]
      link = nil

  test "a handler that writes what compute reads, as a round's error is routed: no run inside the run":
    let a = createSignal(1)
    let b = createSignal(0)
    let r = Runs()
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      setErrorBox(getOwner(), ErrorBox(handler: proc(err: ref CatchableError;
                                                      source: ComputationBase) =
        if not err.isNil and b.val == 0: b.val = 1))
      createSplitEffect(
        proc(): int = a.val * 10 + b.val,
        proc(v: int): EffectCleanup =
          r.enter
          r.applied.add v
          dec r.active
          if v == 10:
            a.val = 2
            raise newException(ValueError, "apply 10"))
    # The round for a = 2 routes apply 10's error first; the handler's write
    # is the same round's, not a run of its own.
    check r.applied == @[10, 21]
    check r.maxActive == 1
    dispose()

  test "inside a batch, compute changes a memo's input and not its value: apply runs, once":
    let a = createSignal(1)
    let tens = createMemo(proc(): int = a.val div 10)
    var computes = 0
    var applied: seq[int]
    var dispose: proc()
    batch proc() =
      createRoot proc(d: proc()) =
        dispose = d
        createSplitEffect(
          proc(): int =
            inc computes
            let v = tens.val
            # The effect is marked pending; the memo keeps its value.
            if computes == 1: a.val = 5
            v,
          proc(v: int): EffectCleanup = applied.add v)
      check applied == @[0]
    check applied == @[0]
    check computes == 1
    dispose()

  test "inside a batch, compute changes a memo it read: its value is not applied, the batch's flush applies the new one":
    let a = createSignal(1)
    let doubled = createMemo(proc(): int = a.val * 2)
    var computes = 0
    var applied: seq[int]
    var dispose: proc()
    batch proc() =
      createRoot proc(d: proc()) =
        dispose = d
        createSplitEffect(
          proc(): int =
            inc computes
            let v = doubled.val
            if computes == 1: a.val = 5 # the memo it read becomes 10
            v,
          proc(v: int): EffectCleanup = applied.add v)
      check applied.len == 0
    check applied == @[10]
    check computes == 2
    dispose()

suite "split effect: one effect":
  test "one call adds exactly one computation to its owner, the last entry":
    var counts: seq[int]
    var lastIsComputation: seq[bool]
    let (_, dispose) = underErrorLog proc() =
      let owner = getOwner()
      proc measure(create: proc()) =
        let before = owner.owned.len
        create()
        counts.add owner.owned.len - before
        lastIsComputation.add isComputationNode(owner.owned[^1])
      measure proc() =
        createSplitEffect(proc(): int = 1,
                          proc(v: int): EffectCleanup = discard)
      measure proc() =
        createSplitEffect(proc(): int = 1,
                          proc(v: int): EffectCleanup = discard,
                          skipInitial = true)
      measure proc() =
        createSplitEffectWithErrorArm(proc(): int = 1,
                          proc(v: int): EffectCleanup = discard,
                          proc(err: ref CatchableError) = discard,
                          skipInitial = true)
      measure proc() =
        createSplitEffectWithErrorArm(proc(): int = 1,
                          proc(v: int): EffectCleanup = discard, nil)
      measure proc() =
        splitEffect(proc(): int = 1,
                    proc(v: int): EffectCleanup = discard)
      measure proc() =
        splitEffectWithErrorArm(proc(): int = 1,
                    proc(v: int): EffectCleanup = discard,
                    proc(err: ref CatchableError) = discard)
      measure proc() =
        createSplitEffect(proc(): int = 1,
                          proc(v: int): EffectCleanup =
                            createRoot proc(d: proc()) = discard)
    check counts == @[1, 1, 1, 1, 1, 1, 1]
    check lastIsComputation == @[true, true, true, true, true, true, true]
    dispose()

  test "inside a pending deferred flush, compute and apply run together at the drain":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer:
      flush()
      ctx.uninstall()
    let a = createSignal(1)
    var computes = 0
    var applied: seq[int]
    let (_, dispose) = underErrorLog proc() =
      createSplitEffect(
        proc(): int =
          inc computes
          a.val,
        proc(v: int): EffectCleanup =
          applied.add v)
    deferFlush proc() = a.val = 2
    deferFlush proc() = a.val = 3
    check computes == 1
    check applied == @[1]
    ctx.runPending()
    check computes == 2
    check applied == @[1, 3]
    dispose()

  test "rxcore.splitEffect is the split effect":
    let a = createSignal(1)
    let x = createSignal(0)
    var applied: seq[int]
    let (_, dispose) = underErrorLog proc() =
      splitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          applied.add v + x.val)
    x.val = 5
    a.val = 2
    check applied == @[1, 7]
    dispose()

  test "rxcore.splitEffectWithErrorArm is the split effect with its arm":
    let a = createSignal(1)
    var arm: seq[string]
    let (errs, dispose) = underErrorLog proc() =
      splitEffectWithErrorArm(
        proc(): int =
          failIf(a.val == 2, "compute")
          a.val,
        proc(v: int): EffectCleanup = discard,
        proc(err: ref CatchableError) = arm.add err.msg)
    a.val = 2
    check arm == @["compute"]
    check errs.errors.len == 0
    dispose()

# Two common shapes of a hand-written effect, each beside the same effect
# written split. Each pair is driven through the same changes and must
# record the same log.

type
  PageKind = enum pkList, pkItem
  Page = object
    kind: PageKind
    path: string
  Component = proc() {.closure.}
  Entry = object
    component: Component

proc componentOf(k: PageKind): Component =
  ## A distinct component per page kind (each its own closure).
  result = proc() = discard k

proc routerLog(split: bool): seq[string] =
  ## A router that keeps a one-entry chain on the component of the current
  ## page's kind, and writes it only when that component changes.
  var log: seq[string]
  var components: array[PageKind, Component]
  for k in PageKind: components[k] = componentOf(k)
  let current = createSignal(Page(kind: pkList, path: "/"))
  let chain = createSignal(@[Entry(component: components[pkList])])
  var runs = 0
  let (_, dispose) = underErrorLog proc() =
    createEffect proc() =
      discard chain.val
      log.add "chain written"
    if split:
      createSplitEffect(
        proc(): Component =
          inc runs
          components[current.val.kind],
        proc(c: Component): EffectCleanup =
          if chain.val[0].component != c:
            chain.val = @[Entry(component: c)])
    else:
      createEffect proc() =
        inc runs
        let c = components[current.val.kind]
        untrack proc() =
          if chain.val[0].component != c:
            chain.val = @[Entry(component: c)]
  current.val = Page(kind: pkItem, path: "/t/1")
  current.val = Page(kind: pkItem, path: "/t/2")
  # A write to the chain from elsewhere does not run the router again (it
  # would write the chain back to the current page's component).
  chain.val = @[Entry(component: components[pkList])]
  current.val = Page(kind: pkList, path: "/")
  log.add "runs " & $runs
  dispose()
  log

type
  Debugger = object
    location: string
    status: int
  HistoryView = ref object
    histories: Signal[seq[string]]
    expanded: Signal[seq[string]]
    log: seq[string]

proc historyLog(split: bool): seq[string] =
  ## A view that, on each new stop after the first, drops the value
  ## histories it holds and asks again for each one the reader has open.
  let debugger = createSignal(Debugger(location: "a.nim:1"))
  let v = HistoryView(histories: createSignal(@["x: 1"]),
                      expanded: createSignal(@["x"]))
  proc toggle(expression: string) =
    v.log.add "ask " & expression & " at " & debugger.val.location
  let (_, dispose) = underErrorLog proc() =
    let stop = createMemo(proc(): string = debugger.val.location)
    if split:
      createSplitEffect(
        proc(): string = stop.val,
        proc(at: string): EffectCleanup =
          if v.histories.val.len > 0:
            v.histories.val = newSeq[string]()
          for expression in v.expanded.val:
            toggle(expression),
        skipInitial = true)
    else:
      var historyStop = ""
      var historyStopSeen = false
      createEffect proc() =
        let at = stop.val
        untrack proc() =
          if not historyStopSeen:
            historyStopSeen = true
            historyStop = at
            return
          if at == historyStop:
            return
          historyStop = at
          if v.histories.val.len > 0:
            v.histories.val = newSeq[string]()
          for expression in v.expanded.val:
            toggle(expression)
  # The status changes at the same stop: not a new stop.
  debugger.val = Debugger(location: "a.nim:1", status: 1)
  debugger.val = Debugger(location: "a.nim:2")
  v.expanded.val = @["x", "y"]
  debugger.val = Debugger(location: "a.nim:3")
  v.log.add "histories " & $v.histories.val.len
  dispose()
  v.log

suite "split effect: hand-written shapes":
  test "a router effect, hand-split and split, writes the same chain":
    let hand = routerLog(split = false)
    let split = routerLog(split = true)
    check hand == split
    check hand == @["chain written", "chain written", "chain written",
                    "runs 4"]

  test "a value-history effect, hand-split and split, asks the same histories":
    let hand = historyLog(split = false)
    let split = historyLog(split = true)
    check hand == split
    check hand == @["ask x at a.nim:2", "ask x at a.nim:3", "ask y at a.nim:3",
                    "histories 0"]
