## Uses real reactive graph, owner, and scheduler implementations; no mocks.
## Shared parent/child dependencies reproduce inspector rows queued during
## source-catalog replacement, including disposal before the queue flushes.
import unittest
import isonim/core/[types, graph, signals, owner, computation, batch]

suite "Effects":
  test "queued replaced child cannot resurrect after parent rebuild":
    let selected = createSignal(0)
    var parentRuns, childRuns, childCleanups: int
    var rootDispose: proc()
    createRoot do (dispose: proc()):
      rootDispose = dispose
      createEffect do:
        discard selected.val
        inc parentRuns
        createEffect do:
          discard selected.val
          inc childRuns
          onCleanup do:
            inc childCleanups
    check selected.observers.len == 2
    for generation in 1 .. 4:
      selected.val = generation
      check parentRuns == generation + 1
      check childRuns == generation + 1
      check childCleanups == generation
      check selected.observers.len == 2
    rootDispose()
    check selected.observers.len == 0
    check childCleanups == 5

  test "root disposed inside batch cannot execute its queued child":
    let selected = createSignal(0)
    var runs, cleanups: int
    var rootDispose: proc()
    createRoot do (dispose: proc()):
      rootDispose = dispose
      createEffect do:
        discard selected.val
        inc runs
        onCleanup do:
          inc cleanups
    batch proc() =
      selected.val = 1
      rootDispose()
    check runs == 1
    check cleanups == 1
    check selected.observers.len == 0
    selected.val = 2
    check runs == 1

  test "pure parent rebuild disposes queued nested memo exactly once":
    let selected = createSignal(0)
    let childValue = createSignal(0)
    var parentRuns, childRuns, cleanups: int
    var current: Memo[int]
    var rootDispose: proc()
    createRoot do (dispose: proc()):
      rootDispose = dispose
      discard createMemo(proc(): int =
        inc parentRuns
        let generation = selected.val
        current = createMemo(proc(): int =
          inc childRuns
          onCleanup do:
            inc cleanups
          selected.val + childValue.val)
        generation)
    for generation in 1 .. 4:
      selected.val = generation
      check parentRuns == generation + 1
      check childRuns == generation * 2
      check cleanups == generation * 2 - 1
      check selected.observers.len == 2
      check childValue.observers.len == 1
      childValue.val = generation
      check current.val == generation * 2
      check childRuns == generation * 2 + 1
      check parentRuns == generation + 1
    batch proc() =
      selected.val = 9
      childValue.val = 9
      rootDispose()
      rootDispose()
    check childRuns == 9
    check cleanups == 9
    check selected.observers.len == 0
    check childValue.observers.len == 0

  test "createEffect tracks signal and re-runs on change":
    createRoot do (dispose: proc()):
      let s = createSignal(0)
      var observed = -1
      createEffect do:
        observed = s.val
      check observed == 0  # Initial run
      s.val = 5
      check observed == 5  # Re-run after signal change

  test "effect cleanup runs before re-execution":
    createRoot do (dispose: proc()):
      let s = createSignal(0)
      var cleanupRan = false
      createEffect do:
        discard s.val
        onCleanup do:
          cleanupRan = true
      check cleanupRan == false
      s.val = 1  # Should trigger cleanup then re-run
      check cleanupRan == true

  test "nested effects track independently":
    createRoot do (dispose: proc()):
      let a = createSignal(0)
      let b = createSignal(0)
      var outerRuns = 0
      var innerRuns = 0
      createEffect do:
        inc outerRuns
        discard a.val
        createEffect do:
          inc innerRuns
          discard b.val
      check outerRuns == 1
      check innerRuns == 1
      b.val = 1  # Only inner should re-run
      check outerRuns == 1
      check innerRuns == 2

suite "Memos":
  type
    Row = object
      name: string
      value: int

  test "createMemo caches and updates":
    createRoot do (dispose: proc()):
      let a = createSignal(1)
      let b = createSignal(2)
      let sum = createMemo(proc(): int = a.val + b.val)
      check sum.val == 3
      a.val = 10
      check sum.val == 12

  test "memo only recomputes when dependencies change":
    createRoot do (dispose: proc()):
      let s = createSignal(0)
      var computeCount = 0
      let doubled = createMemo do () -> int:
        inc computeCount
        s.val * 2
      check doubled.val == 0
      check computeCount == 1
      discard doubled.val  # cached read
      check computeCount == 1  # no recompute
      s.val = 5
      check doubled.val == 10
      check computeCount == 2

  test "memo diamond dependency":
    createRoot do (dispose: proc()):
      let s = createSignal(1)
      let doubled = createMemo(proc(): int = s.val * 2)
      let tripled = createMemo(proc(): int = s.val * 3)
      let sum = createMemo(proc(): int = doubled.val + tripled.val)
      check sum.val == 5  # 2 + 3
      s.val = 2
      check sum.val == 10  # 4 + 6

  test "memo preserves seqs of value objects on JS target":
    createRoot do (dispose: proc()):
      let rows = createSignal(newSeq[Row]())
      let visible = createMemo[seq[Row]] proc(): seq[Row] =
        for row in rows.val:
          result.add(row)

      check visible.val.len == 0
      rows.val = @[Row(name: "main", value: 1), Row(name: "helper", value: 2)]

      let snapshot = visible.val
      check snapshot.len == 2
      check snapshot[0].name == "main"
      check snapshot[0].value == 1
      check snapshot[1].name == "helper"
      check snapshot[1].value == 2

