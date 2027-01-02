## The types of CSS math functions (CSS Values 4 §10,
## https://drafts.csswg.org/css-values-4/#math).
##
## `cssMathType` answers what a math function resolves to: a length, a number,
## an angle and so on, or nothing when the function is malformed or mixes
## types. The type is the power of each base type, carried through `*` and `/`
## and judged only for the whole function (§10.9), so `2px * 2px / 1px` is a
## length and `1px * 1px` is no value of any property.
##
## A percentage has one meaning in one place: a length in `width`, an angle in
## a hue. So the caller says what it means there, and the percent hints that
## CSS Typed OM adds to a type, for values that have no place yet, are not
## needed.
##
## Nothing is computed. A division by zero and an infinite result are values
## to CSS (§10.9), and a result outside a property's range is clamped later
## (§10.12), so neither makes a function invalid.

import std/parseutils

import isonim/css/values/tokenizer

const substitutionFunctions* = ["var", "env", "attr", "if", "inherit"]
  ## Replaced before the value is used (CSS Values 5 §7), so what one stands
  ## for in a calculation is not known here.

type
  CssBaseType* = enum
    ## The base types of CSS Typed OM §4.3.2.
    cbtLength, cbtAngle, cbtTime, cbtFrequency, cbtResolution, cbtFlex,
    cbtPercent

  CssPercentages* = enum
    ## What a percentage means where the math function stands.
    cpNone        ## The place takes no percentages.
    cpOwnType     ## It takes them, and they are not turned into another type
                  ## (or into a number, which §10.9 treats alike).
    cpLength      ## They are resolved against a length, as in `width`.
    cpAngle
    cpTime
    cpFrequency

  CssMathType* = object
    ## The type of a math function or of a part of one.
    ok*: bool
      ## False: malformed, or no type. The other fields then mean nothing.
    unknown*: bool
      ## It holds a `var()`, whose type is known only once it is replaced.
      ## It fits every place.
    powers: array[CssBaseType, int]

  CssKnownPart* = object
    ## A part of the text whose type its place decides: a function such as
    ## `anchor()`, or a keyword that names a component of a colour.
    first*, after*: int
    isLength*: bool
      ## Else it is a number.

  Parser = object
    known: seq[CssKnownPart]
    tokens: seq[CssToken]
    at: int
    percentages: CssPercentages

const
  mathFunctions = ["calc", "min", "max", "clamp", "round", "mod", "rem",
    "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "pow", "sqrt",
    "hypot", "log", "exp", "abs", "sign",
    # CSS Values 5. `calc-interpolate()` and `random()` are not read yet.
    "progress", "calc-mix"]
  roundingStrategies = ["nearest", "up", "down", "to-zero", "line-width"]
  lengthUnits = [
    # Relative to a font (§6.1.1).
    "em", "rem", "ex", "rex", "cap", "rcap", "ch", "rch", "ic", "ric", "lh",
    "rlh",
    # Relative to the viewport (§6.1.2).
    "vw", "vh", "vi", "vb", "vmin", "vmax", "svw", "svh", "svi", "svb",
    "svmin", "svmax", "lvw", "lvh", "lvi", "lvb", "lvmin", "lvmax", "dvw",
    "dvh", "dvi", "dvb", "dvmin", "dvmax",
    # Absolute (§6.2).
    "cm", "mm", "q", "in", "pt", "pc", "px",
    # Relative to a query container (CSS Conditional 5 §6).
    "cqw", "cqh", "cqi", "cqb", "cqmin", "cqmax"]
  maxDepth = 128
    ## CSS asks for at least 32 levels of nesting and has a function nested
    ## deeper than an implementation supports treated as invalid (§10.8).

func isCssMathFunction*(name: string): bool =
  ## Whether ``name`` is a math function, in any case.
  asciiLower(name) in mathFunctions

func cssUnitType*(unit: string): tuple[known: bool, base: CssBaseType] =
  ## The base type of a dimension with ``unit``, in any case.
  let name = asciiLower(unit)
  if name in lengthUnits: (true, cbtLength)
  elif name in ["deg", "grad", "rad", "turn"]: (true, cbtAngle)
  elif name in ["s", "ms"]: (true, cbtTime)
  elif name in ["hz", "khz"]: (true, cbtFrequency)
  elif name in ["dpi", "dpcm", "dppx", "x"]: (true, cbtResolution)
  elif name == "fr": (true, cbtFlex)
  else: (false, cbtLength)

func failure(): CssMathType = CssMathType()
func number(): CssMathType = CssMathType(ok: true)
func ofBase(base: CssBaseType): CssMathType =
  result = CssMathType(ok: true)
  result.powers[base] = 1

