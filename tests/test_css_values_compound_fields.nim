## A field for one part of a CSS value takes only what that part can be.
## Read back in the whole value, a wrong text is another part of it:
## `inset` typed for the X offset of a shadow moved the lengths after it.
##
## MockRenderer stands in for the browser's document. The editors, the
## validation, the patch and the save are the real ones, over a source file
## held in memory.
##
## Run native:  nim c -r tests/test_css_values_compound_fields.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_compound_fields.js tests/test_css_values_compound_fields.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_compound_fields.js

import std/[strutils, tables, unittest]
import isonim/core/owner
import isonim/editor/views/widgets/[gradient_editor, shadow_editor]
import isonim/testing/mock_dom
import ./editor_css_value_fixture

proc find(node: MockNode; name, value: string): MockNode =
  if node.kind == mnkElement and node.attributes.getOrDefault(name) == value:
    return node
  for child in node.children:
    result = find(child, name, value)
    if result != nil: return

proc typeInto(r: MockRenderer; field: MockNode; text: string) =
  r.setInputValue(field, text)
  field.fireEvent("input")
  field.fireEvent("change")

const shadow = "1px 2px 3px 4px red"

suite "Fields for one part of a CSS value":
  test "a shadow length refuses what is no length and keeps the source":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let (vm, source) = cssValueVm([("box-shadow", shadow)])
      mountShadowContents[MockRenderer, MockNode](r, root, vm,
        vm.inspectorRowWiring("box-shadow"))
      let message = root.find("data-shadow-message", "true")
      require message != nil
      for label in ["Shadow X offset", "Shadow Y offset", "Shadow blur", "Shadow spread"]:
        let field = root.find("aria-label", label)
        require field != nil
        let before = r.inputValue(field)
        for text in ["inset", "red", "10%", "2s", "1px 2px", "1px, 2px", "calc(1px * 1px)",
            "var(--a)", "var(--a) red", "var(--a) 1px", "var(--a), var(--b)", "env(a)",
            "inherit", "1px; color: red"]:
          checkpoint label & ": " & text
          r.typeInto(field, text)
          check textContent(message).startsWith(label)
          check r.inputValue(field) == before
          check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.undoStack.val.len == 0
      discard vm.applyWorkspaceFileEdits()
      check source[] == DemoFoundationInitialSource
      let blur = root.find("aria-label", "Shadow blur")
      r.typeInto(blur, "-1px")
      check textContent(message) == "Shadow blur cannot take '-1px'. It cannot be " &
        "negative. It takes a length of 0 or more."
      # Fine in the row, where the whole shadow is read.
      for text in ["var(--a)", "2px/* tight */", "token(space.card)"]:
        checkpoint text
        r.typeInto(blur, text)
        check textContent(message) == "Shadow blur cannot take '" & text &
          "'. Write it as text, in the box-shadow row."
      r.typeInto(blur, "$space.card")
      check textContent(message) == "Shadow blur cannot take '$space.card'. " &
        "Write it as token(space.card), in the box-shadow row."
      dispose()

  test "a shadow length takes every length, calculated ones too":
    createRoot do (dispose: proc()):
      for (label, text, written) in [
          ("Shadow X offset", "-2em", "-2em 2px 3px 4px red"),
          ("Shadow Y offset", "calc(1px + 2em)", "1px calc(1px + 2em) 3px 4px red"),
          ("Shadow blur", "CALC(1px + var(--blur))", "1px 2px CALC(1px + var(--blur)) 4px red"),
          ("Shadow X offset", "calc(8px + env(safe-area-inset-left))",
            "calc(8px + env(safe-area-inset-left)) 2px 3px 4px red"),
          ("Shadow spread", "max(1px, 2rem)", "1px 2px 3px max(1px, 2rem) red")]:
        checkpoint label & ": " & text
        let r = MockRenderer()
        let root = r.createElement("div")
        let (vm, source) = cssValueVm([("box-shadow", shadow)])
        mountShadowContents[MockRenderer, MockNode](r, root, vm,
          vm.inspectorRowWiring("box-shadow"))
        r.typeInto(root.find("aria-label", label), text)
        check textContent(root.find("data-shadow-message", "true")) == ""
        check vm.applyWorkspaceFileEdits().ok
        check ("box-shadow: " & written & ";") in source[]
        # The editor still reads the list it wrote.
        check r.inputValue(root.find("aria-label", label)) == text
        r.typeInto(root.find("aria-label", label), "5px")
        check textContent(root.find("data-shadow-message", "true")) == ""
        check ("5px") in vm.inspector.pendingSourceEdits.val[^1].newValue
      dispose()

  test "a gradient's angle and stop refuse a colour and a length":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let (vm, source) = cssValueVm([("order", "0")])
      mountGradientContents[MockRenderer, MockNode](r, root, vm,
        vm.inspectorRowWiring("background-image"),
        vm.inspectorRowWiring("background-position"),
        vm.inspectorRowWiring("background-repeat"))
      for label in ["Edit background-image gradient angle", "Gradient stop position"]:
        let field = root.find("aria-label", label)
        require field != nil
        for text in ["red", "2px", "inset", "10deg, red"]:
          checkpoint label & ": " & text
          r.typeInto(field, text)
          check textContent(root.find("data-gradient-message", "true")).len > 0
          check vm.inspector.pendingSourceEdits.val.len == 0
      discard vm.applyWorkspaceFileEdits()
      check source[] == DemoFoundationInitialSource
      dispose()
