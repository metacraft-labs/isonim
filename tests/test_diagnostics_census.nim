## Census: the framework's own reactive workloads record no diagnostic.
##
## The workload is the one the keyed benchmark app and the in-process core
## benchmark run (rows, each with a label effect and a selection effect,
## created under a list effect; selection writes; rebuilds of the whole
## list; a swap; a clear), through the renderer seam (`rxcore`), plus the
## keyed-list helper. A positive control first shows that the record this
## census reads is wired: an offending memo in the same build records one
## diagnostic.
##
## No mocks: the real core throughout; the rows' effects write to plain
## objects instead of DOM nodes, as the core benchmark does.

import std/unittest
import isonim/core/[signals, computation, keyed, diagnostics]
import isonim/rxcore

type
  Row = ref object
    id: int
    label: Signal[string]
  RowView = ref object
    className, text: string

proc buildRows(first, count: int): seq[Row] =
  for i in 0 ..< count:
    result.add Row(id: first + i, label: createSignal("row " & $(first + i)))

suite "Census":
  test "positive control: an offending memo is recorded in this build":
    clearDiagnostics()
    let s = createSignal(0)
    let w = createSignal(0)
    root proc(dispose: proc()) =
      let m = createMemo(proc(): int = (w.val = s.val; s.val))
      effect proc() = discard m.val
      s.val = 1
      dispose()
    when diagnosticsEnabled:
      check diagnostics().len == 1
    else:
      check diagnostics().len == 0

  test "the benchmark workload records nothing":
    clearDiagnostics()
    let data = createSignal(newSeq[Row]())
    let selected = createSignal(0)
    var views: seq[RowView]
    var disposeApp: proc()
    root proc(dispose: proc()) =
      disposeApp = dispose
      effect proc() =
        let rows = data.val
        views.setLen(0)
        for row in rows:
          let r = row
          let view = RowView()
          effect proc() = view.text = r.label.val
          effect proc() =
            view.className = (if selected.val == r.id: "danger" else: "")
          views.add view
    data.val = buildRows(1, 1000)
    for i in 1 .. 200: selected.val = (i mod 1000) + 1
    for k in 0 ..< 5: data.val = buildRows(1000 * (k + 2), 1000)
    let rows = data.value
    batch proc() =
      for i in countup(0, rows.len - 1, 10):
        rows[i].label.val = rows[i].label.value & " !!!"
    var swapped = rows
    swap(swapped[1], swapped[998])
    data.val = swapped
    data.val = @[]
    check views.len == 0
    disposeApp()
    check diagnostics().len == 0

  test "a keyed list and memos record nothing":
    clearDiagnostics()
    let items = createSignal(@[1, 2, 3])
    var shown: seq[int]
    root proc(dispose: proc()) =
      let total = memo(proc(): int =
        var t = 0
        for x in items.val: t += x
        t)
      let mapped = mapKeyed(proc(): seq[int] = items.val,
                            proc(x: int): int = x,
                            proc(x: proc(): int; i: proc(): int): int =
                              x() + total())
      effect proc() = shown = mapped()
      items.val = @[3, 2, 1]
      items.val = @[4]
      dispose()
    check shown == @[8]
    check diagnostics().len == 0
