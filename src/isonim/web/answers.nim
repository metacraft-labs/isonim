## isonim/web/answers.nim
##
## The client half of handing async answers over: an `AnswerReplay` wraps
## the operations of the services a client-side ViewModel is given and, while
## a server-rendered page is hydrated, answers each call from the answers
## the server sent with the page (`isonim/ssr/answers`), instead of calling
## the service. An async value built over a replayed operation takes the
## server's answer in the propagation that asks the question, as it takes a
## known answer: the page hydrates with the server's content, a loading
## boundary adopts that content instead of showing its fallback, and no
## question is asked twice. The ViewModel's code does not change.
##
## .. code-block:: nim
##   let rp = openAnswerReplay()
##   let services = Services(
##     loadUser: rp.replay("loadUser", real.loadUser),
##     loadFeed: rp.replayStream("loadFeed", real.loadFeed))
##   let vm = newPageVM(services)
##   hydrate(proc(): Node = pageView(r, vm), root)
##   rp.close()
##
## *The window.* The replay answers from the server's entries from
## `openAnswerReplay` until `close`; every call for a question the server
## answered is answered from its entry, however often it is asked in that
## time. Afterwards every call goes to the service.
##
## - *A question the server did not send* (the client asked something the
##   server did not, or the server's answer could not be sent) is asked of
##   the service and counted as a miss (`misses`); `close` reports misses
##   with one console warning. An entry that does not decode is a miss too.
##   An operation the server marked `client` is asked without a miss, and so
##   is a failure the server did not send the message of.
## - *A pending question* (the server's call had not settled when the page
##   was sent) waits for its entry, which a later part of a streamed page
##   delivers; the value shows loading meanwhile. If the entry arrives
##   absent, or the document finishes loading without it, the service is
##   asked.
## - *`hybrid` answers*, and streams the server had not finished, are asked
##   again quietly once each when the replay closes (the answer stays shown
##   until the new one replaces it); a pending one is asked again as soon as
##   it has been shown, if the replay has closed by then.
##
## The entries are data: they are looked up by key on objects `JSON.parse`
## made, decoded with `decode` (default: std/json `to`), and never turned
## into code or markup.
##
## JS backend only, and only with `-d:isonimHydrateAnswers`, which also
## compiles the async primitive's synchronous take of a replayed answer: an
## app that hands no answers over is built without it and carries none of
## this code. Not yet a stable API.

when not defined(js):
  {.error: "isonim/web/answers requires the JS backend".}
when not defined(isonimHydrateAnswers):
  {.error: "isonim/web/answers needs -d:isonimHydrateAnswers: without it an " &
           "async value takes a replayed answer one drain late, and the page " &
           "shows a loading frame where the server sent its content".}

import std/[json, jsffi]

import nim_everywhere/async_compat

import ../core/nondet as nondet
from ../core/owner import runWithOwner
import ../services/[deferred, streams, replayed]

export json

type
  AnswerReplay* = ref object
    ## The server's answers, read while a page is hydrated (see the module
    ## documentation). Not yet a stable API.
    open: bool
    missCount: int
    revalidations: seq[proc() {.closure.}]
      ## The quiet refreshes `close` runs, in the order they were registered.

proc openAnswerReplay*(): AnswerReplay =
  ## A replay over the answers the page carries (`_$HY.r["$a"]`, written by
  ## the server's `answersScript`); a page without any answers it simply
  ## never answers from. Open it before the ViewModels are built.
  AnswerReplay(open: true)

proc misses*(rp: AnswerReplay): int =
  ## The calls made while the replay was open for a question the server sent
  ## no usable entry for.
  rp.missCount

proc lookupEntry(key: string): JsonNode =
  ## The entry the page holds for `key`, or nil (none, or one that does not
  ## parse).
  var text: cstring
  var found: bool
  {.emit: ["""
    var h = globalThis._$HY, a = h && h.r && h.r.$a;
    """, found, """ = !!a && Object.prototype.hasOwnProperty.call(a, """,
      cstring(key), """) && typeof a[""", cstring(key), """] === 'string';
    if (""", found, """) """, text, """ = a[""", cstring(key), """];
  """].}
  if not found: return nil
  try:
    result = parseJson($text)
    if result.kind != JObject: result = nil
  except CatchableError:
    result = nil

proc kindOf(entry: JsonNode): string =
  if entry != nil and entry.hasKey("k") and entry["k"].kind == JString:
    entry["k"].getStr
  else: ""

proc hybridOf(entry: JsonNode): bool =
  entry != nil and entry.hasKey("p") and entry["p"].kind == JString and
    entry["p"].getStr == "h"

proc revalidate(rp: AnswerReplay; refresh: proc() {.closure.}) =
  ## Run `refresh` when the replay closes, or now if it has.
  if refresh == nil: return
  if rp.open: rp.revalidations.add refresh
  else: refresh()

