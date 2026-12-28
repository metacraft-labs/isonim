## The types of CSS math functions against CSS Values 4 §10 and CSS Typed OM
## §4.3.2, and what the inspector's validation takes on the strength of them.
##
## The cases are written from the specifications. No mocks: both the typer
## and the validation are called as the editor calls them.

import std/[strutils, unittest]
import isonim/css/values/math

proc takes(text: string; base: CssBaseType; percentages = cpNone): bool =
  cssMathType(text, percentages).isOfBase(base)

proc takesNumber(text: string; percentages = cpNone): bool =
  cssMathType(text, percentages).isNumber

suite "CSS math function types":
  test "each function gives the type its definition says":
    # (text, the one base type it has; cbtPercent stands for a number here)
    for (text, base) in {
        "calc(1px)": cbtLength, "calc(1px + 1em)": cbtLength,
        "min(1px, 2em, 3vw)": cbtLength, "max(1px)": cbtLength,
        "clamp(1px, 2px, 3px)": cbtLength, "round(10px, 3px)": cbtLength,
        "round(up, 10px, 3px)": cbtLength, "round(to-zero, 1s, 1ms)": cbtTime,
        "round(line-width, 1px)": cbtLength,
        "round(line-width, 1px, 2px)": cbtLength,
        "mod(18px, 5px)": cbtLength, "rem(1deg, 1turn)": cbtAngle,
        "asin(1)": cbtAngle, "acos(0.5)": cbtAngle, "atan(1)": cbtAngle,
        "atan2(1px, 2px)": cbtAngle, "hypot(3px, 4px)": cbtLength,
        "abs(-1px)": cbtLength, "calc(1hz + 1khz)": cbtFrequency,
        "calc(1dppx + 1dpi + 1x)": cbtResolution, "calc(1fr * 2)": cbtFlex,
        "sin(30deg)": cbtPercent, "cos(1)": cbtPercent, "tan(1turn)": cbtPercent,
        "pow(2, 3)": cbtPercent, "sqrt(4)": cbtPercent, "log(8)": cbtPercent,
        "log(8, 2)": cbtPercent, "exp(1)": cbtPercent, "sign(1px)": cbtPercent,
        "round(1.5)": cbtPercent, "round(nearest, 1.5)": cbtPercent,
        "hypot(3, 4)": cbtPercent, "calc(e + pi)": cbtPercent}:
      checkpoint text
      for other in CssBaseType:
        if other == cbtPercent: check takesNumber(text) == (base == other)
        else: check takes(text, other) == (base == other)

  test "unit powers are carried and judged at the end":
    check takesNumber("calc(2px * 2px / 1px / 1px)")
    check takesNumber("calc(2px / 2px)")
    check takesNumber("calc(1hz / 1khz)")
    check takes("calc(1px * 1px / 1em)", cbtLength)
    check takes("calc(1px * (2px / 1px))", cbtLength)
    for text in ["calc(1px * 1px)", "calc(1 / 1px)", "calc(1px * 1s)"]:
      checkpoint text
      check cssMathType(text).ok
      check not takesNumber(text)
      for base in CssBaseType: check not takes(text, base)

  test "an infinite, undefined or huge result is a value":
    for text in ["calc(1px / 0)", "calc(1e999px)", "calc(infinity * 1px)",
        "calc(-infinity * 1px)", "calc(NaN * 1px)", "calc(1e308px * 10)",
        "calc(0px / 0)", "calc(INFINITY * 1px)", "round(1px, 0px)"]:
      checkpoint text
      check takes(text, cbtLength)

  test "types that do not agree are refused":
    for text in ["calc(1px + 1)", "calc(1 + 1px)", "min(2px, 3s)",
        "clamp(1px, 2, 3px)", "mod(5px, 2)", "hypot(1px, 1)",
        "atan2(1px, 1)", "round(1px, 1)", "calc(1px * 1px + 1px)"]:
      checkpoint text
      check not cssMathType(text).ok
    # A function that takes numbers only, or a number or an angle.
    for text in ["pow(2px, 2)", "pow(2px, 2px)", "log(8px, 2px)", "sqrt(4px)", "log(8px)", "exp(1px)",
        "asin(1px)", "sin(1px)", "tan(1s)", "round(1.5px)",
        "round(line-width, 2)", "round(line-width, 1s)"]:
      checkpoint text
      check not cssMathType(text).ok

  test "a malformed call has no type":
    for text in ["calc()", "calc( )", "calc(1px", "calc(1px +)",
        "calc(1px + )", "calc(+ 1px)", "calc(1px 2px)", "calc(1px,2px)",
        "min()", "min(1px,)", "min(,1px)", "max(1px,,2px)", "clamp(1px)",
        "clamp(1px, 2px)", "clamp(1px, 2px, 3px, 4px)", "mod(1px)",
        "mod(1px, 2px, 3px)", "round()", "round(up)", "round(up 1, 2)",
        "round(sideways, 1, 2)", "round(1, 2, 3)", "round(1, up)",
        "abs(1px, 2px)", "sign()", "sin(1, 2)", "atan2(1)", "pow(2)",
        "log(1, 2, 3)", "calc(1px * )", "calc(* 1px)", "calc(1px / / 2)",
        "calc(1foo)", "calc(red)", "calc(1px;)", "calc({1px})", "calc([1px])",
        "calc('1px')", "foo(1px)", "calc", "1px", "", "calc(1px) 2px",
        "2px calc(1px)", "calc(1px)calc(1px)", "calc(foo(1px))",
        "calc((1px)", "calc(())"]:
      checkpoint text
      check not cssMathType(text).ok

  test "a plus or minus needs whitespace on both sides":
    for text in ["calc(1px+2px)", "calc(1px +2px)", "calc(1px+ 2px)",
        "calc(1px -2px)", "calc(1px-2px)", "calc(1px -(2px))",
        "calc(1px/**/+/**/2px)"]:
      checkpoint text
      check not cssMathType(text).ok
    for text in ["calc(1px + 2px)", "calc(1px - 2px)", "calc(1px - -2px)",
        "calc(1px + +2px)", "calc(1px\n+\t2px)", "calc(1px /**/+/**/ 2px)",
        "calc(2*3px)", "calc(3px/2)", "calc(2 * -3px)", "calc( 1px )",
        "calc((1px + 2px)*2)", " calc(1px) ", "calc(1px)/* a */"]:
      checkpoint text
      check takes(text, cbtLength)

  test "names, units and constants are read in any case":
    for text in ["CALC(1PX)", "Min(1Px, 2EM)", "calc(PI * 1px)", "calc(E * 1px)",
        "round(UP, 1px, 2px)", "calc(1\\70 x)", "c\\61lc(1px)"]:
      checkpoint text
      check takes(text, cbtLength)

  test "a bound of clamp may be none, the value may not":
    check takes("clamp(none, 2px, 3px)", cbtLength)
    check takes("clamp(1px, 2px, NONE)", cbtLength)
    check takes("clamp(none, 2px, none)", cbtLength)
    for text in ["clamp(1px, none, 3px)", "min(none, 1px)", "calc(none)",
        "clamp(none + 1px, 2px, 3px)", "clamp(none, 2px, 3s)"]:
      checkpoint text
      check not cssMathType(text).ok

  test "a percentage is what its place makes of it":
    # Resolved against a length: it adds to one and stands alone.
    for text in ["calc(10% + 1px)", "min(10%, 1px)", "calc(10%)", "abs(10%)",
        "calc(10% * 2)", "round(15%, 10px)"]:
      checkpoint text
      check takes(text, cbtLength, cpLength)
      # Where a length takes no percentage, none of them is one.
      check not cssMathType(text).ok
      check not takesNumber(text, cpLength)
    # A type of its own: it does not add to a number or a length.
    check takes("calc(10% + 5%)", cbtPercent, cpOwnType)
    check takesNumber("calc(10% / 5%)", cpOwnType)
    check takesNumber("sign(10%)", cpOwnType)
    check not cssMathType("calc(10% + 1)", cpOwnType).ok
    check not cssMathType("calc(10% + 1px)", cpOwnType).ok
    # Resolved against another type.
    check takes("calc(10% + 1deg)", cbtAngle, cpAngle)
    check not cssMathType("calc(10% + 1deg)", cpLength).ok
    # A number made from percentages is one only where percentages are.
    for text in ["sign(10%)", "calc(10% / 5%)", "sign(1px + 10%)",
        "sin(10% / 1%)"]:
      checkpoint text
      check not takesNumber(text)
      check takesNumber(text, cpLength)
    check not takes("atan2(10%, 5%)", cbtAngle)
    check takes("atan2(10%, 5%)", cbtAngle, cpLength)

  test "a part of known type counts as what it is":
    # `x` and `size`, by their place in the text.
    let known = @[CssKnownPart(first: 5, after: 6),
      CssKnownPart(first: 9, after: 13, isLength: true)]
    check cssMathType("calc(x * size)", known = known).isOfBase(cbtLength)
    check not cssMathType("calc(x + size)", known = known).ok
    check not cssMathType("calc(x * size)").ok

  test "a var() fits every type, and the rest is still checked":
    for text in ["calc(var(--a))", "calc(var(--a) * 1px)",
        "calc(var(--a, (1, 2)) * 1px)", "min(var(--a), 1px)"]:
      checkpoint text
      check takes(text, cbtLength)
    check takesNumber("calc(var(--a))")
    check not takesNumber("min(var(--a), 1px)")
    for text in ["calc(var(--a)", "calc(var(--a) + )", "calc(1px + 1s + var(--a))"]:
      checkpoint text
      check not cssMathType(text).ok

  test "nesting is taken to the depth CSS asks for, and has an end":
    proc nested(open, close: string; depth: int): string =
      repeat(open, depth) & "1px" & repeat(close, depth)
    for depth in [1, 32, 100]:
      check takes(nested("calc(", ")", depth), cbtLength)
      check takes("calc(" & nested("(", ")", depth) & ")", cbtLength)
    # Deeper is invalid, not a crash.
    check not cssMathType(nested("calc(", ")", 100_000)).ok
    check not cssMathType("calc(" & nested("(", ")", 100_000) & ")").ok
    var terms = "calc(1px"
    for i in 1 .. 1000: terms.add " + 1px"
    check takes(terms & ")", cbtLength)
