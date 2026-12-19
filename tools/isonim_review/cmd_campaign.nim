## CMP-M2 / CMP-M6 — ``isonim-review campaign`` subcommand.
##
## Drives the daemon's ``/api/campaign/*`` endpoints from the command
## line.  Sub-subcommands:
##
##   * ``start --doc <path>``    — open the campaign doc, validate
##     brief references, pin the workspace exactly as ``capture`` does
##     (``workspace_gate.pinCleanWorkspace``; refused, exit 3, when the
##     reprobuild project is dirty or unpublished), POST
##     ``/api/campaign/start`` with that pin, stream the SSE
##     response.  The first start pins the campaign's start; every
##     start pins its own round.  Stdout receives the orchestrator's
##     text chunks; lifecycle events land on stderr.  This is the ONLY way to
##     drive a campaign turn in the single-turn (CMP-M6) model — the
##     orchestrator drives any further work itself inside this single
##     ACP turn.
##   * ``list   [--status]``     — GET ``/api/campaign/list`` and pretty-
##     print a table.
##   * ``show   <id>``           — GET ``/api/campaign/fetch`` and pretty-
##     print the campaign row + most-recent events.
##   * ``tail   <id> [--follow]``— GET ``/api/campaign/events`` once (or
##     in a polling loop with ``--follow``) and stream events to stdout.
##   * ``stop   <id>``           — POST ``/api/campaign/stop``; prints
##     the new status on stdout.
##   * ``inject <id> <text>``    — POST ``/api/campaign/inject``.  In the
##     single-turn model, the queued text is observable via the ACP
##     queue but NOT delivered to a running turn.
##   * ``edit-doc <id>``         — open the campaign doc in ``$EDITOR``
##     and POST ``/api/campaign/refresh-doc``.
##
## Output discipline mirrors ``isonim-review chat``: agent text →
## stdout, lifecycle/chronicles → stderr.

import std/[httpclient, json, net, os, sha1, strutils, tables]

import isonim/editor/design_review/brief_format
import isonim/editor/design_review/brief_index
import isonim/editor/design_review/campaign_format
import isonim/editor/design_review/campaign_pin
import isonim/editor/design_review/daemon_token
import isonim/editor/design_review/log_setup
import isonim/editor/design_review/workspace_gate

import ./cmd_chat
import ./config

logScope:
  topics = "cli"

type
  CampaignStartOptions* = object
    docPath*:   string
    backend*:   string
    daemonUrl*: string
    noTail*:    bool
    briefsDir*: string
    projectDir*: string
    startedBy*: string
    workspaceRoot*: string
      ## Workspace to gate and pin; empty means the config's
      ## ``[workspace] root``.

  CampaignListOptions* = object
    daemonUrl*: string
    status*:    string
    limit*:     int
    offset*:    int

  CampaignShowOptions* = object
    daemonUrl*: string
    campaignId*: string
    eventLimit*: int

  CampaignTailOptions* = object
    daemonUrl*: string
    campaignId*: string
    follow*:    bool
    intervalMs*: int

  CampaignStopOptions* = object
    daemonUrl*: string
    campaignId*: string
    reason*:    string

  CampaignInjectOptions* = object
    daemonUrl*: string
    campaignId*: string
    text*:        string
    messageFile*: string
    fromStdin*:   bool

  CampaignEditDocOptions* = object
    daemonUrl*: string
    campaignId*: string
    editor*:    string
    noEdit*:    bool

# --------------------------------------------------------------------------
# Helpers — doc hashing and brief resolution.
# --------------------------------------------------------------------------

