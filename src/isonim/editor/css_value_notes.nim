## What a valid CSS value does that its text does not say. A note stands beside
## the control and never blocks the edit.

import std/parseutils
import isonim/css/values/tokenizer
import isonim/css/values/types

func hasDegenerateRatio(text: string): bool =
  ## CSS Values 4 §5.7: a ratio with a zero or an infinite number.
  let tokens = cssTokens(text)
  var at = 0
  while at < tokens.len:
    let token = tokens[at]
    if token.kind == ctkNumber:
      var amount: float
      discard parseFloat(token.number, amount)
      if amount == 0 or amount == Inf: return true
    elif token.kind == ctkFunction:
      # What a function comes to is not known here.
      at = afterBlock(tokens, at)
      if at < 0: return false
      continue
    inc at

func cssValueNote*(property, text: string): string =
  ## The note on ``text``, a valid value of ``property``, or "".
  if property == "aspect-ratio" and hasDegenerateRatio(text):
    "This ratio has no effect: it behaves as auto."
  else: ""
