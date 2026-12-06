## isonim/ssr/answers.nim
##
## The server half of handing async answers over to the client: an
## `AnswerRecorder` wraps the operations of the services a server-side
## ViewModel is given, keeps what they answered while the page was rendered,
## and writes it into the page (`answersScript`). The client half is
## `isonim/web/answers`: its `AnswerReplay` wraps the client's services and,
## while the page is hydrated, answers from what the server sent, so the
## client's ViewModel does not ask the same questions again and a loading
## boundary whose content the server rendered adopts it instead of showing
## its fallback. The ViewModel's code is the same on both sides: only the
## services it is given are wrapped, one operation at a time, as the network
## simulator (`isonim/services/network`) wraps them.
##
## .. code-block:: nim
##   let rec = newAnswerRecorder()
##   let services = Services(
##     loadUser: rec.record("loadUser", real.loadUser),
##     loadFeed: rec.recordStream("loadFeed", real.loadFeed, HydrationPolicy.hybrid),
##     loadInbox: rec.record("loadInbox", real.loadInbox, HydrationPolicy.client))
##   let vm = newPageVM(services)
##   await rec.settled()                    # under the handler's own timeout
##   let html = renderToString(page(vm)) & generateHydrationScript(nonce = n) &
##              rec.answersScript(nonce = n)
##
## *Policies*, one per operation:
##
## - `server` (the default): the answer is sent with the page, and the client
##   takes it while hydrating and does not call its service for it.
## - `hybrid`: sent and taken the same way; when the client's replay closes,
##   each value that took such an answer asks again once, quietly (the answer
##   stays shown until the new one replaces it). For data that may change
##   between the render and hydration.
## - `client`: the server does not call the operation (the wrapper returns a
##   future that never settles, so the page renders the value as loading),
##   and the client calls it. For answers that must not leave the server, are
##   too large to embed, or only the client can ask.
##
## *What is sent.* One entry per operation and question (the question's key
## is `questionKey(question)`, by default its JSON text): the answer as
## `encode(value)` (by default std/json `%`); a stream's chunks so far and
## whether it finished; that a call failed (its message only with
## `replayFailures`: a server's message can say more than the page shows); or
## that a call was still in flight (pending). Everything sent is readable by
## anyone who receives the page, as its HTML is: `encode` is where an answer
## is reduced to what the client needs, and an answer that must not leave the
## server belongs to a `client` operation.
##
## *Encoding.* `answersScript` writes one `<script>` element (with the
## response's CSP nonce) whose data is the JSON text of a JSON value, with
## `<`, U+2028 and U+2029 escaped, read with `JSON.parse` (the encoding of
## `isonim/ssr/serializer`): no answer, operation name, key or message can
## end the element or run as code. It must come after the hydration script
## (`generateHydrationScript`), which creates `_$HY`.
##
## Works on the C and JS backends. Not yet a stable API.

import std/[json, tables]

import nim_everywhere/async_compat
import nim_everywhere/time

import ../services/[deferred, streams, replayed]
import ./serializer

export json

type
  HydrationPolicy* {.pure.} = enum
    ## How one operation's answers reach the client (module documentation).
    server, hybrid, client

  AnswerRecorder* = ref object
    ## The answers a server's services gave while a page was rendered (see
    ## the module documentation). Not yet a stable API.
    entries: OrderedTable[string, JsonNode]
      ## By entry key: the latest outcome of each question.
    policies: Table[string, string]
      ## By entry key: the policy's letter, for a pending entry.
    inFlight: OrderedTable[string, int]
      ## By entry key: calls made and not settled.
    running: int
      ## All calls made and not settled.
    sent: Table[string, string]
      ## By entry key: the entry's text as last sent.
    waiters: seq[proc() {.closure.}]
      ## `settled()` futures to complete when nothing is in flight.
    checkArmed: bool

proc newAnswerRecorder*(): AnswerRecorder =
  ## An empty recorder, for one page.
  AnswerRecorder()

proc letter(policy: HydrationPolicy): string =
  case policy
  of HydrationPolicy.server: "s"
  of HydrationPolicy.hybrid: "h"
  of HydrationPolicy.client: "c"

proc checkSettled(rec: AnswerRecorder) =
  ## Completes the `settled()` futures once nothing is in flight. Checked on
  ## a timer, after the callbacks of the last outcome (and so a question a
  ## settle hook asks in that outcome's batch) have run.
  if rec.checkArmed: return
  rec.checkArmed = true
  discard scheduleAt(0, proc() =
    rec.checkArmed = false
    if rec.running == 0 and rec.waiters.len > 0:
      var ready: seq[proc() {.closure.}]
      swap(ready, rec.waiters)
      for done in ready: done())

