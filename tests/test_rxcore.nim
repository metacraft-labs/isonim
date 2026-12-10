import unittest
import std/tables
import isonim/rxcore
import isonim/testing/mock_dom

suite "rxcore API":
  test "root creates reactive root":
    var disposed = false
    root proc(dispose: proc()) =
      dispose()
      disposed = true
    check disposed == true

  test "effect tracks and re-runs":
    root proc(dispose: proc()) =
      let s = createSignal(0)
      var observed = -1
      effect do:
        observed = s.val
      check observed == 0
      s.val = 5
      check observed == 5

  test "memo creates cached accessor":
    root proc(dispose: proc()) =
      let s = createSignal(3)
      let doubled = memo(proc(): int = s.val * 2)
      check doubled() == 6
      s.val = 10
      check doubled() == 20

  test "createComponent invokes under untrack":
    root proc(dispose: proc()) =
      let s = createSignal(0)

      type Props = object
        value: int

      let result = createComponent(
        proc(p: Props): string =
          # Reading a signal here should NOT create a dependency
          # on the parent computation (because createComponent uses untrack)
          return "component:" & $p.value,
        Props(value: 42)
      )
      check result == "component:42"

  test "mergeProps returns overrides":
    type MyProps = object
      x: int
      y: string
    let base = MyProps(x: 1, y: "hello")
    let over = MyProps(x: 2, y: "world")
    let merged = mergeProps(base, over)
    check merged.x == 2
    check merged.y == "world"

suite "MockRenderer":
  test "createElement creates element node":
    let r = MockRenderer()
    let el = r.createElement("div")
    check el.kind == mnkElement
    check el.tag == "div"

  test "createTextNode creates text node":
    let r = MockRenderer()
    let t = r.createTextNode("hello")
    check t.kind == mnkText
    check t.text == "hello"

  test "appendChild builds tree":
    let r = MockRenderer()
    let parent = r.createElement("div")
    let child1 = r.createElement("span")
    let child2 = r.createTextNode("text")
    r.appendChild(parent, child1)
    r.appendChild(parent, child2)
    check parent.children.len == 2
    check parent.children[0] == child1
    check parent.children[1] == child2
    check child1.parent == parent

  test "insertBefore inserts at correct position":
    let r = MockRenderer()
    let parent = r.createElement("div")
    let first = r.createElement("first")
    let last = r.createElement("last")
    let middle = r.createElement("middle")
    r.appendChild(parent, first)
    r.appendChild(parent, last)
    r.insertBefore(parent, middle, last)
    check parent.children[0] == first
    check parent.children[1] == middle
    check parent.children[2] == last

  test "removeChild removes node":
    let r = MockRenderer()
    let parent = r.createElement("div")
    let child = r.createElement("span")
    r.appendChild(parent, child)
    check parent.children.len == 1
    r.removeChild(parent, child)
    check parent.children.len == 0
    check child.parent == nil

  test "setAttribute and removeAttribute":
    let r = MockRenderer()
    let el = r.createElement("div")
    r.setAttribute(el, "class", "container")
    check el.attributes["class"] == "container"
    r.removeAttribute(el, "class")
    check "class" notin el.attributes

  test "setStyle":
    let r = MockRenderer()
    let el = r.createElement("div")
    r.setStyle(el, "color", "red")
    check el.styles["color"] == "red"

  test "addEventListener and fireEvent":
    let r = MockRenderer()
    let btn = r.createElement("button")
    var clicked = false
    r.addEventListener(btn, "click", proc() = clicked = true)
    check clicked == false
    btn.fireEvent("click")
    check clicked == true

  test "firstChild and nextSibling navigation":
    let r = MockRenderer()
    let parent = r.createElement("div")
    let a = r.createElement("a")
    let b = r.createElement("b")
    let c = r.createElement("c")
    r.appendChild(parent, a)
    r.appendChild(parent, b)
    r.appendChild(parent, c)
    check r.firstChild(parent) == a
    check r.nextSibling(a) == b
    check r.nextSibling(b) == c
    check r.nextSibling(c) == nil

  test "textContent helper":
    let r = MockRenderer()
    let container = r.createElement("div")
    let span = r.createElement("span")
    let t1 = r.createTextNode("hello ")
    let t2 = r.createTextNode("world")
    r.appendChild(span, t1)
    r.appendChild(container, span)
    r.appendChild(container, t2)
    check container.textContent == "hello world"

  test "setTextContent on element replaces children":
    let r = MockRenderer()
    let container = r.createElement("div")
    let child = r.createElement("span")
    r.appendChild(container, child)
    check container.children.len == 1
    r.setTextContent(container, "replaced")
    check container.children.len == 1
    check container.children[0].kind == mnkText
    check container.children[0].text == "replaced"

