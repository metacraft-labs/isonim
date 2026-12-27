## Renders plurals, numbers, dates, pseudo-locale text and fallback chains in
## every locale, one line each. tests/i18n/t_backend_parity.nim builds this
## on the C and the JS backend and requires byte-identical output.

import std/times
import isonim/i18n/[plural, numfmt, datefmt, pseudo, fallback, decimal]

const
  tags = ["en", "zh-Hans", "ja", "de", "es", "fr", "pt-BR", "bg", "ar",
          "en-XA", "ar-XB"]
  numbers = ["0", "1", "1.0", "2", "3", "11", "21.5", "101", "1000000",
             "1c6", "-1234.5678", "0.005", "12345678901234567.25"]
  floats = [0.1, 1.005, 2.5, -0.0, 1e21, 1.5e-7, 123456.789, 0.256]
  values = ["2026-01-05T09:05:07", "2026-12-11T13:45:30", "2024-02-29T00:00:00"]

for tag in tags:
  let loc = toLocale(tag)
  for n in numbers:
    let d = parseDecimal(n)
    echo tag, "\tplural\t", n, "\t", pluralCategory(loc, d), "/", ordinalCategory(loc, d)
    echo tag, "\tdecimal\t", n, "\t", formatNumber(loc, d)
    echo tag, "\tcurrency\t", n, "\t", formatNumber(loc, d,
      NumberOptions(style: nsCurrency, currency: "EUR"))
  for f in floats:
    echo tag, "\tfloat\t", $toDecimal(f), "\t", formatNumber(loc, f), " | ",
      formatNumber(loc, f, NumberOptions(style: nsPercent, maximumFractionDigits: 2))
  for v in values:
    let dt = parse(v, "yyyy-MM-dd'T'HH:mm:ss", utc())
    for ds in [dtsFull, dtsLong, dtsMedium, dtsShort]:
      echo tag, "\tdate\t", v, " ", ds, "\t", formatDate(loc, dt, ds, ds)
  echo tag, "\tpseudo\t\t", pseudoMessage(pseudoKind(loc),
    [textPart("Search "), placeholder("{$n}"), textPart(" results")])
  echo tag, "\tchain\t\t", fallbackChain(loc)
