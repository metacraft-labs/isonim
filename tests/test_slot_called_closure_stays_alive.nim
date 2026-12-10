## A closure called from a slot stays alive until it returns.
##
## Property: a callback that the framework calls out of a variable, a field,
## a table or a callback list keeps its closure environment alive for the
## whole call, whatever the callback does to that slot while it runs: clear
## it, replace it, call the code that clears it again, or grow, clear or
## rehash the list it was taken from. Under ARC/ORC the slot may hold the
## last counted reference to the environment; a call that does not take one
## of its own frees the environment in mid-run, and the next read of a
## captured variable, or of what the environment owns (a disposer's root),
## is a use-after-free. The accepted idioms keep it alive: `let cb =
## move(slot); cb()`, a `sink` parameter, or "call, then clear" where
## nothing can re-enter.
##
## One case per call site. Each builds its hostile shape through the public
## API, with the callback made inside a procedure that has returned, so its
## captures live in a heap environment (a closure written at module level
## captures globals, which are never freed, and would pass whatever the code
## does). After the re-entrant clear the callback reads what it captured.
##
## The check is AddressSanitizer's (`heap-use-after-free`), and so is the
## failure; the `doAssert`s only show that the scenario ran. AddressSanitizer
## stops at the first error, so each case runs in a process of its own: the
## first argument names the case, a second argument `control` runs the same
## case without the re-entrant clear (it must be clean, so a red case cannot
## come from the setup). No argument runs every case in order. Build and run
## from the checkout root with the ASan lines of `just test-c`:
##
##   nim c --hints:off --mm:orc -d:useMalloc --debugger:native \
##     --passC:-fsanitize=address --passC:-fno-omit-frame-pointer \
##     --passL:-fsanitize=address --passL:-static-libasan \
##     --out:build/tests/test_slot_called_closure_stays_alive_asan_orc \
##     tests/test_slot_called_closure_stays_alive.nim
##   ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 \
##     build/tests/test_slot_called_closure_stays_alive_asan_orc <case> [control]
##
## and the same with `--mm:arc`. Leak checking is off: the graph's closures
## capture the nodes that hold them (cycles by design), and this file is
## about memory errors. The `checkpoints` case needs `-d:isonimRecordable`
## (the checkpoint session only exists there); without it the case reports
## that it was not built.
##
## Cases (call site, then the re-entrant clear):
## - `checkpoints`: `checkpoints.nim` `session.hook(checkpoint)`; the hook
##   calls `session.stop()`, which sets `session.hook = nil`.
## - `scheduler`: `scheduler.nim` `task.fn(didTimeout)` in `flushTasks`; the
##   callback cancels its own task (`cancelCallback` sets `task.fn = nil`).
## - `diagnostics`: `diagnostics.nim` `for h in current: h.fn(d)`; the
##   handler removes itself. Holds today: `current` is a counted copy of the
##   handler list (a regression case; it fails if the copy becomes a cursor).
## - `errorbox`: `computation.nim` `ErrorBox(...).handler(e, source)`; the
##   handler calls `onError` on the same owner, which replaces the box.
## - `foreach`: `components.nim` `forEachKeyed`, `for i, dispose in
##   itemDisposers: ... dispose()`; a removed row's cleanup writes the list,
##   so the list's effect runs again and reassigns `itemDisposers`.
## - `outlet`: `outlet.nim` `state.currentDispose()`; a cleanup of the old
##   route writes the route chain, so the outlet clears the slot.
## - `show`: `components.nim` `show`, `disposeBranch()` then clear; a
##   cleanup in the branch writes the condition, so a nested run of the same
##   effect calls and clears the slot under the outer call.
## - `errorboundary`: `components.nim` `errorBoundary`, `releaseFallback`
##   (`disposeFallback()` then clear); the fallback's cleanup, run when the
##   body recovers, makes the body fail again, so a nested failure calls and
##   clears the slot under the outer call.
## - `viewmodel`: `viewmodel.nim` `dispose`, `vm.disposeProc()` then clear; a
##   cleanup under the ViewModel's root calls `vm.dispose()` again.
## - `mockdom-clear`, `mockdom-rehash`: `mock_dom.nim` `fireEvent`, `for
##   handler in node.eventListeners[event]: handler()`; the handler clears
##   the node's listeners, or adds listeners for new event names (a rehash).
## - `terminal-rehash`: `terminal_demo.nim` `fireEvent`, the same loop; the
##   handler adds listeners for new event names.
##
## MOCK POLICY (every mock justified here). `MockRenderer` and the terminal
## demo renderer are the in-memory renderers the framework ships; for the
## `mockdom-*` and `terminal-*` cases they are the code under test, and for
## `foreach` and `show` they stand in for a DOM the cases do not need. The
## checkpoint case drives time with the framework's own `TestClock`
## (`newTestBackend`). Signals, effects, roots, the flush, error handlers,
## the scheduler, diagnostics, the outlet and the ViewModel are the real ones.

