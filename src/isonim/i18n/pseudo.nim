## Pseudo-locales, generated from the source locale to test layouts.
##
## - `en-XA`, accented and expanded: each ASCII letter becomes an accented
##   look-alike (`Search` → `Šéåŕçĥ`), each text part is padded to at least
##   140 % of its length (proportionally more for short strings), and the
##   whole message is wrapped in `[` `]`. Text that was never extracted stays
##   plain ASCII, and truncation and fixed widths show.
## - `ar-XB`, mirrored: each text part is wrapped in U+202E RIGHT-TO-LEFT
##   OVERRIDE and U+202C POP DIRECTIONAL FORMATTING, and the locale is
##   right to left, so the layout mirrors and every element that does not
##   mirror shows.
##
## Only text parts are transformed. A message format hands its pattern over
## as `PseudoPart`s, with variables, variant keys and function calls as
## placeholders, which pass through unchanged. Both use `en` plural rules
## and number formats.

import std/unicode
import ./locale

type
  PseudoKind* = enum
    pkNone, pkAccented, pkMirrored

  PseudoPart* = object
    isText*: bool
    text*: string

const
  rlo = "‮"
  pdf = "‬"
  padding = "·"   ## U+00B7: not a letter, so it never reads as text
  lower = ["å", "ƀ", "ç", "ð", "é", "ƒ", "ĝ", "ĥ", "î", "ĵ", "ķ", "ļ", "ɱ",
           "ñ", "ö", "þ", "ǫ", "ŕ", "š", "ţ", "û", "ṽ", "ŵ", "ẋ", "ý", "ž"]
  upper = ["Å", "Ɓ", "Ç", "Ð", "É", "Ƒ", "Ĝ", "Ĥ", "Î", "Ĵ", "Ķ", "Ļ", "Ṁ",
           "Ñ", "Ö", "Þ", "Ǫ", "Ŕ", "Š", "Ţ", "Û", "Ṽ", "Ŵ", "Ẋ", "Ý", "Ž"]

proc textPart*(s: string): PseudoPart = PseudoPart(isText: true, text: s)
proc placeholder*(s: string): PseudoPart = PseudoPart(isText: false, text: s)

proc pseudoKind*(l: Locale): PseudoKind =
  case parts(l).region
  of "XA": pkAccented
  of "XB": pkMirrored
  else: pkNone

proc padCount(n: int): int =
  ## Extra characters for a text part of `n` runes: 40 % rounded up for
  ## long parts, 100 % for parts of up to 10 runes.
  if n == 0: 0
  elif n <= 10: n
  else: (n * 4 + 9) div 10

proc pseudoText*(kind: PseudoKind, s: string): string =
  ## One text part, transformed.
  case kind
  of pkNone: s
  of pkMirrored: (if s.len == 0: s else: rlo & s & pdf)
  of pkAccented:
    var r = ""
    for c in s:
      if c in {'a'..'z'}: r.add lower[ord(c) - ord('a')]
      elif c in {'A'..'Z'}: r.add upper[ord(c) - ord('A')]
      else: r.add c
    for _ in 0 ..< padCount(s.runeLen): r.add padding
    r

proc pseudoMessage*(kind: PseudoKind, parts: openArray[PseudoPart]): string =
  ## A whole message: text parts transformed, placeholders as they are;
  ## `en-XA` brackets the result.
  for p in parts:
    result.add(if p.isText: pseudoText(kind, p.text) else: p.text)
  if kind == pkAccented: result = "[" & result & "]"
