## The parts of a value that are a length or a number only where they stand:
## the components of a colour in a colour made from it, `size` in `calc-size()`,
## and the functions that count an element among its siblings.

import isonim/css/values/math
import isonim/css/values/tokenizer
import isonim/css/values/types

func componentsOf(function: string): seq[string] =
  ## The names a relative colour gives to the components of the colour it
  ## starts from (CSS Color 5 §4.1, CSS Color HDR 1 §6).
  case function
  of "rgb", "rgba": @["r", "g", "b", "alpha"]
  of "hsl", "hsla": @["h", "s", "l", "alpha"]
  of "hwb": @["h", "w", "b", "alpha"]
  of "lab", "oklab": @["l", "a", "b", "alpha"]
  of "lch", "oklch": @["l", "c", "h", "alpha"]
  of "ictcp": @["i", "ct", "cp", "alpha"]
  of "jzazbz": @["j", "a", "b", "alpha"]
  of "jzczhz": @["j", "c", "h", "alpha"]
  of "alpha": @["alpha"]
  else: @[]

func addComponents(parts: var seq[CssKnownPart]; tokens: openArray[CssToken];
    names: openArray[string]; at: int) =
  ## The component names in the colour function at ``at``, if it starts from
  ## another colour.
  if at + 2 >= tokens.len or names[at + 1] != "from": return
  var first = if tokens[at + 2].kind == ctkFunction: afterBlock(tokens, at + 2)
              else: at + 3
  var components = componentsOf(names[at])
  var any = false
  if names[at] == "color":
    # The name of the space comes first.
    if first >= tokens.len or tokens[first].kind != ctkIdent: return
    components =
      if names[first] in ["xyz", "xyz-d50", "xyz-d65"]: @["x", "y", "z", "alpha"]
      else: @["r", "g", "b", "alpha"]
    # A space of the page's own names its components in an `@color-profile`.
    any = tokens[first].isDashedIdent
    inc first
  if components.len == 0: return
  for k in first ..< afterBlock(tokens, at) - 1:
    if tokens[k].kind == ctkIdent and (names[k] in components or
        any and names[k] != "none"):
      parts.add CssKnownPart(first: tokens[k].first, after: tokens[k].after)

func addSizes(parts: var seq[CssKnownPart]; tokens: openArray[CssToken];
    names: openArray[string]; at: int) =
  ## `size` in the calculation of the `calc-size()` at ``at``, which has none
  ## when it starts from `any` (CSS Sizing 4, calc-size()).
  let last = afterBlock(tokens, at) - 1
  if names[at + 1] == "any" and tokens[at + 1].kind == ctkIdent: return
  var first = at + 1
  while first < last and tokens[first].kind != ctkComma:
    first = if tokens[first].kind in {ctkFunction, ctkOpenParen}: afterBlock(tokens, first)
            else: first + 1
  for k in first ..< last:
    if tokens[k].kind == ctkIdent and names[k] == "size":
      parts.add CssKnownPart(first: tokens[k].first, after: tokens[k].after, isLength: true)

func knownParts*(tokens: openArray[CssToken]; names: openArray[string]):
    seq[CssKnownPart] =
  ## ``tokens`` are a declaration value without whitespace and comments and
  ## ``names`` their values in lower case.
  for at in 0 ..< tokens.len:
    template token: CssToken = tokens[at]
      # In place: the JS backend would copy the token and its strings.
    if token.kind != ctkFunction: continue
    case names[at]
    of "sibling-index", "sibling-count":
      # CSS Values 5, tree counting functions.
      if tokens[at + 1].kind == ctkCloseParen:
        result.add CssKnownPart(first: token.first, after: tokens[at + 1].after)
    of "calc-size": result.addSizes(tokens, names, at)
    else: result.addComponents(tokens, names, at)
