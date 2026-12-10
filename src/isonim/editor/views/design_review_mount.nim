import isonim/core/owner
## REV-M8 — production mount glue for the design-review gallery.
##
## REV-M7 shipped the components (``preview_chrome.mountHistoryButton``,
## ``gallery_overlay.mountGalleryOverlay``) and their ViewModels.
## REV-M8 wires them into the real editor shell.  The mount logic lives
## in its own module (rather than as more state on ``EditorVM``) so the
## main view-model file stays unchanged for callers who don't care
## about review state.
##
## What lives here:
##
##   * Per-``EditorVM`` cache of ``HistoryButtonVM`` + ``GalleryVM`` +
##     ``briefHasHistory`` signal, keyed by VM ref identity.
##   * ``ensureDesignReviewState`` — lazy constructor.  Called by the
##     chrome-bar and editor-shell mounts.
##   * ``pollBriefHasHistory`` — polls
##     ``$ISONIM_REVIEW_API/api/design-review/brief-has-history?briefId=...``
##     for the active preview, again whenever it changes.  Records
##     ``false`` when the daemon URL could not be resolved (the 🕘
##     button stays hidden).
##   * ``mountHistoryButtonForEditor`` — wraps
##     ``preview_chrome.mountHistoryButton`` and routes the activate
##     handler to the gallery-host show/hide signal.
##   * ``mountGalleryHostForEditor`` — creates a positioned overlay
##     host below the preview pane and conditionally instantiates
##     the gallery overlay on first open.

import std/[options, strutils, tables]

import isonim/core/[signals, computation]
import isonim/services/[async_value, streams]
import isonim/dsl/ui
import isonim/editor/views/icons  # historySvg

import isonim/editor/types
import isonim/editor/viewmodels
import isonim/editor/design_review/brief_format
import isonim/editor/design_review/brief_index
import isonim/editor/design_review/brief_index_static
import isonim/editor/design_review/daemon_discovery
import isonim/editor/design_review/editor_http_client
import isonim/editor/views/preview_chrome
import isonim/editor/views/gallery_overlay
import isonim/editor/views/choice_row  # bindChoiceKeyboard

type
  GalleryHostState* = enum
    ghsClosed, ghsOpen

  DesignReviewState* = ref object
    historyVm*: HistoryButtonVM
    galleryVm*: GalleryVM
    briefId*: Signal[string]
    briefHasHistory*: Signal[bool]
    galleryHostState*: Signal[GalleryHostState]
    httpClient*: EditorHttpClient
    discovery*: DaemonDiscovery
    index*: BriefIndex
      ## Immutable baked catalog parsed once for this editor, rather than
      ## reparsing/copying all brief bodies during every story selection.
    # CHRM-M7 — narrow-viewport breakpoint signal.  Driven by a JS
    # ``window.innerWidth`` probe + resize listener installed by
    # ``mountGalleryHostForEditor``. ``true`` when the viewport width
    # is ≤768 px (the threshold the editor's CSS uses to collapse the
    # centre column to sidebar-only). Drives the gallery host's
    # mount-mode swap from "inline overlay in the centre column" to
    # "fixed full-viewport drawer" so the gallery stays reachable on
    # touch / phone widths.
    narrow*: Signal[bool]

type
  DesignReviewEntry = object
    vm: EditorVM
    state: DesignReviewState
    holders: int
      ## Owners that called ``ensureDesignReviewState`` for ``vm`` and are
      ## not yet disposed.
    dispose: proc()
      ## Disposes the root that owns the state's effects.

var states {.threadvar.}: seq[DesignReviewEntry]
  ## One entry per mounted editor. An entry keeps its editor's whole
  ## ViewModel reachable, so it is dropped when its last holder is disposed.

proc previewIdFor*(story: StoryRef; backend: PreviewBackend): string =
  ## Project ``StoryRef`` + backend onto the canonical preview-id form.
  if story.name.len == 0:
    return ""
  result = canonicalPreviewId(story, backend)

proc resolveBriefId*(story: StoryRef; backend: PreviewBackend;
    index: BriefIndex = nil): string =
  ## Resolve the canonical briefId for the gallery / history-button
  ## flow against the active (story, backend) pair.
  ##
  ## Earlier revisions hand-rolled a briefId from
  ## ``story.group + "/" + story.name``, which produced values like
  ## ``"task-app-/-pages/inbox"`` for a story whose actual briefId
  ## (declared in the brief's YAML frontmatter and used as the FK in
  ## ``design_review.runs``) is ``"render.task-app"``.  The result was a
  ## history button that mounted, hit the daemon, but always saw an
  ## empty array — the URL's briefId didn't match anything in the DB.
  ##
  ## TBAR-M1 fixes that by routing the lookup through the same
  ## ``BriefIndex.byPreview`` map the brief-tab uses
  ## (``availableBriefsFor``).  The brief baked into the JS bundle by
  ## ``brief_index_static.builtInBriefIndex`` knows the real briefId
  ## from each brief's YAML frontmatter.
  ##
  ## When more than one brief covers ``(story, backend)``, prefer
  ## briefs of kind ``bkRender`` (the gallery is a visual-review
  ## artefact, and only render briefs trigger captures via the
  ## ``isonim-review capture`` CLI).  Fall back to the first listed
  ## briefId otherwise.
  if story.name.len == 0: return ""
  let idx = if index != nil: index else: builtInBriefIndex()
  if idx == nil or idx.empty():
    return ""
  let previewId = canonicalPreviewId(story, backend)
  if previewId notin idx.byPreview:
    return ""
  let candidates = idx.byPreview[previewId]
  # First pass: prefer a render-kind brief.
  for id in candidates:
    if id in idx.byBriefId:
      if idx.byBriefId[id].kind == bkRender:
        return id
  # Fallback: first brief that resolves.
  for id in candidates:
    if id in idx.byBriefId:
      return id
  ""

proc releaseDesignReviewState(st: DesignReviewState) =
  for i in 0 ..< states.len:
    if states[i].state == st:
      dec states[i].holders
      if states[i].holders <= 0:
        let dispose = states[i].dispose
        states.delete(i)
        dispose()
      return

proc holdDesignReviewState(st: DesignReviewState) =
  ## The current owner holds ``st`` until it is disposed (or re-runs).
  ## Without an owner the hold is never released, as nothing would.
  if getOwner() != nil:
    onCleanup proc() = releaseDesignReviewState(st)

