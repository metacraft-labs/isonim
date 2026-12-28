## Reading a CSS value as the editor's rows hold it: its number and unit, the
## keyword it spells, its comments and its `var()` references. Whether a value
## is valid for its property is decided by `isonim/css/values/validation`.
##
## Kept apart from `viewmodels`, which must hold no text that looks like a
## presentation token.

import std/[math, sequtils, strutils]
from std/unicode import Rune, toUTF8
import isonim/css/values/math as css_math
import isonim/editor/css_compound_values

proc tryParseFloatValue*(raw: string; value: var float): bool =
  try:
    value = raw.parseFloat()
    classify(value) notin {fcNan, fcInf, fcNegInf}
  except ValueError:
    false

func cssFunctionName*(raw: string): string =
  let text = raw.strip().toLowerAscii()
  let paren = text.find('(')
  if paren <= 0:
    return text
  text[0 ..< paren]

func structuralChars*(text: string): seq[bool] =
  ## For each byte of ``text``, whether it is markup a splitter may act on:
  ## outside a quoted string and not escaped by a backslash (CSS Syntax 3
  ## §4.3.4-4.3.5, §4.3.7). A paren or comma inside `'a)b'` or after `\`
  ## is part of a name or string, not structure.
  result = newSeq[bool](text.len)
  var quote = '\0'
  var i = 0
  while i < text.len:
    let ch = text[i]
    if ch == '\\':
      i += 2
      continue
    if quote != '\0':
      if ch == quote: quote = '\0'
    elif ch in {'"', '\''}:
      quote = ch
    else:
      result[i] = true
    inc i

func splitCssTokens(text: string): seq[string] =
  ## ``text`` split on whitespace and on top-level commas and slashes, keeping
  ## a function call (`repeat(2, 1fr)`) or a bracketed name list (`[a b]`)
  ## whole. Commas and slashes are tokens of their own.
  let structural = structuralChars(text)
  var depth = 0
  var current = ""
  for i, ch in text:
    let markup = structural[i]
    if markup and ch in {'(', '['}: inc depth
    elif markup and ch in {')', ']'}: dec depth
    if markup and depth == 0 and ch in Whitespace:
      if current.len > 0: result.add current
      current = ""
    elif markup and depth == 0 and ch in {',', '/'}:
      if current.len > 0: result.add current
      result.add $ch
      current = ""
    else:
      current.add ch
  if current.len > 0: result.add current

# `cssLengthUnits` (every CSS length unit) lives in `css_compound_values`,
# which reads a shadow's lengths by it, and is exported from here as well.
export css_compound_values.cssLengthUnits

func cssIdentifier*(text: string): bool =
  ## Whether the whole of ``text`` is one CSS identifier (CSS Syntax 3
  ## §4.3.10): it starts with a letter, `_`, a non-ASCII byte, or `-`
  ## followed by one of those or a second `-`. A word such as `contents`,
  ## `stretch` or `list-item` is an identifier, never a dimension, even when
  ## it ends in letters that spell a unit.
  if text.len == 0: return false
  const nameStart = {'a'..'z', 'A'..'Z', '_', '\x80'..'\xff'}
  const nameChar = nameStart + {'0'..'9', '-'}
  var i = 0
  if text[0] == '-':
    if text.len == 1: return false
    if text[1] != '-' and text[1] notin nameStart: return false
    i = 2
  elif text[0] notin nameStart:
    return false
  while i < text.len:
    if text[i] notin nameChar: return false
    inc i
  true

func splitCssDimension*(text: string): tuple[number, unit: string] =
  ## ``text`` split into a leading CSS number (sign, digits, fraction,
  ## exponent) and the rest. ``number`` is empty when no number leads.
  var i = 0
  if i < text.len and text[i] in {'+', '-'}: inc i
  var digits = false
  while i < text.len and text[i].isDigit:
    inc i
    digits = true
  if i + 1 < text.len and text[i] == '.' and text[i + 1].isDigit:
    inc i
    while i < text.len and text[i].isDigit:
      inc i
    digits = true
  if not digits: return ("", text)
  if i + 1 < text.len and text[i] in {'e', 'E'}:
    var j = i + 1
    if j < text.len and text[j] in {'+', '-'}: inc j
    if j < text.len and text[j].isDigit:
      while j < text.len and text[j].isDigit: inc j
      i = j
  (text[0 ..< i], text[i .. ^1])