proc sha256OfFile*(path: string): string =
  ## SHA-256 of the file at ``path`` as lowercase hex.  We shell out via
  ## the existing ``shasum -a 256`` path used by ``cmd_init.nim`` so the
  ## hash format matches the migration manifest verbatim.
  let exe = findExe("shasum")
  let r =
    if exe.len > 0:
      execShellCmd(exe & " -a 256 " & quoteShell(path) &
                   " > " & quoteShell(path & ".sha"))
    else:
      execShellCmd("sha256sum " & quoteShell(path) &
                   " > " & quoteShell(path & ".sha"))
  if r != 0:
    raise newException(IOError,
      "isonim-review campaign: sha256 of " & path & " failed")
  let raw = readFile(path & ".sha")
  removeFile(path & ".sha")
  let parts = raw.splitWhitespace()
  if parts.len == 0:
    raise newException(IOError,
      "isonim-review campaign: sha256 of " & path & " returned no output")
  parts[0].toLowerAscii()

proc sha256OfString(s: string): string =
  ## Deterministic content hash from the in-memory bytes.  We use Nim's
  ## SHA-1 (stdlib) as the in-memory hash because the dev shell has no
  ## stable in-process SHA-256, and the doc hash is only used as an
  ## idempotency key inside ``design_review.campaigns``.  The disk path
  ## above is the canonical hash; this is a fallback used only when
  ## tests construct a CampaignStartBody in memory.
  $secureHash(s)

proc resolveBriefBodies*(refs: seq[string]; briefsDir: string):
    tuple[bodies: seq[tuple[briefId, body: string]]; missing: seq[string]] =
  ## Walk ``briefsDir`` (recursively) for ``*.md`` brief files; for each
  ## ``briefId`` in ``refs`` return the full markdown body via
  ## :proc:`brief_format.parseBrief`.  Missing briefs land in
  ## ``result.missing`` so the caller can surface a clear error.
  let idx = buildBriefIndex(briefsDir)
  for r in refs:
    if idx.byBriefId.hasKey(r):
      result.bodies.add (briefId: r, body: idx.byBriefId[r].bodyMarkdown)
    else:
      result.missing.add r

proc guessBriefsDir*(docPath: string; explicit: string): string =
  ## Pick the directory we walk to resolve ``briefRefs``.  Resolution
  ## order:
  ##   1. ``--briefs-dir`` if non-empty.
  ##   2. ``<project>/briefs`` where ``<project>`` is two directories up
  ##      from ``docPath`` (matches the on-disk layout
  ##      ``<project>/campaigns/<slug>.md``).
  ##   3. ``<cwd>/briefs`` as a last resort.
  if explicit.len > 0:
    return explicit
  let docDir = docPath.parentDir
  let projectRoot = docDir.parentDir
  let candidate = projectRoot / "briefs"
  if dirExists(candidate):
    return candidate
  return getCurrentDir() / "briefs"

# --------------------------------------------------------------------------
# Subcommand: start
# --------------------------------------------------------------------------

proc loadCampaignDocOrDie(path: string): CampaignDoc =
  if not fileExists(path):
    stderr.writeLine "isonim-review campaign: doc not found: " & path
    quit(2)
  let raw =
    try: readFile(path)
    except IOError as e:
      stderr.writeLine "isonim-review campaign: cannot read " & path & ": " & e.msg
      quit(2)
  try:
    return parseCampaignDoc(path, raw)
  except CampaignDocParseError as e:
    stderr.writeLine "isonim-review campaign: parse error: " & e.msg
    quit(2)