suite "Owners":
  test "createRoot disposal cleans up effects":
    var observed = -1
    var disposeRoot: proc()
    let s = createSignal(0)
    createRoot do (dispose: proc()):
      disposeRoot = dispose
      createEffect do:
        observed = s.val
    check observed == 0
    s.val = 1
    check observed == 1
    disposeRoot()
    s.val = 2
    check observed == 1  # Effect was disposed

  test "nested createRoot - disposing child doesn't affect parent":
    createRoot do (dispose: proc()):
      var parentObserved = -1
      var childObserved = -1
      var disposeChild: proc()
      let s = createSignal(0)
      createEffect do:
        parentObserved = s.val
      createRoot do (innerDispose: proc()):
        disposeChild = innerDispose
        createEffect do:
          childObserved = s.val
      s.val = 1
      check parentObserved == 1
      check childObserved == 1
      disposeChild()
      s.val = 2
      check parentObserved == 2
      check childObserved == 1  # Child disposed

  test "onCleanup runs on disposal":
    var cleaned = false
    createRoot do (dispose: proc()):
      onCleanup do:
        cleaned = true
      check cleaned == false
      dispose()
    check cleaned == true

  test "runWithOwner runs in given owner context":
    var ownerRef: OwnerBase
    createRoot do (dispose: proc()):
      ownerRef = getOwner()
    var observed = -1
    let s = createSignal(0)
    runWithOwner(ownerRef) do:
      createEffect do:
        observed = s.val
    check observed == 0

  test "a root created by an effect runs its body untracked":
    # What the root's body reads does not subscribe the effect that made it.
    let s = createSignal(0)
    var effectRuns = 0
    var bodyReads: seq[int]
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      createEffect proc() =
        inc effectRuns
        createRoot proc(inner: proc()) =
          bodyReads.add s.val
    check effectRuns == 1
    s.val = 1
    check effectRuns == 1
    check bodyReads == @[0]
    dispose()

  test "runWithOwner runs its function untracked":
    let s = createSignal(0)
    var effectRuns = 0
    var ownerRef: OwnerBase
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      ownerRef = getOwner()
      createEffect proc() =
        inc effectRuns
        runWithOwner(ownerRef, proc() = discard s.val)
    check effectRuns == 1
    s.val = 1
    check effectRuns == 1
    dispose()

  test "onMount runs once, and what it reads does not run it again":
    let s = createSignal(0)
    var mounted: seq[int]
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      onMount proc() = mounted.add s.val
    check mounted == @[0]
    s.val = 1
    check mounted == @[0]
    dispose()

