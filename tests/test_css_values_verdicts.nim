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
  ("font-family", "serif"), ("width", "10px"), ("background", "none"),
  ("color", "red")]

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
        ("aspect-ratio", "0 / 1"),
        ("background", "#FFF url(Img/Logo.PNG)"),
        ("background", "RGB(0 0 0) url('Img/Logo.PNG')"),
        ("color", "rgb(inherit(--Ink) 0 0)"), ("color", "rgb(env(Ink) 0 0)"),
        ("gap", "token(space.card) token(space.card)"),
        ("gap", "1px token(space.card)")]:
      checkpoint property & ": " & value
      let (vm, source) = cssValueVm(exposed)
      let outcome = vm.commitInspectorValue(property, value, sskSharedClass)
      checkpoint outcome.message
      check outcome.ok
      check vm.applyWorkspaceFileEdits().ok
      check (property & ": " & value & ";") in source[]

  test "a name keeps its case and a separating slash is no division":
    # The example cannot write these two properties.
    for (property, value, written) in [("--x", "#Section-One", "#Section-One"),
        ("--x", "RGB(0 0 0)", "RGB(0 0 0)"), ("columns", "3 / 200px", "3 / 200px"),
        ("container", "a / size", "a / size"), ("width", "100 / 2px", "50px"),
        ("color", "#FFF", "#fff"), ("color", "RGB(0 0 0 / 50%)", "rgb(0 0 0 / 50%)")]:
      checkpoint property & ": " & value
      check parseCssPropertyValue(property,
        normalizePrimitiveInputValue(property, value)).canonical == written

  test "a design token holds a name and nothing that ends its declaration":
    for designTokens in [false, true]:
      for value in ["$a;}evil{color:red", "$a}", "$a{", "$a;", "$a!important",
          "$a/*", "$a\"", "$a'", "$a\\", "token(a\\)", "token(a/*)", "token(\"a)",
          "token(a;} evil {color:red)", "token()", "token( )", "token(a(b))",
          "token(a, var(--b))", "token() var(--b)", "1px token(;)", "1px token(!)", "1px token()", "1px $a"]:
        checkpoint value & (if designTokens: "" else: " without tokens")
        let (vm, source) = cssValueVm(exposed, designTokens)
        let outcome = vm.commitInspectorValue("gap", value, sskSharedClass)
        check not outcome.ok
        check outcome.message.startsWith("`gap`")
        discard vm.applyWorkspaceFileEdits()
        check source[] == DemoFoundationInitialSource

  test "each design token among the parts must be one the project has":
    for value in ["token(nowhere)", "1px token(nowhere)", "token(space.card) token(nowhere)"]:
      checkpoint value
      let (vm, _) = cssValueVm(exposed)
      let outcome = vm.commitInspectorValue("gap", value, sskSharedClass)
      check not outcome.ok
      check outcome.message == "Unknown design token 'nowhere'."
      let (free, source) = cssValueVm(exposed, designTokens = false)
      check free.commitInspectorValue("gap", value, sskSharedClass).ok
      check free.applyWorkspaceFileEdits().ok
      check ("gap: " & value & ";") in source[]
