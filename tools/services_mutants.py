#!/usr/bin/env python3
"""Mutation pass over src/isonim/services (manual tool, not run by CI).

Usage, from the repository root with `nim` (and `node`, for the one JS leg)
on PATH and the nim-everywhere sibling checkout in place:
`python3 tools/services_mutants.py [--out FILE] [ID-PREFIX ...]`

Each mutant applies one small change to one line of a services module,
runs the tests that cover that module (stopping at the first failure),
records "killed" or "survived" and restores the file, also when
interrupted. Results go to build/services-mutants/results.jsonl (one JSON
object per mutant); a rerun resumes, skipping mutants already recorded,
so delete the file to start over. ID prefixes (S, D, R, P, N, F, C, A, O,
V) select a subset. A mutant whose target text is no longer on its line is
looked up within eight lines and reported "invalid" when it cannot be
found. The suites run the C backend with the default memory manager only.
"""

import json
import os
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
H = "-d:isonimHydrateAnswers"
ASYNC = ["test_async_value", "test_async_stream", "test_async_provisional",
         "test_async_fundamentals", "test_async_edges", "test_async_outcome",
         "test_async_fold", "test_async_settled_future_timing",
         "test_server_value", "test_stream_loading", "test_error_routing",
         "test_callbacks", "test_fan_out", "test_actions", "test_action",
         "test_loading_boundary", "test_async_answered_now@" + H,
         "test_answer_recorder"]
# The tests run for a mutant of each module: `name`, `name@flags` (flags
# comma-separated) or `js:name@flags`.
SUITES = {
    "streams": ["test_service_streams", "test_network_profile",
                "test_async_stream", "test_fan_out", "test_stream_loading",
                "test_callbacks", "test_async_value", "test_async_fold"],
    "deferred": ["test_network_profile", "test_fan_out", "test_server_value",
                 "test_actions", "test_action", "test_callbacks",
                 "test_async_value"],
    "readiness": ["test_readiness_marks", "test_async_value",
                  "test_async_provisional", "test_async_fundamentals",
                  "test_async_answered_now@" + H],
    "replayed": ["test_answer_recorder", "test_async_answered_now@" + H,
                 "js:test_answer_handoff@" + H],
    "network": ["test_network_profile"],
    "fan_out": ["test_fan_out"],
    "callbacks": ["test_callbacks", "test_callbacks_editor_example",
                  "test_async_fundamentals", "test_async_outcome"],
    "actions": ["test_actions", "test_action"],
    "optimistic": ["test_action", "test_diagnostics",
                   "test_imports_without_signals"],
    "async_value": ASYNC,
}

