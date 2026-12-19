## A MessageFormat 2 scanner that reads what the message API needs from a
## source message at compile time: every variable it uses, with the function
## that annotates it, and the names it declares locally. It follows the
## MessageFormat 2 syntax (simple and complex messages, `.input`, `.local`,
## `.match`, variants, quoted patterns, literals, options, attributes and
## markup) and refuses text that does not follow it, with the offset. The
## full parser and formatter are a separate module; this one decides no
## formatting. It runs in the Nim VM.

import std/strutils

type
  Mf2ScanError* = object of ValueError
    offset*: int

  VarUse* = object
    name*: string
    function*: string   ## "" when the expression has no function
    offset*: int

  Mf2Scan* = object
    uses*: seq[VarUse]      ## every `$name` outside `.local` targets
    locals*: seq[string]    ## names bound by `.local`
    complex*: bool

  Scanner = object
    s: string
    p: int
    res: Mf2Scan

proc fail(sc: Scanner, msg: string) {.noreturn.} =
  var e = newException(Mf2ScanError, msg & " at offset " & $sc.p)
  e.offset = sc.p
  raise e

proc atEnd(sc: Scanner): bool = sc.p >= sc.s.len
proc peek(sc: Scanner, k = 0): char =
  if sc.p + k < sc.s.len: sc.s[sc.p + k] else: '\0'

const
  wsChars = {' ', '\t', '\r', '\n'}
  nameStart = {'a'..'z', 'A'..'Z', '_', '\x80'..'\xFF'}
  nameChars = nameStart + {'0'..'9', '-', '.'}

proc skipWs(sc: var Scanner): bool =
  ## Skips whitespace (and U+200E/U+200F/U+061C bidi marks); true if any.
  let start = sc.p
  while not sc.atEnd:
    if sc.peek in wsChars: inc sc.p
    elif sc.s.continuesWith("‎", sc.p) or sc.s.continuesWith("‏", sc.p): sc.p += 3
    elif sc.s.continuesWith("؜", sc.p): sc.p += 2
    else: break
  sc.p > start

proc expect(sc: var Scanner, lit: string) =
  if not sc.s.continuesWith(lit, sc.p): sc.fail("expected '" & lit & "'")
  sc.p += lit.len

proc name(sc: var Scanner): string =
  if sc.peek notin nameStart: sc.fail("expected a name")
  let start = sc.p
  while not sc.atEnd and sc.peek in nameChars: inc sc.p
  sc.s[start ..< sc.p]

proc identifier(sc: var Scanner): string =
  ## `[namespace ":"] name`
  result = sc.name
  if sc.peek == ':' and sc.peek(1) in nameStart:
    inc sc.p
    result.add ":" & sc.name

proc variable(sc: var Scanner): string =
  sc.expect("$")
  sc.name

proc literal(sc: var Scanner) =
  if sc.peek == '|':
    inc sc.p
    while true:
      if sc.atEnd: sc.fail("unterminated quoted literal")
      let c = sc.peek
      if c == '\\':
        if sc.peek(1) notin {'\\', '|', '{', '}'}: sc.fail("invalid escape")
        sc.p += 2
      elif c == '|': inc sc.p; break
      else: inc sc.p
  elif sc.peek in nameChars:
    while not sc.atEnd and sc.peek in nameChars + {'+'}: inc sc.p
  else: sc.fail("expected a literal")

proc literalOrVariable(sc: var Scanner, uses: var seq[VarUse]) =
  if sc.peek == '$':
    let at = sc.p
    uses.add VarUse(name: sc.variable, offset: at)
  else: sc.literal

proc attributes(sc: var Scanner) =
  while true:
    let save = sc.p
    discard sc.skipWs
    if sc.peek != '@': sc.p = save; return
    inc sc.p
    discard sc.identifier
    let save2 = sc.p
    discard sc.skipWs
    if sc.peek == '=':
      inc sc.p
      discard sc.skipWs
      sc.literal
    else: sc.p = save2

proc options(sc: var Scanner) =
  while true:
    let save = sc.p
    discard sc.skipWs
    if sc.peek notin nameStart: sc.p = save; return
    discard sc.identifier
    discard sc.skipWs
    sc.expect("=")
    discard sc.skipWs
    sc.literalOrVariable(sc.res.uses)