proc ensureDesignReviewState*(vm: EditorVM): DesignReviewState =
  ## The review state shared by every mount of ``vm``'s editor (chrome-bar
  ## and sidebar history buttons, gallery host, Spec pane). Each call holds
  ## it for the current owner; when the last holder is disposed the state's
  ## effects are disposed and the entry is dropped, so a disposed editor is
  ## not kept alive by this cache.
  for e in states.mitems:
    if e.vm == vm:
      inc e.holders
      holdDesignReviewState(e.state)
      return e.state
  let discovery = discoverDaemonBaseUrl()
  let client =
    if discovery.baseUrl.len > 0:
      newEditorHttpClient(discovery.baseUrl)
    else:
      nil
  let historyVm = createHistoryButtonVM()
  let briefIdSig = createSignal("")
  let hasHistorySig = createSignal(false)
  let galleryVm = createGalleryVM("")
  let st = DesignReviewState(
    historyVm: historyVm,
    galleryVm: galleryVm,
    briefId: briefIdSig,
    briefHasHistory: hasHistorySig,
    galleryHostState: createSignal(ghsClosed),
    httpClient: client,
    discovery: discovery,
    index: builtInBriefIndex(),
    # CHRM-M7 — initialise the narrow signal optimistically to false;
    # ``mountGalleryHostForEditor`` installs the JS resize probe that
    # flips it reactively based on ``window.innerWidth``.
    narrow: createSignal(false))
  # The effects belong to the state, not to whichever mount created it:
  # they live in their own root until the last holder releases the state.
  var disposeEffects: proc()
  let capturedVm = vm
  let capturedState = st
  createDetachedRoot proc(dispose: proc()) =
    disposeEffects = dispose
    # Drive ``briefId`` reactively off the EditorVM's selected story + platform.
    createRenderEffect proc() =
      let story = capturedVm.selectedStory.val
      let backend = capturedVm.platform.val
      let bid = resolveBriefId(story, backend, capturedState.index)
      capturedState.briefId.val = bid
      capturedState.galleryVm.briefId.val = bid
      discard previewIdFor(story, backend)
    # Mirror briefHasHistory onto the history-button VM.
    createRenderEffect proc() =
      capturedState.historyVm.briefHasHistory.val =
        capturedState.briefHasHistory.val
    # User-requested follow-up — project the editor's active preview
    # (the (story, backend) the user is navigated to) onto the gallery
    # VM so the grid filters to that specific preview when the history
    # button is clicked.  Driven reactively so navigating to a
    # different story / backend WHILE the gallery is open re-filters in
    # place.  When the gallery is closed the filter still tracks the
    # active preview so the next open is already aligned.
    createRenderEffect proc() =
      let story = capturedVm.selectedStory.val
      let backend = capturedVm.platform.val
      capturedState.galleryVm.currentPreviewId.val =
        previewIdFor(story, backend)
    # User-requested follow-up — drop the detail-panel selection when
    # the gallery host closes so re-opening doesn't surface a stale
    # detail view for a capture the user is no longer thinking about.
    createRenderEffect proc() =
      if capturedState.galleryHostState.val == ghsClosed:
        capturedState.galleryVm.selectedDetailCaptureId.val = ""
  states.add(DesignReviewEntry(vm: vm, state: st, holders: 1,
                               dispose: disposeEffects))
  holdDesignReviewState(st)
  st

# ---------------------------------------------------------------------------
# Minimal helpers for extracting fields out of the daemon's JSON
# responses without pulling ``std/json`` into the JS bundle.  The
# shapes are well-defined (REV-M3's SQL routines) and small enough
# that a hand-rolled scan is plenty.  Failure paths return the empty
# string / 0; callers treat that as "skip this row".
# ---------------------------------------------------------------------------

proc jsonStringField(json: string; key: string; startAt = 0): string =
  ## Return the string value of ``"<key>": "..."``; "" if missing.
  let needle = "\"" & key & "\""
  let kIdx = json.find(needle, startAt)
  if kIdx < 0: return ""
  let colon = json.find(':', kIdx + needle.len)
  if colon < 0: return ""
  var i = colon + 1
  while i < json.len and json[i] in {' ', '\t', '\n', '\r'}: inc i
  if i >= json.len or json[i] != '"': return ""
  inc i
  var s = newStringOfCap(40)
  while i < json.len and json[i] != '"':
    if json[i] == '\\' and i + 1 < json.len:
      inc i
    s.add(json[i])
    inc i
  s

proc jsonIntField(json: string; key: string; startAt = 0): int =
  let needle = "\"" & key & "\""
  let kIdx = json.find(needle, startAt)
  if kIdx < 0: return 0
  let colon = json.find(':', kIdx + needle.len)
  if colon < 0: return 0
  var i = colon + 1
  while i < json.len and json[i] in {' ', '\t', '\n', '\r'}: inc i
  var s = ""
  while i < json.len and json[i] in {'0'..'9', '-'}:
    s.add(json[i])
    inc i
  if s.len == 0: return 0
  try: parseInt(s) except ValueError: 0

iterator jsonRunIdsFromListHistory(body: string): string =
  ## Yields each ``run_id`` from a ``list-history`` array response.
  ## The response shape is ``[{"run_id":"<uuid>", ...}, ...]`` —
  ## walking key-by-key is sufficient (the run_id is the FIRST key in
  ## each row per REV-M3's jsonb_build_object order).
  var i = 0
  var done = false
  while i < body.len and not done:
    let k = body.find("\"run_id\"", i)
    if k < 0:
      done = true
    else:
      let id = jsonStringField(body, "run_id", i)
      if id.len == 0:
        done = true
      else:
        yield id
        i = k + 10  # past "\"run_id\""

iterator jsonCaptureBlobsFromRun(runBody: string): string =
  ## Walks the ``captures`` array inside a ``fetch-run`` body.  Each
  ## yielded string is the JSON for a single capture object — we keep
  ## it as a slice so callers can pull individual fields via
  ## ``jsonStringField`` / ``jsonIntField`` without a real parser.
  let capsKey = "\"captures\""
  let kIdx = runBody.find(capsKey)
  let bracket = if kIdx >= 0: runBody.find('[', kIdx) else: -1
  if kIdx >= 0 and bracket >= 0:
    var i = bracket + 1
    var depth = 0
    var start = -1
    var done = false
    while i < runBody.len and not done:
      let ch = runBody[i]
      if depth == 0 and ch == ']':
        done = true
      else:
        if ch == '{':
          if depth == 0: start = i
          inc depth
        elif ch == '}':
          dec depth
          if depth == 0 and start >= 0:
            yield runBody[start .. i]
            start = -1
        inc i

# ---------------------------------------------------------------------------
# User-requested follow-up — parse ``parsed_scores.previews[<previewId>]``
# out of the run body so per-tile real scores + defects surface in the
# gallery.  The format the daemon emits is documented in
# ``reviewer_output.nim`` and inspected via the README brief:
#
#   "parsed_scores": {
#     "previews": {
#       "<previewId>": {
#         "scores": { "<dimension>": <float>, ... },
#         "status": "ok" | "warn" | "fail",
#         "defects": [ { "id": "...", "summary": "...",
#                        "evidence": "...", "severity": "..." }, ... ]
#       },
#       ...
#     },
#     "overall": { "score": <float>, "status": "..." }
#   }
#
# We hand-roll the parse against the same constraints as the rest of
# this file — std/json is avoided so the JS bundle stays compact AND
# the JS resource VM hooks aren't always wired.
# ---------------------------------------------------------------------------

