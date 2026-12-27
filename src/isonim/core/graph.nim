## isonim/core/graph.nim
##
## Dependency tracking and topological update propagation.
## Manages the reactive graph edges between signals and computations.
## Also defines the Owner tree for cleanup and disposal, and the error
## handler an owner can carry.
##
## These are the core's internal building blocks, exported for the other
## core modules, the DSL and the renderers. Application code uses the
## public API built on them (`signals`, `computation`, `owner`, `batch`).
##
## Port of SolidJS signal.ts dependency graph traversal.

import types
when defined(isonimRecordable): import checkpoint_registry
import platform

type ContextTable* = HashMapRef[int, RootRef]
  ## The context values set on an owner, keyed by context id. Nil until the
  ## first value (or error handler) is set, so an owner without one pays
  ## no allocation.

when isonimDiagnostics:
  type DiagLifetime* = ref object
    ## Development builds only: the life of one ViewModel, shared by the
    ## nodes and signals created under its root.
    ended*: bool
      ## True once the ViewModel has been disposed.

type
  SignalStateBase* = ref object of RootObj
    ## Type-erased base for signals in the dependency graph.
    ## Allows computations to track dependencies without knowing T.
    when defined(isonimRecordable):
      checkpointLease*: SignalLease
        ## The signal's registration with the checkpoint registry (only in
        ## builds with `-d:isonimRecordable`).
    observers*: seq[ComputationBase]
      ## The computations that read this signal in their last run.
    observerSlots*: seq[int]
      ## For each observer, the index of this signal in its `sources`, so
      ## that an edge is removed in constant time.
    memoComputation*: ComputationBase
      ## For a memo's signal: the computation that produces its value, so a
      ## reader can bring it up to date before reading (pull). Nil for a
      ## plain signal.
    when isonimDiagnostics:
      diagLifetime*: DiagLifetime
        ## Development builds only: the lifetime of the ViewModel the
        ## signal was created under, or nil.
      diagMark*: int
        ## Development builds only: the count of `clearDiagnostics` calls,
        ## plus one, when a write after its ViewModel's disposal was last
        ## recorded; 0 if never.

  OwnerBase* = ref object of RootObj
    ## Base of the disposal tree. Owner tracks child computations and cleanup callbacks.
    when defined(isonimRecordable):
      checkpointSignals*: seq[SignalRegistration]
        ## The checkpoint registrations of the signals created under this
        ## owner (only with `-d:isonimRecordable`), deactivated when it is
        ## cleaned. Metadata only: the owner tree must never keep a signal alive.
    owned*: seq[OwnerBase]
      ## Children disposed with this node: the computations created under
      ## it, and the roots `owner.createRoot` made under it.
    cleanups*: seq[proc()]            ## Cleanup callbacks
    owner*: OwnerBase                 ## Parent owner
    contextTable*: ContextTable       ## Context values keyed by ContextId
    when isonimDiagnostics:
      diagLifetime*: DiagLifetime
        ## Development builds only: the lifetime of the ViewModel this node
        ## belongs to, inherited from its owner, or nil.
    ownerSlot*: int
      ## For a root registered in its owner's `owned`: its index there, so
      ## that disposing it by hand takes it out of that list in constant
      ## time (`unlinkRoot`). Stale once the root is out of the list
      ## (detached, released, or disposed with its owner), which
      ## `unlinkRoot` detects by identity. Only roots read it: on a
      ## computation it is written when the computation moves into a
      ## released root's place, and never read.

  ComputationBase* = ref object of OwnerBase
    ## Type-erased base for computations.
    ## Used by signals to reference their observers.
    sources*: seq[SignalStateBase]
      ## The signals and memos read by the last run, in read order.
    sourceSlots*: seq[int]
      ## For each source, the index of this computation in its `observers`.
    state*: ComputationState
      ## Clean, pending (a memo it reads may have changed) or stale (it
      ## must re-run).
    pure*: bool
      ## True for memos and `createComputed` (queued and run before
      ## effects), false for effects.
    fn*: proc()                       ## The computation function (type-erased)
      ## nil once the computation is disposed (`cleanNode` with `dispose`),
      ## and only then: the core never runs it again, and the loading and
      ## error boundaries read nil as disposed. A run that must not be
      ## re-run from inside itself marks itself running instead
      ## (`computation.markRunning`).
    memoSignal*: SignalStateBase      ## When non-nil, this computation acts as a memo
    errored*: bool
      ## Its last run ended in an error that went to a handler (or was
      ## reported as unhandled). The next run that succeeds tells the
      ## handlers above it that it recovered (see `computation.handleError`).
    runMark*: int8
      ## 0 unless the code running as `fn` marked its run running
      ## (`computation.markRunning`): then 1, and 2 once a write reached the
      ## computation during the run and a re-run is wanted. While it is not
      ## 0, `computation.updateComputation` neither cleans nor runs it.
    when isonimDiagnostics:
      diagCompute*: bool
        ## Development builds only: true while the node is a split effect
        ## running its compute half.
      diagWriteMark*: int
        ## Development builds only: when a write in its run was last
        ## recorded (see `SignalStateBase.diagMark`).
      diagOwnMark*: int
        ## Development builds only: when a write to its own source was last
        ## recorded.
      diagVisit*: int
        ## Development builds only: the last walk over the graph that
        ## visited it.

  ErrorHandler* = proc(err: ref CatchableError)
    ## Receives an error raised by a computation (or one of its cleanups)
    ## under the owner the handler is registered on. Only a
    ## `CatchableError` is ever passed; a `Defect` is not routed.

  ErrorBox* = ref object of RootObj
    ## The error handling registered on an owner, kept in its context table
    ## under `errorHandlerKey`, so owners without a handler pay nothing.
    handler*: proc(err: ref CatchableError; source: ComputationBase)
      ## Never nil. Called with the error and the computation it came from;
      ## with `err` nil, `source`, whose last run had failed, has just run
      ## successfully (an error boundary shows its content again).

