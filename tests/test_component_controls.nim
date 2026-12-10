## The task app's control modules (branded, native, native Android, native
## iOS) and the reactive `task_app.renderApp`, over MockRenderer.
##
## Each control module exports the same component procs; `task_app` picks
## one at compile time. Here every module is driven directly: what each
## control shows for a given state, how it follows the state's signals, and
## which callback each interaction reaches.

import std/[unittest, tables]
import isonim/core/[owner, signals, computation]
import isonim/testing/mock_dom
import isonim/theming/theme
import isonim/layout/layout_engine
import isonim/components/[task_app, branded_controls, native_controls,
                          native_android_controls, native_ios_controls]

proc textContent(r: MockRenderer; node: MockNode): string =
  ## The native control modules read a text field through the renderer,
  ## as the native renderers (UIKit, Android) answer a field's string.
  node.textContent

proc findSpan(node: MockNode; text: string): MockNode =
  if node.kind == mnkElement and node.tag == "span" and
      node.textContent == text:
    return node
  for child in node.children:
    let found = findSpan(child, text)
    if found != nil: return found

proc findTag(node: MockNode; tag: string): MockNode =
  if node.kind == mnkElement and node.tag == tag: return node
  for child in node.children:
    let found = findTag(child, tag)
    if found != nil: return found

type Calls = ref object
  added: seq[string]
  toggled, deleted, cleared: int

proc newCalls(): Calls = Calls()

proc tapNative(button: MockNode) =
  ## A user's tap on a native button: a disabled one (`enabled` is "false")
  ## does not deliver it.
  if button.attributes.getOrDefault("enabled", "true") != "false":
    button.fireEvent("click")

# ---------------------------------------------------------------------------
# Native-style input rows: the text field's string is its text content.
# ---------------------------------------------------------------------------

template checkNativeInputRow(row: MockNode; calls: Calls) =
  let r = MockRenderer()
  let input = row.children[0]
  let addBtn = row.children[1]
  check input.tag == "input"
  check input.attributes["placeholder"] == "New task"
  addBtn.fireEvent("click")
  check calls.added.len == 0
  r.setTextContent(input, "Buy milk")
  addBtn.fireEvent("click")
  check calls.added == @["Buy milk"]
  check input.textContent == ""

suite "Theme selection":
  test "the branded controls activate the branded theme":
    setTheme(nativeTheme())
    branded_controls.initTheme()
    check activeTheme.name == "iso"

  test "the native control modules activate the native theme":
    setTheme(isoTheme())
    native_controls.initTheme()
    check activeTheme.name == "native"
    setTheme(isoTheme())
    native_android_controls.initTheme()
    check activeTheme.name == "native"
    setTheme(isoTheme())
    native_ios_controls.initTheme()
    check activeTheme.name == "native"

