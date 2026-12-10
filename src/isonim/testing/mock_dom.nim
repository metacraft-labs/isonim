## Mock DOM renderer for testing IsoNim.
##
## Provides MockRenderer that implements the RendererBackend interface
## with an in-memory tree of MockNode objects. Useful for unit testing
## renderer logic without requiring a real browser DOM.

import std/[tables, hashes, strutils]

import ../core/boundary_meter
export boundary_meter

type
  MockNodeKind* = enum
    mnkElement
    mnkText

  MockEvent* = ref object
    ## Test-time stand-in for the browser `Event` object. Carries the
    ## subset of fields handlers commonly read or write — `type`, `target`,
    ## `currentTarget`, plus `defaultPrevented` and `propagationStopped`
    ## that `preventDefault` / `stopPropagation` flip.
    `type`*: string
    target*: MockNode
    currentTarget*: MockNode
    defaultPrevented*: bool
    propagationStopped*: bool
    key*: string
      ## Test-time analogue of ``KeyboardEvent.key`` (e.g. "Escape",
      ## "ArrowLeft"). Empty by default — tests that exercise key-aware
      ## handlers should populate it on a ``MockEvent`` passed to
      ## ``fireEventWith``.
    clientX*, clientY*: float
      ## Pointer position, for handlers that scrub. A drag is a direction
      ## and a distance, and a mock that omitted them could only test that
      ## *something* happened per event -- which is how the property row's
      ## scrub came to add one step per `mousemove` regardless of which way
      ## the pointer went.
    shiftKey*, altKey*, metaKey*, ctrlKey*: bool
      ## Modifiers. Scrub speed and nudge size both depend on them.

  MockNode* = ref object
    id*: int                              ## Unique node ID (for hashing)
    kind*: MockNodeKind
    tag*: string                          ## Element tag name
    text*: string                         ## Text content (for text nodes)
    attributes*: Table[string, string]    ## Element attributes
    styles*: Table[string, string]        ## Style properties
    children*: seq[MockNode]              ## Child nodes
    parent*: MockNode                     ## Parent reference
    eventListeners*: Table[string, seq[proc()]]              ## No-arg handlers
    eventHandlers*: Table[string, seq[proc(ev: MockEvent)]]  ## Event-arg handlers
    pointerHandlers*: Table[string, seq[proc(x, y: float; shift, alt: bool)]]
      ## Handlers registered through `addPointerListener` — the drag API the
      ## views use, so a view can be written once against this renderer and
      ## the browser one.

  MockRenderer* = object
    ## Mock renderer backend for unit testing.

var nextMockNodeId* {.threadvar.}: int
var mockActiveElement* {.threadvar.}: MockNode
  ## Test-time stand-in for `document.activeElement`. Updated by
  ## `r.focus(node)`; cleared when the focused node is detached from
  ## its parent via `removeChild` or `clearChildren`.

# Type alias for the abstract_renderer concept check
type ElementHandle* = MockNode

proc createElement*(r: MockRenderer; tag: string): MockNode =
  noteOp(boCreateElement, 1, tag)
  inc nextMockNodeId
  MockNode(
    id: nextMockNodeId,
    kind: mnkElement, tag: tag,
    attributes: initTable[string, string](),
    styles: initTable[string, string](),
    children: @[],
    eventListeners: initTable[string, seq[proc()]](),
    eventHandlers: initTable[string, seq[proc(ev: MockEvent)]]()
  )

proc createTextNode*(r: MockRenderer; text: string): MockNode =
  noteOp(boCreateTextNode, 1, text)
  inc nextMockNodeId
  MockNode(
    id: nextMockNodeId,
    kind: mnkText, text: text,
    attributes: initTable[string, string](),
    styles: initTable[string, string](),
    eventListeners: initTable[string, seq[proc()]](),
    eventHandlers: initTable[string, seq[proc(ev: MockEvent)]]()
  )

proc appendChild*(r: MockRenderer; parent, child: MockNode) =
  ## Mirrors the browser `Node.appendChild` semantics: if `child` is
  ## already attached (possibly to `parent` at a different index), it is
  ## detached from its current position first, then appended to the end
  ## of `parent.children`. Focus on the moved node survives — real
  ## browsers preserve `document.activeElement` across same-tree moves.
  noteOp(boAppendChild, 2)
  if child.parent != nil:
    let oldParent = child.parent
    var oldIdx = -1
    for i, c in oldParent.children:
      if c == child:
        oldIdx = i
        break
    if oldIdx >= 0:
      oldParent.children.delete(oldIdx)
  child.parent = parent
  parent.children.add(child)

