## t_cldr_plural_samples: CLDR 49 plural and ordinal rules.
##
## Every @integer and @decimal sample of every category, cardinal and
## ordinal, of every generated locale, ranges expanded, must select its own
## category. The samples are read from the vendored CLDR 49 files with this
## test's own reader, not the generator's. Runs on the C and JS backends.

import std/[strutils, unittest, tables, sets, math]
import isonim/i18n/[plural, locale, decimal]
import isonim/i18n/cldr/types

const
  pluralsXml = staticRead("fixtures/cldr/plurals.xml")
  ordinalsXml = staticRead("fixtures/cldr/ordinals.xml")
  generatedLocales = ["en", "zh", "ja", "de", "es", "fr", "pt", "bg", "ar"]
  minSamplesPerLocale = 4   # the smallest locales (zh, ja) list "other" only

type Sample = tuple[locale, category, text: string]

proc attr(tag, name: string): string =
  let k = tag.find(name & "=\"")
  if k < 0: return ""
  tag[k + name.len + 2 ..< tag.find('"', k + name.len + 2)]

proc expand(item: string): seq[string] =
  ## `3~10` → 3..10; `0.0~1.5` → 0.0, 0.1, …, 1.5 (step of the last
  ## visible digit); a single value is itself.
  let it = item.strip
  if it.len == 0 or it == "…" or it == "...": return
  if '~' notin it: return @[it]
  let ab = it.split('~')
  let fracLen = if '.' in ab[0]: ab[0].len - ab[0].find('.') - 1 else: 0
  let scale = 10 ^ fracLen
  let lo = parseInt(ab[0].replace(".", ""))
  let hi = parseInt(ab[1].replace(".", ""))
  doAssert hi - lo < 5000, "range too large: " & it
  for k in lo .. hi:
    if fracLen == 0: result.add $k
    else:
      result.add $(k div scale) & "." & align($(k mod scale), fracLen, '0')

proc readSamples(xml: string): seq[Sample] =
  var pos = 0
  while true:
    let a = xml.find("<pluralRules ", pos)
    if a < 0: break
    let b = xml.find("</pluralRules>", a)
    let locs = attr(xml[a .. xml.find('>', a)], "locales").splitWhitespace
    var p = a
    while true:
      let r = xml.find("<pluralRule ", p)
      if r < 0 or r > b: break
      let re = xml.find('>', r)
      let cat = attr(xml[r .. re], "count")
      let close = xml.find("</pluralRule>", re)
      let body = xml[re + 1 ..< close]
      for section in body.split('@')[1 .. ^1]:
        let s = section.strip
        let rest = s[s.find(' ') + 1 .. ^1]   # drop "integer"/"decimal"
        for item in rest.split(','):
          for v in expand(item):
            for loc in locs:
              if loc in generatedLocales:
                result.add (loc, cat, v)
      p = close
    pos = b

suite "CLDR 49 plural samples select their own category":
  for (kind, xml) in [("cardinal", pluralsXml), ("ordinal", ordinalsXml)]:
    test kind & " samples, every generated locale":
      let samples = readSamples(xml)
      var perLocale = initCountTable[string]()
      var seenCats = initTable[string, HashSet[string]]()
      var failures: seq[string]
      for s in samples:
        perLocale.inc s.locale
        seenCats.mgetOrPut(s.locale, initHashSet[string]()).incl s.category
        let loc = toLocale(s.locale)
        let n = parseDecimal(s.text)
        let got = if kind == "cardinal": pluralCategory(loc, n)
                  else: ordinalCategory(loc, n)
        if $got != s.category:
          failures.add s.locale & " " & s.text & ": expected " & s.category &
                       ", got " & $got
      check failures.len == 0
      if failures.len > 0:
        for f in failures[0 ..< min(20, failures.len)]: echo "  ", f
      # Vacuity guard: every generated locale has samples, and every category
      # its generated rules declare is exercised by at least one sample.
      for loc in generatedLocales:
        check perLocale[loc] >= minSamplesPerLocale
        let declared = if kind == "cardinal": pluralCategories(toLocale(loc))
                       else: ordinalCategories(toLocale(loc))
        for c in declared:
          check $c in seenCats.getOrDefault(loc)
      echo "  ", kind, ": ", samples.len, " samples over ",
           perLocale.len, " locales"

  test "fr, es and pt select many for 1c6 and one million; other for 2c3":
    for l in ["fr", "es", "pt"]:
      check pluralCategory(toLocale(l), parseDecimal("1c6")) == pcMany
      check pluralCategory(toLocale(l), 1_000_000) == pcMany
      check pluralCategory(toLocale(l), parseDecimal("2c3")) == pcOther
      check pluralCategory(toLocale(l), parseDecimal("1.1c6")) == pcMany

  test "visible fraction digits select: en 1 is one, 1.0 is other":
    check pluralCategory(toLocale("en"), 1) == pcOne
    check pluralCategory(toLocale("en"), parseDecimal("1.0")) == pcOther
    check pluralCategory(toLocale("en"), 1.0) == pcOne   # a float has no visible zeros

  test "regional and pseudo tags use their language's rules":
    check pluralCategory(toLocale("pt-BR"), 0) == pcOne
    check pluralCategory(toLocale("zh-Hans"), 1) == pcOther
    check pluralCategory(toLocale("en-XA"), 1) == pcOne
    check pluralCategory(toLocale("ar-XB"), 2) == pcOther   # pseudo-locales use en rules
    check pluralCategory(toLocale("ar"), 2) == pcTwo
