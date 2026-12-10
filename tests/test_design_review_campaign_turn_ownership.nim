## A campaign turn runs on a prompt worker thread (``streamPromptToSocket``)
## while the daemon's event loop keeps running: it pumps the turn's SSE
## frames, awaits timers, and serves the other campaign routes, including
## ``POST /api/campaign/stop`` and ``POST /api/campaign/inject`` for the
## very session the worker is using, and a repeated ``campaign start`` that
## asks for a second turn on it.
##
## Under ``--mm:orc`` reference counts are not atomic.  The session's
## ``AgentClient`` is a graph of closures whose environments hold the ACP
## transport, so a copy or destruction of it is a write to those counts.
## If the worker and the event loop both copy or destroy the same graph —
## the worker by copying the session state it was handed, the event loop by
## copying it out of the registry in a route handler, or by destroying it in
## ``shutdownAndRelease`` — updates are lost and the transport can be freed
## while the turn still uses it.  The same holds for the turn's event
## callback: a closure created inside the async route handler shares that
## handler's frame, which the event loop references on every ``await``.
##
## These tests drive real turns against the deterministic fake ACP agent
## (``build/bin/fake-acp-agent``, ``just fake-acp-agent-build``) over its
## real stdio transport, on a real ``asyncdispatch`` loop with loopback
## sockets, and call the production route code (included, so the private
## turn helper is reachable without a test hook).  No database is attached:
## the turn's audit-log writes fail with ``DbError``, which the routes
## already handle.  A plain build passes whether or not the worker shares
## references with the event loop, so the suite runs only under
## ThreadSanitizer (``just test-design-review-campaign-turn-ownership-tsan``,
## which ``just test-design-review-campaigns`` runs, and the
## ``isonim.dr_execute.test_design_review_campaign_turn_ownership_tsan``
## edge of ``repro.nim``), where those races are reported deterministically.

include ../src/isonim/editor/design_review/campaign_routes
import std/[nativesockets, options, unittest]

const
  Turns = 6
  StreamChunks = 40
  StreamDelayMs = 2

let fakeAgent = getCurrentDir() / "build" / "bin" / "fake-acp-agent"

proc loopbackPair(): Future[tuple[a, b: AsyncSocket]] {.async.} =
  let server = newAsyncSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(0), "127.0.0.1")
  server.listen()
  let port = server.getLocalAddr()[1]
  let client = newAsyncSocket()
  let accepted = server.accept()
  await client.connect("127.0.0.1", port)
  result = (a: client, b: await accepted)
  server.close()

proc collect(sock: AsyncSocket; sink: ref string) {.async.} =
  while true:
    let chunk = await sock.recv(4096)
    if chunk.len == 0: break
    sink[].add chunk

proc newFixture(): CampaignRegistry =
  doAssert fileExists(fakeAgent),
    "missing " & fakeAgent & "; build it with `just fake-acp-agent-build`"
  # The stdio child inherits these when ``createAcpSession`` spawns it.
  putEnv("FAKE_ACP_REPLY", repeat("chunk ", StreamChunks))
  putEnv("FAKE_ACP_STREAM_CHUNKS", $StreamChunks)
  putEnv("FAKE_ACP_STREAM_DELAY_MS", $StreamDelayMs)
  let agents = newAgentRegistry(backend = aakCustom, customCmd = fakeAgent,
                                primerEnabled = false)
  result = newCampaignRegistry(agents, ReviewDb(conn: nil),
                               getTempDir() / "no-orchestrator-prompt.md")

proc openCampaignSession(reg: CampaignRegistry; campaignId: string): string =
  let state = createAcpSession(reg.agents)
  result = state.sessionId
  reg.storeSession(campaignId, result)

proc stopRequest(sock: AsyncSocket; campaignId: string): Request =
  Request(client: sock, reqMethod: HttpPost, headers: newHttpHeaders(),
          protocol: (orig: "HTTP/1.1", major: 1, minor: 1),
          url: parseUri(CampaignStopRoute), hostname: "127.0.0.1",
          body: $(%* {"campaignId": campaignId, "reason": "ownership test"}))

proc runTurns(): Future[seq[StreamPromptResult]] {.async.} =
  let reg = newFixture()
  let sessionId = reg.openCampaignSession("cmp-ownership")
  for turn in 1 .. Turns:
    let (sse, peer) = await loopbackPair()
    let received = new string
    let reader = collect(peer, received)
    let res = await streamPromptToSocket(reg, sessionId, "cmp-ownership",
      "round_complete", "turn " & $turn, nil, sse)
    sse.close()
    await reader
    peer.close()
    check received[].count("event: session/update") == StreamChunks
    check received[].contains("event: end")
    result.add res
  reg.agents.shutdownAndRelease(sessionId)

