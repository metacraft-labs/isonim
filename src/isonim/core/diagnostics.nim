## isonim/core/diagnostics.nim
##
## Development diagnostics. In a development build the reactive core
## records four mistakes, each with a stable upper-case code, so that a test
## can assert a program is free of them and a tool can point at them:
##
## - `WRITE_IN_COMPUTE`: a signal written while a memo, or the `compute`
##   half of a split effect, was running. Those functions are meant to
##   derive a value; a write there starts a nested update from inside the
##   pull. Derive the value with a memo, or write from an effect or an event
##   handler. A write in an effect is how an effect acts and is not
##   reported, nor is one in `createComputed`, whose purpose is to write.
## - `EFFECT_WRITES_OWN_SOURCE`: an effect wrote a signal that it had read
##   earlier in the same run, directly or through a memo, so the write runs
##   the effect again. Read the value with `untrack` before writing, or
##   derive it with a memo.
## - `NO_OWNER`: an effect (any effect form, `onMount`, `createComputed`, a
##   split effect) or an `onCleanup` was created with no current owner, so
##   nothing will ever dispose the effect or run the cleanup. Create it
##   inside a root or under an owner. A memo with no owner is not reported.
## - `VIEWMODEL_WRITE_AFTER_DISPOSE`: a signal created while a ViewModel
##   made by `withViewModel` was being built, or later under it, was written
##   after that ViewModel was disposed. Stop the work that writes it when
##   the ViewModel ends (`track`, `own`, or a check of `isDisposed`). Writes
##   made while the ViewModel is being disposed, by its cleanups, are fine.
##
## A diagnostic is a warning: recording one never raises and never changes
## what the reactive core runs, in what order or how many times. Nothing is
## printed unless the build defines `-d:isonimDiagnosticsEcho` (standard
## error on C, `console.warn` on JS).
##
## *Development builds.* The diagnostics exist in builds that do not define
## `release` (`-d:danger` defines it too). `-d:isonimDiagnostics=false`
## turns them off in a debug build and `-d:isonimDiagnostics` turns them on
## in a release build. Without them, every check is compiled out, and this
## module is an empty record: `diagnostics()` is always empty, so code that
## reads it compiles in both kinds of build.
##
## *Counting.* Each code has a subject: the memo or effect that was running
## (`WRITE_IN_COMPUTE`, `EFFECT_WRITES_OWN_SOURCE`), the call that had no
## owner (`NO_OWNER`), or the signal written (`VIEWMODEL_WRITE_AFTER_DISPOSE`).
## A subject reports a code at most once until `clearDiagnostics()`, however
## many times it repeats the mistake: a memo that writes on each of ten runs
## is one record, two memos are two, and ten ownerless effects are ten. A
## test calls `clearDiagnostics()` before the program it checks and reads
## `diagnostics()` after it.
##
## The record is per thread, as the reactive core's state is. The models
## are Solid's stable development codes and Vue's warning handler. Not yet
## a stable API.

import types, graph

type
  DiagnosticCode* = enum
    ## The stable codes. A code's string never changes meaning; new codes
    ## are added at the end.
    dcWriteInCompute = "WRITE_IN_COMPUTE"
      ## A signal written while a memo or a split effect's compute ran.
    dcEffectWritesOwnSource = "EFFECT_WRITES_OWN_SOURCE"
      ## An effect wrote a signal it had read in the same run.
    dcNoOwner = "NO_OWNER"
      ## An effect or an `onCleanup` created with no owner.
    dcViewModelWriteAfterDispose = "VIEWMODEL_WRITE_AFTER_DISPOSE"
      ## A ViewModel's signal written after the ViewModel was disposed.

  Diagnostic* = object
    ## One record.
    code*: DiagnosticCode
      ## What happened; `$code` is the stable string.
    message*: string
      ## One sentence: what happened and the usual fix.
    where*: string
      ## The stack trace at the offending call, or "" in a build without
      ## stack traces.
    ordinal*: int
      ## 1 for the first record of the thread, then one more for each.

const
  DiagnosticCapacity* = 256
    ## How many records are kept: the newest, once more were made.
  diagnosticsEnabled* = isonimDiagnostics
    ## True in a build that has the diagnostics.

when isonimDiagnostics:
  var records {.threadvar.}: seq[Diagnostic]
  var dropped {.threadvar.}: int
  var lastOrdinal {.threadvar.}: int
  var epochs {.threadvar.}: int
    # Calls of `clearDiagnostics`. The current epoch is one more, so a mark
    # of 0 (a new node) is never the current one.
  var walks {.threadvar.}: int
  var handlers {.threadvar.}: seq[tuple[id: int; fn: proc(d: Diagnostic)]]
  var nextHandlerId {.threadvar.}: int
  var inHandler {.threadvar.}: bool

  var runningComputation* {.threadvar.}: ComputationBase
    ## The innermost computation whose function is running on this thread,
    ## or nil (development builds only; set by the core around each run, and
    ## cleared while an error handler runs).

proc diagnostics*(): seq[Diagnostic] =
  ## The records of this thread, oldest first. At most
  ## `DiagnosticCapacity`; always empty without the diagnostics.
  when isonimDiagnostics:
    result = records

proc droppedDiagnostics*(): int =
  ## How many records the capacity dropped since the last clear.
  when isonimDiagnostics:
    result = dropped

proc clearDiagnostics*() =
  ## Empties the record and the dropped count, and starts a new count, so a
  ## subject that reported a code before may report it again.
  when isonimDiagnostics:
    records.setLen(0)
    dropped = 0
    inc epochs

