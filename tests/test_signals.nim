import unittest
import isonim/core/[types, graph, signals, computation, owner, batch]

suite "Signal Creation and Basic Operations":
  test "createSignal returns typed signal with initial value":
    let s = createSignal(42)
    check s.value == 42

  test "val reads current value":
    let s = createSignal("hello")
    check s.val == "hello"

  test "val= writes new value":
    let s = createSignal(0)
    s.val = 5
    check s.val == 5

  test "update applies function to current value":
    let s = createSignal(10)
    s.update(proc(x: int): int = x * 2)
    check s.val == 20

  test "update notifies the readers, and an equal result does not":
    # `update` writes the result, so it is a write like `val=`: the readers
    # run again, unless the result equals the current value.
    let s = createSignal(1)
    var seen: seq[int]
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      createEffect proc() = seen.add s.val
    check seen == @[1]
    s.update(proc(x: int): int = x + 1)
    check seen == @[1, 2]
    s.update(proc(x: int): int = x)
    check seen == @[1, 2]
    dispose()

  test "default equality skips notification for same value":
    let s = createSignal(7)
    let initialObserverCount = s.observers.len
    s.val = 7 # same value — should not trigger anything
    check s.val == 7

  test "custom equality comparator":
    # Comparator that considers values equal if they have the same sign
    let sameSign = proc(a, b: int): bool = (a >= 0) == (b >= 0)
    let s = createSignal(5, sameSign)
    s.val = 10 # same sign — should be treated as "equal", no notification
    check s.value == 5 # value should NOT have changed
    s.val = -3 # different sign — should update
    check s.value == -3

suite "Dependency Tracking":
  test "trackRead registers observer when Listener is set":
    let s = createSignal(0)
    var comp = ComputationBase(
      sources: @[],
      sourceSlots: @[],
      state: csClean,
      pure: false,
    )
    # Simulate being inside a computation
    Listener = comp
    discard s.val # This should register the dependency
    Listener = nil

    check s.observers.len == 1
    check s.observers[0] == comp
    check comp.sources.len == 1
    check comp.sources[0] == SignalStateBase(s)

  test "trackRead does not register when no Listener":
    let s = createSignal(0)
    Listener = nil
    discard s.val
    check s.observers.len == 0

  test "multiple observers tracked correctly":
    let s = createSignal(0)
    var comp1 =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)
    var comp2 =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)

    Listener = comp1
    discard s.val
    Listener = comp2
    discard s.val
    Listener = nil

    check s.observers.len == 2
    check s.observers[0] == comp1
    check s.observers[1] == comp2

  test "bidirectional slot indices are correct":
    var s1 = createSignal(1)
    var s2 = createSignal(2)
    var comp =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)

    Listener = comp
    discard s1.val # comp.sources[0] = s1, s1.observers[0] = comp
    discard s2.val # comp.sources[1] = s2, s2.observers[0] = comp
    Listener = nil

    # s1's observer slot should point to comp's source index 0
    check s1.observerSlots[0] == 0
    # s2's observer slot should point to comp's source index 1
    check s2.observerSlots[0] == 1
    # comp's source slots should point to observer indices
    check comp.sourceSlots[0] == 0 # index in s1.observers
    check comp.sourceSlots[1] == 0 # index in s2.observers

suite "Write Notification":
  test "writing signal marks observers as stale":
    let s = createSignal(0)
    var comp =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)

    Listener = comp
    discard s.val
    Listener = nil

    check comp.state == csClean
    s.val = 1
    check comp.state == csStale

  test "writing same value does not mark observers":
    let s = createSignal(42)
    var comp =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)

    Listener = comp
    discard s.val
    Listener = nil

    s.val = 42 # same value
    check comp.state == csClean # should remain clean

  test "writing notifies all observers":
    let s = createSignal(0)
    var comp1 =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)
    var comp2 =
      ComputationBase(sources: @[], sourceSlots: @[], state: csClean, pure: false)

    Listener = comp1
    discard s.val
    Listener = comp2
    discard s.val
    Listener = nil

    s.val = 1
    check comp1.state == csStale
    check comp2.state == csStale

suite "A value changed in place":
  test "notifyChanged tells the readers, whatever the comparator":
    # A comparator that calls every write equal, so only notifyChanged
    # can reach the readers.
    let s = createSignal(@[1], proc(a, b: seq[int]): bool = true)
    var seen: seq[int]
    var disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeRoot = d
      createEffect proc() = seen.add s.val.len
    s.val = @[1, 2]
    check seen == @[1]
    check s.value == @[1]
    s.value.add 2
    s.notifyChanged()
    check seen == @[1, 2]
    # Inside a batch, the readers run once, when it ends.
    batch proc() =
      s.value.add 3
      s.notifyChanged()
      s.value.add 4
      s.notifyChanged()
    check seen == @[1, 2, 4]
    disposeRoot()
    # With no reader it does nothing.
    s.value.add 5
    s.notifyChanged()
    check seen == @[1, 2, 4]

