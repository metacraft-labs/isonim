## The CSS data types whose meaning is prose in the specifications
## (CSS Values 4 §4 to §7, CSS Color 4 §5.2, CSS Syntax 3 §8.2).
##
## `matchCssType` answers where a value of one of these types that starts at a
## token can end. All other types have a definition in `definitions.nim`.

import std/[math, parseutils, strutils]
from std/unicode import runeLen
import isonim/css/values/math as css_math
import isonim/css/values/svg_path
import isonim/css/values/tokenizer

type
  CssRange* = object
    ## The `[lo,hi]` of a definition. It binds what is written as a number:
    ## a math function is clamped later instead (§10.12).
    lo*, hi*: float

const
  anyRange* = CssRange(lo: NegInf, hi: Inf)
  cssPrimitiveTypes* = ["angle", "angle-percentage", "any-value", "calc-sum",
    "custom-ident", "dashed-ident", "declaration-value", "dimension", "flex",
    "four-characters", "frequency", "frequency-percentage", "hash-token",
    "hex-color", "ident", "ident-token", "integer", "length",
    "length-percentage", "number", "number-token", "one-character",
    "percentage", "resolution", "string", "svg-path", "time", "time-percentage",
    "url-modifier", "url-token", "zero"]
  cssWideKeywords* = ["initial", "inherit", "unset", "revert", "revert-layer",
    "revert-rule"]
    ## CSS Cascade 5 §7.3 and CSS Cascade 6.
  openers = {ctkFunction, ctkOpenParen, ctkOpenSquare, ctkOpenBrace}
  closers = {ctkCloseParen, ctkCloseSquare, ctkCloseBrace}

func afterBlock*(tokens: openArray[CssToken]; at: int): int =
  ## Where the function or block that opens at ``at`` ends, or -1 when it is
  ## not closed.
  var open: seq[CssTokenKind]
  for k in at ..< tokens.len:
    case tokens[k].kind
    of ctkFunction, ctkOpenParen: open.add ctkCloseParen
    of ctkOpenSquare: open.add ctkCloseSquare
    of ctkOpenBrace: open.add ctkCloseBrace
    of closers:
      if open.len == 0 or open.pop() != tokens[k].kind: return -1
      if open.len == 0: return k + 1
    else: discard
  -1

func amount(token: CssToken): float =
  ## An amount too large for a float is infinite, which any range that has no
  ## upper end takes.
  discard parseFloat(token.number, result)

func inRange(token: CssToken; range: CssRange): bool =
  var value = token.amount
  if token.kind == ctkDimension:
    # The only bounds with a unit besides zero are degrees.
    case asciiLower(token.unit)
    of "grad": value *= 0.9
    of "rad": value = radToDeg(value)
    of "turn": value *= 360
    else: discard
  value >= range.lo and value <= range.hi

func dimensionBase(kind: string): tuple[known: bool; base: CssBaseType] =
  case kind
  of "length", "length-percentage": (true, cbtLength)
  of "angle", "angle-percentage": (true, cbtAngle)
  of "time", "time-percentage": (true, cbtTime)
  of "frequency", "frequency-percentage": (true, cbtFrequency)
  of "resolution": (true, cbtResolution)
  of "flex": (true, cbtFlex)
  else: (false, cbtLength)

func takesPercentages(kind: string): bool =
  kind in ["length-percentage", "angle-percentage", "time-percentage",
    "frequency-percentage", "percentage"]

func percentagesOf*(kind: string): CssPercentages =
  ## What a percentage stands for in a math function of this type.
  case kind
  of "length-percentage": cpLength
  of "angle-percentage": cpAngle
  of "time-percentage": cpTime
  of "frequency-percentage": cpFrequency
  of "percentage": cpOwnType
  else: cpNone

func isNumeric(kind: string): bool =
  kind in ["number", "integer", "percentage"] or dimensionBase(kind).known

func within(known: openArray[CssKnownPart]; first, after, shift: int): seq[CssKnownPart] =
  ## The parts inside ``first ..< after``, moved by ``shift``.
  for part in known:
    if part.first >= first and part.after <= after:
      result.add CssKnownPart(first: part.first + shift, after: part.after + shift,
        isLength: part.isLength)

func matchMath(kind, text: string; tokens: openArray[CssToken]; at: int;
    percentages: CssPercentages; known: openArray[CssKnownPart]): int =
  ## Where the math function at ``at`` ends when it stands for this type.
  let after = afterBlock(tokens, at)
  if after < 0: return -1
  let (first, last) = (tokens[at].first, tokens[after - 1].after)
  let resolved = cssMathType(text[first ..< last], percentages,
    known.within(first, last, -first))
  let fits =
    case kind
    of "number", "integer": resolved.isNumber
    of "percentage": resolved.isOfBase(cbtPercent)
    else: resolved.isOfBase(dimensionBase(kind).base)
  if fits: after else: -1

