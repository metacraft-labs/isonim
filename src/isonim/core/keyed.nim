## isonim/core/keyed.nim
##
## Keyed lists: a list that arrives as a new `seq[T]` each time (a service's
## answer, the pages of a list loaded so far) reconciled into rows by a key,
## `key(item)`, so that each row keeps its identity while its key stays in the
## list.
##
## A row is made once per key: its item and index are signals, and what the
## row was mapped to (a per-row ViewModel, a set of memos, a node) is kept.
## When the list changes, a row whose key is still there keeps all of that and
## has its item and index signals written in place, so only the readers of a
## field that changed run again; a new key gets a new row; a row whose key is
## gone is disposed. This is the model of Solid's `mapArray` and `<For>` with
## a key function.
##
## `mapKeyed` is the form for a ViewModel, with no renderer. The overload of
## `forEachKeyed` that takes a key (`isonim/dsl/components`) renders rows with
## the same reconciliation.
##
## Nothing else in the core imports this module, and its routines are generic,
## so an application that does not use keyed lists does not carry them.
##
## Not yet a stable API.

import std/tables
import types, graph, signals, computation, owner, batch

# Signal writes in this module's generic procs are spelled as calls,
# `` `val=`(s, v) ``, not as `s.val = v`. The assignment form is resolved
# where the outermost generic is instantiated, in the caller's module, so it
# would not compile unless the caller imported `isonim/core/signals` too
# ("'val(...)' cannot be assigned to"). A call binds the setter here, where
# `signals` is imported.

type
  KeyedRows[T, K, U] = ref object
    ## The rows of one keyed list, in the list's order. Shared by `mapKeyed`
    ## and the keyed `forEachKeyed` (through a private import), so both
    ## reconcile the same way.
    keys: seq[K]
    items: seq[Signal[T]]
    indexes: seq[Signal[int]]
    disposers: seq[proc()]
    values: seq[U]
    owner: OwnerBase
      # The owner current when the list was made: each row's root is its
      # child, so a row outlives re-runs of the computation that tracks the
      # list and ends with the list's owner.
    key: proc(item: T): K
    equals: EqualityFn[T]

  RowBuilder[T, K, U] = proc(key: K; item: proc(): T; index: proc(): int): U
    ## Builds a new row's value. Called untracked, under the row's own root.

proc newKeyedRows[T, K, U](key: proc(item: T): K;
                           equals: EqualityFn[T]): KeyedRows[T, K, U] =
  KeyedRows[T, K, U](owner: getOwner(), key: key, equals: equals)

proc rowCount[T, K, U](rows: KeyedRows[T, K, U]): int =
  ## The number of rows (for the keyed `forEachKeyed`, which reaches the row
  ## set through a private import, where its fields are not visible from a
  ## generic instantiated in another module).
  rows.values.len

proc rowValue[T, K, U](rows: KeyedRows[T, K, U]; i: int): U =
  ## The value of row `i`, in the list's order.
  rows.values[i]

proc accessor[V](signal: Signal[V]): proc(): V =
  # Each accessor captures its own signal: accessors escape the builder, so
  # they must not share a loop variable.
  result = proc(): V = signal.val

proc pair[K](oldKeys, newKeys: seq[K]; source: var seq[int]) =
  ## For each position of the new list, the old position whose row it keeps,
  ## or -1 for a new row. Equal keys are paired by position from the start and
  ## from the end first, so an update in place, an appended or prepended page
  ## and an emptied list hash nothing; only the range between the first and
  ## the last difference is hashed. Inside it, the rows of a key that occurs
  ## more than once are taken in their order, one per new item with that key.
  let oldLen = oldKeys.len
  let newLen = newKeys.len
  source = newSeq[int](newLen)
  var start = 0
  while start < oldLen and start < newLen and oldKeys[start] == newKeys[start]:
    source[start] = start
    inc start
  var oldEnd = oldLen - 1
  var newEnd = newLen - 1
  while oldEnd >= start and newEnd >= start and
      oldKeys[oldEnd] == newKeys[newEnd]:
    source[newEnd] = oldEnd
    dec oldEnd
    dec newEnd
  if newEnd < start:
    return
  if oldEnd < start:
    for j in start .. newEnd: source[j] = -1
    return
  # `first[k]` is the first old row of key `k` not yet taken (-1 when all
  # are), and `next` chains each old row to the next one of the same key.
  var first = initTable[K, int]()
  var next = newSeq[int](oldEnd - start + 1)
  for i in countdown(oldEnd, start):
    next[i - start] = first.getOrDefault(oldKeys[i], -1)
    first[oldKeys[i]] = i
  for j in start .. newEnd:
    let row = first.getOrDefault(newKeys[j], -1)
    source[j] = row
    if row >= 0:
      first[newKeys[j]] = next[row - start]

