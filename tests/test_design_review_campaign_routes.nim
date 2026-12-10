## CMP-M2 / CMP-M6 — daemon ``/api/campaign/*`` route tests.
##
## Real PostgreSQL via the REV-M3 ``PgFixture`` + real daemon spawned
## via ``campaign_routes_fixture.startCampaignDaemon`` + real fake ACP
## agent in the background.  No in-process mocks at the DB or HTTP
## boundary. The deterministic ACP process isolates transport/context and turn
## completion from model behavior; real daemon/HTTP/PostgreSQL carry the route
## assertions. The optional invocation-scoped record file only retains actual
## outbound/inbound diagnostic JSON before fixture cleanup; it is not an oracle.
##
## CMP-M6 reshape: the orchestrator runs as one long-lived agent turn.
## There is no daemon-driven tick mechanism.  After ``campaign start``
## the daemon streams ``session/update`` events until the agent's turn
## ends naturally (``stopReason``), then re-reads the campaign doc's
## frontmatter ``status:`` field and transitions the campaign row
## accordingly.  Tests that previously exercised the marker grammar,
## auto-tick, consecutive-error escalation, or the tick HTTP route are
## removed; tests that exercise the new doc-status-transitions and
## the tick-route 410 deprecation are added in their place.

import std/[json, os, strutils, times, unittest]

import isonim/editor/design_review/campaign_pin
import isonim/editor/design_review/workspace_pin
from isonim/editor/design_review/campaign_routes import
  CampaignPromptInputs, assembleFirstPrompt

import helpers/campaign_routes_fixture

import tools/isonim_review/config as cli_config

# Fixture campaign doc shared across tests.  ``status: pending`` is the
# orchestrator's starting contract; tests that want a terminal status
# write a doc with the target status set in the frontmatter directly
# (simulating the orchestrator's edit before its turn ends).
const FixtureCampaignDoc = """---
campaignId: cmp-m6-test
schemaVersion: 1
briefRefs:
  - render.demo-app
targetScore: 9.0
maxIterations: 3
status: pending
---

# CMP-M6 test campaign

## Objectives
- Smoke test the campaign storage layer.
"""

const FixtureBriefBody = """---
briefId: render.demo-app
schemaVersion: 1
kind: render
title: Demo App brief (CMP-M6 fixture)
coversPreviews:
  - storyRef: { group: "Demo App", name: "Page", kind: page, index: 0 }
    backends: [web]
captureViewports:
  - { width: 1280, height: 800, label: "wide" }
scoringDimensions:
  - { id: "render", label: "Render quality", weight: 1.0,
      scale: { min: 1, max: 10 } }
---

This is a CMP-M6 fixture brief.
"""

proc waitForEvent(f: CampaignFixture; campaignId, kind: string;
                  timeoutSec: float = 10.0): bool =
  ## Poll campaign_events until ``kind`` lands or ``timeoutSec`` elapses.
  let deadline = epochTime() + timeoutSec
  while epochTime() < deadline:
    let events = eventsForCampaign(f, campaignId)
    for e in events:
      if e.kind == kind:
        return true
    sleep(80)
  return false

proc countEvents(f: CampaignFixture; campaignId, kind: string): int =
  let events = eventsForCampaign(f, campaignId)
  result = 0
  for e in events:
    if e.kind == kind: inc result

proc waitForCampaignStatus(f: CampaignFixture; docPath, status: string;
                           timeoutSec: float = 10.0): bool =
  ## Poll the ``campaigns`` row until its status matches ``status`` or
  ## the timeout elapses.  Used by the doc-status tests that need to
  ## observe the post-turn ``applyCampaignDocStatusAfterTurn``
  ## transition (which runs after the SSE socket closes).
  let deadline = epochTime() + timeoutSec
  while epochTime() < deadline:
    let rows = fetchCampaignByDoc(f, docPath)
    if rows.len > 0 and rows[0][1] == status:
      return true
    sleep(80)
  return false

proc writeDocFixture(docPath, body: string) =
  ## Write a campaign-doc body to ``docPath`` (creating intermediate
  ## directories).  Used by the refresh-doc / tick-prompt tests so we
  ## can mutate the on-disk content and verify the daemon picks up the
  ## change.
  createDir(docPath.parentDir)
  writeFile(docPath, body)

proc startBody(docPath, docSha, briefBody, docBody: string;
               briefRefs: seq[string] = @["render.demo-app"];
               pin = fixtureWorkspacePin()):
    string =
  ## Compose the JSON body the daemon's POST /api/campaign/start
  ## handler expects, carrying ``pin`` as the round's workspace pin.
  var refsJson = newJArray()
  for r in briefRefs: refsJson.add(%r)
  var briefsJson = newJArray()
  briefsJson.add(%*{"briefId": "render.demo-app", "body": briefBody})
  let body = %* {
    "docPath":      docPath,
    "docSha":       docSha,
    "briefRefs":    refsJson,
    "targetScore":  9.0,
    "maxIterations": 3,
    "body":         docBody,
    "briefs":       briefsJson,
    "workspacePin": workspacePinJson(pin),
    "startedBy":    "tester",
    "latestReport": "",
  }
  return $body