proc findBalancedObject(s: string; startAt: int): tuple[lo, hi: int] =
  ## Find the next ``{`` at or after ``startAt`` and return ``(lo, hi)``
  ## where ``lo`` is the opening brace index and ``hi`` is the matching
  ## closing brace index. Returns ``(-1, -1)`` when no balanced object
  ## is present. Tolerates string contents (escaped quotes, etc.).
  result = (-1, -1)
  var i = startAt
  while i < s.len and s[i] != '{': inc i
  if i >= s.len: return
  let lo = i
  var depth = 0
  var inStr = false
  while i < s.len:
    let ch = s[i]
    if inStr:
      if ch == '\\' and i + 1 < s.len:
        inc i, 2
        continue
      if ch == '"': inStr = false
    else:
      if ch == '"': inStr = true
      elif ch == '{': inc depth
      elif ch == '}':
        dec depth
        if depth == 0:
          return (lo, i)
    inc i

proc findBalancedArray(s: string; startAt: int): tuple[lo, hi: int] =
  ## Same as ``findBalancedObject`` but for ``[ ... ]``.  Used to slice
  ## the ``defects`` array out of a preview entry.
  result = (-1, -1)
  var i = startAt
  while i < s.len and s[i] != '[': inc i
  if i >= s.len: return
  let lo = i
  var depth = 0
  var inStr = false
  while i < s.len:
    let ch = s[i]
    if inStr:
      if ch == '\\' and i + 1 < s.len:
        inc i, 2
        continue
      if ch == '"': inStr = false
    else:
      if ch == '"': inStr = true
      elif ch == '[': inc depth
      elif ch == ']':
        dec depth
        if depth == 0:
          return (lo, i)
    inc i

proc parsedScoresBlob(runBody: string): string =
  ## Return the JSON substring for the first report's ``parsed_scores``
  ## object.  Empty string when the run carries no reports (the
  ## common case before the reviewer agent has landed).
  let key = "\"parsed_scores\""
  let k = runBody.find(key)
  if k < 0: return ""
  let colon = runBody.find(':', k + key.len)
  if colon < 0: return ""
  let (lo, hi) = findBalancedObject(runBody, colon + 1)
  if lo < 0: return ""
  runBody[lo .. hi]

proc previewEntryBlob(parsedScores: string; previewId: string): string =
  ## Locate the ``parsed_scores.previews[<previewId>]`` object and
  ## return its JSON substring.  Returns empty string when the
  ## previewId isn't present.
  ##
  ## We anchor the search inside the ``"previews": { ... }`` block so
  ## a defect-id that happens to share its key with a previewId can't
  ## confuse the match.
  if parsedScores.len == 0 or previewId.len == 0: return ""
  let previewsKey = "\"previews\""
  let pk = parsedScores.find(previewsKey)
  if pk < 0: return ""
  let pColon = parsedScores.find(':', pk + previewsKey.len)
  if pColon < 0: return ""
  let (pLo, pHi) = findBalancedObject(parsedScores, pColon + 1)
  if pLo < 0: return ""
  let previewsObj = parsedScores[pLo .. pHi]
  # Find the ``"<previewId>":`` key inside the previews object. The
  # key may appear escaped (e.g. ``%2F`` for ``/`` in story segments
  # — already encoded by ``canonicalPreviewId`` before it's stored).
  # We search for the canonical form literally.
  let keyNeedle = "\"" & previewId & "\""
  let kIdx = previewsObj.find(keyNeedle)
  if kIdx < 0: return ""
  let kColon = previewsObj.find(':', kIdx + keyNeedle.len)
  if kColon < 0: return ""
  let (eLo, eHi) = findBalancedObject(previewsObj, kColon + 1)
  if eLo < 0: return ""
  previewsObj[eLo .. eHi]

proc jsonFloatField(json: string; key: string; startAt = 0): float =
  ## Parse a JSON ``"<key>": <number>`` field as a float; 0 on miss.
  let needle = "\"" & key & "\""
  let kIdx = json.find(needle, startAt)
  if kIdx < 0: return 0
  let colon = json.find(':', kIdx + needle.len)
  if colon < 0: return 0
  var i = colon + 1
  while i < json.len and json[i] in {' ', '\t', '\n', '\r'}: inc i
  var s = ""
  while i < json.len and json[i] in {'0'..'9', '-', '.', 'e', 'E', '+'}:
    s.add(json[i])
    inc i
  if s.len == 0: return 0
  try: parseFloat(s) except ValueError: 0.0

proc scoreDimensionsFromPreview(previewBlob: string): seq[GalleryScoreDimension] =
  ## Walk ``previewBlob.scores`` and return one
  ## ``GalleryScoreDimension`` per ``"<name>": <float>`` pair.  Tolerant
  ## of missing ``scores`` (returns empty seq).
  result = @[]
  let scoresKey = "\"scores\""
  let sk = previewBlob.find(scoresKey)
  if sk < 0: return
  let sColon = previewBlob.find(':', sk + scoresKey.len)
  if sColon < 0: return
  let (sLo, sHi) = findBalancedObject(previewBlob, sColon + 1)
  if sLo < 0: return
  let scoresObj = previewBlob[sLo .. sHi]
  # Walk key:value pairs inside the scores object. Each key is a
  # quoted string; the value is a JSON number.
  var i = 1  # skip opening brace
  while i < scoresObj.len:
    # Find next opening quote.
    while i < scoresObj.len and scoresObj[i] != '"': inc i
    if i >= scoresObj.len: break
    inc i
    var name = ""
    while i < scoresObj.len and scoresObj[i] != '"':
      if scoresObj[i] == '\\' and i + 1 < scoresObj.len: inc i
      name.add(scoresObj[i])
      inc i
    if i >= scoresObj.len: break
    inc i  # past closing quote
    # Skip colon + whitespace.
    while i < scoresObj.len and scoresObj[i] in {' ', '\t', '\n', '\r', ':'}:
      inc i
    var numStr = ""
    while i < scoresObj.len and scoresObj[i] in {'0'..'9', '-', '.', 'e', 'E', '+'}:
      numStr.add(scoresObj[i])
      inc i
    if name.len > 0 and numStr.len > 0:
      let f = (try: parseFloat(numStr) except ValueError: 0.0)
      result.add GalleryScoreDimension(name: name, score: f)

proc defectsFromPreview(previewBlob: string): seq[GalleryDefect] =
  ## Walk ``previewBlob.defects[]`` and return one ``GalleryDefect``
  ## per element. Each defect is an object with id / summary /
  ## evidence / severity string fields.  Tolerant of missing
  ## ``defects`` (returns empty seq).
  result = @[]
  let defectsKey = "\"defects\""
  let dk = previewBlob.find(defectsKey)
  if dk < 0: return
  let dColon = previewBlob.find(':', dk + defectsKey.len)
  if dColon < 0: return
  let (dLo, dHi) = findBalancedArray(previewBlob, dColon + 1)
  if dLo < 0: return
  let defectsArr = previewBlob[dLo .. dHi]
  # Walk the array and find every balanced object inside.
  var i = 1  # start at 1 inside the local slice (past opening ``[``)
  while i < defectsArr.len:
    while i < defectsArr.len and defectsArr[i] != '{': inc i
    if i >= defectsArr.len: break
    let (oLo, oHi) = findBalancedObject(defectsArr, i)
    if oLo < 0: break
    let obj = defectsArr[oLo .. oHi]
    result.add GalleryDefect(
      id: jsonStringField(obj, "id"),
      summary: jsonStringField(obj, "summary"),
      evidence: jsonStringField(obj, "evidence"),
      severity: jsonStringField(obj, "severity"))
    i = oHi + 1