func startsWithMathFunction*(raw: string): bool =
  ## Whether ``raw`` starts with a call of a math function, well formed or
  ## not.
  let name = cssFunctionName(raw)
  name.len < raw.strip().len and isCssMathFunction(name)

func isLoneMathFunction*(raw: string): bool =
  ## Whether ``raw`` is one call of a math function, its arguments good or
  ## not, and no list that starts with one (`max(1px, 2px) minmax(0, 1fr)`).
  startsWithMathFunction(raw) and raw.strip().endsWith(")") and
    splitCssTokens(raw.strip()).len == 1

func stripCssComments*(raw: string): tuple[ok: bool, text: string] =
  ## ``raw`` with each `/* ... */` outside a string or an unquoted `url()`
  ## removed (CSS Syntax 3 §4.3.2: a comment is not part of the value). A
  ## comment ends the token before it and separates it from the next, so it
  ## becomes a space. Inside a math function (`calc()`, `min()`, `round()`
  ## and so on, and parentheses nested in them) a comment touching a `+` or
  ## `-` with no real whitespace on its other side is neither the whitespace
  ## an operator needs (CSS Values 4 §10.1) nor part of a signed number
  ## (`-/**/1px` is a `-` and then `1px`), so it becomes a character no math
  ## operand can hold, and the expression is refused. ``ok`` is false when a
  ## comment is left open.
  const nameChars = {'a'..'z', 'A'..'Z', '0'..'9', '-', '_'}
  result.ok = true
  var quote = '\0'
  var mathStack: seq[bool]  ## for each open parenthesis: inside math?
  var i = 0
  while i < raw.len:
    let ch = raw[i]
    if quote != '\0':
      result.text.add ch
      if ch == '\\' and i + 1 < raw.len:
        result.text.add raw[i + 1]
        inc i
      elif ch == quote:
        quote = '\0'
    elif ch == '\\' and i + 1 < raw.len:
      result.text.add ch
      result.text.add raw[i + 1]
      inc i
    elif ch in {'"', '\''}:
      quote = ch
      result.text.add ch
    elif ch == '(':
      var start = result.text.len
      while start > 0 and result.text[start - 1] in nameChars: dec start
      let name = result.text[start .. ^1].toLowerAscii()
      if name == "url":
        # An unquoted url token holds `/*` literally (CSS Syntax 3
        # §4.3.6): copy it to its `)`. A quoted one is a string.
        var j = i + 1
        while j < raw.len and raw[j] in Whitespace: inc j
        if j >= raw.len or raw[j] notin {'"', '\''}:
          while i < raw.len and raw[i] != ')':
            if raw[i] == '\\' and i + 1 < raw.len:
              result.text.add raw[i]
              inc i
            result.text.add raw[i]
            inc i
          if i < raw.len: result.text.add ')'
          inc i
          continue
      let enclosingMath = mathStack.len > 0 and mathStack[^1]
      mathStack.add(isCssMathFunction(name) or
        (name.len == 0 and enclosingMath))
      result.text.add ch
    elif ch == ')':
      if mathStack.len > 0: discard mathStack.pop()
      result.text.add ch
    elif ch == '/' and i + 1 < raw.len and raw[i + 1] == '*':
      let close = raw.find("*/", i + 2)
      if close < 0:
        result.ok = false
        return
      let before = if result.text.len > 0: result.text[^1] else: ' '
      let after = if close + 2 < raw.len: raw[close + 2] else: ' '
      let inMath = mathStack.len > 0 and mathStack[^1]
      # A sign right after the comment that is followed by whitespace is an
      # operator, and needs real whitespace before it; one followed by a
      # digit starts a signed number, which may follow `*`, `/`, `(` or `,`.
      let afterSign = if close + 3 < raw.len: raw[close + 3] else: ' '
      let signTouch = inMath and (
        (before in {'+', '-'} and after notin Whitespace) or
        (after in {'+', '-'} and before notin Whitespace and
          afterSign in Whitespace))
      result.text.add(if signTouch: '\x01' else: ' ')
      i = close + 1
    else:
      result.text.add ch
    inc i

