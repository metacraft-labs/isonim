# expect: ui: cannot render markup inside a `try`
# expect-line: 8
import isonim/dsl/ui

proc page(): string =
  ui:
    tdiv:
      try:
        p: text "inside"
      except CatchableError:
        discard
