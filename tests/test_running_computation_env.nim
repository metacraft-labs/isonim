## A computation that is disposed while it runs keeps its closure's
## environment alive until the run returns. Disposal clears the node's `fn`
## (`cleanNode(dispose = true)`), and that field may hold the only
## reference to the closure; the run in progress must not lose the captured
## variables it still reads.
##
## Each closure below is created inside a helper proc that has returned
## before the run that disposes it, so the captured variables live only in
## the closure's heap environment. A closure created in the test body
## itself would capture globals, which nothing can free, and the test
## would pass whatever the core did. Each body reads a captured string
## after the disposal, which AddressSanitizer reports if that environment
## was freed (`just test-c` runs this file under it, on ORC and ARC).
##
## A run that raises must also give back the reference it held for the
## call, or the environment is never freed. Under ARC and ORC that case
## counts the destructions of a value captured in the environment, so a
## leak fails the plain runs too, not only AddressSanitizer's leak report.
##
## Real signals, memos, effects, roots, flushes and `show` (over the mock
## DOM renderer) throughout; nothing is mocked but the DOM.

import unittest
import isonim/core/[graph, signals, owner, computation]
import isonim/testing/mock_dom
import isonim/dsl/components

type Probe = ref object
  ## What a test observes. Held by the test, so it outlives every closure.
  seen: seq[string]
  disposedDuringRun: bool
  cleanups: int

const countsDestructions = defined(gcArc) or defined(gcOrc)

when countsDestructions:
  var releasedTrackers = 0
    ## How many `Tracker`s have been destroyed.

  type Tracker = object
    ## Counts its own destruction. Not copyable, so the one captured by a
    ## closure lives in that closure's environment and is destroyed exactly
    ## when the environment is freed.
    live: bool

  proc `=destroy`(t: Tracker) =
    if t.live: inc releasedTrackers

  proc `=copy`(a: var Tracker; b: Tracker) {.error.}

proc raisingRun(s: Signal[int]; p: Probe): proc() =
  ## The body of an effect that raises on its second run. Built here, on
  ## its own, so that its environment holds only what it captures: every
  ## closure created in one proc shares that proc's environment, and one
  ## shared with the root's dispose or its error handler would be kept
  ## alive by them whatever the core did.
  var label = "raising"
  label.add "-label"
  when countsDestructions:
    var tracker = Tracker(live: true)
  result = proc() =
    when countsDestructions:
      doAssert tracker.live
    let v = s.val
    p.seen.add label & ":" & $v
    if v == 2: raise newException(ValueError, "run failed")

proc raisingEffect(s: Signal[int]; p: Probe): proc() =
  ## `raisingRun` as an effect, under a root whose error box records the
  ## error. Returns the root's dispose.
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    setErrorBox(getOwner(), ErrorBox(handler: proc(err: ref CatchableError;
                                                    source: ComputationBase) =
      if not err.isNil: p.seen.add "error:" & err.msg))
    createEffect raisingRun(s, p)
  disposeRoot

proc selfDisposingEffect(s: Signal[int]; p: Probe) =
  ## An effect that, on its second run, disposes the root that owns it.
  var label = "effect"
  label.add "-label"          # a heap string, owned by the environment
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    createEffect proc() =
      let v = s.val
      if v == 2:
        disposeRoot()
        p.disposedDuringRun = true
      p.seen.add label & ":" & $v

proc selfDisposingMemo(s: Signal[int]; p: Probe): Memo[string] =
  ## A memo whose fn, on its second run, disposes the root that owns it.
  var label = "memo"
  label.add "-label"
  var disposeRoot: proc()
  var memo: Memo[string]
  createRoot proc(d: proc()) =
    disposeRoot = d
    memo = createMemo proc(): string =
      let v = s.val
      if v == 2:
        disposeRoot()
        p.disposedDuringRun = true
      result = label & ":" & $v
      p.seen.add result
  memo

proc branchEffectHidesItself(visible, trigger: Signal[bool]; p: Probe;
                             parent: MockNode) =
  ## A `show` branch holding an effect that, when `trigger` is set, hides
  ## the branch: its write re-runs `show`'s condition in a nested flush,
  ## which disposes the branch and with it this effect, while it runs.
  let renderer = MockRenderer()
  show(renderer, parent,
    proc(): bool = visible.val,
    proc(): MockNode =
      var label = "branch"
      label.add "-label"
      createEffect proc() =
        onCleanup proc() = inc p.cleanups
        if trigger.val:
          let before = p.cleanups
          visible.val = false
          # The branch, and this effect with it, was disposed by the write.
          p.disposedDuringRun = p.cleanups > before
          p.seen.add label & ":hidden"
        else:
          p.seen.add label & ":shown"
      renderer.createElement("span"))

suite "A computation disposed while it runs":
  test "an effect that disposes its own root keeps its captures":
    let s = createSignal(1)
    let p = Probe()
    selfDisposingEffect(s, p)
    check p.seen == @["effect-label:1"]
    s.val = 2
    check p.disposedDuringRun
    check p.seen == @["effect-label:1", "effect-label:2"]
    # Disposed: it does not run again.
    s.val = 3
    check p.seen.len == 2

  test "a memo that disposes its own root keeps its captures":
    let s = createSignal(1)
    let p = Probe()
    var m: Memo[string]
    createRoot proc(_: proc()) =
      m = selfDisposingMemo(s, p)
    check m.val == "memo-label:1"
    s.val = 2
    discard m.val
    check p.disposedDuringRun
    check p.seen == @["memo-label:1", "memo-label:2"]

  test "an effect whose write makes show dispose its branch keeps its captures":
    let visible = createSignal(true)
    let trigger = createSignal(false)
    let p = Probe()
    let parent = MockRenderer().createElement("div")
    createRoot proc(_: proc()) =
      branchEffectHidesItself(visible, trigger, p, parent)
    check parent.children.len == 1
    check p.seen == @["branch-label:shown"]
    trigger.val = true
    check p.disposedDuringRun
    check parent.children.len == 0
    check p.seen == @["branch-label:shown", "branch-label:hidden"]

  test "an effect whose run raises releases its closure once disposed":
    let s = createSignal(1)
    let p = Probe()
    when countsDestructions:
      let before = releasedTrackers
    let disposeRoot = raisingEffect(s, p)
    s.val = 2
    check p.seen == @["raising-label:1", "raising-label:2", "error:run failed"]
    when countsDestructions:
      check releasedTrackers == before
    disposeRoot()
    when countsDestructions:
      # The root and the effect are gone, and nothing else refers to the
      # closure: its environment, and the tracker in it, is freed.
      check releasedTrackers == before + 1
