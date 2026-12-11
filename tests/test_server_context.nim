## The request context and the policies it enforces
## (isonim/server/context.nim, policy.nim and constant_time.nim), called
## directly rather than through `dispatchRpc`: the parsers of the client
## hints, session resolution, CSRF verification, authentication, the client
## context check, the per-response cache policy, the JSON variant's
## redirects and the mapped exceptions, each checked against the behaviour
## its doc comment promises.

import std/[unittest, asyncdispatch, strutils]
import isonim/server/[context, policy, constant_time]

const host = "forum.test"

proc ctxOf(httpMethod = "POST"; headers: seq[(string, string)] = @[];
           cookies = ""): RequestContext =
  var h = @[("Host", host)] & headers
  if cookies.len > 0: h.add(("Cookie", cookies))
  newRequestContext(newSsrRequest(httpMethod, "/x", "/x", "", h, "127.0.0.1"))

proc browserPost(token = "tok"; cookies = "";
                 extra: seq[(string, string)] = @[]): RequestContext =
  ctxOf("POST", @[("Origin", "https://" & host), ("Sec-Fetch-Site", "same-origin"),
                  (csrfHeaderName, token)] & extra, cookies)

suite "policy.nim":
  test "OPTIONS, like GET and HEAD, changes no state":
    check not isStateChanging("GET")
    check not isStateChanging("HEAD")
    check not isStateChanging("OPTIONS")
    check isStateChanging("POST") and isStateChanging("PUT") and isStateChanging("DELETE")

  test "cpPrivateRevalidate keys the response by the credentials (Vary)":
    check cacheHeaders(cpPrivateRevalidate) == @[
      ("Cache-Control", "private, no-cache, must-revalidate"),
      ("Vary", "Cookie, Authorization, Accept-Language, Accept-Encoding")]
    check cacheHeaders(cpNone).len == 0

  test "cacheControl is each policy's Cache-Control value":
    check cacheControl(cpPrivateNoStore) == "private, no-cache, no-store, must-revalidate"
    check cacheControl(cpPrivateRevalidate) == "private, no-cache, must-revalidate"
    check cacheControl(cpMediaRevalidate) == "private, no-cache, must-revalidate"
    check cacheControl(cpImmutable) == "public, max-age=31536000, immutable"
    check cacheControl(cpNone) == ""

  test "the strictness order: no-store > revalidate > media > none > immutable":
    let order = [cpImmutable, cpNone, cpMediaRevalidate, cpPrivateRevalidate,
                 cpPrivateNoStore]
    for i, a in order:
      for j, b in order:
        check isAtLeastAsStrict(a, b) == (i >= j)

  test "a signature-bound exemption needs aSignature; csp-report does not":
    check csrfBindingRefused(aPublic, csrfExempt("billing-webhook"))
    check not csrfBindingRefused(aSignature, csrfExempt("billing-webhook"))
    check not csrfBindingRefused(aPublic, csrfExempt("csp-report"))
    check not csrfBindingRefused(aPublic, csrfSession)

suite "constant_time.nim":
  test "equal only when every byte and the length are equal":
    check constantTimeEquals("", "")
    check constantTimeEquals("abc", "abc")
    check not constantTimeEquals("abc", "abd")      # the last byte
    check not constantTimeEquals("abc", "xbc")      # the first byte
    check not constantTimeEquals("abc", "abcd")     # a prefix
    check not constantTimeEquals("abcd", "abc")
    check not constantTimeEquals("", "a")

suite "context.nim: the client hints":
  test "Isonim-Context: the generation follows the last colon":
    let c = parseContextHeader("inc:with:colons:7")
    check c.present and c.valid
    check c.incarnationId == "inc:with:colons"
    check c.accountGeneration == 7
    check not parseContextHeader("garbage").valid
    check not parseContextHeader("inc:x").valid

  test "Isonim-After: an lsn has 1 to 8 hex digits on each side of the slash":
    check isLsnText("0/1") and isLsnText("FFFFFFFF/ffffffff")
    check not isLsnText("123456789/1")
    check not isLsnText("1/123456789")
    check not isLsnText("0/1G") and not isLsnText("G/1") and not isLsnText("0/-1")
    check not isLsnText("/1") and not isLsnText("1/")

  test "Isonim-After: at most 200 characters, and the cell id holds no colon":
    let cell = repeat('c', 200 - "c:0/1".len + 1)
    check parseAfterHeader(cell & ":0/1").valid           # exactly 200
    check not parseAfterHeader("c" & cell & ":0/1").valid # 201
    let bad = parseAfterHeader("a:b:0/1")
    check bad.present and not bad.valid and bad.cellId == "" and bad.lsn == ""

  test "a commit position is set only for a cell id without a colon":
    let c = ctxOf()
    c.setCommitPosition("a:b", "0/1")
    check c.response.header(commitHeaderName) == ""
    c.setCommitPosition("", "0/1")
    check c.response.header(commitHeaderName) == ""
    c.setCommitPosition("cell", "0/1")
    check c.response.header(commitHeaderName) == "cell:0/1"

  test "traceparent: duplicate headers are discarded, one valid header is kept":
    const tp = "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"
    check ctxOf("GET", @[("traceparent", tp)]).traceparent == tp
    let dup = ctxOf("GET", @[("traceparent", tp), ("Traceparent", tp)]).traceparent
    check dup != tp
    check dup.len == 55 and dup.startsWith("00-") and dup.endsWith("-00")

  test "pathParam: the matched value, else the default":
    let c = ctxOf()
    c.pathParams = @[("id", "42")]
    check c.pathParam("id") == "42"
    check c.pathParam("slug", "none") == "none"
    check c.pathParam("slug") == ""

