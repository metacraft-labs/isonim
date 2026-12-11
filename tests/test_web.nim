## Tests for the web renderer (M7).
##
## These tests run under `nim js -r` which executes via Node.js.
## Since Node.js has no DOM, we inject a minimal DOM shim via {.emit.}.
## The shim isolates renderer registrations; event cancellation uses Node's
## real Event implementation, and dispatch preserves listener order and
## stopImmediatePropagation rather than substituting no-op event methods.

when not defined(js):
  {.error: "test_web must be compiled with the JS backend: nim js -r tests/test_web.nim".}

# Inject a minimal DOM shim before any imports that use `document`
{.emit: """
// ---- Minimal DOM shim for Node.js ----
(function() {
  if (typeof document !== 'undefined') return;

  var nodeIdCounter = 0;

  function TextNode(text) {
    this._id = ++nodeIdCounter;
    this.nodeType = 3;
    this.nodeName = '#text';
    this.data = text;
    this.textContent = text;
    this.parentNode = null;
    this.firstChild = null;
    this.nextSibling = null;
    this.childNodes = [];
  }
  TextNode.prototype.remove = function() {
    if (this.parentNode) this.parentNode.removeChild(this);
  };
  TextNode.prototype.cloneNode = function(deep) {
    return new TextNode(this.data);
  };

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
    this.innerHTML = '';
    this.style = {
      _props: {},
      setProperty: function(k, v) { this._props[k] = v; },
      removeProperty: function(k) { delete this._props[k]; },
      cssText: ''
    };
    this._eventListeners = {};
    this.disabled = false;
  }

  function updateSiblings(node) {
    var children = node.childNodes;
    node.firstChild = children.length > 0 ? children[0] : null;
    for (var i = 0; i < children.length; i++) {
      children[i].nextSibling = (i + 1 < children.length) ? children[i + 1] : null;
      children[i].parentNode = node;
    }
  }

  function setTextContent(node, val) {
    // Remove all children
    for (var i = 0; i < node.childNodes.length; i++) {
      node.childNodes[i].parentNode = null;
    }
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
      var result = '';
      for (var i = 0; i < this.childNodes.length; i++) {
        var c = this.childNodes[i];
        if (c.nodeType === 3) result += c.data;
        else result += c.textContent;
      }
      return result;
    },
    set: function(val) {
      setTextContent(this, val);
    }
  });

  // Override textContent setter for TextNode too
  Object.defineProperty(TextNode.prototype, 'textContent', {
    get: function() { return this.data; },
    set: function(val) { this.data = String(val); }
  });

  ElementNode.prototype.appendChild = function(child) {
    if (child.parentNode) child.parentNode.removeChild(child);
    // Handle DocumentFragment
    if (child.nodeType === 11) {
      var kids = child.childNodes.slice();
      for (var i = 0; i < kids.length; i++) {
        this.appendChild(kids[i]);
      }
      child.childNodes = [];
      updateSiblings(child);
      return child;
    }
    child.parentNode = this;
    this.childNodes.push(child);
    updateSiblings(this);
    return child;
  };

  ElementNode.prototype.insertBefore = function(newNode, refNode) {
    if (newNode.parentNode) newNode.parentNode.removeChild(newNode);
    if (refNode == null) {
      return this.appendChild(newNode);
    }
    // Handle DocumentFragment
    if (newNode.nodeType === 11) {
      var kids = newNode.childNodes.slice();
      for (var i = 0; i < kids.length; i++) {
        this.insertBefore(kids[i], refNode);
      }
      newNode.childNodes = [];
      updateSiblings(newNode);
      return newNode;
    }
    var idx = this.childNodes.indexOf(refNode);
    if (idx >= 0) {
      newNode.parentNode = this;
      this.childNodes.splice(idx, 0, newNode);
    } else {
      return this.appendChild(newNode);
    }
    updateSiblings(this);
    return newNode;
  };

  ElementNode.prototype.removeChild = function(child) {
    var idx = this.childNodes.indexOf(child);
    if (idx >= 0) {
      this.childNodes.splice(idx, 1);
      child.parentNode = null;
      child.nextSibling = null;
    }
    updateSiblings(this);
    return child;
  };

  ElementNode.prototype.replaceChild = function(newChild, oldChild) {
    var idx = this.childNodes.indexOf(oldChild);
    if (idx >= 0) {
      if (newChild.parentNode) newChild.parentNode.removeChild(newChild);
      oldChild.parentNode = null;
      oldChild.nextSibling = null;
      newChild.parentNode = this;
      this.childNodes[idx] = newChild;
    }
    updateSiblings(this);
    return oldChild;
  };

  ElementNode.prototype.remove = function() {
    if (this.parentNode) this.parentNode.removeChild(this);
  };

  ElementNode.prototype.cloneNode = function(deep) {
    var clone = new ElementNode(this.localName);
    clone.className = this.className;
    var attrKeys = Object.keys(this.attributes);
    for (var i = 0; i < attrKeys.length; i++) {
      clone.attributes[attrKeys[i]] = this.attributes[attrKeys[i]];
    }
    if (deep) {
      for (var j = 0; j < this.childNodes.length; j++) {
        clone.appendChild(this.childNodes[j].cloneNode(true));
      }
    }
    return clone;
  };

  ElementNode.prototype.setAttribute = function(name, value) {
    this.attributes[name] = value;
  };

  ElementNode.prototype.removeAttribute = function(name) {
    delete this.attributes[name];
  };

  ElementNode.prototype.getAttribute = function(name) {
    return this.attributes[name] || null;
  };

  ElementNode.prototype.addEventListener = function(event, handler) {
    if (!this._eventListeners[event]) this._eventListeners[event] = [];
    this._eventListeners[event].push(handler);
  };

  ElementNode.prototype.removeEventListener = function(event, handler) {
    if (!this._eventListeners[event]) return;
    var idx = this._eventListeners[event].indexOf(handler);
    if (idx >= 0) this._eventListeners[event].splice(idx, 1);
  };

  // Dispatch with real Event cancellation semantics. The DOM node shim
  // supplies target/currentTarget because Node's EventTarget is not this DOM.
  globalThis.__isonimTestDispatch = function(node, type, key) {
    const event = new Event(type, {cancelable: true});
    Object.defineProperty(event, 'target', {value: node});
    Object.defineProperty(event, 'currentTarget', {value: node});
    if (key !== undefined) Object.defineProperty(event, 'key', {value: key});
    let stopped = false;
    const stop = event.stopImmediatePropagation.bind(event);
    event.stopImmediatePropagation = function() { stopped = true; stop(); };
    for (const handler of (node._eventListeners[type] || []).slice()) {
      handler(event);
      if (stopped) break;
    }
    return event.defaultPrevented;
  };
  ElementNode.prototype.click = function() {
    if (!this.disabled) globalThis.__isonimTestDispatch(this, 'click');
  };

  // DocumentFragment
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
  DocumentFragment.prototype.replaceChild = ElementNode.prototype.replaceChild;
  Object.defineProperty(DocumentFragment.prototype, 'textContent', {
    get: function() {
      var result = '';
      for (var i = 0; i < this.childNodes.length; i++) {
        var c = this.childNodes[i];
        if (c.nodeType === 3) result += c.data;
        else result += c.textContent;
      }
      return result;
    },
    set: function(val) { setTextContent(this, val); }
  });
  DocumentFragment.prototype.cloneNode = function(deep) {
    var clone = new DocumentFragment();
    if (deep) {
      for (var i = 0; i < this.childNodes.length; i++) {
        clone.appendChild(this.childNodes[i].cloneNode(true));
      }
    }
    return clone;
  };

  // Template element: parses innerHTML into content fragment
  function TemplateElement() {
    ElementNode.call(this, 'template');
    this.content = new DocumentFragment();
  }
  TemplateElement.prototype = Object.create(ElementNode.prototype);
  TemplateElement.prototype.constructor = TemplateElement;
  Object.defineProperty(TemplateElement.prototype, 'innerHTML', {
    get: function() { return this._innerHTML || ''; },
    set: function(html) {
      this._innerHTML = html;
      this.content = parseHTML(html);
    }
  });

  // Minimal HTML parser (handles simple cases for testing)
  function parseHTML(html) {
    var frag = new DocumentFragment();
    var stack = [frag];
    var pos = 0;
    while (pos < html.length) {
      if (html[pos] === '<') {
        var closeTag = html.indexOf('>', pos);
        if (closeTag === -1) break;
        var tagContent = html.substring(pos + 1, closeTag);
        if (tagContent[0] === '/') {
          // Closing tag
          if (stack.length > 1) stack.pop();
        } else {
          // Opening tag (possibly self-closing)
          var selfClosing = tagContent[tagContent.length - 1] === '/';
          if (selfClosing) tagContent = tagContent.substring(0, tagContent.length - 1).trim();
          var spaceIdx = tagContent.indexOf(' ');
          var tag = spaceIdx > 0 ? tagContent.substring(0, spaceIdx) : tagContent;
          tag = tag.trim();
          if (tag.length > 0) {
            var el = new ElementNode(tag);
            stack[stack.length - 1].appendChild(el);
            if (!selfClosing) {
              // Check for void elements
              var voidElements = ['br', 'hr', 'img', 'input', 'meta', 'link', 'area', 'base', 'col', 'embed', 'source', 'track', 'wbr'];
              if (voidElements.indexOf(tag.toLowerCase()) === -1) {
                stack.push(el);
              }
            }
          }
        }
        pos = closeTag + 1;
      } else {
        // Text node
        var nextTag = html.indexOf('<', pos);
        if (nextTag === -1) nextTag = html.length;
        var text = html.substring(pos, nextTag);
        if (text.length > 0) {
          stack[stack.length - 1].appendChild(new TextNode(text));
        }
        pos = nextTag;
      }
    }
    return frag;
  }

  // Document object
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
    createTextNode: function(text) {
      return new TextNode(String(text));
    },
    createDocumentFragment: function() {
      return new DocumentFragment();
    },
    getElementById: function(id) {
      if (elementsById[id]) return elementsById[id];
      // Auto-create for testing
      var el = new ElementNode('div');
      el.setAttribute('id', id);
      body.appendChild(el);
      elementsById[id] = el;
      return el;
    },
    body: body,
    documentElement: docElement,
    _eventListeners: {},
    addEventListener: function(event, handler) {
      if (!this._eventListeners[event]) this._eventListeners[event] = [];
      this._eventListeners[event].push(handler);
    },
    removeEventListener: function(event, handler) {
      if (!this._eventListeners[event]) return;
      var idx = this._eventListeners[event].indexOf(handler);
      if (idx >= 0) this._eventListeners[event].splice(idx, 1);
    },
    // Helper for tests to dispatch events
    _dispatchOnDelegate: function(event) {
      if (this._eventListeners[event.type]) {
        for (var i = 0; i < this._eventListeners[event.type].length; i++) {
          this._eventListeners[event.type][i](event);
        }
      }
    }
  };

  // Make document globally available
  if (typeof globalThis !== 'undefined') {
    globalThis.document = doc;
    globalThis.window = { document: doc };
  } else if (typeof global !== 'undefined') {
    global.document = doc;
    global.window = { document: doc };
  }
})();
""".}

