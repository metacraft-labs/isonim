## Number formatting from CLDR 49: decimal, percent and currency, in each
## locale's default numbering system, with the digit options of ECMA-402's
## `Intl.NumberFormat` (which MessageFormat 2's `:number`, `:percent` and
## `:currency` options mirror). One Nim implementation on the C and JS
## backends: it does not use `Intl`, so a server-rendered page and its
## hydrated client produce the same text.

import std/[strutils, tables]
import std/unicode except strip, split, repeat
import ./decimal, ./locale
import ./cldr/[types, numbers]

export DecimalKind, I18nDecimal

type
  NumberStyle* = enum
    nsDecimal, nsPercent, nsCurrency

  CurrencyDisplay* = enum
    cdSymbol, cdNarrowSymbol, cdCode

  NumberOptions* = object
    ## `-1` leaves a digit option at the style's default.
    style*: NumberStyle
    currency*: string            ## ISO 4217 code, required for `nsCurrency`
    currencyDisplay*: CurrencyDisplay
    minimumIntegerDigits*: int = 1
    minimumFractionDigits*: int = -1
    maximumFractionDigits*: int = -1
    useGrouping*: bool = true

  Affix = seq[tuple[special: bool, text: string]]
    ## Literal text, or a special pattern character (`¤ % ‰ - +`).

  ParsedPattern = object
    posPrefix, posSuffix, negPrefix, negSuffix: Affix
    hasNegative: bool
    minInt, minFrac, maxFrac: int
    primaryGroup, secondaryGroup: int   ## 0: no grouping

let currencyDigits = currencyDigitsTable.toTable

proc dataFor(loc: Locale): NumberData =
  let id = dataLocale(loc)
  for d in numberData:
    if d.locale == id: return d
  numberData[0]

proc parseAffix(s: string): Affix =
  var i = 0
  var lit = ""
  template flush =
    if lit.len > 0:
      result.add (false, lit)
      lit = ""
  while i < s.len:
    if s[i] == '\'':
      let j = s.find('\'', i + 1)
      if j == i + 1: lit.add '\''; i += 2
      elif j < 0: lit.add s[i + 1 .. ^1]; i = s.len
      else: lit.add s[i + 1 ..< j]; i = j + 1
    elif s.continuesWith("¤", i):
      flush; result.add (true, "¤"); i += "¤".len
    elif s.continuesWith("‰", i):
      flush; result.add (true, "‰"); i += "‰".len
    elif s[i] in {'%', '-', '+'}:
      flush; result.add (true, $s[i]); inc i
    else:
      lit.add s[i]; inc i
  flush

proc splitSub(sub: string): (string, string, string) =
  ## prefix, number part, suffix of one subpattern.
  var a = 0
  var inQuote = false
  while a < sub.len:
    if sub[a] == '\'': inQuote = not inQuote
    elif not inQuote and sub[a] in {'#', '0', ',', '.'} : break
    inc a
  var b = a
  while b < sub.len and sub[b] in {'#', '0', ',', '.', '1'..'9'}: inc b
  (sub[0 ..< a], sub[a ..< b], sub[b .. ^1])

proc parsePattern(pattern: string): ParsedPattern =
  var subs: seq[string]
  var cur = ""
  var inQuote = false
  for c in pattern:
    if c == '\'': inQuote = not inQuote
    if c == ';' and not inQuote:
      subs.add cur; cur = ""
    else: cur.add c
  subs.add cur
  let (pre, num, suf) = splitSub(subs[0])
  result.posPrefix = parseAffix(pre)
  result.posSuffix = parseAffix(suf)
  if subs.len > 1:
    let (npre, _, nsuf) = splitSub(subs[1])
    result.hasNegative = true
    result.negPrefix = parseAffix(npre)
    result.negSuffix = parseAffix(nsuf)
  let dot = num.find('.')
  let intPart = if dot < 0: num else: num[0 ..< dot]
  let fracPart = if dot < 0: "" else: num[dot + 1 .. ^1]
  result.minInt = intPart.count('0')
  result.minFrac = fracPart.count('0')
  result.maxFrac = fracPart.len
  let lastComma = intPart.rfind(',')
  if lastComma >= 0:
    result.primaryGroup = intPart.len - lastComma - 1
    let prevComma = intPart.rfind(',', last = lastComma - 1)
    result.secondaryGroup =
      if prevComma >= 0: lastComma - prevComma - 1 else: result.primaryGroup

proc digitBounds(o: NumberOptions, defMin, defMax: int): (int, int) =
  ## ECMA-402 SetNumberFormatDigitOptions for the fraction digits.
  var mn = o.minimumFractionDigits
  var mx = o.maximumFractionDigits
  if mn < 0 and mx < 0: return (defMin, defMax)
  if mn < 0: mn = min(defMin, mx)
  elif mx < 0: mx = max(defMax, mn)
  if mx < mn: mx = mn
  (mn, mx)

proc styleDefaults(o: NumberOptions, pat: ParsedPattern): (int, int) =
  case o.style
  of nsCurrency:
    let d = currencyDigits.getOrDefault(o.currency.toUpperAscii, currencyDefaultDigits)
    (d, d)
  else: (pat.minFrac, pat.maxFrac)

proc patternFor(d: NumberData, o: NumberOptions, alpha: bool): string =
  case o.style
  of nsDecimal: d.decimalPattern
  of nsPercent: d.percentPattern
  of nsCurrency: (if alpha: d.currencyPatternAlpha else: d.currencyPattern)

