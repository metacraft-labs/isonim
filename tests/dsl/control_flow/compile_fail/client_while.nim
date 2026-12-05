# expect: ui: cannot render markup inside a `while`
# expect-line: 10
import isonim/dsl/ui
import isonim/testing/mock_dom

proc page(r: MockRenderer): MockNode =
  ui(r):
    tdiv:
      var n = 0
      while n < 1:
        inc n
        p: text "inside"