import unittest
import isonim/web/dom_api
import isonim/web/client
import isonim/web/events
import isonim/rxcore

# Helper to get text content from a node tree
proc getTextContent(n: Node): cstring =
  n.textContent

# Helper to create a fresh container element for each test
proc makeContainer(): Element =
  document.createElement("div")

suite "Web Renderer - template":
  test "test_template_clone - template creates reusable DOM template; cloning produces identical subtree":
    let tmpl = tmpl("<div><span></span><p></p></div>")
    let a = tmpl()
    let b = tmpl()

    # Both should be element nodes
    check a.nodeType == 1
    check b.nodeType == 1

    # They should be distinct objects (cloned, not same reference)
    check cast[int](a) != cast[int](b)

    # Both should have the same structure: div > span + p
    check a.firstChild.nodeType == 1  # span
    check a.firstChild.nextSibling.nodeType == 1  # p
    check b.firstChild.nodeType == 1  # span
    check b.firstChild.nextSibling.nodeType == 1  # p

    # Tag names should match
    var aTag, bTag, aChildTag, bChildTag: cstring
    {.emit: [aTag, " = ", a, ".tagName;"].}
    {.emit: [bTag, " = ", b, ".tagName;"].}
    {.emit: [aChildTag, " = ", a, ".firstChild.tagName;"].}
    {.emit: [bChildTag, " = ", b, ".firstChild.tagName;"].}
    check aTag == bTag
    check aChildTag == bChildTag