suite "rxcore + MockRenderer integration":
  test "reactive text update via effect":
    let r = MockRenderer()
    root proc(dispose: proc()) =
      let name = createSignal("world")
      let container = r.createElement("div")
      let textNode = r.createTextNode("")
      r.appendChild(container, textNode)

      effect do:
        r.setTextContent(textNode, "hello " & name.val)

      check textNode.text == "hello world"
      name.val = "IsoNim"
      check textNode.text == "hello IsoNim"

  test "reactive attribute update via effect":
    let r = MockRenderer()
    root proc(dispose: proc()) =
      let cls = createSignal("primary")
      let el = r.createElement("div")

      effect do:
        r.setAttribute(el, "class", cls.val)

      check el.attributes["class"] == "primary"
      cls.val = "secondary"
      check el.attributes["class"] == "secondary"

  test "memo-driven rendering":
    let r = MockRenderer()
    root proc(dispose: proc()) =
      let count = createSignal(0)
      let label = memo(proc(): string = "Count: " & $count.val)
      let el = r.createElement("span")
      let textNode = r.createTextNode("")
      r.appendChild(el, textNode)

      effect do:
        r.setTextContent(textNode, label())

      check textNode.text == "Count: 0"
      count.val = 42
      check textNode.text == "Count: 42"

suite "rxcore re-exports":
  # Renderers import only rxcore, so every core proc and type it re-exports
  # is part of the seam: each is used here through `import isonim/rxcore`
  # alone.
  test "owner API: createDetachedRoot, onCleanup, getOwner, runWithOwner, OwnerBase":
    var cleaned = 0
    var outerDispose: proc()
    var captured: OwnerBase
    createRoot proc(dispose: proc()) =
      outerDispose = dispose
      captured = getOwner()
      createDetachedRoot proc(detachedDispose: proc()) =
        onCleanup(proc() = inc cleaned)
    check captured != nil
    outerDispose()
    check cleaned == 0  # a detached root is not disposed with its creator
    var ranUnder: OwnerBase
    runWithOwner(captured, proc() = ranUnder = getOwner())
    check ranUnder == captured

  test "signal API: update":
    let s = createSignal(2)
    s.update(proc(prev: int): int = prev * 10)
    check s.val == 20

  test "computation API: createEffect, createRenderEffect, createMemo":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var memoRuns = 0
      discard createMemo(proc(): int =
        inc memoRuns
        s.val + 1)
      var seenEffect, seenRender = 0
      createEffect(proc() = seenEffect = s.val)
      createRenderEffect(proc() = seenRender = s.val)
      check memoRuns == 1
      check seenEffect == 1
      check seenRender == 1
      s.val = 4
      check memoRuns == 2
      check seenEffect == 4
      check seenRender == 4

  test "batch API: batch and untrack":
    root proc(dispose: proc()) =
      let a = createSignal(0)
      let b = createSignal(0)
      var runs = 0
      effect proc() =
        discard a.val
        discard untrack(proc(): int = b.val)
        inc runs
      check runs == 1
      batch proc() =
        a.val = 1
        a.val = 2
      check runs == 2  # one run for the whole batch
      b.val = 1
      check runs == 2  # an untracked read does not subscribe

  test "split effect types: EffectCleanup and ErrorHandler":
    var handled: ref CatchableError
    let handler: ErrorHandler = proc(err: ref CatchableError) = handled = err
    let cleanup: EffectCleanup = proc() = discard
    root proc(dispose: proc()) =
      splitEffectWithErrorArm(
        proc(): int = raise newException(ValueError, "typed"),
        proc(v: int): EffectCleanup = cleanup,
        handler)
    check handled != nil
    check handled.msg == "typed"