proc streamCampaignSse(daemonUrl, path, body: string;
                       campaignIdOut: var string;
                       stopReasonOut: var string;
                       sawTextOut: var bool;
                       writeText: bool = true) =
  ## Send a POST to the daemon and stream the SSE response.  Text chunks
  ## go to stdout; non-text frames go to stderr (parsed compactly).
  let parsed = parseUrl(daemonUrl)
  let sock = newSocket()
  defer:
    try: sock.close() except CatchableError: discard
  try:
    sock.connect(parsed.host, Port(parsed.port), timeout = 5_000)
  except OSError as e:
    raise newException(IOError,
      "campaign stream: cannot connect to " & daemonUrl & ": " & e.msg)
  let base =
    if parsed.path == "/": ""
    elif parsed.path.endsWith("/"): parsed.path[0 .. ^2]
    else: parsed.path
  var req = "POST " & base & path & " HTTP/1.1\c\L"
  req.add "Host: " & parsed.host & ":" & $parsed.port & "\c\L"
  req.add ReviewTokenHeader & ": " & reviewTokenForUrl(daemonUrl) & "\c\L"
  req.add "Content-Type: application/json\c\L"
  req.add "Content-Length: " & $body.len & "\c\L"
  req.add "Accept: text/event-stream\c\L"
  req.add "Connection: close\c\L"
  req.add "\c\L"
  req.add body
  sock.send(req)
  let (status, _) = readHttpHeader(sock)
  if status != 200:
    var remainder = ""
    while true:
      var chunk = newString(1024)
      let n = sock.recv(addr chunk[0], 1024, timeout = 1_000)
      if n <= 0: break
      remainder.add chunk[0 ..< n]
    raise newException(IOError,
      "campaign stream: daemon rejected (" & $status & "): " & remainder)
  while true:
    let (event, eof) = readSseEvent(sock)
    if eof and event.data.len == 0 and event.eventType.len == 0:
      break
    case event.eventType
    of "session/update", "":
      if event.data.len == 0:
        if eof: break
        continue
      try:
        let node = parseJson(event.data)
        let update = node{"update"}
        let kind = update{"sessionUpdate"}.getStr("")
        if kind == "agent_message_chunk":
          let content = update{"content"}
          if content != nil and content{"type"}.getStr("") == "text":
            let text = content{"text"}.getStr("")
            if text.len > 0:
              sawTextOut = true
              if writeText:
                stdout.write text
                flushFile(stdout)
              continue
        stderr.writeLine "campaign.update " & kind
      except JsonParsingError:
        stderr.writeLine "campaign.update (unparsed)"
    of "end":
      try:
        let node = parseJson(event.data)
        stopReasonOut = node{"stopReason"}.getStr("")
        let cid = node{"campaignId"}.getStr("")
        if cid.len > 0 and campaignIdOut.len == 0:
          campaignIdOut = cid
      except JsonParsingError: discard
      return
    of "error":
      stderr.writeLine "campaign.error " & event.data
    else:
      stderr.writeLine "campaign.event(" & event.eventType & ") " & event.data
    if eof: break

