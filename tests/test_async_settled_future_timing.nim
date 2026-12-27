## A future that has already settled when the service call returns is shown
## on a later turn, whatever the state of the event loop: the value shows a
## `loading` frame and the answer at the next drain of platform callbacks,
## both before anything in the process has created the event loop's
## dispatcher and after something has.
##
## On the C backend over asyncdispatch the two states used to differ: the
## std `callSoon` runs a callback inline until a dispatcher exists, so a
## settled future answered at once in a fresh process and on a later turn
## after a `waitFor`. A server render then showed its content or its
## fallback depending on what had run before it. The first case therefore
## runs first in this binary, and checks that no dispatcher exists yet.
##
## Runs on the C backend (ORC, ARC, refc) and on JS.
##
## NO MOCKS: the service is a closure returning a real settled future
## (`newCompletedFuture` / `newFailedFuture`); the async value, the reactive
## core and the event loop are the real ones.

import std/unittest

import nim_everywhere/async_compat
import isonim/core/[signals, computation, owner]
import isonim/services/async_value

const stdDispatcher = not defined(js) and
  asyncBackend in ["", "asyncdispatch", "nginx"]
  ## The backends whose `callSoon` depends on whether a dispatcher exists.

proc noDispatcherYet(): bool =
  ## True while nothing in this thread has created the std dispatcher (its
  ## `callSoon` would still run a callback inline). Always true elsewhere.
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

proc statusTrail(answer: proc(): PlatformFuture[int]): seq[AsyncStatus] =
  ## Every status a View effect over a fresh value renders, up to and
  ## including the next drain of platform callbacks.
  var trail: seq[AsyncStatus]
  var stop: proc()
  createRoot proc(d: proc()) =
    stop = d
    let av = createAsync(proc(): string = "q",
      proc(q: string): PlatformFuture[int] = answer())
    createEffect proc() = trail.add av.status
  drainPlatformCallbacks()
  stop()
  trail

proc succeeded(): PlatformFuture[int] = newCompletedFuture(1)
proc failedOne(): PlatformFuture[int] = newFailedFuture[int]("gone")

suite "a settled future is shown on a later turn":
  test "before anything has created the event loop":
    # The state under test; it must not have been reached by accident.
    check noDispatcherYet()
    check statusTrail(succeeded) ==
      @[AsyncStatus.loading, AsyncStatus.ready]

  test "after the event loop exists, the same trail":
    createLoop()
    check statusTrail(succeeded) ==
      @[AsyncStatus.loading, AsyncStatus.ready]

  test "a settled failure is shown on a later turn too":
    check statusTrail(failedOne) ==
      @[AsyncStatus.loading, AsyncStatus.failed]