suite "Web Renderer - insert":
  test "test_insert_reactive_text - insert with signal accessor updates DOM text node on signal change":
    let container = makeContainer()
    let count = createSignal(0)

    createRoot do (dispose: proc()):
      insert(container, proc(): cstring = cstring($count.val))

      # Initial value should be rendered
      check container.getTextContent() == "0"

      # Update the signal
      count.val = 42
      check container.getTextContent() == "42"

      # Update again
      count.val = -7
      check container.getTextContent() == "-7"

      dispose()

suite "Web Renderer - events":
  test "test_event_delegation - delegateEvents + click on child triggers delegated callback":
    let container = makeContainer()
    var clicked = false
    var clickCount = 0

    let button = document.createElement("button")
    container.Node.appendChild(button.Node)

    # Set up delegated event handler on the button
    addEventListenerWeb(button.Node, "click", proc(ev: Event) =
      clicked = true
      inc clickCount
    , delegate = true)

    # Register delegation for click events
    delegateEvents(["click"])

    # Simulate a click event by dispatching through the document's delegation handler
    # The eventHandler walks up from target looking for $$click property
    var evt: Event
    {.emit: [evt, " = { type: 'click', target: ", button, ", currentTarget: document, cancelBubble: false };"].}

    # Dispatch through document's registered listener
    {.emit: ["document._dispatchOnDelegate(", evt, ");"].}

    check clicked == true
    check clickCount == 1

    # Click again
    {.emit: [evt, " = { type: 'click', target: ", button, ", currentTarget: document, cancelBubble: false };"].}
    {.emit: ["document._dispatchOnDelegate(", evt, ");"].}

    check clickCount == 2

    clearDelegatedEvents()

