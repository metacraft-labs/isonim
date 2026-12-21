## t_number_format: decimal, percent and currency formatting from CLDR 49 in
## every first-wave locale and ar, on the C and JS backends.
##
## Expected strings follow the CLDR 49 data (src/isonim/i18n/cldr/numbers.nim)
## and ECMA-402's digit options; each was also checked against Node's
## Intl.NumberFormat (ICU 76, CLDR 46), which agrees for all of them.

import std/unittest
from std/unicode import Rune, toUTF8
import isonim/i18n/[numfmt, locale, plural, decimal]

const
  nbsp = " "
  nnbsp = " "
  lrm = "\u{200E}"
  rlm = "\u{200F}"

proc fmt(tag: string, n: I18nNumber, o = NumberOptions()): string =
  formatNumber(toLocale(tag), n, o)

proc cur(code: string, display = cdSymbol): NumberOptions =
  NumberOptions(style: nsCurrency, currency: code, currencyDisplay: display)

suite "bidi marks":
  test "lrm and rlm are the UTF-8 bytes of U+200E and U+200F":
    check lrm == Rune(0x200E).toUTF8
    check rlm == Rune(0x200F).toUTF8
    check lrm == "\xE2\x80\x8E"
    check rlm == "\xE2\x80\x8F"

suite "decimal":
  test "grouping and decimal symbols per locale":
    check fmt("en", 1234.5) == "1,234.5"
    check fmt("zh-Hans", 1234.5) == "1,234.5"
    check fmt("ja", 1234.5) == "1,234.5"
    check fmt("de", 1234.5) == "1.234,5"
    check fmt("pt-BR", 1234.5) == "1.234,5"
    check fmt("fr", 1234.5) == "1" & nnbsp & "234,5"   # U+202F, not a space
    check fmt("en", 1234567.891) == "1,234,567.891"
    check fmt("ar", -1234.5) == lrm & "-1,234.5"

  test "minimumGroupingDigits 2 in es and bg: 1234 ungrouped, 12345 grouped":
    check fmt("es", 1234) == "1234"
    check fmt("es", 12345) == "12.345"
    check fmt("bg", 1234) == "1234"
    check fmt("bg", 12345) == "12" & nbsp & "345"
    # Control: de has minimumGroupingDigits 1, so the same 1234 is grouped.
    check fmt("de", 1234) == "1.234"

  test "the pattern's maximum of 3 fraction digits, rounding half away from zero":
    check fmt("en", 0.12345) == "0.123"
    check fmt("en", 0.0005) == "0.001"
    check fmt("en", -0.0004) == "-0"
    check fmt("en", 2.5, NumberOptions(maximumFractionDigits: 0)) == "3"
    check fmt("en", 1.005, NumberOptions(maximumFractionDigits: 2)) == "1.01"
    check fmt("en", 999.9996) == "1,000"

  test "digit options":
    check fmt("en", 1, NumberOptions(minimumFractionDigits: 2)) == "1.00"
    check fmt("en", 5, NumberOptions(minimumIntegerDigits: 3)) == "005"
    check fmt("en", 1234567.891, NumberOptions(useGrouping: false)) == "1234567.891"
    check fmt("en", 1.23456, NumberOptions(minimumFractionDigits: 4)) == "1.2346"
    check fmt("en", parseDecimal("1.50")) == "1.5"
    check fmt("en", parseDecimal("12345678901234567890.5")) ==
      "12,345,678,901,234,567,890.5"

  test "infinity and NaN":
    check fmt("en", Inf) == "∞"
    check fmt("en", NegInf) == "-∞"
    check fmt("en", NaN) == "NaN"

suite "percent":
  test "percent patterns":
    check fmt("en", 0.256, NumberOptions(style: nsPercent)) == "26%"
    check fmt("de", 0.256, NumberOptions(style: nsPercent)) == "26" & nbsp & "%"
    check fmt("fr", 0.256, NumberOptions(style: nsPercent)) == "26" & nbsp & "%"
    check fmt("ar", 0.25, NumberOptions(style: nsPercent)) == "25" & lrm & "%" & lrm
    check fmt("en", 0.2567, NumberOptions(style: nsPercent,
                                          maximumFractionDigits: 1)) == "25.7%"

suite "currency":
  test "symbols, positions and currency digits":
    check fmt("en", 1234.5, cur("USD")) == "$1,234.50"
    check fmt("en", 1234.5, cur("EUR")) == "€1,234.50"
    check fmt("en", 1234.5, cur("JPY")) == "¥1,235"          # JPY has 0 digits
    check fmt("ja", 1234.5, cur("JPY")) == "￥1,235"
    check fmt("zh-Hans", 1234.5, cur("CNY")) == "¥1,234.50"
    check fmt("de", 1234.5, cur("EUR")) == "1.234,50" & nbsp & "€"
    check fmt("fr", 1234.5, cur("EUR")) == "1" & nnbsp & "234,50" & nbsp & "€"
    check fmt("pt-BR", 1234.5, cur("BRL")) == "R$" & nbsp & "1.234,50"
    check fmt("bg", 1234.5, cur("BGN")) == "1234,50" & nbsp & "лв."
    check fmt("en", -1234.5, cur("USD")) == "-$1,234.50"

  test "the negative subpattern and locale minus sign (ar)":
    check fmt("ar", -1234.5, cur("USD")) ==
      rlm & lrm & "-1,234.50" & nbsp & "US$"

  test "code display uses the alphaNextToNumber pattern":
    check fmt("en", 1234.5, cur("USD", cdCode)) == "USD" & nbsp & "1,234.50"
    check fmt("de", 1234.5, cur("USD", cdCode)) == "1.234,50" & nbsp & "USD"

  test "a currency without generated names shows its code":
    check fmt("en", 3, cur("XYZ")) == "XYZ" & nbsp & "3.00"

suite "the formatted value selects":
  test "minimumFractionDigits 1 makes 1 select as 1.0 (v = 1)":
    let loc = toLocale("en")
    check pluralCategory(loc, formattedValue(loc, 1)) == pcOne
    check pluralCategory(loc, formattedValue(loc, 1,
      NumberOptions(minimumFractionDigits: 1))) == pcOther
    check $formattedValue(loc, 0.256, NumberOptions(style: nsPercent)) == "26"
