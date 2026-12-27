## Development diagnostics: each code is recorded exactly once for a
## program that makes its mistake, however many times the program repeats
## it, and not for the corrected program; a program that makes none of the
## mistakes records nothing. Recording never changes what runs: every
## offending program also asserts its run counts and values, and this file
## runs unchanged with `-d:isonimDiagnostics=false` and with `-d:release`,
## where the record is always empty.
##
## Real signals, memos, effects, roots, ViewModels, async values, overlays
## and keyed lists throughout. The only stand-in is the async layer's fake
## clock (`FakeAsyncContext`), used by the overlay and the async value so
## that their timers never need a real event loop; nothing they record
## depends on time.

import std/[options, strutils, unittest]
import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[types, graph, signals, owner, batch, computation, keyed,
                    split_effect, diagnostics]
import isonim/services/[async_value, optimistic, streams]
import isonim/viewmodel
when not defined(js):
  import std/[os, posix]

proc printedLines(body: proc()): int =
  ## How many lines the diagnostics' printer wrote while `body` ran: on C
  ## standard error is redirected to a file for the call, on JS
  ## `console.warn` is replaced for the call. Positive control: the test
  ## "the capture sees a line" below.
  when defined(js):
    var count = 0
    let counter = proc() = inc count
    {.emit: ["var isonimSavedWarn = console.warn; console.warn = function() { ", counter, "(); };"].}
    try:
      body()
    finally:
      {.emit: "console.warn = isonimSavedWarn;".}
    result = count
  else:
    flushFile(stderr)
    let path = getTempDir() / ("isonim_diag_stderr_" & $getCurrentProcessId() & ".txt")
    let fd = posix.open(path.cstring, O_WRONLY or O_CREAT or O_TRUNC, 0o600)
    doAssert fd >= 0
    let saved = dup(2)
    discard dup2(fd, 2)
    try:
      body()
    finally:
      flushFile(stderr)
      discard dup2(saved, 2)
      discard posix.close(saved)
      discard posix.close(fd)
    for line in readFile(path).splitLines:
      if line.len > 0: inc result
    removeFile(path)

proc warnLine() =
  ## One line through the same channel the printer uses.
  when defined(js):
    {.emit: "console.warn('capture control');".}
  else:
    stderr.writeLine("capture control")

proc codes(): seq[DiagnosticCode] =
  for d in diagnostics(): result.add d.code

proc expected(c: varargs[DiagnosticCode]): seq[DiagnosticCode] =
  ## What a development build records; a release build records nothing.
  when diagnosticsEnabled:
    for x in c: result.add x

type CounterVM = ref object of ViewModel
  count: Signal[int]

suite "WRITE_IN_COMPUTE":
  test "a memo that writes a signal reports once, however often it runs":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(0)
    var runs = 0
    var seen: seq[int]
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int =
        inc runs
        let v = s.val
        written.val = v * 10
        v)
      createEffect proc() = seen.add m.val
    for i in 1 .. 3: s.val = i
    check runs == 4
    check written.value == 30
    check seen == @[0, 1, 2, 3]
    check codes() == expected(dcWriteInCompute)

  test "a write inside untrack in a memo is still a write in the memo":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(0)
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int =
        let v = s.val
        untrack proc() = written.val = v + 100
        v)
      createEffect proc() = discard m.val
    for i in 1 .. 3: s.val = i
    check written.value == 103
    check codes() == expected(dcWriteInCompute)

  test "the corrected memo derives the value and an effect writes it":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(0)
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = s.val * 10)
      createEffect proc() = written.val = m.val
    for i in 1 .. 3: s.val = i
    check written.value == 30
    check codes().len == 0

  test "a memo whose write is stopped by equality does not report":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(7)
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int =
        written.val = 7
        s.val)
      createEffect proc() = discard m.val
    for i in 1 .. 3: s.val = i
    check codes().len == 0

  test "a memo whose write a comparator stops does not report":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(0, proc(a, b: int): bool = true)
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = (written.val = s.val + 1; s.val))
      createEffect proc() = discard m.val
    for i in 1 .. 3: s.val = i
    check written.value == 0
    check codes().len == 0

  test "two memos that write report once each":
    clearDiagnostics()
    let s = createSignal(0)
    let a = createSignal(0)
    let b = createSignal(0)
    createRoot proc(_: proc()) =
      let ma = createMemo(proc(): int = (a.val = s.val + 1; 1))
      let mb = createMemo(proc(): int = (b.val = s.val + 2; 2))
      createEffect proc() = discard ma.val + mb.val
    for i in 1 .. 3: s.val = i
    check codes() == expected(dcWriteInCompute, dcWriteInCompute)

  test "a split effect's compute that writes reports; its apply does not":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(0)
    var applied: seq[int]
    createRoot proc(_: proc()) =
      createSplitEffect(
        proc(): int =
          let v = s.val
          written.val = v
          v,
        proc(v: int): EffectCleanup =
          applied.add v
          nil)
    for i in 1 .. 3: s.val = i
    check applied == @[0, 1, 2, 3]
    check written.value == 3
    check codes() == expected(dcWriteInCompute)

  test "after clearDiagnostics the same memo reports again, once":
    clearDiagnostics()
    let s = createSignal(0)
    let written = createSignal(0)
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = (written.val = s.val; s.val))
      createEffect proc() = discard m.val
    s.val = 1
    check codes() == expected(dcWriteInCompute)
    clearDiagnostics()
    check diagnostics().len == 0
    for i in 2 .. 4: s.val = i
    check codes() == expected(dcWriteInCompute)