proc begin(rec: AnswerRecorder; key, policy: string) =
  rec.policies[key] = policy
  rec.inFlight[key] = rec.inFlight.getOrDefault(key, 0) + 1
  inc rec.running

proc ended(rec: AnswerRecorder; key: string) =
  rec.inFlight[key] = rec.inFlight.getOrDefault(key, 1) - 1
  dec rec.running
  if rec.running == 0: rec.checkSettled()

proc settled*(rec: AnswerRecorder): PlatformFuture[void] =
  ## Completes once no call made through the recorder is in flight (checked
  ## after the callbacks of the last outcome have run). A `client` call is
  ## never in flight; a stream is until it finishes or fails. Await it,
  ## under a timeout of your own, before rendering the page: a call still in
  ## flight when the page is sent is sent as pending.
  when defined(js):
    var resolveFn: proc()
    result = newPromise(proc(resolve: proc()) = resolveFn = resolve)
    rec.waiters.add resolveFn
  else:
    let future = newFuture[void]("answers.settled")
    result = future
    rec.waiters.add proc() = future.complete()
  rec.checkSettled()

proc defaultKey[S](question: S): string =
  mixin `%`
  $(%question)

proc record*[S, T](rec: AnswerRecorder; op: string;
                   call: proc(question: S): PlatformFuture[T];
                   policy = HydrationPolicy.server;
                   encode: proc(value: T): JsonNode = nil;
                   questionKey: proc(question: S): string = nil;
                   replayFailures = false): proc(question: S): PlatformFuture[T] =
  ## `call` wrapped so that its answers are recorded under `op` (see the
  ## module documentation). Under `server` and `hybrid` the call is made and
  ## its future returned unchanged; its outcome is recorded when it arrives,
  ## and on the C target at once when the future has already settled when
  ## `call` returns (such a call is never in flight, so a script written in
  ## the same pass sends its outcome, not pending).
  ## Under `client` the call is not made and the future never settles.
  ## `encode` turns an answer into JSON (default: std/json `%`);
  ## `questionKey` names a question (default: its JSON text); with
  ## `replayFailures` a failure's message is sent too. An answer that cannot
  ## be encoded (`encode` raises) is not sent: the client then asks for it.
  mixin `%`
  let pol = letter(policy)
  result = proc(question: S): PlatformFuture[T] =
    let key = answerEntryKey(op,
      if questionKey != nil: questionKey(question) else: defaultKey(question))
    if policy == HydrationPolicy.client:
      rec.entries[key] = %*{"p": pol, "k": "n"}
      return newDeferred[T]("answers.client-only").future
    let future = call(question)
    if future.isNil: return future
    proc recordAnswer(value: T) =
      try:
        let encoded = if encode != nil: encode(value) else: %value
        rec.entries[key] = %*{"p": pol, "k": "a", "v": encoded}
      except CatchableError:
        rec.entries.del(key)
    proc recordFailure(message: string) =
      var entry = %*{"p": pol, "k": "f"}
      if replayFailures: entry["e"] = %message
      rec.entries[key] = entry
    when not defined(js):
      # A future that has already settled when `call` returns (a server
      # function that awaited nothing still pending) is recorded now, not in
      # an `onComplete` callback: that callback runs on a later turn of the
      # event loop even for a settled future, and a page rendered in one
      # pass (`createServerValue`), or a streamed shell, already shows the
      # answer and writes its answers script before any later turn. Such a
      # call is never in flight. On JS `createServerValue` is a plain
      # `createAsync`, which takes no answer in the propagation that asks, so
      # a page rendered in one pass shows the fallback; the entry then stays
      # pending until the loop delivers the outcome, as for any other future,
      # and agrees with the page.
      if future.finished:
        # As `onComplete` reports it: a `read` that raises (a future
        # cancelled under chronos is finished but not failed) is a failure
        # with that message, not an exception out of the wrapper.
        try:
          if future.failed: recordFailure(future.readError.msg)
          else: recordAnswer(future.read)
        except CatchableError as exc:
          recordFailure(exc.msg)
        return future
    rec.begin(key, pol)
    future.onComplete(
      proc(value: T) =
        recordAnswer(value)
        rec.ended(key),
      proc(message: string) =
        recordFailure(message)
        rec.ended(key))
    future

