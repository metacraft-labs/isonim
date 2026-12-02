## In-process benchmark of keyed lists: emptying a list, swapping two rows,
## and updating one row, at 1 000 and 10 000 rows, through `forEachKeyed`
## (rows keyed by the item) and, where the build has it, the `forEachKeyed`
## overload that takes a key.
##
## The renderer is `LinkedRenderer`, defined here: an in-memory tree whose
## operations are constant time (a doubly linked list of children), like a
## DOM's, unlike the test renderer's, whose sibling lookups search the parent.
## So the times are the list code's own cost, and the operation counts are the
## DOM mutations a browser would make; neither is a browser's time.
##
## Cases: `clear` empties the list, `swap` exchanges the second and the
## second-last rows, `update` changes one row's label, `append` adds a tenth
## of the rows at the end.
##
## Each line: case, rows, median and minimum milliseconds per operation over
## the iterations, and the renderer operations of one run (`create`, `append`,
## `insert`, `remove`, `clear`, `text`). Rows are value objects of strings
## hashed by every field, as a listing's rows are.
##
## Build and run: `just keyed-bench` (C with `-d:danger`, then JS under node).
## The source compiles against an isonim without the keyed overload too; the
## keyed cases are then left out, so the same file measures before and after.

import std/[algorithm, monotimes, times, strutils, hashes]
import isonim/core/[owner, signals, computation]
import isonim/dsl/components

type
  LNode = ref object
    id: int
    parent, first, last, prev, next: LNode
    text: string

  LinkedRenderer = object

  Ops = object
    create, append, insert, remove, clear, text: int

var ops: Ops
var nextId = 0

proc hash(node: LNode): Hash =
  ## By identity: the reconciliation keys its node table by node.
  hash(node.id)

proc unlink(c: LNode) =
  let p = c.parent
  if p == nil: return
  if c.prev != nil: c.prev.next = c.next else: p.first = c.next
  if c.next != nil: c.next.prev = c.prev else: p.last = c.prev
  c.parent = nil
  c.prev = nil
  c.next = nil

proc createElement(r: LinkedRenderer; tag: string): LNode =
  inc ops.create
  inc nextId
  LNode(id: nextId)

proc appendChild(r: LinkedRenderer; parent, child: LNode) =
  inc ops.append
  unlink(child)
  child.parent = parent
  child.prev = parent.last
  if parent.last != nil: parent.last.next = child else: parent.first = child
  parent.last = child

proc insertBefore(r: LinkedRenderer; parent, child, reference: LNode) =
  inc ops.insert
  unlink(child)
  child.parent = parent
  child.next = reference
  child.prev = reference.prev
  if reference.prev != nil: reference.prev.next = child else: parent.first = child
  reference.prev = child

proc removeChild(r: LinkedRenderer; parent, child: LNode) =
  inc ops.remove
  unlink(child)

proc clearChildren(r: LinkedRenderer; node: LNode) =
  inc ops.clear
  var c = node.first
  while c != nil:
    let n = c.next
    c.parent = nil
    c.prev = nil
    c.next = nil
    c = n
  node.first = nil
  node.last = nil

proc firstChild(r: LinkedRenderer; node: LNode): LNode = node.first
proc nextSibling(r: LinkedRenderer; node: LNode): LNode = node.next
proc parentNode(r: LinkedRenderer; node: LNode): LNode = node.parent

proc setTextContent(r: LinkedRenderer; node: LNode; text: string) =
  inc ops.text
  node.text = text

type
  Row = object
    id: int
    label: string
    detail: string

proc hash*(row: Row): Hash =
  hash(row.id) !& hash(row.label) !& hash(row.detail)

proc rowsOf(n: int): seq[Row] =
  for i in 0 ..< n:
    result.add Row(id: i, label: "row " & $i,
                   detail: "0x" & toHex(i, 8) & " mov rax, rbx")

