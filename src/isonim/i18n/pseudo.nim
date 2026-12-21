## Pseudo-locales, generated from the source locale to test layouts. They
## behave exactly as the shared pseudo-locale vectors
## (tests/i18n/fixtures/pseudo-vectors.toml) do, so every product that has
## them transforms a message byte for byte the same way.
##
## They see a message after its placeholders are formatted: *message text*
## is its text parts, a *placeholder value* a formatted placeholder.
##
## - `en-XA`, accented and expanded: each ASCII letter of the message text
##   becomes its accented look-alike (`Search` → `Šéåŕçĥ`); for n code points
##   of message text (n > 0) the message grows by ceil(2n/5) + 2 characters:
##   one space, then that many characters of the cycle
##   "one two three four five six seven eight nine ten ", right-trimmed of
##   spaces, after the whole message; the result is wrapped in `[` `]`.
##   Text that was never extracted stays plain ASCII, and truncation and
##   fixed widths show.
## - `ar-XB`, mirrored: each non-empty run of message text is wrapped in
##   U+202E RIGHT-TO-LEFT OVERRIDE ... U+202C POP DIRECTIONAL FORMATTING and
##   each placeholder value in U+2068 FIRST STRONG ISOLATE ... U+2069 POP
##   DIRECTIONAL ISOLATE, except in a message that is one placeholder and
##   nothing else, which stays bare. The locale is right to left, so the
##   layout mirrors and every element that does not mirror shows.
##
## Both use `en` plural rules and number formats.

import std/unicode
import ./locale

type
  PseudoKind* = enum
    pkNone, pkAccented, pkMirrored

  PseudoPart* = object
    isText*: bool
    text*: string   ## message text, or a formatted placeholder value

const
  rlo = "\u{202E}"
  pdf = "\u{202C}"
  fsi = "\u{2068}"
  pdi = "\u{2069}"
  filler = "one two three four five six seven eight nine ten "
  lower = ["å", "ƀ", "ç", "ð", "é", "ƒ", "ĝ", "ĥ", "î", "ĵ", "ķ", "ļ", "ɱ",
           "ñ", "ö", "þ", "ǫ", "ŕ", "š", "ţ", "û", "ṽ", "ŵ", "ẋ", "ý", "ž"]
  upper = ["Å", "Ɓ", "Ç", "Ð", "É", "Ƒ", "Ĝ", "Ĥ", "Î", "Ĵ", "Ķ", "Ļ", "Ḿ",
           "Ñ", "Ö", "Þ", "Ǫ", "Ŕ", "Š", "Ţ", "Û", "Ṽ", "Ŵ", "Ẋ", "Ý", "Ž"]

proc textPart*(s: string): PseudoPart = PseudoPart(isText: true, text: s)
proc placeholder*(value: string): PseudoPart = PseudoPart(isText: false, text: value)

proc pseudoKind*(l: Locale): PseudoKind =
  case parts(l).region
  of "XA": pkAccented
  of "XB": pkMirrored
  else: pkNone

proc accent*(s: string): string =
  ## The `en-XA` look-alikes of the ASCII letters of `s`.
  for c in s:
    if c in {'a'..'z'}: result.add lower[ord(c) - ord('a')]
    elif c in {'A'..'Z'}: result.add upper[ord(c) - ord('A')]
    else: result.add c

proc expansion*(n: int): int =
  ## Characters `en-XA` adds for `n` code points of message text.
  if n == 0: 0 else: (2 * n + 4) div 5 + 2

proc pseudoMessage*(kind: PseudoKind, parts: openArray[PseudoPart]): string =
  case kind
  of pkNone:
    for p in parts: result.add p.text
  of pkAccented:
    var n = 0
    var body = ""
    for p in parts:
      if p.isText:
        n += p.text.runeLen
        body.add accent(p.text)
      else: body.add p.text
    let pad = expansion(n)
    if pad == 0: return "[" & body & "]"
    var fill = ""
    while fill.len < pad: fill.add filler
    fill.setLen(pad)
    while fill.len > 0 and fill[^1] == ' ': fill.setLen(fill.len - 1)
    result = "[" & body & " " & fill & "]"
  of pkMirrored:
    if parts.len == 1 and not parts[0].isText: return parts[0].text
    for p in parts:
      if p.isText:
        if p.text.len > 0: result.add rlo & p.text & pdf
      else: result.add fsi & p.text & pdi