suite "context.nim: sessions and authentication":
  var calls = 0
  setup:
    calls = 0
    serverHooks = ServerHooks(resolveSession:
      proc(req: SsrRequest): Future[Session] {.async.} =
        inc calls
        case req.cookie("sid")
        of "user": return Session(subject: "user", csrfToken: "tok")
        of "staff": return Session(subject: "staff", staff: true, csrfToken: "tok")
        of "admin": return Session(subject: "admin", admin: true, csrfToken: "tok")
        of "tokenless": return Session(subject: "t")
        else: return nil)
  teardown:
    serverHooks = ServerHooks()

  test "the resolver runs once per request":
    let c = ctxOf(cookies = "sid=user")
    waitFor c.resolveSession()
    waitFor c.resolveSession()
    check calls == 1
    check c.session.subject == "user"

  test "aPublic does not even resolve the session; aOptional does":
    let pub = ctxOf(cookies = "sid=user")
    check waitFor(pub.checkAuth(aPublic, "r")) == 0
    check calls == 0 and pub.session.isNil
    let opt = ctxOf(cookies = "sid=user")
    check waitFor(opt.checkAuth(aOptional, "r")) == 0
    check calls == 1 and opt.session.subject == "user"
    check waitFor(ctxOf().checkAuth(aOptional, "r")) == 0

  test "an admin may use aStaff routes; a plain session may not":
    check waitFor(ctxOf(cookies = "sid=admin").checkAuth(aStaff, "r")) == 0
    check waitFor(ctxOf(cookies = "sid=staff").checkAuth(aStaff, "r")) == 0
    check waitFor(ctxOf(cookies = "sid=user").checkAuth(aStaff, "r")) == 403
    check waitFor(ctxOf(cookies = "sid=staff").checkAuth(aAdmin, "r")) == 403
    check waitFor(ctxOf().checkAuth(aStaff, "r")) == 401

