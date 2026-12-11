## isonim/server/context.nim
##
## The request context: what a server function, a route handler and a
## renderer know about the request they serve.
##
## ```nim
## proc likePost(ctx: RequestContext; postId: int): Future[int] {.server.} =
##   if ctx.session.isNil: raise newException(ValueError, "signed out")
##   ...
## ```
##
## A `RequestContext` holds
##
## * `request`: the `SsrRequest` (method, path, query, headers, cookies,
##   `Host`, client address, body), the same object renderers receive;
## * `response`: the `SsrResponse` the handler may shape (status, headers,
##   cookies, redirect) before the server sends it;
## * `session`: the caller's session, as the application's session resolver
##   found it (nil when there is none);
## * `csrf`: the result of the CSRF verification the server ran before the
##   handler (`cvVerified`, `cvSafeMethod`, `cvExempt`, or why it failed);
## * `clientContext`: the `Isonim-Context` header the generated client
##   sent, and `clientAfter`, its `Isonim-After` (URL-Schema.md §5.4): both
##   are client hints that grant nothing (policy.nim, "UNTRUSTED");
## * `pathParams`: the parameters the route pattern matched;
## * `bodyWriter`: the server's response body writer (`ResponseBody`), when
##   the server streams (nil otherwise), and `hydration`: whether the
##   server enables the hydration bootstrap.  The route manifest's streaming
##   pages write through them (isonim-routing-server-functions.md,
##   "Streaming Pages").
##
## The application plugs in what only it can know through `serverHooks`:
## how to find the session of a request, how to verify a signed request,
## the instance's current incarnation and the origins it serves.
##
## On the JS target `RequestContext` is an empty placeholder, so a server
## function keeps one signature on both targets: the browser stub ignores
## the context argument (pass `nil`), the server fills it.

import policy
export policy
# CSRF tokens are compared with this helper; re-exported for existing callers.
import constant_time
export constant_time

when defined(js):
  type
    RequestContext* = ref object
      ## The browser has no server request context; server-function stubs
      ## accept one (usually `nil`) and ignore it.