proc stopDuringTurn(): Future[tuple[turn: StreamPromptResult;
                                    turnStream, stopReply: string;
                                    sessionLeft: bool]] {.async.} =
  let reg = newFixture()
  let campaignId = "cmp-stop"
  let sessionId = reg.openCampaignSession(campaignId)
  let (sse, peer) = await loopbackPair()
  let received = new string
  let reader = collect(peer, received)
  let turn = streamPromptToSocket(reg, sessionId, campaignId,
    "round_complete", "long turn", nil, sse)
  # Stop once the worker is demonstrably inside the turn.
  while not received[].contains("event: session/update") and not turn.finished:
    await sleepAsync(1)
  doAssert not turn.finished, "the turn ended before it could be stopped"
  let (stopSock, stopPeer) = await loopbackPair()
  let stopReply = new string
  let stopReader = collect(stopPeer, stopReply)
  await handleStop(reg, stopRequest(stopSock, campaignId))
  stopSock.close()
  await stopReader
  stopPeer.close()
  result.turn = await turn
  sse.close()
  await reader
  peer.close()
  result.turnStream = received[]
  result.stopReply = stopReply[]
  result.sessionLeft = reg.agents.getState(sessionId).isSome

proc injectDuringTurn(): Future[tuple[turn, second: StreamPromptResult;
                                      secondStream: string;
                                      injected, queued: int]] {.async.} =
  ## The operator-injection path of ``POST /api/campaign/inject`` (past its
  ## database lookup) and a second ``campaign start`` on the same session,
  ## both while a turn runs on the worker.
  let reg = newFixture()
  let campaignId = "cmp-inject"
  let sessionId = reg.openCampaignSession(campaignId)
  let (sse, peer) = await loopbackPair()
  let received = new string
  let reader = collect(peer, received)
  let turn = streamPromptToSocket(reg, sessionId, campaignId,
    "round_complete", "long turn", nil, sse)
  while not received[].contains("event: session/update") and not turn.finished:
    await sleepAsync(1)
  doAssert not turn.finished, "the turn ended before anything was injected"
  let (secondSse, secondPeer) = await loopbackPair()
  let secondReceived = new string
  let secondReader = collect(secondPeer, secondReceived)
  result.second = await streamPromptToSocket(reg, sessionId, campaignId,
    "round_complete", "second turn", nil, secondSse)
  secondSse.close()
  await secondReader
  secondPeer.close()
  result.secondStream = secondReceived[]
  while not turn.finished:
    doAssert queueOperatorInjection(reg, sessionId,
      "operator note " & $result.injected)
    inc result.injected
    await sleepAsync(1)
  result.turn = await turn
  sse.close()
  await reader
  peer.close()
  var queued: seq[string]
  doAssert reg.agents.borrowSessionState(sessionId,
    proc(state: var AgentSessionState) {.gcsafe.} =
      {.cast(gcsafe).}:
        queued = takeQueuedInjections(state.client, sessionId))
  result.queued = queued.len
  for i, text in queued:
    doAssert text == "operator note " & $i, "queue out of order at " & $i
  reg.agents.shutdownAndRelease(sessionId)

suite "campaign turn worker ownership":
  test "consecutive turns stream every update and end normally":
    let results = waitFor runTurns()
    check results.len == Turns
    for res in results:
      check res.alive
      check res.stopReason == "end_turn"

  test "stop during a running turn ends the turn and releases the session":
    for attempt in 1 .. 10:
      let outcome = waitFor stopDuringTurn()
      # The stop route cancels the turn and terminates the transport right
      # away, so the worker's turn fails on the closed transport instead of
      # waiting for the agent's ``cancelled`` reply; the route then answers
      # 500 because its status transition has no database here.
      check outcome.stopReply.startsWith("HTTP/1.1 500 ")
      check outcome.stopReply.contains("\"error\":\"db_error\"")
      check not outcome.sessionLeft
      check outcome.turn.stopReason == "error"
      check outcome.turn.isError
      check outcome.turn.alive
      check not outcome.turn.refused
      check outcome.turnStream.contains("event: error")
      check outcome.turnStream.contains("event: end")

  test "injections and a second start during a running turn":
    let outcome = waitFor injectDuringTurn()
    # The second turn is refused without touching the session.
    check outcome.second.refused
    check outcome.second.stopReason == "error"
    check outcome.secondStream.contains("\"reason\":\"turn_already_running\"")
    check not outcome.secondStream.contains("event: session/update")
    # The running turn is unaffected and every injection is queued, in order.
    check outcome.turn.stopReason == "end_turn"
    check not outcome.turn.refused
    check outcome.injected > 0
    check outcome.queued == outcome.injected
