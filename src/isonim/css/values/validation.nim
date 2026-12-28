## Whether a value is valid for a CSS property at parse time, as the CSS
## specifications define it (CSS Syntax 3 §5, CSS Values 4 and 5).
##
## `validateCssValue`, and `validateCssPart` for one part of a value, are the
## entries of this library. They say what is wrong and where; the words for
## people are the caller's.

import isonim/css/values/grammar
import isonim/css/values/prose
import isonim/css/values/substitution
import isonim/css/values/tokenizer
import isonim/css/values/types

type
  CssVerdictKind* = enum
    cvkValid
    cvkEmpty            ## Nothing but whitespace and comments.
    cvkNotAValue        ## No declaration value: open or stray brackets, an
                        ## open string, `;`, `!`, a `{}` block beside something
                        ## else, or a last backslash that would escape what
                        ## follows the value.
    cvkTooDeep          ## Functions and brackets nested deeper than is read.
    cvkBadReference     ## A malformed `var()`, `env()`, `attr()`, `if()` or
                        ## `inherit()`, named in ``name``.
    cvkUnsupported      ## A substitution function not supported here, named in
                        ## ``name``.
    cvkNoDefinition     ## Nothing is known of the property.
    cvkMismatch         ## The value does not fit the property.
    cvkBrokenRule       ## It fits, and breaks a rule of the property that its
                        ## definition does not hold (`prose.nim`).

  CssVerdict* = object
    kind*: CssVerdictKind
    rule*: CssRule
      ## Of a broken rule.
    name*: string
    first*, after*: int
      ## Of a mismatch: the part of the text no reading got past. Both are the
      ## length of the text when the value ends too early.
    expected*: seq[string]
      ## Of a mismatch: what could have stood there, as CSS definitions write
      ## it. Empty when the value could have ended there.
    steps*: int
      ## The work the match took.

const maxNesting = 64
  ## CSS asks for 32 levels in a calculation (CSS Values 4 §10.8) and names no
  ## number elsewhere. Matching is recursive, and a browser's stack ends at
  ## about 280 levels.

func nesting(tokens: openArray[CssToken]): int =
  ## The deepest level of functions and brackets.
  var level = 0
  for token in tokens:
    case token.kind
    of ctkFunction, ctkOpenParen, ctkOpenSquare, ctkOpenBrace:
      inc level
      result = max(result, level)
    of ctkCloseParen, ctkCloseSquare, ctkCloseBrace: dec level
    else: discard

func hasBlockBesideText(tokens: openArray[CssToken]): bool =
  ## A `{}` block outside of a function can only be the whole value (CSS
  ## Syntax 3 §5.5.6, consume a declaration).
  var at = 0
  while at < tokens.len:
    if tokens[at].kind == ctkOpenBrace:
      return at > 0 or afterBlock(tokens, at) < tokens.len
    at = if tokens[at].kind in {ctkFunction, ctkOpenParen, ctkOpenSquare}:
      afterBlock(tokens, at) else: at + 1

func endsInEscape(text: string): bool =
  ## Whether the text ends in a backslash that escapes nothing in it.
  for k in countdown(text.high, 0):
    if text[k] != '\\': break
    result = not result

proc judge(property, text: string; whole: bool): CssVerdict =
  ## ``property`` may also be a type. ``whole``: ``text`` is all of a
  ## declaration's value.
  let all = cssTokens(text)
  let tokens = withoutSpace(all)
  if not isCssValueText(all) or endsInEscape(text): return CssVerdict(kind: cvkNotAValue)
  if tokens.len == 0: return CssVerdict(kind: cvkEmpty)
  if nesting(tokens) > maxNesting: return CssVerdict(kind: cvkTooDeep)
  let custom = property.len > 2 and property[0 .. 1] == "--"
  if not custom and hasBlockBesideText(tokens): return CssVerdict(kind: cvkNotAValue)
  let (state, name) = cssReferences(text, tokens)
  case state
  of crMalformed: return CssVerdict(kind: cvkBadReference, name: name)
  of crUnsupported: return CssVerdict(kind: cvkUnsupported, name: name)
  of crGood: return CssVerdict(kind: cvkValid)
  of crNone: discard
  if custom: return CssVerdict(kind: cvkValid)
  if whole and tokens.len == 1 and tokens[0].kind == ctkIdent and
      asciiLower(tokens[0].value) in cssWideKeywords:
    return CssVerdict(kind: cvkValid)
  if not hasCssDefinition(property): return CssVerdict(kind: cvkNoDefinition)
  let match = matchCssProperty(property, text, tokens)
  if match.ok: return CssVerdict(kind: cvkValid, steps: match.steps)
  if match.broken != crlNone:
    return CssVerdict(kind: cvkBrokenRule, rule: match.broken, steps: match.steps)
  result = CssVerdict(kind: cvkMismatch, expected: match.expected,
    first: text.len, after: text.len, steps: match.steps)
  if match.farthest < tokens.len:
    let token = tokens[match.farthest]
    result.first = token.first
    result.after = token.after
    if token.kind == ctkFunction:
      result.after = tokens[afterBlock(tokens, match.farthest) - 1].after

proc validateCssValue*(property, text: string): CssVerdict =
  ## ``property`` in lower case, a custom property as `--name`. ``text`` is
  ## the value alone, without a priority.
  judge(property, text, whole = true)

proc validateCssPart*(kind, text: string): CssVerdict =
  ## Whether ``text`` can stand where a value has a part of the type ``kind``,
  ## written as in a definition: `<length [0,∞]>`, `<color>`.
  judge(kind, text, whole = false)
