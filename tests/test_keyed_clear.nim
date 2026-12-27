## Emptying a keyed list (`isonim/core/reconcile.reconcileArrays`, and
## `forEachKeyed` over it): when the list's nodes are all of the parent's
## children, the parent is emptied with one `clearChildren` call instead of
## one `removeChild` per node; a parent that holds anything else, and a
## renderer without `clearChildren`, still get one `removeChild` per node and
## keep their other children. `forEachKeyed` builds no identity table, so
## hashes no item, when its list is first filled or emptied. Reordering:
## rows inserted between kept rows go in their place, and moving one row
## moves only that row (one insertion), however long the list.
##
## The counts are what is asserted, not time: in a browser each `removeChild`
## is a DOM mutation, and a long list emptied row by row blocked a renderer's
## main thread for a second.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## `MockRenderer` is the shipped in-memory renderer; it reports each
## operation to the boundary meter (`isonim/core/boundary_meter`), whose
## per-operation counts are the assertions, which a real DOM does not report.
## `BareRenderer`, defined here, forwards the required operations to it and
## has no `clearChildren`: it stands in for a renderer without that operation
## (several native backends). `Row` counts its `hash` calls, which is the
## second assertion. The reconciliation, `forEachKeyed`, the signals, the
## owners and the render effects are the real ones. The same file runs on the
## browser renderer, over a DOM shim, in `test_keyed_clear_web.nim`.

import std/[unittest, hashes]
import isonim/core/[owner, signals, computation, platform, reconcile]
import isonim/dsl/components
import isonim/testing/mock_dom

type
  BareRenderer = object
    ## The required renderer operations, and no `clearChildren`.
    inner: MockRenderer

proc createElement(r: BareRenderer; tag: string): MockNode = r.inner.createElement(tag)
proc appendChild(r: BareRenderer; parent, child: MockNode) = r.inner.appendChild(parent, child)
proc insertBefore(r: BareRenderer; parent, child, reference: MockNode) =
  r.inner.insertBefore(parent, child, reference)
proc removeChild(r: BareRenderer; parent, child: MockNode) = r.inner.removeChild(parent, child)
proc firstChild(r: BareRenderer; node: MockNode): MockNode = r.inner.firstChild(node)
proc nextSibling(r: BareRenderer; node: MockNode): MockNode = r.inner.nextSibling(node)
proc parentNode(r: BareRenderer; node: MockNode): MockNode = r.inner.parentNode(node)

type
  Row = object
    ## A value object of strings, like a listing's rows.
    id: int
    text: string

var hashCalls = 0

proc hash*(row: Row): Hash =
  inc hashCalls
  hash(row.id) !& hash(row.text)

proc rowsOf(n: int): seq[Row] =
  for i in 0 ..< n: result.add Row(id: i, text: "row " & $i)

proc counting(body: proc()): BoundaryMeter =
  ## The renderer operations `body` issues.
  resetMeter()
  meterEnabled = true
  try:
    body()
  finally:
    meterEnabled = false
  meter

proc fill(r: MockRenderer; parent: MockNode; n: int): NativeSeq[MockNode] =
  result = newNativeSeq[MockNode]()
  for i in 0 ..< n:
    let node = r.createElement("li")
    r.appendChild(parent, node)
    result.add node

const N = 500

