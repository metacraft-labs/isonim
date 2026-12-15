## isonim/dsl/components.nim
##
## Built-in control-flow components: For, Index, Show, ErrorBoundary.
## Generic over renderer and node types -- works with any RendererBackend.
##
## Port of SolidJS rendering control flow components.

import std/tables
import ../core/[signals, computation, owner, platform, graph, types]
from ../core/loading import placeIn
import ../core/reconcile
import ../core/keyed {.all.}
import ./stable_ids

proc forEachKeyed*[T, R, N](
    renderer: R;
    parent: N;
    each: proc(): seq[T];
    body: proc(item: proc(): T, index: proc(): int): N) =
  ## Keyed list rendering using item identity (== comparison) for keys.
  ## Watches `each()` and reconciles the child nodes when the list changes.
  ## `body` renders a single item; receives accessor for item and index.
  ##
  ## An item that changes is a different item here: its row is built
  ## again. For items that change while they stay the same row (a record
  ## with an id), use the overload that takes a `key`. A change hashes every
  ## current item unless the old or the new list is empty.

  var currentNodes: NativeSeq[N] = newNativeSeq[N]()
  var currentItems: seq[T] = @[]
  var itemSignals: seq[Signal[T]] = @[]
  var indexSignals: seq[Signal[int]] = @[]
  var itemDisposers: seq[proc()] = @[]
  let listOwner = getOwner()
  when stableIdsEnabled:
    let listStableScope = captureStableScope()

  # Row lifetimes follow reconciliation, not the tracking effect's reruns.
  # Each row has its own root under the list's owner; retained rows keep
  # subscriptions and removed rows release them. The rows still shown are
  # disposed with the list's owner.

  createRenderEffect proc() =
    let newItems = each()
    # No identity table when nothing can be kept: an emptied list, or a
    # first one, hashes no item.
    let canKeep = newItems.len > 0 and currentItems.len > 0
    var oldItemMap = initTable[T, int]()
    if canKeep:
      for i, item in currentItems:
        oldItemMap[item] = i

    var newNodes: NativeSeq[N] = newNativeSeq[N]()
    var newItemSignals: seq[Signal[T]] = @[]
    var newIndexSignals: seq[Signal[int]] = @[]
    var newDisposers: seq[proc()] = @[]
    var retained = newSeq[bool](currentItems.len)
    var created: seq[proc()] = @[]
    var reconciled = false
    try:
      for i, item in newItems:
        if canKeep and item in oldItemMap:
          let oldIdx = oldItemMap[item]
          newNodes.add(currentNodes[oldIdx])
          newItemSignals.add(itemSignals[oldIdx])
          newIndexSignals.add(indexSignals[oldIdx])
          newDisposers.add(itemDisposers[oldIdx])
          retained[oldIdx] = true
          `val=`(indexSignals[oldIdx], i)
          oldItemMap.del(item)
        else:
          var node: N
          var itemSig: Signal[T]
          var idxSig: Signal[int]
          var itemDispose: proc()
          runWithOwner(listOwner, proc() =
            createRoot proc(dispose: proc()) =
              itemDispose = dispose
              created.add(dispose)
              itemSig = createSignal(item)
              idxSig = createSignal(i)
              proc accessor[V](signal: Signal[V]): proc(): V =
                # Accessors escape the render callback; capture each signal
                # in its own invocation rather than a shared loop variable.
                result = proc(): V = signal.val
              when stableIdsEnabled:
                withStableScope(listStableScope):
                  withStableKey($item):
                    node = body(accessor(itemSig), accessor(idxSig))
              else:
                node = body(accessor(itemSig), accessor(idxSig))
          )
          newNodes.add(node)
          newItemSignals.add(itemSig)
          newIndexSignals.add(idxSig)
          newDisposers.add(itemDispose)

      reconcileArrays(renderer, parent, currentNodes, newNodes)
      reconciled = true
    finally:
      # A constructor can fail after earlier rows were built in this pass.
      # None of those new roots may escape without a reconciliation owner.
      if not reconciled:
        for dispose in created: dispose()
    for i, dispose in itemDisposers:
      if not retained[i]: dispose()
    currentItems = newItems
    itemSignals = newItemSignals
    indexSignals = newIndexSignals
    itemDisposers = newDisposers