proc insertBefore*(r: MockRenderer; parent, child, reference: MockNode) =
  ## Mirrors the browser `Node.insertBefore(child, reference)` semantics:
  ## if `child` already has a parent (possibly the same `parent`), it is
  ## detached from its current position first, then re-inserted at the
  ## reference's slot. Crucially, this preserves focus — moving a
  ## focused node within its parent does NOT clear `document.activeElement`
  ## in real browsers.
  noteOp(boInsertBefore, 3)
  if child.parent != nil:
    let oldParent = child.parent
    var oldIdx = -1
    for i, c in oldParent.children:
      if c == child:
        oldIdx = i
        break
    if oldIdx >= 0:
      oldParent.children.delete(oldIdx)
  child.parent = parent
  var idx = -1
  for i, c in parent.children:
    if c == reference:
      idx = i
      break
  if idx >= 0:
    parent.children.insert(child, idx)
  else:
    parent.children.add(child)

proc removeChild*(r: MockRenderer; parent, child: MockNode) =
  noteOp(boRemoveChild, 2)
  child.parent = nil
  var idx = -1
  for i, c in parent.children:
    if c == child:
      idx = i
      break
  if idx >= 0:
    parent.children.delete(idx)
  if mockActiveElement == child:
    mockActiveElement = nil

proc focus*(r: MockRenderer; node: MockNode) =
  ## Mark `node` as the focused element in the mock DOM. Mirrors the
  ## browser's `HTMLElement.focus()` API minus the scroll behaviour.
  noteOp(boFocus, 1)
  mockActiveElement = node

proc activeElement*(r: MockRenderer): MockNode =
  ## Returns the currently-focused mock element, or nil.
  mockActiveElement

# ---- Inline style ----
#
# A browser element has ONE inline style, reachable two ways:
# `setAttribute("style", css)` replaces the whole declaration (every property
# set before is gone, `display` included), and `style.setProperty` -- what
# `setStyle` is on the web renderers -- changes one property and rewrites the
# `style` attribute from the result. The mock keeps the two views in
# `MockNode.styles` and `MockNode.attributes["style"]` and holds them in step
# the same way, so a Tier 2 test reads the inline style the browser would show.

proc splitStyleDeclarations(css: string): seq[string] =
  ## `css` split at the `;` that end declarations: one inside a string or
  ## between parentheses (`url("a;b")`) belongs to the value.
  var current = ""
  var depth = 0
  var quote = '\0'
  var i = 0
  while i < css.len:
    let c = css[i]
    if quote != '\0':
      current.add c
      if c == '\\' and i + 1 < css.len:
        inc i
        current.add css[i]
      elif c == quote:
        quote = '\0'
    elif c in {'"', '\''}:
      quote = c
      current.add c
    elif c == '(':
      inc depth
      current.add c
    elif c == ')':
      if depth > 0: dec depth
      current.add c
    elif c == ';' and depth == 0:
      result.add current
      current = ""
    else:
      current.add c
    inc i
  result.add current

proc parseInlineStyle(css: string): seq[(string, string)] =
  ## The `prop: value` declarations of a `style` attribute, in order. Property
  ## names are case-insensitive in CSS and read lowercased, except custom
  ## properties (`--name`), which keep their case. A declaration without a
  ## name or a `:` is dropped, as the browser drops it; a property declared
  ## twice keeps its last value.
  for declaration in splitStyleDeclarations(css):
    let colon = declaration.find(':')
    if colon < 0: continue
    var prop = declaration[0 ..< colon].strip()
    if prop.len == 0: continue
    if not prop.startsWith("--"): prop = prop.toLowerAscii()
    let value = declaration[colon + 1 .. ^1].strip()
    var seen = false
    for entry in result.mitems:
      if entry[0] == prop:
        entry[1] = value
        seen = true
    if not seen:
      result.add (prop, value)

proc serializeInlineStyle(declarations: seq[(string, string)]): string =
  ## The `style` attribute a browser writes back after `style.setProperty`:
  ## `a: b; c: d;`.
  for (prop, value) in declarations:
    if result.len > 0: result.add ' '
    result.add prop & ": " & value & ";"

proc setAttribute*(r: MockRenderer; node: MockNode; name, value: string) =
  ## A `style` attribute replaces the node's inline style: `node.styles`
  ## becomes exactly the declarations of `value`.
  noteOp(boSetAttribute, 1, name, value)
  node.attributes[name] = value
  if name == "value":
    node.text = value
  elif name == "style":
    node.styles.clear()
    for (prop, v) in parseInlineStyle(value):
      node.styles[prop] = v

