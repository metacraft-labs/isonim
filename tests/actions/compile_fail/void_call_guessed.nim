# expect: type mismatch
# expect-line: 12
## The optimistic form: `call` refuses an `OptimisticAction[A, void]` at the
## ask, rather than failing while instantiating the guessed run inside the
## library.
import nim_everywhere/async_compat
import isonim/services/[actions, optimistic]

proc save(action: OptimisticAction[string, void]):
    PlatformFuture[Outcome[void]] =
  ## Asks `action` once.
  action.call("dark")
