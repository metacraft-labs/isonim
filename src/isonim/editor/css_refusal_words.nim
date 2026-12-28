## Why a CSS value is refused, in words for the person who typed it: the
## property, the part of the value that does not fit, and what fits there.

import std/[sequtils, strutils]
import isonim/css/values/grammar
import isonim/css/values/math
import isonim/css/values/prose
import isonim/css/values/tokenizer
import isonim/css/values/types
import isonim/css/values/validation

const
  groups = [("image", "an image"), ("color", "a colour"),
    ("transform-function", "a transform function"),
    ("filter-function", "a filter function"),
    ("easing-function", "a timing function"), ("url", "a url()")]
    ## Types named as one thing. Each comes before those that are part of it.
  mostKeywords = 9
    ## With more keywords than this a list says less than "a keyword".

var groupStarts {.threadvar.}: seq[seq[string]]

func boundWords(bounds: string): string =
  ## `0,∞` -> " of 0 or more".
  let ends = bounds.split(',')
  if ends.len != 2: ""
  elif ends[1] == "∞" and ends[0] != "-∞": " of " & ends[0] & " or more"
  elif ends[0] == "-∞" and ends[1] == "∞": ""
  elif ends[0] == "-∞": " of " & ends[1] & " or less"
  else: " from " & ends[0] & " to " & ends[1]

func typeWords(written: string): string =
  ## What `<length [0,∞]>` is to a person.
  let inner = written[1 ..< written.high]
  let bracket = inner.find('[')
  let name = (if bracket < 0: inner else: inner[0 ..< bracket]).strip()
  let range = if bracket < 0: "" else: boundWords(inner[bracket + 1 ..< inner.high])
  let words =
    case name
    of "length", "calc-sum": "a length"
    of "length-percentage": "a length or percentage"
    of "percentage": "a percentage"
    of "number", "number-token": "a number"
    of "integer": "a whole number"
    of "angle": "an angle"
    of "angle-percentage": "an angle or percentage"
    of "time": "a time"
    of "time-percentage": "a time or percentage"
    of "resolution": "a resolution"
    of "flex": "a share such as 1fr"
    of "zero": "0"
    of "string": "a text in quotes"
    of "one-character": "one character in quotes"
    of "four-characters": "a four-letter tag in quotes"
    of "svg-path": "SVG path data in quotes"
    of "url-token": "a url()"
    of "hex-color": "a colour"
    of "custom-ident", "ident", "ident-token", "dashed-ident": "a name"
    else: "a value"
  if name == "flex": words else: words & range

func withoutNarrower(types: seq[string]): seq[string] =
  ## Without `a time of 0 or more` beside `a time`, and without `2 or more`
  ## beside `1 or more`.
  func least(words: string): string =
    if words.endsWith(" or more"): words.split(" of ")[^1].split(' ')[0] else: ""
  for i, words in types:
    let kind = words.split(" of ")[0]
    var covered = false
    for k, other in types:
      if k != i and (other == kind or other == kind & " or percentage" or
          other.startsWith(kind & " of ") and least(words).len > 0 and
          least(other).len > 0 and
          parseFloat(least(other)) < parseFloat(least(words))):
        covered = true
    if not covered: result.add words

proc expectedWords(expected: seq[string]): string =
  ## "a length or percentage, auto or none"
  # A CSS-wide keyword that a definition repeats, and a bare zero beside an
  # angle, say nothing new.
  var left = expected.filterIt(it notin cssWideKeywords and it != "<zero>")
  if left.len == 0: left = expected
  var parts: seq[string]
  if groupStarts.len == 0:
    for (name, _) in groups: groupStarts.add cssTypeStarts(name)
  for i, (_, words) in groups:
    if groupStarts[i].allIt(it in left):
      parts.add words
      left = left.filterIt(it notin groupStarts[i])
  var types, keywords, functions, marks: seq[string]
  for item in left:
    if item.startsWith("<") and item.len > 2: types.add typeWords(item)
    elif item.endsWith("()"): functions.add item
    elif item[0] in Letters + Digits + {'-'}: keywords.add item
    else: marks.add "'" & item & "'"
  types = withoutNarrower(types.deduplicate())
  types.keepItIf(not ((it.startsWith("a length") or it.startsWith("a percentage")) and
    it.replace("a percentage", "a length or percentage") != it and
      it.replace("a percentage", "a length or percentage") in types or
    it.startsWith("a length") and not it.startsWith("a length or") and
      it.replace("a length", "a length or percentage") in types))
  parts = types & parts
  if keywords.len <= mostKeywords: parts.add keywords
  else: parts.add "one of its keywords (such as " & keywords[0 .. 2].join(", ") & ")"
  # `anchor()` and the like stand beside most lengths; they are named only
  # where little else is.
  if parts.len == 0: parts.add functions
  parts.add marks
  if parts.len == 1: return parts[0]
  parts[0 .. ^2].join(", ") & " or " & parts[^1]