proc update[T, K, U](rows: KeyedRows[T, K, U]; newItems: seq[T];
                     build: RowBuilder[T, K, U];
                     apply: proc(changed: bool)) =
  ## Reconciles `rows` with `newItems`. `apply` runs inside the change's
  ## batch, after the rows are updated and before the gone rows are disposed;
  ## `changed` says whether the sequence of rows changed (a row inserted,
  ## removed or moved). If computing a key or building a row raises, nothing
  ## has changed and the roots built so far are disposed.
  let oldLen = rows.keys.len
  let newLen = newItems.len
  # Every key first: a key that raises leaves everything as it was.
  var newKeys = newSeq[K](newLen)
  for j in 0 ..< newLen:
    newKeys[j] = rows.key(newItems[j])
  var source: seq[int]
  pair(rows.keys, newKeys, source)

  var newItemSignals = newSeq[Signal[T]](newLen)
  var newIndexSignals = newSeq[Signal[int]](newLen)
  var newDisposers = newSeq[proc()](newLen)
  var newValues = newSeq[U](newLen)
  var kept = newSeq[bool](oldLen)
  var changed = newLen != oldLen

  # New rows, before any write: a builder that raises leaves the list as it
  # was, and none of the roots built in this pass may outlive it.
  var built: seq[proc()]
  var complete = false
  try:
    for j in 0 ..< newLen:
      let old = source[j]
      if old >= 0:
        kept[old] = true
        if old != j: changed = true
        newItemSignals[j] = rows.items[old]
        newIndexSignals[j] = rows.indexes[old]
        newDisposers[j] = rows.disposers[old]
        newValues[j] = rows.values[old]
        continue
      changed = true
      let itemSignal = createSignal(newItems[j], rows.equals)
      let indexSignal = createSignal(j)
      let rowKey = newKeys[j]
      var value: U
      var dispose: proc()
      runWithOwner(rows.owner, proc() =
        createRoot proc(d: proc()) =
          dispose = d
          built.add d
          value = build(rowKey, accessor(itemSignal), accessor(indexSignal)))
      newItemSignals[j] = itemSignal
      newIndexSignals[j] = indexSignal
      newDisposers[j] = dispose
      newValues[j] = value
    complete = true
  finally:
    if not complete:
      for dispose in built: dispose()

  let oldDisposers = rows.disposers
  # One batch: the kept rows' readers, and the list's, run once, after every
  # write of the change.
  batch proc() =
    for j in 0 ..< newLen:
      if source[j] >= 0:
        `val=`(newItemSignals[j], newItems[j])
        `val=`(newIndexSignals[j], j)
    rows.keys = newKeys
    rows.items = newItemSignals
    rows.indexes = newIndexSignals
    rows.disposers = newDisposers
    rows.values = newValues
    try:
      apply(changed)
    finally:
      for i in 0 ..< oldLen:
        if not kept[i]: oldDisposers[i]()

proc mapKeyed*[T, K, U](each: proc(): seq[T];
                        key: proc(item: T): K;
                        map: proc(item: proc(): T; index: proc(): int): U;
                        equals: EqualityFn[T] = nil): proc(): seq[U] =
  ## Maps the list `each` returns to one value per row, keyed by `key`, and
  ## returns an accessor (tracked) for the rows' values in the list's order.
  ## Not yet a stable API.
  ##
  ## `each` is tracked: when it returns a new list, the rows are reconciled
  ## with it.
  ##
  ## - An item whose key is the key of a row keeps that row: `map` is not
  ##   called again, and the row's `item` and `index` accessors are updated
  ##   in place (written; a row's readers run again only for a value that
  ##   changed, by `equals` when given, else `==`).
  ## - An item with a new key gets a new row: `map` runs once for it,
  ##   untracked, under a new root owned by the owner current when
  ##   `mapKeyed` was called, so what it creates lives as long as the row.
  ## - A row whose key is gone is disposed, once (its cleanups run).
  ## - The accessor reports a change only when the sequence of rows changes
  ##   (a row inserted, removed or moved); an update in place alone does not
  ##   make the list's readers run.
  ##
  ## One change is one batch: every reader runs once, after all its writes,
  ## and never sees the rows half reconciled. Every key is computed before
  ## anything changes, and if `each`, `key` or `map` raises, the rows and
  ## the accessor stay as they were and the error goes to the nearest error
  ## handler, as for any computation. The same holds for a read of a value
  ## that is not ready yet (a wait for a loading boundary): the rows stay
  ## shown, they are not emptied in between.
  ##
  ## Duplicate keys are allowed: every item gets a row, and the rows of a
  ## repeated key are kept for items with that key, as many as there were.
  ## Which of those rows goes to which of those items is not specified,
  ## except that equal keys at the start and the end of the old and new lists
  ## keep their rows by position; so a row with state of its own should have
  ## a unique key. They are not refused because a list loaded page by page
  ## meets them whenever a page boundary moves while it loads.
  ##
  ## Cost of a change: `key` runs once per new item; keys are compared by
  ## position from both ends first, and only the range between the first and
  ## the last difference is hashed, so appending or prepending a page,
  ## updating rows in place and emptying the list hash no current row.
  ##
  ## Every row is disposed with the owner `mapKeyed` was called under.
  let rows = newKeyedRows[T, K, U](key, equals)
  # Written only when the sequence of rows changed, hence no comparison.
  let list = createSignal(newSeq[U](), proc(a, b: seq[U]): bool = false)
  let build: RowBuilder[T, K, U] =
    proc(k: K; item: proc(): T; index: proc(): int): U = map(item, index)
  createComputed proc() =
    let items = each()
    rows.update(items, build, proc(changed: bool) =
      if changed: `val=`(list, rows.values))
  result = proc(): seq[U] = list.val
