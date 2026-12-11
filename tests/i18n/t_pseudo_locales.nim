## t_pseudo_locales: en-XA (accented, expanded, bracketed) and ar-XB
## (mirrored) transform the text parts of a message only; placeholders,
## which stand for variables, variant keys and function calls, pass through
## unchanged. C and JS backends.

import std/[unittest, unicode, strutils]
import isonim/i18n/[pseudo, locale]

const
  rlo = "‮"
  pdf = "‬"

proc hasAsciiLetter(s: string): bool =
  for c in s:
    if c in Letters: return true

suite "en-XA":
  test "accents every ASCII letter, as in Search -> Šéåŕçĥ":
    let t = pseudoText(pkAccented, "Search")
    check t.startsWith("Šéåŕçĥ")
    check not hasAsciiLetter(pseudoText(pkAccented,
      "The quick brown fox jumps over the lazy dog THE QUICK BROWN FOX"))

  test "pads each text part to at least 140 % of its length":
    for s in ["Save", "Search the forum", "A considerably longer sentence of text."]:
      let t = pseudoText(pkAccented, s)
      check t.runeLen * 10 >= s.runeLen * 14
    # Shorter strings are padded proportionally more.
    check pseudoText(pkAccented, "OK").runeLen >= 4

  test "brackets the whole message and leaves placeholders alone":
    let m = pseudoMessage(pkAccented, @[
      textPart("Hello, "), placeholder("{$user}"), textPart("!")])
    check m.startsWith("[Ĥéļļö")
    check m.endsWith("]")
    check "{$user}" in m
    # Vacuity guard: the same text outside a placeholder is transformed.
    check "{$user}" notin pseudoMessage(pkAccented, @[textPart("{$user}")])

  test "leaves non-letters and non-ASCII text as they are":
    check pseudoText(pkAccented, "42 € — ").startsWith("42 € — ")

suite "ar-XB":
  test "wraps each text part in RLO and PDF; placeholders stay outside":
    let m = pseudoMessage(pkMirrored, @[
      textPart("Hello, "), placeholder("{$user}"), textPart("!")])
    check m == rlo & "Hello, " & pdf & "{$user}" & rlo & "!" & pdf

  test "an empty text part is not wrapped":
    check pseudoMessage(pkMirrored, @[placeholder("{$n}"), textPart("")]) == "{$n}"

suite "pseudo-locale tags":
  test "kinds, direction and plural data":
    check pseudoKind(toLocale("en-XA")) == pkAccented
    check pseudoKind(toLocale("ar-XB")) == pkMirrored
    check pseudoKind(toLocale("de")) == pkNone
    check direction(toLocale("ar-XB")) == rtl
    check pluralDataLocale(toLocale("ar-XB")) == "en"
