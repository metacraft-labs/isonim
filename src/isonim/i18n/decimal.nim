## Exact decimal numbers for plural selection and number formatting.
##
## A number reaches the plural rules and the formatter as an `I18nDecimal`: its
## integer and visible fraction digits as text, so that `1.50` keeps `v = 2`
## (UTS #35 Part 3, plural operands) and so that the C and JS backends compute
## the same operands and the same rounding. Nothing here uses `int64`, which the
## JS backend represents as a BigInt, or a float beyond the conversion of a
## `float` argument to its shortest round-trip decimal text.

import std/strutils

type
  DecimalKind* = enum
    dkFinite, dkInfinity, dkNaN

  I18nDecimal* = object
    ## `negative` `intDigits`.`fracDigits` × 10^0. The compact exponent
    ## (`exponent`, the `c`/`e` plural operand) is already applied to the
    ## digits: `1.1c3` is `intDigits = "1100"`, `exponent = 3`.
    kind*: DecimalKind
    negative*: bool
    intDigits*: string   ## no leading zeros; "0" when the integer part is zero
    fracDigits*: string  ## the visible fraction digits, trailing zeros kept
    exponent*: int       ## compact decimal exponent (`c` and `e`); 0 normally

  PluralOperands* = object
    ## The operands of UTS #35 Part 3, as the generated rules read them.
    ## Integer operands saturate at `operandCap`: every value a CLDR rule
    ## compares with is far below it, so the comparison stays exact.
    nInt*: bool          ## `n` is an integer (`t = 0`)
    i*, i10*, i100*, i1000*, i1000000*: int
    v*, w*: int
    f*, f10*, f100*: int
    t*, t10*, t100*: int
    e*: int

const operandCap* = 1_000_000_000  ## 10^9: within int32, exact on both backends

proc stripLeadingZeros(s: string): string =
  var k = 0
  while k < s.len - 1 and s[k] == '0': inc k
  result = s[k .. ^1]
  if result.len == 0: result = "0"

proc isZero*(d: I18nDecimal): bool =
  d.kind == dkFinite and d.intDigits == "0" and
    d.fracDigits.allCharsInSet({'0'})

proc parseDecimal*(s: string): I18nDecimal =
  ## Parses `-12.50`, `1c6`, `1.0000001c6` (compact exponent, as in CLDR's
  ## plural samples; `e` is accepted for it too), `1e-7` is *not* a compact
  ## exponent when it is negative: a negative exponent shifts the point left
  ## and is recorded as 0. Raises `ValueError` on anything else.
  var p = 0
  result.kind = dkFinite
  if p < s.len and s[p] in {'-', '+'}:
    result.negative = s[p] == '-'
    inc p
  if s.substr(p) in ["inf", "Inf", "INF", "Infinity"]:
    result.kind = dkInfinity
    return
  if s.substr(p).toLowerAscii == "nan":
    result.kind = dkNaN
    result.negative = false
    return
  var intPart, fracPart: string
  while p < s.len and s[p] in Digits:
    intPart.add s[p]; inc p
  if p < s.len and s[p] == '.':
    inc p
    while p < s.len and s[p] in Digits:
      fracPart.add s[p]; inc p
  if intPart.len == 0 and fracPart.len == 0:
    raise newException(ValueError, "not a decimal number: " & s)
  var exp = 0
  if p < s.len and s[p] in {'c', 'e', 'E'}:
    inc p
    var expNeg = false
    if p < s.len and s[p] in {'-', '+'}:
      expNeg = s[p] == '-'
      inc p
    var expText = ""
    while p < s.len and s[p] in Digits:
      expText.add s[p]; inc p
    if expText.len == 0:
      raise newException(ValueError, "not a decimal number: " & s)
    exp = parseInt(expText)
    if expNeg: exp = -exp
  if p != s.len:
    raise newException(ValueError, "not a decimal number: " & s)
  if intPart.len == 0: intPart = "0"
  if exp > 0:
    # Shift the point right; the shifted value keeps no more fraction digits
    # than were written after the shift (1.0000001c6 = 1000000.1).
    let moved = min(exp, fracPart.len)
    intPart.add fracPart[0 ..< moved]
    fracPart = fracPart[moved .. ^1]
    for _ in moved ..< exp: intPart.add '0'
    result.exponent = exp
  elif exp < 0:
    let k = -exp
    var digits = intPart
    while digits.len <= k: digits = "0" & digits
    fracPart = digits[digits.len - k .. ^1] & fracPart
    intPart = digits[0 ..< digits.len - k]
  result.intDigits = stripLeadingZeros(intPart)
  result.fracDigits = fracPart

proc toDecimal*(x: SomeInteger): I18nDecimal =
  result.kind = dkFinite
  var s = $x
  if s[0] == '-':
    result.negative = true
    s = s[1 .. ^1]
  result.intDigits = s

