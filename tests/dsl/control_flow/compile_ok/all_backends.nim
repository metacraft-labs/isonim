## Positive control for the `compile_fail` fixtures beside it: the same
## shapes that compile. A `when` holding markup inside an element, and a
## `while`, a `try` and a `block` without markup, on the string, stream and
## client backends. `nim check` must pass on this file, so a failure of a
## `compile_fail` fixture is about its construct, not about its imports.
##
## `nestedAndNamed` holds what the refusal must not mistake for markup: a
## void element's name used as an identifier (`col`, `link`, `input`) in a
## condition or a label, and a nested `ui:` / `uiWrite` / `ui(r):` block,
## which renders its own markup, inside a `try` or a `block`.
import std/strutils
import isonim/dsl/ui
import isonim/ssr/[escape, stream]
import isonim/testing/mock_dom

proc stringPage(): string =
  ui:
    tdiv:
      var n = 0
      while n < 2:
        inc n
      var parsed = 0
      try:
        parsed = parseInt("12")
      except ValueError:
        discard
      block:
        inc parsed
      when true:
        p: text $n & "/" & $parsed

proc streamPage(): string =
  let output = newStringOutputStream()
  uiWrite(output):
    tdiv:
      var n = 0
      while n < 2:
        inc n
      try:
        n = parseInt("12")
      except ValueError:
        discard
      block:
        inc n
      when true:
        p: text $n
  output.getOutput()

proc clientPage(r: MockRenderer): MockNode =
  ui(r):
    tdiv:
      var n = 0
      while n < 2:
        inc n
      try:
        n = parseInt("12")
      except ValueError:
        discard
      block:
        inc n
      when true:
        p: text "shown"   # static: a dynamic text needs the reactive core

proc nestedAndNamed(r: MockRenderer): string =
  var col = 0
  let input = "ab"
  result = ui:
    tdiv:
      while col < input.len:
        inc col
      block link:
        inc col
      block:
        discard ui:
          p: text "nested"
      p: text $col
  let output = newStringOutputStream()
  uiWrite(output):
    tdiv:
      try:
        uiWrite(output):
          p: text "nested"
      except CatchableError:
        discard
  result.add output.getOutput()
  discard ui(r):
    tdiv:
      block:
        discard ui(r):
          p: text "nested"

discard stringPage()
discard streamPage()
discard clientPage(MockRenderer())
discard nestedAndNamed(MockRenderer())
