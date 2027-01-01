## Perceived-performance verdicts (`isonim/services/verdicts`).
##
## Two halves:
##
## - *Fixtures.* Timelines built by hand, analysed by `verdicts`. For each
##   code a timeline that has it is reported with that code and nothing else,
##   one that does not is clean, each limit is checked on both sides, and
##   raising the limit above the fixture's value removes the verdict (the
##   vacuity guard: an analysis that reports regardless fails here). These run
##   in every build and on every backend, because `verdicts` is a pure
##   function of the timeline.
## - *Recording.* Real async values over a real `NetworkSimulator`, driven by
##   a `FakeAsyncContext`, record the timeline the verdicts are computed from.
##   They need a synchronous drain of future callbacks, which the JS
##   backend's promises do not offer, so they run on the C backend only (as
##   `test_network_profile.nim`'s future cases do). In a build without the
##   development switch the timeline stays empty, and the programs behave the
##   same.
##
## No mocks: the simulator, the async primitive and the clock are the real
## ones; only time is fake.

import std/[options, strutils, unittest]

import nim_everywhere
import nim_everywhere/time
import nim_everywhere/async_compat
import isonim/core/[signals, computation, owner, types]
import isonim/services/[network, async_value, readiness, streams, verdicts]

# ---------------------------------------------------------------------------
# Fixture helpers
# ---------------------------------------------------------------------------