proc agentReviewForPreview(runBody, previewId: string):
    tuple[score: Option[float]; status: string;
          breakdown: seq[GalleryScoreDimension];
          defects: seq[GalleryDefect]] =
  ## Project the reviewer-agent feedback for ``previewId`` out of the
  ## run body. Empty result when no parsed_scores entry exists for the
  ## preview — i.e. the run was captured but never reviewed, OR the
  ## review covered a different preview.
  result.score = none[float]()
  result.status = ""
  result.breakdown = @[]
  result.defects = @[]
  let parsedScores = parsedScoresBlob(runBody)
  if parsedScores.len == 0: return
  let entry = previewEntryBlob(parsedScores, previewId)
  if entry.len == 0: return
  result.breakdown = scoreDimensionsFromPreview(entry)
  result.defects = defectsFromPreview(entry)
  result.status = jsonStringField(entry, "status")
  # The "chrome" dimension is the canonical headline score for the
  # gallery (the preview-chrome review surface). Fall back to the
  # average of all dimensions when no "chrome" entry is present so
  # tiles without a per-axis chrome score still show something
  # meaningful instead of "score —".
  if result.breakdown.len > 0:
    var picked = false
    for d in result.breakdown:
      if d.name == "chrome":
        result.score = some(d.score)
        picked = true
        break
    if not picked:
      var sum = 0.0
      for d in result.breakdown:
        sum += d.score
      result.score = some(sum / float(result.breakdown.len))

proc galleryTilesFromRun(runBody: string; baseUrl: string = ""): seq[GalleryTile] =
  ## CHRM-M6 Wave A — ``baseUrl`` is the daemon-discovered base URL
  ## (e.g. ``http://127.0.0.1:8113``).  Prepending it keeps the
  ## ``<img src>`` tags pointing at the daemon when the editor is
  ## served from a different origin (the typical local-dev setup:
  ## editor on :8090, daemon on :8113).  An empty ``baseUrl`` falls
  ## back to the legacy relative path for backwards-compat with the
  ## existing native unit tests.
  result = @[]
  let runId = jsonStringField(runBody, "run_id")
  let status = jsonStringField(runBody, "status")
  for cap in jsonCaptureBlobsFromRun(runBody):
    let captureId = jsonStringField(cap, "capture_id")
    if captureId.len == 0: continue
    let previewId = jsonStringField(cap, "preview_id")
    let width = jsonIntField(cap, "width")
    let height = jsonIntField(cap, "height")
    let urlPath = "/api/design-review/get-capture-png?id=" & captureId
    let absUrl =
      if baseUrl.len > 0:
        # Defensive: trim trailing slash from baseUrl so we don't
        # double up the slash when joining with the leading-slash
        # path.  Matches ``editor_http_client.joinUrl``'s behaviour.
        if baseUrl[^1] == '/':
          baseUrl[0 ..< baseUrl.len - 1] & urlPath
        else:
          baseUrl & urlPath
      else:
        urlPath
    # User-requested follow-up — project the agent's per-preview
    # feedback (score / breakdown / defects) onto the tile so the
    # gallery surface can render the real number on the chip AND
    # open the detail side-panel with the agent's findings.  Tiles
    # for runs that haven't been reviewed yet (no parsed_scores
    # entry for this previewId) keep ``score = none`` and an empty
    # defects list, falling back to the legacy "score —" placeholder.
    let review = agentReviewForPreview(runBody, previewId)
    result.add GalleryTile(
      captureId: captureId,
      runId: runId,
      previewId: previewId,
      status: status,
      pngUrl: absUrl,
      width: width,
      height: height,
      score: review.score,
      scoreStatus: review.status,
      scoreBreakdown: review.breakdown,
      defects: review.defects,
    )

# ---------------------------------------------------------------------------
# The daemon's answers.  The editor's HTTP client answers each request
# once, through a callback; each service below wraps one question as a
# stream that delivers its answer as one chunk.  The async values below
# ask them, so an answer to a question the user has moved on from (an
# earlier brief, a closed gallery) is dropped by the primitive rather
# than by a comparison here.  A stream and not a future: the native
# client calls back before it returns, and a future's callbacks would
# wait for the native dispatcher, while a stream delivers when the
# client does, on both backends.
# ---------------------------------------------------------------------------

proc briefHasHistoryAnswer(client: EditorHttpClient;
                           briefId: string): ServiceStream[bool] =
  ## Whether ``briefId`` has recorded runs.  ``false`` when there is no
  ## brief or no daemon; fails when the request does.
  newServiceStream[bool](proc(e: StreamEmitter[bool]) =
    proc answer(hasHistory: bool) =
      e.emit(hasHistory)
      e.finish()
    if briefId.len == 0 or client == nil:
      answer(false)
    else:
      # Minimal "hasHistory" parser — we don't pull in std/json here so
      # the JS bundle stays compact.  The body shape is
      # ``{"hasHistory":bool,"runCount":int}``.
      fetchBriefHasHistory(client, briefId, proc(res: HttpCallbackResult) =
        if res.kind != hcOk: e.fail("brief-has-history failed: " & res.body)
        else: answer(res.body.contains("\"hasHistory\":true"))))

proc galleryTilesAnswer(client: EditorHttpClient;
                        briefId: string): ServiceStream[seq[GalleryTile]] =
  ## The two-step fetch: ``list-history`` → ``fetch-run`` per run →
  ## the tiles of every run that answered, delivered once the last run
  ## has.  Fails when ``list-history`` fails.
  newServiceStream[seq[GalleryTile]](proc(e: StreamEmitter[seq[GalleryTile]]) =
    proc onHistory(res: HttpCallbackResult) =
      if res.kind != hcOk:
        e.fail("list-history failed: " & res.body)
        return
      # No longer asked (cancelled): do not fan out to the runs.
      if not e.isActive: return
      var runIds: seq[string] = @[]
      for runId in jsonRunIdsFromListHistory(res.body):
        runIds.add(runId)
      # Bound the chase so a long history doesn't fan out into 100+
      # parallel requests.  20 most-recent runs is plenty for the
      # initial render; the gallery can paginate later.
      let toFetch = min(runIds.len, 20)
      var pending = toFetch
      var collected: seq[GalleryTile] = @[]
      if toFetch == 0:
        e.emit(collected)
        e.finish()
        return
      # Per-run callback: append + decrement, answer when the last lands.
      # Not `fanOut`: it joins futures, which deliver one step after the
      # client calls back, while this stream delivers when the client does.
      for i in 0 ..< toFetch:
        fetchRun(client, runIds[i], proc(rr: HttpCallbackResult) =
          if rr.kind == hcOk:
            for tile in galleryTilesFromRun(rr.body, client.baseUrl):
              collected.add(tile)
          dec pending
          if pending == 0:
            e.emit(collected)
            e.finish())
    fetchListHistory(client, briefId, 50, 0, onHistory))

