## Whether a value is valid for a CSS property at parse time, as the CSS
## specifications define it (CSS Syntax 3 §5, CSS Values 4 and 5).
##
## `validateCssValue` is the one entry of this library. It says what is wrong
## and where; the words for people are the caller's.

import isonim/css/values/grammar
import isonim/css/values/substitution
import isonim/css/values/tokenizer
import isonim/css/values/types

type
  CssVerdictKind* = enum
    cvkValid
    cvkEmpty            ## Nothing but whitespace and comments.
    cvkNotAValue        ## No declaration value: open or stray brackets, an
                        ## open string, `;`, `!`, or a last backslash that
                        ## would escape what follows the value.
    cvkBadReference     ## A malformed `var()`, `env()`, `attr()`, `if()` or
                        ## `inherit()`, named in ``name``.
    cvkUnsupported      ## A substitution function not supported here, named in
                        ## ``name``.
    cvkNoDefinition     ## Nothing is known of the property.
    cvkMismatch         ## The value does not fit the property.

  CssVerdict* = object
    kind*: CssVerdictKind
    name*: string
    first*, after*: int
      ## Of a mismatch: the part of the text no reading got past. Both are the
      ## length of the text when the value ends too early.
    expected*: seq[string]
      ## Of a mismatch: what could have stood there, as CSS definitions write
      ## it.
    steps*: int
      ## The work the match took.

func endsInEscape(text: string): bool =
  ## Whether the text ends in a backslash that escapes nothing in it.
  for k in countdown(text.high, 0):
    if text[k] != '\\': break
    result = not result

proc validateCssValue*(property, text: string): CssVerdict =
  ## ``property`` in lower case, a custom property as `--name`. ``text`` is
  ## the value alone, without a priority.
  let all = cssTokens(text)
  let tokens = withoutSpace(all)
  if not isCssValueText(all) or endsInEscape(text): return CssVerdict(kind: cvkNotAValue)
  if tokens.len == 0: return CssVerdict(kind: cvkEmpty)
  let (state, name) = cssReferences(tokens)
  case state
  of crMalformed: return CssVerdict(kind: cvkBadReference, name: name)
  of crUnsupported: return CssVerdict(kind: cvkUnsupported, name: name)
  of crGood: return CssVerdict(kind: cvkValid)
  of crNone: discard
  if property.len > 2 and property[0 .. 1] == "--":
    return CssVerdict(kind: cvkValid)
  if tokens.len == 1 and tokens[0].kind == ctkIdent and
      asciiLower(tokens[0].value) in cssWideKeywords:
    return CssVerdict(kind: cvkValid)
  if not hasCssDefinition(property): return CssVerdict(kind: cvkNoDefinition)
  let match = matchCssProperty(property, text, tokens)
  if match.ok: return CssVerdict(kind: cvkValid, steps: match.steps)
  result = CssVerdict(kind: cvkMismatch, expected: match.expected,
    first: text.len, after: text.len, steps: match.steps)
  if match.farthest < tokens.len:
    let token = tokens[match.farthest]
    result.first = token.first
    result.after = token.after
    if token.kind == ctkFunction:
      result.after = tokens[afterBlock(tokens, match.farthest) - 1].after
