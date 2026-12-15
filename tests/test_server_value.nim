## `createServerValue` (`isonim/server/server_value`): a server function's
## answer held in an async value, for a page the server renders in one pass.
##
## On the C target:
##
## - a complete answer is `ready` at once, with one call, and a page
##   rendered under `ssrLoading` shows it with no drain of the event loop,
##   both before anything has created the loop's dispatcher and after; a
##   plain `createAsync` over the same call renders the fallback there (the
##   control that these cases need the handoff: a settled future reaches an
##   async value only on a later turn);
## - a pending answer renders the fallback, is still loading 1 ms before it
##   is due and ready when it is due, with one call (the future `known`
##   started is handed over, not asked for again);
## - a failed future, and a function that raises, fail the question at once,
##   and the page raises the failure as an `AsyncValueError`;
## - a nil future fails the question;
## - a new question calls again and is answered at once; a refresh calls
##   again and answers on a later turn;
## - the value ends with its owner.
##
## On JS a server function is an HTTP stub, so the value is a plain async
## value: it loads, and answers at the next drain, with one call.
##
## Runs on the C backend (ORC, ARC, refc) and on JS.
##
## MOCK POLICY (every stand-in justified, as the workspace requires): the
## server functions are closures returning real futures that the test
## completes, fails or settles on the fake clock (`FakeAsyncContext`). A
## real `{.server.}` proc on the C target is such a closure: an `{.async.}`
## proc whose future is complete when it awaited nothing pending, which is
## the case under test; the stand-ins add the pending and failed cases a
## proc that answers at once cannot show, and count the calls. The async
## value, the loading boundary, the reactive core, the futures and the event
## loop are the real ones. No test sleeps.

import std/[strutils, unittest]

import nim_everywhere
import nim_everywhere/async_compat
import isonim/core/[signals, owner]
import isonim/ssr/loading
import isonim/server/server_value

when not defined(js):
  import isonim/services/deferred
  import helpers/async_recording_service

proc page[T](v: AsyncValue[T]): string =
  ## A page's loading boundary over `v`, rendered to a string.
  ssrLoading(proc(): string = "<b>" & $v.read & "</b>",
             proc(): string = "<i>loading</i>")