proc fetchGalleryTiles*(st: DesignReviewState) =
  ## One round of the tile fetch for the active brief, outside the open
  ## gallery (which asks through ``startGalleryFetchOnOpen``): writes
  ## the tiles once every run has answered, whatever the brief is by
  ## then.  No-ops gracefully when there is no brief or the daemon URL
  ## was not resolved (the gallery stays empty + the "No captures yet"
  ## placeholder is shown).
  let bid = st.briefId.val
  if bid.len == 0 or st.httpClient == nil:
    return
  let capturedState = st
  discard galleryTilesAnswer(st.httpClient, bid).subscribe(
    proc(tiles: seq[GalleryTile]) = capturedState.galleryVm.tiles.val = tiles)

# ---------------------------------------------------------------------------
# Layout persistence.  REV-M8 built the whole stack — migration 004, the
# ``design_review.save_gallery_layout`` / ``list_layouts`` SQL routines,
# the ``/api/design-review/{save,promote,list}-layout(s)`` handlers, and
# ``editor_http_client``'s ``postSaveLayout`` / ``fetchListLayouts`` —
# but never connected the editor to any of it.  The gallery's Save chip
# fell through to ``mountGalleryOverlay``'s nil-``onSave`` fallback
# (``vm.markSaved("", 0)``), which clears the dirty flag WITHOUT
# persisting, so a drag-rearrange was silently discarded on reload.
#
# ``saveGalleryLayout`` and ``savedLayoutAnswer`` below are the two
# halves of the round trip.  ``mountGalleryHostForEditor`` passes the
# former as ``onSave``; ``startGalleryFetchOnOpen`` asks the latter
# next to the tile fetch, so a saved arrangement is restored on open.
#
# Covered by ``tests/test_design_review_gallery_save_layout_wired.nim``,
# which mounts the production host and asserts on the bytes that reach
# a stub daemon socket — it goes red if either wiring is removed.
# ---------------------------------------------------------------------------

const
  # The drawer-mode close chip's colours: the editor theme's popup surface,
  # border and primary text (``injectEditorStyles`` sets them per
  # ``data-theme``), so the chip follows the Light and Dark themes the way
  # the sidebar history button does. The fallbacks are the Light values,
  # the default theme's.
  galleryCloseChipText = "var(--isonim-text-primary, #1D1C1A)"
  galleryCloseChipBg = "var(--isonim-bg-popup, #FFFFFF)"
  galleryCloseChipBorder = "var(--isonim-border-popup, #CFCCC7)"

const DefaultGalleryLayoutOwner* = "local"
  ## The editor has no session / identity layer yet, so ``scope: "user"``
  ## saves need a stable owner id to satisfy the API's
  ## "ownerUserId required for user scope" guard.  Every layout the
  ## editor writes and reads uses this id.  When an identity layer
  ## lands, seed ``GalleryVM.ownerUserId`` from it and this constant
  ## becomes the anonymous fallback rather than the only value.
  ## ``isonim-review layouts promote`` is how a personal layout becomes
  ## the workspace default, so the shared case is still reachable.

proc galleryOwnerUserId(st: DesignReviewState): string =
  let explicit = st.galleryVm.ownerUserId.val
  if explicit.len > 0: explicit else: DefaultGalleryLayoutOwner

proc galleryScopeWire(st: DesignReviewState): string =
  case st.galleryVm.saveScope.val
  of ssWorkspace: "workspace"
  of ssUser: "user"

proc saveGalleryLayout*(st: DesignReviewState) =
  ## POST the gallery's ``pendingLayout`` to the daemon and fold the
  ## reply back into the VM.  Wired as the overlay's ``onSave``.
  ##
  ##   * 200 → ``markSaved(layout_id, version)``.  Recording the id +
  ##     version is what turns the NEXT save into an optimistic-
  ##     concurrency UPDATE instead of a duplicate INSERT.
  ##   * 409 → ``markConflict``; the overlay already renders a
  ##     reload-or-overwrite dialog off that signal.  ``isDirty`` stays
  ##     true because nothing was persisted.
  ##   * anything else (daemon down, 500) → leave the VM dirty so the
  ##     chip stays on screen.  Silently clearing it is the bug this
  ##     whole block exists to fix.
  if st.httpClient == nil: return
  let bid = st.briefId.val
  if bid.len == 0: return
  let vm = st.galleryVm
  let scope = galleryScopeWire(st)
  let name = if vm.layoutName.val.len > 0: vm.layoutName.val else: "default"
  let layoutId = vm.activeLayoutId.val
  var body = "{\"briefId\":\"" & jsonStringEscape(bid) &
             "\",\"scope\":\"" & scope & "\""
  if scope == "user":
    body.add(",\"ownerUserId\":\"" &
             jsonStringEscape(galleryOwnerUserId(st)) & "\"")
  body.add(",\"name\":\"" & jsonStringEscape(name) & "\"")
  body.add(",\"layout\":" & serializePendingLayout(vm))
  if layoutId.len > 0:
    body.add(",\"expectedVersion\":" & $vm.activeLayoutVersion.val)
    body.add(",\"layoutId\":\"" & jsonStringEscape(layoutId) & "\"")
  body.add("}")

  let capturedVm = vm
  let capturedLayoutId = layoutId
  proc onSaved(res: HttpCallbackResult) =
    case res.kind
    of hcOk:
      let newId = jsonStringField(res.body, "layout_id")
      let newVersion = jsonIntField(res.body, "version")
      capturedVm.markSaved(
        if newId.len > 0: newId else: capturedLayoutId, newVersion)
    of hcConflict:
      # Hand the dialog the daemon's ``current`` row verbatim so it can
      # show the competing version.
      var currentRow = res.body
      let idx = res.body.find("\"current\"")
      if idx >= 0:
        let (lo, hi) = findBalancedObject(res.body, idx)
        if lo >= 0 and hi > lo:
          currentRow = res.body[lo .. hi]
      capturedVm.markConflict(capturedLayoutId, currentRow)
    of hcError:
      discard
  postSaveLayout(st.httpClient, body, onSaved)

proc savedLayoutRow(body, wantName: string): string =
  ## The row of a ``list-layouts`` reply to restore, or "".  The body is
  ## a JSON array of layout rows: take the first whose ``name`` is
  ## ``wantName``; fall back to the first row so a layout saved under
  ## another name still shows.
  var chosenLo = -1
  var chosenHi = -1
  var firstLo = -1
  var firstHi = -1
  var cursor = 0
  while cursor < body.len:
    let (lo, hi) = findBalancedObject(body, cursor)
    if lo < 0 or hi <= lo: break
    let row = body[lo .. hi]
    if firstLo < 0:
      firstLo = lo
      firstHi = hi
    if jsonStringField(row, "name") == wantName:
      chosenLo = lo
      chosenHi = hi
      break
    cursor = hi + 1
  if chosenLo < 0:
    chosenLo = firstLo
    chosenHi = firstHi
  if chosenLo < 0: "" else: body[chosenLo .. chosenHi]

