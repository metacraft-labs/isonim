## The CSS tokenizer (CSS Syntax 3 §4, https://drafts.csswg.org/css-syntax-3/).
##
## `cssTokens` cuts a text into tokens. Every token keeps its place in the
## text, and comments are tokens too, so the texts of the tokens joined
## together are the input: a caller can judge a value and still write it as
## it was typed. CSS gives a comment no meaning; `significant` leaves them out.
##
## The tokenizer never fails. What CSS calls a parse error shows as a
## `ctkBadString`, a `ctkBadUrl` or a token whose `closed` is false.
##
## The input is UTF-8. A byte that is not part of valid UTF-8 reads as
## U+FFFD, as decoding the text would have made it.
##
## Nothing here knows a property, a renderer or an editor.

type
  CssTokenKind* = enum
    ctkIdent, ctkFunction, ctkAtKeyword, ctkHash, ctkString, ctkBadString,
    ctkUrl, ctkBadUrl, ctkDelim, ctkNumber, ctkPercentage, ctkDimension,
    ctkWhitespace, ctkComment, ctkCdo, ctkCdc, ctkColon, ctkSemicolon,
    ctkComma, ctkOpenSquare, ctkCloseSquare, ctkOpenParen, ctkCloseParen,
    ctkOpenBrace, ctkCloseBrace

  CssToken* = object
    kind*: CssTokenKind
    first*: int
      ## Where the token starts in the text, in bytes.
    after*: int
      ## Where the text goes on after it.
    value*: string
      ## With the escapes resolved: the name of an identifier, a function,
      ## an at-keyword or a hash, the content of a string or a URL, the
      ## character of a delimiter. Empty for the other kinds.
    number*: string
      ## The number of a number, a percentage or a dimension, as written.
    unit*: string
      ## The unit of a dimension, with the escapes resolved.
    integer*: bool
      ## The number has neither a fraction nor an exponent (the type flag of
      ## §4.3.13). `1.0` and `1e2` are not integers to CSS.
    idHash*: bool
      ## What follows the `#` of a hash is an identifier (its type flag "id").
    closed*: bool
      ## False for a string, a URL or a comment that the text ends inside.

const
  cssNewlines = {'\n', '\r', '\f'}
    ## §3.3 turns the last two into the first before tokenizing.
  cssWhitespace* = {' ', '\t'} + cssNewlines
  digits = {'0'..'9'}
  hexDigits = {'0'..'9', 'a'..'f', 'A'..'F'}
  letters = {'a'..'z', 'A'..'Z'}
  nonPrintable = {'\x00'..'\x08', '\x0b', '\x0e'..'\x1f', '\x7f'}
  replacement = 0xFFFD

func toUtf8(cp: int): string =
  if cp < 0x80:
    $chr(cp)
  elif cp < 0x800:
    chr(0xC0 or (cp shr 6)) & chr(0x80 or (cp and 0x3F))
  elif cp < 0x10000:
    chr(0xE0 or (cp shr 12)) & chr(0x80 or ((cp shr 6) and 0x3F)) &
      chr(0x80 or (cp and 0x3F))
  else:
    chr(0xF0 or (cp shr 18)) & chr(0x80 or ((cp shr 12) and 0x3F)) &
      chr(0x80 or ((cp shr 6) and 0x3F)) & chr(0x80 or (cp and 0x3F))

func codePoint(text: string; at: int): tuple[cp, size: int] =
  ## The code point at ``at`` and its length in bytes; (-1, 0) at the end. A
  ## NUL reads as U+FFFD (§3.3).
  if at >= text.len: return (-1, 0)
  let lead = ord(text[at])
  if lead == 0: return (replacement, 1)
  if lead < 0x80: return (lead, 1)
  let size =
    if lead in 0xC2 .. 0xDF: 2
    elif lead in 0xE0 .. 0xEF: 3
    elif lead in 0xF0 .. 0xF4: 4
    else: 0
  if size == 0 or at + size > text.len: return (replacement, 1)
  var cp = lead and (0x7F shr size)
  for k in 1 ..< size:
    let next = ord(text[at + k])
    if (next and 0xC0) != 0x80: return (replacement, 1)
    cp = (cp shl 6) or (next and 0x3F)
  # Overlong forms, surrogates and values past the last code point.
  if (size == 3 and cp < 0x800) or (size == 4 and cp < 0x10000) or
      cp in 0xD800 .. 0xDFFF or cp > 0x10FFFF:
    return (replacement, 1)
  (cp, size)

func isIdentStart(cp: int): bool =
  ## An ident-start code point (§4.2): a letter, `_`, or one of the listed
  ## code points above ASCII.
  if cp < 0: false
  elif cp < 0x80: chr(cp) in letters or cp == ord('_')
  else:
    cp == 0xB7 or cp in 0xC0 .. 0xD6 or cp in 0xD8 .. 0xF6 or
      cp in 0xF8 .. 0x37D or cp in 0x37F .. 0x1FFF or
      cp in [0x200C, 0x200D, 0x203F, 0x2040] or cp in 0x2070 .. 0x218F or
      cp in 0x2C00 .. 0x2FEF or cp in 0x3001 .. 0xD7FF or
      cp in 0xF900 .. 0xFDCF or cp in 0xFDF0 .. 0xFFFD or cp >= 0x10000

