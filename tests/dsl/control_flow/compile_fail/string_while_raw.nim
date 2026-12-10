# expect: ui: cannot render markup inside a `while`
# expect-line: 9
import isonim/dsl/ui

proc page(): string =
  ui:
    tdiv:
      var n = 0
      while n < 1:
        inc n
        raw "<b>inside</b>"
