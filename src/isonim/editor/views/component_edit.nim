## IsoNim Editor — Component Edit View.
##
## Source-backed component editing: a real project preview iframe on the left
## and a functional inspector on the right.
##
## The inspector itself is the shell's section inspector (`shell.nim`,
## `views/widgets/*`). The older "Manual" inspector body that used to live
## here (`populateInspectorManualBody` and its row/affordance helpers,
## including a Save/Revert header) was never mounted by the current shell
## and has been removed; see the UX-M3 save-pipeline record.

import isonim/editor/views/view_lifecycle
import std/[strutils, math, strformat]

import isonim/core/[signals, computation, owner, batch]
import isonim/dsl/ui
import isonim/editor/viewmodels
import isonim/editor/edit_palette
import isonim/editor/preview_identity
import isonim/editor/selection_reread
import isonim/editor/types
import isonim/editor/views/preview_mount
import isonim/editor/views/widgets/property_commit
import isonim/editor/views/widgets/section_box_model
import isonim/editor/views/scene_graph_walk
import isonim/editor/style_provenance_decode

const
  bgBase = "var(--isonim-bg-base, #F7F5F0)"
  bgPreview = "var(--isonim-bg-preview, #F2EFE9)"

func htmlEscape(value: string): string =
  value.replace("&", "&amp;")
    .replace("<", "&lt;")
    .replace(">", "&gt;")
    .replace("\"", "&quot;")

func previewSchemaKey(selected: ElementRef): string =
  func ownerPrefix(key, property: string): string =
    result = key
    let suffix = "." & property
    while result.endsWith(suffix):
      result = result[0 ..< result.len - suffix.len]
  for prop in selected.properties:
    if prop.name == "padding" and prop.schemaKey.len > 0:
      return ownerPrefix(prop.schemaKey, prop.name)
  if selected.schemaKey.len > 0:
    return ownerPrefix(selected.schemaKey, "padding")
  ""

func previewPadding(selected: ElementRef): string =
  for prop in selected.properties:
    if prop.name == "padding" and prop.value.len > 0:
      return prop.value
  "18px"

func componentEditPreviewDocument(preview: ProjectPreview;
    selected: ElementRef): string =
  if preview.documentHtml.len > 0:
    return preview.documentHtml
  if preview.bodyText.len == 0:
    return ""
  let metadata = preview.metadata
  let title =
    if preview.title.len > 0: preview.title
    else: preview.story.group & " / " & preview.story.name
  let source =
    if metadata.sourceFile.len > 0:
      metadata.sourceFile & ":" & $max(metadata.sourceLine, 1)
    else:
      "preview:" & preview.story.group & ":" & preview.story.name
  let schemaKey = previewSchemaKey(selected)
  let padding = previewPadding(selected)
  """
<!doctype html>
<html>
  <body style="margin:0;padding:24px;background:#F8FAFC;color:#111827;font:14px/1.5 system-ui,sans-serif">
    <article data-testid="component-edit-preview" data-isonim-src="$1" data-isonim-schema-key="$2" style="max-width:420px;border:1px solid #CBD5E1;border-radius:8px;background:white;padding:$3;box-shadow:0 8px 24px rgba(15,23,42,.12)">
      <h1 style="margin:0 0 8px;font-size:20px;line-height:1.2">$4</h1>
      <p style="margin:0;color:#475569">$5</p>
    </article>
  </body>
</html>
""" % [source.htmlEscape, schemaKey.htmlEscape, padding.htmlEscape,
    title.htmlEscape, preview.bodyText.htmlEscape]

const editablePreviewBridgeTemplate = block:
  # The inspector's editable-property list, as a JS array literal. Built from
  # the Nim const rather than typed twice: the bridge reads these off
  # `getComputedStyle` and the editor turns them back into properties, so the
  # two sides drifting would silently empty rows rather than fail.
  var editablePropsJs = "["
  for i, name in inspectorEditableCssProperties:
    if i > 0: editablePropsJs.add ","
    editablePropsJs.add "\"" & name & "\""
  editablePropsJs.add "]"

  let bridge = """
<script>var ISONIM_EDITABLE_PROPS = """ & editablePropsJs & """;</script>
<style id="isonim-editor-selection-paint-style">
  /* Edit Blue (edit_palette.nim): Edit mode's on-canvas accent. */
  :root { """ & editPaletteCssVars & """ }
  /* The selection and hover outlines are drawn by these overlays, each
     placed on its element's border box, and not by the element: an outline
     on the page's own element is a change to its style, so a page
     `transition` on it animated the outline in and delivered `transitionrun`
     and `transitionend` to page code whenever the pointer crossed an element.
     The overlays draw the same outline the element used to (colour, style,
     width, offset), above the page's content. */
  #isonim-editor-selection-outline,
  #isonim-editor-hover-outline {
    position: fixed;
    z-index: 2147483644;
    pointer-events: none;
    box-sizing: border-box;
    margin: 0;
    padding: 0;
    border: 0;
    background: transparent;
  }
  #isonim-editor-selection-outline {
    outline: 2px solid var(--isonim-edit-500);
    outline-offset: 2px;
  }
  #isonim-editor-hover-outline {
    outline: 1px dashed rgba(var(--isonim-edit-500-rgb), .75);
    outline-offset: 3px;
  }
  /* The agent's highlight (`select --highlight` from the editor's control
     CLI), drawn the same way. On an element that also shows the selection
     or hover outline it moves out to 5px, so the indigo ring lies outside
     the blue one rather than on it. */
  #isonim-editor-agent-highlight {
    position: fixed;
    z-index: 2147483644;
    pointer-events: none;
    box-sizing: border-box;
    margin: 0;
    padding: 0;
    border: 0;
    background: transparent;
    outline: 2px solid #818cf8;
    outline-offset: 3px;
  }
  #isonim-editor-agent-highlight[data-beside-outline] {
    outline-offset: 5px;
  }
  /* Every piece of the editor's chrome lives in this one element, added to
     the page's body once, when the bridge starts: showing, moving and hiding
     the chrome adds and removes nothing in the page's own nodes, so a page
     MutationObserver sees no child-list change from a hover or a selection.
     It has no box of its own (`contents`), so the page's layout does not
     see it either. */
  #isonim-editor-chrome {
    display: contents !important;
  }
  /* The editor's chrome lives in the page's document, so the page's own
     rules match it too (`* { transition: all .4s }`): a transition there
     would animate the chrome as it follows the pointer and deliver its
     transition events to the page's listeners on the document. */
  #isonim-editor-selection-outline, #isonim-editor-hover-outline,
  #isonim-editor-agent-highlight, #isonim-editor-hover-label, #isonim-editor-selection-handles,
  #isonim-editor-selection-handles > span, #isonim-editor-selection-breadcrumb,
  #isonim-editor-selection-breadcrumb > span, .isonim-editor-layout-guide {
    transition: none !important;
    animation: none !important;
  }
</style>
<style id="isonim-editor-selection-style">
  #isonim-editor-hover-label {
    position: fixed;
    z-index: 2147483647;
    pointer-events: none;
    padding: 3px 6px;
    border-radius: 4px;
    background: rgba(40,40,40,.96);
    color: #F3F3F3;
    font: 11px/1.3 ui-monospace, SFMono-Regular, Menlo, monospace;
    box-shadow: 0 4px 14px rgba(0,0,0,.3);
    transform: translateY(-100%);
  }
  /* The selection's halo is drawn by this overlay, which sits on the
     element's border box, and not by the element: an `!important`
     box-shadow on the element hid the element's own box-shadow -- the
     property the Effects section's Shadow row and shadow editor edit -- for
     as long as it was selected. */
  #isonim-editor-selection-handles {
    position: fixed;
    z-index: 2147483646;
    pointer-events: none;
    border: 1px solid rgba(var(--isonim-edit-500-rgb), .9);
    box-shadow: 0 0 0 4px rgba(var(--isonim-edit-500-rgb), .22);
  }
  #isonim-editor-selection-handles > span {
    position: absolute;
    width: 7px;
    height: 7px;
    border-radius: 2px;
    background: var(--isonim-edit-500);
    border: 1px solid white;
    pointer-events: auto;
    cursor: ew-resize;
  }
  #isonim-editor-selection-handles > span[data-handle="height"] {
    cursor: ns-resize;
  }
  #isonim-editor-selection-handles > span[data-handle="spacing"] {
    width: 10px;
    height: 10px;
    border-radius: 5px;
    background: var(--isonim-edit-700);
    cursor: ns-resize;
  }
  /* Margin and padding handles: a bar on each side's margin edge (dark
     Edit Blue) and content edge (light Edit Blue with a mid-blue edge, so it
     still shows on a white page). */
  #isonim-editor-selection-handles > span[data-box-handle] {
    width: 16px;
    height: 5px;
    border-radius: 3px;
    cursor: ns-resize;
    outline: none;
  }
  #isonim-editor-selection-handles > span[data-box-handle$="-left"],
  #isonim-editor-selection-handles > span[data-box-handle$="-right"] {
    width: 5px;
    height: 16px;
    cursor: ew-resize;
  }
  #isonim-editor-selection-handles > span[data-box-handle^="margin-"] {
    background: var(--isonim-edit-700);
  }
  #isonim-editor-selection-handles > span[data-box-handle^="padding-"] {
    background: var(--isonim-edit-300);
    box-shadow: inset 0 0 0 1px var(--isonim-edit-600);
  }
  #isonim-editor-selection-handles > span[data-box-handle]:hover,
  #isonim-editor-selection-handles > span[data-box-handle][data-dragging] {
    box-shadow: 0 0 0 2px var(--isonim-edit-900), 0 0 0 4px rgba(255,255,255,.9);
  }
  #isonim-editor-box-drag-message {
    max-width: 280px;
    padding: 3px 6px;
    border-radius: 4px;
    background: rgba(127,29,29,.95);
    color: #FEE2E2;
    font: 11px/1.35 system-ui, sans-serif;
  }
  .isonim-editor-layout-guide {
    position: fixed;
    z-index: 2147483645;
    pointer-events: none;
    font: 10px/1.2 ui-monospace, SFMono-Regular, Menlo, monospace;
    color: var(--isonim-edit-100);
  }
  #isonim-editor-gap-overlay {
    border: 1px dashed var(--isonim-edit-400);
    background: rgba(var(--isonim-edit-500-rgb), .14);
  }
  #isonim-editor-snap-lines {
    border-top: 1px solid var(--isonim-edit-400);
    border-left: 1px solid var(--isonim-edit-400);
  }
  #isonim-editor-spacing-measure {
    padding: 2px 5px;
    border-radius: 3px;
    background: rgba(40,40,40,.96);
  }
  #isonim-editor-selection-breadcrumb {
    position: fixed;
    z-index: 2147483647;
    pointer-events: none;
    display: flex;
    gap: 2px;
    max-width: min(92vw, 360px);
    overflow: hidden;
    padding: 2px;
    border-radius: 4px;
    background: rgba(40,40,40,.96);
    box-shadow: 0 2px 6px rgba(0,0,0,.3);
  }
  #isonim-editor-selection-breadcrumb > span {
    padding: 1px 4px;
    border-radius: 3px;
    background: rgba(51,51,51,.92);
    color: #B4B4B4;
    font: 10px/1.3 ui-monospace, SFMono-Regular, Menlo, monospace;
    white-space: nowrap;
  }
  #isonim-editor-selection-breadcrumb > span:last-child {
    background: var(--isonim-edit-700);
    color: white;
  }
  #isonim-editor-selection-breadcrumb > span[data-drill] {
    background: rgba(255,255,255,.14);
    color: #F3F3F3;
  }
  #isonim-editor-context-menu {
    position: fixed;
    z-index: 2147483647;
    min-width: 186px;
    padding: 5px;
    border: 1px solid #3A3A3A;
    border-radius: 6px;
    background: rgba(40,40,40,.96);
    box-shadow: 0 16px 40px rgba(0,0,0,.3);
    color: #F3F3F3;
    font: 12px/1.35 system-ui, sans-serif;
  }
  #isonim-editor-context-menu button {
    display: block;
    width: 100%;
    padding: 5px 7px;
    border: 0;
    border-radius: 4px;
    background: transparent;
    color: inherit;
    text-align: left;
    font: inherit;
    cursor: pointer;
  }
  #isonim-editor-context-menu button:hover,
  #isonim-editor-context-menu button:focus {
    background: rgba(var(--isonim-edit-500-rgb), .28);
    outline: none;
  }
</style>
<script>
__ISONIM_SCENE_GRAPH_WALK__
</script>
<script>
(function () {
  const fallbackSource = "__ISONIM_SOURCE__";
  const fallbackLine = "__ISONIM_LINE__";
  const editorMode = "__ISONIM_MODE__";
  const bridgeDocument = document;
  // The document this bridge belongs to, as its frame names it
  // (`reportCaptureFault`).
  let bridgeSrcdoc = null;
  try { bridgeSrcdoc = window.frameElement ? window.frameElement.getAttribute('srcdoc') : null; } catch (e) {}
  const bridgeFrame = window.frameElement;
  const parentListeners = [];
  let bridgeDisposed = false;
  let releaseOwner = null;
  // What the selection's last read left out and waits for (`openReread`).
  let openWait = null;
  // Watches the preview's own frame element (see the follow loop below).
  let frameObserver = null;
  function disposeParentBridge() {
    if (bridgeDisposed) return;
    // A document that goes away mid-drag ends the drag without an edit.
    try { cancelHandleDrag(); } catch (error) {}
    bridgeDisposed = true;
    if (openWait) openWait.gone();
    for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel'])
      parent.removeEventListener(type, followPointer, true);
    if (frameObserver) { frameObserver.disconnect(); frameObserver = null; }
    for (const [type, listener] of parentListeners)
      parent.removeEventListener(type, listener);
    parentListeners.length = 0;
    window.removeEventListener('pagehide', disposeParentBridge);
    window.removeEventListener('unload', disposeParentBridge);
    if (releaseOwner) releaseOwner();
    if (bridgeFrame && bridgeFrame.__isonimEmbeddedBridgeCleanup === disposeParentBridge)
      delete bridgeFrame.__isonimEmbeddedBridgeCleanup;
  }
  function bindParent(type, callback) {
    if (bridgeDisposed) return;
    const listener = function (event) {
      if (bridgeDisposed || !bridgeFrame || !bridgeFrame.isConnected ||
          bridgeFrame.__isonimViewDisposed ||
          bridgeFrame.contentDocument !== bridgeDocument) {
        disposeParentBridge(); return;
      }
      if (!bridgeFrame.getClientRects().length ||
          parent.getComputedStyle(bridgeFrame).visibility === 'hidden') return;
      callback(event);
    };
    parentListeners.push([type, listener]);
    parent.addEventListener(type, listener);
  }
  if (bridgeFrame) {
    if (bridgeFrame.__isonimEmbeddedBridgeCleanup)
      bridgeFrame.__isonimEmbeddedBridgeCleanup();
    bridgeFrame.__isonimEmbeddedBridgeCleanup = disposeParentBridge;
    if (parent.__isonimViewCleanup)
      releaseOwner = parent.__isonimViewCleanup(bridgeFrame, disposeParentBridge);
  }
  window.addEventListener('pagehide', disposeParentBridge);
  window.addEventListener('unload', disposeParentBridge);
  const editorIds = new Set([
    'isonim-editor-hover-label',
    'isonim-editor-selection-outline',
    'isonim-editor-hover-outline',
    'isonim-editor-agent-highlight',
    'isonim-editor-frame-probe',
    'isonim-editor-chrome',
    'isonim-editor-selection-handles',
    'isonim-editor-selection-breadcrumb',
    'isonim-editor-gap-overlay',
    'isonim-editor-snap-lines',
    'isonim-editor-spacing-measure',
    'isonim-editor-context-menu',
    'isonim-editor-comment-popup',
    'isonim-editor-box-drag-message',
    'isonim-editor-box-drag-preview'
  ]);
  // Repeat-click drill state. `target` is the element the pointer is
  // actually over (the deepest selectable node under it), `chain` is that
  // element's ancestor stack captured when the drill started, and `index`
  // is how far up `chain` the repeated clicks have walked (-1 = not
  // clicked yet).
  //
  // Two properties matter, and both used to be missing:
  //
  //  * The index is read against the chain it was captured with, never
  //    against a freshly walked one, so it can never end up pointing at an
  //    element from a different chain.
  //  * Nothing here is timed. The drill resets when the pointer moves to a
  //    different element -- not when clicks arrive more than N ms apart and
  //    not when the cursor wobbles by more than N px -- so which element a
  //    click selects depends only on where the pointer is, never on how
  //    fast the user is clicking.
  let drill = { target: null, chain: [], index: -1 };
  let styleClipboard = null;
  // SGR: the element walk is NOT defined here. One definition lives in
  // `scene_graph_walk.nim` and is injected above; this bridge and the
  // editor's parent-side scene-graph reader both instantiate THAT source, so
  // an element's id is the same string on both sides of the iframe boundary.
  // Two hand-matched copies is what made the panel disagree with itself.
  const walk = window.__isonimSceneGraphWalk(document, {
    fallbackSource: fallbackSource,
    fallbackLine: fallbackLine,
    editorIds: editorIds
  });
  const isElement = walk.isElement;
  const isSelectable = walk.isSelectable;
  const stableSelector = walk.stableSelector;
  const parseSource = walk.parseSource;
  const sourceKeyFor = walk.sourceKeyFor;
  const cssPath = walk.cssPath;
  const identityFor = walk.identityFor;
  const ancestorStack = walk.ancestorStack;
  const layerTree = walk.layerTree;
  const schemaKeyFor = walk.schemaKeyFor;
  const labelFor = walk.labelFor;
  function drillRestart(leaf) {
    drill = { target: leaf, chain: ancestorStack(leaf), index: -1 };
    return drill;
  }
  function drillAt(node) {
    const leaf = ancestorStack(node)[0] || null;
    if (!leaf) return null;
    // Restart when the pointer is over a different element, and also when
    // the captured chain has gone stale -- the preview re-renders on its
    // own (hot reload, a reactive update), and a retained index must never
    // resolve against detached nodes.
    if (drill.target !== leaf || !drill.chain.length ||
        !drill.chain[0].isConnected) return drillRestart(leaf);
    return drill;
  }
  function drillPosition(el) {
    // Where `el` sits in the live drill, or -1 when it is not part of it.
    return drill.chain.length > 1 ? drill.chain.indexOf(el) : -1;
  }
  function drillSync(el) {
    // Keep the drill honest about what is actually selected, whichever
    // route selected it (keyboard, scene graph, breadcrumb, restore).
    const at = drill.chain.indexOf(el);
    if (at >= 0) drill.index = at;
    else drill = { target: el, chain: ancestorStack(el), index: 0 };
  }
  function preferredElement(event) {
    const stack = ancestorStack(event.target);
    if (!stack.length) return null;
    if (event.shiftKey) {
      return stack.find((node) => node.hasAttribute('data-isonim-src') || node.hasAttribute('data-testid')) ||
        stack[Math.min(1, stack.length - 1)];
    }
    if (event.metaKey || event.ctrlKey || event.altKey) {
      return stack[Math.min(1, stack.length - 1)];
    }
    const state = drillAt(event.target);
    if (!state) return null;
    // `event.detail === 2` is the second click of a double-click. That
    // click belongs to the dblclick gesture (inline text editing), not to
    // the climb, so the climb does not consume it. Letting both handlers
    // act on it is what made rapid clicking oscillate: the click advanced
    // the climb while the dblclick yanked the selection back to the leaf.
    if (event.detail !== 2) {
      // The climb only ever moves outwards, and stops at the outermost
      // element rather than wrapping back to the leaf. Wrapping would put
      // an unrequested jump from the outermost element to the innermost
      // into the middle of a click burst -- the same "goes berserk" the
      // drill is supposed to avoid. The breadcrumb reports the position so
      // "nothing moved" reads as "you are at the top", not as a dead click.
      state.index = Math.min(state.index + 1, state.chain.length - 1);
    }
    return state.chain[Math.max(state.index, 0)];
  }
  // The element every piece of chrome is added to (see
  // `#isonim-editor-chrome`). Page code that rewrites the body drops it; it
  // is put back, at the end of the body, when the chrome next needs it.
  let chromeContainer = null;
  function chromeRoot() {
    if (!chromeContainer) {
      chromeContainer = document.createElement('div');
      chromeContainer.id = 'isonim-editor-chrome';
    }
    if (chromeContainer.parentNode !== document.body) document.body.appendChild(chromeContainer);
    return chromeContainer;
  }
  chromeRoot();
  // True from a selection until the pointer moves onto another element: the
  // hint is for choosing, and once chosen it would only cover the page's text.
  let hintQuiet = false;
  function ensureHoverLabel() {
    let label = document.getElementById('isonim-editor-hover-label');
    if (!label) {
      label = document.createElement('div');
      label.id = 'isonim-editor-hover-label';
      label.hidden = true;
      // Its text is one text node, rewritten in place (no child-list change).
      label.appendChild(document.createTextNode(''));
      chromeRoot().appendChild(label);
    }
    return label;
  }
  // The selection overlay's margin and padding handles, one per side, named
  // by the longhand each drags (editor spec "Visual box model": "drag
  // handles on canvas for live preview").
  const BOX_HANDLES = ['margin-top', 'margin-right', 'margin-bottom',
    'margin-left', 'padding-top', 'padding-right', 'padding-bottom',
    'padding-left'];
  // One drag of a selection handle at a time. Every handle follows the same
  // contract (editor spec "Planned interaction parity"): the drag holds
  // pointer capture and previews as it moves; releasing commits one edit; a
  // press without movement, Escape, pointer cancellation or a lost capture
  // ends it without one and puts the preview back; and a drag belongs to the
  // element it was started on, so selecting another one discards it.
  let handleDrag = null;
  function cancelHandleDrag() {
    const drag = handleDrag;
    if (!drag) return false;
    drag.cancel();
    return true;
  }
  // The used `width` and `height` of an element in the box they set
  // (`box-sizing`), and how many of the document's pixels one of the
  // element's own CSS pixels covers on each axis: a transform or `zoom` on
  // it or an ancestor scales its border box on screen. `width` is null where
  // it does not apply (https://www.w3.org/TR/CSS2/visudet.html#the-width-property:
  // non-replaced inline boxes, table rows and row groups, and boxes that are
  // not generated); the resolved value there is the computed value, which
  // nothing renders.
  const REPLACED = ['IMG', 'VIDEO', 'CANVAS', 'IFRAME', 'EMBED', 'OBJECT',
    'INPUT', 'TEXTAREA', 'SELECT', 'BUTTON', 'svg'];
  function widthApplies(el, style) {
    const display = style.display;
    if (display === 'none' || display === 'contents') return false;
    if (display === 'inline') return REPLACED.indexOf(el.tagName) >= 0;
    return ['table-row', 'table-row-group', 'table-header-group',
      'table-footer-group'].indexOf(display) < 0;
  }
  function boxSizeFor(el, style) {
    const n = function (name) { return parseFloat(style.getPropertyValue(name)) || 0; };
    // `height` applies where `width` does, apart from table columns.
    const applies = widthApplies(el, style);
    const width = applies ? parseFloat(style.width) : NaN;
    const height = applies ? parseFloat(style.height) : NaN;
    const content = style.boxSizing !== 'border-box';
    const outerW = (isFinite(width) ? width : 0) + (content
      ? n('padding-left') + n('padding-right') + n('border-left-width') + n('border-right-width')
      : 0);
    const outerH = (isFinite(height) ? height : 0) + (content
      ? n('padding-top') + n('padding-bottom') + n('border-top-width') + n('border-bottom-width')
      : 0);
    const rect = el.getBoundingClientRect();
    const ratio = function (shown, own) {
      const r = own > 0 && shown > 0 ? shown / own : 1;
      return isFinite(r) && r > 0 ? r : 1;
    };
    return {
      width: isFinite(width) ? width : null,
      height: isFinite(height) ? height : null,
      scaleX: ratio(rect.width, outerW),
      scaleY: ratio(rect.height, outerH)
    };
  }
  // Why the canvas handles cannot follow the pointer on `el`, or "": the
  // scale above is read from the bounding box, which is the element's own
  // scale only under scale, translate and `zoom`. A rotation, a skew, a
  // mirror or a perspective on it or an ancestor turns or flips its box, and
  // a drag along the screen's axes no longer moves its edges along them.
  function transformRefusal(el) {
    for (let node = el; node && node.nodeType === 1; node = node.parentElement) {
      const style = window.getComputedStyle(node);
      const turned = (style.rotate && style.rotate !== 'none') ||
        (style.scale && style.scale !== 'none' &&
          style.scale.split(/\s+/).some(function (v) { return parseFloat(v) < 0; }));
      let bad = !!turned;
      const t = style.transform;
      if (!bad && t && t !== 'none') {
        const m = (t.match(/\(([^)]*)\)/) || [, ''])[1].split(',').map(parseFloat);
        if (t.indexOf('matrix3d') === 0) {
          // Only scale (0, 5, 10) and translation (12, 13, 14) may be set.
          bad = m.length !== 16 || m[0] <= 0 || m[5] <= 0 ||
            [1, 2, 3, 4, 6, 7, 8, 9, 11].some(function (i) { return Math.abs(m[i]) > 1e-6; });
        } else {
          bad = m.length !== 6 || m[0] <= 0 || m[3] <= 0 ||
            Math.abs(m[1]) > 1e-6 || Math.abs(m[2]) > 1e-6;
        }
      }
      if (bad) return 'The canvas handles cannot follow the pointer on a rotated, ' +
        'skewed or mirrored element; use the inspector fields.';
    }
    return '';
  }
  // Where the selection chrome's fixed-position elements are laid out: their
  // containing block is the viewport, or an ancestor with a transform or a
  // filter (`body { transform: ... }`), which also scales them
  // (https://www.w3.org/TR/css-transforms-1/#containing-block-for-all-descendants).
  // A probe at left/top 0 and 100px square says where that origin lands on
  // screen and how big one of its pixels is.
  //
  // The probe stays in the chrome, so measuring adds and removes nothing.
  let frameProbe = null;
  function fixedFrame() {
    if (!frameProbe) {
      frameProbe = document.createElement('div');
      frameProbe.id = 'isonim-editor-frame-probe';
      frameProbe.setAttribute('aria-hidden', 'true');
      frameProbe.style.cssText = 'position:fixed;left:0;top:0;width:100px;height:100px;' +
        'visibility:hidden;pointer-events:none;margin:0;padding:0;border:0';
    }
    const root = chromeRoot();
    if (frameProbe.parentNode !== root) root.appendChild(frameProbe);
    const r = frameProbe.getBoundingClientRect();
    return {
      x: r.left, y: r.top,
      sx: r.width > 0 ? r.width / 100 : 1,
      sy: r.height > 0 ? r.height / 100 : 1
    };
  }
  // Place a fixed-position `node` at client coordinates (x, y), with a size
  // in client pixels when given.
  function placeFixed(frame, node, x, y, width, height) {
    node.style.left = ((x - frame.x) / frame.sx) + 'px';
    node.style.top = ((y - frame.y) / frame.sy) + 'px';
    if (width !== undefined) node.style.width = (width / frame.sx) + 'px';
    if (height !== undefined) node.style.height = (height / frame.sy) + 'px';
  }
  // The selection and hover outlines: one overlay each, on the border box of
  // the element carrying `data-isonim-selected` / `data-isonim-hovered`,
  // laid out like the selection handles (`fixedFrame`, `placeFixed`), so it
  // follows scroll, resize, a transform or `zoom` as they do. The element
  // itself is not touched. While the pointer is over the selected element
  // only the hover outline shows, as when both were the element's own
  // outline and the hover rule came later.
  // Each overlay is made once and hidden when it has no element, so showing
  // and hiding it adds and removes nothing.
  function outlineNode(id) {
    let node = document.getElementById(id);
    if (!node) {
      node = document.createElement('div');
      node.id = id;
      node.hidden = true;
      node.setAttribute('aria-hidden', 'true');
      chromeRoot().appendChild(node);
    }
    return node;
  }
  function placeOutline(id, el, frame) {
    const node = outlineNode(id);
    if (!el || !el.isConnected || !el.getClientRects().length) {
      node.hidden = true;
      return frame;
    }
    if (!frame) frame = fixedFrame();
    const rect = el.getBoundingClientRect();
    placeFixed(frame, node, rect.left, rect.top, rect.width, rect.height);
    node.hidden = false;
    return frame;
  }
  // The agent's highlight target (`__isonimAgentHighlight`), or null.
  let agentTarget = null;
  function syncOutlines(frame) {
    const selected = document.querySelector('[data-isonim-selected="true"]');
    const hovered = document.querySelector('[data-isonim-hovered="true"]');
    frame = placeOutline('isonim-editor-selection-outline',
      selected && selected !== hovered ? selected : null, frame);
    frame = placeOutline('isonim-editor-hover-outline', hovered, frame);
    placeOutline('isonim-editor-agent-highlight', agentTarget, frame);
    const agent = outlineNode('isonim-editor-agent-highlight');
    const beside = !!agentTarget && (agentTarget === selected || agentTarget === hovered);
    if (beside !== agent.hasAttribute('data-beside-outline')) {
      if (beside) agent.setAttribute('data-beside-outline', '');
      else agent.removeAttribute('data-beside-outline');
    }
    if (selected || hovered || agentTarget) watchChrome();
  }
  // The chrome follows its element wherever the page moves it: a layout
  // shift, a margin, an animation or transition, a transform on an ancestor
  // -- none of which the pointer, a scroll or a resize reports. While an
  // element carries chrome, one requestAnimationFrame loop compares the
  // border boxes it is placed on (and the chrome's containing block) with
  // the last frame's, and places the chrome again when one changed.
  //
  // One loop, never more: `watchHandle` is non-zero for as long as the loop
  // exists, including while a tick runs (-1), so a placement inside the tick
  // (placeHandles -> syncOutlines -> watchChrome) does not start another.
  //
  // It stops when nothing connected is selected, hovered or highlighted, when
  // the bridge is disposed and when the preview's frame is not shown (the
  // resize that shows it again places the chrome and starts it).
  //
  // While the selected element only moves (same size, same containing
  // block, same margins, borders and paddings), the selection chrome already
  // placed is shifted by the distance,
  // and the full placement (computed style, every handle, the guides) runs
  // once, in the first frame it has stopped moving.
  let watchHandle = 0;
  let watchLast = null;
  let watchSettled = true;
  // Where placeHandles last put the selection chrome: the element and its
  // border box, in client pixels.
  let chromePlacedAt = null;
  const SHIFTED_CHROME = ['isonim-editor-selection-handles', 'isonim-editor-gap-overlay',
    'isonim-editor-snap-lines', 'isonim-editor-spacing-measure',
    'isonim-editor-selection-breadcrumb'];
  function frameShown() {
    if (!bridgeFrame) return true;
    try {
      return bridgeFrame.isConnected && bridgeFrame.getClientRects().length > 0 &&
        parent.getComputedStyle(bridgeFrame).visibility !== 'hidden';
    } catch (e) { return true; }
  }
  function chromeTargets() {
    // A highlighted element the page removed is no longer highlighted.
    if (agentTarget && !agentTarget.isConnected) {
      agentTarget = null;
      outlineNode('isonim-editor-agent-highlight').hidden = true;
    }
    const live = function (el) { return el && el.isConnected ? el : null; };
    return [live(window.__isonimSelectedElement),
      live(document.querySelector('[data-isonim-hovered="true"]')), live(agentTarget)];
  }
  // The used margins, borders and paddings the box handles are placed from:
  // a move that changes one of them (an element moved by its own margin)
  // moves those handles relative to the border box, so it is placed in full.
  const SPACING = ['margin', 'border', 'padding'].reduce(function (all, part) {
    return all.concat(['top', 'right', 'bottom', 'left'].map(function (side) {
      return part === 'border' ? 'border-' + side + '-width' : part + '-' + side;
    }));
  }, []);
  function spacingOf(style) {
    return SPACING.map(function (name) { return style.getPropertyValue(name); }).join(' ');
  }
  function boxOf(el) {
    if (!el) return null;
    const r = el.getBoundingClientRect();
    return { left: r.left, top: r.top, width: r.width, height: r.height };
  }
  // Also the selected element's margins, borders and paddings: a change that
  // leaves its border box where it is (padding under border-box) still moves
  // its padding or margin handles.
  function chromeState(targets) {
    return { targets: targets, boxes: targets.map(boxOf), frame: fixedFrame(),
      spacing: targets[0] ? spacingOf(window.getComputedStyle(targets[0])) : '' };
  }
  function sameBox(a, b) {
    return a === b || (!!a && !!b && a.left === b.left && a.top === b.top &&
      a.width === b.width && a.height === b.height);
  }
  function sameState(a, b) {
    return a.targets.every(function (t, i) { return t === b.targets[i]; }) &&
      a.boxes.every(function (box, i) { return sameBox(box, b.boxes[i]); }) &&
      a.frame.x === b.frame.x && a.frame.y === b.frame.y &&
      a.frame.sx === b.frame.sx && a.frame.sy === b.frame.sy && a.spacing === b.spacing;
  }
  function shiftSelectionChrome(dx, dy, frame) {
    SHIFTED_CHROME.forEach(function (id) {
      const node = document.getElementById(id);
      if (!node) return;
      node.style.left = ((parseFloat(node.style.left) || 0) + dx / frame.sx) + 'px';
      node.style.top = ((parseFloat(node.style.top) || 0) + dy / frame.sy) + 'px';
    });
    chromePlacedAt.left += dx;
    chromePlacedAt.top += dy;
  }
  // The outlines from boxes already read this frame (writes only).
  function placeOutlinesAt(state) {
    const selected = state.targets[0], hovered = state.targets[1], agent = state.targets[2];
    const put = function (id, box) {
      const node = outlineNode(id);
      if (!box) { if (!node.hidden) node.hidden = true; return; }
      placeFixed(state.frame, node, box.left, box.top, box.width, box.height);
      if (node.hidden) node.hidden = false;
    };
    put('isonim-editor-selection-outline',
      selected && selected !== hovered ? state.boxes[0] : null);
    put('isonim-editor-hover-outline', hovered ? state.boxes[1] : null);
    put('isonim-editor-agent-highlight', agent ? state.boxes[2] : null);
  }
  function stopWatch() {
    watchHandle = 0;
    watchLast = null;
    watchSettled = true;
  }
  function watchTick() {
    watchHandle = -1;
    if (bridgeDisposed || !frameShown()) { stopWatch(); return; }
    const targets = chromeTargets();
    if (!targets.some(Boolean)) { stopWatch(); return; }
    const now = chromeState(targets);
    const selected = targets[0];
    if (!watchLast || !sameState(watchLast, now)) {
      const placed = chromePlacedAt;
      const box = now.boxes[0];
      if (selected && placed && placed.el === selected && box &&
          box.width === placed.width && box.height === placed.height &&
          now.frame.sx === placed.sx && now.frame.sy === placed.sy &&
          now.frame.x === placed.fx && now.frame.y === placed.fy &&
          now.spacing === placed.spacing) {
        // Moved, not resized: shift what is placed, place the outlines.
        if (box.left !== placed.left || box.top !== placed.top)
          shiftSelectionChrome(box.left - placed.left, box.top - placed.top, now.frame);
        placeOutlinesAt(now);
        watchSettled = false;
        // Placing fixed chrome moves no page box: the boxes just read stand,
        // and are not read again after the writes (that would force layout).
        watchLast = now;
      } else {
        if (selected) placeHandles(selected);
        else syncOutlines();
        watchSettled = true;
        watchLast = chromeState(targets);
      }
    } else if (!watchSettled) {
      // It has stopped moving: the full placement, once.
      if (selected) placeHandles(selected);
      watchSettled = true;
      watchLast = chromeState(targets);
    }
    watchHandle = requestAnimationFrame(watchTick);
  }
  function watchChrome() {
    if (!watchHandle && !bridgeDisposed) watchHandle = requestAnimationFrame(watchTick);
  }
  // The loop stops while the frame is not shown. Showing it again resizes
  // the frame element, which places the chrome and starts the loop.
  if (bridgeFrame) {
    try {
      frameObserver = new parent.ResizeObserver(function () {
        if (bridgeDisposed || !frameShown()) return;
        const selected = window.__isonimSelectedElement;
        if (selected && selected.isConnected) placeHandles(selected);
        else syncOutlines();
      });
      frameObserver.observe(bridgeFrame);
    } catch (e) {}
  }
  // The agent's highlight, set from the editor (`control_browser.nim`):
  // drawn as chrome over `el`, never on it. Null clears it.
  window.__isonimAgentHighlight = function (el) {
    agentTarget = el && el.nodeType === 1 && el.ownerDocument === document ? el : null;
    syncOutlines();
    return agentTarget !== null;
  };
  // The chrome a hover shows, made now: a hover then only moves, shows and
  // hides it.
  ['isonim-editor-selection-outline', 'isonim-editor-hover-outline',
    'isonim-editor-agent-highlight'].forEach(outlineNode);
  ensureHoverLabel();
  fixedFrame();
  // Selection and hover are marked by these attributes wherever they are
  // set (pointer, Layers panel, restore, clear); the outlines follow them.
  new MutationObserver(function () {
    if (!bridgeDisposed) syncOutlines();
  }).observe(document.documentElement, {
    subtree: true, attributes: true,
    attributeFilter: ['data-isonim-selected', 'data-isonim-hovered']
  });
  // The resize handles' axes: the property, its limits, the edge it moves.
  const RESIZE_AXES = {
    width: { min: 'min-width', max: 'max-width', edge: 'right', scale: 'scaleX',
      side: 'right' },
    height: { min: 'min-height', max: 'max-height', edge: 'bottom', scale: 'scaleY',
      side: 'bottom' }
  };
  function inlineSnapshot(el, names) {
    return names.map(function (name) {
      return [name, el.style.getPropertyValue(name), el.style.getPropertyPriority(name)];
    });
  }
  function inlineRestore(el, snapshot) {
    snapshot.forEach(function (entry) {
      if (entry[1]) el.style.setProperty(entry[0], entry[1], entry[2]);
      else el.style.removeProperty(entry[0]);
    });
  }
  // The scroll offsets of the document and of `el`'s scrolled ancestors. A
  // trial size can shorten the page and the browser then clamps an offset;
  // the trials put back what they found.
  function scrollSnapshot(el) {
    const out = [];
    for (let node = el.parentElement; node; node = node.parentElement)
      if (node.scrollTop || node.scrollLeft) out.push([node, node.scrollLeft, node.scrollTop]);
    const root = document.scrollingElement;
    if (root) out.push([root, root.scrollLeft, root.scrollTop]);
    return out;
  }
  function scrollRestore(snapshot) {
    snapshot.forEach(function (entry) {
      if (entry[0].scrollLeft !== entry[1]) entry[0].scrollLeft = entry[1];
      if (entry[0].scrollTop !== entry[2]) entry[0].scrollTop = entry[2];
    });
  }
  // A transition on the size would make the trials and the drag preview read
  // its current value, not the requested one, and would fire transition
  // events into page code. Every handle drag holds `transition: none` inline
  // from the press to its end; `release` puts back the inline transition
  // exactly, after the size it restores has been computed, so nothing
  // animates back.
  const TRANSITION_LONGHANDS = ['transition-property', 'transition-duration',
    'transition-timing-function', 'transition-delay', 'transition-behavior'];
  // Holds nest: a box handle's release that waits for a native project's
  // answer keeps its hold until the answer, and a later drag on the same
  // element holds too. The first hold on an element takes the snapshot, and
  // the last release puts it back.
  const transitionHolds = new WeakMap();
  function holdTransitions(el) {
    let entry = transitionHolds.get(el);
    if (entry) entry.count++;
    else {
      entry = { count: 1, snapshot: inlineSnapshot(el, TRANSITION_LONGHANDS) };
      transitionHolds.set(el, entry);
      el.style.setProperty('transition', 'none', 'important');
    }
    let held = true;
    return {
      release: function () {
        if (!held) return;
        held = false;
        if (--entry.count > 0) return;
        transitionHolds.delete(el);
        void window.getComputedStyle(el).width;
        void window.getComputedStyle(el).height;
        TRANSITION_LONGHANDS.forEach(function (name) { el.style.removeProperty(name); });
        inlineRestore(el, entry.snapshot);
      }
    };
  }
  // What renders when the preview sets `axis` to `px`: its used value and
  // where the edge the handle sits on lands. With `free`, `min-*` and
  // `max-*` are lifted, to tell their clamp from anything else that holds the
  // size; with `important`, the preview's declaration outranks an
  // `!important` one in a style rule. Inline style is left as it was found
  // by the caller (`inlineRestore`): nothing is painted in between.
  function tryAxis(el, axis, px, free, important) {
    const a = RESIZE_AXES[axis];
    el.style.setProperty(axis, px + 'px', important ? 'important' : '');
    if (free) {
      el.style.setProperty(a.min, '0px', 'important');
      el.style.setProperty(a.max, 'none', 'important');
    }
    return {
      used: boxSizeFor(el, window.getComputedStyle(el))[axis],
      edge: el.getBoundingClientRect()[a.edge]
    };
  }
  // Whether ``object`` implements the interface ``name``, whatever realm
  // made its JS wrapper. Chromium gives a DOM object one wrapper, made in
  // the realm that first touches it: an element the editor's own frame
  // reached first (its scene-graph reader walks the preview's document)
  // has the editor's prototypes, and so does what is reached through it --
  // a shadow root its `attachShadow` returns, that root's `getAnimations()`
  // and their CSS transitions, its style sheets' rules. `instanceof` against
  // this realm's constructor misses those, so that a running transition was
  // not seen as one and a value it moves was read mid-flight. The
  // interface's `Symbol.toStringTag` is the same in every realm.
  function isInterface(object, name) {
    try { return Object.prototype.toString.call(object) === '[object ' + name + ']'; } catch (e) { return false; }
  }
  // Why the preview's `axis` does not follow a drag, from what holds it.
  function heldReason(el, axis, start) {
    // A CSS animation of the size overrides every declaration that is not
    // `!important`, the preview's included, and the forced trial below would
    // then name an `!important` rule that does not exist.
    const animations = el.getAnimations ? el.getAnimations().filter(function (an) {
      if (isInterface(an, 'CSSTransition')) return false;
      const effect = an.effect;
      return !!(effect && effect.getKeyframes) && effect.getKeyframes().some(function (k) {
        return Object.prototype.hasOwnProperty.call(k, axis);
      });
    }) : [];
    if (animations.length) return axis + ' does not follow the drag: an animation (' +
      (animations[0].animationName || animations[0].id || 'scripted') + ') decides it.';
    const snapshot = inlineSnapshot(el, [axis, RESIZE_AXES[axis].min, RESIZE_AXES[axis].max]);
    // The forced trial can narrow the page; its offsets are put back at once.
    const putScrollBack = trialScrollKeeper(el);
    let important = false;
    try {
      const forced = tryAxis(el, axis, start + 20, true, true);
      important = Math.abs(forced.used - (start + 20)) < 0.5;
    } finally { inlineRestore(el, snapshot); putScrollBack(); }
    if (important) return axis + ' does not follow the drag: an !important ' +
      axis + ' declaration decides it.';
    const parentStyle = el.parentElement ? window.getComputedStyle(el.parentElement) : null;
    const display = parentStyle ? parentStyle.display : '';
    if (display === 'flex' || display === 'inline-flex') {
      const row = parentStyle.flexDirection.indexOf('row') === 0;
      if (row === (axis === 'width')) return axis + ' does not follow the drag: ' +
        'flex layout decides it (flex: ' + window.getComputedStyle(el).flex + ').';
    }
    if (display === 'grid' || display === 'inline-grid')
      return axis + ' does not follow the drag: grid layout decides it.';
    return axis + ' does not follow the drag: the layout decides it.';
  }
  // A press on a resize handle: where the drag starts and how the edge the
  // handle sits on moves with the property, or why it cannot start.
  //   - The start is the used value in the box the property sets
  //     (https://www.w3.org/TR/css-sizing-3/#box-sizing): the content box for
  //     `content-box`, the border box for `border-box`. The resolved value is
  //     that used value, after `min-*` and `max-*`
  //     (https://www.w3.org/TR/cssom-1/#resolved-values).
  //   - Two trial sizes, 20px either side with `min-*`/`max-*` lifted, say
  //     whether the preview's declaration decides the size at all (an
  //     `!important` rule or flex sizing can hold it) and how far the
  //     handle's edge moves per pixel: 1 for a box laid out from its other
  //     edge, 1/2 for a centred one, 0 for one laid out from this edge,
  //     where the handle cannot follow the pointer.
  //   The trials are synchronous and restored before the browser paints.
  function planResize(el, axis) {
    const style = window.getComputedStyle(el);
    const box = boxSizeFor(el, style);
    if (box[axis] === null)
      return { refusal: axis + ' does not apply to an element with display: ' + style.display + '.' };
    const turned = transformRefusal(el);
    if (turned) return { refusal: turned };
    const a = RESIZE_AXES[axis];
    const start = box[axis];
    const scale = box[a.scale];
    const snapshot = inlineSnapshot(el, [axis, a.min, a.max]);
    const scroll = scrollSnapshot(el);
    const edge0 = el.getBoundingClientRect()[a.edge];
    // A factor outside 0.25..1.05 is not the edge following the size: the
    // trial size moved the element (its line wrapped, as in a full
    // `flex-wrap` row or a line of inline blocks), so the other direction is
    // tried before the press is refused.
    let factor = null;
    let followed = false;
    let pinned = false;
    try {
      [20, -20].forEach(function (d) {
        if (factor !== null || start + d < 0) return;
        const trial = tryAxis(el, axis, start + d, true, false);
        inlineRestore(el, snapshot);
        if (Math.abs(trial.used - (start + d)) >= 0.5) return;
        followed = true;
        const f = (trial.edge - edge0) / (d * scale);
        if (f >= 0.25 && f <= 1.05) factor = f;
        else if (Math.abs(f) < 0.25) pinned = true;
      });
    } finally {
      inlineRestore(el, snapshot);
      scrollRestore(scroll);
    }
    if (factor !== null) return { start: start, scale: scale, factor: factor };
    if (!followed) return { refusal: heldReason(el, axis, start) };
    // In a line that wraps, a larger size can push the element onto the next
    // line and a smaller one pull it back, but not both: the element is at
    // the end of its line, or at the start of one. So a wrap seen one way is
    // decided by the other trial; where that trial cannot run (a size under
    // 20px has no smaller one), only the wrap was seen.
    if (!pinned) return { refusal: 'Resizing moves this element instead of its ' + a.side +
      ' edge (its line wraps). Set ' + axis + ' in the inspector.' };
    return { refusal: 'Resizing does not move the ' + a.side +
      ' edge of this element: its layout places it from that edge. Set ' + axis +
      ' in the inspector.' };
  }
  // The used `min-*` and `max-*` limits of ``axis`` on ``el`` as its
  // document has them when this runs (at rest, inside `planResize`'s
  // `readAtRest`, for the edit; as shown, at a move, for the readout), in
  // pixels whatever their unit:
  // the used size of a trial at 0 and at a size no layout reaches, each
  // counted only where the same trial with the limits lifted takes the
  // size (so flex or grid sizing is not read as a limit). Restored before
  // the browser paints.
  function restLimits(el, axis) {
    const a = RESIZE_AXES[axis];
    const far = 100000;
    const snapshot = inlineSnapshot(el, [axis, a.min, a.max]);
    const putScrollBack = trialScrollKeeper(el);
    const out = { min: 0, max: Infinity };
    try {
      const trial = function (px) {
        const held = tryAxis(el, axis, px, false, false).used;
        inlineRestore(el, snapshot);
        const free = tryAxis(el, axis, px, true, false).used;
        inlineRestore(el, snapshot);
        return Math.abs(free - px) < 0.5 ? held : px;
      };
      const low = trial(0);
      if (low > 0) out.min = low;
      const high = trial(far);
      if (high < far - 0.5) out.max = high;
    } finally {
      inlineRestore(el, snapshot);
      putScrollBack();
    }
    return out;
  }
  // The shadow root ``node`` hosts: its open `shadowRoot`, or the closed
  // one the preview's hook kept when the page attached it
  // (`closedShadowHook`), or null.
  function hostedShadowRoot(node) {
    if (node.shadowRoot) return node.shadowRoot;
    try {
      const kept = window[Symbol.for('isonim.editor.closedShadowRoot')];
      return typeof kept === 'function' ? kept(node) || null : null;
    } catch (e) { return null; }
  }
  // Saves the scroll offsets a trial size on ``el`` can clamp and returns
  // the function that puts them back: the document's and the ancestors'
  // (`scrollSnapshot`), the element's own and those of every scroller
  // inside it, shadow roots included (a closed one the preview's hook kept:
  // `hostedShadowRoot`). At a move nothing else (no hold) would put them
  // back. Called after the trial's inline styles are undone.
  function trialScrollKeeper(el) {
    const scroll = scrollSnapshot(el);
    const inner = [];
    const visit = function (node) {
      if (node.scrollTop || node.scrollLeft) inner.push([node, node.scrollLeft, node.scrollTop]);
      const hosted = hostedShadowRoot(node);
      if (hosted) for (const child of hosted.querySelectorAll('*')) visit(child);
    };
    visit(el);
    for (const node of el.querySelectorAll('*')) visit(node);
    return function () {
      // Put back at once, whatever the page's `scroll-behavior`.
      for (const [node, left, top] of scroll.concat(inner)) {
        if (node.scrollLeft === left && node.scrollTop === top) continue;
        try { node.scrollTo({ left: left, top: top, behavior: 'instant' }); }
        catch (e) { node.scrollLeft = left; node.scrollTop = top; }
      }
    };
  }
  // ``el``'s scale as it is shown now (`boxSizeFor`): what a handle's
  // pointer distance is divided by while it is dragged, so the handle
  // follows the pointer under a state's `zoom` or transform the drag leaves
  // in place, while the values it starts from are read at rest.
  function shownScale(el) {
    return boxSizeFor(el, window.getComputedStyle(el));
  }
  // The used gap the spacing handle starts from, in pixels: a percentage
  // resolves against the content box (column gaps against its width, row
  // gaps against its height, https://www.w3.org/TR/css-align-3/#column-row-gap).
  // The handle drags the gap between the items: the row gap in a column
  // flex container, the column gap otherwise.
  function usedGap(el, style) {
    const column = style.display.indexOf('flex') >= 0 &&
      style.flexDirection.indexOf('column') === 0;
    const text = style.getPropertyValue(column ? 'row-gap' : 'column-gap').trim();
    if (!text || text === 'normal') return 0;
    if (text.slice(-1) !== '%') return parseFloat(text) || 0;
    const n = function (name) { return parseFloat(style.getPropertyValue(name)) || 0; };
    const box = boxSizeFor(el, style);
    const border = style.boxSizing === 'border-box';
    const content = column
      ? (box.height || 0) - (border ? n('padding-top') + n('padding-bottom') +
        n('border-top-width') + n('border-bottom-width') : 0)
      : (box.width || 0) - (border ? n('padding-left') + n('padding-right') +
        n('border-left-width') + n('border-right-width') : 0);
    return (parseFloat(text) || 0) * Math.max(0, content) / 100;
  }
  function startHandleDrag(handleEl, event, gesture) {
    cancelHandleDrag();
    const drag = {
      pointerId: event.pointerId,
      startX: event.clientX,
      startY: event.clientY,
      element: window.__isonimSelectedElement,
      moved: false
    };
    function release() {
      if (handleDrag === drag) handleDrag = null;
      const measure = document.getElementById('isonim-editor-spacing-measure');
      if (measure && !handleDrag) measure.hidden = true;
      window.removeEventListener('pointermove', onMove, true);
      window.removeEventListener('pointerup', onUp, true);
      window.removeEventListener('pointercancel', onLost, true);
      handleEl.removeEventListener('lostpointercapture', onLost);
      handleEl.removeAttribute('data-dragging');
      try {
        if (handleEl.hasPointerCapture(drag.pointerId))
          handleEl.releasePointerCapture(drag.pointerId);
      } catch (error) {}
    }
    function onMove(moveEvent) {
      if (moveEvent.pointerId !== drag.pointerId) return;
      moveEvent.preventDefault();
      const dx = moveEvent.clientX - drag.startX;
      const dy = moveEvent.clientY - drag.startY;
      if (!drag.moved && !dx && !dy) return;
      drag.moved = true;
      if (gesture.move(dx, dy) === false) cancelHandleDrag();
    }
    function onUp(upEvent) {
      if (upEvent.pointerId !== drag.pointerId) return;
      release();
      if (drag.moved) gesture.commit(); else gesture.cancel();
    }
    function onLost(lostEvent) {
      if (lostEvent.pointerId !== drag.pointerId) return;
      if (handleDrag === drag) cancelHandleDrag();
    }
    drag.cancel = function () { release(); gesture.cancel(); };
    handleDrag = drag;
    window.addEventListener('pointermove', onMove, true);
    window.addEventListener('pointerup', onUp, true);
    window.addEventListener('pointercancel', onLost, true);
    handleEl.addEventListener('lostpointercapture', onLost);
    handleEl.setAttribute('data-dragging', 'true');
    // Capture keeps the drag on the handle when the pointer leaves it
    // (https://w3c.github.io/pointerevents/#pointer-capture); focus puts
    // Escape where the drag can hear it.
    try { handleEl.setPointerCapture(event.pointerId); } catch (error) {}
    try { handleEl.focus({ preventScroll: true }); } catch (error) {}
    event.preventDefault();
  }
  // Escape ends a drag before anything else sees it: in this document the
  // key would otherwise clear the selection.
  window.addEventListener('keydown', function (event) {
    if (event.key !== 'Escape' || !handleDrag) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    cancelHandleDrag();
  }, true);
  bindParent('keydown', function (event) {
    if (event.key !== 'Escape' || !handleDrag) return;
    event.preventDefault();
    cancelHandleDrag();
  });
  // A margin or padding drag asks the editor, synchronously, what each step
  // means: the reply comes back on the event (`d.reply`). The editor decides
  // the value, keeps the drag in its box model's fields and commits it on
  // release through the box model's pipeline (`section_box_model`).
  function boxDragRequest(detail) {
    try {
      parent.dispatchEvent(new CustomEvent('isonim-preview-box-drag', { detail: detail }));
    } catch (error) { return ''; }
    return String(detail.reply || '');
  }
  // The live preview is an editor-owned rule, not an inline declaration: the
  // commit's own preview resolves the rule or inline owner the cascade uses
  // (`__isonimSetDeclaration`), and must not find the drag there. Each drag
  // has its own rule, keyed by a token on the element it previews: a release
  // still waiting for a native project's answer keeps its preview while a
  // newer drag shows another, and the late answer removes only its own.
  const boxPreviews = new Map();
  let boxPreviewSerial = 0;
  function renderBoxPreviews() {
    let sheet = document.getElementById('isonim-editor-box-drag-preview');
    if (!sheet) {
      if (!boxPreviews.size) return;
      sheet = document.createElement('style');
      sheet.id = 'isonim-editor-box-drag-preview';
      (document.head || document.documentElement).appendChild(sheet);
    }
    sheet.textContent = Array.from(boxPreviews.values(),
      function (entry) { return entry.rule; }).join('\n');
  }
  function showBoxPreview(owner, el, property, value) {
    let entry = boxPreviews.get(owner);
    if (!entry) {
      entry = { el: el, token: String(++boxPreviewSerial), rule: '' };
      boxPreviews.set(owner, entry);
    }
    el.setAttribute('data-isonim-box-drag-preview', entry.token);
    entry.rule = '[data-isonim-box-drag-preview="' + entry.token + '"] { ' +
      property + ': ' + value + ' !important; }';
    renderBoxPreviews();
  }
  // While a release commits (`commitOutcome`), whether every declaration the
  // commit set could be shown (`__isonimDeclarationOutcome`, from the
  // runtime). One that could not -- the preview cannot tell which rule the
  // edit belongs in -- leaves the drag's preview in place, `kept`, holding
  // that declaration (property, writer's rule, condition), so the box does
  // not snap back to the old value. It is released by whatever comes next
  // for it: the write's reload replaces the document; a later declaration of
  // the same property (its shorthand or a longhand included) in the same rule
  // and condition -- an edit or an undo -- takes over; and a write that does
  // not reload the preview (a failed write, a staging-only project) releases
  // every hold (`isonim-preview-release-held`), since no result is coming.
  let commitOutcome = null;
  window.__isonimDeclarationOutcome = function (property, shown, rule, condition, touches) {
    if (commitOutcome) {
      if (!shown && !commitOutcome.unshown) {
        commitOutcome.unshown = true;
        commitOutcome.held = { property: property, rule: rule || '', condition: condition || '' };
      }
      return;
    }
    const names = touches || [property];
    for (const [owner, entry] of Array.from(boxPreviews.entries())) {
      if (entry.kept && entry.held && names.indexOf(entry.held.property) >= 0 &&
          entry.held.rule === (rule || '') && entry.held.condition === (condition || '')) {
        clearBoxPreview(owner);
      }
    }
  };
  bindParent('isonim-preview-release-held', function () {
    for (const [owner, entry] of Array.from(boxPreviews.entries())) {
      if (entry.kept) clearBoxPreview(owner);
    }
    if (window.__isonimSelectedElement) placeHandles(window.__isonimSelectedElement);
  });
  function clearBoxPreview(owner) {
    const entry = boxPreviews.get(owner);
    if (!entry) return;
    boxPreviews.delete(owner);
    if (entry.el.getAttribute('data-isonim-box-drag-preview') === entry.token)
      entry.el.removeAttribute('data-isonim-box-drag-preview');
    renderBoxPreviews();
  }
  // The reason beside the selection lasts until the next drag or another
  // selection ("Visual box model"), not until the preview's document is
  // rebuilt: a native write that lands after a later release was refused
  // (its own write still in flight) replaces the document, and the reason
  // went with it, leaving two drags and one edit unexplained. So it is kept
  // in the editor's window with the element it is about, and shown again
  // when the rebuilt document selects that element.
  function keptBoxMessage(value) {
    try {
      if (value !== undefined) parent.__isonimCanvasMessage = value;
      return parent.__isonimCanvasMessage || null;
    } catch (error) { return null; }
  }
  function hideBoxMessage() {
    keptBoxMessage(null);
    const note = document.getElementById('isonim-editor-box-drag-message');
    if (note) note.remove();
  }
  function showBoxMessage(el, text) {
    keptBoxMessage({ element: identityFor(el), text: String(text) });
    const note = ensureLayoutGuide('isonim-editor-box-drag-message');
    note.setAttribute('role', 'alert');
    note.dataset.layoutGuide = 'box-drag-message';
    note.textContent = text;
    const rect = el.getBoundingClientRect();
    placeFixed(fixedFrame(), note, Math.max(6, Math.min(rect.left, window.innerWidth - 292)),
      Math.max(6, Math.min(window.innerHeight - 48, rect.bottom + 40)));
  }
  function startBoxSideDrag(handleEl, handle, selected, event) {
    hideBoxMessage();
    // The drag starts from the side's value at rest (`readAtRest`), the
    // value its field shows: not a hover, focus or fragment-target rule's,
    // nor the frame of a transition the pointer leaving the element set
    // going. The side follows the pointer: the distance is in the element's
    // own CSS pixels, the pointer's over the scale it is shown at while it
    // is dragged (`shownScale`).
    const start = readAtRest(selected, (style) => ({
      turned: transformRefusal(selected),
      px: parseFloat(style.getPropertyValue(handle)) || 0
    }), 'drag');
    if (start.turned) { showBoxMessage(selected, start.turned); return; }
    const startPx = start.px;
    // A side the drag cannot move (`auto`, a variable) is refused at the
    // press, with the reason beside the selection.
    const property = boxDragRequest({ phase: 'start', handle: handle,
      allSides: !!event.shiftKey, settle: function (ok, message) {
        if (!ok && message) showBoxMessage(selected, String(message));
      } });
    if (!property) return;
    // The preview shows the dragged value at once, as for the resize handles.
    const transitions = holdTransitions(selected);
    const owner = {};
    let value = '';
    startHandleDrag(handleEl, event, {
      move: function (dx, dy) {
        const scaled = shownScale(selected);
        const next = boxDragRequest({ phase: 'move', start: startPx,
          dx: dx / scaled.scaleX, dy: dy / scaled.scaleY });
        if (!next) return false;
        value = next;
        if (handleDrag) handleDrag.readout = property + ': ' + value;
        showBoxPreview(owner, selected, property, value);
        placeHandles(selected);
      },
      cancel: function () {
        boxDragRequest({ phase: 'cancel' });
        clearBoxPreview(owner);
        transitions.release();
        if (window.__isonimSelectedElement === selected) placeHandles(selected);
      },
      commit: function () {
        // The preview stays until the editor has answered: a native project
        // answers later, and the commit's own preview replaces it.
        let settled = false;
        const outcome = { unshown: false };
        const settle = function (ok, message) {
          if (settled) return;
          settled = true;
          const entry = boxPreviews.get(owner);
          if (ok && outcome.unshown && entry) {
            entry.kept = true;
            entry.held = outcome.held;
          }
          else clearBoxPreview(owner);
          transitions.release();
          if (openWait) openWait.changed();
          if (window.__isonimSelectedElement !== selected) return;
          placeHandles(selected);
          if (!ok && message) showBoxMessage(selected, String(message));
        };
        commitOutcome = outcome;
        let reply = '';
        try {
          reply = boxDragRequest({ phase: 'commit', settle: settle });
        } finally {
          commitOutcome = null;
        }
        if (!reply) settle(true, '');
      }
    });
  }
  // A resize or spacing release the editor refused at the act (its answer on
  // the event, `detail.refused`: the reason): the preview is put back to
  // what it showed before the drag -- what the file renders -- at once, under
  // a fresh transition hold (the drag's own was released before the
  // dispatch, so a transition on the property would otherwise animate the
  // snap-back), and the reason is shown beside the selection, as a box
  // handle's refusal is (editor spec "Saving": a refused change never
  // reaches the preview).
  // The late answer to a release the editor sent to a native project's
  // writer (`detail.pending`; editor spec "Edit Mode": the resize handles
  // edit width and height like the property's row): the preview keeps the
  // dragged value until then; a refusal puts it back with the reason, as an
  // act-time refusal does, and an accepted write is shown by the rebuilt
  // catalog's preview.
  // An accepted answer that changed nothing (the value already in place)
  // writes nothing and rebuilds nothing, so the preview is put back to what
  // the file renders, without a reason ("Visual box model": a drag back to
  // the value in place commits nothing).
  function lateRelease(selected, restore) {
    return function (ok, message, changed) {
      if (ok && changed !== false) return;
      const hold = holdTransitions(selected);
      restore();
      hold.release();
      if (!ok && window.__isonimSelectedElement === selected)
        showBoxMessage(selected, String(message || 'This canvas edit was refused.'));
    };
  }
  function refusedRelease(released, selected, restore) {
    const reason = released.detail && released.detail.refused;
    if (!reason) return;
    const hold = holdTransitions(selected);
    restore();
    hold.release();
    if (window.__isonimSelectedElement === selected) showBoxMessage(selected, String(reason));
  }
  // The selection's `width` (the corner handle) or `height` (the bottom
  // handle): the property its Layout row shows. The edge follows the
  // pointer: the property changes by the distance over the scale the
  // element is shown at and over how far the edge moves per pixel
  // (`planResize`). `min-*`/`max-*` at rest clamp the value, and the value
  // written is the one the box shows at rest; a limit only a state sets
  // clamps the preview alone; anything else holding the size ends the drag
  // with the reason.
  function startResizeDrag(handleEl, axis, selected, event) {
    hideBoxMessage();
    // The start, the trial sizes and the `min-*`/`max-*` limits are read at
    // rest (`readAtRest`): the size the element has with no hover, focus or
    // fragment-target rule applying, which its row shows, and the limits
    // that clamp what the edit writes (`restLimits`). A limit only a state
    // sets (a fragment target or an ancestor's hover the drag leaves in
    // place, or the element's focus, which this handle does not take)
    // clamps the preview while it applies, not the edit. The element's
    // transitions are held (`holdTransitions`) only once the read is not
    // refused: a refused press leaves what runs on it running.
    let plan;
    let transitions = null;
    try {
      plan = readAtRest(selected, function () {
        transitions = holdTransitions(selected);
        const planned = planResize(selected, axis);
        if (!planned.refusal) planned.limits = restLimits(selected, axis);
        return planned;
      }, 'drag', true);
    } catch (error) {
      if (transitions) transitions.release();
      throw error;
    }
    if (plan.refusal) {
      transitions.release();
      showBoxMessage(selected, plan.refusal);
      return;
    }
    const a = RESIZE_AXES[axis];
    const source = parseSource(selected.getAttribute('data-isonim-src'));
    const marker = 'data-isonim-layout-resized';
    // What the drag replaces, for Escape and pointer cancellation.
    const before = {
      value: selected.style.getPropertyValue(axis),
      priority: selected.style.getPropertyPriority(axis),
      marked: selected.hasAttribute(marker)
    };
    const limits = inlineSnapshot(selected, [a.min, a.max]);
    let next = '';
    const restore = function () {
      if (before.value) selected.style.setProperty(axis, before.value, before.priority);
      else selected.style.removeProperty(axis);
      if (!before.marked) selected.removeAttribute(marker);
      transitions.release();
      if (window.__isonimSelectedElement === selected) placeHandles(selected);
    };
    const start = Math.round(plan.start);
    startHandleDrag(handleEl, event, {
      move: function (dx, dy) {
        // The preview's zoom scales the frame from outside, and its pointer
        // events already arrive in the document's pixels.
        // The pointer's distance over the scale the element is shown at.
        const d = axis === 'width' ? dx : dy;
        const scale = shownScale(selected)[a.scale];
        const requested = Math.max(0, Math.round(plan.start + d / (scale * plan.factor)));
        // What the edit writes: the request clamped by the limits at rest.
        const value = Math.round(Math.min(Math.max(requested, plan.limits.min), plan.limits.max));
        let note = value === requested ? '' :
          ' (clamped from ' + requested + 'px by ' + (value < requested ? a.max : a.min) + ')';
        selected.style.setProperty(axis, requested + 'px');
        const shown = boxSizeFor(selected, window.getComputedStyle(selected))[axis];
        if (Math.abs(shown - value) >= 0.5) {
          // Something holds what renders that does not hold it at rest.
          // Only `min-*` and `max-*` may: lifted, the box must take the
          // request, and the state's limit then clamps only the preview.
          // The trial lays the box out at the request, which can narrow
          // the page and clamp its scroll offsets: they are put back too.
          const putScrollBack = trialScrollKeeper(selected);
          let free;
          try {
            free = tryAxis(selected, axis, requested, true, false);
          } finally {
            inlineRestore(selected, limits);
            selected.style.setProperty(axis, requested + 'px');
            putScrollBack();
          }
          if (Math.abs(free.used - requested) >= 0.5) {
            showBoxMessage(selected, heldReason(selected, axis, plan.start));
            return false;
          }
          // The limit the state changed: the one whose used value now --
          // measured as at the press (`restLimits`), so a percentage or a
          // `calc()` is resolved against the containing block as it is
          // shown -- differs from the one at rest. When it changed both, the
          // one the box is held at; a box between them is let there by the
          // one that relaxed the clamp at rest; otherwise both. When it
          // changed neither, a box held short of the value is a `max-*`'s,
          // one past it a `min-*`'s.
          const used = restLimits(selected, axis);
          const differs = (x, y) => x === y ? false : !(Math.abs(x - y) < 0.5);
          const minMoved = differs(used.min, plan.limits.min);
          const maxMoved = differs(used.max, plan.limits.max);
          let named = minMoved !== maxMoved ? (minMoved ? a.min : a.max) :
            (shown < value ? a.max : a.min);
          if (minMoved && maxMoved) {
            if (Math.abs(shown - used.min) < 0.5) named = a.min;
            else if (Math.abs(shown - used.max) < 0.5) named = a.max;
            else if (shown > used.min && shown < used.max && value !== requested)
              named = value < requested ? a.max : a.min;
            else named = a.min + ' and ' + a.max;
          }
          note += ' (shown ' + Math.round(shown) + 'px under a state\'s ' + named + ')';
        }
        next = value === start ? '' : value + 'px';
        if (handleDrag) handleDrag.readout = axis + ': ' + value + 'px' + note;
        selected.setAttribute(marker, 'true');
        placeHandles(selected);
      },
      cancel: restore,
      // One edit, on release. A drag that ends on the value in place (or
      // that `min-*`/`max-*` held there) commits nothing.
      commit: function () {
        if (!next) { restore(); return; }
        transitions.release();
        const released = new CustomEvent('isonim-preview-direct-manipulation', {
          detail: {
            kind: 'resize',
            property: axis,
            value: next,
            sourceFile: source.file,
            sourceLine: source.line,
            handle: axis === 'width' ? 'se' : 'height',
            sourceKey: sourceKeyFor(selected),
            measurement: axis + '=' + next,
            settle: lateRelease(selected, restore)
          }
        });
        parent.dispatchEvent(released);
        refusedRelease(released, selected, restore);
      }
    });
  }
  // The spacing handle: `gap` in a flex or grid container, otherwise uniform
  // `padding`, from its used value in pixels (a percentage gap resolved,
  // `usedGap`), moved by the vertical distance over the element's scale.
  function startSpacingDrag(handleEl, selected, event) {
    hideBoxMessage();
    // What the drag starts from is read at rest (`readAtRest`), as the box
    // handles' start is: which property it drags and its used value. The
    // pointer's distance is taken over the scale shown (`shownScale`).
    const start = readAtRest(selected, function (style) {
      const gap = style.display === 'flex' || style.display === 'grid' || style.gap !== 'normal';
      const sides = {};
      ['padding-top', 'padding-right', 'padding-bottom', 'padding-left'].forEach(function (name) {
        sides[name] = parseFloat(style.getPropertyValue(name)) || 0;
      });
      return { turned: transformRefusal(selected),
        property: gap ? 'gap' : 'padding', gap: gap ? usedGap(selected, style) : 0, sides: sides };
    }, 'drag');
    if (start.turned) { showBoxMessage(selected, start.turned); return; }
    const property = start.property;
    // Uniform padding moves only the sides the shorthand decides: a side its
    // rule declares after it keeps its own value ("Visual box model": a
    // shorthand edit moves the sides the shorthand decides). The editor says
    // which, when the drag starts (`canvasShorthandSides`); when it moves
    // none the press is refused with the reason, as a resize the cascade
    // holds is. Unknown: every side follows.
    let previewed = [property];
    let startSide = 'padding-top';
    if (property === 'padding') {
      const asked = new CustomEvent('isonim-preview-spacing-sides', {
        detail: { property: 'padding',
                  value: (Math.round(start.sides['padding-top']) + 1) + 'px',
                  refused: '', sides: null }
      });
      parent.dispatchEvent(asked);
      if (asked.detail.refused) {
        showBoxMessage(selected, String(asked.detail.refused));
        return;
      }
      const sides = asked.detail.sides;
      if (Array.isArray(sides) && sides.length > 0 && sides.length < 4) {
        previewed = sides.slice();
        startSide = sides[0];
      }
    }
    const startSpacing = property === 'gap' ? start.gap : start.sides[startSide] || 0;
    const source = parseSource(selected.getAttribute('data-isonim-src'));
    const marker = 'data-isonim-spacing-adjusted';
    // The preview shows the dragged value at once, as for the resize handles.
    const transitions = holdTransitions(selected);
    const before = {
      values: previewed.map(function (name) {
        return [name, selected.style.getPropertyValue(name),
          selected.style.getPropertyPriority(name)];
      }),
      marked: selected.hasAttribute(marker)
    };
    let next = '';
    const restore = function () {
      before.values.forEach(function (entry) {
        if (entry[1]) selected.style.setProperty(entry[0], entry[1], entry[2]);
        else selected.style.removeProperty(entry[0]);
      });
      if (!before.marked) selected.removeAttribute(marker);
      transitions.release();
      if (window.__isonimSelectedElement === selected) placeHandles(selected);
    };
    startHandleDrag(handleEl, event, {
      move: function (dx, dy) {
        next = Math.max(0, Math.round(startSpacing + dy / shownScale(selected).scaleY)) + 'px';
        previewed.forEach(function (name) { selected.style.setProperty(name, next); });
        selected.setAttribute(marker, 'true');
        placeHandles(selected);
      },
      cancel: restore,
      commit: function () {
        if (!next) { restore(); return; }
        transitions.release();
        const released = new CustomEvent('isonim-preview-direct-manipulation', {
          detail: {
            kind: 'spacing',
            property: property,
            value: next,
            sourceFile: source.file,
            sourceLine: source.line,
            handle: 'spacing',
            sourceKey: sourceKeyFor(selected),
            measurement: property + '=' + next,
            settle: lateRelease(selected, restore)
          }
        });
        parent.dispatchEvent(released);
        refusedRelease(released, selected, restore);
      }
    });
  }
  function ensureHandles() {
    let box = document.getElementById('isonim-editor-selection-handles');
    if (!box) {
      box = document.createElement('div');
      box.id = 'isonim-editor-selection-handles';
      // The resize handles sit on the edges they move: the right edge
      // (`width`) and the bottom edge (`height`). A handle on the left or top
      // edge could move it only by moving the element (its position or a
      // margin), which a size does not do, so there is none.
      ['se','height','spacing'].forEach((name) => {
        const handle = document.createElement('span');
        handle.dataset.handle = name;
        box.appendChild(handle);
      });
      BOX_HANDLES.forEach((name) => {
        // `data-box-handle`, not `data-handle`: these edit the box model's
        // properties, apart from the resize and spacing handles.
        const handle = document.createElement('span');
        handle.dataset.boxHandle = name;
        handle.dataset.layoutHandle = name;
        handle.tabIndex = -1;
        const label = 'Adjust ' + name.replace('-', ' ');
        handle.setAttribute('aria-label', label);
        handle.title = label + ' (drag; Shift sets every side)';
        box.appendChild(handle);
      });
      chromeRoot().appendChild(box);
      box.addEventListener('pointerdown', function (event) {
        const data = event.target && event.target.dataset ? event.target.dataset : {};
        const selected = window.__isonimSelectedElement;
        if (!selected || event.button !== 0) return;
        // A press whose read at rest is refused, or leaves the page changed,
        // starts no drag; the read has reported why (`reportCaptureFault`).
        try {
          if (data.boxHandle) {
            if (editorMode === 'edit') startBoxSideDrag(event.target, data.boxHandle, selected, event);
            return;
          }
          const handle = data.handle || '';
          if (!handle) return;
          if (handle === 'spacing') startSpacingDrag(event.target, selected, event);
          else startResizeDrag(event.target, handle === 'height' ? 'height' : 'width',
            selected, event);
        } catch (error) {
          if (!isCaptureFault(error)) throw error;
          event.preventDefault();
        }
      });
    }
    return box;
  }
  function ensureBreadcrumb() {
    let crumb = document.getElementById('isonim-editor-selection-breadcrumb');
    if (!crumb) {
      crumb = document.createElement('div');
      crumb.id = 'isonim-editor-selection-breadcrumb';
      crumb.hidden = true;
      chromeRoot().appendChild(crumb);
    }
    return crumb;
  }
  function ensureLayoutGuide(id) {
    let guide = document.getElementById(id);
    if (!guide) {
      guide = document.createElement('div');
      guide.id = id;
      guide.className = 'isonim-editor-layout-guide';
      chromeRoot().appendChild(guide);
    }
    return guide;
  }
  function placeLayoutGuides(el, rect, frame) {
    const style = window.getComputedStyle(el);
    const gapOverlay = ensureLayoutGuide('isonim-editor-gap-overlay');
    gapOverlay.setAttribute('aria-label', 'Canvas gap overlay');
    gapOverlay.dataset.layoutGuide = 'gap-overlay';
    placeFixed(frame, gapOverlay, rect.right + 8, rect.top,
      Math.max(12, parseFloat(style.columnGap || style.gap || '0') || 12),
      Math.max(18, Math.min(rect.height, 64)));
    gapOverlay.textContent = (style.gap && style.gap !== 'normal' ? style.gap : 'gap');

    const snap = ensureLayoutGuide('isonim-editor-snap-lines');
    snap.setAttribute('aria-label', 'Canvas snap lines');
    snap.dataset.layoutGuide = 'snap-lines';
    placeFixed(frame, snap, rect.left, rect.top, Math.max(1, rect.width),
      Math.max(1, rect.height));

    const measure = ensureLayoutGuide('isonim-editor-spacing-measure');
    measure.setAttribute('aria-label', 'Canvas spacing measurement');
    measure.dataset.layoutGuide = 'spacing-measurement';
    placeFixed(frame, measure, Math.max(6, rect.left), Math.max(6, rect.top - 22));
    // While a margin or padding handle is dragged, the readout is its value.
    measure.textContent = (handleDrag && handleDrag.readout) ||
      (Math.round(rect.width) + ' x ' + Math.round(rect.height));
    // Shown only during a handle drag: at rest it sat on the line above the
    // selection and covered the page's text (the size is in the inspector).
    measure.hidden = !handleDrag;
  }
  // Every handle keeps a point that a press reaches. On a small box the
  // handles meet (the bottom padding handle lies over the corner width
  // handle on a box under about 20px wide): a handle whose centre another
  // drawn above it covers (a press there reaches the other) is moved
  // outwards, along the direction it faces, in 3px steps, until its centre
  // is clear.
  const HANDLE_OUTWARDS = {
    se: [1, 1], height: [0, 1], spacing: [0, 1],
    'margin-top': [0, -1], 'padding-top': [0, -1],
    'margin-bottom': [0, 1], 'padding-bottom': [0, 1],
    'margin-left': [-1, 0], 'padding-left': [-1, 0],
    'margin-right': [1, 0], 'padding-right': [1, 0]
  };
  function separateHandles(box) {
    const nodes = Array.prototype.filter.call(box.children, function (node) {
      return node.offsetParent !== null || node.getClientRects().length > 0;
    });
    // The preview's viewport: a handle outside it cannot be pressed (a box
    // flush with an edge has its margin handles there).
    const vw = document.documentElement.clientWidth;
    const vh = document.documentElement.clientHeight;
    // The box the handles edit (the overlay sits on its border box).
    const edges = box.getBoundingClientRect();
    // From the top down, so each handle is tested against the final places
    // of those above it.
    for (let i = nodes.length - 1; i >= 0; i--) {
      const node = nodes[i];
      const way = HANDLE_OUTWARDS[node.dataset.handle || node.dataset.boxHandle] || [1, 1];
      node.style.translate = '';
      const base = node.getBoundingClientRect();
      // Offsets to try, in order: in place, then outwards in 3px steps (up to
      // 36px), then along the handle's edge either way (up to 72px: in a
      // viewport corner the handles of a small box crowd together), and for
      // a handle the viewport cuts off, inwards. Each is pulled back inside the
      // viewport, so a handle at a viewport edge moves inwards only as far
      // as it must.
      const tries = [[0, 0]];
      for (let k = 1; k <= 12; k++) tries.push([way[0] * 3 * k, way[1] * 3 * k]);
      // A corner handle has two edges: it tries up its right edge and left
      // along its bottom edge in turn, nearest first.
      const along = way[0] && way[1] ? [[0, -1], [-1, 0]]
        : [[way[1], way[0]], [-way[1], -way[0]]];
      for (let k = 1; k <= 24; k++) along.forEach(function (d) {
        tries.push([d[0] * 3 * k, d[1] * 3 * k]);
      });
      // A handle the viewport cuts off, with no room along its edge, moves
      // inwards as a last resort (a small box in a viewport corner).
      if (base.left < 1 || base.top < 1 || base.right > vw - 1 || base.bottom > vh - 1)
        for (let k = 1; k <= 12; k++) tries.push([-way[0] * 3 * k, -way[1] * 3 * k]);
      const inside = function (offset, start, end, size) {
        return offset + Math.max(0, 1 - (start + offset)) - Math.max(0, end + offset - (size - 1));
      };
      // A move along an edge stops at the far end of that edge: some of the
      // handle stays over the edge it edits, on the box's own side.
      const pastFarEnd = function (dx, dy) {
        const alongX = way[0] === 0 || (way[1] !== 0 && dx < 0);
        const alongY = way[1] === 0 || (way[0] !== 0 && dy < 0);
        return (alongX && ((dx < 0 && base.right + dx < edges.left) ||
            (dx > 0 && base.left + dx > edges.right))) ||
          (alongY && ((dy < 0 && base.bottom + dy < edges.top) ||
            (dy > 0 && base.top + dy > edges.bottom)));
      };
      let placed = false;
      for (let t = 0; t < tries.length && !placed; t++) {
        const dx = inside(tries[t][0], base.left, base.right, vw);
        const dy = inside(tries[t][1], base.top, base.bottom, vh);
        if ((dx || dy) && pastFarEnd(dx, dy)) continue;
        node.style.translate = dx || dy ? dx + 'px ' + dy + 'px' : '';
        const r = node.getBoundingClientRect();
        // What a press at the centre reaches: another handle, or other
        // selection chrome (the breadcrumb), covers it.
        const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
        placed = !!hit && (hit === node || node.contains(hit));
      }
      if (!placed) node.style.translate = '';
    }
  }
  function placeHandles(el) {
    const box = ensureHandles();
    const rect = el.getBoundingClientRect();
    // Laid out in the overlay's containing block, which a transform on
    // `body` moves and scales (`fixedFrame`).
    const frame = fixedFrame();
    placeFixed(frame, box, rect.left, rect.top, rect.width, rect.height);
    chromePlacedAt = { el: el, left: rect.left, top: rect.top, width: rect.width,
      height: rect.height, sx: frame.sx, sy: frame.sy, fx: frame.x, fy: frame.y };
    // On the edges they move: `width` at the bottom-right corner, `height`
    // on the bottom edge left of the bottom margin and padding handles, the
    // spacing handle right of them.
    box.querySelector('[data-handle="se"]').style.cssText = 'right:-4px;bottom:-4px';
    // On a box narrower than about 64px those places lie past the ends of
    // the bottom edge, so each is held over the edge (`max`, `min`).
    box.querySelector('[data-handle="height"]').style.cssText = 'left:max(-4px, calc(50% - 32px));bottom:-4px';
    box.querySelector('[data-handle="spacing"]').style.cssText = 'left:min(calc(100% - 6px), calc(50% + 14px));bottom:-18px';
    box.querySelector('[data-handle="se"]').setAttribute('aria-label', 'Resize selected element');
    box.querySelector('[data-handle="se"]').dataset.layoutHandle = 'resize';
    box.querySelector('[data-handle="height"]').setAttribute('aria-label', 'Adjust selected element height');
    box.querySelector('[data-handle="height"]').dataset.layoutHandle = 'resize-height';
    box.querySelector('[data-handle="spacing"]').setAttribute('aria-label', 'Adjust selected spacing');
    box.querySelector('[data-handle="spacing"]').dataset.layoutHandle = 'spacing';
    // A padding handle sits on its side's content edge, inside the border and
    // the padding; a margin handle on the margin edge, outside. Both follow
    // the box as a drag previews it. Offsets are from the overlay's 1px
    // border, in the overlay's pixels: the element's used values times its
    // scale (`zoom` or a scale transform) over the overlay's. Editing, not
    // reviewing: shown in Edit mode only.
    const boxStyle = window.getComputedStyle(el);
    chromePlacedAt.spacing = spacingOf(boxStyle);
    const scaled = boxSizeFor(el, boxStyle);
    const used = function (name) { return parseFloat(boxStyle.getPropertyValue(name)) || 0; };
    BOX_HANDLES.forEach(function (name) {
      const node = box.querySelector('[data-box-handle="' + name + '"]');
      if (!node) return;
      const dash = name.indexOf('-');
      const side = name.slice(dash + 1);
      const across = (side === 'top' || side === 'bottom')
        ? scaled.scaleY / frame.sy : scaled.scaleX / frame.sx;
      const offset = name.slice(0, dash) === 'padding'
        ? (used('border-' + side + '-width') + used('padding-' + side)) * across - 1
        : -used('margin-' + side) * across - 7;
      const along = (side === 'top' || side === 'bottom')
        ? 'left:calc(50% - 8px)' : 'top:calc(50% - 8px)';
      node.style.cssText = along + ';' + side + ':' + offset + 'px' +
        (editorMode === 'edit' ? '' : ';display:none');
    });
    placeLayoutGuides(el, rect, frame);
    syncOutlines(frame);
    const crumb = ensureBreadcrumb();
    const stack = ancestorStack(el).reverse();
    // Where the repeat-click climb currently is. Without this the operator
    // has no way to tell a climb that has reached the outermost element
    // from a click that did nothing.
    const position = drillPosition(el);
    // Only the parent and the selected element: the full path is in the
    // editor's status bar, and a long strip here covers the page's own text.
    const allChips = stack.map(stableSelector);
    const chips = allChips.length > 2
      ? ['…'].concat(allChips.slice(-2)) : allChips;
    const drillText = position > 0
      ? '↑ ' + (position + 1) + '/' + drill.chain.length +
        (position === drill.chain.length - 1 ? ' top' : '')
      : '';
    // Rebuilt only when it says something else: placing the chrome again (a
    // pointer move, the element moving) changes nothing in it.
    const crumbText = JSON.stringify([chips, drillText]);
    if (crumb.dataset.crumbText !== crumbText) {
      crumb.dataset.crumbText = crumbText;
      crumb.innerHTML = '';
      chips.forEach((text) => {
        const chip = document.createElement('span');
        chip.textContent = text;
        crumb.appendChild(chip);
      });
      if (drillText) {
        const chip = document.createElement('span');
        chip.dataset.drill = 'position';
        chip.textContent = drillText;
        crumb.appendChild(chip);
      }
    }
    placeFixed(frame, crumb, 12, Math.max(8, window.innerHeight - 36));
    crumb.hidden = (position <= 0);
    // Last, after the guides and the breadcrumb are in place: a handle is
    // tested against where they are now.
    separateHandles(box);
  }
  // Which declaration block decides each side of a simple shorthand, measured
  // rather than inferred, without changing what the preview renders.
  //
  // The element's inline style is judged, not probed: it decides a side it
  // declares unless a matching rule declares the side `!important` over a
  // normal inline declaration (then the rules are probed). Writing it would
  // also hand every MutationObserver on the element a record.
  //
  // A rule is probed: given a probe value for the side, the one whose probe
  // moves the computed side is the one the cascade uses -- importance,
  // layers, specificity and order included. A rule is probed only when its
  // declarations round-trip exactly through their own text (re-parsed in a
  // scratch, unattached sheet: the same cssText, and every longhand with the
  // same value and priority), because putting it back is setting that text.
  // A `var()` shorthand partly overridden by a side does not round-trip --
  // Chromium serialises its other longhands as `padding-right: ;` -- so such
  // a rule is not touched and its sides stay unmeasured. Transitions are
  // switched off for the probe by an adopted, unattached sheet (no DOM
  // mutation), and the element's style is read back once more before it is
  // removed, so no transition starts from a probe value.
  //
  // A rule is named by its conditions (`@media`, `@supports`, `@container`,
  // `@layer`, `@scope`) and selector, as a writer's `ruleDeclarations` names
  // it. A name two matching rules share (the same selector in two sheets) is
  // ambiguous and reported unmeasured. One `side<TAB>rule[<TAB>specified]`
  // line per side -- `specified` being the deciding block's text for the side
  // when it is not a plain length (read into `authoredValue`, so a field and a
  // canvas handle see `var(--space)` rather than the `16px` it resolves to;
  // a math function only as the rule's source text, `verifiedSourceText`);
  // the rule is `style` for the inline style, `none` when nothing declares
  // the side. And one
  // `@matched<TAB>names` line with every matching rule's name, separated by
  // U+001F, so the editor can tell a writer's rule the capture does not know
  // from one that decides nothing. Read by `previewDomElementRef`.
  const ISONIM_SHORTHAND_SIDES = {
    'padding': ['padding-top', 'padding-right', 'padding-bottom', 'padding-left'],
    'margin': ['margin-top', 'margin-right', 'margin-bottom', 'margin-left'],
    'border-radius': ['border-top-left-radius', 'border-top-right-radius',
      'border-bottom-right-radius', 'border-bottom-left-radius']
  };
  // A rule is named by its selector as written, also while the capture holds
  // it at rest (`holdAtRest`).
  function ruleIdentity(rule) {
    const parts = [authoredSelector(rule)];
    for (let parent = rule.parentRule; parent; parent = parent.parentRule) {
      const kind = parent.constructor && parent.constructor.name;
      if (kind === 'CSSMediaRule') parts.unshift('@media ' + parent.conditionText);
      else if (kind === 'CSSSupportsRule') parts.unshift('@supports ' + parent.conditionText);
      else if (kind === 'CSSContainerRule') parts.unshift('@container ' + parent.conditionText);
      else if (kind === 'CSSLayerBlockRule') parts.unshift('@layer ' + parent.name);
      else if (kind === 'CSSScopeRule') parts.unshift('@scope (' + (parent.start || '') + ')' +
        (parent.end ? ' to (' + parent.end + ')' : ''));
      else if (kind === 'CSSStyleRule') parts.unshift(authoredSelector(parent));
      else parts.unshift('@' + (kind || 'unknown'));
    }
    return parts.join(' ').replace(/\s+/g, ' ').trim();
  }
  function matchingStyleRules(el, skip) {
    // `found.unreadable` counts the sheets whose rules could not be read (a
    // cross-origin sheet): their declarations are invisible here.
    const found = [];
    found.unreadable = 0;
    function visit(rules) {
      for (const rule of rules) {
        if (rule.type === CSSRule.MEDIA_RULE) {
          let holds = false;
          try { holds = matchMedia(rule.conditionText).matches; } catch (e) {}
          if (holds) visit(rule.cssRules);
        } else if (rule.type === CSSRule.STYLE_RULE) {
          let matches = false;
          try { matches = el.matches(rule.selectorText); } catch (e) {}
          if (matches) found.push(rule);
          if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules);
        } else if (rule.cssRules) {
          visit(rule.cssRules);
        }
      }
    }
    const sheets = [...document.styleSheets, ...(document.adoptedStyleSheets || [])];
    for (const sheet of sheets) {
      if (sheet.disabled || sheet === skip) continue;
      let rules = null;
      try { rules = sheet.cssRules; } catch (e) { found.unreadable++; continue; }
      visit(rules);
    }
    return found;
  }
  function blockSnapshot(style) {
    const longhands = [];
    for (let i = 0; i < style.length; i++) {
      const name = style[i];
      longhands.push(name + ':' + style.getPropertyValue(name) + '!' + style.getPropertyPriority(name));
    }
    return style.cssText + '\n' + longhands.join(';');
  }
  function roundTrips(style) {
    try {
      const scratch = new CSSStyleSheet();
      scratch.replaceSync('x{' + style.cssText + '}');
      return blockSnapshot(scratch.cssRules[0].style) === blockSnapshot(style);
    } catch (e) { return false; }
  }
  window.__isonimShorthandBlockSnapshot = blockSnapshot;
  // Whether every condition a rule sits under is known to hold: `@media`
  // rules that do not hold are never collected, `@supports` is asked, and a
  // `@container` (or any other at-rule) condition is not known here.
  function conditionsHold(rule) {
    for (let parent = rule.parentRule; parent; parent = parent.parentRule) {
      const kind = parent.constructor && parent.constructor.name;
      if (kind === 'CSSMediaRule' || kind === 'CSSLayerBlockRule' || kind === 'CSSStyleRule') continue;
      if (kind === 'CSSSupportsRule') {
        let holds = false;
        try { holds = CSS.supports(parent.conditionText); } catch (e) {}
        if (holds) continue;
      }
      return false;
    }
    return true;
  }
  // What a rule's own source text declares for ``side``, for a side whose
  // CSSOM value is pending substitution (`padding: var(--s)` reads back as an
  // empty `padding-right`, and a partly overridden one loses its text
  // altogether). Read from the text of the `<style>` element that holds the
  // rule, when exactly one block there has the rule's selector: the side's
  // own declaration if it wins there, otherwise a single-value shorthand.
  // Whether any custom property declared where it could reach ``element``
  // uses ``name``. Custom properties inherit only from ancestors, so a rule
  // counts when its selector matches the element or one of its ancestors
  // (`:root` included), or cannot be judged (a selector `matches` rejects,
  // a pseudo-element); the element's and its ancestors' inline styles count;
  // and an unreadable sheet counts as one that might. Memoised per variable
  // for one capture (`aliasMemo`, set by `decidingSideRules`).
  let aliasMemo = null;
  function customPropertyUses(name, element) {
    if (aliasMemo && aliasMemo.has(name)) return aliasMemo.get(name);
    const answer = customPropertyUsesUncached(name, element);
    if (aliasMemo) aliasMemo.set(name, answer);
    return answer;
  }
  function customPropertyUsesUncached(name, element) {
    const chain = [];
    for (let node = element; node && node.nodeType === 1; node = node.parentElement) chain.push(node);
    // Shadow DOM: a custom property can reach a shadow host from its shadow
    // tree (`:host`), and a slotted element inherits from its slot inside
    // another tree, whose sheets (adopted ones included) are not scanned
    // here. Such an element cannot be judged; nor one of a host whose closed
    // shadow tree the preview's hook kept (`hostedShadowRoot`).
    if (element.getRootNode() !== document ||
        chain.some((node) => hostedShadowRoot(node) || node.assignedSlot)) return true;
    const reaches = (selector) => {
      if (!selector || selector.indexOf('::') >= 0) return true;
      try {
        return chain.some((node) => node.matches(selector));
      } catch (e) { return true; }
    };
    const uses = new RegExp('var\\(\\s*' + name.replace(/[-]/g, '\\-') + '\\s*[,)]');
    const declares = (style) => {
      for (let i = 0; i < style.length; i++) {
        const property = style[i];
        if (property.startsWith('--') && uses.test(style.getPropertyValue(property))) return true;
      }
      return false;
    };
    let found = false;
    const visit = (rules) => {
      for (const rule of rules) {
        if (found) return;
        // A rule nested in a style rule (its selector is relative to the
        // parent's, `&` explicit or implicit) or under `@scope` cannot be
        // judged by its own selector.
        let nested = false;
        for (let parent = rule.parentRule; parent; parent = parent.parentRule) {
          const kind = parent.constructor && parent.constructor.name;
          if (kind === 'CSSStyleRule' || kind === 'CSSScopeRule') nested = true;
        }
        if (rule.style && declares(rule.style) &&
            (nested || rule.selectorText === undefined || reaches(rule.selectorText))) found = true;
        if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules);
      }
    };
    const sheets = [...document.styleSheets, ...(document.adoptedStyleSheets || [])];
    for (const sheet of sheets) {
      let rules = null;
      try { rules = sheet.cssRules; } catch (e) { return true; }
      visit(rules);
      if (found) return true;
    }
    for (const node of chain) {
      if (declares(node.style)) return true;
    }
    return false;
  }
  // The text of ``rule``'s own block in the source of the `<style>` element
  // that holds it, between its braces: `text` with comments blanked out (so
  // a selector or an unbalanced brace in one is not read as a rule), and
  // `raw` as written, at the same offsets. Null for a sheet with no text of
  // its own (a `<link>`ed or a constructed sheet), for a rule inside an
  // at-rule block or nested in another rule, and unless exactly one
  // top-level block there has the rule's selector as written.
  function ruleSourceBody(rule) {
    const node = rule.parentStyleSheet && rule.parentStyleSheet.ownerNode;
    const raw = node && node.textContent;
    if (!raw || rule.parentRule) return null;
    const text = raw.replace(/\/\*[\s\S]*?\*\//g, (comment) => ' '.repeat(comment.length));
    const selector = authoredSelector(rule);
    // Top-level occurrences only (the rule has no parent): one inside an
    // at-rule block is another rule.
    const depthAt = (at) => {
      let depth = 0;
      for (let i = 0; i < at; i++) {
        if (text[i] === '{') depth++;
        else if (text[i] === '}') depth--;
      }
      return depth;
    };
    const starts = [];
    for (let at = text.indexOf(selector); at >= 0; at = text.indexOf(selector, at + 1)) {
      const after = text.slice(at + selector.length).match(/^\s*\{/);
      const before = at === 0 ? '' : text[at - 1];
      if (after && (before === '' || /[\s};]/.test(before)) && depthAt(at) === 0) {
        starts.push(at + selector.length + after[0].length);
      }
    }
    if (starts.length !== 1) return null;
    const end = text.indexOf('}', starts[0]);
    if (end < 0) return null;
    return { text: text.slice(starts[0], end), raw: raw.slice(starts[0], end) };
  }
  // The declarations of a block's text (`ruleSourceBody`), split at the
  // semicolons outside parentheses and strings: each one's lower-cased
  // name, its value without `!important` (comments blanked), whether it is
  // `!important`, and whether a comment sits in its value.
  function sourceDeclarations(body) {
    const declarations = [];
    let depth = 0, quote = '', start = 0;
    const text = body.text + ';';
    for (let i = 0; i < text.length; i++) {
      const c = text[i];
      if (quote) {
        if (c === '\\') i++;
        else if (c === quote) quote = '';
        continue;
      }
      if (c === '"' || c === "'") quote = c;
      else if (c === '(') depth++;
      else if (c === ')') depth--;
      else if (c === ';' && depth === 0) {
        const declaration = text.slice(start, i);
        const colon = declaration.indexOf(':');
        if (colon >= 0) {
          let value = declaration.slice(colon + 1).trim();
          const important = /!\s*important\s*$/i.test(value);
          value = value.replace(/\s*!\s*important\s*$/i, '');
          // A comment before the name (`/* spacing */ padding-top: ...`) or
          // between it and the colon leaves the value as written; one in the
          // value does not.
          const from = start + colon + 1;
          declarations.push({ name: declaration.slice(0, colon).trim().toLowerCase(), value: value,
            important: important,
            commented: body.raw.slice(from, Math.min(i, body.raw.length)) !== text.slice(from, i) });
        }
        start = i + 1;
      }
    }
    return declarations;
  }
  function sourceSpecified(rule, shorthand, side, element) {
    try {
      const body = ruleSourceBody(rule);
      if (!body) return '';
      let winner = null;
      for (const declaration of sourceDeclarations(body)) {
        if (declaration.name !== side && declaration.name !== shorthand) continue;
        if (!winner || declaration.important || !winner.important) winner = declaration;
      }
      if (!winner) return '';
      const value = winner.name === side ? winner.value :
        (/\s/.test(winner.value.replace(/\([^()]*\)/g, '')) ? '' : winner.value);
      if (!value) return '';
      // The <style> text does not see CSSOM edits made since it was parsed,
      // and a pending side's live value cannot be read back (the CSSOM keeps
      // no text for it), so the text is not trusted; it is checked against
      // what renders. A pending side comes only from a substitution, so only
      // a `var(--name)` value is taken, and only when the side is measured to
      // depend on that very property: with `--name` given a probe value on
      // the element (an adopted sheet, scoped to it, no DOM mutation), the
      // side's computed value moves. Another property of the same value, a
      // different value, or a block changed by any route fails this.
      const reference = value.match(/^var\(\s*(--[\w-]+)\s*(,[^()]*)?\)$/);
      if (!reference) return '';
      const before = getComputedStyle(element).getPropertyValue(side);
      const probe = new CSSStyleSheet();
      probe.replaceSync('[data-isonim-selected="true"] { ' + reference[1] + ': 12345px !important; }');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, probe];
      let depends = false;
      try {
        depends = getComputedStyle(element).getPropertyValue(side) !== before;
      } finally {
        document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== probe);
      }
      if (!depends) return '';
      // Depending on `--name` is not being `var(--name)`: `calc(var(--name) *
      // 3)` depends on it too. The side must render exactly what `--name`
      // gives a side of its type -- measured the same way, the side set to
      // `var(--name)` on the element -- or the text is not the block's.
      const own = new CSSStyleSheet();
      own.replaceSync('[data-isonim-selected="true"] { ' + side + ': ' + value + ' !important; }');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, own];
      let given = '';
      try {
        given = getComputedStyle(element).getPropertyValue(side);
      } finally {
        document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== own);
      }
      if (given !== before) return '';
      // And not through an alias: a custom property defined as `var(--name)`
      // (or using it) renders the same and depends on it, so wherever one is
      // declared -- any readable rule, the element's or an ancestor's inline
      // style -- which variable the block names cannot be told; nor while a
      // sheet cannot be read, which could declare one.
      if (customPropertyUses(reference[1], element)) return '';
      return value;
    } catch (e) { return ''; }
  }
  // A value whose text the stylesheet does not keep: a math function
  // without a substitution in it. The CSSOM serialises a math function
  // simplified (`calc(2px + 3px)` reads back as `calc(5px)`, and
  // `calc(1.50em + 2px)` as `calc(1.5em + 2px)`), so its text there is a
  // rewritten form, never what was written; a value with a `var()`, `env()`
  // or `attr()` is kept as its tokens are written.
  const MATH_FUNCTION = /(^|[^\w-])(-webkit-)?(calc|min|max|clamp|round|mod|rem|abs|sign|sin|cos|tan|asin|acos|atan|atan2|pow|sqrt|hypot|log|exp)\(/i;
  const SUBSTITUTION_FUNCTION = /(^|[^\w-])(var|env|attr)\(/i;
  function serialisationRewrites(text) {
    return MATH_FUNCTION.test(String(text || '')) && !SUBSTITUTION_FUNCTION.test(String(text || ''));
  }
  window.__isonimSerialisationRewrites = serialisationRewrites;
  // The shorthand of ``ISONIM_SHORTHAND_SIDES`` that ``side`` is a side of,
  // or ''.
  function shorthandOfSide(side) {
    for (const shorthand of Object.keys(ISONIM_SHORTHAND_SIDES)) {
      if (ISONIM_SHORTHAND_SIDES[shorthand].indexOf(side) >= 0) return shorthand;
    }
    return '';
  }
  // Side ``index`` (top, right, bottom, left; or the corners from the top
  // left) of a shorthand's value as written, by the one-to-four-value rule:
  // its values split at the spaces outside parentheses. '' for a value of
  // more than four, or with a `/` (an elliptical corner).
  function shorthandPart(value, index) {
    const parts = [];
    let depth = 0, current = '';
    for (const c of String(value).trim()) {
      if (c === '(') depth++;
      if (c === ')') depth--;
      if (depth === 0 && c === '/') return '';
      if (depth === 0 && /\s/.test(c)) {
        if (current) parts.push(current);
        current = '';
      } else current += c;
    }
    if (current) parts.push(current);
    const pick = { 1: [0, 0, 0, 0], 2: [0, 1, 0, 1], 3: [0, 1, 2, 1], 4: [0, 1, 2, 3] }[parts.length];
    return pick && index >= 0 && index < 4 ? parts[pick[index]] : '';
  }
  window.__isonimShorthandPart = shorthandPart;
  // The text ``property`` (a property, or a side) has in ``rule``'s source
  // (`ruleSourceBody`), where the block the preview renders is that text:
  // the source block, parsed afresh in a scratch sheet, gives the property
  // the same value and priority as the live block (so a block a script
  // changed in place to something else is not read as its source), and so
  // does the declaration the text is taken from on its own. A side only a
  // shorthand declares is its part of the shorthand (`padding: 1px
  // calc(2px + 3px)` gives `padding-right` `calc(2px + 3px)`), checked the
  // same way. '' where it cannot be told: no source text (`ruleSourceBody`),
  // a block with a nested rule, a comment in the value.
  function verifiedSourceText(rule, property) {
    try {
      const body = ruleSourceBody(rule);
      if (!body || body.text.indexOf('{') >= 0) return '';
      const shorthand = shorthandOfSide(property);
      const parsed = (text) => {
        const scratch = new CSSStyleSheet();
        scratch.replaceSync('x{' + text + '}');
        return scratch.cssRules.length ? scratch.cssRules[0].style : null;
      };
      // The cascade within the block, as the browser runs it: a declaration
      // it drops as invalid (`calc(2px + )`) is no candidate; an
      // `!important` one wins over a normal one, otherwise the later one.
      let winner = null;
      for (const declaration of sourceDeclarations(body)) {
        if (declaration.name !== property && declaration.name !== shorthand) continue;
        const alone = parsed(declaration.name + ':' + declaration.value);
        if (!alone || !alone.length) continue;
        if (!winner || declaration.important || !winner.important) winner = declaration;
      }
      if (!winner || winner.commented || !winner.value) return '';
      const value = winner.name === property ? winner.value :
        shorthandPart(winner.value, ISONIM_SHORTHAND_SIDES[shorthand].indexOf(property));
      if (!value) return '';
      const live = rule.style;
      const renders = (text) => {
        const style = parsed(text);
        return !!style && style.getPropertyValue(property) !== '' &&
          style.getPropertyValue(property) === live.getPropertyValue(property) &&
          style.getPropertyPriority(property) === live.getPropertyPriority(property);
      };
      const priority = winner.important ? ' !important' : '';
      if (!renders(body.text) || !renders(winner.name + ':' + winner.value + priority)) return '';
      if (value !== winner.value && !renders(property + ':' + value + priority)) return '';
      return value;
    } catch (e) { return ''; }
  }
  // The family a property sets part of, for telling whether a logical
  // property can set a physical one: the logical side, corner or size maps
  // to a physical one by the writing mode and direction, so any member of
  // the family counts.
  function propertyFamily(name) {
    if (/radius$/.test(name)) return 'radius';
    const size = name.match(/^(min-|max-)?(width|height|inline-size|block-size)$/);
    if (size) return (size[1] || '') + 'size';
    if (/^(top|right|bottom|left)$/.test(name) || name.indexOf('inset') === 0) return 'inset';
    if (name.indexOf('scroll-') === 0) return name.split('-').slice(0, 2).join('-');
    if (name.indexOf('contain-intrinsic') === 0) return 'contain-intrinsic';
    if (name.indexOf('overscroll-behavior') === 0) return 'overscroll-behavior';
    return name.split('-')[0];
  }
  function logicalProperty(name) {
    return /(^|-)(block|inline)(-|$)/.test(name) ||
      /-(start|end)-(start|end)-radius$/.test(name);
  }
  // Whether any of ``styles`` declares `all`, or a logical property of the
  // family of any of ``physical``.
  function reachedLogically(physical, styles) {
    const families = physical.map(propertyFamily);
    for (const style of styles) {
      if (!style) continue;
      if (style.getPropertyValue('all') !== '') return true;
      for (let i = 0; i < style.length; i++) {
        const name = style[i];
        if (name === 'all') return true;
        if (logicalProperty(name) && families.indexOf(propertyFamily(name)) >= 0) return true;
      }
    }
    return false;
  }
  // The properties an animation on ``el`` sets now (CSS animations, script
  // animations), as CSS names: they override every normal declaration, so no
  // declaration is what renders them. `null` when the browser cannot say (no
  // `getAnimations`). A running CSS transition is not counted: the capture
  // reads a property it sets at the transition's end (`holdAtRest`), which is
  // the value the cascade gives it.
  function animatedProperties(el) {
    if (typeof el.getAnimations !== 'function') return null;
    const names = [];
    const kebab = (name) => name === 'cssFloat' ? 'float' :
      name.replace(/[A-Z]/g, (c) => '-' + c.toLowerCase());
    try {
      for (const animation of el.getAnimations()) {
        if (runningTransition(animation)) continue;
        if (animation.transitionProperty) names.push(animation.transitionProperty);
        const effect = animation.effect;
        if (!effect || typeof effect.getKeyframes !== 'function') { names.push('all'); continue; }
        for (const frame of effect.getKeyframes()) {
          for (const key of Object.keys(frame)) {
            if (key === 'offset' || key === 'computedOffset' || key === 'easing' ||
                key === 'composite') continue;
            names.push(key.indexOf('--') === 0 ? key : kebab(key));
          }
        }
      }
    } catch (e) { return null; }
    return names;
  }
  // Whether an animated property can set any of ``physical``: the same
  // property, a shorthand of it or a longhand of it, a logical property of
  // its family, or `all`.
  function animatedAny(physical, animated) {
    for (const name of animated) {
      if (name === 'all') return true;
      for (const property of physical) {
        if (name === property || property.indexOf(name + '-') === 0 ||
            name.indexOf(property + '-') === 0) return true;
        if (logicalProperty(name) && propertyFamily(name) === propertyFamily(property)) return true;
      }
    }
    return false;
  }
  // The capture reads the element AT REST: as it renders with no person's
  // pointer, press, keyboard focus or URL fragment on it, and with every
  // transition it is running at its end. The click that selects an element
  // leaves the pointer on it (`:hover`), a press is `:active`, the browser
  // focuses a focusable element on that press (`:focus`, and `:focus-within`
  // on its ancestors), and the page's fragment may target it (`:target`): a
  // value a rule gives only in one of those states is not the element's own,
  // and an edit made from it writes that state's value into the rule that
  // renders when the state ends. Editor spec "Visual box model" (which rule
  // decides is measured "without changing what the preview renders").
  //
  // USER_STATE_PSEUDO are the pseudo-classes a person's pointer, keyboard or
  // the fragment sets; `-webkit-drag` too. Every other pseudo-class keeps the
  // value it has (`:checked`, `:open`, `:disabled` are the element's state).
  const USER_STATE_PSEUDO = { 'hover': 1, 'active': 1, 'focus': 1, 'focus-visible': 1,
    'focus-within': 1, 'target': 1, 'target-within': 1, '-webkit-drag': 1 };
  // A class no element carries: it has a pseudo-class's specificity (0,1,0),
  // and matches nothing, so `:hover` becomes "never hovered" and
  // `:not(:hover)` "always", with the selector's specificity unchanged.
  const AT_REST_CLASS = 'isonim-editor-at-rest-state';
  // ``text`` with each user-state pseudo-class replaced by `.AT_REST_CLASS`,
  // read by CSS Syntax rules as `selectorDependsOnState` reads it (an escape
  // is part of a name, a string or attribute value is text); null when it
  // has none.
  function selectorAtRest(text) {
    text = String(text || '');
    let out = '', changed = false, i = 0;
    const copyTo = (end) => { out += text.slice(i, end); i = end; };
    while (i < text.length) {
      const ch = text[i];
      if (ch === '\\') {
        let at = i + 1;
        if (at < text.length && /[0-9A-Fa-f]/.test(text[at])) {
          for (let digits = 0; digits < 6 && at < text.length && /[0-9A-Fa-f]/.test(text[at]); digits++) at++;
          if (at < text.length && /[ \t\n\r\f]/.test(text[at])) at++;
        } else {
          at++;
        }
        copyTo(Math.min(at, text.length));
        continue;
      }
      if (ch === '"' || ch === "'") {
        let at = i + 1;
        for (; at < text.length && text[at] !== ch; at++) if (text[at] === '\\') at++;
        copyTo(Math.min(at + 1, text.length));
        continue;
      }
      if (ch === '[') {
        let at = i + 1;
        for (; at < text.length && text[at] !== ']'; at++) {
          if (text[at] === '\\') { at++; continue; }
          if (text[at] === '"' || text[at] === "'") {
            const quote = text[at];
            for (at++; at < text.length && text[at] !== quote; at++) if (text[at] === '\\') at++;
          }
        }
        copyTo(Math.min(at + 1, text.length));
        continue;
      }
      if (ch === ':') {
        if (text[i + 1] === ':') {
          let at = i + 2;
          while (at < text.length && /[A-Za-z0-9_\-]/.test(text[at])) at++;
          copyTo(at);
          continue;
        }
        let end = i + 1;
        while (end < text.length && /[A-Za-z0-9_\-]/.test(text[end])) end++;
        const name = text.slice(i + 1, end).toLowerCase();
        if (USER_STATE_PSEUDO[name] && text[end] !== '(') {
          out += '.' + AT_REST_CLASS;
          i = end;
          changed = true;
          continue;
        }
        copyTo(end);
        continue;
      }
      copyTo(i + 1);
    }
    return changed ? out : null;
  }
  window.__isonimSelectorAtRest = selectorAtRest;
  function editorOwnedSheet(sheet) {
    let owner = null;
    try { owner = sheet.ownerNode; } catch (e) {}
    return !!(owner && owner.id && owner.id.indexOf('isonim-editor') === 0);
  }
  // Every rule whose selector names a user state, in every sheet that can
  // style the document: a state anywhere can change what ``el`` renders --
  // its own or an ancestor's (inherited and custom properties reach it), a
  // descendant's (`.card:hover > * { padding-top: 40px }` makes the card
  // taller) or a sibling's or any other element's (a hovered neighbour that
  // grows stretches the row the element is laid out in). The sheets are the
  // document's, and those of each shadow root in it (an open one, and a
  // closed one the preview's hook kept: `hostedShadowRoot`), the editor's
  // own aside. `unread` counts the sheets that could not be read (a
  // cross-origin sheet), whose state rules stay as they are. Each entry
  // says which tree's sheet holds it (`root`: the document or a shadow
  // root) and whether its selector is relative to another (`relative`: a
  // rule nested in a style rule or under `@scope`), for `keepsRunning`.
  // `containers` is set when a sheet has a `@container` rule or a container
  // query unit, through which a size the hold changes anywhere can change
  // any element's style.
  function userStateRules() {
    const found = [];
    found.unread = 0;
    found.containers = false;
    const containerUnits = /[0-9.](cqw|cqh|cqi|cqb|cqmin|cqmax)\b/i;
    const visit = (rules, root, relative) => {
      for (const rule of rules) {
        const kind = rule.constructor && rule.constructor.name;
        if (kind === 'CSSContainerRule') found.containers = true;
        if (rule.type === CSSRule.STYLE_RULE) {
          if (rule.style && containerUnits.test(rule.style.cssText)) found.containers = true;
          const original = rule.selectorText;
          const rest = selectorAtRest(original);
          if (rest !== null) {
            found.push({ rule: rule, original: original, rest: rest, root: root, relative: relative });
          }
          if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules, root, true);
        } else if (rule.type === CSSRule.IMPORT_RULE) {
          let imported = null;
          try { imported = rule.styleSheet && rule.styleSheet.cssRules; } catch (e) {}
          if (imported) visit(imported, root, relative); else found.unread++;
        } else if (rule.cssRules) {
          visit(rule.cssRules, root, relative || kind === 'CSSScopeRule');
        }
      }
    };
    const sheets = new Map();
    for (const sheet of [...document.styleSheets, ...(document.adoptedStyleSheets || [])]) {
      if (!sheets.has(sheet)) sheets.set(sheet, document);
    }
    const visitRoots = (scope) => {
      for (const node of scope.querySelectorAll('*')) {
        const hosted = hostedShadowRoot(node);
        if (!hosted) continue;
        for (const sheet of [...(hosted.styleSheets || []), ...(hosted.adoptedStyleSheets || [])]) {
          if (!sheets.has(sheet)) sheets.set(sheet, hosted);
        }
        visitRoots(hosted);
      }
    };
    visitRoots(document);
    const editorSheets = window.__isonimEditorSheets;
    for (const [sheet, root] of sheets) {
      if (sheet.disabled || editorOwnedSheet(sheet) || (editorSheets && editorSheets.has(sheet))) continue;
      let rules = null;
      try { rules = sheet.cssRules; } catch (e) { found.unread++; continue; }
      visit(rules, root, false);
    }
    return found;
  }
  function runningTransition(animation) {
    return isInterface(animation, 'CSSTransition') &&
      (animation.playState === 'running' || animation.playState === 'paused');
  }
  function liveCssAnimation(animation) {
    return isInterface(animation, 'CSSAnimation') &&
      animation.playState !== 'idle';
  }
  // Every animation of the page: the document's, and those of each shadow
  // root it can reach (an open one, and a closed one the preview's hook
  // kept: `hostedShadowRoot`), which `document.getAnimations()` leaves out.
  function pageAnimations() {
    const found = [];
    const seen = new Set();
    const add = (list) => {
      for (const animation of list) {
        if (!seen.has(animation)) { seen.add(animation); found.push(animation); }
      }
    };
    try { add(document.getAnimations()); } catch (e) {}
    const visit = (scope) => {
      for (const node of scope.querySelectorAll('*')) {
        const hosted = hostedShadowRoot(node);
        if (!hosted) continue;
        try { add(hosted.getAnimations()); } catch (e) {}
        visit(hosted);
      }
    };
    visit(document);
    return found;
  }
  // The element a node's box is laid out in, across shadow boundaries (a
  // slotted node's slot, a shadow root's host): one whose style changes
  // can change the node's, through inheritance or `display`.
  function flatParent(node) {
    if (node.assignedSlot) return node.assignedSlot;
    if (node.parentElement) return node.parentElement;
    const parentNode = node.parentNode;
    return parentNode && parentNode.host ? parentNode.host : null;
  }
  // Whether ``node`` is a size container (`container-type` other than
  // `normal`): queries and container-relative lengths inside it read its
  // size. One that cannot be read counts as one.
  function sizeContainer(node) {
    try {
      const type = window.getComputedStyle(node).getPropertyValue('container-type');
      return !!type && type !== 'normal';
    } catch (e) { return true; }
  }
  // ``node`` and every element its box is laid out in.
  function flatChain(node) {
    const chain = [];
    for (let at = node; at && at.nodeType === 1; at = flatParent(at)) chain.push(at);
    return chain;
  }
  // Whether holding the state rule ``entry`` at rest (`userStateRules`)
  // leaves the style of every element in ``kept`` as it is. A rule's
  // selector, as written or at rest, that matches none of them gives none
  // of them a declaration, in either form; the style of an element is
  // decided by the rules that match it and, through inheritance (custom
  // properties included) and `display`, by those that match the elements
  // its box is laid out in, all of which ``kept`` holds (`flatChain`). A
  // pseudo-element's rule is judged by its originating element. What
  // cannot be judged that way changes them as far as this can tell: a
  // relative selector (nested, under `@scope`), a shadow tree's rule where
  // one of them is in that tree, its host or slotted into it, a `::part()`
  // or `::slotted()` selector, a selector `matches` rejects, and any rule
  // when the page has container queries (`containers`).
  function keepsRunning(entry, kept, containers) {
    if (!kept.length) return true;
    if (containers || entry.relative) return false;
    const strip = (text) => text.replace(/::?(before|after|marker|placeholder|backdrop|first-line|first-letter|selection|file-selector-button|target-text|spelling-error|grammar-error|view-transition[\w-]*)(\([^()]*\))?/gi, '');
    const written = entry.original;
    if (/::(part|slotted)\b|:host-context\b/i.test(written)) {
      if (kept.some((node) => node.getRootNode() !== document)) return false;
    }
    if (entry.root !== document) {
      const root = entry.root;
      return !kept.some((node) => node.getRootNode() === root || node === root.host ||
        (node.assignedSlot && node.assignedSlot.getRootNode() === root));
    }
    const original = strip(written);
    const rest = strip(entry.rest);
    try {
      return !kept.some((node) => node.getRootNode() === document &&
        (node.matches(original) || node.matches(rest)));
    } catch (e) {
      return false;
    }
  }
  // Every longhand a rule and the rules nested in it declare, and whether
  // any of them is a custom property (which any value may read).
  function declaredLonghands(rule, into) {
    if (rule.style) {
      for (let i = 0; i < rule.style.length; i++) {
        const name = rule.style[i];
        into.names.add(name);
        if (name.indexOf('--') === 0) into.custom = true;
      }
    }
    if (rule.cssRules) {
      for (const inner of rule.cssRules) declaredLonghands(inner, into);
    }
    return into;
  }
  // The longhands that only paint: none changes the geometry of any box,
  // makes a box a containing block or a stacking context that lays boxes
  // out differently (`filter`, `backdrop-filter`, `transform`,
  // `perspective`, `will-change`, `contain` do), or starts an animation.
  // This is an allowlist, so it fails safe: every other property -- one it
  // does not know, a custom property, `visibility` (`collapse` removes a
  // table row or a flex item), `animation-*` and `transition-*` (judged by
  // what they move: `movedLonghands`) -- counts as one that may change
  // layout (`paintOnly`).
  const PAINT_ONLY = /^(color|opacity|cursor|caret-color|accent-color|fill|fill-opacity|stroke|stroke-opacity|stop-color|stop-opacity|flood-color|flood-opacity|lighting-color|box-shadow|text-shadow|outline-color|outline-style|outline-width|outline-offset|background-color|background-image|background-position-x|background-position-y|background-size|background-repeat|background-origin|background-clip|background-attachment|background-blend-mode|border-(top|right|bottom|left|block-start|block-end|inline-start|inline-end)-color|text-decoration-color|text-decoration-line|text-decoration-style|text-decoration-thickness|text-decoration-skip-ink|text-underline-offset|text-emphasis-color|column-rule-color|scrollbar-color|pointer-events|user-select)$/;
  // Whether every longhand of ``name`` (a longhand or a shorthand) only
  // paints.
  const paintOnlyKnown = new Map();
  function paintOnly(name) {
    if (paintOnlyKnown.has(name)) return paintOnlyKnown.get(name);
    let longhands = [name];
    try {
      const probe = document.createElement('div').style;
      probe.setProperty(name, 'inherit');
      if (probe.length) longhands = Array.from({ length: probe.length }, (_, i) => probe[i]);
    } catch (e) {}
    const result = longhands.every((longhand) => PAINT_ONLY.test(longhand));
    paintOnlyKnown.set(name, result);
    return result;
  }
  // The longhands of every `@keyframes` rule of the page (the document's
  // and each shadow root's it can reach), by name; `null` when a sheet
  // cannot be read (its keyframes are unknown). A name in more than one
  // scope gets the union.
  function pageKeyframes() {
    const found = new Map();
    let unread = false;
    const visit = (rules) => {
      for (const rule of rules) {
        if (rule.type === CSSRule.KEYFRAMES_RULE) {
          const into = found.get(rule.name) || { names: new Set(), custom: false };
          found.set(rule.name, into);
          for (const frame of rule.cssRules) {
            for (let i = 0; i < frame.style.length; i++) {
              const name = frame.style[i];
              // Not animated: how a keyframe eases, and how it composes.
              if (/^animation-(timing-function|composition)$/.test(name)) continue;
              into.names.add(name);
              if (name.indexOf('--') === 0) into.custom = true;
            }
          }
        } else if (rule.type === CSSRule.IMPORT_RULE) {
          let imported = null;
          try { imported = rule.styleSheet && rule.styleSheet.cssRules; } catch (e) {}
          if (imported) visit(imported); else unread = true;
        } else if (rule.cssRules) {
          visit(rule.cssRules);
        }
      }
    };
    const sheetsOf = (root) => [...(root.styleSheets || []), ...(root.adoptedStyleSheets || [])];
    const roots = [document];
    const visitRoots = (scope) => {
      for (const node of scope.querySelectorAll('*')) {
        const hosted = hostedShadowRoot(node);
        if (!hosted) continue;
        roots.push(hosted);
        visitRoots(hosted);
      }
    };
    visitRoots(document);
    for (const root of roots) {
      for (const sheet of sheetsOf(root)) {
        let rules = null;
        try { rules = sheet.cssRules; } catch (e) { unread = true; continue; }
        visit(rules);
      }
    }
    return unread ? null : found;
  }
  // Adds to ``into`` the longhands the animations and transitions a rule
  // (and the rules nested in it) sets may move, as it is written and as
  // the page would be without it. A rule that sets an `animation-*`
  // longhand can start, restart, change, rename or stop an animation (CSS
  // Animations 1): the one it names, and the one the element would run
  // without it, which another rule names. So it counts what every
  // `@keyframes` rule of the page sets (every CSS animation is one of
  // them). One that sets a `transition-*` longhand can start a transition
  // (CSS Transitions 1) of what `transition-property` names, or stop one
  // that is running (`transition-property: none` while not hovered): so it
  // counts those and what every running CSS transition of the page moves
  // (``transitioning``; none starts while the page is held). What cannot be
  // resolved -- a `var()`, `all`, a transition that does not name its
  // properties, a keyframes name no rule defines (it may be in a closed
  // shadow tree), a sheet that cannot be read -- counts as a custom
  // property does: any value may change.
  function movedLonghands(rule, into, keyframes, transitioning) {
    if (rule.style) {
      const declared = Array.from({ length: rule.style.length }, (_, i) => rule.style[i]);
      if (declared.some((name) => /^animation(-|$)/.test(name))) {
        const frames = keyframes();
        const named = (rule.style.getPropertyValue('animation-name') || '').trim();
        if (!frames || /\(/.test(named)) {
          into.custom = true;
        } else {
          const names = named ? named.split(',').map((name) => name.trim().replace(/^["']|["']$/g, '')) : null;
          for (const [, set] of frames) {
            for (const longhand of set.names) into.names.add(longhand);
            if (set.custom) into.custom = true;
          }
          if (names && names.some((name) => name !== 'none' && !frames.has(name))) into.custom = true;
        }
      }
      if (declared.some((name) => /^transition(-|$)/.test(name))) {
        const listed = (rule.style.getPropertyValue('transition-property') || '').trim();
        if (!listed || /\(|(^|[\s,])all([\s,]|$)/i.test(listed)) {
          into.custom = true;
        } else {
          for (const item of listed.split(',')) {
            const name = item.trim();
            if (!name || name === 'none') continue;
            if (name.indexOf('--') === 0) into.custom = true;
            const probe = document.createElement('div').style;
            try { probe.setProperty(name, 'inherit'); } catch (e) {}
            if (!probe.length) into.names.add(name);
            for (let i = 0; i < probe.length; i++) into.names.add(probe[i]);
          }
          for (const name of transitioning()) into.names.add(name);
        }
      }
    }
    if (rule.cssRules) {
      for (const inner of rule.cssRules) movedLonghands(inner, into, keyframes, transitioning);
    }
    return into;
  }
  // Properties that move or scale a box as drawn (its client rect), and
  // make it a containing block only for its own descendants' absolutely
  // positioned boxes, which never size their ancestors or the boxes beside
  // them. Used only for a resize (`resizeMoving`), where the element is
  // never one of the animated box's descendants; anywhere else they count
  // as layout (an anchor inside the box may size the element).
  const TRANSFORMING = /^(transform|translate|rotate|scale|transform-origin|transform-box|transform-style|perspective|perspective-origin|offset(-[a-z]+)*)$/;
  // Properties that are not inherited and that no descendant's value reads
  // (CSS Cascade 4 section 7; each property's definition). Any other one a
  // rule sets on an element can change its descendants' values: an
  // inherited property (`font-size`, which `em` reads, `line-height`, which
  // `lh` reads, `letter-spacing`, `writing-mode`, `direction`, `color`), a
  // custom property a `var()` reads, `zoom`, `content-visibility`, and
  // every property this list does not know.
  const NOT_INHERITED = /^(display|position|float|clear|z-index|top|right|bottom|left|inset(-[a-z]+)*|width|height|min-[a-z-]+|max-[a-z-]+|inline-size|block-size|margin(-[a-z]+)*|padding(-[a-z]+)*|border(?!-collapse$|-spacing$)(-[a-z]+)*|outline(-[a-z]+)*|box-sizing|box-shadow|background(-[a-z]+)*|opacity|overflow(-[a-z]+)*|transform|translate|rotate|scale|transform-origin|transform-box|transform-style|perspective|perspective-origin|filter|backdrop-filter|mix-blend-mode|isolation|clip|clip-path|mask(-[a-z]+)*|flex(-[a-z]+)*|order|grid(-[a-z]+)*|gap|row-gap|column-gap|align-[a-z]+|justify-[a-z]+|place-[a-z]+|vertical-align|content|counter-[a-z]+|transition(-[a-z]+)*|animation(-[a-z]+)*|will-change|contain|contain-intrinsic-[a-z-]+|container(-[a-z]+)*|aspect-ratio|object-[a-z]+|text-decoration(-line|-color|-style|-thickness)?|text-overflow|resize|appearance|table-layout|columns|column-[a-z-]+|scroll-[a-z-]+|overscroll-[a-z-]+|offset(-[a-z]+)*)$/;
  // The longhands an animation moves: a CSS transition's property, a CSS
  // animation's keyframes' (camel-cased by `getKeyframes`; a shorthand one
  // reports is taken as its longhands, so `paintOnly` judges each).
  function animatedNames(animation) {
    if (animation.transitionProperty) return [animation.transitionProperty];
    const names = new Set();
    try {
      for (const frame of animation.effect.getKeyframes()) {
        for (const key of Object.keys(frame)) {
          if (['offset', 'easing', 'composite', 'computedOffset'].indexOf(key) >= 0) continue;
          const name = key.indexOf('--') === 0 ? key : key.replace(/[A-Z]/g, (c) => '-' + c.toLowerCase());
          const probe = document.createElement('div').style;
          try { probe.setProperty(name, 'inherit'); } catch (e) {}
          if (probe.length > 1) for (let i = 0; i < probe.length; i++) names.add(probe[i]);
          else names.add(name);
        }
      }
    } catch (e) {}
    return names.size ? Array.from(names) : ['all'];
  }
  // Holds ``el``'s document at rest for one capture, without changing what
  // it renders, and without changing the style of any element a running
  // CSS transition or CSS animation depends on, so that every animation of
  // the page stays the same object, on the same timeline, and no event is
  // dispatched:
  // - no new transition starts anywhere while it is held: an adopted sheet
  //   gives every element a zero transition duration and delay (which leaves
  //   a running transition running, where `transition: none` cancels it);
  // - every rule `userStateRules` finds has its selector replaced by its
  //   `selectorAtRest` form (no DOM mutation; the selector is put back, and
  //   checked, by `release`), and the rules are named by the selector as
  //   written (`authoredSelector`, `window.__isonimRestingSelectorMap`) --
  //   except a rule that could change the style of an element running an
  //   animation, or of one its box is laid out in (`keepsRunning`): holding
  //   it would cancel the animation (CSS Transitions 1 section 3 cancels a
  //   transition whose property gets another value; a CSS animation ends
  //   when its name changes or its box goes away), so it stays in force;
  // - every running transition is moved to its end for the reads and put
  //   back to its time by `release`, within this task: one no state rule
  //   in force can change ends at the value its element has at rest.
  // A value the rules left in force can change is not read
  // (`hold.withheld`): `value(property)` reads '' for it, and
  // `withheldProperties()` lists them, with the reason (`hold.reason`).
  // `timings(read)` reads with the zero durations lifted (for the
  // transition rows themselves).
  let restingSelectors = null;
  // What a read at rest could not put back (`release` below), once one could
  // not: this document then no longer renders as the page does, so every
  // later read at rest is refused with that reason, never read as the
  // element's own, until the preview is reloaded (a fresh document and
  // bridge). A scroll position alone is not kept here: it changes no value a
  // read takes.
  let pageChanged = null;
  // Sets ``pageChanged``, and tells the declaration runtime in the head
  // (`__isonimSetDeclaration`, `__isonimOverrideValue`,
  // `__isonimLocalDeclarationRefusal`), which decides where an inspector
  // edit lands and whether the preview shows it from these same rules: it
  // refuses with this reason. A read-only property of the window, so page
  // code cannot clear it; it goes with the document.
  function markPageChanged(fault) {
    pageChanged = fault;
    const left = fault.rules.map((rule) => 'the rule ' + rule).concat(fault.others);
    const reason = 'The preview is still changed: reading ' + fault.element +
      ' could not put back ' + left.join(', ') +
      '. Nothing was changed. Reload the preview to edit again.';
    try {
      Object.defineProperty(window, '__isonimPreviewChanged',
        { value: reason, writable: false, configurable: false, enumerable: false });
    } catch (e) {}
  }
  // ``node`` named for a person as the Layers panel names it (`labelFor`):
  // the page for the document's own scroller, and for a scroller the panel
  // does not list (one in an open shadow root) the nearest element it does.
  function userName(node) {
    if (!node) return 'an element';
    if (node === document.scrollingElement || node === document.documentElement ||
        node === document.body) return 'the page';
    // The panel lists the document's own elements, not a shadow root's.
    const listed = (at) => at.nodeType === 1 && at.getRootNode() === document && isSelectable(at);
    if (listed(node)) return labelFor(node);
    for (let at = node; at;) {
      const up = at.parentElement ||
        (at.getRootNode && at.getRootNode() !== document ? at.getRootNode().host : null);
      if (!up || up === document.documentElement || up === document.body) break;
      if (listed(up)) return 'a scroll area inside ' + labelFor(up);
      at = up;
    }
    return 'a scroll area on the page';
  }
  // Reports a read at rest that could not put the page back, or was refused
  // because an earlier one could not: to the editor, which says so in its
  // status bar and offers to reload the preview
  // (`isonim-preview-capture-fault`), on the console, and in
  // `window.__isonimCaptureFault` (`faults`: the rules by selector as
  // written, then anything else, then 'the scroll position of <name>').
  function reportCaptureFault(fault) {
    // A document the editor has already replaced (its frame now holds
    // another srcdoc, not yet loaded) reports nothing: what it says is
    // about a page that is going away.
    let current = true;
    try { current = !bridgeFrame || bridgeFrame.getAttribute('srcdoc') === bridgeSrcdoc; } catch (e) {}
    const faults = fault.rules.concat(fault.others,
      fault.scrolls.map((name) => 'the scroll position of ' + name), fault.restarts || []);
    const message = (fault.refused ?
      'The preview capture was refused: an earlier capture could not put back ' :
      'The preview capture could not put back ') + faults.join(', ') +
      (fault.rules.length || fault.others.length || fault.refused ?
        '; the preview no longer renders as the page does until it is reloaded.' :
        '; the values read are correct.');
    window.__isonimCaptureFault = { faults: faults, message: message, refused: !!fault.refused };
    try { console.error(message); } catch (e) {}
    if (!current) return message;
    // Marked on the frame, so that the document that replaces this one
    // withdraws the report (at the end of this bridge's start).
    try { if (bridgeFrame) bridgeFrame.__isonimCaptureFaultDocument = bridgeDocument; } catch (e) {}
    try {
      parent.dispatchEvent(new CustomEvent('isonim-preview-capture-fault', { detail: {
        action: fault.action, element: fault.element, earlier: fault.earlier || '',
        rules: fault.rules.slice(), others: fault.others.slice(),
        scrolls: fault.scrolls.slice(), restarts: (fault.restarts || []).slice(),
        refused: !!fault.refused } }));
    } catch (e) {}
    return message;
  }
  // The exception a read at rest throws when it is refused or leaves the
  // page changed: already reported (`reportCaptureFault`), so the gesture
  // that asked for the read catches it and does nothing more.
  function captureFaultError(message) {
    const error = new Error(message);
    error.isonimCaptureFault = true;
    return error;
  }
  function isCaptureFault(error) {
    return !!(error && error.isonimCaptureFault);
  }
  function authoredSelector(rule) {
    const kept = restingSelectors && restingSelectors.get(rule);
    return typeof kept === 'string' ? kept : rule.selectorText;
  }
  function holdAtRest(el, action) {
    const purpose = action || 'select';
    if (pageChanged) {
      throw captureFaultError(reportCaptureFault({ action: purpose, element: labelFor(el),
        earlier: pageChanged.element, rules: pageChanged.rules, others: pageChanged.others,
        scrolls: [], refused: true }));
    }
    const hold = { el: el, unread: 0, refused: 0, restored: true, selfMoving: false,
      still: null, animated: null, kept: [], inForce: [], containers: false, reason: '' };
    const changed = [];
    const map = new WeakMap();
    const scrolled = [];
    const seeked = [];
    let atEnds = false;
    const times = new Map();
    let running = [];
    let adopted = false;
    let released = false;
    let style = null;
    const adoptStill = () => {
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, hold.still];
      adopted = true;
    };
    const dropStill = () => {
      document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== hold.still);
      adopted = false;
    };
    // Puts back everything the hold changed, in the reverse order, whatever
    // it had got to (it also runs when the hold itself throws): the times
    // of the running transitions, the selectors, the zero-duration sheet,
    // the scroll offsets. Runs once. Whatever does not read back as it was
    // is reported after everything else has been put back
    // (`reportCaptureFault`). A selector, a transition's time or the hold's
    // sheet left changed also marks the document changed (`pageChanged`) and
    // throws, so nothing is selected, dragged or sent from a page the
    // capture could not restore. A scroll position left elsewhere, or an
    // animation that ran before the read and does not run after it, changes
    // no value read: it is reported and the read stands.
    hold.release = () => {
      if (released) return;
      released = true;
      const rules = [];
      const others = [];
      const scrolls = [];
      // The last move to the transitions' ends is put back (`unseekEnds`);
      // a time that does not take is reported.
      for (let k = (atEnds ? seeked.length : 0) - 1; k >= 0; k--) {
        const [animation, time] = seeked[k];
        try {
          if (time.start !== null) animation.startTime = time.start;
          else animation.currentTime = time.current;
        } catch (e) {
          others.push('the time of a running ' + (animation.transitionProperty || '') +
            ' transition on ' + userName(animation.effect && animation.effect.target));
        }
      }
      for (let k = changed.length - 1; k >= 0; k--) {
        const entry = changed[k];
        try { entry.rule.selectorText = entry.original; } catch (e) {}
        let back = '';
        try { back = entry.rule.selectorText; } catch (e) {}
        if (back !== entry.original) rules.push(entry.original);
      }
      restingSelectors = null;
      window.__isonimRestingSelectorMap = null;
      // Computed once more with every selector back and transitions still
      // held, so the next style change starts from what rendered before.
      try { window.getComputedStyle(el).getPropertyValue('padding-top'); } catch (e) {}
      try { if (adopted) dropStill(); } catch (e) { others.push('the editor\'s hold on the page\'s transitions'); }
      const restarts = [];
      try {
        // `getAnimations()` computes the document's style first.
        pageAnimations();
        for (const animation of running) {
          if (animation.playState === 'idle') {
            const transition = isInterface(animation, 'CSSTransition');
            restarts.push('the running ' + ((transition ? animation.transitionProperty : animation.animationName) || '') +
              (transition ? ' transition' : ' animation') + ' on ' +
              userName(animation.effect && animation.effect.target));
          }
        }
      } catch (e) {}
      // Laying the document out at rest can clamp a scroll offset only the
      // state's layout allowed (a hover rule that makes the page taller);
      // each is put back, at once whatever the page's `scroll-behavior`, or,
      // should page code make `scrollTo` fail, by assigning the offsets. One
      // that still does not read back is reported like a rule.
      const near = (a, b) => Math.abs(a - b) < 1;
      for (const [node, top, left] of scrolled) {
        let back = false;
        try {
          if (!near(node.scrollTop, top) || !near(node.scrollLeft, left)) {
            try {
              node.scrollTo({ top: top, left: left, behavior: 'instant' });
            } catch (e) {
              node.scrollTop = top;
              node.scrollLeft = left;
            }
          }
          back = near(node.scrollTop, top) && near(node.scrollLeft, left);
        } catch (e) {}
        if (!back) scrolls.push(userName(node));
      }
      hold.restored = rules.length === 0 && others.length === 0;
      if (!hold.restored || scrolls.length || restarts.length) {
        const fault = { action: purpose, element: labelFor(el), rules: rules,
          others: others, scrolls: scrolls, restarts: restarts, refused: false };
        if (!hold.restored) markPageChanged(fault);
        const message = reportCaptureFault(fault);
        if (!hold.restored) throw captureFaultError(message);
      }
    };
    try {
      // Style computed first, as the page has it: a state the selecting
      // gesture has just set (the pointer arriving) starts its transitions
      // here, as it would on the next frame, and they are then running ones,
      // which the hold leaves as they are.
      window.getComputedStyle(el).getPropertyValue('padding-top');
      const moving = new Set();
      const kept = new Set();
      for (const animation of pageAnimations()) {
        times.set(animation, { start: animation.startTime, current: animation.currentTime });
        if (!runningTransition(animation) && !liveCssAnimation(animation)) continue;
        running.push(animation);
        const target = animation.effect && animation.effect.target;
        if (!target) continue;
        if (runningTransition(animation)) moving.add(target);
        for (const node of flatChain(target)) kept.add(node);
      }
      hold.kept = Array.from(kept);
      hold.selfMoving = moving.has(el);
      hold.animated = animatedProperties(el);
      // `:is()` takes the specificity of its most specific argument, matched
      // or not, so the sheet matches every element with an id selector's
      // weight three times over: it outranks a page's own `!important`
      // transition (`.card { transition: padding 1s !important }`), which a
      // bare `*` would not. Only an inline `!important` transition still wins.
      // An element running a transition takes the zero durations too: a
      // running transition keeps running when its duration changes (only a
      // change of its value or of `transition-property` cancels it, and the
      // hold changes neither: `keepsRunning`).
      const scope = ':is(*, #isonim-editor-still#isonim-editor-still#isonim-editor-still)';
      const stillText = scope + ', ' + scope + '::before, ' + scope +
        '::after { transition-duration: 0s !important; transition-delay: 0s !important; }';
      try {
        hold.still = new CSSStyleSheet();
        hold.still.replaceSync(stillText);
        // The cascade resolver walks adopted sheets too: this one is the
        // editor's, never a page rule that decides a property.
        (window.__isonimEditorSheets = window.__isonimEditorSheets || new WeakSet()).add(hold.still);
      } catch (e) { hold.still = null; }
      if (hold.still) {
        // Every scroll offset, before anything is laid out at rest: the
        // document's, every element's, and those of the elements in each
        // shadow root (a scroller a slotted element sits in): an open one,
        // and a closed one the preview's hook kept (`hostedShadowRoot`). A
        // closed root the hook did not see (a declarative one) is not
        // reached, nor its scrollers.
        const root = document.scrollingElement;
        if (root && (root.scrollTop || root.scrollLeft)) scrolled.push([root, root.scrollTop, root.scrollLeft]);
        const visitScrollers = (scope) => {
          for (const node of scope.querySelectorAll('*')) {
            if (node !== root && (node.scrollTop || node.scrollLeft)) {
              scrolled.push([node, node.scrollTop, node.scrollLeft]);
            }
            const hosted = hostedShadowRoot(node);
            if (hosted) visitScrollers(hosted);
          }
        };
        visitScrollers(document);
        adoptStill();
        const rules = userStateRules();
        hold.unread = rules.unread;
        hold.containers = rules.containers;
        for (const entry of rules) {
          if (!keepsRunning(entry, hold.kept, rules.containers)) {
            hold.inForce.push(entry);
            continue;
          }
          try { entry.rule.selectorText = entry.rest; } catch (e) {}
          if (entry.rule.selectorText === entry.original) { hold.refused++; continue; }
          changed.push(entry);
          map.set(entry.rule, entry.original);
        }
      }
      restingSelectors = map;
      window.__isonimRestingSelectorMap = map;
      style = window.getComputedStyle(el);
      style.getPropertyValue('padding-top');
    } catch (error) {
      try { hold.release(); } catch (e) {}
      throw error;
    }
    // Every running transition -- the element's own, and any the element's
    // value or box depends on: a registered custom property its `var()`
    // reads, an ancestor's `font-size` an `em` reads, a descendant's
    // padding, a sibling's height, a `::before` -- is moved to its end for
    // the reads (`seekEnds`, which `value` calls): past its end it no longer
    // applies, and the style shows the value it moves to, which, where no
    // state rule left in force can change it, is the value at rest. It is
    // put back to its time (`unseekEnds`) before the zero durations are
    // lifted for the timing reads and in `release`. Moved and put back
    // within this task, it renders and dispatches nothing: Chromium ends a
    // transition left at its end (`transitionend`) only when a frame is
    // rendered, not when a probe changes the style within the task.
    hold.seekEnds = () => {
      if (atEnds || !hold.still) return;
      atEnds = true;
      try { pageAnimations(); } catch (e) {}
      for (const animation of running) {
        if (!runningTransition(animation) || !animation.effect || !animation.effect.target) continue;
        const end = animation.effect.getComputedTiming().endTime;
        if (!(end > 0) || !isFinite(end)) continue;
        seeked.push([animation, { start: animation.startTime, current: animation.currentTime }]);
        try { animation.currentTime = end; } catch (e) {}
      }
    };
    hold.unseekEnds = () => {
      if (!atEnds) return;
      atEnds = false;
      for (let k = seeked.length - 1; k >= 0; k--) {
        const [animation, time] = seeked[k];
        try {
          if (time.start !== null) animation.startTime = time.start;
          else animation.currentTime = time.current;
        } catch (e) {}
      }
      seeked.length = 0;
    };
    // Whether a trial size set on the element (a resize's) could change a
    // running transition or CSS animation, or one could change the size the
    // trial measures: one that moves anything but paint on the element or
    // on an element its box is laid out in (a transform there scales the
    // handle's pointer distance), or that moves a layout property inside
    // the element (its content sizes it) or on an item beside it in the
    // same flex or grid container, or any one inside the element where a
    // size container lies between them (the element itself or one inside
    // it: a `@container` rule or a container-relative length reads the
    // size the trial sets, and may change or restart the animation). One
    // elsewhere -- a progress bar, a spinner, a transform or a colour
    // inside it with no size container between -- neither sees the trial
    // nor changes its measure. A CSS
    // animation on the element itself is left to `planResize`, which
    // refuses one that decides the dragged size and names it.
    hold.resizeMoving = () => {
      const chain = flatChain(el);
      const parent = flatParent(el);
      let shared = false;
      try { shared = !!parent && /flex|grid/.test(window.getComputedStyle(parent).display); } catch (e) { shared = true; }
      return running.filter((animation) => {
        const target = animation.effect && animation.effect.target;
        if (!target) return false;
        if (target === el && !runningTransition(animation)) return false;
        const names = animatedNames(animation);
        const painted = names.every((name) => paintOnly(name));
        const laidOut = names.some((name) => !paintOnly(name) && !TRANSFORMING.test(name));
        if (chain.indexOf(target) >= 0) return !painted;
        // Inside the element, through a size container (the element itself
        // or one between them), anything may change: a `@container` rule or
        // a container-relative length reads the size the trial sets.
        let contained = false;
        for (let at = flatParent(target); at; at = flatParent(at)) {
          contained = contained || sizeContainer(at);
          if (at === el) return laidOut || contained;
        }
        return shared && flatParent(target) === parent && laidOut;
      });
    };
    // What the state rules left in force can change, so what is not read
    // (`withheld`). Each declares some longhands. Where a rule matches the
    // element or an element its box is laid out in (`reachesEl`), it may
    // set the element's own value of each of them, and, through
    // inheritance, every value of the element that reads one it passes
    // down: a property that is not in `NOT_INHERITED` (`font-size`, which
    // an `em` length reads; `line-height`, which `lh` reads; a custom
    // property, which a `var()` reads; `writing-mode`, which maps every
    // side) withholds every value of the element and its box, unless it
    // only paints (`color`, `visibility`: the element's paint values).
    // A rule's `animation-*` and `transition-*` longhands count as the
    // longhands they may move (`movedLonghands`): an animation of
    // `font-size` an ancestor's state starts is a `font-size` it sets.
    // A layout property -- any but those that only paint (`paintOnly`:
    // `filter`, `transform`, `will-change` make a containing block) -- may
    // change the element's size, its percentage or `auto` sides and where
    // it is drawn (its client rect), wherever on the page the rule
    // applies: layout reaches
    // the element by more paths than this can list (shrink-to-fit
    // ancestors, floats, anchors, absolutely positioned and table boxes,
    // `:has()`). What decides whether a rule counts is whether a state
    // changes what it matches now (`active`): a rule left in force that
    // matches the same elements as written and at rest -- a hover rule
    // nothing is hovering -- renders as it would held at rest, so it
    // changes nothing the capture reads; one whose matches differ (the
    // pointer is over an element it styles) counts, whatever it styles.
    const forced = { names: new Set(), custom: false };
    const passed = { names: new Set(), custom: false };
    let reachesEl = false;
    const chain = flatChain(el);
    const active = (entry) => {
      // A relative rule, or one whose matches this cannot list
      // (`::part()`, `::slotted()`, `:host`), or a selector the browser
      // rejects, counts.
      if (entry.relative || /::(part|slotted)\b|:host/i.test(entry.original)) return true;
      const strip = (text) => text.replace(/::?(before|after|marker|placeholder|backdrop|first-line|first-letter|selection|file-selector-button|target-text|spelling-error|grammar-error|view-transition[\w-]*)(\([^()]*\))?/gi, '');
      try {
        const written = new Set(entry.root.querySelectorAll(strip(entry.original)));
        const rest = entry.root.querySelectorAll(strip(entry.rest));
        if (rest.length !== written.size) return true;
        for (const node of rest) if (!written.has(node)) return true;
        return false;
      } catch (e) {
        return true;
      }
    };
    const changing = [];
    let frames;
    const keyframes = () => (frames === undefined ? (frames = pageKeyframes()) : frames);
    // What the page's running CSS transitions move (a rule left in force
    // could stop one).
    const transitioning = () => running.filter((animation) => runningTransition(animation))
      .map((animation) => animation.transitionProperty);
    for (const entry of hold.inForce) {
      if (!active(entry)) continue;
      changing.push(entry);
      declaredLonghands(entry.rule, forced);
      movedLonghands(entry.rule, forced, keyframes, transitioning);
      if (!keepsRunning(entry, chain, false)) {
        reachesEl = true;
        declaredLonghands(entry.rule, passed);
        movedLonghands(entry.rule, passed, keyframes, transitioning);
      }
    }
    const motion = (name) => /^(animation|transition)(-|$)/.test(name);
    const names = Array.from(forced.names).filter((name) => !motion(name));
    const layout = forced.custom || names.some((name) => !paintOnly(name));
    const inherited = Array.from(passed.names).filter((name) => !NOT_INHERITED.test(name));
    // A size container the element is laid out in (or one a rule left in
    // force makes): its size, which a layout rule left in force may change,
    // is what the element's container-relative lengths (`cqw` .. `cqmax`)
    // and the `@container` rules that apply to it or to an element it
    // inherits from read. Which values those are does not show in the
    // computed style (a `5cqw` computes to pixels), so every one is.
    const queried = layout && (forced.names.has('container-type') || forced.names.has('container') ||
      chain.slice(1).some((node) => sizeContainer(node)));
    const everything = passed.custom || queried || inherited.some((name) => !paintOnly(name));
    const paint = inherited.length > 0;
    const dependsOnLayout = (property) => {
      if (/^(width|height|min-|max-|inline-size|block-size|top|right|bottom|left|inset)/.test(property)) return true;
      if (/^(padding|margin|gap|row-gap|column-gap|border-[a-z-]*radius)/.test(property)) {
        // A length the layout does not decide (no percentage, no `auto`) is
        // the computed value itself.
        try {
          const typed = el.computedStyleMap();
          const longhands = [];
          const probe = document.createElement('div').style;
          probe.setProperty(property, 'inherit');
          for (let i = 0; i < probe.length; i++) longhands.push(probe[i]);
          return (longhands.length ? longhands : [property]).some((name) =>
            /%|auto/.test(String(typed.getAll(name))));
        } catch (e) { return true; }
      }
      return false;
    };
    hold.withheld = (property) => {
      if (!hold.inForce.length) return false;
      if (everything) return true;
      if (property === 'rect') return layout;
      if (layout && dependsOnLayout(property)) return true;
      if (!reachesEl) return false;
      if (paint && paintOnly(property)) return true;
      const probe = document.createElement('div').style;
      try { probe.setProperty(property, 'inherit'); } catch (e) {}
      const longhands = probe.length ? Array.from({ length: probe.length }, (_, i) => probe[i]) : [property];
      return longhands.some((name) => forced.names.has(name));
    };
    // Said in plain words (editor spec: a refused edit explains the
    // refusal); which rule stays in force is the capture's detail.
    if (hold.inForce.length) {
      hold.reason = 'Not measured: an animation or transition on the page affects this value.';
    }
    hold.value = (property) => {
      if (hold.withheld(property)) return '';
      hold.seekEnds();
      return style.getPropertyValue(property) || '';
    };
    hold.withheldProperties = (properties) => properties.filter((property) => hold.withheld(property));
    // The running animations that keep in force a rule which changes
    // something now: those the values not read wait for.
    hold.causes = () => running.filter((animation) => {
      const target = animation.effect && animation.effect.target;
      return !!target && changing.some((entry) =>
        !keepsRunning(entry, flatChain(target), hold.containers));
    });
    hold.timings = (read) => {
      hold.unseekEnds();
      if (!hold.still || !adopted) return read();
      // Computed once more while transitions are held, so lifting them
      // does not start one from a value a probe left in the last style.
      style.getPropertyValue('padding-top');
      dropStill();
      try { return read(); } finally { adoptStill(); }
    };
    return hold;
  }
  // ``read(style)`` with ``el``'s document held at rest (`holdAtRest`), as a
  // selection is captured: what a canvas gesture starts from and what a
  // context command sends are the element's own values, not a state's (a
  // pointer over it or over the chrome above it, its focus, the URL
  // fragment) and not a running transition's current frame. ``style`` reads
  // a property as the capture's fields do (`hold.value`), by name
  // (`getPropertyValue`) or as a camel-cased property (`style.paddingTop`);
  // the element's box (`getBoundingClientRect`) and trial sizes set on it
  // are read at rest too. The hold is put back before this returns, or
  // throws (`captureFaultError`, already reported, when the read is refused
  // or leaves the page changed). ``action`` is what the read is for, as the
  // report names it: 'drag' or 'command'. A read the hold cannot take at
  // rest -- a state rule a running animation depends on stays in force and
  // may change the element's values or its box (`hold.withheld`) -- is
  // refused: the reason is shown beside the selection and nothing starts.
  // So is one that ``restyles`` the element (a resize's trial sizes) while
  // a transition or animation runs that the trial could change or that
  // could change what it measures (`hold.resizeMoving`): a trial size set
  // on an element a transition runs on would retarget or cancel it, and in
  // the animations' current frames the trial is not at rest. Any other
  // running animation leaves the resize as it is.
  function readAtRest(el, read, action, restyles) {
    const hold = holdAtRest(el, action);
    const moving = restyles ? hold.resizeMoving() : [];
    const refused = hold.inForce.length && ['padding', 'margin', 'width', 'height', 'gap', 'rect']
      .some((property) => hold.withheld(property)) ? hold.reason :
      !moving.length ? '' : moving.every((animation) => endsIn(animation) !== Infinity) ?
        'Not resized: the page is animating something this element\'s size depends on. ' +
          'Try again when it has stopped.' :
        'Not resized: an animation or transition on the page affects this element\'s size ' +
          'and does not end by itself.';
    if (refused) {
      const reason = refused;
      hold.release();
      showBoxMessage(el, reason);
      const error = new Error(reason);
      error.isonimCaptureFault = true;
      throw error;
    }
    try {
      const value = (name) => hold.value(String(name)) || '';
      const style = new Proxy({}, {
        get: function (target, key) {
          if (key === 'getPropertyValue') return value;
          if (typeof key !== 'string') return undefined;
          return value(key.replace(/[A-Z]/g, (c) => '-' + c.toLowerCase()));
        }
      });
      if (!restyles) hold.seekEnds();
      return read(style);
    } finally {
      hold.release();
    }
  }
  // In how many milliseconds ``animation`` ends by itself; Infinity for one
  // that does not: endless, paused, already at its end and held there
  // (`animation-fill-mode`), or on a timeline time does not move (scroll).
  function endsIn(animation) {
    try {
      if (animation.playState !== 'running' ||
          !isInterface(animation.timeline, 'DocumentTimeline')) return Infinity;
      const rate = animation.playbackRate;
      const now = Number(animation.currentTime) || 0;
      const left = rate > 0 ? (animation.effect.getComputedTiming().endTime - now) / rate :
        rate < 0 ? now / -rate : Infinity;
      // Past what a timer can wait for is no ending to wait for.
      return left < 2147000000 ? Math.max(0, left) : Infinity;
    } catch (e) { return Infinity; }
  }
  // Whether something is open that reading the selection again must not
  // disturb, in the preview or in the editor around it: a pressed pointer
  // (a drag, a scrub), a canvas edit still showing its value, inline text
  // editing, a menu or a popover, and a field of the inspector being edited.
  function somethingOpen() {
    if (handleDrag || Array.from(boxPreviews.values()).some((entry) => !entry.kept)) return true;
    if (pointerPressed) return true;
    if (document.querySelector('[data-isonim-inline-editing], ' +
        '#isonim-editor-context-menu, #isonim-editor-comment-popup')) return true;
    const shown = (node) => node.getClientRects().length > 0 &&
      parent.getComputedStyle(node).visibility !== 'hidden';
    const page = parent.document;
    const focused = page.activeElement;
    if (focused && focused.closest('[data-test-id="property-panel"]') &&
        !focused.hasAttribute('data-inspector-search-input') && !focused.readOnly &&
        (focused.isContentEditable || /^(TEXTAREA|SELECT)$/.test(focused.tagName) ||
          (focused.tagName === 'INPUT' &&
            !/^(button|checkbox|radio|range|reset|submit)$/.test(focused.type)))) return true;
    return Array.from(page.querySelectorAll('[role="menu"], [role="listbox"], ' +
      '[role="dialog"], [data-compact-choice-popup]')).some(shown);
  }
  // Whether a pointer is pressed, in the preview or in the editor: every drag
  // and scrub holds one, whatever it does with the event's default. Each
  // pointer event says so; a release outside both windows is known at the
  // next one.
  let pointerPressed = false;
  function followPointer(event) {
    const was = pointerPressed;
    pointerPressed = event.type !== 'pointercancel' && event.buttons > 0;
    if (was && !pointerPressed && openWait) openWait.changed();
  }
  for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel']) {
    window.addEventListener(type, followPointer, true);
    if (parent !== window) parent.addEventListener(type, followPointer, true);
  }
  // How the editor reads ``el``, the selection just read, again
  // (`selection_reread`). When the read left values out, the editor hears
  // when the last of ``causes`` that ends by itself has ended (finished, or
  // cancelled: replaced, or its element or rule gone). The listeners are on
  // those animations and, while a read is deferred, on the preview's and the
  // editor's window; `release` removes them all.
  function openReread(el, causes) {
    const left = new Map(causes.map((animation) => [animation, endsIn(animation)]));
    const ending = () => Array.from(left.values()).filter((time) => time !== Infinity);
    const listeners = [];
    const on = (target, type, listener) => {
      target.addEventListener(type, listener, true);
      listeners.push([target, type, listener]);
    };
    const wait = { whole: !causes.length, ends: ending().length > 0, endsIn: Math.max(0, ...ending()),
      ended: null, left: null, changed: () => {} };
    wait.listen = (ended, gone) => { wait.ended = ended; wait.left = gone; };
    wait.release = () => {
      for (const [target, type, listener] of listeners) target.removeEventListener(type, listener, true);
      listeners.length = 0;
      wait.changed = () => {};
    };
    wait.gone = () => {
      if (openWait === wait) openWait = null;
      wait.release();
      if (wait.left) wait.left();
    };
    wait.blocked = somethingOpen;
    wait.watch = (changed) => {
      wait.changed = () => changed();
      for (const view of [window, parent]) {
        for (const type of ['click', 'keyup', 'focusout'])
          on(view, type, () => wait.changed());
      }
    };
    wait.read = () => {
      // A preview that is not shown reads nothing: its reads reach no one.
      if (bridgeDisposed || window.__isonimSelectedElement !== el || !el.isConnected ||
          !bridgeFrame.getClientRects().length ||
          bridgeFrame.getAttribute('srcdoc') !== bridgeSrcdoc) return false;
      return readSelection(el, el, true);
    };
    for (const animation of causes) {
      const end = () => {
        left.delete(animation);
        if (!ending().length && wait.ended) wait.ended();
      };
      on(animation, 'finish', end);
      on(animation, 'cancel', end);
    }
    return wait;
  }
  // For a read that has no element yet: whether something is open, and
  // `changed` after each event that may have closed it or when this document
  // goes, until the function returned is called.
  window.__isonimSomethingOpen = somethingOpen;
  window.__isonimWatchOpen = function (changed) {
    const wait = openWait = openReread(null, []);
    wait.listen(null, changed);
    wait.watch(changed);
    return wait.release;
  };
  function decidingSideRules(el, hold) {
    const lines = [];
    aliasMemo = new Map();
    // Read before the capture's hold moved anything (`holdAtRest`).
    const animated = hold.animated;
    // Which declaration decides each property the inspector shows, by the
    // preview runtime's own resolver (`__isonimCascadeAnswers`), asked before
    // anything below adopts a sheet: one `@cascade<TAB>answer` line each.
    const deciders = {};
    const told = {};
    try {
      const answers = window.__isonimCascadeAnswers ?
        window.__isonimCascadeAnswers(el, ISONIM_EDITABLE_PROPS) : '';
      for (const answer of answers.split('\n')) {
        if (answer) lines.push('@cascade\t' + answer);
        const fields = answer.split('\t');
        if (fields[0]) told[fields[0]] = { decider: fields[1] || '', via: fields[5] || '',
          undecided: fields[6] || '' };
        if (fields.length > 1 && fields[0] && fields[1]) deciders[fields[0]] = fields[1];
      }
    } catch (e) {}
    try {
      // The probes below run under the capture's hold (`holdAtRest`), which
      // starts no transition and cancels none; without it they do not run.
      if (!hold.still) throw new Error('no hold');
      // A state rule the hold left in force (`holdAtRest`) applies only in
      // its state: it is not one of the element's rules at rest.
      const inForce = new Set(hold.inForce.map((entry) => entry.rule));
      const matching = matchingStyleRules(el, hold.still);
      const rules = matching.filter((rule) => !inForce.has(rule));
      rules.unreadable = matching.unreadable;
      // A probe changes the rule it probes for every element it matches:
      // one that matches another element a running animation depends on
      // (`hold.kept`) is not probed, and the side stays unmeasured.
      const touchesKept = (rule) => hold.kept.some((node) => {
        if (node === el) return false;
        try { return node.matches(rule.selectorText); } catch (e) { return true; }
      });
      const names = rules.map(ruleIdentity);
      const counts = {};
      for (const name of names) counts[name] = (counts[name] || 0) + 1;
      lines.push('@matched\t' + names.join('\u001f'));
      for (const shorthand of Object.keys(ISONIM_SHORTHAND_SIDES)) {
        for (const side of ISONIM_SHORTHAND_SIDES[shorthand]) {
          // A side a `var()` shorthand sets is listed, pending substitution,
          // with an empty value.
          // Or through a flow-relative property or `all` (`padding-block`,
          // `border-start-start-radius`), which the preview runtime maps by
          // the element's writing mode and direction.
          const reached = (style) => window.__isonimLonghandDeclaration ?
            window.__isonimLonghandDeclaration(style, side, el) : null;
          const declares = (style) => style.getPropertyValue(side) !== '' ||
            style.getPropertyValue(shorthand) !== '' ||
            Array.prototype.indexOf.call(style, side) >= 0 || reached(style) !== null;
          const important = (style) => style.getPropertyPriority(side) === 'important' ||
            style.getPropertyPriority(shorthand) === 'important' ||
            !!(reached(style) || {}).important;
          const declaring = rules.filter((rule) => declares(rule.style));
          let decided = '';
          if (declares(el.style) &&
              (important(el.style) || !declaring.some((rule) => important(rule.style)))) {
            decided = 'style';
          } else if (!declaring.length) {
            decided = 'none';
          } else if (declaring.length === 1 && !declares(el.style) &&
              !rules.unreadable && conditionsHold(declaring[0])) {
            // The one block that declares the side decides it; no probe --
            // only when every sheet could be read, since a sheet that cannot
            // (cross-origin) may declare the side too.
            const name = ruleIdentity(declaring[0]);
            decided = counts[name] > 1 ? '' : name;
          } else if (hold.selfMoving) {
            // The element is running a transition, so it keeps its own
            // transition settings during the hold: a probe value would start
            // a transition or retarget the running one. Not measured.
            decided = '';
          } else {
            const before = getComputedStyle(el).getPropertyValue(side);
            let unsafe = false;
            for (const rule of declaring) {
              const style = rule.style;
              if (touchesKept(rule) || !roundTrips(style)) { unsafe = true; continue; }
              const saved = style.cssText;
              const snapshot = blockSnapshot(style);
              style.setProperty(side, '12345px', important(style) ? 'important' : '');
              const moved = getComputedStyle(el).getPropertyValue(side) !== before;
              style.cssText = saved;
              if (blockSnapshot(style) !== snapshot) {
                // Cannot happen for a block that round-trips; never trust a
                // measurement that did not put its block back.
                unsafe = true;
                break;
              }
              if (moved) {
                const name = ruleIdentity(rule);
                decided = counts[name] > 1 ? '' : name;
                break;
              }
            }
            if (!decided && unsafe) decided = '';
          }
          // Where the cascade resolver answers for the side, a measurement
          // that disagrees with it, or a side it says an animation decides or
          // that it cannot tell, is not trusted: the side is unmeasured
          // (compared by value).
          // A side the probes could not measure (a block that does not
          // survive being re-read from its own text) takes the resolver's
          // rule, where it names one rule that decides the side.
          const answer = told[side];
          if (decided && answer && (answer.undecided || answer.decider !== decided)) decided = '';
          if (!decided && answer && answer.decider && !answer.undecided &&
              answer.decider.indexOf('@animation') !== 0 &&
              (answer.decider === 'style' || counts[answer.decider] === 1)) {
            decided = answer.decider;
          }
          // What the deciding block specifies for the side, when it is not a
          // plain length: a variable, function or keyword the computed value
          // has already resolved (`var(--space)` reads back as `16px`). The
          // side's own declaration, or a single-value shorthand's.
          let specified = '';
          const block = decided === 'style' ? el.style :
            (rules.find((rule) => decided && ruleIdentity(rule) === decided) || {}).style;
          // A block that decides the side through a later flow-relative
          // declaration or `all` (`all: initial; padding-block-start: 2px`)
          // holds no text of the side's own: its `padding-top` reads the
          // `all` keyword or a declaration that loses within the block.
          const winning = block ? reached(block) : null;
          if (block && !(winning && winning.name !== side)) {
            specified = block.getPropertyValue(side).trim();
            if (!specified) {
              const whole = block.getPropertyValue(shorthand).trim();
              if (whole && !/\s/.test(whole.replace(/\([^()]*\)/g, ''))) specified = whole;
            }
            // Measured by probing a custom property on the element, which
            // would retarget a transition the element is running.
            // Not where the element, or an element inside it, runs an
            // animation (`hold.kept`): the probe gives the element a custom
            // property, which every element inside it inherits.
            if (!specified && block !== el.style && !hold.selfMoving &&
                !hold.kept.some((node) => node === el || el.contains(node))) {
              const rule = rules.find((candidate) => ruleIdentity(candidate) === decided);
              if (rule) specified = sourceSpecified(rule, shorthand, side, el);
            }
            // A math function as the stylesheet serialises it is a rewritten
            // form (`calc(5px)` for `calc(2px + 3px)`): the side shows the
            // rule's source text where it is what renders, and otherwise the
            // rendered value (editor spec "Numeric Inputs": a value is kept
            // exactly as authored). The inline style's text is the CSSOM's
            // own serialisation once a script has set it, so it is never
            // taken as written.
            if (serialisationRewrites(specified)) {
              const rule = block === el.style ? null :
                rules.find((candidate) => ruleIdentity(candidate) === decided);
              specified = rule ? verifiedSourceText(rule, side) : '';
            }
            if (/^-?(\d+\.?\d*|\.\d+)(px|rem|em|%|vw|vh|vmin|vmax|ch|ex|pt|cm|mm|in|pc)?$/i.test(specified)) {
              specified = '';
            }
          }
          if (decided) lines.push(side + '\t' + decided + (specified ? '\t' + specified : ''));
          if (decided && !deciders[side]) deciders[side] = decided;
        }
      }
      // What the deciding rule's own block holds for each property, as the
      // CSSOM serialises it: one `@declared<TAB>property<TAB>rule<TAB>text`
      // line, read by `previewDomElementRef`. The editor shows a source
      // declaration as authored only where this is the same value
      // (`viewmodels.withSourceAuthoredValues`), so a block a script changed
      // in place, or a source the preview has not rendered yet, is never
      // shown as what renders. Left out wherever the cascade resolver does
      // not say that this rule decides it through the property itself (a
      // flow-relative property or `all` decides it, or the resolver did not
      // answer) and a matching rule or the inline style declares `all` or a
      // logical property that can set the same physical one (`padding-block`
      // for `padding-top`, `inline-size` for `width`); and wherever an
      // animation on the element sets it (`animatedProperties`): the field
      // then shows the animation's current value.
      for (const property of Object.keys(deciders)) {
        const name = deciders[property];
        if (name === 'style' || name === 'none') continue;
        const owners = rules.filter((rule) => ruleIdentity(rule) === name);
        if (owners.length !== 1) continue;
        const physical = [property].concat(ISONIM_SHORTHAND_SIDES[property] || []);
        // Where the cascade resolver answered that this rule decides every
        // longhand through the property itself, a shorthand or a longhand of
        // it (no `via`), a flow-relative or `all` declaration elsewhere has
        // already been ranked and lost; otherwise any that can set the same
        // physical longhand withholds the text.
        const answer = told[property];
        const ranked = answer && answer.decider === name && !answer.via && !answer.undecided;
        if (!ranked && reachedLogically(physical, rules.map((rule) => rule.style).concat([el.style]))) continue;
        // An animation that sets it overrides the rule.
        if (animated === null || animatedAny(physical, animated)) continue;
        // A math function is sent as the rule's source text where that is
        // what renders (`verifiedSourceText`), so the writer's
        // `calc(2px + 3px)` is compared with what the rule holds, not with
        // its serialisation `calc(5px)`; otherwise as serialised, which
        // matches the writer's text only where nothing was simplified.
        let text = owners[0].style.getPropertyValue(property).trim();
        if (serialisationRewrites(text)) text = verifiedSourceText(owners[0], property) || text;
        if (text) lines.push('@declared\t' + property + '\t' + name + '\t' + text);
      }
      // Read back while the hold still holds transitions, so the next style
      // change is computed from the restored values, not from a probe value.
      getComputedStyle(el).getPropertyValue('padding-top');
    } catch (e) {
    } finally {
      aliasMemo = null;
    }
    return lines.join('\n');
  }
  // Selects ``target`` and reports its capture to the editor; false when
  // nothing was selected. A selection whose read at rest is refused (the
  // page is still changed by an earlier read) changes nothing; one whose
  // read leaves the page changed puts the earlier selection back. Either
  // way the read has reported why (`reportCaptureFault`).
  function selectElement(target) {
    const el = target;
    if (!el || el === document.documentElement || el === document.body) return false;
    if (pageChanged) {
      reportCaptureFault({ action: 'select', element: labelFor(el), earlier: pageChanged.element,
        rules: pageChanged.rules, others: pageChanged.others, scrolls: [], refused: true });
      return false;
    }
    const previous = window.__isonimSelectedElement;
    hintQuiet = true;
    const hint = document.getElementById('isonim-editor-hover-label');
    if (hint) hint.hidden = true;
    // A drag belongs to the element it was started on.
    if (handleDrag && handleDrag.element !== el) cancelHandleDrag();
    let keptReason = '';
    if (el !== window.__isonimSelectedElement) {
      const kept = keptBoxMessage();
      if (!window.__isonimSelectedElement && kept && kept.element === identityFor(el))
        keptReason = kept.text;
      else hideBoxMessage();
    }
    // Selecting something else ends inline text editing. The click handler
    // calls preventDefault, so the browser never moves focus by itself and
    // an element left editing by a double-click would otherwise stay
    // editable for the rest of the session. `blur` runs the commit path.
    document.querySelectorAll('[data-isonim-inline-editing]').forEach((node) => {
      if (node !== el && node.blur) node.blur();
    });
    document.querySelectorAll('[data-isonim-selected="true"]').forEach((node) => {
      node.removeAttribute('data-isonim-selected');
    });
    el.setAttribute('data-isonim-selected', 'true');
    window.__isonimSelectedElement = el;
    drillSync(el);
    placeHandles(el);
    if (keptReason) showBoxMessage(el, keptReason);
    return readSelection(el, previous, false);
  }
  // Reads ``el``, the selection, at rest and reports it to the editor; false
  // when the read was refused or left the page changed (``previous`` is then
  // the selection again). ``again``: the element was selected already and
  // only its values are new (`openReread`), so nothing of the selection
  // itself -- its chrome, an open message, the focus -- is touched.
  function readSelection(el, previous, again) {
    const source = parseSource(el.getAttribute('data-isonim-src'));
    // The selection and hover chrome are overlays (`syncOutlines`), so the
    // element's computed style is the document's own. It is read at rest
    // (`holdAtRest`): with no user state on the page and every running
    // transition at its end; what a state rule left in force may change is
    // not read (`hold.withheld`).
    let detail;
    let hold;
    let causes = [];
    try {
      hold = holdAtRest(el, 'select');
    } catch (error) {
      if (!isCaptureFault(error)) throw error;
      unselect(el, previous);
      return false;
    }
    try {
      const value = hold.value;
      hold.seekEnds();
      const rect = el.getBoundingClientRect();
      const stack = ancestorStack(el).reverse().map(stableSelector);
      const stackIds = ancestorStack(el).reverse().map(identityFor);
      const elementId = identityFor(el);
      // One definition, shared with the scene-graph walk: see `schemaKeyFor`
      // there for why the class list comes before the tag.
      const schemaKey = schemaKeyFor(el);
      detail = {
          elementId: elementId,
          sourceKey: sourceKeyFor(el),
          schemaKey: schemaKey,
          tag: el.tagName.toLowerCase(),
          testId: el.getAttribute('data-testid') || '',
          className: el.getAttribute('class') || '',
          role: el.getAttribute('role') || '',
          elementPath: cssPath(el),
          ancestry: stack.join(' > '),
          ancestorIds: stackIds.join(' > '),
          sourceFile: source.file,
          sourceLine: source.line,
          display: value('display'),
          position: value('position'),
          backgroundColor: value('background-color'),
          color: value('color'),
          padding: value('padding'),
          margin: value('margin'),
          width: value('width'),
          height: value('height'),
          borderRadius: value('border-radius'),
          borderWidth: value('border-width'),
          borderStyle: value('border-style'),
          borderColor: value('border-color'),
          fontSize: value('font-size'),
          fontWeight: value('font-weight'),
          lineHeight: value('line-height'),
          boxShadow: value('box-shadow'),
          opacity: value('opacity'),
          rectWidth: hold.withheld('rect') ? '' : String(Math.round(rect.width)),
          rectHeight: hold.withheld('rect') ? '' : String(Math.round(rect.height)),
          textContent: String(el.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 240),
          layerTree: JSON.stringify(layerTree(el)),
          // The authored style provenance the `ui` DSL stamped at macro time.
          // Every other style field above is a COMPUTED value, and a computed
          // value has already lost the answer to "was this a binding?". This is
          // the only field in the payload that still knows.
          styleBindings: el.getAttribute('data-isonim-props') || '',
          // Every property the inspector has a row for, from the single list in
          // `style_provenance_decode`. The named fields above are a fixed 17;
          // the panel renders 51 rows, and a row whose property the selection
          // does not carry refuses the commit with "does not expose ...".
          computedStyles: '',
          sideRules: decidingSideRules(el, hold)
      };
      // The transition rows' own durations and delays are read with the
      // hold's zero durations lifted.
      const timings = hold.timings(() => {
        const style = window.getComputedStyle(el);
        return { 'transition-duration': style.getPropertyValue('transition-duration'),
          'transition-delay': style.getPropertyValue('transition-delay') };
      });
      detail.computedStyles = ISONIM_EDITABLE_PROPS
        .map(function (p) {
          return p + '=' + ((p in timings ? timings[p] : value(p)) || '');
        }).join(';');
      // What the hold could not read at rest (`hold.withheld`): one
      // `@withheld<TAB>properties<TAB>reason` line, the properties separated
      // by U+001F, which the editor shows as not measured, with the reason.
      const withheld = hold.withheldProperties(Array.from(new Set(ISONIM_EDITABLE_PROPS.concat(
        ['display', 'position', 'background-color', 'color', 'padding', 'margin', 'width',
          'height', 'border-radius', 'border-width', 'border-style', 'border-color',
          'font-size', 'font-weight', 'line-height', 'box-shadow', 'opacity']))));
      // First, so the editor has each property before a side line names
      // its deciding rule.
      if (withheld.length) {
        causes = hold.causes();
        detail.sideRules = '@withheld\t' + withheld.join('\u001f') + '\t' +
          hold.reason.replace(/[\t\n]/g, ' ') + (detail.sideRules ? '\n' + detail.sideRules : '');
      }
    } finally {
      try {
        hold.release();
      } catch (error) {
        if (!isCaptureFault(error)) throw error;
        unselect(el, previous);
        return false;
      }
    }
    if (openWait) openWait.release();
    openWait = openReread(el, causes);
    detail.again = again;
    detail.wait = openWait;
    parent.dispatchEvent(new CustomEvent('isonim-preview-element-selected', {detail: detail}));
    return true;
  }
  // Puts back the selection ``el`` replaced (``previous``, or none) after a
  // read of ``el`` left the page changed, so the preview shows the
  // selection the editor still has.
  function unselect(el, previous) {
    if (previous === el) return;
    el.removeAttribute('data-isonim-selected');
    if (previous && previous.isConnected) {
      previous.setAttribute('data-isonim-selected', 'true');
      window.__isonimSelectedElement = previous;
      drillSync(previous);
      placeHandles(previous);
      return;
    }
    window.__isonimSelectedElement = null;
    const handles = document.getElementById('isonim-editor-selection-handles');
    const crumb = document.getElementById('isonim-editor-selection-breadcrumb');
    if (handles) handles.remove();
    if (crumb) crumb.hidden = true;
  }
  // The property and value a context command acts on: the element's own,
  // read at rest (`readAtRest`), so Copy styles copies, Paste styles without
  // a copy pastes, and Reset reports what the element has with no pointer
  // over it, no focus and no fragment target.
  function firstEditableStyle(el) {
    return readAtRest(el, function (style) {
      const candidates = ['padding', 'gap', 'width', 'height', 'color', 'background-color'];
      for (const property of candidates) {
        const value = style.getPropertyValue(property);
        if (value && value !== 'normal' && value !== 'auto' && value !== 'rgba(0, 0, 0, 0)') {
          return { property, value };
        }
      }
      return { property: 'padding', value: '0px' };
    }, 'command');
  }
  // ``el``'s own value of ``property`` at rest, for a command's `oldValue`.
  function ownValueAtRest(el, property) {
    return readAtRest(el, (style) => style.getPropertyValue(property), 'command');
  }
  function dispatchContextCommand(command, extra) {
    const selected = window.__isonimSelectedElement;
    if (!selected) return;
    // A command that says what it replaces (Paste styles, Reset) has read
    // the element already.
    const style = extra && extra.property && 'oldValue' in extra ? extra :
      firstEditableStyle(selected);
    const detail = Object.assign({
      kind: 'context',
      command: command,
      property: style.property,
      value: style.value,
      oldValue: style.value,
      sourceKey: sourceKeyFor(selected),
      measurement: stableSelector(selected)
    }, extra || {});
    const sent = new CustomEvent('isonim-preview-direct-manipulation', {
      detail: detail
    });
    parent.dispatchEvent(sent);
    return sent;
  }
  // A canvas command or gesture that changed the preview before asking (a
  // context command's Paste styles or Reset, inline text, a reorder): when
  // the editor refuses it at the act (`detail.refused`, as for a handle's
  // release, `refusedRelease`), `putBack` restores what the preview showed
  // before -- at once, transitions held -- and the reason is shown beside the
  // selection. One that changed nothing (Detach, Wrap, ...) only shows the
  // reason. Editor spec "Saving": a refused change never reaches the preview.
  function refusedCommand(sent, el, putBack) {
    const reason = sent && sent.detail && sent.detail.refused;
    if (!reason || !el) return false;
    if (putBack) {
      const hold = holdTransitions(el);
      putBack();
      hold.release();
    }
    if (window.__isonimSelectedElement === el) showBoxMessage(el, String(reason));
    return true;
  }
  // The element's own inline declaration of ``property`` (value and
  // priority), and a function that puts it back.
  function inlineKeeper(el, property) {
    const value = el.style.getPropertyValue(property);
    const priority = el.style.getPropertyPriority(property);
    return function () {
      if (value) el.style.setProperty(property, value, priority);
      else el.style.removeProperty(property);
    };
  }
  function showContextMenu(event, el) {
    const existing = document.getElementById('isonim-editor-context-menu');
    if (existing) existing.remove();
    const menu = document.createElement('div');
    menu.id = 'isonim-editor-context-menu';
    menu.setAttribute('role', 'menu');
    menu.setAttribute('aria-label', 'Canvas selection context menu');
    const commands = [
      ['copy-styles', 'Copy styles'],
      ['paste-styles', 'Paste styles'],
      ['reset', 'Reset'],
      ['detach', 'Detach style'],
      ['promote', 'Promote style'],
      ['create-variant', 'Create variant'],
      ['wrap', 'Wrap selection'],
      ['duplicate', 'Duplicate'],
      ['delete', 'Delete'],
      ['open-source', 'Open source'],
      ['ask-ai', 'Ask AI about selection']
    ];
    commands.forEach(([command, label]) => {
      const button = document.createElement('button');
      button.type = 'button';
      button.setAttribute('role', 'menuitem');
      button.textContent = label;
      button.addEventListener('click', () => {
        // The menu closes even when reading the element at rest fails
        // (`readAtRest` throws when the read is refused or the page could
        // not be put back, having reported why): the command is then not
        // sent.
        try {
          if (command === 'copy-styles') {
            styleClipboard = firstEditableStyle(el);
            dispatchContextCommand(command, styleClipboard);
          } else if (command === 'paste-styles') {
            const copied = styleClipboard || firstEditableStyle(el);
            if (copied) {
              // What the paste replaces, read before the paste shows.
              const oldValue = ownValueAtRest(el, copied.property);
              const putBack = inlineKeeper(el, copied.property);
              el.style.setProperty(copied.property, copied.value);
              refusedCommand(dispatchContextCommand(command, { property: copied.property,
                value: copied.value, oldValue: oldValue }), el, putBack);
            }
          } else if (command === 'reset') {
            const reset = firstEditableStyle(el);
            const value = reset.property === 'color' ? 'inherit' : '0px';
            const putBack = inlineKeeper(el, reset.property);
            el.style.setProperty(reset.property, value);
            refusedCommand(dispatchContextCommand(command,
              { property: reset.property, value: value, oldValue: reset.value }), el, putBack);
          } else {
            refusedCommand(dispatchContextCommand(command), el, null);
          }
        } catch (error) {
          if (!isCaptureFault(error)) throw error;
        } finally {
          menu.remove();
        }
      });
      menu.appendChild(button);
    });
    menu.style.left = Math.min(event.clientX, window.innerWidth - 206) + 'px';
    menu.style.top = Math.min(event.clientY, window.innerHeight - 316) + 'px';
    chromeRoot().appendChild(menu);
    const first = menu.querySelector('button');
    if (first) first.focus();
  }
  function clearSelection() {
    cancelHandleDrag();
    hideBoxMessage();
    document.querySelectorAll('[data-isonim-selected="true"]').forEach((node) => {
      node.removeAttribute('data-isonim-selected');
    });
    const handles = document.getElementById('isonim-editor-selection-handles');
    const crumb = document.getElementById('isonim-editor-selection-breadcrumb');
    const gap = document.getElementById('isonim-editor-gap-overlay');
    const snap = document.getElementById('isonim-editor-snap-lines');
    const measure = document.getElementById('isonim-editor-spacing-measure');
    if (handles) handles.remove();
    if (crumb) crumb.hidden = true;
    if (gap) gap.remove();
    if (snap) snap.remove();
    if (measure) measure.remove();
    window.__isonimSelectedElement = null;
    parent.dispatchEvent(new CustomEvent('isonim-preview-selection-cleared'));
  }
  // The editor theme's value of one of its colour properties (`--isonim-*`),
  // read where the editor shows this frame. The frame's own document has
  // none of them: Light and Dark set them per `data-theme` in the editor's
  // document (`injectEditorStyles`), and the frame element inherits them
  // from the editor shell. `fallback` (the default theme's colour) is used
  // when the frame has no editor around it to ask.
  function editorThemeColor(name, fallback) {
    try {
      const frame = window.frameElement;
      const view = frame && frame.ownerDocument && frame.ownerDocument.defaultView;
      if (view) {
        const value = view.getComputedStyle(frame).getPropertyValue(name).trim();
        if (value) return value;
      }
    } catch (e) {}
    return fallback;
  }
  // The comment popover is the editor's own control, opened over the page
  // the editor shows, so it wears the editor's theme, read each time it
  // opens: the popover surface and its border, the primary and secondary
  // text, an input's ground, a quiet button on the theme's surface and the
  // accent button.
  function showCommentPopup(el) {
    const existing = document.getElementById('isonim-editor-comment-popup');
    if (existing) existing.remove();
    const rect = el.getBoundingClientRect();
    const theme = {
      surface: editorThemeColor('--isonim-bg-popup', '#282828'),
      border: editorThemeColor('--isonim-border-popup', '#3A3A3A'),
      shadow: editorThemeColor('--isonim-shadow-popover', '0 16px 40px rgba(0,0,0,.3)'),
      text: editorThemeColor('--isonim-text-primary', '#F3F3F3'),
      label: editorThemeColor('--isonim-text-secondary', '#B4B4B4'),
      input: editorThemeColor('--isonim-bg-input', '#242424'),
      quiet: editorThemeColor('--isonim-bg-hover', '#333333'),
      accent: editorThemeColor('--isonim-accent-button', '#ECC930'),
      onAccent: editorThemeColor('--isonim-accent-on-button', '#1B1B1B')
    };
    const popup = document.createElement('div');
    popup.id = 'isonim-editor-comment-popup';
    popup.style.cssText =
      'position:fixed;z-index:2147483647;left:' + Math.max(8, Math.min(rect.left, window.innerWidth - 300)) +
      'px;top:' + Math.min(window.innerHeight - 150, rect.bottom + 10) +
      'px;width:280px;padding:8px;border:1px solid ' + theme.border + ';border-radius:6px;background:' + theme.surface +
      ';box-shadow:' + theme.shadow + ';font:12px/1.4 system-ui,sans-serif;color:' + theme.text;
    const label = document.createElement('div');
    label.textContent = 'Comment on ' + stableSelector(el);
    label.style.cssText = 'font-weight:700;margin-bottom:6px;color:' + theme.label;
    const input = document.createElement('textarea');
    input.setAttribute('aria-label', 'Comment on selected element');
    input.placeholder = 'Leave a note for the AI assistant...';
    input.style.cssText = 'box-sizing:border-box;width:100%;height:68px;resize:vertical;border:1px solid ' + theme.border +
      ';border-radius:5px;background:' + theme.input + ';color:' + theme.text + ';padding:6px;outline:none';
    const actions = document.createElement('div');
    actions.style.cssText = 'display:flex;justify-content:flex-end;gap:6px;margin-top:7px';
    const dismiss = document.createElement('button');
    dismiss.type = 'button';
    dismiss.textContent = 'Dismiss';
    dismiss.style.cssText = 'border:1px solid ' + theme.border + ';border-radius:4px;background:' + theme.quiet +
      ';color:' + theme.label + ';padding:4px 7px';
    const add = document.createElement('button');
    add.type = 'button';
    add.textContent = 'Add';
    add.style.cssText = 'border:1px solid ' + theme.accent + ';border-radius:4px;background:' + theme.accent +
      ';color:' + theme.onAccent + ';padding:4px 9px;font-weight:700';
    dismiss.addEventListener('click', function () { popup.remove(); });
    add.addEventListener('click', function () {
      const text = input.value.trim();
      if (!text) return;
      const target = ancestorStack(el).reverse().map(stableSelector).join(' > ') || stableSelector(el);
      const marker = document.createElement('button');
      marker.type = 'button';
      marker.setAttribute('aria-label', 'Design review comment marker');
      marker.setAttribute('data-isonim-review-comment', 'open');
      marker.textContent = String(document.querySelectorAll('[data-isonim-review-comment]').length + 1);
      marker.style.cssText =
        'position:fixed;z-index:2147483646;left:' + Math.max(8, rect.left - 8) +
        'px;top:' + Math.max(8, rect.top - 8) +
        'px;width:20px;height:20px;border-radius:10px;border:1px solid #C29904;background:#282828;color:#ECC930;font:700 11px/18px system-ui,sans-serif;box-shadow:0 8px 22px rgba(0,0,0,.3)';
      marker.title = text;
      document.body.appendChild(marker);
      parent.dispatchEvent(new CustomEvent('isonim-preview-comment-added', {
        detail: {
          selector: stableSelector(el),
          ancestry: target,
          text: text,
          domSnapshot: el.outerHTML ? String(el.outerHTML).slice(0, 2000) : '',
          screenshotRef: 'viewport:' + window.innerWidth + 'x' + window.innerHeight + ':' + stableSelector(el)
        }
      }));
      popup.remove();
    });
    actions.appendChild(dismiss);
    actions.appendChild(add);
    popup.appendChild(label);
    popup.appendChild(input);
    popup.appendChild(actions);
    chromeRoot().appendChild(popup);
    input.focus();
  }
  document.addEventListener('click', function (event) {
    if (editorMode === 'view') return;
    if (event.target && event.target.closest && event.target.closest('#isonim-editor-comment-popup, #isonim-editor-context-menu')) return;
    event.preventDefault();
    event.stopPropagation();
    const selected = preferredElement(event);
    if (selectElement(selected) && editorMode === 'comment') showCommentPopup(selected);
  }, true);
  document.addEventListener('contextmenu', function (event) {
    if (editorMode === 'view') return;
    const selected = ancestorStack(event.target)[0];
    if (!selected) return;
    event.preventDefault();
    event.stopPropagation();
    // A selection the preview refused opens no menu: its commands act on
    // the selection.
    if (selectElement(selected)) showContextMenu(event, selected);
  }, true);
  document.addEventListener('dblclick', function (event) {
    if (editorMode === 'view') return;
    const state = drillAt(event.target);
    if (!state) return;
    const selected = state.chain[0];
    event.preventDefault();
    event.stopPropagation();
    // A double-click is the same gesture as the click that opened it, so
    // it must not move the selection: the repeat-click climb owns that,
    // and a dblclick that re-selected the leaf turned a burst of clicks
    // into a selection oscillating between the leaf and the outermost
    // element. It acts only while the climb is still on the element under
    // the pointer -- a deliberate double-click rather than two of the
    // clicks in a mash that has already walked halfway up the chain.
    if (state.index > 0) return;
    // M-EVP-8: if the resolved element (or one of its ancestors) carries
    // the `data-isonim-vector-symbol` marker, forward the dblclick to
    // the host editor so it opens the vector editor instead of entering
    // inline text editing.
    var vectorEl = selected;
    while (vectorEl && vectorEl.getAttribute &&
        !vectorEl.getAttribute('data-isonim-vector-symbol')) {
      vectorEl = vectorEl.parentElement;
    }
    if (vectorEl && vectorEl.getAttribute) {
      var symbolName = vectorEl.getAttribute('data-isonim-vector-symbol');
      if (symbolName) {
        parent.dispatchEvent(new CustomEvent('isonim-preview-vector-edit', {
          detail: { symbol: symbolName,
                    elementPath: cssPath(vectorEl) }
        }));
        return;
      }
    }
    // A selection the preview refused does not start editing its text.
    if (!selectElement(selected)) return;
    const before = String(selected.textContent || '').trim().replace(/\s+/g, ' ');
    // The markup before editing, put back if the edit is refused.
    const beforeMarkup = selected.innerHTML;
    selected.setAttribute('contenteditable', 'true');
    selected.setAttribute('data-isonim-inline-editing', 'true');
    selected.focus();
    try {
      const range = document.createRange();
      range.selectNodeContents(selected);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
    } catch (error) {}
    function commit() {
      selected.removeEventListener('blur', commit, true);
      selected.removeEventListener('keydown', keyCommit, true);
      selected.removeAttribute('contenteditable');
      selected.removeAttribute('data-isonim-inline-editing');
      const next = String(selected.textContent || '').trim().replace(/\s+/g, ' ');
      // Entering and leaving inline editing without typing is not an edit.
      // Reporting it staged a no-op source edit every time a click burst
      // passed through the double-click that opens the editor.
      if (next === before) return;
      const sent = new CustomEvent('isonim-preview-direct-manipulation', {
        detail: {
          kind: 'inline-text',
          property: 'text',
          value: next,
          oldValue: before,
          sourceKey: sourceKeyFor(selected),
          measurement: 'text=' + next.length
        }
      });
      parent.dispatchEvent(sent);
      refusedCommand(sent, selected, function () { selected.innerHTML = beforeMarkup; });
    }
    function keyCommit(keyEvent) {
      if (keyEvent.key === 'Enter') {
        keyEvent.preventDefault();
        selected.blur();
      }
      if (keyEvent.key === 'Escape') {
        selected.textContent = before;
        selected.blur();
      }
    }
    selected.addEventListener('blur', commit, true);
    selected.addEventListener('keydown', keyCommit, true);
  }, true);
  document.addEventListener('pointerdown', function (event) {
    if (editorMode === 'view' || event.button !== 0) return;
    const selected = window.__isonimSelectedElement;
    if (!selected || !selected.contains(event.target)) return;
    const parentEl = selected.parentElement;
    if (!parentEl || parentEl.children.length < 2) return;
    const startX = event.clientX;
    const startY = event.clientY;
    const source = sourceKeyFor(selected);
    let dragging = false;
    function move(moveEvent) {
      if (Math.abs(moveEvent.clientX - startX) + Math.abs(moveEvent.clientY - startY) < 10) return;
      dragging = true;
      const siblings = Array.from(parentEl.children).filter(isSelectable);
      const index = siblings.indexOf(selected);
      const toIndex = moveEvent.clientY > startY ? Math.min(siblings.length - 1, index + 1) : Math.max(0, index - 1);
      const putBack = inlineKeeper(selected, 'order');
      selected.style.order = String(toIndex);
      const sent = new CustomEvent('isonim-preview-direct-manipulation', {
        detail: {
          kind: 'reorder',
          property: 'order',
          value: String(toIndex),
          oldValue: String(index),
          fromIndex: index,
          toIndex: toIndex,
          sourceKey: source,
          measurement: 'order=' + toIndex
        }
      });
      parent.dispatchEvent(sent);
      refusedCommand(sent, selected, putBack);
      stop();
      moveEvent.preventDefault();
    }
    function stop() {
      window.removeEventListener('pointermove', move, true);
      window.removeEventListener('pointerup', stop, true);
    }
    window.addEventListener('pointermove', move, true);
    window.addEventListener('pointerup', stop, true);
  }, true);
  document.addEventListener('keydown', function (event) {
    if (editorMode === 'view') return;
    if (event.target && event.target.closest && event.target.closest('#isonim-editor-comment-popup')) return;
    const selected = window.__isonimSelectedElement;
    if (event.key === 'Escape') {
      event.preventDefault();
      clearSelection();
      return;
    }
    if (!selected || !['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight'].includes(event.key)) return;
    const rows = layerTree(selected);
    const selectedId = identityFor(selected);
    const index = rows.findIndex((row) => row.id === selectedId);
    let targetId = '';
    if (event.key === 'ArrowUp' && index > 0) targetId = rows[index - 1].id;
    if (event.key === 'ArrowDown' && index >= 0 && index + 1 < rows.length) targetId = rows[index + 1].id;
    if (event.key === 'ArrowLeft' && index >= 0) targetId = rows[index].parentId;
    if (event.key === 'ArrowRight' && index >= 0) {
      const child = rows.find((row) => row.parentId === selectedId);
      if (child) targetId = child.id;
    }
    if (!targetId) return;
    const target = document.querySelector('[data-isonim-element-id="' + CSS.escape(targetId) + '"]');
    if (target) {
      event.preventDefault();
      selectElement(target);
    }
  }, true);
  let lastHoverReported = '';
  // The pointer leaving the preview ends the hover: its marker, outline and
  // label go, and the Layers panel is told. (A 'mouseleave' on the document
  // never fires; leaving the frame is a 'mouseout' with no element to go to.)
  function pointerLeft() {
    document.querySelectorAll('[data-isonim-hovered="true"]').forEach((node) => {
      node.removeAttribute('data-isonim-hovered');
    });
    const label = document.getElementById('isonim-editor-hover-label');
    if (label) label.hidden = true;
    hintQuiet = false;
    if (lastHoverReported === '') return;
    lastHoverReported = '';
    parent.dispatchEvent(new CustomEvent('isonim-preview-element-hovered', {
      detail: { id: '' }
    }));
  }
  document.documentElement.addEventListener('mouseleave', pointerLeft);
  window.addEventListener('mouseout', function (event) {
    if (!event.relatedTarget) pointerLeft();
  });
  document.addEventListener('mousemove', function (event) {
    if (editorMode === 'view') return;
    const el = ancestorStack(event.target)[0];
    document.querySelectorAll('[data-isonim-hovered="true"]').forEach((node) => {
      if (node !== el) node.removeAttribute('data-isonim-hovered');
    });
    const label = ensureHoverLabel();
    if (!el || el === document.documentElement || el === document.body) {
      label.hidden = true;
      return;
    }
    // Moving onto a different element restarts the climb. This is the
    // only reset there is: pointer position, not elapsed time and not a
    // pixel threshold, is what decides where a click lands.
    if (el !== drill.target) { drillRestart(el); hintQuiet = false; }
    const rect = el.getBoundingClientRect();
    const style = window.getComputedStyle(el);
    el.setAttribute('data-isonim-hovered', 'true');
    // Tell the editor which element the pointer is over, so the Layers
    // panel can show it softly. Only on CHANGE: mousemove fires per pixel
    // and the panel would re-render on every one of them.
    const hoveredId = identityFor(el);
    if (hoveredId !== lastHoverReported) {
      lastHoverReported = hoveredId;
      parent.dispatchEvent(new CustomEvent('isonim-preview-element-hovered', {
        detail: { id: hoveredId }
      }));
    }
    const position = drill.index;
    const labelText = label.firstChild && label.firstChild.nodeType === 3 &&
      label.childNodes.length === 1 ? label.firstChild : null;
    const text = el.tagName.toLowerCase() + ' · ' +
      Math.round(rect.width) + ' × ' + Math.round(rect.height) +
      (position > 0
        ? ' (' + (position + 1) + '/' + drill.chain.length + ')'
        : '');
    if (labelText) { if (labelText.data !== text) labelText.data = text; }
    else label.textContent = text;
    label.style.left = Math.max(6, rect.left) + 'px';
    label.style.top = Math.max(8, rect.top - 24) + 'px';
    label.hidden = hintQuiet;
    if (window.__isonimSelectedElement) placeHandles(window.__isonimSelectedElement);
    else syncOutlines();
  }, true);
  window.addEventListener('scroll', function () {
    if (window.__isonimSelectedElement) placeHandles(window.__isonimSelectedElement);
    else syncOutlines();
  }, true);
  window.addEventListener('resize', function () {
    if (window.__isonimSelectedElement) placeHandles(window.__isonimSelectedElement);
    else syncOutlines();
  });
  bindParent('isonim-select-preview-ancestor', function (event) {
    if (editorMode === 'view') return;
    const selected = window.__isonimSelectedElement;
    const index = Number(event.detail && event.detail.index);
    if (!selected || Number.isNaN(index)) return;
    const stack = ancestorStack(selected).reverse();
    const target = stack[Math.max(0, Math.min(index, stack.length - 1))];
    if (target) selectElement(target);
  });
  bindParent('isonim-select-preview-element-id', function (event) {
    if (editorMode === 'view') return;
    const id = String(event.detail && event.detail.id || '');
    if (!id) return;
    layerTree(window.__isonimSelectedElement || document.body);
    const target = document.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]');
    if (target) selectElement(target);
  });
  // Stamp this frame's elements with their identities, then re-apply anything
  // the editor changed since the project was last built.
  //
  // The stamping is UNCONDITIONAL and must stay that way. `identityFor`
  // assigns `data-isonim-element-id` lazily, as the walk visits each node, so
  // a frame that has just loaded carries no ids at all; selection then walks
  // up from the clicked element looking for one and lands on whatever
  // ancestor a previous walk happened to stamp. Clicking the heading selects
  // `div.page-width`.
  //
  // This used to sit BELOW the "no overrides, nothing to do" early return, and
  // got away with it only because an override always existed by the time it
  // mattered. When overrides began being cleared on every hot swap -- they are
  // obsolete once the rebuilt source carries the value -- the early return
  // started firing on every frame and took the stamping with it. The
  // dependency was invisible and the symptom looked like a selection bug.
  (function () {
    try { layerTree(null); } catch (e) {}
    // Re-apply the edits this document was built too early to know about.
    //
    // After the stamping above, because a declaration is addressed by element
    // and a freshly parsed document carries no `data-isonim-element-id` until
    // the walk assigns them. Before the parser paints, because this script is
    // the last thing in `<body>` -- which is why it is here rather than in the
    // head script that defines the resolver: there, the body does not exist
    // yet.
    //
    // Short records rather than a stylesheet, and applying twice is a no-op.
    // The editor forgets them when this document is recomputed from a source
    // that carries them (`forgetPreviewDeclarations`), so none is put back
    // over a later write.
    try {
      const pending = parent.__isonimPreviewDeclarations;
      if (pending) {
        Object.keys(pending).forEach(function (key) {
          const d = pending[key];
          window.__isonimSetDeclaration(d.id, d.path, d.property, d.value, d.scope, d.condition || '', d.rule || '', d.removedFrom || '');
        });
      }
    } catch (e) {}
  })();
  // The resolver lives in the head script (see `declarationRuntime`), which
  // runs before this document is painted. This is only the channel.
  bindParent('isonim-preview-set-declaration', function (event) {
    const d = event.detail || {};
    // Whether it could be shown is handed back on the event: the editor
    // skips its post-write preview reload only for a preview that shows it.
    try {
      const shown = window.__isonimSetDeclaration(String(d.id || ''), String(d.path || ''),
                                    String(d.property || ''),
                                    String(d.value == null ? '' : d.value), String(d.scope || 'sskLocalInstance'),
                                    String(d.condition || ''), String(d.rule || ''),
                                    String(d.removedFrom || '')) === true;
      d.applied = d.applied === true || shown;
      // Where a removal was made, so the editor can record it (`applyPreviewStyle`).
      if (shown && !d.removedFrom) d.removedFrom = window.__isonimLastRemoval() || '';
    } catch (e) {}
  });

  bindParent('isonim-preview-element-visibility', function (event) {
    const id = String(event.detail && event.detail.id || '');
    if (!id) return;
    const target = document.querySelector(
      '[data-isonim-element-id="' + CSS.escape(id) + '"]');
    if (!target) return;
    // `visibility`, not `display`: the element keeps its box, so hiding it
    // answers "what does this look like without this" without reflowing
    // everything around it into a different page.
    if (event.detail && event.detail.visible) {
      target.style.removeProperty('visibility');
    } else {
      target.style.setProperty('visibility', 'hidden', 'important');
    }
  });
  bindParent('isonim-hover-preview-element-id', function (event) {
    if (editorMode === 'view') return;
    const id = String(event.detail && event.detail.id || '');
    document.querySelectorAll('[data-isonim-hovered="true"]').forEach((node) => {
      node.removeAttribute('data-isonim-hovered');
    });
    if (!id) return;
    layerTree(window.__isonimSelectedElement || document.body);
    const target = document.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]');
    if (target) target.setAttribute('data-isonim-hovered', 'true');
  });
  window.__isonimRestoreSelection = function (id) {
    const selectedId = String(id || '');
    if (!selectedId) return false;
    layerTree(window.__isonimSelectedElement || document.body);
    const target = document.querySelector('[data-isonim-element-id="' + CSS.escape(selectedId) + '"]');
    return !!target && selectElement(target);
  };
  // SGR: the preview does NOT publish the element tree.
  //
  // It used to, on a MutationObserver, and the editor's parent-side reader
  // published one too. Two producers writing one signal is a race, and the
  // race is visible: whichever fired last won, so the panel's contents
  // depended on whether the user had just switched modes or just moved the
  // mouse. The reader is now the only producer (see
  // `installSceneGraphReader` in `shell.nim`) -- it polls the same
  // `contentDocument` this script would have walked, through the same
  // `scene_graph_walk.nim` source, and it works in View mode too, where this
  // script deliberately does not exist.
  //
  // `layerTree` stays because the bridge itself needs it: arrow-key
  // navigation and the selection payload's ancestor chain are computed here,
  // in the iframe, where the selection lives.
  // A report the frame's previous document made (`reportCaptureFault`) is
  // withdrawn by the document that replaces it: a reload, of any kind, puts
  // back what that document's read could not.
  try {
    if (bridgeFrame && bridgeFrame.__isonimCaptureFaultDocument &&
        bridgeFrame.__isonimCaptureFaultDocument !== bridgeDocument) {
      delete bridgeFrame.__isonimCaptureFaultDocument;
      parent.dispatchEvent(new CustomEvent('isonim-preview-capture-fault',
        { detail: { withdrawn: true } }));
    }
  } catch (error) {}
  setTimeout(function () {
    try {
      const request = window.frameElement?.__isonimSelectionRestore;
      if (request?.valid()) window.__isonimRestoreSelection(request.id);
    } catch (error) {}
  }, 0);
})();
</script>
"""
  bridge.replace("__ISONIM_SCENE_GRAPH_WALK__", sceneGraphWalkJs)

func firstScriptPosition*(html: string): int =
  ## Where a script placed in ``html`` runs before any script of the
  ## document's own: after its leading doctype, comments and `<html>` and
  ## `<head>` start tags, before anything else (an element, text). Placed
  ## after the doctype, it leaves the document's mode as it is; placed
  ## before any other content, it is parsed into the head and runs first.
  var at = 0
  while true:
    var i = at
    while i < html.len and html[i] in Whitespace: inc i
    if i >= html.len or html[i] != '<': return at
    if html.continuesWith("<!--", i):
      let close = html.find("-->", i + 4)
      if close < 0: return at
      at = close + 3
      continue
    var j = i + 1
    var name = ""
    if j < html.len and html[j] == '!':
      name = "!"
    else:
      while j < html.len and html[j] in Letters:
        name.add html[j].toLowerAscii
        inc j
    if name != "!" and (name notin ["html", "head"] or
        (j < html.len and html[j] notin Whitespace + {'>', '/'})):
      return at
    # The tag's end: its `>` outside a quoted attribute value.
    var quote = '\0'
    while j < html.len:
      if quote != '\0':
        if html[j] == quote: quote = '\0'
      elif html[j] in {'"', '\''}:
        quote = html[j]
      elif html[j] == '>':
        break
      inc j
    if j >= html.len: return at
    at = j + 1

proc editablePreviewDocument*(documentHtml: string;
    metadata: StoryRenderMetadata; mode: EditMode): string =
  ## Injects editor-only click selection metadata into the project-owned
  ## document. The project document remains the rendered component source.
  func jsString(value: string): string =
    value
      .replace("\\", "\\\\")
      .replace("\"", "\\\"")
      .replace("\n", "\\n")
      .replace("\r", "\\r")

  func spliced(text, marker, by: string): string =
    ## ``text`` with each ``marker`` replaced by ``by``, joined with `&`:
    ## `strutils.replace` appends each piece with `push.apply` on the JS
    ## backend (see below), and the bridge after its last marker is longer
    ## than the engine's argument limit.
    var at = 0
    while true:
      let found = text.find(marker, at)
      if found < 0:
        return result & text[at .. ^1]
      result = result & text[at ..< found] & by
      at = found + marker.len

  let injected = editablePreviewBridgeTemplate
    .spliced("__ISONIM_SOURCE__", metadata.sourceFile.jsString)
    .spliced("__ISONIM_LINE__", $max(metadata.sourceLine, 1))
    .spliced("__ISONIM_MODE__", (case mode
      of emSpec: "spec"
      of emView: "view"
      of emComment: "comment"
      of emEdit: "edit"))
  # Splice by index rather than `strutils.replace`. On the JS backend a
  # Nim `string` is an array of char codes and `replace` appends each
  # piece with `result.push.apply(result, piece)`; a piece longer than
  # the engine's argument limit (~121k entries in V8) raises
  # "Maximum call stack size exceeded". Real project documents cross
  # that limit easily (the GRIP home page is ~159k chars), so entering
  # Comment/Edit mode on any sizeable page threw here and the preview
  # never got its selection bridge. `&` compiles to `Array.concat`,
  # which has no such limit.
  # Spliced by index for the same reason as the bridge below: on the JS
  # backend `strutils.replace` pushes each piece with `apply`, which blows the
  # argument limit on a document this size.
  # Injected at the END OF HEAD, and the position is the whole point.
  #
  # The bridge below goes before `</body>`. That is right for everything else
  # it does and one frame too late for this: a rebuild always lags the edit
  # that caused it, so the document arriving after a save carries the PREVIOUS
  # rule values, and a re-apply that runs after the body has been painted shows
  # the user the value they just replaced first. Measured as a visible flash
  # 8655ms into a three-edit sequence, which is the rebuild landing, not the
  # edit.
  #
  # Running here, the rules exist (the stylesheet is above) and nothing has
  # rendered yet, so the document is correct the first time it is painted.
  #
  # It also owns the resolver, and the bridge calls back into it, so there is
  # one implementation of "which rule does the cascade use for this property"
  # rather than two that can disagree.
  const declarationRuntime = """
<script>
(function () {
  // As the first script's `isInterface`: an object's interface, whatever
  // realm made its wrapper (`instanceof` misses one the editor's frame made).
  function isInterface(object, name) {
    try { return Object.prototype.toString.call(object) === '[object ' + name + ']'; } catch (e) { return false; }
  }
  var SHORTHANDS = {
    'font-size': ['font'], 'font-family': ['font'], 'font-weight': ['font'],
    'font-style': ['font'], 'line-height': ['font'],
    'margin-top': ['margin'], 'margin-right': ['margin'],
    'margin-bottom': ['margin'], 'margin-left': ['margin'],
    'padding-top': ['padding'], 'padding-right': ['padding'],
    'padding-bottom': ['padding'], 'padding-left': ['padding'],
    'background-color': ['background'], 'background-image': ['background'],
    'border-width': ['border'], 'border-style': ['border'],
    'border-color': ['border'],
    'flex-grow': ['flex'], 'flex-shrink': ['flex'], 'flex-basis': ['flex'],
    'row-gap': ['gap'], 'column-gap': ['gap'],
    'overflow-x': ['overflow'], 'overflow-y': ['overflow']
  };

  // Each shorthand's longhands (the inverse of SHORTHANDS, and the corners).
  var LONGHANDS = {
    'border-radius': ['border-top-left-radius', 'border-top-right-radius',
      'border-bottom-right-radius', 'border-bottom-left-radius']
  };
  Object.keys(SHORTHANDS).forEach(function (longhand) {
    SHORTHANDS[longhand].forEach(function (shorthand) {
      (LONGHANDS[shorthand] = LONGHANDS[shorthand] || []).push(longhand);
    });
  });

  // Which declaration block the cascade uses for this element and property.
  //
  // Resolved from the browser's own view rather than supplied by the editor:
  // it already knows which rules match and which media conditions hold at this
  // width, and asking it needs no project knowledge.
  //
  // The matching rules that declare the property -- through a shorthand that
  // sets it too, since a longhand written anywhere earlier would be reset by
  // it -- are ordered the way the cascade orders them
  // (https://www.w3.org/TR/css-cascade-5/#cascade-sort): importance, then
  // cascade layer (later layers win for normal declarations, earlier ones for
  // `!important`, and declarations outside every layer count as the last
  // layer), then selector specificity, then order of appearance. Only rules
  // whose conditions hold take part: `@media` and `@supports` are asked, and a
  // sheet's own `media` is too.
  //
  // A sheet whose rules cannot be read (cross-origin, such as a web font's
  // stylesheet linked without `crossorigin`) may declare the property too:
  // the answer is then the best rule among the readable ones, marked
  // `unread`, and the caller checks what the element renders
  // (`__isonimSetDeclaration`).
  //
  // What the cascade does here that this cannot see makes the answer unsound,
  // and an unsound answer is never used to pick a rule (`sound: false`):
  //
  //   * a declaring rule under a condition this cannot evaluate (`@container`,
  //     `@scope`'s proximity, an unknown at-rule) or nested in another style
  //     rule (its selector is relative to its parent's);
  //   * a selector whose specificity cannot be computed here, or that the
  //     browser cannot evaluate against the element (`matches` throws);
  //   * an element in a shadow tree, a shadow host or a slotted element: rules
  //     in another tree (`:host`, `::slotted`) can decide it;
  //   * the element's inline style deciding the property, for an edit of a
  //     shared rule: no rule decides it, so no rule is the edit's home.
  //
  // Rules that hold no declarations of an element's own style (`@font-face`,
  // `@keyframes`, `@page`, `@property`, `@counter-style`, ...) are skipped.
  //
  // Returns `{ rule, sound, inline, unread }`: the deciding rule (or, when no
  // rule declares the property, the matching rule the cascade ranks highest
  // -- any home for a declaration nothing makes wins), whether that answer is
  // sound, whether the inline style decides the property, and whether a
  // sheet could not be read.
  function isEditorSheet(sheet) {
    var owner = null;
    try { owner = sheet.ownerNode; } catch (e) {}
    // The bridge injects its own stylesheets (`#isonim-editor-selection-style`
    // and the rest), which style the editor's chrome. A stylesheet the editor
    // injected is never a home for a project edit.
    if (owner && owner.id && owner.id.indexOf('isonim-editor') === 0) return true;
    // A sheet the bridge adopts for itself (the capture's hold on the page's
    // transitions, `holdAtRest`) has no owner node.
    var owned = window.__isonimEditorSheets;
    return !!(owned && typeof owned.has === 'function' && owned.has(sheet));
  }
  function declaresIn(style, property) {
    // Null when ``style`` does not declare ``property``, else its priority.
    var names = [property].concat(SHORTHANDS[property] || []);
    var declared = false, important = false;
    for (var r = 0; r < names.length; r++) {
      var name = names[r];
      if (style.getPropertyValue(name) !== '' ||
          Array.prototype.indexOf.call(style, name) >= 0) {
        declared = true;
        if (style.getPropertyPriority(name) === 'important') important = true;
      }
    }
    // A `var()` shorthand that a later side partly overrides is not listed,
    // and cannot be serialised: the block lists only its longhands, pending
    // substitution (an empty value). Such a longhand is the shorthand's own
    // declaration in this rule.
    var parts = LONGHANDS[property] || [];
    for (var q = 0; q < parts.length; q++) {
      if (Array.prototype.indexOf.call(style, parts[q]) >= 0 &&
          style.getPropertyValue(parts[q]) === '') {
        declared = true;
        if (style.getPropertyPriority(parts[q]) === 'important') important = true;
      }
    }
    return declared ? { important: important } : null;
  }
  // Selector specificity, as [a, b, c], or null when it cannot be computed
  // here (https://www.w3.org/TR/selectors-4/#specificity-rules).
  function splitSelectorList(text) {
    var parts = [], depth = 0, start = 0;
    for (var i = 0; i < text.length; i++) {
      var ch = text[i];
      if (ch === '\\') { i++; continue; }
      if (ch === '"' || ch === "'") {
        for (i++; i < text.length && text[i] !== ch; i++) if (text[i] === '\\') i++;
        continue;
      }
      if (ch === '(' || ch === '[') depth++;
      else if (ch === ')' || ch === ']') depth--;
      else if (ch === ',' && depth === 0) { parts.push(text.slice(start, i)); start = i + 1; }
    }
    parts.push(text.slice(start));
    return parts.map(function (part) { return part.trim(); })
      .filter(function (part) { return part.length > 0; });
  }
  function laterSpecificity(x, y) {
    // True when ``x`` is greater than ``y``.
    for (var i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] > y[i];
    return false;
  }
  function listSpecificity(text) {
    // The most specific selector of a list (`:is()`, `:not()`, `:has()`).
    var best = [0, 0, 0];
    var parts = splitSelectorList(text);
    for (var i = 0; i < parts.length; i++) {
      var one = selectorSpecificity(parts[i]);
      if (!one) return null;
      if (laterSpecificity(one, best)) best = one;
    }
    return best;
  }
  function selectorSpecificity(s) {
    var a = 0, b = 0, c = 0, i = 0;
    // A CSS escape (https://www.w3.org/TR/css-syntax-3/#consume-escaped-code-point)
    // starting at the backslash ``s[at]``: up to six hex digits and one
    // whitespace after them, or any one other code point. Chromium writes a
    // class that starts with a digit this way (`2xl` is `.\32 xl`), so the
    // whitespace is part of the name, not a descendant combinator.
    function escapeEnd(at) {
      at++;
      if (at < s.length && /[0-9A-Fa-f]/.test(s[at])) {
        for (var digits = 0; digits < 6 && at < s.length && /[0-9A-Fa-f]/.test(s[at]); digits++) at++;
        if (at < s.length && /[ \t\n\r\f]/.test(s[at])) at++;
        return at;
      }
      return at + 1;
    }
    function identEnd(at) {
      while (at < s.length) {
        var ch = s[at];
        if (ch === '\\') { at = escapeEnd(at); continue; }
        if (/[A-Za-z0-9_\-]/.test(ch) || ch.charCodeAt(0) > 127) { at++; continue; }
        break;
      }
      return at;
    }
    function argumentsAt(at) {
      // ``s[at]`` is `(`: the text up to the matching `)`, and the index after.
      var depth = 0;
      for (var j = at; j < s.length; j++) {
        var ch = s[j];
        if (ch === '\\') { j++; continue; }
        if (ch === '"' || ch === "'") {
          for (j++; j < s.length && s[j] !== ch; j++) if (s[j] === '\\') j++;
          continue;
        }
        if (ch === '(') depth++;
        else if (ch === ')' && --depth === 0) return [s.slice(at + 1, j), j + 1];
      }
      return null;
    }
    while (i < s.length) {
      var ch = s[i];
      if (/\s/.test(ch) || ch === '>' || ch === '+' || ch === '~' || ch === '*') { i++; continue; }
      if (ch === '|') { i++; continue; }
      if (ch === '#') { a++; i = identEnd(i + 1); continue; }
      if (ch === '.') { b++; i = identEnd(i + 1); continue; }
      if (ch === '[') {
        b++;
        for (i++; i < s.length && s[i] !== ']'; i++) {
          if (s[i] === '\\') { i++; continue; }
          if (s[i] === '"' || s[i] === "'") {
            var quote = s[i];
            for (i++; i < s.length && s[i] !== quote; i++) if (s[i] === '\\') i++;
          }
        }
        i++;
        continue;
      }
      if (ch === ':') {
        var element = s[i + 1] === ':';
        var nameStart = i + (element ? 2 : 1);
        var nameEnd = identEnd(nameStart);
        var name = s.slice(nameStart, nameEnd).toLowerCase();
        i = nameEnd;
        var inner = null;
        if (s[i] === '(') {
          var found = argumentsAt(i);
          if (!found) return null;
          inner = found[0];
          i = found[1];
        }
        if (element) {
          // A pseudo-element never matches an element; one taking a
          // selector reaches into another tree.
          if (name === 'slotted' || name === 'part') return null;
          c++;
          continue;
        }
        if (name === 'host' || name === 'host-context') return null;
        if (inner === null) {
          if (name === 'before' || name === 'after' || name === 'first-line' ||
              name === 'first-letter') c++;
          else b++;
          continue;
        }
        if (name === 'is' || name === 'not' || name === 'has' || name === 'matches') {
          var most = listSpecificity(inner);
          if (!most) return null;
          a += most[0]; b += most[1]; c += most[2];
        } else if (name === 'where') {
          // Zero, whatever it holds.
        } else if (name === 'nth-child' || name === 'nth-last-child') {
          b++;
          var of = /\sof\s/i.exec(inner);
          if (of) {
            var nth = listSpecificity(inner.slice(of.index + of[0].length));
            if (!nth) return null;
            a += nth[0]; b += nth[1]; c += nth[2];
          }
        } else if (name === 'lang' || name === 'dir' || name === 'nth-of-type' ||
                   name === 'nth-last-of-type' || name === 'state') {
          b++;
        } else {
          return null;
        }
        continue;
      }
      if (ch === '&') return null;
      if (/[A-Za-z_\-]/.test(ch) || ch.charCodeAt(0) > 127 || ch === '\\') {
        var end = identEnd(i);
        // `ns|type`: the namespace prefix is not a type selector.
        if (s[end] === '|' && s[end + 1] !== '=') { i = end + 1; continue; }
        c++;
        i = end;
        continue;
      }
      return null;
    }
    return [a, b, c];
  }
  function compareLayers(x, y) {
    // A cascade layer's position as ordinals from the outermost layer down,
    // with `Infinity` for the declarations directly in it (they come after
    // its sublayers). Positive when ``x`` comes later.
    for (var i = 0; i < Math.min(x.length, y.length); i++) {
      if (x[i] !== y[i]) return x[i] > y[i] ? 1 : -1;
    }
    return x.length - y.length;
  }
  function cascadeWins(x, y) {
    // True when candidate ``x`` beats candidate ``y`` for one property.
    if (x.important !== y.important) return x.important;
    var layers = compareLayers(x.layer, y.layer);
    if (layers !== 0) return x.important ? layers < 0 : layers > 0;
    if (laterSpecificity(x.specificity, y.specificity)) return true;
    if (laterSpecificity(y.specificity, x.specificity)) return false;
    return x.order > y.order;
  }
  var NOT_ELEMENT_STYLE = {
    CSSFontFaceRule: true, CSSKeyframesRule: true, CSSKeyframeRule: true,
    CSSPageRule: true, CSSMarginRule: true, CSSPropertyRule: true,
    CSSCounterStyleRule: true, CSSFontFeatureValuesRule: true,
    CSSFontPaletteValuesRule: true, CSSNamespaceRule: true,
    CSSViewTransitionRule: true
  };
  // One walk over the element's style sheets, independent of the property:
  // the matching rules the cascade can rank (`candidates`, each with its
  // layer, specificity and order), the declaration blocks it cannot judge
  // (`unjudged`: a rule under a condition this cannot evaluate, nested in a
  // style rule, whose selector cannot be matched or ranked here, or with no
  // selector; `unjudgedRules` those of them that are style rules which may
  // style the element), and whether the element sits in or hosts a shadow
  // tree (`foreign`) or a sheet could not be read (`unread`); `sheets` lists
  // the page's own style sheets in the order walked. `resolveFrom` answers
  // one property from it, so the capture can ask every property it reports
  // with one walk (`__isonimCascadeAnswers`).
  //
  // For the longhand resolver (`decideFrom`) the blocks nested in a style
  // rule (CSS Nesting 1) are told apart further. A rule nested in another
  // is matched by its selector read against its parent's (`nestedSelector`:
  // `&` matches what the parent's selector list matches), and a block of
  // declarations nested in a group rule (`.card { @media (…) { … } }`)
  // matches what its parent rule matches, under the group's condition. A
  // nested block that cannot style the element -- its selector read so does
  // not match it, its parent's does not, or its condition does not hold --
  // decides nothing for it and is left out. Of those that may style it,
  // `nested` lists the blocks whose rank this does not take
  // (`decideFrom`: one that sets the property and could win leaves it
  // undecided), except the declarations a matching rule holds after a
  // nested rule, which are still that rule's own (`trailing`, read with
  // its declarations: `ownEntries`). `unjudgedTop` is `unjudged` without
  // the nested blocks told apart so: a block that cannot be judged at all.
  // Cascade layer names and positions, as one tree's style sheets declare
  // them (each shadow tree has its own: `shadowCascade`).
  function layerRegistry() {
    var ordinals = {}, counts = {}, anonymous = 0;
    return {
      // Registers a (possibly dotted) layer name, first appearance first,
      // and returns its full name.
      name: function (parent, name) {
        var full = parent;
        var parts = name === '' ? ['\u0000anonymous' + (anonymous++)] : name.split('.');
        for (var i = 0; i < parts.length; i++) {
          var next = full ? full + '.' + parts[i].trim() : parts[i].trim();
          if (!(next in ordinals)) {
            ordinals[next] = counts[full] || 0;
            counts[full] = ordinals[next] + 1;
          }
          full = next;
        }
        return full;
      },
      position: function (full) {
        var position = [];
        if (full) {
          var parts = full.split('.'), name = '';
          for (var i = 0; i < parts.length; i++) {
            name = name ? name + '.' + parts[i] : parts[i];
            position.push(ordinals[name]);
          }
        }
        position.push(Infinity);
        return position;
      }
    };
  }
  // A nested rule's selector read against its parent's (CSS Nesting 1 §3:
  // `&` matches the elements the parent's selector list matches, as
  // `:is()` does; a selector with no `&` is relative to it, a descendant),
  // or null when the parent's cannot be read. Chromium writes the `&` a
  // relative selector leaves implicit (`.x` as `& .x`).
  function nestedSelector(text, parent) {
    if (!text || parent === null || parent === undefined) return null;
    var whole = ':is(' + parent + ')';
    return splitSelectorList(text).map(function (part) {
      var out = '', found = false;
      for (var i = 0; i < part.length; i++) {
        var ch = part[i];
        if (ch === '\\') { out += part.slice(i, i + 2); i++; continue; }
        if (ch === '"' || ch === "'") {
          var j = i + 1;
          for (; j < part.length && part[j] !== ch; j++) if (part[j] === '\\') j++;
          out += part.slice(i, j + 1);
          i = j;
          continue;
        }
        if (ch === '&') { out += whole; found = true; continue; }
        out += ch;
      }
      return found ? out : whole + ' ' + out;
    }).join(', ');
  }
  function cascadeCandidates(el) {
    var walk = { candidates: [], unjudged: [], unjudgedRules: [], foreign: false,
      unread: false, sheets: [], unjudgedTop: [], nested: [] };
    if (el.getRootNode() !== document || el.shadowRoot || el.assignedSlot ||
        closedRootOf(el) || slotOf(el)) {
      walk.foreign = true;
    }
    var layers = layerRegistry(), order = 0;
    function layerName(parent, name) { return layers.name(parent, name); }
    function layerPosition(full) { return layers.position(full); }
    function holds(test) {
      try { return test(); } catch (e) { return null; }
    }
    // ``outer``: the style rule the rules visited are nested in, as
    // `{ rule, selector, reach, candidate, unjudged }` -- its selector read
    // against its own parents' (null where it cannot be), whether it may
    // style the element (`true`, `'maybe'` under a condition this cannot
    // evaluate or where its selector cannot be matched, `false`), its
    // candidate where it is a matching top-level rule, and `unjudged` for a
    // top-level rule this cannot judge, whose nested blocks are not judged
    // either; null at the top level.
    function nestedRule(rule, layer, unknown, outer) {
      walk.unjudged.push(rule.style);
      var context = { rule: rule, selector: null, reach: 'maybe', candidate: null,
        unjudged: outer.unjudged };
      if (outer.unjudged) {
        walk.unjudgedTop.push(rule.style);
      } else {
        context.selector = nestedSelector(rule.selectorText, outer.selector);
        var matches = context.selector === null ? null :
          holds(function () { return el.matches(context.selector); });
        if (matches === null) context.selector = null;
        context.reach = matches === false ? false : matches && !unknown ? true : 'maybe';
        if (context.reach) walk.nested.push({ style: rule.style, rule: rule });
      }
      if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules, layer, unknown, context);
    }
    function visit(rules, layer, unknown, outer) {
      for (var i = 0; i < rules.length; i++) {
        var rule = rules[i];
        var kind = rule.constructor && rule.constructor.name;
        if (rule.type === CSSRule.STYLE_RULE && outer) {
          nestedRule(rule, layer, unknown, outer);
          continue;
        }
        if (rule.type === CSSRule.STYLE_RULE) {
          var judged = !unknown && rule.selectorText;
          var context = { rule: rule, selector: rule.selectorText || null, reach: false,
            candidate: null, unjudged: false };
          var matching = [];
          if (judged) {
            var parts = splitSelectorList(rule.selectorText);
            for (var p = 0; p < parts.length; p++) {
              var matches = holds(function () { return el.matches(parts[p]); });
              if (matches === null) { judged = false; break; }
              if (matches) matching.push(parts[p]);
            }
          }
          if (!judged) {
            walk.unjudged.push(rule.style);
            walk.unjudgedTop.push(rule.style);
            context.unjudged = true;
            // Kept by name where it may style the element (`decideFrom`'s
            // `unsure`): its selector matches it, or that cannot be told.
            if (rule.selectorText && holds(function () { return el.matches(rule.selectorText); }) !== false) {
              walk.unjudgedRules.push(rule);
            }
          } else if (matching.length) {
            var specificity = null;
            for (var m = 0; m < matching.length; m++) {
              var one = selectorSpecificity(matching[m]);
              if (!one) { specificity = null; break; }
              if (!specificity || laterSpecificity(one, specificity)) specificity = one;
            }
            if (!specificity) {
              walk.unjudged.push(rule.style);
              walk.unjudgedTop.push(rule.style);
              walk.unjudgedRules.push(rule);
              context.unjudged = true;
            } else {
              context.candidate = { rule: rule, layer: layerPosition(layer),
                specificity: specificity, order: order++, context: 0, trailing: [] };
              context.reach = true;
              walk.candidates.push(context.candidate);
            }
          }
          // Rules nested in this one: their selectors are relative to it.
          if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules, layer, unknown, context);
          continue;
        }
        if (rule.type === CSSRule.MEDIA_RULE) {
          var media = holds(function () { return matchMedia(rule.conditionText || rule.media.mediaText).matches; });
          if (media === false) continue;
          visit(rule.cssRules, layer, unknown || media === null, outer);
          continue;
        }
        if (rule.type === CSSRule.SUPPORTS_RULE) {
          var supported = holds(function () { return CSS.supports(rule.conditionText); });
          if (supported === false) continue;
          visit(rule.cssRules, layer, unknown || supported === null, outer);
          continue;
        }
        if (kind === 'CSSLayerStatementRule') {
          var names = rule.nameList || [];
          for (var n = 0; n < names.length; n++) layerName(layer, names[n]);
          continue;
        }
        if (kind === 'CSSLayerBlockRule') {
          visit(rule.cssRules, layerName(layer, rule.name || ''), unknown, outer);
          continue;
        }
        if (rule.type === CSSRule.IMPORT_RULE) {
          var imported = null;
          try { imported = rule.styleSheet && rule.styleSheet.cssRules; } catch (e) {}
          if (!imported) { walk.unread = true; continue; }
          var importMedia = holds(function () {
            return !rule.media.mediaText || matchMedia(rule.media.mediaText).matches;
          });
          if (importMedia === false) continue;
          var importSupports = holds(function () {
            return !rule.supportsText || CSS.supports('(' + rule.supportsText + ')') ||
              CSS.supports(rule.supportsText);
          });
          if (importSupports === false) continue;
          var importLayer = rule.layerName === null || rule.layerName === undefined
            ? layer : layerName(layer, rule.layerName);
          visit(imported, importLayer, unknown || importMedia === null || importSupports === null);
          continue;
        }
        // `@starting-style` applies only before an element's first style, and
        // these hold no declarations an element's own style takes (a font
        // face's `font-weight`, a keyframe's `padding`, a page's margins).
        if (kind === 'CSSStartingStyleRule' || NOT_ELEMENT_STYLE[kind]) continue;
        // `@container`, `@scope` (proximity), and any grouping rule not known
        // here: whether its rules apply cannot be told. In `@scope`, `&`
        // stands for the scope's root, not for the rule around it.
        if (rule.cssRules) {
          visit(rule.cssRules, layer, true, outer && kind === 'CSSScopeRule' ?
            { rule: outer.rule, selector: null, reach: 'maybe', candidate: null,
              unjudged: outer.unjudged } : outer);
          continue;
        }
        // A declaration block with no selector of its own (`CSSNestedDeclarations`):
        // it matches what the style rule it is nested in matches. Directly
        // in a matching top-level rule, after a nested rule, it is that
        // rule's own (`trailing`); in a group rule nested in one, it is a
        // nested block.
        if (rule.style) {
          walk.unjudged.push(rule.style);
          if (!outer || outer.unjudged) walk.unjudgedTop.push(rule.style);
          else if (outer.candidate && rule.parentRule === outer.rule) outer.candidate.trailing.push(rule.style);
          else if (outer.reach) walk.nested.push({ style: rule.style, rule: rule });
        }
      }
    }
    var sheets = [].slice.call(document.styleSheets).concat(document.adoptedStyleSheets || []);
    for (var s = 0; s < sheets.length; s++) {
      var sheet = sheets[s];
      if (sheet.disabled || isEditorSheet(sheet)) continue;
      walk.sheets.push(sheet);
      var applies = holds(function () {
        return !sheet.media || !sheet.media.mediaText || matchMedia(sheet.media.mediaText).matches;
      });
      if (applies === false) continue;
      var rules = null;
      try { rules = sheet.cssRules; } catch (e) { walk.unread = true; continue; }
      visit(rules, '', applies === null, null);
    }
    return walk;
  }
  // ``property`` answered from one walk (`cascadeCandidates`); `best` is the
  // deciding candidate (null when no rule declares the property).
  function resolveFrom(walk, el, property, shared) {
    var result = { rule: null, sound: !walk.foreign, inline: false, unread: walk.unread, best: null };
    for (var u = 0; u < walk.unjudged.length; u++) {
      if (walk.unjudged[u] && declaresIn(walk.unjudged[u], property)) { result.sound = false; break; }
    }
    var best = null, home = null;
    for (var c = 0; c < walk.candidates.length; c++) {
      var found = walk.candidates[c];
      var declared = declaresIn(found.rule.style, property);
      var candidate = { rule: found.rule, important: !!(declared && declared.important),
        layer: found.layer, specificity: found.specificity, order: found.order };
      if (declared && (!best || cascadeWins(candidate, best))) best = candidate;
      var normal = { rule: found.rule, important: false, layer: found.layer,
        specificity: found.specificity, order: found.order };
      if (!home || cascadeWins(normal, home)) home = normal;
    }
    var inline = declaresIn(el.style, property);
    if (inline && (inline.important || !best || !best.important)) {
      result.inline = true;
      if (shared) result.sound = false;
    }
    result.best = best;
    result.rule = best ? best.rule : home ? home.rule : null;
    return result;
  }
  // The preview's own edits (`setDeclaration`) place a declaration where
  // `resolveFrom` says; where the longhand resolver (`decideFrom`) finds a
  // flow-relative declaration, `all` or an animation deciding one of its
  // longhands, or cannot tell, that place is not one this ranks, so the
  // answer is unsound and the preview is left to the write's reload.
  function resolveRule(el, property, shared) {
    var walk = cascadeCandidates(el);
    var result = resolveFrom(walk, el, property, shared);
    if (result.sound) {
      try {
        walk.flow = elementFlow(el);
        var answer = decideFrom(walk, el, property);
        if (answer && (answer.undecided || answer.reached || answer.reverted ||
            answer.deciders.some(function (name) { return name.indexOf('@animation') === 0; }))) {
          result.sound = false;
        }
      } catch (e) { result.sound = false; }
    }
    return result;
  }
  // The at-rule conditions a rule applies under (`@media`, `@supports`,
  // `@container`, `@scope`, and any other grouping rule), outermost first,
  // as `ruleIdentity` writes them; a layer is not a condition. "" for a rule
  // that applies wherever its selector matches.
  function ruleConditions(rule) {
    var parts = [];
    for (var parent = rule.parentRule; parent; parent = parent.parentRule) {
      var kind = parent.constructor && parent.constructor.name;
      if (kind === 'CSSLayerBlockRule') continue;
      if (kind === 'CSSMediaRule') parts.unshift('@media ' + parent.conditionText);
      else if (kind === 'CSSSupportsRule') parts.unshift('@supports ' + parent.conditionText);
      else return '\u0000';
    }
    return parts.join(' ').replace(/\s+/g, ' ').trim();
  }
  // Whether a selector depends on a state of the page, so that it matches
  // only while that state holds. Inverted on purpose: only the pseudo-classes
  // known to depend on nothing but the document's structure and attributes
  // (STATIC_PSEUDO) leave a selector static; any other pseudo-class --
  // `:hover`, `:focus-within`, `:checked`, a vendor or future one such as
  // `:interest-source` or `:-webkit-drag` -- makes it stateful, wherever it
  // occurs (on the element, an ancestor, a sibling, inside `:is()`,
  // `:not()`, `:has()` or `:nth-child(... of S)`), so an unknown one never
  // grounds a refusal. The selector is read by CSS Syntax rules: an escape is
  // part of a name (`.hover\:p-4` is a class, not a state: such a rule can
  // ground a refusal), and a string or an attribute value is not a selector.
  // `:empty` is treated as stateful: inline text editing changes it.
  var STATIC_PSEUDO = {
    'is': 1, 'where': 1, 'not': 1, 'has': 1, 'matches': 1, '-webkit-any': 1,
    'first-child': 1, 'last-child': 1, 'only-child': 1, 'first-of-type': 1,
    'last-of-type': 1, 'only-of-type': 1, 'nth-child': 1, 'nth-last-child': 1,
    'nth-of-type': 1, 'nth-last-of-type': 1, 'root': 1, 'scope': 1,
    'lang': 1, 'dir': 1, 'defined': 1
  };
  // The non-static pseudo-class names ``text`` uses, lowercased, in order.
  function selectorStates(text) {
    text = String(text || '');
    var i = 0, states = [];
    function escapeEnd(at) {
      at++;
      if (at < text.length && /[0-9A-Fa-f]/.test(text[at])) {
        for (var digits = 0; digits < 6 && at < text.length && /[0-9A-Fa-f]/.test(text[at]); digits++) at++;
        if (at < text.length && /[ \t\n\r\f]/.test(text[at])) at++;
        return at;
      }
      return at + 1;
    }
    while (i < text.length) {
      var ch = text[i];
      if (ch === '\\') { i = escapeEnd(i); continue; }
      if (ch === '"' || ch === "'") {
        for (i++; i < text.length && text[i] !== ch; i++) if (text[i] === '\\') i++;
        i++;
        continue;
      }
      if (ch === '[') {
        // An attribute selector: its value is text, not a selector.
        for (i++; i < text.length && text[i] !== ']'; i++) {
          if (text[i] === '\\') { i++; continue; }
          if (text[i] === '"' || text[i] === "'") {
            var quote = text[i];
            for (i++; i < text.length && text[i] !== quote; i++) if (text[i] === '\\') i++;
          }
        }
        i++;
        continue;
      }
      if (ch === ':') {
        if (text[i + 1] === ':') {
          // A pseudo-element (`::before`): skip its name; its arguments, if
          // any (`::part()`, `::slotted()`), are read as selectors below.
          i += 2;
          while (i < text.length && /[A-Za-z0-9_\-]/.test(text[i])) i++;
          continue;
        }
        var start = i + 1, end = start;
        while (end < text.length && /[A-Za-z0-9_\-]/.test(text[end])) end++;
        var name = text.slice(start, end).toLowerCase();
        if (!STATIC_PSEUDO[name]) states.push(name);
        i = end;
        continue;
      }
      i++;
    }
    return states;
  }
  function selectorDependsOnState(text) {
    return selectorStates(text).length > 0;
  }
  window.__isonimSelectorDependsOnState = selectorDependsOnState;
  // The user-state pseudo-classes the preview bridge's capture holds at rest
  // (`holdAtRest`: a rule naming one is matched with each made a class no
  // element has, so `:hover` never holds and `:not(:hover)` always does).
  var HELD_AT_REST_PSEUDO = { 'hover': 1, 'active': 1, 'focus': 1, 'focus-visible': 1,
    'focus-within': 1, 'target': 1, 'target-within': 1, '-webkit-drag': 1 };
  // Whether ``rule`` is matched at rest: its selector depends on no state of
  // the page, or only on the user states the capture holds at rest and the
  // capture holds this rule (`window.__isonimRestingSelectorMap`), so whether
  // it matches is the answer at rest, not while the pointer, a press, focus
  // or the fragment is on the element.
  function matchedAtRest(rule) {
    var written = authoredSelector(rule);
    var states = selectorStates(written);
    if (!states.length) return true;
    var held = window.__isonimRestingSelectorMap;
    if (!held || typeof held.get !== 'function' || typeof held.get(rule) !== 'string') return false;
    for (var i = 0; i < states.length; i++) if (!HELD_AT_REST_PSEUDO[states[i]]) return false;
    return true;
  }

  // ---------------------------------------------------------------------
  // Which declaration decides a property for an element at rest, longhand by
  // longhand (`__isonimCascadeAnswers`).
  //
  // A declaration block lists its declarations as longhands (a shorthand as
  // the longhands it sets, `padding-block` as `padding-block-start` and
  // `padding-block-end`), except `all`, which it lists as itself; each at
  // its position, so of two that set the same physical longhand the later
  // one wins within the block unless the earlier is `!important`
  // (CSS Cascade 4 §6.4, measured in Chromium: `padding-top: 1px;
  // padding-block: 3px` renders 3px, the other order 1px, and `padding-top`
  // after `all: initial` wins over it). A logical declaration sets the
  // physical longhand its writing mode and direction map it to (CSS Logical
  // Properties 1 §4), and `all` every longhand but `direction`,
  // `unicode-bidi` and custom properties (CSS Cascade 4 §3.2).
  // ---------------------------------------------------------------------

  // The physical side of each flow-relative one for an element's computed
  // `writing-mode` and `direction` (CSS Writing Modes 4 §6; CSS Logical
  // Properties 1 §4): block-start, block-end, inline-start, inline-end for
  // `ltr`; `rtl` swaps the inline ones. Measured in Chromium for every
  // combination below, and checked by tests/test_editor_shorthand_order_gui.mjs.
  var FLOW_SIDES = {
    'horizontal-tb': ['top', 'bottom', 'left', 'right'],
    'vertical-rl': ['right', 'left', 'top', 'bottom'],
    'vertical-lr': ['left', 'right', 'top', 'bottom'],
    'sideways-rl': ['right', 'left', 'top', 'bottom'],
    'sideways-lr': ['left', 'right', 'bottom', 'top']
  };
  function flowFor(mode, direction) {
    var sides = FLOW_SIDES[mode];
    if (!sides || (direction !== 'ltr' && direction !== 'rtl')) return null;
    var rtl = direction === 'rtl';
    return { bs: sides[0], be: sides[1], is: rtl ? sides[3] : sides[2],
      ie: rtl ? sides[2] : sides[3], horizontal: mode === 'horizontal-tb' };
  }
  // ``el``'s flow, or null when this does not map its logical properties: a
  // writing mode not listed above, or a vertical one with
  // `text-orientation: upright` and `direction: rtl`, where CSS Writing
  // Modes 4 §5.1 makes the used direction `ltr` and Chromium does not, so
  // which side is meant depends on the browser.
  function elementFlow(el) {
    var computed = null;
    try { computed = getComputedStyle(el); } catch (e) { return null; }
    if (computed.writingMode !== 'horizontal-tb' && computed.direction === 'rtl' &&
        computed.textOrientation === 'upright') return null;
    return flowFor(computed.writingMode, computed.direction);
  }
  var LOGICAL_NAME = /(^|-)(block|inline)(-|$)|-(start|end)-(start|end)-radius$/;
  // The physical longhand that ``name`` (a longhand as a block lists it)
  // sets for an element of ``flow``: ``name`` itself when it is not
  // flow-relative, null when it is and ``flow`` is null or the name is not
  // one this maps.
  function physicalName(name, flow) {
    if (name.indexOf('--') === 0 || !LOGICAL_NAME.test(name)) return name;
    if (!flow) return null;
    var m = /^(.+)-(block|inline)-(start|end)(-[a-z]+)?$/.exec(name);
    if (m) {
      var side = flow[m[2].charAt(0) + (m[3] === 'start' ? 's' : 'e')];
      if (m[1] === 'inset') return m[4] ? null : side;
      return m[1] + '-' + side + (m[4] || '');
    }
    m = /^border-(start|end)-(start|end)-radius$/.exec(name);
    if (m) {
      var block = flow[m[1] === 'start' ? 'bs' : 'be'];
      var inline = flow[m[2] === 'start' ? 'is' : 'ie'];
      var vertical = block === 'top' || block === 'bottom' ? block : inline;
      var horizontal = block === 'left' || block === 'right' ? block : inline;
      return 'border-' + vertical + '-' + horizontal + '-radius';
    }
    m = /^(min-|max-|contain-intrinsic-)?(inline|block)-size$/.exec(name);
    if (m) return (m[1] || '') + ((m[2] === 'inline') === flow.horizontal ? 'width' : 'height');
    m = /^(overscroll-behavior|overflow)-(inline|block)$/.exec(name);
    if (m) return m[1] + '-' + ((m[2] === 'inline') === flow.horizontal ? 'x' : 'y');
    return null;
  }
  // Whether a flow-relative ``name`` this cannot map for the element could
  // set the physical ``longhand``: under any flow above, or, for a name not
  // mapped under any, when the two share their first word (`scroll`,
  // `border`) or are both sides or both sizes.
  function maySet(name, longhand) {
    var any = false;
    for (var mode in FLOW_SIDES) {
      for (var d = 0; d < 2; d++) {
        var physical = physicalName(name, flowFor(mode, d ? 'rtl' : 'ltr'));
        if (physical === null) continue;
        any = true;
        if (physical === longhand) return true;
      }
    }
    if (any) return false;
    var side = /^(top|right|bottom|left)$/;
    var size = /(^|-)(width|height|inline-size|block-size)$/;
    if (name.indexOf('inset') === 0) return side.test(longhand);
    if (size.test(name) && size.test(longhand)) return true;
    return name.split('-')[0] === longhand.split('-')[0];
  }
  window.__isonimPhysicalLonghand = function (name, el) {
    return physicalName(String(name), elementFlow(el));
  };
  // The longhands ``property`` sets (itself for a longhand or a custom
  // property), as the browser expands it.
  var longhandMemo = {};
  function longhandsOf(property) {
    if (longhandMemo[property]) return longhandMemo[property];
    var list = [];
    try {
      var scratch = document.createElement('div').style;
      scratch.setProperty(property, 'inherit');
      for (var i = 0; i < scratch.length; i++) list.push(scratch[i]);
    } catch (e) {}
    if (!list.length) list = [property];
    longhandMemo[property] = list;
    return list;
  }
  var ALL_SKIPS = { 'direction': 1, 'unicode-bidi': 1 };
  // What a declaration block sets, by physical longhand: `sides[longhand]`
  // lists `{ index, important, name, logical, value }` for each declaration
  // that sets it through its own name or a flow-relative one (`value` its
  // text, lowercased, to tell a CSS-wide keyword); `all` is the `all`
  // declaration; `unmapped` the flow-relative declarations ``flow`` does
  // not map.
  function declaredKeyword(style, name) {
    var text = '';
    try { text = String(style.getPropertyValue(name) || ''); } catch (e) {}
    return text.trim().toLowerCase();
  }
  function blockEntries(style, flow) {
    var entries = { sides: {}, all: null, unmapped: [] };
    if (!style) return entries;
    for (var i = 0; i < style.length; i++) {
      var name = style[i];
      var important = style.getPropertyPriority(name) === 'important';
      if (name === 'all') {
        entries.all = { index: i, important: important, name: 'all', logical: false,
          viaAll: true, value: declaredKeyword(style, 'all') };
        continue;
      }
      var physical = physicalName(name, flow);
      if (physical === null) { entries.unmapped.push(name); continue; }
      (entries.sides[physical] = entries.sides[physical] || []).push({ index: i,
        important: important, name: name, logical: physical !== name, viaAll: false,
        value: declaredKeyword(style, name) });
    }
    return entries;
  }
  function sideEntries(entries, longhand) {
    var list = (entries.sides[longhand] || []).slice();
    if (entries.all && !ALL_SKIPS[longhand] && longhand.indexOf('--') !== 0) list.push(entries.all);
    return list;
  }
  function unmappedSets(entries, longhand) {
    for (var i = 0; i < entries.unmapped.length; i++) {
      if (maySet(entries.unmapped[i], longhand)) return entries.unmapped[i];
    }
    return '';
  }
  // The declaration that wins within one block: `!important` first, then
  // the later.
  function blockWinner(list) {
    var best = null;
    for (var i = 0; i < list.length; i++) {
      var entry = list[i];
      if (!best || (entry.important !== best.important ? entry.important : entry.index > best.index)) best = entry;
    }
    return best;
  }
  window.__isonimLonghandDeclaration = function (style, longhand, el) {
    try {
      var flow = elementFlow(el);
      var entries = blockEntries(style, flow);
      var winner = blockWinner(sideEntries(entries, longhand));
      if (winner) return { important: winner.important, name: winner.name };
      var unmapped = unmappedSets(entries, longhand);
      return unmapped ? { important: style.getPropertyPriority(unmapped) === 'important',
        name: unmapped } : null;
    } catch (e) { return null; }
  };

  // ---------------------------------------------------------------------
  // Animations at rest. Declarations from animations override every normal
  // declaration and are overridden by `!important` ones (CSS Cascade 4
  // §6.1, the animation origin). A CSS transition is not one of them here:
  // the capture reads the element with every running transition at its end
  // (`holdAtRest`), which is the value the cascade gives it.
  //
  // An animation decides a longhand at rest when, from now on, it always
  // applies and its value never depends on the declarations under it: it
  // is in effect and stays so (it loops, is paused, or fills forwards in the
  // direction it plays), its composite operation replaces, and each value it
  // can show is a keyframe that names the longhand -- the keyframes at both
  // ends, or, for one that ends and fills, the one it ends on. Otherwise
  // (an animation that ends with nothing filled, a missing keyframe that
  // takes the value under it, `add` or `accumulate`) the declarations under
  // it still render, and it decides nothing. Whether an animation the
  // element's own timeline does not drive (a scroll or view timeline), or
  // whose keyframes cannot be read, decides it cannot be told.
  // ---------------------------------------------------------------------
  function kebabName(key) {
    if (key === 'cssFloat') return 'float';
    if (key.indexOf('--') === 0) return key;
    return key.replace(/[A-Z]/g, function (c) { return '-' + c.toLowerCase(); });
  }
  var NOT_FRAME_KEY = { offset: 1, computedOffset: 1, easing: 1, composite: 1 };
  // The `@keyframes` rule a CSS animation named ``name`` uses, as frames
  // `{ offsets, longhands }` with the longhands mapped by ``flow``; null when
  // that cannot be told (a sheet that cannot be read, a condition that cannot
  // be evaluated, rules of that name in cascade layers, a keyframe selector
  // that is not a percentage, a flow-relative longhand that cannot be mapped).
  function keyframesFrames(name, flow) {
    var found = [], unknown = false, layered = false;
    function holds(test) { try { return test(); } catch (e) { return null; } }
    function visit(rules, inLayer) {
      for (var i = 0; i < rules.length; i++) {
        var rule = rules[i];
        var kind = rule.constructor && rule.constructor.name;
        if (kind === 'CSSKeyframesRule') {
          if (rule.name === name) { found.push(rule); if (inLayer) layered = true; }
          continue;
        }
        if (rule.type === CSSRule.MEDIA_RULE) {
          var media = holds(function () { return matchMedia(rule.conditionText || rule.media.mediaText).matches; });
          if (media === null) unknown = true;
          if (media) visit(rule.cssRules, inLayer);
          continue;
        }
        if (rule.type === CSSRule.SUPPORTS_RULE) {
          var supported = holds(function () { return CSS.supports(rule.conditionText); });
          if (supported === null) unknown = true;
          if (supported) visit(rule.cssRules, inLayer);
          continue;
        }
        if (kind === 'CSSLayerBlockRule') { visit(rule.cssRules, true); continue; }
        if (rule.type === CSSRule.IMPORT_RULE) {
          var imported = null;
          try { imported = rule.styleSheet && rule.styleSheet.cssRules; } catch (e) {}
          if (!imported) { unknown = true; continue; }
          if (rule.media && rule.media.mediaText) {
            var applies = holds(function () { return matchMedia(rule.media.mediaText).matches; });
            if (applies === null) unknown = true;
            if (!applies) continue;
          }
          visit(imported, inLayer || (rule.layerName !== null && rule.layerName !== undefined));
          continue;
        }
        if (rule.type === CSSRule.STYLE_RULE) continue;
        if (rule.cssRules && rule.cssRules.length) unknown = true;
      }
    }
    var sheets = [].slice.call(document.styleSheets).concat(document.adoptedStyleSheets || []);
    for (var s = 0; s < sheets.length; s++) {
      if (sheets[s].disabled) continue;
      var rules = null;
      try { rules = sheets[s].cssRules; } catch (e) { unknown = true; continue; }
      visit(rules, false);
    }
    if (unknown || !found.length || (layered && found.length > 1)) return null;
    var frames = [];
    var keyframes = found[found.length - 1].cssRules;
    for (var k = 0; k < keyframes.length; k++) {
      var frame = keyframes[k];
      var offsets = [];
      var parts = String(frame.keyText || '').split(',');
      for (var p = 0; p < parts.length; p++) {
        var text = parts[p].trim().toLowerCase();
        if (text === 'from') offsets.push(0);
        else if (text === 'to') offsets.push(1);
        else if (/^\d+(\.\d+)?%$/.test(text)) offsets.push(parseFloat(text) / 100);
        else return null;
      }
      var longhands = {};
      for (var d = 0; d < frame.style.length; d++) {
        // A keyframe's own `animation-composition` (and timing function)
        // are not values it animates.
        if (frame.style[d].indexOf('animation-') === 0) continue;
        var physical = physicalName(frame.style[d], flow);
        if (physical === null) return null;
        longhands[physical] = true;
      }
      // A keyframe may state its own composite operation (CSS Animations 2
      // `animation-composition` in a keyframe block; Chromium applies it).
      var composition = String(frame.style.getPropertyValue('animation-composition') || '').trim();
      frames.push({ offsets: offsets, longhands: longhands, composite: composition || 'auto' });
    }
    return frames;
  }
  // A script animation's frames, as `keyframesFrames` gives them; its
  // keyframes are the ones it was given (a missing end takes the value under
  // it), each property expanded to its longhands.
  function effectFrames(effect, flow) {
    var frames = [];
    var given = effect.getKeyframes();
    for (var i = 0; i < given.length; i++) {
      var frame = given[i];
      var longhands = {};
      for (var key in frame) {
        if (NOT_FRAME_KEY[key] || frame[key] === null || frame[key] === undefined) continue;
        var names = longhandsOf(kebabName(key));
        for (var n = 0; n < names.length; n++) {
          var physical = physicalName(names[n], flow);
          if (physical === null) return null;
          longhands[physical] = true;
        }
      }
      frames.push({ offsets: [frame.computedOffset], longhands: longhands,
        composite: frame.composite || 'auto' });
    }
    return frames;
  }
  // Where an animation that ends and fills forwards stays: the keyframe
  // offset of its last iteration's end, or null when it ends between them.
  function endOffset(timing) {
    var count = timing.iterations, start = timing.iterationStart || 0;
    if (!(count > 0) || !isFinite(count)) return null;
    var end = start + count;
    if (end !== Math.floor(end)) return null;
    var last = end - 1;
    var direction = timing.direction;
    if (direction === 'reverse') return 0;
    if (direction === 'alternate') return last % 2 === 0 ? 1 : 0;
    if (direction === 'alternate-reverse') return last % 2 === 0 ? 0 : 1;
    return 1;
  }
  // Whether the keyframes an animation can show at rest (``shows``: all of
  // them, or those at or around the iteration progress `at`) each name
  // ``longhand`` and replace the value under it, so none of the values it
  // shows takes the declarations' value: the keyframes at both ends for
  // `all`; for `at`, the keyframe at that offset, or the two either side
  // of it. A keyframe's own composite operation counts (`auto` takes the
  // effect's); a keyframe it never shows at rest does not.
  function holdsAtRest(frames, longhand, shows, effectComposite) {
    var named = [];
    for (var f = 0; f < frames.length; f++) {
      if (!frames[f].longhands[longhand]) continue;
      var composite = frames[f].composite === 'auto' ? effectComposite : frames[f].composite;
      for (var o = 0; o < frames[f].offsets.length; o++) {
        named.push({ offset: frames[f].offsets[o], replaces: composite === 'replace' });
      }
    }
    if (!named.length) return false;
    if (shows.all) {
      var at0 = false, at1 = false;
      for (var a = 0; a < named.length; a++) {
        if (!named[a].replaces) return false;
        if (named[a].offset === 0) at0 = true;
        if (named[a].offset === 1) at1 = true;
      }
      return at0 && at1;
    }
    var p = shows.at;
    if (typeof p !== 'number' || !isFinite(p)) return false;
    // The last keyframe at an offset is the one shown there.
    var exact = null, below = null, above = null;
    for (var b = 0; b < named.length; b++) {
      var k = named[b];
      if (k.offset === p) exact = k;
      if (k.offset < p && (!below || k.offset >= below.offset)) below = k;
      if (k.offset > p && (!above || k.offset < above.offset)) above = k;
    }
    if (exact) return exact.replaces;
    return !!(below && above && below.replaces && above.replaces);
  }
  // The element's animations at rest: `sides[longhand]` names the last
  // animation that decides it (`@animation <name>`, `@animation` for a script
  // animation), `unknown[longhand]` says why whether one does cannot be told,
  // `all` that for every longhand.
  function animationDecisions(el, flow) {
    var result = { sides: {}, unknown: {}, all: '' };
    var animations = null;
    try { animations = typeof el.getAnimations === 'function' ? el.getAnimations() : null; } catch (e) {}
    if (!animations) {
      var named = '';
      try { named = getComputedStyle(el).animationName; } catch (e) {}
      if (named && named !== 'none') result.all = 'its animations cannot be read';
      return result;
    }
    for (var a = 0; a < animations.length; a++) {
      var animation = animations[a];
      try {
        if (animation.transitionProperty !== undefined ||
            isInterface(animation, 'CSSTransition')) continue;
        var effect = animation.effect;
        if (!effect || effect.target !== el || effect.pseudoElement) continue;
        var timing = effect.getComputedTiming();
        if (timing.progress === null || timing.progress === undefined) continue;
        var css = isInterface(animation, 'CSSAnimation');
        var name = css ? '@animation ' + animation.animationName : '@animation';
        var label = css ? 'the CSS animation `' + animation.animationName + '` sets it'
          : 'a script animation sets it';
        // The longhands it sets, as the browser reports them.
        var sets = {};
        var reported = effect.getKeyframes();
        for (var r = 0; r < reported.length; r++) {
          for (var key in reported[r]) {
            if (NOT_FRAME_KEY[key]) continue;
            var names = longhandsOf(kebabName(key));
            for (var n = 0; n < names.length; n++) {
              var physical = physicalName(names[n], flow);
              if (physical === null) { result.all = label + ' through a flow-relative property this cannot map'; break; }
              sets[physical] = true;
            }
          }
        }
        var longhands = Object.keys(sets);
        if (!longhands.length) continue;
        var unknownWhy = '';
        if (animation.timeline !== document.timeline) unknownWhy = label + ', driven by a timeline other than the document\'s';
        var rate = animation.playbackRate;
        var fill = timing.fill;
        // Which keyframes it can show at rest: every one (it loops, or runs
        // backwards towards a backwards fill), the ones around where it is
        // held (paused), or the one it ends on (it fills forwards).
        var shows = null;
        if (animation.playState === 'paused' || rate === 0) {
          shows = { at: timing.progress };
        } else if (rate > 0 && !isFinite(timing.endTime)) {
          shows = { all: true };
        } else if (rate > 0 && (fill === 'forwards' || fill === 'both')) {
          var end = endOffset(timing);
          shows = end === null ? { all: true } : { at: end };
        } else if (rate < 0 && (fill === 'backwards' || fill === 'both')) {
          shows = { all: true };
        } else {
          continue; // it ends, and the declarations under it render
        }
        var frames = unknownWhy ? null : css ? keyframesFrames(animation.animationName, flow) : effectFrames(effect, flow);
        if (!frames && !unknownWhy) unknownWhy = label + ', and its keyframes cannot be read';
        for (var l = 0; l < longhands.length; l++) {
          var longhand = longhands[l];
          if (unknownWhy) { if (!result.sides[longhand]) result.unknown[longhand] = unknownWhy; continue; }
          if (holdsAtRest(frames, longhand, shows, effect.composite || 'replace')) {
            result.sides[longhand] = name;
            delete result.unknown[longhand];
          }
        }
      } catch (e) {
        result.all = 'its animations cannot be read';
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------
  // Shadow trees. A shadow host is styled also by its shadow tree's `:host`
  // rules, and an element assigned to a slot by the `::slotted()` rules of
  // that slot's tree (CSS Scoping 1 §3). Each tree is a cascade context of
  // its own, with its own layers: for normal declarations the outer context
  // wins -- the document's, the element's inline style included -- and for
  // `!important` ones the inner (CSS Cascade 5 §6.1, context; measured in
  // Chromium). The trees an element is slotted into come after the document
  // in tree order, outermost first, and a host's own shadow tree after them.
  //
  // A rule of such a tree is ranked only where whether it styles the
  // element can be told: a selector `:host`, `:host(S)` or
  // `:host-context(S)` in the host's own tree, `P::slotted(S)` in a slot's,
  // where neither S nor P depends on a state of the page. A rule that may
  // style it otherwise (another selector naming `:host` or `::slotted`, a
  // rule nested in one, a condition this cannot evaluate) is `uncertain`,
  // and a sheet that cannot be read leaves the whole answer `unread`. A
  // closed shadow tree is not visible to the page: it is seen here where the
  // preview's hook on `attachShadow` kept its root (`closedRootOf`), and is
  // then resolved as an open one is. A closed tree the hook did not see (one
  // the HTML parser attaches from a declarative `<template shadowrootmode>`)
  // is not seen.
  // ---------------------------------------------------------------------
  // The shadow root ``host`` hosts in `closed` mode, as the hook installed
  // at the start of the preview document kept it when the page attached it
  // (`closedShadowHook`), or null.
  function closedRootOf(host) {
    try {
      var kept = window[Symbol.for('isonim.editor.closedShadowRoot')];
      return host && typeof kept === 'function' ? kept(host) || null : null;
    } catch (e) { return null; }
  }
  // The slot ``node`` is assigned to: its `assignedSlot`, or, for a slot in
  // a closed shadow tree (which `assignedSlot` does not expose), the slot of
  // its parent's kept closed root that has it among its assigned nodes.
  function slotOf(node) {
    var slot = node.assignedSlot;
    if (slot) return slot;
    var root = closedRootOf(node.parentElement);
    if (!root) return null;
    var slots = root.querySelectorAll('slot');
    for (var i = 0; i < slots.length; i++) {
      if (slots[i].assignedNodes().indexOf(node) >= 0) return slots[i];
    }
    return null;
  }
  function closingParen(text, at) {
    // ``text[at]`` is `(`: the index of its matching `)`, or -1.
    var depth = 0;
    for (var i = at; i < text.length; i++) {
      var ch = text[i];
      if (ch === '\\') { i++; continue; }
      if (ch === '"' || ch === "'") {
        for (i++; i < text.length && text[i] !== ch; i++) if (text[i] === '\\') i++;
        continue;
      }
      if (ch === '(') depth++;
      else if (ch === ')' && --depth === 0) return i;
    }
    return -1;
  }
  // The text of one selector before its subject compound (up to and with
  // its last top-level combinator), and the subject compound.
  function subjectOf(part) {
    var depth = 0, cut = -1;
    for (var i = 0; i < part.length; i++) {
      var ch = part[i];
      if (ch === '\\') { i++; continue; }
      if (ch === '"' || ch === "'") {
        for (i++; i < part.length && part[i] !== ch; i++) if (part[i] === '\\') i++;
        continue;
      }
      if (ch === '(' || ch === '[') depth++;
      else if (ch === ')' || ch === ']') depth--;
      else if (depth === 0 && (/\s/.test(ch) || ch === '>' || ch === '+' || ch === '~')) cut = i;
    }
    return [part.slice(0, cut + 1), part.slice(cut + 1)];
  }
  function mentionsShadow(text) {
    return /:host|::slotted/i.test(String(text || ''));
  }
  function addSpecificity(x, y) { return [x[0] + y[0], x[1] + y[1], x[2] + y[2]]; }
  // How one selector of a shadow tree's rule reaches ``el`` (``context``
  // says through which tree): null when it styles another element (or a
  // pseudo-element), 'uncertain' when whether it styles ``el`` cannot be
  // told, false when it can and does not match, else its specificity.
  function shadowReach(part, context, el) {
    part = part.trim();
    function evaluate(test) { try { return !!test(); } catch (e) { return null; } }
    if (context.kind === 'host') {
      if (!/:host/i.test(part)) return null;
      var split = subjectOf(part);
      // `:host .x`, `:host > slot`: the subject is in the shadow tree, and
      // the featureless host is never one with a compound before it.
      if (split[0].trim()) return null;
      var compound = split[1];
      if (/^:host$/i.test(compound)) return [0, 1, 0];
      var head = /^:host(-context)?\(/i.exec(compound);
      if (!head) return /^:host::/i.test(compound) ? null : 'uncertain';
      var close = closingParen(compound, head[0].length - 1);
      if (close < 0) return 'uncertain';
      var tail = compound.slice(close + 1);
      if (tail) return /^::/.test(tail) ? null : 'uncertain';
      var argument = compound.slice(head[0].length, close);
      if (selectorStates(argument).length || mentionsShadow(argument)) return 'uncertain';
      var argumentSpecificity = listSpecificity(argument);
      if (!argumentSpecificity) return 'uncertain';
      var matches = head[1] ? evaluate(function () { return el.closest(argument); })
        : evaluate(function () { return el.matches(argument); });
      if (matches === null) return 'uncertain';
      return matches ? addSpecificity([0, 1, 0], argumentSpecificity) : false;
    }
    var lower = part.toLowerCase();
    var at = lower.lastIndexOf('::slotted(');
    if (at < 0) return lower.indexOf('::slotted') >= 0 ? 'uncertain' : null;
    var end = closingParen(part, at + 9);
    if (end < 0) return 'uncertain';
    var rest = part.slice(end + 1);
    // `::slotted(p)::before` styles a pseudo-element of the element.
    if (rest) return /^::/.test(rest) ? null : 'uncertain';
    var inner = part.slice(at + 10, end);
    var before = part.slice(0, at);
    if (selectorStates(inner).length || selectorStates(before).length ||
        mentionsShadow(inner) || mentionsShadow(before)) return 'uncertain';
    var innerSpecificity = listSpecificity(inner);
    if (!innerSpecificity) return 'uncertain';
    var slotSelector = !before.trim() ? '' : /[\s>+~]$/.test(before) ? before + '*' : before;
    var slotSpecificity = slotSelector ? selectorSpecificity(before) : [0, 0, 0];
    if (!slotSpecificity) return 'uncertain';
    var assigned = evaluate(function () { return el.matches(inner); });
    if (assigned && slotSelector) assigned = evaluate(function () { return context.slot.matches(slotSelector); });
    if (assigned === null) return 'uncertain';
    return assigned ? addSpecificity(addSpecificity(slotSpecificity, [0, 0, 1]), innerSpecificity) : false;
  }
  // The shadow trees whose rules can style ``el``, outermost first, each
  // with the rules that do (`candidates`, ranked as `cascadeCandidates`
  // ranks the document's, in the tree's own layers) and those that may
  // (`uncertain`); `unread` says why a tree's sheets cannot all be read.
  function shadowCascade(el) {
    var result = { contexts: [], unread: '' };
    var found = [];
    try {
      for (var slot = slotOf(el); slot; slot = slotOf(slot)) {
        var tree = slot.getRootNode();
        var closed = tree.mode === 'closed' ? 'closed ' : '';
        found.push({ kind: 'slotted', root: tree, slot: slot,
          label: found.length ? 'the ' + closed + 'shadow tree of a slot its slot is assigned to'
            : 'the ' + closed + 'shadow tree of the slot it is assigned to' });
      }
      if (el.shadowRoot) {
        found.push({ kind: 'host', root: el.shadowRoot, slot: null, label: 'its own shadow tree' });
      } else if (closedRootOf(el)) {
        found.push({ kind: 'host', root: closedRootOf(el), slot: null,
          label: 'its own closed shadow tree' });
      }
    } catch (e) {
      result.unread = 'its shadow trees cannot be read';
      return result;
    }
    for (var k = 0; k < found.length; k++) {
      var context = found[k];
      context.index = k + 1;
      context.candidates = [];
      context.uncertain = [];
      shadowContextRules(context, el, result);
      result.contexts.push(context);
    }
    return result;
  }
  function shadowContextRules(context, el, result) {
    var layers = layerRegistry(), order = 0;
    function holds(test) { try { return test(); } catch (e) { return null; } }
    function uncertain(rule, layer) {
      context.uncertain.push({ rule: rule, style: rule.style, layer: layers.position(layer),
        order: order++ });
    }
    function visit(rules, layer, unknown, inShadowRule) {
      for (var i = 0; i < rules.length; i++) {
        var rule = rules[i];
        var kind = rule.constructor && rule.constructor.name;
        if (rule.type === CSSRule.STYLE_RULE) {
          var nested = rule.parentRule && rule.parentRule.type === CSSRule.STYLE_RULE;
          // Judged by its selector as written: the capture holds a shadow
          // tree's state rules at rest too (`holdAtRest`), and a state in a
          // shadow tree's selector is not something this can tell.
          var written = authoredSelector(rule);
          var parts = written ? splitSelectorList(written) : [];
          var best = null, unsure = !written, reaches = false;
          for (var p = 0; p < parts.length; p++) {
            var reach = shadowReach(parts[p], context, el);
            if (reach === null || reach === false) continue;
            reaches = true;
            if (reach === 'uncertain') { unsure = true; continue; }
            if (!best || laterSpecificity(reach, best)) best = reach;
          }
          var mentions = mentionsShadow(written);
          if (nested ? (inShadowRule || mentions) : (unknown ? reaches : unsure)) {
            uncertain(rule, layer);
          } else if (!nested && best) {
            context.candidates.push({ rule: rule, layer: layers.position(layer),
              specificity: best, order: order++, context: context });
          }
          if (rule.cssRules && rule.cssRules.length) {
            visit(rule.cssRules, layer, true, inShadowRule || mentions);
          }
          continue;
        }
        if (rule.type === CSSRule.MEDIA_RULE) {
          var media = holds(function () { return matchMedia(rule.conditionText || rule.media.mediaText).matches; });
          if (media === false) continue;
          visit(rule.cssRules, layer, unknown || media === null, inShadowRule);
          continue;
        }
        if (rule.type === CSSRule.SUPPORTS_RULE) {
          var supported = holds(function () { return CSS.supports(rule.conditionText); });
          if (supported === false) continue;
          visit(rule.cssRules, layer, unknown || supported === null, inShadowRule);
          continue;
        }
        if (kind === 'CSSLayerStatementRule') {
          var names = rule.nameList || [];
          for (var n = 0; n < names.length; n++) layers.name(layer, names[n]);
          continue;
        }
        if (kind === 'CSSLayerBlockRule') {
          visit(rule.cssRules, layers.name(layer, rule.name || ''), unknown, inShadowRule);
          continue;
        }
        if (rule.type === CSSRule.IMPORT_RULE) {
          var imported = null;
          try { imported = rule.styleSheet && rule.styleSheet.cssRules; } catch (e) {}
          if (!imported) { result.unread = 'a style sheet in ' + context.label + ' cannot be read'; continue; }
          var importMedia = holds(function () {
            return !rule.media.mediaText || matchMedia(rule.media.mediaText).matches;
          });
          if (importMedia === false) continue;
          var importLayer = rule.layerName === null || rule.layerName === undefined
            ? layer : layers.name(layer, rule.layerName);
          visit(imported, importLayer, unknown || importMedia === null || !!rule.supportsText, inShadowRule);
          continue;
        }
        if (kind === 'CSSStartingStyleRule' || NOT_ELEMENT_STYLE[kind]) continue;
        if (rule.cssRules) { visit(rule.cssRules, layer, true, inShadowRule); continue; }
        // Declarations after a nested rule (`CSSNestedDeclarations`) belong to
        // the rule they are nested in.
        if (rule.style && inShadowRule) uncertain(rule, layer);
      }
    }
    var sheets = [];
    try {
      sheets = [].slice.call(context.root.styleSheets || []).concat(context.root.adoptedStyleSheets || []);
    } catch (e) {
      result.unread = 'the style sheets of ' + context.label + ' cannot be read';
      return;
    }
    for (var s = 0; s < sheets.length; s++) {
      var sheet = sheets[s];
      if (sheet.disabled) continue;
      var applies = holds(function () {
        return !sheet.media || !sheet.media.mediaText || matchMedia(sheet.media.mediaText).matches;
      });
      if (applies === false) continue;
      var rules = null;
      try { rules = sheet.cssRules; } catch (e) {
        result.unread = 'a style sheet in ' + context.label + ' cannot be read';
        continue;
      }
      visit(rules, '', applies === null, false);
    }
  }
  // Where a rule of the document's style sheets is: its top-level rule's
  // place in its sheet, and the sheet's among the page's sheets (or the rule
  // that imports it, and into which layer), as a message says it.
  function sheetPlace(sheet, sheets) {
    var owner = null;
    try { owner = sheet.ownerRule; } catch (e) {}
    if (owner && owner.parentStyleSheet) {
      var layer = owner.layerName;
      return 'the style sheet imported' +
        (layer === null || layer === undefined ? '' :
          layer ? ' into layer `' + layer + '`' : ' into an anonymous layer') +
        ' by ' + rulePlace(owner, sheets);
    }
    var adopted = (document.adoptedStyleSheets || []).indexOf(sheet);
    if (adopted >= 0) return 'adopted style sheet ' + (adopted + 1);
    var at = sheets.indexOf(sheet);
    return at >= 0 ? 'style sheet ' + (at + 1) : 'a style sheet';
  }
  function rulePlace(rule, sheets) {
    var top = rule;
    while (top.parentRule) top = top.parentRule;
    var sheet = rule.parentStyleSheet;
    var index = -1;
    try { index = [].indexOf.call(sheet.cssRules, top); } catch (e) {}
    return (index >= 0 ? 'rule ' + (index + 1) + ' of ' : '') + sheetPlace(sheet, sheets);
  }
  // A rule as the resolver's answer names it: by `ruleIdentity`, which is
  // the name a writer gives the rule it writes. Two rules can carry one
  // name (the same selector in another style sheet, a rule of a sheet
  // imported into a layer); a deciding rule whose name another rule that
  // may style the element and declares the property also carries is named
  // also by where it is (`name @in place`), and a shadow tree's rule always
  // by its tree, so no answer names one rule for another (`decideFrom`).
  var PLACE_MARK = ' @in ';

  // Which declaration decides ``property`` for ``el`` at rest, from one walk
  // (`cascadeCandidates`), longhand by longhand:
  //
  // - `deciders`: the declarations that decide one of its longhands now --
  //   rules named by `ruleIdentity` (with their place where another rule
  //   that carries the name declares the property too, and a shadow tree's
  //   rule with its tree, `name @in place`), `style` for the inline style, `@animation <name>` for an
  //   animation (above) -- and `decider`, the one that decides every
  //   longhand, "" when they differ;
  // - `homes`: the names of the matching rules where an edit of the
  //   property, made as the project's writer makes it (its own declaration
  //   changed in place, keeping its priority, or a missing one added after
  //   the rule's last declaration as a normal one), would decide one of its
  //   longhands, so that the edit changes what the element renders -- every
  //   rule carrying the name that declares the property (every one carrying
  //   it, where none does). The deciding rule is one unless a later
  //   declaration in it still wins (`padding-top: 1px; padding-block: 3px`,
  //   the edit made to `padding-top`);
  // - `unsure`: the names carried by rules that declare the property (by
  //   rules none of which does) of which an edit of one would decide a
  //   longhand and of another would not, or, none declaring it, by a rule
  //   this cannot judge (`cascadeCandidates`' `unjudged`): which of them a
  //   writer's rule of that name is cannot be told here;
  // - `homesAny`, `unsureAny`, `decidersAny`: `homes`, `unsure` and
  //   `deciders` over every rule carrying a name, whether it declares the
  //   property or not, a rule named with its place wherever another rule
  //   carries its name. The answer for a writer that says its rule does not
  //   declare the property, or does not say: the rule of its name that does
  //   is then not taken for the writer's (review F6);
  // - `via`: the flow-relative declaration or `all` the decider decides it
  //   through, "" when through the property, a shorthand or a longhand of it;
  // - `conditions`: each deciding rule's at-rule conditions (`ruleConditions`);
  // - `reverted`: a `revert-layer` declaration was rolled back to the
  //   declaration of an earlier layer that decides it (CSS Cascade 5
  //   §7.3.3), which is the one named;
  // - `undecided`: why the resolver cannot tell which declaration decides it
  //   ("" when it can): then neither `deciders` nor `homes` is stated. A
  //   block nested in a style rule that may style the element, sets the
  //   property and could win is one such reason (`nestedMayDecide`).
  //
  // Null where there is no sound answer -- a document sheet that cannot be
  // read, a top-level block that cannot be judged and declares the
  // property (`cascadeCandidates`' `unjudgedTop`) -- or where a deciding
  // rule depends on a state the capture does not hold at rest
  // (`matchedAtRest`).
  function decideFrom(walk, el, property) {
    var flow = walk.flow;
    var memo = walk.entries || (walk.entries = new Map());
    function entriesOf(style) {
      var found = memo.get(style);
      if (!found) { found = blockEntries(style, flow); memo.set(style, found); }
      return found;
    }
    // A document rule's own declarations: its block, then those it holds
    // after a nested rule (`cascadeCandidates`' `trailing`), indexed in
    // source order as one block. Where no nested block that may style the
    // element sets a longhand and could win (below: the answer is then
    // undecided), the nested rules between them decide none of it, so
    // within the rule the later declaration wins, as in one block.
    var owned = walk.owned || (walk.owned = new Map());
    function ownEntries(candidate) {
      if (!candidate.trailing || !candidate.trailing.length) return entriesOf(candidate.rule.style);
      var found = owned.get(candidate);
      if (found) return found;
      var blocks = [candidate.rule.style].concat(candidate.trailing);
      found = { sides: {}, all: null, unmapped: [] };
      var offset = 0;
      for (var b = 0; b < blocks.length; b++) {
        var block = entriesOf(blocks[b]);
        Object.keys(block.sides).forEach(function (side) {
          block.sides[side].forEach(function (entry) {
            (found.sides[side] = found.sides[side] || []).push(Object.assign({}, entry,
              { index: entry.index + offset }));
          });
        });
        if (block.all) {
          var all = Object.assign({}, block.all, { index: block.all.index + offset });
          if (!found.all || blockWinner([found.all, all]) === all) found.all = all;
        }
        found.unmapped = found.unmapped.concat(block.unmapped);
        offset += blocks[b].length;
      }
      owned.set(candidate, found);
      return found;
    }
    var animations = walk.animations || (walk.animations = animationDecisions(el, flow));
    var shadow = walk.shadow || (walk.shadow = shadowCascade(el));
    var longhands = longhandsOf(property);
    for (var u = 0; u < walk.unjudgedTop.length; u++) {
      var unjudged = walk.unjudgedTop[u];
      if (!unjudged) continue;
      var block = entriesOf(unjudged);
      for (var j = 0; j < longhands.length; j++) {
        if (sideEntries(block, longhands[j]).length || unmappedSets(block, longhands[j])) return null;
      }
    }
    var inline = entriesOf(el.style);
    var answer = { decider: '', deciders: [], homes: [], unsure: [], via: '', conditions: [],
      undecided: '', reached: false, reverted: false, homesAny: [], unsureAny: [],
      decidersAny: [] };
    if (shadow.unread) {
      answer.undecided = shadow.unread;
      return answer;
    }
    var vias = [];
    var winners = [];
    var declared = false;
    function rank(candidate, entry) {
      return { important: entry.important, layer: candidate.layer,
        specificity: candidate.specificity, order: candidate.order };
    }
    // The candidate among ``candidates`` (those ``keep`` keeps) whose
    // declaration wins for ``longhand`` -- with ``edit`` standing for its
    // candidate's own -- as `{ who, entry }`, or null.
    function bestOf(candidates, longhand, edit, keep) {
      var best = null, bestEntry = null;
      for (var c = 0; c < candidates.length; c++) {
        var candidate = candidates[c];
        if (keep && !keep(candidate)) continue;
        var entry = edit && edit.candidate === candidate ? edit.entry :
          blockWinner(sideEntries(ownEntries(candidate), longhand));
        if (!entry) continue;
        if (!best || cascadeWins(rank(candidate, entry), rank(best, bestEntry))) {
          best = candidate;
          bestEntry = entry;
        }
      }
      return best ? { who: best, entry: bestEntry, context: best.context || null } : null;
    }
    // The declaration that decides ``longhand`` at rest, with ``edit``
    // (`{ candidate, entry }`) in place of a document rule's own: `{ who,
    // entry, context, reverted }` (`who` a candidate, `style`, an animation
    // name, or null when nothing declares it), or `{ undecided }`.
    function winnerFor(longhand, edit) {
      var doc = bestOf(walk.candidates, longhand, edit, null);
      var reverted = false;
      // `revert-layer` rolls the cascade back to the declarations of the
      // layers before the one it is in (CSS Cascade 5 §7.3.3); with none
      // there it acts as `revert`, and so names itself as `revert` does.
      while (doc && doc.entry.value === 'revert-layer') {
        if (doc.entry.important) {
          return { undecided: '`' + doc.entry.name + ': revert-layer !important` in `' +
            ruleIdentity(doc.who.rule) + '` rolls it back to an earlier layer\'s `!important` ' +
            'declarations, which the editor does not resolve' };
        }
        var from = doc;
        var earlier = bestOf(walk.candidates, longhand, edit, function (candidate) {
          return compareLayers(candidate.layer, from.who.layer) < 0;
        });
        if (!earlier) break;
        doc = earlier;
        reverted = true;
      }
      var outer = doc;
      var inlineEntry = blockWinner(sideEntries(inline, longhand));
      if (inlineEntry && (inlineEntry.important || !doc || !doc.entry.important)) {
        if (inlineEntry.value === 'revert-layer') {
          return { undecided: 'its inline style\'s `' + inlineEntry.name + ': revert-layer` rolls ' +
            'it back to the cascade layers, which the editor does not resolve' };
        }
        outer = { who: 'style', entry: inlineEntry, context: null };
      }
      var inner = [];
      for (var k = 0; k < shadow.contexts.length; k++) {
        var context = shadow.contexts[k];
        for (var c = 0; c < context.candidates.length; c++) {
          var unmapped = unmappedSets(entriesOf(context.candidates[c].rule.style), longhand);
          if (unmapped) {
            return { undecided: '`' + unmapped + '` in `' + ruleIdentity(context.candidates[c].rule) +
              '` in ' + context.label + ' may set it, and the editor does not map ' +
              'flow-relative properties for its writing mode' };
          }
        }
        var found = bestOf(context.candidates, longhand, null, null);
        if (!found) continue;
        if (found.entry.value === 'revert-layer') {
          return { undecided: '`' + found.entry.name + ': revert-layer` in `' + ruleIdentity(found.who.rule) +
            '` in ' + context.label + ' rolls it back to that tree\'s cascade layers, which ' +
            'the editor does not resolve' };
        }
        inner.push(found);
      }
      // `!important`: the innermost context's; then an animation; then the
      // outermost context's normal declaration.
      var winner = outer && outer.entry.important ? outer : null;
      for (var i = 0; i < inner.length; i++) if (inner[i].entry.important) winner = inner[i];
      if (!winner) {
        var why = animations.all || animations.unknown[longhand];
        if (why && !animations.sides[longhand]) return { undecided: why };
        if (animations.sides[longhand]) {
          winner = { who: animations.sides[longhand], entry: null, context: null };
        }
      }
      if (!winner) winner = outer || inner[0] || null;
      // A shadow tree's rule whose reach cannot be told, that sets it, where
      // it would win if it applies.
      var winnerContext = winner && winner.context ? winner.context.index : 0;
      for (var t = 0; t < shadow.contexts.length; t++) {
        var tree = shadow.contexts[t];
        for (var r = 0; r < tree.uncertain.length; r++) {
          var entries = entriesOf(tree.uncertain[r].style);
          var sets = blockWinner(sideEntries(entries, longhand));
          var maybe = unmappedSets(entries, longhand);
          if (!sets && !maybe) continue;
          var important = sets ? sets.important :
            tree.uncertain[r].style.getPropertyPriority(maybe) === 'important';
          var loses = important
            ? !!(winner && winner.entry && winner.entry.important && winnerContext > tree.index)
            : !!(winner && (!winner.entry || winner.entry.important || winnerContext < tree.index));
          if (!loses) {
            return { undecided: 'a rule in ' + tree.label + ' (`' +
              String(authoredSelector(tree.uncertain[r].rule) || ruleIdentity(tree.uncertain[r].rule)) +
              '`) may set it, and the editor cannot tell whether it styles this element' };
          }
        }
      }
      return { who: winner ? winner.who : null, entry: winner ? winner.entry : null,
        context: winner ? winner.context : null, reverted: reverted && !!winner && winner === doc };
    }
    // Why a block nested in a style rule that may style the element and
    // sets ``longhand`` leaves it undecided, or "" (`cascadeCandidates`'
    // `nested`: such a block is not ranked here). It is a declaration of
    // the document's, ranked at least as its parent rule's: it could win
    // unless ``found``, what decides the longhand at rest, outranks every
    // such declaration of its priority -- an `!important` one, or for an
    // `!important` block the inline style's or a shadow tree's
    // `!important` one, or for a normal block also the inline style or an
    // animation. An edit keeps every priority, so ``found`` would outrank
    // it after the edit too.
    function nestedMayDecide(longhand, found) {
      for (var n = 0; n < walk.nested.length; n++) {
        var nested = walk.nested[n];
        var entries = entriesOf(nested.style);
        var sets = blockWinner(sideEntries(entries, longhand));
        var maybe = sets ? '' : unmappedSets(entries, longhand);
        if (!sets && !maybe) continue;
        var important = sets ? sets.important :
          nested.style.getPropertyPriority(maybe) === 'important';
        var over = !!(found.entry && found.entry.important);
        var wins;
        if (!found.who) wins = true;
        else if (found.who === 'style') wins = important && !over;
        else if (!found.entry) wins = important;
        else if (found.context) wins = !over;
        else wins = important || !over;
        if (wins) {
          return '`' + ruleIdentity(nested.rule) + '`, nested in another rule, may set it, ' +
            'and the editor does not rank nested rules';
        }
      }
      return '';
    }
    // Whether an edit of each document rule decides one of the longhands.
    var homeOf = new Map();
    walk.candidates.forEach(function (candidate) { homeOf.set(candidate, false); });
    for (var i = 0; i < longhands.length && !answer.undecided; i++) {
      var longhand = longhands[i];
      for (var c = 0; c < walk.candidates.length; c++) {
        var candidate = walk.candidates[c];
        var unmapped = unmappedSets(ownEntries(candidate), longhand);
        if (unmapped) {
          answer.undecided = '`' + unmapped + '` in `' + ruleIdentity(candidate.rule) +
            '` may set it, and the editor does not map flow-relative properties for its writing mode';
          break;
        }
      }
      if (answer.undecided) break;
      var inlineUnmapped = unmappedSets(inline, longhand);
      if (inlineUnmapped) {
        answer.undecided = '`' + inlineUnmapped + '` in its inline style may set it, and the ' +
          'editor does not map flow-relative properties for its writing mode';
        break;
      }
      var found = winnerFor(longhand, null);
      if (found.undecided) { answer.undecided = found.undecided; break; }
      var unranked = nestedMayDecide(longhand, found);
      if (unranked) { answer.undecided = unranked; break; }
      if (found.who) declared = true;
      winners.push(found);
      if (found.reverted) answer.reverted = true;
      if (found.entry && (found.entry.logical || found.entry.viaAll)) vias.push(found.entry.name);
      // Where an edit decides it: each matching rule, the edit made in it.
      for (var h = 0; h < walk.candidates.length; h++) {
        var home = walk.candidates[h];
        var own = sideEntries(ownEntries(home), longhand);
        var physical = own.filter(function (x) { return !x.logical && !x.viaAll; });
        var edit, rivals;
        if (physical.length) {
          var mine = physical[physical.length - 1];
          edit = { index: mine.index, important: mine.important };
          rivals = own.filter(function (x) { return x.logical || x.viaAll; });
        } else {
          edit = { index: Infinity, important: false };
          rivals = own;
        }
        edit.name = longhand;
        edit.logical = false;
        edit.viaAll = false;
        edit.value = '';
        if (blockWinner(rivals.concat([edit])) !== edit) continue;
        var after = winnerFor(longhand, { candidate: home, entry: edit });
        if (!after.undecided && after.who === home && after.entry === edit) homeOf.set(home, true);
      }
    }
    if (answer.undecided) {
      answer.homes = [];
      return answer;
    }
    if (!declared) return null;
    // The rules of each name that declare the property (one of its
    // longhands, through any declaration that sets it). Of several rules of
    // one name, the writer's -- edited in place, as the writer edits a rule
    // that declares the property -- is taken to be the one that declares it;
    // only where more than one does is which one a writer means unknown.
    var declaring = {};
    var carrying = {};
    walk.candidates.concat(walk.unjudgedRules.map(function (rule) { return { rule: rule }; }))
      .forEach(function (candidate) {
        var carryingName = ruleIdentity(candidate.rule);
        carrying[carryingName] = (carrying[carryingName] || 0) + 1;
      });
    walk.candidates.forEach(function (candidate) {
      var entries = ownEntries(candidate);
      for (var l = 0; l < longhands.length; l++) {
        if (sideEntries(entries, longhands[l]).length || unmappedSets(entries, longhands[l])) {
          var declaringName = ruleIdentity(candidate.rule);
          declaring[declaringName] = (declaring[declaringName] || 0) + 1;
          return;
        }
      }
    });
    for (var w = 0; w < winners.length; w++) {
      var decided = winners[w];
      var name;
      if (decided.who === null) continue;
      if (typeof decided.who === 'string') {
        name = decided.who;
      } else {
        var rule = decided.who.rule;
        // A deciding rule matched only while a state holds that the capture
        // does not hold at rest decides only in that state (the element's
        // own state, a vendor or future pseudo-class): like a condition it
        // never grounds a refusal. A shadow tree's rule is ranked only where
        // its selector depends on no state (`shadowReach`).
        if (!decided.context && !matchedAtRest(rule)) return null;
        var conditions = ruleConditions(rule);
        if (conditions === '\u0000') return null;
        if (conditions && answer.conditions.indexOf(conditions) < 0) answer.conditions.push(conditions);
        name = ruleIdentity(rule);
        var place = decided.context ? decided.context.label : rulePlace(rule, walk.sheets);
        var bare = name;
        if (decided.context) name += PLACE_MARK + place;
        else if (declaring[name] > 1) name += PLACE_MARK + place;
        // Named whenever any other rule carries its name: the answer for a
        // writer whose rule does not declare the property, or that does not
        // say (`decidersAny`).
        var anyName = decided.context || carrying[bare] > 1 ? bare + PLACE_MARK + place : bare;
        if (answer.decidersAny.indexOf(anyName) < 0) answer.decidersAny.push(anyName);
      }
      if (typeof decided.who === 'string' && answer.decidersAny.indexOf(name) < 0) answer.decidersAny.push(name);
      if (answer.deciders.indexOf(name) < 0) answer.deciders.push(name);
    }
    // A name is a home when an edit of every rule carrying it that declares
    // the property (of every rule carrying it, where none does) decides one
    // of the longhands; where some do and some do not, or, with none
    // declaring it, a rule carrying it cannot be judged, which one a writer
    // means cannot be told.
    var verdicts = {}, verdictsAny = {};
    homeOf.forEach(function (isHome, candidate) {
      var homeName = ruleIdentity(candidate.rule);
      var any = verdictsAny[homeName] || (verdictsAny[homeName] = { home: false, other: false });
      if (isHome) any.home = true;
      else any.other = true;
      if (declaring[homeName]) {
        var entries = ownEntries(candidate);
        var declares = longhands.some(function (longhand) {
          return sideEntries(entries, longhand).length || unmappedSets(entries, longhand);
        });
        if (!declares) return;
      }
      var verdict = verdicts[homeName] || (verdicts[homeName] = { home: false, other: false });
      if (isHome) verdict.home = true;
      else verdict.other = true;
    });
    walk.unjudgedRules.forEach(function (rule) {
      var unjudgedName = ruleIdentity(rule);
      if (declaring[unjudgedName]) return;
      if (answer.unsure.indexOf(unjudgedName) < 0) answer.unsure.push(unjudgedName);
    });
    Object.keys(verdicts).forEach(function (homeName) {
      if (answer.unsure.indexOf(homeName) >= 0) return;
      if (verdicts[homeName].home && verdicts[homeName].other) answer.unsure.push(homeName);
      else if (verdicts[homeName].home) answer.homes.push(homeName);
    });
    // The same over every rule carrying a name, whether it declares the
    // property or not (`homesAny`, `unsureAny`): the answer for a writer
    // whose rule does not declare it, or that does not say.
    walk.unjudgedRules.forEach(function (rule) {
      var unjudgedName = ruleIdentity(rule);
      if (answer.unsureAny.indexOf(unjudgedName) < 0) answer.unsureAny.push(unjudgedName);
    });
    Object.keys(verdictsAny).forEach(function (homeName) {
      if (answer.unsureAny.indexOf(homeName) >= 0) return;
      if (verdictsAny[homeName].home && verdictsAny[homeName].other) answer.unsureAny.push(homeName);
      else if (verdictsAny[homeName].home) answer.homesAny.push(homeName);
    });
    answer.reached = vias.length > 0;
    if (answer.deciders.length === 1 && winners.every(function (x) { return x.who !== null; })) {
      answer.decider = answer.deciders[0];
      if (vias.length) answer.via = vias[0];
    }
    return answer;
  }
  // Which declaration decides each of ``properties`` for ``el``, by
  // `decideFrom`, for the capture (`decidingSideRules`), which asks while it
  // holds the document at rest (`holdAtRest`): one
  // `property<TAB>decider<TAB>conditions<TAB>homes<TAB>deciders<TAB>via<TAB>undecided<TAB>unsure<TAB>homesAny<TAB>unsureAny<TAB>decidersAny`
  // line per property with an answer, lists separated by U+001F. A property
  // no rule, inline style or animation declares, or whose answer is unsound
  // (a document sheet that cannot be read, a declaring block that cannot be
  // judged, an element inside a shadow tree, a deciding rule matched only
  // in a state not held at rest) has no line. Read into
  // `PropertyInfo.cascadeDecider` and the fields after it.
  window.__isonimCascadeAnswers = function (el, properties) {
    var lines = [];
    try {
      var walk = cascadeCandidates(el);
      if (walk.unread || el.getRootNode() !== document) return '';
      walk.flow = elementFlow(el);
      for (var i = 0; i < properties.length; i++) {
        var property = properties[i];
        var answer = decideFrom(walk, el, property);
        if (!answer) continue;
        lines.push([property, answer.decider, answer.conditions.join('\u001f'),
          answer.homes.join('\u001f'), answer.deciders.join('\u001f'), answer.via,
          answer.undecided, answer.unsure.join('\u001f'), answer.homesAny.join('\u001f'),
          answer.unsureAny.join('\u001f'), answer.decidersAny.join('\u001f')].map(function (field) {
            return String(field).replace(/[\t\n]/g, ' ');
          }).join('\t'));
      }
    } catch (e) {
      return '';
    }
    return lines.join('\n');
  };
  function governingRule(el, property) {
    var resolved = resolveRule(el, property, false);
    return resolved.sound ? resolved.rule : null;
  }
  // The name a writer gives the rule it writes (`WorkspaceRuleDeclarations.
  // rule`, as the capture names a rule in `PropertyInfo.decidingRule`): its
  // at-rule conditions and selector, whitespace collapsed.
  // While the preview bridge's capture holds the document at rest, a rule
  // whose selector names a user state carries its at-rest form; it is still
  // named, and judged, by the selector as written.
  function authoredSelector(rule) {
    var kept = window.__isonimRestingSelectorMap && window.__isonimRestingSelectorMap.get(rule);
    return typeof kept === 'string' ? kept : rule.selectorText;
  }
  function ruleIdentity(rule) {
    var parts = [authoredSelector(rule)];
    for (var parent = rule.parentRule; parent; parent = parent.parentRule) {
      var kind = parent.constructor && parent.constructor.name;
      if (kind === 'CSSMediaRule') parts.unshift('@media ' + parent.conditionText);
      else if (kind === 'CSSSupportsRule') parts.unshift('@supports ' + parent.conditionText);
      else if (kind === 'CSSContainerRule') parts.unshift('@container ' + parent.conditionText);
      else if (kind === 'CSSLayerBlockRule') parts.unshift('@layer ' + parent.name);
      else if (kind === 'CSSScopeRule') parts.unshift('@scope (' + (parent.start || '') + ')' +
        (parent.end ? ' to (' + parent.end + ')' : ''));
      else if (kind === 'CSSStyleRule') parts.unshift(authoredSelector(parent));
      else parts.unshift('@' + (kind || 'unknown'));
    }
    return parts.join(' ').replace(/\s+/g, ' ').trim();
  }
  window.__isonimRuleIdentity = ruleIdentity;
  // The one rule named ``name`` that styles ``el``, or null when there is
  // none, or more than one rule carries the name.
  function namedRule(el, name) {
    var found = [];
    function visit(rules) {
      for (var i = 0; i < rules.length; i++) {
        var rule = rules[i];
        if (rule.type === CSSRule.STYLE_RULE && ruleIdentity(rule) === name) found.push(rule);
        if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules);
      }
    }
    var sheets = [].slice.call(document.styleSheets).concat(document.adoptedStyleSheets || []);
    for (var s = 0; s < sheets.length; s++) {
      if (isEditorSheet(sheets[s])) continue;
      var rules = null;
      try { rules = sheets[s].cssRules; } catch (e) { continue; }
      visit(rules);
    }
    if (found.length !== 1) return null;
    var rule = found[0];
    if (rule.parentRule && rule.parentRule.type === CSSRule.STYLE_RULE) return null;
    try { return el.matches(rule.selectorText) ? rule : null; } catch (e) { return null; }
  }

  // A removal, recorded so a frame rebuilt from a document that predates it
  // removes the same declaration again (`applyPreviewStyle` keeps the record):
  // the rule it was removed from, named and counted among the rules carrying
  // that name in document order, or 'inline' for the element's own style.
  // Replayed only there: re-resolving the deciding rule after the removal
  // would find a lower rule and remove a declaration nothing removed.
  function styleRulesNamed(name) {
    var found = [];
    function visit(rules) {
      for (var i = 0; i < rules.length; i++) {
        var rule = rules[i];
        if (rule.type === CSSRule.STYLE_RULE && ruleIdentity(rule) === name) found.push(rule);
        if (rule.cssRules && rule.cssRules.length) visit(rule.cssRules);
      }
    }
    var sheets = [].slice.call(document.styleSheets).concat(document.adoptedStyleSheets || []);
    for (var s = 0; s < sheets.length; s++) {
      if (isEditorSheet(sheets[s])) continue;
      var rules = null;
      try { rules = sheets[s].cssRules; } catch (e) { continue; }
      visit(rules);
    }
    return found;
  }
  // A token's removal (``variable``) is made in the variable's own
  // declaration -- the rule that declares it, or the root element's style --
  // not in the element's: the place names it, and the replay removes the
  // variable there, not the property the record is kept under.
  function removalPlace(el, style, rule, variable) {
    if (variable) {
      if (style === document.documentElement.style)
        return JSON.stringify({ root: true, variable: variable });
      if (!rule) return '';
    } else {
      if (style === el.style) return 'inline';
      if (!rule) return '';
    }
    var name = ruleIdentity(rule);
    var same = styleRulesNamed(name);
    var index = same.indexOf(rule);
    if (index < 0) return '';
    var at = { name: name, index: index, count: same.length };
    if (variable) at.variable = variable;
    return JSON.stringify(at);
  }
  function removeAtPlace(id, path, property, place) {
    var el = elementFor(id, path);
    if (!el) return false;
    if (place === 'inline') { el.style.removeProperty(property); return true; }
    var at = null;
    try { at = JSON.parse(place); } catch (e) { return false; }
    if (!at) return false;
    // A token's removal is replayed on the variable (`removalPlace`).
    var removed = at.variable ? String(at.variable) : property;
    if (at.root) { document.documentElement.style.removeProperty(removed); return true; }
    var same = styleRulesNamed(String(at.name));
    // The document has the rules the removal saw, or it is not that document.
    // Assumed, not checked: a document with the same number of rules by
    // that name has them in the same order. The documents a record is
    // replayed into are the preview's own document before and after the
    // edits this session made, none of which reorders rules; a project
    // rebuild that did would be the write's reload, which forgets the
    // records (`previewSourceCaughtUp`).
    if (same.length !== at.count || !same[at.index]) return false;
    same[at.index].style.removeProperty(removed);
    return true;
  }
  var lastRemoval = '';
  window.__isonimLastRemoval = function () { return lastRemoval; };

  // A normal inline declaration cannot win against an active important rule.
  // Local edits must refuse that owner instead of mutating its shared rule.
  // This scans important precedence only, independently of `resolveRule`.
  window.__isonimLocalDeclarationRefusal = function (id, path, property) {
    // A document a read at rest left changed (`markPageChanged` in the
    // bridge) decides nothing from its rules.
    if (window.__isonimPreviewChanged) return String(window.__isonimPreviewChanged);
    var el = null;
    if (id) el = document.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]');
    if (!el && path) { try { el = document.querySelector(path); } catch (e) {} }
    if (!el) return '';
    var names = [property].concat(SHORTHANDS[property] || []);
    if (!names.some(function (name) { return el.style.getPropertyValue(name) !== ''; })) return '';
    if (names.some(function (name) { return el.style.getPropertyPriority(name) === 'important'; })) return '';
    function important(rules) {
      for (var i = 0; i < rules.length; i++) {
        var rule = rules[i];
        if (rule.type === CSSRule.MEDIA_RULE) {
          if (matchMedia(rule.conditionText).matches && important(rule.cssRules)) return true;
        } else if (rule.type === CSSRule.SUPPORTS_RULE) {
          if (CSS.supports(rule.conditionText) && important(rule.cssRules)) return true;
        } else if (isInterface(rule, 'CSSLayerBlockRule')) {
          if (important(rule.cssRules)) return true;
        } else if (rule.type === CSSRule.STYLE_RULE && rule.selectorText) {
          var matches = false;
          try { matches = el.matches(rule.selectorText); } catch (e) {}
          if (matches && names.some(function (name) {
            return rule.style.getPropertyPriority(name) === 'important';
          })) return true;
        }
      }
      return false;
    }
    for (var i = 0; i < document.styleSheets.length; i++) {
      var sheet = document.styleSheets[i], owner = sheet.ownerNode;
      if (sheet.disabled || (owner && owner.id && owner.id.indexOf('isonim-editor') === 0)) continue;
      if (sheet.media.mediaText && !matchMedia(sheet.media.mediaText).matches) continue;
      try { if (important(sheet.cssRules)) return 'Read-only: an important stylesheet declaration overrides this inline value; local editing is unavailable.'; } catch (e) {}
    }
    return '';
  };

  // A responsive override: the element's rule repeated inside the `@media`
  // block `condition` names (an editor `ResponsiveBreakpoint.condition`, the
  // verbatim prelude). The rule the cascade uses outside any breakpoint names
  // the selector; the block and the rule are found by their text, and are
  // added to that rule's stylesheet when it has neither.
  function overrideRule(el, property, condition, create) {
    var wanted = String(condition || '').replace(/^\s*@media\s*/i, '').replace(/\s+/g, '');
    if (!wanted) return null;
    var base = governingRule(el, property);
    if (!base || !base.selectorText || !base.parentStyleSheet) return null;
    var selector = base.selectorText;
    var sheet = base.parentStyleSheet;
    var media = null;
    for (var i = 0; i < sheet.cssRules.length; i++) {
      var rule = sheet.cssRules[i];
      if (rule.type === CSSRule.MEDIA_RULE &&
          String(rule.conditionText || rule.media.mediaText).replace(/\s+/g, '') === wanted) {
        media = rule;
      }
    }
    if (!media) {
      if (!create) return null;
      try {
        var at = sheet.insertRule('@media ' + condition.replace(/^\s*@media\s*/i, '') + ' {}',
                                  sheet.cssRules.length);
        media = sheet.cssRules[at];
      } catch (e) { return null; }
    }
    for (var j = 0; j < media.cssRules.length; j++) {
      var inner = media.cssRules[j];
      if (inner.type === CSSRule.STYLE_RULE && inner.selectorText === selector) return inner;
    }
    if (!create) return null;
    try {
      var k = media.insertRule(selector + ' {}', media.cssRules.length);
      return media.cssRules[k];
    } catch (e) { return null; }
  }
  function elementFor(id, path) {
    var el = null;
    if (id) el = document.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]');
    if (!el && path) { try { el = document.querySelector(path); } catch (e) {} }
    return el;
  }
  // Whether ``name`` is a property this browser's CSS knows, custom
  // properties included. Every property takes a CSS-wide keyword
  // (https://www.w3.org/TR/css-values-4/#common-keywords), so `CSS.supports`
  // with `initial` answers for the name alone
  // (https://www.w3.org/TR/css-conditional-3/#the-css-namespace).
  function cssProperty(name) {
    try { return CSS.supports(String(name), 'initial'); } catch (e) { return false; }
  }
  window.__isonimOverrideValue = function (id, path, property, condition) {
    if (window.__isonimPreviewChanged) return '';
    var el = elementFor(id, path);
    if (!el || !property) return '';
    var rule = overrideRule(el, property, condition, false);
    return rule ? rule.style.getPropertyValue(property).trim() : '';
  };

  // Sets ``property`` to ``value`` where the edit is written, and says
  // whether it could: false leaves the preview as it was (see `applyPreviewStyle`:
  // the write's own reload then shows the result).
  //
  // ``rule``, when the editor knows it, names the rule the project's writer
  // writes (`WorkspaceRuleDeclarations.rule`): a shared edit is shown there, so
  // the preview renders what the write will, whichever rule the cascade
  // uses -- a rule another, more specific or more important rule overrides
  // shows no change, as the written file will not. Otherwise the declaration
  // goes to the rule the cascade uses (`resolveRule`), and nowhere when that
  // cannot be told soundly.
  //
  // A name that is not a CSS property -- the inline text gesture's `text`,
  // which an undo or redo of that gesture sends here -- is never set, and
  // says so. `setProperty` and `removeProperty` ignore an unknown name
  // without an error, so the rule found for it would "take" a value nothing
  // renders; reported as shown, the editor took the preview to be current
  // and the write skipped the reload that alone can show the source's text.
  function setDeclaration(id, path, property, value, scope, condition, rule) {
    if (!property || !cssProperty(property)) return false;
    if (condition) {
      var target = elementFor(id, path);
      if (!target) return false;
      var holder = overrideRule(target, property, condition, value !== '');
      if (!holder) return value === '';
      if (value === '') holder.style.removeProperty(property);
      else holder.style.setProperty(property, value);
      return true;
    }
    // Id first, DOM path second. On a freshly loaded document there are no
    // ids at all -- the scene-graph walk stamps them lazily and has not run
    // yet -- so the path is the only handle that works before the first paint,
    // which is the moment that matters here.
    var el = null;
    if (id) {
      el = document.querySelector(
        '[data-isonim-element-id="' + CSS.escape(id) + '"]');
    }
    if (!el && path) {
      try { el = document.querySelector(path); } catch (e) {}
    }
    if (!el) return false;
    var local = !scope || scope === 'sskLocalInstance';
    var tokenScope = scope === 'sskComponentToken' || scope === 'sskSemanticToken' ||
      scope === 'sskGlobalPrimitiveToken';
    if (local && window.__isonimLocalDeclarationRefusal(id, path, property)) return false;
    function priority(style) {
      var names = [property].concat(SHORTHANDS[property] || []);
      for (var i = 0; i < names.length; i++) {
        if (style.getPropertyPriority(names[i]) === 'important') return 'important';
      }
      return '';
    }
    function hasDeclaration(style) {
      var names = [property].concat(SHORTHANDS[property] || []);
      return names.some(function (name) { return style.getPropertyValue(name) !== ''; });
    }
    var style = null, verify = false, owner = null, tokenTarget = '';
    // What the element renders for the edited property (its longhands for a
    // shorthand), read to verify an edit that a sheet the resolver could not
    // read might override.
    var watched = LONGHANDS[property] || [property];
    // A local edit of the winning inline owner must not change a discarded
    // lower rule or siblings. Retain its priority; never manufacture important.
    // An important stylesheet declaration still outranks normal inline style.
    if (local && hasDeclaration(el.style)) {
      style = el.style;
    } else if (tokenScope && /^var\(\s*(--[\w-]+)(?:\s*,[^)]*)?\s*\)$/.test(
        el.style.getPropertyValue(property).trim())) {
      // A token edit through an inline `var()` use-site: the inline style is
      // read only for the variable it names, whose declaration is edited.
      style = el.style;
    } else {
      if (!local && !tokenScope && rule) {
        // The writer named its rule. Shown there or not at all: any other
        // rule may be one the write does not touch.
        var written = namedRule(el, String(rule));
        if (!written) return false;
        style = written.style;
        owner = written;
        // A rule that holds declarations after a nested rule
        // (`CSSNestedDeclarations`, CSS Nesting 1) keeps them in blocks of
        // their own: the edit goes where the writer makes it, in the block
        // holding the property's own declaration, or, where none does,
        // after the rule's last declaration -- in its last block.
        var blocks = [written.style];
        for (var b = 0; written.cssRules && b < written.cssRules.length; b++) {
          var part = written.cssRules[b];
          if (part.style && part.selectorText === undefined && !part.cssRules) blocks.push(part.style);
        }
        if (blocks.length > 1) {
          style = blocks[blocks.length - 1];
          for (var k = blocks.length - 1; k >= 0; k--) {
            if (blocks[k].getPropertyValue(property) !== '') { style = blocks[k]; break; }
          }
        }
      } else {
        var resolved = resolveRule(el, property, !local);
        if (!resolved.sound) return false;
        style = resolved.rule ? resolved.rule.style : el.style;
        owner = resolved.rule || null;
        // A sheet that could not be read may decide the property: shown only
        // if the element is then seen to render it (`verify`).
        if (resolved.unread && resolved.rule) verify = true;
      }
    }
    // Token edits retain their var() use-sites, including inline references.
    // Resolve the directly referenced root declaration rather than detaching
    // the selected element from the binding. Other shared scopes keep their
    // stylesheet declaration owner.
    if (tokenScope) {
      var declared = el.style.getPropertyValue(property) || style.getPropertyValue(property);
      var token = /^var\(\s*(--[\w-]+)(?:\s*,[^)]*)?\s*\)$/.exec(declared.trim());
      if (token) {
        property = token[1];
        tokenTarget = property;
        var tokenRule = resolveRule(document.documentElement, property, false);
        if (!tokenRule.sound) return false;
        style = tokenRule.rule ? tokenRule.rule.style : document.documentElement.style;
        owner = tokenRule.rule || null;
        if (tokenRule.unread && tokenRule.rule) verify = true;
      }
    }
    var importance = priority(style);
    // A value may name its own priority (a shorthand side the source
    // declares `!important`, re-applied after its shorthand).
    var stated = /\s*!\s*important\s*$/i;
    if (stated.test(value)) {
      value = value.replace(stated, '');
      importance = 'important';
    }
    var saved = null, before = null, running = null;
    if (verify) {
      // Put back by its text, so only a block that survives being re-read from
      // its own text is touched.
      if (!roundTrips(style)) return false;
      saved = style.cssText;
      before = rendered(el, watched);
      running = el.getAnimations ? el.getAnimations() : [];
    }
    if (value === '') style.removeProperty(property);
    else style.setProperty(property, value, importance);
    if (verify) {
      var after = rendered(el, watched);
      var moved = after.some(function (v, i) { return v !== before[i]; });
      // A transition the edit started reads its start value: it moved.
      if (!moved && el.getAnimations) {
        moved = el.getAnimations().some(function (animation) {
          return running.indexOf(animation) < 0 && animation.transitionProperty &&
            (watched.indexOf(animation.transitionProperty) >= 0 ||
             animation.transitionProperty === property || animation.transitionProperty === 'all');
        });
      }
      if (!moved) {
        style.cssText = saved;
        rendered(el, watched);
        return false;
      }
    }
    // Where the removal was made, for its record (`removalPlace`): a token's
    // removal at the variable's declaration.
    if (value === '') lastRemoval = removalPlace(el, style, owner, tokenTarget);
    return true;
  }
  // ``removedFrom``: a recorded removal (`removalPlace`), replayed where it
  // was made and nowhere else.
  window.__isonimSetDeclaration = function (id, path, property, value, scope, condition, rule, removedFrom) {
    lastRemoval = '';
    // A document a read at rest left changed resolves no rule: nothing is
    // shown, so the editor reloads the preview after the write.
    if (window.__isonimPreviewChanged) return false;
    var shown = (value === '' && !condition && removedFrom)
      ? removeAtPlace(id, path, property, String(removedFrom))
      : setDeclaration(id, path, property, value, scope, condition, rule) === true;
    // The editor's own frame script listens (a canvas drag's release keeps
    // its preview while the edit it committed could not be shown).
    try {
      if (typeof window.__isonimDeclarationOutcome === 'function') {
        window.__isonimDeclarationOutcome(property, shown, rule || '', condition || '',
          [property].concat(LONGHANDS[property] || [], SHORTHANDS[property] || []));
      }
    } catch (e) {}
    return shown;
  };
  function rendered(el, names) {
    var computed = getComputedStyle(el);
    return names.map(function (name) { return computed.getPropertyValue(name); });
  }
  function blockText(style) {
    var longhands = [];
    for (var i = 0; i < style.length; i++) {
      longhands.push(style[i] + ':' + style.getPropertyValue(style[i]) + '!' +
        style.getPropertyPriority(style[i]));
    }
    return style.cssText + '\n' + longhands.join(';');
  }
  function roundTrips(style) {
    try {
      var scratch = new CSSStyleSheet();
      scratch.replaceSync('x{' + style.cssText + '}');
      return blockText(scratch.cssRules[0].style) === blockText(style);
    } catch (e) { return false; }
  }

  // The re-apply deliberately does NOT happen here, only the definition.
  //
  // This script sits at the end of `<head>`, so the body has not been parsed
  // yet and there is no element to resolve -- by stamped id or by DOM path,
  // both come back null. An earlier version tried it here and the preview
  // still flashed the previous value, which read as the re-apply being broken
  // rather than impossible. It runs from the bridge instead, at the end of
  // `<body>`, where the elements exist and the parser has not painted yet.
})();
</script>
"""
  # Injected FIRST, before anything of the page's: the hook that keeps the
  # shadow roots the page attaches in `closed` mode, so the cascade
  # resolver can read a closed tree's `:host` and `::slotted()` rules
  # (`closedRootOf`), the capture can hold them at rest (`userStateRules`)
  # and put back the scroll offsets inside it (`hostedShadowRoot`). A
  # closed root is `null` to page script once attached; only a hook in
  # place before the page's own scripts run sees it. It wraps
  # `Element.prototype.attachShadow` with the same name, arity and property
  # attributes, returns the root the page asked for unchanged, and keeps
  # each closed one by its host in a `WeakMap` (a host the page drops is
  # not kept alive).
  #
  # Not only this frame's: a node of the preview document can carry the
  # prototype of the frame above it (the editor reached it before the
  # preview's own scripts had run, and Chromium created its wrapper in the
  # editor's realm), and the page's `node.attachShadow(...)` then calls that
  # realm's `attachShadow`, which this frame's wrapper never sees -- the
  # closed root was then missed now and again, and its `:host(:hover)` rule
  # read hovered. So the same wrapper is put on the
  # `attachShadow` of every same-origin frame above it, once per realm (a
  # marked wrapper is not wrapped again); a root is kept by the preview
  # document its host is in (the host's `ownerDocument.defaultView`), so an
  # attach in the editor's own document keeps nothing, and one through the
  # editor's wrapper after the preview is reloaded is kept by the new
  # preview. The wrapper of a frame above is made in that frame's realm
  # (from its own `Function`) and refers to nothing of the preview that made
  # it, so a reloaded preview is not kept alive by the editor's wrapper;
  # the preview's own is a plain function of its realm.
  # Under a content security policy that refuses `eval` (`script-src`
  # without `'unsafe-eval'`, which a srcdoc preview inherits from the editor
  # too), the frames above stay unwrapped and the race above can recur; the
  # preview's own realm is still wrapped.
  #
  # It is observable in the preview document and the editor's frames
  # above it, and nowhere else (the project's files are untouched):
  # `Function.prototype.toString` of their `attachShadow` shows the
  # wrapper's source, not `[native code]`; and the getter the editor's
  # scripts read is a non-enumerable, read-only property of the preview's
  # `window` keyed by the registered symbol
  # `Symbol.for('isonim.editor.closedShadowRoot')` (with the keeper,
  # `Symbol.for('isonim.editor.keepClosedShadowRoot')`) -- no named global,
  # but a page script that asks the symbol registry for that key can read
  # the closed root of any host. Not seen: a root the HTML parser attaches
  # from a declarative `<template shadowrootmode="closed">` (or
  # `setHTMLUnsafe`, `parseHTMLUnsafe`), and one attached through the
  # `attachShadow` of a realm that is neither this frame nor one above it
  # (an iframe's `Element.prototype.attachShadow.call`).
  const closedShadowHook = """
<script>
(function () {
  var key = Symbol.for('isonim.editor.closedShadowRoot');
  var keep = Symbol.for('isonim.editor.keepClosedShadowRoot');
  if (window[key] || typeof Element === 'undefined') return;
  var roots = new WeakMap();
  Object.defineProperty(window, keep, { value: function (host, root) {
    try { roots.set(host, root); } catch (e) {}
  } });
  Object.defineProperty(window, key, { value: function (host) {
    try { return roots.get(host) || null; } catch (e) { return null; }
  } });
  var wrap = function (realm) {
    try {
      var proto = realm.Element && realm.Element.prototype;
      var descriptor = proto && Object.getOwnPropertyDescriptor(proto, 'attachShadow');
      if (!descriptor || typeof descriptor.value !== 'function' || descriptor.value[keep]) return;
      var attach = descriptor.value;
      var source = 'return ({ attachShadow(init) {' +
        ' var root = attach.apply(this, arguments);' +
        ' try { if (root && root.mode === "closed") {' +
        ' var view = this.ownerDocument && this.ownerDocument.defaultView;' +
        ' var record = view && view[keep];' +
        ' if (typeof record === "function") record(this, root); } } catch (e) {}' +
        ' return root; } }).attachShadow;';
      var wrapper = null;
      if (realm === window) {
        // This preview's own realm: a function of this realm, which lives as
        // long as it does (and needs no `eval`, which a content security
        // policy without `unsafe-eval` refuses).
        wrapper = ({ attachShadow(init) {
          var root = attach.apply(this, arguments);
          try {
            if (root && root.mode === 'closed') {
              var view = this.ownerDocument && this.ownerDocument.defaultView;
              var record = view && view[keep];
              if (typeof record === 'function') record(this, root);
            }
          } catch (e) {}
          return root;
        } }).attachShadow;
      } else {
        // A frame above: made in that realm, from its own `Function`, so it
        // refers to nothing of this preview, which the editor outlives
        // (every write reloads the preview). Where `Function` is refused (a
        // policy without `unsafe-eval`), that frame stays unwrapped.
        try { wrapper = realm.Function('attach', 'keep', source)(attach, keep); } catch (e) {}
      }
      if (!wrapper) return;
      descriptor.value = wrapper;
      Object.defineProperty(descriptor.value, keep, { value: true });
      Object.defineProperty(proto, 'attachShadow', descriptor);
    } catch (e) {}
  };
  for (var realm = window; ; realm = realm.parent) {
    wrap(realm);
    try { if (realm === realm.parent) break; } catch (e) { break; }
  }
})();
</script>
"""
  var withRuntime = documentHtml
  let headClose = documentHtml.find("</head>")
  if headClose >= 0:
    withRuntime = documentHtml[0 ..< headClose] & declarationRuntime &
      documentHtml[headClose .. ^1]
  let hookAt = withRuntime.firstScriptPosition()
  withRuntime = withRuntime[0 ..< hookAt] & closedShadowHook & withRuntime[hookAt .. ^1]

  let closing = withRuntime.rfind("</body>")
  if closing >= 0:
    withRuntime[0 ..< closing] & injected & withRuntime[closing .. ^1]
  else:
    withRuntime & injected


proc ownPreviewSelectionRestore[E](frame: E) =
  ## Bind once to the frame-construction owner, never the shorter selection
  ## computation. Each selection replaces the request, not its cleanup owner.
  when isDomViewHost(E):
    let lifetimeOwner = getOwner()
    var cleanupLifetime: proc()
    {.emit: ["""
      (function () {
        const frame = """, frame, """;
        frame.__isonimSelectionRestoreLifetime?.dispose();
        const lifetime = { disposed: false, owner: """, lifetimeOwner, """, dispose: () => {
          lifetime.disposed = true;
          if (frame.__isonimSelectionRestore?.lifetime === lifetime)
            frame.__isonimSelectionRestore.cancel();
        }};
        frame.__isonimSelectionRestoreLifetime = lifetime;
        """, cleanupLifetime, """ = lifetime.dispose;
      })();
    """].}
    onCleanup(cleanupLifetime)
  else:
    discard frame

proc installPreviewSelectionBridge*[R, E](r: R; frame: E; vm: EditorVM) =
  when isDomViewHost(E):
    ownPreviewSelectionRestore(frame)
    ownViewResources(frame)
    let selectFromBrowser = proc(elementId, sourceKey, schemaKey, tag, testId,
        className, role, elementPath, ancestry, ancestorIds, sourceFile,
        sourceLine, display, position, backgroundColor,
        color, padding, margin, width, height, borderRadius, borderWidth,
        borderStyle, borderColor, fontSize, fontWeight, lineHeight, boxShadow,
        opacity, rectWidth, rectHeight, textContent, layerTreeJson,
        styleBindings, computedStyles, sideRules: cstring; again: bool): bool =
      let line =
        try: parseInt($sourceLine)
        except ValueError: 0
      let element = previewDomElementRef(
        vm.preview.current.val.metadata,
        $tag,
        $testId,
        $className,
        $role,
        $elementPath,
        $ancestry,
        $sourceFile,
        line,
        $display,
        $position,
        $backgroundColor,
        $color,
        $padding,
        $margin,
        $width,
        $height,
        $borderRadius,
        $borderWidth,
        $borderStyle,
        $borderColor,
        $fontSize,
        $fontWeight,
        $lineHeight,
        $boxShadow,
        $opacity,
        $rectWidth,
        $rectHeight,
        $textContent,
        $elementId,
        $sourceKey,
        $schemaKey,
        $ancestorIds,
        $layerTreeJson,
        $styleBindings,
        $computedStyles,
        $sideRules)
      # The selection read again (`openReread`): only its values are new.
      if again: return vm.refreshInspectorSelection(element)
      result = true
      # SGR: selecting does NOT republish the tree. `selectInspectorElement`
      # re-flags the rows the scene-graph reader already published, which is
      # the same tree walked from the same source. Publishing a second one
      # here is what let a click in the preview replace a complete tree with
      # a differently-built one whose ids the panel's expansion state did not
      # recognise -- the panel collapsed to its top-level rows on every click.
      # The payload is still carried: `previewDomElementRef` reads it for the
      # selection's ancestor chain.
      discard vm.selectInspectorElement(element)
      if ($backgroundColor).len > 0 and ($backgroundColor) != "rgba(0, 0, 0, 0)":
        vm.inspector.activeSection.val = isFill
      elif ($padding).len > 0 or ($margin).len > 0:
        vm.inspector.activeSection.val = isSpacing
      else:
        vm.inspector.activeSection.val = isLayout
    # What the read left out, and how to read again (`openReread`).
    let selectionKey = proc(): string =
      let story = vm.selectedStory.val
      story.group & " / " & story.name & " / " &
        vm.inspector.selectedElement.inPlace.id
    let selectionRead = proc(whole, ends: bool; endsIn: float;
        read, blocked: proc(): bool {.closure.};
        watch: proc(changed: proc() {.closure.}) {.closure.};
        release: proc() {.closure.};
        listen: proc(ended, gone: proc() {.closure.}) {.closure.}) =
      let source = RereadSource(read: read, watch: watch, release: release,
        blocked: proc(): bool = blocked() or vm.previewReadAwaitsCommit())
      listen(proc() = vm.inspector.reread.animationsEnded(source),
        proc() = vm.inspector.reread.stop(source))
      vm.inspector.reread.noteRead(untrack(selectionKey), source,
        if whole: roWhole elif ends: roEnds else: roStays, endsIn)
    createRenderEffect proc() =
      let selection = selectionKey()
      untrack(proc() = vm.inspector.reread.selectionIs(selection))
    # Read again, where no read's element is left to read: here, for every
    # view that shows a preview, since each installs this bridge.
    var unwatch: proc() {.closure.} = nil
    let lookUp = RereadSource(
      blocked: proc(): bool =
        var open = false
        {.emit: [open, " = !!(", frame, ".getClientRects().length && ",
          frame, ".contentWindow?.__isonimSomethingOpen?.());"].}
        open or vm.previewReadAwaitsCommit(),
      watch: proc(changed: proc() {.closure.}) =
        {.emit: [unwatch, " = (", frame, ".getClientRects().length && ",
          frame, ".contentWindow?.__isonimWatchOpen?.(", changed, ")) || null;"].},
      release: proc() =
        if unwatch != nil: unwatch()
        unwatch = nil,
      read: proc(): bool =
        let id = untrack(proc(): string = vm.inspector.selectedElement.val.id)
        var found = false
        {.emit: [found, """ = (function (frame, id) {
          if (!id || !frame.isConnected || !frame.getClientRects().length) return false;
          try { return !!frame.contentWindow?.__isonimRestoreSelection?.(id); }
          catch (error) { return false; }
        })(""", frame, ", ", id.cstring, ");"].}
        found)
    vm.inspector.reread.addLookUp(lookUp)
    onCleanup(proc() = vm.inspector.reread.removeLookUp(lookUp))
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-element-selected', function (event) {
          const d = event.detail || {};
          const w = """, selectFromBrowser,
        """(
            d.elementId || '', d.sourceKey || '', d.schemaKey || '',
            d.tag || '', d.testId || '', d.className || '', d.role || '',
            d.elementPath || '', d.ancestry || '', d.ancestorIds || '',
            d.sourceFile || '',
            String(d.sourceLine || ''), d.display || '', d.position || '',
            d.backgroundColor || '', d.color || '', d.padding || '',
            d.margin || '', d.width || '', d.height || '',
            d.borderRadius || '', d.borderWidth || '', d.borderStyle || '',
            d.borderColor || '', d.fontSize || '', d.fontWeight || '',
            d.lineHeight || '', d.boxShadow || '', d.opacity || '',
            d.rectWidth || '', d.rectHeight || '', d.textContent || '',
            d.layerTree || '', d.styleBindings || '',
            d.computedStyles || '', d.sideRules || '', !!d.again
          ) ? d.wait : null;
          if (w) """, selectionRead, """(w.whole, w.ends, w.endsIn, w.read, w.blocked,
            w.watch, w.release, w.listen);
      });
    """].}

    # SGR: there is no `isonim-preview-layer-tree` listener any more. The
    # preview used to publish its own tree here and the parent-side reader in
    # `shell.nim` published another; the panel showed whichever arrived last.
    # The reader is the single producer now, in every mode.

    let clearFromBrowser = proc() =
      vm.clearInspectorSelection()
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-selection-cleared', function () {
          """, clearFromBrowser, """();
      });
    """].}

    # A read at rest that could not put the preview back, or was refused
    # because an earlier one could not (`reportCaptureFault` in the bridge),
    # is shown in the status bar (`previewCaptureFault`); the document that
    # replaces the one that reported it withdraws the report.
    let captureFaultFromBrowser = proc(withdrawn: bool; action, element,
        earlier, rules, others, scrolls: cstring; refused: bool) =
      if withdrawn:
        # Withdrawn, not dismissed: the changed document is gone, so reads
        # are no longer refused (`previewRefusesReads`).
        vm.withdrawPreviewCaptureFault()
        return
      proc items(joined: cstring): seq[string] =
        if joined.len == 0: @[] else: ($joined).split('\x1f')
      vm.reportPreviewCaptureFault(PreviewCaptureFault(
        action:
          case $action
          of "drag": pcaDrag
          of "command": pcaCommand
          else: pcaSelect,
        element: $element, earlier: $earlier, rules: items(rules),
        others: items(others), scrolls: items(scrolls), refused: refused))
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-capture-fault', function (event) {
          const d = event.detail || {};
          const joined = (list) => Array.isArray(list) ? list.map(String).join('\u001f') : '';
          """, captureFaultFromBrowser, """(!!d.withdrawn, String(d.action || ''),
            String(d.element || ''), String(d.earlier || ''), joined(d.rules),
            joined(d.others), joined(d.scrolls), !!d.refused);
      });
    """].}

    let directManipulationFromBrowser = proc(kind, propName, value, oldValue,
        handle, command, sourceKey, measurement: cstring; fromIndex,
        toIndex: int): cstring =
      let opKind =
        case ($kind)
        of "resize": dcokResize
        of "spacing": dcokSpacing
        of "reorder": dcokReorder
        of "inline-text": dcokInlineText
        else: dcokContextCommand
      let contextCommand =
        case ($command)
        of "copy-styles": dcccCopyStyles
        of "paste-styles": dcccPasteStyles
        of "reset": dcccReset
        of "detach": dcccDetach
        of "promote": dcccPromote
        of "create-variant": dcccCreateVariant
        of "wrap": dcccWrap
        of "duplicate": dcccDuplicate
        of "delete": dcccDelete
        of "open-source": dcccOpenSource
        of "ask-ai": dcccAskAi
        else: dcccCopyStyles
      let outcome = vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: opKind,
        property: $propName,
        value: $value,
        oldValue: $oldValue,
        handle: $handle,
        command: contextCommand,
        sourceKey: $sourceKey,
        fromIndex: fromIndex,
        toIndex: toIndex,
        measurement: $measurement))
      # The answer the frame reads on its event: why the commit was refused
      # ("" when it was accepted), so a refused resize or spacing release puts
      # its preview back and shows the reason (`refusedRelease`).
      if outcome.ok: cstring("")
      else:
        var reason = ""
        for d in outcome.diagnostics:
          if d.message.len > 0:
            reason = d.message
            break
        # A command that runs another editor command (Create variant,
        # Duplicate, Delete) says why in its command state.
        if reason.len == 0: reason = outcome.commandState.diagnostic
        if reason.len == 0: reason = "This canvas edit was refused."
        cstring(reason)
    # A native project writes through its worker, from the property's own
    # field (`inspectorSourceCommit`), and the margin and padding handles
    # already commit there through the box model's field pipeline. The
    # width, height and spacing handles do the same: their release commits
    # through the row pipeline of the property they drag
    # (`commitBoxModelField` over that property's `inspectorRowWiring`) --
    # the same scope, act-time refusals, history and native write -- instead
    # of staging a plan nothing in this composition can write. The frame
    # holds its preview until the worker answers (`detail.settle`).
    let nativeCanvasCommit = proc(kind, propName, value: cstring;
        settle: proc(ok, changed: bool; message: cstring)): bool =
      if vm.inspectorSourceCommit == nil: return false
      let property = $propName
      if $kind notin ["resize", "spacing"] or
          property notin ["width", "height", "gap", "padding"]:
        return false
      var disposeWiring: proc()
      var wiring: InspectorRowWiring
      # Detached: the wiring lives until the commit settles, which can be
      # after whatever owner is current here has gone.
      createDetachedRoot proc(dispose: proc()) =
        disposeWiring = dispose
        wiring = inspectorRowWiring(vm, property)
      discard commitBoxModelField(vm, property, wiring, $value,
        proc(outcome: BoxModelCommitOutcome) =
          settle(outcome.ok, outcome.changed, cstring(outcome.message))
          if disposeWiring != nil: disposeWiring())
      true
    # Asked when a spacing drag of uniform padding starts: which sides the
    # shorthand moves, so the drag previews only those, or why it moves none,
    # so the press is refused with that reason (`canvasShorthandSides`).
    let canvasShorthandQuery = proc(property, value: cstring): cstring =
      # `known<US>sides,...<US>refusal`.
      let answer = vm.canvasShorthandSides($property, $value)
      cstring((if answer.known: "1" else: "0") & "\x1f" &
        answer.sides.join(",") & "\x1f" & answer.refusal)
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-direct-manipulation', function (event) {
          const d = event.detail || {};
          if (typeof d.settle === 'function' && """, nativeCanvasCommit, """(
              String(d.kind || ''), String(d.property || ''), String(d.value || ''),
              function (ok, changed, message) {
                try { d.settle(ok, message, changed); } catch (error) {}
              })) {
            d.refused = '';
            d.pending = true;
            return;
          }
          d.refused = """, directManipulationFromBrowser,
        """(
            d.kind || '', d.property || '', d.value || '', d.oldValue || '',
            d.handle || '', d.command || '', d.sourceKey || '',
            d.measurement || '', Number(d.fromIndex || 0),
            Number(d.toIndex || 0)
          );
      });
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-spacing-sides', function (event) {
          const d = event.detail || {};
          try {
            const answer = String(""", canvasShorthandQuery, """(
              String(d.property || ''), String(d.value || ''))).split('\x1f');
            d.refused = answer[2] || '';
            d.sides = answer[0] === '1' ? (answer[1] ? answer[1].split(',') : []) : null;
          } catch (error) {}
      });
    """].}

    # The selection overlay's margin and padding handles (editor spec "Visual
    # box model": "drag handles on canvas for live preview"). The frame draws
    # the handles and previews the drag; what a step means, the fields that
    # show it and the commit on release are `section_box_model`'s, so a drag
    # commits through the box model field's pipeline. Each request is
    # answered on its event (`d.reply`): the property a press drags, the
    # value a move previews, or "" when the drag is over; a release that
    # commits answers "pending" and later calls `settle`.
    let boxDragFromBrowser = proc(phase, handle: cstring; allSides: bool;
        start, dx, dy: float;
        settle: proc(ok: bool; message: cstring) {.closure.}): cstring =
      case $phase
      of "start":
        let refusal = vm.boxCanvasDragRefusal($handle)
        if refusal.len > 0:
          settle(false, cstring(refusal))
          cstring("")
        else:
          cstring(vm.beginBoxCanvasDrag($handle, allSides))
      of "move":
        cstring(vm.moveBoxCanvasDrag(start, dx, dy))
      of "commit":
        let committing = vm.commitBoxCanvasDrag(
          proc(outcome: BoxModelCommitOutcome) =
            settle(outcome.ok, cstring(outcome.message)))
        if committing: cstring("pending") else: cstring("")
      else:
        vm.cancelBoxCanvasDrag()
        cstring("")
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-box-drag', function (event) {
          const d = event.detail || {};
          d.reply = """, boxDragFromBrowser,
        """(
            String(d.phase || ''), String(d.handle || ''), !!d.allSides,
            Number(d.start) || 0, Number(d.dx) || 0, Number(d.dy) || 0,
            function (ok, message) {
              try { if (typeof d.settle === 'function') d.settle(ok, message); } catch (error) {}
            });
      });
    """].}

    let addCommentToPrompt = proc(selector, ancestry, text, domSnapshot,
        screenshotRef: cstring) =
      discard vm.addReviewAnnotation($text, selector = $selector,
        ancestry = $ancestry, domSnapshot = $domSnapshot,
        screenshotRef = $screenshotRef)
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-comment-added', function (event) {
          const d = event.detail || {};
          """, addCommentToPrompt,
        """(d.selector || '', d.ancestry || '', d.text || '', d.domSnapshot || '', d.screenshotRef || '');
      });
    """].}

    # M-EVP-8: bridge for the iframe's vector-symbol dblclick handler.
    let openVectorFromBrowser = proc(symbol, elementPath: cstring) =
      let symName = $symbol
      if symName.len == 0:
        return
      # Resolve the symbol name to a sidebar story. The vector-symbols
      # group exposes one story per symbol — we look up by name.
      for group in vm.sidebar.groups.val:
        if group.kind == skVectorSymbol:
          var idx = 0
          for item in group.items:
            if item.name == symName:
              discard vm.openVectorEditor(StoryRef(
                group: item.group, name: item.name,
                kind: skVectorSymbol, index: idx))
              return
            inc idx
    {.emit: ["""
      globalThis.__isonimPreviewBridge(""", frame, """, 'isonim-preview-vector-edit', function (event) {
          const d = event.detail || {};
          """, openVectorFromBrowser,
        """(d.symbol || '', d.elementPath || '');
      });
    """].}

    {.emit: ["""
      const frame = """, frame,
        """;
      if (frame && !frame.__isonimEditFrameAutoHeightInstalled) {
        frame.__isonimEditFrameAutoHeightInstalled = true;
        const resizeFrame = () => {
          try {
            const doc = frame.contentDocument;
            if (!doc) return;
            const body = doc.body;
            const html = doc.documentElement;
            const height = Math.max(
              body ? body.scrollHeight : 0,
              html ? html.scrollHeight : 0,
              320
            );
            frame.style.height = height + 'px';
          } catch (error) {}
        };
        frame.addEventListener('load', resizeFrame);
        globalThis.__isonimDeferView(frame, resizeFrame, 0);
        globalThis.__isonimViewCleanup(frame, () => frame.removeEventListener('load', resizeFrame));
      }
    """].}

proc restorePreviewSelection*[R, E](r: R; frame: E; id: string;
    isCurrent: proc(): bool) =
  ## One replaceable request belongs to each actual frame. Selection callbacks
  ## can publish another selection, so an obsolete request must never replay.
  when isDomViewHost(E):
    {.emit: ["""
      (function () {
        const frame = """, frame, """;
        const semanticCurrent = """, isCurrent, """;
        const selectedId = Array.isArray(""", id, """)
          ? String.fromCharCode.apply(null, """, id, """) : String(""", id, """ || '');
        if (!frame) return;
        frame.__isonimSelectionRestore?.cancel();
        const lifetime = frame.__isonimSelectionRestoreLifetime;
        if (!selectedId || !lifetime || lifetime.disposed || !semanticCurrent()) return;
        const source = frame.srcdoc;
        let timer = null;
        const request = {
          id: selectedId, lifetime,
          valid: () => frame.__isonimSelectionRestore === request &&
            frame.__isonimSelectionRestoreLifetime === lifetime &&
            !lifetime.disposed && frame.isConnected &&
            frame.srcdoc === source && semanticCurrent(),
          cancel: () => {
            if (timer !== null) clearTimeout(timer);
            timer = null;
            frame.removeEventListener('load', loaded);
            if (frame.__isonimSelectionRestore === request)
              delete frame.__isonimSelectionRestore;
            if (window.__isonimPendingPreviewSelection === request) {
              delete window.__isonimPendingPreviewSelection;
              window.__isonimPendingPreviewSelectionId = '';
            }
          }
        };
        const schedule = () => {
          if (timer !== null) clearTimeout(timer);
          const doc = frame.contentDocument;
          timer = setTimeout(() => {
            timer = null;
            if (!request.valid() || frame.contentDocument !== doc) return;
            try { frame.contentWindow?.__isonimRestoreSelection?.(selectedId); }
            catch (error) {}
          }, 0);
        };
        const loaded = () => {
          if (request.valid()) schedule();
          else request.cancel();
        };
        frame.__isonimSelectionRestore = request;
        window.__isonimPendingPreviewSelection = request;
        window.__isonimPendingPreviewSelectionId = selectedId;
        frame.addEventListener('load', loaded);
        schedule();
      })();
    """].}
  else:
    discard r
    discard frame
    discard id


proc renderComponentEditView*[R, E](r: R; vm: EditorVM): E =
  ## M-EVP-6: per-view inner toolbar (breadcrumb + Edit/Comment/View
  ## mode buttons) and the inner status caption row removed. The
  ## canonical chrome bar (above the view stack) hosts the mode chips
  ## now; the component-edit body starts directly at the editable
  ## preview iframe.
  var projectFrame: E
  var lastSrcdoc = ""
  var lastRestoredSelection = ""
  let mountState = newPreviewMountState()

  let container = ui(r):
    tdiv(class = "editor-preview",
          `data-component-edit` = "true",
          flex = "1", display = "flex",
          min_width = "0", height = "100%",
          background_color = bgBase)

  # The editable preview is sized by the SCREEN-SIZE CHIPS, like the
  # read-only one in page_preview.nim already was.
  #
  # It was not, and the consequence was not cosmetic. The iframe was
  # `width:100%` of whatever the centre column left it -- about 840px -- so
  # Desktop, Laptop, Tablet and Phone all rendered identically, at a width
  # that happens to sit inside this project's `@media (max-width:1080px)`
  # block. The chips looked like they worked because the label changed. Every
  # responsive rule was permanently in its compact state and there was no way
  # to see, or edit, the wide one.
  #
  # Three nested elements, each with one job:
  #   * `scrollHost` -- the scrollable, padded area the frame sits in.
  #   * `fitHost`    -- carries the scale transform, so a 1440px viewport is
  #                     legible inside an 840px column instead of demanding a
  #                     horizontal scrollbar.
  #   * `deviceFrame`-- the viewport itself, at its true CSS width. The iframe
  #                     fills it, so the page inside is laid out at the
  #                     viewport's width whatever the transform does visually.
  #
  # Scaling rather than shrinking is what keeps this honest: the iframe's
  # layout width stays 1440 when 1440 is selected, so the media queries the
  # browser evaluates are the ones for 1440. A transform changes how big it
  # looks, never what it computes.
  var scrollHost: E
  var fitHost: E
  var deviceFrame: E
  let preview = ui(r):
    tdiv(flex = "1", display = "flex", flex_direction = "column",
          min_width = "0"):
      tdiv(ref = scrollHost,
            flex = "1", overflow = "auto", background_color = bgPreview,
            padding = "24px",
            # Reserve the scrollbar's width whether or not it is showing.
            #
            # Without this the fit calculation oscillates and the tab locks
            # up. The chain: a taller preview makes this host overflow, the
            # vertical scrollbar appears, `clientWidth` drops by the
            # scrollbar's width, the scale is recomputed smaller, the frame
            # gets shorter, the scrollbar goes away, `clientWidth` grows back
            # -- and round again, forever, via the ResizeObserver below. It
            # needs a content-height change to enter that regime, which is
            # exactly what applying a stylesheet swap does, so it only showed
            # up once the fast path started editing the live preview's CSS.
            scrollbar_gutter = "stable",
            display = "flex", justify_content = "center",
            align_items = "flex-start"):
        tdiv(ref = fitHost,
              position = "relative",
              flex = "0 0 auto"):
          tdiv(ref = deviceFrame,
                position = "absolute", top = "0", left = "0",
                transform_origin = "top left",
                background_color = "#FFFFFF",
                border_radius = "8px",
                overflow = "hidden",
                `data-component-edit-device-frame` = "true"):
            iframe(ref = projectFrame,
              title = "Editable component preview",
              width = "100%",
              height = "480",
              border = "0",
              background_color = "#FFFFFF",
              `data-component-edit-frame` = "true")

  # The rich property inspector now lives in the right sidebar's
  # Manual tab (``shell.nim``), not as a centre-column panel. The
  # component-edit view owns only the editable preview iframe; the
  # ``installPreviewSelectionBridge`` window-event handler still
  # routes ``isonim-preview-element-selected`` from the iframe into
  # ``vm.inspector``, which the sidebar inspector reads reactively.
  r.appendChild(container, preview)

  installPreviewSelectionBridge[R, E](r, projectFrame, vm)

  # Size the viewport, fit it to the column, and report the width the page
  # inside is actually being laid out at.
  #
  # The reported width is `clientWidth`, NOT `getBoundingClientRect().width`:
  # the rect is post-transform, so a scaled-down 1440px viewport would report
  # ~820 and every breakpoint question would be answered for a width the page
  # inside is not using. `clientWidth` is the layout width, which is the one
  # the browser evaluates media queries against.
  when isDomViewHost(E):
    let reportWidth = proc(width: int) =
      if vm.previewRenderedWidth.val != width:
        vm.previewRenderedWidth.val = width

    createRenderEffect proc() =
      let vp = vm.viewport.val
      let width = max(vp.width, 1)
      r.setStyle(deviceFrame, "width", $width & "px")
      r.setStyle(deviceFrame, "min-width", $width & "px")
      r.setAttribute(deviceFrame, "data-preview-viewport-width", $width)
      # A cells-based (TUI) viewport has no pixel width to honour; leave it
      # filling the column rather than rendering an 80px-wide frame.
      if vp.isCells:
        r.setStyle(deviceFrame, "width", "100%")
        r.setStyle(deviceFrame, "min-width", "0")
      # Refit now that the device is its new size. The observer below watches
      # the scroll host, which a width change inside it does not necessarily
      # resize, so waiting for it would leave a 1440px frame unscaled in an
      # 840px column until something else moved.
      when isDomViewHost(E):
        {.emit: ["""
          (function (host) {
            if (host && host.__isonimApplyFit) host.__isonimApplyFit();
          })(""", scrollHost, ");"].}

    {.emit: ["""
      (function (host, fit, frame, device, report) {
        if (!host || host.__isonimViewportFitInstalled) return;
        host.__isonimViewportFitInstalled = true;
        // `device` is absolutely positioned inside `fit`, and `fit` is sized
        // to the SCALED box.
        //
        // The obvious arrangement -- device in normal flow, transform on the
        // wrapper -- does not work, and the way it fails is instructive. A
        // transform does not affect layout, so a 1440px device still claims
        // 1440px of width inside an 850px column. That overflow propagates up
        // the flex chain and squeezes the very element whose width is being
        // measured to compute the scale, so `available` came back as ~344
        // instead of ~850 and everything rendered at a fifth of its size.
        // Taking the device out of flow means nothing ever overflows and the
        // measurement is of the real column.
        //
        // Every write is also guarded by "did this actually change". Without
        // that, `apply` sets a size on `fit`, which resizes `host`, which
        // fires the observer, which calls `apply`: an infinite loop that
        // freezes the tab rather than merely looking wrong.
        let lastScale = null;
        let lastW = null;
        let lastH = null;
        let lastReported = 0;
        // Runaway guard. `scrollbar-gutter: stable` above removes the
        // oscillation this counts, and the counter stays because the failure
        // mode is a frozen tab rather than a visible glitch: a fit that cannot
        // settle must give up and leave the preview slightly wrong, not spin.
        // Reset on every settled frame, so ordinary resizing never trips it.
        let burst = 0;
        let burstFrame = 0;
        host.__isonimFitApplies = 0;
        const apply = function () {
          host.__isonimFitApplies++;
          const frame = Math.floor(performance.now() / 16);
          if (frame === burstFrame) {
            if (++burst > 30) return;
          } else {
            burstFrame = frame;
            burst = 0;
          }
          const style = getComputedStyle(host);
          const padding = parseFloat(style.paddingLeft || '0') +
                          parseFloat(style.paddingRight || '0');
          const available = host.clientWidth - padding;
          const natural = device.clientWidth;
          const naturalH = device.offsetHeight;
          if (!natural || available <= 0) return;
          // Only ever scale DOWN. Blowing a 390px phone up to fill the column
          // would misrepresent it as badly as cropping it.
          // Quantised so sub-pixel jitter cannot produce an endless series of
          // "changed" values that each retrigger the observer.
          const scale = Math.min(1, Math.floor(available / natural * 1000) / 1000);
          if (scale !== lastScale) {
            lastScale = scale;
            device.style.transform = scale < 1 ? 'scale(' + scale + ')' : '';
          }
          const w = Math.round(natural * scale);
          const h = Math.round(naturalH * scale);
          if (w !== lastW) { lastW = w; fit.style.width = w + 'px'; }
          if (h !== lastH) { lastH = h; fit.style.height = h + 'px'; }
          if (natural !== lastReported) {
            lastReported = natural;
            report(natural);
          }
        };
        if (typeof ResizeObserver !== 'undefined') {
          // `host` only. `device` and `fit` are both written to above, so
          // observing either is the shortest path back into the loop.
          const observer = new ResizeObserver(apply);
          observer.observe(host);
          globalThis.__isonimViewCleanup(host, () => observer.disconnect());
        } else {
          window.addEventListener('resize', apply);
          globalThis.__isonimViewCleanup(host, () => window.removeEventListener('resize', apply));
        }
        frame.addEventListener('load', apply);
        globalThis.__isonimViewCleanup(host, () => { frame.removeEventListener('load', apply); delete host.__isonimApplyFit; });
        // The viewport effect calls this after it changes the device width. A
        // polling timer would also work and would be worse: either slower than
        // the change, or still running long after it.
        host.__isonimApplyFit = apply;
        apply();
      })(""", scrollHost, ", ", fitHost, ", ", projectFrame, ", ",
      deviceFrame, ", ", reportWidth, ");"].}

  ownViewResources(scrollHost)

  # Why the selected element is NOT read in the srcdoc effect below.
  #
  # `componentEditPreviewDocument` ignores `selected` entirely whenever the
  # project supplies its own `documentHtml`, which every real project does;
  # the selection only feeds the SYNTHESIZED fallback document. Reading the
  # selection unconditionally therefore made every click rebuild the whole
  # preview document for no change in its bytes -- and on the JS backend a
  # Nim `string` is an array of char codes, so for the grip pilot's 650KB
  # document that meant copying a 650_000-element array several times per
  # click and then comparing two of them element by element. Measured cost:
  # ~1_000_000 `nimCopy` calls and 18-120 seconds of frozen main thread for a
  # single selection, a third of it in GC. Selecting an element is the most
  # common thing anyone does in this editor, so this is the one dependency
  # that had to go.
  #
  # The selection still has to reach the iframe, so it moves to its own
  # effect below, which depends on a memo over the element's `id` alone. That
  # keeps the ElementRef copy to once per selection instead of once per
  # reader, and leaves the 650KB document untouched.
  let selectedElementId = createMemo(proc(): string =
    vm.inspector.selectedElement.val.id)
  # Bumped whenever the iframe is actually reloaded, so the restore effect
  # below re-runs even when the selected id has not changed.
  let srcdocGeneration = createSignal(0)
  var lastEditShellKey = ""
  # The frame's document goes with this view: a report a read in it made
  # (`previewCaptureFault`) goes too, rather than outliving its page.
  onCleanup(proc() = vm.withdrawPreviewCaptureFault())

  createRenderEffect proc() =
    let previewState = vm.preview.current.val
    let reloadGeneration = vm.livePreviewReloadGeneration.val
    let metadata = previewState.metadata
    let editActive = vm.activeView.val == evComponentEdit
    if previewState.reuseDocumentShell:
      if vm.platform.val != pbWeb:
        if lastSrcdoc.len > 0 or lastEditShellKey.len > 0:
          lastSrcdoc = ""
          lastEditShellKey = ""
          r.setAttribute(projectFrame, "srcdoc",
            requestedPreviewMountDocument(projectFrame, mountState, ""))
          untrack(proc() = vm.withdrawPreviewCaptureFault())
          srcdocGeneration.update(proc(previous: int): int = previous + 1)
        mountState.cancelPendingPreviewMount()
      elif not editActive:
        if lastEditShellKey.len > 0:
          unmountMountedStory(projectFrame, mountState)
        else:
          mountState.cancelPendingPreviewMount()
      else:
        let previewDocument =
          if previewState.documentHtml.len > 0 or
              previewState.bodyText.len == 0:
            componentEditPreviewDocument(previewState, ElementRef())
          else:
            componentEditPreviewDocument(previewState,
              vm.inspector.selectedElement.val)
        let baseDoc =
          if vm.editMode.val == emView:
            previewDocument
          else:
            editablePreviewDocument(previewDocument, metadata, vm.editMode.val)
        let shellKey = $reloadGeneration & "\n" & baseDoc
        let srcdocChanged =
          shellKey.len != lastEditShellKey.len or shellKey != lastEditShellKey
        let mountStory = vm.selectedStory.val
        if srcdocChanged:
          let nextSrcdoc = identifiedPreviewDocument(baseDoc, mountStory, reloadGeneration)
          lastEditShellKey = shellKey
          lastSrcdoc = nextSrcdoc
          r.setAttribute(projectFrame, "srcdoc",
            requestedPreviewMountDocument(projectFrame, mountState, nextSrcdoc))
          untrack(proc() = vm.withdrawPreviewCaptureFault())
          srcdocGeneration.update(proc(previous: int): int = previous + 1)
        mountPreviewInto(projectFrame, mountStory, vm.previewMount,
                         mountState, srcdocChanged, proc(): bool =
                           vm.platform.val == pbWeb and vm.activeView.val == evComponentEdit and
                           vm.selectedStory.val == mountStory,
                         generation = reloadGeneration)
      r.setStyle(projectFrame, "min-height", "320px")
      r.setStyle(projectFrame, "overflow", "hidden")
      return

    lastEditShellKey = ""
    # CHRM-M5b: the editable preview iframe is an HTML-only surface
    # (the editor injects an HTML selection bridge into the project
    # documentHtml via `editablePreviewDocument`). The HTML iframe
    # is meaningful only for the Web backend; for every non-Web
    # backend it would misrepresent the actual rendered output,
    # mirroring the CHRM-M5 invariant locked in for page_preview /
    # foundations_page / component_detail. Non-Web blanks the
    # srcdoc; the canvas-mounted editing surface lives in the
    # detail view (component_detail.nim) — the editable variant
    # is intentionally Web-only for now.
    let nextSrcdoc =
      if vm.platform.val != pbWeb:
        ""
      else:
        # Only the synthesized fallback needs the selection, and only that
        # branch reads it: dependencies here are dynamic, so NOT reading the
        # signal is what keeps this effect off the selection path.
        let previewDocument =
          if previewState.documentHtml.len > 0 or
              previewState.bodyText.len == 0:
            componentEditPreviewDocument(previewState, ElementRef())
          else:
            componentEditPreviewDocument(previewState,
              vm.inspector.selectedElement.val)
        if vm.editMode.val == emView:
          identifiedPreviewDocument(previewDocument, vm.selectedStory.val, reloadGeneration)
        else:
          identifiedPreviewDocument(editablePreviewDocument(previewDocument, metadata, vm.editMode.val), vm.selectedStory.val, reloadGeneration)
    # Length first: `!=` on a Nim string is an element-wise walk of two char
    # arrays, and two documents of different length cannot be equal.
    let srcdocChanged =
      nextSrcdoc.len != lastSrcdoc.len or nextSrcdoc != lastSrcdoc
    if srcdocChanged:
      lastSrcdoc = nextSrcdoc
      r.setAttribute(projectFrame, "srcdoc",
        requestedPreviewMountDocument(projectFrame, mountState, nextSrcdoc))
      # The document is replaced (a reload, View mode, another story), so
      # whatever a read left changed in the old one is gone: the report is
      # withdrawn here, by the editor, not left to the next document's bridge
      # (View mode has none). The old document, still loaded until the new
      # one commits, reports nothing more (`reportCaptureFault`).
      untrack(proc() = vm.withdrawPreviewCaptureFault())
      # Reloading the frame drops the selection outline, so ask for a restore
      # even when the selected element itself did not change.
      # This is an output for selection restoration, not a dependency of
      # the document producer. Preserve notification without self-invalidation.
      srcdocGeneration.update(proc(previous: int): int = previous + 1)

    if vm.platform.val == pbWeb and editActive:
      let mountStory = vm.selectedStory.val
      mountPreviewInto(projectFrame, mountStory, vm.previewMount,
                       mountState, srcdocChanged, proc(): bool =
                         vm.platform.val == pbWeb and vm.activeView.val == evComponentEdit and
                         vm.selectedStory.val == mountStory)
    else:
      mountState.cancelPendingPreviewMount()
    r.setStyle(projectFrame, "min-height", "320px")
    r.setStyle(projectFrame, "overflow", "hidden")

  # Undo and redo change what the file should say, and Revert and Discard
  # withdraw what was not written; this is what makes the preview follow.
  #
  # The ViewModels cannot touch a DOM, so `undoCssPropertyEdit` publishes a
  # request and this applies it -- through `applyPreviewStyle`, the same path a
  # fresh edit takes, so an undone value lands on the rule the cascade uses or
  # the cell it came from exactly as the original did. A value that path
  # cannot show -- an inline text edit's text is neither a declaration nor a
  # cell -- is shown by reloading the preview from the source instead
  # (`EditorVM.notePreviewValueApplied`).
  when isDomViewHost(E):
    # A write that ends without reloading the preview (failed, or staged
    # only) releases a canvas drag's held value in the frame: no reload is
    # coming to replace it (`EditorVM.previewHoldRelease`).
    var lastHoldRelease = untrack(proc(): int = vm.previewHoldRelease.val)
    createRenderEffect proc() =
      let release = vm.previewHoldRelease.val
      if release == lastHoldRelease: return
      lastHoldRelease = release
      {.emit: "window.dispatchEvent(new CustomEvent('isonim-preview-release-held'));".}
    var lastPreviewRequest = 0
    # One value of a request, then the shorthand sides the restored rule
    # decides, as its source renders them (`PreviewValueRequest.followers`).
    # Whether the preview shows all of it.
    let showPreviewValue = proc(value: PreviewValueRequest): bool =
      result = applyPreviewStyle(value.elementId, value.domPath,
                        value.property, value.value, value.sourceScope,
                        value.condition, value.rule)
      for (side, sideValue) in value.followers:
        if not applyPreviewStyle(value.elementId, value.domPath, side,
            sideValue, value.sourceScope, value.condition, value.rule):
          result = false
    createRenderEffect proc() =
      let request = vm.inspector.previewValueRequest.val
      if request.generation == 0 or request.generation == lastPreviewRequest:
        return
      lastPreviewRequest = request.generation
      var shown = showPreviewValue(request)
      # The further values of one Revert or Discard, in order
      # (`PreviewValueRequest.andThen`), each applied whatever the one before
      # it answered.
      for value in request.andThen:
        if not showPreviewValue(value):
          shown = false
      # The write that follows must not reload the preview out from under it,
      # for the same reason a commit's must not -- unless the preview could
      # not show it, when that reload is what shows the result (and with no
      # write to come, a reload now). And schedule the write. An undo that only
      # moves the preview and the inspector leaves the file saying what the
      # user just took back -- which is how this looked before: the value
      # returned to 40px on screen while the stylesheet still read 55px, and
      # the next rebuild would have put it back. Undoing after a save is
      # itself an edit, so it saves like one.
      vm.notePreviewValueApplied(shown)

  # Selection restore, on its own. Reads a string memo and an int, so a click
  # costs one ElementRef copy rather than a rebuild of the whole document.
  createRenderEffect proc() =
    let selectedId = selectedElementId.val
    let generation = srcdocGeneration.val
    let stamp = selectedId & "@" & $generation
    # Active view only; see the note on the mount above.
    if vm.activeView.val == evComponentEdit and
        selectedId.len > 0 and stamp != lastRestoredSelection:
      lastRestoredSelection = stamp
      r.restorePreviewSelection(projectFrame, selectedId, proc(): bool =
        vm.activeView.val == evComponentEdit and
          selectedElementId.val == selectedId and srcdocGeneration.val == generation)
    elif vm.activeView.val != evComponentEdit or selectedId.len == 0:
      lastRestoredSelection = ""
      r.restorePreviewSelection(projectFrame, "", proc(): bool = false)

  container