suite "rxcore root":
  test "dispose stops the effects created in the root":
    let s = createSignal(0)
    var runs = 0
    var disposeIt: proc()
    root proc(dispose: proc()) =
      disposeIt = dispose
      effect proc() =
        discard s.val
        inc runs
    check runs == 1
    s.val = 1
    check runs == 2
    disposeIt()
    s.val = 2
    check runs == 2

  test "the root is the current owner while fn runs":
    var inside: OwnerBase
    root proc(dispose: proc()) =
      inside = getOwner()
    check inside != nil
    check getOwner() == nil

  test "a root created under another root is disposed with it":
    let s = createSignal(0)
    var runs = 0
    var cleaned = 0
    var outerDispose: proc()
    root proc(dispose: proc()) =
      outerDispose = dispose
      root proc(innerDispose: proc()) =
        onCleanup(proc() = inc cleaned)
        effect proc() =
          discard s.val
          inc runs
    s.val = 1
    check runs == 2
    check cleaned == 0
    outerDispose()
    check cleaned == 1
    s.val = 2
    check runs == 2

suite "rxcore effect":
  test "an effect belongs to the current owner and ends with it":
    let s = createSignal(0)
    var runs = 0
    var disposeIt: proc()
    root proc(dispose: proc()) =
      disposeIt = dispose
      root proc(inner: proc()) =
        effect proc() =
          discard s.val
          inc runs
    disposeIt()
    s.val = 1
    check runs == 1

  test "an effect created by an effect is disposed when its creator re-runs":
    let outer = createSignal(0)
    let inner = createSignal(0)
    var innerRuns = 0
    root proc(dispose: proc()) =
      effect proc() =
        discard outer.val
        effect proc() =
          discard inner.val
          inc innerRuns
      check innerRuns == 1
      outer.val = 1  # disposes the first inner effect, creates a second
      check innerRuns == 2
      inner.val = 1  # only the live inner effect runs
      check innerRuns == 3

suite "rxcore memo":
  test "the accessor caches: fn runs once per change, not per read":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var computes = 0
      let m = memo(proc(): int =
        inc computes
        s.val * 3)
      check computes == 1
      check m() == 3
      check m() == 3
      check computes == 1
      s.val = 2
      check m() == 6
      check m() == 6
      check computes == 2

  test "an unchanged value does not re-run readers":
    root proc(dispose: proc()) =
      let s = createSignal(0)
      let parity = memo(proc(): int = s.val mod 2)
      var runs = 0
      effect proc() =
        discard parity()
        inc runs
      check runs == 1
      s.val = 2  # parity stays 0
      check runs == 1
      s.val = 3
      check runs == 2

  test "the memo ends with its owner":
    let s = createSignal(0)
    var computes = 0
    var disposeIt: proc()
    root proc(dispose: proc()) =
      disposeIt = dispose
      discard memo(proc(): int =
        inc computes
        s.val)
    check computes == 1
    s.val = 1
    check computes == 2
    disposeIt()
    s.val = 2
    check computes == 2

suite "rxcore createComponent":
  test "a signal read in the component body does not subscribe the caller":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var parentRuns = 0
      var rendered = 0
      effect proc() =
        inc parentRuns
        rendered = createComponent(proc(p: int): int = s.val + p, 10)
      check parentRuns == 1
      check rendered == 11
      s.val = 2
      check parentRuns == 1

  test "what the component creates belongs to the caller's owner":
    let s = createSignal(0)
    var runs = 0
    var disposeIt: proc()
    root proc(dispose: proc()) =
      disposeIt = dispose
      discard createComponent(proc(p: int): int =
        effect proc() =
          discard s.val
          inc runs
        p, 0)
    s.val = 1
    check runs == 2
    disposeIt()
    s.val = 2
    check runs == 2

suite "rxcore hydration key":
  # `sharedConfig` is global: every test leaves it as it found it (nil).
  test "not hydrating without a context":
    check sharedConfig.context == nil
    check isHydrating() == false
    check getHydrationKey() == cstring""
    check isHydrating() == false

  test "keys are the context id followed by a 1-based count":
    let ctx = HydrationContext(id: "b2-", count: 0)
    sharedConfig.context = ctx
    try:
      check isHydrating() == true
      check $getHydrationKey() == "b2-1"
      check $getHydrationKey() == "b2-2"
      check ctx.count == 2
      check $getHydrationKey() == "b2-3"
    finally:
      sharedConfig.context = nil
    check isHydrating() == false

  test "the page context has an empty id and continues its count":
    sharedConfig.context = HydrationContext(id: "", count: 4)
    try:
      check $getHydrationKey() == "5"
      check sharedConfig.context.count == 5
    finally:
      sharedConfig.context = nil