when not defined(js):
  const stdDispatcher = asyncBackend in ["", "asyncdispatch", "nginx"]
    ## The backends whose dispatcher is created on demand.

  proc noDispatcherYet(): bool =
    ## True while nothing in this thread has created the std dispatcher.
    ## Always true elsewhere.
    when stdDispatcher:
      getCallSoonProc().isNil
    else:
      true

  proc createLoop() =
    ## Make the event loop exist, as a `waitFor` or a server start does.
    when stdDispatcher:
      discard getGlobalDispatcher()
    else:
      drainPlatformCallbacks()

  proc renderWith(make: proc(): AsyncValue[int]): string =
    ## The page rendered in one pass under a root disposed afterwards, as a
    ## server route renders it: nothing drains the event loop in between.
    var html = ""
    createRoot proc(dispose: proc()) =
      defer: dispose()
      html = page(make())
    html

  suite "a complete answer is shown in the render that asks":
    test "before anything has created the event loop":
      # The state under test; it must not have been reached by accident.
      check noDispatcherYet()
      var calls = 0
      let html = renderWith(proc(): AsyncValue[int] =
        createServerValue(proc(): PlatformFuture[int] =
          inc calls
          newCompletedFuture(7)))
      check html == "<b>7</b>"
      check calls == 1
      # Taking the answer subscribed to nothing, so nothing created the
      # loop either.
      check noDispatcherYet()

    test "after the event loop exists, the same render":
      createLoop()
      var calls = 0
      let html = renderWith(proc(): AsyncValue[int] =
        createServerValue(proc(): PlatformFuture[int] =
          inc calls
          newCompletedFuture(7)))
      check html == "<b>7</b>"
      check calls == 1

    test "control: a plain async value renders the fallback there":
      # Why the helper exists: the same call through `createAsync` shows its
      # answer only on a later turn, so the one-pass render misses it.
      let html = renderWith(proc(): AsyncValue[int] =
        createAsync(proc(): bool = true,
          proc(q: bool): PlatformFuture[int] = newCompletedFuture(7)))
      check html == "<i>loading</i>"

    test "the value is ready at once, done, and stays so after a drain":
      var calls = 0
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[string] =
          inc calls
          newCompletedFuture("healthy"))
        check v.ready
        check v.done
        check not v.inFlight
        check v.val == "healthy"
        drainPlatformCallbacks()
        check v.ready
        check v.val == "healthy"
      check calls == 1

  suite "a pending answer, a failure, a refresh":
    test "a pending answer loads, renders the fallback and arrives on the fake clock":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      var calls = 0
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          inc calls
          let d = newDeferred[int]("slow")
          discard scheduleAt(50, proc() = d.resolve(7))
          d.future)
        check v.loading
        check v.inFlight
        check page(v) == "<i>loading</i>"
        ctx.step(49)
        check v.loading
        ctx.step(1)
        check v.ready
        check page(v) == "<b>7</b>"
      # The call `known` started was handed over, not repeated.
      check calls == 1

    test "after a pending answer was handed over, a refresh calls again":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      var calls = 0
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          inc calls
          let n = calls
          let d = newDeferred[int]("slow")
          discard scheduleAt(5, proc() = d.resolve(n * 10))
          d.future)
        ctx.step(5)
        check v.ready
        check v.val == 10
        v.refresh()
        check calls == 2
        ctx.step(10)
        check v.val == 20
      check calls == 2

    test "a pending failure fails the value when it arrives":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          let d = newDeferred[int]("slow")
          discard scheduleAt(5, proc() = d.reject("timed out"))
          d.future)
        check v.loading
        ctx.step(5)
        check v.status == AsyncStatus.failed
        check v.error == "timed out"

    test "a failed future fails the value at once, and the page raises it":
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          newFailedFuture[int]("store unreachable"))
        check v.status == AsyncStatus.failed
        check v.error == "store unreachable"
        expect AsyncValueError:
          discard page(v)
      # In a page rendered in one pass, too.
      expect AsyncValueError:
        discard renderWith(proc(): AsyncValue[int] =
          createServerValue(proc(): PlatformFuture[int] =
            newFailedFuture[int]("store unreachable")))

    test "a server function that raises fails the value at once":
      var calls = 0
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          inc calls
          raise newException(ValueError, "bad request"))
        check v.status == AsyncStatus.failed
        check v.error == "bad request"
      check calls == 1

    test "a nil future fails the value":
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] = nil)
        check v.status == AsyncStatus.failed
        check v.error.len > 0

    test "a new question calls again and is answered at once; a refresh on a later turn":
      var asked: seq[string]
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let query = createSignal("a")
        let v = createServerValue(proc(): string = query.val,
          proc(q: string): PlatformFuture[string] =
            asked.add q
            newCompletedFuture("answer " & q & " #" & $asked.len))
        check v.val == "answer a #1"
        query.val = "b"
        check v.ready
        check v.val == "answer b #2"
        v.refresh()
        # `known` is not consulted on a refresh: the call's answer arrives
        # on a later turn, and the old answer stays shown until then.
        check v.ready
        check v.inFlight
        check v.val == "answer b #2"
        drainPlatformCallbacks()
        check v.val == "answer b #3"
        check not v.inFlight
      check asked == @["a", "b", "b"]

    test "the value ends with its owner":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      var v: AsyncValue[int]
      createRoot proc(dispose: proc()) =
        defer: dispose()
        v = createServerValue(proc(): PlatformFuture[int] =
          let d = newDeferred[int]("slow")
          discard scheduleAt(5, proc() = d.resolve(1))
          d.future)
        check v.loading
      check v.isDisposed
      ctx.step(5)
      check v.value == 0

else:
  suite "on JS the value is a plain async value":
    test "it loads, and answers at the next drain, with one call":
      var calls = 0
      var trail: seq[string]
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          inc calls
          newCompletedFuture(7))
        check v.loading
        trail.add page(v)
        drainPlatformCallbacks()
        check v.ready
        trail.add page(v)
      check trail == @["<i>loading</i>", "<b>7</b>"]
      check calls == 1

    test "a failure arrives at the next drain":
      createRoot proc(dispose: proc()) =
        defer: dispose()
        let v = createServerValue(proc(): PlatformFuture[int] =
          newFailedFuture[int]("store unreachable"))
        check v.loading
        drainPlatformCallbacks()
        check v.status == AsyncStatus.failed
        check "store unreachable" in v.error