import std/os
import isonim/core/[signals, computation, owner, graph, clock, scheduler,
                    diagnostics]
import isonim/dsl/components
import isonim/routing/outlet
import isonim/viewmodel
import isonim/testing/mock_dom
import isonim/renderers/terminal_demo as terminal
when defined(isonimRecordable):
  import isonim/core/[checkpoints, nondet]

var trace: seq[string]
  ## What the callbacks did, in order; each entry after a re-entrant clear
  ## is built from a captured string, so writing it reads the environment.

# --------------------------------------------------------------- checkpoints

when defined(isonimRecordable):
  proc checkpointSession(backend: NondetBackend; hostile: bool): CheckpointSession =
    let label = "checkpoint hook ran to its end: " & $hostile
    var session: CheckpointSession
    session = startCheckpoints(backend, proc(c: SignalCheckpoint) =
      if hostile: session.stop()   # clears session.hook, the slot it runs from
      trace.add label)
    session

proc caseCheckpoints(hostile: bool) =
  when defined(isonimRecordable):
    let backend = newTestBackend()
    let session = checkpointSession(backend, hostile)
    TestClock(backend).advance(100)   # the initial idle task emits once
    if not hostile: session.stop()
    doAssert trace.len == 1, $trace
  else:
    echo "checkpoints: not built (needs -d:isonimRecordable)"

# ----------------------------------------------------------------- scheduler

proc selfCancellingTask(hostile: bool): Task =
  let label = "scheduled callback ran to its end: " & $hostile
  var task: Task
  task = requestCallback(proc(didTimeout: bool) =
    if hostile: cancelCallback(task)   # sets task.fn = nil
    trace.add label)
  task

proc caseScheduler(hostile: bool) =
  currentClock = newTestClock()
  let task = selfCancellingTask(hostile)
  flushTasks()
  if not hostile: cancelCallback(task)
  doAssert trace.len == 1, $trace

# --------------------------------------------------------------- diagnostics

proc selfRemovingHandler(hostile: bool): proc() =
  let label = "diagnostic handler ran to its end: " & $hostile
  var remove: proc()
  remove = onDiagnostic(proc(d: Diagnostic) =
    if hostile: remove()             # deletes the handler from the list
    trace.add label)
  remove

proc caseDiagnostics(hostile: bool) =
  when isonimDiagnostics:
    let remove = selfRemovingHandler(hostile)
    onCleanup proc() = discard       # no owner: reports NO_OWNER
    if not hostile: remove()
    doAssert trace.len == 1, $trace
  else:
    echo "diagnostics: not built (diagnostics are compiled out)"

# ------------------------------------------------------------------ errorbox

proc replacingHandler(hostile: bool): proc(e: ref CatchableError) =
  # Made on its own, so that the error box holds the only reference to its
  # environment (a closure made beside the effect's would share the
  # effect's environment, which the effect keeps alive).
  let label = "error handler ran to its end: " & $hostile
  result = proc(e: ref CatchableError) =
    if hostile:
      # Replaces the owner's error box while its handler runs.
      onError proc(e2: ref CatchableError) = discard
    trace.add label

proc rootWithReplacingHandler(s: Signal[int]; hostile: bool): proc() =
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    onError replacingHandler(hostile)
    createEffect proc() =
      if s.val == 1: raise newException(ValueError, "effect error")
  disposeRoot

