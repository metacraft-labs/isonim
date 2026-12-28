## A CSS value typed into the inspector: a wrong one is refused and leaves the
## source file as it was, a valid one is written as typed.
##
## No mocks: the workspace is the example's, with its source held in memory
## behind the adapter every project implements.
##
## Run native:  nim c -r tests/test_css_values_verdicts.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_verdicts.js tests/test_css_values_verdicts.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_verdicts.js

import std/[strutils, unittest]
import ./editor_css_value_fixture

const exposed = [("display", "block"), ("border-style", "none"),
  ("background-image", "none"), ("padding-top", "18px"),
  ("transition-property", "all"), ("aspect-ratio", "auto"), ("gap", "0"),
  ("font-family", "serif"), ("width", "10px")]

suite "CSS values through the editor":
  test "a wrong value is refused and the source keeps its bytes":
    for (property, value) in [("display", "flex flex"), ("border-style", "#fff"),
        ("background-image", "linear-gradient(banana)"), ("gap", "1px 2px 3px"),
        ("padding-top", "-1px"), ("width", "1px {}"), ("font-family", "a\\"),
        ("width", "calc(1px+2px)"), ("transition-property", "opacity, none")]:
      checkpoint property & ": " & value
      let (vm, source) = cssValueVm(exposed)
      let outcome = vm.commitInspectorValue(property, value, sskSharedClass)
      check not outcome.ok
      check outcome.message.startsWith("`" & property & "`")
      check vm.inspector.pendingSourceEdits.val.len == 0
      discard vm.applyWorkspaceFileEdits()
      check source[] == DemoFoundationInitialSource

  test "a valid value is written as typed":
    for (property, value) in [("padding-top", "round(10px, 3px)"),
        ("padding-top", "env(safe-area-inset-top)"), ("transition-property", "foo"),
        ("padding-top", "attr(data-w px, 10px)"),
        ("padding-top", "1e999px"),
        ("background-image", "image-set(url(a.png) 1x, 'b.png' 2x)"),
        ("aspect-ratio", "0 / 1")]:
      checkpoint property & ": " & value
      let (vm, source) = cssValueVm(exposed)
      let outcome = vm.commitInspectorValue(property, value, sskSharedClass)
      checkpoint outcome.message
      check outcome.ok
      check vm.applyWorkspaceFileEdits().ok
      check (property & ": " & value & ";") in source[]
