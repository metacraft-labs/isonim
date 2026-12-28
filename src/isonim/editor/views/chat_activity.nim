## Thin conversation view over the opt-in renderer-free nim-agents reducer.
## Markdown is a safe block subset: headings, lists, fenced code and paragraphs.
## Content is always DOM text, never evaluated HTML or navigation markup.
import isonim/core/large_text
import std/[strutils, tables]
import nim_agents
import nim_agents/activity
import nim_agents/activity_presentation
import isonim/core/[signals, computation, owner]
import isonim/editor/viewmodels
import ./chat_theme

type
  ChatMarkdownBlock* = object
    kind*, text*, language*: string
    route*, story*, device*, subtitle*: string

proc escapeInlineHtml(s: string): string =
  result = newStringOfCap(s.len)
  for ch in s:
    case ch
    of '&': result.add "&amp;"
    of '<': result.add "&lt;"
    of '>': result.add "&gt;"
    of '"': result.add "&quot;"
    else: result.add ch

proc renderInlineMarkdownHtml*(raw: string): string =
  ## Safely render inline `code` and **bold** spans after HTML-escaping all text.
  var i = 0
  let n = raw.len
  result = newStringOfCap(n + 32)
  while i < n:
    if raw[i] == '`':
      let closePos = raw.find('`', i + 1)
      if closePos > i + 1:
        result.add "<code style=\"font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11px;padding:1px 5px;border-radius:4px;background:var(--isonim-accent-pill-bg, #FCEEB0);color:var(--isonim-accent-pill-ink, #775403);white-space:nowrap\">"
        result.addLarge escapeInlineHtml(raw[i + 1 ..< closePos])
        result.add "</code>"
        i = closePos + 1
        continue
    if i + 1 < n and raw[i] == '*' and raw[i + 1] == '*':
      let closePos = raw.find("**", i + 2)
      if closePos > i + 2:
        result.add "<strong style=\"font-weight:600;color:var(--isonim-text-primary, #1D1C1A)\">"
        result.addLarge escapeInlineHtml(raw[i + 2 ..< closePos])
        result.add "</strong>"
        i = closePos + 2
        continue
    case raw[i]
    of '&': result.add "&amp;"
    of '<': result.add "&lt;"
    of '>': result.add "&gt;"
    of '"': result.add "&quot;"
    else: result.add raw[i]
    inc i

proc safeWalkthroughVideoSrc*(raw: string): string =
  ## Allow only same-origin `/artifacts/*.mp4` paths with safe filename bytes.
  let trimmed = raw.strip()
  if not trimmed.startsWith("/artifacts/") or not trimmed.endsWith(".mp4"):
    return ""
  if ".." in trimmed or "//" in trimmed or "\\" in trimmed:
    return ""
  let rel = trimmed["/artifacts/".len .. ^1]
  if rel.len <= ".mp4".len or rel.startsWith("/") or rel.startsWith("."):
    return ""
  for ch in rel:
    if ch notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.', '/'}:
      return ""
  trimmed

proc parseVideoBlock(codeLines: seq[string]): tuple[ok: bool; src, caption: string] =
  var src = ""
  var caption = "App Walkthrough"
  for rawLine in codeLines:
    let line = rawLine.strip()
    if line.len == 0: continue
    if src.len == 0:
      if line.toLowerAscii().startsWith("src:"):
        src = safeWalkthroughVideoSrc(line[4 .. ^1])
      else:
        src = safeWalkthroughVideoSrc(line)
      if src.len == 0:
        return (false, "", "")
    elif line.toLowerAscii().startsWith("title:"):
      let t = line[6 .. ^1].strip()
      if t.len > 0: caption = t
    elif line.toLowerAscii().startsWith("caption:"):
      let t = line[8 .. ^1].strip()
      if t.len > 0: caption = t
  (src.len > 0, src, caption)

proc safeScreenRoute*(raw: string): string =
  ## Allow only safe relative app routes like `/` or `/admin` or `/orders/today`.
  let trimmed = raw.strip()
  if not trimmed.startsWith("/"):
    return ""
  if ".." in trimmed or "//" in trimmed or "\\" in trimmed or ":" in trimmed:
    return ""
  for ch in trimmed:
    if ch notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '/', '.'}:
      return ""
  trimmed

proc safeScreenDevice*(raw: string): string =
  case raw.strip().toLowerAscii()
  of "mobile", "phone": "phone"
  of "phone-sm", "phonesm": "phone-sm"
  of "phone-xl", "phonexl": "phone-xl"
  of "tablet": "tablet"
  of "laptop": "laptop"
  of "desktop": "desktop"
  of "wide": "wide"
  of "ultrawide": "ultrawide"
  else: ""

proc parseScreenBlock(codeLines: seq[string]): tuple[ok: bool; title, route, story, device, subtitle: string] =
  var title, route, story, device, subtitle = ""
  for rawLine in codeLines:
    let line = rawLine.strip()
    if line.len == 0: continue
    let lower = line.toLowerAscii()
    if lower.startsWith("route:"):
      route = safeScreenRoute(line[6 .. ^1])
      if route.len == 0: return (false, "", "", "", "", "")
    elif lower.startsWith("story:"):
      story = line[6 .. ^1].strip()
    elif lower.startsWith("device:") or lower.startsWith("viewport:"):
      let colon = line.find(':')
      device = safeScreenDevice(line[colon + 1 .. ^1])
    elif lower.startsWith("title:") or lower.startsWith("label:"):
      let colon = line.find(':')
      title = line[colon + 1 .. ^1].strip()
    elif lower.startsWith("subtitle:") or lower.startsWith("description:"):
      let colon = line.find(':')
      subtitle = line[colon + 1 .. ^1].strip()
    elif route.len == 0 and line.startsWith("/"):
      route = safeScreenRoute(line)
      if route.len == 0: return (false, "", "", "", "", "")
  if route.len == 0 and story.len == 0:
    return (false, "", "", "", "", "")
  if title.len == 0:
    title = if story.len > 0: story else: "Open " & route
  (true, title, route, story, device, subtitle)