const errorHandlerKey* = 0
  ## Context ids start at 1 (`context.createContext`), so 0 is free.

proc setErrorBox*(node: OwnerBase; box: ErrorBox) =
  ## Registers `box` on `node`, replacing an earlier one.
  if node.contextTable.isNil:
    node.contextTable = newHashMapRef[int, RootRef]()
  node.contextTable[errorHandlerKey] = box

proc errorBox*(handler: ErrorHandler): ErrorBox =
  ## A box that passes errors to `handler` and ignores recoveries. A wait
  ## (`NotReadyError`) is not an error: it goes on to the handlers above,
  ## so a loading boundary there sees it.
  ErrorBox(handler: proc(err: ref CatchableError; source: ComputationBase) =
    if err != nil:
      if err of NotReadyError: raise err
      handler(err))

# Thread-local tracking context
var Listener* {.threadvar.}: ComputationBase
  ## The currently executing computation (for dependency tracking).
  ## When non-nil, signal reads register as dependencies.

var Owner* {.threadvar.}: OwnerBase
  ## Current owner context. Computations created become children of this owner.

var ExecCount* {.threadvar.}: int
  ## Monotonically increasing execution counter for update cycle detection.
  ## Incremented once per flush.

proc trackRead*(signal: SignalStateBase) =
  ## Called when a signal is read. If Listener is set,
  ## registers bidirectional dependency.
  if Listener != nil:
    let sSlot = signal.observers.len
    let cSlot = Listener.sources.len
    signal.observers.add(Listener)
    signal.observerSlots.add(cSlot)
    Listener.sources.add(signal)
    Listener.sourceSlots.add(sSlot)

proc removeSourceObserver(source: SignalStateBase; obsSlot: int) =
  ## Remove observer at obsSlot from source using swap-and-pop for O(1).
  let lastIdx = source.observers.len - 1
  if obsSlot != lastIdx:
    # Move last observer into the slot being removed
    let movedObs = source.observers[lastIdx]
    let movedCSlot = source.observerSlots[lastIdx]
    source.observers[obsSlot] = movedObs
    source.observerSlots[obsSlot] = movedCSlot
    # Update the moved observer's sourceSlots to reflect its new position
    if movedCSlot < movedObs.sourceSlots.len:
      movedObs.sourceSlots[movedCSlot] = obsSlot
  source.observers.setLen(lastIdx)
  source.observerSlots.setLen(lastIdx)

proc isComputationNode*(node: OwnerBase): bool {.inline.} =
  ## True when `node` is a computation (not a bare root owner).
  ##
  ## A browser hot reload retains these owners but re-evaluates Nim's
  ## generated RTTI declarations, so on JS `of` no longer identifies a
  ## retained computation. The stable computation fields identify our own
  ## graph nodes instead; native targets use Nim's normal runtime type check.
  when defined(js):
    {.emit: [result, " = ", node, " != null && Object.prototype.hasOwnProperty.call(", node,
      ", 'sources') && Object.prototype.hasOwnProperty.call(", node,
      ", 'sourceSlots');"].}
  else:
    result = node != nil and node of ComputationBase

proc asComputation*(node: OwnerBase): ComputationBase {.inline.} =
  ## Converts a node `isComputationNode` accepted. Unchecked on JS, for the
  ## same hot-reload reason.
  when defined(js):
    {.emit: [result, " = ", node, ";"].}
  else:
    result = ComputationBase(node)

template dropLastOwned(p: OwnerBase; last: int) =
  ## Shrinks `p.owned` to its first `last` children. On JS, only the
  ## shrinking half of the generic `setLen`, which would also carry the code
  ## that grows a seq.
  when defined(js):
    {.emit: [p, ".owned.length = ", last, ";"].}
  else:
    p.owned.setLen(last)

