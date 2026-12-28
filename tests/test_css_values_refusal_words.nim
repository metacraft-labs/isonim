## What a refused CSS value says: the property, the part that does not fit, and
## what fits there, in words and never in the notation of a specification.
##
## No mocks: the validator and the words are the real ones.
##
## Run native:  nim c -r tests/test_css_values_refusal_words.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_refusal_words.js tests/test_css_values_refusal_words.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_refusal_words.js

import std/[strutils, unittest]
import isonim/css/values/validation
import isonim/editor/css_refusal_words

proc words(property, value: string): string =
  cssRefusalWords(property, value, validateCssValue(property, value))

const verdicts = staticRead("fixtures/css_values/value_verdicts.tsv")
let recorded = verdicts
  # As a constant it would be built anew at every use in JavaScript.

suite "Words of a refused CSS value":
  test "the property, the part and what fits are named":
    for (property, value, expected) in [
        ("rotate", "1px", "`rotate` cannot take '1px'. It takes an angle, a number, " &
          "none, x, y or z."),
        ("gap", "1px 2px 3px", "`gap` takes nothing more after '1px 2px' ('3px')."),
        ("margin", "1px 2px 3s", "`margin` cannot take '3s' after '1px 2px'. It takes " &
          "a length or percentage or auto there."),
        ("padding-top", "-1px", "`padding-top` cannot take '-1px'. It cannot be " &
          "negative. It takes a length or percentage of 0 or more."),
        ("padding-top", "1pxx", "`padding-top` cannot take '1pxx'. 'pxx' is not a " &
          "CSS unit. It takes a length or percentage of 0 or more."),
        ("padding-top", "12", "`padding-top` cannot take '12'. A length needs a unit, " &
          "such as 12px. It takes a length or percentage of 0 or more."),
        ("order", "1.5", "`order` cannot take '1.5'. It must be a whole number. " &
          "It takes a whole number."),
        ("quotes", "'a'", "`quotes` is not complete: after ''a'' it needs a text in quotes."),
        ("padding-top", "calc(1px+2px)", "`padding-top` cannot take 'calc(1px+2px)'. " &
          "It is no complete calculation: + and - need a space on both sides, and " &
          "the units must fit together. It takes a length or percentage of 0 or more."),
        ("order", "calc(1px)", "`order` cannot take 'calc(1px)'. It gives a length. " &
          "It takes a whole number.")]:
      checkpoint value
      check words(property, value) == expected

  test "a value that fits its definition and breaks a rule says which":
    for (property, value, part) in [("flex", "0 1 1", "needs a unit"),
        ("grid-template-areas", "'a b' 'a'", "same number of cells"),
        ("grid-template-columns",
          "subgrid repeat(auto-fill, [a]) repeat(auto-fill, [b])", "only once"),
        ("background-image", "image-set(image-set(url(a) 1x) 1x)",
          "cannot hold another image-set()"),
        ("width", "calc-size(content, size)", "`width` takes by itself"),
        ("width", "calc(".repeat(70) & "1px" & ")".repeat(70), "more brackets")]:
      checkpoint value
      check words(property, value).startsWith("`" & property & "`: ")
      check part in words(property, value)

  test "a text that is no value and a bad reference say what is needed":
    check "every bracket and quote closed" in words("width", "calc(1px")
    check "It takes a name such as --accent" in words("width", "var(a)")
    check "does not support it yet" in words("width", "first-valid(1px)")
    check words("no-such", "1px").startsWith(
      "The editor does not know the values of `no-such`.")

  test "every refused value has words, and none in the notation of CSS":
    var refused = 0
    for line in recorded.splitLines:
      if line.startsWith("# ") or line.len == 0: continue
      let row = line.split('\t')
      let text = words(row[0], row[1])
      if row[2] == "valid":
        if text.len > 0: (checkpoint line; check text == "")
        continue
      inc refused
      # The value itself may hold anything.
      let ownWords = text.replace(row[1], "")
      if text.len < 20 or "<" in ownWords.replace("'<'", "") or "∞" in ownWords or
          ("  " in text and "  " notin row[1]) or not text.endsWith("."):
        checkpoint line & " -> " & text
        check false
    check refused > 3_000
