## Keyed lists (`isonim/core/keyed.mapKeyed`, and the `forEachKeyed`
## overload that takes a key): a row is kept while its key is in the list,
## with its item and index updated in place; a reorder keeps every row and
## moves only the nodes out of order; an update in place runs only the
## bindings of what changed and not the list's readers; inserts build one row,
## removes dispose one; duplicate keys give every item a row and reuse rows;
## a change that raises changes nothing; one change is one batch; appending or
## emptying hashes no current key; an async value's list, loaded page after
## page by a stream, keeps the earlier pages' rows and is reconciled once per
## page; a read that waits goes to the loading boundary, and a new question
## (pending) and a failure leave the rows; rows end with their owner.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## `MockRenderer` is the shipped in-memory renderer; its operations are
## counted by the boundary meter (`isonim/core/boundary_meter`), and those
## counts (nodes created, moved, removed, text written) are the assertions a
## real DOM does not report. `Key` counts its `hash` calls, which is the
## assertion on the cost of a change. `PageStream` is a stream producer the
## test drives by hand (one emitter per subscription, the shape of
## `tests/test_async_fold.nim`'s `ManualStream`), because the point is the
## moment each page arrives; the stream protocol, the async value, the
## reconciliation, the signals, owners and effects are the real ones.

import std/[unittest, hashes]

import nim_everywhere
import isonim/core/[owner, signals, computation, keyed, loading]
import isonim/dsl/components
import isonim/services/[async_value, streams]
import isonim/testing/mock_dom

type
  Rec = object
    ## A record of a list answer: an id and data that changes.
    id: int
    label: string

  Key = object
    ## A key that counts how often it is hashed.
    id: int

  RowVM = ref object
    ## What a ViewModel maps a row to.
    id: int
    item: proc(): Rec
    index: proc(): int

var keyHashes = 0

proc hash*(k: Key): Hash =
  inc keyHashes
  hash(k.id)

proc rec(id: int; label = ""): Rec =
  Rec(id: id, label: if label.len > 0: label else: "r" & $id)

proc recs(ids: openArray[int]): seq[Rec] =
  for id in ids: result.add rec(id)

proc span(first, last: int): seq[int] =
  for i in first .. last: result.add i

proc idOf(r: Rec): int = r.id
proc keyOf(r: Rec): Key = Key(id: r.id)

proc idsOf(rows: seq[RowVM]): seq[int] =
  for row in rows: result.add row.id

proc counting(body: proc()): BoundaryMeter =
  ## The renderer operations `body` issues.
  resetMeter()
  meterEnabled = true
  try:
    body()
  finally:
    meterEnabled = false
  meter

type
  Fixture = ref object
    ## A `mapKeyed` list over a signal, with counts of what ran.
    list: Signal[seq[Rec]]
    rows: proc(): seq[RowVM]
    maps, cleanups, listRuns: int
    labelRuns: seq[int]          ## by id
    errors: seq[string]
    dispose: proc()

proc newFixture(initial: seq[Rec]; key: proc(r: Rec): int = idOf;
                failingId = -1): Fixture =
  let f = Fixture(list: createSignal(initial), labelRuns: newSeq[int](200))
  createRoot proc(d: proc()) =
    f.dispose = d
    onError proc(err: ref CatchableError) = f.errors.add err.msg
    f.rows = mapKeyed(proc(): seq[Rec] = f.list.val, key,
      proc(item: proc(): Rec; index: proc(): int): RowVM =
        inc f.maps
        let id = item().id
        if id == failingId: raise newException(ValueError, "cannot map " & $id)
        onCleanup(proc() = inc f.cleanups)
        createEffect proc() =
          discard item().label
          inc f.labelRuns[id]
        RowVM(id: id, item: item, index: index))
    createEffect proc() =
      discard f.rows()
      inc f.listRuns
  f

type
  PageStream = ref object
    ## Pages the test emits by hand, one emitter per subscription.
    emitters: seq[StreamEmitter[seq[Rec]]]

proc callOf(p: PageStream): proc(q: string): ServiceStream[seq[Rec]] =
  result = proc(q: string): ServiceStream[seq[Rec]] =
    newServiceStream[seq[Rec]](proc(e: StreamEmitter[seq[Rec]]) =
      p.emitters.add e)

