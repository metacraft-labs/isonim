## The loading boundary's conformance suite
## (`isonim/testing/loading_boundary_conformance`) run against `WebRenderer`
## and its `Loading` (`isonim/web/loading`), under Node.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node
## has no DOM, so a minimal DOM shim is injected before anything uses
## `document`: elements and text nodes with `appendChild`, `insertBefore`,
## `removeChild` and a `textContent` that reads the subtree in tree order
## and replaces the children when written, which is all the web renderer
## calls here and all the suite reads. The renderer, its `Loading`, the
## async value, the reactive core and the boundaries are the real ones. The
## suite's service is a stream answered by timers on the nim-everywhere
## clock, driven by `FakeAsyncContext`.

when not defined(js):
  {.error: "compile with the JS backend: nim js -d:nodejs".}

{.emit: """
(function() {
  if (typeof document !== 'undefined') return;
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
  function Text(data) {
    this.nodeType = 3; this.data = String(data);
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = [];
  }
  Object.defineProperty(Text.prototype, 'textContent', {
    get: function() { return this.data; },
    set: function(v) { this.data = String(v); }
  });
  function El(tag) {
    this.nodeType = 1; this.tagName = String(tag).toUpperCase();
    this.localName = String(tag).toLowerCase();
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = []; this.attributes = {};
    this.style = { setProperty: function() {}, removeProperty: function() {} };
  }
  Object.defineProperty(El.prototype, 'textContent', {
    get: function() {
      var s = '';
      for (var i = 0; i < this.childNodes.length; i++)
        s += this.childNodes[i].textContent;
      return s;
    },
    set: function(v) {
      for (var i = 0; i < this.childNodes.length; i++)
        this.childNodes[i].parentNode = null;
      this.childNodes = [];
      if (v !== '' && v != null) this.childNodes.push(new Text(v));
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
    var i = this.childNodes.indexOf(c);
    if (i >= 0) {
      this.childNodes.splice(i, 1);
      c.parentNode = null; c.nextSibling = null;
      link(this);
    }
    return c;
  };
  El.prototype.setAttribute = function(k, v) { this.attributes[k] = String(v); };
  El.prototype.removeAttribute = function(k) { delete this.attributes[k]; };
  El.prototype.addEventListener = function() {};
  globalThis.document = {
    createElement: function(tag) { return new El(tag); },
    createTextNode: function(t) { return new Text(t); }
  };
})();
""".}

import isonim/testing/loading_boundary_conformance
import isonim/web/[dom_api, web_renderer, loading]

loadingBoundaryConformance("WebRenderer", WebRenderer(), Loading,
  proc(node: Element): string = $Node(node).textContent)