proc scalePercent(x: I18nDecimal): I18nDecimal =
  result = x
  if x.kind != dkFinite: return
  var f = x.fracDigits
  while f.len < 2: f.add '0'
  result.intDigits = x.intDigits & f[0 ..< 2]
  result.fracDigits = f[2 .. ^1]
  var k = 0
  while k < result.intDigits.len - 1 and result.intDigits[k] == '0': inc k
  result.intDigits = result.intDigits[k .. ^1]

proc applyDigits(x: I18nDecimal, minFrac, maxFrac: int): I18nDecimal =
  result = roundHalfExpand(x, maxFrac)
  if result.kind != dkFinite: return
  var f = result.fracDigits
  while f.len > minFrac and f[^1] == '0': f.setLen(f.len - 1)
  while f.len < minFrac: f.add '0'
  result.fracDigits = f

proc formattedValue*(loc: Locale, n: I18nDecimal,
                     o = NumberOptions()): I18nDecimal =
  ## The value the formatter shows, as a decimal: rounded, with its visible
  ## fraction digits, percent-scaled. A numeric selector selects on it, so
  ## `minimumFractionDigits: 1` makes 1 select as 1.0.
  let d = dataFor(loc)
  let pat = parsePattern(patternFor(d, o, false))
  let (defMin, defMax) = styleDefaults(o, pat)
  let (mn, mx) = digitBounds(o, defMin, defMax)
  let scaled = if o.style == nsPercent: scalePercent(n) else: n
  applyDigits(scaled, mn, mx)

proc formattedValue*(loc: Locale, n: SomeNumber | I18nDecimal,
                     o = NumberOptions()): I18nDecimal =
  formattedValue(loc, toDecimal(n), o)

proc groupDigits(intDigits: string, pat: ParsedPattern, minGrouping: int,
                 sep: string): string =
  if pat.primaryGroup <= 0 or intDigits.len < pat.primaryGroup + minGrouping:
    return intDigits
  var groups: seq[string]
  var rest = intDigits
  groups.add rest[rest.len - pat.primaryGroup .. ^1]
  rest = rest[0 ..< rest.len - pat.primaryGroup]
  let g2 = max(1, pat.secondaryGroup)
  while rest.len > g2:
    groups.add rest[rest.len - g2 .. ^1]
    rest = rest[0 ..< rest.len - g2]
  if rest.len > 0: groups.add rest
  for k in countdown(groups.high, 0):
    result.add groups[k]
    if k > 0: result.add sep

proc currencyText(d: NumberData, o: NumberOptions): string =
  let code = o.currency.toUpperAscii
  if o.currencyDisplay == cdCode: return code
  for c in d.currencies:
    if c.code == code:
      return (if o.currencyDisplay == cdNarrowSymbol: c.narrow else: c.symbol)
  code

proc isAlphaRune(s: string, last: bool): bool =
  if s.len == 0: return false
  let r = if last: s.runeAt(s.runeOffset(s.runeLen - 1)) else: s.runeAt(0)
  r.isAlpha

proc formatNumber*(loc: Locale, n: I18nDecimal, o = NumberOptions()): string =
  ## Formats `n` in `loc`. `Infinity` and `NaN` use the locale's symbols.
  let d = dataFor(loc)
  let sym = if o.style == nsCurrency: currencyText(d, o) else: ""
  # The currency pattern variant for an alphabetic symbol next to the number
  # (`USD 1.00`), when the locale has one.
  let probe = parsePattern(patternFor(d, o, false))
  let symbolBeforeNumber = probe.posPrefix.len > 0 and
    probe.posPrefix[^1].special and probe.posPrefix[^1].text == "¤"
  let alpha = o.style == nsCurrency and isAlphaRune(sym, last = symbolBeforeNumber)
  let pat = parsePattern(patternFor(d, o, alpha))
  let negative = n.negative and n.kind != dkNaN
  var body: string
  case n.kind
  of dkNaN: body = d.symbols.nan
  of dkInfinity: body = d.symbols.infinity
  of dkFinite:
    let v = formattedValue(loc, n, o)
    var intDigits = v.intDigits
    let minInt = max(o.minimumIntegerDigits, 1)
    while intDigits.len < minInt: intDigits = "0" & intDigits
    body = if o.useGrouping:
             groupDigits(intDigits, pat, d.minimumGroupingDigits, d.symbols.group)
           else: intDigits
    if v.fracDigits.len > 0:
      body.add d.symbols.decimal
      body.add v.fracDigits
  var prefix, suffix: Affix
  if negative and pat.hasNegative:
    prefix = pat.negPrefix; suffix = pat.negSuffix
  else:
    prefix = pat.posPrefix; suffix = pat.posSuffix
    if negative: prefix = @[(true, "-")] & prefix
  proc render(a: Affix): string =
    for (special, text) in a:
      if not special: result.add text
      else:
        case text
        of "¤": result.add sym
        of "%": result.add d.symbols.percentSign
        of "‰": result.add "‰"
        of "-": result.add d.symbols.minusSign
        of "+": result.add d.symbols.plusSign
        else: result.add text
  var pre = render(prefix)
  var suf = render(suffix)
  # currencySpacing: a symbol that ends (or starts) in a letter and touches
  # a digit gets the locale's insertBetween.
  if o.style == nsCurrency and n.kind == dkFinite:
    if prefix.len > 0 and prefix[^1].special and prefix[^1].text == "¤" and
       isAlphaRune(sym, last = true):
      pre.add d.currencyInsertBetween
    if suffix.len > 0 and suffix[0].special and suffix[0].text == "¤" and
       isAlphaRune(sym, last = false):
      suf = d.currencyInsertBetween & suf
  pre & body & suf

proc formatNumber*(loc: Locale, n: SomeNumber, o = NumberOptions()): string =
  formatNumber(loc, toDecimal(n), o)