type
  List = ref object
    ## A keyed `forEachKeyed` over a signal, with counts of what ran.
    r: MockRenderer
    parent: MockNode
    items: Signal[seq[Rec]]
    bodies, cleanups: int
    dispose: proc()

proc newList(initial: seq[Rec]): List =
  let l = List(r: MockRenderer(), items: createSignal(initial))
  createRoot proc(d: proc()) =
    l.dispose = d
    l.parent = l.r.createElement("ul")
    forEachKeyed(l.r, l.parent, proc(): seq[Rec] = l.items.val, keyOf,
      proc(item: proc(): Rec; index: proc(): int): MockNode =
        inc l.bodies
        onCleanup(proc() = inc l.cleanups)
        let li = l.r.createElement("li")
        createRenderEffect proc() =
          l.r.setTextContent(li, item().label)
        li)
  l

proc snapshot(l: List): seq[MockNode] = l.parent.children

suite "mapKeyed":
  test "a reorder keeps every row and builds none":
    let f = newFixture(recs([1, 2, 3, 4, 5]))
    let before = f.rows()
    f.list.val = recs([5, 4, 3, 2, 1])
    let after = f.rows()
    check f.maps == 5
    check f.cleanups == 0
    check after.idsOf == @[5, 4, 3, 2, 1]
    for i in 0 ..< 5:
      check after[i] == before[4 - i]
      check after[i].index() == i
    check f.listRuns == 2

  test "an update in place writes the row's item, and not the list":
    let f = newFixture(recs([1, 2, 3, 4, 5]))
    let before = f.rows()
    var changed = recs([1, 2, 3, 4, 5])
    changed[2].label = "changed"
    f.list.val = changed
    check f.rows() == before
    check before[2].item().label == "changed"
    check f.labelRuns[3] == 2
    for id in [1, 2, 4, 5]: check f.labelRuns[id] == 1
    check f.listRuns == 1          # the list's readers did not run
    check f.maps == 5
    # Writing an equal list runs nothing at all.
    f.list.val = changed
    check f.labelRuns[3] == 2
    check f.listRuns == 1

  test "inserts build one row each, removes dispose one each, moves keep theirs":
    let f = newFixture(recs([1, 2, 3, 4, 5]))
    let before = f.rows()
    f.list.val = recs([1, 6, 3, 5, 4])
    let after = f.rows()
    check after.idsOf == @[1, 6, 3, 5, 4]
    check f.maps == 6
    check f.cleanups == 1          # row 2
    check after[0] == before[0]
    check after[2] == before[2]
    check after[3] == before[4]
    check after[4] == before[3]
    check after[4].index() == 4
    check after[1].index() == 1

  test "duplicate keys give every item a row and reuse rows":
    let f = newFixture(@[rec(1, "a"), rec(1, "b"), rec(2)])
    check f.rows().len == 3
    check f.maps == 3
    var labels: seq[string]
    for row in f.rows(): labels.add row.item().label
    check labels == @["a", "b", "r2"]
    f.list.val = @[rec(2), rec(1, "a"), rec(1, "b")]
    check f.rows().idsOf == @[2, 1, 1]
    check f.maps == 3              # every row reused
    check f.cleanups == 0
    labels.setLen 0
    for row in f.rows(): labels.add row.item().label
    check labels == @["r2", "a", "b"]
    f.list.val = @[rec(1, "a"), rec(2)]
    check f.rows().len == 2
    check f.cleanups == 1
    f.list.val = @[rec(1), rec(1), rec(1), rec(2)]
    check f.rows().idsOf == @[1, 1, 1, 2]
    check f.maps == 5              # two more rows of key 1

  test "a change that raises changes nothing":
    let f = newFixture(recs([1, 2, 3]),
      key = proc(r: Rec): int =
        if r.id < 0: raise newException(ValueError, "no key")
        r.id,
      failingId = 99)
    let before = f.rows()
    f.list.val = recs([1, 2, -1])
    check f.errors == @["no key"]
    check f.rows() == before
    check f.maps == 3
    # A row that cannot be built: the row built before it in the same pass
    # is disposed, and nothing else changes.
    f.list.val = recs([1, 7, 99])
    check f.errors == @["no key", "cannot map 99"]
    check f.rows() == before
    check f.maps == 5              # 7, then 99
    check f.cleanups == 1          # 7's root
    check f.labelRuns[2] == 1
    f.list.val = recs([1, 7])
    check f.rows().idsOf == @[1, 7]
    check f.rows()[0] == before[0]

  test "one change is one batch":
    let f = newFixture(recs([1, 2, 3]))
    var runs = 0
    var seen: seq[string]
    createRoot proc(d: proc()) =
      createEffect proc() =
        inc runs
        seen.setLen 0
        for row in f.rows():
          seen.add $row.index() & ":" & row.item().label
    check runs == 1
    f.list.val = @[rec(3, "c"), rec(1, "a"), rec(2, "b")]
    check runs == 2
    check seen == @["0:c", "1:a", "2:b"]

  test "rows end with their owner":
    let f = newFixture(recs([1, 2, 3, 4]))
    f.dispose()
    check f.cleanups == 4
    f.list.val = recs([5, 6])
    check f.maps == 4

  test "appending, prepending and emptying hash no current key":
    let list = createSignal(recs(span(1, 100)))
    var maps = 0
    var rows: proc(): seq[int]
    createRoot proc(d: proc()) =
      rows = mapKeyed(proc(): seq[Rec] = list.val, keyOf,
        proc(item: proc(): Rec; index: proc(): int): int =
          inc maps
          item().id)
    keyHashes = 0
    list.val = recs(span(1, 150))          # a page appended
    check keyHashes == 0
    list.val = recs(span(-49, 150))        # a page prepended
    check keyHashes == 0
    check maps == 200
    list.val = @[]
    check keyHashes == 0
    check rows().len == 0
    # A move in the middle hashes only the range between the differences.
    list.val = recs(span(1, 100))
    keyHashes = 0
    var moved = recs(span(1, 100))
    swap(moved[40], moved[59])
    list.val = moved
    check keyHashes > 0
    check keyHashes <= 4 * 20        # 20 old and 20 new keys, two lookups each