suite "Branded controls":
  test "the input row submits the typed value and clears it":
    let r = MockRenderer()
    let calls = newCalls()
    let row = branded_controls.createInputRow[MockRenderer, MockNode](
      r, "New task", proc(text: string) = calls.added.add(text))
    let input = row.children[0]
    let addBtn = row.children[1]
    check input.attributes["placeholder"] == "New task"
    addBtn.fireEvent("click")
    check calls.added.len == 0
    r.setInputValue(input, "Buy milk")
    addBtn.fireEvent("click")
    check calls.added == @["Buy milk"]
    check r.inputValue(input) == ""

  test "the title uses the primary text colour":
    setTheme(isoTheme())
    let title = branded_controls.createTitle[MockRenderer, MockNode](
      MockRenderer(), "Tasks")
    check title.textContent == "Tasks"
    check title.styles["color"] == "#0F172A"

  test "a task row follows its task and routes toggle and delete":
    setTheme(isoTheme())
    createRoot(proc(dispose: proc()) =
      let calls = newCalls()
      let task = createSignal(TaskData(id: 7, text: "Read", completed: false))
      let row = branded_controls.createTaskRow[MockRenderer, MockNode](
        MockRenderer(), proc(): TaskData = task.val,
        proc() = inc(calls.toggled), proc() = inc(calls.deleted))
      let checkbox = row.children[0]
      let mark = checkbox.children[0]
      let label = row.children[1]
      let delBtn = row.children[2]

      check checkbox.styles["background-color"] == "transparent"
      check checkbox.styles["border-color"] == "#E2E8F0"
      check mark.styles["display"] == "none"
      check label.textContent == "Read"
      check label.styles["color"] == "#0F172A"

      task.val = TaskData(id: 7, text: "Read more", completed: true)
      check checkbox.styles["background-color"] == "#6366F1"
      check mark.styles["display"] == "flex"
      check label.textContent == "Read more"
      check label.styles["color"] == "#CBD5E1"

      task.val = TaskData(id: 7, text: "Read more", completed: false)
      check checkbox.styles["background-color"] == "transparent"
      check mark.styles["display"] == "none"

      checkbox.fireEvent("click")
      check calls.toggled == 1
      check calls.deleted == 0
      delBtn.fireEvent("click")
      check calls.toggled == 1
      check calls.deleted == 1
      dispose()
    )

  test "the empty state shows its message":
    let empty = branded_controls.createEmptyState[MockRenderer, MockNode](
      MockRenderer(), "Nothing here")
    check empty.textContent == "Nothing here"

  test "filter labels are sized by length, never below 30":
    createRoot(proc(dispose: proc()) =
      let bar = branded_controls.createFilterBar[MockRenderer, MockNode](
        MockRenderer(), proc(): FilterMode = fmAll, proc(f: FilterMode) = discard)
      check bar.children[0].children[0].styles["width"] == "30px"
      check bar.children[1].children[0].styles["width"] == "54px"
      check bar.children[2].children[0].styles["width"] == "81px"
      dispose()
    )

  test "clear completed is live only while a task is completed":
    setTheme(isoTheme())
    createRoot(proc(dispose: proc()) =
      let calls = newCalls()
      let hasCompleted = createSignal(false)
      let btn = branded_controls.createClearButton[MockRenderer, MockNode](
        MockRenderer(), proc(): bool = hasCompleted.val,
        proc() = inc(calls.cleared))
      let label = btn.children[0]
      check label.styles["color"] == "#CBD5E1"
      btn.fireEvent("click")
      check calls.cleared == 0
      hasCompleted.val = true
      check label.styles["color"] == "#EF4444"
      btn.fireEvent("click")
      check calls.cleared == 1
      dispose()
    )

suite "Native Android controls":
  test "the input row submits the field's text and clears it":
    let calls = newCalls()
    let row = native_android_controls.createInputRow[MockRenderer, MockNode](
      MockRenderer(), "New task", proc(text: string) = calls.added.add(text))
    checkNativeInputRow(row, calls)

  test "a task row follows its task and routes toggle and delete":
    createRoot(proc(dispose: proc()) =
      let calls = newCalls()
      let task = createSignal(TaskData(id: 1, text: "Walk", completed: false))
      let row = native_android_controls.createTaskRow[MockRenderer, MockNode](
        MockRenderer(), proc(): TaskData = task.val,
        proc() = inc(calls.toggled), proc() = inc(calls.deleted))
      let toggle = row.children[0]
      let label = row.children[1]
      check toggle.tag == "switch"
      check toggle.attributes["checked"] == "false"
      check label.textContent == "Walk"
      task.val = TaskData(id: 1, text: "Walk far", completed: true)
      check toggle.attributes["checked"] == "true"
      check label.textContent == "Walk far"
      toggle.fireEvent("click")
      check calls.toggled == 1
      check calls.deleted == 0
      row.children[2].fireEvent("click")
      check calls.toggled == 1
      check calls.deleted == 1
      dispose()
    )

  test "the empty state shows its message":
    let empty = native_android_controls.createEmptyState[MockRenderer, MockNode](
      MockRenderer(), "Nothing here")
    check empty.textContent == "Nothing here"

  test "clear completed acts only while a task is completed":
    createRoot(proc(dispose: proc()) =
      let calls = newCalls()
      let hasCompleted = createSignal(true)
      let btn = native_android_controls.createClearButton[MockRenderer, MockNode](
        MockRenderer(), proc(): bool = hasCompleted.val,
        proc() = inc(calls.cleared))
      check btn.textContent == "Clear Completed"
      check btn.styles["color"] == "#F44336"
      check "enabled" notin btn.attributes
      btn.fireEvent("click")
      check calls.cleared == 1
      hasCompleted.val = false
      check btn.attributes["enabled"] == "false"
      btn.fireEvent("click")
      check calls.cleared == 1
      dispose()
    )

  test "clear completed is enabled again once a task is completed":
    # The app starts with no completed task, so the button starts disabled;
    # each time a task is completed it must be enabled again and clear it.
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      store.addTask("one")
      let btn = native_android_controls.createClearButton[MockRenderer, MockNode](
        MockRenderer(), proc(): bool = store.completedCount.val > 0,
        proc() = store.clearCompleted())
      check btn.attributes["enabled"] == "false"
      store.toggleTask(1)
      check btn.attributes["enabled"] == "true"
      check btn.styles["color"] == "#F44336"
      btn.tapNative()
      check store.tasks.val.len == 0
      check btn.attributes["enabled"] == "false"
      store.addTask("two")
      store.toggleTask(2)
      check btn.attributes["enabled"] == "true"
      btn.tapNative()
      check store.tasks.val.len == 0
      dispose()
    )

