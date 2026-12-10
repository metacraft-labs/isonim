## A module that gets `Outcome` only from `isonim/services/optimistic` (not from
## `isonim/services/async_value`, which defines it) can hold an outcome, or a
## list of outcomes, in a signal. A signal compares the value it is given with
## the one it holds, and Nim's object `==` refuses case objects, so this
## compiles only when `optimistic` re-exports `Outcome`'s `==` together with
## the type.
##
## Keep the imports as they are: importing `async_value` (or any module that
## re-exports it whole) here would hide a missing re-export.
##
## MOCK POLICY: no mocks; real signals, effects and owners.

import std/unittest

import isonim/core/[signals, owner, computation]
import isonim/services/optimistic

proc describe(o: Outcome[int]): string =
  case o.kind
  of OutcomeKind.answered: "answered " & $o.value
  of OutcomeKind.failed: "failed " & o.error
  of OutcomeKind.interrupted: "interrupted"
  of OutcomeKind.refused: "refused"

suite "optimistic: Outcome equality through the module's re-export":
  test "outcomes compare by kind and by answer or message":
    let a = Outcome[int](kind: OutcomeKind.answered, value: 1)
    check a == Outcome[int](kind: OutcomeKind.answered, value: 1)
    check a != Outcome[int](kind: OutcomeKind.answered, value: 2)
    check Outcome[int](kind: OutcomeKind.failed, error: "offline") !=
      Outcome[int](kind: OutcomeKind.failed, error: "timeout")
    check Outcome[int](kind: OutcomeKind.refused) ==
      Outcome[int](kind: OutcomeKind.refused)
    check Outcome[int](kind: OutcomeKind.refused) !=
      Outcome[int](kind: OutcomeKind.interrupted)

  test "a signal holds an outcome, and an equal write notifies nothing":
    let s = createSignal(Outcome[int](kind: OutcomeKind.refused))
    var seen: seq[string]
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      createEffect proc() = seen.add s.val.describe
    s.val = Outcome[int](kind: OutcomeKind.refused)
    check seen == @["refused"]
    s.val = Outcome[int](kind: OutcomeKind.interrupted)
    s.val = Outcome[int](kind: OutcomeKind.interrupted)
    s.val = Outcome[int](kind: OutcomeKind.answered, value: 3)
    check seen == @["refused", "interrupted", "answered 3"]
    stop()

  test "a signal holds the list of outcomes a settle hook reported":
    let kept = createSignal(newSeq[Outcome[int]]())
    var runs = 0
    var stop: proc()
    createRoot proc(d: proc()) =
      stop = d
      createEffect proc() =
        discard kept.val
        inc runs
    let reported = @[Outcome[int](kind: OutcomeKind.answered, value: 7),
                     Outcome[int](kind: OutcomeKind.refused)]
    kept.val = reported
    check runs == 2
    kept.val = @[Outcome[int](kind: OutcomeKind.answered, value: 7),
                 Outcome[int](kind: OutcomeKind.refused)]
    check runs == 2                   # an equal list notifies nothing
    kept.val = reported & Outcome[int](kind: OutcomeKind.failed, error: "x")
    check runs == 3
    stop()