proc parseInlineScreenLink*(rawLine: string): tuple[ok: bool; title, route, story, device: string] =
  ## Parse a standalone markdown screen link such as:
  ##   [Open Counter Admin (/admin)](isonim-screen:///admin?device=mobile)
  let line = rawLine.strip()
  if not line.startsWith("[") or not line.endsWith(")"):
    return (false, "", "", "", "")
  let sep = line.find("](isonim-screen://")
  if sep <= 1:
    return (false, "", "", "", "")
  let label = line[1 ..< sep].strip()
  let target = line[sep + "](isonim-screen://".len .. ^2].strip()
  if label.len == 0 or target.len == 0:
    return (false, "", "", "", "")
  var pathPart = target
  var queryPart = ""
  let qPos = target.find('?')
  if qPos >= 0:
    pathPart = target[0 ..< qPos]
    queryPart = target[qPos + 1 .. ^1]
  let route = safeScreenRoute(pathPart)
  if route.len == 0:
    return (false, "", "", "", "")
  var device = ""
  var story = ""
  if queryPart.len > 0:
    for pair in queryPart.split('&'):
      let eq = pair.find('=')
      if eq <= 0: continue
      let k = pair[0 ..< eq].strip().toLowerAscii()
      let v = pair[eq + 1 .. ^1].strip().replace("%20", " ").replace("+", " ")
      if k in ["device", "viewport"]:
        device = safeScreenDevice(v)
      elif k == "story":
        story = v
  (true, label, route, story, device)

proc chatMarkdownBlocks*(text: string): seq[ChatMarkdownBlock] =
  var fenced = false
  var codeLines: seq[string]
  var language = ""
  for line in text.splitLines():
    if line.startsWith("```"):
      if fenced:
        if language.toLowerAscii() == "video":
          let parsed = parseVideoBlock(codeLines)
          if parsed.ok:
            result.add ChatMarkdownBlock(kind: "video", text: parsed.src, language: parsed.caption)
          else:
            result.add ChatMarkdownBlock(kind: "code", text: codeLines.joinLarge("\n"), language: language)
        elif language.toLowerAscii() == "screen":
          let parsed = parseScreenBlock(codeLines)
          if parsed.ok:
            result.add ChatMarkdownBlock(
              kind: "screen", text: parsed.title, language: parsed.device,
              route: parsed.route, story: parsed.story, device: parsed.device, subtitle: parsed.subtitle)
          else:
            result.add ChatMarkdownBlock(kind: "code", text: codeLines.joinLarge("\n"), language: language)
        else:
          result.add ChatMarkdownBlock(kind: "code", text: codeLines.joinLarge("\n"), language: language)
        codeLines.setLen(0)
      else: language = line[3 .. ^1].strip()
      fenced = not fenced
    elif fenced:
      codeLines.add line
    elif line.strip.len > 0:
      let inlineScreen = parseInlineScreenLink(line)
      if inlineScreen.ok:
        result.add ChatMarkdownBlock(
          kind: "screen", text: inlineScreen.title, language: inlineScreen.device,
          route: inlineScreen.route, story: inlineScreen.story, device: inlineScreen.device)
        continue
      var kind = "paragraph"
      var value = line
      if line.startsWith("### "): kind = "heading"; value = line[4 .. ^1]
      elif line.startsWith("## "): kind = "heading"; value = line[3 .. ^1]
      elif line.startsWith("# "): kind = "heading"; value = line[2 .. ^1]
      elif line.len > 2 and line[0] in {'0'..'9'} and ". " in line:
        kind = "list"
      elif line.startsWith("- ") or line.startsWith("* "):
        kind = "list"; value = "• " & line[2 .. ^1]
      result.add ChatMarkdownBlock(kind: kind, text: value)
  if fenced: result.add ChatMarkdownBlock(kind: "code", text: codeLines.joinLarge("\n"), language: language)

proc activityTitle*(entry: ActivityEntry): string =
  if entry.role == arUser: return "You"
  if entry.role == arAssistant: return "Assistant"
  case entry.kind
  of aekToolCall, aekToolCallUpdate:
    if entry.title.len > 0: entry.title else: "Tool"
  of aekThoughtChunk: "Thinking"
  of aekPlan: "Plan"
  of aekFileEdit: "File change · " & entry.data.filePath
  of aekDiff: "Diff · " & entry.data.filePath
  of aekMilestoneProgress: "Progress"
  of aekWorkspaceReady: "Workspace ready"
  of aekDelivery: "Delivery"
  of aekReview: "Review · " & entry.data.reviewSeverity
  of aekLlmRequest: "Model request"
  of aekSubAgent: "Sub-agent"
  of aekError: "Error"
  of aekCancelled: "Turn stopped"
  of aekCompleted: "Turn complete"
  of aekConnection: "Session"
  of aekStatus:
    case entry.data.sourceType
    of "turn_complete": "Tool phase complete"
    of "file_read": "File read"
    of "delegation": "Delegation"
    of "orchestration": "Orchestration"
    of "context_files": "Context files"
    of "fleet_fence": "Workspace synchronization"
    of "fleet_host": "Host execution"
    of "session_started": "Session started"
    of "session_awaiting_input": "Waiting for input"
    of "session_resumed": "Session resumed"
    of "session_ended": "Session ended"
    of "proxy_credential_rotated": "Provider access recovered"
    of "proxy_rate_limit_absorbed": "Provider throttling recovered"
    of "dispatcher_restarted": "Agent restarted"
    of "anti_halting_resume_confirmed": "Agent progress resumed"
    of "session_leadership_migrated": "Session moved to another executor"
    of "agent_question": "Agent question"
    of "participant": "Participant activity"
    of "context_injection": "Session context"
    of "login_required": "Provider login required"
    of "link_spans": "Source references"
    else:
      if entry.data.sourceType.len > 0: "Session activity · " & entry.data.sourceType else: "Activity"
  of aekMessageChunk: "Assistant"