func matchNumeric(kind: string; token: CssToken; range: CssRange): bool =
  case token.kind
  of ctkNumber:
    case kind
    of "number": token.inRange(range)
    of "integer": token.integer and token.inRange(range)
    # A zero length needs no unit (§6). A zero angle does; the definitions
    # name `<zero>` where one is taken.
    of "length", "length-percentage": token.amount == 0 and token.inRange(range)
    else: false
  of ctkPercentage:
    takesPercentages(kind) and token.inRange(range)
  of ctkDimension:
    let (measures, base) = dimensionBase(kind)
    let (known, unitBase) = cssUnitType(token.unit)
    measures and known and unitBase == base and token.inRange(range)
  else: false

func isHexColor(token: CssToken): bool =
  if token.kind != ctkHash or token.value.len notin [3, 4, 6, 8]: return false
  for ch in token.value:
    if ch notin {'0'..'9', 'a'..'f', 'A'..'F'}: return false
  true

func isCssCustomIdent*(token: CssToken): bool =
  ## A `<custom-ident>` (§4.2): never a CSS-wide keyword, nor `default`.
  token.kind == ctkIdent and
    asciiLower(token.value) notin cssWideKeywords and
    asciiLower(token.value) != "default"

func isDashedIdent*(token: CssToken): bool =
  ## The name of a custom property. `--` alone is reserved (CSS Variables 1 §2).
  token.kind == ctkIdent and token.value.len > 2 and token.value[0 .. 1] == "--"

func matchCalcSum(text: string; tokens: openArray[CssToken]; at: int;
    known: openArray[CssKnownPart]): int =
  ## A `<calc-sum>` of `calc-size()`, which is a length.
  var after = at
  while after < tokens.len and
      tokens[after].kind notin closers + {ctkComma, ctkSemicolon}:
    after = if tokens[after].kind in openers: afterBlock(tokens, after) else: after + 1
    if after < 0: return -1
  if after == at: return -1
  const head = "calc("
  let (first, last) = (tokens[at].first, tokens[after - 1].after)
  if cssMathType(head & text[first ..< last] & ")", cpLength,
      known.within(first, last, head.len - first)).isOfBase(cbtLength): after
  else: -1

func afterKnown(kind: string; tokens: openArray[CssToken]; at: int;
    known: openArray[CssKnownPart]): int =
  ## Where the known part at ``at`` ends when it is of this type, or -1.
  for part in known:
    if part.first == tokens[at].first and kind in (
        if part.isLength: ["length", "length-percentage"] else: ["number", "integer"]):
      result = at + 1
      while result < tokens.len and tokens[result].first < part.after: inc result
      return
  -1

func matchCssType*(kind, text: string; tokens: openArray[CssToken]; at: int;
    range = anyRange; percentages = cpNone;
    known: openArray[CssKnownPart] = []): seq[int] =
  ## Where a value of the type ``kind`` that starts at token ``at`` can end.
  ## ``tokens`` are those of ``text`` without whitespace and comments.
  ## ``percentages`` is what a percentage in a math function stands for when
  ## the type itself takes none. ``known`` are the parts of ``text`` that are
  ## a length or a number by their place.
  if at >= tokens.len: return
  template token: CssToken = tokens[at]
    # In place: the JS backend would copy the token and its strings.
  if kind.isNumeric:
    if known.len > 0:
      let after = afterKnown(kind, tokens, at, known)
      if after >= 0: return @[after]
    if token.kind == ctkFunction and isCssMathFunction(token.value):
      let own = percentagesOf(kind)
      let after = matchMath(kind, text, tokens, at,
        if own == cpNone: percentages else: own, known)
      if after >= 0: return @[after]
    elif matchNumeric(kind, token, range): return @[at + 1]
    return
  case kind
  of "calc-sum":
    let after = matchCalcSum(text, tokens, at, known)
    if after >= 0: return @[after]
  of "any-value", "declaration-value":
    # The callers check for bad tokens, `;` and `!` in the whole value.
    var after = at
    while after < tokens.len and tokens[after].kind notin closers:
      after = if tokens[after].kind in openers: afterBlock(tokens, after) else: after + 1
      if after < 0: return
      result.add after
  of "url-modifier":
    if token.kind == ctkIdent: return @[at + 1]
    if token.kind == ctkFunction:
      let after = afterBlock(tokens, at)
      if after >= 0: return @[after]
  else:
    let fits =
      case kind
      of "zero": token.kind == ctkNumber and token.amount == 0
      of "number-token": token.kind == ctkNumber
      of "dimension": token.kind == ctkDimension
      of "string": token.kind == ctkString and token.closed
      of "one-character": token.kind == ctkString and token.value.runeLen == 1
      of "four-characters":
        token.kind == ctkString and token.value.len == 4 and
          allCharsInSet(token.value, {' ' .. '~'})
      of "svg-path": token.kind == ctkString and isSvgPath(token.value)
      of "url-token": token.kind == ctkUrl and token.closed
      of "ident", "ident-token": token.kind == ctkIdent
      of "custom-ident": token.isCssCustomIdent
      of "dashed-ident": token.isDashedIdent
      of "hash-token": token.kind == ctkHash
      of "hex-color": token.isHexColor
      else: false
    if fits: return @[at + 1]
