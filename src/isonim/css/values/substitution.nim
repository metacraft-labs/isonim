## The substitution functions of CSS (CSS Values 5 §7 and §8, CSS Variables 1,
## CSS Environment Variables 1).
##
## `var()` and the others stand for text that is known only later, so a value
## that holds one is valid whatever surrounds it. What can be judged at once
## is the reference itself: its arguments, and that its fallback is a
## declaration value. Whether the fallback fits the property is not judged,
## and neither is an argument that holds such a function itself.
##
## CSS would wait with every argument until the value is used (CSS Values 5,
## arbitrary substitution). One that can never be right, as in `var(1px)`, is
## refused here at once, as browsers do.

import isonim/css/values/math
import isonim/css/values/tokenizer
import isonim/css/values/types

type
  CssReferences* = enum
    crNone         ## The value holds no substitution function.
    crGood         ## All it holds are well formed.
    crMalformed    ## One is not.
    crUnsupported  ## One is known to CSS and not to this module.

const
  substitutionFunctions* = ["var", "env", "attr", "if", "inherit"]
  otherSubstitutions = ["first-valid", "random-item"]
  syntaxTypes = ["angle", "color", "custom-ident", "image", "integer", "length",
    "length-percentage", "number", "percentage", "resolution", "string", "time",
    "url", "transform-function", "transform-list"]
    ## CSS Values 5, `<syntax-type-name>`.

func isCssValueText*(tokens: openArray[CssToken]): bool =
  ## Whether the tokens are a declaration value (CSS Syntax 3 §8.2), or none:
  ## no bad or open token, all brackets paired, and no `;` or `!` outside of
  ## them.
  var at = 0
  while at < tokens.len:
    var after = at + 1
    case tokens[at].kind
    of ctkSemicolon, ctkCloseParen, ctkCloseSquare, ctkCloseBrace: return false
    of ctkDelim:
      if tokens[at].isDelim('!'): return false
    of ctkFunction, ctkOpenParen, ctkOpenSquare, ctkOpenBrace:
      after = afterBlock(tokens, at)
      if after < 0: return false
    else: discard
    for k in at ..< after:
      if tokens[k].kind in {ctkBadString, ctkBadUrl} or
          (tokens[k].kind in {ctkString, ctkUrl, ctkComment} and not tokens[k].closed):
        return false
    at = after
  true

func topLevel(tokens: openArray[CssToken]; kind: CssTokenKind; first = 0): int =
  ## The first token of this kind outside of a block, or the length.
  result = first
  while result < tokens.len and tokens[result].kind != kind:
    result =
      if tokens[result].kind in {ctkFunction, ctkOpenParen, ctkOpenSquare, ctkOpenBrace}:
        afterBlock(tokens, result)
      else: result + 1

func isAttrName(tokens: openArray[CssToken]; at: var int): bool =
  ## `[ <ident>? '|' ]? <ident>`, its parts touching.
  let first = at
  if at < tokens.len and tokens[at].kind == ctkIdent: inc at
  if at < tokens.len and tokens[at].isDelim('|'):
    inc at
    if at >= tokens.len or tokens[at].kind != ctkIdent: return false
    inc at
  for k in first + 1 ..< at:
    if tokens[k].first != tokens[k - 1].after: return false
  at > first

func isSyntax(tokens: openArray[CssToken]): bool =
  ## `<syntax>`: `*`, a string, or `<name>` types and words, each perhaps with
  ## a `+` or `#`, joined by `|`.
  if tokens.len == 1 and (tokens[0].isDelim('*') or tokens[0].kind == ctkString):
    return true
  var at = 0
  while at < tokens.len:
    var repeats = true
    if tokens[at].isDelim('<'):
      if at + 2 >= tokens.len or tokens[at + 1].kind != ctkIdent or
          not tokens[at + 2].isDelim('>'): return false
      let name = asciiLower(tokens[at + 1].value)
      if name notin syntaxTypes: return false
      repeats = name != "transform-list"
      at += 3
    elif tokens[at].isCssCustomIdent: inc at
    else: return false
    if repeats and at < tokens.len and (tokens[at].isDelim('+') or tokens[at].isDelim('#')):
      inc at
    if at == tokens.len: return true
    if not tokens[at].isDelim('|'): return false
    inc at