suite "EFFECT_WRITES_OWN_SOURCE":
  test "an effect that writes what it read reports once":
    clearDiagnostics()
    let s = createSignal(0)
    var runs = 0
    createRoot proc(_: proc()) =
      createEffect proc() =
        inc runs
        let v = s.val
        if v mod 2 == 1: s.val = v + 1
    for i in [1, 3, 5]: s.val = i
    # Each odd write runs the effect, whose own write runs it once more.
    check runs == 7
    check s.value == 6
    check codes() == expected(dcEffectWritesOwnSource)

  test "through a memo, and inside untrack":
    clearDiagnostics()
    let s = createSignal(0)
    var runs = 0
    createRoot proc(_: proc()) =
      let doubled = createMemo(proc(): int = s.val * 2)
      createEffect proc() =
        inc runs
        let d = doubled.val
        if d mod 4 == 2:
          untrack proc() = s.val = s.value + 1
    for i in [1, 3, 5]: s.val = i
    check runs == 7
    check s.value == 6
    check codes() == expected(dcEffectWritesOwnSource)

  test "the corrected effect writes a signal it does not read":
    clearDiagnostics()
    let s = createSignal(0)
    let t = createSignal(0)
    var runs = 0
    createRoot proc(_: proc()) =
      createEffect proc() =
        inc runs
        let v = s.val
        if v mod 2 == 1: t.val = v + 1
    for i in [1, 3, 5]: s.val = i
    check runs == 4
    check t.value == 6
    check codes().len == 0

  test "a write before the read, or to a signal read only in an earlier run":
    clearDiagnostics()
    let s = createSignal(0)
    let gate = createSignal(true)
    createRoot proc(_: proc()) =
      createEffect proc() =
        # Written before it is read in this run: no run of its own follows.
        s.val = 5
        discard s.val
    let other = createSignal(0)
    createRoot proc(_: proc()) =
      createEffect proc() =
        if gate.val: discard other.val
        else: other.val = other.value + 1
    gate.val = false
    check other.value == 1
    check codes().len == 0

  test "a split effect's apply that writes compute's source reports once":
    clearDiagnostics()
    let s = createSignal(0)
    var applied: seq[int]
    createRoot proc(_: proc()) =
      createSplitEffect(
        proc(): int = s.val,
        proc(v: int): EffectCleanup =
          applied.add v
          if v mod 2 == 1: s.val = v + 1
          nil)
    for i in [1, 3, 5]: s.val = i
    check applied == @[0, 1, 2, 3, 4, 5, 6]
    check codes() == expected(dcEffectWritesOwnSource)

suite "NO_OWNER":
  test "an effect created with no owner reports once per call":
    clearDiagnostics()
    let s = createSignal(0)
    var runs = 0
    createEffect proc() =
      inc runs
      discard s.val
    for i in 1 .. 3: s.val = i
    check runs == 4
    check codes() == expected(dcNoOwner)

  test "each ownerless call is its own subject":
    clearDiagnostics()
    for i in 1 .. 3:
      createComputed proc() = discard
    check codes() == expected(dcNoOwner, dcNoOwner, dcNoOwner)

  test "onCleanup with no owner reports once":
    clearDiagnostics()
    var cleaned = 0
    onCleanup proc() = inc cleaned
    check cleaned == 0
    check codes() == expected(dcNoOwner)

  test "the corrected program creates them under a root":
    clearDiagnostics()
    let s = createSignal(0)
    var runs = 0
    var cleaned = 0
    createRoot proc(dispose: proc()) =
      createEffect proc() =
        inc runs
        discard s.val
      onCleanup proc() = inc cleaned
      dispose()
    check cleaned == 1
    let m = createMemo(proc(): int = s.val + 1)
    check m.val == 1
    check codes().len == 0

