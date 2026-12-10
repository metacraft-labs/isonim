## Branded task UI (`branded_ui.renderTaskApp`): the parallel Yoga tree it
## builds when given a LayoutEngine, the filter pills, the clear-completed
## button and the theme it activates.
##
## Companion to `test_branded_ui.nim`, which covers the tree over
## MockRenderer without a layout engine.

import std/[unittest, tables]
import isonim/testing/mock_dom
import isonim/components/[task_manager, branded_ui]
import isonim/theming/theme
import isonim/layout/layout_engine

proc layoutOf(engine: LayoutEngine; node: MockNode): LayoutResult =
  engine.getLayout(cast[int64](cast[pointer](node)))

var cleared = 0
var filtered: seq[FilterMode]
var added: seq[string]

proc render(state: TaskAppState; engine: LayoutEngine = nil): MockNode =
  cleared = 0
  filtered = @[]
  added = @[]
  renderTaskApp[MockRenderer, MockNode](MockRenderer(), state,
    proc(text: string) = added.add(text),
    proc(id: int) = discard,
    proc(id: int) = discard,
    proc(f: FilterMode) = filtered.add(f),
    proc() = inc(cleared),
    engine)

proc findSpan(node: MockNode; text: string): MockNode =
  if node.kind == mnkElement and node.tag == "span" and
      node.textContent == text:
    return node
  for child in node.children:
    let found = findSpan(child, text)
    if found != nil: return found

proc filterPills(root: MockNode): seq[MockNode] =
  ## The filter bar is the root's child after the task list / empty state.
  for pill in root.children[3].children:
    result.add pill

suite "Branded UI - layout engine":
  test "every element and text node takes part in the computed layout":
    let state = newTaskAppState()
    state.addTask("Lay me out")
    let engine = newLayoutEngine()
    let root = render(state, engine)
    engine.calculateLayout(400, 800)

    let rootBox = engine.layoutOf(root)
    check rootBox.width == 400
    check rootBox.height == 800

    # Title: inside the root's 16px padding, 40px tall, stretched across.
    let title = root.children[0]
    check title.textContent == "Tasks"
    let titleBox = engine.layoutOf(title)
    check titleBox.x == 16
    check titleBox.y == 16
    check titleBox.width == 368
    check titleBox.height == 40

    # Input row: the input grows, the 48px add button sits at the end.
    let inputRow = root.children[1]
    let input = inputRow.children[0]
    let addBtn = inputRow.children[1]
    check engine.layoutOf(inputRow).y == 56
    check engine.layoutOf(input).x == 8
    check engine.layoutOf(input).width == 296
    check engine.layoutOf(addBtn).x == 312
    check engine.layoutOf(addBtn).width == 48

    # Text nodes are laid out too: the "+" glyph keeps its 28px box.
    let plus = addBtn.children[0]
    check plus.kind == mnkText
    check engine.layoutOf(plus).width == 28
    check engine.layoutOf(plus).height == 28
    engine.freeAll()

  test "the empty-state message is centred in the free space":
    let engine = newLayoutEngine()
    let root = render(newTaskAppState(), engine)
    engine.calculateLayout(400, 800)
    let empty = root.children[2]
    let message = empty.children[0]
    check message.textContent == "No tasks yet.\nTap + to add one."
    let emptyBox = engine.layoutOf(empty)
    let messageBox = engine.layoutOf(message)
    check messageBox.width == 300
    check messageBox.x == (emptyBox.width - 300) / 2
    engine.freeAll()

suite "Branded UI - filter pills":
  test "only the current filter's pill is highlighted":
    setTheme(isoTheme())
    for current in [fmAll, fmActive, fmCompleted]:
      let state = newTaskAppState()
      state.filter = current
      let pills = filterPills(render(state))
      check pills.len == 3
      for i, pill in pills:
        let text = pill.children[0]
        if FilterMode(i) == current:
          check pill.styles.getOrDefault("background-color") == "#6366F1"
          check text.styles["color"] == "#FFFFFF"
        else:
          check "background-color" notin pill.styles
          check text.styles["color"] == "#64748B"

  test "each pill reports its own filter":
    let pills = filterPills(render(newTaskAppState()))
    for i in [2, 0, 1]:
      pills[i].fireEvent("click")
    check filtered == @[fmCompleted, fmAll, fmActive]

  test "pill labels are sized by length, never below 30":
    let pills = filterPills(render(newTaskAppState()))
    check pills[0].children[0].text == "All"
    check pills[0].children[0].styles["width"] == "30"
    check pills[1].children[0].styles["width"] == "54"
    check pills[2].children[0].styles["width"] == "81"

suite "Branded UI - clear completed":
  test "with a completed task the button is live and clears":
    setTheme(isoTheme())
    let state = newTaskAppState()
    state.addTask("open")
    state.addTask("done")
    state.toggleTask(2)
    let label = findSpan(render(state), "Clear Completed")
    check label != nil
    check label.styles["color"] == "#EF4444"
    label.parent.fireEvent("click")
    check cleared == 1

  test "with only active tasks the button is greyed out and inert":
    setTheme(isoTheme())
    let state = newTaskAppState()
    state.addTask("open")
    state.addTask("also open")
    let label = findSpan(render(state), "Clear Completed")
    check label != nil
    check label.styles["color"] == "#CBD5E1"
    label.parent.fireEvent("click")
    check cleared == 0

suite "Branded UI - adding a task":
  test "the add button calls back only when something was typed":
    let r = MockRenderer()
    let root = render(newTaskAppState())
    let inputRow = root.children[1]
    let input = inputRow.children[0]
    let addBtn = inputRow.children[1]
    addBtn.fireEvent("click")
    check added.len == 0
    r.setInputValue(input, "Plant trees")
    addBtn.fireEvent("click")
    check added == @["Plant trees"]
    check r.inputValue(input) == ""
    addBtn.fireEvent("click")
    check added == @["Plant trees"]

suite "Branded UI - theme":
  test "rendering activates the branded theme":
    setTheme(nativeTheme())
    let root = render(newTaskAppState())
    check activeTheme.name == "iso"
    check root.styles["background-color"] == "#F8FAFC"
    check root.children[0].styles["color"] == "#0F172A"
