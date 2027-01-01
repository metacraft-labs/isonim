## Perceived-performance verdicts: why a screen felt slow, with stable codes.
##
## Readiness marks (`isonim/services/readiness`) say when each element first
## showed data and when it was complete. They do not say why a screen was
## slow, or that it felt slow while its marks were fine. This module records,
## in development builds, a *timeline* of what happened while a screen loaded
## and was used, and turns it into *verdicts*: warnings with a stable
## upper-case code, a level, a time, a duration and the limit they crossed.
##
## The timeline holds four kinds of record, with times in milliseconds on
## nim-everywhere's clock since `startTimeline()` (so fake time gives exact
## numbers in tests and in headless measurements):
##
## - *interactions*, made by `interaction(name, body)`: a click, a key, the
##   initial load of a screen;
## - *requests*: each call through the network simulator
##   (`isonim/services/network`), with its start, its first delivery and its
##   end, as the simulator delivers them;
## - *flights*: each call an async value (`isonim/services/async_value`) makes
##   for one question, with what the value shows while it waits (`nothing`,
##   a placeholder; `stale`, an older answer; `refreshing`, an older answer
##   with a visible wait) and how it ended;
## - *acknowledgements*: something the user can see that says the input was
##   taken: a readiness mark, a placeholder or a wait appearing, or a View's
##   own `acknowledge(what)`.
##
## Each request and flight records its *cause*, the first of: the flight
## whose answer is being written when it starts (an answer that changes the
## next question: the flush is synchronous, so the next call starts inside
## the write of that answer), the interaction whose body is running, or a
## request delivered at the same clock reading (a service callback that asks
## for the next page). Requests made while an async value calls its service
## belong to that flight.
##
## The codes, with their default limits (`defaultVerdictLimits`) and the
## public guidance each comes from. The limits are starting values, not
## accepted ones:
##
## - `WATERFALL` (warning): requests that each waited for the one before,
##   every link at least 50 ms. The RAIL model's 50 ms budget for a unit of
##   work (https://web.dev/articles/rail) and the Long Tasks API's 50 ms
##   threshold (https://w3c.github.io/longtasks/). Usual fix: ask for the
##   data together (batch the calls), or start the later call from what is
##   already known.
## - `SILENT_WAIT` (info above 100 ms, warning above 200 ms): an interaction
##   that started a request and showed nothing until its answer. RAIL's
##   100 ms response goal, the 0.1 s limit of
##   https://www.nngroup.com/articles/response-times-3-important-limits/,
##   and the 200 ms bound of a good Interaction to Next Paint
##   (https://web.dev/articles/inp). Usual fix: show a placeholder, an
##   optimistic result or a wait at once.
## - `LONG_STALE_HOLD` (info above 500 ms, warning above 1000 ms): an older
##   answer kept on screen, with no sign of the wait, while a new one was on
##   its way. INP's 500 ms poor threshold, RAIL's 1000 ms and the 1.0 s
##   limit of the same response-time article. Usual fix: show that the
##   value is being refreshed (`refresh(pending = true)`, a pending style).
## - `PLACEHOLDER_FLASH` (info, under 200 ms): a placeholder or a wait shown
##   and replaced before it could be read. Firefox's loading-indicator
##   guidance (https://acorn.firefox.com/latest/foundations/global-patterns/loading-indicators-SKyqf3Lj).
##   Usual fix: delay the placeholder, or keep the old answer briefly.
## - `ABANDONED_FLIGHT` (info): a call stopped before it showed anything,
##   its work thrown away. Usual fix: debounce the input that replaces it,
##   or keep the call when the question comes back.
## - `STACKED_REPEAT` (warning): the same question asked again while its call
##   was still running. Usual fix: do not refresh a value whose call is in
##   flight (`inFlight`).
##
## A *wait run* is one wait on one value as the user sees it: a flight and
## each flight that replaced it, at the moment it was stopped, before
## anything was shown. Holds and flashes are measured per run, so typing into
## a search box makes one wait, not one per key. A wait of 0 ms is never a
## flash, a hold or a silent wait.
##
## A View may show a wait only some time after it begins, so that a short
## wait shows nothing (Firefox's guidance above; spin-delay,
## https://github.com/smeijer/spin-delay, does the same). The async value
## cannot see that, so the View, or the ViewModel that owns the timer, says
## so with `waitShownAfter(element, delayMs)` when the delay starts. A flash
## then counts only the time the wait was visible, and the wait acknowledges
## an interaction only from the moment it appeared, if it ever did. It has no
## effect on a value that keeps an older answer on screen with no sign of the
## wait: to show one there, use `refresh(pending = true)`.
##
## A code's string never changes meaning, a retired code is never reused, and
## new codes are appended. Verdicts are warnings: recording them never raises
## into the program, never writes a signal and never changes when a call is
## made, when an answer arrives or what a flush runs. Recording exists only
## in builds without `-d:release` (or with `-d:isonimDiagnostics`); in other
## builds every hook is compiled out, `startTimeline` installs nothing, and
## `interaction` only runs its body. `verdicts` works in every build, on a
## timeline recorded or built by hand (the records are plain objects), which
## is how tests and tools check their own timelines. Not yet a stable API.