suite "context.nim: CSRF (isonim-auth.md §2.5)":
  setup:
    serverHooks = ServerHooks(resolveSession:
      proc(req: SsrRequest): Future[Session] {.async.} =
        case req.cookie("sid")
        of "user": return Session(subject: "user", csrfToken: "tok")
        of "tokenless": return Session(subject: "t")
        else: return nil)
  teardown:
    serverHooks = ServerHooks()

  proc verdict(c: RequestContext; p: CsrfPolicy; formToken = "";
               auth = aOptional): CsrfVerdict =
    waitFor c.resolveSession()
    c.verifyCsrf(auth, p, formToken)

  test "a state-changing request on a csrfNone policy is refused":
    check browserPost(cookies = "sid=user").verdict(csrfNone) == cvMissingToken
    check not cvMissingToken.csrfPassed
    check ctxOf("GET").verdict(csrfNone) == cvSafeMethod
    check ctxOf("OPTIONS").verdict(csrfSession) == cvSafeMethod

  test "Sec-Fetch-Site same-site passes like same-origin; cross-site and none do not":
    for (site, want) in [("same-site", cvVerified), ("same-origin", cvVerified),
                         ("cross-site", cvBadFetchSite), ("none", cvBadFetchSite)]:
      let c = ctxOf("POST", @[("Origin", "https://" & host), ("Sec-Fetch-Site", site),
                              (csrfHeaderName, "tok")], "sid=user")
      check c.verdict(csrfSession) == want

  test "the header token outranks the _csrf form field":
    let c = browserPost(token = "tok", cookies = "sid=user")
    check c.requestCsrfToken("form") == "tok"
    check c.verdict(csrfSession, formToken = "wrong") == cvVerified
    let wrongHeader = browserPost(token = "wrong", cookies = "sid=user")
    check wrongHeader.verdict(csrfSession, formToken = "tok") == cvBadToken
    check browserPost(token = "", cookies = "sid=user").requestCsrfToken("form") == "form"

  test "csrfSession without a session token is no-session":
    check browserPost(token = "tok", cookies = "sid=tokenless").verdict(csrfSession) == cvNoSession
    check browserPost(token = "tok").verdict(csrfSession) == cvNoSession

  test "csrfAnon without the anonymous cookie is missing-token":
    check browserPost(token = "anon").verdict(csrfAnon) == cvMissingToken
    check browserPost(token = "anon", cookies = anonCsrfCookieName & "=anon").verdict(csrfAnon) == cvVerified
    check browserPost(token = "x", cookies = anonCsrfCookieName & "=anon").verdict(csrfAnon) == cvBadToken

  test "a signature-bound exemption passes only on an aSignature route":
    # A signed-in member's own POST: authenticated by the session cookie,
    # carrying no CSRF token.  Without the route's auth, verifyCsrf called
    # every exemption exempt, so a handler checking CSRF itself let this
    # request through; that form no longer compiles.
    check not compiles(browserPost().verifyCsrf(csrfExempt("email-webhook")))
    let c = browserPost(token = "", cookies = "sid=user")
    check c.verdict(csrfExempt("email-webhook"), auth = aSession) == cvPolicyBinding
    check c.session != nil and c.csrf == cvPolicyBinding
    check not cvPolicyBinding.csrfPassed
    # Every bound exemption, however the policy is built, with every auth,
    # on a write and on a read: only aSignature lets the exemption stand,
    # and a write still needs its signature accepted (the next test).
    for reason in signatureBoundExemptions:
      let exempt = CsrfPolicy(kind: ckExempt, exemption: reason)
      for auth in AuthPolicy:
        let signed = auth == aSignature
        check browserPost(token = "", cookies = "sid=user").verdict(exempt, auth = auth) ==
          (if signed: cvNoSignature else: cvPolicyBinding)
        check ctxOf("GET", cookies = "sid=user").verdict(exempt, auth = auth) ==
          (if signed: cvSafeMethod else: cvPolicyBinding)
    # csp-report is bound to no authentication: a public ingest.
    for auth in AuthPolicy:
      check browserPost(token = "").verdict(csrfExempt("csp-report"), auth = auth) == cvExempt

  test "a bound exemption is exempt only once checkAuth accepted the signature":
    var accept = false
    serverHooks.verifySignature = proc(ctx: RequestContext; route: string): Future[bool] {.async.} =
      return accept
    let exempt = csrfExempt("email-webhook")
    let unchecked = browserPost(token = "")             # checkAuth never ran
    check not unchecked.signatureVerified
    check unchecked.verdict(exempt, auth = aSignature) == cvNoSignature
    check not cvNoSignature.csrfPassed
    let refused = browserPost(token = "")               # the verifier said no
    check waitFor(refused.checkAuth(aSignature, "r")) == 401
    check not refused.signatureVerified
    check refused.verdict(exempt, auth = aSignature) == cvNoSignature
    accept = true
    let signed = browserPost(token = "")                # the verifier said yes
    check waitFor(signed.checkAuth(aSignature, "r")) == 0
    check signed.signatureVerified
    check signed.verdict(exempt, auth = aSignature) == cvExempt
    accept = false                                      # a later refusal takes it back
    check waitFor(signed.checkAuth(aSignature, "r")) == 401
    check not signed.signatureVerified
    check signed.verdict(exempt, auth = aSignature) == cvNoSignature
    serverHooks.verifySignature = nil                   # no verifier: nothing is accepted
    let noVerifier = browserPost(token = "")
    check waitFor(noVerifier.checkAuth(aSignature, "r")) == 401
    check noVerifier.verdict(exempt, auth = aSignature) == cvNoSignature
    # csp-report is bound to no authentication: it needs no signature.
    check browserPost(token = "").verdict(csrfExempt("csp-report"), auth = aSignature) == cvExempt

  test "an exemption passes, and only the passing verdicts pass":
    check browserPost(token = "").verdict(csrfExempt("csp-report")) == cvExempt
    check cvExempt.csrfPassed and cvVerified.csrfPassed and cvSafeMethod.csrfPassed
    for v in [cvNotChecked, cvBadOrigin, cvBadFetchSite, cvMissingToken, cvBadToken, cvNoSession,
              cvPolicyBinding, cvNoSignature]:
      check not v.csrfPassed

  test "allowedOrigins is the whole list: the request's own Host is not added":
    serverHooks.allowedOrigins = @["https://other.test"]
    check not browserPost().originAllowed()
    let other = ctxOf("POST", @[("Origin", "https://other.test")])
    check other.originAllowed()

  test "without allowedOrigins the origin's host matches Host case-insensitively":
    check ctxOf("POST", @[("Origin", "https://FORUM.test")]).originAllowed()
    check not ctxOf("POST", @[("Origin", "https://forum.test.evil")]).originAllowed()
    check not ctxOf("POST", @[("Origin", "null")]).originAllowed()
    check not ctxOf("POST").originAllowed()

  test "the anonymous token is issued once per request, as a Secure HttpOnly Lax cookie":
    let c = ctxOf("GET")
    let t = c.anonCsrfToken()
    check t.len >= 43
    check c.anonCsrfToken() == t
    check c.csrfTokenFor() == t
    var cookies: seq[string]
    for (k, v) in c.response.headers:
      if k == "Set-Cookie": cookies.add v
    check cookies == @[anonCsrfCookieName & "=" & t & "; Path=/; Secure; HttpOnly; SameSite=Lax"]
    let existing = ctxOf("GET", cookies = anonCsrfCookieName & "=have")
    check existing.anonCsrfToken() == "have"
    check existing.response.headers.len == 0

  test "csrfTokenFor: the session's token, else the anonymous one":
    let withTok = ctxOf("GET", cookies = "sid=user")
    waitFor withTok.resolveSession()
    check withTok.csrfTokenFor() == "tok"
    let tokenless = ctxOf("GET", cookies = "sid=tokenless; " & anonCsrfCookieName & "=anon")
    waitFor tokenless.resolveSession()
    check tokenless.csrfTokenFor() == "anon"

