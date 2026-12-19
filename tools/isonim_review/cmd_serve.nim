## REV-M4 — ``isonim-review serve`` subcommand.
##
## Long-running HTTP daemon that REV-M7 / REV-M8 will mount the
## ``/api/design-review/*`` endpoints on.  At this milestone the
## daemon only needs:
##
##   * ``GET /health`` — returns the same JSON the ``db-health --json``
##     subcommand emits, with status 200 if every DB probe is green
##     and status 503 otherwise (caller can still parse the JSON to
##     see which probe failed).
##   * any other ``/api/design-review/*`` route returns 501 with a
##     pointer to the milestone that will land it.
##
## Implementation choice — ``std/asynchttpserver`` over ``httpbeast``:
## the milestone budget is "no new deps unless we have to" and a stub
## daemon doesn't stress the async runtime.  REV-M7 can switch
## transports without changing the route registration API.
##
## Extensibility: ``registerHandler`` lets REV-M7 wire its routes
## against the same server before ``runReviewServer`` blocks.  The
## handler signature mirrors ``asynchttpserver``'s default — bare
## request → response.
##
## Graceful shutdown: ``handleSignals`` traps SIGINT and SIGTERM, sets
## ``server.stopRequested``, and ``runReviewServer`` exits its loop on
## the next request boundary.  No fancy connection drain — this is a
## stub.

import std/[asyncdispatch, asynchttpserver, asyncnet, atomics, importutils, json,
            net, os, posix, strutils, tables, times]

import nim_agents

import ./config
import ./harbor_preparation
import ./cmd_db_health

import isonim/editor/design_review/control_routes
import isonim/editor/design_review/cors
import isonim/editor/design_review/daemon_token
import isonim/editor/design_review/agent_routes
import isonim/editor/design_review/api_handlers
import isonim/editor/design_review/api_handlers_briefs
import isonim/editor/design_review/api_handlers_layouts
import isonim/editor/design_review/campaign_routes
import isonim/editor/design_review/capture_store
import isonim/editor/design_review/db as dr_db
import isonim/editor/design_review/log_setup

logScope:
  topics = "daemon"

type
  HandlerProc* = proc (req: Request): Future[void] {.async, gcsafe.}

  ReviewServer* = ref object
    cfg*: ReviewConfig
    migDir*: string
    server*: AsyncHttpServer
    handlers*: OrderedTable[string, HandlerProc]
    bindAddr*: string
    port*: int
    stopRequested*: bool
    onLifecycle*: proc(message: string) {.gcsafe.}
    controlRegistry*: EditorControlRegistry
    agentRegistry*: AgentRegistry
    campaignRegistry*: CampaignRegistry
    tokenFile*: string
      ## `--token-file`, or "" for `$ISONIM_REVIEW_TOKEN_FILE` or the default
      ## (`daemon_token.nim`).
    launchToken: string
      ## Minted by `runReviewServer`; never logged, never sent.
    ownHosts: seq[string]
      ## The `Host` values the daemon answers (lower case), set once bound.

# ----- Lifecycle signal handling -------------------------------------------

var GlobalStopFlag: Atomic[bool]
  ## Process-directed signals may be delivered to a prompt worker. The main
  ## loop and startup poll share this lock-free flag across every thread.

proc onTerm(sig: cint) {.noconv.} =
  GlobalStopFlag.store(true)

proc installSignalHandlers*() =
  ## Trap SIGTERM and SIGINT so a Ctrl-C or ``kill -TERM`` from the
  ## supervisor brings the daemon down cleanly.
  var sa: Sigaction
  discard sigemptyset(sa.sa_mask)
  sa.sa_flags = 0
  sa.sa_handler = onTerm
  discard sigaction(SIGTERM, sa, nil)
  discard sigaction(SIGINT, sa, nil)

# ----- Public construction API ---------------------------------------------