proc cmdCampaignStart*(cfg: ReviewConfig; opts: CampaignStartOptions): int =
  let doc = loadCampaignDocOrDie(opts.docPath)
  let docSha =
    try: sha256OfFile(opts.docPath)
    except IOError as e:
      stderr.writeLine "isonim-review campaign start: " & e.msg
      return 4

  # Resolve brief bodies.  Missing briefs are a fatal error — the
  # orchestrator can't begin without them.
  let briefsDir = guessBriefsDir(opts.docPath, opts.briefsDir)
  let resolution = resolveBriefBodies(doc.briefRefs, briefsDir)
  if resolution.missing.len > 0:
    stderr.writeLine "isonim-review campaign start: missing brief(s): " &
      resolution.missing.join(", ") &
      " (searched in " & briefsDir & ")"
    return 4

  if doc.maxIterations <= 0:
    stderr.writeLine "isonim-review campaign start: maxIterations must be positive"
    return 4
  if doc.hasTargetScore and (doc.targetScore <= 0.0 or doc.targetScore > 10.0):
    stderr.writeLine "isonim-review campaign start: targetScore out of range (0..10): " & $doc.targetScore
    return 4

  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)

  var briefsJson = newJArray()
  for b in resolution.bodies:
    briefsJson.add(%*{"briefId": b.briefId, "body": b.body})
  var refsJson = newJArray()
  for r in doc.briefRefs: refsJson.add(%r)

  # Pin the workspace for this round (and, on the first start, for the
  # campaign's start) the way ``capture`` pins a run.  A workspace that
  # cannot be pinned refuses the start; no unpinned round is recorded.
  let workspaceRoot =
    if opts.workspaceRoot.len > 0: opts.workspaceRoot
    else: cfg.workspace.root
  let project =
    if cfg.workspace.project.len > 0: cfg.workspace.project
    else: DesignReviewProject
  let pin =
    try:
      pinCleanWorkspace(workspaceRoot, project)
    except WorkspaceNotPinnableError as e:
      stderr.writeLine "isonim-review campaign start: cannot pin the " &
        "workspace — a campaign records a workspace pin for its start " &
        "and for every round:"
      if e.dirty.len == 0:
        stderr.writeLine "  " & e.msg
      for r in e.dirty:
        stderr.writeLine "  " & formatDirtyReport(r, pinOwner = "campaign")
      stderr.writeLine "commit and push the changes above (reprobuild " &
        "project '" & project & "' in " & workspaceRoot &
        "), then run `campaign start` again"
      return 3
  stderr.writeLine "campaign workspace pin: " & pin.pin

  var startedBy = opts.startedBy
  if startedBy.len == 0:
    startedBy = getEnv("USER", "cli")

  var payload = %* {
    "docPath":      opts.docPath.absolutePath(),
    "docSha":       docSha,
    "briefRefs":    refsJson,
    "maxIterations": doc.maxIterations,
    "body":         doc.bodyMarkdown,
    "briefs":       briefsJson,
    "latestReport": "",
    "workspacePin": workspacePinJson(pin),
    "startedBy":    startedBy,
    "notesToOrchestrator": doc.notesToOrchestrator,
  }
  if doc.hasTargetScore:
    payload["targetScore"] = %doc.targetScore
  info "campaign start", docPath = opts.docPath, docSha = docSha,
    briefRefs = doc.briefRefs.join(","), maxIterations = doc.maxIterations,
    daemon = baseUrl

  if opts.noTail:
    # Fire and discard the SSE — but we still need to read at least the
    # ``end`` event so the daemon's worker thread completes the first
    # round.  Stream silently (writeText = false).
    var cid, stopReason: string
    var sawText = false
    try:
      streamCampaignSse(baseUrl, "/api/campaign/start", $payload,
                        cid, stopReason, sawText, writeText = false)
    except IOError as e:
      stderr.writeLine "isonim-review campaign start: " & e.msg
      return 5
    if cid.len == 0:
      stderr.writeLine "isonim-review campaign start: no campaignId returned"
      return 5
    echo cid
    return 0

  var campaignId, stopReason: string
  var sawText = false
  try:
    streamCampaignSse(baseUrl, "/api/campaign/start", $payload,
                      campaignId, stopReason, sawText)
  except IOError as e:
    stderr.writeLine "isonim-review campaign start: " & e.msg
    return 5
  if sawText:
    stdout.write "\n"
    flushFile(stdout)
  if campaignId.len > 0:
    stderr.writeLine "campaign started: " & campaignId
  stderr.writeLine "round complete (stopReason=" & stopReason & ")"
  return 0

# --------------------------------------------------------------------------
# Subcommand: list
# --------------------------------------------------------------------------

proc httpGet(daemonUrl, path: string; timeoutMs = 10_000):
    tuple[code: int; body: string] =
  let client = newHttpClient(timeout = timeoutMs)
  defer: client.close()
  let resp = client.request(daemonUrl & path, httpMethod = HttpGet,
                            headers = withReviewToken(daemonUrl, []))
  let status = parseInt(resp.status.split(' ')[0])
  return (code: status, body: resp.body)

proc httpPostJson(daemonUrl, path, body: string; timeoutMs = 10_000):
    tuple[code: int; body: string] =
  let client = newHttpClient(timeout = timeoutMs)
  defer: client.close()
  let headers = withReviewToken(daemonUrl, [("Content-Type", "application/json")])
  let resp = client.request(daemonUrl & path,
                            httpMethod = HttpPost,
                            body = body, headers = headers)
  let status = parseInt(resp.status.split(' ')[0])
  return (code: status, body: resp.body)