suite "Batch":
  test "batch coalesces multiple writes":
    createRoot do (dispose: proc()):
      let s = createSignal(0)
      var runCount = 0
      createEffect do:
        discard s.val
        inc runCount
      check runCount == 1
      batch proc() =
        s.val = 1
        s.val = 2
        s.val = 3
      check runCount == 2  # Only one re-execution after batch

  test "flushUpdates inside a batch leaves the writes for the batch's end":
    let s = createSignal(0)
    var seen: seq[int]
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      createEffect proc() = seen.add s.val
    batch proc() =
      s.val = 1
      flushUpdates()
      check seen == @[0]
      s.val = 2
    check seen == @[0, 2]
    dispose()

  test "untrack prevents dependency registration":
    createRoot do (dispose: proc()):
      let a = createSignal(1)
      let b = createSignal(2)
      var observed = -1
      createEffect do:
        observed = a.val + untrack(proc(): int = b.val)
      check observed == 3
      b.val = 10  # Should NOT trigger re-run
      check observed == 3
      a.val = 5  # SHOULD trigger re-run
      check observed == 15  # 5 + 10

  # A `CatchableError` raised by a computation no longer abandons the rest of
  # its flush (see tests/test_error_routing.nim). A `Defect` still does, so
  # the release of an abandoned flush is still needed and still tested here,
  # with a Defect; each test has a companion for an ordinary error, which now
  # lets the same flush finish.

  test "a flush abandoned by a Defect leaves its readers reachable":
    # The Defect comes from a memo that a pending memo is pulling, so the
    # node being processed when the flush is abandoned is still pending. It
    # must be released with the rest, or the reader behind it never runs
    # again.
    let x = createSignal(0)
    let a = createSignal(1)
    var seen: seq[int]
    var dispose: proc()
    createRoot proc(stop: proc()) =
      dispose = stop
      let big = createMemo(proc(): bool = x.val > 100)
      let scaled = createMemo(proc(): int =
        if a.val == 2: raise newException(AssertionDefect, "boom")
        a.val * 10)
      let total = createMemo(proc(): int =
        (if big.val: 1000 else: 0) + scaled.val)
      createEffect proc() =
        seen.add total.val
    seen = @[]
    # `x` first, so `total` is queued (pending, through `big`) ahead of
    # `scaled`; `big` stays false, so `total` goes on to pull `scaled`.
    expect AssertionDefect:
      batch proc() =
        x.val = 1
        a.val = 2
    check seen.len == 0
    a.val = 3
    check seen == @[30]
    a.val = 4
    check seen == @[30, 40]
    dispose()

  test "an effect left out of date by a Defect runs on the next change":
    # The memo the second effect reads has already changed when the first
    # effect raises a Defect, so the second one is out of date and abandoned.
    # It must still hear of the next change of that memo.
    let s = createSignal(0)
    var seen: seq[int]
    var dispose: proc()
    createRoot proc(stop: proc()) =
      dispose = stop
      createEffect proc() =
        if s.val == 1: raise newException(AssertionDefect, "boom")
      let doubled = createMemo(proc(): int = s.val * 2)
      createEffect proc() =
        seen.add doubled.val
    check seen == @[0]
    expect AssertionDefect:
      s.val = 1
    s.val = 2
    check seen[^1] == 4
    s.val = 3
    check seen[^1] == 6
    dispose()

  test "an error from a memo another memo is pulling lets the flush finish":
    # The same graph with an ordinary error. The pulling memo takes the
    # error as its own state, the effect reading it fails with the same
    # object, an unrelated effect of the same flush still runs, and the
    # writer gets the error once the flush is done.
    let x = createSignal(0)
    let a = createSignal(1)
    let boom = newException(ValueError, "boom")
    var seen: seq[int]
    var unrelated: seq[int]
    var dispose: proc()
    createRoot proc(stop: proc()) =
      dispose = stop
      let big = createMemo(proc(): bool = x.val > 100)
      let scaled = createMemo(proc(): int =
        if a.val == 2: raise boom
        a.val * 10)
      let total = createMemo(proc(): int =
        (if big.val: 1000 else: 0) + scaled.val)
      createEffect proc() =
        seen.add total.val
      createEffect proc() =
        unrelated.add x.val
    seen = @[]
    unrelated = @[]
    var caught: ref Exception
    try:
      batch proc() =
        x.val = 1
        a.val = 2
    except ValueError as e:
      caught = e
    check caught == boom
    check seen.len == 0
    check unrelated == @[1]
    a.val = 3
    check seen == @[30]
    a.val = 4
    check seen == @[30, 40]
    dispose()

  test "a memo an abandoned flush left stale still hears of a memo it reads":
    # The flush is abandoned (by a Defect) while `m` is still queued, so `m`
    # is left stale and in no queue. A later change of `m0`, a memo it reads,
    # must queue it again; otherwise neither `m` nor the effect behind it
    # ever runs again.
    let t = createSignal(0)
    let s = createSignal(1)
    var seen: seq[int]
    var dispose: proc()
    createRoot proc(stop: proc()) =
      dispose = stop
      # `thrower` reads `t` before `m` does, so it runs first and throws
      # while `m` is still waiting in the same flush.
      let thrower = createMemo(proc(): int =
        if t.val == 1: raise newException(AssertionDefect, "boom")
        t.val)
      let m0 = createMemo(proc(): int = s.val * 10)
      let m = createMemo(proc(): int = t.val + m0.val)
      createEffect proc() =
        seen.add m.val
      createEffect proc() =
        discard thrower.val
    seen = @[]
    expect AssertionDefect:
      t.val = 1
    check seen.len == 0
    s.val = 2
    check seen == @[21]
    s.val = 3
    check seen == @[21, 31]
    dispose()

  test "a memo queued behind a failing memo still runs in the same flush":
    # The same graph with an ordinary error: `m` is not left behind. It runs
    # in the flush in which `thrower` fails, and later changes reach it.
    let t = createSignal(0)
    let s = createSignal(1)
    let boom = newException(ValueError, "boom")
    var seen: seq[int]
    var dispose: proc()
    createRoot proc(stop: proc()) =
      dispose = stop
      let thrower = createMemo(proc(): int =
        if t.val == 1: raise boom
        t.val)
      let m0 = createMemo(proc(): int = s.val * 10)
      let m = createMemo(proc(): int = t.val + m0.val)
      createEffect proc() =
        seen.add m.val
      createEffect proc() =
        discard thrower.val
    seen = @[]
    var caught: ref Exception
    try:
      t.val = 1
    except ValueError as e:
      caught = e
    check caught == boom
    check seen == @[11]
    s.val = 2
    check seen == @[11, 21]
    dispose()
