## The substitution functions of CSS (CSS Values 5 §7 and §8, CSS Variables 1,
## CSS Environment Variables 1).
##
## `var()` and the others stand for text that is known only later, so a value
## that holds one is valid whatever surrounds it. What can be judged at once
## is the reference itself: its arguments, and that its fallback is a
## declaration value. Whether the fallback fits the property is not judged.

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

func isAttrType(tokens: openArray[CssToken]): bool =
  ## `type( <syntax> ) | raw-string | number | <attr-unit>`, or nothing.
  if tokens.len == 0: return true
  if tokens[0].kind == ctkFunction:
    return asciiLower(tokens[0].value) == "type" and
      afterBlock(tokens, 0) == tokens.len and tokens.len > 2
  tokens.len == 1 and (tokens[0].isDelim('%') or tokens[0].kind == ctkIdent and
    (asciiLower(tokens[0].value) in ["raw-string", "number"] or
      cssUnitType(tokens[0].value).known))

func isCondition(tokens: openArray[CssToken]; depth = 0): bool =
  ## The condition of an `if()` branch: tests joined by `and` or by `or`, each
  ## perhaps after a `not` or in parentheses.
  if depth > 32: return false
  var at = 0
  var joint = ""
  while true:
    if at < tokens.len and tokens[at].kind == ctkIdent and
        asciiLower(tokens[at].value) == "not":
      inc at
    if at >= tokens.len: return false
    let after =
      if tokens[at].kind in {ctkFunction, ctkOpenParen}: afterBlock(tokens, at) else: -1
    if after < 0 or after == at + 2: return false
    if tokens[at].kind == ctkFunction:
      if asciiLower(tokens[at].value) notin ["style", "media", "supports"]: return false
    elif not isCondition(tokens[at + 1 ..< after - 1], depth + 1): return false
    if after == tokens.len: return true
    if tokens[after].kind != ctkIdent: return false
    let word = asciiLower(tokens[after].value)
    if word notin ["and", "or"] or (joint.len > 0 and word != joint): return false
    joint = word
    at = after + 1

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
    if not otherwise and not isCondition(condition): return false
    if not isCssValueText(tokens[colon + 1 ..< last]): return false
    at = last + 1
  true

func isWellFormed(name: string; arguments: openArray[CssToken]): bool =
  if name == "if": return isIfArguments(arguments)
  let comma = topLevel(arguments, ctkComma)
  let head = arguments[0 ..< comma]
  if comma < arguments.len and not isCssValueText(arguments[comma + 1 .. ^1]):
    return false
  case name
  of "var", "inherit":
    head.len == 1 and head[0].isDashedIdent
  of "env":
    if head.len == 0 or not head[0].isCssCustomIdent: return false
    for index in head[1 .. ^1]:
      if index.kind != ctkNumber or not index.integer or index.number[0] == '-':
        return false
    true
  else:
    var at = 0
    isAttrName(head, at) and isAttrType(head[at .. ^1])

func cssReferences*(tokens: openArray[CssToken]):
    tuple[state: CssReferences; name: string] =
  ## What substitution functions the value holds, at any depth, and the name
  ## of the first that is malformed or not supported. ``tokens`` are a
  ## declaration value without whitespace and comments.
  for at, token in tokens:
    if token.kind != ctkFunction: continue
    let name = asciiLower(token.value)
    if name in substitutionFunctions:
      let after = afterBlock(tokens, at)
      if after < 0 or not isWellFormed(name, tokens[at + 1 ..< after - 1]):
        return (crMalformed, name)
      result = (crGood, "")
    elif name in otherSubstitutions or
        (token.value.len > 2 and token.value[0 .. 1] == "--"):
      return (crUnsupported, token.value)