suite "emptying a keyed list":
  test "a parent that holds only the list is emptied in one call":
    let r = MockRenderer()
    let parent = r.createElement("ul")
    var current = fill(r, parent, N)
    let first = current[0]
    r.focus(current[N div 2])
    let ops = counting(proc() =
      reconcileArrays(r, parent, current, newNativeSeq[MockNode]()))
    check ops.ops[boClearChildren] == 1
    check ops.ops[boRemoveChild] == 0
    check parent.children.len == 0
    check current.len == 0
    check first.parent == nil
    check r.activeElement == nil   # the focused row left with the others

  test "a parent that holds anything else keeps it, and loses the rows one by one":
    let r = MockRenderer()
    for place in ["before", "after", "between"]:
      let parent = r.createElement("ul")
      let other = r.createElement("li")
      if place == "before": r.appendChild(parent, other)
      var current = fill(r, parent, N)
      if place == "after": r.appendChild(parent, other)
      if place == "between": r.insertBefore(parent, other, current[N div 2])
      let ops = counting(proc() =
        reconcileArrays(r, parent, current, newNativeSeq[MockNode]()))
      checkpoint place
      check ops.ops[boClearChildren] == 0
      check ops.ops[boRemoveChild] == N
      check parent.children.len == 1
      check parent.children[0] == other
      check current.len == 0

  test "a renderer without clearChildren removes the rows one by one":
    let r = BareRenderer()
    let parent = r.createElement("ul")
    var current = fill(r.inner, parent, N)
    let ops = counting(proc() =
      reconcileArrays(r, parent, current, newNativeSeq[MockNode]()))
    check ops.ops[boClearChildren] == 0
    check ops.ops[boRemoveChild] == N
    check parent.children.len == 0

  test "forEachKeyed empties its rows in one call and hashes no item":
    let r = MockRenderer()
    let items = createSignal(newSeq[Row]())
    var parent: MockNode
    var cleanups = 0
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      parent = r.createElement("ul")
      forEachKeyed(r, parent, proc(): seq[Row] = items.val,
        proc(item: proc(): Row; index: proc(): int): MockNode =
          onCleanup(proc() = inc cleanups)
          let li = r.createElement("li")
          r.setTextContent(li, item().text)
          li)
    hashCalls = 0
    items.val = rowsOf(N)
    check parent.children.len == N
    check hashCalls == 0           # a first list keeps nothing: no table
    hashCalls = 0
    let ops = counting(proc() = items.val = @[])
    check ops.ops[boClearChildren] == 1
    check ops.ops[boRemoveChild] == 0
    check parent.children.len == 0
    check cleanups == N
    check hashCalls == 0           # an emptied list keeps nothing: no table
    # It is still a working list afterwards.
    items.val = rowsOf(3)
    check parent.children.len == 3
    dispose()
    check cleanups == N + 3

  test "forEachKeyed beside another child removes its rows one by one":
    let r = MockRenderer()
    let items = createSignal(rowsOf(N))
    var parent, heading: MockNode
    createRoot proc(d: proc()) =
      parent = r.createElement("ul")
      heading = r.createElement("h2")
      r.appendChild(parent, heading)
      forEachKeyed(r, parent, proc(): seq[Row] = items.val,
        proc(item: proc(): Row; index: proc(): int): MockNode =
          r.createElement("li"))
    let ops = counting(proc() = items.val = @[])
    check ops.ops[boClearChildren] == 0
    check ops.ops[boRemoveChild] == N
    check parent.children.len == 1
    check parent.children[0] == heading

proc labels(parent: MockNode): seq[string] =
  for child in parent.children: result.add child.tag

proc nodesNamed(r: MockRenderer; names: openArray[string]): NativeSeq[MockNode] =
  result = newNativeSeq[MockNode]()
  for name in names: result.add r.createElement(name)

proc pick(nodes: NativeSeq[MockNode]; order: openArray[int]): NativeSeq[MockNode] =
  result = newNativeSeq[MockNode]()
  for i in order: result.add nodes[i]

suite "reordering a list":
  test "rows inserted between kept rows go in their place":
    let r = MockRenderer()
    let parent = r.createElement("ul")
    let all = nodesNamed(r, ["a", "b", "c", "d"])
    var current = pick(all, [0, 3])
    for i in 0 ..< current.len: r.appendChild(parent, current[i])
    reconcileArrays(r, parent, current, pick(all, [0, 1, 2, 3]))
    check labels(parent) == @["a", "b", "c", "d"]
    check current.len == 4

  test "moving one row moves only that row":
    let r = MockRenderer()
    let parent = r.createElement("ul")
    let all = nodesNamed(r, ["a", "b", "c", "d", "e"])
    var current = pick(all, [0, 1, 2, 3, 4])
    for i in 0 ..< current.len: r.appendChild(parent, current[i])
    let ops = counting(proc() =
      reconcileArrays(r, parent, current, pick(all, [0, 2, 3, 1, 4])))
    check labels(parent) == @["a", "c", "d", "b", "e"]
    check ops.ops[boInsertBefore] + ops.ops[boAppendChild] == 1
    check ops.ops[boRemoveChild] <= 1