suite "Web Renderer - render":
  test "test_render_mount - render mounts component tree into target element":
    # Get a fresh element (auto-created by our shim)
    let target = document.getElementById("test-mount-target")
    # Clear it
    target.textContent = ""

    let cleanup = render(
      proc(): Node =
        let el = tmpl("<div><h1></h1></div>")()
        let h1 = el.firstChild
        insert(h1, cstring"Mounted!")
        el
      ,
      target
    )

    # The target should now contain our rendered tree
    check target.firstChild.nodeType == 1  # div

    var h1Text: cstring
    {.emit: [h1Text, " = ", target, ".firstChild.firstChild.textContent;"].}
    check h1Text == "Mounted!"

    # Cleanup should clear the target
    cleanup()
    check target.firstChild.isNodeNil

suite "Web Renderer - counter demo compilation":
  test "test_counter_demo_works - counter component compiles and runs":
    # This test verifies that the counter pattern compiles and the
    # reactive wiring works correctly under Node.js with our DOM shim.
    let target = document.getElementById("test-counter-target")
    target.textContent = ""

    let count = createSignal(0)

    createRoot do (dispose: proc()):
      let el = tmpl("<div><span></span></div>")()
      let span = el.firstChild

      insert(span, proc(): cstring = cstring($count.val))
      target.Node.appendChild(el)

      # Check initial render
      check span.textContent == "0"

      # Simulate increment
      count.val = count.val + 1
      check span.textContent == "1"

      # Simulate decrement
      count.val = count.val - 1
      check span.textContent == "0"

      # Multiple updates
      count.val = 99
      check span.textContent == "99"

      dispose()

# The existing DOM shim records all listener registrations. Dispatch its full
# listener list, so duplicate DSL/imperative registration cannot hide here.
import isonim/web/web_renderer
import std/jsffi
import isonim/editor/views/choice_row

proc dispatchChoiceEvent[N](node: N; event, key: cstring): bool
  {.importjs: "globalThis.__isonimTestDispatch(#, #, #)".}

proc dispatchPlainChoiceEvent[N](node: N): bool
  {.importjs: "globalThis.__isonimTestDispatch(#, 'keydown')".}