suite "context.nim: the client context (URL-Schema.md §5.4)":
  teardown:
    serverHooks = ServerHooks()

  test "only a state-changing request can be stale":
    serverHooks.currentIncarnation = proc(): string = "inc-2"
    check ctxOf("POST", @[(contextHeaderName, "inc-1:0")]).contextIsStale()
    check not ctxOf("GET", @[(contextHeaderName, "inc-1:0")]).contextIsStale()
    check not ctxOf("POST", @[(contextHeaderName, "inc-2:0")]).contextIsStale()
    check not ctxOf("POST").contextIsStale()

  test "a malformed Isonim-Context on a write is stale":
    serverHooks.currentIncarnation = proc(): string = ""
    check ctxOf("POST", @[(contextHeaderName, "garbage")]).contextIsStale()

  test "resolveIncarnation: GET is never stale, an unknown incarnation refuses nothing":
    var current = "inc-2"
    serverHooks.resolveIncarnation = proc(ctx: RequestContext): Future[string] {.async.} =
      return current
    proc stale(httpMethod, header: string): bool =
      waitFor ctxOf(httpMethod, @[(contextHeaderName, header)]).contextIsStaleAsync()
    check stale("POST", "inc-1:0")
    check not stale("GET", "inc-1:0")
    check not stale("POST", "inc-2:0")
    current = ""
    check not stale("POST", "inc-1:0")
    check not stale("POST", "garbage")

  test "a no-JS form submission: a form-encoded or multipart POST without Isonim-Context":
    for ct in ["application/x-www-form-urlencoded", "multipart/form-data; boundary=x"]:
      check ctxOf("POST", @[("Content-Type", ct)]).isNoJsFormSubmission()
      check not ctxOf("POST", @[("Content-Type", ct), (contextHeaderName, "i:0")]).isNoJsFormSubmission()
      check not ctxOf("PUT", @[("Content-Type", ct)]).isNoJsFormSubmission()
    check not ctxOf("POST", @[("Content-Type", "application/json")]).isNoJsFormSubmission()