proc activityAvailability*(entry: ActivityEntry): string =
  # Availability belongs to the editor view, not shared provider semantics.
  # This notice concerns the correlated request; ordinary chat remains available
  # under its existing turn/session admission rules. Harbor owns the durable
  # LOGIN REQUIRED card in WebUI task details/Inbox; the editor has no viewer
  # endpoint contract and never exposes the event's opaque login surface.
  if entry.kind == aekStatus:
    if entry.data.sourceType == "login_required":
      return "Open the matching LOGIN REQUIRED card in Agent Harbor WebUI task details or Inbox, if available. This editor cannot open sign-in. If you cannot access Harbor, ask this editor's operator to open the request." &
        (if entry.data.question.len > 0: " This editor cannot answer this request." else: "")
    if entry.data.question.len > 0: return "This editor cannot answer this request."
    if entry.data.sourceType == "session_awaiting_input":
      return "Waiting for input. This editor cannot respond to this request."

proc detailContent(entry: ActivityEntry): string =
  let event = entry.data
  case entry.kind
  of aekFileEdit: "+" & $event.linesAdded & " / −" & $event.linesRemoved & " lines"
  of aekMilestoneProgress:
    if event.milestoneTotal > 0: $event.milestoneCompleted & " / " & $event.milestoneTotal else: ""
  of aekWorkspaceReady: event.workspacePath
  of aekReview: event.filePath & (if event.line > 0: ":" & $event.line else: "")
  of aekLlmRequest:
    event.model & (if event.hasUsage:
      " · " & (if event.inputTokens >= 0: $event.inputTokens else: "unknown") & " input / " &
      (if event.outputTokens >= 0: $event.outputTokens else: "unknown") & " output tokens" &
      (if event.usageSource.len > 0: " · " & event.usageSource else: "") else: "")
  of aekStatus:
    if event.question.len > 0: "This editor cannot answer this request."
    elif event.sourceType == "login_required": "Open the matching LOGIN REQUIRED card in Agent Harbor WebUI task details or Inbox, if available. This editor cannot open sign-in. If you cannot access Harbor, ask this editor's operator to open the request."
    elif event.sourceType == "session_awaiting_input": "Waiting for input. This editor cannot respond to this request."
    elif event.presentationFields.len == 0: event.sourceType
    else: ""
  else:
    if entry.role == arActivity and entry.text.len > 500:
      entry.detail & (if entry.detail.len > 0: "\n\n" else: "") & entry.text
    else: entry.detail

proc activityDetail*(entry: ActivityEntry): string =
  result = detailContent(entry)
  for field in entry.data.presentationFields:
    if result.len > 0: result.add '\n'
    result.add field.name.replace("_", " ") & ": " & field.value

proc activityBody(entry: ActivityEntry): string =
  if entry.role == arActivity and entry.text.len > 500:
    entry.text[0 ..< 240] & "…"
  else: entry.text

proc updateStableText[R, E](r: R; node: E; value: string) =
  when defined(js) and compiles(node.ownerDocument):
    let browserText = cstring(value)
    # Appending streaming content must preserve an existing selection. Updating
    # the same Text node, rather than replacing its subtree, preserves ranges.
    {.emit: ["""
      (function(el, text) {
        if (!el.firstChild) el.appendChild(el.ownerDocument.createTextNode(text));
        else if (el.firstChild.nodeType === 3 && el.childNodes.length === 1) {
          const old = el.firstChild.data;
          if (old === text) return;
          let common = 0;
          while (common < old.length && common < text.length && old[common] === text[common]) common++;
          el.firstChild.replaceData(common, old.length - common, text.slice(common));
        } else el.textContent = text;
      })(""", node, ",", browserText, ");"].}
  else: r.setTextContent(node, value)