template checkChoiceDom(R, N: typedesc) =
  createRoot proc(dispose: proc()) =
    var calls = 0
    let row = renderCompactChoiceRow[R, N](R(), "", "Choices", @[
      CompactChoiceOption(label: "First", enabled: true, onChoose: proc() = inc calls),
      CompactChoiceOption(label: "Second", enabled: true, onChoose: proc() = inc calls)],
      visibleLimit = 1)
    for chip in row.optionNodes:
      let before = calls
      discard dispatchChoiceEvent(chip, "click", "")
      check calls == before + 1
      check not dispatchPlainChoiceEvent(chip)
      check calls == before + 1
      check not dispatchChoiceEvent(chip, "keydown", "Tab")
      check calls == before + 1
      check dispatchChoiceEvent(chip, "keydown", "Enter")
      check calls == before + 2
      check dispatchChoiceEvent(chip, "keydown", " ")
      check calls == before + 3
    dispose()

suite "Choice-row DOM registrations":
  test "WebRenderer dispatches each choice exactly once":
    checkChoiceDom(WebRenderer, dom_api.Element)

  test "event shim preserves listener order and immediate cancellation":
    let target = document.createElement("button")
    var calls: seq[int]
    target.Node.addEventListener("click", proc(ev: Event) = calls.add(1))
    target.Node.addEventListener("click", proc(ev: Event) =
      calls.add(2)
      proc stop(event: Event) {.importjs: "#.stopImmediatePropagation()".}
      stop(ev)
      proc prevent(event: Event) {.importjs: "#.preventDefault()".}
      prevent(ev))
    target.Node.addEventListener("click", proc(ev: Event) = calls.add(3))
    check dispatchChoiceEvent(target, "click", "")
    check calls == @[1, 2]

suite "WebRenderer element navigation and form state":
  # The calls `tests/test_renderer_element_nav.nim` drives through
  # `MockRenderer`, here over the DOM shim.

  test "firstElementChild / nextElementSibling skip text nodes":
    let r = WebRenderer()
    let parent = r.createElement("ul")
    r.appendChild(parent, r.createTextNode("lead"))
    let a = r.createElement("li")
    let b = r.createElement("li")
    r.appendChild(parent, a)
    r.appendChild(parent, r.createTextNode(" "))
    r.appendChild(parent, b)
    check r.firstElementChild(parent) == a
    check r.nextElementSibling(a) == b
    check r.isNilNode(r.nextElementSibling(b))
    check not r.isNilNode(a)

  test "getAttribute answers the empty string for an absent attribute":
    let r = WebRenderer()
    let e = r.createElement("div")
    r.setAttribute(e, "data-k", "v")
    check r.getAttribute(e, "data-k") == "v"
    check r.getAttribute(e, "data-missing") == ""

  test "input value and checked state are the element's properties":
    let r = WebRenderer()
    let input = r.createElement("input")
    r.setInputValue(input, "abc")
    check r.inputValue(input) == "abc"
    r.setChecked(input, true)
    check input.toJs.checked.to(bool)
    r.setChecked(input, false)
    check not input.toJs.checked.to(bool)