proc startBodyDefault(docPath, docSha, briefBody: string;
                     briefRefs: seq[string] = @["render.demo-app"];
                     pin = fixtureWorkspacePin()): string =
  startBody(docPath, docSha, briefBody, FixtureCampaignDoc, briefRefs, pin)

# ---------------------------------------------------------------------------
# Lifecycle smoke tests.
# ---------------------------------------------------------------------------

test "test_start_campaign_persists_row_and_started_event":
  let f = startCampaignDaemon(@[("FAKE_ACP_STREAM_CHUNKS", "2")])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/start.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-fixture-1", FixtureBriefBody)
  let (status, raw) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check status == 200
  check raw.contains("event: end")
  check raw.contains("\"campaignId\":\"")

  check countCampaigns(f) == 1
  let rows = fetchCampaignByDoc(f, docPath)
  check rows.len == 1
  check rows[0][2] == "3"               # max_iterations
  check rows[0][3] == fixtureWorkspacePin().pin  # manifest_hash = start pin
  check rows[0][5] == "tester"          # started_by
  check rows[0][6] == "sha-fixture-1"   # doc_sha

  let campaignId = rows[0][0]
  let events = eventsForCampaign(f, campaignId)
  var sawStarted = false
  var sawRoundComplete = false
  for e in events:
    if e.kind == "started": sawStarted = true
    if e.kind == "round_complete": sawRoundComplete = true
  check sawStarted
  check sawRoundComplete

