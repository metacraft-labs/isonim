## Browser transport for the shared production control host. Scope and callbacks
## belong to a single mounted shell; browser application ACK is the completion edge.
when not defined(js): {.error: "Browser control transport requires JS".}
import std/[dom, json, tables]
from std/jsffi import JsObject
import isonim/core/[signals, computation, owner, batch]
import isonim/core/nondet as nondet
import isonim/editor/[control, viewmodels, preview_identity]
import isonim/editor/design_review/[browser_agent_client, editor_daemon_url]

type
  BrowserControlBridge* = ref object
    vm: EditorVM
    root: Element
    endpoint, scopeJson, browserToken: string
    connected: bool
    disposed: bool
    pollTimer: int
    acked: Table[string, string]  ## operation ID -> outcome ACKed or in flight
    onClosed*: proc(conversation: string) {.closure.}
    onRegistered*: proc() {.closure.}

proc loggedSourceReply(reply: JsonNode): JsonNode =
  ## The reply as the editor shows it. A code it replaced goes to the browser
  ## console, where a programmer finds it.
  result = shownSourceReply(reply)
  let code = result{"code"}.getStr()
  if code.len > 0:
    let detail = ("IsoNim editor: source request refused: " & code).cstring
    {.emit: ["console.warn(", detail, ");"].}

const AckTimeoutMs = 5000
  ## An ACK with no answer by then is abandoned and counts as lost, so a hung
  ## request cannot hold back the re-send of its outcome.

proc jsonNodeToJs(node: JsonNode): JsObject =
  ## Fast conversion to native JS values so `JSON.stringify` runs in V8 C++
  ## instead of pure-Nim byte-array `escapeJson` + `toJSStr`.
  if node == nil:
    {.emit: [result, " = null;"].}
    return
  case node.kind
  of JNull:
    {.emit: [result, " = null;"].}
  of JBool:
    let b = node.bval
    {.emit: [result, " = ", b, ";"].}
  of JInt:
    let v = float64(node.num)
    {.emit: [result, " = ", v, ";"].}
  of JFloat:
    let v = node.fnum
    {.emit: [result, " = ", v, ";"].}
  of JString:
    let s = node.str.cstring
    {.emit: [result, " = ", s, ";"].}
  of JArray:
    {.emit: [result, " = [];"].}
    for item in node.elems:
      let jsItem = jsonNodeToJs(item)
      {.emit: [result, ".push(", jsItem, ");"].}
  of JObject:
    {.emit: [result, " = {};"].}
    for k, v in node.fields:
      let jk = k.cstring
      let jv = jsonNodeToJs(v)
      {.emit: [result, "[", jk, "] = ", jv, ";"].}

proc controlSnapshotJs*(vm: EditorVM): JsObject =
  ## Fast JS-native snapshot for `editor.register` and `editor.poll`.
  ## Builds the small metadata object without allocating thousands of Nim
  ## `JsonNode`s for `elements`, then attaches the native JS elements array
  ## cached by `installSceneGraphReader` (or converts directly on cache miss).
  let meta = vm.controlSnapshot(includeElements = false)
  result = jsonNodeToJs(meta)
  let rev = vm.inspector.layersRevision
  var hit = false
  {.emit: ["""
    (function (stateObj, model, rev) {
      var cache = window.__isonimControlElementsByVm;
      var entry = cache && cache.get(model);
      if (entry && entry.rev === rev && Array.isArray(entry.elements)) {
        stateObj.elements = entry.elements;
        """, hit, """ = true;
      }
    })(""", result, ", ", vm, ", ", rev, ");"].}
  if not hit:
    var jsElems: JsObject
    {.emit: [jsElems, " = [];"].}
    let layerRows = vm.inspector.layers.value
    for i in 0 ..< layerRows.len:
      let id = layerRows[i].id.cstring
      let parentId = layerRows[i].parentId.cstring
      let label = layerRows[i].label.cstring
      let tag = layerRows[i].tag.cstring
      let sourceFile = layerRows[i].sourceFile.cstring
      let sourceLine = layerRows[i].sourceLine
      {.emit: [jsElems, ".push({id:", id, ",parentId:", parentId, ",label:", label,
        ",tag:", tag, ",sourceFile:", sourceFile, ",sourceLine:", sourceLine, "});"].}
    {.emit: ["""
      """, result, """.elements = """, jsElems, """;
      (window.__isonimControlElementsByVm ||= new WeakMap()).set(""", vm, ", {rev:", rev, ", elements:", jsElems, "});"].}

