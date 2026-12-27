## t_pseudo_locales: en-XA and ar-XB against the shared pseudo-locale vectors
## (fixtures/pseudo-vectors.toml, byte-identical in every product that has
## them), on the C and JS backends.

import std/[unittest, strutils, json, tables]
from std/unicode import Rune, toUTF8
import isonim/i18n/[pseudo, locale]

const
  vectorsText = staticRead("fixtures/pseudo-vectors.toml")
  expectedVectors = 7

type Vector = object
  fields: Table[string, string]
  args: Table[string, string]

proc jsonStringAt(s: string, start: int): (string, int) =
  ## The JSON string literal at `start` and the index after it.
  var i = start + 1
  while s[i] != '"':
    if s[i] == '\\': inc i
    inc i
  (parseJson(s[start .. i]).getStr, i + 1)

proc inlineTable(s: string): Table[string, string] =
  var i = s.find('{') + 1
  while true:
    while i < s.len and s[i] in {' ', ','}: inc i
    if i >= s.len or s[i] == '}': break
    let eq = s.find(" = ", i)
    let key = s[i ..< eq]
    let (v, next) = jsonStringAt(s, eq + 3)
    result[key] = v
    i = next

proc readVectors(text: string): (string, Table[string, string], seq[Vector]) =
  var filler = ""
  var accents = initTable[string, string]()
  var vectors: seq[Vector]
  var section = ""
  for line in text.splitLines:
    if line.len == 0 or line.startsWith("#"): continue
    if line == "[accents]": section = "accents"; continue
    if line == "[[vector]]":
      section = "vector"; vectors.add Vector(); continue
    let eq = line.find(" = ")
    let key = line[0 ..< eq]
    let value = line[eq + 3 .. ^1]
    if section == "" and key == "filler": filler = parseJson(value).getStr
    elif section == "accents": accents[key] = parseJson(value).getStr
    elif key == "args": vectors[^1].args = inlineTable(value)
    else: vectors[^1].fields[key] = parseJson(value).getStr
  (filler, accents, vectors)

proc partsOf(source: string, args: Table[string, string]): seq[PseudoPart] =
  ## Plain text with {$name} placeholders, the placeholders bound to `args`.
  var i = 0
  while i < source.len:
    let j = source.find("{$", i)
    if j < 0:
      result.add textPart(source[i .. ^1]); break
    if j > i: result.add textPart(source[i ..< j])
    let e = source.find('}', j)
    result.add placeholder(args[source[j + 2 ..< e]])
    i = e + 1

suite "shared pseudo-locale vectors":
  let (filler, accents, vectors) = readVectors(vectorsText)

  test "the accent table":
    check accents.len == 52
    for plain, accented in accents:
      check accent(plain) == accented

  test "the filler cycle":
    check filler == "one two three four five six seven eight nine ten "

  test "every vector, en-XA and ar-XB":
    # Vacuity guard: the pinned number of vectors, each with both outputs.
    check vectors.len == expectedVectors
    for v in vectors:
      let parts = partsOf(v.fields["source"], v.args)
      check pseudoMessage(pkAccented, parts) == v.fields["en-XA"]
      check pseudoMessage(pkMirrored, parts) == v.fields["ar-XB"]
      if pseudoMessage(pkAccented, parts) != v.fields["en-XA"] or
         pseudoMessage(pkMirrored, parts) != v.fields["ar-XB"]:
        echo "  ", v.fields["source"].escape

suite "pseudo-locale tags":
  test "kinds, direction and plural data":
    check pseudoKind(toLocale("en-XA")) == pkAccented
    check pseudoKind(toLocale("ar-XB")) == pkMirrored
    check pseudoKind(toLocale("de")) == pkNone
    check direction(toLocale("ar-XB")) == rtl
    check pluralDataLocale(toLocale("ar-XB")) == "en"

suite "ar-XB bidi controls":
  test "RLO, PDF, FSI and PDI are the UTF-8 bytes of their code points":
    # The expectation is built from code points, and pinned to the bytes the
    # source carried before its controls were written as escapes, so a wrong
    # escape in pseudo.nim fails here and not only in the vectors.
    let (rlo, pdf, fsi, pdi) = (Rune(0x202E).toUTF8, Rune(0x202C).toUTF8,
                                Rune(0x2068).toUTF8, Rune(0x2069).toUTF8)
    check rlo == "\xE2\x80\xAE"
    check pdf == "\xE2\x80\xAC"
    check fsi == "\xE2\x81\xA8"
    check pdi == "\xE2\x81\xA9"
    check pseudoMessage(pkMirrored,
      [textPart("a"), placeholder("b"), textPart("c")]) ==
      rlo & "a" & pdf & fsi & "b" & pdi & rlo & "c" & pdf