suite "mapKeyed over an async value":
  test "a list loaded page by page keeps its rows, one reconcile per page":
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let pages = PageStream()
    let question = createSignal("feed")
    var eachRuns, maps, cleanups, listRuns = 0
    var errors: seq[string]
    var shown: seq[string]
    var rows: proc(): seq[RowVM]
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      onError proc(err: ref CatchableError) = errors.add err.msg
      let feed = createAsyncStream[string, seq[Rec], seq[Rec]](
        proc(): string = question.val, pages.callOf,
        proc(q: string): seq[Rec] = newSeq[Rec](),
        proc(acc: var seq[Rec]; page: seq[Rec]) = acc.add page)
      # A loading boundary without a renderer: what it shows is a name.
      loadingBoundary(
        proc(): string =
          rows = mapKeyed(
            proc(): seq[Rec] =
              inc eachRuns
              feed.read,
            keyOf,
            proc(item: proc(): Rec; index: proc(): int): RowVM =
              inc maps
              onCleanup(proc() = inc cleanups)
              RowVM(id: item().id, item: item, index: index))
          createEffect proc() =
            discard rows()
            inc listRuns
          "content",
        proc(): string = "fallback",
        proc(node: string) = shown.add node)
    # No answer yet: the read waits, the boundary shows its fallback, and
    # there are no rows.
    check shown == @["fallback"]
    check rows().len == 0
    check errors.len == 0
    let runsBefore = eachRuns
    keyHashes = 0
    pages.emitters[^1].emit(recs(span(1, 50)))
    check eachRuns == runsBefore + 1
    check rows().len == 50
    check maps == 50
    check shown == @["fallback", "content"]
    let firstPage = rows()
    pages.emitters[^1].emit(recs(span(51, 100)))
    check eachRuns == runsBefore + 2
    check rows().len == 100
    check maps == 100
    check keyHashes == 0                   # the first page compared by position
    for i in 0 ..< 50: check rows()[i] == firstPage[i]
    pages.emitters[^1].finish()
    let kept = rows()
    let listRunsShown = listRuns
    # A new question: the old answer stays shown (pending), nothing changes.
    question.val = "other"
    check rows() == kept
    check listRuns == listRunsShown
    # Its first page replaces the list: rows of kept keys are kept.
    var renamed = recs(span(1, 10))
    renamed[0].label = "renamed"
    pages.emitters[^1].emit(renamed)
    check rows().len == 10
    for i in 0 ..< 10: check rows()[i] == kept[i]
    check rows()[0].item().label == "renamed"
    check maps == 100
    check cleanups == 90
    # A failure is raised by `read`: the rows stay as they are.
    pages.emitters[^1].fail("the feed broke off")
    check errors == @["the feed broke off"]
    check rows().len == 10
    for i in 0 ..< 10: check rows()[i] == kept[i]
    check shown == @["fallback", "content"]
    dispose()
    check cleanups == 100