proc onDiagnostic*(handler: proc(d: Diagnostic)): proc() =
  ## Calls `handler` with each new record, once it is in the record, and
  ## returns the procedure that removes it. The handler runs inside the
  ## offending call, before the write it reports marks anything or the node
  ## it reports is created, with no current owner and nothing tracked. It
  ## must not write signals or create effects: collect the record and act
  ## after the call returns. An ordinary error it raises is dropped. A
  ## diagnostic made while a handler runs is recorded, but no handler is
  ## called for it. Without the diagnostics the handler is never called.
  when isonimDiagnostics:
    inc nextHandlerId
    let id = nextHandlerId
    handlers.add((id: id, fn: handler))
    result = proc() =
      for i in 0 ..< handlers.len:
        if handlers[i].id == id:
          handlers.delete(i)
          break
  else:
    result = proc() = discard

when isonimDiagnostics:
  proc report(code: DiagnosticCode; message: string) =
    inc lastOrdinal
    var d = Diagnostic(code: code, message: message, ordinal: lastOrdinal)
    when compileOption("stacktrace"):
      d.where = getStackTrace()
    if records.len >= DiagnosticCapacity:
      records.delete(0)
      inc dropped
    records.add d
    when defined(isonimDiagnosticsEcho):
      let line = $code & ": " & message
      when defined(js):
        let text = cstring(line)
        {.emit: ["console.warn(", text, ");"].}
      else:
        try: stderr.writeLine(line)
        except IOError: discard
    if inHandler or handlers.len == 0: return
    inHandler = true
    let prevListener = Listener
    let prevOwner = Owner
    let prevRunning = runningComputation
    Listener = nil
    Owner = nil
    runningComputation = nil
    let current = handlers
    try:
      for h in current:
        try: h.fn(d)
        except CatchableError: discard
    finally:
      Listener = prevListener
      Owner = prevOwner
      runningComputation = prevRunning
      inHandler = false

  proc firstInEpoch(mark: var int): bool =
    # Whether the subject whose mark this is has not yet reported in this
    # epoch; marks it as reported. A field missing from an object built
    # before it existed (a JS hot reload) compares unequal, as a new one.
    let e = epochs + 1
    if mark == e: return false
    mark = e
    true

  proc present(life: DiagLifetime): bool {.inline.} =
    # Nil-safe on JS for a field missing from an object built before it
    # existed (a hot reload keeps live objects): `undefined` is absent too.
    when defined(js):
      {.emit: [result, " = (", life, " != null);"].}
    else:
      result = life != nil

  proc reaches(s: SignalStateBase; target: ComputationBase): bool =
    # Whether a write to `s` marks `target`: `target` reads `s`, or reads a
    # memo that depends on it, directly or through other memos. Each memo
    # is visited once per walk.
    inc walks
    let walk = walks
    var pending = @[s]
    while pending.len > 0:
      let sig = pending.pop()
      for obs in sig.observers:
        if obs == target: return true
        let m = obs.memoSignal
        if m != nil and obs.diagVisit != walk:
          obs.diagVisit = walk
          pending.add m

  proc diagnoseWrite*(s: SignalStateBase; accepted: bool) =
    ## Internal, development builds only: called by the core at every write
    ## of `s`, before it marks anything. `accepted` is false for a write the
    ## comparator stopped.
    if present(s.diagLifetime) and s.diagLifetime.ended and
        firstInEpoch(s.diagMark):
      report(dcViewModelWriteAfterDispose,
        "a ViewModel's signal was written after the ViewModel was disposed; " &
        "stop the work that writes it when the ViewModel ends")
    if not accepted: return
    let r = runningComputation
    if r == nil: return
    if (r.memoSignal != nil or r.diagCompute) and
        firstInEpoch(r.diagWriteMark):
      report(dcWriteInCompute,
        "a signal was written while a memo or a split effect's compute was " &
        "running; derive the value instead, or write it from an effect")
    if not r.pure and r.diagOwnMark != epochs + 1 and reaches(s, r):
      r.diagOwnMark = epochs + 1
      report(dcEffectWritesOwnSource,
        "an effect wrote a signal it read in the same run, so it runs " &
        "again; read it with untrack before writing, or derive it with a memo")

  proc runAsRunning*(comp: ComputationBase; fn: proc()) =
    ## Internal, development builds only: runs `fn` with `comp` as the
    ## running computation (a memo's first run).
    let prev = runningComputation
    runningComputation = comp
    try:
      fn()
    finally:
      runningComputation = prev

  proc diagnoseNoOwner*(what: string) =
    ## Internal, development builds only: `what` was created with no owner.
    report(dcNoOwner, what & " was created with no owner, so nothing will " &
      "ever dispose it; create it inside a root or under an owner")

  proc beginViewModelLifetime*(root: OwnerBase): DiagLifetime =
    ## Internal, development builds only: gives the root of a ViewModel a
    ## lifetime of its own, which what is created under it inherits.
    result = DiagLifetime()
    root.diagLifetime = result

  proc inheritLifetime*(node: OwnerBase | SignalStateBase;
                        owner: OwnerBase) {.inline.} =
    ## Internal, development builds only: `node` (a root, a computation or
    ## a signal), created under `owner`, belongs to the same ViewModel
    ## lifetime, if any.
    if owner != nil and present(owner.diagLifetime):
      node.diagLifetime = owner.diagLifetime