proc fmt(x: float): string = formatFloat(x, ffDecimal, 3)

proc report(name: string; rows: int; samples: var seq[float]; o: Ops) =
  samples.sort()
  echo name, " rows=", rows,
    " median_ms=", fmt(samples[samples.len div 2]),
    " min_ms=", fmt(samples[0]),
    " create=", o.create, " append=", o.append, " insert=", o.insert,
    " remove=", o.remove, " clear=", o.clear, " text=", o.text

proc elapsedMs(start: MonoTime): float =
  float((getMonoTime() - start).inNanoseconds) / 1e6

type
  Mount = proc(items: Signal[seq[Row]]; parent: LNode): proc()
    ## Renders `items` into `parent`; returns the dispose of its root.

proc identityMount(items: Signal[seq[Row]]; parent: LNode): proc() =
  let r = LinkedRenderer()
  var dispose: proc()
  createRoot proc(d: proc()) =
    dispose = d
    forEachKeyed(r, parent, proc(): seq[Row] = items.val,
      proc(item: proc(): Row; index: proc(): int): LNode =
        let li = r.createElement("li")
        r.setTextContent(li, item().label)
        li)
  dispose

const keyedOverload = compiles(forEachKeyed(LinkedRenderer(), LNode(),
  proc(): seq[Row] = @[], proc(row: Row): int = row.id,
  proc(item: proc(): Row; index: proc(): int): LNode = nil))

when keyedOverload:
  proc keyedMount(items: Signal[seq[Row]]; parent: LNode): proc() =
    let r = LinkedRenderer()
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      forEachKeyed(r, parent, proc(): seq[Row] = items.val,
        proc(row: Row): int = row.id,
        proc(item: proc(): Row; index: proc(): int): LNode =
          let li = r.createElement("li")
          createRenderEffect proc() =
            r.setTextContent(li, item().label)
          li)
    dispose

proc measure(name: string; mount: Mount; n, iterations: int;
             change: proc(rows: seq[Row]): seq[Row]) =
  ## Mounts `n` rows, then times one change from them, `iterations` times
  ## (each on a fresh mount).
  var samples: seq[float]
  var last: Ops
  for it in 0 ..< iterations + 1:      # the first run warms up
    let items = createSignal(rowsOf(n))
    let parent = LinkedRenderer().createElement("ul")
    let dispose = mount(items, parent)
    let next = change(items.val)
    ops = Ops()
    let start = getMonoTime()
    items.val = next
    let ms = elapsedMs(start)
    if it > 0:
      samples.add ms
      last = ops
    dispose()
  report(name, n, samples, last)

proc emptied(rows: seq[Row]): seq[Row] = @[]

proc swapped(rows: seq[Row]): seq[Row] =
  result = rows
  swap(result[1], result[result.len - 2])

proc appended(rows: seq[Row]): seq[Row] =
  ## A page of a tenth of the rows added at the end, as a list loaded page by
  ## page grows.
  result = rows
  let n = rows.len
  for i in n ..< n + n div 10:
    result.add Row(id: i, label: "row " & $i,
                   detail: "0x" & toHex(i, 8) & " mov rax, rbx")

proc relabelled(rows: seq[Row]): seq[Row] =
  result = rows
  result[result.len div 2].label = "changed"

for n in [1_000, 10_000]:
  let iterations = if n <= 1_000: 21 else: 7
  measure("identity_clear", identityMount, n, iterations, emptied)
  measure("identity_swap", identityMount, n, iterations, swapped)
  measure("identity_update", identityMount, n, iterations, relabelled)
  measure("identity_append", identityMount, n, iterations, appended)
  when keyedOverload:
    measure("keyed_clear", keyedMount, n, iterations, emptied)
    measure("keyed_swap", keyedMount, n, iterations, swapped)
    measure("keyed_update", keyedMount, n, iterations, relabelled)
    measure("keyed_append", keyedMount, n, iterations, appended)