proc savedLayoutAnswer(st: DesignReviewState;
                       briefId: string): ServiceStream[string] =
  ## GET the saved layouts for ``briefId``: the row to restore (see
  ## ``savedLayoutRow``), "" when there is none.  Fails when the request
  ## does.
  let client = st.httpClient
  let wantName =
    if st.galleryVm.layoutName.val.len > 0: st.galleryVm.layoutName.val
    else: "default"
  let owner = galleryOwnerUserId(st)
  newServiceStream[string](proc(e: StreamEmitter[string]) =
    fetchListLayouts(client, briefId, owner, proc(res: HttpCallbackResult) =
      if res.kind != hcOk:
        e.fail("list-layouts failed: " & res.body)
      else:
        e.emit(savedLayoutRow(res.body, wantName))
        e.finish()))

proc restoreGalleryLayout(vm: GalleryVM; row: string) =
  ## Re-hydrate ``pendingLayout`` from a saved layout row.  Without this
  ## the save round trip is write-only: the daemon has the arrangement
  ## but the user still sees the default order on reload.
  let layoutIdx = row.find("\"layout\"")
  if layoutIdx < 0: return
  let (llo, lhi) = findBalancedObject(row, layoutIdx)
  if llo < 0 or lhi <= llo: return
  # ``applyLayoutJson`` clears ``isDirty`` — the restored arrangement
  # is what the daemon already holds, so there is nothing to save.
  vm.applyLayoutJson(row[llo .. lhi])
  vm.activeLayoutId.val = jsonStringField(row, "layout_id")
  vm.activeLayoutVersion.val = jsonIntField(row, "version")

proc openGalleryBrief(st: DesignReviewState): Option[string] =
  ## The question the open gallery asks the daemon: the active brief
  ## while the host is open and a daemon URL was resolved, else none.
  if st.galleryHostState.val != ghsOpen: return none(string)
  let bid = st.briefId.val
  if bid.len == 0 or st.httpClient == nil: none(string) else: some(bid)

proc startGalleryFetchOnOpen*(st: DesignReviewState) =
  ## While the gallery host is open, fetch the active brief's tiles and
  ## restore the layout the user saved for it, unless an unsaved
  ## arrangement is on screen; ask again when the host reopens or the
  ## brief changes.  An answer for a brief that is no longer the one
  ## shown, or that arrives after the host closed, is dropped.
  let capturedState = st
  let question = proc(): Option[string] = openGalleryBrief(capturedState)
  # Created in this order, so the tile fetch is sent before the layouts.
  discard createAsyncStream(question,
    proc(bid: Option[string]): ServiceStream[seq[GalleryTile]] =
      galleryTilesAnswer(capturedState.httpClient, bid.get),
    onDone = proc(bid: Option[string]; answer: seq[seq[GalleryTile]]) =
      if answer.len > 0: capturedState.galleryVm.tiles.val = answer[^1])
  discard createAsyncStream(question,
    proc(bid: Option[string]): ServiceStream[string] =
      savedLayoutAnswer(capturedState, bid.get),
    onDone = proc(bid: Option[string]; answer: seq[string]) =
      # A saved layout never replaces an arrangement the user has not
      # saved yet (one made before a look at another story, say).
      if answer.len > 0 and answer[^1].len > 0 and
          not capturedState.galleryVm.isDirty.val:
        restoreGalleryLayout(capturedState.galleryVm, answer[^1]))

  # When the briefId changes while the host is closed, drop any
  # stale tiles so the next open re-fetches against the new brief.
  createRenderEffect proc() =
    let bid = capturedState.briefId.val
    discard bid
    if capturedState.galleryHostState.val == ghsClosed:
      capturedState.galleryVm.tiles.val = @[]

proc pollBriefHasHistory*(st: DesignReviewState) =
  ## Poll ``briefHasHistory`` for the active brief, and again whenever
  ## ``briefId`` changes, for as long as the caller's owner lives.  The
  ## daemon URL might be unreachable or the request fail, in which case
  ## we just record ``false`` (the button stays hidden); an answer for a
  ## brief that is no longer active is dropped.
  let capturedState = st
  discard createAsyncStream(proc(): string = capturedState.briefId.val,
    proc(bid: string): ServiceStream[bool] =
      briefHasHistoryAnswer(capturedState.httpClient, bid),
    onSettled = proc(bid: string; outcome: Outcome[seq[bool]]) =
      capturedState.briefHasHistory.val =
        outcome.kind == OutcomeKind.answered and outcome.value == @[true])

# ---------------------------------------------------------------------------
# Mount helpers.
# ---------------------------------------------------------------------------

proc mountHistoryButtonForEditor*[R, E](r: R; parent: E; vm: EditorVM) =
  ## Append the 🕘 button onto ``parent`` (a chrome-bar host).  When the
  ## daemon is unreachable the button never becomes visible (its
  ## ``data-history-visible`` attr stays "false") so a fresh / offline
  ## editor doesn't sprout a useless control.
  let st = ensureDesignReviewState(vm)
  pollBriefHasHistory(st)
  let capturedState = st
  proc onActivate() =
    capturedState.galleryHostState.val =
      if capturedState.galleryHostState.val == ghsClosed: ghsOpen
      else: ghsClosed
  mountHistoryButton[R, E](r, parent, st.historyVm, onActivate)

