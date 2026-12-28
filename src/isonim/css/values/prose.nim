## Rules the CSS specifications state in prose beside a value definition and
## that no definition can express.

import isonim/css/values/tokenizer
import isonim/css/values/types

func isFactor(text: string; tokens: openArray[CssToken]; at: int): bool =
  tokens[at].kind in {ctkNumber, ctkFunction} and
    matchCssType("number", text, tokens, at).len > 0

func isFlex(text: string; tokens: openArray[CssToken]): bool =
  ## CSS Flexbox 1 §7.1.1: a zero without a unit is a flex factor unless two
  ## factors stand before it. So `0 1 1` has three factors and no basis.
  if tokens[0].kind != ctkNumber: return true
  var factors = 0
  var last = 0
  var at = 0
  while at < tokens.len:
    if not isFactor(text, tokens, at): return true
    inc factors
    last = at
    at = if tokens[at].kind == ctkFunction: afterBlock(tokens, at) else: at + 1
  factors < 3 or matchCssType("length", text, tokens, last).len > 0

func areaCells(row: string; cells: var seq[string]): bool =
  ## The cell names of one string, "" for an empty cell. False for a character
  ## no cell can hold.
  for token in cssTokens(row):
    case token.kind
    of ctkWhitespace: discard
    of ctkIdent:
      cells.add token.value
    of ctkDelim:
      if token.value != ".": return false
      # A run of dots is one cell.
      if token.first == 0 or row[token.first - 1] != '.': cells.add ""
    else: return false
  true

func isGridAreas(tokens: openArray[CssToken]): bool =
  ## CSS Grid 2 §7.3: all strings name the same number of cells, at least one,
  ## and the cells of a name fill one rectangle.
  var rows: seq[seq[string]]
  for token in tokens:
    if token.kind == ctkString:
      var cells: seq[string]
      if not areaCells(token.value, cells) or cells.len == 0: return false
      rows.add cells
      if cells.len != rows[0].len: return false
  for y, row in rows:
    for x, name in row:
      if name.len == 0: continue
      # From the first cell of the name, its rectangle must hold them all.
      var top = 0
      while name notin rows[top]: inc top
      let left = rows[top].find(name)
      if x < left: return false
      var right = left
      while right < row.high and rows[top][right + 1] == name: inc right
      if x > right: return false
      for between in top .. y:
        for column in left .. right:
          if rows[between][column] != name: return false
  true

func obeysProse*(property, text: string; tokens: openArray[CssToken]): bool =
  ## Whether a value that matches the definition of ``property`` keeps the
  ## rules its specification adds.
  case property
  of "flex": isFlex(text, tokens)
  of "grid", "grid-template", "grid-template-areas": isGridAreas(tokens)
  else: true
