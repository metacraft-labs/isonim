## The custom-elements part of the DOM that IsoNim's JS tests run under Node
## (JS backend only): the `HTMLElement` base class and the `customElements`
## registry that `isonim/web/custom_element` (`registerCustomElement`)
## defines its elements with, shared so that every test of custom-element
## code, IsoNim's own and a consumer's, runs against the same stand-in.
##
## MOCK POLICY (workspace rule: every mock justified in the header of the
## tests that use it, which repeat this). Node has no DOM, no `HTMLElement`
## and no `customElements`. The shim supplies:
##
## - a small DOM, only when no `document` exists yet: elements, text nodes
##   and fragments with the tree operations, attributes, listeners, `style`,
##   `<template>` with a parsed `content`, and a `document` whose
##   `getElementById` creates the element it is asked for;
## - `HTMLElement`, a subclass of the document's element class, so that an
##   instance is a node of the same tree as every other element;
## - `attachShadow` and `shadowRoot` on that element class, where it has none
##   (the shadow root is a plain element);
## - `customElements` with `define` and `get`, and `create(name, attrs)`,
##   which makes an instance, sets its attributes and calls its
##   `connectedCallback` at once. `document.createElement` of a registered
##   tag does the same. Connecting on creation is a shim simplification: a
##   browser calls `connectedCallback` when the element is inserted into the
##   document, not when it is created.
##
## Import it before anything that uses `document`, so that the shim exists
## first. When a test also uses `helpers/ssr_dom_shim`, import it after
## `helpers/ssr_dom_shim`, so that the custom elements are built on the
## server-rendering shim's elements (that shim replaces any `document` it did
## not make).
## `registerCustomElement` and the element class it defines are the real
## ones.

when not defined(js):
  {.error: "custom_elements_shim is for the JS backend".}

