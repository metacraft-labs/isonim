# expect: ui: cannot render markup inside a `while`
# expect-line: 11
import isonim/dsl/ui
import isonim/ssr/[escape, stream]

proc page(): string =
  let output = newStringOutputStream()
  uiWrite(output):
    tdiv:
      var n = 0
      while n < 1:
        inc n
        p: text "inside"
  output.getOutput()