proc caseErrorBox(hostile: bool) =
  let s = createSignal(0)
  let disposeRoot = rootWithReplacingHandler(s, hostile)
  s.val = 1
  # A second error shows the replacement took place: it goes to the new
  # handler (which logs nothing) after a hostile run, to the first otherwise.
  s.val = 0
  s.val = 1
  disposeRoot()
  doAssert trace.len == (if hostile: 1 else: 2), $trace

# ------------------------------------------------------------------- foreach

proc listWithWritingRowCleanup(r: MockRenderer; parent: MockNode;
                               list: Signal[seq[int]]; hostile: bool): proc() =
  let label = "row cleanup ran to its end: " & $hostile
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    forEachKeyed(r, parent, proc(): seq[int] = list.val,
      proc(item: proc(): int; index: proc(): int): MockNode =
        let v = item()
        if v == 2:
          onCleanup proc() =
            # The list's effect runs again inside this disposal and
            # reassigns the disposer list being walked.
            if hostile: list.val = @[1]
            trace.add label
        r.createElement("li"))
  disposeRoot

proc caseForEach(hostile: bool) =
  let r = MockRenderer()
  let parent = r.createElement("ul")
  let list = createSignal(@[1, 2, 3])
  let disposeRoot = listWithWritingRowCleanup(r, parent, list, hostile)
  list.val = @[1, 3]                 # removes row 2: its cleanup runs
  disposeRoot()
  doAssert trace.len == 1, $trace

# -------------------------------------------------------------------- outlet

proc outletWithWritingRoute(chain: Signal[seq[MatchChainEntry]];
                            hostile: bool): proc() =
  let label = "route cleanup ran to its end: " & $hostile
  let layout = proc() = discard
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    let oldPage = proc() =
      onCleanup proc() =
        # The outlet runs again inside this disposal and clears its slot.
        if hostile: chain.val = @[MatchChainEntry(component: layout)]
        trace.add label
    chain.val = @[MatchChainEntry(component: layout),
                  MatchChainEntry(component: oldPage)]
    discard createOutletState(chain, 1)
  disposeRoot

proc caseOutlet(hostile: bool) =
  let chain = createSignal(newSeq[MatchChainEntry]())
  let disposeRoot = outletWithWritingRoute(chain, hostile)
  let first = chain.val[0]
  chain.val = @[first, MatchChainEntry(component: proc() = discard)]
  disposeRoot()
  doAssert trace.len == 1, $trace

# ---------------------------------------------------------------------- show

proc showWithWritingBranch(r: MockRenderer; parent: MockNode; n: Signal[int];
                           hostile: bool): proc() =
  let label = "branch cleanup ran to its end: " & $hostile
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    show(r, parent, proc(): bool = n.val > 0,
      proc(): MockNode =
        onCleanup proc() =
          # A nested run of show's effect calls and clears disposeBranch.
          if hostile: n.val = -1
          trace.add label
        r.createElement("span"),
      proc(): MockNode = r.createElement("i"))
  disposeRoot

proc caseShow(hostile: bool) =
  let r = MockRenderer()
  let parent = r.createElement("div")
  let n = createSignal(1)
  let disposeRoot = showWithWritingBranch(r, parent, n, hostile)
  n.val = 0                          # switches to the fallback
  disposeRoot()
  doAssert trace.len == 1, $trace

# ------------------------------------------------------------- errorBoundary

proc boundaryWithWritingFallback(r: MockRenderer; parent: MockNode;
                                 bad: Signal[int]; hostile: bool): proc() =
  let label = "fallback cleanup ran to its end: " & $hostile
  var disposeRoot: proc()
  createRoot proc(d: proc()) =
    disposeRoot = d
    errorBoundary(r, parent,
      proc(): MockNode =
        createEffect proc() =
          if bad.val > 0: raise newException(ValueError, "body error " & $bad.val)
        r.createElement("p"),
      proc(err: ref CatchableError): MockNode =
        if err.msg == "body error 1":
          onCleanup proc() =
            # Released on the recovery: makes the body fail again, so a
            # nested failure calls and clears disposeFallback under the call.
            if hostile: bad.val = 2
            trace.add label
        r.createElement("em"))
  disposeRoot

