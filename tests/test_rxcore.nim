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

# The behaviour each wrapper promises in its doc comment, checked through
# the public rxcore API only.

suite "rxcore root":
  test "dispose stops the root's effects and runs its cleanups":
    let s = createSignal(0)
    var runs = 0
    var cleaned = 0
    var disposeRoot: proc()
    root proc(dispose: proc()) =
      disposeRoot = dispose
      onCleanup(proc() = inc cleaned)
      effect proc() =
        discard s.val
        inc runs
    check runs == 1
    check cleaned == 0
    disposeRoot()
    check cleaned == 1
    s.val = 1
    check runs == 1

  test "the root's effects outlive its body until dispose":
    let s = createSignal(0)
    var observed: seq[int]
    var disposeRoot: proc()
    root proc(dispose: proc()) =
      disposeRoot = dispose
      effect proc() =
        observed.add s.val
    s.val = 1
    s.val = 2
    check observed == @[0, 1, 2]
    disposeRoot()
    s.val = 3
    check observed == @[0, 1, 2]

  test "a root made under another root ends with it":
    let s = createSignal(0)
    var innerRuns = 0
    var disposeOuter: proc()
    root proc(dispose: proc()) =
      disposeOuter = dispose
      root proc(innerDispose: proc()) =
        effect proc() =
          discard s.val
          inc innerRuns
    check innerRuns == 1
    disposeOuter()
    s.val = 1
    check innerRuns == 1

suite "rxcore effect":
  test "an effect belongs to the root it is made in":
    let s = createSignal(0)
    var runs = 0
    var disposeRoot: proc()
    root proc(dispose: proc()) =
      disposeRoot = dispose
      effect proc() =
        discard s.val
        inc runs
    s.val = 1
    check runs == 2
    disposeRoot()
    s.val = 2
    check runs == 2

suite "rxcore memo":
  test "memo runs its function once per change, however often it is read":
    root proc(dispose: proc()) =
      let s = createSignal(1)
      var computes = 0
      let m = memo(proc(): int =
        inc computes
        s.val + 1)
      check computes == 1
      check m() == 2
      check m() == 2
      check m() == 2
      check computes == 1
      s.val = 5
      check m() == 6
      check m() == 6
      check computes == 2

suite "rxcore createComponent":
  test "a component's body does not subscribe its caller":
    root proc(dispose: proc()) =
      let s = createSignal(0)
      var outerRuns = 0
      var rendered: seq[int]
      effect proc() =
        inc outerRuns
        rendered.add createComponent(
          proc(p: int): int = s.val + p, 100)
      check outerRuns == 1
      check rendered == @[100]
      s.val = 1
      check outerRuns == 1
      check rendered == @[100]

  test "the component runs once, with its props, under the caller's owner":
    root proc(dispose: proc()) =
      let caller = getOwner()
      var calls = 0
      var seenOwner: OwnerBase
      let comp = proc(p: string): string =
        inc calls
        seenOwner = getOwner()
        p & "!"
      let r = createComponent(comp, "hi")
      check r == "hi!"
      check calls == 1
      check seenOwner == caller

suite "rxcore hydration keys":
  setup:
    sharedConfig.context = nil
  teardown:
    sharedConfig.context = nil

  test "outside hydration: not hydrating, and the key is empty":
    check not isHydrating()
    check getHydrationKey() == cstring""
    check getHydrationKey() == cstring""

  test "inside a context: hydrating":
    sharedConfig.context = HydrationContext(id: "", count: 0)
    check isHydrating()

  test "keys are the context id followed by a 1-based count":
    let ctx = HydrationContext(id: "", count: 0)
    sharedConfig.context = ctx
    check getHydrationKey() == cstring"1"
    check getHydrationKey() == cstring"2"
    check ctx.count == 2
    sharedConfig.context = HydrationContext(id: "b0-", count: 0)
    check getHydrationKey() == cstring"b0-1"
    check getHydrationKey() == cstring"b0-2"

  test "the count continues from where the context is":
    let ctx = HydrationContext(id: "p", count: 9)
    sharedConfig.context = ctx
    check getHydrationKey() == cstring"p10"
    check ctx.count == 10

when defined(js):
  import std/jsffi

  suite "rxcore HydrationRegistry":
    test "a new registry is empty":
      let r = newHydrationRegistry()
      check not r.has("1")
      check r.get("1").isUndefined

    test "set, get, has, replace and delete by key":
      let r = newHydrationRegistry()
      let a = newJsObject()
      let b = newJsObject()
      let c = newJsObject()
      r.set("1", a)
      r.set("2", b)
      check r.has("1")
      check r.has("2")
      check not r.has("3")
      check r.get("1") == a
      check r.get("2") == b
      r.set("1", c)
      check r.get("1") == c
      r.delete("1")
      check not r.has("1")
      check r.get("1").isUndefined
      check r.has("2")
      check r.get("2") == b

suite "rxcore splitEffect":
  test "compute is tracked, apply is not, and apply runs at once":
    root proc(dispose: proc()) =
      let a = createSignal(1)
      let x = createSignal(0)
      var applied: seq[int]
      splitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          applied.add v + x.val)
      check applied == @[1]
      x.val = 5
      check applied == @[1]
      a.val = 2
      check applied == @[1, 7]

  test "skipInitial skips only the first apply":
    root proc(dispose: proc()) =
      let a = createSignal(1)
      var applied: seq[int]
      let apply = proc(v: int): EffectCleanup = applied.add v
      splitEffect(proc(): int = a.val, apply, skipInitial = true)
      check applied.len == 0
      a.val = 2
      check applied == @[2]

  test "splitEffect is owned by the root it is made in":
    let a = createSignal(1)
    var applied: seq[int]
    var disposeRoot: proc()
    root proc(dispose: proc()) =
      disposeRoot = dispose
      splitEffect(
        proc(): int = a.val,
        proc(v: int): EffectCleanup =
          applied.add v)
    disposeRoot()
    a.val = 2
    check applied == @[1]

suite "rxcore splitEffectWithErrorArm":
  test "the arm takes compute's error, and apply runs untracked":
    root proc(dispose: proc()) =
      let a = createSignal(1)
      let x = createSignal(0)
      var applied: seq[int]
      var arm: seq[string]
      let compute = proc(): int =
        if a.val == 2: raise newException(ValueError, "compute")
        a.val
      let apply = proc(v: int): EffectCleanup = applied.add v + x.val
      splitEffectWithErrorArm(compute, apply,
                              proc(err: ref CatchableError) = arm.add err.msg)
      check applied == @[1]
      x.val = 5
      check applied == @[1]
      var escaped = false
      try:
        a.val = 2
      except CatchableError:
        escaped = true
      check not escaped
      check arm == @["compute"]
      a.val = 3
      check applied == @[1, 8]

  test "skipInitial is passed through":
    root proc(dispose: proc()) =
      let a = createSignal(1)
      var applied: seq[int]
      let apply = proc(v: int): EffectCleanup = applied.add v
      splitEffectWithErrorArm(proc(): int = a.val, apply,
                              proc(err: ref CatchableError) = discard,
                              skipInitial = true)
      check applied.len == 0
      a.val = 2
      check applied == @[2]
