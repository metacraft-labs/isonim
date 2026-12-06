## A minimal DOM for the server-rendering and hydration tests that run under
## Node (JS backend only).
##
## MOCK POLICY (workspace rule: every mock justified in the header of the
## tests that use it, which repeat this). Node has no DOM, and these tests
## need the server's markup as a tree that `hydrate` and the web renderer
## adopt: elements, text and comment nodes with the tree operations,
## attributes, `querySelectorAll` for the one selector hydration uses
## (`*[data-hk]`), a `textContent` that reads the subtree in tree order, and a
## small parser for the server's markup. A streamed page also needs what a
## browser does with its chunks: `<template>` elements whose children are
## their `content`, `document.getElementById`, `document.readyState` and
## `DOMContentLoaded`, and inline `<script>` elements run in document order
## once a chunk is parsed (`loadHtml`). As in a browser, a script or a
## listener that throws stops only itself; its error is kept for the test
## (`takePageErrors`). The server renderer, `hydrate`, the
## web renderer, the async values and the reactive core are the real ones.
##
## Imported first, so that the shim exists before anything uses `document`.

when not defined(js):
  {.error: "ssr_dom_shim is for the JS backend".}

{.emit: """
(function() {
  if (typeof document !== 'undefined' && document.__isonimLoadingShim) return;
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
  function Leaf(type, data) {
    this.nodeType = type; this.data = String(data);
    this.nodeName = type === 3 ? '#text' : '#comment';
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = [];
  }
  Object.defineProperty(Leaf.prototype, 'textContent', {
    get: function() { return this.nodeType === 3 ? this.data : ''; },
    set: function(v) { this.data = String(v); }
  });
  function El(tag) {
    this.nodeType = 1; this.tagName = String(tag).toUpperCase();
    this.nodeName = this.tagName;
    this.localName = String(tag).toLowerCase();
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = []; this.attributes = {};
    this.style = { setProperty: function() {}, removeProperty: function() {} };
    if (this.localName === 'template') this.content = new El('#fragment');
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
      if (v !== '' && v != null) this.childNodes.push(new Leaf(3, v));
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
  El.prototype.getAttribute = function(k) {
    return Object.prototype.hasOwnProperty.call(this.attributes, k) ? this.attributes[k] : null;
  };
  El.prototype.hasAttribute = function(k) {
    return Object.prototype.hasOwnProperty.call(this.attributes, k);
  };
  El.prototype.removeAttribute = function(k) { delete this.attributes[k]; };
  El.prototype.addEventListener = function() {};
  El.prototype.querySelectorAll = function(sel) {
    // Only the selector `hydrate` uses: every descendant with a key.
    if (sel !== '*[data-hk]') throw new Error('shim: unsupported selector ' + sel);
    var out = [];
    (function walk(n) {
      for (var i = 0; i < n.childNodes.length; i++) {
        var c = n.childNodes[i];
        if (c.nodeType === 1) {
          if (c.hasAttribute('data-hk')) out.push(c);
          walk(c);
        }
      }
    })(this);
    return out;
  };
  var voids = ['br', 'hr', 'img', 'input', 'meta', 'link', 'area', 'base',
               'col', 'embed', 'source', 'track', 'wbr'];
  function parseInto(parent, html) {
    // The server's markup: elements, double-quoted attributes, text,
    // comments; a template's children go into its content. Entities are
    // left as they are (the tests compare text without any). Returns the
    // script elements parsed, in document order.
    var stack = [parent], pos = 0, scripts = [];
    function top() { return stack[stack.length - 1]; }
    while (pos < html.length) {
      if (html.substr(pos, 4) === '<!--') {
        var end = html.indexOf('-->', pos + 4);
        top().appendChild(new Leaf(8, html.substring(pos + 4, end)));
        pos = end + 3;
      } else if (html[pos] === '<') {
        var close = html.indexOf('>', pos);
        var inner = html.substring(pos + 1, close).trim();
        if (inner[0] === '/') { stack.pop(); }
        else {
          var selfClosing = inner[inner.length - 1] === '/';
          if (selfClosing) inner = inner.substring(0, inner.length - 1).trim();
          var sp = inner.search(/\s/);
          var tag = sp < 0 ? inner : inner.substring(0, sp);
          var el = new El(tag);
          var re = /([^\s=]+)="([^"]*)"/g, m;
          var attrs = sp < 0 ? '' : inner.substring(sp);
          while ((m = re.exec(attrs)) !== null) el.setAttribute(m[1], m[2]);
          top().appendChild(el);
          if (el.localName === 'script') scripts.push(el);
          if (!selfClosing && voids.indexOf(el.localName) < 0)
            stack.push(el.localName === 'template' ? el.content : el);
        }
        pos = close + 1;
      } else {
        var next = html.indexOf('<', pos);
        if (next < 0) next = html.length;
        top().appendChild(new Leaf(3, html.substring(pos, next)));
        pos = next;
      }
    }
    return scripts;
  }
  var roots = [];
  function find(n, id) {
    if (n.nodeType === 1 && n.getAttribute('id') === id) return n;
    for (var i = 0; i < n.childNodes.length; i++) {
      var f = find(n.childNodes[i], id);
      if (f) return f;
    }
    return null;
  }
  var listeners = {};
  globalThis.__isonimParseInto = parseInto;
  globalThis.__isonimLoadHtml = function(parent, html) {
    // What a browser does with a chunk: parse it, then run its scripts in
    // document order, in the global scope.
    if (roots.indexOf(parent) < 0) roots.push(parent);
    // A script that throws stops itself, not the page: the error is
    // recorded (`pageErrors`) and the next script runs, as in a browser.
    var scripts = parseInto(parent, html);
    for (var i = 0; i < scripts.length; i++) {
      try { (0, eval)(scripts[i].textContent); }
      catch (e) { globalThis.__isonimPageErrors.push(String(e && e.message || e)); }
    }
    return scripts.length;
  };
  globalThis.__isonimFireDocument = function(type) {
    var fs = listeners[type] || [];
    listeners[type] = [];
    for (var i = 0; i < fs.length; i++) {
      try { fs[i]({type: type}); }
      catch (e) { globalThis.__isonimPageErrors.push(String(e && e.message || e)); }
    }
  };
  // The errors a script or a listener threw (each stops only itself).
  globalThis.__isonimPageErrors = [];
  globalThis.document = {
    __isonimLoadingShim: true,
    readyState: 'complete',
    createElement: function(tag) { return new El(tag); },
    createTextNode: function(t) { return new Leaf(3, t); },
    createComment: function(t) { return new Leaf(8, t); },
    getElementById: function(id) {
      for (var i = 0; i < roots.length; i++) {
        var f = find(roots[i], id);
        if (f) return f;
      }
      return null;
    },
    addEventListener: function(type, fn) {
      (listeners[type] || (listeners[type] = [])).push(fn);
    },
    removeEventListener: function(type, fn) {
      var fs = listeners[type] || [];
      var at = fs.indexOf(fn);
      if (at >= 0) fs.splice(at, 1);
    }
  };
  // A page's listeners register through the nondet listen seam, which names
  // the window and the document as targets; in a browser the window is the
  // global object.
  if (typeof globalThis.window === 'undefined') globalThis.window = globalThis;
})();
""".}

