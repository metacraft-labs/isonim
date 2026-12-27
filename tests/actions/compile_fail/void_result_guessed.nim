# expect: an action's result cannot be void
# expect: return a value such as bool or an Ack object
# expect-line: 13
## The optimistic form of the same mistake: `createAction` with `guess`
## refuses a `run` that returns `PlatformFuture[void]` at the call, with the
## same rule and remedy.
import nim_everywhere/async_compat
import isonim/services/[actions, optimistic]

proc saveSetting(value: string): PlatformFuture[void] =
  discard

let save = createAction(saveSetting, lane = newLane(),
                        guess = Optimistic[string]())
discard save.call("dark")