proc mountSidebarHistoryButtonForEditor*[R, E](r: R; parent: E; vm: EditorVM) =
  ## CHRM-M7 — narrow-mode sidebar mirror of the chrome-bar 🕘 button.
  ##
  ## At narrow viewports (≤768 px) the centre column collapses to
  ## ``display: none`` via the ``@media (max-width: 768px)`` rule in
  ## ``browser.nim``, which makes the chrome-bar history button
  ## unreachable. This mount provides a duplicate affordance in the
  ## sidebar header that drives the same ``galleryHostState`` signal.
  ##
  ## The button intentionally does NOT carry the canonical
  ## ``data-design-review-history-button="true"`` attribute — only the
  ## chrome-bar button does, so existing tests / tooling that search
  ## for that selector continue to resolve to a single (visible at
  ## wide / laptop) element. The sidebar mirror is found via the
  ## scoped ``.editor-sidebar-history-narrow [role="button"]`` query
  ## or the dedicated ``data-design-review-history-button-sidebar``
  ## attribute the CHRM-M7 e2e test asserts against.
  let st = ensureDesignReviewState(vm)
  pollBriefHasHistory(st)
  let capturedState = st
  let capturedVm = st.historyVm
  # CHRM-M7 polish — 44 × 44 px minimum hit area per iOS HIG / Android
  # Material guidance. The button only renders at narrow widths (the
  # ``editor-sidebar-history-narrow`` slot is ``display: none`` at
  # wide/laptop via ``browser.nim``'s media query) so the larger
  # touch target doesn't disturb the chrome-bar history button used
  # by mouse on wide. The button's visual centre stays the 🕘 glyph;
  # the extra dimension translates to a more generous tap area
  # without changing the chip shape.
  #
  # Colours: the chrome-bar pill's theme tokens (``preview_chrome``), so
  # the copy looks like the control it stands in for in Light and Dark
  # alike: the pill's trough surface, its idle glyph colour and its
  # transparent border.
  #
  # ``margin_bottom = "-1px"``: the sidebar header row is 44 px with a
  # 1 px bottom hairline, so its content box is 43 px, and a centred
  # 44 px target overhung it by half a pixel at the top, where the
  # sidebar (``overflow: hidden``) cut it off. One pixel less of margin
  # box centres it at the row's top edge instead: the target spans the
  # whole 44 px row and sits on the hairline. The search field beside it
  # keeps its place, and the header keeps the 44 px height all three
  # sidebar headers share.
  let button = ui(r):
    tdiv(
      `role` = "button",
      tabindex = "0",
      `aria-label` = "Open design-review gallery",
      `data-design-review-history-button-sidebar` = "true",
      `data-history-visible` = "false",
      display = "inline-flex",
      align_items = "center",
      justify_content = "center",
      width = "44px",
      height = "44px",
      min_width = "44px",
      min_height = "44px",
      margin_bottom = "-1px",
      padding = "0",
      font_size = "18px",
      color = hbTextDim,
      background_color = hbTroughBg,
      border = "1px solid " & hbPillBorder,
      border_radius = "6px",
      cursor = "pointer",
      user_select = "none")
  # CHRM-M7: narrow-mode mirror uses the same SVG history glyph the
  # chrome-bar button now renders (see preview_chrome.nim).
  let iconHost = ui(r):
    tdiv(`data-history-sidebar-icon` = "true", `aria-hidden` = "true",
         display = "inline-flex", width = "18px", height = "18px",
         flex_shrink = "0")
  r.setInnerHtml(iconHost, historySvg)
  r.appendChild(button, iconHost)
  proc onActivate() =
    capturedState.galleryHostState.val =
      if capturedState.galleryHostState.val == ghsClosed: ghsOpen
      else: ghsClosed
    capturedVm.galleryOpen.val = not capturedVm.galleryOpen.val
  r.addEventListener(button, "click", onActivate)
  # Enter and Space only, as on the chrome-bar pill this mirrors (editor spec,
  # "Preview-pane chrome layout"): Tab or a modifier key pressed on it must not
  # open or close the gallery.
  bindChoiceKeyboard(r, button, true, onActivate)
  # Mirror the chrome-bar button's ``data-history-visible`` /
  # ``data-gallery-open`` attributes so the sidebar mirror reflects
  # the same state to css / tooling.
  createRenderEffect proc() =
    let hasHistory = capturedVm.briefHasHistory.val
    let isOpen = capturedState.galleryHostState.val == ghsOpen
    r.setAttribute(button, "data-history-visible",
                   if hasHistory: "true" else: "false")
    r.setAttribute(button, "aria-pressed",
                   if isOpen: "true" else: "false")
    r.setAttribute(button, "data-gallery-open",
                   if isOpen: "true" else: "false")
  r.appendChild(parent, button)

proc startNarrowViewportProbe*(st: DesignReviewState) =
  ## CHRM-M7 — install a JS-side ``window.innerWidth`` probe that
  ## drives ``st.narrow`` reactively. The 768 px threshold matches
  ## ``browser.nim``'s ``@media (max-width: 768px)`` rule that
  ## collapses the centre column to sidebar-only. A single resize
  ## listener belongs to the current UI owner and is removed on disposal.
  ##
  ## On non-JS targets (native unit tests via the MockRenderer) the
  ## probe is a no-op — tests can drive ``st.narrow.val`` directly.
  let capturedState = st
  when defined(js):
    proc setNarrow(value: bool) =
      capturedState.narrow.val = value
    let cb = setNarrow
    var cleanup: proc()
    {.emit: [cleanup, """ = (function() {
        var fn = """, cb, """;
        var apply = function() {
          try {
            var w = (typeof window !== 'undefined' && window.innerWidth) || 0;
            fn(w > 0 && w <= 768);
          } catch (e) { /* ignore */ }
        };
        apply();
        if (typeof window !== 'undefined' && window.addEventListener) {
          window.addEventListener('resize', apply);
          return function () { window.removeEventListener('resize', apply); };
        }
        return function () {};
      })();
    """].}

    onCleanup(cleanup)