proc pageDocument(): JsObject {.importjs: "(document)".}

proc waitForEntry(key: string; arrived: proc(entry: JsonNode) {.closure.}) =
  ## Calls `arrived` once: with the entry when a later answers script brings
  ## it (no longer pending), or with nil when it arrives absent, or when the
  ## document has finished loading without it (`DOMContentLoaded`; at once
  ## if it already has).
  var fired = false
  let fire = proc() =
    if fired: return
    fired = true
    let entry = lookupEntry(key)
    let kind = entry.kindOf
    arrived(if kind == "" or kind == "p" or kind == "x": nil else: entry)
  var loading: bool
  {.emit: [loading, " = typeof document !== 'undefined' && document.readyState === 'loading';"].}
  if not loading:
    fire()
    return
  {.emit: ["""
    var h = globalThis._$HY;
    var w = h.aw || (h.aw = Object.create(null));
    (w[""", cstring(key), """] || (w[""", cstring(key), """] = [])).push(""", fire, """);
  """].}
  # The end of loading through the nondet listen seam: when it fires decides
  # when hydration sees an answer the page did not bring, so it is a recorded
  # event like any other. It is registered with no reactive owner (the wait
  # belongs to the question, not to the scope that asked it) and removed
  # after its first call.
  var dispose: nondet.ListenerDisposer
  runWithOwner(nil, proc() =
    dispose = nondet.listen[JsObject](pageDocument(), "DOMContentLoaded",
      proc(ev: JsObject) =
        if dispose != nil: dispose()
        fire()))

proc defaultKey[S](question: S): string =
  mixin `%`
  $(%question)

proc decodeWith[T](decode: proc(json: JsonNode): T; node: JsonNode): T =
  if decode != nil: decode(node) else: node.to(T)

proc settledFuture[T](value: T): PlatformFuture[T] =
  let d = newDeferred[T]("answers.replayed")
  d.resolve(value)
  d.future

proc failedFuture[T](message: string): PlatformFuture[T] =
  let d = newDeferred[T]("answers.replayed")
  d.reject(message)
  d.future

proc replay*[S, T](rp: AnswerReplay; op: string;
                   call: proc(question: S): PlatformFuture[T];
                   decode: proc(json: JsonNode): T = nil;
                   questionKey: proc(question: S): string = nil):
    proc(question: S): PlatformFuture[T] =
  ## `call` wrapped so that, while the replay is open, a question the server
  ## answered under `op` is answered from the page (see the module
  ## documentation). `decode` turns the server's JSON into an answer
  ## (default: std/json `to`); `questionKey` must name questions as the
  ## server's `record` did (default: their JSON text).
  result = proc(question: S): PlatformFuture[T] =
    if not rp.open: return call(question)
    let key = answerEntryKey(op,
      if questionKey != nil: questionKey(question) else: defaultKey(question))
    let entry = lookupEntry(key)
    let box = ReplayedFuture[T]()
    if entry.hybridOf:
      box.onTaken = proc(refresh: proc()) = rp.revalidate(refresh)
    case entry.kindOf
    of "a":
      try:
        box.value = decodeWith(decode, entry["v"])
      except CatchableError:
        inc rp.missCount
        return call(question)
      box.future = settledFuture(box.value)
    of "f":
      if not entry.hasKey("e") or entry["e"].kind != JString:
        return call(question)          # the server kept its message
      box.failed = true
      box.message = entry["e"].getStr
      box.future = failedFuture[T](box.message)
    of "n", "x":
      return call(question)            # a `client` operation, or absent
    of "p":
      # Wait for the entry a later part of the page brings. The value may
      # register its refresh now; it runs once the answer has been shown.
      var refresh: proc() {.closure.}
      box.pending = true
      box.onTaken = proc(r: proc()) = refresh = r
      let d = newDeferred[T]("answers.pending")
      box.future = d.future
      waitForEntry(key, proc(arrived: JsonNode) =
        var value: T
        var ok = false
        if arrived.kindOf == "a":
          try:
            value = decodeWith(decode, arrived["v"])
            ok = true
          except CatchableError:
            inc rp.missCount
        elif arrived.kindOf == "f" and arrived.hasKey("e") and
            arrived["e"].kind == JString:
          d.reject(arrived["e"].getStr)
          return
        if ok:
          d.resolve(value)
          if arrived.hybridOf:
            # After the value's own callback has shown the answer.
            d.future.onComplete(proc(v: T) = rp.revalidate(refresh),
                                proc(m: string) = discard)
        else:
          # The service after all, guarded as `createAsync` guards a direct
          # call: a service that raises or returns nil fails the value with
          # that message, and nothing escapes into the answers script or the
          # `DOMContentLoaded` listener that delivered the arrival.
          var fallback: PlatformFuture[T]
          try:
            fallback = call(question)
          except CatchableError as e:
            d.reject(e.msg)
            return
          if fallback.isNil:
            d.reject("the service returned no future")
            return
          fallback.onComplete(
            proc(v: T) = d.resolve(v),
            proc(m: string) = d.reject(m)))
    else:
      # No entry (or a stream's, or one that does not parse): a miss.
      inc rp.missCount
      return call(question)
    markReplayed(box)
    box.future