suite "WebRenderer skips writes of the value a node already holds":
  # Each node's own `setAttribute` and `textContent` setter are wrapped to
  # count the writes that reach the DOM shim. A real DOM records every one of
  # them as a mutation, same value or not.
  proc countWrites(n: Node) {.importjs: """(function(n) {
    n.__writes = 0;
    var setAttr = n.setAttribute;
    if (setAttr) n.setAttribute = function(k, v) { n.__writes++; return setAttr.call(n, k, v); };
    var text = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(n), 'textContent');
    Object.defineProperty(n, 'textContent', {
      configurable: true,
      get: function() { return text.get.call(n); },
      set: function(v) { n.__writes++; text.set.call(n, v); }
    });
  })(#)""".}
  proc writes(n: Node): int {.importjs: "#.__writes".}

  test "an attribute is written only when its value changes":
    let r = WebRenderer()
    let e = r.createElement("span")
    countWrites(Node(e))
    r.setAttribute(e, "class", "badge")
    r.setAttribute(e, "class", "badge")
    r.setAttribute(e, "aria-label", "hop 2")
    r.setAttribute(e, "aria-label", "hop 2")
    check writes(Node(e)) == 2
    r.setAttribute(e, "class", "badge low")
    check writes(Node(e)) == 3
    check r.getAttribute(e, "class") == "badge low"
    # An attribute removed since is absent, not equal: it is written again.
    r.removeAttribute(e, "aria-label")
    r.setAttribute(e, "aria-label", "hop 2")
    check writes(Node(e)) == 4
    check r.getAttribute(e, "aria-label") == "hop 2"

  test "text is written only when it changes":
    let r = WebRenderer()
    let e = r.createElement("span")
    countWrites(Node(e))
    r.setTextContent(e, "10")
    r.setTextContent(e, "10")
    check writes(Node(e)) == 1
    r.setTextContent(e, "11")
    check writes(Node(e)) == 2
    check Node(e).textContent == "11"

    let t = r.createTextNode("a")
    countWrites(t)
    r.setTextContent(t, "a")
    check writes(t) == 0
    r.setTextContent(t, "b")
    check writes(t) == 1
    check t.textContent == "b"

  test "an element whose text is split over several children is rewritten":
    let r = WebRenderer()
    let e = r.createElement("div")
    r.appendChild(e, r.createTextNode("1"))
    let inner = r.createElement("b")
    r.appendChild(inner, r.createTextNode("0"))
    r.appendChild(e, inner)
    countWrites(Node(e))
    # The concatenated text already reads "10", but the write replaces the
    # two children with one text node, so it must happen.
    r.setTextContent(e, "10")
    check writes(Node(e)) == 1
    check Node(e).firstChild.nextSibling.isNil

  test "an element whose text node is followed by another child is rewritten":
    let r = WebRenderer()
    let e = r.createElement("div")
    r.appendChild(e, r.createTextNode("10"))
    r.appendChild(e, r.createElement("br"))
    countWrites(Node(e))
    # The first child already holds "10", but the `br` after it goes only
    # when the text is written.
    r.setTextContent(e, "10")
    check writes(Node(e)) == 1
    check Node(e).firstChild.nodeType == 3
    check Node(e).firstChild.nextSibling.isNil

  test "an element whose only child is an element holding the text is rewritten":
    let r = WebRenderer()
    let e = r.createElement("div")
    let inner = r.createElement("b")
    r.appendChild(inner, r.createTextNode("10"))
    r.appendChild(e, inner)
    countWrites(Node(e))
    r.setTextContent(e, "10")
    check writes(Node(e)) == 1
    check Node(e).firstChild.nodeType == 3
    check $Node(e).textContent == "10"

suite "WebRenderer markup and style writes":
  proc styleOf(e: Element; prop: cstring): cstring {.importjs: "(#.style[#])".}
  proc innerHtmlOf(e: Element): cstring {.importjs: "#.innerHTML".}

  test "setStyle writes the element's style property":
    let r = WebRenderer()
    let e = r.createElement("div")
    r.setStyle(e, "color", "red")
    check styleOf(e, "color") == "red"
    r.setStyle(e, "color", "blue")
    check styleOf(e, "color") == "blue"

  test "setInnerHtml writes the element's markup":
    let r = WebRenderer()
    let e = r.createElement("div")
    r.setInnerHtml(e, "<b>x</b>")
    check innerHtmlOf(e) == "<b>x</b>"

  test "appendRawHtml appends the parsed nodes after the existing children":
    let r = WebRenderer()
    let e = r.createElement("div")
    r.appendChild(e, r.createTextNode("a"))
    r.appendRawHtml(e, "<b>x</b><i>y</i>")
    check $Node(e).textContent == "axy"
    let b = Node(e).firstChild.nextSibling
    check b.nodeType == 1
    check $Element(b).tagName == "B"
    check $Element(b.nextSibling).tagName == "I"
    check b.nextSibling.nextSibling.isNil