suite "forEachKeyed with a key":
  test "swapping two rows of a thousand moves two nodes and builds none":
    let l = newList(recs(span(0, 999)))
    let nodes = l.snapshot
    var swapped = recs(span(0, 999))
    swap(swapped[1], swapped[998])
    let ops = counting(proc() = l.items.val = swapped)
    check l.bodies == 1000
    check ops.ops[boCreateElement] == 0
    check ops.ops[boRemoveChild] == 2
    check ops.ops[boInsertBefore] == 2
    check ops.ops[boAppendChild] == 0
    check ops.ops[boSetTextContent] == 0
    check l.parent.children[1] == nodes[998]
    check l.parent.children[998] == nodes[1]
    for i in 0 ..< 1000:
      if i != 1 and i != 998: check l.parent.children[i] == nodes[i]

  test "an update in place writes one text and moves nothing":
    let l = newList(recs(span(0, 999)))
    let nodes = l.snapshot
    var changed = recs(span(0, 999))
    changed[500].label = "changed"
    let ops = counting(proc() = l.items.val = changed)
    check ops.ops[boSetTextContent] == 1
    check ops.ops[boCreateElement] == 0
    check ops.ops[boRemoveChild] == 0
    check ops.ops[boInsertBefore] == 0
    check ops.ops[boAppendChild] == 0
    check l.bodies == 1000
    check l.parent.children == nodes
    check l.parent.children[500].textContent == "changed"

  test "an insert is one node, a remove is one removal":
    let l = newList(recs(span(0, 999)))
    var inserted = recs(span(0, 999))
    inserted.insert(rec(5000), 500)
    var ops = counting(proc() = l.items.val = inserted)
    check l.bodies == 1001
    check ops.ops[boCreateElement] == 1
    check ops.ops[boInsertBefore] == 1
    check ops.ops[boAppendChild] == 0
    check ops.ops[boRemoveChild] == 0
    check l.parent.children.len == 1001
    ops = counting(proc() = l.items.val = recs(span(0, 999)))
    check ops.ops[boRemoveChild] == 1
    check ops.ops[boInsertBefore] == 0
    check ops.ops[boAppendChild] == 0
    check ops.ops[boCreateElement] == 0
    check l.cleanups == 1
    check l.parent.children.len == 1000

  test "an appended page is appended, and hashes no current key":
    let l = newList(recs(span(0, 999)))
    keyHashes = 0
    let ops = counting(proc() = l.items.val = recs(span(0, 1099)))
    check keyHashes == 0
    check ops.ops[boAppendChild] == 100
    check ops.ops[boInsertBefore] == 0
    check ops.ops[boRemoveChild] == 0
    check l.bodies == 1100

  test "emptying is one call, and every row is disposed":
    let l = newList(recs(span(0, 999)))
    keyHashes = 0
    let ops = counting(proc() = l.items.val = @[])
    check ops.ops[boClearChildren] == 1
    check ops.ops[boRemoveChild] == 0
    check keyHashes == 0
    check l.cleanups == 1000
    check l.parent.children.len == 0

  test "duplicate keys render every item":
    let l = newList(@[rec(1, "a"), rec(1, "b"), rec(2)])
    check l.parent.children.len == 3
    l.items.val = @[rec(2), rec(1, "b"), rec(1, "a")]
    check l.parent.children.len == 3
    check l.bodies == 3

  test "rows end with their owner":
    let l = newList(recs(span(0, 9)))
    l.dispose()
    check l.cleanups == 10