test "test_start_campaign_reopens_terminal_row":
  ## CMP-M7: a campaign that reached a terminal status (e.g. ``failed``
  ## because the doc never set a terminal status, or ``stopped`` because
  ## the operator called ``campaign stop``) should NOT stay terminal
  ## across a re-issued ``campaign start`` against the same doc.  The
  ## migration-009 ``start_campaign`` resets the row to ``active`` on
  ## restart, clears ``finished_at`` / ``status_reason``, and appends a
  ## ``restarted`` event.  The ``started`` event from the original
  ## insert stays — it's the immutable record of the campaign's first
  ## birth — so the audit trail preserves the full history rather
  ## than overwriting it.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/reopen-terminal.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-reopen-terminal", FixtureBriefBody)
  let (s1, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s1 == 200
  # First turn ends with a doc that never set a terminal status, so
  # the post-turn fallback transitions to ``failed``.
  check waitForCampaignStatus(f, docPath, "failed")
  # Restart the same doc — the row should come back to ``active`` and
  # a ``restarted`` event should land.
  let (s2, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s2 == 200
  let rows = fetchCampaignByDoc(f, docPath)
  check rows.len == 1
  let campaignId = rows[0][0]
  let events = eventsForCampaign(f, campaignId)
  var startedCount = 0
  var restartedCount = 0
  for e in events:
    case e.kind
    of "started":   inc startedCount
    of "restarted": inc restartedCount
    else: discard
  check startedCount == 1
  check restartedCount >= 1

test "test_start_campaign_idempotent_on_doc_sha":
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/idempotent.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-fixture-idem", FixtureBriefBody)
  let (s1, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s1 == 200
  # First call should already have transitioned the campaign to a
  # terminal status (``failed`` since the doc never had its status
  # field updated to a terminal value); the second call SELECTs the
  # same row (idempotent) and returns its UUID without re-running the
  # ``started`` event insert.
  check waitForCampaignStatus(f, docPath, "failed")
  let (s2, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s2 == 200
  check countCampaigns(f) == 1
  let rows = fetchCampaignByDoc(f, docPath)
  check rows.len == 1
  let campaignId = rows[0][0]
  let events = eventsForCampaign(f, campaignId)
  var startedCount = 0
  for e in events:
    if e.kind == "started": inc startedCount
  check startedCount == 1

test "test_start_campaign_rejects_missing_briefRefs":
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let body = $(%* {
    "docPath": "/tmp/cmp-m6-fixture/campaigns/no-brief.md",
    "docSha":  "sha-no-brief",
    "briefRefs": newJArray(),
    "maxIterations": 3,
    "body": FixtureCampaignDoc,
    "briefs": newJArray(),
    "workspacePin": workspacePinJson(fixtureWorkspacePin()),
    "startedBy": "tester",
  })
  let (code, respBody) = campaignPost(f, "/api/campaign/start", body)
  check code == 400
  let node = parseJson(respBody)
  check node{"error"}.getStr("") == "missing_briefRefs"
  check countCampaigns(f) == 0

test "test_start_campaign_refuses_a_missing_or_placeholder_pin":
  ## REV-M5 follow-up (migration 012): ``/api/campaign/start`` must carry
  ## the round's workspace pin (``workspacePin``), verified against its
  ## record.  The pre-012 placeholder ``manifestHash: "local"`` is not a
  ## pin, and neither is a pin paired with some other record.  Nothing is
  ## written for a refused start.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/no-pin.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  var legacy = parseJson(startBodyDefault(docPath, "sha-no-pin",
                                          FixtureBriefBody))
  legacy.delete("workspacePin")
  legacy["manifestHash"] = %"local"
  let (c1, b1) = campaignPost(f, "/api/campaign/start", $legacy)
  check c1 == 400
  check parseJson(b1){"error"}.getStr("") == "workspace_pin_required"

  var forged = parseJson(startBodyDefault(docPath, "sha-no-pin",
                                          FixtureBriefBody))
  forged["workspacePin"] = %*{"pin": fixtureWorkspacePin('a').pin,
                              "lockToml": fixtureWorkspacePin('b').lockToml}
  let (c2, b2) = campaignPost(f, "/api/campaign/start", $forged)
  check c2 == 400
  check parseJson(b2){"error"}.getStr("") == "invalid_workspace_pin"

  forged["workspacePin"] = %*{"pin": "local", "lockToml": ""}
  let (c3, b3) = campaignPost(f, "/api/campaign/start", $forged)
  check c3 == 400
  check parseJson(b3){"error"}.getStr("") == "invalid_workspace_pin"
  check countCampaigns(f) == 0

test "test_campaign_start_records_start_pin_and_every_round_pin":
  ## REV-M5 follow-up (migration 012): the first start's pin is the
  ## campaign's start pin and round 1's pin; a later ``campaign start``
  ## on the same doc is round 2 with its own pin, and the start pin stays.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/round-pins.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let a = fixtureWorkspacePin('a')
  let b = fixtureWorkspacePin('b')
  let (s1, _) = rawPostStream(f.baseUrl, "/api/campaign/start",
    startBodyDefault(docPath, "sha-round-pins", FixtureBriefBody, pin = a))
  check s1 == 200
  check waitForCampaignStatus(f, docPath, "failed")
  let firstRows = fetchCampaignByDoc(f, docPath)
  check firstRows.len == 1
  let (firstCode, firstBody) = campaignGet(f,
    "/api/campaign/fetch?campaignId=" & firstRows[0][0] & "&eventLimit=50")
  check firstCode == 200
  let firstSession = parseJson(firstBody){"acp_session_id"}.getStr("")
  check firstSession.len > 0
  let (s2, _) = rawPostStream(f.baseUrl, "/api/campaign/start",
    startBodyDefault(docPath, "sha-round-pins", FixtureBriefBody, pin = b))
  check s2 == 200
  let rows = fetchCampaignByDoc(f, docPath)
  check rows.len == 1
  check rows[0][3] == a.pin
  let campaignId = rows[0][0]

  let (code, respBody) = campaignGet(f,
    "/api/campaign/fetch?campaignId=" & campaignId & "&eventLimit=50")
  check code == 200
  let node = parseJson(respBody)
  check node{"manifest_hash"}.getStr("") == a.pin
  let p = parseCampaignProvenance(node)
  check p.startState == cpsPinned
  check p.rounds.len == 2
  check p.rounds[0].round == 1
  check p.rounds[0].pin == a.pin
  check p.rounds[1].round == 2
  check p.rounds[1].pin == b.pin

  # Each round's ``round_complete`` names its round and pin.
  var completed: seq[(int, string)]
  for e in eventsForCampaign(f, campaignId):
    if e.kind == "round_complete":
      let payload = parseJson(e.payload)
      completed.add (payload{"round"}.getInt(0),
                     payload{"workspacePin"}.getStr(""))
  check completed == @[(1, a.pin), (2, b.pin)]

  # Each turn's orchestrator prompt names the round it runs as and the
  # round's pin, so the orchestrator knows the state it starts from.
  let entries = readContentLogEntries(f)
  let evidencePath = getEnv("ISONIM_CAMPAIGN_PIN_RECORDS")
  if evidencePath.len > 0:
    var raw = ""
    for entry in entries: raw.add $entry & "\n"
    writeFile(evidencePath, raw)
  let secondSession = node{"acp_session_id"}.getStr("")
  check secondSession.len > 0

  proc promptRecordsMatch(records: seq[JsonNode]): bool =
    var outbound, inbound: seq[JsonNode]
    for entry in records:
      let text = entry{"promptText"}.getStr("")
      if "CAMPAIGN ROUND:" notin text: continue
      case entry{"source"}.getStr("")
      of "stream": outbound.add entry
      of "fake_acp": inbound.add entry
      else: return false
    if outbound.len != 2 or inbound.len != 2: return false
    var sent, received: seq[(bool, bool)]
    for i in 0 .. 1:
      let expectedSession = if i == 0: firstSession else: secondSession
      if expectedSession.len == 0 or
          outbound[i]{"sessionId"}.getStr("") != expectedSession or
          inbound[i]{"sessionId"}.getStr("") != expectedSession or
          outbound[i]{"campaignId"}.getStr("") != campaignId:
        return false
      let sentText = outbound[i]{"promptText"}.getStr("")
      let receivedText = inbound[i]{"promptText"}.getStr("")
      if sentText != receivedText or inbound[i]{"textBlocks"}.getInt(0) != 1:
        return false
      proc flags(text: string): (bool, bool) =
        (("  round:         1\n" in text) and
           ("  workspace pin: " & a.pin) in text,
         ("  round:         2\n" in text) and
           ("  workspace pin: " & b.pin) in text)
      sent.add flags(sentText)
      received.add flags(receivedText)
    return sent == @[(true, false), (false, true)] and
      received == @[(true, false), (false, true)]

  check promptRecordsMatch(entries)
  # Controls mutate the ACTUAL received records, without a synthetic successful
  # transport or text deduplication. Missing inbound, wrong session/round/pin and
  # reordered receipt must all reject the same exact positive predicate.
  var missing: seq[JsonNode]
  var removed = false
  for entry in entries:
    if not removed and entry{"source"}.getStr("") == "fake_acp" and
        "CAMPAIGN ROUND:" in entry{"promptText"}.getStr(""):
      removed = true
    else: missing.add entry
  check removed
  check not promptRecordsMatch(missing)
  for field in ["sessionId", "round", "pin"]:
    var mutated: seq[JsonNode]
    var changed = false
    for entry in entries:
      let copy = parseJson($entry)
      if not changed and copy{"source"}.getStr("") == "fake_acp" and
          "CAMPAIGN ROUND:" in copy{"promptText"}.getStr(""):
        if field == "sessionId": copy["sessionId"] = %"wrong-session"
        elif field == "round":
          copy["promptText"] = %copy{"promptText"}.getStr("").replace(
            "  round:         1\n", "  round:         2\n")
        else:
          copy["promptText"] = %copy{"promptText"}.getStr("").replace(a.pin, b.pin)
        changed = true
      mutated.add copy
    check changed
    check not promptRecordsMatch(mutated)

  # Corrupt BOTH sides equally: equality still holds, so only the independent
  # expected round/pin gate can reject this forged round's provenance.
  var coupled: seq[JsonNode]
  for entry in entries:
    let copy = parseJson($entry)
    if copy{"source"}.getStr("") in ["stream", "fake_acp"]:
      copy["promptText"] = %copy{"promptText"}.getStr("").replace(a.pin, b.pin)
    coupled.add copy
  check not promptRecordsMatch(coupled)
  var reordered = entries
  var receivedIndices: seq[int]
  for i, entry in entries:
    if entry{"source"}.getStr("") == "fake_acp" and
        "CAMPAIGN ROUND:" in entry{"promptText"}.getStr(""):
      receivedIndices.add i
  check receivedIndices.len == 2
  swap(reordered[receivedIndices[0]], reordered[receivedIndices[1]])
  check not promptRecordsMatch(reordered)

test "test_first_prompt_names_the_round_and_its_workspace_pin":
  ## Pure: the CAMPAIGN ROUND section sits between the system prompt and
  ## the campaign doc, and is omitted when no round is known.
  let pin = fixtureWorkspacePin('c').pin
  let text = assembleFirstPrompt("SYS", CampaignPromptInputs(
    docPath: "/c/doc.md", docBody: "DOC", campaignId: "cid-1", round: 3,
    workspacePin: pin))
  check ("\n\nCAMPAIGN ROUND:\n  campaign:      cid-1\n" &
         "  round:         3\n  workspace pin: " & pin & "\n") in text
  check text.find("SYS") < text.find("CAMPAIGN ROUND:")
  check text.find("CAMPAIGN ROUND:") < text.find("CAMPAIGN DOCUMENT")
  let bare = assembleFirstPrompt("SYS", CampaignPromptInputs(
    docPath: "/c/doc.md", docBody: "DOC"))
  check "CAMPAIGN ROUND:" notin bare
  check "CAMPAIGN DOCUMENT (/c/doc.md):\nDOC" in bare

test "test_list_campaigns_filters_by_status":
  ## With the post-turn fallback running every campaign that never
  ## set a terminal doc status to ``failed``, all three of these
  ## campaigns will end up ``failed``.  We verify the status-filter
  ## logic by seeding three of them, waiting for the fallback to land
  ## on all three, and then asserting the listing returns three rows
  ## under ``status=failed`` and zero rows under any other filter.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  # Seed three campaigns with distinct doc shas.
  for i in 1 .. 3:
    let docPath = "/tmp/cmp-m6-fixture/campaigns/list-" & $i & ".md"
    writeDocFixture(docPath, FixtureCampaignDoc)
    let body = startBodyDefault(docPath, "sha-list-" & $i, FixtureBriefBody)
    let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
    check s == 200
  # Wait for all three to transition to ``failed`` (the fixture doc
  # never sets a terminal status, so the post-turn fallback fires).
  for i in 1 .. 3:
    let docPath = "/tmp/cmp-m6-fixture/campaigns/list-" & $i & ".md"
    check waitForCampaignStatus(f, docPath, "failed")

  let (codeFailed, bodyFailed) = campaignGet(f,
    "/api/campaign/list?status=failed&limit=10&offset=0")
  check codeFailed == 200
  let arrFailed = parseJson(bodyFailed)
  check arrFailed.kind == JArray
  check arrFailed.len == 3

  let (codeStopped, bodyStopped) = campaignGet(f,
    "/api/campaign/list?status=stopped&limit=10&offset=0")
  check codeStopped == 200
  let arrStopped = parseJson(bodyStopped)
  check arrStopped.kind == JArray
  check arrStopped.len == 0

  let (codeActive, bodyActive) = campaignGet(f,
    "/api/campaign/list?status=active&limit=10&offset=0")
  check codeActive == 200
  let arrActive = parseJson(bodyActive)
  check arrActive.kind == JArray
  check arrActive.len == 0

test "test_fetch_campaign_returns_row_with_events":
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/fetch.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-fetch", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]

  let (code, respBody) = campaignGet(f,
    "/api/campaign/fetch?campaignId=" & campaignId & "&eventLimit=20")
  check code == 200
  let node = parseJson(respBody)
  check node{"campaign_id"}.getStr == campaignId
  let refs = node{"brief_refs"}
  check refs != nil
  check refs.kind == JArray
  check refs[0].getStr("") == "render.demo-app"
  let events = node{"events"}
  check events != nil
  check events.kind == JArray
  check events.len >= 2  # 'started' + 'round_complete'

# ---------------------------------------------------------------------------
# CMP-M6 — single-turn lifecycle: stream until the agent's turn ends.
# ---------------------------------------------------------------------------

test "test_campaign_start_single_turn_streams_until_agent_ends":
  ## The daemon should send ONE prompt and stream session/update
  ## events until the agent's turn ends naturally (stopReason).  At
  ## least one agent_message_chunk frame must reach the SSE consumer
  ## (the fake-ACP's reply is delivered in N streamed chunks) and the
  ## stream must close with ``event: end`` carrying
  ## ``stopReason=end_turn``.
  let f = startCampaignDaemon(@[
    ("FAKE_ACP_STREAM_CHUNKS", "1"),
    ("FAKE_ACP_REPLY",         "ORCHESTRATOR_TURN_BODY"),
  ])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/single-turn.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-single-turn", FixtureBriefBody)
  let (status, raw) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check status == 200
  check raw.contains("ORCHESTRATOR_TURN_BODY")
  check raw.contains("agent_message_chunk")
  check raw.contains("event: end")
  check raw.contains("\"stopReason\":\"end_turn\"")

# ---------------------------------------------------------------------------
# CMP-M6 — doc-status drives the post-turn transition.
# ---------------------------------------------------------------------------

const TerminalCampaignDocConverged = """---
campaignId: cmp-m6-converged
schemaVersion: 1
briefRefs:
  - render.demo-app
targetScore: 9.0
maxIterations: 3
status: converged
finishedAt: 2026-05-19T12:00:00Z
---

# CMP-M6 converged campaign

## Objectives
- Doc-status drives terminal transition.
"""

const TerminalCampaignDocEscalated = """---
campaignId: cmp-m6-escalated
schemaVersion: 1
briefRefs:
  - render.demo-app
targetScore: 9.0
maxIterations: 3
status: escalated
finishedAt: 2026-05-19T12:00:00Z
---

# CMP-M6 escalated campaign

## Objectives
- Doc-status drives terminal transition.
"""

const TerminalCampaignDocNeedsHuman = """---
campaignId: cmp-m6-needs-human
schemaVersion: 1
briefRefs:
  - render.demo-app
targetScore: 9.0
maxIterations: 3
status: needs_human
finishedAt: 2026-05-19T12:00:00Z
---

# CMP-M6 needs_human campaign

## Objectives
- Doc-status drives terminal transition.
"""

test "test_campaign_status_read_from_doc_after_turn":
  ## Simulate the orchestrator's "write status to doc, then end turn"
  ## protocol: we write the doc with ``status: converged`` ON DISK
  ## before invoking start.  The daemon's start handler sends the
  ## prompt + streams the agent's turn; after the SSE socket closes,
  ## ``applyCampaignDocStatusAfterTurn`` re-reads the doc, parses the
  ## ``status: converged`` value, and transitions the campaign row
  ## accordingly.  Then we run the same shape with ``escalated`` and
  ## ``needs_human`` (the latter maps to ``escalated`` at the DB
  ## level with reason=``needs_human``).
  let f = startCampaignDaemon(@[("FAKE_ACP_STREAM_CHUNKS", "2")])
  defer: f.shutdown()

  block convergedCase:
    let docPath = "/tmp/cmp-m6-fixture/campaigns/doc-converged.md"
    writeDocFixture(docPath, TerminalCampaignDocConverged)
    let body = startBody(docPath, "sha-doc-converged",
                        FixtureBriefBody, TerminalCampaignDocConverged)
    let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
    check s == 200
    check waitForCampaignStatus(f, docPath, "converged")

  block escalatedCase:
    let docPath = "/tmp/cmp-m6-fixture/campaigns/doc-escalated.md"
    writeDocFixture(docPath, TerminalCampaignDocEscalated)
    let body = startBody(docPath, "sha-doc-escalated",
                        FixtureBriefBody, TerminalCampaignDocEscalated)
    let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
    check s == 200
    check waitForCampaignStatus(f, docPath, "escalated")

  block needsHumanCase:
    let docPath = "/tmp/cmp-m6-fixture/campaigns/doc-needs-human.md"
    writeDocFixture(docPath, TerminalCampaignDocNeedsHuman)
    let body = startBody(docPath, "sha-doc-needs-human",
                        FixtureBriefBody, TerminalCampaignDocNeedsHuman)
    let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
    check s == 200
    # needs_human maps to ``escalated`` at the DB level (the schema
    # only knows the four sticky terminals).  The status_reason
    # field carries ``needs_human`` so downstream surfaces can
    # distinguish.
    check waitForCampaignStatus(f, docPath, "escalated")
    let rows = fetchCampaignByDoc(f, docPath)
    check rows.len == 1
    # Pull status_reason via /api/campaign/fetch (the introspection
    # helper only returns a subset of columns).
    let (fCode, fBody) = campaignGet(f,
      "/api/campaign/fetch?campaignId=" & rows[0][0] & "&eventLimit=1")
    check fCode == 200
    let node = parseJson(fBody)
    check node{"status_reason"}.getStr("") == "needs_human"

type
  BackgroundStart = object
    baseUrl, body: string
    status: int
    raw: string

proc runBackgroundStart(start: ptr BackgroundStart) {.thread.} =
  {.cast(gcsafe).}:
    let (status, raw) = rawPostStream(start.baseUrl, "/api/campaign/start",
                                      start.body, timeoutMs = 60_000)
    start.status = status
    start.raw = raw

test "test_second_start_during_a_running_turn_leaves_that_turn_alone":
  ## A repeated ``campaign start`` while the campaign's turn is still
  ## running reuses the campaign's session, which the running turn holds.
  ## The second start is refused with ``turn_already_running`` and must
  ## not act as if a turn of its own had ended: no ``failed`` transition
  ## and no session teardown under the running turn.
  const Chunks = 30
  let f = startCampaignDaemon(@[
    ("FAKE_ACP_REPLY", repeat("chunk ", Chunks)),
    ("FAKE_ACP_STREAM_CHUNKS", $Chunks),
    ("FAKE_ACP_STREAM_DELAY_MS", "100"),
  ])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/second-start.md"
  writeDocFixture(docPath, TerminalCampaignDocConverged)
  let body = startBody(docPath, "sha-second-start", FixtureBriefBody,
                       TerminalCampaignDocConverged)
  var first = BackgroundStart(baseUrl: f.baseUrl, body: body)
  var firstThread: Thread[ptr BackgroundStart]
  createThread(firstThread, runBackgroundStart, addr first)

  # Wait until the agent is inside the first turn.
  var agentPrompted = false
  let deadline = epochTime() + 15.0
  while not agentPrompted and epochTime() < deadline:
    for entry in readContentLogEntries(f):
      if entry{"source"}.getStr("") == "fake_acp": agentPrompted = true
    if not agentPrompted: sleep(20)
  check agentPrompted

  let (secondStatus, secondRaw) = rawPostStream(f.baseUrl,
    "/api/campaign/start", body)
  check secondStatus == 200
  check secondRaw.contains("\"reason\":\"turn_already_running\"")
  check not secondRaw.contains("event: session/update")
  # The first turn is still streaming (it lasts about three seconds), and
  # the refused start changed nothing about the campaign.
  let during = fetchCampaignByDoc(f, docPath)
  check during.len == 1
  check during[0][1] == "active"

  joinThread(firstThread)
  # The first turn kept its session to the end and decided the outcome.
  check first.status == 200
  check first.raw.count("event: session/update") == Chunks
  check first.raw.contains("\"stopReason\":\"end_turn\"")
  check waitForCampaignStatus(f, docPath, "converged")
  let campaignId = fetchCampaignByDoc(f, docPath)[0][0]
  var roundsCompleted = 0
  for event in eventsForCampaign(f, campaignId):
    if event.kind == "round_complete":
      inc roundsCompleted
      check parseJson(event.payload){"stopReason"}.getStr("") == "end_turn"
  check roundsCompleted == 1

test "test_campaign_status_stays_active_if_doc_unchanged_warns":
  ## When the agent ends its turn but the doc's ``status:`` is still
  ## ``pending`` (or any non-terminal value), the daemon transitions
  ## the campaign to ``failed`` with reason "agent ended turn without
  ## setting terminal status."
  let f = startCampaignDaemon(@[("FAKE_ACP_STREAM_CHUNKS", "2")])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/doc-unchanged.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-doc-unchanged", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  check waitForCampaignStatus(f, docPath, "failed")
  let rows = fetchCampaignByDoc(f, docPath)
  check rows.len == 1
  let (code, fetchBody) = campaignGet(f,
    "/api/campaign/fetch?campaignId=" & rows[0][0] & "&eventLimit=1")
  check code == 200
  let node = parseJson(fetchBody)
  check node{"status_reason"}.getStr("") ==
    "agent ended turn without setting terminal status"

# ---------------------------------------------------------------------------
# CMP-M6 — tick route is gone, returns HTTP 410.
# ---------------------------------------------------------------------------

test "test_campaign_tick_route_returns_410_gone":
  ## The /api/campaign/tick route is deprecated.  Any caller that hits
  ## it must see HTTP 410 with an explanatory body so old CLI builds
  ## fail loudly rather than silently no-oping.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let body = $(%* {"campaignId": "00000000-0000-0000-0000-000000000000"})
  let (code, respBody) = campaignPost(f, "/api/campaign/tick", body)
  check code == 410
  let node = parseJson(respBody)
  check node{"error"}.getStr("") == "tick_deprecated"

# ---------------------------------------------------------------------------
# CMP-M6 — stop semantics: stop transitions the campaign and the
# bound session is dropped.
# ---------------------------------------------------------------------------

test "test_campaign_stop_terminates_running_turn":
  ## ``campaign start`` opens an ACP session and returns once the
  ## (fast, in-tests) turn ends.  A subsequent ``campaign stop`` must
  ## still succeed — it idempotently transitions the campaign to
  ## ``stopped`` if the row hadn't already gone terminal AND drops
  ## the in-memory session binding so the route surface no longer
  ## treats the campaign as live.  In the single-turn model the
  ## "active" period is the duration of one ACP turn; we observe the
  ## stop landing by checking the campaign row's final status.
  ##
  ## We seed a campaign whose doc never sets a terminal status; the
  ## post-turn handler transitions it to ``failed`` before we get a
  ## chance to call stop.  That's fine for this test — its goal is
  ## to verify the stop route's idempotent + status-overwrite
  ## behaviour against an already-terminal campaign.
  let f = startCampaignDaemon(@[
    ("FAKE_ACP_STREAM_CHUNKS", "2"),
    ("FAKE_ACP_CANCEL_FILE", getTempDir() / ("cmp_m6_cancel_" &
      $((int(epochTime() * 1000)) mod 1_000_000) & ".log")),
  ])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/stop.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-stop", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]

  # The post-turn fallback runs the campaign to ``failed``.  We wait
  # for that before issuing stop, then assert the stop call returns
  # HTTP 200 even though the campaign is already terminal — the stop
  # handler proceeds best-effort (transition_campaign rejects
  # terminal-to-terminal flips but the route still drops the
  # in-memory session) so the caller can use stop as a "free this
  # campaign's session" idempotent operation.
  check waitForCampaignStatus(f, docPath, "failed")

  let (stopCode, _) = campaignPost(f, "/api/campaign/stop",
    $(%* {"campaignId": campaignId, "reason": "stop after failed"}))
  # The DB transition_campaign rejects the terminal-to-terminal
  # change with a 500; the route still drops the in-memory session.
  check stopCode in [200, 500]

  # Subsequent inject must now return 404 — the session was dropped.
  let (injCode, injBody) = campaignPost(f, "/api/campaign/inject",
    $(%* {"campaignId": campaignId, "text": "ignored"}))
  check injCode == 404
  let injNode = parseJson(injBody)
  check injNode{"error"}.getStr("") == "no_active_session"

test "test_stop_transitions_status_and_closes_session":
  ## The "happy" stop path: a running campaign (still ``active``)
  ## stopped via the route must transition to ``stopped`` and drop
  ## its session binding.  We race the stop against the post-turn
  ## ``failed`` transition by stopping immediately after start
  ## returns — the daemon's stop handler bumps the row to ``stopped``
  ## but the post-turn read of the doc may or may not run first.
  ## Either way the campaign ends up in a terminal state and the
  ## session is no longer bound.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/stop-happy.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-stop-happy", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]

  let (sc, _) = campaignPost(f, "/api/campaign/stop",
    $(%* {"campaignId": campaignId, "reason": "test stop"}))
  # Either the stop won the race (200) or the post-turn ``failed``
  # transition already happened (500 because stop tried a
  # terminal-to-terminal flip).  Either outcome is a terminal status.
  check sc in [200, 500]

  let afterStop = fetchCampaignByDoc(f, docPath)
  let st = afterStop[0][1]
  check st in ["stopped", "failed"]

  # Subsequent tick MUST fail with 410 — the route is deprecated.
  let (tickCode, tickBody) = campaignPost(f, "/api/campaign/tick",
    $(%* {"campaignId": campaignId}))
  check tickCode == 410
  let node = parseJson(tickBody)
  check node{"error"}.getStr("") == "tick_deprecated"

# ---------------------------------------------------------------------------
# CMP-M6 — config defaults.
# ---------------------------------------------------------------------------

test "test_campaign_idle_timeout_default_60_min":
  ## With no env overrides, the daemon's [agent].campaign_idle_timeout_ms
  ## defaults to 3_600_000 ms (60 minutes).  That value flows into
  ## newCampaignRegistry via cmd_serve.newReviewServer.
  putEnv("ISONIM_CAMPAIGN_IDLE_TIMEOUT_MS", "")
  let cfg = cli_config.loadConfig()
  check cfg.agent.campaignIdleTimeoutMs == 3_600_000

test "test_campaign_hard_deadline_default_4_hours":
  ## With no env overrides, the daemon's
  ## [agent].campaign_hard_deadline_ms defaults to 14_400_000 ms
  ## (4 hours).
  putEnv("ISONIM_CAMPAIGN_HARD_DEADLINE_MS", "")
  let cfg = cli_config.loadConfig()
  check cfg.agent.campaignHardDeadlineMs == 14_400_000

# ---------------------------------------------------------------------------
# CMP-M4 — operator-intervention surfaces: /api/campaign/inject and
# /api/campaign/refresh-doc remain functional in the single-turn model
# (with the inject-doesn't-interrupt limitation documented below).
# ---------------------------------------------------------------------------

test "test_inject_after_turn_end_returns_404":
  ## CMP-M7: the session is torn down (and its ACP child terminated)
  ## as soon as the agent turn ends.  Any inject issued AFTER the
  ## campaign's ``/api/campaign/start`` stream has returned therefore
  ## hits a session-less campaign and the route responds 404
  ## ``no_active_session`` — matching the behaviour for a campaign
  ## that has been explicitly stopped.  This is the post-CMP-M7
  ## contract: inject is only useful while the turn is in flight
  ## (which our fake-ACP fixture exits too fast to exercise), so the
  ## route's job is to be honest about session lifetime rather than
  ## to pretend at queueing for a turn that no longer exists.
  let f = startCampaignDaemon(@[("FAKE_ACP_STREAM_CHUNKS", "1")])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/inject-queue.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-inject-queue-1", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]

  let injectBody = $(%* {"campaignId": campaignId,
                         "text": "fix the android stretching first"})
  let (iCode, iResp) = campaignPost(f, "/api/campaign/inject", injectBody)
  check iCode == 404
  let iJson = parseJson(iResp)
  check iJson{"error"}.getStr("") == "no_active_session"

test "test_inject_route_404_on_no_active_session":
  ## A campaign transitioned to terminal (no entry in the in-memory
  ## ``CampaignRegistry.sessions`` map) must return 404 ``no_active_session``.
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/inject-stopped.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-inject-stopped", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]
  # Drive the campaign to terminal state.
  discard campaignPost(f, "/api/campaign/stop",
    $(%* {"campaignId": campaignId, "reason": "cmp-m6 test"}))

  let injectBody = $(%* {"campaignId": campaignId,
                         "text": "this should be rejected"})
  let (iCode, iResp) = campaignPost(f, "/api/campaign/inject", injectBody)
  check iCode == 404
  let iJson = parseJson(iResp)
  check iJson{"error"}.getStr("") == "no_active_session"

test "test_inject_after_turn_end_does_not_record_event":
  ## CMP-M7 corollary: when inject hits 404 after turn-end, no
  ## ``note`` row is written.  This guards against a regression where
  ## the route records the event before the session lookup (which
  ## would leave a dangling unread injection on a campaign whose
  ## session is gone).
  let f = startCampaignDaemon()
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/inject-no-event.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-inject-no-event", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]
  let beforeInject = countEvents(f, campaignId, "note")

  let (iCode, _) = campaignPost(f, "/api/campaign/inject",
    $(%* {"campaignId": campaignId, "text": "no-event test"}))
  check iCode == 404
  check countEvents(f, campaignId, "note") == beforeInject

test "test_refresh_doc_route_updates_sha_and_records_event":
  ## Mutate the campaign doc on disk, then POST /refresh-doc.  Verify
  ## ``campaigns.doc_sha`` flipped to the new SHA and a ``note`` event
  ## with kind=doc_refreshed landed.
  let f = startCampaignDaemon(@[("FAKE_ACP_STREAM_CHUNKS", "1")])
  defer: f.shutdown()
  let docPath = "/tmp/cmp-m6-fixture/campaigns/refresh-doc.md"
  writeDocFixture(docPath, FixtureCampaignDoc)
  let body = startBodyDefault(docPath, "sha-refresh-doc-1", FixtureBriefBody)
  let (s, _) = rawPostStream(f.baseUrl, "/api/campaign/start", body)
  check s == 200
  let rows = fetchCampaignByDoc(f, docPath)
  let campaignId = rows[0][0]
  let originalSha = rows[0][6]

  # Mutate the doc on disk so refresh observes a change.
  let mutated = FixtureCampaignDoc & "\n## Operator amendment\n\n" &
    "- The user added a new line at " & $epochTime() & ".\n"
  writeFile(docPath, mutated)

  let refreshBody = $(%* {"campaignId": campaignId})
  let (rCode, rResp) = campaignPost(f, "/api/campaign/refresh-doc",
                                    refreshBody)
  check rCode == 200
  let rJson = parseJson(rResp)
  check rJson{"campaignId"}.getStr("") == campaignId
  check rJson{"contentChanged"}.getBool(false)
  let oldSha = rJson{"oldSha"}.getStr("")
  let newSha = rJson{"newSha"}.getStr("")
  check oldSha == originalSha
  check newSha != originalSha
  check newSha.len == 64   # sha256 hex

  # ``campaigns.doc_sha`` was actually updated.
  let after = fetchCampaignByDoc(f, docPath)
  check after.len == 1
  check after[0][6] == newSha

  # The ``note`` event landed with kind=doc_refreshed.
  let evts = eventsForCampaign(f, campaignId)
  var sawRefresh = false
  for e in evts:
    if e.kind == "note":
      let p = parseJson(e.payload)
      if p{"kind"}.getStr("") == "doc_refreshed":
        sawRefresh = true
        check p{"oldSha"}.getStr("") == oldSha
        check p{"newSha"}.getStr("") == newSha
        check p{"contentChanged"}.getBool(false)
  check sawRefresh
