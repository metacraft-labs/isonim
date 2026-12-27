# expect: ui: cannot render markup inside a `block`
# expect-line: 9
import isonim/dsl/ui
import isonim/testing/mock_dom

proc page(r: MockRenderer): MockNode =
  ui(r):
    tdiv:
      block:
        p: text "inside"
