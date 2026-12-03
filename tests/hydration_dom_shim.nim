## A minimal DOM for hydration tests under Node, which has no DOM.
##
## Importing this module installs `globalThis.document` (once): elements,
## text and comment nodes with the tree operations, attributes,
## `querySelectorAll` for the one selector hydration uses (`*[data-hk]`), a
## `textContent` that reads the subtree in tree order and whose setter
## replaces the children, an `addEventListener` that records the event type
## in `__isonimListenerTypes` without dispatching (and a no-op
## `removeEventListener`), a `window` holding only
## `document` (when there is none), and a small HTML parser
## for the server's markup (`globalThis.__isonimParseInto(parent, html)`:
## elements, double-quoted attributes, text and comments; entities are left
## as they are, and a `>` inside an attribute value is not supported).
##
## MOCK POLICY (workspace rule: every mock justified in the header). This
## is the only stand-in: `hydrate`, the web renderer and the reactive core
## the tests run are the real ones. Import it before anything that touches
## `document`.

when not defined(js):
  {.error: "hydration_dom_shim is for the JS backend".}

{.used.}  # imported for its side effect: the DOM it installs

{.emit: """
(function() {
  if (typeof document !== 'undefined' && document.__isonimSetTextShim) return;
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
  // Listeners are recorded by event type and never dispatched: a test
  // reads `__isonimListenerTypes` to see which events got one.
  El.prototype.addEventListener = function(type) {
    (this.__isonimListenerTypes || (this.__isonimListenerTypes = [])).push(String(type));
  };
  // Disposing a root removes its listeners; the record above keeps them.
  El.prototype.removeEventListener = function() {};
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
    // comments. Entities are left as they are (the tests compare text
    // without any).
    var stack = [parent], pos = 0;
    while (pos < html.length) {
      if (html.substr(pos, 4) === '<!--') {
        var end = html.indexOf('-->', pos + 4);
        stack[stack.length - 1].appendChild(new Leaf(8, html.substring(pos + 4, end)));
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
          stack[stack.length - 1].appendChild(el);
          if (!selfClosing && voids.indexOf(el.localName) < 0) stack.push(el);
        }
        pos = close + 1;
      } else {
        var next = html.indexOf('<', pos);
        if (next < 0) next = html.length;
        stack[stack.length - 1].appendChild(new Leaf(3, html.substring(pos, next)));
        pos = next;
      }
    }
  }
  globalThis.__isonimParseInto = parseInto;
  globalThis.document = {
    __isonimSetTextShim: true,
    createElement: function(tag) { return new El(tag); },
    createTextNode: function(t) { return new Leaf(3, t); },
    createComment: function(t) { return new Leaf(8, t); },
    addEventListener: function() {}
  };
  // Adding a listener reads the boot environment through `window`.
  if (typeof globalThis.window === 'undefined')
    globalThis.window = { document: globalThis.document };
})();
""".}
