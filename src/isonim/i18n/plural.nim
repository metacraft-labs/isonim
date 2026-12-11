## CLDR plural and ordinal selection (UTS #35 Part 3), one Nim
## implementation on the C and JS backends over the generated CLDR 49 rules.

import ./decimal, ./locale
import ./cldr/[types, plurals]

export PluralCategory, PluralOperands, I18nDecimal, toDecimal, parseDecimal,
       operands, pluralRulesCldrRelease

type I18nNumber* = SomeInteger | float | float32 | I18nDecimal
  ## What a plural selector or a number argument accepts.

proc pluralCategory*(loc: Locale, n: I18nDecimal): PluralCategory =
  cardinalCategory(pluralDataLocale(loc), operands(n))

proc pluralCategory*(loc: Locale, n: I18nNumber): PluralCategory =
  pluralCategory(loc, toDecimal(n))

proc ordinalCategory*(loc: Locale, n: I18nDecimal): PluralCategory =
  ordinalCategory(pluralDataLocale(loc), operands(n))

proc ordinalCategory*(loc: Locale, n: I18nNumber): PluralCategory =
  ordinalCategory(loc, toDecimal(n))

proc pluralCategories*(loc: Locale): set[PluralCategory] =
  ## The cardinal categories a translation into `loc` can use.
  cardinalCategories(pluralDataLocale(loc))

proc ordinalCategories*(loc: Locale): set[PluralCategory] =
  ordinalCategories(pluralDataLocale(loc))