func soleNumber(part: string): tuple[found: bool, token: CssToken] =
  let tokens = cssTokens(part)
  if tokens.len == 1 and tokens[0].kind in {ctkNumber, ctkPercentage, ctkDimension}:
    result = (true, tokens[0])

proc partProblem(part: string; expected: seq[string]): string =
  ## What is wrong with the part itself, as a sentence, or "".
  let (numeric, token) = soleNumber(part)
  let number = numeric and token.kind == ctkNumber
  if numeric and token.kind == ctkDimension and not cssUnitType(token.unit).known:
    return "'" & token.unit & "' is not a CSS unit."
  if numeric and token.number.startsWith("-") and
      expected.anyIt("[0," in it or "[1," in it):
    return "It cannot be negative."
  if number and not expected.anyIt(it.startsWith("<number")):
    if not token.integer and expected.anyIt(it.startsWith("<integer")):
      return "It must be a whole number."
    if expected.anyIt(it.startsWith("<length")): return "A length needs a unit, such as " &
      token.number & "px."
    if expected.anyIt(it.startsWith("<angle")): return "An angle needs a unit, such as " &
      token.number & "deg."
    if expected.anyIt(it.startsWith("<time")): return "A time needs a unit, such as " &
      token.number & "s."
  if part == "$":
    return "A design token written $name must be the whole value; beside " &
      "other parts it is token(name)."
  if part.startsWith("token("):
    return "A design token holds only its name, as in token(space.card)."
  let tokens = cssTokens(part)
  if tokens.len == 1 and tokens[0].kind == ctkHash and expected.anyIt("color" in it):
    return "A colour written with # has 3, 4, 6 or 8 digits, each 0-9 or a-f."
  if tokens.len == 1 and tokens[0].kind == ctkIdent and
      asciiLower(tokens[0].value) in cssWideKeywords:
    return "It must be the whole value."
  if tokens.len > 0 and tokens[0].kind == ctkFunction and
      isCssMathFunction(tokens[0].value):
    let math = cssMathType(part, cpOwnType)
    if not math.ok and not cssMathType(part, cpLength).ok:
      return "It is no complete calculation: a function needs all its values, " &
        "a unit touches its number, + and - need a space on both sides, and " &
        "the units must fit together."
    for (base, words) in [(cbtLength, "a length"), (cbtPercent, "a percentage"),
        (cbtAngle, "an angle"), (cbtTime, "a time")]:
      if math.isOfBase(base): return "It gives " & words & "."
    if math.isNumber: return "It gives a number."
    if math.ok: return "What it gives has no use here."
  ""

func brokenText(text: string): string =
  ## What keeps ``text`` from being one declaration value.
  let tokens = cssTokens(text)
  var at = 0
  var level = 0
  var hasBlock = false
  while at < tokens.len:
    let token = tokens[at]
    case token.kind
    of ctkString, ctkBadString:
      if not token.closed or token.kind == ctkBadString:
        return "the text that starts with " & text[token.first] & " is not closed."
    of ctkComment:
      if not token.closed: return "the comment is not closed; it needs */."
    of ctkUrl:
      if not token.closed: return "the url( is not closed; it needs )."
    of ctkBadUrl:
      return "an address with a space, a quote or a bracket goes in quotes, " &
        "as in url(\"my photo.png\")."
    of ctkFunction, ctkOpenParen, ctkOpenSquare, ctkOpenBrace:
      if afterBlock(tokens, at) < 0:
        # An open part inside of it is what is wrong, when there is one.
        for k in at + 1 ..< tokens.len:
          if tokens[k].kind in {ctkBadString, ctkBadUrl} or
              tokens[k].kind in {ctkString, ctkUrl, ctkComment} and not tokens[k].closed:
            return brokenText(text[tokens[k].first .. ^1])
        return "'" & token.source(text) & "' is not closed by its own bracket."
      if token.kind == ctkOpenBrace and level == 0: hasBlock = true
      inc level
    of ctkCloseParen, ctkCloseSquare, ctkCloseBrace:
      if level == 0: return "'" & token.source(text) & "' closes nothing."
      dec level
    of ctkSemicolon:
      if level == 0: return "a ';' ends the value; type the value alone."
    of ctkDelim:
      if level == 0 and token.isDelim('!'):
        return "a '!' cannot be in it; the editor writes no !important."
    else: discard
    inc at
  if hasBlock: "a part in { } can only be the whole value."
  else: "the \\ at its end has nothing after it."

