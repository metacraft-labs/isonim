## The inspector's verdict on recorded (property, value) pairs that hold a
## math function, against a verdict made without this code.
##
## `fixtures/css_values/math_verdicts.tsv` has one pair a line: property,
## value, `valid` or `invalid`, and who says so: `chromium` for
## `CSS.supports(property, value)` in Chromium 146, or `spec` with the section
## that decides where that browser differs from the specification, or
## `editor` where CSS has no answer: `CSS.supports` closes a function that is
## left open, but in a stylesheet it would take in what follows. A pair the
## editor refuses although it is valid has the reason in a fifth column; it is
## a value the editor cannot judge yet, and the test fails when that changes.
##
## No mocks: the validation is called as a property row calls it.

import std/[strutils, unittest]
import isonim/editor/types
import isonim/editor/viewmodels

const corpusText = staticRead("fixtures/css_values/math_verdicts.tsv")
let corpus = corpusText
  # As a constant it would be built anew at every use in JavaScript.

proc accepted(property, value: string): bool =
  validateCssPropertyValue(PropertyInfo(name: property,
    directStyleAllowed: true), PropertyEditRequest(property: property,
    newValue: value, kind: pekCss), parseCssPropertyValue(property, value)).len == 0

suite "recorded values with math functions":
  test "the editor takes the valid ones and refuses the others":
    var valid, invalid, open = 0
    for line in corpus.splitLines:
      if line.len == 0 or line[0] == '#': continue
      let fields = line.split('\t')
      check fields.len in 4 .. 5
      let (property, value) = (fields[0], fields[1])
      checkpoint property & ": " & value & " (" & fields[2] & ", " & fields[3] & ")"
      case fields[2]
      of "valid":
        if fields.len == 5:
          inc open
          check not accepted(property, value)
        else:
          inc valid
          check accepted(property, value)
      of "invalid":
        inc invalid
        check not accepted(property, value)
      else: check false
    # The corpus is there, and has something of each.
    check valid > 300
    check invalid > 300
    check open > 0