import std/[algorithm, strutils, tables]

import nim_everywhere/time

import isonim/core/types

type
  CauseKind* = enum
    ## What started a request or a flight.
    ckNone = "none"               ## Nothing known started it.
    ckInteraction = "interaction" ## `id` is an interaction's.
    ckRequest = "request"         ## `id` is a request's, whose delivery started it.

  Cause* = object
    ## What started a request or a flight, and which one.
    kind*: CauseKind ## Nothing, an interaction or a request.
    id*: int         ## The interaction's or the request's id; 0 for none.

  InteractionRecord* = object
    ## One `interaction` call: something the user did.
    id*: int              ## Numbers the interactions of the timeline, from 1.
    name*: string         ## The name given to `interaction`.
    atMs*: int64          ## When it happened, since the timeline began.
    firstAck*: int
      ## Index in `acks` of the first acknowledgement recorded after it: one
      ## recorded before it at the same clock reading acknowledges nothing it
      ## did.

  RequestRecord* = object
    ## One call through the network simulator.
    id*: int              ## Numbers the requests of this thread, from 1.
    op*: string           ## The simulator's operation name.
    flight*: int          ## The flight that made it, or 0.
    cause*: Cause         ## What started it.
    startMs*: int64       ## When it was made, since the timeline began.
    firstMs*: int64       ## First delivery (answer, error, chunk); -1: none yet.
    endMs*: int64         ## Last delivery or cancel; -1: none yet.
    failed*: bool         ## It ended with an error.
    cancelled*: bool      ## A stream was cancelled before its end.

  FlightWaiting* = enum
    ## What a flight showed while it waited for its first answer.
    fwNothing = "nothing"       ## No answer shown: a placeholder or a boundary.
    fwStale = "stale"           ## An older answer shown, with no sign of the wait.
    fwRefreshing = "refreshing" ## An older answer shown, with the wait shown.

  FlightEnding* = enum
    ## How a flight ended.
    feOpen = "open"             ## Not ended yet.
    feAnswered = "answered"     ## Its final answer arrived.
    feFailed = "failed"         ## It ended with an error.
    feStopped = "stopped"       ## Replaced, refreshed over or disposed while live.

  FlightRecord* = object
    ## One call of an async value for one question.
    id*: int              ## Numbers the flights of this thread, from 1.
    value*: int           ## Numbers the async value.
    element*: string      ## Its readiness element, or "".
    cause*: Cause         ## What started it.
    startMs*: int64       ## When it started, since the timeline began.
    firstMs*: int64       ## First answer or chunk shown; -1: none.
    endMs*: int64         ## -1 while open.
    waiting*: FlightWaiting ## What it showed while it waited.
    ending*: FlightEnding   ## How it ended.
    repeat*: bool         ## Asked the same question again while its call ran.
    requests*: int        ## Requests made in it.
    waitShownAfterMs*: int64
      ## How long after `startMs` the View shows the wait (`waitShownAfter`);
      ## 0: at once.

  AckRecord* = object
    ## Something shown that tells the user their action was seen.
    atMs*: int64          ## When, since the timeline began.
    what*: string         ## The readiness mark, the placeholder or the name
                          ## given to `acknowledge`.
    flight*: int
      ## For a flight's wait appearing, that flight's id; 0 otherwise. Such
      ## an acknowledgement is recorded at the flight's start and counts from
      ## when its wait was shown, or not at all (see `waitShownAfter`).

  PerfTimeline* = ref object
    ## What one thread recorded between `startTimeline` and `stopTimeline`.
    originMs*: int64      ## The clock reading times are counted from.
    endMs*: int64         ## Set by `stopTimeline`; -1 while recording. The
                          ## analysis ends the timeline here or at its latest
                          ## record, whichever is later.
    interactions*: seq[InteractionRecord] ## In the order they happened.
    requests*: seq[RequestRecord]         ## In the order they were made.
    flights*: seq[FlightRecord]           ## In the order they started.
    acks*: seq[AckRecord]                 ## In the order they were recorded.
    requestBase, flightBase: int
      ## Ids of this thread's counters at the start: a hook for a request or
      ## a flight from before the timeline finds no record and does nothing.

  VerdictCode* = enum
    ## The stable codes; `$code` is the string a report shows.
    vcWaterfall = "WATERFALL"             ## Requests one after another.
    vcSilentWait = "SILENT_WAIT"          ## An interaction showed nothing.
    vcLongStaleHold = "LONG_STALE_HOLD"   ## An old answer held too long.
    vcPlaceholderFlash = "PLACEHOLDER_FLASH" ## A placeholder too brief to read.
    vcAbandonedFlight = "ABANDONED_FLIGHT"   ## A call stopped unseen.
    vcStackedRepeat = "STACKED_REPEAT"    ## A question asked again in flight.

  VerdictLevel* = enum
    ## How likely a user is to feel what a verdict reports.
    vlInfo = "info"       ## Worth a look: past a first limit, or a fixed info code.
    vlWarning = "warning" ## Likely felt: past a second limit, or a fixed warning code.

  Verdict* = object
    ## One warning about what a user waited for. It changes nothing.
    code*: VerdictCode    ## `$code` is the stable string.
    level*: VerdictLevel  ## Info or warning.
    atMs*: int64          ## When the waiting began, since the timeline began.
    durationMs*: int64    ## How long it lasted; 0 for a code with no limit.
    limitMs*: int64       ## The limit it crossed; 0 for a code with none.
    subject*: string      ## The interaction, the element (or "value <n>"),
                          ## or the chain's operations joined by " -> ".
    message*: string      ## One sentence: what happened and the usual fix.

  VerdictLimits* = object
    ## The limits the analysis compares with, in milliseconds.
    waterfallLinkMs*: int64  ## Each link of a `WATERFALL` at least this.
    silentInfoMs*: int64     ## `SILENT_WAIT` info above this.
    silentWarningMs*: int64  ## `SILENT_WAIT` warning above this.
    staleInfoMs*: int64      ## `LONG_STALE_HOLD` info above this.
    staleWarningMs*: int64   ## `LONG_STALE_HOLD` warning above this.
    flashMs*: int64          ## `PLACEHOLDER_FLASH` below this (and above 0).