proc renderActivityTimeline*[R, E](r: R; host: E; chat: AgentChatVM;
    onOpenScreen: proc(route, storyId, device: string) = nil) =
  type Reader = ref object
    alive, opened: bool
    entry: string
    index: int
    trigger, overlay, content, closeButton, title: E
  let reader = Reader(alive: true)
  reader.overlay = r.createElement("dialog")
  r.setAttribute(reader.overlay, "data-chat-code-reader", "true")
  r.setAttribute(reader.overlay, "role", "dialog")
  r.setAttribute(reader.overlay, "aria-modal", "true")
  r.setAttribute(reader.overlay, "aria-label", "Expanded code")
  for (key, value) in [("display", "none"), ("position", "fixed"),
      ("inset", "48px 24px 120px"), ("z-index", "60"),
      ("margin", "0"), ("width", "calc(100vw - 48px)"),
      ("height", "calc(100vh - 168px)"), ("max-width", "none"), ("max-height", "none"),
      ("box-sizing", "border-box"), ("padding", "20px"),
      ("background-color", bgSidebar), ("border", "1px solid " & border),
      ("border-radius", "10px"), ("box-shadow", "var(--isonim-shadow-popover, 0 16px 40px rgba(29,28,26,0.14))"),
      ("flex-direction", "column"), ("gap", "12px"), ("color", textPrimary)]:
    r.setStyle(reader.overlay, key, value)
  let header = r.createElement("div")
  r.setStyle(header, "display", "flex")
  r.setStyle(header, "justify-content", "space-between")
  r.setStyle(header, "align-items", "center")
  let title = r.createElement("strong")
  reader.title = title
  r.setTextContent(title, "Expanded code")
  r.appendChild(header, title)
  reader.closeButton = r.createElement("button")
  r.setAttribute(reader.closeButton, "type", "button")
  r.setAttribute(reader.closeButton, "data-chat-code-close", "true")
  r.setTextContent(reader.closeButton, "Close code")
  for (key, value) in [("color", textPrimary), ("background-color", bgInput),
      ("border", "1px solid " & border), ("border-radius", "5px"),
      ("padding", "8px 12px"), ("cursor", "pointer")]:
    r.setStyle(reader.closeButton, key, value)
  r.appendChild(header, reader.closeButton)
  r.appendChild(reader.overlay, header)
  reader.content = r.createElement("pre")
  r.setAttribute(reader.content, "data-chat-code-expanded-text", "true")
  r.setAttribute(reader.content, "tabindex", "0")
  for (key, value) in [("margin", "0"), ("padding", "16px"),
      ("white-space", "pre-wrap"), ("overflow-wrap", "anywhere"),
      ("overflow", "auto"), ("min-height", "0"), ("flex", "1"),
      ("font-family", "ui-monospace, monospace"), ("font-size", "14px"),
      ("line-height", "1.65"), ("background-color", bgInput)]:
    r.setStyle(reader.content, key, value)
  r.appendChild(reader.overlay, reader.content)
  r.appendChild(host, reader.overlay)
  proc closeReader(restore: bool) =
    if not reader.alive or not reader.opened: return
    reader.opened = false
    when defined(js) and compiles(reader.overlay.ownerDocument):
      let overlay = reader.overlay
      {.emit: [overlay, ".close();"].}
    r.setStyle(reader.overlay, "display", "none")
    if reader.trigger != default(E):
      r.setAttribute(reader.trigger, "aria-expanded", "false")
      if restore:
        when defined(js) and compiles(reader.trigger.ownerDocument):
          let trigger = reader.trigger
          let container = host
          {.emit: ["""
            (function(trigger,host) {
              const target = trigger.isConnected && trigger.getClientRects().length ? trigger :
                host.closest('.editor-chat')?.querySelector('textarea');
              if (target) target.focus({preventScroll:true});
            })(""", trigger, ",", container, ");"].}
        elif compiles(r.focus(reader.trigger)): r.focus(reader.trigger)
    reader.trigger = default(E)
    reader.entry = ""
    r.updateStableText(reader.content, "")
  r.addEventListener(reader.closeButton, "click", proc() = closeReader(true))
  when defined(js) and compiles(reader.overlay.ownerDocument):
    let overlay = reader.overlay
    let close = reader.closeButton
    {.emit: ["""
      (function(overlay,close) {
        overlay.addEventListener('cancel', function(event) { event.preventDefault(); close.click(); });
        overlay.addEventListener('keydown', function(event) {
          if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close.click(); }
          if (event.key === 'Tab') {
            const targets = [close,overlay.querySelector('[data-chat-code-expanded-text]')];
            const index = targets.indexOf(overlay.ownerDocument.activeElement);
            event.preventDefault(); targets[index < 0 ? (event.shiftKey ? 1 : 0) : (index + 1) % 2].focus();
          }
        });
      })(""", overlay, ",", close, ");"].}
  onCleanup proc() =
    closeReader(false)
    reader.alive = false
    reader.trigger = default(E)
    r.removeChild(host, reader.overlay)
    reader.overlay = default(E)
    reader.content = default(E)
    reader.closeButton = default(E)
    reader.title = default(E)
  type Row = object
    node, title, body, detail, detailText, status, facts, header, availability: E
    factRows, factLabels, factValues: seq[E]
    blocks, expandButtons, videoCards, videoPlayers, videoTitles: seq[E]
    screenCards, screenTitles, screenSubs, screenBadges, screenIcons: seq[E]
    kinds, videoSrcs: seq[string]
    expandInDetail: seq[bool]
  # Retain the registry through render-effect disposal, then release its rows
  # while the owner is still alive. The host's reference release can enter
  # native cycle collection; it must not trace partially destroyed row storage.
  let rows = newTable[string, Row]()
  onCleanup proc() = rows.clear()
  # A fresh activation owns each block index; loop locals are shared in the JS
  # backend and otherwise make every button open the final block.
  proc installScreenLink(btn: E; entryId: string; blockIndex: int) =
    r.addEventListener(btn, "click", proc() =
      if not reader.alive or onOpenScreen == nil: return
      for current in chat.activity.val.entries:
        if current.id != entryId: continue
        let currentBlocks = chatMarkdownBlocks(current.text)
        if blockIndex >= currentBlocks.len or currentBlocks[blockIndex].kind != "screen": return
        let blk = currentBlocks[blockIndex]
        onOpenScreen(blk.route, blk.story, blk.device)
        return
    )
  proc installExpansion(expand: E; entryId: string; blockIndex: int) =
    r.addEventListener(expand, "click", proc() =
      if not reader.alive: return
      if entryId notin rows or blockIndex >= rows[entryId].expandButtons.len or
          rows[entryId].expandButtons[blockIndex] != expand: return
      for current in chat.activity.val.entries:
        if current.id != entryId: continue
        let currentBlocks = chatMarkdownBlocks(current.text)
        if blockIndex >= currentBlocks.len or currentBlocks[blockIndex].kind != "code": return
        closeReader(false)
        reader.entry = entryId
        reader.index = blockIndex
        reader.trigger = expand
        reader.opened = true
        r.updateStableText(reader.content, currentBlocks[blockIndex].text)
        r.updateStableText(reader.title, "Expanded code" & (if currentBlocks[blockIndex].language.len > 0: " · " & currentBlocks[blockIndex].language else: ""))
        r.setAttribute(reader.overlay, "data-chat-code-language", currentBlocks[blockIndex].language)
        r.setAttribute(expand, "aria-expanded", "true")
        r.setStyle(reader.overlay, "display", "flex")
        when defined(js) and compiles(reader.overlay.ownerDocument):
          let overlay = reader.overlay
          let close = reader.closeButton
          {.emit: [overlay, ".showModal();", close, ".focus({preventScroll:true});"].}
        elif compiles(r.focus(reader.closeButton)): r.focus(reader.closeButton)
    )
  createRenderEffect proc() =
    var present = initTable[string, bool]()
    for entry in chat.activity.val.entries:
      present[entry.id] = true
      var row: Row
      if entry.id in rows:
        row = rows[entry.id]
      else:
        row.node = r.createElement("section")
        r.setAttribute(row.node, "data-chat-entry", entry.id)
        r.setAttribute(row.node, "data-chat-role", $entry.role)
        r.setAttribute(row.node, "data-chat-kind", $entry.kind)
        r.setAttribute(row.node, "data-chat-turn", $entry.turn)
        for (key, value) in [("min-width", "0"), ("flex-shrink", "0"),
            ("padding", "10px 12px"), ("border-radius", "8px"),
            ("overflow-wrap", "anywhere"), ("color", textBody),
            ("line-height", "1.65"), ("font-size", "12px")]:
          r.setStyle(row.node, key, value)
        if entry.role == arUser:
          r.setStyle(row.node, "background-color", bgSurface)
          r.setStyle(row.node, "border", "1px solid " & border)
        elif entry.role == arActivity:
          r.setStyle(row.node, "border-left", "2px solid " & border)
        row.header = r.createElement("div")
        r.setStyle(row.header, "display", "flex")
        r.setStyle(row.header, "align-items", "baseline")
        r.setStyle(row.header, "justify-content", "space-between")
        r.setStyle(row.header, "gap", "8px")
        r.appendChild(row.node, row.header)
        row.title = r.createElement("div")
        r.setStyle(row.title, "font-size", "11px")
        r.setStyle(row.title, "font-weight", "600")
        r.setStyle(row.title, "color", textSecondary)
        r.appendChild(row.header, row.title)
        row.status = r.createElement("span")
        r.setAttribute(row.status, "data-chat-activity-status", "true")
        r.setStyle(row.status, "font-size", "10px")
        r.setStyle(row.status, "border-radius", "4px")
        r.setStyle(row.status, "padding", "1px 5px")
        r.setStyle(row.status, "background-color", bgInput)
        r.setStyle(row.status, "color", textSecondary)
        r.appendChild(row.header, row.status)
        row.facts = r.createElement("div")
        r.setAttribute(row.facts, "data-chat-facts", "true")
        r.setStyle(row.facts, "display", "grid")
        r.setStyle(row.facts, "gap", "5px")
        r.setStyle(row.facts, "margin-top", "8px")
        r.appendChild(row.node, row.facts)
        row.body = r.createElement("div")
        r.appendChild(row.node, row.body)
        row.availability = r.createElement("p")
        r.setAttribute(row.availability, "data-chat-availability", "true")
        r.setStyle(row.availability, "margin", "8px 0 0")
        r.setStyle(row.availability, "color", textPrimary)
        r.setStyle(row.availability, "white-space", "pre-wrap")
        r.appendChild(row.node, row.availability)
        row.detail = r.createElement("details")
        let summary = r.createElement("summary")
        r.setTextContent(summary, "Details")
        r.setStyle(summary, "cursor", "pointer")
        r.setStyle(summary, "color", textSecondary)
        r.appendChild(row.detail, summary)
        let content = r.createElement("pre")
        row.detailText = content
        r.setAttribute(content, "data-chat-detail", "true")
        r.setStyle(content, "white-space", "pre-wrap")
        r.setStyle(content, "overflow-wrap", "anywhere")
        r.setStyle(content, "font-size", "11px")
        r.setStyle(content, "max-height", "240px")
        r.setStyle(content, "overflow-y", "auto")
        r.appendChild(row.detail, content)
        r.appendChild(row.node, row.detail)
        r.appendChild(host, row.node)
      r.setAttribute(row.node, "data-chat-source", entry.data.sourceType)
      let presentation = activityPresentation(entry)
      r.setAttribute(row.node, "data-chat-surface", presentation.surface)
      r.setStyle(row.node, "background-color", if entry.role == arUser: bgSurface
        elif entry.role == arActivity: "var(--isonim-bg-activity, #F4F1EA)" else: "transparent")
      # Square human cards keep their border, fill and content while avoiding
      # unstable rounded-border edge rasterization in the pinned renderer.
      # Agent/activity surfaces retain their rounded visual hierarchy.
      r.setStyle(row.node, "border-radius", if entry.role == arUser: "0px" else: "10px")
      r.setStyle(row.node, "border-left-color", if presentation.tone == "error": errorAccent
        elif presentation.tone == "attention": gold
        elif presentation.tone == "success": green else: border)
      for index, fact in presentation.facts:
        if index >= row.factRows.len:
          let factRow = r.createElement("div")
          let label = r.createElement("span")
          let value = r.createElement("span")
          r.setStyle(factRow, "display", "flex")
          r.setStyle(factRow, "align-items", "baseline")
          r.setStyle(factRow, "gap", "8px")
          r.setStyle(factRow, "min-width", "0")
          r.setStyle(label, "color", textSecondary)
          r.setStyle(label, "font-size", "11px")
          r.setStyle(label, "flex-shrink", "0")
          r.setStyle(value, "color", textPrimary)
          r.setStyle(value, "font-size", "11px")
          r.setStyle(value, "overflow-wrap", "anywhere")
          r.setStyle(value, "white-space", "pre-wrap")
          r.setStyle(value, "flex", "1")
          r.setStyle(value, "min-width", "0")
          r.appendChild(factRow, label)
          r.appendChild(factRow, value)
          r.appendChild(row.facts, factRow)
          row.factRows.add factRow
          row.factLabels.add label
          row.factValues.add value
        r.setAttribute(row.factRows[index], "data-chat-fact", fact.label)
        r.updateStableText(row.factLabels[index], fact.label)
        r.updateStableText(row.factValues[index], fact.value)
        r.setStyle(row.factRows[index], "display", "flex")
        r.setStyle(row.factValues[index], "color", if fact.tone == "success": green
          elif fact.tone == "error": textError elif fact.tone == "attention": gold else: textPrimary)
      for index in presentation.facts.len ..< row.factRows.len:
        r.setStyle(row.factRows[index], "display", "none")
      r.setStyle(row.facts, "display", if presentation.facts.len > 0: "grid" else: "none")
      r.updateStableText(row.title, activityTitle(entry))
      r.updateStableText(row.status, presentation.status.replace("_", " "))
      r.setStyle(row.status, "display", if presentation.status.len > 0: "inline-block" else: "none")
      r.setStyle(row.status, "color", if presentation.status in ["failed", "error"] or
        entry.kind == aekError: textError else: textSecondary)
      let availability = activityAvailability(entry)
      r.updateStableText(row.availability, availability)
      r.setStyle(row.availability, "display", if availability.len > 0: "block" else: "none")
      r.setStyle(row.detail, "display", if activityDetail(entry).len > 0: "block" else: "none")
      r.updateStableText(row.detailText, activityDetail(entry))
      # Reader identity/content always comes from the complete safe entry. The
      # compact activity card keeps its existing excerpt; later fenced blocks
      # still get individually labelled controls in Details without expanding
      # the whole card.
      let hideBody = entry.kind == aekPlan and presentation.facts.len > 0
      let blocks = chatMarkdownBlocks(if hideBody: "" else: entry.text)
      let inlineBlocks = chatMarkdownBlocks(if hideBody: "" else: activityBody(entry))
      var codeOrdinal = 0
      for index, item in blocks:
        if item.kind == "code": inc codeOrdinal
        if index >= row.blocks.len:
          let node = r.createElement(if item.kind == "code": "pre" else: "div")
          r.setStyle(node, "white-space", "pre-wrap")
          r.setStyle(node, "overflow-wrap", "anywhere")
          r.setStyle(node, "margin-top", "5px")
          r.setStyle(node, "min-width", "0")
          r.setAttribute(node, "data-chat-markdown", item.kind)
          if item.kind == "code":
            r.setStyle(node, "padding", "9px")
            r.setStyle(node, "background-color", bgInput)
            r.setStyle(node, "border-radius", "6px")
            r.setStyle(node, "font-size", "11px")
          elif item.kind == "heading": r.setStyle(node, "font-weight", "700")
          r.appendChild(row.body, node)
          row.blocks.add node
          row.kinds.add item.kind
          row.expandButtons.add default(E)
          row.expandInDetail.add false
          row.videoCards.add default(E)
          row.videoPlayers.add default(E)
          row.videoTitles.add default(E)
          row.videoSrcs.add ""
          row.screenCards.add default(E)
          row.screenTitles.add default(E)
          row.screenSubs.add default(E)
          row.screenBadges.add default(E)
          row.screenIcons.add default(E)
        if item.kind == "screen" and row.screenCards[index] == default(E):
          let cardBtn = r.createElement("button")
          r.setAttribute(cardBtn, "type", "button")
          r.setAttribute(cardBtn, "data-chat-screen-link", "true")
          for (key, value) in [("margin-top", "8px"), ("width", "100%"),
              ("display", "flex"), ("flex-direction", "column"), ("gap", "8px"),
              ("padding", "10px 12px"), ("border-radius", "10px"),
              ("background-color", "var(--isonim-bg-card, #FCFBF8)"),
              ("border", "1px solid var(--isonim-accent-border, rgba(155, 115, 0, 0.5))"),
              ("box-shadow", "0 4px 14px rgba(29,28,26,0.08)"),
              ("cursor", "pointer"), ("text-align", "left"),
              ("color", textPrimary), ("font-family", "inherit"),
              ("transition", "border-color 0.14s, background-color 0.14s")]:
            r.setStyle(cardBtn, key, value)
          let topRow = r.createElement("div")
          for (key, value) in [("display", "flex"), ("align-items", "center"),
              ("justify-content", "space-between"), ("gap", "8px"), ("width", "100%")]:
            r.setStyle(topRow, key, value)
          let leftWrap = r.createElement("div")
          for (key, value) in [("display", "flex"), ("align-items", "center"),
              ("gap", "8px"), ("min-width", "0"), ("flex", "1")]:
            r.setStyle(leftWrap, key, value)
          let iconBox = r.createElement("span")
          r.setAttribute(iconBox, "aria-hidden", "true")
          for (key, value) in [("width", "26px"), ("height", "26px"),
              ("border-radius", "7px"), ("background-color", "var(--isonim-accent-pill-bg, #FCEEB0)"),
              ("border", "1px solid var(--isonim-accent-border, rgba(155, 115, 0, 0.5))"),
              ("color", "var(--isonim-accent-pill-ink, #775403)"), ("display", "inline-flex"),
              ("align-items", "center"), ("justify-content", "center"),
              ("flex-shrink", "0"), ("font-size", "12px"), ("font-weight", "700")]:
            r.setStyle(iconBox, key, value)
          let titleEl = r.createElement("span")
          r.setAttribute(titleEl, "data-chat-screen-title", "true")
          for (key, value) in [("font-size", "13px"), ("font-weight", "600"),
              ("color", textPrimary), ("line-height", "1.25"),
              ("white-space", "nowrap"), ("overflow", "hidden"),
              ("text-overflow", "ellipsis")]:
            r.setStyle(titleEl, key, value)
          r.appendChild(leftWrap, iconBox)
          r.appendChild(leftWrap, titleEl)
          let badgeEl = r.createElement("span")
          r.setAttribute(badgeEl, "data-chat-screen-device-badge", "true")
          for (key, value) in [("font-size", "9px"), ("font-weight", "700"),
              ("letter-spacing", "0.5px"), ("color", "var(--isonim-accent-pill-ink, #775403)"),
              ("background-color", "var(--isonim-accent-pill-bg, #FCEEB0)"),
              ("padding", "2px 7px"), ("border-radius", "999px"),
              ("white-space", "nowrap"), ("flex-shrink", "0")]:
            r.setStyle(badgeEl, key, value)
          r.appendChild(topRow, leftWrap)
          r.appendChild(topRow, badgeEl)
          let bottomRow = r.createElement("div")
          for (key, value) in [("display", "flex"), ("align-items", "center"),
              ("justify-content", "space-between"), ("gap", "8px"), ("width", "100%"),
              ("padding-top", "6px"), ("border-top", "1px solid " & borderFaint)]:
            r.setStyle(bottomRow, key, value)
          let subEl = r.createElement("span")
          r.setAttribute(subEl, "data-chat-screen-subtitle", "true")
          for (key, value) in [("font-size", "11px"), ("color", textSecondary),
              ("line-height", "1.3"), ("font-family", "ui-monospace, SFMono-Regular, Menlo, monospace"),
              ("white-space", "nowrap"), ("overflow", "hidden"),
              ("text-overflow", "ellipsis"), ("min-width", "0")]:
            r.setStyle(subEl, key, value)
          let arrowEl = r.createElement("span")
          r.setTextContent(arrowEl, "Open →")
          for (key, value) in [("font-size", "11px"), ("font-weight", "600"),
              ("color", "var(--isonim-accent-hot, #775403)"), ("white-space", "nowrap"), ("flex-shrink", "0")]:
            r.setStyle(arrowEl, key, value)
          r.appendChild(bottomRow, subEl)
          r.appendChild(bottomRow, arrowEl)
          r.appendChild(cardBtn, topRow)
          r.appendChild(cardBtn, bottomRow)
          if index + 1 < row.blocks.len:
            r.insertBefore(row.body, cardBtn, row.blocks[index + 1])
          else:
            r.appendChild(row.body, cardBtn)
          row.screenCards[index] = cardBtn
          row.screenTitles[index] = titleEl
          row.screenSubs[index] = subEl
          row.screenBadges[index] = badgeEl
          row.screenIcons[index] = iconBox
          installScreenLink(cardBtn, entry.id, index)
        if item.kind == "video" and row.videoCards[index] == default(E):
          let card = r.createElement("div")
          r.setAttribute(card, "data-chat-video-card", "true")
          for (key, value) in [("margin-top", "8px"), ("border-radius", "10px"),
              ("overflow", "hidden"), ("background-color", "var(--isonim-bg-card, #FCFBF8)"),
              ("border", "1px solid " & border),
              ("box-shadow", "0 6px 20px rgba(29,28,26,0.10)")]:
            r.setStyle(card, key, value)
          let vHead = r.createElement("div")
          for (key, value) in [("display", "flex"), ("align-items", "center"),
              ("justify-content", "space-between"), ("gap", "8px"),
              ("padding", "8px 12px"), ("background-color", bgSurface),
              ("border-bottom", "1px solid " & border)]:
            r.setStyle(vHead, key, value)
          let vHeadLeft = r.createElement("div")
          for (key, value) in [("display", "flex"), ("align-items", "center"),
              ("gap", "7px"), ("min-width", "0"), ("flex", "1"), ("overflow", "hidden")]:
            r.setStyle(vHeadLeft, key, value)
          let vDot = r.createElement("span")
          for (key, value) in [("width", "7px"), ("height", "7px"),
              ("border-radius", "999px"), ("background-color", accent),
              ("display", "inline-block"), ("flex-shrink", "0")]:
            r.setStyle(vDot, key, value)
          let vTitle = r.createElement("span")
          r.setAttribute(vTitle, "data-chat-video-title", "true")
          for (key, value) in [("font-size", "11px"), ("font-weight", "600"),
              ("color", textPrimary), ("letter-spacing", "-0.01em"),
              ("white-space", "nowrap"), ("overflow", "hidden"),
              ("text-overflow", "ellipsis"), ("min-width", "0")]:
            r.setStyle(vTitle, key, value)
          r.setTextContent(vTitle, "App Walkthrough")
          r.appendChild(vHeadLeft, vDot)
          r.appendChild(vHeadLeft, vTitle)
          let vBadge = r.createElement("span")
          r.setTextContent(vBadge, "TOUR")
          for (key, value) in [("font-size", "9px"), ("font-weight", "600"),
              ("letter-spacing", "0.5px"), ("color", "var(--isonim-accent-pill-ink, #775403)"),
              ("background-color", "var(--isonim-accent-pill-bg, #FCEEB0)"),
              ("padding", "2px 7px"), ("border-radius", "999px"),
              ("white-space", "nowrap"), ("flex-shrink", "0")]:
            r.setStyle(vBadge, key, value)
          r.appendChild(vHead, vHeadLeft)
          r.appendChild(vHead, vBadge)
          let video = r.createElement("video")
          r.setAttribute(video, "data-chat-video-player", "true")
          r.setAttribute(video, "controls", "controls")
          r.setAttribute(video, "playsinline", "playsinline")
          r.setAttribute(video, "preload", "auto")
          for (key, value) in [("display", "block"), ("width", "100%"),
              ("max-height", "260px"), ("background-color", "#0D0E14")]:
            r.setStyle(video, key, value)
          r.appendChild(card, vHead)
          r.appendChild(card, video)
          if index + 1 < row.blocks.len:
            r.insertBefore(row.body, card, row.blocks[index + 1])
          else:
            r.appendChild(row.body, card)
          row.videoCards[index] = card
          row.videoPlayers[index] = video
          row.videoTitles[index] = vTitle
        if item.kind == "code" and row.expandButtons[index] == default(E):
          let expand = r.createElement("button")
          r.setAttribute(expand, "type", "button")
          r.setAttribute(expand, "data-chat-code-expand", $index)
          r.setAttribute(expand, "aria-label", "Expand code block " & $(index + 1))
          r.setAttribute(expand, "aria-haspopup", "dialog")
          r.setAttribute(expand, "aria-expanded", "false")
          r.setTextContent(expand, "Expand code")
          for (key, value) in [("color", textPrimary), ("background-color", bgInput),
              ("border", "1px solid " & border), ("border-radius", "5px"),
              ("padding", "6px 10px"), ("cursor", "pointer"), ("margin-top", "4px"), ("display", "inline-block")]:
            r.setStyle(expand, key, value)
          row.expandInDetail[index] = index >= inlineBlocks.len
          if row.expandInDetail[index]: r.appendChild(row.detail, expand)
          elif index + 1 < row.blocks.len:
            r.insertBefore(row.body, expand, row.blocks[index + 1])
          else: r.appendChild(row.body, expand)
          row.expandButtons[index] = expand
          installExpansion(expand, entry.id, index)
        if item.kind == "code":
          let expand = row.expandButtons[index]
          let inDetail = index >= inlineBlocks.len
          if row.expandInDetail[index] != inDetail:
            r.removeChild(if row.expandInDetail[index]: row.detail else: row.body, expand)
            if inDetail: r.appendChild(row.detail, expand)
            elif index + 1 < row.blocks.len: r.insertBefore(row.body, expand, row.blocks[index + 1])
            else: r.appendChild(row.body, expand)
            row.expandInDetail[index] = inDetail
          let label = "Expand code block " & $codeOrdinal & (if item.language.len > 0: " · " & item.language else: "")
          r.setAttribute(expand, "aria-label", label)
          r.setTextContent(expand, if inDetail: label else: "Expand code")
        r.setAttribute(row.blocks[index], "data-chat-markdown", item.kind)
        r.setAttribute(row.blocks[index], "data-chat-code-language", item.language)
        r.setStyle(row.blocks[index], "font-weight", if item.kind == "heading": "700" else: "400")
        r.setStyle(row.blocks[index], "font-family", if item.kind == "code": "ui-monospace, monospace" else: "inherit")
        r.setStyle(row.blocks[index], "background-color", if item.kind == "code": bgInput else: "transparent")
        r.setStyle(row.blocks[index], "padding", if item.kind == "code": "9px" else: "0")
        if item.kind != "code" and row.expandButtons[index] != default(E):
          r.removeChild(if row.expandInDetail[index]: row.detail else: row.body, row.expandButtons[index])
          row.expandButtons[index] = default(E)
        if reader.opened and reader.entry == entry.id and reader.index == index:
          if item.kind == "code":
            r.updateStableText(reader.content, item.text)
            r.updateStableText(reader.title, "Expanded code" & (if item.language.len > 0: " · " & item.language else: ""))
            r.setAttribute(reader.overlay, "data-chat-code-language", item.language)
          else: closeReader(true)
        row.kinds[index] = item.kind
        if item.kind == "video" and index < inlineBlocks.len:
          r.setStyle(row.blocks[index], "display", "none")
          if row.screenCards[index] != default(E):
            r.setStyle(row.screenCards[index], "display", "none")
          if row.videoCards[index] != default(E):
            r.setStyle(row.videoCards[index], "display", "block")
            r.setAttribute(row.videoCards[index], "data-chat-video-src", item.text)
            let caption = if item.language.len > 0: item.language else: "App Walkthrough"
            r.updateStableText(row.videoTitles[index], caption)
            if row.videoSrcs[index] != item.text:
              row.videoSrcs[index] = item.text
              r.setAttribute(row.videoPlayers[index], "src", item.text)
        elif item.kind == "screen" and index < inlineBlocks.len:
          r.setStyle(row.blocks[index], "display", "none")
          if row.videoCards[index] != default(E):
            r.setStyle(row.videoCards[index], "display", "none")
          if row.screenCards[index] != default(E):
            let cardBtn = row.screenCards[index]
            r.setStyle(cardBtn, "display", "flex")
            r.setAttribute(cardBtn, "data-chat-screen-route", item.route)
            r.setAttribute(cardBtn, "data-chat-screen-story", item.story)
            r.setAttribute(cardBtn, "data-chat-screen-device", item.device)
            let titleText = if item.text.len > 0: item.text else: item.route
            let subText =
              if item.route.len > 0: item.route
              elif item.subtitle.len > 0: item.subtitle
              else: item.story
            let devLabel =
              if item.device.startsWith("phone"): "PHONE"
              elif item.device.len > 0: item.device.toUpperAscii()
              else: "SCREEN"
            r.setAttribute(cardBtn, "aria-label",
              "Open " & titleText & (if item.route.len > 0: " (" & item.route & ")" else: ""))
            r.updateStableText(row.screenTitles[index], titleText)
            r.updateStableText(row.screenSubs[index], subText)
            r.updateStableText(row.screenBadges[index], devLabel)
            when defined(js):
              let iconSvg =
                if item.device.startsWith("phone"):
                  "<svg width=\"15\" height=\"15\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"6\" y=\"2\" width=\"12\" height=\"20\" rx=\"2.5\"/><line x1=\"12\" y1=\"18\" x2=\"12.01\" y2=\"18\"/></svg>"
                else:
                  "<svg width=\"15\" height=\"15\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><rect x=\"2\" y=\"3\" width=\"20\" height=\"14\" rx=\"2\"/><line x1=\"8\" y1=\"21\" x2=\"16\" y2=\"21\"/><line x1=\"12\" y1=\"17\" x2=\"12\" y2=\"21\"/></svg>"
              r.setInnerHtml(row.screenIcons[index], iconSvg)
            else:
              r.updateStableText(row.screenIcons[index],
                if item.device.startsWith("phone"): "Mobile" else: "Screen")
        else:
          if row.videoCards[index] != default(E):
            r.setStyle(row.videoCards[index], "display", "none")
          if row.screenCards[index] != default(E):
            r.setStyle(row.screenCards[index], "display", "none")
          let displayText = if index < inlineBlocks.len: inlineBlocks[index].text else: ""
          when defined(js):
            if item.kind != "code" and ("**" in displayText or "`" in displayText):
              let renderedHtml = renderInlineMarkdownHtml(displayText)
              r.setInnerHtml(row.blocks[index], renderedHtml)
            else:
              r.updateStableText(row.blocks[index], displayText)
          else:
            r.updateStableText(row.blocks[index], displayText)
          r.setStyle(row.blocks[index], "display", if index < inlineBlocks.len: "block" else: "none")
      for index in blocks.len ..< row.blocks.len:
        r.setStyle(row.blocks[index], "display", "none")
        if row.videoCards[index] != default(E):
          r.setStyle(row.videoCards[index], "display", "none")
        if row.screenCards[index] != default(E):
          r.setStyle(row.screenCards[index], "display", "none")
        if row.expandButtons[index] != default(E):
          r.removeChild(if row.expandInDetail[index]: row.detail else: row.body, row.expandButtons[index])
          row.expandButtons[index] = default(E)
        if reader.opened and reader.entry == entry.id and reader.index == index: closeReader(true)
      rows[entry.id] = row

    var removed: seq[string]
    for id, row in tables.pairs(rows):
      if not tables.hasKey(present, id):
        r.removeChild(host, row.node)
        if reader.opened and reader.entry == id: closeReader(true)
        removed.add id
    for id in removed: rows.del(id)