suite "Native controls":
  test "the input row submits the field's text and clears it":
    let calls = newCalls()
    let row = native_controls.createInputRow[MockRenderer, MockNode](
      MockRenderer(), "New task", proc(text: string) = calls.added.add(text), nil)
    checkNativeInputRow(row, calls)

  test "the input row takes part in the computed layout":
    let engine = newLayoutEngine()
    let row = native_controls.createInputRow[MockRenderer, MockNode](
      MockRenderer(), "New task", proc(text: string) = discard, engine)
    engine.calculateLayout(300, 100)
    proc box(n: MockNode): LayoutResult =
      engine.getLayout(cast[int64](cast[pointer](n)))
    check box(row).width == 300
    check box(row.children[0]).x == 8
    check box(row.children[0]).width == 228
    check box(row.children[0]).height == 48
    check box(row.children[1]).x == 244
    check box(row.children[1]).width == 48
    engine.freeAll()

  test "a task row shows its task and routes toggle and delete":
    let calls = newCalls()
    let row = native_controls.createTaskRow[MockRenderer, MockNode](
      MockRenderer(), TaskData(id: 3, text: "Cook", completed: true),
      proc() = inc(calls.toggled), proc() = inc(calls.deleted), nil)
    let toggle = row.children[0]
    check toggle.tag == "switch"
    check toggle.attributes["checked"] == "true"
    check row.children[1].textContent == "Cook"
    toggle.fireEvent("click")
    check calls.toggled == 1
    check calls.deleted == 0
    row.children[2].fireEvent("click")
    check calls.toggled == 1
    check calls.deleted == 1
    let open = native_controls.createTaskRow[MockRenderer, MockNode](
      MockRenderer(), TaskData(id: 4, text: "Eat", completed: false),
      proc() = discard, proc() = discard, nil)
    check open.children[0].attributes["checked"] == "false"

  test "only the current filter's segment is selected":
    for current in [fmAll, fmActive, fmCompleted]:
      let bar = native_controls.createFilterBar[MockRenderer, MockNode](
        MockRenderer(), current, proc(f: FilterMode) = discard, nil)
      for i in 0 ..< 3:
        check bar.children[i].attributes["selected"] == $(FilterMode(i) == current)

  test "clear completed is wired only when enabled":
    let calls = newCalls()
    let live = native_controls.createClearButton[MockRenderer, MockNode](
      MockRenderer(), true, proc() = inc(calls.cleared), nil)
    check "enabled" notin live.attributes
    live.fireEvent("click")
    check calls.cleared == 1
    let inert = native_controls.createClearButton[MockRenderer, MockNode](
      MockRenderer(), false, proc() = inc(calls.cleared), nil)
    check inert.attributes["enabled"] == "false"
    inert.fireEvent("click")
    check calls.cleared == 1

