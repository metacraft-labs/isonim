## t_date_format: dateStyle and timeStyle in every first-wave locale and ar
## against the committed goldens (fixtures/cldr/date-goldens.tsv), which
## ICU4X 2.4 rendered from the same CLDR 49 patterns. A row pins both the
## pattern IsoNim must select and the text it must produce. C and JS.

import std/[unittest, strutils, times]
import isonim/i18n/[datefmt, locale]

const
  goldens = staticRead("fixtures/cldr/date-goldens.tsv")
  # 9 locales × (4 date + 4 time + 4 date-time styles) × 5 values.
  expectedRows = 9 * 12 * 5

proc style(s: string): DateTimeStyle =
  if s == "-": dtsNone else: parseEnum[DateTimeStyle](s)

proc localeFor(dataId: string): Locale =
  ## The tag a golden's cldr-json directory stands for.
  if dataId == "pt": toLocale("pt-BR") else: toLocale(dataId)

proc value(iso: string): DateTime =
  parse(iso, "yyyy-MM-dd'T'HH:mm:ss", utc())

suite "CLDR 49 date goldens rendered by ICU4X":
  test "the goldens name the CLDR release of the generated tables":
    check goldens.startsWith("# IsoNim date goldens. CLDR " &
                             dateDataCldrRelease & " ")

  test "every row: the selected pattern and its rendering":
    var rows, failures = 0
    var enRows: seq[seq[string]]
    # One run-time copy: the JS backend rebuilds a const string literal at
    # every use, which inside the loop would be once per character.
    let text = goldens
    for line in text.splitLines:
      if line.len == 0 or line.startsWith("#"): continue
      let f = line.split('\t')
      check f.len == 7
      inc rows
      let loc = localeFor(f[0])
      let (ds, ts) = (style(f[2]), style(f[3]))
      let pat = datePattern(loc, ds, ts)
      let got = formatDate(loc, value(f[4]), ds, ts)
      if pat != f[5] or got != f[6]:
        inc failures
        if failures <= 15:
          echo "  ", f[0], " ", f[1], " ", f[2], "/", f[3], " ", f[4],
               "\n    pattern ", pat.escape, " want ", f[5].escape,
               "\n    got     ", got.escape, " want ", f[6].escape
      if f[0] == "en": enRows.add f
    check failures == 0
    # Vacuity guard: every row of the pinned golden set was compared.
    check rows == expectedRows
    # Pseudo-locales format dates as en.
    for f in enRows:
      for tag in ["en-XA", "ar-XB"]:
        check formatDate(toLocale(tag), value(f[4]), style(f[2]), style(f[3])) == f[6]

  test "zone fields are removed from the full and long time patterns":
    check datePattern(toLocale("es"), dtsNone, dtsFull) == "H:mm:ss"
    check datePattern(toLocale("zh-Hans"), dtsNone, dtsFull) == "HH:mm:ss"
    check datePattern(toLocale("bg"), dtsNone, dtsLong) == "H:mm:ss 'ч'."
