# expect: ui: cannot render markup inside a `block`
# expect-line: 8
import isonim/dsl/ui

proc page(): string =
  ui:
    tdiv:
      block:
        p: text "inside"