proc caseErrorBoundary(hostile: bool) =
  let r = MockRenderer()
  let parent = r.createElement("div")
  let bad = createSignal(0)
  let disposeRoot = boundaryWithWritingFallback(r, parent, bad, hostile)
  bad.val = 1                        # the fallback shows
  bad.val = 0                        # the body recovers: the fallback goes
  disposeRoot()
  doAssert trace.len == 1, $trace

# ----------------------------------------------------------------- viewmodel

type ReenteredVm = ref object of ViewModel

proc viewModelDisposingItself(hostile: bool): ReenteredVm =
  let label = "ViewModel cleanup ran to its end: " & $hostile
  withViewModel(proc(disposeRoot: proc()): ReenteredVm =
    let vm = ReenteredVm()
    onCleanup proc() =
      if hostile: vm.dispose()       # clears vm.disposeProc under the call
      trace.add label
    vm)

proc caseViewModel(hostile: bool) =
  let vm = viewModelDisposingItself(hostile)
  vm.dispose()
  doAssert vm.isDisposed
  doAssert trace.len == 1, $trace

# ------------------------------------------------------- mock_dom / terminal

proc clearingListener(r: MockRenderer; node: MockNode; hostile: bool) =
  let label = "listener ran to its end: " & $hostile
  r.addEventListener(node, "click", proc() =
    if hostile: r.clearEventListeners(node)   # frees the list it runs from
    trace.add label)

proc caseMockDomClear(hostile: bool) =
  let r = MockRenderer()
  let node = r.createElement("button")
  clearingListener(r, node, hostile)
  node.fireEvent("click")
  doAssert trace.len == 1, $trace

proc rehashingListener(r: MockRenderer; node: MockNode; hostile: bool) =
  let label = "listener ran to its end: " & $hostile
  r.addEventListener(node, "click", proc() =
    if hostile:
      # New event names grow the listener table: it rehashes and moves the
      # list the dispatch loop is walking.
      for i in 0 ..< 64:
        r.addEventListener(node, "event" & $i, proc() = discard)
    trace.add label)

proc caseMockDomRehash(hostile: bool) =
  let r = MockRenderer()
  let node = r.createElement("button")
  rehashingListener(r, node, hostile)
  node.fireEvent("click")
  doAssert trace.len == 1, $trace

proc rehashingTerminalListener(r: TerminalRenderer; node: TerminalNode;
                               hostile: bool) =
  let label = "terminal listener ran to its end: " & $hostile
  r.addEventListener(node, "click", proc() =
    if hostile:
      for i in 0 ..< 64:
        r.addEventListener(node, "event" & $i, proc() = discard)
    trace.add label)

proc caseTerminalRehash(hostile: bool) =
  let r = TerminalRenderer()
  let node = r.createElement("button")
  rehashingTerminalListener(r, node, hostile)
  terminal.fireEvent(node, "click")
  doAssert trace.len == 1, $trace

# ---------------------------------------------------------------------- main

const caseNames = ["checkpoints", "scheduler", "diagnostics", "errorbox",
  "foreach", "outlet", "show", "errorboundary", "viewmodel", "mockdom-clear", "mockdom-rehash",
  "terminal-rehash"]

proc runCase(name: string; hostile: bool) =
  case name
  of "checkpoints": caseCheckpoints(hostile)
  of "scheduler": caseScheduler(hostile)
  of "diagnostics": caseDiagnostics(hostile)
  of "errorbox": caseErrorBox(hostile)
  of "foreach": caseForEach(hostile)
  of "outlet": caseOutlet(hostile)
  of "show": caseShow(hostile)
  of "errorboundary": caseErrorBoundary(hostile)
  of "viewmodel": caseViewModel(hostile)
  of "mockdom-clear": caseMockDomClear(hostile)
  of "mockdom-rehash": caseMockDomRehash(hostile)
  of "terminal-rehash": caseTerminalRehash(hostile)
  else: doAssert false, "unknown case: " & name

let only = if paramCount() > 0: paramStr(1) else: ""
let hostile = not (paramCount() > 1 and paramStr(2) == "control")
for name in caseNames:
  if only.len == 0 or only == name:
    trace.setLen(0)
    runCase(name, hostile)
    echo name, (if hostile: "" else: " (control)"), ": ", trace
doAssert only.len == 0 or only in caseNames, "unknown case: " & only