suite "VIEWMODEL_WRITE_AFTER_DISPOSE":
  test "a signal of a disposed ViewModel, written three times, reports once":
    clearDiagnostics()
    let vm = withViewModel(proc(dispose: proc()): CounterVM =
      CounterVM(count: createSignal(0)))
    vm.count.val = 1
    check codes().len == 0
    vm.dispose()
    vm.count.val = 2
    vm.count.val = 3
    vm.count.val = 3
    check vm.count.value == 3
    check codes() == expected(dcViewModelWriteAfterDispose)

  test "a signal created by the ViewModel's effect, disposed with its owner":
    clearDiagnostics()
    var late: Signal[int]
    createRoot proc(dispose: proc()) =
      discard withViewModel(proc(d: proc()): CounterVM =
        let vm = CounterVM(count: createSignal(0))
        createEffect proc() =
          if late.isNil: late = createSignal(0)
        vm)
      dispose()
    late.val = 1
    check codes() == expected(dcViewModelWriteAfterDispose)

  test "the corrected program checks isDisposed; writes during dispose are fine":
    clearDiagnostics()
    var cleanupWrote = false
    let vm = withViewModel(proc(dispose: proc()): CounterVM =
      let vm = CounterVM(count: createSignal(0))
      onCleanup proc() =
        vm.count.val = -1
        cleanupWrote = true
      vm)
    vm.dispose()
    check cleanupWrote
    if not vm.isDisposed: vm.count.val = 2
    check vm.count.value == -1
    # A signal created outside the ViewModel is not its signal.
    let outside = createSignal(0)
    outside.val = 1
    check codes().len == 0

suite "The interface":
  test "a handler sees each record once and in order, and can be removed":
    clearDiagnostics()
    var got: seq[DiagnosticCode]
    let remove = onDiagnostic(proc(d: Diagnostic) = got.add d.code)
    onCleanup proc() = discard
    createComputed proc() = discard
    check got == expected(dcNoOwner, dcNoOwner)
    remove()
    onCleanup proc() = discard
    check got == expected(dcNoOwner, dcNoOwner)
    check codes() == expected(dcNoOwner, dcNoOwner, dcNoOwner)
    when diagnosticsEnabled:
      let ds = diagnostics()
      check ds[0].ordinal < ds[1].ordinal and ds[1].ordinal < ds[2].ordinal
      check $ds[0].code == "NO_OWNER"
      check ds[0].message.len > 0
      when compileOption("stacktrace"):
        check ds[0].where.len > 0

  test "a handler that raises does not reach the writer, and does not recurse":
    clearDiagnostics()
    var calls = 0
    let remove = onDiagnostic(proc(d: Diagnostic) =
      inc calls
      # A diagnostic made inside a handler is recorded, without a call.
      onCleanup proc() = discard
      raise newException(ValueError, "handler failed"))
    let s = createSignal(0)
    let written = createSignal(0)
    createRoot proc(_: proc()) =
      let m = createMemo(proc(): int = (written.val = s.val; s.val))
      createEffect proc() = discard m.val
    s.val = 1
    remove()
    check written.value == 1
    check calls == (when diagnosticsEnabled: 1 else: 0)
    check codes() == expected(dcWriteInCompute, dcNoOwner)

  test "capacity keeps the newest records and counts the dropped ones":
    clearDiagnostics()
    for i in 1 .. DiagnosticCapacity + 44:
      onCleanup proc() = discard
    when diagnosticsEnabled:
      check diagnostics().len == DiagnosticCapacity
      check droppedDiagnostics() == 44
      check diagnostics()[^1].ordinal - diagnostics()[0].ordinal ==
        DiagnosticCapacity - 1
    else:
      check diagnostics().len == 0
      check droppedDiagnostics() == 0
    clearDiagnostics()
    check diagnostics().len == 0
    check droppedDiagnostics() == 0

