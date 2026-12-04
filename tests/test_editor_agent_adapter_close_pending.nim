## The editor agent adapter's close while a session is still being created:
## the adapter holds the close's callback until the creation answers, then
## runs it once, with the state the callback captured intact.
##
## The callback is built by a helper proc (`closeCallback`), so the closure
## environment it carries is referenced by the callback alone, and the close
## is requested from another (`requestClose`), so the caller's temporary is
## gone when it returns: the adapter's pending slot is then the only owner.
## That is the case that matters under ARC and ORC. There, Nim infers a
## `let` copy of a variable captured by a closure as a cursor (a borrowed
## view, with no reference count of its own), so taking the callback out
## with `let` and then clearing the slot frees the environment before the
## call. `just test-c` also builds this file with AddressSanitizer, which
## reports such a call as a heap-use-after-free; without it, the call reads
## whatever the freed memory holds.
##
## MOCK POLICY (every mock is justified in the header). One stand-in: the
## client's `bindEditor` hook keeps the editor binding's continuation and
## the test answers it when it chooses, so the close arrives while the
## session creation is pending. (Native builds have no transport: without
## the hook the creation answers at once, with an empty id, and no close
## can arrive in between.) The adapter, the chat ViewModel and the client
## are the real ones.

import std/unittest

import isonim/core/owner
import isonim/editor/design_review/browser_agent_client
import isonim/editor/design_review/editor_agent_adapter
import isonim/editor/types
import isonim/editor/viewmodels

type CloseLog = ref object
  results: seq[bool]
  marks: seq[int]

proc closeCallback(log: CloseLog; mark: int): proc(ok: bool) {.closure.} =
  ## A close callback whose environment nothing else references: it holds
  ## `log` and a heap payload, and records both when it runs.
  var payload = newSeq[int](16)
  for i in 0 ..< payload.len: payload[i] = mark
  result = proc(ok: bool) =
    log.results.add ok
    log.marks.add payload[^1]

proc requestClose(chat: AgentChatVM; log: CloseLog) =
  ## Requests the close from a proc of its own, as the editor's chat tabs
  ## do: Nim destroys a call's temporary argument at the end of the scope
  ## that made it, so when this returns, the adapter holds the only
  ## reference to the callback.
  chat.closeAdapter(closeCallback(log, 7))

proc closeDuringCreation(bindingAnswer: bool): CloseLog =
  ## Starts a session creation, requests a close while it is pending, then
  ## answers the editor binding with `bindingAnswer`. A refusal ends the
  ## creation without a session on every backend; a grant does so natively.
  result = CloseLog()
  let log = result
  createRoot do (dispose: proc()):
    let chat = createAgentChatVM()
    let client = newBrowserAgentClient("http://test")
    var answerBinding: proc(ok: bool) {.closure.}
    client.bindEditor = proc(done: proc(ok: bool) {.closure.}) =
      answerBinding = done
    chat.configureAgentAdaptersWithClient(client, absAcp)
    check chat.promptAdapter("hello", AgentPromptContext())
    check answerBinding != nil
    chat.requestClose(log)
    check chat.closingSession
    check log.results.len == 0
    answerBinding(bindingAnswer)
    check not chat.closingSession
    dispose()

suite "agent adapter: a close requested while the session is created":
  test "the close runs once, with its captured state, when the binding fails":
    let log = closeDuringCreation(false)
    check log.results == @[true]
    check log.marks == @[7]

  when not defined(js):
    # A granted binding goes on to the transport: on JS that is a real
    # request, which this test does not serve; natively the creation answers
    # at once with no session.
    test "the close runs once, with its captured state, when creation returns no session":
      let log = closeDuringCreation(true)
      check log.results == @[true]
      check log.marks == @[7]
