## Cooperative task scheduler for IsoNim.
## Port of SolidJS scheduler.ts.
##
## Uses the pluggable Clock from clock.nim for time-based scheduling.

import std/algorithm
import clock

type
  Task* = ref object
    id*: int
    fn*: proc(didTimeout: bool)
    startTime*: float64
    expirationTime*: float64
    cancelled*: bool

var taskQueue {.threadvar.}: seq[Task]
var nextTaskId {.threadvar.}: int
var isPerformingWork {.threadvar.}: bool

proc requestCallback*(fn: proc(didTimeout: bool); timeoutMs: float64 = 5000.0): Task =
  ## Schedules a task with optional timeout.
  ## Returns a Task handle for cancellation.
  let clock = currentClock
  let startTime = if clock != nil: clock.now() else: 0.0

  inc nextTaskId
  let task = Task(
    id: nextTaskId,
    fn: fn,
    startTime: startTime,
    expirationTime: startTime + timeoutMs,
    cancelled: false
  )
  taskQueue.add(task)
  # Sort by expiration time (earlier deadlines first)
  taskQueue.sort(proc(a, b: Task): int = cmp(a.expirationTime, b.expirationTime))
  return task

proc cancelCallback*(task: Task) =
  ## Cancels a scheduled task.
  task.cancelled = true
  task.fn = nil

proc byExpiration(a, b: Task): int = cmp(a.expirationTime, b.expirationTime)

proc flushTasks*() =
  ## Processes all pending tasks in priority order.
  ## Call explicitly to run the queued callbacks.
  ##
  ## Each task runs at most once per flush. A task that a callback queues
  ## joins the pending tasks and runs in the same flush, at its place in
  ## expiration order, so one that expires before the remaining tasks runs
  ## before them. The task about to run is taken off the queue first:
  ## ``requestCallback`` sorts the queue, and a task left on it could be
  ## moved under the loop's position, run again and push a new task off
  ## the end.
  ##
  ## If a callback raises, every task this flush took off the queue goes
  ## back on it, together with the tasks still pending, so the next flush
  ## runs them all again.
  if isPerformingWork: return
  isPerformingWork = true
  var taken: seq[Task]
  var completed = false
  try:
    while taskQueue.len > 0:
      let task = taskQueue[0]
      taskQueue.delete(0)
      taken.add(task)
      if not task.cancelled and task.fn != nil:
        let didTimeout = false  # simplified; real timeout check uses clock
        task.fn(didTimeout)
    completed = true
  finally:
    if not completed:
      taskQueue = taken & taskQueue
      taskQueue.sort(byExpiration)
    isPerformingWork = false
