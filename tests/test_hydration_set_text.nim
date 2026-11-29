## Setting an adopted element's text while `hydrate` runs (the web
## renderer's `setTextContent` on an element `hydrate` took over from the
## server's markup):
##
## - text equal to the server's leaves that text in the element after
##   hydration, on the server's element, with no miss
##   (`hydrationMismatches`);
## - different text replaces the server's;
## - an element the server sent empty takes the client's text, and stays
##   empty when the client sets empty text;
## - the `ui(r):` DSL's `text`, which creates a text node, still ends with
##   the client's text in place of the server's.
##
## JS backend only (under Node).
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node
## has no DOM, so a minimal DOM shim is injected before anything uses
## `document`: elements, text and comment nodes with the tree operations,
## attributes, `querySelectorAll` for the one selector hydration uses
## (`*[data-hk]`), a `textContent` that reads the subtree in tree order and
## whose setter replaces the children, and a small HTML parser for the
## server's markup. That is all `hydrate` and the web renderer call here;
## `hydrate`, the web renderer and the reactive core are the real ones.

when not defined(js):
  {.error: "test_hydration_set_text must be compiled with the JS backend".}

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
})();
""".}

import std/unittest
import isonim/rxcore
import isonim/dsl/ui
import isonim/web/[dom_api, web_renderer, hydration]

proc makeServerContainer(html: string): Element =
  result = document.createElement("div")
  {.emit: ["globalThis.__isonimParseInto(", result, ", ", cstring(html), ");"].}

proc startHydration() =
  ## What the server's hydration script leaves for `hydrate`.
  sharedConfig.context = nil
  sharedConfig.registry = nil
  sharedConfig.done = false
  {.emit: "globalThis._$HY = {events: [], completed: new WeakSet(), r: {}, fe: function() {}};".}

proc hydrateWith(container: Element; build: proc(r: WebRenderer): Element): proc() =
  ## Hydrates `container` with `build`; returns the disposer.
  let r = WebRenderer()
  var stop: proc()
  createRoot proc(d: proc()) =
    stop = d
    hydrate(proc(): Node = Node(build(r)), container)
  stop

proc setTextClient(text: string): proc(r: WebRenderer): Element =
  ## A client that creates the `p` and sets its text by hand, as a binding
  ## or a renderer component does.
  result = proc(r: WebRenderer): Element =
    result = r.createElement("p")
    r.setTextContent(result, text)

proc childCount(n: Node): int =
  var c = n.firstChild
  while not c.isNodeNil:
    inc result
    c = c.nextSibling

suite "hydrate: setTextContent on an adopted element":
  test "text equal to the server's stays after hydration, without a miss":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient("x"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    check serverP.childCount == 1
    stop()

  test "text equal to the server's, then a child appended: both stay":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      result = r.createElement("p")
      r.setTextContent(result, "x")
      r.appendChild(result, r.createTextNode("!")))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x!"
    stop()

  test "different text replaces the server's":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient("y"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "y"
    check serverP.childCount == 1
    stop()

  test "an element the server sent empty takes the client's text":
    let container = makeServerContainer("<p data-hk=\"1\"></p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient("x"))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    stop()

  test "an element the server sent empty stays empty with empty text":
    let container = makeServerContainer("<p data-hk=\"1\"></p>")
    let serverP = container.Node.firstChild
    startHydration()
    let stop = hydrateWith(container, setTextClient(""))
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check serverP.childCount == 0
    stop()

  test "the DSL's text replaces the server's text node with the client's":
    let container = makeServerContainer("<p data-hk=\"1\">x</p>")
    let serverP = container.Node.firstChild
    let serverText = serverP.firstChild
    startHydration()
    let stop = hydrateWith(container, proc(r: WebRenderer): Element =
      ui(r):
        p: text "x")
    check hydrationMismatches() == 0
    check container.Node.firstChild == serverP
    check $serverP.textContent == "x"
    check serverP.childCount == 1
    check serverP.firstChild != serverText
    stop()
