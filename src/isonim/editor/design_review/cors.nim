## Cross-origin access to the review daemon (SEC-972).
##
## The daemon serves no page of its own. Its clients are the editor's front
## proxies, which call it server-side and forward no `Origin`, command-line
## tools, which send none, and the pages a deployment names in
## `$ISONIM_REVIEW_ALLOWED_ORIGINS`: exact origins (`http://127.0.0.1:8091`),
## separated by spaces or commas, none by default. So:
##
## * A request with no `Origin` gets no CORS headers and is served.
## * A request whose single `Origin` is exactly one of the allowed origins is
##   served, and its responses (preflight, JSON, PNG, SSE) name that origin in
##   `Access-Control-Allow-Origin`, with `Vary: Origin`. Never `*`.
## * Any other request carrying `Origin` (a foreign one, `null`, an empty
##   one, a comma list) is refused with `403` before any route runs, and its
##   reply carries no CORS header. (`asynchttpserver` keeps the last of
##   repeated `Origin` lines; a browser sends one.)
##
## `*`, `null` and anything that is not `scheme://host[:port]` are not
## accepted as allowed origins; the comparison is exact.

import std/[asynchttpserver, os, strutils]

const
  AllowedOriginsEnv* = "ISONIM_REVIEW_ALLOWED_ORIGINS"
  CorsAllowMethods = "GET, POST, OPTIONS"
  CorsAllowHeaders = "Content-Type, X-IsoNim-Control"

proc isOrigin(value: string): bool =
  ## `scheme://host[:port]`, lower-case scheme, no path, query or fragment.
  let sep = value.find("://")
  if sep <= 0: return false
  let scheme = value[0 ..< sep]
  let rest = value[sep + 3 .. ^1]
  if scheme notin ["http", "https"]: return false
  if rest.len == 0: return false
  for c in rest:
    if c in {'/', '?', '#', '@', ' ', '\t', ',', '*'}: return false
  true

proc allowedOrigins*(): seq[string] {.gcsafe.} =
  ## The origins `$ISONIM_REVIEW_ALLOWED_ORIGINS` names, malformed entries
  ## (`*` and `null` included) dropped. Read at each call, so a test or a
  ## supervisor sets it in the daemon's environment.
  {.cast(gcsafe).}:
    for entry in getEnv(AllowedOriginsEnv).replace(',', ' ').splitWhitespace():
      if isOrigin(entry) and entry notin result:
        result.add entry

proc requestOrigins(req: Request): seq[string] =
  if req.headers.isNil or not req.headers.hasKey("Origin"):
    return @[]
  result = seq[string](req.headers.getOrDefault("Origin"))

proc grantedOrigin*(req: Request): string {.gcsafe.} =
  ## The allowed origin `req` comes from, or "" (no `Origin`, or a refused
  ## one).
  let origins = requestOrigins(req)
  if origins.len == 1 and origins[0] in allowedOrigins():
    result = origins[0]

proc originRefused*(req: Request): bool {.gcsafe.} =
  ## Whether `req` carries an `Origin` that is not exactly one allowed
  ## origin. Such a request is answered `403` and nothing else.
  let origins = requestOrigins(req)
  origins.len > 0 and grantedOrigin(req).len == 0

proc corsHeaders*(req: Request): seq[(string, string)] {.gcsafe.} =
  ## The CORS response headers for `req`: none unless it comes from an
  ## allowed origin, which is then named exactly.
  let origin = grantedOrigin(req)
  if origin.len == 0: return @[]
  @[("Access-Control-Allow-Origin", origin),
    ("Vary", "Origin"),
    ("Access-Control-Allow-Methods", CorsAllowMethods),
    ("Access-Control-Allow-Headers", CorsAllowHeaders)]

proc corsHeaderLines*(req: Request): string {.gcsafe.} =
  ## `corsHeaders` as raw header lines, for the hand-written SSE preludes.
  for (name, value) in corsHeaders(req):
    result.add name & ": " & value & "\c\L"

proc withCors*(req: Request; headers: openArray[(string, string)]): HttpHeaders {.gcsafe.} =
  ## `headers` plus `corsHeaders(req)`.
  var all = @headers
  all.add corsHeaders(req)
  newHttpHeaders(all)