import isonim/rxcore
import isonim/web/dom_api

proc makeServerContainer*(html: string): Element =
  ## A detached element holding the server's markup, parsed (scripts are
  ## not run).
  result = document.createElement("div")
  {.emit: ["globalThis.__isonimParseInto(", result, ", ", cstring(html), ");"].}

proc loadHtml*(container: Element; html: string): int =
  ## Appends a chunk of the server's markup to `container` as a browser
  ## would: parsed, then its inline scripts run in order. Returns how many
  ## scripts it ran.
  {.emit: [result, " = globalThis.__isonimLoadHtml(", container, ", ", cstring(html), ");"].}

proc setDocumentLoading*(loading: bool) =
  ## `document.readyState`: "loading" while the document is being parsed.
  {.emit: ["document.readyState = ", loading, " ? 'loading' : 'complete';"].}

proc fireDocument*(event: string) =
  ## Runs the document's listeners for `event` (`DOMContentLoaded`).
  {.emit: ["globalThis.__isonimFireDocument(", cstring(event), ");"].}

proc takePageErrors*(): seq[string] =
  ## The errors the page's scripts and listeners threw since the last call.
  var n: int
  {.emit: [n, " = globalThis.__isonimPageErrors.length;"].}
  for i in 0 ..< n:
    var m: cstring
    {.emit: [m, " = globalThis.__isonimPageErrors[", i, "];"].}
    result.add $m
  {.emit: "globalThis.__isonimPageErrors = [];".}

proc startHydration*() =
  ## What the server's hydration script leaves for `hydrate`.
  sharedConfig.context = nil
  sharedConfig.registry = nil
  sharedConfig.done = false
  {.emit: "globalThis._$HY = {events: [], completed: new WeakSet(), r: {}, fe: function() {}};".}

proc child*(n: Node; i: int): Node =
  ## The `i`th child of `n`.
  var c = n.firstChild
  for _ in 0 ..< i: c = c.nextSibling
  c