proc toDecimal*(x: float): I18nDecimal =
  ## A float becomes its shortest round-trip decimal text, which both
  ## backends compute; trailing zeros of the fraction are not visible digits
  ## (a float has none: `1.0` is the integer 1, as in JavaScript).
  if x != x:
    return I18nDecimal(kind: dkNaN)
  if x == Inf or x == NegInf:
    return I18nDecimal(kind: dkInfinity, negative: x < 0)
  # `$` gives the shortest round-trip text on C ("1e+21" or "1e21",
  # "1e-07") and on JS ("1e+21", "1e-7"); parseDecimal reads both, and a
  # positive exponent here is a plain power of ten, not a compact exponent.
  var s = $x
  let neg = s.startsWith("-")
  if neg: s = s[1 .. ^1]
  var mant = s
  var exp = 0
  let ePos = s.find({'e', 'E'})
  if ePos >= 0:
    mant = s[0 ..< ePos]
    exp = parseInt(s[ePos + 1 .. ^1].strip(chars = {'+'}))
  result = parseDecimal(mant)
  if exp != 0:
    # Apply exp as a plain shift of the point (not a compact exponent).
    var digits = result.intDigits & result.fracDigits
    var point = result.intDigits.len + exp
    while point > digits.len: digits.add '0'
    while point < 0:
      digits = "0" & digits
      inc point
    result.intDigits = stripLeadingZeros(digits[0 ..< point])
    result.fracDigits = digits[point .. ^1]
    result.exponent = 0
  result.fracDigits = result.fracDigits.strip(leading = false, chars = {'0'})
  result.negative = neg   # -0.0 keeps its sign, as in ECMA-402 formatting

proc toDecimal*(d: I18nDecimal): I18nDecimal = d

proc `$`*(d: I18nDecimal): string =
  ## Plain text form, for diagnostics and tests: `-1.50`, `1100c3`.
  case d.kind
  of dkNaN: return "NaN"
  of dkInfinity: return (if d.negative: "-inf" else: "inf")
  of dkFinite: discard
  if d.negative: result.add '-'
  result.add d.intDigits
  if d.fracDigits.len > 0:
    result.add '.'
    result.add d.fracDigits
  if d.exponent != 0:
    result.add 'c'
    result.add $d.exponent

proc satInt(digits: string): int =
  ## The integer value of `digits`, saturated at `operandCap`.
  let s = stripLeadingZeros(digits)
  if s.len > 9: return operandCap
  parseInt(s)

proc modPow10(digits: string, k: int): int =
  ## `digits` mod 10^k, exact for any length.
  if digits.len <= k: satInt(digits)
  else: satInt(digits[digits.len - k .. ^1])

proc operands*(d: I18nDecimal): PluralOperands =
  ## UTS #35 plural operands of |d|. Infinity and NaN select as `other` in
  ## every locale; they get operands no rule matches except `other`'s.
  if d.kind != dkFinite:
    return PluralOperands(nInt: false, i: operandCap, v: 1, w: 1,
                          f: 1, t: 1, f10: 1, f100: 1, t10: 1, t100: 1)
  let i = d.intDigits
  let f = d.fracDigits
  let t = f.strip(leading = false, chars = {'0'})
  result.nInt = t.len == 0
  result.i = satInt(i)
  result.i10 = modPow10(i, 1)
  result.i100 = modPow10(i, 2)
  result.i1000 = modPow10(i, 3)
  result.i1000000 = modPow10(i, 6)
  result.v = f.len
  result.w = t.len
  result.f = if f.len == 0: 0 else: satInt(f)
  result.f10 = if f.len == 0: 0 else: modPow10(f, 1)
  result.f100 = if f.len == 0: 0 else: modPow10(f, 2)
  result.t = if t.len == 0: 0 else: satInt(t)
  result.t10 = if t.len == 0: 0 else: modPow10(t, 1)
  result.t100 = if t.len == 0: 0 else: modPow10(t, 2)
  result.e = d.exponent

proc roundHalfExpand*(d: I18nDecimal, maxFrac: int): I18nDecimal =
  ## Rounds to at most `maxFrac` fraction digits, half away from zero
  ## (ECMA-402's default rounding mode, `halfExpand`).
  result = d
  if d.kind != dkFinite or d.fracDigits.len <= maxFrac: return
  let roundUp = d.fracDigits[maxFrac] >= '5'
  var digits = d.intDigits & d.fracDigits[0 ..< maxFrac]
  if roundUp:
    var k = digits.len - 1
    while k >= 0:
      if digits[k] == '9':
        digits[k] = '0'
        dec k
      else:
        digits[k] = chr(ord(digits[k]) + 1)
        break
    if k < 0: digits = "1" & digits
  let intLen = digits.len - maxFrac
  result.intDigits = stripLeadingZeros(digits[0 ..< intLen])
  result.fracDigits = digits[intLen .. ^1]
  # The sign stays: -0.0004 rounded to 0 digits formats as "-0", as
  # ECMA-402 does; plural operands ignore the sign.