proc refusalWords(name, property, text: string; verdict: CssVerdict): string =
  ## ``property`` is "" for a part of a value.
  case verdict.kind
  of cvkValid, cvkEmpty: ""
  of cvkNotAValue:
    name & " takes one complete value: " & brokenText(text)
  of cvkTooDeep:
    name & ": the value has more brackets inside each other than the editor reads."
  of cvkBadReference:
    name & ": " & verdict.name & "() is not complete. " & (case verdict.name
      of "var", "inherit": "It takes a name such as --accent, and a value " &
        "after a comma if there is none by that name."
      of "env": "It takes a name such as safe-area-inset-top, and a value after a comma " &
        "if there is none by that name."
      of "attr": "It takes the name of an attribute, then perhaps a unit or a " &
        "type, and a value after a comma if there is no such attribute."
      else: "It takes conditions with their values, such as " &
        "if(media(print): 0; else: 8px).")
  of cvkUnsupported:
    name & ": " & verdict.name & "() is valid CSS, but the editor does not support it yet."
  of cvkNoDefinition:
    "The editor does not know the values of " & name & ". It can write only a " &
      "variable or a keyword such as inherit there."
  of cvkBrokenRule:
    name & ": " & (case verdict.rule
      of crlNone: "the value breaks a rule of CSS."
      of crlFlexBasis: "the third part is a size and needs a unit, such as 0px."
      of crlGridAreas: "every row must name the same number of cells, and the " &
        "cells of a name must form one rectangle."
      of crlSubgridFill: "a subgrid takes repeat(auto-fill, ...) only once."
      of crlImageSet: "an image-set() cannot hold another image-set()."
      of crlSizeKeyword: "calc-size() can start only from any, a length or a " &
        "keyword that " & name & " takes by itself.")
  of cvkMismatch:
    let before = text[0 ..< verdict.first].strip()
    let part = text[verdict.first ..< verdict.after]
    let place = if before.len > 0: "after '" & before & "' " else: ""
    let (alone, number) = soleNumber(text)
    if part == "" and alone and number.kind == ctkNumber:
      for (unit, kind) in [("deg", "An angle"), ("px", "A length"), ("s", "A time")]:
        if validateCssValue(property, text.strip() & unit).kind == cvkValid:
          return name & " cannot take '" & text.strip() & "'. " & kind &
            " needs a unit, such as " & number.number & unit & "."
    if part in ["", ")"]:
      name & " is not complete: " & place & "it needs " &
        expectedWords(verdict.expected) & "."
    elif verdict.expected.len == 0:
      name & " takes nothing more " & place & "('" & part & "')."
    else:
      let problem = partProblem(part, verdict.expected)
      name & " cannot take '" & part & "'" & (if place.len > 0: " " & place.strip() else: "") &
        ". " & (if problem.len > 0: problem & " " else: "") &
        "It takes " & expectedWords(verdict.expected) &
        (if place.len > 0: " there." else: ".")

proc cssRefusalWords*(property, text: string; verdict: CssVerdict): string =
  ## Why ``text`` is no value of ``property``, or "" when it is one.
  refusalWords("`" & property & "`", property, text, verdict)

proc cssPartRefusalWords*(field, text: string; verdict: CssVerdict): string =
  ## Why ``text`` is nothing for the part of a value the control ``field``
  ## edits, or "".
  refusalWords(field, "", text, verdict)