func isAttrType(tokens: openArray[CssToken]): bool =
  ## `type( <syntax> ) | raw-string | number | <attr-unit>`, or nothing.
  if tokens.len == 0: return true
  if tokens[0].kind == ctkFunction:
    return asciiLower(tokens[0].value) == "type" and
      afterBlock(tokens, 0) == tokens.len and isSyntax(tokens.toOpenArray(1, tokens.high - 1))
  tokens.len == 1 and (tokens[0].isDelim('%') or tokens[0].kind == ctkIdent and
    (asciiLower(tokens[0].value) in ["raw-string", "number"] or
      cssUnitType(tokens[0].value).known))

func holdsSubstitution(tokens: openArray[CssToken]): bool =
  for token in tokens:
    if token.kind == ctkFunction and (asciiLower(token.value) in
        substitutionFunctions or asciiLower(token.value) in otherSubstitutions):
      return true

func isCondition(tokens: openArray[CssToken]): bool =
  ## The condition of an `if()` branch: `not` and a test, or tests joined all
  ## by `and` or all by `or`. A test is any function or parenthesis: one that
  ## means nothing is false and not an error (`<general-enclosed>`).
  if tokens.len == 0: return false
  let negated = tokens[0].kind == ctkIdent and asciiLower(tokens[0].value) == "not"
  var at = if negated: 1 else: 0
  var joint = ""
  while at < tokens.len and tokens[at].kind in {ctkFunction, ctkOpenParen}:
    at = afterBlock(tokens, at)
    if at == tokens.len: return true
    if negated or tokens[at].kind != ctkIdent: return false
    let word = asciiLower(tokens[at].value)
    if word notin ["and", "or"] or (joint.len > 0 and word != joint): return false
    joint = word
    inc at

func isIfArguments(tokens: openArray[CssToken]): bool =
  ## `<condition> : <value>? ;` once or more, the last `;` optional.
  var at = 0
  while at < tokens.len or at == 0:
    let last = topLevel(tokens, ctkSemicolon, at)
    let colon = topLevel(tokens, ctkColon, at)
    if colon >= last: return false
    let condition = tokens[at ..< colon]
    let otherwise = condition.len == 1 and condition[0].kind == ctkIdent and
      asciiLower(condition[0].value) == "else"
    if not otherwise and not holdsSubstitution(condition) and
        not isCondition(condition): return false
    if not isCssValueText(condition): return false
    if not isCssValueText(tokens.toOpenArray(colon + 1, last - 1)): return false
    at = last + 1
  true

func isWellFormed(name, text: string; arguments: openArray[CssToken]): bool =
  if name == "if": return isIfArguments(arguments)
  let comma = topLevel(arguments, ctkComma)
  let head = arguments[0 ..< comma]
  if comma < arguments.len and not isCssValueText(arguments.toOpenArray(comma + 1, arguments.high)):
    return false
  if holdsSubstitution(head): return isCssValueText(head)
  case name
  of "var", "inherit":
    head.len == 1 and head[0].isDashedIdent
  of "env":
    if head.len == 0 or not head[0].isCssCustomIdent: return false
    var at = 1
    while at < head.len:
      let ends = matchCssType("integer", text, head, at, CssRange(lo: 0, hi: Inf))
      if ends.len == 0: return false
      at = ends[0]
    true
  else:
    var at = 0
    isAttrName(head, at) and isAttrType(head.toOpenArray(at, head.high))

func cssReferences*(text: string; tokens: openArray[CssToken]):
    tuple[state: CssReferences; name: string] =
  ## What substitution functions the value holds, at any depth, and the name
  ## of the first that is malformed or not supported. ``tokens`` are those of
  ## ``text``, a declaration value, without whitespace and comments.
  for at in 0 ..< tokens.len:
    template token: CssToken = tokens[at]
      # In place: the JS backend would copy the token and its strings.
    if token.kind != ctkFunction: continue
    let name = asciiLower(token.value)
    if name in substitutionFunctions:
      let after = afterBlock(tokens, at)
      if after < 0 or not isWellFormed(name, text, tokens.toOpenArray(at + 1, after - 2)):
        return (crMalformed, name)
      result = (crGood, "")
    elif name in otherSubstitutions or
        (token.value.len > 2 and token.value[0 .. 1] == "--"):
      return (crUnsupported, token.value)
