## A campaign turn runs on a prompt worker thread (``streamPromptToSocket``)
## while the daemon's event loop keeps running: it pumps the turn's SSE
## frames, awaits timers, and serves the other campaign routes, including
## ``POST /api/campaign/stop`` for the very session the worker is using.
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
## already handle.  A plain build runs them as a stress; the races they
## exercise are reported deterministically by ThreadSanitizer
## (``just test-design-review-campaign-turn-ownership-tsan``), which is how
## this suite is meant to be judged.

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
                                    stopReply: string;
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
  result.stopReply = stopReply[]
  result.sessionLeft = reg.agents.getState(sessionId).isSome

suite "campaign turn worker ownership":
  test "consecutive turns stream every update and end normally":
    let results = waitFor runTurns()
    check results.len == Turns
    for res in results:
      check res.alive
      check res.stopReason == "end_turn"

  test "stop during a running turn ends the turn and releases the session":
    for attempt in 1 .. 3:
      let outcome = waitFor stopDuringTurn()
      # The stop route answers (its DB transition fails without a database,
      # which it reports as 500) and the session is gone from the registry.
      check outcome.stopReply.startsWith("HTTP/1.1 ")
      check not outcome.sessionLeft
      # The worker's turn ended rather than hanging on the closed transport.
      check outcome.turn.stopReason in ["cancelled", "error", "end_turn"]
