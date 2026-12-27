## The mark a replayed answer carries, shared by the answer replay
## (`isonim/web/answers`) and the async primitive (`isonim/services/async_value`,
## when built with `-d:isonimHydrateAnswers`).
##
## While a server-rendered page is hydrated, the replay answers a service call
## from the answers the server sent with the page. A future that has already
## settled is normally delivered at the next drain of platform callbacks, so an
## async value would show a `loading` frame first, and a loading boundary would
## replace the server's content with its fallback. The replay marks the future
## (or stream) it returns, and an async value that receives that very future
## takes its answer in the propagation that asked, as it takes a known answer.
##
## The mark is the identity of the last future or stream the replay returned:
## an async value clears it before calling its service and reads it once
## afterwards, so any other completed future is taken at the next drain, as
## before. The server's recorder (`isonim/ssr/answers`) imports it too, for
## `answerEntryKey`, the key both halves give an answer. Not yet a stable
## API.

import nim_everywhere/async_compat

import ./streams

type
  ReplayedFuture*[T] = ref object of RootObj
    ## A future the replay returned, with what it answers.
    future*: PlatformFuture[T]
      ## The future the replay returned (the mark's identity).
    pending*: bool
      ## The server's answer had not arrived when the page was sent: the
      ## future settles later, and the value takes it as any answer.
    failed*: bool
      ## The server's call failed and its message was sent.
    value*: T
      ## The server's answer, when not `failed` and not `pending`.
    message*: string
      ## The failure's message, when `failed`.
    onTaken*: proc(refresh: proc()) {.closure.}
      ## Nil, or how a value that takes this answer hands the replay the
      ## quiet refresh it runs later (a `hybrid` answer).

  ReplayedStream*[C] = ref object of RootObj
    ## A stream the replay returned. Its chunks are delivered while it is
    ## subscribed to, so it needs no synchronous take; it is marked so that
    ## a value can register its refresh.
    stream*: ServiceStream[C]
      ## The stream the replay returned (the mark's identity).
    onTaken*: proc(refresh: proc()) {.closure.}
      ## Nil, or how a value that takes this stream registers its quiet
      ## refresh (a `hybrid` answer, or a stream unfinished on the server).

var lastReplayed {.threadvar.}: RootRef

proc markReplayed*(box: RootRef) =
  ## The replay has just returned the future or stream that `box` names.
  lastReplayed = box

proc clearReplayed*() =
  ## Forget any mark: called before a service call whose result is read.
  lastReplayed = nil

proc takeReplayed*[T](future: PlatformFuture[T]): ReplayedFuture[T] =
  ## The mark, when it names `future`; nil otherwise. Clears the mark.
  let box = lastReplayed
  lastReplayed = nil
  if box != nil and box of ReplayedFuture[T]:
    let r = ReplayedFuture[T](box)
    if r.future == future: return r
  nil

proc takeReplayedStream*[C](stream: ServiceStream[C]): ReplayedStream[C] =
  ## The mark, when it names `stream`; nil otherwise. Clears the mark.
  let box = lastReplayed
  lastReplayed = nil
  if box != nil and box of ReplayedStream[C]:
    let r = ReplayedStream[C](box)
    if r.stream == stream: return r
  nil

proc answerEntryKey*(op, questionKey: string): string =
  ## The key of one answer in the data sent with the page: the operation's
  ## name and the question's key, length-prefixed so that no pair of them
  ## can spell another pair. The server's recorder and the client's replay
  ## both use it.
  $op.len & ":" & op & questionKey
