## SVG path data (SVG 2 §9.3.9, https://svgwg.org/svg2-draft/paths.html), as
## the string of the CSS function `path()` holds it.

import std/strutils
import isonim/css/values/tokenizer

func skipPathSpace(text: string; at: var int; comma = false) =
  ## White space, with at most one comma in it.
  var commas = if comma: 1 else: 0
  while at < text.len:
    if text[at] == ',' and commas > 0: dec commas
    elif text[at] notin cssWhitespace: return
    inc at

func takePathNumber(text: string; at: var int; signed: bool): bool =
  var k = at
  if signed and k < text.len and text[k] in {'+', '-'}: inc k
  var digits = 0
  while k < text.len and text[k] in Digits: (inc k; inc digits)
  if k < text.len and text[k] == '.':
    inc k
    if k >= text.len or text[k] notin Digits: return false
    while k < text.len and text[k] in Digits: (inc k; inc digits)
  if digits == 0: return false
  if k < text.len and text[k] in {'e', 'E'}:
    var e = k + 1
    if e < text.len and text[e] in {'+', '-'}: inc e
    if e < text.len and text[e] in Digits:
      while e < text.len and text[e] in Digits: inc e
      k = e
  at = k
  true

func isSvgPath*(text: string): bool =
  ## SVG 2 §9.3.9, the grammar of path data. An empty path is refused, as
  ## `path()` does (CSS Shapes 1 §3.1).
  var at = 0
  text.skipPathSpace(at)
  if at >= text.len or text[at] notin {'M', 'm'}: return false
  while at < text.len:
    let command = text[at].toLowerAscii()
    let numbers =
      case command
      of 'm', 'l', 't': 2
      of 'h', 'v': 1
      of 'c': 6
      of 's', 'q': 4
      of 'a': 7
      of 'z': 0
      else: return false
    inc at
    text.skipPathSpace(at)
    if numbers == 0: continue
    var sets = 0
    while at < text.len and text[at] notin Letters:
      for k in 0 ..< numbers:
        if command == 'a' and k in 3 .. 4:
          # The two flags are one digit each and need nothing after them.
          if at >= text.len or text[at] notin {'0', '1'}: return false
          inc at
        elif not text.takePathNumber(at, signed = command != 'a' or k > 1):
          return false
        let before = at
        text.skipPathSpace(at, comma = true)
        if ',' in text[before ..< at] and (at >= text.len or text[at] in Letters):
          return false
      inc sets
    if sets == 0: return false
  true