proc removeAttribute*(r: MockRenderer; node: MockNode; name: string) =
  ## Removing the `style` attribute removes the node's inline style.
  noteOp(boRemoveAttribute, 1, name)
  node.attributes.del(name)
  if name == "style":
    node.styles.clear()

proc setTextContent*(r: MockRenderer; node: MockNode; text: string) =
  noteOp(boSetTextContent, 1, text)
  if node.kind == mnkText:
    node.text = text
  else:
    node.children.setLen(0)
    inc nextMockNodeId
    let textNode = MockNode(id: nextMockNodeId, kind: mnkText, text: text, parent: node,
                            attributes: initTable[string, string](),
                            styles: initTable[string, string](),
                            eventListeners: initTable[string, seq[proc()]](),
                            eventHandlers: initTable[string, seq[proc(ev: MockEvent)]]())
    node.children.add(textNode)

proc setStyle*(r: MockRenderer; node: MockNode; prop, value: string) =
  ## Sets one inline style property and rewrites the `style` attribute to
  ## match, as `style.setProperty` does: the property keeps its place when
  ## the attribute already declares it and is appended otherwise. An empty
  ## value removes the property from the attribute, as `setProperty` does;
  ## `node.styles` records it as given.
  noteOp(boSetStyle, 1, prop, value)
  node.styles[prop] = value
  var declarations = parseInlineStyle(node.attributes.getOrDefault("style"))
  var at = -1
  for i, entry in declarations:
    if entry[0] == prop:
      at = i
      break
  if value.len == 0:
    if at >= 0: declarations.delete(at)
  elif at >= 0:
    declarations[at][1] = value
  else:
    declarations.add (prop, value)
  node.attributes["style"] = serializeInlineStyle(declarations)

proc setInnerHtml*(r: MockRenderer; node: MockNode; html: string) =
  noteOp(boSetInnerHtml, 1, html)
  ## Mock-side stand-in for ``element.innerHTML = ...``. The mock DOM
  ## doesn't parse HTML; we drop the raw string into a single child
  ## text node so ``textContent`` recovers the markup verbatim and
  ## tests can assert on the bytes the production renderer would
  ## inject. Detaches existing children first.
  for c in node.children:
    c.parent = nil
  node.children.setLen(0)
  inc nextMockNodeId
  let textNode = MockNode(id: nextMockNodeId, kind: mnkText, text: html, parent: node,
                          attributes: initTable[string, string](),
                          styles: initTable[string, string](),
                          eventListeners: initTable[string, seq[proc()]](),
                          eventHandlers: initTable[string, seq[proc(ev: MockEvent)]]())
  node.children.add(textNode)
  node.attributes["data-inner-html"] = html

proc appendRawHtml*(r: MockRenderer; parent: MockNode; html: string) =
  ## The mock has no HTML parser, so the fragment is recorded rather than
  ## expanded. Enough to assert that a `raw` node reached the renderer and
  ## with what; a test that needs the parsed tree needs a real DOM.
  let holder = MockNode(kind: mnkText, text: html)
  parent.children.add holder

proc getAttribute*(r: MockRenderer; node: MockNode; name: string): string =
  ## Look up an attribute or return the empty string when absent.
  result = if name in node.attributes: node.attributes[name] else: ""
  # The ANSWER crosses back, so both strings are charged: a host call that
  # reads an attribute pays for the name going out and the value coming in.
  noteOp(boGetAttribute, 1, name, result)

proc addPointerListener*(r: MockRenderer; node: MockNode; event: string;
    handler: proc(x, y: float; shift, alt: bool)) =
  ## Mirror of `DomRenderer.addPointerListener`. `fireEventWith` dispatches
  ## to these using the event's `clientX` / `clientY` / modifiers, so a test
  ## can express a drag as the direction and distance it actually is.
  noteOp(boAddEventListener, 2, event)
  if event notin node.pointerHandlers:
    node.pointerHandlers[event] = @[]
  node.pointerHandlers[event].add(handler)

proc addEventListener*(r: MockRenderer; node: MockNode; event: string; handler: proc()) =
  noteOp(boAddEventListener, 2, event)
  if event notin node.eventListeners:
    node.eventListeners[event] = @[]
  node.eventListeners[event].add(handler)

proc addEventListener*(r: MockRenderer; node: MockNode; event: string;
    handler: proc(ev: MockEvent)) =
  ## Overload accepting an event-receiving handler — mirrors the DOM's
  ## `(ev) => …` form. The DSL picks this overload when the user's handler
  ## takes a single `MockEvent` parameter.
  noteOp(boAddEventListener, 2, event)
  if event notin node.eventHandlers:
    node.eventHandlers[event] = @[]
  node.eventHandlers[event].add(handler)