const cssWhitespaceChars = {' ', '\t', '\n', '\r', '\f'}
  ## CSS whitespace (CSS Syntax 3 §4.2).

func cssEscapeEnd(text: string; at: int): int =
  ## The index just past the escape that starts with the `\` at ``at``
  ## (CSS Syntax 3 §4.3.7): one to six hex digits and one optional
  ## whitespace after them, or any other code point (one UTF-8 sequence);
  ## ``at`` when the escape is not valid (CSS Syntax 3 §4.3.8: a `\`
  ## before a newline or at the end).
  var i = at + 1
  if i >= text.len or text[i] in {'\n', '\r', '\f'}: return at
  if text[i] in HexDigits:
    let start = i
    while i < text.len and i - start < 6 and text[i] in HexDigits: inc i
    if i < text.len and text[i] in cssWhitespaceChars:
      # `\r\n` is one whitespace (CSS Syntax 3 §3.3).
      if text[i] == '\r' and i + 1 < text.len and text[i + 1] == '\n': inc i
      inc i
    return i
  inc i
  while i < text.len and (ord(text[i]) and 0xC0) == 0x80: inc i
  i

func cssIdentifierName(word: string): tuple[ok: bool, name: string] =
  ## Whether ``word`` is exactly one CSS identifier (CSS Syntax 3 §4.3.9 "would
  ## start an ident sequence", §4.3.11 "consume an ident sequence"), and the
  ## name it spells with its escapes resolved (§4.3.7): ident code points
  ## are letters, digits, `-`, `_` and every non-ASCII code point, and any
  ## code point may be escaped, so `ä`, `名前`, `\31 a` (`1a`) and
  ## `c\ d` (`c d`) are identifiers. An escape of zero, a surrogate or a
  ## value past U+10FFFF names U+FFFD.
  const nameStart = {'a'..'z', 'A'..'Z', '_', '\x80'..'\xFF'}
  const nameChars = nameStart + {'0'..'9', '-'}
  if word.len == 0: return
  # Would start an identifier (§4.3.9).
  var i = 0
  let startOk =
    if word[0] == '-':
      word.len > 1 and (word[1] in nameStart + {'-'} or
        (word[1] == '\\' and cssEscapeEnd(word, 1) > 1))
    elif word[0] == '\\': cssEscapeEnd(word, 0) > 0
    else: word[0] in nameStart
  if not startOk: return
  var name = ""
  while i < word.len:
    let c = word[i]
    if c == '\\':
      let e = cssEscapeEnd(word, i)
      if e == i: return
      let body = word[i + 1 ..< e].strip(leading = false,
        chars = cssWhitespaceChars)
      if body.len > 0 and body.allIt(it in HexDigits) and body.len <= 6:
        var code = 0
        for h in body: code = code * 16 + parseHexInt($h)
        if code == 0 or code in 0xD800..0xDFFF or code > 0x10FFFF:
          code = 0xFFFD
        name.add Rune(code).toUTF8
      else:
        name.add word[i + 1 ..< e]
      i = e
    elif c in nameChars:
      name.add c
      inc i
    else:
      return
  (true, name)

func keywordText*(word: string): string =
  ## ``word`` as a keyword is matched: an identifier by the name it spells,
  ## escapes resolved, in ASCII lower case (CSS Syntax 3 §4.3.11; CSS Values
  ## 4 §4.1: keywords are ASCII case-insensitive), so `SPAN` and `sp\61n` are
  ## `span`; any other word in lower case.
  let (ok, name) = cssIdentifierName(word)
  if ok: name.toLowerAscii() else: word.toLowerAscii()

func cssNameCodePoint(ch: char): bool =
  ## A code point an identifier may continue with (CSS Syntax 3 §4.2).
  ch in {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '\x80'..'\xff'}

func hasVarReference*(text: string): bool =
  ## Whether ``text`` holds a `var()` call outside a string.
  let lower = text.toLowerAscii()
  let structural = structuralChars(text)
  var at = lower.find("var(")
  while at >= 0:
    if structural[at] and (at == 0 or not cssNameCodePoint(text[at - 1])):
      return true
    at = lower.find("var(", at + 1)
  false
