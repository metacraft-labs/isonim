# expect: ui: cannot render markup inside a `block`
# expect-line: 10
import isonim/dsl/ui
import isonim/ssr/[escape, stream]

proc page(): string =
  let output = newStringOutputStream()
  uiWrite(output):
    tdiv:
      block:
        p: text "inside"
  output.getOutput()