proc expression(sc: var Scanner, target: var string) =
  ## `{ operand? (:function options)? attributes }` or markup. A variable
  ## operand is recorded with its function; `target` receives its name.
  sc.expect("{")
  discard sc.skipWs
  if sc.peek in {'#', '/'}:
    inc sc.p
    discard sc.identifier
    sc.options
    sc.attributes
    discard sc.skipWs
    if sc.peek == '/': inc sc.p
    sc.expect("}")
    return
  var operandIdx = -1
  if sc.peek == '$':
    let at = sc.p
    target = sc.variable
    sc.res.uses.add VarUse(name: target, offset: at)
    operandIdx = sc.res.uses.high
  elif sc.peek != ':':
    sc.literal
  let save = sc.p
  discard sc.skipWs
  if sc.peek == ':':
    inc sc.p
    let fn = sc.identifier
    if operandIdx >= 0: sc.res.uses[operandIdx].function = fn
    sc.options
  else:
    sc.p = save
  sc.attributes
  discard sc.skipWs
  sc.expect("}")

proc pattern(sc: var Scanner, quoted: bool) =
  while not sc.atEnd:
    let c = sc.peek
    if quoted and sc.s.continuesWith("}}", sc.p): return
    case c
    of '\\':
      if sc.peek(1) notin {'\\', '{', '}', '|'}: sc.fail("invalid escape")
      sc.p += 2
    of '{':
      var ignored = ""
      sc.expression(ignored)
    of '}': sc.fail("unescaped '}' in a pattern")
    else: inc sc.p

proc quotedPattern(sc: var Scanner) =
  sc.expect("{{")
  sc.pattern(quoted = true)
  sc.expect("}}")

proc complexMessage(sc: var Scanner) =
  sc.res.complex = true
  while true:
    discard sc.skipWs
    if sc.s.continuesWith(".input", sc.p):
      sc.p += ".input".len
      discard sc.skipWs
      var t = ""
      sc.expression(t)
      if t.len == 0: sc.fail(".input takes a variable expression")
    elif sc.s.continuesWith(".local", sc.p):
      sc.p += ".local".len
      if not sc.skipWs: sc.fail("expected whitespace after .local")
      sc.res.locals.add sc.variable
      discard sc.skipWs
      sc.expect("=")
      discard sc.skipWs
      var t = ""
      sc.expression(t)
    else: break
  discard sc.skipWs
  if sc.s.continuesWith("{{", sc.p):
    sc.quotedPattern
  elif sc.s.continuesWith(".match", sc.p):
    sc.p += ".match".len
    var selectors = 0
    while true:
      let save = sc.p
      if not sc.skipWs or sc.peek != '$': sc.p = save; break
      let at = sc.p
      sc.res.uses.add VarUse(name: sc.variable, offset: at)
      inc selectors
    if selectors == 0: sc.fail(".match needs a selector")
    var variants = 0
    while true:
      discard sc.skipWs
      if sc.atEnd: break
      for k in 0 ..< selectors:
        if k > 0 and not sc.skipWs: sc.fail("expected whitespace between keys")
        if sc.peek == '*': inc sc.p
        else: sc.literal
      discard sc.skipWs
      sc.quotedPattern
      inc variants
    if variants == 0: sc.fail(".match needs a variant")
  else: sc.fail("expected a quoted pattern or .match")
  discard sc.skipWs
  if not sc.atEnd: sc.fail("unexpected text after the message body")

proc scanMf2*(source: string): Mf2Scan =
  ## Scans `source`; raises `Mf2ScanError` if it is not MessageFormat 2.
  var sc = Scanner(s: source)
  let save = sc.p
  discard sc.skipWs
  if sc.peek == '.' or sc.s.continuesWith("{{", sc.p):
    sc.complexMessage
  else:
    sc.p = save
    sc.pattern(quoted = false)
  sc.res

type ArgKind* = enum
  akText = "I18nArg", akNumber = "I18nNumber", akDateTime = "DateTime"

proc kindOf*(function: string): ArgKind =
  case function
  of "number", "integer", "percent", "currency": akNumber
  of "date", "time", "datetime": akDateTime
  else: akText

proc parameters*(scan: Mf2Scan): seq[(string, ArgKind)] =
  ## The message's arguments: every used variable that is not a local, with
  ## its kind from the strongest annotation it has anywhere in the message
  ## (a variable annotated `:number` once is a number). Ordered by first use.
  for u in scan.uses:
    if u.name in scan.locals: continue
    var found = -1
    for i, (n, _) in result:
      if n == u.name: found = i
    let k = kindOf(u.function)
    if found < 0: result.add (u.name, k)
    elif k != akText: result[found][1] = k