else:
  import std/[asyncdispatch, strutils, sysrand, base64, json]
  import request, response
  from response_body import ResponseBody
  export request, response
  # response_body is deliberately not exported: a server that keeps its own
  # `ResponseBody` name in scope (ngx-isonim up to `0b84ef3`; later ones
  # re-export this one) would otherwise see two, and under
  # -d:useFaststreams it also exports faststreams' outputs, whose `Page`
  # clashes with the route manifest's.  Import isonim/server/response_body to write to
  # `ctx.bodyWriter`.

  type
    Session* = ref object of RootObj
      ## A signed-in session, as the application's resolver returns it.
      ## Applications subclass it to carry their own fields.
      subject*: string     ## who: the user or account identifier
      staff*: bool         ## may use `aStaff` routes
      admin*: bool         ## may use `aAdmin` (and `aStaff`) routes
      csrfToken*: string   ## the token `csrfSession` requests must carry
                           ## (isonim-auth.md §2.5: derived from the session)

    CsrfVerdict* = enum
      cvNotChecked = "not-checked"   ## the server did not check (yet)
      cvSafeMethod = "safe-method"   ## GET / HEAD / OPTIONS: nothing to check
      cvVerified = "verified"        ## token, Origin and Sec-Fetch-Site good
      cvExempt = "exempt"            ## a §2.5 exemption
      cvBadOrigin = "bad-origin"     ## Origin missing or foreign
      cvBadFetchSite = "bad-fetch-site"  ## Sec-Fetch-Site missing or cross-site
      cvMissingToken = "missing-token"   ## no X-CSRF-Token / _csrf, or no
                                         ## anonymous CSRF cookie
      cvBadToken = "bad-token"       ## the token does not match
      cvNoSession = "no-session"     ## csrfSession without a session
      cvPolicyBinding = "policy-binding"
        ## an exemption bound to signature authentication
        ## (`signatureBoundExemptions`) on a route whose auth is not
        ## `aSignature` (`csrfBindingRefused`): refused on every request
      cvNoSignature = "no-signature"
        ## an exemption bound to signature authentication on a request whose
        ## signature `checkAuth` did not accept (`signatureVerified`)

    PageVariant* = enum
      ## The representation of a route-manifest page a request gets
      ## (isonim-routing-server-functions.md, "JSON Variants of a Page").
      pvHtml        ## the page's HTML with its data embedded
      pvJsonSuffix  ## `Page.data` as JSON: the last path parameter ended
                    ## in `.json` (removed before decoding and the hook)
      pvJsonAccept  ## `Page.data` as JSON: `Accept` preferred it

    RouteNotFound* = object of CatchableError
      ## Raised by a route handler (or the canonicalization hook) whose
      ## target is gone or no longer visible; the dispatch answers it as the
      ## hook's `coNotFound` (404, nothing the hook or handler set is kept).

    ClientContextHeader* = object
      ## The parsed `Isonim-Context: <incarnation_id>:<account_generation>`.
      present*: bool        ## the header was sent
      valid*: bool          ## and parsed
      incarnationId*: string
      accountGeneration*: int

    ClientAfterHeader* = object
      ## The parsed `Isonim-After: <cell_id>:<lsn>`, the newest commit
      ## position the client received. A hint for reads (wait for, or read
      ## from a node that has replayed, this position); it authorizes
      ## nothing, and a malformed one is ignored (`valid` false).
      present*: bool        ## the header was sent
      valid*: bool          ## and parsed
      cellId*: string
      lsn*: string          ## PostgreSQL's `pg_lsn` text, `<hex>/<hex>`

    RequestContext* = ref object
      request*: SsrRequest
      response*: SsrResponse
      session*: Session
      sessionResolved*: bool
      csrf*: CsrfVerdict
      clientContext*: ClientContextHeader
      clientAfter*: ClientAfterHeader
      pathParams*: seq[(string, string)]
      responseBody*: string
        ## The body a handler produced (`write`, `respondJson`); the server
        ## sends it after the handler's future completes.
      failure*: ref CatchableError
        ## What a handler raised, when the server answered 500 for it; the
        ## server logs it.
      pageVariant*: PageVariant
        ## Which representation of a page the dispatch answers with (always
        ## `pvHtml` outside pages with a JSON variant).
      cachePolicy: CachePolicy
        ## The cache policy of this response (`responseCachePolicy`): the
        ## entry's, or a stricter one `setCachePolicy` accepted.  The
        ## default, `cpPrivateNoStore`, is the strictest, so a context the
        ## route dispatch did not set up accepts no weakening either.
      cacheChoices: seq[CachePolicy]
        ## The policies `setCachePolicy` may pick: the entry's `cache` and
        ## its `cacheOverrides`.
      resolvedTraceparent: string
        ## Owned by this request, so repeated metadata rendering and server
        ## correlation use one value without retaining contexts globally.
      cachePolicyFixed: bool
        ## The response's headers were committed (a streaming page's first
        ## flush): `setCachePolicy` refuses every change from then on.
      writer: ResponseBody
        ## The server's body writer (`bodyWriter`, `setBodyWriter`).
      signatureAccepted: bool
        ## `checkAuth` with `aSignature` ran the application's verifier on
        ## this request and it accepted the signature (`signatureVerified`).
      hydration*: bool
        ## Whether the server enables the hydration bootstrap for this
        ## response (ngx-isonim: the location's `isonim_ssr_hydration`).  A
        ## streaming page writes `generateHydrationScript` when it is set.

    RequestHandler* = proc(ctx: RequestContext): Future[void]
      ## A server-side request handler: reads `ctx.request`, leaves the
      ## response (status, headers, body) in `ctx`.  ngx-isonim runs one at
      ## an `isonim_rpc` location (`registerAsyncApp`), and
      ## `routeManifest` generates one (`manifestApp`).

    SessionResolver* = proc(req: SsrRequest): Future[Session]
      ## Finds the session of a request (cookie, bearer token); nil when
      ## there is none.  Asynchronous, because it usually asks a database.

    SignatureVerifier* = proc(ctx: RequestContext; route: string): Future[bool]
      ## Verifies a signed request (`aSignature`) for the named route or
      ## server function.

    ErrorAnswer* = object
      ## How the dispatch answers an exception the application mapped
      ## (isonim-routing-server-functions.md, "Mapped Exceptions").
      status*: int       ## 400 to 599
      error*: string     ## the JSON body's `error`
      retryAfter*: int   ## seconds for `Retry-After`; 0 sends none

    ExceptionMapping* = object
      ## One entry of `serverHooks.mappedExceptions`, made by
      ## `mapException[E]`.  The type test is `of` on the exception object
      ## (so `E`'s subtypes match too), never a comparison of names: a type
      ## of the same name in another module is a different type, and a
      ## renamed type keeps its mapping.
      matches: proc(e: ref CatchableError): bool {.nimcall, raises: [].}
      answer*: ErrorAnswer

    ServerHooks* = object
      ## What the application tells the server.  Every field is optional.
      resolveSession*: SessionResolver
        ## Without one, no request has a session.
      verifySignature*: SignatureVerifier
        ## Without one, every `aSignature` request is refused (401).
      currentIncarnation*: proc(): string
        ## The instance's current incarnation id.  When set, a
        ## state-changing request whose `Isonim-Context` names another
        ## incarnation is refused with 409 `context_stale`.
      resolveIncarnation*: proc(ctx: RequestContext): Future[string]
        ## The same for a server of many instances: the current incarnation
        ## of the instance `ctx` is for, asynchronously (an application
        ## that reads it from its database).  It outranks
        ## `currentIncarnation`.  "" means the instance has no incarnation
        ## on record, and nothing is refused.
      allowedOrigins*: seq[string]
        ## The origins (`scheme://host[:port]`) state-changing requests may
        ## come from.  Empty: the origin's host must equal the request's
        ## `Host` header.
      onCachePolicyRefused*: proc(ctx: RequestContext;
                                  requested, kept: CachePolicy)
        ## Told of every `setCachePolicy` that was refused (a policy weaker
        ## than the response's, one the entry does not declare, or any
        ## change after the response was committed): `requested` was asked
        ## for, `kept` is what the response keeps.
      pageHeaders*: proc(ctx: RequestContext; route: string)
        ## The application's headers of a route-manifest page's HTML answer
        ## (`route` is the entry's name), e.g. `Content-Security-Policy`
        ## with `ctx.response.cspNonceSource`.  Runs before the response is
        ## committed and before the cache policy's headers are written, for
        ## streaming and `Page`-returning pages alike; never for a JSON
        ## variant, a redirect or an error.
      mappedExceptions*: seq[ExceptionMapping]
        ## The application's exceptions that are not server faults, each
        ## with the status the dispatch answers it with instead of `500`
        ## (`mapException[E]`): e.g. a refusal of the application's own
        ## admission limit, `503` with `Retry-After`.  Consulted in order,
        ## the first match wins, so a subtype is listed before its parent.
        ## Applies only while the response is not committed (`answerMapped`).

  var serverHooks* {.threadvar.}: ServerHooks
    ## The application's hooks.  Set once at startup (ngx-isonim: from the
    ## app module's registration proc).

  proc parseContextHeader*(value: string): ClientContextHeader =
    ## Parses `<incarnation_id>:<account_generation>`.
    result.present = true
    let colon = value.rfind(':')
    if colon <= 0:
      return
    try:
      result.accountGeneration = parseInt(value[colon + 1 .. ^1].strip())
      result.incarnationId = value[0 ..< colon].strip()
      result.valid = result.incarnationId.len > 0
    except ValueError:
      result.valid = false

  proc isLsnText*(s: string): bool =
    ## `s` is a `pg_lsn` in its text form: two hexadecimal numbers of 1 to 8
    ## digits around a `/` (https://www.postgresql.org/docs/current/datatype-pg-lsn.html).
    let slash = s.find('/')
    if slash < 1 or slash > 8 or s.len - slash - 1 < 1 or s.len - slash - 1 > 8:
      return false
    for i, c in s:
      if i != slash and c notin HexDigits: return false
    true

  proc parseAfterHeader*(value: string): ClientAfterHeader =
    ## Parses `<cell_id>:<lsn>` (the cell id is opaque, and holds no `:`).
    result.present = true
    let v = value.strip()
    let colon = v.rfind(':')
    if colon <= 0 or v.len > 200:
      return
    result.cellId = v[0 ..< colon]
    result.lsn = v[colon + 1 .. ^1]
    result.valid = ':' notin result.cellId and isLsnText(result.lsn)
    if not result.valid:
      result.cellId = ""
      result.lsn = ""

  proc newRequestContext*(req: SsrRequest;
                          resp: SsrResponse = nil): RequestContext =
    ## A context for `req`.  The session is not resolved yet
    ## (`resolveSession`), and CSRF is `cvNotChecked`.
    result = RequestContext(request: req,
                            response: if resp.isNil: newSsrResponse() else: resp,
                            csrf: cvNotChecked)
    if req.hasHeader(contextHeaderName):
      result.clientContext = parseContextHeader(req.header(contextHeaderName))
    if req.hasHeader(afterHeaderName):
      result.clientAfter = parseAfterHeader(req.header(afterHeaderName))

  proc bodyWriter*[C: RequestContext](ctx: C): ResponseBody =
    ## The server's response body writer for this request, nil when the
    ## server does not stream (check `isNil` first, as `PageStream` does).
    ## Its first `flush` commits the response.  A write or flush on the nil
    ## writer raises `ValueError` (response_body.nim), which the host
    ## answers as a handler error.
    ##
    ## Generic on purpose: a server that exports a `bodyWriter(ctx:
    ## RequestContext)` of its own outranks this one instead of making the
    ## call ambiguous.  ngx-isonim up to `0b84ef3` did (it kept the writer
    ## in a table keyed by the context); later revisions call
    ## `setBodyWriter`, and this keeps the older ones compiling against
    ## this IsoNim.
    ctx.writer

  proc setBodyWriter*(ctx: RequestContext; body: ResponseBody) =
    ## Used by the server before it runs the handler.
    ctx.writer = body

  proc resolveSession*(ctx: RequestContext): Future[void] {.async.} =
    ## Runs the application's session resolver once per request.
    if ctx.sessionResolved:
      return
    ctx.sessionResolved = true
    let resolver = serverHooks.resolveSession
    if resolver != nil:
      ctx.session = await resolver(ctx.request)

  proc canonicalTraceparent(value: string): string =
    # Parse only the standardized prefix of future versions. Unknown suffix
    # fields are ignored and must never be reflected into HTML.
    # https://www.w3.org/TR/trace-context/#traceparent-header
    if value.len < 55 or value[2] != '-': return ""
    for i in 0 .. 1:
      if value[i] notin {'0'..'9', 'a'..'f'}: return ""
    let version = value[0 .. 1]
    if version == "ff" or
        (version == "00" and value.len != 55) or
        (value.len > 55 and value[55] != '-'): return ""
    var traceNonzero, parentNonzero: bool
    for i in 3 .. 54:
      if i in [35, 52]:
        if value[i] != '-': return ""
      else:
        if value[i] notin {'0'..'9', 'a'..'f'}: return ""
        if i < 35 and value[i] != '0': traceNonzero = true
        if i > 35 and i < 52 and value[i] != '0': parentNonzero = true
    if not traceNonzero or not parentNonzero: return ""
    if version == "00": return value
    # Unknown flag bits are not interpreted or emitted when normalizing.
    "00" & value[2 .. 52] & (if value[54] in {'1', '3', '5', '7',
      '9', 'b', 'd', 'f'}: "01" else: "00")

  proc randomTraceId(byteCount: int): string =
    # sysrand raises on entropy failure. Retry only the forbidden all-zero
    # identifier, never substitute a clock, counter or ordinary PRNG.
    while true:
      let bytes = urandom(byteCount)
      var nonzero = false
      result = ""
      for b in bytes:
        nonzero = nonzero or b != 0
        result.add toHex(b, 2).toLowerAscii()
      if nonzero: return

  proc traceparent*(ctx: RequestContext): string =
    ## The request's stable version-00 trace context. One valid incoming
    ## header is forwarded; higher-version prefixes are normalized to 00.
    ## Absent, invalid, duplicate or forbidden-version headers
    ## mint a new context using OS entropy. This does not create a span or
    ## choose recording: new contexts carry unsampled flags `00`.
    if ctx.resolvedTraceparent.len == 0:
      var count = 0
      var incoming: string
      for (name, value) in ctx.request.headers:
        if cmpIgnoreCase(name, "traceparent") == 0:
          inc count
          incoming = value.strip(chars = {' ', '\t'})
      if count == 1:
        ctx.resolvedTraceparent = canonicalTraceparent(incoming)
      if ctx.resolvedTraceparent.len == 0:
        ctx.resolvedTraceparent = "00-" & randomTraceId(16) & "-" &
          randomTraceId(8) & "-00"
    ctx.resolvedTraceparent

  proc pathParam*(ctx: RequestContext; name: string; default = ""): string =
    for (k, v) in ctx.pathParams:
      if k == name:
        return v
    default

  # ------------------------------------------------------------------------
  # CSRF (isonim-auth.md §2.5)
  # ------------------------------------------------------------------------

  proc originAuthority(origin: string): string =
    ## `https://host:port` -> `host:port`; "" when it is not an origin.
    let sep = origin.find("://")
    if sep <= 0:
      return ""
    result = origin[sep + 3 .. ^1]
    if result.len == 0 or '/' in result:
      return ""

  proc originAllowed*(ctx: RequestContext): bool =
    ## Whether the request's `Origin` is one the instance serves.
    let origin = ctx.request.header("Origin")
    if origin.len == 0 or origin == "null":
      return false
    if serverHooks.allowedOrigins.len > 0:
      for o in serverHooks.allowedOrigins:
        if cmpIgnoreCase(o, origin) == 0:
          return true
      return false
    let authority = originAuthority(origin)
    authority.len > 0 and cmpIgnoreCase(authority, ctx.request.host) == 0

  proc requestCsrfToken*(ctx: RequestContext; formToken = ""): string =
    ## The token the request carries: the `X-CSRF-Token` header, else the
    ## `_csrf` form field.
    result = ctx.request.header(csrfHeaderName)
    if result.len == 0:
      result = formToken

  proc verifyCsrf*(ctx: RequestContext; auth: AuthPolicy; policy: CsrfPolicy;
                   formToken = ""): CsrfVerdict =
    ## Checks a request to a route whose policies are `auth` and `policy`,
    ## and records the verdict in `ctx.csrf`.  On a state-changing request:
    ## `Origin` must be one the instance serves, `Sec-Fetch-Site` must be
    ## `same-origin` or `same-site`, and the token (header or `_csrf` field)
    ## must equal the session's token (`csrfSession`) or the anonymous CSRF
    ## cookie (`csrfAnon`), compared in constant time.  Call
    ## `resolveSession` first.
    ##
    ## `auth` is the route's authentication policy.  An exemption bound to
    ## signature authentication (`signatureBoundExemptions`) stands in for
    ## the token only on a route whose `auth` is `aSignature`, and only once
    ## the request's own signature has taken its place: `checkAuth(aSignature,
    ## route)` accepted it (`signatureVerified`), as `enforcePolicies` runs
    ## it first.  With any other `auth` the pair is `cvPolicyBinding`, a
    ## refusal, whatever the request's method, as `enforcePolicies` refuses
    ## it (`csrfBindingRefused`); a write whose signature was not accepted
    ## is `cvNoSignature`, a refusal too.
    result =
      if csrfBindingRefused(auth, policy): cvPolicyBinding
      elif not isStateChanging(ctx.request.httpMethod): cvSafeMethod
      elif policy.kind == ckExempt:
        if policy.exemption in signatureBoundExemptions and not ctx.signatureAccepted:
          cvNoSignature
        else:
          cvExempt
      elif policy.kind == ckNone: cvMissingToken
      elif not ctx.originAllowed(): cvBadOrigin
      elif ctx.request.header("Sec-Fetch-Site") notin ["same-origin", "same-site"]:
        cvBadFetchSite
      else:
        let token = ctx.requestCsrfToken(formToken)
        if policy.kind == ckSession:
          if ctx.session.isNil or ctx.session.csrfToken.len == 0: cvNoSession
          elif token.len == 0: cvMissingToken
          elif constantTimeEquals(token, ctx.session.csrfToken): cvVerified
          else: cvBadToken
        else:
          let cookie = ctx.request.cookie(anonCsrfCookieName)
          if token.len == 0 or cookie.len == 0: cvMissingToken
          elif constantTimeEquals(token, cookie): cvVerified
          else: cvBadToken
    ctx.csrf = result

  proc verifyCsrf*(ctx: RequestContext; policy: CsrfPolicy;
                   formToken = ""): CsrfVerdict
      {.error: "verifyCsrf needs the route's AuthPolicy: verifyCsrf(ctx, auth, policy, formToken)".}
    # The form without the route's `auth`, refused at compile time: it
    # cannot tell whether a signature-bound exemption is valid, and it used
    # to call one exempt on any route.

  proc csrfPassed*(v: CsrfVerdict): bool =
    v in {cvSafeMethod, cvVerified, cvExempt}

  proc anonCsrfToken*(ctx: RequestContext): string =
    ## The anonymous CSRF token of this visitor: the `__Host-Anon-CSRF`
    ## cookie, issued now (256 random bits, HttpOnly, SameSite=Lax, Secure)
    ## if the request has none.  Render it into the page (meta tag or
    ## `_csrf` field); it is never readable from script.
    result = ctx.request.cookie(anonCsrfCookieName)
    if result.len == 0:
      result = base64.encode(urandom(32), safe = true).strip(
        leading = false, chars = {'='})
      ctx.response.setCookie(anonCsrfCookieName, result, CookieOptions(
        path: "/", secure: true, httpOnly: true, sameSite: sameSiteLax))
      # Later reads in this request see the cookie too.
      ctx.request.cookies.add((anonCsrfCookieName, result))

  proc csrfTokenFor*(ctx: RequestContext): string =
    ## The token the page should carry: the session's, else the anonymous
    ## one.
    if ctx.session != nil and ctx.session.csrfToken.len > 0:
      ctx.session.csrfToken
    else:
      ctx.anonCsrfToken()

  # ------------------------------------------------------------------------
  # Authentication
  # ------------------------------------------------------------------------

  proc checkAuth*(ctx: RequestContext; policy: AuthPolicy;
                  route: string): Future[int] {.async.} =
    ## 0 when the request may proceed under `policy`, otherwise the status
    ## to refuse it with: 401 (no session, bad signature) or 403 (a session
    ## without the role).
    case policy
    of aPublic:
      return 0
    of aOptional:
      await ctx.resolveSession()
      return 0
    of aSession, aStaff, aAdmin:
      await ctx.resolveSession()
      if ctx.session.isNil:
        return 401
      if policy == aStaff and not (ctx.session.staff or ctx.session.admin):
        return 403
      if policy == aAdmin and not ctx.session.admin:
        return 403
      return 0
    of aSignature:
      # Recorded for `verifyCsrf`: a signature-bound exemption passes only
      # on a request whose signature was accepted here.
      ctx.signatureAccepted = false
      let verifier = serverHooks.verifySignature
      if verifier.isNil:
        return 401
      ctx.signatureAccepted = await verifier(ctx, route)
      return (if ctx.signatureAccepted: 0 else: 401)

  proc signatureVerified*(ctx: RequestContext): bool =
    ## Whether `checkAuth(aSignature, route)` accepted this request's
    ## signature (the application's `serverHooks.verifySignature` said yes;
    ## a later refusal takes it back).  A signature-bound CSRF exemption
    ## passes `verifyCsrf` only then.
    ctx.signatureAccepted

  # ------------------------------------------------------------------------
  # Client context (URL-Schema.md §5.4)
  # ------------------------------------------------------------------------

  proc contextIsStale*(ctx: RequestContext): bool =
    ## A state-changing request whose `Isonim-Context` names an
    ## incarnation other than the instance's current one
    ## (`serverHooks.currentIncarnation`).
    let current = serverHooks.currentIncarnation
    current != nil and isStateChanging(ctx.request.httpMethod) and
      ctx.clientContext.present and
      (not ctx.clientContext.valid or ctx.clientContext.incarnationId != current())

  proc contextIsStaleAsync*(ctx: RequestContext): Future[bool] {.async.} =
    ## `contextIsStale`, through `serverHooks.resolveIncarnation` when the
    ## application set it (the incarnation of the request's own instance).
    let resolve = serverHooks.resolveIncarnation
    if resolve == nil:
      return ctx.contextIsStale()
    if not isStateChanging(ctx.request.httpMethod) or not ctx.clientContext.present:
      return false
    let current = await resolve(ctx)
    if current.len == 0:
      return false
    return not ctx.clientContext.valid or ctx.clientContext.incarnationId != current

  proc setCommitPosition*(ctx: RequestContext; cellId, lsn: string) =
    ## A successful write's commit position on its response
    ## (`commitHeaderName`), which the generated client sends back as
    ## `Isonim-After`. Nothing is set for an empty or malformed position.
    if cellId.len > 0 and ':' notin cellId and isLsnText(lsn):
      ctx.response.setHeader(commitHeaderName, cellId & ":" & lsn)

  proc echoContextHeader*(ctx: RequestContext) =
    if ctx.request.hasHeader(contextHeaderName):
      ctx.response.setHeader(contextHeaderName,
                             ctx.request.header(contextHeaderName))

  proc isNoJsFormSubmission*(ctx: RequestContext): bool =
    ## A form the browser submitted by itself: a form-encoded `POST` that
    ## carries no `Isonim-Context` (generated clients always send it).
    ctx.request.httpMethod == "POST" and
      not ctx.request.hasHeader(contextHeaderName) and
      ctx.request.mediaType in ["application/x-www-form-urlencoded",
                                "multipart/form-data"]

  # ------------------------------------------------------------------------
  # The response's cache policy and representation
  # (isonim-routing-server-functions.md, "Per-Response Cache Policy",
  # "JSON Variants of a Page" and "Not Found")
  # ------------------------------------------------------------------------

  proc beginCachePolicy*(ctx: RequestContext; entry: CachePolicy;
                         overrides: openArray[CachePolicy]) =
    ## Called by the route dispatch before the hook and the handler run:
    ## the response starts with the entry's policy, and may be given one of
    ## `overrides` (each at least as strict as `entry`; the manifest checks
    ## that at compile time).
    ctx.cachePolicy = entry
    ctx.cacheChoices = @[entry]
    for p in overrides:
      if p notin ctx.cacheChoices:
        ctx.cacheChoices.add p

  proc responseCachePolicy*(ctx: RequestContext): CachePolicy =
    ## The cache policy the dispatch writes on this response.
    ctx.cachePolicy

  proc fixCachePolicy*(ctx: RequestContext) =
    ## Called by the route dispatch at a streaming page's commit point: the
    ## policy's headers are on their way, so `setCachePolicy` refuses every
    ## later change.
    ctx.cachePolicyFixed = true

  proc setCachePolicy*(ctx: RequestContext; policy: CachePolicy): bool =
    ## Gives this response `policy` instead of the entry's.  Accepted (true)
    ## when `policy` is at least as strict as the response's current policy
    ## and is the entry's `cache` or one of its `cacheOverrides`, and the
    ## response is not committed yet.  Refused (false) otherwise: the
    ## response keeps its current policy and the refusal goes to
    ## `serverHooks.onCachePolicyRefused`.  So a response can only be made
    ## stricter, never weaker, and never once its headers are sent (a
    ## streaming page after its first flush).
    let committed = ctx.cachePolicyFixed or ctx.response.committed
    if committed:
      discard  # the headers are sent: refused below
    elif isAtLeastAsStrict(policy, ctx.cachePolicy) and policy in ctx.cacheChoices:
      ctx.cachePolicy = policy
      return true
    let report = serverHooks.onCachePolicyRefused
    if report != nil:
      report(ctx, policy, ctx.cachePolicy)
    false

  proc routeNotFound*() {.noreturn.} =
    ## Raises `RouteNotFound`: the handler's target is gone or no longer
    ## visible, and the dispatch answers 404 exactly as for the
    ## canonicalization hook's `coNotFound`.
    raise newException(RouteNotFound, "not found")

  proc keepPageVariant*(ctx: RequestContext; location: string): string =
    ## `location` with `.json` appended to its path (before any `?` or `#`)
    ## when this request named the JSON variant by its suffix: the
    ## canonicalization hook builds its redirect with it, so the variant
    ## survives the redirect.  Unchanged for any other request.
    if ctx.pageVariant != pvJsonSuffix:
      return location
    var cut = location.len
    for i, c in location:
      if c in {'?', '#'}:
        cut = i
        break
    location[0 ..< cut] & ".json" & location[cut .. ^1]

  # ------------------------------------------------------------------------
  # The response body
  # ------------------------------------------------------------------------

  proc write*(ctx: RequestContext; data: string) =
    ctx.responseBody.add data

  proc respondJson*(ctx: RequestContext; status: int; body: string) =
    ## Sets the status and `application/json`, replaces the body.
    ctx.response.status = status
    ctx.response.contentType = "application/json"
    ctx.responseBody = body

  proc respondError*(ctx: RequestContext; status: int; error: string;
                     detail = "") =
    ## An error the server produced before (or instead of) the handler:
    ## `{"error": ..., "detail": ...}` with `Cache-Control: private,
    ## no-store`.
    var body = "{\"error\":" & escapeJson(error)
    if detail.len > 0:
      body.add ",\"detail\":" & escapeJson(detail)
    body.add "}"
    ctx.response.setHeader("Cache-Control", errorCacheControl)
    ctx.respondJson(status, body)

  proc applyCachePolicy*(ctx: RequestContext; policy: CachePolicy) =
    ## Writes the headers of `policy` on the response.
    for (k, v) in cacheHeaders(policy):
      ctx.response.setHeader(k, v)

  # ------------------------------------------------------------------------
  # Mapped exceptions (isonim-routing-server-functions.md, "Mapped
  # Exceptions")
  # ------------------------------------------------------------------------

  proc mapException*[E: CatchableError](status: int; error: string;
                                        retryAfter = 0): ExceptionMapping =
    ## An entry of `serverHooks.mappedExceptions`: an exception of type `E`
    ## (or a subtype) that reaches the dispatch before the response is
    ## committed is answered `status` with `{"error": error}`,
    ## `Cache-Control: private, no-store` and, when `retryAfter` > 0,
    ## `Retry-After: <retryAfter>`, instead of `500`.
    ##
    ## ```nim
    ## serverHooks.mappedExceptions = @[
    ##   mapException[AdmissionRefused](503, "unavailable", retryAfter = 1)]
    ## ```
    ##
    ## Refused at compile time: `CatchableError` itself (a catch-all would
    ## answer every programming error as something other than a server
    ## fault) and `RouteNotFound` or its subtypes (its answer is the fixed
    ## 404 of "Not Found").  Raises `ValueError` for a status outside 400 to
    ## 599, an empty `error` or a negative `retryAfter`: a mapping that
    ## would answer a success or a redirect is a startup error, never a
    ## response.
    when RouteNotFound is E:
      {.error: "mapException: " & $E & " would also map RouteNotFound, " &
               "whose answer is the dispatch's 404; map a specific type".}
    elif E is RouteNotFound:
      {.error: "mapException: " & $E & " is a RouteNotFound, whose answer " &
               "is the dispatch's 404".}
    if status notin 400 .. 599:
      raise newException(ValueError, "mapException[" & $E & "]: status " &
        $status & " is not an error status (400 to 599)")
    if error.len == 0:
      raise newException(ValueError, "mapException[" & $E & "]: empty error")
    if retryAfter < 0:
      raise newException(ValueError, "mapException[" & $E &
        "]: negative retryAfter " & $retryAfter)
    proc matches(e: ref CatchableError): bool {.nimcall, raises: [].} =
      e of (ref E)
    ExceptionMapping(matches: matches, answer: ErrorAnswer(
      status: status, error: error, retryAfter: retryAfter))

  proc mappedAnswer*(e: ref CatchableError;
                     answer: var ErrorAnswer): bool =
    ## Whether the application mapped `e`'s type
    ## (`serverHooks.mappedExceptions`, the first match); its answer in
    ## `answer`.
    if e.isNil:
      return false
    for m in serverHooks.mappedExceptions:
      if m.matches != nil and m.matches(e):
        answer = m.answer
        return true
    false

  proc responseIsCommitted*(ctx: RequestContext): bool =
    ## Whether the response's status and headers are on their way: the
    ## response was committed, or a streaming page's commit point fixed its
    ## headers.
    ctx.cachePolicyFixed or ctx.response.committed

  proc answerMapped*(ctx: RequestContext; e: ref CatchableError;
                     before: ResponseSnapshot): bool =
    ## Answers `e` with its mapped status when the application mapped its
    ## type and the response is not committed yet: the response is put back
    ## to `before` (nothing the hook or the handler set is kept, as for
    ## "Not Found"), then the pipeline's error with `Cache-Control: private,
    ## no-store` and the mapping's `Retry-After`.  The exception is not kept
    ## on `ctx.failure`: a mapped exception is not a server fault.  False
    ## (the response untouched) when `e` is not mapped or the response is
    ## committed: after the commit point no status can be answered, and the
    ## caller lets the exception propagate as before.
    var answer: ErrorAnswer
    if ctx.responseIsCommitted() or not mappedAnswer(e, answer):
      return false
    ctx.response.restore(before)
    ctx.responseBody.setLen(0)
    ctx.respondError(answer.status, answer.error)
    if answer.retryAfter > 0:
      ctx.response.setHeader("Retry-After", $answer.retryAfter)
    true
