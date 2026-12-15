## Unicode Normalization Form C (UAX #15) in pure Nim, over tables generated
## from the Unicode Character Database (`nfc_data.nim`). Message keys hash a
## literal's NFC text at compile time, so this runs in the Nim VM as well as
## on the C and JS backends: const tables, binary search, `int` code points.

import std/unicode
import ./nfc_data

export nfcUnicodeVersion

const
  sBase = 0xAC00
  lBase = 0x1100
  vBase = 0x1161
  tBase = 0x11A7
  lCount = 19
  vCount = 21
  tCount = 28
  nCount = vCount * tCount
  sCount = lCount * nCount

# The JS backend builds a const array literal again wherever it is used, so
# at run time the tables are read through one copy each; the VM, which cannot
# read a global `let`, reads the consts.
let
  cccRangesRt = cccRanges
  decompositionsRt = canonicalDecompositions
  compositesRt = primaryComposites

proc cccIn(t: openArray[(int32, int32, int16)], cp: int): int =
  var lo = 0
  var hi = t.high
  while lo <= hi:
    let mid = (lo + hi) div 2
    if cp < int(t[mid][0]): hi = mid - 1
    elif cp > int(t[mid][1]): lo = mid + 1
    else: return int(t[mid][2])
  0

proc combiningClass*(cp: int): int =
  when nimvm: cccIn(cccRanges, cp)
  else: cccIn(cccRangesRt, cp)

proc decompIn(t: openArray[(int32, int32, int32)], cp: int): (int, int) =
  var lo = 0
  var hi = t.high
  while lo <= hi:
    let mid = (lo + hi) div 2
    if cp < int(t[mid][0]): hi = mid - 1
    elif cp > int(t[mid][0]): lo = mid + 1
    else: return (int(t[mid][1]), int(t[mid][2]))
  (-1, -1)

proc decomposition(cp: int): (int, int) =
  ## (first, second) of `cp`'s canonical decomposition; (-1, -1) if none,
  ## (x, -1) for a singleton.
  when nimvm: decompIn(canonicalDecompositions, cp)
  else: decompIn(decompositionsRt, cp)

proc compIn(t: openArray[(int32, int32, int32)], a, b: int): int =
  var lo = 0
  var hi = t.high
  while lo <= hi:
    let mid = (lo + hi) div 2
    let (x, y) = (int(t[mid][0]), int(t[mid][1]))
    if a < x or (a == x and b < y): hi = mid - 1
    elif a > x or (a == x and b > y): lo = mid + 1
    else: return int(t[mid][2])
  -1

proc composite(a, b: int): int =
  ## The primary composite of `a` + `b`, or -1.
  if a >= lBase and a < lBase + lCount and b >= vBase and b < vBase + vCount:
    return sBase + ((a - lBase) * vCount + (b - vBase)) * tCount
  if a >= sBase and a < sBase + sCount and (a - sBase) mod tCount == 0 and
     b > tBase and b < tBase + tCount:
    return a + (b - tBase)
  when nimvm: compIn(primaryComposites, a, b)
  else: compIn(compositesRt, a, b)

proc decomposeInto(cp: int, acc: var seq[int]) =
  if cp >= sBase and cp < sBase + sCount:
    let s = cp - sBase
    acc.add lBase + s div nCount
    acc.add vBase + (s mod nCount) div tCount
    if s mod tCount != 0: acc.add tBase + s mod tCount
    return
  let (a, b) = decomposition(cp)
  if a < 0:
    acc.add cp
  else:
    decomposeInto(a, acc)
    if b >= 0: decomposeInto(b, acc)

proc nfcCodePoints*(input: openArray[int]): seq[int] =
  ## NFC of a sequence of code points.
  var d: seq[int]
  for cp in input: decomposeInto(cp, d)
  # Canonical ordering: a stable sort of each run of non-starters by class.
  var i = 0
  while i < d.len:
    if combiningClass(d[i]) == 0: inc i; continue
    var j = i
    while j < d.len and combiningClass(d[j]) != 0: inc j
    for k in i + 1 ..< j:
      let x = d[k]
      let cx = combiningClass(x)
      var m = k - 1
      while m >= i and combiningClass(d[m]) > cx:
        d[m + 1] = d[m]
        dec m
      d[m + 1] = x
    i = j
  # Canonical composition.
  if d.len == 0: return d
  result = @[d[0]]
  var starter = if combiningClass(d[0]) == 0: 0 else: -1
  var lastClass = if starter == 0: 0 else: 256
  for k in 1 ..< d.len:
    let cp = d[k]
    let cc = combiningClass(cp)
    if starter >= 0 and (lastClass < cc or (lastClass == 0 and result.len - 1 == starter)):
      let c = composite(result[starter], cp)
      if c >= 0:
        result[starter] = c
        continue
    if cc == 0:
      starter = result.len
      lastClass = 0
    else:
      lastClass = cc
    result.add cp

proc toNfc*(s: string): string =
  ## The NFC form of UTF-8 text.
  var cps: seq[int]
  for r in s.runes: cps.add int(r)
  for cp in nfcCodePoints(cps): result.add $Rune(cp)
