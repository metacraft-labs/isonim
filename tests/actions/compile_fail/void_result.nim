# expect: an action's result cannot be void
# expect: return a value such as bool or an Ack object
# expect-line: 13
## A write that returns nothing, written as an action whose `run` returns
## `PlatformFuture[void]`: `createAction` refuses it at the call, naming the
## rule (an action's result cannot be void) and the remedy.
import nim_everywhere/async_compat
import isonim/services/actions

proc toggleDone(id: int): PlatformFuture[void] =
  discard

let toggle = createAction(toggleDone)
discard toggle.call(1)