func add(first, second: CssMathType): CssMathType =
  ## "Add two types": the type of a sum, and of arguments that must have a
  ## consistent type.
  if not first.ok or not second.ok: return failure()
  if first.unknown: second
  elif second.unknown or first.powers == second.powers: first
  else: failure()

func multiply(first, second: CssMathType; invert = false): CssMathType =
  ## "Multiply two types", the second one inverted for a division.
  if not first.ok or not second.ok: return failure()
  if first.unknown or second.unknown:
    return CssMathType(ok: true, unknown: true)
  result = first
  for base in CssBaseType:
    if invert: result.powers[base] -= second.powers[base]
    else: result.powers[base] += second.powers[base]

func isNumber*(t: CssMathType): bool =
  ## Whether ``t`` is a `<number>`. Such a function also stands for an
  ## `<integer>` (§10.9).
  t.ok and (t.unknown or t.powers == number().powers)

func isOfBase*(t: CssMathType; base: CssBaseType): bool =
  ## Whether ``t`` is a `<length>`, an `<angle>` and so on, as ``base`` says,
  ## or a `<percentage>` for `cbtPercent`. Where percentages stand for a
  ## length, a length is any `<length-percentage>`.
  t.ok and (t.unknown or t.powers == ofBase(base).powers)

func peek(p: Parser): CssToken =
  if p.at < p.tokens.len: p.tokens[p.at]
  else: CssToken(kind: ctkSemicolon)
    # Nothing a calculation can hold.

func skipSpace(p: var Parser): bool {.discardable.} =
  ## Whether there was any.
  while p.at < p.tokens.len and p.tokens[p.at].kind == ctkWhitespace:
    inc p.at
    result = true

func callType(p: var Parser; name: string; depth: int): CssMathType

func sumType(p: var Parser; depth: int): CssMathType

func percentType(percentages: CssPercentages): CssMathType =
  case percentages
  of cpNone: failure()
  of cpOwnType: ofBase(cbtPercent)
  of cpLength: ofBase(cbtLength)
  of cpAngle: ofBase(cbtAngle)
  of cpTime: ofBase(cbtTime)
  of cpFrequency: ofBase(cbtFrequency)

func skipCall(p: var Parser): bool =
  ## Moves past the rest of a call whose `(` was read. False when it does not
  ## end.
  var open = 1
  while p.at < p.tokens.len:
    case p.tokens[p.at].kind
    of ctkFunction, ctkOpenParen: inc open
    of ctkCloseParen: dec open
    else: discard
    inc p.at
    if open == 0: return true

func valueType(p: var Parser; depth: int): CssMathType =
  ## `<calc-value>` (§10.8).
  p.skipSpace()
  let token = p.peek()
  for part in p.known:
    if part.first == token.first and p.at < p.tokens.len:
      while p.at < p.tokens.len and p.tokens[p.at].first < part.after: inc p.at
      return if part.isLength: ofBase(cbtLength) else: number()
  inc p.at
  case token.kind
  of ctkNumber: number()
  of ctkPercentage: percentType(p.percentages)
  of ctkDimension:
    let (known, base) = cssUnitType(token.unit)
    if known: ofBase(base) else: failure()
  of ctkIdent:
    if asciiLower(token.value) in ["e", "pi", "infinity", "-infinity", "nan"]:
      number()
    else: failure()
  of ctkOpenParen:
    if depth >= maxDepth: return failure()
    let inner = sumType(p, depth + 1)
    if p.peek().kind != ctkCloseParen: return failure()
    inc p.at
    inner
  of ctkFunction:
    let name = asciiLower(token.value)
    if name in substitutionFunctions:
      if p.skipCall(): CssMathType(ok: true, unknown: true) else: failure()
    elif name in mathFunctions and depth < maxDepth:
      callType(p, name, depth + 1)
    else: failure()
  else: failure()

func productType(p: var Parser; depth: int): CssMathType =
  ## `<calc-product>`. Whitespace around `*` and `/` is optional.
  result = valueType(p, depth)
  while result.ok:
    let before = p.at
    p.skipSpace()
    let token = p.peek()
    if not (token.isDelim('*') or token.isDelim('/')):
      # The whitespace may belong to a `+` or `-`.
      p.at = before
      return
    inc p.at
    result = multiply(result, valueType(p, depth), invert = token.isDelim('/'))