proc cmdCampaignList*(cfg: ReviewConfig; opts: CampaignListOptions): int =
  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)
  var q = "?limit=" & $opts.limit & "&offset=" & $opts.offset
  if opts.status.len > 0:
    q.add "&status=" & opts.status
  let (code, body) = httpGet(baseUrl, "/api/campaign/list" & q)
  if code != 200:
    stderr.writeLine "isonim-review campaign list: " &
      $code & " " & body
    return 5
  var arr: JsonNode
  try: arr = parseJson(body)
  except JsonParsingError as e:
    stderr.writeLine "isonim-review campaign list: bad JSON: " & e.msg
    return 5
  if arr.kind != JArray:
    stderr.writeLine "isonim-review campaign list: unexpected payload"
    return 5
  if arr.len == 0:
    echo "(no campaigns)"
    return 0
  echo "campaign_id                          status      iter  doc"
  echo "------------------------------------ ----------- ----- -----------------------------------------"
  for c in arr.items:
    let id = c{"campaign_id"}.getStr("")
    let status = c{"status"}.getStr("")
    let mi = c{"max_iterations"}.getInt(0)
    let docPath = c{"doc_path"}.getStr("")
    let truncDoc =
      if docPath.len <= 50: docPath else: "..." & docPath[docPath.len - 47 .. ^1]
    let row = id & "  " & status.alignLeft(10) & " " & ("/" & $mi).alignLeft(5) & " " & truncDoc
    echo row
  return 0

# --------------------------------------------------------------------------
# Subcommand: show
# --------------------------------------------------------------------------

proc cmdCampaignShow*(cfg: ReviewConfig; opts: CampaignShowOptions): int =
  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)
  if opts.campaignId.len == 0:
    stderr.writeLine "isonim-review campaign show: <campaign_id> required"
    return 2
  let q = "?campaignId=" & opts.campaignId &
          "&eventLimit=" & $opts.eventLimit
  let (code, body) = httpGet(baseUrl, "/api/campaign/fetch" & q)
  if code == 404:
    stderr.writeLine "isonim-review campaign show: not found: " & opts.campaignId
    return 4
  if code != 200:
    stderr.writeLine "isonim-review campaign show: " & $code & " " & body
    return 5
  var node: JsonNode
  try: node = parseJson(body)
  except JsonParsingError as e:
    stderr.writeLine "isonim-review campaign show: bad JSON: " & e.msg
    return 5
  echo "campaign_id:    " & node{"campaign_id"}.getStr("")
  echo "doc_path:       " & node{"doc_path"}.getStr("")
  echo "doc_sha:        " & node{"doc_sha"}.getStr("")
  let refs = node{"brief_refs"}
  if refs != nil and refs.kind == JArray:
    var rs = newSeq[string]()
    for r in refs.items: rs.add r.getStr("")
    echo "brief_refs:     " & rs.join(", ")
  echo "target_score:   " & $node{"target_score"}
  echo "max_iterations: " & $node{"max_iterations"}.getInt(0)
  # Provenance: the start pin and every round's pin.  A campaign from
  # before migration 012 shows as legacy, unpinned.
  for line in renderCampaignProvenance(parseCampaignProvenance(node)):
    echo line
  echo "status:         " & node{"status"}.getStr("")
  let reason = node{"status_reason"}.getStr("")
  if reason.len > 0:
    echo "status_reason:  " & reason
  echo "started_by:     " & node{"started_by"}.getStr("")
  echo "started_at:     " & $node{"started_at"}
  echo "agent_backend:  " & node{"agent_backend"}.getStr("")
  echo "acp_session_id: " & node{"acp_session_id"}.getStr("")
  let events = node{"events"}
  echo "recent_events:"
  if events != nil and events.kind == JArray:
    for e in events.items:
      let kind = e{"event_kind"}.getStr("")
      let occ = e{"occurred_at"}.getStr("")
      echo "  - " & occ & "  " & kind
  return 0

# --------------------------------------------------------------------------
# Subcommand: tail
# --------------------------------------------------------------------------