proc cleanNode*(node: OwnerBase; dispose: bool = false) =
  ## Removes a node from the reactive graph.
  ## For computations: unlinks from sources' observer lists.
  ## For all owners: runs cleanup callbacks and recursively cleans owned nodes.
  ## With `dispose`, a computation is also made inert (it never runs again).
  ##
  ## The unwind order: the owned children first, from the last one (each
  ## exactly once), then this node's own cleanups in registration order.
  ## Every child and every cleanup runs even when one of them raises; the
  ## first exception is raised once all have run.
  ##
  ## Re-entrant: a cleanup (this node's, or a child's) may dispose this node
  ## or one of its owners while it is being cleaned. The nested call
  ## finishes what is left, in the same order, and the node still ends once.
  ##
  ## Guaranteed: cleanups registered on this node during the walk (by a
  ## cleanup, or by a child being cleaned) run before it returns, once each,
  ## after the ones registered before them. Code that must observe the end
  ## of a clean, such as whether it disposed the node, relies on this.
  if isComputationNode(node):
    let comp = asComputation(node)
    for i in 0 ..< comp.sources.len:
      let source = comp.sources[i]
      let obsSlot = comp.sourceSlots[i]
      removeSourceObserver(source, obsSlot)
    comp.sources.setLen(0)
    comp.sourceSlots.setLen(0)
    if dispose:
      # A replaced child may already be in the scheduler's captured queue.
      # Unlinking its dependencies alone leaves it stale and able to resurrect
      # subscriptions after the parent has discarded its ownership. Current
      # computations remain callable when cleaning before their own rerun.
      comp.state = csClean
      comp.fn = nil

  # An exceptional cleanup must not strand later child scopes or callbacks.
  # Drain every established resource once, then propagate the first failure.
  # Children first, from the end of the list (the last created first,
  # until a root released by hand moves the last child into its place),
  # then this node's own cleanups: disposal unwinds.
  #
  # A cleanup may dispose this node, or an owner of it, while it is being
  # cleaned (an effect's cleanup that disposes its own root), so this call
  # can be entered again for a node it is walking. Each child therefore
  # leaves the list only once it is clean: a nested call reaches the child
  # in progress and the ones after it, and finishes them before running this
  # node's cleanups, which keeps the order. A child's cleanup may also
  # release a sibling root by hand (`unlinkRoot`), which moves the last
  # child into the released one's place: the walk takes whatever is last,
  # so every child is still visited, at worst twice, and cleaning a cleaned
  # node does nothing. `child` is assigned in the loop, so it is a counted
  # reference and not a cursor: a nested call may drop the child from the
  # list while it is still being cleaned here.
  var firstCleanupError: ref Exception
  var child: OwnerBase
  while node.owned.len > 0:
    child = node.owned[node.owned.len - 1]
    try:
      cleanNode(child, dispose = true)
    except Exception:
      if firstCleanupError == nil: firstCleanupError = getCurrentException()
    let last = node.owned.len - 1
    if last >= 0 and node.owned[last] == child:
      dropLastOwned(node, last)
  when defined(isonimRecordable):
    for entry in node.checkpointSignals: entry.active = false
    node.checkpointSignals.setLen(0)

  # Each cleanup is moved out of its slot before it runs, so a nested call
  # skips it and runs only the ones after it, in order, and the closure
  # stays alive while it runs (the nested call empties the list).
  var i = 0
  while i < node.cleanups.len:
    let cleanup = move(node.cleanups[i])
    inc i
    if not cleanup.isNil:
      try:
        cleanup()
      except Exception:
        if firstCleanupError == nil: firstCleanupError = getCurrentException()
  node.cleanups.setLen(0)
  if firstCleanupError != nil:
    raise firstCleanupError

proc unlinkRoot*(root: OwnerBase) =
  ## Takes `root` out of its owner's children, by moving the last child
  ## into its place, so that its owner no longer disposes it. Does nothing
  ## for a root that is not one of them (detached, made with no current
  ## owner, already taken out, or already disposed with its owner): a root
  ## is never added to a list again once out of it, so the identity test
  ## below is the whole check, and the slot is never reset.
  let p = root.owner
  if p != nil:
    let i = root.ownerSlot
    let last = p.owned.len - 1
    if i <= last and p.owned[i] == root:
      let moved = p.owned[last]
      moved.ownerSlot = i
      p.owned[i] = moved
      dropLastOwned(p, last)

# The wait the error handlers pass on (see `errorBox`). Declared at the end
# of `types`, so that adding it left the generated names of the core's
# other symbols unchanged; exported here, with the error handling.
export types.NotReadyError, types.isonimDiagnostics
