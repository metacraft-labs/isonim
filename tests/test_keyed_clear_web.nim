## Emptying a keyed list on the browser renderer (`WebRenderer`): a list whose
## rows are all of the parent's children is emptied with one `clearChildren`
## (one DOM mutation) instead of one `removeChild` per row; beside another
## child, the rows are removed one by one and the other child stays. The
## renderer-independent cases are in `test_keyed_clear.nim`.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node has
## no DOM, so a minimal DOM shim is injected before anything uses `document`
## (the shape of `tests/conformance/test_loading_boundary_conformance_web.nim`):
## elements and text nodes with `appendChild`, `insertBefore`, `removeChild`, the
## `firstChild` / `nextSibling` links and an `innerHTML` that empties the
## element when written, which is all the renderer calls here. The shim also
## counts its own `removeChild` calls and `innerHTML` writes: the DOM
## mutations, which are what is asserted, besides the renderer's own
## boundary meter. `WebRenderer`, `forEachKeyed`, the reconciliation and the
## reactive core are the real ones.

when not defined(js):
  {.error: "compile with the JS backend: nim js -d:nodejs".}

{.emit: """
(function() {
  if (typeof document !== 'undefined') return;
  globalThis.__keyedClearMutations = { removeChild: 0, innerHTML: 0 };
  function link(parent) {
    var kids = parent.childNodes;
    parent.firstChild = kids.length > 0 ? kids[0] : null;
    for (var i = 0; i < kids.length; i++) {
      kids[i].parentNode = parent;
      kids[i].nextSibling = i + 1 < kids.length ? kids[i + 1] : null;
    }
  }
  function detach(child) {
    if (child.parentNode) child.parentNode.removeChild(child);
  }
  function El(tag) {
    this.nodeType = 1; this.tagName = String(tag).toUpperCase();
    this.localName = String(tag).toLowerCase();
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = []; this.attributes = {};
    this.style = { setProperty: function() {}, removeProperty: function() {} };
  }
  Object.defineProperty(El.prototype, 'innerHTML', {
    get: function() { return ''; },
    set: function(v) {
      globalThis.__keyedClearMutations.innerHTML++;
      for (var i = 0; i < this.childNodes.length; i++) {
        this.childNodes[i].parentNode = null;
        this.childNodes[i].nextSibling = null;
      }
      this.childNodes = [];
      link(this);
    }
  });
  El.prototype.appendChild = function(c) {
    detach(c); this.childNodes.push(c); link(this); return c;
  };
  El.prototype.insertBefore = function(c, ref) {
    if (ref == null) return this.appendChild(c);
    detach(c);
    var i = this.childNodes.indexOf(ref);
    if (i < 0) return this.appendChild(c);
    this.childNodes.splice(i, 0, c); link(this); return c;
  };
  El.prototype.removeChild = function(c) {
    globalThis.__keyedClearMutations.removeChild++;
    var i = this.childNodes.indexOf(c);
    if (i >= 0) {
      this.childNodes.splice(i, 1);
      c.parentNode = null; c.nextSibling = null;
      link(this);
    }
    return c;
  };
  function Text(data) {
    this.nodeType = 3; this.data = String(data);
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = [];
  }
  El.prototype.setAttribute = function(k, v) { this.attributes[k] = String(v); };
  El.prototype.removeAttribute = function(k) { delete this.attributes[k]; };
  El.prototype.addEventListener = function() {};
  globalThis.document = {
    createElement: function(tag) { return new El(tag); },
    createTextNode: function(t) { return new Text(t); }
  };
})();
""".}

import std/unittest
import isonim/core/[owner, signals]
import isonim/dsl/components
import isonim/web/[dom_api, web_renderer]

proc removeChildCalls(): int =
  ## The shim's `removeChild` calls so far.
  {.emit: [result, " = globalThis.__keyedClearMutations.removeChild;"].}

proc innerHtmlWrites(): int =
  ## The shim's `innerHTML` writes so far (the browser renderer's
  ## `clearChildren`).
  {.emit: [result, " = globalThis.__keyedClearMutations.innerHTML;"].}
proc childCount(e: Element): int {.importjs: "#.childNodes.length".}

const N = 500

proc ids(n: int): seq[int] =
  for i in 0 ..< n: result.add i

suite "emptying a keyed list in the browser renderer":
  test "a parent that holds only the rows is emptied with one DOM mutation":
    let r = WebRenderer()
    let items = createSignal(ids(N))
    var parent: Element
    createRoot proc(d: proc()) =
      parent = r.createElement("ul")
      forEachKeyed(r, parent, proc(): seq[int] = items.val,
        proc(item: proc(): int; index: proc(): int): Element =
          r.createElement("li"))
    check parent.childCount == N
    let removesBefore = removeChildCalls()
    let clearsBefore = innerHtmlWrites()
    resetMeter()
    meterEnabled = true
    items.val = @[]
    meterEnabled = false
    check removeChildCalls() - removesBefore == 0
    check innerHtmlWrites() - clearsBefore == 1
    check meter.ops[boClearChildren] == 1
    check meter.ops[boRemoveChild] == 0
    check parent.childCount == 0

  test "the keyed overload is emptied the same way":
    let r = WebRenderer()
    let items = createSignal(ids(N))
    var parent: Element
    createRoot proc(d: proc()) =
      parent = r.createElement("ul")
      forEachKeyed(r, parent, proc(): seq[int] = items.val,
        proc(id: int): int = id,
        proc(item: proc(): int; index: proc(): int): Element =
          r.createElement("li"))
    check parent.childCount == N
    let removesBefore = removeChildCalls()
    let clearsBefore = innerHtmlWrites()
    items.val = @[]
    check removeChildCalls() - removesBefore == 0
    check innerHtmlWrites() - clearsBefore == 1
    check parent.childCount == 0

  test "beside another child the rows go one by one and the child stays":
    let r = WebRenderer()
    let items = createSignal(ids(N))
    var parent, heading: Element
    createRoot proc(d: proc()) =
      parent = r.createElement("ul")
      heading = r.createElement("h2")
      r.appendChild(parent, heading)
      forEachKeyed(r, parent, proc(): seq[int] = items.val,
        proc(item: proc(): int; index: proc(): int): Element =
          r.createElement("li"))
    let removesBefore = removeChildCalls()
    let clearsBefore = innerHtmlWrites()
    items.val = @[]
    check removeChildCalls() - removesBefore == N
    check innerHtmlWrites() - clearsBefore == 0
    check parent.childCount == 1

  test "beside a text node the rows go one by one and the text stays":
    let r = WebRenderer()
    let items = createSignal(ids(N))
    var parent: Element
    createRoot proc(d: proc()) =
      parent = r.createElement("ul")
      forEachKeyed(r, parent, proc(): seq[int] = items.val,
        proc(item: proc(): int; index: proc(): int): Element =
          r.createElement("li"))
      r.appendChild(parent, r.createTextNode(" "))
    let removesBefore = removeChildCalls()
    let clearsBefore = innerHtmlWrites()
    items.val = @[]
    check removeChildCalls() - removesBefore == N
    check innerHtmlWrites() - clearsBefore == 0
    check parent.childCount == 1