suite "context.nim: the per-response cache policy":
  var refused: seq[(CachePolicy, CachePolicy)]
  setup:
    refused = @[]
    serverHooks = ServerHooks(onCachePolicyRefused:
      proc(ctx: RequestContext; requested, kept: CachePolicy) =
        refused.add((requested, kept)))
  teardown:
    serverHooks = ServerHooks()

  test "a declared, stricter policy is accepted":
    let c = ctxOf("GET")
    c.beginCachePolicy(cpImmutable, [cpPrivateRevalidate, cpPrivateNoStore])
    check c.responseCachePolicy == cpImmutable
    check c.setCachePolicy(cpPrivateRevalidate)
    check c.responseCachePolicy == cpPrivateRevalidate
    check c.setCachePolicy(cpPrivateNoStore)
    check refused.len == 0

  test "a declared but weaker policy is refused and reported":
    let c = ctxOf("GET")
    c.beginCachePolicy(cpImmutable, [cpPrivateRevalidate, cpPrivateNoStore])
    check c.setCachePolicy(cpPrivateNoStore)
    check not c.setCachePolicy(cpPrivateRevalidate)
    check not c.setCachePolicy(cpImmutable)
    check c.responseCachePolicy == cpPrivateNoStore
    check refused == @[(cpPrivateRevalidate, cpPrivateNoStore), (cpImmutable, cpPrivateNoStore)]

  test "a stricter policy the entry does not declare is refused and reported":
    let c = ctxOf("GET")
    c.beginCachePolicy(cpImmutable, [cpPrivateRevalidate])
    check not c.setCachePolicy(cpPrivateNoStore)
    check not c.setCachePolicy(cpMediaRevalidate)
    check c.responseCachePolicy == cpImmutable
    check refused == @[(cpPrivateNoStore, cpImmutable), (cpMediaRevalidate, cpImmutable)]

  test "nothing changes once the response is committed":
    let c = ctxOf("GET")
    c.beginCachePolicy(cpNone, [cpPrivateNoStore])
    c.fixCachePolicy()
    check not c.setCachePolicy(cpPrivateNoStore)
    check c.responseCachePolicy == cpNone
    check refused == @[(cpPrivateNoStore, cpNone)]

  test "a context the dispatch did not set up starts at the strictest policy":
    let c = ctxOf("GET")
    check c.responseCachePolicy == cpPrivateNoStore
    check not c.setCachePolicy(cpImmutable)

suite "context.nim: responses":
  teardown:
    serverHooks = ServerHooks()

  test "keepPageVariant: .json goes before the query or the fragment":
    let c = ctxOf("GET")
    check c.keepPageVariant("/t/a?x=1") == "/t/a?x=1"
    c.pageVariant = pvJsonSuffix
    check c.keepPageVariant("/t/a") == "/t/a.json"
    check c.keepPageVariant("/t/a?x=1#y") == "/t/a.json?x=1#y"
    check c.keepPageVariant("/t/a#y") == "/t/a.json#y"

  test "respondError: the error, the detail when given, and no-store":
    let c = ctxOf()
    c.respondError(418, "teapot", "short and stout")
    check c.response.status == 418
    check c.response.contentType == "application/json"
    check c.responseBody == """{"error":"teapot","detail":"short and stout"}"""
    check c.response.header("Cache-Control") == errorCacheControl
    c.respondError(400, "bad")
    check c.responseBody == """{"error":"bad"}"""

  test "mapException: 400 to 599, a non-empty error, a non-negative retryAfter":
    type Busy = object of CatchableError
    discard mapException[Busy](400, "e")
    discard mapException[Busy](599, "e", retryAfter = 0)
    for bad in [399, 600, 200, 302]:
      expect ValueError:
        discard mapException[Busy](bad, "e")
    expect ValueError:
      discard mapException[Busy](503, "")
    expect ValueError:
      discard mapException[Busy](503, "e", retryAfter = -1)

  test "answerMapped: the response is put back, Retry-After only when positive":
    type Busy = object of CatchableError
    type Full = object of CatchableError
    serverHooks.mappedExceptions = @[mapException[Busy](503, "busy", retryAfter = 2),
                                     mapException[Full](507, "full")]
    let c = ctxOf()
    let before = c.response.snapshot()
    c.response.setHeader("X-Handler", "1")
    c.response.redirect("/away", 303)
    c.write("partial")
    check c.answerMapped(newException(Busy, "x"), before)
    check c.response.status == 503
    check c.response.header("X-Handler") == ""
    check not c.response.isRedirect
    check c.response.header("Retry-After") == "2"
    check c.responseBody == """{"error":"busy"}"""
    let d = ctxOf()
    check d.answerMapped(newException(Full, "x"), d.response.snapshot())
    check d.response.status == 507
    check d.response.header("Retry-After") == ""
    check not d.answerMapped(newException(IOError, "x"), d.response.snapshot())

  test "answerMapped: nothing is answered once the response is committed":
    type Busy = object of CatchableError
    serverHooks.mappedExceptions = @[mapException[Busy](503, "busy")]
    let c = ctxOf()
    c.response.status = 201
    c.response.markCommitted()
    check not c.answerMapped(newException(Busy, "x"), c.response.snapshot())
    check c.response.status == 201
    let f = ctxOf()
    f.fixCachePolicy()
    check not f.answerMapped(newException(Busy, "x"), f.response.snapshot())
    check f.response.status == 200
