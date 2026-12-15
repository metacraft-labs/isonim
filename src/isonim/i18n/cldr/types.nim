## Types of the CLDR tables that `tools/cldr/gen_cldr.nim` generates into this
## directory (`plurals.nim`, `locales.nim`, `numbers.nim`, `dates.nim`).

type
  PluralCategory* = enum
    pcZero = "zero", pcOne = "one", pcTwo = "two", pcFew = "few",
    pcMany = "many", pcOther = "other"

  NumberSymbols* = object
    decimal*, group*, percentSign*, minusSign*, plusSign*: string
    infinity*, nan*: string

  CurrencyNames* = object
    code*, symbol*, narrow*: string

  NumberData* = object
    ## One locale's number formatting data, in its default numbering system
    ## (`latn` for every generated locale: the generator refuses another).
    locale*: string
    symbols*: NumberSymbols
    minimumGroupingDigits*: int
    decimalPattern*, percentPattern*: string
    currencyPattern*: string           ## `standard`
    currencyPatternAlpha*: string      ## `standard-alphaNextToNumber`
    currencyInsertBetween*: string     ## `currencySpacing` insertBetween
    currencies*: seq[CurrencyNames]

  NameWidth* = enum
    nwAbbreviated, nwWide, nwNarrow, nwShort

  NameContext* = enum
    ncFormat, ncStandalone

  DateData* = object
    ## One locale's Gregorian calendar data. `timeFormats` are CLDR's with
    ## the zone fields removed (the formatter prints no zone name).
    locale*: string
    months*: array[NameContext, array[NameWidth, array[12, string]]]
    days*: array[NameContext, array[NameWidth, array[7, string]]]  ## sun..sat
    dayPeriods*: array[NameContext, array[NameWidth, array[2, string]]]  ## am, pm
    eras*: array[NameWidth, array[2, string]]   ## BCE, CE
    dateFormats*, timeFormats*, dateTimeFormats*: array[4, string]  ## full..short