when defined(js):
  import std/jsffi

  suite "rxcore hydration registry (JS)":
    test "set, get, has and delete by key":
      let reg = newHydrationRegistry()
      let a = newJsObject()
      let b = newJsObject()
      check reg.has(cstring"1") == false
      check isUndefined(reg.get(cstring"1"))
      reg.set(cstring"1", a)
      reg.set(cstring"2", b)
      check reg.has(cstring"1")
      check reg.get(cstring"1") == a
      check reg.get(cstring"2") == b
      check reg.map["size"].to(int) == 2
      reg.set(cstring"1", b)  # replaces
      check reg.get(cstring"1") == b
      check reg.map["size"].to(int) == 2
      reg.delete(cstring"1")
      check reg.has(cstring"1") == false
      check isUndefined(reg.get(cstring"1"))
      check reg.has(cstring"2")
      check reg.map["size"].to(int) == 1

    test "each registry has its own map":
      let r1 = newHydrationRegistry()
      let r2 = newHydrationRegistry()
      r1.set(cstring"k", newJsObject())
      check r1.has(cstring"k")
      check r2.has(cstring"k") == false

suite "rxcore splitEffect":
  test "apply runs with compute's value at creation and on each change":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var applied: seq[int]
      splitEffect(proc(): int = s.val * 2,
                  proc(v: int): EffectCleanup =
                    applied.add v
                    nil)
      check applied == @[2]
      s.val = 3
      check applied == @[2, 6]

  test "skipInitial: apply waits for the first change":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var computes = 0
      var applied: seq[int]
      splitEffect(proc(): int =
                    inc computes
                    s.val,
                  proc(v: int): EffectCleanup =
                    applied.add v
                    nil,
                  skipInitial = true)
      check computes == 1  # compute runs and subscribes
      check applied.len == 0
      s.val = 2
      check applied == @[2]

  test "explicit skipInitial = false applies at creation":
    root proc(dispose: proc()) =
      var applied = 0
      splitEffect(proc(): int = 7,
                  proc(v: int): EffectCleanup =
                    applied = v
                    nil,
                  skipInitial = false)
      check applied == 7

  test "apply's cleanup runs before the next apply and on disposal":
    let s = createSignal(1)
    var log: seq[string]
    var disposeIt: proc()
    root proc(dispose: proc()) =
      disposeIt = dispose
      splitEffect(proc(): int = s.val,
                  proc(v: int): EffectCleanup =
                    log.add "apply " & $v
                    result = proc() = log.add "cleanup " & $v)
    check log == @["apply 1"]
    s.val = 2
    check log == @["apply 1", "cleanup 1", "apply 2"]
    disposeIt()
    check log == @["apply 1", "cleanup 1", "apply 2", "cleanup 2"]

  test "apply runs untracked":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      let other = createSignal(0)
      var applies = 0
      splitEffect(proc(): int = s.val,
                  proc(v: int): EffectCleanup =
                    discard other.val
                    inc applies
                    nil)
      check applies == 1
      other.val = 1
      check applies == 1
      s.val = 2
      check applies == 2

suite "rxcore splitEffectWithErrorArm":
  test "an error raised by compute goes to the arm, and apply does not run":
    root proc(dispose: proc()) =
      let s = createSignal(0)
      var errors: seq[string]
      var applied: seq[int]
      splitEffectWithErrorArm(
        proc(): int =
          if s.val == 1: raise newException(ValueError, "bad " & $s.val)
          s.val,
        proc(v: int): EffectCleanup =
          applied.add v
          nil,
        proc(err: ref CatchableError) = errors.add err.msg)
      check applied == @[0]
      check errors.len == 0
      s.val = 1
      check errors == @["bad 1"]
      check applied == @[0]
      s.val = 2
      check applied == @[0, 2]

  test "skipInitial with an arm: apply waits for the first change":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var applied: seq[int]
      splitEffectWithErrorArm(
        proc(): int = s.val,
        proc(v: int): EffectCleanup =
          applied.add v
          nil,
        proc(err: ref CatchableError) = discard,
        skipInitial = true)
      check applied.len == 0
      s.val = 5
      check applied == @[5]

  test "without skipInitial an arm's effect applies at creation":
    root proc(dispose: proc()) =
      var applied = 0
      splitEffectWithErrorArm(
        proc(): int = 9,
        proc(v: int): EffectCleanup =
          applied = v
          nil,
        proc(err: ref CatchableError) = discard)
      check applied == 9
