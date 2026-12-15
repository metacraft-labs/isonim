## A minimal DOM for the Storybook component tests under Node, which has no
## DOM.
##
## Importing this module installs `globalThis.document` (once): elements and
## text nodes with `appendChild` / `removeChild`, `cloneNode`, attributes,
## `className`, a `textContent` that reads the subtree in tree order and whose
## setter replaces the children, an `innerHTML` whose setter only empties the
## element (the components write it only to clear a container), and an
## `addEventListener` that records the listener so a test can dispatch an
## event to it with `globalThis.__storybookFire(node, type)`.
## `globalThis.__storybookFind(root, tag)` returns the element descendants of
## `root` with that tag, in tree order.
##
## MOCK POLICY (workspace rule: every mock justified in the header). This is
## the only stand-in: the Storybook component module, its task store, the
## event delegation and the reactive core the tests run are the real ones.
## Import it before the component module: that module delegates its events on
## `document` when it is initialised.

when not defined(js):
  {.error: "storybook_dom_shim is for the JS backend".}

{.used.}  # imported for its side effect: the DOM it installs

{.emit: """
(function() {
  if (typeof document !== 'undefined' && document.__storybookShim) return;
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
  function emptyOut(el) {
    for (var i = 0; i < el.childNodes.length; i++) {
      el.childNodes[i].parentNode = null;
      el.childNodes[i].nextSibling = null;
    }
    el.childNodes = [];
    link(el);
  }
  function Text(data) {
    this.nodeType = 3; this.data = String(data); this.nodeName = '#text';
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = [];
  }
  Object.defineProperty(Text.prototype, 'textContent', {
    get: function() { return this.data; },
    set: function(v) { this.data = String(v); }
  });
  Text.prototype.cloneNode = function() { return new Text(this.data); };
  function El(tag) {
    this.nodeType = 1; this.tagName = String(tag).toUpperCase();
    this.nodeName = this.tagName;
    this.localName = String(tag).toLowerCase();
    this.parentNode = null; this.nextSibling = null; this.firstChild = null;
    this.childNodes = []; this.attributes = {}; this.className = '';
    this.listeners = {};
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
      emptyOut(this);
      if (v !== '' && v != null) this.appendChild(new Text(v));
    }
  });
  Object.defineProperty(El.prototype, 'innerHTML', {
    get: function() { throw new Error('shim: innerHTML is write-only'); },
    set: function(v) {
      if (v !== '') throw new Error('shim: only innerHTML = "" is supported');
      emptyOut(this);
    }
  });
  El.prototype.appendChild = function(c) {
    detach(c); this.childNodes.push(c); link(this); return c;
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
  El.prototype.cloneNode = function(deep) {
    var copy = new El(this.localName);
    copy.className = this.className;
    for (var k in this.attributes) copy.attributes[k] = this.attributes[k];
    if (deep)
      for (var i = 0; i < this.childNodes.length; i++)
        copy.appendChild(this.childNodes[i].cloneNode(true));
    return copy;
  };
  El.prototype.setAttribute = function(k, v) { this.attributes[k] = String(v); };
  El.prototype.getAttribute = function(k) {
    return Object.prototype.hasOwnProperty.call(this.attributes, k) ? this.attributes[k] : null;
  };
  El.prototype.hasAttribute = function(k) {
    return Object.prototype.hasOwnProperty.call(this.attributes, k);
  };
  El.prototype.removeAttribute = function(k) { delete this.attributes[k]; };
  El.prototype.addEventListener = function(type, fn) {
    (this.listeners[type] || (this.listeners[type] = [])).push(fn);
  };
  El.prototype.removeEventListener = function(type, fn) {
    var l = this.listeners[type] || [];
    var i = l.indexOf(fn);
    if (i >= 0) l.splice(i, 1);
  };
  globalThis.__storybookFire = function(node, type) {
    var ev = { type: type, target: node, currentTarget: node,
               defaultPrevented: false,
               preventDefault: function() { this.defaultPrevented = true; },
               stopPropagation: function() {} };
    var l = (node.listeners[type] || []).slice();
    for (var i = 0; i < l.length; i++) l[i](ev);
    return ev;
  };
  globalThis.__storybookFind = function(root, tag) {
    var out = [], want = String(tag).toLowerCase();
    (function walk(n) {
      for (var i = 0; i < n.childNodes.length; i++) {
        var c = n.childNodes[i];
        if (c.nodeType === 1) {
          if (c.localName === want) out.push(c);
          walk(c);
        }
      }
    })(root);
    return out;
  };
  globalThis.document = {
    __storybookShim: true,
    createElement: function(tag) { return new El(tag); },
    createTextNode: function(t) { return new Text(t); },
    addEventListener: function() {},
    removeEventListener: function() {}
  };
  // Adding a listener may read the boot environment through `window`.
  if (typeof globalThis.window === 'undefined')
    globalThis.window = { document: globalThis.document };
})();
""".}