# (id, module, line, old text, new text): `old` must occur once on `line`.
MUTANTS = [
# streams
("S01","streams",81,"if s.isNil or not s.isActive: return","if s.isNil: return"),
("S02","streams",67,"not s.ended and not s.cancelled","not s.ended"),
("S03","streams",87,"for hook in hooks: hook()","discard hooks"),
("S04","streams",105,"if not e.isActive: return","if false: return"),
("S05","streams",110,"if not e.isActive: return","if false: return"),
("S06","streams",112,"e.subscription.cancelHooks.setLen(0)","discard"),
("S07","streams",117,"if not e.isActive: return","if false: return"),
("S08","streams",111,"e.subscription.ended = true","discard"),
("S09","streams",155,"index >= failAfter","index > failAfter"),
("S10","streams",155,"failAfter >= 0 and","failAfter > 0 and"),
("S11","streams",163,"if index >= data.len and not (failAfter >= 0 and index >= failAfter):","if false:"),
("S12","streams",167,"scheduleAt(firstDelayMs, step)","scheduleAt(intervalMs, step)"),
("S13","streams",166,"scheduleAt(intervalMs, step)","scheduleAt(firstDelayMs, step)"),
("S14","streams",152,"e.onCancel(proc() = cancelTimer(timer))","discard"),
("S15","streams",173,"if text.len == 0: return @[]","if false: return @[]"),
("S16","streams",174,"if chunkRunes <= 0:","if chunkRunes <= 1:"),
("S17","streams",184,"if current.len > 0: result.add current","discard"),
("S18","streams",195,"if not outer.isActive: return","if false: return"),
("S19","streams",200,"if observer.onDone != nil: observer.onDone()","discard"),
("S20","streams",206,"outer.onCancel(proc() = inner.cancel())","discard"),
("S21","streams",204,"if observer.onError != nil: observer.onError(message)","discard"),
("S22","streams",119,"e.subscription.cancelHooks.setLen(0)","discard"),
# deferred
("D01","deferred",53,"if d.settled: return","discard"),
("D02","deferred",62,"if d.settled: return","discard"),
("D03","deferred",54,"d.settled = true","discard"),
("D04","deferred",49,"= d.settled","= false"),
("D05","deferred",63,"d.settled = true","discard"),
# readiness
("R01","readiness",49,"inc r.loads","discard"),
("R02","readiness",50,"r.marks.val = @[]","discard"),
("R03","readiness",48,"r.loadStartMs = monotonicNowMs()","discard"),
("R04","readiness",54,"if m.name == name: return true","if m.name != name: return true"),
("R05","readiness",60,"-1","0"),
("R06","readiness",64,"if r.has(name): return","discard"),
("R07","readiness",65,"monotonicNowMs() - r.loadStartMs","monotonicNowMs()"),
("R08","readiness",80,"r.markFirst(element)","discard"),
("R09","readiness",39,"\":first\"","\":1st\""),
("R10","readiness",87,"r.at(element)","r.at(element & FirstSuffix)"),
# replayed
("P01","replayed",65,"lastReplayed = nil","discard"),
("P02","replayed",68,"if r.future == future: return r","return r"),
("P03","replayed",85,"$op.len & \":\" & op & questionKey","op & \":\" & questionKey"),
("P04","replayed",60,"lastReplayed = nil","discard"),
("P05","replayed",77,"if r.stream == stream: return r","return r"),
("P06","replayed",74,"lastReplayed = nil","discard"),
# network
("N01","network",73,"if p.name == name:","if p.name != name:"),
("N02","network",83,"if not found:","if found:"),
("N03","network",90,"(bytes * 8 + p.downKbps - 1) div p.downKbps","(bytes * 8) div p.downKbps"),
("N04","network",88,"if p.downKbps <= 0 or","if p.downKbps < 0 or"),
("N05","network",98,"sim.rng.rand(0 .. sim.profile.jitterMs)","sim.rng.rand(0 .. sim.profile.jitterMs - 1)"),
("N06","network",102,"failureRate >= 1.0: true","failureRate > 1.0: true"),
("N07","network",103,"sim.rng.rand(1.0) < sim.profile.failureRate","sim.rng.rand(1.0) > sim.profile.failureRate"),
("N08","network",111," + sim.profile.transferMs(bytes)",""),
("N09","network",126,"scheduleAt(latency,","scheduleAt(0,"),
("N10","network",132,"scheduleAt(latency,","scheduleAt(0,"),
("N11","network",185,"(latency + sim.jitter()).int64","(latency).int64"),
("N12","network",216,"max(monotonicNowMs() + delay, lastAt)","(monotonicNowMs() + delay)"),
("N13","network",218,"lastAt = at","discard"),
("N14","network",232,"queue.setLen(0)","discard"),
("N15","network",233,"inner.cancel())","discard)"),
("N16","network",177,"outer.onCancel(proc() = cancelTimer(timer))","discard"),
("N17","network",106,"\" failed (simulated \"","\" failed (\""),
("N18","network",236,"s.len","s.len + 1"),
("N19","network",176,"scheduleAt(latency,","scheduleAt(0,"),
("N20","network",74,"found = true","discard"),
# fan_out
("F01","fan_out",91,"a.index != b.index or ",""),
("F02","fan_out",94,"a.outcome.error == b.outcome.error","true"),
("F03","fan_out",111,"if not run.open[index] and wasRunning: return","discard"),
("F04","fan_out",114,"dec run.running","discard"),
("F05","fan_out",116,"e.emit(chunk)","discard"),
("F06","fan_out",133,"run.open[index] = true","discard"),
("F07","fan_out",139,"if run.cancel != nil: run.cancel(item)","discard"),
("F08","fan_out",145,"if not e.isActive: return","discard"),
("F09","fan_out",160,"run.running < run.limit","run.running <= run.limit"),
("F10","fan_out",160,"run.limit <= 0 or","run.limit < 0 or"),
("F11","fan_out",166,"run.settled == run.items.len","run.next == run.items.len"),
("F12","fan_out",200,"run.open[index] = false","discard"),
("F13","fan_out",201,"if run.cancel != nil: run.cancel(run.items[index]))","discard)"),
("F14","fan_out",156,"if run.pumping: return","discard"),
("F15","fan_out",130,"\"the service returned no future\"","\"no future\""),
("F16","fan_out",127,"error.msg","\"failed\""),
("F17","fan_out",148,"if not e.isActive: return","discard"),
# callbacks
("C01","callbacks",133,"if life.installing or life.uninstall == nil: return","if life.uninstall == nil: return"),
("C02","callbacks",141,"if not life.current: return","discard"),
("C03","callbacks",150,"if not life.current: life.release()","discard"),
("C04","callbacks",162,"if life.current: callback()","callback()"),
("C05","callbacks",170,"if life.current: callback(a)","callback(a)"),
("C06","callbacks",178,"if life.current: callback(a, b)","callback(a, b)"),
("C07","callbacks",187,"if life.current: callback(a, b, c)","callback(a, b, c)"),
("C08","callbacks",191,"if s.life.current: s.emitter.emit(chunk)","s.emitter.emit(chunk)"),
("C09","callbacks",197,"s.life.stop()","discard"),
("C10","callbacks",204,"s.life.stop()","discard"),
("C11","callbacks",212,"s.life.stop()","discard"),
("C12","callbacks",219,"s.life.stop()","discard"),
("C13","callbacks",239,"emitter.onCancel(proc() = life.stop())","discard"),
("C14","callbacks",245,"s.fail(e.msg)","discard"),
("C15","callbacks",288,"if f.life.current: kept.add f","kept.add f"),
("C16","callbacks",303,"life.stop()","discard"),
("C17","callbacks",312,"if flights[i].question == question:","if true:"),
("C18","callbacks",315,"life.stop()","discard"),
("C19","callbacks",314,"flights.delete(i)","discard"),
("C20","callbacks",213,"s.deferred.resolve(value)","discard"),
# actions
("A01","actions",175,"lane.running != nil or lane.waiting.len > 0","lane.running != nil"),
("A02","actions",178,"if not lane.ended: lane.busySignal.val = lane.isBusy","discard"),
("A03","actions",181,"action.count > 0","action.count > 1"),
("A04","actions",191," and not lane.ended",""),
("A05","actions",198,"lane.updateBusy()","discard"),
("A06","actions",203,"lane.ended = true","discard"),
("A07","actions",206,"for r in dropped: r.dropFn(r)","discard dropped"),
("A08","actions",227,"action.hook(arg, outcome)","discard"),
("A09","actions",268,"if lane.running == RunBase(r): lane.running = nil","discard"),
("A10","actions",269,"dec action.count","discard"),
("A11","actions",281,"if live: action.runHook(r.arg, outcome)","action.runHook(r.arg, outcome)"),
("A12","actions",284,"lane.pump()","discard"),
("A13","actions",286,"for d in r.askers: d.resolve(outcome)","discard"),
("A14","actions",302,"\"the action returned no future\"","\"no future\""),
("A15","actions",320,"OutcomeKind.interrupted","OutcomeKind.refused"),
("A16","actions",334,"if r.action == ActionBase(action): dropped.add r","if false: dropped.add r"),
("A17","actions",385,"if action.disposed or lane.ended:","if action.disposed:"),
("A18","actions",388,"if lane.isBusy:","if false:"),
("A19","actions",401,"if w.action == ActionBase(action):","if true:"),
("A20","actions",403,"r.arg = arg","discard"),
("A21","actions",404,"r.askers.add d","discard"),
("A22","actions",395,"batch proc() = untrack(proc() = action.runHook(arg, outcome))","discard"),
("A23","actions",419,"inc action.count","discard"),
("A24","actions",386,"OutcomeKind.interrupted","OutcomeKind.refused"),
("A25","actions",318,"dec action.count","discard"),
("A26","actions",323,"GuessedRun[A, R](r).guessRun.settle(OutcomeKind.interrupted)","discard"),
("A27","actions",280,"GuessedRun[A, R](r).guessRun.settle(outcome.kind)","discard"),
("A28","actions",407,"GuessedRun[A, R](r).guessRun.reedit(arg)","discard"),
("A29","actions",270,"let live = not action.disposed","let live = true"),
("A30","actions",337,"for r in dropped: r.dropFn(r)","discard dropped"),
# optimistic
("O01","optimistic",248,"state <= GuessState.confirming","state < GuessState.confirming"),
("O02","optimistic",252,"if o.hasQuestion: o.question.val else: 0","0"),
("O03","optimistic",280,"if at >= 0: o.guesses.delete(at)","discard"),
("O04","optimistic",285," and state != GuessState.dropped",""),
("O05","optimistic",301,"`val=`(g.stateSignal, GuessState.dropped)","discard"),
("O06","optimistic",308,"(o.showFn != nil and not o.showFn())","false"),
("O07","optimistic",313,"if g.question != question: continue","discard"),
("O08","optimistic",316,"if g.confirmFn != nil and g.confirmFn(base): continue","discard"),
("O09","optimistic",317,"if result == 0: value = g.edit(base)","if true: value = g.edit(base)"),
("O10","optimistic",336,"if o.readyFn != nil and not o.readyFn(): return","discard"),
("O11","optimistic",346,"elif not inFlight:","else:"),
("O12","optimistic",345,"if g.confirmFn(base): confirmed.add g","if not g.confirmFn(base): confirmed.add g"),
("O13","optimistic",358,"if timeoutMs < 1:","if timeoutMs < 0:"),
("O14","optimistic",380,"applied == o.applied and ",""),
("O15","optimistic",389,"o.applied > 0","o.applied > 1"),
("O16","optimistic",407,"if entry[0] == q: return entry[1]","discard"),
("O17","optimistic",411,"if g.question == entry[1]:","if false:"),
("O18","optimistic",457,"AsyncStatus.loading","AsyncStatus.pending"),
("O19","optimistic",478,"if o.disposed: return o.baseFn()","discard"),
("O20","optimistic",493,"if o.disposed: return false","discard"),
("O21","optimistic",534,"if timeoutMs < 1:","if timeoutMs < 0:"),
("O22","optimistic",541,"if o.disposed:","if false:"),
("O23","optimistic",547,"if key.len > 0:","if true:"),
("O24","optimistic",551,"for h in replaced: h.finish(GuessState.superseded)","discard"),
("O25","optimistic",562,"if g.onTimeout == nil:","if true:"),
("O26","optimistic",566,"inc g.timeouts","discard"),
("O27","optimistic",571,"if choice == AtTimeout.keep: g.armTimer()","if false: g.armTimer()"),
("O28","optimistic",588,"g.confirmFn == nil and g.refresh and o.refreshFn != nil","g.confirmFn == nil and o.refreshFn != nil"),
("O29","optimistic",586,"if g.stateSignal.value != GuessState.waiting: return","discard"),
("O30","optimistic",596,"g.question == untrack(proc(): int = o.currentQuestion()):","true:"),
("O31","optimistic",612,"if kind == OutcomeKind.answered: g.succeeded()","if kind != OutcomeKind.answered: g.succeeded()"),
("O32","optimistic",625,"if not g.stateSignal.value.isLive: return","discard"),
("O33","optimistic",678,"current[] = arg","discard"),
("O34","optimistic",703,"if guess.begin == nil:","if false:"),
("O35","optimistic",599,"o.confirming.bump()","discard"),
("O36","optimistic",594,"g.armTimer()","discard"),
("O37","optimistic",284,"`val=`(o.live, o.guesses.len)","discard"),
("O38","optimistic",653,"if timeoutMs < 1:","if timeoutMs < 0:"),
("O39","optimistic",576,"if g.stateSignal.value == GuessState.confirming:","if true:"),
("O40","optimistic",570,"if g.stateSignal.value == GuessState.confirming:","if true:"),
# async_value
("V01","async_value",327,"if f == nil or not f.live: return","if f == nil: return"),
("V02","async_value",329,"if f.subscription != nil: f.subscription.cancel()","discard"),
("V03","async_value",333,"hook()","discard"),
("V04","async_value",341," or av.element.len == 0",""),
("V05","async_value",342,"if complete: av.marks.markComplete(av.element)","if complete: av.marks.markFirst(av.element)"),
("V06","async_value",355,"a.idle or a.serial != f.serial","a.serial != f.serial"),
("V07","async_value",368,"if not keepValue: o.local = false","discard"),
("V08","async_value",375,"if done: o.closed = f.serial","o.closed = f.serial"),
("V09","async_value",423,"if outcome.kind == OutcomeKind.answered:","if true:"),
("V10","async_value",424,"if onSettled != nil: onSettled(question, outcome)","discard"),
("V11","async_value",432,"if not f.live: return","discard"),
("V12","async_value",434,"av.raised = nil","discard"),
("V13","async_value",442,"if changed: av.answer.notifyChanged()","discard"),
("V14","async_value",479,"if pending: o.refreshing = true","discard"),
("V15","async_value",478,"o.closed = 0","discard"),
("V16","async_value",483,"if fresh and known != nil:","if known != nil:"),
("V17","async_value",508,"if not asked or q != question:","if not asked:"),
("V18","async_value",510,"if not asked: epoch = serial","discard"),
("V19","async_value",518,"elif o.settled == a.serial and not o.refreshing:","elif o.settled == a.serial:"),
("V20","async_value",520,"o.answered >= a.epoch and o.answered > 0","o.answered > 0"),
("V21","async_value",525," and o.answered >= a.epoch",""),
("V22","async_value",530,"av.statusMemo.val == AsyncStatus.ready and av.outcome.val.done","av.outcome.val.done"),
("V23","async_value",537,"not a.idle and ",""),
("V24","async_value",563,"f.stop()","discard"),
("V25","async_value",628,"\"the service returned no future\"","\"no future\""),
("V26","async_value",654,"cancel(question)","discard"),
("V27","async_value",656,"f.cancelHook = cancelHookFor(cancel, question)","discard"),
("V28","async_value",663,"if av.superseded(f):","if false:"),
("V29","async_value",697,"let first = not f.chunked","let first = true"),
("V30","async_value",710,"changed = not first)","changed = false)"),
("V31","async_value",713,"if f.subscription != nil: f.subscription.cancel()","discard"),
("V32","async_value",715,"f.chunked = true","discard"),
("V33","async_value",798,"f.stop()","f.finish()"),
("V34","async_value",806,"if f.chunked:","if false:"),
("V35","async_value",834,"if not f.live: subscription.cancel())","discard)"),
("V36","async_value",864,"acc.add(chunk)","acc.insert(chunk, 0)"),
("V37","async_value",896," and not av.ask.val.idle",""),
("V38","async_value",920,"if av.placeholder.isNone:","if true:"),
("V39","async_value",925,"if av.raised == nil:","if true:"),
("V40","async_value",942," and not av.ask.val.idle",""),
("V41","async_value",951," and not av.ask.val.idle",""),
("V42","async_value",967," and o.answered == a.serial",""),
("V43","async_value",1003,"if av.disposed: return","discard"),
("V44","async_value",1027,"if a.idle: return","discard"),
("V45","async_value",1035,"if streaming: f.chunked = true","discard"),
("V46","async_value",1041,"o.done = not streaming","o.done = true"),
("V47","async_value",1043,"o.local = true","discard"),
("V48","async_value",940,"trackRead(av.answer)","discard"),
("V49","async_value",559,"av.disposed = true","discard"),
("V50","async_value",474,"if a.idle or av.disposed: return","if a.idle: return"),
("V51","async_value",662,"if not f.live: return","discard"),
("V52","async_value",488,"av.settleError(f, e.msg, av.failedHook(hook, question, e.msg))","discard"),
("V53","async_value",520," and o.answered > 0",""),
("V54","async_value",671,"if av.superseded(f):","if false:"),
("V55","async_value",784,"\"the service returned no stream\"","\"no stream\""),
("V56","async_value",816,"empty = init(question)","discard"),
("V57","async_value",1025,"if av.disposed: return","discard"),
("V58","async_value",1033,"f != nil and f.live and f.subscription != nil and","f != nil and f.subscription != nil and"),
("V59","async_value",625,"av.settleError(f, e.msg, av.failedHook(hook, question, e.msg))","discard"),
]


