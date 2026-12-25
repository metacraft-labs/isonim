## When the editor reads the selection again after a read left values out.
##
## A read of the preview at rest leaves out what a state rule may change while
## a running transition or animation depends on that rule
## (`PropertyInfo.unmeasured`; `holdAtRest` in `views/component_edit`). Editor
## spec "Visual box model": the selection is read again once the transitions
## and animations that kept those values out have ended; where one of them
## does not end by itself, the inspector offers Read again.
##
## This is the decision only. What the preview knows -- when an animation
## ends, whether a draft or a drag is open, how to read -- comes through
## `RereadSource`, which the preview bridge fills in. Nothing polls: an ending
## is an event of the animation, a deferral ends at an event of the user or of
## the write pipeline, and the one timer that waits runs once per read.
##
## What the inspector shows need not come from a read: undo, redo, Revert and
## Discard put back an element as an earlier read left it, and an edit builds
## on one. So the inspector says what it shows (`shows`), and one rule covers
## every such path: while a value not measured is shown, a read is awaited or
## Read again is offered.
##
## And one press of Read again is one attempt, which ends: with a read, or
## with the reason and the button. A read of the last read's element that
## cannot be made goes on to the views' `lookUps`, each of which has its
## preview find the selection anew; one something holds back answers after
## `RereadHeldMs` and is still made when that is over.

import isonim/core/nondet as nondet
import isonim/core/[signals, batch]

const
  MaxAutomaticRereads* = 3
    ## How many reads in a row the editor makes by itself while each leaves
    ## values out again (a page that starts its transition again whenever it
    ## ends). After them it offers Read again; a read the user asks for, or
    ## another selection, starts the count again.
  RereadOverdueMs* = 1000.0
    ## How long after the time the last awaited animation should have ended
    ## Read again is offered as well: the page paused it or moved it back.
  RereadHeldMs* = 5000.0
    ## How long a read may be held back by something open or an edit being
    ## written before Read again is offered, or a press of it answered.

type
  RereadSource* = ref object
    ## The preview document one read was made in, for as long as that read's
    ## values are shown.
    read*: proc(): bool {.closure.}
      ## Reads the same element again and reports it with `noteRead`; one
      ## that cannot be made reports nothing.
    blocked*: proc(): bool {.closure.}
      ## Whether something is open that a read must not disturb.
    watch*: proc(changed: proc() {.closure.}) {.closure.}
      ## Calls `changed` after each event that may have closed it, until
      ## `release`.
    release*: proc() {.closure.}
      ## Removes every listener the source holds.
    looksUp: bool

  RereadOutcome* = enum
    ## What a read of the selection left out.
    roWhole   ## Nothing.
    roEnds    ## Values, until animations that end by themselves have ended.
    roStays   ## Values, for animations that do not end by themselves.

  RereadAnswer* = enum
    ## What came of the last read the user asked for.
    raNone, raPending, raWhole, raInPart

  SelectionReread* = ref object
    offered*: Signal[bool]
      ## Whether the inspector offers Read again.
    answer*: Signal[RereadAnswer]
    deferred*: Signal[bool]
      ## A read waits for something open to close.
    lookUps: seq[RereadSource]
      ## One per mounted preview view: its `read` has a preview that is shown
      ## find the selection and read it as a click on it would.
    selection: string
    source: RereadSource  ## The last read of the selection, if any.
    missing: bool   ## The inspector shows a value not measured.
    armed: bool     ## An ending leads to an automatic read.
    due: bool       ## A read is to be made as soon as nothing is open.
    asked: bool     ## The user asked for it.
    watching: bool
    reading: bool
    reported: bool  ## The read being made has reported.
    automatic: int  ## Automatic reads in a row.
    overdueTimer, readTimer: int  ## 0: none.

proc newSelectionReread*(): SelectionReread =
  SelectionReread(offered: createSignal(false), answer: createSignal(raNone),
    deferred: createSignal(false))

proc put[T](signal: Signal[T]; value: T) =
  if untrack(proc(): T = signal.val) != value: signal.val = value

proc drop(reread: SelectionReread) =
  ## Ends the wait: its timers and its source's listeners.
  if reread.overdueTimer != 0: nondet.cancel(reread.overdueTimer)
  if reread.readTimer != 0: nondet.cancel(reread.readTimer)
  reread.overdueTimer = 0
  reread.readTimer = 0
  let source = reread.source
  reread.source = nil
  reread.armed = false
  reread.due = false
  reread.asked = false
  reread.watching = false
  reread.deferred.put false
  if source != nil: source.release()

proc offerLate(reread: SelectionReread; ms: float) =
  if reread.overdueTimer == 0:
    reread.overdueTimer = nondet.scheduleAt(ms, proc() =
      reread.overdueTimer = 0
      reread.offered.put true
      if untrack(proc(): RereadAnswer = reread.answer.val) == raPending:
        reread.answer.put raInPart)

proc addLookUp*(reread: SelectionReread; lookUp: RereadSource) =
  reread.lookUps.add lookUp

proc removeLookUp*(reread: SelectionReread; lookUp: RereadSource) =
  let at = reread.lookUps.find(lookUp)
  if at >= 0: reread.lookUps.delete(at)