suite "Vacuity":
  test "a program that makes none of the mistakes records nothing":
    clearDiagnostics()
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let s = createSignal(0)
    let t = createSignal(0)
    let items = createSignal(@[1, 2, 3])
    let q = createSignal(1)
    let base = createSignal(0)
    let clamped = createSignal(0)
    var applied: seq[int]
    var rows: seq[int]
    var answers: seq[int]
    createRoot proc(disposeRoot: proc()) =
      # An effect that writes a signal it does not read.
      createEffect proc() = t.val = s.val + 1
      # A computed that writes: what it is for.
      let mirrored = createSignal(0)
      createComputed proc() = mirrored.val = s.val * 2
      # A computed that writes the signal it reads (a clamp): a computed
      # exists to write, so not even its own source is reported.
      createComputed proc() =
        if clamped.val > 10: clamped.val = 10
      # A split effect whose apply writes a signal compute does not read.
      createSplitEffect(
        proc(): int = s.val,
        proc(v: int): EffectCleanup =
          applied.add v
          t.val = v + 1
          nil)
      # A keyed list.
      let mapped = mapKeyed(proc(): seq[int] = items.val,
                            proc(x: int): int = x,
                            proc(x: proc(): int; i: proc(): int): int = x() * 10)
      createEffect proc() = rows = mapped()
      # An async value answered from `known`, never called.
      let av = createAsync(proc(): int = q.val,
        proc(x: int): PlatformFuture[int] =
          raise newException(ValueError, "not called"),
        known = proc(x: int): Option[int] = some(x * 100))
      createEffect proc() = answers.add av.val
      # An overlay whose guess is confirmed by the base.
      let o = createOverlay(proc(): int = base.val)
      let g = o.guess(proc(b: int): int = b + 1,
                      confirm = proc(b: int): bool = b == 1)
      g.succeeded()
      base.val = 1
      check g.ended
      # A ViewModel whose cleanups write its signals while it is disposed.
      let vm = withViewModel(proc(d: proc()): CounterVM =
        let vm = CounterVM(count: createSignal(0))
        createEffect proc() = discard vm.count.val
        onCleanup proc() = vm.count.val = -1
        vm)
      vm.count.val = 5
      vm.dispose()
      for i in 1 .. 3: s.val = i
      items.val = @[3, 2, 1, 4]
      q.val = 2
      clamped.val = 15
      disposeRoot()
    check applied == @[0, 1, 2, 3]
    check rows == @[30, 20, 10, 40]
    check answers == @[100, 200]
    check t.value == 4
    check clamped.value == 10
    check codes().len == 0