proc timeline(endMs = 10_000'i64): PerfTimeline =
  PerfTimeline(endMs: endMs)

proc byInteraction(id: int): Cause = Cause(kind: ckInteraction, id: id)
proc byRequest(id: int): Cause = Cause(kind: ckRequest, id: id)

proc addRequest(t: PerfTimeline; op: string; startMs, firstMs: int64;
                cause = Cause(); endMs = -2'i64): int =
  result = t.requests.len + 1
  t.requests.add RequestRecord(id: result, op: op, cause: cause,
    startMs: startMs, firstMs: firstMs,
    endMs: (if endMs == -2: firstMs else: endMs))

proc addFlight(t: PerfTimeline; value: int; waiting: FlightWaiting;
               startMs, firstMs, endMs: int64; ending: FlightEnding;
               element = ""; requests = 1; repeat = false): int =
  result = t.flights.len + 1
  t.flights.add FlightRecord(id: result, value: value, element: element,
    waiting: waiting, startMs: startMs, firstMs: firstMs, endMs: endMs,
    ending: ending, requests: requests, repeat: repeat)

proc addInteraction(t: PerfTimeline; name: string; atMs: int64): int =
  result = t.interactions.len + 1
  t.interactions.add InteractionRecord(id: result, name: name, atMs: atMs)

proc codes(vs: seq[Verdict]): seq[VerdictCode] =
  for v in vs: result.add v.code

proc only(vs: seq[Verdict]; code: VerdictCode): seq[Verdict] =
  for v in vs:
    if v.code == code: result.add v

proc withLimit(f: proc(l: var VerdictLimits)): VerdictLimits =
  result = defaultVerdictLimits
  f(result)

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

suite "verdict fixtures":
  test "the default limits are the specified ones":
    check defaultVerdictLimits.waterfallLinkMs == 50
    check defaultVerdictLimits.silentInfoMs == 100
    check defaultVerdictLimits.silentWarningMs == 200
    check defaultVerdictLimits.staleInfoMs == 500
    check defaultVerdictLimits.staleWarningMs == 1000
    check defaultVerdictLimits.flashMs == 200
    check $vcWaterfall == "WATERFALL"
    check $vcSilentWait == "SILENT_WAIT"
    check $vcLongStaleHold == "LONG_STALE_HOLD"
    check $vcPlaceholderFlash == "PLACEHOLDER_FLASH"
    check $vcAbandonedFlight == "ABANDONED_FLIGHT"
    check $vcStackedRepeat == "STACKED_REPEAT"

  test "an empty timeline is clean":
    check verdicts(timeline()).len == 0

  test "WATERFALL: two requests, the second caused by the first":
    let t = timeline()
    let a = t.addRequest("a", 0, 80)
    discard t.addRequest("b", 80, 160, byRequest(a))
    let vs = verdicts(t)
    check vs.codes == @[vcWaterfall]
    check vs[0].level == vlWarning
    check vs[0].subject == "a -> b"
    check vs[0].atMs == 0
    check vs[0].durationMs == 160
    check vs[0].limitMs == 50

  test "WATERFALL: a chain of three is one verdict":
    let t = timeline()
    let a = t.addRequest("a", 0, 60)
    let b = t.addRequest("b", 60, 120, byRequest(a))
    discard t.addRequest("c", 120, 200, byRequest(b))
    let vs = verdicts(t)
    check vs.codes == @[vcWaterfall]
    check vs[0].subject == "a -> b -> c"
    check vs[0].durationMs == 200

  test "WATERFALL: links of exactly the limit count, one under does not":
    let t = timeline()
    let a = t.addRequest("a", 0, 50)
    discard t.addRequest("b", 50, 100, byRequest(a))
    check verdicts(t).codes == @[vcWaterfall]
    let u = timeline()
    let c = u.addRequest("a", 0, 49)
    discard u.addRequest("b", 49, 120, byRequest(c))
    check verdicts(u).len == 0
    let w = timeline()
    let d = w.addRequest("a", 0, 80)
    discard w.addRequest("b", 80, 129, byRequest(d))
    check verdicts(w).len == 0

  test "WATERFALL: unrelated requests are clean":
    let t = timeline()
    discard t.addRequest("a", 0, 80)
    discard t.addRequest("b", 80, 160)
    discard t.addRequest("c", 0, 300, byInteraction(1))
    check verdicts(t).len == 0

  test "WATERFALL vacuity: a limit above the links removes it":
    let t = timeline()
    let a = t.addRequest("a", 0, 80)
    discard t.addRequest("b", 80, 160, byRequest(a))
    check verdicts(t, withLimit(proc(l: var VerdictLimits) =
      l.waterfallLinkMs = 81)).len == 0

  test "WATERFALL: a fork of quick requests reports its chain once":
    let t = timeline()
    let a = t.addRequest("a", 0, 60)
    let b = t.addRequest("b", 60, 120, byRequest(a))
    discard t.addRequest("c1", 120, 130, byRequest(b))
    discard t.addRequest("c2", 120, 130, byRequest(b))
    let vs = verdicts(t)
    check vs.len == 1 and vs[0].subject == "a -> b"

  test "WATERFALL: a slow branch is reported, not also the chain before it":
    let t = timeline()
    let a = t.addRequest("a", 0, 60)
    let b = t.addRequest("b", 60, 120, byRequest(a))
    discard t.addRequest("c1", 120, 300, byRequest(b))
    discard t.addRequest("c2", 120, 130, byRequest(b))
    let vs = verdicts(t)
    check vs.len == 1 and vs[0].subject == "a -> b -> c1"

  test "WATERFALL: requests asked together after one answer are one step":
    # One wait for the user: the answer, then everything asked at once.
    let t = timeline()
    let a = t.addRequest("a", 0, 60)
    discard t.addRequest("b1", 60, 180, byRequest(a))
    discard t.addRequest("b2", 60, 200, byRequest(a))
    discard t.addRequest("b3", 60, 150, byRequest(a))
    discard t.addRequest("b4", 60, 70, byRequest(a))   # quick, still asked
    let vs = verdicts(t)
    check vs.len == 1
    check vs[0].subject == "a -> b2" and vs[0].durationMs == 200
    check "asked for 4 together" in vs[0].message

  test "WATERFALL: requests asked one after another are not merged":
    let t = timeline()
    let a = t.addRequest("a", 0, 60)
    discard t.addRequest("b1", 60, 180, byRequest(a))
    discard t.addRequest("b2", 300, 400, byRequest(a))
    let vs = verdicts(t)
    check vs.len == 2
    check vs[0].subject == "a -> b1" and vs[1].subject == "a -> b2"
    check "asked for" notin vs[0].message and "asked for" notin vs[1].message

  test "WATERFALL: forks that go on in different chains are each reported":
    let t = timeline()
    let a = t.addRequest("a", 0, 60)
    let b = t.addRequest("b", 60, 120, byRequest(a))
    discard t.addRequest("c", 120, 200, byRequest(b))
    let d = t.addRequest("d", 60, 130, byRequest(a))
    discard t.addRequest("e", 130, 220, byRequest(d))
    let vs = verdicts(t)
    check vs.len == 2
    check vs[0].subject == "a -> b -> c" and vs[1].subject == "a -> d -> e"

  test "WATERFALL: a request cancelled before it delivered ends its wait":
    let t = timeline(5_000)
    let a = t.addRequest("a", 0, 80)
    discard t.addRequest("b", 80, -1, byRequest(a), endMs = 90)
    t.requests[^1].cancelled = true
    check verdicts(t).len == 0
    t.requests[^1].endMs = 300
    let vs = verdicts(t)
    check vs.len == 1 and vs[0].durationMs == 300

  test "WATERFALL: a cycle built by hand ends, whatever the limit":
    let t = timeline()
    discard t.addRequest("a", 0, 10, byRequest(2))
    discard t.addRequest("b", 30, 40, byRequest(1))
    check verdicts(t, withLimit(proc(l: var VerdictLimits) =
      l.waterfallLinkMs = 0)).len >= 0
    check verdicts(t, withLimit(proc(l: var VerdictLimits) =
      l.waterfallLinkMs = -10)).len >= 0

  test "SILENT_WAIT: info above 100 ms, warning above 200 ms":
    for (first, level, limit) in [(150'i64, vlInfo, 100'i64),
                                  (250'i64, vlWarning, 200'i64)]:
      let t = timeline()
      let i = t.addInteraction("click", 1000)
      discard t.addRequest("load", 1000, 1000 + first, byInteraction(i))
      let vs = verdicts(t)
      check vs.codes == @[vcSilentWait]
      check vs[0].level == level
      check vs[0].limitMs == limit
      check vs[0].subject == "click"
      check vs[0].atMs == 1000
      check vs[0].durationMs == first

  test "SILENT_WAIT: exactly the limit, an acknowledgement, no request":
    let t = timeline()
    let i = t.addInteraction("click", 0)
    discard t.addRequest("load", 0, 100, byInteraction(i))
    check verdicts(t).len == 0
    let u = timeline()
    let j = u.addInteraction("click", 0)
    discard u.addRequest("load", 0, 400, byInteraction(j))
    u.acks.add AckRecord(atMs: 10, what: "loading")
    check verdicts(u).len == 0
    let w = timeline()
    discard w.addInteraction("click", 0)
    discard w.addRequest("load", 0, 400)
    check verdicts(w).len == 0

  test "SILENT_WAIT: an acknowledgement before the interaction does not count":
    let t = timeline()
    t.acks.add AckRecord(atMs: 5, what: "earlier")
    let i = t.addInteraction("click", 10)
    discard t.addRequest("load", 10, 400, byInteraction(i))
    let vs = verdicts(t)
    check vs.codes == @[vcSilentWait]
    check vs[0].durationMs == 390

  test "SILENT_WAIT: an acknowledgement recorded before it at the same time does not count":
    # The reply's last mark and the next click at one clock reading: the
    # mark was recorded first, so it acknowledges nothing the click did.
    let t = timeline()
    t.acks.add AckRecord(atMs: 100, what: "mark reply")
    let i = t.addInteraction("select", 100)
    t.interactions[^1].firstAck = 1
    discard t.addRequest("load", 100, 700, byInteraction(i))
    let vs = verdicts(t)
    check vs.codes == @[vcSilentWait]
    check vs.len == 1 and vs[0].durationMs == 600

  test "SILENT_WAIT: never answered waits until the end of the timeline":
    let t = timeline(endMs = 700)
    let i = t.addInteraction("click", 100)
    discard t.addRequest("load", 100, -1, byInteraction(i))
    let vs = verdicts(t)
    check vs.codes == @[vcSilentWait]
    check vs[0].durationMs == 600

  test "SILENT_WAIT: a request cancelled before it delivered ends the wait":
    let t = timeline(5_000)
    let i = t.addInteraction("ask", 0)
    discard t.addRequest("talk", 0, -1, byInteraction(i), endMs = 50)
    t.requests[^1].cancelled = true
    check verdicts(t).len == 0
    t.requests[^1].endMs = 450
    let vs = verdicts(t)
    check vs.len == 1 and vs[0].durationMs == 450

  test "SILENT_WAIT vacuity: limits above the wait remove it":
    let t = timeline()
    let i = t.addInteraction("click", 0)
    discard t.addRequest("load", 0, 250, byInteraction(i))
    check verdicts(t, withLimit(proc(l: var VerdictLimits) =
      l.silentInfoMs = 251
      l.silentWarningMs = 300)).len == 0

  test "LONG_STALE_HOLD: info above 500 ms, warning above 1000 ms":
    for (first, level, limit) in [(600'i64, vlInfo, 500'i64),
                                  (1200'i64, vlWarning, 1000'i64)]:
      let t = timeline()
      discard t.addFlight(1, fwStale, 0, first, first, feAnswered,
                          element = "transcript")
      let vs = verdicts(t)
      check vs.codes == @[vcLongStaleHold]
      check vs[0].level == level
      check vs[0].limitMs == limit
      check vs[0].subject == "transcript"
      check vs[0].durationMs == first

  test "LONG_STALE_HOLD: exactly the limit is clean, and so is a loading wait":
    let t = timeline()
    discard t.addFlight(1, fwStale, 0, 500, 500, feAnswered)
    check verdicts(t).len == 0
    let u = timeline()
    discard u.addFlight(1, fwNothing, 0, 2000, 2000, feAnswered)
    check verdicts(u).len == 0

  test "LONG_STALE_HOLD: replaced flights make one wait run":
    let t = timeline()
    discard t.addFlight(7, fwStale, 0, -1, 100, feStopped)
    discard t.addFlight(7, fwStale, 100, -1, 200, feStopped)
    discard t.addFlight(7, fwStale, 200, 700, 700, feAnswered)
    let vs = verdicts(t)
    check vs.only(vcLongStaleHold).len == 1
    check vs.only(vcLongStaleHold)[0].durationMs == 700
    check vs.only(vcLongStaleHold)[0].subject == "value 7"
    check vs.only(vcAbandonedFlight).len == 2
    check vs.len == 3

  test "LONG_STALE_HOLD: a failure ends the hold, an open one runs to the end":
    let t = timeline(endMs = 3000)
    discard t.addFlight(1, fwStale, 0, -1, 800, feFailed)
    discard t.addFlight(2, fwStale, 1000, -1, -1, feOpen)
    let vs = verdicts(t)
    check vs.codes == @[vcLongStaleHold, vcLongStaleHold]
    check vs[0].durationMs == 800
    check vs[0].level == vlInfo
    check vs[1].durationMs == 2000
    check vs[1].level == vlWarning

  test "a timeline built without an end runs to its latest record":
    let t = PerfTimeline()
    discard t.addFlight(1, fwStale, 0, -1, -1, feOpen)
    t.acks.add AckRecord(atMs: 700, what: "later")
    let vs = verdicts(t)
    check vs.codes == @[vcLongStaleHold]
    check vs.len == 1 and vs[0].durationMs == 700

  test "LONG_STALE_HOLD vacuity: a limit above the hold removes it":
    let t = timeline()
    discard t.addFlight(1, fwStale, 0, 700, 700, feAnswered)
    check verdicts(t, withLimit(proc(l: var VerdictLimits) =
      l.staleInfoMs = 701)).len == 0

  test "PLACEHOLDER_FLASH: a placeholder replaced within 200 ms":
    for waiting in [fwNothing, fwRefreshing]:
      let t = timeline()
      discard t.addFlight(3, waiting, 100, 140, 140, feAnswered,
                          element = "list")
      let vs = verdicts(t)
      check vs.codes == @[vcPlaceholderFlash]
      check vs[0].level == vlInfo
      check vs[0].durationMs == 40
      check vs[0].limitMs == 200
      check vs[0].subject == "list"
      check vs[0].atMs == 100

  test "PLACEHOLDER_FLASH: 0 ms, exactly 200 ms, longer and stale are clean":
    for (waiting, first) in [(fwNothing, 0'i64), (fwNothing, 200'i64),
                             (fwNothing, 900'i64), (fwStale, 40'i64)]:
      let t = timeline()
      discard t.addFlight(1, waiting, 0, first, first, feAnswered)
      check verdicts(t).len == 0

  test "PLACEHOLDER_FLASH: a failure is not a flash":
    let t = timeline()
    discard t.addFlight(1, fwNothing, 0, -1, 40, feFailed)
    check verdicts(t).len == 0

  test "PLACEHOLDER_FLASH vacuity: a limit at the wait removes it":
    let t = timeline()
    discard t.addFlight(1, fwNothing, 0, 40, 40, feAnswered)
    check verdicts(t, withLimit(proc(l: var VerdictLimits) =
      l.flashMs = 40)).len == 0

  # A wait the View shows late (`waitShownAfter`): only what was visible.
  proc late(first: int64; shownAfter = 200'i64): PerfTimeline =
    ## A reply's wait starting at 100, answered `first` ms later, its
    ## indicator shown `shownAfter` ms after the start.
    result = timeline()
    discard result.addFlight(1, fwNothing, 100, 100 + first, 100 + first,
                             feAnswered, element = "reply")
    result.flights[^1].waitShownAfterMs = shownAfter

  test "PLACEHOLDER_FLASH: a wait answered before it was shown is clean":
    check verdicts(late(40)).len == 0
    check verdicts(late(131)).len == 0
    check verdicts(late(199)).len == 0
    # Answered at the very reading the wait was due: the answer wins.
    check verdicts(late(200)).len == 0

  test "PLACEHOLDER_FLASH: a wait shown late counts only while visible":
    let one = verdicts(late(201))
    check one.codes == @[vcPlaceholderFlash]
    check one.len == 1 and one[0].durationMs == 1 and one[0].atMs == 300
    let vs = verdicts(late(300))
    check vs.codes == @[vcPlaceholderFlash]
    check vs.len == 1 and vs[0].durationMs == 100 and vs[0].atMs == 300 and
      vs[0].subject == "reply" and vs[0].limitMs == 200
    check verdicts(late(399)).len == 1   # visible for 199 ms
    check verdicts(late(400)).len == 0   # visible for exactly the limit
    check verdicts(late(605)).len == 0   # visible long enough to read
    # 0 is at once, as before: the whole wait counts.
    let now = verdicts(late(131, 0))
    check now.codes == @[vcPlaceholderFlash]
    check now.len == 1 and now[0].durationMs == 131 and now[0].atMs == 100

  test "PLACEHOLDER_FLASH: a wait run keeps the time its wait appears":
    let t = timeline()
    discard t.addFlight(1, fwNothing, 0, -1, 50, feStopped)
    t.flights[^1].waitShownAfterMs = 200
    discard t.addFlight(1, fwNothing, 50, 260, 260, feAnswered)
    t.flights[^1].waitShownAfterMs = 150
    let vs = verdicts(t).only(vcPlaceholderFlash)
    check vs.len == 1 and vs[0].atMs == 200 and vs[0].durationMs == 60

  test "PLACEHOLDER_FLASH: a replacing flight that restarts the delay is measured from its wait":
    # The first wait was due at 200 but the flight was replaced at 50; the
    # View started its delay again, so the wait appeared at 250.
    let t = timeline()
    let i = t.addInteraction("type", 0)
    discard t.addRequest("search", 0, -1, byInteraction(i), endMs = -1)
    let a = t.addFlight(1, fwNothing, 0, -1, 50, feStopped, element = "list")
    t.flights[^1].waitShownAfterMs = 200
    t.acks.add AckRecord(atMs: 0, what: "waiting list", flight: a)
    let b = t.addFlight(1, fwNothing, 50, 300, 300, feAnswered, element = "list")
    t.flights[^1].waitShownAfterMs = 200
    t.acks.add AckRecord(atMs: 50, what: "waiting list", flight: b)
    let vs = verdicts(t)
    let flash = vs.only(vcPlaceholderFlash)
    check flash.len == 1 and flash[0].atMs == 250 and flash[0].durationMs == 50
    # The acknowledgement agrees: the interaction waited until 250.
    let silent = vs.only(vcSilentWait)
    check silent.len == 1 and silent[0].durationMs == 250

  test "PLACEHOLDER_FLASH: a wait run is visible from its earliest wait":
    proc pair(delayA, endA, delayB, answer: int64): seq[Verdict] =
      let t = timeline()
      discard t.addFlight(1, fwNothing, 0, -1, endA, feStopped)
      t.flights[^1].waitShownAfterMs = delayA
      discard t.addFlight(1, fwNothing, endA, answer, answer, feAnswered)
      t.flights[^1].waitShownAfterMs = delayB
      verdicts(t).only(vcPlaceholderFlash)
    # Appeared at 200, still there when the flight was replaced at 300.
    let kept = pair(200, 300, 0, 350)
    check kept.len == 1 and kept[0].atMs == 200 and kept[0].durationMs == 150
    # Replaced at the very reading it was due: the second flight shows it.
    let atDue = pair(200, 200, 0, 260)
    check atDue.len == 1 and atDue[0].atMs == 200 and atDue[0].durationMs == 60
    # No delay: the whole run counts, as before.
    let plain = pair(0, 50, 0, 120)
    check plain.len == 1 and plain[0].atMs == 0 and plain[0].durationMs == 120

  test "a delay too long to add to a time is a wait never shown":
    check verdicts(late(605, high(int64))).len == 0

  test "PLACEHOLDER_FLASH vacuity: a limit at the visible time removes it":
    check verdicts(late(300), withLimit(proc(l: var VerdictLimits) =
      l.flashMs = 100)).len == 0
    check verdicts(late(300), withLimit(proc(l: var VerdictLimits) =
      l.flashMs = 101)).len == 1

  test "SILENT_WAIT: a wait shown late acknowledges only when it appears":
    proc send(first: int64; shownAfter = 200'i64;
              ending = feAnswered; endMs = -2'i64): PerfTimeline =
      result = timeline()
      let i = result.addInteraction("send", 0)
      discard result.addRequest("reply", 0, first, byInteraction(i))
      let f = result.addFlight(1, fwNothing, 0,
        (if ending == feAnswered: first else: -1),
        (if endMs == -2: first else: endMs), ending, element = "reply")
      result.flights[^1].waitShownAfterMs = shownAfter
      result.acks.add AckRecord(atMs: 0, what: "waiting reply", flight: f)
    # Answered before the indicator was due: nothing acknowledged the send
    # until the answer.
    let quick = verdicts(send(131))
    check quick.codes == @[vcSilentWait]
    check quick.len == 1 and quick[0].durationMs == 131 and
      quick[0].level == vlInfo
    # The indicator appeared at 200: that is the acknowledgement.
    let slow3g = verdicts(send(605))
    check slow3g.codes == @[vcSilentWait]
    check slow3g.len == 1 and slow3g[0].durationMs == 200 and
      slow3g[0].level == vlInfo
    # Shown at once, as before: acknowledged at once (and a flash).
    check verdicts(send(131, 0)).codes == @[vcPlaceholderFlash]
    # The View's own feedback at once (the prompt shown) acknowledges it.
    let shown = send(605)
    shown.acks.add AckRecord(atMs: 0, what: "prompt shown")
    check verdicts(shown).len == 0
    # A flight that answered before its wait was due never showed it, even
    # when the interaction's own request is still running.
    let other = timeline()
    let j = other.addInteraction("send", 0)
    discard other.addRequest("log", 0, 600, byInteraction(j))
    let g = other.addFlight(2, fwNothing, 0, 100, 100, feAnswered,
                            element = "reply")
    other.flights[^1].waitShownAfterMs = 200
    other.acks.add AckRecord(atMs: 0, what: "waiting reply", flight: g)
    let ov = verdicts(other).only(vcSilentWait)
    check ov.len == 1 and ov[0].durationMs == 600 and ov[0].level == vlWarning
    # A stream whose first chunk came before its wait was due never showed
    # it, though the stream ended later, or is still open.
    for (ending, endMs) in [(feAnswered, 600'i64), (feOpen, -1'i64)]:
      let streamed = timeline()
      let k = streamed.addInteraction("send", 0)
      discard streamed.addRequest("log", 0, 600, byInteraction(k))
      let h = streamed.addFlight(3, fwNothing, 0, 100, endMs, ending,
                                 element = "reply")
      streamed.flights[^1].waitShownAfterMs = 200
      streamed.acks.add AckRecord(atMs: 0, what: "waiting reply", flight: h)
      let sv = verdicts(streamed).only(vcSilentWait)
      check sv.len == 1 and sv[0].durationMs == 600 and
        sv[0].level == vlWarning
    # A wait begun before the interaction acknowledges it when it appears
    # afterwards, and not when it had appeared before.
    for (at, silent) in [(100'i64, 100'i64), (250'i64, 350'i64)]:
      let begun = timeline()
      let w = begun.addFlight(4, fwNothing, 0, 600, 600, feAnswered,
                              element = "reply")
      begun.flights[^1].waitShownAfterMs = 200
      begun.acks.add AckRecord(atMs: 0, what: "waiting reply", flight: w)
      let m = begun.addInteraction("save", at)
      begun.interactions[^1].firstAck = begun.acks.len
      discard begun.addRequest("save", at, 600, byInteraction(m))
      let bv = verdicts(begun, withLimit(proc(l: var VerdictLimits) =
        l.silentInfoMs = 99)).only(vcSilentWait)
      check bv.len == 1 and bv[0].atMs == at and bv[0].durationMs == silent
    # A flight stopped before its wait was due never showed it.
    let stopped = verdicts(send(600, ending = feStopped, endMs = 50))
    check stopped.only(vcSilentWait).len == 1 and
      stopped.only(vcSilentWait)[0].durationMs == 600 and
      stopped.only(vcSilentWait)[0].level == vlWarning

  test "ABANDONED_FLIGHT: stopped before anything showed, after a request":
    let t = timeline()
    discard t.addFlight(1, fwNothing, 0, -1, 300, feStopped,
                        element = "transcript")
    let vs = verdicts(t)
    check vs.codes == @[vcAbandonedFlight]
    check vs[0].level == vlInfo
    check vs[0].durationMs == 300
    check vs[0].subject == "transcript"
    let u = timeline()
    discard u.addFlight(1, fwNothing, 0, -1, 300, feStopped, requests = 0)
    discard u.addFlight(2, fwNothing, 0, 20, 300, feStopped)
    check verdicts(u).only(vcAbandonedFlight).len == 0

  test "STACKED_REPEAT: the same question asked again during its call":
    let t = timeline()
    discard t.addFlight(1, fwNothing, 0, -1, 50, feStopped, requests = 1)
    discard t.addFlight(1, fwNothing, 50, 900, 900, feAnswered, repeat = true)
    let vs = verdicts(t)
    check vs.only(vcStackedRepeat).len == 1
    check vs.only(vcStackedRepeat)[0].level == vlWarning
    check vs.only(vcStackedRepeat)[0].atMs == 50
    let u = timeline()
    discard u.addFlight(1, fwNothing, 50, 900, 900, feAnswered)
    check verdicts(u).only(vcStackedRepeat).len == 0

  test "verdicts are ordered by start, then by code":
    let t = timeline()
    discard t.addFlight(1, fwNothing, 300, -1, 400, feStopped)
    let i = t.addInteraction("click", 0)
    discard t.addRequest("load", 0, 250, byInteraction(i))
    discard t.addFlight(2, fwNothing, 0, 100, 100, feAnswered)
    let vs = verdicts(t)
    check vs.codes == @[vcSilentWait, vcPlaceholderFlash, vcAbandonedFlight]

# ---------------------------------------------------------------------------
# Recording
# ---------------------------------------------------------------------------

when not defined(js):
  const slow = NetworkProfile(name: "test-150", label: "Test 150",
    latencyMs: 150)

  proc settle(ctx: FakeAsyncContext) =
    for _ in 0 ..< 4:
      ctx.runPending()
      drainPlatformCallbacks()

  proc step(ctx: FakeAsyncContext; ms: int) =
    ctx.settle()
    for _ in 0 ..< ms:
      ctx.advance(1)
      ctx.settle()

  proc answer(sim: NetworkSimulator; op: string; value: int): PlatformFuture[int] =
    sim.simulate[:int](op,
      proc(): PlatformFuture[int] = newCompletedFuture(value),
      proc(v: int): int = 8)

  type ChainRun = object
    firstStatus, secondStatus: AsyncStatus
    secondValue: int
    readyAt: int64
    timeline: PerfTimeline

  proc runChain(profile: NetworkProfile; record: bool): ChainRun =
    ## An answer that becomes the next question: `second` asks only once
    ## `first` has answered, the dependency that makes a waterfall.
    let ctx = newFakeAsyncContext()
    ctx.install()
    defer: ctx.uninstall()
    let sim = newNetworkSimulator(profile)
    if record: discard startTimeline()
    var first: AsyncValue[int]
    var second: AsyncValue[int]
    var disposeAll: proc()
    interaction("load", proc() =
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        first = createAsync[int, int](proc(): int = 1,
          proc(q: int): PlatformFuture[int] = sim.answer("first", q + 1))
        second = createAsync[Option[int], int](
          proc(): Option[int] =
            if first.ready: some(first.val) else: none(int),
          proc(q: Option[int]): PlatformFuture[int] =
            sim.answer("second", q.get * 10)))
    let start = monotonicNowMs()
    result.readyAt = -1
    for _ in 0 ..< 1000:
      if second.ready:
        result.readyAt = monotonicNowMs() - start
        break
      ctx.step(1)
    result.firstStatus = first.status
    result.secondStatus = second.status
    result.secondValue = second.val
    result.timeline = (if record: stopTimeline() else: nil)
    disposeAll()

  suite "verdict recording":
    test "nothing a program does changes with a timeline":
      let plain = runChain(slow, record = false)
      let recorded = runChain(slow, record = true)
      check plain.secondValue == 20
      check recorded.secondValue == plain.secondValue
      check recorded.firstStatus == plain.firstStatus
      check recorded.secondStatus == plain.secondStatus
      check recorded.readyAt == plain.readyAt
      check plain.readyAt == 300

    test "an answer that changes the next question records a WATERFALL":
      let run = runChain(slow, record = true)
      let t = run.timeline
      when isonimDiagnostics:
        check t.interactions.len == 1
        check t.requests.len == 2
        check t.requests[0].op == "first"
        check t.requests[0].cause.kind == ckInteraction
        check t.requests[1].op == "second"
        check t.requests[1].cause.kind == ckRequest
        check t.requests[1].cause.id == t.requests[0].id
        check t.requests[1].startMs == 150
        check t.requests[1].firstMs == 300
        check t.flights.len == 2
        check t.flights[0].requests == 1
        check t.flights[0].waiting == fwNothing
        check t.flights[0].firstMs == 150
        let w = verdicts(t).only(vcWaterfall)
        check w.len == 1
        check w.len == 1 and w[0].subject == "first -> second"
        check w.len == 1 and w[0].durationMs == 300
      else:
        check t.requests.len == 0 and t.flights.len == 0
        check verdicts(t).len == 0

    test "an answer processed after its delivery still links the next call":
      # The service does 5 ms of work on the response before answering, so
      # the next call starts at another clock reading than the delivery: the
      # same-turn rule cannot link it, the settle of the first value does.
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var first, second: AsyncValue[int]
      var disposeAll: proc()
      interaction("load", proc() =
        createRoot proc(dispose: proc()) =
          disposeAll = dispose
          first = createAsync[int, int](proc(): int = 1,
            proc(q: int): PlatformFuture[int] =
              let d = newDeferred[int]("processed")
              sim.answer("first", q).onComplete(
                proc(v: int) = discard scheduleAt(5, proc() = d.resolve(v + 1)),
                proc(m: string) = d.reject(m))
              d.future)
          second = createAsync[Option[int], int](
            proc(): Option[int] =
              if first.ready: some(first.val) else: none(int),
            proc(q: Option[int]): PlatformFuture[int] =
              sim.answer("second", q.get * 10)))
      ctx.step(400)
      let t = stopTimeline()
      check second.ready and second.val == 20
      when isonimDiagnostics:
        check t.requests.len == 2
        check t.requests.len == 2 and t.requests[1].startMs == 155
        check t.requests.len == 2 and t.requests[1].cause == byRequest(t.requests[0].id)
        let w = verdicts(t).only(vcWaterfall)
        check w.len == 1 and w[0].subject == "first -> second"
      else:
        check t.requests.len == 0
      disposeAll()

    test "a chain continued in a service callback records a WATERFALL":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var got = 0
      sim.answer("page1", 1).onComplete(
        proc(v: int) =
          sim.answer("page2", 2).onComplete(
            proc(w: int) = got = v + w,
            proc(m: string) = discard),
        proc(m: string) = discard)
      ctx.step(400)
      let t = stopTimeline()
      check got == 3
      when isonimDiagnostics:
        check t.requests.len == 2
        check t.requests.len == 2 and t.requests[1].cause.kind == ckRequest
        check verdicts(t).only(vcWaterfall).len == 1
      else:
        check t.requests.len == 0

    test "an interaction whose wait shows nothing records a SILENT_WAIT":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      let q = createSignal(1)
      var v: AsyncValue[int]
      var disposeAll: proc()
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        v = createAsync[int, int](proc(): int = q.val,
          proc(n: int): PlatformFuture[int] = sim.answer("load", n))
      ctx.step(200)
      check v.ready
      discard startTimeline()
      interaction("next", proc() = q.val = 2)
      check v.pending
      ctx.step(200)
      let t = stopTimeline()
      check v.val == 2
      when isonimDiagnostics:
        let vs = verdicts(t)
        check vs.codes == @[vcSilentWait]
        check vs.len == 1 and vs[0].durationMs == 150
        check vs.len == 1 and vs[0].level == vlInfo
        check t.flights.len == 1 and t.flights[0].waiting == fwStale
      else:
        check verdicts(t).len == 0
      disposeAll()

    test "a value that keeps no previous answer waits with a placeholder":
      # The same click as above, on a value whose new question is a first
      # load: nothing older is shown, so the wait is a placeholder (no stale
      # hold), shown at once (no silent wait), and a short one is a flash.
      for latency in [150, 600]:
        let ctx = newFakeAsyncContext()
        ctx.install()
        let sim = newNetworkSimulator(NetworkProfile(name: "test-" & $latency,
          label: "Test", latencyMs: latency))
        let q = createSignal(1)
        var v: AsyncValue[int]
        var disposeAll: proc()
        createRoot proc(dispose: proc()) =
          disposeAll = dispose
          v = createAsync[int, int](proc(): int = q.val,
            proc(n: int): PlatformFuture[int] = sim.answer("load", n),
            keepPrevious = false)
        ctx.step(latency + 50)
        check v.ready
        discard startTimeline()
        interaction("next", proc() = q.val = 2)
        check v.loading
        ctx.step(latency + 50)
        let t = stopTimeline()
        check v.val == 2
        when isonimDiagnostics:
          check t.flights.len == 1 and t.flights[0].waiting == fwNothing
          let vs = verdicts(t)
          if latency < 200:
            check vs.codes == @[vcPlaceholderFlash]
            check vs.len == 1 and vs[0].durationMs == latency
          else:
            check vs.len == 0
        else:
          check verdicts(t).len == 0
        disposeAll()
        ctx.uninstall()

    test "refresh during a call records STACKED_REPEAT and ABANDONED_FLIGHT":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var v: AsyncValue[int]
      var disposeAll: proc()
      interaction("load", proc() =
        createRoot proc(dispose: proc()) =
          disposeAll = dispose
          v = createAsync[int, int](proc(): int = 1,
            proc(n: int): PlatformFuture[int] = sim.answer("load", n)))
      ctx.step(50)
      interaction("retry", proc() = v.refresh())
      ctx.step(300)
      let t = stopTimeline()
      check v.ready and v.val == 1
      when isonimDiagnostics:
        let vs = verdicts(t)
        check vs.only(vcStackedRepeat).len == 1
        check vs.only(vcAbandonedFlight).len == 1
        check t.flights.len == 2 and t.flights[1].repeat
      else:
        check verdicts(t).len == 0
      disposeAll()

    test "the instant profile records no time-based verdict":
      let run = runChain(InstantNetwork, record = true)
      check run.secondValue == 20
      when isonimDiagnostics:
        check run.timeline.requests.len == 2
      check verdicts(run.timeline).len == 0

    test "without a timeline the hooks record nothing":
      let t = stopTimeline()
      check t.requests.len == 0 and t.flights.len == 0
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      var got = 0
      interaction("click", proc() =
        sim.answer("x", 5).onComplete(proc(v: int) = got = v,
                                      proc(m: string) = discard))
      ctx.step(200)
      check got == 5
      # What ran without a timeline leaves nothing behind for the next one,
      # an operation that raised included.
      try:
        discard sim.simulate[:int]("raising", proc(): PlatformFuture[int] =
          raise newException(ValueError, "op"), proc(v: int): int = 8)
      except ValueError: discard
      discard startTimeline()
      got = 0
      sim.answer("y", 6).onComplete(proc(v: int) = got = v,
                                    proc(m: string) = discard)
      ctx.step(200)
      let after = stopTimeline()
      check got == 6
      when isonimDiagnostics:
        check after.requests.len == 1
        check after.requests.len == 1 and after.requests[0].op == "y" and
          after.requests[0].cause.kind == ckNone and
          after.requests[0].flight == 0 and after.requests[0].firstMs == 150
      else:
        check after.requests.len == 0

    test "a settle that raises does not cause what starts later":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var disposeAll: proc()
      var v: AsyncValue[int]
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        v = createAsync[int, int](proc(): int = 1,
          proc(q: int): PlatformFuture[int] = sim.answer("first", q),
          onDone = proc(q: int; value: int) =
            raise newException(ValueError, "boom"))
      var raised = false
      try:
        ctx.step(200)
      except ValueError:
        raised = true
      check raised
      ctx.step(1000)
      var got = 0
      sim.answer("unrelated", 3).onComplete(proc(x: int) = got = x,
                                            proc(m: string) = discard)
      ctx.step(200)
      let t = stopTimeline()
      check got == 3
      when isonimDiagnostics:
        check t.requests.len == 2
        check t.requests.len == 2 and t.requests[1].cause.kind == ckNone
      check verdicts(t).only(vcWaterfall).len == 0
      disposeAll()

    test "an operation that raises inside another leaves its request alone":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var got = 0
      let outer = sim.simulate[:int]("outer", proc(): PlatformFuture[int] =
        try:
          discard sim.simulate[:int]("inner", proc(): PlatformFuture[int] =
            raise newException(ValueError, "inner op"), proc(v: int): int = 8)
        except ValueError: discard
        newCompletedFuture(7), proc(v: int): int = 8)
      outer.onComplete(proc(v: int) = got = v, proc(m: string) = discard)
      ctx.step(300)
      let t = stopTimeline()
      check got == 7
      when isonimDiagnostics:
        check t.requests.len == 1
        check t.requests.len == 1 and t.requests[0].op == "outer" and
          t.requests[0].firstMs == 150 and t.requests[0].endMs == 150
      else:
        check t.requests.len == 0

    test "the settle's cause is the request that delivered last":
      # The first request is slow and the second quick; the answer waits
      # for the slow one, so the next value's call follows from it.
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let slowSim = newNetworkSimulator(slow)
      let quickSim = newNetworkSimulator(NetworkProfile(name: "test-20",
        label: "Test 20", latencyMs: 20))
      discard startTimeline()
      var first, second: AsyncValue[int]
      var disposeAll: proc()
      interaction("load", proc() =
        createRoot proc(dispose: proc()) =
          disposeAll = dispose
          first = createAsync[int, int](proc(): int = 1,
            proc(q: int): PlatformFuture[int] =
              let d = newDeferred[int]("both")
              slowSim.answer("slow", q).onComplete(
                proc(v: int) = d.resolve(v + 1),
                proc(m: string) = d.reject(m))
              quickSim.answer("quick", q).onComplete(
                proc(v: int) = discard, proc(m: string) = discard)
              d.future)
          second = createAsync[Option[int], int](
            proc(): Option[int] =
              if first.ready: some(first.val) else: none(int),
            proc(q: Option[int]): PlatformFuture[int] =
              slowSim.answer("second", q.get * 10)))
      ctx.step(400)
      let t = stopTimeline()
      check second.ready and second.val == 20
      when isonimDiagnostics:
        check t.requests.len == 3
        check t.requests.len == 3 and t.requests[0].op == "slow" and
          t.requests[2].op == "second" and
          t.requests[2].cause == byRequest(t.requests[0].id)
        let w = verdicts(t).only(vcWaterfall)
        check w.len == 1 and w[0].subject == "slow -> second"
      else:
        check t.requests.len == 0
      disposeAll()

    test "a timeline started inside an interaction starts with no cause":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var got = 0
      interaction("outer", proc() =
        interaction("inner", proc() = discard startTimeline())
        # The new timeline has no interaction: nothing here is caused by
        # the old one's.
        sim.answer("after", 1).onComplete(proc(v: int) = got = v,
                                          proc(m: string) = discard))
      ctx.step(200)
      let t = stopTimeline()
      check got == 1
      when isonimDiagnostics:
        check t.requests.len == 1
        check t.requests.len == 1 and t.requests[0].cause.kind == ckNone

    test "acknowledgements and readiness marks are recorded":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let marks = newReadinessMarks("screen")
      discard startTimeline()
      ctx.step(30)
      acknowledge("typing")
      ctx.step(20)
      marks.mark("list")
      let t = stopTimeline()
      when isonimDiagnostics:
        check t.acks.len == 2
        check t.acks.len == 2 and t.acks[0].atMs == 30 and
          t.acks[0].what == "typing"
        check t.acks.len == 2 and t.acks[1].atMs == 50 and
          t.acks[1].what == "mark list"
      else:
        check t.acks.len == 0

    test "a wait shown late is recorded on its flight and carried on":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(NetworkProfile(name: "test-300",
        label: "Test 300", latencyMs: 300))
      let marks = newReadinessMarks("screen")
      let q = createSignal(1)
      var v: AsyncValue[int]
      var disposeAll: proc()
      # No timeline: nothing is kept, nothing raises.
      waitShownAfter("box", 200)
      let live = startTimeline()
      interaction("load", proc() =
        createRoot proc(dispose: proc()) =
          disposeAll = dispose
          v = createAsync[int, int](proc(): int = q.val,
            proc(n: int): PlatformFuture[int] = sim.answer("load", n),
            marks = marks, element = "box", keepPrevious = false))
      check v.loading
      waitShownAfter("other", 50)   # another subject: nothing
      waitShownAfter("box", -1)     # below 0: nothing
      when isonimDiagnostics:
        check live.flights.len == 1 and live.flights[0].waitShownAfterMs == 0
      ctx.step(20)
      waitShownAfter("box", 200)    # the delay starts 20 ms into the wait
      ctx.step(30)
      # Replaced 50 ms in, before anything showed: the same wait run.
      interaction("next", proc() = q.val = 2)
      ctx.step(400)
      check v.ready and v.val == 2
      waitShownAfter("box", 10)     # after the answer: nothing
      let t = stopTimeline()
      when isonimDiagnostics:
        check t.flights.len == 2
        if t.flights.len == 2:
          check t.flights[0].waitShownAfterMs == 220
          check t.flights[0].ending == feStopped and t.flights[0].endMs == 50
          # Due at 220 from the run's start: 170 after the second's start.
          check t.flights[1].waitShownAfterMs == 170
          check t.flights[1].startMs == 50 and t.flights[1].firstMs == 350
          var waits: seq[int]
          for a in t.acks:
            if a.flight != 0: waits.add a.flight
          check waits == @[t.flights[0].id, t.flights[1].id]
        # Visible from 220 to 350: a flash of 130 ms, and the first flight
        # abandoned. Nothing acknowledged either interaction before the wait
        # appeared at 220 (the first answer, discarded, came at 300).
        let vs = verdicts(t)
        # "load" and the first flight both at 0: ordered by code there.
        check vs.codes == @[vcSilentWait, vcAbandonedFlight, vcSilentWait,
                            vcPlaceholderFlash]
        let flash = vs.only(vcPlaceholderFlash)
        check flash.len == 1 and flash[0].atMs == 220 and
          flash[0].durationMs == 130
        let silent = vs.only(vcSilentWait)
        check silent.len == 2 and silent[0].subject == "load" and
          silent[0].durationMs == 220 and silent[0].level == vlWarning
        check silent.len == 2 and silent[1].subject == "next" and
          silent[1].durationMs == 170 and silent[1].level == vlInfo
      else:
        check t.flights.len == 0 and t.acks.len == 0
      disposeAll()

    test "a wait carried on over an older answer still acknowledges":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(NetworkProfile(name: "test-300",
        label: "Test 300", latencyMs: 300))
      let marks = newReadinessMarks("screen")
      let q = createSignal(1)
      var v: AsyncValue[int]
      var disposeAll: proc()
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        v = createAsync[int, int](proc(): int = q.val,
          proc(n: int): PlatformFuture[int] = sim.answer("load", n),
          marks = marks, element = "box")
      ctx.step(300)
      check v.ready and v.val == 1
      let live = startTimeline()
      interaction("again", proc() = v.refresh(pending = true))
      waitShownAfter("box", 200)        # due at 200
      ctx.step(50)
      q.val = 2                         # the old answer stays, quietly
      ctx.step(300)
      check v.ready and v.val == 2
      q.val = 3                         # nothing to carry on
      waitShownAfter("box", 200)        # no sign of a wait: nothing
      ctx.step(10)
      q.val = 4
      ctx.step(300)
      discard stopTimeline()
      when isonimDiagnostics:
        check live.flights.len == 4
        if live.flights.len == 4:
          check live.flights[0].waiting == fwRefreshing and
            live.flights[0].waitShownAfterMs == 200
          check live.flights[1].waiting == fwStale and
            live.flights[1].waitShownAfterMs == 150
          check live.flights[2].waiting == fwStale and
            live.flights[2].waitShownAfterMs == 0
          check live.flights[3].waitShownAfterMs == 0
          var waits: seq[int]
          for a in live.acks:
            if a.flight != 0: waits.add a.flight
          check waits == @[live.flights[0].id, live.flights[1].id]
          let silent = verdicts(live).only(vcSilentWait)
          check silent.len == 1 and silent[0].subject == "again" and
            silent[0].durationMs == 200
      disposeAll()

    test "a wait replaced at the very reading it was due acknowledges then":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(NetworkProfile(name: "test-300",
        label: "Test 300", latencyMs: 300))
      let marks = newReadinessMarks("screen")
      let q = createSignal(1)
      var v: AsyncValue[int]
      var disposeAll: proc()
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        v = createAsync[int, int](proc(): int = q.val,
          proc(n: int): PlatformFuture[int] = sim.answer("load", n),
          marks = marks, element = "box")
      ctx.step(300)
      let live = startTimeline()
      interaction("again", proc() = v.refresh(pending = true))
      waitShownAfter("box", 200)
      ctx.step(200)
      q.val = 2
      ctx.step(300)
      check v.ready and v.val == 2
      discard stopTimeline()
      when isonimDiagnostics:
        check live.flights.len == 2 and live.flights[1].waiting == fwStale and
          live.flights[1].waitShownAfterMs == 0
        let silent = verdicts(live).only(vcSilentWait)
        check silent.len == 1 and silent[0].subject == "again" and
          silent[0].durationMs == 200 and silent[0].level == vlInfo
      disposeAll()

    test "a wait that is never to be shown is recorded and carried on":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(NetworkProfile(name: "test-300",
        label: "Test 300", latencyMs: 300))
      let marks = newReadinessMarks("screen")
      let q = createSignal(1)
      var v: AsyncValue[int]
      var disposeAll: proc()
      let live = startTimeline()
      ctx.step(5)
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        v = createAsync[int, int](proc(): int = q.val,
          proc(n: int): PlatformFuture[int] = sim.answer("load", n),
          marks = marks, element = "box", keepPrevious = false)
      ctx.step(5)
      waitShownAfter("box", high(int64))
      ctx.step(5)
      q.val = 2
      ctx.step(310)
      check v.ready and v.val == 2
      discard stopTimeline()
      when isonimDiagnostics:
        check live.flights.len == 2
        check verdicts(live).only(vcPlaceholderFlash).len == 0
      disposeAll()

    test "a wait reported after the first chunk, or before a later restart, is not kept":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(NetworkProfile(name: "test-100",
        label: "Test 100", latencyMs: 100))
      let marks = newReadinessMarks("screen")
      let q = createSignal(some(1))
      let r = createSignal(some(1))
      var s: AsyncValue[string]
      var v: AsyncValue[int]
      var disposeAll: proc()
      let live = startTimeline()
      createRoot proc(dispose: proc()) =
        disposeAll = dispose
        s = createAsyncStream[Option[int], string, string](
          proc(): Option[int] = q.val,
          proc(n: Option[int]): ServiceStream[string] =
            sim.simulateStream[:string]("talk",
              newServiceStream[string](proc(e: StreamEmitter[string]) =
                e.emit("a")
                discard scheduleAt(500, proc() = e.finish())), textBytes),
          init = proc(n: Option[int]): string = "",
          fold = proc(acc: var string; c: string) = acc.add(c),
          marks = marks, element = "talk")
        v = createAsync[Option[int], int](proc(): Option[int] = r.val,
          proc(n: Option[int]): PlatformFuture[int] = sim.answer("load", n.get),
          marks = marks, element = "box", keepPrevious = false)
      ctx.step(10)
      waitShownAfter("talk", 200)       # due at 210
      waitShownAfter("box", 200)        # due at 210
      ctx.step(40)
      r.val = none(int)                 # "box" stopped at 50, nothing shown
      ctx.step(50)
      r.val = some(2)                   # restarted at 100: a new wait
      ctx.step(20)
      check s.ready and not s.done      # "talk" showed its first chunk
      waitShownAfter("talk", 200)       # after the first chunk: nothing
      ctx.step(30)
      q.val = some(2)                   # replaced at 150, after a chunk
      when isonimDiagnostics:
        var talk, box: seq[FlightRecord]
        for f in live.flights:
          if f.element == "talk": talk.add f
          elif f.element == "box": box.add f
        check talk.len == 2 and box.len == 2
        if talk.len == 2 and box.len == 2:
          check talk[0].waitShownAfterMs == 210
          check talk[1].startMs == 150 and talk[1].waitShownAfterMs == 0
          check box[0].waitShownAfterMs == 210 and box[0].endMs == 50
          check box[1].startMs == 100 and box[1].waitShownAfterMs == 0
      discard stopTimeline()
      disposeAll()

    test "a stream is recorded, and its cancel ends the wait":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      discard startTimeline()
      var chunks = 0
      var sub: StreamSubscription
      interaction("ask", proc() =
        let s = sim.simulateStream[:string]("talk",
          newServiceStream[string](proc(e: StreamEmitter[string]) =
            e.emit("a")
            e.finish()), textBytes)
        sub = s(StreamSink[string](onChunk: proc(c: string) = inc chunks)))
      ctx.step(50)
      sub.cancel()
      ctx.step(400)
      let t = stopTimeline()
      check chunks == 0
      when isonimDiagnostics:
        check t.requests.len == 1
        check t.requests.len == 1 and t.requests[0].cancelled and
          t.requests[0].endMs == 50 and t.requests[0].firstMs == -1 and
          t.requests[0].cause == byInteraction(1)
      check verdicts(t).len == 0

    test "a stream's deliveries are recorded before its subscriber hears them":
      let ctx = newFakeAsyncContext()
      ctx.install()
      defer: ctx.uninstall()
      let sim = newNetworkSimulator(slow)
      var heard: seq[int64]
      var finished = false
      let s = sim.simulateStream[:string]("talk",
        newServiceStream[string](proc(e: StreamEmitter[string]) =
          e.emit("a")
          e.emit("b")
          e.finish()), textBytes)
      let tl = startTimeline()
      proc onChunk(c: string) =
        when isonimDiagnostics: heard.add tl.requests[0].firstMs
        else: heard.add 0
      discard s(StreamSink[string](onChunk: onChunk,
        onDone: proc() = finished = true))
      ctx.step(400)
      let t = stopTimeline()
      check finished and heard.len == 2
      when isonimDiagnostics:
        check t.requests.len == 1
        check t.requests.len == 1 and t.requests[0].firstMs > 0 and
          t.requests[0].endMs >= t.requests[0].firstMs and
          not t.requests[0].cancelled
        check heard.len == 2 and heard[0] == t.requests[0].firstMs
