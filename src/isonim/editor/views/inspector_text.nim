## Inspector text roles. Every piece of text in the Inspector is one of
## five things, and each has one look, so it can be told apart without
## being read:
##
##   section title  13px, primary text     (Layout, Appearance; unchanged)
##   group heading  11px, secondary text, a hairline to the right edge
##                  (Auto layout, Constraints, Padding, fold-out titles)
##   field name     11px, muted text, always inside its field (W, Opacity)
##   value          12px, primary text, inside the field
##   note           10px, dim text, under what it explains
##
## The looks live in one stylesheet block in browser.nim ("Inspector text
## roles"), keyed by `data-inspector-text`; views only say which role a
## piece of text plays.

import std/strutils

const
  inspectorTextAttr* = "data-inspector-text"
  inspectorTextGroup* = "group"
  inspectorTextName* = "name"
  inspectorTextNote* = "note"

func inspectorFieldName*(name: string): string =
  ## The name a field shows. CSS property names are written for people:
  ## `aspect-ratio` -> `Aspect ratio`, `flex-direction` -> `Flex direction`
  ## (the field's tooltip keeps the CSS name). Names already written for
  ## people (`Corner radius`, `W`, `Min W`) pass through unchanged.
  if name.len == 0 or name[0] notin {'a' .. 'z'}:
    return name
  result = name.replace('-', ' ')
  result[0] = toUpperAscii(result[0])
