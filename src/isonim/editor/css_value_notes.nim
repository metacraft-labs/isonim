## What a valid CSS value does that its text does not say. A note stands beside
## the control and never blocks the edit.

import std/parseutils
import isonim/css/values/tokenizer

func hasDegenerateRatio(text: string): bool =
  ## CSS Values 4 §5.7: a ratio with a zero or an infinite number.
  for token in cssTokens(text):
    if token.kind == ctkNumber:
      var amount: float
      discard parseFloat(token.number, amount)
      if amount == 0 or amount == Inf: return true
    elif token.kind == ctkFunction:
      # What a function comes to is not known here.
      return false

func cssValueNote*(property, text: string): string =
  ## The note on ``text``, a valid value of ``property``, or "".
  if property == "aspect-ratio" and hasDegenerateRatio(text):
    "This ratio has no effect: it behaves as auto."
  else: ""