suite "Signal compiles on both targets":
  test "basic operations work":
    # This test existing and compiling on both JS and C verifies cross-target support
    let a = createSignal(1)
    let b = createSignal("test")
    let c = createSignal(3.14)
    check a.val == 1
    check b.val == "test"
    check c.val == 3.14
    a.val = 2
    b.val = "updated"
    c.val = 2.71
    check a.val == 2
    check b.val == "updated"
    check c.val == 2.71


suite "Owner and computation cleanup boundaries":
  test "plain owner disposes nested computations and root cleanup exactly once":
    let value = createSignal(0)
    var runs, effectCleanups, rootCleanups: int
    var dispose: proc()
    createRoot proc(cleanup: proc()) =
      dispose = cleanup
      onCleanup proc() = rootCleanups.inc
      createEffect proc() =
        discard value.val
        runs.inc
        onCleanup proc() = effectCleanups.inc
    check value.observers.len == 1
    value.val = 1
    check runs == 2
    check effectCleanups == 1
    check value.observers.len == 1
    dispose()
    dispose()
    check rootCleanups == 1
    check effectCleanups == 2
    check value.observers.len == 0
    value.val = 2
    check runs == 2

  test "computation cleanup removes reciprocal source edges without executing it":
    let value = createSignal(0)
    let comp = ComputationBase(sources: @[], sourceSlots: @[], owned: @[],
      cleanups: @[])
    Listener = comp
    discard value.val
    Listener = nil
    check value.observers.len == 1
    check comp.sources.len == 1
    cleanNode(comp)
    check value.observers.len == 0
    check value.observerSlots.len == 0
    check comp.sources.len == 0
    check comp.sourceSlots.len == 0

suite "Owner exceptional cleanup drains every resource":
  test "later callbacks run once and the first exception object survives":
    let first = newException(ValueError, "first cleanup")
    let second = newException(IOError, "later cleanup")
    var disposeRoot: proc()
    var calls = 0
    createRoot proc(dispose: proc()) =
      disposeRoot = dispose
      onCleanup proc() =
        inc calls
        raise first
      onCleanup proc() =
        inc calls
        raise second
      onCleanup proc() = inc calls
    var caught: ref Exception
    try: disposeRoot()
    except Exception: caught = getCurrentException()
    check caught == first
    check calls == 3
    disposeRoot()
    check calls == 3

  test "recursive children siblings and parent drain despite nested failure":
    let first = newException(ValueError, "nested cleanup")
    let second = newException(IOError, "parent computation cleanup")
    let trigger = createSignal(0)
    var disposeRoot: proc()
    var effects = 0
    var childCalls, nestedCalls, siblingCalls, parentCalls: int
    createRoot proc(dispose: proc()) =
      disposeRoot = dispose
      createEffect proc() =
        discard trigger.val
        inc effects
        onCleanup proc() =
          inc childCalls
          raise second
        createEffect proc() =
          onCleanup proc() =
            inc nestedCalls
            raise first
      createEffect proc() =
        onCleanup proc() = inc siblingCalls
      onCleanup proc() = inc parentCalls
    var caught: ref Exception
    try: disposeRoot()
    except Exception: caught = getCurrentException()
    check caught == first
    check childCalls == 1
    check nestedCalls == 1
    check siblingCalls == 1
    check parentCalls == 1
    check trigger.observers.len == 0
    let effectsBefore = effects
    trigger.val = 1
    check effects == effectsBefore
    disposeRoot()
    check childCalls == 1 and nestedCalls == 1
    check siblingCalls == 1 and parentCalls == 1

  test "of two failing children, the error of the first one cleaned survives":
    # Each child is cleaned, whichever fails; the first failure, in the order
    # the children were cleaned, is the one disposal raises.
    let errA = newException(ValueError, "child a")
    let errB = newException(IOError, "child b")
    var order: seq[string]
    var disposeRoot: proc()
    createRoot proc(dispose: proc()) =
      disposeRoot = dispose
      createEffect proc() =
        onCleanup proc() =
          order.add "a"
          raise errA
      createEffect proc() =
        onCleanup proc() =
          order.add "b"
          raise errB
    var caught: ref Exception
    try: disposeRoot()
    except Exception: caught = getCurrentException()
    check order.len == 2
    check caught == (if order[0] == "a": errA else: errB)

  test "defect cleanup also drains later callbacks before propagating":
    let failure = newException(AssertionDefect, "declared cleanup defect")
    var disposeRoot: proc()
    var calls = 0
    createRoot proc(dispose: proc()) =
      disposeRoot = dispose
      onCleanup proc() = raise failure
      onCleanup proc() = inc calls
    var caught: ref Exception
    try: disposeRoot()
    except Exception: caught = getCurrentException()
    check caught == failure
    check calls == 1
    disposeRoot()
    check calls == 1