func isIdent(cp: int): bool =
  isIdentStart(cp) or (cp in 0 ..< 0x80 and chr(cp) in digits + {'-'})

func charAt(text: string; at: int): char =
  ## The byte at ``at``, or a space past the end: no rule below asks for a
  ## space where the end of the text would answer differently.
  if at < text.len: text[at] else: ' '

func validEscape(text: string; at: int): bool =
  ## §4.3.8. At the end of the text a `\` is a valid escape, of U+FFFD.
  at < text.len and text[at] == '\\' and
    (at + 1 >= text.len or text[at + 1] notin cssNewlines)

func startsIdent(text: string; at: int): bool =
  ## §4.3.9.
  let (cp, _) = codePoint(text, at)
  if cp == ord('-'):
    isIdentStart(codePoint(text, at + 1).cp) or charAt(text, at + 1) == '-' or
      validEscape(text, at + 1)
  else:
    isIdentStart(cp) or validEscape(text, at)

func startsNumber(text: string; at: int): bool =
  ## §4.3.10.
  var i = at
  if charAt(text, i) in {'+', '-'}: inc i
  charAt(text, i) in digits or
    (charAt(text, i) == '.' and charAt(text, i + 1) in digits)

func skipWhitespace(text: string; at: var int) =
  while at < text.len and text[at] in cssWhitespace: inc at

func consumeEscape(text: string; at: var int; into: var string) =
  ## §4.3.7, with ``at`` on the `\`.
  inc at
  if at >= text.len:
    into.add toUtf8(replacement)
    return
  if text[at] notin hexDigits:
    let (cp, size) = codePoint(text, at)
    into.add toUtf8(cp)
    at += size
    return
  var cp = 0
  var count = 0
  while at < text.len and count < 6 and text[at] in hexDigits:
    let ch = text[at]
    cp = cp * 16 + (
      case ch
      of '0'..'9': ord(ch) - ord('0')
      of 'a'..'f': ord(ch) - ord('a') + 10
      else: ord(ch) - ord('A') + 10)
    inc at
    inc count
  if at < text.len and text[at] in cssWhitespace:
    # `\r\n` is one newline (§3.3).
    if text[at] == '\r' and charAt(text, at + 1) == '\n': inc at
    inc at
  if cp == 0 or cp in 0xD800 .. 0xDFFF or cp > 0x10FFFF: cp = replacement
  into.add toUtf8(cp)

func consumeIdent(text: string; at: var int): string =
  ## §4.3.12.
  while at < text.len:
    let (cp, size) = codePoint(text, at)
    if isIdent(cp):
      result.add toUtf8(cp)
      at += size
    elif validEscape(text, at):
      consumeEscape(text, at, result)
    else:
      break

func consumeNumber(text: string; at: var int; token: var CssToken) =
  ## §4.3.13.
  let start = at
  token.integer = true
  if text[at] in {'+', '-'}: inc at
  while charAt(text, at) in digits: inc at
  if charAt(text, at) == '.' and charAt(text, at + 1) in digits:
    token.integer = false
    inc at
    while charAt(text, at) in digits: inc at
  if charAt(text, at) in {'e', 'E'}:
    var i = at + 1
    if charAt(text, i) in {'+', '-'}: inc i
    if charAt(text, i) in digits:
      token.integer = false
      at = i
      while charAt(text, at) in digits: inc at
  token.number = text[start ..< at]

func consumeNumeric(text: string; at: var int; token: var CssToken) =
  ## §4.3.3.
  consumeNumber(text, at, token)
  if startsIdent(text, at):
    token.kind = ctkDimension
    token.unit = consumeIdent(text, at)
  elif charAt(text, at) == '%':
    token.kind = ctkPercentage
    inc at
  else:
    token.kind = ctkNumber

func consumeString(text: string; at: var int; token: var CssToken) =
  ## §4.3.5, with ``at`` on the opening quote.
  let quote = text[at]
  inc at
  token.kind = ctkString
  while at < text.len:
    let ch = text[at]
    if ch == quote:
      inc at
      return
    elif ch in cssNewlines:
      token.kind = ctkBadString
      return
    elif ch == '\\':
      if at + 1 >= text.len:
        inc at
      elif text[at + 1] in cssNewlines:
        # An escaped newline is no part of the string.
        at += (if text[at + 1] == '\r' and charAt(text, at + 2) == '\n': 3
               else: 2)
      else:
        consumeEscape(text, at, token.value)
    else:
      let (cp, size) = codePoint(text, at)
      token.value.add toUtf8(cp)
      at += size
  token.closed = false

