## Rules the CSS specifications state in prose beside a value definition and
## that no definition can express.

import std/strutils
import isonim/css/values/math
import isonim/css/values/tokenizer
import isonim/css/values/types

type
  CssRule* = enum
    ## A rule of a specification that no definition can express.
    crlNone
    crlFlexBasis      ## A third part of `flex` that is a zero without a unit.
    crlGridAreas      ## Rows of unequal length, or a name that is no rectangle.
    crlSubgridFill    ## More than one `auto-fill` in the names of a subgrid.
    crlImageSet       ## An `image-set()` inside of another.
    crlSizeKeyword    ## `calc-size()` from a keyword the property has not.

func isFactor(text: string; tokens: openArray[CssToken]; at: int;
    known: openArray[CssKnownPart]): bool =
  tokens[at].kind in {ctkNumber, ctkFunction} and
    matchCssType("number", text, tokens, at, known = known).len > 0

func isFlex(text: string; tokens: openArray[CssToken];
    known: openArray[CssKnownPart]): bool =
  ## CSS Flexbox 1 §7.1.1: a zero without a unit is a flex factor unless two
  ## factors stand before it. So `0 1 1` has three factors and no basis.
  if tokens[0].kind != ctkNumber: return true
  var factors = 0
  var last = 0
  var at = 0
  while at < tokens.len:
    if not isFactor(text, tokens, at, known): return true
    inc factors
    last = at
    at = if tokens[at].kind == ctkFunction: afterBlock(tokens, at) else: at + 1
  factors < 3 or matchCssType("length", text, tokens, last).len > 0

func areaCells(row: string; cells: var seq[string]): bool =
  ## The cell names of one string, "" for an empty cell. False for a character
  ## no cell can hold. A name is a run of the characters of identifiers and may
  ## start with any of them, so `1st` is one.
  const nameChars = Letters + Digits + {'-', '_', '\x80'..'\xff'}
  var at = 0
  while at < row.len:
    let first = at
    if row[at] in cssWhitespace: inc at
    elif row[at] == '.':
      while at < row.len and row[at] == '.': inc at
      cells.add ""
    elif row[at] in nameChars:
      while at < row.len and row[at] in nameChars: inc at
      cells.add row[first ..< at]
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

func isSubgrid(tokens: openArray[CssToken]): bool =
  ## CSS Grid 2 §7.2.3.2: one `repeat(auto-fill, ...)` in the names of a
  ## `subgrid`.
  var fills = 0
  for at, token in tokens:
    if token.isDelim('/'): fills = 0
    elif token.kind == ctkFunction and at + 1 < tokens.len and
        asciiLower(token.value) == "repeat" and
        asciiLower(tokens[at + 1].value) == "auto-fill":
      # In a track list the definition allows only one by itself.
      inc fills
      if fills > 1: return false
  true

func isImageSetOnce(tokens: openArray[CssToken]): bool =
  ## CSS Images 4 §2.4: no `image-set()` inside of another, at any depth.
  var at = 0
  while at < tokens.len:
    if tokens[at].kind == ctkFunction and asciiLower(tokens[at].value) == "image-set":
      let after = afterBlock(tokens, at)
      for k in at + 1 ..< after:
        if tokens[k].kind == ctkFunction and asciiLower(tokens[k].value) == "image-set":
          return false
      at = after
    else: inc at
  true

func brokenRule*(property, text: string; tokens: openArray[CssToken];
    known: openArray[CssKnownPart]): CssRule =
  ## The rule of its specification that a value breaks although it matches the
  ## definition of ``property``.
  if not isImageSetOnce(tokens): return crlImageSet
  if property == "flex" and not isFlex(text, tokens, known): return crlFlexBasis
  if property in ["grid", "grid-template", "grid-template-areas"] and
      not isGridAreas(tokens): return crlGridAreas
  if property in ["grid", "grid-template", "grid-template-columns",
      "grid-template-rows"] and not isSubgrid(tokens): return crlSubgridFill