# The DOM, when no other shim made one.
{.emit: """
(function() {
  if (typeof document !== 'undefined') return;

  var nodeIdCounter = 0;

  function TextNode(text) {
    this._id = ++nodeIdCounter;
    this.nodeType = 3;
    this.nodeName = '#text';
    this.data = text;
    this.parentNode = null;
    this.firstChild = null;
    this.nextSibling = null;
    this.childNodes = [];
  }
  TextNode.prototype.remove = function() {
    if (this.parentNode) this.parentNode.removeChild(this);
  };
  TextNode.prototype.cloneNode = function() { return new TextNode(this.data); };

  function ElementNode(tag) {
    this._id = ++nodeIdCounter;
    this.nodeType = 1;
    this.nodeName = tag.toUpperCase();
    this.tagName = tag.toUpperCase();
    this.localName = tag.toLowerCase();
    this.data = null;
    this.parentNode = null;
    this.firstChild = null;
    this.nextSibling = null;
    this.childNodes = [];
    this.attributes = {};
    this.className = '';
    this._innerHTML = '';
    this.style = { _props: {}, setProperty: function(k,v){this._props[k]=v;}, removeProperty: function(k){delete this._props[k];}, cssText: '' };
    this._eventListeners = {};
    this.disabled = false;
    this._shadowRoot = null;
  }

  function updateSiblings(node) {
    var children = node.childNodes;
    node.firstChild = children.length > 0 ? children[0] : null;
    for (var i = 0; i < children.length; i++) {
      children[i].nextSibling = (i+1 < children.length) ? children[i+1] : null;
      children[i].parentNode = node;
    }
  }

  function setTextContent(node, val) {
    for (var i = 0; i < node.childNodes.length; i++) node.childNodes[i].parentNode = null;
    node.childNodes = [];
    if (val !== '' && val != null) {
      var t = new TextNode(String(val));
      t.parentNode = node;
      node.childNodes.push(t);
    }
    updateSiblings(node);
  }

  Object.defineProperty(ElementNode.prototype, 'textContent', {
    get: function() {
      var r = '';
      for (var i = 0; i < this.childNodes.length; i++) {
        var c = this.childNodes[i];
        r += (c.nodeType === 3) ? c.data : c.textContent;
      }
      return r;
    },
    set: function(val) { setTextContent(this, val); }
  });

  Object.defineProperty(TextNode.prototype, 'textContent', {
    get: function() { return this.data; },
    set: function(val) { this.data = String(val); }
  });

  ElementNode.prototype.appendChild = function(child) {
    if (child.parentNode) child.parentNode.removeChild(child);
    if (child.nodeType === 11) {
      var kids = child.childNodes.slice();
      for (var i = 0; i < kids.length; i++) this.appendChild(kids[i]);
      child.childNodes = []; updateSiblings(child);
      return child;
    }
    child.parentNode = this;
    this.childNodes.push(child);
    updateSiblings(this);
    return child;
  };

  ElementNode.prototype.insertBefore = function(newNode, refNode) {
    if (newNode.parentNode) newNode.parentNode.removeChild(newNode);
    if (!refNode) return this.appendChild(newNode);
    if (newNode.nodeType === 11) {
      var kids = newNode.childNodes.slice();
      for (var i = 0; i < kids.length; i++) this.insertBefore(kids[i], refNode);
      newNode.childNodes = []; updateSiblings(newNode);
      return newNode;
    }
    var idx = this.childNodes.indexOf(refNode);
    if (idx >= 0) { newNode.parentNode = this; this.childNodes.splice(idx, 0, newNode); }
    else return this.appendChild(newNode);
    updateSiblings(this);
    return newNode;
  };

  ElementNode.prototype.removeChild = function(child) {
    var idx = this.childNodes.indexOf(child);
    if (idx >= 0) { this.childNodes.splice(idx, 1); child.parentNode = null; child.nextSibling = null; }
    updateSiblings(this);
    return child;
  };

  ElementNode.prototype.replaceChild = function(nc, oc) {
    var idx = this.childNodes.indexOf(oc);
    if (idx >= 0) {
      if (nc.parentNode) nc.parentNode.removeChild(nc);
      oc.parentNode = null; oc.nextSibling = null;
      nc.parentNode = this; this.childNodes[idx] = nc;
    }
    updateSiblings(this);
    return oc;
  };

  ElementNode.prototype.remove = function() {
    if (this.parentNode) this.parentNode.removeChild(this);
  };

  ElementNode.prototype.cloneNode = function(deep) {
    var clone = new ElementNode(this.localName);
    clone.className = this.className;
    var keys = Object.keys(this.attributes);
    for (var i = 0; i < keys.length; i++) clone.attributes[keys[i]] = this.attributes[keys[i]];
    if (deep) {
      for (var j = 0; j < this.childNodes.length; j++) clone.appendChild(this.childNodes[j].cloneNode(true));
    }
    return clone;
  };

  ElementNode.prototype.setAttribute = function(n, v) { this.attributes[n] = v; };
  ElementNode.prototype.removeAttribute = function(n) { delete this.attributes[n]; };
  ElementNode.prototype.getAttribute = function(n) { var v = this.attributes[n]; return v !== undefined ? v : null; };
  ElementNode.prototype.hasAttribute = function(n) { return n in this.attributes; };
  ElementNode.prototype.addEventListener = function(e, h) {
    if (!this._eventListeners[e]) this._eventListeners[e] = [];
    this._eventListeners[e].push(h);
  };
  ElementNode.prototype.removeEventListener = function(e, h) {
    if (!this._eventListeners[e]) return;
    var idx = this._eventListeners[e].indexOf(h);
    if (idx >= 0) this._eventListeners[e].splice(idx, 1);
  };
  ElementNode.prototype.dispatchEvent = function(event) {
    var listeners = this._eventListeners[event.type];
    if (listeners) for (var i = 0; i < listeners.length; i++) listeners[i](event);
    return true;
  };

  // Shadow DOM shim
  ElementNode.prototype.attachShadow = function(opts) {
    var shadow = new ElementNode('shadow-root');
    shadow._mode = opts.mode || 'open';
    this._shadowRoot = shadow;
    return shadow;
  };

  Object.defineProperty(ElementNode.prototype, 'shadowRoot', {
    get: function() { return this._shadowRoot; }
  });

  function DocumentFragment() {
    this._id = ++nodeIdCounter;
    this.nodeType = 11;
    this.nodeName = '#document-fragment';
    this.parentNode = null;
    this.firstChild = null;
    this.nextSibling = null;
    this.childNodes = [];
  }
  DocumentFragment.prototype.appendChild = ElementNode.prototype.appendChild;
  DocumentFragment.prototype.insertBefore = ElementNode.prototype.insertBefore;
  DocumentFragment.prototype.removeChild = ElementNode.prototype.removeChild;
  Object.defineProperty(DocumentFragment.prototype, 'textContent', {
    get: function() { var r = ''; for (var i = 0; i < this.childNodes.length; i++) { var c = this.childNodes[i]; r += (c.nodeType === 3) ? c.data : c.textContent; } return r; },
    set: function(val) { setTextContent(this, val); }
  });
  DocumentFragment.prototype.cloneNode = function(deep) {
    var clone = new DocumentFragment();
    if (deep) for (var i = 0; i < this.childNodes.length; i++) clone.appendChild(this.childNodes[i].cloneNode(true));
    return clone;
  };

  function TemplateElement() {
    ElementNode.call(this, 'template');
    this.content = new DocumentFragment();
  }
  TemplateElement.prototype = Object.create(ElementNode.prototype);
  TemplateElement.prototype.constructor = TemplateElement;
  Object.defineProperty(TemplateElement.prototype, 'innerHTML', {
    get: function() { return this._innerHTML || ''; },
    set: function(html) { this._innerHTML = html; this.content = parseHTML(html); }
  });

  function parseHTML(html) {
    var frag = new DocumentFragment();
    var stack = [frag];
    var pos = 0;
    while (pos < html.length) {
      if (html[pos] === '<') {
        var closeTag = html.indexOf('>', pos);
        if (closeTag === -1) break;
        var tc = html.substring(pos + 1, closeTag);
        if (tc[0] === '/') { if (stack.length > 1) stack.pop(); }
        else {
          var sc = tc[tc.length - 1] === '/';
          if (sc) tc = tc.substring(0, tc.length - 1).trim();
          var si = tc.indexOf(' ');
          var tag = si > 0 ? tc.substring(0, si) : tc;
          tag = tag.trim();
          if (tag.length > 0) {
            var el = new ElementNode(tag);
            stack[stack.length - 1].appendChild(el);
            if (!sc) {
              var ve = ['br','hr','img','input','meta','link','area','base','col','embed','source','track','wbr'];
              if (ve.indexOf(tag.toLowerCase()) === -1) stack.push(el);
            }
          }
        }
        pos = closeTag + 1;
      } else {
        var nt = html.indexOf('<', pos);
        if (nt === -1) nt = html.length;
        var txt = html.substring(pos, nt);
        if (txt.length > 0) stack[stack.length - 1].appendChild(new TextNode(txt));
        pos = nt;
      }
    }
    return frag;
  }

  var docElement = new ElementNode('html');
  var body = new ElementNode('body');
  docElement.appendChild(body);
  var elementsById = {};

  var doc = {
    nodeType: 9,
    createElement: function(tag) {
      if (tag === 'template') return new TemplateElement();
      return new ElementNode(tag);
    },
    createTextNode: function(text) { return new TextNode(String(text)); },
    createDocumentFragment: function() { return new DocumentFragment(); },
    getElementById: function(id) {
      if (elementsById[id]) return elementsById[id];
      var el = new ElementNode('div');
      el.setAttribute('id', id);
      body.appendChild(el);
      elementsById[id] = el;
      return el;
    },
    body: body,
    documentElement: docElement,
    _eventListeners: {},
    addEventListener: function(e, h) {
      if (!this._eventListeners[e]) this._eventListeners[e] = [];
      this._eventListeners[e].push(h);
    },
    removeEventListener: function(e, h) {
      if (!this._eventListeners[e]) return;
      var idx = this._eventListeners[e].indexOf(h);
      if (idx >= 0) this._eventListeners[e].splice(idx, 1);
    },
    _dispatchOnDelegate: function(event) {
      if (this._eventListeners[event.type]) {
        for (var i = 0; i < this._eventListeners[event.type].length; i++) {
          this._eventListeners[event.type][i](event);
        }
      }
    }
  };

  globalThis.document = doc;
  globalThis.window = { document: doc };
})();
""".}