proc lookedUp(reread: SelectionReread): RereadSource =
  ## Reads the selection wherever it is shown, by looking it up.
  RereadSource(looksUp: true,
    blocked: proc(): bool =
      for lookUp in reread.lookUps:
        if lookUp.blocked(): return true,
    watch: proc(changed: proc() {.closure.}) =
      for lookUp in reread.lookUps: lookUp.watch(changed),
    release: proc() =
      for lookUp in reread.lookUps: lookUp.release(),
    read: proc(): bool =
      for lookUp in reread.lookUps:
        if lookUp.read() and reread.reported: return true)

proc tryRead(reread: SelectionReread) =
  reread.readTimer = 0
  let source = reread.source
  if source == nil or not reread.due: return
  if untrack(source.blocked):
    if not reread.watching:
      reread.watching = true
      source.watch(proc() =
        if reread.source == source and reread.due and reread.readTimer == 0:
          reread.readTimer = nondet.scheduleAt(0, proc() = reread.tryRead()))
    reread.deferred.put true
    if untrack(proc(): bool = reread.answer.val == raPending or
        not reread.offered.val):
      reread.offerLate(RereadHeldMs)
    return
  let asked = reread.asked
  reread.due = false
  reread.asked = false
  if asked: reread.automatic = 0
  else: inc reread.automatic
  reread.reading = true
  reread.reported = false
  try:
    discard source.read()
    if asked and not source.looksUp and not reread.reported and
        reread.source == source:
      # Its element is gone; the preview may have another in its place.
      discard reread.lookedUp.read()
  finally:
    reread.reading = false
    if not reread.reported and reread.source == source:
      # It could not be made: the preview refused it, page code failed, or
      # the element is gone. What is shown stays, so Read again is offered.
      reread.drop()
      reread.automatic = 0
      reread.offered.put reread.missing
      if asked: reread.answer.put(if reread.missing: raInPart else: raNone)

proc readSoon(reread: SelectionReread) =
  ## In a task of its own: an ending is delivered while the page renders a
  ## frame, and before the page's own listeners have run.
  if reread.source != nil and reread.due and reread.readTimer == 0:
    reread.readTimer = nondet.scheduleAt(0, proc() = reread.tryRead())

proc settle(reread: SelectionReread) =
  ## Holds the rule at the top of this module.
  if reread.reading: return
  if not reread.missing:
    # Without a source the timer only waits for a read of what was missing.
    if reread.source == nil and reread.overdueTimer != 0:
      nondet.cancel(reread.overdueTimer)
      reread.overdueTimer = 0
    return
  if reread.due or reread.overdueTimer != 0 or
      untrack(proc(): bool = reread.offered.val): return
  if reread.source != nil:
    reread.due = true
    reread.readSoon()
  else:
    # A component's preview reads a selection it is told of, or one it
    # restores after a reload, by itself; it may not have the element, or
    # refuse. A page's restores none.
    reread.offerLate(RereadOverdueMs)

proc shows*(reread: SelectionReread; missing: bool) =
  ## The inspector shows the selection, and whether a value of it was not
  ## measured.
  reread.missing = missing
  reread.settle()

proc stop*(reread: SelectionReread) =
  ## The wait is over without a read: another selection, or no preview.
  reread.drop()
  reread.automatic = 0
  reread.offered.put false
  reread.answer.put raNone
  reread.settle()

proc stop*(reread: SelectionReread; source: RereadSource) =
  ## The document `source` stands for is gone.
  if source != nil and reread.source == source: reread.stop()

proc selectionIs*(reread: SelectionReread; selection: string) =
  ## The editor's selection is `selection`: a wait for another one ends.
  if reread.selection == selection: return
  reread.selection = selection
  reread.stop()

proc recheck*(reread: SelectionReread) =
  ## Something a read waits for may have closed.
  reread.readSoon()

proc noteRead*(reread: SelectionReread; selection: string;
    source: RereadSource; outcome: RereadOutcome; endsInMs = 0.0) =
  ## A read of `selection` was made, and what it left out. With `roEnds`, the
  ## last of the animations that end by themselves ends in `endsInMs`.
  let automatic = if reread.reading: reread.automatic else: 0
  let answers = untrack(proc(): RereadAnswer = reread.answer.val) == raPending
  reread.drop()
  reread.reported = true
  reread.selection = selection
  reread.source = source
  reread.automatic = if outcome == roWhole: 0 else: automatic
  reread.answer.put(if not answers: raNone
                    elif outcome == roWhole and not reread.missing: raWhole
                    else: raInPart)
  reread.armed = outcome != roWhole and automatic < MaxAutomaticRereads
  if not reread.armed: source.release()
  if reread.armed and outcome == roEnds:
    reread.offerLate(endsInMs + RereadOverdueMs)
    reread.offered.put false
  else:
    # What is shown decides, should it still miss what the read measured.
    reread.offered.put(outcome != roWhole or reread.missing)

proc animationsEnded*(reread: SelectionReread; source: RereadSource) =
  ## An animation that kept values out has ended, and none that ends by
  ## itself is left.
  if source == nil or reread.source != source or not reread.armed: return
  if reread.overdueTimer != 0:
    nondet.cancel(reread.overdueTimer)
    reread.overdueTimer = 0
  reread.due = true
  reread.readSoon()

proc readAgain*(reread: SelectionReread) =
  ## The user's Read again.
  reread.answer.put raPending
  if reread.source == nil: reread.source = reread.lookedUp
  reread.due = true
  reread.asked = true
  reread.readSoon()