suite "Event delegation":
  proc listenerCount(event: cstring): int {.importjs:
    "((document._eventListeners[#] || []).length)".}
  proc fire(event: cstring; target: Node) {.importjs:
    "document._dispatchOnDelegate({type: #, target: #, cancelBubble: false})".}

  test "a delegated handler on an ancestor runs for an event on a descendant":
    let outer = document.createElement("div")
    let inner = document.createElement("span")
    outer.Node.appendChild(inner.Node)
    var outerRuns = 0
    let onUp = proc(ev: Event) = inc outerRuns
    addEventListenerWeb(outer.Node, "mouseup", onUp, delegate = true)
    delegateEvents(["mouseup"])
    fire("mouseup", inner.Node)
    check outerRuns == 1
    clearDelegatedEvents()

  test "cancelBubble set by a handler stops the walk to the ancestors":
    let outer = document.createElement("div")
    let inner = document.createElement("span")
    outer.Node.appendChild(inner.Node)
    var log: seq[string]
    let onOuter = proc(ev: Event) = log.add "outer"
    let onInner = proc(ev: Event) =
      log.add "inner"
      ev.cancelBubble = true
    addEventListenerWeb(outer.Node, "mousedown", onOuter, delegate = true)
    addEventListenerWeb(inner.Node, "mousedown", onInner, delegate = true)
    delegateEvents(["mousedown"])
    fire("mousedown", inner.Node)
    check log == @["inner"]
    clearDelegatedEvents()

  test "a handler's data is passed to it before the event":
    let button = document.createElement("button")
    {.emit: [button, """["$$keyup"] = function(data, ev) {
      this.__seen = [data, ev.type]; };""", button, """["$$keyupData"] = 42;"""].}
    delegateEvents([cstring"keyup"])
    fire("keyup", button.Node)
    var data: int
    var kind: cstring
    {.emit: [data, " = ", button, ".__seen[0]; ", kind, " = ", button, ".__seen[1];"].}
    check data == 42
    check kind == "keyup"
    clearDelegatedEvents()

  test "each event name is delegated once, by either overload":
    delegateEvents([cstring"keydown"])
    delegateEvents([cstring"keydown"])
    check listenerCount("keydown") == 1
    delegateEvents(["focusin"])
    delegateEvents(["focusin"])
    check listenerCount("focusin") == 1
    clearDelegatedEvents()

  test "clearDelegatedEvents removes the listeners, and delegating again restores them":
    let button = document.createElement("button")
    var runs = 0
    let onInput = proc(ev: Event) = inc runs
    addEventListenerWeb(button.Node, "input", onInput, delegate = true)
    delegateEvents(["input"])
    check listenerCount("input") == 1
    clearDelegatedEvents()
    check listenerCount("input") == 0
    fire("input", button.Node)
    check runs == 0
    delegateEvents(["input"])
    check listenerCount("input") == 1
    fire("input", button.Node)
    check runs == 1
    clearDelegatedEvents()

