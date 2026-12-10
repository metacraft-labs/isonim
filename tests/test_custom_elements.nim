## Tests for Web Components support (M28).
##
## Runs under `nim js -r`.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node has
## no DOM, no `HTMLElement` and no `customElements`: the DOM shim
## `helpers/custom_elements_shim` supplies a small DOM, the `HTMLElement`
## base class, `attachShadow`, and the `customElements` registry with the
## connection a browser makes when an element enters the document (`create`).
## `registerCustomElement`, the element class it defines and the reactive
## core are the real ones.

when not defined(js):
  {.error: "test_custom_elements must be compiled with the JS backend".}

import helpers/custom_elements_shim

import unittest
import std/[jsffi]
import isonim/web/dom_api
import isonim/web/custom_element
import isonim/core/[signals, computation]
import isonim/rxcore

# ---- Tests ----

suite "Web Components - Registration":
  test "registerCustomElement registers the tag":
    registerCustomElement(
      cstring"test-reg",
      [propDef(cstring"value", cstring"default")],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        let el = document.createElement("span")
        el.textContent = cstring"registered"
        ctx.renderRoot.appendChild(el)
    )
    check isCustomElementRegistered(cstring"test-reg")

  test "custom element renders into shadow root":
    registerCustomElement(
      cstring"test-shadow",
      [propDef(cstring"label", cstring"hello")],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        let span = document.createElement("span")
        span.textContent = getProp(cstring"label")
        ctx.renderRoot.appendChild(span)
      ,
      useShadow = true
    )

    let el = createCustomInstance(cstring"test-shadow")
    let shadowContent = getShadowTextContent(el)
    check shadowContent == cstring"hello"

  test "custom element reads attributes":
    registerCustomElement(
      cstring"test-attrs",
      [propDef(cstring"name", cstring"World")],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        let span = document.createElement("span")
        span.textContent = cstring"Hello, " & getProp(cstring"name")
        ctx.renderRoot.appendChild(span)
    )

    let el = createCustomInstance(cstring"test-attrs", (cstring"name", cstring"IsoNim"))
    check getShadowTextContent(el) == cstring"Hello, IsoNim"

  test "custom element uses default prop values":
    registerCustomElement(
      cstring"test-defaults",
      [propDef(cstring"count", cstring"42")],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        let span = document.createElement("span")
        span.textContent = cstring"Count: " & getProp(cstring"count")
        ctx.renderRoot.appendChild(span)
    )

    let el = createCustomInstance(cstring"test-defaults")
    check getShadowTextContent(el) == cstring"Count: 42"

suite "Web Components - Reactive":
  test "custom element with reactive signal":
    # We test reactivity by having the render function store a setter
    # on the element, then calling it from outside.
    registerCustomElement(
      cstring"test-reactive",
      [propDef(cstring"initial", cstring"0")],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        var initVal = 0
        let initStr = getProp(cstring"initial")
        {.emit: [initVal, " = parseInt(", initStr, ") || 0;"].}

        let count = createSignal(initVal)

        let span = document.createElement("span")
        createRenderEffect do:
          span.textContent = cstring($count.val)
        ctx.renderRoot.appendChild(span)

        # Store a setter closure on the element for test access
        let setter = proc(v: int) =
          count.val = v
        {.emit: [ctx.element, "._setCount = ", setter, ";"].}
    )

    createRoot do (dispose: proc()):
      let el = createCustomInstance(cstring"test-reactive", (cstring"initial", cstring"5"))
      check getShadowTextContent(el) == cstring"5"

      # Update the signal via the stored setter
      {.emit: [el, "._setCount(10);"].}
      check getShadowTextContent(el) == cstring"10"

      dispose()

  test "custom element without shadow DOM":
    registerCustomElement(
      cstring"test-noshadow",
      [propDef(cstring"msg", cstring"no shadow")],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        let span = document.createElement("span")
        span.textContent = getProp(cstring"msg")
        ctx.renderRoot.appendChild(span)
      ,
      useShadow = false
    )

    let el = createCustomInstance(cstring"test-noshadow")
    # Without shadow DOM, content is in the element itself
    check el.textContent == cstring"no shadow"

  test "custom element with multiple props":
    registerCustomElement(
      cstring"test-multiprops",
      [
        propDef(cstring"first", cstring"John"),
        propDef(cstring"last", cstring"Doe")
      ],
      proc(ctx: CustomElementContext, getProp: proc(name: cstring): cstring) =
        let span = document.createElement("span")
        span.textContent = getProp(cstring"first") & cstring" " & getProp(cstring"last")
        ctx.renderRoot.appendChild(span)
    )

    let el = createCustomInstance(cstring"test-multiprops",
      (cstring"first", cstring"Jane"), (cstring"last", cstring"Smith"))
    check getShadowTextContent(el) == cstring"Jane Smith"
