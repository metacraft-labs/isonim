## Async values over server functions, for the pages the server renders.
##
## A page that loads data asks a server function (a `{.server.}` proc,
## `isonim/server/pragma`) and renders the answer. It holds the answer in an
## async value (`isonim/services/async_value`) and renders it under a loading
## boundary (`isonim/ssr/loading`): the boundary's body reads the value with
## `read`, so a page whose data has not arrived renders the fallback instead
## of made-up data, and a failed call raises its failure (an
## `AsyncValueError`) to the code that renders the page.
##
## .. code-block:: nim
##   createRoot proc(dispose: proc()) =
##     defer: dispose()
##     let users = createServerValue(proc(): string = query, fetchUserList)
##     html = ssrLoading(proc(): string = userList(users.read),
##                       proc(): string = "Loading users…")
##
## *Why not a plain `createAsync`.* A page is rendered once, synchronously.
## On the C target a server function runs in process; when it awaited
## nothing still pending, its future has already answered by the time it
## returns. An async value, though, takes a settled future on a later turn
## of the event loop, on every backend (nim-everywhere's `onComplete` always
## queues the callback), and a render does not drive the loop: draining it
## would run whatever else is queued there, such as other requests'
## callbacks, inside the render. So a plain async value renders the
## fallback although the answer is there.
##
## *What this module does instead.* For a new question, the value's `known`
## hook (the hook `createAsync` offers for an answer the caller already has)
## makes the call:
##
## - a future that has answered is the question's answer at once, in the
##   propagation that asks: no `loading` frame, and the page renders it;
## - a future that has failed fails the question at once: `known` raises
##   its error, which the value shows as `failed`. A function that raises
##   fails the question the same way;
## - a future still pending (or nil) is handed to the value as its call:
##   the value's `call` returns that very future instead of calling again,
##   so the function runs once for each question either way. The page then
##   renders its fallback, and the answer reaches the value when the event
##   loop delivers it.
##
## A refresh calls the function again (`known` is consulted only for a new
## question), and its answer arrives on a later turn, as any refresh's.
##
## On the JS target a server function is a stub that calls the server over
## HTTP: its answer is never complete when it returns, and a JS future
## cannot be inspected synchronously. There the value is a plain
## `createAsync`; a hydrated page receives the server's answer through the
## answer replay (`isonim/web/answers`).
##
## Everything else is `createAsync`'s: create the value under an owner (a
## page's root) and it ends with that owner. A page that needs one of
## `createAsync`'s other options (a placeholder, readiness marks, settle
## hooks) calls `createAsync` with a `known` of its own.
##
## The `isonim/server` umbrella does not re-export this module, so a module
## that only declares or calls server functions carries no async value
## code. Not yet a stable API.

import std/options

import nim_everywhere/async_compat

import isonim/services/async_value

export async_value, PlatformFuture

proc createServerValue*[S, T](input: proc(): S;
    call: proc(question: S): PlatformFuture[T]): AsyncValue[T] =
  ## `call`'s answer to the question `input` yields, asked again when the
  ## question changes (see `createAsync`). On the C target an answer that
  ## is complete when `call` returns is shown at once, and a failure that
  ## has already happened fails the question at once; see the module
  ## documentation.
  when defined(js):
    createAsync(input, call)
  else:
    var handoff = false
      # `known` called `call` for the question being asked and its future
      # is still pending: the value's call takes it instead of calling again.
    var pending: PlatformFuture[T]

    proc known(question: S): Option[T] =
      # A raise here (the function's own, or its future's failure) fails
      # the question at once (`createAsync`'s rule for `known`).
      let future = call(question)
      if not future.isNil and future.finished:
        if future.failed:
          raise future.readError
        return some(future.read)
      pending = future
      handoff = true
      none(T)

    proc handedOver(question: S): PlatformFuture[T] =
      if handoff:
        # The value calls this right after `known` answered nothing for the
        # same question (`createAsync` starts a new question that way), so
        # the future is that question's.
        handoff = false
        result = pending
        pending = nil
      else:
        # A refresh: `known` is consulted only for a new question.
        result = call(question)

    createAsync(input, handedOver, known = known)

proc createServerValue*[T](call: proc(): PlatformFuture[T]): AsyncValue[T] =
  ## The answer of a server function that takes no argument from the page:
  ## a single question, asked again only by `refresh`.
  createServerValue(proc(): bool = true,
    proc(question: bool): PlatformFuture[T] = call())