suite "Review additions":
  test "the ring keeps the newest records":
    clearDiagnostics()
    for i in 1 .. DiagnosticCapacity + 44:
      onCleanup proc() = discard
    let s = createSignal(0)
    let w = createSignal(0)
    createRoot proc(dispose: proc()) =
      let m = createMemo(proc(): int = (w.val = s.val + 1; s.val))
      dispose()
    when diagnosticsEnabled:
      let ds = diagnostics()
      check ds.len == DiagnosticCapacity
      check droppedDiagnostics() == 45
      check ds[^1].code == dcWriteInCompute
      check ds[0].code == dcNoOwner
      check ds[^1].ordinal - ds[0].ordinal == DiagnosticCapacity - 1
    else:
      check diagnostics().len == 0

  test "removing a handler removes that handler, not another":
    clearDiagnostics()
    var first, second: int
    let removeFirst = onDiagnostic(proc(d: Diagnostic) = inc first)
    let removeSecond = onDiagnostic(proc(d: Diagnostic) = inc second)
    removeFirst()
    onCleanup proc() = discard
    removeSecond()
    check first == 0
    check second == (when diagnosticsEnabled: 1 else: 0)

  test "the capture sees a line (positive control)":
    check printedLines(warnLine) == 1

  test "nothing is printed unless the build asks for it":
    clearDiagnostics()
    let n = printedLines(proc() = onCleanup(proc() = discard))
    when diagnosticsEnabled and defined(isonimDiagnosticsEcho):
      check n == 1
    else:
      check n == 0
    check codes() == expected(dcNoOwner)

  test "a write the comparator stops after dispose is still reported":
    clearDiagnostics()
    let vm = withViewModel(proc(dispose: proc()): CounterVM =
      CounterVM(count: createSignal(4)))
    vm.dispose()
    vm.count.val = 4
    check codes() == expected(dcViewModelWriteAfterDispose)

  test "notifyChanged in a memo is a write in the memo":
    clearDiagnostics()
    let s = createSignal(0)
    let items = createSignal(@[1])
    createRoot proc(dispose: proc()) =
      let m = createMemo(proc(): int =
        let v = s.val
        items.value.add v
        items.notifyChanged()
        v)
      createEffect proc() = discard m.val
      for i in 1 .. 3: s.val = i
      dispose()
    check items.value == @[1, 0, 1, 2, 3]
    check codes() == expected(dcWriteInCompute)

  test "a handler runs untracked and with no owner":
    clearDiagnostics()
    let s = createSignal(0)
    let w = createSignal(0)
    let probe = createSignal(0)
    var memoRuns = 0
    var ownerInHandler = OwnerBase(nil)
    var handlerRan = false
    let remove = onDiagnostic(proc(d: Diagnostic) =
      handlerRan = true
      ownerInHandler = getOwner()
      # Read while the memo runs: it must not become the memo's source.
      discard probe.val)
    createRoot proc(dispose: proc()) =
      let m = createMemo(proc(): int =
        inc memoRuns
        w.val = s.val + 1
        s.val)
      createEffect proc() = discard m.val
      let before = memoRuns
      probe.val = 1
      check memoRuns == before
      dispose()
    remove()
    check handlerRan == diagnosticsEnabled
    check ownerInHandler.isNil
    check codes() == expected(dcWriteInCompute)

  test "an error handler's write is not the running effect's own write":
    clearDiagnostics()
    let s = createSignal(0)
    var parentRuns = 0
    var handled = 0
    createRoot proc(dispose: proc()) =
      onError proc(e: ref CatchableError) =
        inc handled
        s.val = s.value + 1
      createEffect proc() =
        inc parentRuns
        if s.val == 0:
          createEffect proc() = raise newException(ValueError, "child failed")
      dispose()
    check handled == 1
    check s.value == 1
    check codes().len == 0

  test "a detached root inside a ViewModel keeps its own lifetime":
    clearDiagnostics()
    var detached: Signal[int]
    var disposeDetached: proc()
    let vm = withViewModel(proc(dispose: proc()): CounterVM =
      createDetachedRoot proc(d: proc()) =
        disposeDetached = d
        detached = createSignal(0)
      CounterVM(count: createSignal(0)))
    vm.dispose()
    detached.val = 1
    disposeDetached()
    check codes().len == 0

  test "ordinals keep counting across a clear":
    clearDiagnostics()
    onCleanup proc() = discard
    when diagnosticsEnabled:
      let before = diagnostics()[0].ordinal
      clearDiagnostics()
      onCleanup proc() = discard
      check diagnostics()[0].ordinal == before + 1
    else:
      check diagnostics().len == 0

  test "a memo that writes only on its first run is reported":
    clearDiagnostics()
    let s = createSignal(0)
    let w = createSignal(0)
    var first = true
    createRoot proc(dispose: proc()) =
      let m = createMemo(proc(): int =
        if first:
          first = false
          w.val = 1
        s.val)
      createEffect proc() = discard m.val
      for i in 1 .. 3: s.val = i
      dispose()
    check w.value == 1
    check codes() == expected(dcWriteInCompute)

  test "a ViewModel whose release raises still ends its lifetime":
    clearDiagnostics()
    let failing = StreamSubscription()
    failing.onCancel(proc() = raise newException(ValueError, "cancel failed"))
    let vm = withViewModel(proc(dispose: proc()): CounterVM =
      CounterVM(count: createSignal(0)))
    vm.track(failing)
    expect ValueError:
      vm.dispose()
    vm.count.val = 1
    check codes() == expected(dcViewModelWriteAfterDispose)

  test "a ViewModel is released with its owner whether diagnostics are in or not":
    # `withViewModel` registers the release on the root one way when the
    # diagnostics are compiled in and another way when they are not; in
    # both builds disposing the owner releases the ViewModel and cancels
    # the streams it tracks, and nothing is recorded.
    clearDiagnostics()
    var cancels = 0
    let producer = StreamSubscription()
    producer.onCancel(proc() = inc cancels)
    var vm: CounterVM
    createRoot proc(dispose: proc()) =
      vm = withViewModel(proc(d: proc()): CounterVM =
        CounterVM(count: createSignal(0)))
      vm.track(producer)
      dispose()
    check vm.isDisposed
    check cancels == 1
    check producer.isCancelled
    check codes().len == 0