suite "Native iOS controls":
  test "the input row submits the field's text and clears it":
    let calls = newCalls()
    let row = native_ios_controls.createInputRow[MockRenderer, MockNode](
      MockRenderer(), "New task", proc(text: string) = calls.added.add(text))
    checkNativeInputRow(row, calls)

  test "a task row follows its task and routes toggle and delete":
    createRoot(proc(dispose: proc()) =
      let calls = newCalls()
      let task = createSignal(TaskData(id: 2, text: "Swim", completed: false))
      let row = native_ios_controls.createTaskRow[MockRenderer, MockNode](
        MockRenderer(), proc(): TaskData = task.val,
        proc() = inc(calls.toggled), proc() = inc(calls.deleted))
      let toggle = row.children[0]
      let label = row.children[1]
      check toggle.attributes["checked"] == "false"
      check label.textContent == "Swim"
      check label.styles["color"] == "#000000"
      task.val = TaskData(id: 2, text: "Swim", completed: true)
      check toggle.attributes["checked"] == "true"
      check label.styles["color"] == "#8E8E93"
      toggle.fireEvent("click")
      check calls.toggled == 1
      check calls.deleted == 0
      row.children[2].fireEvent("click")
      check calls.toggled == 1
      check calls.deleted == 1
      dispose()
    )

  test "the segmented control shows and reports the filter by index":
    createRoot(proc(dispose: proc()) =
      let r = MockRenderer()
      let current = createSignal(fmAll)
      var reported: seq[FilterMode]
      let wrapper = native_ios_controls.createFilterBar[MockRenderer, MockNode](
        r, proc(): FilterMode = current.val,
        proc(f: FilterMode) =
          reported.add f
          current.val = f)
      let seg = wrapper.children[0]
      check seg.tag == "segmented"
      check seg.attributes["segments"] == "All,Active,Completed"
      check seg.attributes["selectedIndex"] == "0"
      for f in [fmActive, fmCompleted, fmAll]:
        current.val = f
        check seg.attributes["selectedIndex"] == $ord(f)
      # The platform control writes the tapped index, then fires click.
      for idx in ["2", "0", "1"]:
        r.setAttribute(seg, "selectedIndex", idx)
        seg.fireEvent("click")
      check reported == @[fmCompleted, fmAll, fmActive]
      check current.val == fmActive
      # An index that does not parse falls back to All.
      r.setAttribute(seg, "selectedIndex", "")
      seg.fireEvent("click")
      check reported[^1] == fmAll
      dispose()
    )

  test "clear completed acts only while a task is completed":
    createRoot(proc(dispose: proc()) =
      let calls = newCalls()
      let hasCompleted = createSignal(true)
      let btn = native_ios_controls.createClearButton[MockRenderer, MockNode](
        MockRenderer(), proc(): bool = hasCompleted.val,
        proc() = inc(calls.cleared))
      check btn.styles["color"] == "#FF3B30"
      check "enabled" notin btn.attributes
      btn.fireEvent("click")
      check calls.cleared == 1
      hasCompleted.val = false
      check btn.styles["color"] == "#8E8E93"
      check btn.attributes["enabled"] == "false"
      btn.fireEvent("click")
      check calls.cleared == 1
      dispose()
    )

  test "clear completed is enabled again once a task is completed":
    # The app starts with no completed task, so the button starts disabled;
    # each time a task is completed it must be enabled again and clear it.
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      store.addTask("one")
      let btn = native_ios_controls.createClearButton[MockRenderer, MockNode](
        MockRenderer(), proc(): bool = store.completedCount.val > 0,
        proc() = store.clearCompleted())
      check btn.styles["color"] == "#8E8E93"
      check btn.attributes["enabled"] == "false"
      store.toggleTask(1)
      check btn.styles["color"] == "#FF3B30"
      check btn.attributes["enabled"] == "true"
      btn.tapNative()
      check store.tasks.val.len == 0
      check btn.attributes["enabled"] == "false"
      store.addTask("two")
      store.toggleTask(2)
      check btn.attributes["enabled"] == "true"
      btn.tapNative()
      check store.tasks.val.len == 0
      dispose()
    )

suite "Reactive task app":
  test "renderApp activates the branded theme and shows title and input":
    setTheme(nativeTheme())
    createRoot(proc(dispose: proc()) =
      let root = renderApp[MockRenderer, MockNode](MockRenderer(), createTaskStore())
      check activeTheme.name == "iso"
      let title = root.children[0]
      check title.textContent == "Tasks"
      check title.styles["color"] == "#0F172A"
      check findTag(root, "input").attributes["placeholder"] == "What needs to be done?"
      dispose()
    )

  test "the filter bar and clear button follow the store":
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      store.addTask("one")
      store.addTask("two")
      let root = renderApp[MockRenderer, MockNode](MockRenderer(), store)
      let pills = findSpan(root, "All").parent.parent.children
      let clearLabel = findSpan(root, "Clear Completed")
      proc highlighted(): seq[bool] =
        for pill in pills:
          result.add pill.styles["background-color"] != "transparent"
      check highlighted() == @[true, false, false]
      check clearLabel.styles["color"] == "#CBD5E1"

      store.setFilter(fmCompleted)
      check highlighted() == @[false, false, true]
      store.setFilter(fmActive)
      check highlighted() == @[false, true, false]

      store.toggleTask(1)
      check clearLabel.styles["color"] == "#EF4444"
      check store.tasks.val.len == 2
      dispose()
    )
