## The custom-elements DOM shim (`helpers/custom_elements_shim`) is a module
## that any test imports, as `test_custom_elements` does, so code built on
## `isonim/web/custom_element` runs under Node with the one stand-in IsoNim's
## own tests use. This test is such a consumer, in a module of its own, on
## top of `helpers/ssr_dom_shim` as a site's docs tests that also render and
## hydrate pages would be:
##
## - `HTMLElement` and `customElements` exist, a registered tag is in the
##   registry, and an instance is an `HTMLElement`;
## - an instance renders into its shadow root, from its attributes and from
##   the defaults;
## - `document.createElement` of a registered tag gives a connected instance;
## - without shadow DOM the element itself holds what it renders;
## - an instance is a node of the server-rendering shim's tree: appended to
##   a container parsed from server markup, its text reads back through the
##   container's `textContent`.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Two
## stand-ins, because Node has no DOM. (1) `helpers/ssr_dom_shim`: elements,
## text, attributes and the server's markup parsed into a tree. (2)
## `helpers/custom_elements_shim`: the `HTMLElement` base class, the
## `customElements` registry, `attachShadow`, and a `create` that connects
## an instance as soon as it is made (a shim simplification: a browser
## connects an element when it is inserted into the document).
## `registerCustomElement` and the element class it defines are the real ones.

when not defined(js):
  {.error: "test_custom_elements_shim must be compiled with the JS backend".}

import helpers/ssr_dom_shim
import helpers/custom_elements_shim

import unittest
import isonim/web/dom_api
import isonim/web/custom_element

proc greet(ctx: CustomElementContext; getProp: proc(name: cstring): cstring) =
  let span = document.createElement("span")
  span.textContent = cstring("Hello, " & $getProp(cstring"name"))
  ctx.renderRoot.appendChild(span)

registerCustomElement(cstring"shim-greet",
  [propDef(cstring"name", cstring"World")], greet)
registerCustomElement(cstring"shim-light",
  [propDef(cstring"name", cstring"light")], greet, useShadow = false)

proc isHtmlElement(el: Element): bool =
  {.emit: [result, " = ", el, " instanceof HTMLElement;"].}

suite "custom-elements shim, imported by another module":
  test "the registry holds a registered tag, and instances are HTMLElements":
    check isCustomElementRegistered(cstring"shim-greet")
    check not isCustomElementRegistered(cstring"shim-unknown")
    check isHtmlElement(createCustomInstance(cstring"shim-greet"))

  test "an instance renders into its shadow root from attributes and defaults":
    check getShadowTextContent(createCustomInstance(cstring"shim-greet",
      (cstring"name", cstring"IsoNim"))) == cstring"Hello, IsoNim"
    check getShadowTextContent(createCustomInstance(cstring"shim-greet")) ==
      cstring"Hello, World"

  test "document.createElement of a registered tag gives a connected instance":
    # The shim connects the instance on creation, a simplification: a
    # browser runs `connectedCallback` only when the element is inserted.
    let el = document.createElement("shim-greet")
    check isHtmlElement(el)
    check getShadowTextContent(el) == cstring"Hello, World"

  test "without shadow DOM the element holds what it renders":
    let el = createCustomInstance(cstring"shim-light")
    check getShadowRoot(el).isNodeNil
    check el.textContent == cstring"Hello, light"

  test "an instance is a node of the server-rendering shim's tree":
    let container = makeServerContainer("<section><p>before</p></section>")
    let section = container.firstChild
    section.appendChild(createCustomInstance(cstring"shim-light",
      (cstring"name", cstring"after")))
    check container.textContent == cstring"beforeHello, after"