proc forEachKeyed*[T, K, R, N](
    renderer: R;
    parent: N;
    each: proc(): seq[T];
    key: proc(item: T): K;
    body: proc(item: proc(): T, index: proc(): int): N;
    equals: EqualityFn[T] = nil) =
  ## Keyed list rendering with rows keyed by `key(item)`. Not yet a stable
  ## API.
  ##
  ## Watches `each()`. An item whose key is the key of a shown row keeps
  ## that row and its node: `body` is not called again, and the row's `item`
  ## and `index` accessors are updated in place, so only the bindings that
  ## read a field that changed run again (by `equals` when given, else
  ## `==`). An item with a new key gets a row from `body`, built once,
  ## untracked, under a root owned by the owner current at this call; a row
  ## whose key is gone is disposed once and its node removed. The parent's
  ## children follow the list's order, and only the nodes that are out of
  ## order move (`reconcileArrays`).
  ##
  ## One change is one batch: every binding runs once per change. Every key
  ## is computed before anything changes; if `each`, `key` or `body` raises,
  ## or a value read in `each` is not ready yet, the rows and nodes stay as
  ## they are and the error or the wait goes to the nearest handler or
  ## loading boundary.
  ##
  ## Duplicate keys are allowed: every item gets a row, and the rows of a
  ## repeated key are reused for items with that key; which goes to which is
  ## not specified, so rows with state of their own should have unique keys
  ## (see `mapKeyed` in `isonim/core/keyed`, which shares this
  ## reconciliation and documents it in full).
  ##
  ## The first rows are built synchronously, so hydration adopts their nodes
  ## as for the overload without a key. With stable ids enabled, a row's ids
  ## are scoped by `$key`, so `K` then needs `$`.
  ##
  ## Emptying the list removes the rows in one renderer call when they are
  ## all of `parent`'s children (see `reconcileArrays`).
  var currentNodes: NativeSeq[N] = newNativeSeq[N]()
  let rows = newKeyedRows[T, K, N](key, equals)
  when stableIdsEnabled:
    let listStableScope = captureStableScope()
  let build: RowBuilder[T, K, N] =
    proc(k: K; item: proc(): T; index: proc(): int): N =
      when stableIdsEnabled:
        var node: N
        withStableScope(listStableScope):
          withStableKey($k):
            node = body(item, index)
        node
      else:
        body(item, index)
  let apply = proc(changed: bool) =
    if not changed: return
    # By index: see the note in `reconcileArrays` on iterating a NativeSeq
    # from a generic instantiated by another one.
    var newNodes: NativeSeq[N] = newNativeSeq[N]()
    for i in 0 ..< rows.rowCount:
      newNodes.add(rows.rowValue(i))
    reconcileArrays(renderer, parent, currentNodes, newNodes)

  createRenderEffect proc() =
    rows.update(each(), build, apply)

proc indexEach*[T, R, N](
    renderer: R;
    parent: N;
    each: proc(): seq[T];
    body: proc(item: proc(): T, index: int): N) =
  ## Index-keyed list rendering. Uses position-based identity.
  ## Keeps stable node refs; updates signal value in-place when item at an
  ## index changes. Body-created effects are NOT owned by the tracking
  ## effect so they survive list updates.

  var currentNodes: NativeSeq[N] = newNativeSeq[N]()
  var itemSignals: seq[Signal[T]] = @[]
  let savedOwner = getOwner()
  when stableIdsEnabled:
    let listStableScope = captureStableScope()

  createRenderEffect proc() =
    let newItems = each()
    let oldLen = currentNodes.len
    let newLen = newItems.len

    if newLen > oldLen:
      # Add new nodes -- create body in the parent owner scope so
      # its effects survive re-runs of this tracking effect
      for i in oldLen ..< newLen:
        let itemSig = createSignal(newItems[i])
        let idx = i
        # Use a proc to force separate closure capture per iteration
        proc makeAccessor(sig: Signal[T]): proc(): T =
          result = proc(): T = sig.val
        var node: N
        runWithOwner(savedOwner, proc() =
          when stableIdsEnabled:
            withStableScope(listStableScope):
              withStableKey($idx):
                node = body(makeAccessor(itemSig), idx)
          else:
            node = body(makeAccessor(itemSig), idx)
        )
        itemSignals.add(itemSig)
        currentNodes.add(node)
        renderer.appendChild(parent, node)

    if newLen < oldLen:
      # Remove excess nodes
      for i in countdown(oldLen - 1, newLen):
        renderer.removeChild(parent, currentNodes[i])
      currentNodes.setLen(newLen)
      itemSignals.setLen(newLen)

    # Update existing item signals -- these fire the body effects. The
    # write is a call, `` `val=`(s, v) ``, not `s.val = v`: the assignment
    # form is resolved where this generic is instantiated, in the caller's
    # module, so it would not compile unless the caller imported
    # `isonim/core/signals` too ("'val(...)' cannot be assigned to"). A call
    # binds the setter here, where `signals` is imported.
    let updateLen = min(oldLen, newLen)
    for i in 0 ..< updateLen:
      `val=`(itemSignals[i], newItems[i])