const defaultVerdictLimits* = VerdictLimits(
  waterfallLinkMs: 50,   # RAIL's work budget; the Long Tasks threshold
  silentInfoMs: 100,     # RAIL's response goal; the 0.1 s limit
  silentWarningMs: 200,  # a good INP
  staleInfoMs: 500,      # INP's poor threshold
  staleWarningMs: 1000,  # RAIL's attention limit; the 1.0 s limit
  flashMs: 200)          # Firefox's loading-indicator guidance
  ## The limits listed in the module documentation, with their sources.

# ---------------------------------------------------------------------------
# Analysis (every build)
# ---------------------------------------------------------------------------

proc lastTime(t: PerfTimeline): int64 =
  ## The timeline's end: `endMs` or the latest time it records, whichever
  ## is later, so a timeline built by hand (`endMs` 0) ends at its last
  ## record and no wait comes out negative.
  result = max(0'i64, t.endMs)
  for r in t.requests: result = max(result, max(r.startMs, max(r.firstMs, r.endMs)))
  for f in t.flights: result = max(result, max(f.startMs, max(f.firstMs, f.endMs)))
  for i in t.interactions: result = max(result, i.atMs)
  for a in t.acks: result = max(result, a.atMs)

proc subjectOf(f: FlightRecord): string =
  if f.element.len > 0: f.element else: "value " & $f.value

const maxShownAfterMs = high(int64) div 4
  ## A longer delay counts as this one (never shown, in practice), so that
  ## adding it to a time cannot overflow.

proc shownAfter(f: FlightRecord): int64 =
  clamp(f.waitShownAfterMs, 0'i64, maxShownAfterMs)

proc waitAppears(f: FlightRecord): int64 =
  ## When `f`'s wait appeared; -1 if never. Shown at once, at its start; shown
  ## late, when it was due, unless the flight had shown its first answer, or
  ## ended, by then (an answer at that very reading is taken to win over the
  ## View's timer); a flight that replaced it carries the wait on.
  if f.shownAfter == 0: return f.startMs
  let due = f.startMs + f.shownAfter
  if f.firstMs >= 0 and f.firstMs <= due: return -1
  if f.ending != feOpen and f.endMs >= 0 and f.endMs <= due: return -1
  due

proc ackTime(t: PerfTimeline; flights: Table[int, int]; a: AckRecord): int64 =
  ## When `a` was seen; -1 if never. A flight's acknowledgement counts when
  ## its wait appeared (`waitAppears`).
  if a.flight == 0: return a.atMs
  let i = flights.getOrDefault(a.flight, -1)
  if i < 0: return a.atMs
  let f = t.flights[i]
  if f.shownAfter == 0: return a.atMs
  t.flights[i].waitAppears

proc waterfalls(t: PerfTimeline; limits: VerdictLimits; endT: int64;
                into: var seq[Verdict]) =
  ## Maximal chains of requests, each caused by the delivery of the one
  ## before it, every link at least the limit. A link is from a request's
  ## start to the next one's start; the last link is to its first delivery.
  ## Chains that differ only in their last request, started at the same
  ## clock reading, were asked for together after the same answer: one step
  ## of waiting, so one verdict, for the one that ended last. (Requests
  ## record which request caused them, not which delivery, so the clock
  ## reading is what tells "together" from "later", exact on fake time, as
  ## for rule 3 of the causes.)
  var byId = initTable[int, int]()
  for i, r in t.requests: byId[r.id] = i
  var children = newSeq[seq[int]](t.requests.len)
  var parent = newSeq[int](t.requests.len)
  for i in 0 ..< parent.len: parent[i] = -1
  for i, r in t.requests:
    if r.cause.kind == ckRequest and r.cause.id in byId:
      let p = byId[r.cause.id]
      if p != i:
        children[p].add i
        parent[i] = p
  let link = limits.waterfallLinkMs
  # The nested procedures collect into a local: a `var` parameter cannot be
  # captured by a closure.
  var chains: seq[seq[int]]
  proc lastLink(i: int): int64 =
    # To the first delivery; a request cancelled before one stopped being
    # waited for at its cancel.
    let r = t.requests[i]
    let stop = (if r.firstMs >= 0: r.firstMs
                elif r.endMs >= 0: r.endMs
                else: endT)
    stop - r.startMs
  proc edge(p, c: int): bool =
    t.requests[c].startMs - t.requests[p].startMs >= link
  proc endOf(i: int): int64 = t.requests[i].startMs + lastLink(i)
  proc verdictOf(path: seq[int]; together: int): Verdict =
    var ops: seq[string]
    for i in path: ops.add t.requests[i].op
    let first = t.requests[path[0]]
    let endAt = endOf(path[^1])
    let asked = (if together > 1: "; the last step asked for " & $together &
                   " together" else: "")
    Verdict(code: vcWaterfall, level: vlWarning,
      atMs: first.startMs, durationMs: endAt - first.startMs, limitMs: link,
      subject: ops.join(" -> "),
      message: "requests ran one after another, each waiting for the " &
        "previous answer (" & $path.len & " in a chain" & asked & "); ask " &
        "for the data together, or start the later call from what is " &
        "already known")
  proc report(path: seq[int]) = chains.add path
  proc walk(path: var seq[int]): bool =
    # Reports each maximal chain through `path` once, and whether it
    # reported one. A chain ends at a request whose own wait was long
    # enough; when every continuation was quick, the chain up to `path`'s
    # last request is reported instead, once for all of them.
    let n = path[^1]
    var linked = false
    for c in children[n]:
      if c notin path and edge(n, c):
        linked = true
        path.add c
        if walk(path): result = true
        discard path.pop()
    if result: return
    if path.len >= 2 and (linked or lastLink(n) >= link):
      report(path)
      result = true
  for i in 0 ..< t.requests.len:
    if parent[i] >= 0 and edge(parent[i], i): continue
    var path = @[i]
    discard walk(path)
  # One verdict per group of chains that share everything but their last
  # request, which started at the same reading: the one that ended last, in
  # the order the first of them was found. Causes form a tree, so the
  # second-last request identifies the rest of the chain.
  var groupOf = initTable[(int, int64), int]()
  var chosen: seq[int]                       # per group, its chain
  for k, path in chains:
    let key = (path[^2], t.requests[path[^1]].startMs)
    let g = groupOf.getOrDefault(key, -1)
    if g < 0:
      groupOf[key] = chosen.len
      chosen.add k
    elif endOf(path[^1]) > endOf(chains[chosen[g]][^1]):
      chosen[g] = k
  for k in chosen:
    let path = chains[k]
    # Every request asked at that reading after the same answer, the quick
    # ones too.
    var together = 0
    for c in children[path[^2]]:
      if t.requests[c].startMs == t.requests[path[^1]].startMs: inc together
    into.add verdictOf(path, together)

proc silentWaits(t: PerfTimeline; limits: VerdictLimits; endT: int64;
                 into: var seq[Verdict]) =
  var flights = initTable[int, int]()
  for i, f in t.flights: flights[f.id] = i
  for it in t.interactions:
    var caused = false
    var seen = endT
    for r in t.requests:
      if r.cause.kind == ckInteraction and r.cause.id == it.id:
        caused = true
        if r.firstMs >= it.atMs: seen = min(seen, r.firstMs)
        elif r.firstMs < 0 and r.cancelled and r.endMs >= it.atMs:
          # Cancelled before it delivered: nothing is waited for after it.
          seen = min(seen, r.endMs)
    if not caused: continue
    for k in 0 ..< t.acks.len:
      let at = t.ackTime(flights, t.acks[k])
      # Recorded before the interaction, it counts only when it was seen
      # after it: a wait already begun that appears later.
      if at > it.atMs or (at == it.atMs and k >= it.firstAck):
        seen = min(seen, at)
    let wait = seen - it.atMs
    var level = vlInfo
    var limit = 0'i64
    if wait > limits.silentWarningMs:
      level = vlWarning
      limit = limits.silentWarningMs
    elif wait > limits.silentInfoMs:
      limit = limits.silentInfoMs
    else:
      continue
    into.add Verdict(code: vcSilentWait, level: level, atMs: it.atMs,
      durationMs: wait, limitMs: limit, subject: it.name,
      message: "the interaction showed nothing until its answer arrived; " &
        "show a placeholder, an optimistic result or a wait at once")

proc waitRuns(t: PerfTimeline; limits: VerdictLimits; endT: int64;
              into: var seq[Verdict]) =
  ## Holds and flashes per wait run, abandoned flights and repeats per flight.
  var order = newSeq[int](t.flights.len)
  for i in 0 ..< order.len: order[i] = i
  order.sort(proc(a, b: int): int =
    let x = t.flights[a]
    let y = t.flights[b]
    result = cmp(x.value, y.value)
    if result == 0: result = cmp(x.startMs, y.startMs)
    if result == 0: result = cmp(x.id, y.id))
  var k = 0
  while k < order.len:
    let head = t.flights[order[k]]
    var last = head
    # The run's wait is visible from the earliest time any of its flights'
    # waits appeared, each by the rule its acknowledgement follows. A wait
    # the View hid and showed again within the run counts as one.
    var appears = head.waitAppears
    while k + 1 < order.len:
      let next = t.flights[order[k + 1]]
      if next.value != last.value or last.ending != feStopped or
          last.firstMs >= 0 or next.startMs != last.endMs:
        break
      inc k
      last = next
      let a = next.waitAppears
      if a >= 0 and (appears < 0 or a < appears): appears = a
    inc k
    var ended: int64
    var shown = false
    if last.firstMs >= 0:
      ended = last.firstMs
      shown = true
    elif last.ending == feOpen or last.endMs < 0:
      ended = endT
    else:
      ended = last.endMs
    let wait = ended - head.startMs
    case head.waiting
    of fwStale:
      var level = vlInfo
      var limit = 0'i64
      if wait > limits.staleWarningMs:
        level = vlWarning
        limit = limits.staleWarningMs
      elif wait > limits.staleInfoMs:
        limit = limits.staleInfoMs
      else:
        continue
      into.add Verdict(code: vcLongStaleHold, level: level,
        atMs: head.startMs, durationMs: wait, limitMs: limit,
        subject: subjectOf(head),
        message: "an older answer stayed on screen with no sign that a new " &
          "one was coming; show that the value is being refreshed")
    of fwNothing, fwRefreshing:
      # Only what was visible: from the moment the View showed the wait.
      let visible = (if appears >= 0: ended - appears else: 0'i64)
      if shown and visible > 0 and visible < limits.flashMs:
        into.add Verdict(code: vcPlaceholderFlash, level: vlInfo,
          atMs: appears, durationMs: visible,
          limitMs: limits.flashMs,
          subject: subjectOf(head),
          message: "a placeholder or wait indicator appeared and was " &
            "replaced before it could be read; delay it, or keep the old " &
            "answer briefly")
  for f in t.flights:
    if f.ending == feStopped and f.firstMs < 0 and f.requests > 0:
      into.add Verdict(code: vcAbandonedFlight, level: vlInfo,
        atMs: f.startMs, durationMs: max(0'i64, f.endMs - f.startMs),
        subject: subjectOf(f),
        message: "a call was stopped before it showed anything, its work " &
          "thrown away; debounce the input that replaces it")
    if f.repeat:
      into.add Verdict(code: vcStackedRepeat, level: vlWarning,
        atMs: f.startMs, subject: subjectOf(f),
        message: "the same question was asked again while its call was " &
          "still running; do not refresh a value whose call is in flight")

proc verdicts*(t: PerfTimeline;
               limits = defaultVerdictLimits): seq[Verdict] =
  ## The verdicts of `t` under `limits`, ordered by `atMs`, then by code. A
  ## pure function of its arguments; nil or an empty timeline gives none.
  if t == nil: return
  let endT = t.lastTime()
  t.waterfalls(limits, endT, result)
  t.silentWaits(limits, endT, result)
  t.waitRuns(limits, endT, result)
  result.sort(proc(a, b: Verdict): int =
    result = cmp(a.atMs, b.atMs)
    if result == 0: result = cmp(ord(a.code), ord(b.code)))

# ---------------------------------------------------------------------------
# Recording (development builds only)
# ---------------------------------------------------------------------------

when isonimDiagnostics:
  var active {.threadvar.}: PerfTimeline
  var causes {.threadvar.}: seq[(int, Cause)]
    ## The settling and interaction causes, innermost last; the first item is
    ## the flight id that pushed it (0 for an interaction).
  var launching {.threadvar.}: seq[int]
    ## Flights calling their service, innermost last.
  var nextRequest {.threadvar.}: int
  var nextFlight {.threadvar.}: int
  var nextValue {.threadvar.}: int
  var tick {.threadvar.}: int
    ## Orders arrivals and interactions at the same clock reading.
  var lastArrival {.threadvar.}: (int, int64, int)
    ## (request id, time, tick) of the latest delivery.
  var lastInteractionTick {.threadvar.}: int

  proc now(): int64 = monotonicNowMs() - active.originMs

  # Records are found by index, not by pointer: the JS backend has no
  # pointer into a seq's element.
  proc requestIndex(id: int): int =
    if active == nil or id <= active.requestBase: return -1
    result = id - active.requestBase - 1
    if result >= active.requests.len: result = -1

  proc flightIndex(id: int): int =
    if active == nil or id <= active.flightBase: return -1
    result = id - active.flightBase - 1
    if result >= active.flights.len: result = -1

  proc currentCause(): Cause =
    if causes.len > 0: return causes[^1][1]
    let (id, at, arrivedTick) = lastArrival
    if id > 0 and requestIndex(id) >= 0 and at == now() and
        lastInteractionTick < arrivedTick:
      return Cause(kind: ckRequest, id: id)
    Cause()

  proc perfNewValue*(): int =
    ## Internal: numbers an async value.
    inc nextValue
    nextValue

  proc perfRequestStart*(op: string): int =
    ## Internal: a request starts now; its id, or 0 with no timeline.
    if active == nil: return 0
    inc nextRequest
    let flight = (if launching.len > 0: launching[^1] else: 0)
    let f = flightIndex(flight)
    if f >= 0: inc active.flights[f].requests
    active.requests.add RequestRecord(id: nextRequest, op: op,
      flight: (if f >= 0: flight else: 0), cause: currentCause(),
      startMs: now(), firstMs: -1, endMs: -1)
    nextRequest

  proc perfRequestDelivered*(id: int; failed, last: bool) =
    ## Internal: the simulator delivers for request `id` (before the
    ## consumer hears it); `last` ends the request.
    let i = requestIndex(id)
    if i < 0: return
    let t = now()
    template r: untyped = active.requests[i]
    if r.firstMs < 0: r.firstMs = t
    if failed: r.failed = true
    if last and r.endMs < 0: r.endMs = t
    inc tick
    lastArrival = (id, t, tick)

  proc perfRequestCancelled*(id: int) =
    ## Internal: the consumer cancelled request `id`.
    let i = requestIndex(id)
    if i < 0 or active.requests[i].endMs >= 0: return
    active.requests[i].endMs = now()
    active.requests[i].cancelled = true

  proc perfFlightStart*(value: int; element: string; waiting: FlightWaiting;
                        repeat: bool): int =
    ## Internal: an async value starts a flight; its id, or 0.
    if active == nil: return 0
    inc nextFlight
    let t = now()
    # A flight that replaces one stopped at this reading before it showed
    # anything continues its wait run: the View's indicator timer runs on,
    # so the time the wait appears does not move.
    var shownAfter = 0'i64
    var carried = false
    for i in countdown(active.flights.high, 0):
      template p: untyped = active.flights[i]
      if p.value == value:
        if p.ending == feStopped and p.firstMs < 0 and p.endMs == t and
            p.waitShownAfterMs > 0:
          shownAfter = max(0'i64, p.startMs + p.waitShownAfterMs - t)
          # Due now or later: this flight shows it, not the stopped one.
          carried = p.startMs + p.waitShownAfterMs >= t
        break
    active.flights.add FlightRecord(id: nextFlight, value: value,
      element: element, cause: currentCause(), startMs: t, firstMs: -1,
      endMs: -1, waiting: waiting, ending: feOpen, repeat: repeat,
      waitShownAfterMs: shownAfter)
    # A stale flight shows no wait of its own, only one it carries on.
    if waiting in {fwNothing, fwRefreshing} or carried:
      active.acks.add AckRecord(atMs: t, what: "waiting " &
        (if element.len > 0: element else: "value " & $value),
        flight: nextFlight)
    nextFlight

  proc perfStoppedNow*(id: int): bool =
    ## Internal: flight `id` was stopped while live at the current reading.
    let i = flightIndex(id)
    i >= 0 and active.flights[i].ending == feStopped and
      active.flights[i].endMs == now()

  proc perfFlightAnswered*(id: int; done: bool) =
    ## Internal: flight `id` shows an answer or chunk; `done` ends it.
    let i = flightIndex(id)
    if i < 0: return
    let t = now()
    template f: untyped = active.flights[i]
    if f.firstMs < 0: f.firstMs = t
    if done and f.ending == feOpen:
      f.ending = feAnswered
      f.endMs = t

  proc perfFlightFailed*(id: int) =
    ## Internal: flight `id` failed.
    let i = flightIndex(id)
    if i < 0 or active.flights[i].ending != feOpen: return
    active.flights[i].ending = feFailed
    active.flights[i].endMs = now()

  proc perfFlightStopped*(id: int) =
    ## Internal: flight `id` was stopped while live.
    let i = flightIndex(id)
    if i < 0 or active.flights[i].ending != feOpen: return
    active.flights[i].ending = feStopped
    active.flights[i].endMs = now()

  proc perfBeginSettle*(id: int) =
    ## Internal: flight `id` writes an answer, chunk or error; what starts
    ## meanwhile is caused by the request of its that delivered last (the
    ## latest delivery when it is one of the flight's, else the latest first
    ## delivery among them), or by the flight's own cause when it has none.
    let fi = flightIndex(id)
    if fi < 0: return
    var cause = active.flights[fi].cause
    let latest = requestIndex(lastArrival[0])
    if latest >= 0 and active.requests[latest].flight == id:
      cause = Cause(kind: ckRequest, id: lastArrival[0])
    else:
      var best = -1'i64
      for r in active.requests:
        if r.flight == id and r.firstMs >= 0 and r.firstMs >= best:
          best = r.firstMs
          cause = Cause(kind: ckRequest, id: r.id)
    causes.add (id, cause)

  proc perfEndSettle*(id: int) =
    ## Internal: the settle of flight `id` ends, normally or by an exception
    ## (the caller runs it in a `finally`). It removes its own entry and any
    ## above it.
    for i in countdown(causes.high, 0):
      if causes[i][0] == id and id != 0:
        causes.setLen(i)
        return

  proc perfBeginLaunch*(id: int) =
    ## Internal: flight `id` calls its service. Nothing is kept without a
    ## timeline.
    if active != nil and id != 0: launching.add id

  proc perfEndLaunch*(id: int) =
    ## Internal: flight `id`'s service call returned or raised (the caller
    ## runs it in a `finally`).
    for i in countdown(launching.high, 0):
      if launching[i] == id:
        launching.setLen(i)
        return

  proc perfAcknowledgeMark*(name: string) =
    ## Internal: a readiness mark was recorded.
    if active == nil: return
    active.acks.add AckRecord(atMs: now(), what: "mark " & name)

proc startTimeline*(): PerfTimeline =
  ## Install a new, empty timeline on this thread and return it; the hooks
  ## record into it until `stopTimeline`. A timeline already installed is
  ## replaced. In a build without recording, returns an empty timeline and
  ## installs nothing.
  when isonimDiagnostics:
    active = PerfTimeline(originMs: monotonicNowMs(), endMs: -1,
      requestBase: nextRequest, flightBase: nextFlight)
    causes.setLen(0)
    launching.setLen(0)
    lastArrival = (0, 0'i64, 0)
    active
  else:
    PerfTimeline(endMs: 0)

proc stopTimeline*(): PerfTimeline =
  ## Uninstall this thread's timeline, set its end time and return it (an
  ## empty one when none was installed).
  when isonimDiagnostics:
    if active == nil: return PerfTimeline(endMs: 0)
    result = active
    result.endMs = now()
    active = nil
    causes.setLen(0)
    launching.setLen(0)
  else:
    PerfTimeline(endMs: 0)

proc interaction*(name: string; body: proc()) =
  ## Record an interaction called `name` now, and run `body` with it as the
  ## cause of what starts inside. Without a timeline (or recording), only
  ## runs `body`.
  when isonimDiagnostics:
    if active == nil:
      body()
      return
    let id = active.interactions.len + 1
    active.interactions.add InteractionRecord(id: id, name: name,
      atMs: now(), firstAck: active.acks.len)
    inc tick
    lastInteractionTick = tick
    let saved = causes
    let timeline = active
    causes = @[(0, Cause(kind: ckInteraction, id: id))]
    try:
      body()
    finally:
      # A timeline started or stopped inside `body` cleared the causes;
      # those saved belong to the old one.
      if active == timeline: causes = saved
  else:
    body()

proc acknowledge*(what: string) =
  ## A View shows feedback of its own now (an optimistic row, a typing
  ## indicator): an acknowledgement of the interaction in progress.
  when isonimDiagnostics:
    if active == nil: return
    active.acks.add AckRecord(atMs: now(), what: what)
  else:
    discard what

proc waitShownAfter*(element: string; delayMs: int64) =
  ## The View shows the current wait of `element` (a readiness element, or
  ## `value <n>`) only `delayMs` from now, if it is still waiting then: call
  ## it when the View's delay starts. It sets `waitShownAfterMs` on the
  ## latest flight of this timeline with that subject, if it is open and has
  ## shown nothing, counted from that flight's start; a later call for the
  ## same flight replaces it. With no timeline (or recording), no flight of
  ## that subject, a latest one that is not waiting or shows an older answer
  ## with no sign of the wait (`fwStale`), or `delayMs` below 0, it records
  ## nothing. A flight that replaces that one in the same wait
  ## run keeps the time the wait appears, so call this again only when the
  ## View hides its wait and starts the delay anew.
  when isonimDiagnostics:
    if active == nil or delayMs < 0: return
    let t = now()
    for i in countdown(active.flights.high, 0):
      template f: untyped = active.flights[i]
      if subjectOf(f) == element:
        if f.ending == feOpen and f.firstMs < 0 and
            (f.waiting != fwStale or f.waitShownAfterMs > 0):
          f.waitShownAfterMs = t - f.startMs + min(delayMs, maxShownAfterMs)
        return
  else:
    discard element
    discard delayMs
