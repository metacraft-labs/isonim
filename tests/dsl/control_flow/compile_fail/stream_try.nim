# expect: ui: cannot render markup inside a `try`
# expect-line: 10
import isonim/dsl/ui
import isonim/ssr/[escape, stream]

proc page(): string =
  let output = newStringOutputStream()
  uiWrite(output):
    tdiv:
      try:
        p: text "inside"
      except CatchableError:
        discard
  output.getOutput()
