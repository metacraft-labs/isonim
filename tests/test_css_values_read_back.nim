## A value with an escaped semicolon is one value: `var(--a\;b)` reads back
## whole wherever the editor reads its source.
##
## No mocks: the workspace is the example's, with its source held in memory
## behind the adapter every project implements. MockRenderer stands in for the
## browser's document under the real inspector panel.
##
## Run native:  nim c -r tests/test_css_values_read_back.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_read_back.js tests/test_css_values_read_back.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_read_back.js

import std/[strutils, tables, unittest]
import isonim/core/owner
import isonim/editor/css_patch
import isonim/editor/views/shell
import isonim/editor/views/widgets/section_raw_css
import isonim/testing/mock_dom
import ./editor_css_value_fixture

const
  value = "var(--a\\;b)"
  other = "var(--c\\;d, 1px)"

proc shown(vm: EditorVM; property: string): string =
  for prop in vm.inspector.selectedElement.val.properties:
    if prop.name == property: return prop.value

proc field(node: MockNode; label: string): MockNode =
  if node.kind == mnkElement and node.attributes.getOrDefault("aria-label") == label:
    return node
  for child in node.children:
    result = child.field(label)
    if result != nil: return

suite "Reading a declaration back":
  test "the row, the model and the source hold the whole value":
    for property in ["padding-top", "margin-bottom"]:
      checkpoint property
      let (vm, source) = cssValueVm([("padding-top", "18px"), ("margin-bottom", "0")])
      check vm.commitInspectorValue(property, value, sskSharedClass).ok
      check vm.shown(property) == value
      check vm.applyWorkspaceFileEdits().ok
      check (property & ": " & value & ";") in source[]
      # A second edit finds the declaration by the value it read back.
      check vm.commitInspectorValue(property, other, sskSharedClass).ok
      check vm.shown(property) == other
      check vm.applyWorkspaceFileEdits().ok
      check (property & ": " & other & ";") in source[]
      check value notin source[]
      check vm.inspector.undoCssPropertyEdit()
      check vm.applyWorkspaceFileEdits().ok
      check vm.shown(property) == value
      check (property & ": " & value & ";") in source[]

  test "raw CSS keeps an escaped semicolon, quote and bracket in the value":
    for text in [value, "var(--a\\)b)", "a\\'b", "a\\(b"]:
      checkpoint text
      let parsed = parseRawCss("font-family: " & text & "; color: red")
      check parsed.error == ""
      require parsed.declarations.len == 2
      check parsed.declarations[0].value == text
      check parsed.declarations[1].value == "red"

  test "a box model field holds the whole value, before and after it is written":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let (vm, source) = cssValueVm([("padding-top", "18px"), ("padding-right", "18px"),
        ("padding-bottom", "18px"), ("padding-left", "18px")])
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      for text in [value, other]:
        checkpoint text
        let side = panel.field("Padding top")
        require side != nil
        side.fireEvent("focus")
        r.setInputValue(side, text)
        side.fireEvent("input")
        side.fireEvent("change")
        side.fireEvent("blur")
        check r.inputValue(panel.field("Padding top")) == text
        check vm.applyWorkspaceFileEdits().ok
        check ("padding-top: " & text & ";") in source[]
        check r.inputValue(panel.field("Padding top")) == text
        check vm.shown("padding-top") == text
      dispose()
