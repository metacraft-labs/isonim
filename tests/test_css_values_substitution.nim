## `var()`, `env()`, `attr()`, `if()` and `inherit()` in a value: their
## structure is judged, what stands around them is not.
##
## No mocks: the values go through the entry the library offers.
##
## Run native:  nim c -r tests/test_css_values_substitution.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_substitution.js tests/test_css_values_substitution.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_substitution.js

import std/unittest
import isonim/css/values/validation

# Templates: a `check` in a procedure outside of a test does not fail the test.
template judged(verdictKind: CssVerdictKind; named: string; values: varargs[string]) =
  for value in values:
    checkpoint value
    let verdict = validateCssValue("width", value)
    check verdict.kind == verdictKind
    check verdict.name == named

template good(values: varargs[string]) = judged(cvkValid, "", values)
template bad(named: string; values: varargs[string]) =
  judged(cvkBadReference, named, values)

suite "CSS substitution functions":
  test "a value with a reference is valid whatever surrounds it":
    good "var(--a)", "1px banana var(--a)", "calc(var(--a) + 1px)", "foo(var(--a))",
      "VAR(--a)", "inherit var(--a)", "[ var(--a) ]", "{ var(--a) }"
    judged(cvkNotAValue, "", "var(--a);", "var(--a) !important", "var(--a", "var(--a) )")
    check validateCssValue("no-such-property", "var(--a)").kind == cvkValid

  test "var() and inherit() take a custom property and a fallback":
    good "var(--a,)", "var(--a, 1px, 2px)", "var( --a , banana )", "var(--é)",
      "var(--a, var(--b))", "inherit(--a)", "inherit(--a, 1px)", "var(--a, {b: c;})",
      "var(var(--x))", "inherit(var(--x), 1px)"
    bad "var", "var()", "var(a)", "var(--)", "var(--a 1px)", "var(1px)", "var(--a --b)",
      "var(, 1px)", "var(--a, 1px;)", "var(--a, !)", "var(--a, var(b))"
    bad "inherit", "inherit(color)", "inherit()"

  test "env() takes a name, indices and a fallback":
    good "env(safe-area-inset-top)", "env(x 1 0)", "env(x 1, 20px)", "env(x,)",
      "env(x -0)", "env(x calc(1))", "env(var(--x))"
    bad "env", "env()", "env(1)", "env(x -1)", "env(x 1.5)", "env(inherit)", "env(x y)"

  test "attr() takes a name, a type and a fallback":
    good "attr(title)", "attr(data-w px)", "attr(data-w %, 1px)", "attr(ns|a)",
      "attr(|a)", "attr(a raw-string)", "attr(a type(<length>), 1px)", "attr(a type(*))",
      "attr(a number)", "attr(var(--x))", "attr(a type(<length>+ | auto | <color>#))",
      "attr(a type('<length>'))", "attr(a type(<transform-list>))"
    bad "attr", "attr()", "attr(a b)", "attr(a type())", "attr(a type(1px))",
      "attr(a type(<banana>))", "attr(a type(<length> |))", "attr(a type(<length> auto))",
      "attr(a type(<transform-list>+))", "attr(a type(<length))", "attr(a type(<length auto))", "attr(ns | a)", "attr(ns|)",
      "attr(1px)", "attr(a px px)"

  test "if() takes conditions with values":
    good "if(style(--a: b): 1px)", "if(media(print): 1px; else: 2px)",
      "if(not supports(display: grid): 1px; else: 2px;)", "if(else: 1px)",
      "if((style(--a) or style(--b)) and media(print): 1px)", "if(style(--a):)",
      "if(var(--c): 1px)", "if(var(--c) and style(--a): 1px)", "if(var(--c) style(--a): 1px)"
    # A test that means nothing is false, and no error.
    good "if(foo(a): 1px)", "if((1px): 1px)", "if((): 1px)", "if(style(): 1px)"
    bad "if", "if()", "if(1px)", "if(style(--a) 1px)",
      "if(style(--a) or style(--b) and style(--c): 1px)",
      "if(else and style(--a): 1px)", "if(style(--a): 1px;;)",
      "if(style(--a) and: 1px)", "if(not style(--a) and style(--b): 1px)",
      "if(style(--a) and not style(--b): 1px)", "if(not: 1px)", "if(: 1px)"

  test "the other substitution functions are named as not supported":
    judged(cvkUnsupported, "first-valid", "first-valid(1px)")
    judged(cvkUnsupported, "random-item", "random-item(--a, 1px, 2px)")
    judged(cvkUnsupported, "--mine", "--mine(1px)", "calc(--mine(1px) + 2px)")
