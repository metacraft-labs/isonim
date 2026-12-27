## A computation whose run is marked running (`markRunning`) is not run
## again from inside that run. A write it makes to something it read, which
## starts a nested flush that reaches it, leaves it as it is (it is not
## cleaned, so its sources and cleanups stay) and records one re-run; the
## code that marked the run performs that re-run once the run returns, on
## the current values (`runFinished`). A computation that never sets the
## mark behaves as before: its nested write re-runs it inside its run.
##
## `markedEffect` below is the pattern the core expects from code that
## marks its runs: mark, run, and while `runFinished` reports a recorded
## re-run, clean, mark again and run again.
##
## Real signals, memos, effects, roots, batches and flushes throughout;
## nothing is mocked.

import unittest
import isonim/core/[types, graph, signals, owner, batch, computation]

type Probe = ref object
  ## What a test observes of its computation's runs.
  depth, maxDepth: int     # runs in progress now, and at most
  runs: seq[int]           # the value read by each run, in order

proc enter(p: Probe) =
  inc p.depth
  if p.depth > p.maxDepth: p.maxDepth = p.depth

proc markedEffect(body: proc()) =
  ## An effect whose every run is marked running. The re-run a nested flush
  ## recorded happens here, after the run has returned.
  createEffect proc() =
    let node = asComputation(getOwner())
    markRunning(node)
    try:
      while true:
        body()
        if not runFinished(node): break
        cleanNode(node)
        node.state = csClean
        markRunning(node)
    finally:
      discard runFinished(node)

suite "A running computation":
  test "a write made during a marked run does not re-enter it":
    let s = createSignal(1)
    let p = Probe()
    var cleaned: seq[int]
    var cleanedDuringWrite = -1
    createRoot proc(_: proc()) =
      markedEffect proc() =
        p.enter
        let v = s.val
        p.runs.add v
        onCleanup proc() = cleaned.add v
        if v == 1:
          s.val = 2
          # Not cleaned: the cleanup of this run has not run yet.
          cleanedDuringWrite = cleaned.len
        dec p.depth
    check p.maxDepth == 1
    check cleanedDuringWrite == 0
    check p.runs == @[1, 2]     # one re-run, after the run, on the new value
    check cleaned == @[1]
    s.val = 5                   # still subscribed after the deferred re-run
    check p.runs == @[1, 2, 5]
    check cleaned == @[1, 2]
    check p.maxDepth == 1

  test "several writes during one run ask for one re-run":
    let s = createSignal(1)
    let p = Probe()
    createRoot proc(_: proc()) =
      markedEffect proc() =
        p.enter
        let v = s.val
        p.runs.add v
        if v == 1:
          s.val = 2
          s.val = 3
          s.val = 4
        dec p.depth
    check p.maxDepth == 1
    check p.runs == @[1, 4]
    s.val = 6
    check p.runs == @[1, 4, 6]

  test "a write in a batch opened by the run":
    let s = createSignal(1)
    let t = createSignal(10)
    let p = Probe()
    createRoot proc(_: proc()) =
      markedEffect proc() =
        p.enter
        let v = s.val + t.val
        p.runs.add v
        if v == 11:
          batch proc() =
            s.val = 2
            t.val = 20
        dec p.depth
    check p.maxDepth == 1
    check p.runs == @[11, 22]
    t.val = 30
    check p.runs == @[11, 22, 32]

  test "a write from a cleanup the run holds and calls":
    let s = createSignal(1)
    let p = Probe()
    var held: proc()
    createRoot proc(_: proc()) =
      markedEffect proc() =
        p.enter
        let v = s.val
        p.runs.add v
        if held != nil:
          let h = move(held)
          h()
        held = proc() =
          if v == 2: s.val = 3
        dec p.depth
    s.val = 2
    check p.runs == @[1, 2]
    s.val = 10        # this run calls the cleanup held from the run of 2
    check p.maxDepth == 1
    check p.runs == @[1, 2, 10, 3]
    s.val = 4
    check p.runs == @[1, 2, 10, 3, 4]

  test "a running owner that the owner walk reaches through its child":
    let s = createSignal(1)
    let t = createSignal(1)
    let p = Probe()
    var childRuns: seq[int]
    var wrote = false
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = t.val * 10)
      markedEffect proc() =
        p.enter
        let v = m.val
        p.runs.add v
        createEffect proc() =
          childRuns.add s.val
        if not wrote:
          wrote = true
          # The child is queued first, then this computation (through the
          # memo, which changes): the child's owner walk reaches it.
          batch proc() =
            s.val = 2
            t.val = 2
        dec p.depth
    check p.maxDepth == 1
    check p.runs == @[10, 20]
    check childRuns == @[1, 2, 2]  # first child, its run in the nested flush, the new child
    s.val = 3
    check childRuns == @[1, 2, 2, 3]
    check p.runs == @[10, 20]

  test "a running owner whose memo ends unchanged is not re-run by the owner walk":
    let s = createSignal(1)
    let t = createSignal(1)
    let p = Probe()
    var childRuns: seq[int]
    var wrote = false
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = t.val div 10)
      markedEffect proc() =
        p.enter
        let v = m.val
        p.runs.add v
        createEffect proc() =
          childRuns.add s.val
        if not wrote:
          wrote = true
          batch proc() =
            s.val = 2
            t.val = 2      # the memo stays 0
        dec p.depth
    check p.maxDepth == 1
    check p.runs == @[0]
    check childRuns == @[1, 2]
    t.val = 10             # the memo becomes 1: still subscribed
    check p.runs == @[0, 1]

  test "a memo that ends unchanged asks for no re-run":
    let t = createSignal(1)
    let p = Probe()
    var wrote = false
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = t.val div 10)
      markedEffect proc() =
        p.enter
        let v = m.val
        p.runs.add v
        if not wrote:
          wrote = true
          t.val = 2        # the memo stays 0
        dec p.depth
    check p.maxDepth == 1
    check p.runs == @[0]
    t.val = 10
    check p.runs == @[0, 1]

  test "a write inside an enclosing batch is run by that batch's flush":
    let s = createSignal(1)
    let p = Probe()
    var runsInBatch: seq[int]
    batch proc() =
      createRoot proc(_: proc()) =
        markedEffect proc() =
          p.enter
          let v = s.val
          p.runs.add v
          if v == 1: s.val = 2
          dec p.depth
      runsInBatch = p.runs
    check runsInBatch == @[1]   # the batch had not flushed yet
    check p.maxDepth == 1
    check p.runs == @[1, 2]
    s.val = 3
    check p.runs == @[1, 2, 3]

  test "a run that disposes its computation asks for no re-run":
    let s = createSignal(1)
    let p = Probe()
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      markedEffect proc() =
        p.enter
        let v = s.val
        p.runs.add v
        if v == 2:
          s.val = 3
          dispose()
        dec p.depth
    s.val = 2
    check p.maxDepth == 1
    check p.runs == @[1, 2]
    s.val = 4
    check p.runs == @[1, 2]

  test "an effect that does not mark its runs is re-run inside its run, as before":
    let s = createSignal(1)
    let p = Probe()
    createRoot proc(_: proc()) =
      createEffect proc() =
        p.enter
        let v = s.val
        p.runs.add v
        if v == 1: s.val = 2
        dec p.depth
    check p.maxDepth == 2
    check p.runs == @[1, 2]
    s.val = 3
    check p.runs == @[1, 2, 3]