proc renderEventLine(e: JsonNode): string =
  let kind = e{"event_kind"}.getStr("")
  let occ = e{"occurred_at"}.getStr("")
  result = occ & "  " & kind
  let payload = e{"payload"}
  if payload != nil and payload.kind == JObject:
    let stopReason = payload{"stopReason"}.getStr("")
    if stopReason.len > 0:
      result.add "  stopReason=" & stopReason

proc cmdCampaignTail*(cfg: ReviewConfig; opts: CampaignTailOptions): int =
  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)
  if opts.campaignId.len == 0:
    stderr.writeLine "isonim-review campaign tail: <campaign_id> required"
    return 2
  var lastSeen = ""
  while true:
    var q = "?campaignId=" & opts.campaignId & "&limit=200"
    if lastSeen.len > 0:
      q.add "&since=" & lastSeen
    let (code, body) = httpGet(baseUrl, "/api/campaign/events" & q)
    if code != 200:
      stderr.writeLine "isonim-review campaign tail: " & $code & " " & body
      return 5
    var arr: JsonNode
    try: arr = parseJson(body)
    except JsonParsingError as e:
      stderr.writeLine "isonim-review campaign tail: bad JSON: " & e.msg
      return 5
    if arr.kind == JArray:
      for e in arr.items:
        echo renderEventLine(e)
        lastSeen = e{"occurred_at"}.getStr(lastSeen)
    if not opts.follow:
      return 0
    sleep(max(50, opts.intervalMs))

# --------------------------------------------------------------------------
# Subcommand: stop
# --------------------------------------------------------------------------

proc cmdCampaignStop*(cfg: ReviewConfig; opts: CampaignStopOptions): int =
  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)
  if opts.campaignId.len == 0:
    stderr.writeLine "isonim-review campaign stop: <campaign_id> required"
    return 2
  let body = $(%* {"campaignId": opts.campaignId, "reason": opts.reason})
  let (code, respBody) = httpPostJson(baseUrl, "/api/campaign/stop", body)
  if code != 200:
    stderr.writeLine "isonim-review campaign stop: " & $code & " " & respBody
    return 5
  echo respBody
  return 0

# --------------------------------------------------------------------------
# Subcommand: inject  (CMP-M4)
# --------------------------------------------------------------------------

proc cmdCampaignInject*(cfg: ReviewConfig; opts: CampaignInjectOptions): int =
  ## CMP-M4 — push an operator-injection text into a running campaign.
  ##
  ## The text can come from any of three sources (mutually exclusive):
  ## positional args (concatenated with spaces), ``--message-file
  ## <path>``, or ``--stdin``.  At least one must produce a non-empty
  ## string.  Posts to ``/api/campaign/inject`` and on 202 prints
  ## ``injection queued (event_id=<id>)`` on stderr.
  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)
  if opts.campaignId.len == 0:
    stderr.writeLine "isonim-review campaign inject: <campaign_id> required"
    return 2

  # Resolve the text from one of the three sources.  Multiple sources
  # being non-empty is a usage error (the operator likely typo'd —
  # better to fail loudly than to silently use the first non-empty
  # source).
  var sources = 0
  var text = ""
  if opts.text.len > 0:
    inc sources
    text = opts.text
  if opts.messageFile.len > 0:
    inc sources
    if not fileExists(opts.messageFile):
      stderr.writeLine "isonim-review campaign inject: --message-file not found: " &
        opts.messageFile
      return 2
    text =
      try: readFile(opts.messageFile)
      except IOError as e:
        stderr.writeLine "isonim-review campaign inject: cannot read --message-file " &
          opts.messageFile & ": " & e.msg
        return 2
  if opts.fromStdin:
    inc sources
    text = stdin.readAll()
  if sources == 0:
    stderr.writeLine "isonim-review campaign inject: provide positional <prompt>, " &
      "--message-file <path>, or --stdin"
    return 2
  if sources > 1:
    stderr.writeLine "isonim-review campaign inject: pick exactly one of positional " &
      "<prompt>, --message-file, --stdin"
    return 2
  if text.strip().len == 0:
    stderr.writeLine "isonim-review campaign inject: text is empty"
    return 2

  let body = $(%* {"campaignId": opts.campaignId, "text": text})
  let (code, respBody) = httpPostJson(baseUrl, "/api/campaign/inject", body)
  if code != 202 and code != 200:
    stderr.writeLine "isonim-review campaign inject: " & $code & " " & respBody
    return 5
  var eventId = ""
  try:
    let node = parseJson(respBody)
    eventId = node{"eventId"}.getStr("")
  except JsonParsingError: discard
  if eventId.len > 0:
    stderr.writeLine "injection queued (event_id=" & eventId & ")"
  else:
    stderr.writeLine "injection queued"
  return 0

