## Task manager state: the plain `TaskAppState`, the signal-based `TaskStore`
## and the predefined snapshot scenarios.
##
## These are the data the task app's renderers draw, so each operation is
## checked for what it leaves behind: ids, completion, filters and counts.

import std/unittest
import isonim/core/[owner, signals, computation]
import isonim/components/[task_manager, scenarios]

proc texts(tasks: seq[TaskData]): seq[string] =
  for t in tasks: result.add t.text

proc ids(tasks: seq[TaskData]): seq[int] =
  for t in tasks: result.add t.id

proc completedTexts(tasks: seq[TaskData]): seq[string] =
  for t in tasks:
    if t.completed: result.add t.text

suite "TaskAppState":
  test "a new state is empty, shows all tasks and numbers tasks from 1":
    let state = newTaskAppState()
    check state.tasks.len == 0
    check state.filter == fmAll
    state.addTask("first")
    state.addTask("second")
    state.addTask("third")
    check state.tasks == @[
      TaskData(id: 1, text: "first", completed: false),
      TaskData(id: 2, text: "second", completed: false),
      TaskData(id: 3, text: "third", completed: false)]

  test "an empty text adds no task and uses no id":
    let state = newTaskAppState()
    state.addTask("")
    check state.tasks.len == 0
    state.addTask("real")
    check state.tasks == @[TaskData(id: 1, text: "real", completed: false)]

  test "ids are not reused after a delete":
    let state = newTaskAppState()
    state.addTask("a")
    state.addTask("b")
    state.deleteTask(2)
    state.addTask("c")
    check state.tasks.ids == @[1, 3]

  test "toggling flips only the named task, and back":
    let state = newTaskAppState()
    state.addTask("a")
    state.addTask("b")
    state.toggleTask(2)
    check not state.tasks[0].completed
    check state.tasks[1].completed
    state.toggleTask(2)
    check not state.tasks[1].completed
    state.toggleTask(99)  # no such task: nothing changes
    check state.tasks.completedTexts.len == 0

  test "filters and counts follow completion":
    let state = newTaskAppState()
    for t in ["a", "b", "c"]: state.addTask(t)
    state.toggleTask(2)
    check state.activeCount() == 2
    check state.completedCount() == 1
    check state.filteredTasks().texts == @["a", "b", "c"]
    state.filter = fmActive
    check state.filteredTasks().texts == @["a", "c"]
    state.filter = fmCompleted
    check state.filteredTasks().texts == @["b"]

  test "counts of an all-active list":
    let state = newTaskAppState()
    state.addTask("a")
    state.addTask("b")
    check state.activeCount() == 2
    check state.completedCount() == 0

  test "delete and clear completed keep the other tasks in order":
    let state = newTaskAppState()
    for t in ["a", "b", "c", "d"]: state.addTask(t)
    state.toggleTask(1)
    state.toggleTask(3)
    state.deleteTask(4)
    check state.tasks.texts == @["a", "b", "c"]
    state.clearCompleted()
    check state.tasks == @[TaskData(id: 2, text: "b", completed: false)]

suite "TaskStore":
  test "a new store is empty, shows all tasks and numbers tasks from 1":
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      check store.tasks.val.len == 0
      check store.filter.val == fmAll
      check store.filteredTasks.val.len == 0
      store.addTask("first")
      store.addTask("")
      store.addTask("second")
      check store.tasks.val == @[
        TaskData(id: 1, text: "first", completed: false),
        TaskData(id: 2, text: "second", completed: false)]
      dispose()
    )

  test "toggle flips only the named task, and back":
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      for t in ["a", "b", "c"]: store.addTask(t)
      store.toggleTask(2)
      check store.tasks.val.completedTexts == @["b"]
      store.toggleTask(2)
      check store.tasks.val.completedTexts.len == 0
      check store.tasks.val.texts == @["a", "b", "c"]
      dispose()
    )

  test "delete removes only the named task":
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      for t in ["a", "b", "c"]: store.addTask(t)
      store.deleteTask(2)
      check store.tasks.val.ids == @[1, 3]
      store.addTask("d")
      check store.tasks.val.ids == @[1, 3, 4]
      dispose()
    )

  test "clear completed keeps the active tasks":
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      for t in ["a", "b", "c"]: store.addTask(t)
      store.toggleTask(1)
      store.toggleTask(3)
      store.clearCompleted()
      check store.tasks.val == @[TaskData(id: 2, text: "b", completed: false)]
      dispose()
    )

  test "the filtered list and the counts follow the tasks and the filter":
    createRoot(proc(dispose: proc()) =
      let store = createTaskStore()
      for t in ["a", "b", "c"]: store.addTask(t)
      check store.activeCount.val == 3
      check store.completedCount.val == 0
      store.toggleTask(2)
      check store.activeCount.val == 2
      check store.completedCount.val == 1
      check store.filteredTasks.val.texts == @["a", "b", "c"]
      store.setFilter(fmActive)
      check store.filter.val == fmActive
      check store.filteredTasks.val.texts == @["a", "c"]
      store.setFilter(fmCompleted)
      check store.filter.val == fmCompleted
      check store.filteredTasks.val.texts == @["b"]
      store.toggleTask(1)
      check store.filteredTasks.val.texts == @["a", "b"]
      store.setFilter(fmAll)
      check store.filteredTasks.val.texts == @["a", "b", "c"]
      dispose()
    )

suite "Scenarios":
  test "empty":
    let s = emptyScenario()
    check s.tasks.len == 0
    check s.filter == fmAll

  test "three tasks, none completed":
    let s = threeTasksScenario()
    check s.tasks.texts == @["Buy groceries", "Walk the dog", "Read a book"]
    check s.completedCount() == 0
    check s.filter == fmAll

  test "one completed: the first task":
    let s = oneCompletedScenario()
    check s.tasks.completedTexts == @["Buy groceries"]
    check s.tasks.len == 3

  test "all completed":
    let s = allCompletedScenario()
    check s.tasks.len == 3
    check s.activeCount() == 0

  test "filtered active and filtered completed":
    let active = filteredActiveScenario()
    check active.filter == fmActive
    check active.filteredTasks().texts == @["Walk the dog", "Read a book"]
    let completed = filteredCompletedScenario()
    check completed.filter == fmCompleted
    check completed.filteredTasks().texts == @["Buy groceries"]

  test "many tasks: twenty, with tasks 2, 5 and 10 completed":
    let s = manyTasksScenario()
    check s.tasks.len == 20
    check s.tasks[0].text == "Task 1"
    check s.tasks[19].text == "Task 20"
    check s.tasks.completedTexts == @["Task 2", "Task 5", "Task 10"]
