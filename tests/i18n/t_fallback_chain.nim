## t_fallback_chain: CLDR 49 parent locales and the per-message fallback
## chain, tag canonicalisation and text direction. C and JS backends.

import std/[unittest, options, tables]
import isonim/i18n/[locale, fallback]

proc L(s: string): Locale = toLocale(s)
proc chain(tag: string, avail: openArray[string]): seq[string] =
  var a: seq[Locale]
  for x in avail: a.add L(x)
  for x in fallbackChain(L(tag), a): result.add $x

suite "fallback chain":
  test "pt-BR falls back to pt then en":
    check chain("pt-BR", ["en", "pt", "pt-BR"]) == @["pt-BR", "pt", "en"]

  test "zh-Hans falls back to zh then en":
    check chain("zh-Hans", ["en", "zh", "zh-Hans"]) == @["zh-Hans", "zh", "en"]

  test "zh-Hant never falls back to Simplified Chinese (parentLocales: root)":
    let c = chain("zh-Hant", ["en", "zh", "zh-Hans", "zh-Hant"])
    check c == @["zh-Hant", "en"]
    check "zh" notin c and "zh-Hans" notin c

  test "zh-TW is Traditional through its likely script":
    check chain("zh-TW", ["en", "zh", "zh-Hans", "zh-Hant"]) == @["zh-Hant", "en"]
    # Control: zh-CN is Simplified, so the same lookup reaches zh.
    check chain("zh-CN", ["en", "zh", "zh-Hans", "zh-Hant"]) == @["zh-Hans", "zh", "en"]

  test "es-MX goes through es-419; de-AT through de":
    check chain("es-MX", []) == @["es-MX", "es-419", "es", "en"]
    check chain("de-AT", ["de", "en"]) == @["de", "en"]

  test "pseudo-locales fall back to the source locale only":
    check chain("ar-XB", ["ar", "ar-XB", "en"]) == @["ar-XB", "en"]
    check chain("en-XA", ["en", "en-XA"]) == @["en-XA", "en"]

  test "an unavailable locale falls back to the source locale":
    check chain("ko", ["en", "de"]) == @["en"]

  test "fallback is per message in a half-translated catalog":
    let catalogs = {
      "pt": {"greeting": "Olá", "farewell": "Tchau"}.toTable,
      "pt-BR": {"greeting": "Oi"}.toTable,            # half-translated
      "en": {"greeting": "Hello", "farewell": "Bye", "only-en": "Only"}.toTable,
    }.toTable
    let c = fallbackChain(L("pt-BR"), [L("pt-BR"), L("pt"), L("en")])
    proc get(key: string): Option[(Locale, string)] =
      resolveAlongChain(c) do (loc: Locale) -> Option[string]:
        let t = catalogs.getOrDefault($loc)
        if key in t: some(t[key]) else: none(string)
    # Vacuity guard: the three layers hold different texts for "greeting".
    check catalogs["pt-BR"]["greeting"] != catalogs["pt"]["greeting"]
    check catalogs["pt"]["greeting"] != catalogs["en"]["greeting"]
    check get("greeting").get == (L("pt-BR"), "Oi")
    check get("farewell").get == (L("pt"), "Tchau")
    check get("only-en").get == (L("en"), "Only")
    check get("missing").isNone

suite "tags and direction":
  test "canonical case and separators":
    check $L("zh_hans") == "zh-Hans"
    check $L("pt-br") == "pt-BR"
    check $L("EN") == "en"
    check $L("ar-xb") == "ar-XB"
    check $L("de-DE-u-co-phonebk") == "de-DE"

  test "maximize with likely subtags":
    check $maximize(L("pt-PT")) == "pt-Latn-PT"
    check $maximize(L("zh-TW")) == "zh-Hant-TW"
    check $maximize(L("zh")) == "zh-Hans-CN"

  test "direction from the script":
    check direction(L("ar")) == rtl
    check direction(L("ar-XB")) == rtl
    check direction(L("he")) == rtl
    check direction(L("fa-IR")) == rtl
    check direction(L("en")) == ltr
    check direction(L("en-XA")) == ltr
    check direction(L("bg")) == ltr
    check direction(L("zh-Hans")) == ltr