proc chunksOf[C](decode: proc(json: JsonNode): C; entry: JsonNode;
                 chunks: var seq[C]): bool =
  ## The entry's chunks decoded; false when they do not decode.
  if not entry.hasKey("c") or entry["c"].kind != JArray: return false
  try:
    for node in entry["c"]: chunks.add decodeWith(decode, node)
    true
  except CatchableError:
    false

proc finished(entry: JsonNode): bool =
  entry.hasKey("d") and entry["d"].kind == JBool and entry["d"].getBool

proc replayStream*[S, C](rp: AnswerReplay; op: string;
                         call: proc(question: S): ServiceStream[C];
                         decode: proc(json: JsonNode): C = nil;
                         questionKey: proc(question: S): string = nil):
    proc(question: S): ServiceStream[C] =
  ## `call` wrapped so that, while the replay is open, a stream the server
  ## recorded under `op` is replayed from the page: its chunks are delivered
  ## while the stream is subscribed to, then its end when the server's
  ## stream had finished. A stream the server had not finished is asked
  ## again, quietly, when the replay closes. Otherwise as `replay`.
  result = proc(question: S): ServiceStream[C] =
    if not rp.open: return call(question)
    let key = answerEntryKey(op,
      if questionKey != nil: questionKey(question) else: defaultKey(question))
    let entry = lookupEntry(key)
    let box = ReplayedStream[C]()
    case entry.kindOf
    of "s":
      var chunks: seq[C]
      if not chunksOf(decode, entry, chunks):
        inc rp.missCount
        return call(question)
      let done = entry.finished
      if entry.hybridOf or not done:
        box.onTaken = proc(refresh: proc()) = rp.revalidate(refresh)
      box.stream = newServiceStream[C](proc(e: StreamEmitter[C]) =
        for chunk in chunks: e.emit(chunk)
        if done: e.finish())
    of "f":
      if not entry.hasKey("e") or entry["e"].kind != JString:
        return call(question)
      let message = entry["e"].getStr
      box.stream = newServiceStream[C](proc(e: StreamEmitter[C]) =
        e.fail(message))
    of "n", "x":
      return call(question)
    of "p":
      var refresh: proc() {.closure.}
      box.onTaken = proc(r: proc()) = refresh = r
      box.stream = newServiceStream[C](proc(e: StreamEmitter[C]) =
        var forwarded: StreamSubscription
        e.onCancel(proc() =
          if forwarded != nil: forwarded.cancel())
        waitForEntry(key, proc(arrived: JsonNode) =
          if not e.isActive: return
          var chunks: seq[C]
          if arrived.kindOf == "s" and chunksOf(decode, arrived, chunks):
            for chunk in chunks: e.emit(chunk)
            if arrived.finished: e.finish()
            if arrived.hybridOf or not arrived.finished:
              rp.revalidate(refresh)
            return
          if arrived.kindOf == "s": inc rp.missCount
          if arrived.kindOf == "f" and arrived.hasKey("e") and
              arrived["e"].kind == JString:
            e.fail(arrived["e"].getStr)
            return
          var source: ServiceStream[C]
          try:
            source = call(question)
          except CatchableError as err:
            e.fail(err.msg)
            return
          if source.isNil:
            e.fail("the service returned no stream")
            return
          forwarded = source.subscribe(
            proc(chunk: C) = e.emit(chunk),
            proc() = e.finish(),
            proc(message: string) = e.fail(message))))
    else:
      inc rp.missCount
      return call(question)
    markReplayed(box)
    box.stream

proc close*(rp: AnswerReplay) =
  ## Ends the window: from now on every call goes to the service. Runs the
  ## quiet refreshes registered by the values that took a `hybrid` answer or
  ## an unfinished stream, once each, in the order they were taken (a value
  ## that has ended refreshes nothing), and reports the misses with one
  ## console warning. A second call does nothing.
  if not rp.open: return
  rp.open = false
  var pending: seq[proc() {.closure.}]
  swap(pending, rp.revalidations)
  for refresh in pending: refresh()
  if rp.missCount > 0:
    let n = rp.missCount
    {.emit: ["console.warn('isonim answers: ' + ", n, " + ' question(s) had no answer from the server and were asked anew');"].}