suite "insert and render":
  proc stepAccessor(values: JsObject; step: typeof(createSignal(0))): JsRoot =
    ## A reactive accessor answering `values[step]`, as compiled templates
    ## hand `insert` one.
    let f = proc(): JsRoot =
      let i = step.val
      {.emit: [result, " = ", values, "[", i, "];"].}
    {.emit: [result, " = ", f, ";"].}

  proc childTags(n: Node): seq[string] =
    var c = n.firstChild
    while not c.isNodeNil:
      if c.nodeType == 1: result.add $Element(c).tagName
      elif c.nodeType == 3: result.add "#" & $c.textContent
      c = c.nextSibling

  test "a number is inserted as its text":
    let parent = makeContainer()
    let step = createSignal(0)
    var values: JsObject
    {.emit: [values, " = [42, 7];"].}
    createRoot proc(dispose: proc()) =
      insert(parent.Node, stepAccessor(values, step))
      check $parent.Node.textContent == "42"
      step.val = 1
      check $parent.Node.textContent == "7"
      dispose()

  test "a node replaces the node inserted before it":
    let parent = makeContainer()
    let step = createSignal(0)
    let a = document.createElement("a")
    let b = document.createElement("b")
    var values: JsObject
    {.emit: [values, " = [", a, ", ", b, "];"].}
    createRoot proc(dispose: proc()) =
      insert(parent.Node, stepAccessor(values, step))
      check childTags(parent.Node) == @["A"]
      step.val = 1
      check childTags(parent.Node) == @["B"]
      dispose()

  test "a new array replaces the nodes of the previous one":
    let parent = makeContainer()
    let step = createSignal(0)
    let a = document.createElement("a")
    let b = document.createElement("b")
    let i = document.createElement("i")
    var values: JsObject
    {.emit: [values, " = [[", a, "], [", b, ", ", i, "]];"].}
    createRoot proc(dispose: proc()) =
      insert(parent.Node, stepAccessor(values, step))
      check childTags(parent.Node) == @["A"]
      step.val = 1
      check childTags(parent.Node) == @["B", "I"]
      dispose()

  test "before a marker, null and an empty array remove what was inserted":
    let parent = makeContainer()
    let marker = document.createElement("hr")
    parent.Node.appendChild(marker.Node)
    let step = createSignal(0)
    let a = document.createElement("a")
    let b = document.createElement("b")
    let i = document.createElement("i")
    var values: JsObject
    {.emit: [values, " = [", a, ", null, [", b, ", ", i, "], []];"].}
    createRoot proc(dispose: proc()) =
      insert(parent.Node, stepAccessor(values, step), marker.Node)
      check childTags(parent.Node) == @["A", "HR"]
      step.val = 1
      check childTags(parent.Node) == @["#", "HR"]
      step.val = 2
      check childTags(parent.Node) == @["B", "I", "HR"]
      step.val = 3
      check childTags(parent.Node) == @["#", "HR"]
      dispose()

  test "without a marker, null and false remove the text inserted before them":
    # Without a marker the insertion owns the parent, so a null or false
    # value empties it: the old text goes and no placeholder is left.
    let parent = makeContainer()
    let step = createSignal(0)
    var values: JsObject
    {.emit: [values, " = ['hello', null, 'hello', false];"].}
    createRoot proc(dispose: proc()) =
      insert(parent.Node, stepAccessor(values, step))
      check childTags(parent.Node) == @["#hello"]
      step.val = 1
      check childTags(parent.Node) == newSeq[string]()
      step.val = 2
      check childTags(parent.Node) == @["#hello"]
      step.val = 3
      check childTags(parent.Node) == newSeq[string]()
      dispose()

  test "render's disposer stops the tree's effects and empties the element":
    let target = makeContainer()
    let count = createSignal(0)
    var runs = 0
    let dispose = render(proc(): Node =
      let span = document.createElement("span")
      createRenderEffect proc() =
        inc runs
        span.Node.textContent = cstring($count.val)
      span.Node, target)
    check runs == 1
    check $target.Node.textContent == "0"
    count.val = 1
    check runs == 2
    dispose()
    check target.Node.firstChild.isNodeNil
    count.val = 2
    check runs == 2

suite "attribute, class and style setters":
  proc attr(e: Element; name: cstring): cstring {.importjs: "#.getAttribute(#)".}
  proc hasAttr(e: Element; name: cstring): bool {.importjs:
    "(function(e, n) { return Object.prototype.hasOwnProperty.call(e.attributes, n); })(#, #)".}
  proc styleProp(e: Element; name: cstring): cstring {.importjs:
    "(#.style._props[#] ?? null)".}

  test "setAttributeWeb sets a value and removes the attribute for nil":
    let e = document.createElement("div")
    setAttributeWeb(e, "title", "x")
    check attr(e, "title") == "x"
    setAttributeWeb(e, "title", nil)
    check attr(e, "title").isNil

  test "setBoolAttribute sets an empty attribute for true and removes it for false":
    let e = document.createElement("input")
    setBoolAttribute(e, "disabled", true)
    check hasAttr(e, "disabled")
    setBoolAttribute(e, "disabled", false)
    check not hasAttr(e, "disabled")

  test "setClassName sets the class and removes it for nil":
    let e = document.createElement("div")
    setClassName(e, "row")
    check e.className == "row"
    e.setAttribute("class", "row")
    setClassName(e, nil)
    check attr(e, "class").isNil

  test "setStyle sets a property and removes it for nil":
    let e = document.createElement("div")
    setStyle(e, "color", "red")
    check styleProp(e, "color") == "red"
    setStyle(e, "color", nil)
    check styleProp(e, "color").isNil