# --------------------------------------------------------------------------
# Subcommand: edit-doc  (CMP-M4)
# --------------------------------------------------------------------------

proc cmdCampaignEditDoc*(cfg: ReviewConfig; opts: CampaignEditDocOptions):
    int =
  ## CMP-M4 — open the campaign doc in the user's editor (or just
  ## refresh the daemon's view of the on-disk content when ``--no-edit``
  ## is set), then POST ``/api/campaign/refresh-doc`` so the daemon's
  ## next tick sees the new SHA + body.
  let baseUrl =
    if opts.daemonUrl.len > 0: opts.daemonUrl
    else: daemonBaseUrl(cfg)
  if opts.campaignId.len == 0:
    stderr.writeLine "isonim-review campaign edit-doc: <campaign_id> required"
    return 2

  # 1) Look up the doc_path via /api/campaign/fetch.
  let q = "?campaignId=" & opts.campaignId & "&eventLimit=1"
  let (code, body) = httpGet(baseUrl, "/api/campaign/fetch" & q)
  if code == 404:
    stderr.writeLine "isonim-review campaign edit-doc: not found: " & opts.campaignId
    return 4
  if code != 200:
    stderr.writeLine "isonim-review campaign edit-doc: fetch failed " &
      $code & " " & body
    return 5
  var node: JsonNode
  try: node = parseJson(body)
  except JsonParsingError as e:
    stderr.writeLine "isonim-review campaign edit-doc: bad JSON from fetch: " & e.msg
    return 5
  let docPath = node{"doc_path"}.getStr("")
  if docPath.len == 0:
    stderr.writeLine "isonim-review campaign edit-doc: no doc_path on campaign row"
    return 5
  if not fileExists(docPath):
    stderr.writeLine "isonim-review campaign edit-doc: doc missing on disk: " & docPath
    return 4

  # 2) Spawn $EDITOR (unless --no-edit).  We deliberately use a shell
  # invocation so terminal-based editors (vi, nano, hx, emacs -nw) get
  # a proper tty.
  if not opts.noEdit:
    var editorCmd = opts.editor
    if editorCmd.len == 0:
      editorCmd = getEnv("EDITOR", "vi")
    let rc = execShellCmd(editorCmd & " " & quoteShell(docPath))
    if rc != 0:
      stderr.writeLine "isonim-review campaign edit-doc: editor exited non-zero (" &
        $rc & ")"
      return 5

  # 3) POST /api/campaign/refresh-doc to bump the SHA + emit the
  # doc_refreshed event.
  let refreshBody = $(%* {"campaignId": opts.campaignId})
  let (rCode, rBody) = httpPostJson(baseUrl, "/api/campaign/refresh-doc",
                                    refreshBody)
  if rCode != 200:
    stderr.writeLine "isonim-review campaign edit-doc: refresh failed " &
      $rCode & " " & rBody
    return 5
  var oldSha, newSha = ""
  var contentChanged = false
  try:
    let rNode = parseJson(rBody)
    oldSha = rNode{"oldSha"}.getStr("")
    newSha = rNode{"newSha"}.getStr("")
    contentChanged = rNode{"contentChanged"}.getBool(false)
  except JsonParsingError: discard
  stderr.writeLine "doc refreshed (oldSha=" & oldSha &
    " newSha=" & newSha &
    ", contentChanged=" & $contentChanged & ")"
  return 0
