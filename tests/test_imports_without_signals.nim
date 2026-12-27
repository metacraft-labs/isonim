## Values from the services and the keyed list, used from a module that
## imports only the modules that define them: `nim_everywhere/async_compat`
## (for `PlatformFuture`), `isonim/services/async_value` (and
## `isonim/services/streams`, to build a `ServiceStream`),
## `isonim/services/optimistic`, `isonim/core/keyed` and
## `isonim/dsl/components` (with `isonim/core/owner` and
## `isonim/testing/mock_dom` to render into). Not `isonim/core/signals`.
##
## Their procs write signals in generic code that is instantiated from this
## module, so it must compile here although this module sees no signal
## setter. The cases instantiate each such path: for an async value, an
## answer, a failure, a refresh, a local write (`mutate`), a stream's chunk
## and dispose; for an overlay, a guess and its end; for `mapKeyed`, its
## rows; for `indexEach`, its rows (the write happens when a row's item
## changes, but the whole generic body is compiled here either way).
##
## The imports ARE the test: adding `isonim/core/signals` (or a module that
## exports it) here would make it pass whatever the library does.
##
## Runs on the C backends and on JS. Answers are read after a drain of
## platform callbacks, which is when a settled future answers on every
## backend.
##
## NO MOCKS: the services are plain closures returning real futures and a
## real `ServiceStream`. `indexEach` renders into the mock DOM, the test
## renderer every DSL test uses; the code under test is its generic body,
## which does not depend on the renderer.

import std/unittest

import nim_everywhere/async_compat
import isonim/services/async_value
import isonim/services/streams
import isonim/services/optimistic
import isonim/core/keyed
import isonim/core/owner
import isonim/dsl/components
import isonim/testing/mock_dom

suite "an async value, without signals imported":
  test "a future's value: create, refresh, mutate, dispose":
    var calls = 0
    let av = createAsync(
      proc(): string = "q",
      proc(q: string): PlatformFuture[int] =
        inc calls
        newCompletedFuture(calls * 10))
    drainPlatformCallbacks()
    check av.ready
    check av.val == 10
    av.refresh()
    drainPlatformCallbacks()
    check av.ready
    check av.val == 20
    check calls == 2
    av.mutate(7)
    check av.ready
    check av.local
    check av.val == 7
    av.dispose()
    check av.isDisposed

  test "a failed future shows the error, and a refresh recovers":
    var fail = true
    let av = createAsync(
      proc(): string = "q",
      proc(q: string): PlatformFuture[string] =
        if fail: newFailedFuture[string]("no answer")
        else: newCompletedFuture("answer"))
    drainPlatformCallbacks()
    check av.status == AsyncStatus.failed
    check av.error == "no answer"
    fail = false
    av.refresh()
    drainPlatformCallbacks()
    check av.ready
    check av.val == "answer"
    av.dispose()

  test "a stream's value: create, refresh, mutate, dispose":
    var calls = 0
    let av = createAsyncStream(
      proc(): string = "q",
      proc(q: string): ServiceStream[string] =
        inc calls
        let n = calls
        newServiceStream(proc(e: StreamEmitter[string]) =
          e.emit("chunk" & $n)
          e.finish()))
    drainPlatformCallbacks()
    check av.ready
    check av.done
    check av.val == @["chunk1"]
    av.refresh()
    drainPlatformCallbacks()
    check av.val == @["chunk2"]
    av.mutate(@["mine"])
    check av.local
    check av.val == @["mine"]
    av.dispose()
    check av.isDisposed

suite "an overlay and keyed lists, without signals imported":
  test "an overlay: a guess is shown, then reverted":
    let o = createOverlay(proc(): int = 1)
    check o.val == 1
    let g = o.guess(proc(base: int): int = base + 1)
    check o.val == 2
    check o.liveGuesses == 1
    g.revert()
    check o.val == 1
    check o.liveGuesses == 0
    o.dispose()

  test "a keyed list maps its rows":
    let rows = mapKeyed(
      proc(): seq[int] = @[1, 2],
      proc(item: int): int = item,
      proc(item: proc(): int; index: proc(): int): string =
        $item() & "@" & $index())
    check rows() == @["1@0", "2@1"]

  test "an index-keyed list renders its rows":
    createRoot do (dispose: proc()):
      let renderer = MockRenderer()
      let parent = renderer.createElement("ul")
      indexEach(renderer, parent,
        proc(): seq[int] = @[1, 2],
        proc(item: proc(): int, index: int): MockNode =
          let node = renderer.createElement("li")
          renderer.setTextContent(node, $item() & "@" & $index)
          node)
      check parent.children.len == 2
      check parent.children[0].textContent == "1@0"
      check parent.children[1].textContent == "2@1"
      dispose()
