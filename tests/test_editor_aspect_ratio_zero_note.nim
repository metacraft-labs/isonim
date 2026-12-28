## A ratio with a zero is valid CSS and behaves as `auto`. The row says so
## beside the control, and the edit stands.
##
## MockRenderer stands in for the browser's document: the note is text and
## visibility only. The validation, patch and save code are the real ones.
##
## Run native:  nim c -r tests/test_editor_aspect_ratio_zero_note.nim
## Run JS:      nim js -d:nodejs -o:build/test_editor_aspect_ratio_zero_note.js tests/test_editor_aspect_ratio_zero_note.nim
##              && python3 tools/run_nim_js_test.py build/test_editor_aspect_ratio_zero_note.js

import std/[strutils, tables, unittest]
import isonim/core/owner
import isonim/editor/css_value_notes
import isonim/editor/views/widgets/exposed_css_rows
import isonim/testing/mock_dom
import ./editor_css_value_fixture

proc find(node: MockNode; name: string): MockNode =
  if node.kind == mnkElement and node.attributes.getOrDefault(name) == "true":
    return node
  for child in node.children:
    result = find(child, name)
    if result != nil: return

suite "A ratio with a zero":
  test "the note stands beside the control while the value has no effect":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let (vm, source) = cssValueVm([("order", "0")])
      mountExposedCssRows[MockRenderer, MockNode](r, root, vm, ["aspect-ratio", "order"])
      let input = root.children[0].find("data-property-row-input")
      let note = root.children[0].find("data-property-row-note")
      require input != nil and note != nil
      check note.styles.getOrDefault("display") == "none"
      for (value, noted) in [("0 / 1", true), ("16 / 9", false), ("0", true),
          ("auto", false), ("auto 1 / 0", true)]:
        checkpoint value
        r.setInputValue(input, value)
        input.fireEvent("change")
        check note.styles.getOrDefault("display") == (if noted: "block" else: "none")
        check textContent(note) == (if noted:
          "This ratio has no effect: it behaves as auto." else: "")
        check vm.applyWorkspaceFileEdits().ok
        check ("aspect-ratio: " & value & ";") in source[]
      # A zero elsewhere says nothing.
      check textContent(root.children[1].find("data-property-row-note")) == ""
      dispose()

  test "only a ratio known to be without effect has a note":
    for value in ["16 / 9", "auto", "calc(0)", "var(--r, 0)", "0.5", "1 / 0.1",
        "1 / calc(0)"]:
      checkpoint value
      check cssValueNote("aspect-ratio", value) == ""
    for value in ["0", "0.0", "1 / 0e3", "1e999 / 1", "calc(1) / 0"]:
      checkpoint value
      check cssValueNote("aspect-ratio", value).len > 0