proc fetchRpcJs(bridge: BrowserControlBridge; methodName: string; jsParams: JsObject;
    done: proc(reply: JsonNode) {.closure.}; timeoutMs = 0) =
  if bridge.disposed and methodName != "editor.disconnect": return
  let url = (bridge.endpoint & "/api/editor/rpc").cstring
  var auth = bridge.browserToken
  if methodName == "editor.register":
    var bootstrap: cstring
    {.emit: [bootstrap, " = (document.querySelector('meta[name=isonim-editor-bootstrap]') || {}).content || '';"].}
    auth = $bootstrap
  let token = auth.cstring
  let methodC = methodName.cstring
  var raw: cstring
  {.emit: [raw, " = JSON.stringify({jsonrpc:'2.0',id:'browser',method:", methodC, ",params:", jsParams, "});"].}
  proc receive(value: cstring) =
    if bridge.disposed: return
    try: done(parseJson($value))
    except CatchableError: done(newJNull())
  # A request with a time limit is aborted when it runs out. The limit is a
  # timer of the nondet timer seam, cancelled when the request settles first.
  var abort: JsObject = nil
  var abortTimer = 0
  if timeoutMs > 0:
    {.emit: [abort, " = new AbortController();"].}
    let controller = abort
    abortTimer = nondet.scheduleAt(float64(timeoutMs), proc() =
      {.emit: [controller, ".abort();"].})
  let settle = proc(value: cstring) =
    if abortTimer != 0:
      nondet.cancel(abortTimer)
      abortTimer = 0
    receive(value)
  {.emit: ["""
    fetch(""", url, """, {method:'POST', credentials:'omit', signal: """, abort, """ ? """, abort, """.signal : undefined,
      headers:{'Content-Type':'application/json','X-IsoNim-Control':""", token, """},
      body:""", raw, """}).then(function(r){return r.text();}).then(function(body){
        """, settle, """(body);
      }).catch(function(){""", settle, """('null');});
  """].}

proc fetchRpc(bridge: BrowserControlBridge; methodName: string; params: JsonNode;
    done: proc(reply: JsonNode) {.closure.}; timeoutMs = 0) =
  bridge.fetchRpcJs(methodName, jsonNodeToJs(params), done, timeoutMs)

proc scope(bridge: BrowserControlBridge): JsonNode =
  parseJson(bridge.scopeJson)

proc acknowledge(bridge: BrowserControlBridge; operation: JsonNode) =
  ## Sends each operation outcome (status and error) once. The activity
  ## effect re-runs on every activity change, and every poll redelivers an
  ## operation until its ACK lands, so without this the tab re-sent every
  ## outcome it had ever reached, each with a full snapshot.
  ## Those stale ACKs grew with each command and occupied the browser's few
  ## connections to the service, so a new command's ACK waited behind them
  ## past the agent's wait. A failed or timed-out ACK forgets its outcome, so
  ## the next redelivery or activity change sends it again.
  if not bridge.connected: return
  let id = operation{"operationId"}.getStr()
  let outcome = operation{"status"}.getStr() & "\n" & operation{"error"}.getStr()
  if id.len > 0:
    if bridge.acked.getOrDefault(id, "") == outcome: return
    bridge.acked[id] = outcome
  var params = bridge.scope()
  params["operation"] = operation
  # Untracked: the activity effect that calls this must re-run on activity
  # changes only, not on every signal the snapshot reads.
  params["state"] = untrack(proc(): JsonNode = bridge.vm.controlSnapshot())
  bridge.fetchRpc("editor.ack", params, proc(reply: JsonNode) =
    if id.len > 0 and (reply == nil or reply.kind != JObject or reply{"result"} == nil) and
        bridge.acked.getOrDefault(id, "") == outcome:
      bridge.acked.del(id), AckTimeoutMs)

