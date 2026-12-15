# expect: type mismatch
# expect-line: 12
## Asking an action whose result is void, held in a variable of its type
## (`Action[A, void]` can be named, but no `createAction` makes one): `call`
## refuses it at the ask, rather than failing while instantiating the run
## inside the library.
import nim_everywhere/async_compat
import isonim/services/actions

proc toggle(action: Action[int, void]): PlatformFuture[Outcome[void]] =
  ## Asks `action` once.
  action.call(1)