func consumeBadUrl(text: string; at: var int; token: var CssToken) =
  ## §4.3.15.
  token.kind = ctkBadUrl
  token.value = ""
  var ignored = ""
  while at < text.len:
    if text[at] == ')':
      inc at
      return
    if validEscape(text, at): consumeEscape(text, at, ignored)
    else: inc at
  token.closed = false

func consumeUrl(text: string; at: var int; token: var CssToken) =
  ## §4.3.6, with ``at`` past the `(`.
  token.kind = ctkUrl
  token.value = ""
  skipWhitespace(text, at)
  while at < text.len:
    let ch = text[at]
    if ch == ')':
      inc at
      return
    elif ch in cssWhitespace:
      skipWhitespace(text, at)
      if at < text.len and text[at] != ')':
        consumeBadUrl(text, at, token)
        return
    elif ch in {'"', '\'', '('} or (ch in nonPrintable and ch != '\0'):
      consumeBadUrl(text, at, token)
      return
    elif ch == '\\':
      if not validEscape(text, at):
        consumeBadUrl(text, at, token)
        return
      consumeEscape(text, at, token.value)
    else:
      let (cp, size) = codePoint(text, at)
      token.value.add toUtf8(cp)
      at += size
  token.closed = false

func asciiLower*(text: string): string =
  ## ``text`` with A-Z in lower case, and nothing else changed: CSS compares
  ## keywords, function names and units this way.
  result = text
  for ch in result.mitems:
    if ch in {'A'..'Z'}: ch = chr(ord(ch) + 32)

func consumeIdentLike(text: string; at: var int; token: var CssToken) =
  ## §4.3.4.
  token.value = consumeIdent(text, at)
  if charAt(text, at) != '(':
    token.kind = ctkIdent
    return
  inc at
  token.kind = ctkFunction
  if asciiLower(token.value) == "url":
    var i = at
    skipWhitespace(text, i)
    if charAt(text, i) notin {'"', '\''}: consumeUrl(text, at, token)

func consumeToken(text: string; at: var int): CssToken =
  ## §4.3.1, with a comment as a token of its own.
  result = CssToken(kind: ctkDelim, first: at, closed: true)
  let ch = text[at]
  template single(tokenKind: CssTokenKind) =
    result.kind = tokenKind
    inc at
  template delimiter() =
    let (cp, size) = codePoint(text, at)
    result.value = toUtf8(cp)
    at += size
  case ch
  of cssWhitespace:
    result.kind = ctkWhitespace
    skipWhitespace(text, at)
  of '/':
    if charAt(text, at + 1) == '*':
      result.kind = ctkComment
      result.closed = false
      at += 2
      while at < text.len:
        if text[at] == '*' and charAt(text, at + 1) == '/':
          at += 2
          result.closed = true
          break
        inc at
    else: delimiter()
  of '"', '\'': consumeString(text, at, result)
  of '#':
    if isIdent(codePoint(text, at + 1).cp) or validEscape(text, at + 1):
      result.kind = ctkHash
      result.idHash = startsIdent(text, at + 1)
      inc at
      result.value = consumeIdent(text, at)
    else: delimiter()
  of '(': single(ctkOpenParen)
  of ')': single(ctkCloseParen)
  of '[': single(ctkOpenSquare)
  of ']': single(ctkCloseSquare)
  of '{': single(ctkOpenBrace)
  of '}': single(ctkCloseBrace)
  of ',': single(ctkComma)
  of ':': single(ctkColon)
  of ';': single(ctkSemicolon)
  of '+', '.', '0'..'9':
    if startsNumber(text, at): consumeNumeric(text, at, result)
    else: delimiter()
  of '-':
    if startsNumber(text, at): consumeNumeric(text, at, result)
    elif charAt(text, at + 1) == '-' and charAt(text, at + 2) == '>':
      result.kind = ctkCdc
      at += 3
    elif startsIdent(text, at): consumeIdentLike(text, at, result)
    else: delimiter()
  of '<':
    if charAt(text, at + 1) == '!' and charAt(text, at + 2) == '-' and
        charAt(text, at + 3) == '-':
      result.kind = ctkCdo
      at += 4
    else: delimiter()
  of '@':
    if startsIdent(text, at + 1):
      result.kind = ctkAtKeyword
      inc at
      result.value = consumeIdent(text, at)
    else: delimiter()
  else:
    if startsIdent(text, at): consumeIdentLike(text, at, result)
    else: delimiter()
  result.after = at

func cssTokens*(text: string): seq[CssToken] =
  ## The tokens of ``text``, comments included.
  var at = 0
  while at < text.len:
    result.add consumeToken(text, at)

func source*(token: CssToken; text: string): string =
  ## ``token`` as it is written in ``text``.
  text[token.first ..< token.after]

func significant*(tokens: openArray[CssToken]): seq[CssToken] =
  ## ``tokens`` without the comments. The whitespace stays: a selector, a
  ## sum in `calc()` and a list each read it.
  for token in tokens:
    if token.kind != ctkComment: result.add token

func isDelim*(token: CssToken; ch: char): bool =
  token.kind == ctkDelim and token.value.len == 1 and token.value[0] == ch