proc bindClient*(bridge: BrowserControlBridge; client: BrowserAgentClient) =
  client.onControlClosed = proc(conversation: string) = bridge.vm.revokeControlConversation(conversation)
  client.bindEditor = proc(done: proc(ok: bool) {.closure.}) =
    var attempts = 0
    proc ready() =
      if bridge.disposed: done(false)
      elif bridge.connected:
        client.editorScopeJson = bridge.scopeJson
        client.editorControlToken = bridge.browserToken
        done(true)
      elif attempts >= 50: done(false)
      else:
        inc attempts
        let readyCallback = ready
        {.emit: ["setTimeout(", readyCallback, ", 100);"].}
    ready()

proc installControlBridge*(vm: EditorVM; root: Element): BrowserControlBridge =
  let bridge = BrowserControlBridge(vm: vm, root: root, endpoint: resolveDaemonUrl())
  result = bridge
  # The fallback overlay follows its element through the nondet seams: the
  # element's box through `measure`, and the next placement through
  # `requestFrame` (cancelled through `cancel` when the highlight moves on).
  let measureBox = proc(node: JsObject): nondet.Rect = nondet.measure(node)
  let nextFrame = proc(cb: proc()): int = nondet.requestFrame(cb)
  let cancelFrame = proc(id: int) = nondet.cancel(id)
  {.emit: ["""globalThis.__isonimApplyAgentHighlight = (function (measureBox, nextFrame, cancelFrame) { return function (shell, node) {
    // The agent's highlight (select --highlight). On a page element it is
    // chrome drawn over the element, never a style on it: an inline outline
    // was a change to the page's own element, so a page transition animated
    // it and page code received its transition events. The preview's bridge
    // draws it (__isonimAgentHighlight), following the element as the
    // selection outline does; a document without the bridge gets a fixed
    // overlay that follows the element here. The editor's own UI (a Layers
    // row) keeps an inline outline: it is not the page.
    for (const previous of shell.__isonimControlHighlights || []) {
      try {
        if (previous.bridge) previous.bridge(null);
        else if (previous.overlay) { previous.stop(); previous.overlay.remove(); }
        else {
          previous.node.style.outline = previous.outline;
          previous.node.style.outlineOffset = previous.offset;
        }
      } catch (_) {}
      previous.node.removeAttribute('data-editor-agent-highlight');
    }
    shell.__isonimControlHighlights = [];
    const doc = node.ownerDocument, win = doc.defaultView;
    const record = {node: node};
    if (doc === shell.ownerDocument) {
      record.outline = node.style.outline; record.offset = node.style.outlineOffset;
      node.style.outline = '2px solid var(--isonim-accent-hot, #775403)'; node.style.outlineOffset = '3px';
    } else if (win && typeof win.__isonimAgentHighlight === 'function' &&
               win.__isonimAgentHighlight(node)) {
      record.bridge = win.__isonimAgentHighlight;
    } else {
      const overlay = doc.createElement('div');
      overlay.id = 'isonim-editor-agent-highlight';
      overlay.setAttribute('aria-hidden', 'true');
      overlay.style.cssText = 'position:fixed;z-index:2147483644;pointer-events:none;' +
        'box-sizing:border-box;margin:0;padding:0;border:0;background:transparent;' +
        'outline:2px solid #818cf8;outline-offset:3px;' +
        'transition:none !important;animation:none !important';
      let frame = 0;
      const place = function () {
        frame = 0;
        if (!node.isConnected) { overlay.hidden = true; return; }
        const r = measureBox(node);
        overlay.hidden = false;
        overlay.style.left = r.x + 'px'; overlay.style.top = r.y + 'px';
        overlay.style.width = r.width + 'px'; overlay.style.height = r.height + 'px';
        frame = nextFrame(place);
      };
      (doc.body || doc.documentElement).appendChild(overlay);
      place();
      record.overlay = overlay;
      record.stop = function () { if (frame) cancelFrame(frame); frame = 0; };
    }
    shell.__isonimControlHighlights = [record];
    node.setAttribute('data-editor-agent-highlight', 'true');
  }; })(""", measureBox, ", ", nextFrame, ", ", cancelFrame, ");"].}
  # DOM focus requires a visible control in this exact mounted editor. Human focus
  # events update the same signal, including focus within its preview iframe.
  vm.controlStoryRevealAdapter = proc() =
    # Wait for synchronous reactive tree updates and the next animation frame
    # so newly expanded sections, groups, and taxonomy folders have laid out
    # before measuring and scrolling the active row cleanly into view inside
    # the left sidebar without stealing keyboard focus.
    let shell = root
    let selected = (vm.selectedStory.val.group & "/" & vm.selectedStory.val.name).cstring
    proc stillMounted(): bool = not bridge.disposed
    let live = stillMounted
    {.emit: ["""
      (function(live, shell, selected, boxOf, nextFrame) {
        var reveal = function() {
          if (!live() || !shell.isConnected) return;
          var rows = Array.from(shell.querySelectorAll('[data-story-row][aria-current="true"]'))
            .filter(function(node) {
              return node.getAttribute('data-story-row') === selected && node.getClientRects().length > 0;
            });
          var row = rows[0];
          if (!row) return;
          var tree = shell.querySelector('[data-sidebar-story-tree="true"]');
          if (tree && tree.contains(row)) {
            var tr = boxOf(tree);
            var rr = boxOf(row);
            var pad = 24;
            if (rr.y < tr.y + pad || rr.y + rr.height > tr.y + tr.height - pad) {
              tree.scrollBy(0, (rr.y - tr.y) - Math.max(0, (tr.height - rr.height) / 2));
            }
          } else {
            row.scrollIntoView({block:'center', inline:'nearest'});
          }
        };
        queueMicrotask(function() {
          reveal();
          nextFrame(reveal);
        });
      })(""", live, ", ", shell, ", ", selected, ", ", measureBox, ", ", nextFrame, ");"].}
  vm.controlFocusAdapter = proc(target: string): bool =
    let shell = root
    let name = target.cstring
    var applied = false
    {.emit: ["""
      (function(){
        const selectors = {composer:'[data-editor-control-focus="composer"]',
          'sidebar-search':'.editor-sidebar input',
          'inspector-search':'[data-isonim-focus-id="section-search"]',
          preview:'.editor-preview iframe'};
        const matches = Array.from(""", shell, """.querySelectorAll(selectors[""", name, """] || ':not(*)'));
        const node = matches.find(n => n.getClientRects().length && getComputedStyle(n).visibility !== 'hidden');
        if (!node) return;
        if (node.tagName === 'IFRAME') node.tabIndex = 0;
        node.focus({preventScroll:true});
        """, applied, """ = document.activeElement === node;
        // The agent moved focus, not the user's pointer, so the target shows
        // the keyboard focus ring of index.html's text field states, not the
        // Active border of a field the user clicked into: the user did not
        // put focus there and needs to see where it went. The user's next
        // pointer press sets the mode back to "mouse".
        if (""", applied, """) document.documentElement.setAttribute('data-input-mode', 'keyboard');
      })();
    """].}
    applied
  vm.controlHighlightAdapter = proc(target: string): bool =
    let shell = root
    let name = target.cstring
    var applied = false
    {.emit: ["""
      (function(){
        const shell = """, shell, """;
        const candidates = [];
        for (const frame of shell.querySelectorAll('iframe')) {
          if (!frame.getClientRects().length) continue;
          try { if (frame.contentDocument) candidates.push(...frame.contentDocument.querySelectorAll('[data-element-id], [data-isonim-element-id], [data-test-id]')); } catch(_) {}
        }
        candidates.push(...shell.querySelectorAll('[data-element-id], [data-isonim-element-id], [data-layer-id]'));
        const node = candidates.find(n => [n.getAttribute('data-element-id'),n.getAttribute('data-isonim-element-id'),n.getAttribute('data-layer-id'),n.getAttribute('data-test-id')].includes(""", name, """) && n.getClientRects().length);
        if (!node) return;
        globalThis.__isonimApplyAgentHighlight(shell, node);
        """, applied, """ = true;
      })();
    """].}
    applied
  vm.controlSelectionAdapter = proc(target: string; focus, highlight: bool): bool =
    let shell = root
    let name = target.cstring
    let shouldFocus = focus
    let shouldHighlight = highlight
    var applied = false
    {.emit: ["""
      (function(){
        const shell = """, shell, """;
        const candidates = [];
        for (const frame of shell.querySelectorAll('iframe')) {
          if (!frame.getClientRects().length) continue;
          try { if (frame.contentDocument) candidates.push(...frame.contentDocument.querySelectorAll('[data-element-id],[data-isonim-element-id],[data-test-id]')); } catch(_) {}
        }
        const node = candidates.find(n => [n.getAttribute('data-element-id'),n.getAttribute('data-isonim-element-id'),n.getAttribute('data-test-id')].includes(""", name, """) && n.getClientRects().length);
        if (!node) return;
        const doc = node.ownerDocument, previousFocus = doc.activeElement;
        const previousTabindex = node.getAttribute('tabindex');
        if (""", shouldFocus, """) {
          if (!node.matches('button,input,select,textarea,a[href],[tabindex]')) node.tabIndex = -1;
          node.focus({preventScroll:true});
          if (doc.activeElement !== node) {
            if (previousTabindex === null) node.removeAttribute('tabindex');
            else node.setAttribute('tabindex',previousTabindex);
            if (previousFocus) previousFocus.focus({preventScroll:true});
            return;
          }
        }
        if (""", shouldHighlight, """) globalThis.__isonimApplyAgentHighlight(shell, node);
        """, applied, """ = true;
      })();
    """].}
    applied
  proc userFocus(name: cstring) =
    vm.controlFocusTarget.val = $name
    discard vm.refreshControlRevision()
  let shell = root
  let userFocusCallback = userFocus
  {.emit: ["""
    const controlShell = """, shell, """;
    controlShell.__isonimControlCleanups = [];
    const previewFocusRecords = new Map();
    controlShell.__isonimControlCleanups.push(function(){
      for (const record of previewFocusRecords.values()) record.doc.removeEventListener('focusin',record.listener);
      previewFocusRecords.clear();
    });
    function wirePreviewFocus(frame) {
      try {
        const doc = frame.contentDocument;
        const previous = previewFocusRecords.get(frame);
        if (!doc || (previous && previous.doc === doc)) return;
        if (previous) previous.doc.removeEventListener('focusin',previous.listener);
        const previewFocus = function(event) {
          if (controlShell.__isonimControlRestoringFocus || !controlShell.contains(frame) || !frame.getClientRects().length) return;
          controlShell.__isonimControlReturnFocus = event.target;
          const id = event.target.getAttribute('data-isonim-element-id') || event.target.getAttribute('data-element-id');
          """, userFocusCallback, """(id ? 'element:' + id : 'preview');
        };
        doc.addEventListener('focusin',previewFocus);
        previewFocusRecords.set(frame,{doc,listener:previewFocus});
      } catch(_) {}
    }
    const previewLoad = function(event) {
      if (event.target.tagName === 'IFRAME') wirePreviewFocus(event.target);
    };
    controlShell.addEventListener('load',previewLoad,true);
    controlShell.__isonimControlCleanups.push(() => controlShell.removeEventListener('load',previewLoad,true));
    for (const frame of controlShell.querySelectorAll('iframe')) wirePreviewFocus(frame);
    const shellFocus = function(event){
      if (controlShell.__isonimControlRestoringFocus || event.target.matches('[data-editor-control-approve],[data-editor-control-reject]')) return;
      controlShell.__isonimControlReturnFocus = event.target;
      let name = event.target.getAttribute('data-editor-control-focus') ||
        (event.target.closest('.editor-sidebar') ? 'sidebar-search' :
         event.target.tagName === 'IFRAME' ? 'preview' : 'editor');
      """, userFocusCallback, """(name);
    };
    controlShell.addEventListener('focusin',shellFocus);
    controlShell.__isonimControlCleanups.push(() => controlShell.removeEventListener('focusin',shellFocus));
  """].}
  vm.controlSourceTransport = proc(request: JsonNode; done: proc(data: JsonNode) {.closure.}) =
    if bridge.disposed or not bridge.connected:
      done(loggedSourceReply(%* {"ok": false, "diagnostic": sourceNotConnected}))
      return
    var registered: JsonNode
    proc sendSource() =
      var params = bridge.scope()
      params["operationId"] = request{"commandId"}
      let sourceUrl = (bridge.endpoint & "/api/editor/source/operation").cstring
      let sourceAuth = bridge.browserToken.cstring
      let sourceBody = ($params).cstring
      proc receiveSource(raw: cstring) =
        if bridge.disposed: return
        let reply = readSourceReply($raw)
        if reply{"diagnostic"}.getStr() == sourceReplyInvalid:
          {.emit: ["console.warn('IsoNim editor: unreadable source reply:', ", raw, ".slice(0, 200));"].}
        # The user sees an actionable refusal; the ACK below keeps the code.
        done(loggedSourceReply(reply))
        if registered != nil:
          registered["status"] = %(if reply{"ok"}.getBool(): "applied" else: "failed")
          if not reply{"ok"}.getBool(): registered["error"] = reply{"diagnostic"}
          bridge.acknowledge(registered)
      let receiveSourceCallback = receiveSource
      {.emit: ["""
        fetch(""", sourceUrl, """, {method:'POST',credentials:'omit',headers:{
          'Content-Type':'application/json','X-IsoNim-Control':""", sourceAuth, """},body:""", sourceBody, """})
          .then(r=>r.text()).then(""", receiveSourceCallback, """,error=>{
            console.warn('IsoNim editor: source request failed:',error);
            """, receiveSourceCallback, """('{"ok":false,"diagnostic":"source_connection_failed"}');
          });
      """].}
    if request{"command"}.getStr() in ["inspector-edit", "bindings-save"]:
      var registration = bridge.scope()
      let state = vm.controlSnapshot()
      request["expectedRevision"] = state["revision"]
      registration["request"] = request
      registration["state"] = state
      bridge.fetchRpc(if request{"command"}.getStr() == "bindings-save": "editor.bindings-source" else: "editor.inspector-source", registration, proc(reply: JsonNode) =
        if reply{"result"} == nil:
          done(loggedSourceReply(%* {"ok": false,
            "diagnostic": reply{"error", "message"}.getStr(sourceAdmissionFailed)}))
        else:
          registered = reply["result"]
          sendSource())
    else:
      sendSource()
  vm.controlCaptureAdapter = proc(): JsonNode =
    let captureShell = root
    let expectedStory = controlStoryId(vm.selectedStory.val).cstring
    let expectedGeneration = vm.livePreviewReloadGeneration.val
    let frameSelector = cstring(selectedStoryPreviewFrameSelector)
    var capture: cstring
    {.emit: ["""
      const candidates = [...""", captureShell, """.querySelectorAll(""", frameSelector, """)]
        .filter(frame=>frame.getClientRects().length);
      let captureResult={ready:false,format:'text/html',diagnostic:'The current preview document is not rendered yet.'};
      for(const frame of candidates) {
        try {
          const doc=frame.contentDocument;
          const story=doc && doc.querySelector('meta[name=isonim-rendered-story]');
          const generation=doc && doc.querySelector('meta[name=isonim-rendered-generation]');
          if(doc && doc.readyState==='complete' && doc.body && doc.body.childElementCount &&
              story && story.content===""", expectedStory, """ && generation && Number(generation.content)===""", expectedGeneration, """) {
            captureResult={ready:true,format:'text/html',documentHtml:'<!doctype html>\n'+doc.documentElement.outerHTML,
              storyId:story.content,previewGeneration:Number(generation.content),width:frame.clientWidth,height:frame.clientHeight};
            break;
          }
        } catch(_) {}
      }
      """, capture, """ = JSON.stringify(captureResult);
    """].}
    parseJson($capture)
  proc consumeDelivery(operation: JsonNode) =
    if not bridge.connected or bridge.disposed: return
    if operation{"status"}.getStr() in ["approved", "rejected"]:
      # Restore only temporary approval focus. A human who moved to another
      # control keeps that focus, and shared revision validation detects it.
      let approvalShell = root
      {.emit: ["""
        const activeApproval = document.activeElement;
        const returnFocus = """, approvalShell, """.__isonimControlReturnFocus;
        if (activeApproval && activeApproval.matches('[data-editor-control-approve],[data-editor-control-reject]') &&
            returnFocus && returnFocus.isConnected && returnFocus.getClientRects().length) {
          // Restoring the pre-decision element crosses outer/iframe focus events.
          // Those intermediate events are approval bookkeeping, not human edits.
          const controlRoot = """, approvalShell, """;
          controlRoot.__isonimControlRestoringFocus = true;
          try { returnFocus.focus({preventScroll:true}); }
          finally { controlRoot.__isonimControlRestoringFocus = false; }
        }
      """].}
    bridge.acknowledge(vm.deliverControlOperation(operation))
  vm.requestControlApproval = proc(id: string; approve: bool) =
    if not bridge.connected: return
    var params = bridge.scope()
    params["operationId"] = %id
    params["approve"] = %approve
    bridge.fetchRpc("editor.approve", params, proc(reply: JsonNode) =
      if reply{"result"} != nil: consumeDelivery(reply["result"])
      # Lost responses and conflicting duplicates never revoke unrelated work.
      # The server's durable decision is recovered by the normal poll stream.
    )
  vm.controlConnected = false
  var registering = false
  var pollStateDirty = true
  # Mark the poll snapshot dirty only when a signal reflected in `controlState`
  # changes. Idle 200ms heartbeats then send only the 80-byte scope object,
  # avoiding multi-megabyte JSON serialization on every tick.
  createEffect proc() =
    discard vm.sidebar.groups.val
    discard vm.inspector.layers.val
    discard vm.inspector.selectedElement.val
    discard vm.inspector.pendingSourceEdits.val
    discard vm.selectedStory.val
    discard vm.activeView.val
    discard vm.editMode.val
    discard vm.panels.val
    discard vm.surfaceSig.val
    discard vm.rightSidebarTab.val
    discard vm.controlFocusTarget.val
    discard vm.controlHighlightTarget.val
    discard vm.viewport.val
    discard vm.agentControlApproval.val
    discard vm.workspaceEditStage.val
    discard vm.workspaceEditDiagnostics.val
    discard vm.livePreviewReloadGeneration.val
    discard vm.workspacePermissions.val
    discard vm.sourceAdapterReady.val
    discard vm.platform.val
    discard vm.activeChatId.val
    for session in vm.chats.val:
      discard session.title.val
      discard session.vm.controlConversationId.val
      discard session.vm.connectionState.val
    pollStateDirty = true
  proc register()
  proc pollBrowser()
  proc schedulePoll() =
    if bridge.disposed: return
    let pollCallback = pollBrowser
    {.emit: [bridge.pollTimer, " = setTimeout(", pollCallback, ", 200);"].}
  proc register() =
    if registering or bridge.disposed: return
    registering = true
    pollStateDirty = false
    var params = %* {"workspace": vm.workspaceId}
    # Name the identity this tab leaves, with its credential, so the server
    # retires it even if the fire-and-forget disconnect was lost. Kept on every
    # retry until a registration succeeds and replaces it.
    if bridge.browserToken.len > 0 and bridge.scopeJson.len > 0:
      var replaces = bridge.scope()
      replaces["browserToken"] = %bridge.browserToken
      params["replaces"] = replaces
    let jsParams = jsonNodeToJs(params)
    let jsState = vm.controlSnapshotJs()
    {.emit: [jsParams, ".state = ", jsState, ";"].}
    bridge.fetchRpcJs("editor.register", jsParams,
      proc(reply: JsonNode) =
        registering = false
        let registration = reply{"result"}
        if registration == nil or registration.kind != JObject:
          pollStateDirty = true
          schedulePoll()
          return
        bridge.browserToken = registration{"browserToken"}.getStr()
        bridge.scopeJson = $(%* {"workspace": registration["workspace"],
          "instance": registration["instance"], "epoch": registration["epoch"]})
        vm.controlInstanceId = registration{"instance"}.getStr()
        # A new connection is a new target identity. Pending work from the old
        # connection may never apply in a replacement tab or connection epoch.
        vm.controlOperations.clear()
        bridge.acked.clear()
        vm.controlActivity.val = @[]
        bridge.connected = true
        vm.controlConnected = true
        if bridge.onRegistered != nil:
          let cb = bridge.onRegistered
          bridge.onRegistered = nil
          cb()
        schedulePoll())
  proc pollBrowser() =
    if bridge.disposed: return
    if bridge.connected and bridge.scope(){"workspace"}.getStr() != vm.workspaceId:
      bridge.fetchRpc("editor.disconnect", bridge.scope(), proc(reply: JsonNode) = discard)
      bridge.connected = false
      vm.controlConnected = false
      pollStateDirty = true
    if not bridge.connected:
      register()
      return
    let jsParams = jsonNodeToJs(bridge.scope())
    let sentState = pollStateDirty
    if sentState:
      pollStateDirty = false
      let jsState = untrack(proc(): JsObject = vm.controlSnapshotJs())
      {.emit: [jsParams, ".state = ", jsState, ";"].}
    bridge.fetchRpcJs("editor.poll", jsParams, proc(reply: JsonNode) =
      if reply{"result"} == nil:
        # A transport loss preserves this mounted tab's identity and provider
        # scope. An authenticated poll can renew its expired lease. A real RPC
        # rejection still revokes this binding and registers a replacement.
        if sentState: pollStateDirty = true
        if reply != nil and reply{"error"} != nil: bridge.connected = false
        vm.controlConnected = false
        schedulePoll()
        return
      vm.controlConnected = true
      for operation in reply{"result", "commands"}:
        consumeDelivery(operation)
      schedulePoll())
  createEffect proc() =
    for operation in vm.controlActivity.val:
      if operation{"status"}.getStr() in ["applied", "failed", "rejected"]:
        bridge.acknowledge(operation)
  proc unload() =
    if bridge.disposed: return
    bridge.disposed = true
    let cleanupShell = root
    {.emit: ["clearTimeout(", bridge.pollTimer, "); for (const cleanup of ", cleanupShell,
      ".__isonimControlCleanups || []) cleanup();", cleanupShell, ".__isonimControlCleanups = [];"].}
    if bridge.connected:
      bridge.fetchRpc("editor.disconnect", bridge.scope(), proc(reply: JsonNode) = discard)
      bridge.connected = false
      vm.controlConnected = false
    vm.controlConnected = false
    var conversations: seq[string]
    for operation in vm.controlActivity.val:
      let conversation = operation{"request", "conversation"}.getStr()
      if conversation notin conversations: conversations.add conversation
    for conversation in conversations: vm.revokeControlConversation(conversation)
  let unloadCallback = unload
  {.emit: ["""
    window.addEventListener('pagehide',""", unloadCallback, """);
    const disconnectObserver = new MutationObserver(function(){
      if (!""", root, """.isConnected) """, unloadCallback, """();
    });
    disconnectObserver.observe(document.documentElement,{childList:true,subtree:true});
    """, root, """.__isonimControlCleanups.push(function(){
      window.removeEventListener('pagehide',""", unloadCallback, """);
      disconnectObserver.disconnect();
    });
  """].}
  onCleanup(unload)
  register()
