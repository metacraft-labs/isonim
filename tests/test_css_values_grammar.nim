## Matching values against CSS value definitions.
##
## Each case is one rule of the notation (CSS Values 4 §2) or of a data type,
## shown on a real property. No mocks: the values go through the entry the
## library offers.
##
## Run native:  nim c -r tests/test_css_values_grammar.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_grammar.js tests/test_css_values_grammar.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_grammar.js

import std/[strutils, unittest]
import isonim/css/values/definitions
import isonim/css/values/grammar
import isonim/css/values/validation

# Templates: a `check` in a procedure outside of a test does not fail the test.
template takes(property: string; values: varargs[string]) =
  for value in values:
    checkpoint property & " takes: " & value
    check validateCssValue(property, value).kind == cvkValid

template refuses(property: string; values: varargs[string]) =
  for value in values:
    checkpoint property & " refuses: " & value
    check validateCssValue(property, value).kind == cvkMismatch

suite "CSS value definitions":
  test "every definition can be read and names only what is defined":
    check readCssDefinitions() == cssPropertyDefinitions.len + cssTypeDefinitions.len
    check cssPropertyDefinitions.len > 700

  test "parts after one another keep their order":
    takes "grid-area", "1 / 2 / 3 / 4"
    refuses "aspect-ratio", "16 / / 9", "/ 9"
    takes "font", "italic 12px/1.5 serif", "12px serif"
    refuses "font", "serif 12px", "12px", "12px/1.5"

  test "&& takes all its parts in any order":
    takes "grid-row-start", "span 2 a", "a 2 span", "2 a"
    takes "text-shadow", "1px 1px red", "red 1px 1px"
    refuses "text-shadow", "red", "1px red 1px"

  test "|| takes one part or more, each once, in any order":
    takes "border", "1px solid red", "red solid", "solid", "red 1px solid"
    refuses "border", "solid solid", "1px 1px solid", "1px solid red 2px"
    takes "display", "block flow", "flow block"
    refuses "display", "flex flex", "block inline"

  test "| takes exactly one part":
    takes "width", "auto", "1px"
    refuses "width", "auto 1px"

  test "a repetition counts its items":
    takes "margin", "1px", "1px 2px 3px 4px"
    refuses "margin", "1px 2px 3px 4px 5px"
    takes "quotes", "'a' 'b'", "'a' 'b' 'c' 'd'"
    refuses "quotes", "'a'", "'a' 'b' 'c'"

  test "# separates its items with commas":
    takes "transition-duration", "1s", "1s, 2s"
    refuses "transition-duration", "1s 2s", "1s,", ", 1s", "1s,, 2s"
    refuses "margin", "1px, 2px"

  test "a comma goes when what it separates is left out":
    takes "transform", "translate(1px)", "translate(1px, 2px)"
    refuses "transform", "translate(1px,)", "translate(,1px)", "translate(1px 2px)"
    takes "background-image", "linear-gradient(red, blue)",
      "linear-gradient(to right, red, blue)"
    refuses "background-image", "linear-gradient(to right red, blue)",
      "linear-gradient(red,)", "linear-gradient(banana)"

  test "a list property named in a definition stands for one item":
    takes "box-shadow", "1px 1px 1px", "1px 1px 1px, 2px 2px"
    refuses "box-shadow", "1px 1px 1px, 1px"

  test "the arguments of a function are a group of their own":
    takes "top", "anchor(--a top)", "anchor(top --a, 1px)", "anchor(top)"
    refuses "top", "anchor(--a, 1px)", "anchor(top, --a)", "anchor(top 1px)"
    takes "offset-path", "ray(45deg contain)", "ray(contain at top 45deg)"
    refuses "offset-path", "ray(contain)", "ray()"

  test "a range binds numbers and not math functions":
    takes "padding", "0", "calc(-1px)"
    refuses "padding", "-1px", "-1%"
    takes "margin", "-1px"
    takes "font-style", "oblique 90deg", "oblique 100grad", "oblique 1.5rad",
      "oblique -0.25turn"
    refuses "font-style", "oblique 91deg", "oblique 101grad", "oblique 1.6rad",
      "oblique 0.3turn"

  test "keywords and functions are read in any case":
    takes "display", "FLEX"
    takes "glyph-orientation-vertical", "90DEG", "90", "auto"
    refuses "glyph-orientation-vertical", "45deg", "9"
    takes "transform", "TranslateX(1px)"
    refuses "transform", "translateX (1px)"

  test "a CSS-wide keyword is the whole value or no part of it":
    for value in ["inherit", "Initial", "unset", "revert", "revert-layer",
        " /**/ inherit "]:
      takes "margin", value
      takes "animation-name", value
    refuses "margin", "1px inherit", "inherit inherit"
    refuses "animation-name", "a, inherit", "default"
    takes "z-index", "inherit"

  test "names a specification reserves are no custom names":
    refuses "transition-property", "opacity, none"
    takes "transition-property", "none", "opacity, foo"
    refuses "will-change", "all", "opacity, auto"
    refuses "grid-row-start", "span span"
    refuses "counter-reset", "a none"

  test "a data type takes its own values only":
    refuses "perspective", "10%"
    takes "perspective", "1px", "0"
    refuses "rotate", "0", "1px"
    takes "rotate", "0deg"
    refuses "order", "1.0", "1e1"
    takes "order", "-1", "calc(1.5)"
    refuses "color", "#ff", "#fffff", "#ggg", "10px"
    takes "color", "#abc", "#abcd", "#aabbcc", "#AABBCCDD", "rgb(1 2 3 / 50%)",
      "rgb(1, 2, 3)", "Canvas", "oklch(0.5 0.1 none)"
    refuses "color", "rgb(1, 2 3)", "rgb(1 2)"
    refuses "border-style", "#fff"
    takes "background-image", "url(a b)".replace(" ", ""), "url('a b')"

  test "a math function stands for a type where its percentages may":
    takes "opacity", "calc(10% / 1%)", "calc(50%)", "calc(1 / 2)"
    refuses "order", "calc(10% / 1%)", "sign(10%)"
    takes "width", "calc(10% + 1px)", "round(10px, 3px)"
    refuses "width", "calc(1)", "calc(10% + 1)"
    refuses "perspective", "calc(10% + 1px)"

  test "flex reads a zero without a unit as a factor":
    takes "flex", "1 1 0", "0 1 auto", "0 0 0", "0 1", "1 1 0%", "none", "0px 1 1"
    refuses "flex", "0 1 1", "0 0 1", "0 1 calc(1)", "1 1 1", "1 1 1 0"

  test "rules that a specification adds in prose":
    takes "font-feature-settings", "'liga'", "'liga' off, 'c2sc' 2"
    refuses "font-feature-settings", "'lig'", "'ligas'", "'lié'"
    takes "text-align", "'.'", "'é'"
    refuses "text-align", "'ab'", "''"
    takes "grid-template-areas", "'a b' 'a c'", "'a a . . b'", "'a ...' 'a .'"
    refuses "grid-template-areas", "'a b' 'a'", "''", "'a b' 'b a'", "'a b a'",
      "'a a' 'a b'", "'. a' 'a a'", "'a .' 'a a'",
      "'a $'", "'a b' 'c b' 'a b'"
    takes "grid-template", "'a b' 10px 'a c' / 1fr 2fr"
    refuses "grid-template", "'a b' 10px 'a' / 1fr 2fr"
    takes "transition-timing-function", "steps(1)", "steps(2, jump-none)", "linear(0)"
    refuses "transition-timing-function", "steps(0)", "steps(1, jump-none)"
    takes "filter", "blur()", "brightness(0)", "drop-shadow(1px 1px 0 red)"
    refuses "filter", "blur(-1px)", "brightness(-1)", "drop-shadow(1px 1px -1px)",
      "drop-shadow(1px 1px 1px 1px)"
    takes "background-image", "radial-gradient(circle 10px, red, blue)",
      "radial-gradient(10px 20px at top, red, blue)", "radial-gradient(ellipse, red, blue)"
    refuses "background-image", "radial-gradient(circle 10px 20px, red, blue)"
    takes "stroke", "red", "url(#a) none", "context-fill"
    refuses "stroke-width", "-1px"

  test "calc-size() calculates with the size it is given":
    takes "width", "calc-size(auto, size * 2 + 10%)", "calc-size(min-content, SIZE)"
    refuses "width", "calc-size(auto, size * size)", "calc-size(auto, 2)", "calc(size)"

  test "path() holds SVG path data":
    takes "clip-path", "circle(10%)", "path('M0 0')",
      "path(evenodd, 'm0,0 10-10.5.5.5 L 1e1 , 2h5v-5z M1 1Z')",
      "path('M0 0C1 2 3 4 5 6 1 2 3 4 5 6S1 2 3 4Q1 2 3 4T5 6')",
      "path('M0 0a5 5 0 01.5 6A1,1,0,1,0,3,4')"
    refuses "clip-path", "circle(10% 20%)", "path('')", "path(' ')", "path('L0 0')",
      "path('M0')", "path('M0 0 L')", "path('M0 0 L1')", "path('M0 0,')",
      "path('M0 0 L1,,2')", "path('M0 0 X1 2')", "path('M0 0 A-1 5 0 0 1 5 6')",
      "path('M0 0 A5 5 0 2 1 5 6')", "path('M0 0 z 5')", "path('M,0 0')"

  test "what stands in the way is named":
    let tooMany = validateCssValue("gap", "1px 2px 3px")
    check tooMany.kind == cvkMismatch
    check (tooMany.first, tooMany.after) == (8, 11)
    check tooMany.expected.len == 0
    let wrong = validateCssValue("transform", "rotate(1px)")
    check (wrong.first, wrong.after) == (7, 10)
    check "<angle>" in wrong.expected
    let short = validateCssValue("quotes", "'a'")
    check (short.first, short.after) == (3, 3)
    check short.expected == @["<string>"]
    let call = validateCssValue("width", "foo(1px, (2px))")
    check (call.first, call.after) == (0, 15)

  test "a last backslash would escape what follows the value":
    check validateCssValue("font-family", "a\\").kind == cvkNotAValue
    check validateCssValue("font-family", "a\\\\\\").kind == cvkNotAValue
    takes "font-family", "a\\\\", "a\\ b"

  test "a text that is no declaration value is told apart":
    for value in ["1px;", "red !important", "calc(1px", "1px)", "\"a", "url(a b)",
        "/* open", "[a", "(]", "1px }"]:
      checkpoint value
      let kind = validateCssValue("width", value).kind
      check kind == cvkNotAValue
    for value in ["", " \n", "/* a */"]:
      check validateCssValue("width", value).kind == cvkEmpty
    check validateCssValue("no-such-property", "1px").kind == cvkNoDefinition
    check validateCssValue("no-such-property", "inherit").kind == cvkValid
    check validateCssValue("--any", "{ a: b }").kind == cvkValid