proc firstChild*(r: MockRenderer; node: MockNode): MockNode =
  noteOp(boFirstChild, 2)
  if node.children.len > 0: node.children[0] else: nil

proc nextSibling*(r: MockRenderer; node: MockNode): MockNode =
  noteOp(boNextSibling, 2)
  if node.parent == nil: return nil
  let siblings = node.parent.children
  for i, c in siblings:
    if c == node and i + 1 < siblings.len:
      return siblings[i + 1]
  return nil

proc isNilNode*(r: MockRenderer; node: MockNode): bool =
  ## Whether `node` is absent: the navigation procs answer nil for "no such
  ## element".
  node.isNil

proc firstElementChild*(r: MockRenderer; node: MockNode): MockNode =
  ## The first ELEMENT child of `node` (text nodes skipped), or nil.
  noteOp(boFirstChild, 2)
  for c in node.children:
    if c.kind == mnkElement:
      return c
  nil

proc nextElementSibling*(r: MockRenderer; node: MockNode): MockNode =
  ## The next ELEMENT sibling of `node`, or nil.
  noteOp(boNextSibling, 2)
  if node.parent == nil:
    return nil
  var seen = false
  for c in node.parent.children:
    if seen and c.kind == mnkElement:
      return c
    if c == node:
      seen = true
  nil

proc setChecked*(r: MockRenderer; node: MockNode; checked: bool) =
  ## A checkbox's state, recorded as its `checked` attribute.
  noteOp(boSetAttribute, 1, "checked", if checked: "true" else: "false")
  node.attributes["checked"] = if checked: "true" else: "false"

proc parentNode*(r: MockRenderer; node: MockNode): MockNode =
  noteOp(boParentNode, 2)
  node.parent

proc clearChildren*(r: MockRenderer; node: MockNode) =
  ## Remove all children from a mock node. A focused child loses the focus,
  ## as with `removeChild`, so the two ways of emptying a node agree.
  noteOp(boClearChildren, 1)
  for c in node.children:
    if mockActiveElement == c:
      mockActiveElement = nil
    c.parent = nil
  node.children.setLen(0)

proc clearEventListeners*(r: MockRenderer; node: MockNode) =
  noteOp(boClearEventListeners, 1)
  ## Remove all event listeners from a mock node.
  node.eventListeners.clear()
  node.eventHandlers.clear()
  node.pointerHandlers.clear()

# ---- Test helpers ----

proc preventDefault*(ev: MockEvent) =
  ## Mark a MockEvent as having `preventDefault()` called on it.
  ev.defaultPrevented = true

proc stopPropagation*(ev: MockEvent) =
  ## Mark a MockEvent as having `stopPropagation()` called on it.
  ev.propagationStopped = true

proc fireEvent*(node: MockNode; event: string) =
  ## Triggers all handlers registered for the given event on a node.
  ## Calls no-arg handlers as-is, and synthesises a fresh MockEvent
  ## (with `target` and `currentTarget` set to `node`) for event-arg ones.
  if event in node.eventListeners:
    for handler in node.eventListeners[event]:
      handler()
  if event in node.eventHandlers:
    let ev = MockEvent(`type`: event, target: node, currentTarget: node)
    for handler in node.eventHandlers[event]:
      handler(ev)

proc fireEventWith*(node: MockNode; event: string; ev: MockEvent) =
  ## Like `fireEvent` but uses a caller-supplied MockEvent so tests can
  ## inspect mutations (e.g. `defaultPrevented`) after dispatch.
  if event in node.eventListeners:
    for handler in node.eventListeners[event]:
      handler()
  if event in node.eventHandlers:
    for handler in node.eventHandlers[event]:
      handler(ev)
  if event in node.pointerHandlers:
    for handler in node.pointerHandlers[event]:
      handler(ev.clientX, ev.clientY, ev.shiftKey, ev.altKey)

proc textContent*(node: MockNode): string =
  ## Returns the concatenated text content of a node and its descendants.
  if node.kind == mnkText:
    return node.text
  for child in node.children:
    result.add(textContent(child))

proc inputValue*(r: MockRenderer; node: MockNode): string =
  result = if "value" in node.attributes: node.attributes["value"] else: node.text
  noteOp(boInputValue, 1, result)

proc setInputValue*(r: MockRenderer; node: MockNode; value: string) =
  noteOp(boSetInputValue, 1, value)
  node.attributes["value"] = value
  node.text = value

proc enableDragScroll*(r: MockRenderer; node: MockNode) =
  node.attributes["data-drag-scroll"] = "enabled"

proc hash*(node: MockNode): Hash =
  ## Hash MockNode by its unique ID (for use as Table key).
  result = hash(node.id)