proc show*[R, N](
    renderer: R;
    parent: N;
    condition: proc(): bool;
    body: proc(): N;
    fallback: proc(): N = nil) =
  ## Conditional rendering. Renders `body` when condition is true,
  ## `fallback` (if provided) when false.

  when stableIdsEnabled:
    let renderStableScope = captureStableScope()
  var currentNode: N
  var hasNode = false
  var currentState = false
  var disposeBranch: proc()
  let branchOwner = getOwner()
  # The condition can rerun without changing branches. Its computation must
  # not own the retained branch's effects: rerunning a computation disposes
  # its children before the unchanged-state guard runs. Give the branch its
  # own root under Show's owner, released on replacement or with that owner.

  createRenderEffect proc() =
    let newState = condition()
    if newState == currentState and hasNode:
      return

    # Remove current node if any
    if hasNode:
      disposeBranch()
      disposeBranch = nil
      renderer.removeChild(parent, currentNode)
      hasNode = false

    currentState = newState

    let renderBranch = if newState: body else: fallback
    if not renderBranch.isNil:
      # A branch whose render raises is disposed before the exception goes
      # on. `finally` with a flag, not `except`: the cleanup runs for every
      # exception (a Defect, and on JS one that is not a Nim exception) and
      # none of them is caught, so each leaves as the same object. A bare
      # `except:` would not do: Nim compiles one that catches a Defect into
      # a report of an unhandled Defect and a process exit (on JS, a rethrow
      # before the cleanup), and `except Exception` misses JS exceptions.
      var rendered = false
      try:
        runWithOwner(branchOwner, proc() =
          createRoot proc(dispose: proc()) =
            disposeBranch = dispose
            when stableIdsEnabled:
              withStableScope(renderStableScope): currentNode = renderBranch()
            else:
              currentNode = renderBranch()
        )
        rendered = true
      finally:
        if not rendered and not disposeBranch.isNil:
          disposeBranch()
          disposeBranch = nil
      hasNode = true
      renderer.appendChild(parent, currentNode)

