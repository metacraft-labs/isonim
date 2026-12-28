## The work of matching a CSS value, counted in steps and not in time, so that
## the load of the host cannot change the outcome. No mocks.
##
## Run native:  nim c -r tests/test_css_values_bounded_work.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_bounded_work.js tests/test_css_values_bounded_work.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_bounded_work.js

import std/[strutils, unittest]
import isonim/css/values/validation

suite "Work of matching a CSS value":
  test "the work grows with the value and not with the ways to read it":
    # Nine unordered parts, most of which a name fits.
    let names = validateCssValue("animation", "a b c d e f g h i j k")
    check names.kind == cvkMismatch
    check names.steps < 2_000
    var layers: seq[string]
    for k in 0 ..< 80: layers.add "0 0 0 1px rgba(0, 0, 0, 0.5)"
    let long = layers.join(", ")
    let whole = validateCssValue("box-shadow", long)
    let half = validateCssValue("box-shadow", layers[0 ..< 40].join(", "))
    checkpoint $half.steps & " and " & $whole.steps
    check long.len > 2_000
    check whole.kind == cvkValid and half.kind == cvkValid
    check whole.steps < half.steps * 2 + 100
    check half.steps > 1_000

  test "each level of nesting adds the same work":
    # Each level offers its colour to two readings, so reading it anew each
    # time would double the work with every level.
    proc nested(depth: int): CssVerdict =
      var color = "red"
      for _ in 0 ..< depth: color = "color-mix(in srgb, " & color & ", blue 10%)"
      validateCssValue("color", color)
    let (few, many) = (nested(8), nested(16))
    checkpoint $few.steps & " and " & $many.steps
    check few.kind == cvkValid and many.kind == cvkValid
    check many.steps < few.steps * 5 div 2
    check few.steps > 100

  test "anchors within anchors are counted, and add the same work each":
    proc nested(depth: int): CssVerdict =
      validateCssValue("top", "calc(" & "anchor(top, ".repeat(depth) & "1px" &
        ")".repeat(depth) & " + 1px)")
    let (few, many) = (nested(15), nested(30))
    checkpoint $few.steps & " and " & $many.steps
    check few.kind == cvkValid and many.kind == cvkValid
    check few.steps > 15 * 3
    check many.steps < few.steps * 5 div 2

  test "nesting is read to the depth CSS asks for, and has an end":
    # Every kind of value here is a function that may hold its like. Beyond
    # the limit the value is refused, whatever the depth: matching is
    # recursive, and a browser would end it with an exception.
    for (property, open, middle, close) in [
        ("width", "calc(", "1px", ")"), ("width", "(", "1px", ")"),
        ("width", "var(--a,", "1px", ")"), ("width", "if(else:", "1px", ")"),
        ("width", "calc-size(", "auto", ",size)"), ("--any", "{", "", "}"),
        ("color", "color-mix(in srgb,", "red", ",blue)"),
        ("color", "light-dark(red,", "red", ")"),
        ("background-image", "cross-fade(", "url(a)", ")")]:
      checkpoint property & " " & open
      proc nested(depth: int): CssVerdictKind =
        validateCssValue(property,
          open.repeat(depth) & middle & close.repeat(depth)).kind
      let bare = if open == "(": cvkMismatch else: cvkValid
      check nested(32) == bare
      check nested(64) == bare
      check nested(65) == cvkTooDeep
      check nested(20_000) == cvkTooDeep