func sumType(p: var Parser; depth: int): CssMathType =
  ## `<calc-sum>`. `+` and `-` need whitespace on both sides, or they would
  ## read as the sign of a number. Leaves the parser on what ends the sum.
  result = productType(p, depth)
  while result.ok:
    let spaced = p.skipSpace()
    let token = p.peek()
    if not (token.isDelim('+') or token.isDelim('-')): return
    inc p.at
    if not spaced or p.peek().kind != ctkWhitespace: return failure()
    result = add(result, productType(p, depth))

func takeWord(p: var Parser; words: openArray[string]): string =
  ## The word of ``words`` that is the whole next argument, in lower case,
  ## with the parser past it; or "", with the parser where it was.
  let before = p.at
  p.skipSpace()
  let token = p.peek()
  if token.kind == ctkIdent and asciiLower(token.value) in words:
    inc p.at
    p.skipSpace()
    if p.peek().kind in {ctkComma, ctkCloseParen}:
      return asciiLower(token.value)
  p.at = before

func takeShare(p: var Parser; depth: int): bool =
  ## A percentage from 0 to 100, with the parser past it. What a math function
  ## gives is clamped, so its type decides.
  let token = p.peek()
  if token.kind == ctkPercentage:
    var share: float
    discard parseFloat(token.number, share)
    inc p.at
    return share >= 0 and share <= 100
  let outside = p.percentages
  p.percentages = cpOwnType
  result = valueType(p, depth).isOfBase(cbtPercent)
  p.percentages = outside

func callType(p: var Parser; name: string; depth: int): CssMathType =
  ## The type of a call of ``name`` (§10.2-10.8), with the parser past its
  ## `(`; leaves it past the `)`.
  var strategy = ""
  if name == "round":
    strategy = p.takeWord(roundingStrategies)
    if strategy.len > 0:
      if p.peek().kind != ctkComma: return failure()
      inc p.at
  elif name == "progress":
    p.skipSpace()
    let token = p.peek()
    if token.kind == ctkIdent and asciiLower(token.value) == "no-clamp": inc p.at
  # The arguments. `clamp()` may leave out a bound with `none`.
  var args: seq[CssMathType]
  while true:
    let bound = name == "clamp" and args.len in [0, 2] and
      p.takeWord(["none"]).len > 0
    let arg = if bound: CssMathType(ok: true, unknown: true)
              else: sumType(p, depth)
    if not arg.ok: return failure()
    args.add arg
    if name == "calc-mix" and p.peek().kind in {ctkPercentage, ctkFunction}:
      # The share of this argument, not a value of the calculation: a
      # `<percentage [0,100]>` (CSS Values 5, calc-mix()).
      if not takeShare(p, depth): return failure()
      p.skipSpace()
    let next = p.peek()
    inc p.at
    if next.kind == ctkCloseParen: break
    if next.kind != ctkComma: return failure()
  # Their consistent type.
  var common = args[0]
  for i in 1 ..< args.len: common = add(common, args[i])
  if not common.ok: return failure()
  let plain = common.isNumber
  let count = args.len
  result = failure()
  case name
  of "calc", "abs":
    if count == 1: result = common
  of "progress":
    if count == 3: result = number()
  of "min", "max", "hypot", "calc-mix":
    result = common
  of "clamp":
    if count == 3: result = common
  of "mod", "rem":
    if count == 2: result = common
  of "round":
    if strategy == "line-width":
      if count <= 2 and common.isOfBase(cbtLength):
        result = common
    elif count == 2 or (count == 1 and plain):
      result = common
  of "sign":
    if count == 1: result = number()
  of "sin", "cos", "tan":
    if count == 1 and (plain or common.isOfBase(cbtAngle)):
      result = number()
  of "asin", "acos", "atan":
    if count == 1 and plain: result = ofBase(cbtAngle)
  of "atan2":
    if count == 2: result = ofBase(cbtAngle)
  of "pow":
    if count == 2 and plain: result = number()
  of "sqrt", "exp":
    if count == 1 and plain: result = number()
  of "log":
    if count <= 2 and plain: result = number()
  else: discard

func cssMathType*(text: string; percentages = cpNone;
    known: seq[CssKnownPart] = @[]): CssMathType =
  ## The type of ``text`` when it is one math function and nothing else
  ## (whitespace and comments around it aside), where percentages mean
  ## ``percentages``. Not ``ok`` otherwise.
  var p = Parser(tokens: significant(cssTokens(text)), percentages: percentages,
    known: known)
  p.skipSpace()
  let token = p.peek()
  if token.kind != ctkFunction or not isCssMathFunction(token.value):
    return failure()
  inc p.at
  result = callType(p, asciiLower(token.value), 1)
  p.skipSpace()
  if p.at < p.tokens.len: result = failure()