# The custom elements, on whichever document is there, only when no
# `customElements` registry exists yet (a real DOM's, or this shim's own on a
# second import).
{.emit: """
(function() {
  if (typeof globalThis.customElements !== 'undefined') return;
  var plainCreate = document.createElement;
  var proto = Object.getPrototypeOf(plainCreate.call(document, 'div'));
  var Base = proto.constructor;

  if (typeof proto.attachShadow !== 'function') {
    proto.attachShadow = function(opts) {
      var shadow = plainCreate.call(document, 'shadow-root');
      shadow._mode = (opts && opts.mode) || 'open';
      this._shadowRoot = shadow;
      return shadow;
    };
    Object.defineProperty(proto, 'shadowRoot', {
      get: function() { return this._shadowRoot || null; }
    });
  }

  function HTMLElement() {
    Base.call(this, 'div');
  }
  HTMLElement.prototype = Object.create(proto);
  HTMLElement.prototype.constructor = HTMLElement;
  globalThis.HTMLElement = HTMLElement;

  var registry = {};
  var customElementsShim = {
    __isonimShim: true,
    define: function(name, cls) { registry[name] = cls; },
    get: function(name) { return registry[name]; },
    // The attributes are set, then `connectedCallback` runs at once. A
    // shim simplification: a browser connects the element when it is
    // inserted into the document, not when it is created.
    create: function(name, attrs) {
      var Cls = registry[name];
      if (!Cls) throw new Error('Custom element not registered: ' + name);
      var instance = new Cls();
      if (attrs) {
        var keys = Object.keys(attrs);
        for (var i = 0; i < keys.length; i++)
          instance.setAttribute(keys[i], attrs[keys[i]]);
      }
      if (instance.connectedCallback) instance.connectedCallback();
      return instance;
    }
  };
  globalThis.customElements = customElementsShim;

  document.createElement = function(tag) {
    if (registry[tag]) return customElementsShim.create(tag);
    return plainCreate.call(this, tag);
  };
})();
""".}

import std/jsffi
import isonim/web/dom_api

proc createCustomInstance*(tagName: cstring;
                           attrs: varargs[(cstring, cstring)]): Element =
  ## A connected instance of the registered element `tagName`, with `attrs`
  ## set before it connects.
  let obj = newJsObject()
  for (k, v) in attrs:
    obj[k] = v
  {.emit: [result, " = globalThis.customElements.create(", tagName, ", ",
           obj, ");"].}

proc getShadowRoot*(el: Element): Element =
  ## The shadow root of `el`, nil when it has none.
  {.emit: [result, " = ", el, ".shadowRoot || null;"].}

proc getShadowTextContent*(el: Element): cstring =
  ## The text of the shadow root of `el`, empty when it has none.
  let sr = getShadowRoot(el)
  if sr.isNodeNil:
    return cstring""
  return sr.textContent

proc isCustomElementRegistered*(tagName: cstring): bool =
  ## Whether `tagName` is defined in the `customElements` registry.
  {.emit: [result, " = !!globalThis.customElements.get(", tagName, ");"].}
