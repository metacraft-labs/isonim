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

proc copyQueue(source: seq[Task]): seq[Task] =
  result = newSeq[Task](source.len)
  for index, task in source:
    result[index] = task

proc flushTasks*() =
  ## Processes pending tasks in priority order.
  ## Call explicitly to run the queued callbacks.
  ##
  ## Each pass iterates a snapshot. ``requestCallback`` appends to the live
  ## queue and sorts it, so walking that queue by index would run the current
  ## callback again when a new task sorts ahead of it, and the trailing
  ## ``setLen(0)`` would then drop the new task. Tasks queued during a pass
  ## land in the emptied queue and run on the next pass of this flush.
  if isPerformingWork: return
  isPerformingWork = true
  try:
    while taskQueue.len > 0:
      let batch = copyQueue(taskQueue)
      taskQueue.setLen(0)
      var index = 0
      try:
        while index < batch.len:
          let task = batch[index]
          if not task.cancelled and task.fn != nil:
            let didTimeout = false  # simplified; real timeout check uses clock
            task.fn(didTimeout)
          inc index
      except CatchableError:
        # The snapshot was removed before the callbacks ran. Put it back,
        # including callbacks that already ran, so a later flush retries the
        # batch, and keep every task this pass queued.
        var restored = copyQueue(batch)
        for task in taskQueue:
          restored.add(task)
        taskQueue = restored
        raise
  finally:
    isPerformingWork = false