proc mountGalleryHostForEditor*[R, E](r: R; parent: E; vm: EditorVM): E =
  ## Build the gallery overlay host: a positioned ``div`` that holds
  ## the ``mountGalleryOverlay`` output and toggles its
  ## ``data-gallery-host-visible`` attribute reactively. Returns the
  ## host node so callers can position it in their layout.
  ##
  ## CHRM-M5 Fix D: the host's visibility is now driven by
  ## ``galleryHostState == ghsOpen`` alone — the previous
  ## ``open and briefHasHistory`` AND gate hid the overlay entirely
  ## when no captures existed for the active brief, so the user
  ## perceived the 🕘 button as broken (the click toggled
  ## ``data-gallery-host-open`` but the host stayed
  ## ``display: none``). The gallery overlay already renders an
  ## empty-state "No captures yet" panel
  ## (``gallery_overlay.nim:636``), so we just surface that panel
  ## when the user clicks the button regardless of whether any
  ## captures exist for the current brief. ``briefHasHistory`` is
  ## still polled (it gates the 🕘 button's own visual
  ## ``data-history-visible`` attribute) but no longer acts as a
  ## second on-screen kill switch on the overlay.
  let st = ensureDesignReviewState(vm)
  startGalleryFetchOnOpen(st)
  startNarrowViewportProbe(st)
  let capturedState = st
  let host = ui(r):
    tdiv(
      `data-design-review-gallery-host` = "true",
      `data-gallery-host-visible` = "false",
      `data-gallery-mount-mode` = "inline",
      display = "none",
      flex_direction = "column",
      flex = "1 1 auto",
      min_height = "0",
      overflow = "hidden",
      width = "100%",
      `aria-live` = "polite")
  # CHRM-M7 — close affordance that surfaces only in drawer (narrow)
  # mode. Its colours are the editor theme's popup tokens
  # (``galleryCloseChip*``), so it follows Light and Dark. The chip is
  # appended to the host BEFORE the overlay body so it floats above the
  # gallery toolbar at the top-right corner.
  # Wide / laptop modes hide it via the same data-attribute path
  # used elsewhere in the file. The chip drives the gallery host
  # state back to ``ghsClosed`` so the drawer dismisses cleanly.
  let closeChip = ui(r):
    tdiv(
      `role` = "button", tabindex = "0",
      `aria-label` = "Close gallery",
      `data-design-review-gallery-close` = "true",
      display = "none",
      position = "absolute",
      top = "10px", right = "10px",
      width = "32px", height = "32px",
      align_items = "center", justify_content = "center",
      font_size = "16px", font_weight = "600",
      color = galleryCloseChipText,
      background_color = galleryCloseChipBg,
      border = "1px solid " & galleryCloseChipBorder,
      border_radius = "16px",
      cursor = "pointer",
      z_index = "10",
      user_select = "none"):
      text "\xC3\x97"  # × MULTIPLICATION SIGN
  let onClose = proc() =
    capturedState.galleryHostState.val = ghsClosed
  r.addEventListener(closeChip, "click", onClose)
  r.addEventListener(closeChip, "keydown", onClose)
  r.appendChild(host, closeChip)
  # Mount the gallery overlay once into the host; toggle visibility via
  # the data-attribute path that gallery_overlay.nim already uses.
  # CHRM-M7 polish — thread the narrow-viewport signal through so the
  # gallery toolbar can swap to a single-line horizontally-scrollable
  # chip strip at ≤768 px (Pattern A in the polish wave brief).
  #
  # ``onSave`` MUST be supplied here.  ``mountGalleryOverlay`` falls
  # back to a VM-local ``markSaved("", 0)`` when it is nil — the chip
  # then clears the dirty flag while persisting nothing, so the user's
  # rearranged layout is lost on the next reload.  See
  # ``tests/test_design_review_gallery_save_layout_wired.nim``.
  let onSaveLayout = proc() =
    saveGalleryLayout(capturedState)
  mountGalleryOverlay[R, E](r, host, st.galleryVm, onSave = onSaveLayout,
                            narrow = st.narrow)
  # CHRM-M7 — re-parenting bookkeeping. When the viewport flips to
  # narrow AND the gallery is open, detach the host from its inline
  # parent (the centre column) and attach it to ``document.body`` so
  # ``position: fixed`` can paint over the sidebar. When the viewport
  # flips back to wide/laptop (or the user closes the gallery while
  # narrow) we re-parent back to the original ``parent`` so the
  # inline layout returns to the centre column.
  var parentedToBody = false
  let originalParent = parent
  createRenderEffect proc() =
    let open = capturedState.galleryHostState.val == ghsOpen
    let isNarrow = capturedState.narrow.val
    let visible = open
    let drawerMode = isNarrow and open
    r.setAttribute(host, "data-gallery-host-visible",
                   if visible: "true" else: "false")
    r.setAttribute(host, "data-gallery-host-open",
                   if open: "true" else: "false")
    r.setAttribute(host, "data-gallery-mount-mode",
                   if drawerMode: "drawer" else: "inline")
    r.setAttribute(host, "aria-hidden",
                   if visible: "false" else: "true")
    # Show the close chip only in drawer mode (narrow + open). Wide
    # users have ESC + the chrome-bar history button toggle.
    r.setAttribute(closeChip, "data-design-review-gallery-close-visible",
                   if drawerMode: "true" else: "false")
    # CHRM-M5 Fix D + CHRM-M6 Wave B: drive the inline display style
    # too so the overlay actually renders on-screen when the user
    # opens it. Previously only the data-attribute flipped;
    # ``display:none`` from the initial inline style stuck, making
    # the overlay a zero-size element under the chrome bar.
    #
    # The Wave-A no-setStyle invariant
    # (``test_design_review_gallery_no_setstyle``) bans ``r.setStyle``
    # from this file. We use the same ``{.emit.}`` JS shim pattern
    # that ``gallery_overlay.nim`` uses for its grid/full-tab/compare
    # host-display toggle: write only ``style.display`` so the other
    # layout properties (flex, flex-direction, etc.) emitted by the
    # DSL stay intact, and avoid ``setAttribute("style", ...)`` which
    # would replace the whole inline style and drop those properties.
    #
    # CHRM-M7 extends the shim: in drawer mode we also drive the
    # ``position``, ``inset``, ``z-index``, and ``border-radius``
    # properties so the host overlays the whole viewport (minus a
    # small top inset that leaves the editor's collapsed chrome
    # visible). In inline mode we clear those fixed-positioning
    # properties so wide / laptop reviewers see the legacy inline
    # overlay behaviour unchanged.
    when defined(js):
      let hostDisp: cstring =
        if visible: "flex" else: "none"
      let drawerPosition: cstring =
        if drawerMode: "fixed" else: ""
      let drawerInset: cstring =
        # 56 px top inset leaves room for the narrow-mode chrome bar
        # (sidebar header + history button row) so the user retains
        # a sense of location.
        if drawerMode: "56px 0 0 0" else: ""
      let drawerZIndex: cstring =
        if drawerMode: "9000" else: ""
      let drawerRadius: cstring =
        if drawerMode: "0" else: ""
      let drawerHeight: cstring =
        if drawerMode: "auto" else: ""
      let closeDisp: cstring =
        if drawerMode: "inline-flex" else: "none"
      {.emit: ["""
        try {
          if (""", host, """ && """, host, """.style) {
            """, host, """.style.display = """, hostDisp, """;
            """, host, """.style.position = """, drawerPosition, """;
            """, host, """.style.inset = """, drawerInset, """;
            """, host, """.style.zIndex = """, drawerZIndex, """;
            """, host, """.style.borderRadius = """, drawerRadius, """;
            """, host, """.style.height = """, drawerHeight, """;
          }
          if (""", closeChip, """ && """, closeChip, """.style) {
            """, closeChip, """.style.display = """, closeDisp, """;
          }
        } catch (e) { /* ignore */ }
      """].}
    # CHRM-M7 — host re-parenting. When the gallery flips into drawer
    # mode we detach the host from its inline parent (the centre
    # column, which is ``display: none`` at narrow widths via CSS) and
    # attach it to ``document.body`` so the fixed-positioned host
    # paints above the sidebar. When the gallery closes OR the user
    # widens the viewport back past 768 px, the host returns to its
    # original inline parent and the close-chip hides.
    when defined(js):
      let wantBody = drawerMode
      if wantBody and not parentedToBody:
        {.emit: ["""
          try {
            if (""", host, """ && """, host, """.parentNode) {
              """, host, """.parentNode.removeChild(""", host, """);
            }
            if (typeof document !== 'undefined' && document.body) {
              document.body.appendChild(""", host, """);
            }
          } catch (e) { /* ignore */ }
        """].}
        parentedToBody = true
      elif not wantBody and parentedToBody:
        {.emit: ["""
          try {
            if (""", host, """ && """, host, """.parentNode) {
              """, host, """.parentNode.removeChild(""", host, """);
            }
            if (""", originalParent, """ && """, originalParent, """.appendChild) {
              """, originalParent, """.appendChild(""", host, """);
            }
          } catch (e) { /* ignore */ }
        """].}
        parentedToBody = false
  r.appendChild(parent, host)
  host