proc newReviewServer*(cfg: ReviewConfig; migDir: string = "";
    browserBootstrap = getEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP")): ReviewServer =
  ## Build (do not start) a server bound to the configured address.
  ## REV-M7 will call ``registerHandler`` between ``new`` and ``run``
  ## to wire its routes in.
  ##
  ## Phase C — the ACP backend kind is derived from ``[agent].backend``
  ## (validated by :proc:`loadConfig`) so the registry knows which
  ## stdio server to spawn when a session is requested.
  let dir =
    if migDir.len > 0: migDir
    else: getCurrentDir() / "db" / "migrations"
  let backend = agentBackendKind(cfg)
  # Follow-up 2 — per-backend model selection.  Compose the daemon's
  # ``[agent].extra_args`` (legacy, free-form) with the per-backend
  # model-flag tail returned by :proc:`codexExtraArgs` /
  # :proc:`claudeExtraArgs`.  The model flag goes *after* legacy extra
  # args so an operator who already added ``-c model=...`` by hand in
  # ``[agent].args`` keeps their value (last ``-c key=value`` wins in
  # codex-acp's argv parser).
  var resolvedExtraArgs = cfg.agent.extraArgs
  var resolvedModel = ""
  case backend
  of aakCodex:
    resolvedExtraArgs.add codexExtraArgs(cfg)
    resolvedModel = cfg.agent.codex.model
  of aakClaude:
    resolvedExtraArgs.add claudeExtraArgs(cfg)
    resolvedModel = cfg.agent.claude.model
  of aakCustom:
    discard
  let resolvedAssistantPath = resolveAssistantPromptPath(cfg)
  result = ReviewServer(
    cfg: cfg,
    migDir: dir,
    server: newAsyncHttpServer(),
    handlers: initOrderedTable[string, HandlerProc](),
    bindAddr: cfg.server.bindAddr,
    port: cfg.server.port,
    stopRequested: false,
    onLifecycle: nil,
    agentRegistry: newAgentRegistry(
      extraArgs = resolvedExtraArgs,
      backend = backend,
      customCmd = cfg.agent.command,
      customArgs = cfg.agent.args,
      assistantPromptPath = resolvedAssistantPath,
      extraPromptPaths = cfg.agent.extraPromptFiles,
      extraPromptDir = cfg.agent.extraPromptDir,
      primerEnabled = cfg.agent.primerEnabled,
      workspaceRoot = cfg.workspace.root,
      harborUrl = (if cfg.agent.backend == "harbor": cfg.agent.harborUrl else: ""),
      harborToken = cfg.agent.harborToken,
      harborAgent = cfg.agent.harborAgent,
      harborModel = cfg.agent.model),
  )
  result.controlRegistry = newEditorControlRegistry(browserBootstrap)
  result.agentRegistry.controlRegistry = result.controlRegistry
  info "review server constructed", agentBackend = $backend,
    customCmd = cfg.agent.command, model = resolvedModel,
    extraArgs = resolvedExtraArgs,
    assistantPromptPath = resolvedAssistantPath,
    extraPromptFiles = cfg.agent.extraPromptFiles,
    extraPromptDir = cfg.agent.extraPromptDir,
    primerEnabled = cfg.agent.primerEnabled

proc registerHandler*(srv: ReviewServer; route: string; handler: HandlerProc) =
  ## Mount ``handler`` at the *exact* path ``route``.  REV-M7 will use
  ## this to attach ``GET /api/design-review/list-history`` etc.  We
  ## deliberately match on exact paths — query strings are stripped
  ## before lookup so ``/health?ts=...`` still resolves.
  srv.handlers[route] = handler

# ----- Built-in handlers ---------------------------------------------------

proc reply(req: Request; code: HttpCode;
            body: string; contentType = "application/json") {.async, gcsafe.} =
  ## Wrapper around ``respond`` that sets ``Content-Type`` uniformly so
  ## the gallery UI's fetch calls don't have to sniff the bytes, and
  ## ``Vary: Origin`` (with an allowed origin's CORS headers) on every
  ## reply. (Named apart from ``asynchttpserver.respond``, which a
  ## three-argument call would otherwise resolve to.)
  let headers = req.withCors([
    ("Content-Type", contentType),
    ("Cache-Control", "no-store"),
  ])
  await req.respond(code, body, headers)

proc healthHandler(srv: ReviewServer; req: Request) {.async, gcsafe.} =
  let rep = collectHealth(srv.cfg, srv.migDir)
  let body = renderJson(rep)
  let code = if allGreen(rep): Http200 else: Http503
  await reply(req, code, body)

proc notImplementedHandler(req: Request) {.async, gcsafe.} =
  let path = req.url.path
  let body = $(%* {
    "error": "not_implemented",
    "path": path,
    "hint": "REV-M7/REV-M8 will populate the /api/design-review/* routes",
  })
  await reply(req, Http501, body)

proc notFoundHandler(req: Request) {.async, gcsafe.} =
  let body = $(%* {
    "error": "not_found",
    "path": req.url.path,
  })
  await reply(req, Http404, body)

# ----- Request dispatch ----------------------------------------------------

proc stripQuery(path: string): string =
  let q = path.find('?')
  if q < 0: path else: path[0 ..< q]

proc headerValues(req: Request; name: string): seq[string] =
  if req.headers.isNil or not req.headers.hasKey(name): return @[]
  seq[string](req.headers.getOrDefault(name))

proc hostAllowed(srv: ReviewServer; req: Request): bool =
  ## Exactly one `Host`, naming the daemon (letter case aside).
  let hosts = headerValues(req, "Host")
  hosts.len == 1 and hosts[0].toLowerAscii in srv.ownHosts

proc tokenAdmitted(srv: ReviewServer; req: Request; path: string): bool =
  ## The launch token, exactly once; or, on `/api/editor/rpc` only, an
  ## agent control credential calling an agent method.
  if reviewTokenMatches(headerValues(req, ReviewTokenHeader), srv.launchToken):
    return true
  if path == ControlRoute and req.reqMethod == HttpPost and
     headerValues(req, ReviewTokenHeader).len == 0:
    let credentials = headerValues(req, "X-IsoNim-Control")
    return credentials.len == 1 and
      srv.controlRegistry.agentRpcAdmitted(req.body, credentials[0])
  false

proc dispatch(srv: ReviewServer; req: Request) {.async, gcsafe.} =
  let path = stripQuery(req.url.path)
  let startedAt = epochTime()
  info "http request", topics = "http",
    httpMethod = $req.reqMethod, path = path
  # The guards below run before any route, in this order
  # (`spec/isonim-editor.md` § Network access, SEC-972): `Host`, `Origin`,
  # an allowed origin's preflight, `/health`, the launch token.
  #
  # `Host` first: a request that names this port under another host name
  # is not for this daemon, whatever the path.
  if not hostAllowed(srv, req):
    await reply(req, Http421, $(%* {"error": "misdirected_request"}))
    info "http response", topics = "http", path = path, status = 421,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  # Cross-origin access (`cors.nim`): a request carrying an `Origin` that is
  # not exactly one allowed origin reaches no route, the preflight and
  # `/health` included, and its reply carries no CORS header.
  if originRefused(req):
    await reply(req, Http403, $(%* {"error": "origin_not_allowed"}))
    info "http response", topics = "http", path = path, status = 403,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  # CORS preflight from an allowed origin: answered without the launch
  # token (a browser sends none on a preflight); it returns nothing but
  # the CORS headers.
  let preflight = req.reqMethod == HttpOptions and
     (path.startsWith("/api/design-review/") or
      path.startsWith("/api/agent/") or
      path.startsWith("/api/campaign/") or path.startsWith("/api/editor/"))
  if preflight and grantedOrigin(req).len > 0:
    await respondCorsPreflight(req)
    info "http response", topics = "http", path = path, status = 204,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  if path == "/health":
    await healthHandler(srv, req)
    info "http response", topics = "http", path = path, status = 200,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  # The launch token, on every other request, to any path, so a route added
  # later is covered too. The one exception: an agent's control credential
  # on `/api/editor/rpc` for an agent method (`agentRpcAdmitted`).
  if not tokenAdmitted(srv, req, path):
    await reply(req, Http401, $(%* {"error": "token_required"}))
    info "http response", topics = "http", path = path, status = 401,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  if preflight:
    await respondCorsPreflight(req)
    info "http response", topics = "http", path = path, status = 204,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  if srv.handlers.hasKey(path):
    await srv.handlers[path](req)
    info "http response", topics = "http", path = path,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  if path.startsWith("/api/design-review/"):
    await notImplementedHandler(req)
    info "http response", topics = "http", path = path, status = 501,
      durationMs = int((epochTime() - startedAt) * 1000)
    return
  await notFoundHandler(req)
  info "http response", topics = "http", path = path, status = 404,
    durationMs = int((epochTime() - startedAt) * 1000)

# ----- Run loop ------------------------------------------------------------

proc acceptLoop(srv: ReviewServer;
                cb: proc (req: Request): Future[void] {.closure, gcsafe.})
                {.async.} =
  ## Re-implementation of ``AsyncHttpServer.serve`` minus the ``listen``
  ## call (we listen explicitly in ``runReviewServer`` so we can resolve
  ## the OS-assigned port for the test-fixture READY handshake before
  ## any client can connect).  Uses the public ``acceptRequest`` helper
  ## so we don't depend on private ``processClient`` symbols.
  while not srv.stopRequested:
    try:
      if srv.server.shouldAcceptRequest():
        await srv.server.acceptRequest(cb)
      else:
        poll()
    except OSError:
      # Closing the listener wakes its pending accept during the final HTTP
      # worker drain. Only the owned shutdown path treats that wakeup as EOF.
      if srv.stopRequested: return
      raise

proc isLoopbackAddress(address: string): bool =
  ## An IP address in `127.0.0.0/8` or `::1`.
  try:
    let ip = parseIpAddress(address.split('%')[0])
    case ip.family
    of IpAddressFamily.IPv4: ip.address_v4[0] == 127
    of IpAddressFamily.IPv6: ip == parseIpAddress("::1")
  except ValueError:
    false

proc loopbackListenAddress*(bindAddr: string): string =
  ## The address to listen on for `bindAddr`: a loopback IP address is its
  ## own, `localhost` is `127.0.0.1`. Raises `ValueError` for any other.
  if bindAddr.toLowerAscii == "localhost": return "127.0.0.1"
  if not isLoopbackAddress(bindAddr):
    raise newException(ValueError, "--bind " & bindAddr &
      " is not a loopback address; the daemon listens on loopback only")
  bindAddr

proc runReviewServer*(srv: ReviewServer) =
  ## Start the server and block until SIGTERM / SIGINT.  This is the
  ## entrypoint invoked from the ``serve`` subcommand.
  ##
  ## Bind / listen happens *before* the ``listening on ...`` line is
  ## emitted so the line is only printed once the socket is genuinely
  ## reachable.  Immediately after a successful ``listen`` we also
  ## print a ``READY <port>`` line to stderr — this is the
  ## test-fixture handshake (see
  ## ``tests/helpers/campaign_routes_fixture.nim`` etc.) and replaces
  ## the previous TOCTOU port-pick + curl-poll pattern.  Production
  ## callers never parse the READY line; it is informational and
  ## always emitted (the cost is one ``writeLine`` per process boot).
  installSignalHandlers()
  loadAllowedOrigins()

  # Loopback only, checked before binding and again after (SEC-972); the
  # token file's directory is checked before binding too.
  let address = loopbackListenAddress(srv.bindAddr)
  let explicitTokenFile =
    if srv.tokenFile.len > 0: srv.tokenFile else: getEnv(ReviewTokenFileEnv)
  if explicitTokenFile.len > 0: checkReviewTokenDir(explicitTokenFile)
  else: requirePrivateDir(reviewRuntimeDir())

  # Bind & listen up-front so we can resolve the actual port the OS
  # assigned (when the operator passes ``ISONIM_REVIEW_PORT=0``,
  # ``srv.port`` is 0 here and ``getPort`` returns the chosen port).
  let v6 = ':' in address
  srv.server.listen(Port(srv.port), address,
    if v6: Domain.AF_INET6 else: Domain.AF_INET)
  privateAccess(AsyncHttpServer)
  let bound = getLocalAddr(srv.server.socket)[0]
  if not isLoopbackAddress(bound):
    srv.server.close()
    raise newException(ValueError, "the daemon is bound to " & bound &
      ", not a loopback address")
  srv.port = int(srv.server.getPort())
  let hostPart = if v6: "[" & address & "]" else: address
  srv.ownHosts = @[hostPart.toLowerAscii & ":" & $srv.port, "localhost:" & $srv.port]
  srv.controlRegistry.endpoint = "http://" & hostPart & ":" & $srv.port

  # The launch token: minted now, written to the token file before READY.
  srv.launchToken = mintReviewToken()
  try:
    publishReviewToken(reviewTokenFileFor(explicitTokenFile, srv.port), srv.launchToken)
  except ReviewTokenError as e:
    srv.server.close()
    raise e
  defer: removeReviewToken()
  # The router's own route list, for the route-guard test; names only.
  var routes: seq[string]
  for route in srv.handlers.keys: routes.add route
  stderr.writeLine("ROUTES " & routes.join(" "))

  # READY handshake for test fixtures — must be the first stderr line
  # of the form ``READY <port>``.  Goes to stderr so it doesn't
  # collide with the editor's stdout JSON protocols.
  stderr.writeLine("READY " & $srv.port)
  stderr.flushFile()

  if srv.onLifecycle != nil:
    srv.onLifecycle("isonim-review serve: listening on http://" &
      srv.bindAddr & ":" & $srv.port)
  else:
    stderr.writeLine("isonim-review serve: listening on http://" &
      srv.bindAddr & ":" & $srv.port)

  proc cb(req: Request) {.async, gcsafe.} =
    try:
      await dispatch(srv, req)
    except CatchableError as e:
      stderr.writeLine("isonim-review serve: handler error on " &
        req.url.path & ": " & e.msg)
      try:
        await reply(req, Http500, $(%* {"error": e.msg}))
      except CatchableError:
        discard

  asyncCheck acceptLoop(srv, cb)

  # Poll the global stop flag on the same async loop the server runs
  # on.  We don't block on accept() so SIGTERM gets serviced within
  # one poll quantum.
  while not srv.stopRequested:
    if GlobalStopFlag.load():
      srv.stopRequested = true
      break
    try:
      poll(50)
    except ValueError:
      # ``poll`` raises when the dispatcher has no work; sleep briefly
      # so we don't busy-loop while the server is between requests.
      sleep(50)
  srv.server.close()
  if srv.onLifecycle != nil:
    srv.onLifecycle("isonim-review serve: exiting cleanly")
  else:
    stderr.writeLine("isonim-review serve: exiting cleanly")

proc mountDesignReviewRoutes*(srv: ReviewServer) =
  ## Wire the REV-M7 ``/api/design-review/*`` handlers against ``srv``.
  ## Opens a long-lived ``ReviewDb`` connection and a ``CaptureStore``
  ## handle scoped to the configured store path; both live for the
  ## process lifetime — the daemon is the only user.
  let db = openReviewDb(env = true)
  # CMP-M5 — let the agent registry's primer query
  # ``design_review.list_campaigns`` so chat sessions land with an
  # up-to-date "Active campaigns" block.  Setter is a no-op when the
  # daemon is started with ``--agent-routes-only`` (no DB available).
  srv.agentRegistry.attachDb(db)
  let store =
    if srv.cfg.store.path.len > 0:
      try: newCaptureStore(srv.cfg.store.path)
      except CaptureStoreError:
        nil
    else:
      nil
  srv.registerHandler("/api/design-review/list-history",
                      makeListHistory(db))
  srv.registerHandler("/api/design-review/fetch-run",
                      makeFetchRun(db))
  srv.registerHandler("/api/design-review/get-capture-png",
                      makeGetCapturePng(db, store))
  srv.registerHandler("/api/design-review/brief-has-history",
                      makeBriefHasHistory(db))
  # REV-M8 — layout persistence.
  srv.registerHandler("/api/design-review/save-layout",
                      makeSaveLayout(db))
  srv.registerHandler("/api/design-review/promote-layout",
                      makePromoteLayout(db))
  srv.registerHandler("/api/design-review/list-layouts",
                      makeListLayouts(db))

  # TBAR-M5 — brief save-back to disk.  The handler owns its own
  # in-process ``BriefIndex`` (lazy-loaded from the workspace root)
  # because the design-review database doesn't carry the brief body
  # — only the parsed briefId is referenced from runs/captures.  The
  # handler writes the markdown verbatim and re-parses just that one
  # brief on success; it never makes a git commit.
  let briefStore = newDaemonBriefStore(srv.cfg.workspace.root)
  srv.registerHandler("/api/design-review/save-brief",
                      makeSaveBrief(briefStore, srv.cfg.workspace.root))
  # Test-only diagnostic — gated inside the handler by an env var so
  # registering the route in production is a no-op.  Lets the
  # save-brief tests observe ``byPreview`` refreshes.
  srv.registerHandler("/api/design-review/_test/brief-index",
                      makeBriefIndexDiag(briefStore))

  # CMP-M2 — campaign storage + start/tick/stop handlers.  Re-uses the
  # ``ReviewDb`` connection (the campaign routines live in the same
  # schema) and binds to the daemon's :type:`AgentRegistry` so a
  # ``campaign start`` opens an ACP session against the same backend
  # that powers ``/api/agent/*``.
  let promptPath =
    if srv.cfg.workspace.root.len > 0:
      srv.cfg.workspace.root / "isonim" / OrchestratorPromptRelPath
    else:
      getCurrentDir() / OrchestratorPromptRelPath
  let resolvedPromptPath =
    if fileExists(promptPath): promptPath
    else: getCurrentDir() / OrchestratorPromptRelPath
  srv.campaignRegistry = newCampaignRegistry(srv.agentRegistry, db,
                                             resolvedPromptPath,
                                             idleTimeoutMs = srv.cfg.agent.campaignIdleTimeoutMs,
                                             hardDeadlineMs = srv.cfg.agent.campaignHardDeadlineMs)
  srv.registerHandler(CampaignStartRoute,
                      makeStartHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignTickRoute,
                      makeTickHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignStopRoute,
                      makeStopHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignListRoute,
                      makeListHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignFetchRoute,
                      makeFetchHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignEventsRoute,
                      makeEventsHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignInjectRoute,
                      makeInjectHandler(srv.campaignRegistry))
  srv.registerHandler(CampaignRefreshDocRoute,
                      makeRefreshDocHandler(srv.campaignRegistry))
  info "campaign routes mounted", topics = "daemon",
    promptPath = resolvedPromptPath

proc mountAgentRoutes*(srv: ReviewServer) =
  srv.registerHandler(ControlRoute, makeControlHandler(srv.controlRegistry))
  ## Phase B — wire the ``/api/agent/*`` endpoints against ``srv``.  Each
  ## handler bridges an HTTP call to the cached :type:`AgentRegistry`,
  ## which holds the live ACP transports.
  srv.registerHandler(AgentSessionsRoute,
                      makeSessionsHandler(srv.agentRegistry))
  srv.registerHandler(AgentPromptsRoute,
                      makePromptsHandler(srv.agentRegistry))
  srv.registerHandler(AgentCancelRoute,
                      makeCancelHandler(srv.agentRegistry))
  srv.registerHandler(AgentCloseRoute,
                      makeCloseHandler(srv.agentRegistry))
  info "agent routes mounted", topics = "daemon",
    sessions = AgentSessionsRoute, prompts = AgentPromptsRoute,
    cancel = AgentCancelRoute

proc cmdServe*(cfg: ReviewConfig; migDir: string = "";
               agentRoutesOnly = false; tokenFile = ""): int =
  ## CLI entrypoint.  Returns 0 on a clean shutdown.
  ##
  ## ``agentRoutesOnly`` skips ``mountDesignReviewRoutes`` (which opens
  ## a Postgres connection) so Phase B agent-route tests can spin up
  ## the daemon without a PG cluster.  Production callers always
  ## leave it ``false`` — the editor needs design-review APIs too.
  installSignalHandlers()
  let browserBootstrap = getEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP")
  # The owned Harbor and every provider inherit ordinary credentials, never the
  # browser registration authority retained only in the control registry.
  delEnv("ISONIM_EDITOR_BROWSER_BOOTSTRAP")
  var cfg = cfg
  normalizeExplicitHarbor(cfg)
  let preparation = newHarborPreparation(cfg)
  defer: preparation.stop()
  let srv = newReviewServer(cfg, migDir, browserBootstrap)
  srv.tokenFile = tokenFile
  # Loopback only, before anything is mounted or started.
  try: discard loopbackListenAddress(srv.bindAddr)
  except ValueError as e:
    stderr.writeLine("isonim-review serve: " & e.msg)
    return 2
  if preparation != nil:
    srv.agentRegistry.prepareBackend = proc(): Future[void] {.async, gcsafe.} =
      let url = await preparation.ensureReady()
      if GlobalStopFlag.load():
        raise newException(AgentBackendUnavailableError, "Editor is closing")
      if url.len > 0:
        srv.agentRegistry.harborUrl = url
        srv.cfg.agent.backend = "harbor"
        srv.cfg.agent.harborUrl = url
  defer: srv.agentRegistry.shutdownAll()
  if not agentRoutesOnly:
    try:
      mountDesignReviewRoutes(srv)
    except CatchableError as e:
      error "route mount failed", reason = e.msg
      stderr.writeLine("isonim-review serve: route mount failed: " & e.msg)
      return 2
  else:
    warn "design-review routes skipped (agentRoutesOnly=true)"
  mountAgentRoutes(srv)
  info "daemon starting", bindAddr = srv.bindAddr, port = srv.port,
    agentRoutesOnly = agentRoutesOnly
  try:
    runReviewServer(srv)
    info "daemon stopped"
    return 0
  except OSError as e:
    error "daemon bind failed", reason = e.msg
    stderr.writeLine("isonim-review serve: bind/listen failed: " & e.msg)
    return 2
  except ReviewTokenError as e:
    error "daemon token file refused", reason = e.msg
    stderr.writeLine("isonim-review serve: " & e.msg)
    return 2
  except ValueError as e:
    error "daemon bind refused", reason = e.msg
    stderr.writeLine("isonim-review serve: " & e.msg)
    return 2

proc cmdHarborPreparation*(repo, directory: string): int =
  ## Internal owned subprocess entry; browser registration authority is removed
  ## before any producer or provider starts.
  installSignalHandlers()
  runHarborPreparationChild(repo, directory, proc(): bool = GlobalStopFlag.load())