proc recordStream*[S, C](rec: AnswerRecorder; op: string;
                         call: proc(question: S): ServiceStream[C];
                         policy = HydrationPolicy.server;
                         encode: proc(chunk: C): JsonNode = nil;
                         questionKey: proc(question: S): string = nil;
                         replayFailures = false): proc(question: S): ServiceStream[C] =
  ## `call` wrapped so that its streams are recorded under `op`: each chunk
  ## as it arrives (`encode`, default std/json `%`), and whether the stream
  ## finished. The subscriber receives the stream's events unchanged. Under
  ## `client` the stream is not started and never delivers. A chunk that
  ## cannot be encoded makes the entry unsendable: the client then asks.
  mixin `%`
  let pol = letter(policy)
  result = proc(question: S): ServiceStream[C] =
    let key = answerEntryKey(op,
      if questionKey != nil: questionKey(question) else: defaultKey(question))
    if policy == HydrationPolicy.client:
      rec.entries[key] = %*{"p": pol, "k": "n"}
      return newServiceStream[C](proc(e: StreamEmitter[C]) = discard)
    let source = call(question)
    if source.isNil: return source
    result = proc(sink: StreamSink[C]): StreamSubscription =
      rec.begin(key, pol)
      var open = true
      var broken = false
      let entry = %*{"p": pol, "k": "s", "c": newJArray(), "d": false}
      proc close() =
        if open:
          open = false
          rec.ended(key)
      let subscription = source(StreamSink[C](
        onChunk: proc(chunk: C) =
          if open and not broken:
            try:
              entry["c"].add(if encode != nil: encode(chunk) else: %chunk)
              rec.entries[key] = entry
            except CatchableError:
              broken = true
              rec.entries.del(key)
          if sink.onChunk != nil: sink.onChunk(chunk),
        onDone: proc() =
          if open and not broken:
            entry["d"] = %true
            rec.entries[key] = entry
          close()
          if sink.onDone != nil: sink.onDone(),
        onError: proc(message: string) =
          if open:
            var failure = %*{"p": pol, "k": "f"}
            if replayFailures: failure["e"] = %message
            rec.entries[key] = failure
          close()
          if sink.onError != nil: sink.onError(message)))
      if subscription != nil: subscription.onCancel(close)
      subscription

proc answersScript*(rec: AnswerRecorder; nonce = ""; final = false): string =
  ## One `<script>` element (carrying `nonce` when it is not empty) that adds
  ## to `_$HY.r["$a"]` the entries recorded or changed since the previous
  ## call (every entry, the first time) and lists the calls still in flight
  ## as pending; "" when there is nothing new. With `final` (the end of a
  ## streamed response), a call still pending, or sent as pending and never
  ## answered, is sent as absent, so the client asks for it itself. It must
  ## come after the hydration script, which creates `_$HY`; without `_$HY`
  ## the script does nothing. Each entry it delivers wakes the client's
  ## replay calls waiting for it.
  var payload = newJObject()
  var any = false
  proc send(key, text: string) =
    if rec.sent.getOrDefault(key, "") != text:
      rec.sent[key] = text
      payload[key] = %text
      any = true
  for key, entry in rec.entries:
    send(key, $entry)
  var waiting: seq[string]
  for key, n in rec.inFlight:
    if n > 0 and key notin rec.entries: waiting.add key
  for key in rec.sent.keys:
    if key notin rec.entries and key notin waiting and
        rec.inFlight.getOrDefault(key, 0) == 0:
      waiting.add key    # sent as pending, then cancelled before it settled
  for key in waiting:
    if final or rec.inFlight.getOrDefault(key, 0) == 0:
      send(key, $(%*{"k": "x"}))
    else:
      send(key, $(%*{"p": rec.policies.getOrDefault(key, "s"), "k": "p"}))
  if not any: return ""
  # Stored on a prototype-less object, so a key spelled `__proto__` stays
  # an own entry; a waiting replay call is woken once its entry arrives. A
  # waiter that throws is reported on its own turn (as an uncaught error)
  # and stops neither the other waiters nor the storing of later entries.
  scriptOpenTag(nonce) &
    "(function(h,n){if(!h)return;" &
    "var a=h.r.$a||(h.r.$a=Object.create(null)),w=h.aw;" &
    "Object.keys(n).forEach(function(k){a[k]=n[k];" &
    "if(w&&w[k]){var f=w[k];delete w[k];f.forEach(function(g){" &
    "try{g()}catch(x){setTimeout(function(){throw x})}})}})})" &
    "(globalThis._$HY,JSON.parse(" & scriptStringLiteral($payload) & "))" &
    "</script>"
