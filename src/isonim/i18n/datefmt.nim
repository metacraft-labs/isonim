## Date and time formatting from CLDR 49: `dateStyle` and `timeStyle` over
## the Gregorian calendar, with month, weekday and day-period names. One Nim
## implementation on the C and JS backends (no `Intl`).
##
## The argument is a wall-clock date-time already in the zone it is to be
## shown in; the formatter prints no zone name, so CLDR's `full` and `long`
## time patterns are used with their zone fields removed.

import std/[times, strutils]
import ./locale
import ./cldr/[types, dates]

export dateDataCldrRelease

type
  DateTimeStyle* = enum
    dtsFull = "full", dtsLong = "long", dtsMedium = "medium",
    dtsShort = "short", dtsNone = "none"

  DateFormatError* = object of ValueError

proc dataFor(loc: Locale): DateData =
  let id = dataLocale(loc)
  for d in dateData:
    if d.locale == id: return d
  dateData[0]

proc datePattern*(loc: Locale, dateStyle = dtsMedium,
                  timeStyle = dtsNone): string =
  ## The CLDR pattern `formatDate` uses: the date pattern, the time pattern
  ## (zone fields removed), or both joined by the date style's
  ## `dateTimeFormats` glue.
  let d = dataFor(loc)
  let dp = if dateStyle == dtsNone: "" else: d.dateFormats[ord(dateStyle)]
  let tp = if timeStyle == dtsNone: "" else: d.timeFormats[ord(timeStyle)]
  if dp.len == 0: return tp
  if tp.len == 0: return dp
  d.dateTimeFormats[ord(dateStyle)].replace("{1}", dp).replace("{0}", tp)

proc pad(n, width: int): string =
  result = $n
  while result.len < width: result = "0" & result

proc widthOf(count: int): NameWidth =
  case count
  of 4: nwWide
  of 5: nwNarrow
  of 6: nwShort
  else: nwAbbreviated

proc formatPattern*(loc: Locale, dt: DateTime, pattern: string): string =
  ## Renders a CLDR date pattern (UTS #35 Part 4) for `dt`. Supports the
  ## fields of the Gregorian style patterns: G y M L d E c a h H K k m s.
  let d = dataFor(loc)
  let year = dt.year
  let month = ord(dt.month)            # 1..12
  let weekday = (ord(dt.weekday) + 1) mod 7   # sun = 0
  var i = 0
  while i < pattern.len:
    let c = pattern[i]
    if c == '\'':
      if i + 1 < pattern.len and pattern[i + 1] == '\'':
        result.add '\''; i += 2; continue
      var j = i + 1
      while j < pattern.len:
        if pattern[j] == '\'':
          if j + 1 < pattern.len and pattern[j + 1] == '\'':
            result.add '\''; j += 2; continue
          break
        result.add pattern[j]; inc j
      i = j + 1
      continue
    if c notin Letters:
      result.add c; inc i; continue
    var j = i
    while j < pattern.len and pattern[j] == c: inc j
    let n = j - i
    case c
    of 'G':
      result.add d.eras[widthOf(if n <= 3: 3 else: n)][if year > 0: 1 else: 0]
    of 'y':
      let y = if year > 0: year else: 1 - year
      result.add(if n == 2: pad(y mod 100, 2) else: pad(y, n))
    of 'M', 'L':
      let ctx = if c == 'M': ncFormat else: ncStandalone
      if n <= 2: result.add pad(month, n)
      else: result.add d.months[ctx][widthOf(n)][month - 1]
    of 'd': result.add pad(dt.monthday, n)
    of 'E', 'c':
      let ctx = if c == 'E': ncFormat else: ncStandalone
      if c == 'c' and n <= 2:
        raise newException(DateFormatError, "numeric weekday field: " & pattern)
      result.add d.days[ctx][widthOf(if n <= 3: 3 else: n)][weekday]
    of 'a':
      result.add d.dayPeriods[ncFormat][widthOf(if n <= 3: 3 else: n)][
        if dt.hour < 12: 0 else: 1]
    of 'h':
      let h = dt.hour mod 12
      result.add pad(if h == 0: 12 else: h, n)
    of 'H': result.add pad(dt.hour, n)
    of 'K': result.add pad(dt.hour mod 12, n)
    of 'k': result.add pad(if dt.hour == 0: 24 else: dt.hour, n)
    of 'm': result.add pad(dt.minute, n)
    of 's': result.add pad(dt.second, n)
    else:
      raise newException(DateFormatError,
        "unsupported date field '" & c & "' in " & pattern)
    i = j

proc formatDate*(loc: Locale, dt: DateTime, dateStyle = dtsMedium,
                 timeStyle = dtsNone): string =
  ## `dateStyle` and `timeStyle` as `Intl.DateTimeFormat` and MessageFormat
  ## 2's `:datetime` take them; at least one is not `dtsNone`.
  formatPattern(loc, dt, datePattern(loc, dateStyle, timeStyle))
