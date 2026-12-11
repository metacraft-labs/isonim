## Locales: BCP 47 tags, likely subtags, CLDR parent locales, the fallback
## chain and text direction.

import std/[strutils, tables]
import ./cldr/locales

type
  Locale* = distinct string
    ## A canonical BCP 47 tag: `en`, `zh-Hans`, `pt-BR`, `ar-XB`.

  TextDirection* = enum
    ltr = "ltr", rtl = "rtl"

  LocaleParts* = object
    language*, script*, region*: string
    variants*: seq[string]

proc `$`*(l: Locale): string {.borrow.}
proc `==`*(a, b: Locale): bool {.borrow.}
proc len(l: Locale): int {.borrow.}

const
  sourceLocale* = Locale("en")
  pseudoAccented* = Locale("en-XA")
  pseudoMirrored* = Locale("ar-XB")

let likelyTable = likelySubtagsTable.toTable
let parentTable = parentLocalesTable.toTable

proc parts*(tag: string): LocaleParts =
  ## Splits and canonicalises the case of a tag: `zh_hans_cn` →
  ## (zh, Hans, CN). Extensions (`-u-…`) are dropped.
  var first = true
  for raw in tag.replace('_', '-').split('-'):
    let s = raw.strip
    if s.len == 0: continue
    if first:
      result.language = s.toLowerAscii
      first = false
    elif s.len == 1:
      break                     # an extension singleton: ignore the rest
    elif s.len == 4 and s[0] in Letters and result.script.len == 0 and
         result.region.len == 0 and result.variants.len == 0:
      result.script = s[0].toUpperAscii & s[1 .. ^1].toLowerAscii
    elif (s.len == 2 and s[0] in Letters or s.len == 3 and s[0] in Digits) and
         result.region.len == 0 and result.variants.len == 0:
      result.region = s.toUpperAscii
    else:
      result.variants.add s.toLowerAscii

proc tag*(p: LocaleParts): string =
  result = p.language
  if p.script.len > 0: result.add "-" & p.script
  if p.region.len > 0: result.add "-" & p.region
  for v in p.variants: result.add "-" & v

proc toLocale*(tag: string): Locale =
  ## Canonical form of a tag (`zh-hans`, `zh_Hans` → `zh-Hans`).
  Locale(parts(tag).tag)

proc parts*(l: Locale): LocaleParts = parts($l)

proc isPseudo*(l: Locale): bool =
  let r = parts(l).region
  r == "XA" or r == "XB"

proc lookupLikely(lang, script, region: string): string =
  var keys: seq[string]
  if script.len > 0 and region.len > 0: keys.add lang & "-" & script & "-" & region
  if region.len > 0: keys.add lang & "-" & region
  if script.len > 0: keys.add lang & "-" & script
  keys.add lang
  for k in keys:
    if k in likelyTable: return likelyTable[k]
  ""

proc maximize*(l: Locale): Locale =
  ## CLDR likely subtags (UTS #35 "Add Likely Subtags") for the languages
  ## the module has data for; other tags come back unchanged.
  var p = parts(l)
  if p.language.len == 0: return l
  let found = lookupLikely(p.language, p.script, p.region)
  if found.len == 0: return l
  let m = parts(found)
  if p.script.len == 0: p.script = m.script
  if p.region.len == 0: p.region = m.region
  Locale(p.tag)

proc direction*(l: Locale): TextDirection =
  ## From the script's CLDR character order: `ar` and `ar-XB` are `rtl`.
  let p = parts(l)
  if p.region == "XB": return rtl
  if p.region == "XA": return ltr
  let script = parts(maximize(l)).script
  if script in rtlScripts: rtl else: ltr

proc parent*(l: Locale): Locale =
  ## The CLDR parent: `parentLocales` first (`zh-Hant` → root), then
  ## truncation. A tag without script gets its likely script when that is
  ## not the language's default (`zh-TW` is `zh-Hant-TW`, whose parent is
  ## `zh-Hant`). The root is `Locale("")`.
  let s = $l
  if s in parentTable:
    let p = parentTable[s]
    return (if p == "root" or p == "und": Locale("") else: Locale(p))
  var p = parts(l)
  if p.variants.len > 0:
    p.variants.setLen(p.variants.len - 1)
    return Locale(p.tag)
  if p.region.len > 0:
    if p.script.len == 0:
      let regional = parts(lookupLikely(p.language, "", p.region)).script
      let default = parts(lookupLikely(p.language, "", "")).script
      if regional.len > 0 and regional != default:
        return parent(Locale(p.language & "-" & regional & "-" & p.region))
    p.region = ""
    return Locale(p.tag)
  if p.script.len > 0:
    let s2 = p.language & "-" & p.script
    if s2 in parentTable:
      let q = parentTable[s2]
      return (if q == "root" or q == "und": Locale("") else: Locale(q))
    p.script = ""
    return Locale(p.tag)
  Locale("")

proc fallbackChain*(l: Locale, available: openArray[Locale] = [],
                    source = sourceLocale): seq[Locale] =
  ## The locale, its CLDR parents, then the source locale. With
  ## `available`, only the available ones are kept. `pt-BR` → `pt` → `en`;
  ## `zh-Hans` → `zh` → `en`; `zh-Hant` → `en`, never Simplified Chinese.
  proc keep(x: Locale): bool =
    available.len == 0 or x in available
  var cur = l
  var guard = 0
  while cur.len > 0 and guard < 16:
    if keep(cur) and cur notin result: result.add cur
    cur = parent(cur)
    inc guard
  if source notin result: result.add source

proc pluralDataLocale*(l: Locale): string =
  ## The CLDR locale whose plural rules apply:
  ## the language, with pseudo-locales on `en`.
  if isPseudo(l): "en" else: parts(l).language

proc dataLocale*(l: Locale): string =
  ## The generated number and date data that apply to `l`: the first entry
  ## of its parent chain that has data, else `en`. Pseudo-locales use `en`.
  if isPseudo(l): return "en"
  var cur = l
  var guard = 0
  while cur.len > 0 and guard < 16:
    for (k, _) in dataLocaleCharacterOrder:
      if k == $cur: return k
    # `zh` and `zh-CN` reach the `zh-Hans` data through the likely script.
    let p = parts(cur)
    if p.script.len == 0 and p.language == "zh":
      cur = Locale("zh-" & parts(maximize(cur)).script)
      if $cur == "zh-Hans": return "zh-Hans"
      continue
    cur = parent(cur)
    inc guard
  "en"
