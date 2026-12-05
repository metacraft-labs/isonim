## Re-entrant disposal: a cleanup, or the cleanup of a child, that disposes
## the node being cleaned, or one of its owners, while that node is being
## cleaned. The node still ends once: every child and every cleanup runs
## exactly once, in the unwind order (children first, the last one first,
## then the owner's own cleanups in registration order, and a cleanup
## registered during the clean before it returns), an effect that a
## cleanup disposed does not run again, and a later `dispose` does nothing.
##
## These shapes once recursed until the call-depth limit (a cleanup that is
## still registered runs again from the nested disposal), or freed a child
## whose cleanups the outer disposal was still running. `just test-c` also
## runs this file under AddressSanitizer, which is what reports the second.
##
## Real signals, effects, roots and flushes throughout; nothing is mocked.

import std/algorithm
import unittest
import isonim/core/[signals, owner, computation, graph]

suite "Re-entrant disposal":
  test "an effect whose cleanup disposes its own root ends once":
    let a = createSignal(1)
    var runs: seq[int]
    var cleanups = 0
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      createEffect proc() =
        runs.add a.val
        onCleanup proc() =
          inc cleanups
          dispose()
    a.val = 2      # the re-run's cleanup disposes the root: the effect ends
    check cleanups == 1
    check runs == @[1]
    a.val = 3
    dispose()
    check cleanups == 1
    check runs == @[1]

  test "a child root's cleanup disposes the owner while the owner cleans it":
    let a = createSignal(1)
    var runs: seq[int]
    var log: seq[string]
    var disposed = false
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      onCleanup proc() = log.add "root"
      createEffect proc() =
        let v = a.val
        runs.add v
        onCleanup proc() = log.add "effect " & $v
        createRoot proc(_: proc()) =
          onCleanup proc() =
            log.add "child " & $v
            if v == 2 and not disposed:
              disposed = true
              dispose()
    a.val = 2
    check log == @["child 1", "effect 1"]
    a.val = 3      # child 2's cleanup disposes the root from inside the re-run
    check runs == @[1, 2]
    check log == @["child 1", "effect 1", "child 2", "effect 2", "root"]
    a.val = 4
    dispose()
    check runs == @[1, 2]
    check log.len == 5

  test "two levels down, a cleanup disposes the outer root":
    let a = createSignal(1)
    var runs: seq[int]
    var log: seq[string]
    var disposeOuter: proc()
    createRoot proc(d: proc()) =
      disposeOuter = d
      onCleanup proc() = log.add "outer"
      createRoot proc(_: proc()) =
        onCleanup proc() = log.add "middle"
        createEffect proc() =
          let v = a.val
          runs.add v
          onCleanup proc() = log.add "effect " & $v
          createRoot proc(_: proc()) =
            onCleanup proc() = log.add "child " & $v
            createRoot proc(_: proc()) =
              onCleanup proc() =
                log.add "grandchild " & $v
                disposeOuter()
    a.val = 2
    # Each node ends once, its children before its own cleanups, even the
    # ones whose cleaning was in progress when the outer root was disposed.
    check log == @["grandchild 1", "child 1", "effect 1", "middle", "outer"]
    check runs == @[1]
    a.val = 3
    disposeOuter()
    check log.len == 5
    check runs == @[1]

  test "a cleanup that disposes a sibling root":
    var log: seq[string]
    var disposeParent, disposeFirst: proc()
    createRoot proc(d: proc()) =
      disposeParent = d
      onCleanup proc() = log.add "parent"
      createRoot proc(d1: proc()) =
        disposeFirst = d1
        onCleanup proc() = log.add "first"
      createRoot proc(_: proc()) =
        onCleanup proc() = log.add "second"
      createRoot proc(_: proc()) =
        onCleanup proc() =
          log.add "third"
          disposeFirst()   # releases a sibling the walk has not reached yet
    disposeParent()
    check log == @["third", "first", "second", "parent"]
    disposeFirst()
    disposeParent()
    check log.len == 4

  test "a re-running effect's cleanup disposes a sibling root":
    let a = createSignal(1)
    var log: seq[string]
    var disposeParent, disposeSibling: proc()
    createRoot proc(d: proc()) =
      disposeParent = d
      createRoot proc(ds: proc()) =
        disposeSibling = ds
        onCleanup proc() = log.add "sibling"
      createEffect proc() =
        let v = a.val
        onCleanup proc() =
          log.add "effect " & $v
          disposeSibling()
    a.val = 2
    check log == @["effect 1", "sibling"]
    disposeParent()
    check log == @["effect 1", "sibling", "effect 2"]

  test "every cleanup runs exactly once":
    let a = createSignal(1)
    var log: seq[string]
    var disposeOuter: proc()
    createRoot proc(d: proc()) =
      disposeOuter = d
      onCleanup proc() =
        log.add "outer 1"
        disposeOuter()
      onCleanup proc() = log.add "outer 2"
      createRoot proc(_: proc()) =
        onCleanup proc() =
          log.add "left 1"
          disposeOuter()
        onCleanup proc() = log.add "left 2"
      createRoot proc(_: proc()) =
        onCleanup proc() = log.add "right 1"
        createEffect proc() =
          discard a.val
          onCleanup proc() =
            log.add "effect 1"
            disposeOuter()
          onCleanup proc() =
            log.add "effect 2"
            disposeOuter()
        onCleanup proc() =
          log.add "right 2"
          disposeOuter()
    disposeOuter()
    var counted = log
    counted.sort()
    check counted == @["effect 1", "effect 2", "left 1", "left 2", "outer 1",
                       "outer 2", "right 1", "right 2"]
    check log == @["effect 1", "effect 2", "right 1", "right 2", "left 1",
                   "left 2", "outer 1", "outer 2"]
    a.val = 2
    disposeOuter()
    check log.len == 8

  test "the unwind order holds when a cleanup disposes the owner":
    let a = createSignal(1)
    var log: seq[string]
    var disposeOuter, disposeRoot: proc()
    createRoot proc(d: proc()) =
      disposeOuter = d
      onCleanup proc() = log.add "outer"
      createRoot proc(_: proc()) =
        onCleanup proc() = log.add "a"
      createRoot proc(_: proc()) =
        onCleanup proc() = log.add "b"
      createRoot proc(_: proc()) =
        onCleanup proc() =
          log.add "c"
          disposeOuter()
    disposeOuter()
    # Children from the last one, then the owner's cleanups, although the
    # last child's cleanup disposed the owner before the others had ended.
    check log == @["c", "b", "a", "outer"]

    log.setLen(0)
    createRoot proc(d: proc()) =
      disposeRoot = d
      onCleanup proc() = log.add "root 1"
      onCleanup proc() = log.add "root 2"
      createEffect proc() =
        let v = a.val
        onCleanup proc() =
          log.add "first " & $v
          if v == 2: disposeRoot()
        onCleanup proc() = log.add "second " & $v
    a.val = 2
    a.val = 3      # "first 2" disposes the root: "second 2" still runs first
    check log == @["first 1", "second 1", "first 2", "second 2", "root 1",
                   "root 2"]

  test "a cleanup registered during the clean runs before it returns, once":
    # A cleanup of the node registers another one on the same node while
    # the node is cleaned, both for a re-run and at disposal: the added one
    # runs in that clean, after the cleanup that added it, and only once.
    let a = createSignal(1)
    var log: seq[string]
    var node: OwnerBase
    var dispose: proc()
    createRoot proc(d: proc()) =
      dispose = d
      createEffect proc() =
        let v = a.val
        node = getOwner()
        log.add "run " & $v
        onCleanup proc() =
          log.add "cleanup " & $v
          runWithOwner node, proc() =
            onCleanup proc() = log.add "added " & $v
    a.val = 2
    check log == @["run 1", "cleanup 1", "added 1", "run 2"]
    dispose()
    check log == @["run 1", "cleanup 1", "added 1", "run 2",
                   "cleanup 2", "added 2"]
    check node.cleanups.len == 0

  test "cleaning a cleaned node does nothing":
    let a = createSignal(1)
    var log: seq[string]
    var runs = 0
    var disposeOuter, disposeInner: proc()
    createRoot proc(d: proc()) =
      disposeOuter = d
      onCleanup proc() =
        log.add "outer"
        disposeOuter()   # the root's own cleanup disposes the root again
      createRoot proc(di: proc()) =
        disposeInner = di
        onCleanup proc() = log.add "inner"
        createEffect proc() =
          discard a.val
          inc runs
    disposeOuter()
    check log == @["inner", "outer"]
    disposeOuter()
    disposeInner()
    a.val = 2
    check log == @["inner", "outer"]
    check runs == 1
