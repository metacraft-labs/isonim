## Server functions answered through async values: a page asks a
## `{.server.}` function with `createAsync` (`isonim/services/async_value`)
## and renders the answer, on the server and in the browser.
##
## C target (the server): a server function compiles to an asyncdispatch
## proc, so its future may already be complete when it returns; the async
## value takes the answer when the event loop runs the future's callbacks
## (`drainPlatformCallbacks`, `poll`), and the page rendered after that
## holds it:
##   - the answer reaches `renderToString`'s HTML;
##   - a server function that raises gives a failed value whose error the
##     page renders;
##   - several values asked in one scope all answer;
##   - a value keyed on a signal asks again when the signal changes, and only
##     the latest question's answer is shown, even when an older call
##     answers last;
##   - a call that really suspends leaves the value loading until the event
##     loop completes it;
##   - a route component reading a value keyed on its route parameter
##     renders the loading boundary's fallback first, and the answer once
##     the server function has answered.
## JS target (the browser): the value follows the server function's promise
## (loading, then ready or failed); a promise that never settles leaves the
## declared placeholder shown.
##
## Already covered elsewhere and not repeated here: the generated client
## URLs and the `fetch` stub (`test_server_functions.nim`), nested routes
## with layouts (`test_ssr_routing.nim`), the boundary's keys and hydration
## (`test_loading_boundary_ssr.nim`), and supersession, refresh and
## disposal of async values in general (`test_async_value.nim`).
##
## Vacuity, per case (each mutation of `isonim/services/async_value` or of
## the page makes the case fail):
##   - "the answer reaches the rendered HTML": an answer that is never
##     written (`settleAnswer` returning at once) leaves the value loading
##     and the HTML without "User 42". Checked: with the future's answer
##     callback returning at once, five of the six C cases and the JS case
##     fail; with the `f.live` check removed from it, the keyed case fails
##     (`val.id` is 1) and the others pass.
##   - "a failing server function": a failure written as an answer (or not
##     at all) leaves `status` not `failed` and no "server error" in the
##     HTML.
##   - "several values": the same, for each of the three values.
##   - "only the latest question": a flight that is not ended when its
##     question is replaced (`f.live` ignored in the future's callback)
##     shows the late answer for 1 (`val.id == 1`).
##   - "a suspended call": an async value that reports `ready` before its
##     answer (status derived without the arrival) fails the `loading`
##     check before the loop runs.
##   - "a route component": a component that does not read the value (or a
##     value not keyed on the parameter) renders "User 7" on neither or
##     both passes.
##   - JS: a promise callback that writes nothing leaves the value loading.
##
## MOCK POLICY (workspace rule: every mock justified in the header). C: none;
## the server functions, asyncdispatch, the renderer and the router are the
## real ones. JS: the promises are made by hand (`pendingUser`) because the
## real server function's client is a `fetch` to a server this test does not
## run; the client itself is tested in `test_server_functions.nim`.

import std/[options, strutils, unittest]
import isonim/core/[signals, owner]
import isonim/services/async_value
import isonim/server/[pragma, rpc]

# ---------------------------------------------------------------------------
# Server functions (both targets)
# ---------------------------------------------------------------------------

type
  User = object
    id: int
    name: string

  Post = object
    id: int
    title: string

proc getUser(id: int): Future[User] {.server.} =
  return User(id: id, name: "User " & $id)

proc getPost(id: int): Future[Post] {.server.} =
  return Post(id: id, title: "Post " & $id)

proc getCount(): Future[int] {.server.} =
  return 42

proc failingFetch(): Future[string] {.server.} =
  raise newException(CatchableError, "server error")

