## The CSS value library over recorded values and values made from the
## definitions, beside the validator the editor uses today.
##
## `fixtures/css_values/value_verdicts.tsv` holds the verdict each value must
## get and what decides it: `chromium` where `CSS.supports` of Chromium 146
## agrees, `drafts` where the CSS drafts define what that browser does not
## know yet, `definition` where it takes more than the definition does,
## `editor` for text that would swallow what follows it in a stylesheet, and
## a section number for a rule of that section. The last column marks where
## the editor judges otherwise; it goes when the editor asks the library.
##
## No mocks: both validators are the real ones.
##
## Run native:  nim c -r tests/test_css_values_corpus.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_corpus.js tests/test_css_values_corpus.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_corpus.js

import std/[sets, strutils, unittest]
import isonim/css/values/definitions
import isonim/css/values/grammar
import isonim/css/values/validation
import isonim/editor/css_value_grammar
import isonim/editor/style_provenance_decode
import isonim/editor/viewmodels

const corpusText = staticRead("fixtures/css_values/value_verdicts.tsv")
let corpus = corpusText
  # As a constant it would be built anew at every use in JavaScript.

proc editorTakes(property, value: string): bool =
  validateCssPropertyValue(PropertyInfo(name: property, directStyleAllowed: true),
    PropertyEditRequest(property: property, newValue: value, kind: pekCss),
    parseCssPropertyValue(property, value)).len == 0

suite "CSS value verdicts":
  test "every property the editor offers or names has a definition":
    var missing: seq[string]
    for property in @inspectorEditableCssProperties & @keywordOnlyProperties &
        @gridLineProperties & @counterProperties:
      if not hasCssDefinition(property): missing.add property
    check missing.len == 0
    check not hasCssDefinition("no-such-property")

  test "every value gets its verdict, and the editor differs only where recorded":
    var wrong, unrecorded: seq[string]
    var valid, invalid, differing: int
    var properties: HashSet[string]
    for line in corpus.splitLines:
      if line.len == 0 or line.startsWith("# "): continue
      let row = line.split('\t')
      let (property, value) = (row[0], row[1])
      let expected = row[2] == "valid"
      if expected: inc valid
      else: inc invalid
      if expected: properties.incl property
      if (validateCssValue(property, value).kind == cvkValid) != expected:
        wrong.add property & ": " & value
      let differs = row.len > 4
      if differs: inc differing
      if (editorTakes(property, value) != expected) != differs:
        unrecorded.add property & ": " & value
    checkpoint $wrong.len & " wrong: " & wrong[0 ..< min(10, wrong.len)].join(" | ")
    check wrong.len == 0
    checkpoint $unrecorded.len & " unrecorded: " &
      unrecorded[0 ..< min(10, unrecorded.len)].join(" | ")
    check unrecorded.len == 0
    checkpoint $valid & " valid, " & $invalid & " invalid, " & $differing & " differing"
    check valid > 3_000
    check invalid > 2_000
    check differing > 500
    for (property, _) in cssPropertyDefinitions:
      checkpoint property & " has a valid value"
      check property in properties
