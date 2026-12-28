## The units a number row offers are those its property takes, and text it
## reads no number in is judged by the same validator.
##
## MockRenderer stands in for the browser's document. The rows, the validator
## and the editor are the real ones, over a source file held in memory.
##
## Run native:  nim c -r tests/test_css_values_row_units.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_row_units.js tests/test_css_values_row_units.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_row_units.js

import std/[sequtils, strutils, tables, unittest]
import isonim/core/owner
import isonim/editor/views/widgets/[property_commit, property_row]
import isonim/testing/mock_dom
import ./editor_css_value_fixture

const lengths = @["px", "em", "rem", "vw", "vh", "ch"]

proc unitsOf(property: string): seq[string] =
  let row = propertyRowNumeric(property, createSignal(0.0),
    createSignal(PropertyUnitOption()),
    wiring = InspectorRowWiring(cssProperty: property))
  row.availableUnits.mapIt(it.code)

proc input(node: MockNode): MockNode =
  if node.kind == mnkElement and node.attributes.getOrDefault("data-property-row-input") == "true":
    return node
  for child in node.children:
    result = child.input
    if result != nil: return

suite "Units of a number row":
  test "each property offers the units its values can have":
    createRoot do (dispose: proc()):
      for (property, units) in [("padding-top", lengths & "%"), ("width", lengths & "%"),
          ("font-size", lengths & "%"), ("border-top-width", lengths),
          ("outline-offset", lengths), ("letter-spacing", lengths & "%"),
          ("line-height", lengths & "%" & ""), ("tab-size", lengths & ""),
          ("rotate", @["deg"]), ("transition-duration", @["ms", "s"]),
          ("opacity", @["%"]), ("z-index", @[""]), ("order", @[""]),
          ("font-weight", @[""]), ("flex-grow", @[""])]:
        checkpoint property
        let offered = unitsOf(property)
        check offered.len == units.len
        for unit in units:
          checkpoint property & " in '" & unit & "'"
          check unit in offered
      dispose()

  test "text that is no number shows the validator's reason, or is written":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let (vm, source) = cssValueVm([("gap", "10px")])
      let wiring = vm.inspectorRowWiring("gap")
      discard mountPropertyRow[MockRenderer, MockNode](r, root, propertyRowNumeric("Gap",
        createSignal(10.0), createSignal(PropertyUnitOption(label: "px", code: "px")),
        wiring = wiring))
      let field = root.input
      require field != nil
      for (text, reason) in [
          ("abc", "`gap` cannot take 'abc'. It takes a length or percentage of 0 " &
            "or more, hairline, medium, normal, thick or thin."),
          ("2 px", "`2 px`: a unit must touch its number (write `2px`)."),
          ("1px 2px 3px", "`gap` takes nothing more after '1px 2px' ('3px').")]:
        checkpoint text
        r.setInputValue(field, text)
        field.fireEvent("change")
        check wiring.commitMessage.val == reason
        check r.inputValue(field) == "10"
        check vm.inspector.pendingSourceEdits.val.len == 0
      r.setInputValue(field, "round(10px, 3px)")
      field.fireEvent("change")
      check wiring.commitMessage.val == ""
      check vm.applyWorkspaceFileEdits().ok
      check "gap: round(10px, 3px);" in source[]
      dispose()