def run_test(spec):
    """Compile and run one test; True when it passes."""
    name, _, flags = spec.partition("@")
    flags = flags.split(",") if flags else []
    out = os.path.join(ROOT, "build", "services-mutants")
    if name.startswith("js:"):
        name = name[3:]
        js = os.path.join(out, name + ".js")
        steps = [["nim", "js", "-d:nodejs", "--hints:off"] + flags +
                 ["--out:" + js, "tests/%s.nim" % name],
                 [sys.executable, "tools/run_nim_js_test.py", js]]
    else:
        steps = [["nim", "c", "-r", "--hints:off"] + flags +
                 ["--out:" + os.path.join(out, name), "tests/%s.nim" % name]]
    for step in steps:
        try:
            r = subprocess.run(step, cwd=ROOT, capture_output=True, text=True,
                               timeout=300)
        except subprocess.TimeoutExpired:
            return False
        if r.returncode != 0:
            return False
    return True


def locate(lines, line, old):
    """The 1-based line holding `old` once, nearest to `line`, or 0."""
    candidates = [i + 1 for i, text in enumerate(lines)
                  if text.count(old) == 1 and abs(i + 1 - line) <= 8]
    candidates.sort(key=lambda n: abs(n - line))
    return candidates[0] if candidates else 0


def main(argv):
    out = os.path.join(ROOT, "build", "services-mutants", "results.jsonl")
    if argv[:1] == ["--out"]:
        out, argv = argv[1], argv[2:]
    os.makedirs(os.path.join(ROOT, "build", "services-mutants"),
                exist_ok=True)
    done = set()
    if os.path.exists(out):
        with open(out) as f:
            done = {json.loads(l)["id"] for l in f if l.strip()}
    counts = {}
    for mid, module, line, old, new in MUTANTS:
        if argv and not any(mid.startswith(p) for p in argv):
            continue
        if mid in done:
            continue
        path = os.path.join(ROOT, "src", "isonim", "services", module + ".nim")
        with open(path) as f:
            src = f.read()
        lines = src.split("\n")
        at = locate(lines, line, old)
        rec = {"id": mid, "module": module, "line": at or line,
               "old": old, "new": new}
        if not at:
            rec["status"] = "invalid"
        else:
            lines[at - 1] = lines[at - 1].replace(old, new)
            started = time.time()
            try:
                with open(path, "w") as f:
                    f.write("\n".join(lines))
                failed = next((t for t in SUITES[module] if not run_test(t)),
                              None)
            finally:
                with open(path, "w") as f:
                    f.write(src)
            rec["status"] = "survived" if failed is None else "killed"
            if failed:
                rec["by"] = failed
            rec["secs"] = round(time.time() - started)
        counts[rec["status"]] = counts.get(rec["status"], 0) + 1
        print(json.dumps(rec), flush=True)
        with open(out, "a") as f:
            f.write(json.dumps(rec) + "\n")
    print("summary:", json.dumps(counts))


if __name__ == "__main__":
    main(sys.argv[1:])
