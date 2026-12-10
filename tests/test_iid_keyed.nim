## Keyed reconciliation over the shipped in-memory renderer; a mock DOM is
## justified here to isolate DSL/key propagation. Real browser coverage also
## exercises the typed DOM index, hydration and garbage-collection lifecycle.
import std/[unittest, tables, strutils]
import isonim/core/[owner, signals, computation]
import isonim/dsl/[ui, components, stable_ids]
import isonim/testing/mock_dom

when not defined(isonimStableIds):
  {.error: "this test requires stable ids".}

proc row(r: MockRenderer; item: proc(): string): MockNode =
  ui(r):
    button(onclick = proc() = discard): text item()

suite "keyed structural identities":
  test "reorder, removal and reinsertion preserve the reconcile key":
    createRoot do(dispose: proc()):
      let r = MockRenderer()
      let list = r.createElement("ul")
      let items = createSignal(@["a", "b", "c"])
      forEachKeyed(r, list, proc(): seq[string] = items.val,
        proc(item: proc(): string; index: proc(): int): MockNode = row(r, item))
      check list.children.len == 3
      let a = list.children[0]
      let b = list.children[1]
      let aIid = a.attributes["data-iid"]
      let bIid = b.attributes["data-iid"]
      check aIid.endsWith("#a")
      check bIid.endsWith("#b")
      items.val = @["c", "b", "a"]
      check list.children[2] == a
      check list.children[1] == b
      check list.children[2].attributes["data-iid"] == aIid
      items.val = @["c", "a"]
      items.val = @["b", "c", "a"]
      check list.children[0] != b
      check list.children[0].attributes["data-iid"] == bIid
      check stableKeyPath == ""
      dispose()
  test "nested key scopes are unambiguous and restore on exception":
    withStableKey("a#b"):
      check runtimeIid("root") == "root#a%23b"
      withStableKey("c"):
        check runtimeIid("root") == "root#a%23b#c"
    expect ValueError:
      withStableKey("failure"):
        raise newException(ValueError, "intentional")
    check stableKeyPath == ""
  test "nested instance scopes restore after exceptions":
    let before = runtimeIid("aaaaaaaaaaaa")
    withStableInstance("bbbbbbbbbbbb"):
      let outer = runtimeIid("aaaaaaaaaaaa")
      expect ValueError:
        withStableInstance("cccccccccccc"):
          raise newException(ValueError, "intentional instance failure")
      check runtimeIid("aaaaaaaaaaaa") == outer
    check runtimeIid("aaaaaaaaaaaa") == before

suite "stable id runtime scopes":
  test "the identity hash is FNV-1a 64, its low 60 bits in base32":
    # The published FNV-1a 64 vectors: "" = cbf29ce484222325,
    # "a" = af63dc4c8601ec8c, "foobar" = 85944171f73967e8.
    const empty = stableIid("")
    const a = stableIid("a")
    const foobar = stableIid("foobar")
    check empty == "x4u44scceizf"
    check a == "6y64jsdad3em"
    check foobar == "lfcboh3tsz7i"

  test "form controls are stamped without a handler, other elements are not":
    createRoot do(dispose: proc()):
      let r = MockRenderer()
      let root = ui(r):
        tdiv:
          input()
          select()
          textarea()
          button: text "b"
          span: text "s"
      check "data-iid" notin root.attributes
      for i in 0 .. 3:
        checkpoint root.children[i].tag
        check "data-iid" in root.children[i].attributes
      check "data-iid" notin root.children[4].attributes
      dispose()

  test "a key holding the escape or the separator cannot alias another":
    withStableKey("50%"):
      check runtimeIid("root") == "root#50%25"
    var spelled, escaped: string
    withStableKey("a#b"):
      spelled = runtimeIid("root")
    withStableKey("a%23b"):
      escaped = runtimeIid("root")
    check spelled == "root#a%23b"
    check escaped == "root#a%2523b"
    check spelled != escaped

  test "a captured scope is restored whole after the body":
    var scope: StableIdScope
    withStableInstance("bbbbbbbbbbbb"):
      withStableKey("k"):
        scope = captureStableScope()
    check runtimeIid("root") == "root"
    withStableScope(scope):
      check runtimeIid("root") == "root@bbbbbbbbbbbb#k"
    check runtimeIid("root") == "root"
    check stableKeyPath == ""

  test "each render boundary owns its claims and restores the outer ones":
    # Outside any render nothing is claimed.
    check ssrRuntimeIid("free") == "free"
    check ssrRuntimeIid("free") == "free"
    let outer = beginStableRender()
    check ssrRuntimeIid("x") == "x"
    expect ValueError:
      discard ssrRuntimeIid("x")
    let inner = beginStableRender()
    check ssrRuntimeIid("x") == "x"
    endStableRender(inner)
    expect ValueError:
      discard ssrRuntimeIid("x")
    endStableRender(outer)
    check ssrRuntimeIid("x") == "x"
    check ssrRuntimeIid("x") == "x"

when not defined(js):
  import std/locks
  import isonim/ssr/markers
  var barrierLock: Lock
  var barrierCondition: Cond
  var readyWorkers: int
  var threadResults: array[2, bool]
  proc scopedWorker(index: int) {.thread.} =
    let scope = if index == 0: "aaaaaaaaaaaa" else: "bbbbbbbbbbbb"
    withStableInstance(scope):
      withHydrationKeys(""):
        # Both real threads hold their render/caller scopes concurrently.
        # No timing assumptions or sleeps: the barrier forces overlap.
        acquire(barrierLock)
        inc readyWorkers
        if readyWorkers == 2: broadcast(barrierCondition)
        while readyWorkers < 2: wait(barrierCondition, barrierLock)
        release(barrierLock)
        threadResults[index] = ssrRuntimeIid("cccccccccccc") == "cccccccccccc@" & scope

  suite "native stable-id scope isolation":
    test "concurrent server renders keep separate caller paths and claims":
      initLock(barrierLock)
      initCond(barrierCondition)
      readyWorkers = 0
      var workers: array[2, Thread[int]]
      createThread(workers[0], scopedWorker, 0)
      createThread(workers[1], scopedWorker, 1)
      joinThreads(workers)
      check threadResults == [true, true]
      deinitCond(barrierCondition)
      deinitLock(barrierLock)
