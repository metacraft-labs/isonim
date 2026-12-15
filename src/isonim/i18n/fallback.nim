## The fallback chain: the locale, its CLDR parents, then the source locale.
## Fallback is per message: a localiser walks the chain for each message, so
## a half-translated catalog shows what it has and falls back for the rest.

import std/options
import ./locale

export locale

proc fallbackChain*(l: Locale, available: openArray[Locale] = [],
                    source = sourceLocale): seq[Locale] =
  ## `pt-BR` → `pt` → `en`; `zh-Hans` → `zh` → `en`; `zh-Hant` → `en`,
  ## never Simplified Chinese (CLDR's `parentLocales` gives `zh-Hant` the
  ## root). With `available`, only available locales are kept; the source
  ## locale always ends the chain. A pseudo-locale (`en-XA`, `ar-XB`) is
  ## generated from the source catalog, so it falls back to the source
  ## locale directly: `ar-XB` must never show an Arabic catalog.
  template keep(x: Locale): bool =
    available.len == 0 or x in available
  if isPseudo(l):
    if keep(l): result.add l
  else:
    var cur = l
    var guard = 0
    while ($cur).len > 0 and guard < 16:
      if keep(cur) and cur notin result: result.add cur
      cur = parent(cur)
      inc guard
  if source notin result: result.add source

proc resolveAlongChain*[T](chain: openArray[Locale],
                           lookup: proc (loc: Locale): Option[T]):
                          Option[(Locale, T)] =
  ## The first locale of `chain` for which `lookup` has an entry, with the
  ## entry: one message's per-message fallback.
  for loc in chain:
    let r = lookup(loc)
    if r.isSome: return some((loc, r.get))
  none((Locale, T))