when not defined(js):
  import std/asyncdispatch
  import nim_everywhere/async_compat
  import isonim/ssr/[renderer, escape, loading]
  import isonim/dsl/ui
  import isonim/routing/[match, params, ssr]

  proc settle() =
    ## Runs the event loop until no call is outstanding: what a server does
    ## between asking for a page's data and rendering it.
    drainPlatformCallbacks()
    while hasPendingOperations():
      poll(5)

  proc slowUser(id: int; ms: int): Future[User] {.async.} =
    await sleepAsync(ms)
    return User(id: id, name: "Slow " & $id)

  suite "server functions through async values -- C target (SSR)":
    test "the answer reaches the rendered HTML":
      createRoot do (dispose: proc()):
        let user = createAsync(proc(): int = 42,
                               proc(id: int): Future[User] = getUser(id))
        let count = createAsync(proc(): bool = true,
                                proc(q: bool): Future[int] = getCount())
        settle()
        check user.status == AsyncStatus.ready
        check user.val.name == "User 42"
        check count.ready
        check count.val == 42
        check not user.loading
        let html = renderToString do () -> string:
          ui:
            h1: text user.val.name
            p: text "ID: " & $user.val.id & ", count: " & $count.val
        check "User 42" in html
        check "ID: 42, count: 42" in html
        dispose()

    test "a failing server function gives a failed value the page renders":
      createRoot do (dispose: proc()):
        let r = createAsync(proc(): bool = true,
                            proc(q: bool): Future[string] = failingFetch())
        settle()
        check r.status == AsyncStatus.failed
        check "server error" in r.error
        let html = renderToString do () -> string:
          if r.status == AsyncStatus.failed:
            ui:
              p(class = "error"): text "Error: " & r.error
          else:
            ui:
              p: text r.val
        check "class=\"error\"" in html
        check "Error: server error" in html
        dispose()

    test "several values asked in one scope all answer":
      createRoot do (dispose: proc()):
        let user = createAsync(proc(): int = 10,
                               proc(id: int): Future[User] = getUser(id))
        let post = createAsync(proc(): int = 5,
                               proc(id: int): Future[Post] = getPost(id))
        let count = createAsync(proc(): bool = true,
                                proc(q: bool): Future[int] = getCount())
        settle()
        check user.ready and post.ready and count.ready
        let html = renderToString do () -> string:
          ui:
            tdiv:
              h1: text user.val.name
              h2: text post.val.title
              p: text $count.val
        check "User 10" in html
        check "Post 5" in html
        check ">42<" in html
        dispose()

    test "a keyed value asks again, and only the latest question is shown":
      createRoot do (dispose: proc()):
        let id = createSignal(1)
        var asked: seq[int]
        let r = createAsync(proc(): int = id.val,
                            proc(i: int): Future[User] =
                              asked.add i
                              slowUser(i, (if i == 1: 60 else: 10)))
        check r.loading
        id.val = 2          # the call for 1 is still in flight
        check asked == @[1, 2]
        settle()            # 2 answers at 10 ms, 1 at 60 ms
        check r.ready
        check r.val.id == 2 # the late answer for 1 was dropped
        id.val = 3
        check r.pending     # the answer for 2 stays shown meanwhile
        check r.val.id == 2
        settle()
        check asked == @[1, 2, 3]
        check r.val.name == "Slow 3"
        dispose()

    test "a suspended call stays loading until the event loop completes it":
      createRoot do (dispose: proc()):
        let r = createAsync(proc(): int = 3,
                            proc(i: int): Future[User] = slowUser(i, 20))
        check r.loading
        poll(1)
        check r.loading     # 1 ms in, the call has not answered
        while r.loading:
          poll(5)
        check r.ready
        check r.val.name == "Slow 3"
        dispose()

    test "a route component renders the fallback, then the answer":
      let rp = newRouteParams()
      var user: AsyncValue[User]
      var disposeData: proc()
      createRoot do (dispose: proc()):
        disposeData = dispose
        # The page's data, keyed on the route parameter: nothing is asked
        # until the router has set it.
        user = createAsync(
          proc(): Option[int] =
            let id = rp.get("id").val
            if id.len == 0: none(int) else: some(parseInt(id)),
          proc(id: Option[int]): Future[User] = getUser(id.get))
      check user.status == AsyncStatus.idle
      proc content(): string =
        ui:
          h1: text user.read.name
      proc fallback(): string =
        ui:
          p(class = "loading"): text "Loading"
      proc profile(): string =
        let page = ssrLoading(content, fallback)
        ui:
          tdiv(class = "profile"):
            raw page
      let routes = @[
        SsrRouteEntry(pattern: parsePattern("/users/:id"), component: profile),
      ]
      let first = renderRoute(routes, "/users/7", rp)
      check user.loading
      check "Loading" in first
      check "User 7" notin first
      settle()
      check user.ready
      let second = renderRoute(routes, "/users/7", rp)
      check "User 7" in second
      check "Loading" notin second
      disposeData()

# ---------------------------------------------------------------------------
# JS target
# ---------------------------------------------------------------------------

else:
  import std/asyncjs

  var resolvers: seq[proc(u: User)]
  var rejecters: seq[proc(msg: cstring)]

  proc pendingUser(): Future[User] =
    ## A promise this test settles by hand, standing in for the server
    ## function's `fetch` (see the header).
    var res: proc(u: User)
    var rej: proc(msg: cstring)
    {.emit: """`result` = new Promise((a, b) => {
      `res` = a; `rej` = (m) => b(new Error(m)); });""".}
    resolvers.add res
    rejecters.add rej

  proc tick(): Future[void] =
    newPromise(proc(resolve: proc()) =
      {.emit: "setTimeout(`resolve`, 0);".})

  proc main() {.async.} =
    var r: AsyncValue[User]
    createRoot do (dispose: proc()):
      r = createAsync(proc(): bool = true,
                      proc(q: bool): Future[User] = pendingUser())
    doAssert r.status == AsyncStatus.loading
    resolvers[0](User(id: 9, name: "Nine"))
    await tick()
    doAssert r.status == AsyncStatus.ready
    doAssert r.value.name == "Nine"

    var e: AsyncValue[User]
    createRoot do (dispose: proc()):
      e = createAsync(proc(): bool = true,
                      proc(q: bool): Future[User] = pendingUser())
    rejecters[1](cstring"nope")
    await tick()
    doAssert e.status == AsyncStatus.failed
    doAssert "nope" in e.error

    # A promise that never settles (a response the client dropped as stale)
    # leaves the declared placeholder shown.
    var d: AsyncValue[User]
    createRoot do (dispose: proc()):
      d = createAsync(proc(): bool = true,
                      proc(q: bool): Future[User] = pendingUser(),
                      placeholder = some(User(id: 1, name: "kept")))
    await tick()
    doAssert d.status == AsyncStatus.loading
    doAssert d.value.name == "kept"

    doAssert getUserUrl == "/api/test_server_function_async/getUser"
    echo "[OK] an async value follows the server function's promise (JS)"

  discard main()