proc errorBoundary*[R, N](
    renderer: R;
    parent: N;
    body: proc(): N;
    fallback: proc(err: ref CatchableError): N) =
  ## Error boundary. Renders `body`; if it throws, or a computation created
  ## under it fails -- in its first run or in any later re-run -- shows
  ## `fallback` with the error instead. The body's content stays alive while
  ## the fallback is shown, and comes back once every computation under it
  ## that failed has run again successfully (for example when the memo they
  ## read produces a new value) or has been disposed. A later failure shows
  ## a new fallback; the same error reported by several computations (the
  ## readers of one failing memo) shows it once. An error raised by
  ## `fallback` goes to the boundary's own owner (an outer boundary).
  ##
  ## When `body` itself raises there is no content to come back to: the
  ## fallback stays until the boundary is disposed.
  ##
  ## The content and the fallback take the boundary's place in `parent`
  ## through the renderer's placement step, `placeIn(renderer, parent)`,
  ## the same step the loading boundary (`isonim/core/loading`) is given.
  ## The generic one inserts the new node before the shown one and removes
  ## that one. A renderer on which a node taken out of the tree does not
  ## survive (a native backend that drops it at the end of a frame)
  ## provides its own `placeIn` for its renderer type, and the boundary
  ## uses it: the content then waits where that renderer keeps it while
  ## the fallback shows.
  ##
  ## The boundary is an error handler for everything under `body`, so the
  ## nearest handler wins: an effect's error arm or an `onError` inside
  ## `body` takes an error before the boundary does, and only an error it
  ## does not take, or raises again, reaches the boundary. A failure does not
  ## stop the flush: the other computations still run. A service failure
  ## inside an async value is that value's `failed` state, not an error the
  ## boundary sees, unless the View reads the value with `read`, which
  ## raises it. A wait for a value (`NotReadyError`, from `read` while the
  ## value is loading) is not a failure: the boundary passes it on to a
  ## loading boundary above (`isonim/core/loading`). Nor is it a recovery:
  ## a computation that failed and then waits keeps the fallback shown
  ## until it runs without failing.
  ##
  ## Coming back needs a recovery: if the only failing computation is
  ## disposed and replaced by one that succeeds, the fallback stays until
  ## something under the boundary fails and recovers, or the boundary is
  ## disposed.
  ##
  ## Only ordinary errors (`CatchableError`) are caught. A `Defect`, and on
  ## the JS backend an exception that is not a Nim exception, never shows
  ## the fallback: it abandons the rest of the flush and reaches the code
  ## that wrote the signal, as the same object (see `owner.onError` for
  ## why, and for what a host that must survive one does).
  mixin placeIn
  when stableIdsEnabled:
    let renderStableScope = captureStableScope()
  let boundaryOwner = getOwner()
  var content: N
  var hasContent = false
  var showingContent = false
  var rendering = true
  var firstFailure, shownFailure: ref CatchableError
  var failing: seq[ComputationBase]
    # The computations under the body whose last run failed.
  var disposeBody, disposeFallback: proc()
  # The boundary's place among its siblings is kept by the renderer's
  # placement step, the one the loading boundary uses: the generic
  # `placeIn` for a renderer whose detached nodes survive, or the
  # renderer's own overload when they do not (it then keeps the content
  # somewhere a frame's end does not drop it). Made under the boundary's
  # owner, so a step that registers a cleanup ends with the boundary.
  let display = placeIn(renderer, parent)

  proc releaseFallback() =
    # Call, then clear. Not `let d = disposeFallback; disposeFallback = nil;
    # d()`: under ARC/ORC, Nim 2.2 infers that copy to be a cursor (no
    # reference of its own), so clearing the captured variable frees the
    # closure before the call, and disposal then runs on freed memory.
    if not disposeFallback.isNil:
      disposeFallback()
      disposeFallback = nil

  proc showFallback(err: ref CatchableError) =
    if not showingContent and err == shownFailure: return
    shownFailure = err
    releaseFallback()
    var node: N
    # Outside the body's root, so that a failure of the fallback itself goes
    # to the handlers above this boundary, not to this one.
    runWithOwner(boundaryOwner, proc() =
      createRoot proc(dispose: proc()) =
        disposeFallback = dispose
        when stableIdsEnabled:
          withStableScope(renderStableScope): node = fallback(err)
        else:
          node = fallback(err)
    )
    showingContent = false
    display(node)

  # Both roots (the body's and the fallback's) are children of the
  # boundary's owner, so they are disposed with it.

  var bodyFailure: ref CatchableError
  try:
    createRoot proc(dispose: proc()) =
      disposeBody = dispose
      setErrorBox(getOwner(), ErrorBox(
        handler: proc(err: ref CatchableError; source: ComputationBase) =
          # A wait for a value (`NotReadyError`) is not a failure and not
          # this boundary's: it goes on to a loading boundary above. It is
          # not a recovery either: a computation that failed and now waits
          # still counts as failing until it runs without failing.
          if err != nil and err of NotReadyError: raise err
          # A computation disposed while it was failing never recovers, so
          # it no longer counts; nor does `source` once it has recovered.
          var i = 0
          while i < failing.len:
            if failing[i].fn == nil or (err == nil and failing[i] == source):
              failing.del(i)
            else:
              inc i
          if err != nil:
            if source notin failing: failing.add source
            if rendering:
              # During the first render, the content is not shown yet.
              if firstFailure == nil: firstFailure = err
            else:
              showFallback(err)
          elif failing.len == 0 and not rendering and hasContent and
              not showingContent:
            releaseFallback()
            shownFailure = nil
            showingContent = true
            display(content)))
      content = body()
      hasContent = true
  except CatchableError as e:
    bodyFailure = e
  rendering = false
  if bodyFailure != nil:
    disposeBody()
    disposeBody = nil
    showFallback(bodyFailure)
  elif firstFailure != nil:
    let err = firstFailure
    firstFailure = nil
    showFallback(err)
  else:
    showingContent = true
    display(content)
