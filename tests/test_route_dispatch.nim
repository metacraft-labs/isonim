## The route manifest's server dispatch (src/isonim/routing/route_dispatch.nim),
## served in-process.
##
## The manifest below is served by its real `manifestApp` on contexts this
## test builds (no server, no body writer, as in
## tests/routing/t_manifest_streaming_buffered.nim), and each test checks
## one promise of route_dispatch.nim's module doc and of `decodeRequest`
## and `prefersJson`:
##
## * matching: a path no entry matches is `404`; a path only entries of
##   other methods match is `405` with `Allow` (a `GET` entry also serves
##   `HEAD`), each method listed once; an entry without a handler is `501`;
##   the `rpc` mount matches its path and the paths below it, nothing else;
## * request decoding: each field from the path parameter, else the body,
##   else the query; a missing required field, an unknown body field, a
##   list that is not an array and a malformed body are `400`; a `null`
##   `Option` is unset;
## * the handler's `RpcBadRequest` is `400` whose detail is exactly the
##   message it raised (also when it raised after an await, in this debug
##   build); the response carries its entry's cache policy;
##   `Isonim-Context` is echoed;
## * pages: the page data goes in before `</body>`; a JSON variant by
##   `.json` suffix or by `Accept`, with `Vary` naming `Accept` appended to
##   the policy's fields once; `Accept` follows RFC 9110 qvalues and
##   specificity, a tie is HTML;
## * the canonicalization hook runs only for entries with a `canonical`
##   policy, its redirect defaults to `301`, and its not-found answer
##   drops what the hook set;
## * a progressive entry submitted as a no-JS form answers `303` to its
##   target; an `any` entry's response carries its entry's cache policy;
## * a streaming page's first flush fixes the cache policy also on a host
##   with a body writer, where the dispatch does not commit the response
##   itself (the host does).
##
## No mocks: the dispatch, the handlers and the hook are real; only the
## server is absent (one test gives the context a body writer that collects
## what it is given, standing for the host's).  No timing.

import std/[unittest, asyncdispatch, json, options, strutils]
import isonim/routing/[manifest, route_dispatch]
import isonim/server/[context, rpc, response_body]

type
  ItemRequest* = object
    id*: int
    q*: string
    mode*: Option[string]
    tags*: seq[string]

  ItemResponse* = object
    id*: int
    q*: string
    mode*: string
    tags*: seq[string]

  DocRequest* = object
    slug*: string
    vary*: Option[string]

  DocResponse* = object
    slug*: string

routeManifest DispatchRoute:
  rpc    dRpc,    "/api"
  get    dApix,   "/apix", DocRequest, DocResponse
  get    dItem,   "/items/:id", ItemRequest, ItemResponse
  get    dLatest, "/items/latest", ItemRequest, ItemResponse
  post   dSave,   "/items/:id", ItemRequest, ItemResponse, csrf = csrfAnon
  get    dTodo,   "/todo", DocRequest, DocResponse
  page   dDoc,    "/docs/:slug", DocRequest, DocResponse, json = true
  page   dNoStore, "/ns/:slug", DocRequest, DocResponse, json = true,
         cache = cpPrivateNoStore
  page   dCanon,  "/c/:slug", DocRequest, DocResponse, canonical = ccTopicSlug
  action dForm,   "/form", ItemRequest, ItemResponse, csrf = csrfAnon,
         target = "/thanks"
  any    dAny,    "/any", prefix = true, csrf = csrfAnon
  page   dStream, "/s/:slug", DocRequest, DocResponse, stream = true,
         cacheOverrides = [cpPrivateNoStore]

const
  host = "example.test"
  token = "anon-token"
  pageHtml = "<!doctype html><html><body><p>doc</p></body></html>"
  revalidate = "private, no-cache, must-revalidate"

proc itemHandler(ctx: RequestContext;
                 req: ItemRequest): Future[ItemResponse] {.async.} =
  if req.q == "bad":
    raise newException(RpcBadRequest, "q may not be bad")
  if req.q == "late":
    # Refuses only after an await, as a handler that reads first does.
    await sleepAsync(1)
    raise newException(RpcBadRequest, "q may not be late")
  return ItemResponse(id: req.id, q: req.q, mode: req.mode.get("none"),
                      tags: req.tags)

proc apixHandler(ctx: RequestContext;
                 req: DocRequest): Future[DocResponse] {.async.} =
  return DocResponse(slug: "apix")

proc docHandler(ctx: RequestContext;
                req: DocRequest): Future[Page[DocResponse]] {.async.} =
  if req.vary.isSome:
    ctx.response.setHeader("Vary", req.vary.get)
  return Page[DocResponse](html: pageHtml, data: DocResponse(slug: req.slug))

proc streamHandler(ctx: RequestContext; req: DocRequest;
                   page: PageStream): Future[DocResponse] {.async.} =
  page.shell("<html><body><p>shell</p>")
  # After the commit point the policy is fixed, whatever the host.
  page.write("<p>late=" & $ctx.setCachePolicy(cpPrivateNoStore) & "</p>")
  return DocResponse(slug: req.slug)

proc anyHandler(ctx: RequestContext): Future[void] {.async.} =
  ctx.respondJson(200, "{\"any\":true}")

var hookCalls: seq[string]

proc canonicalize(ctx: RequestContext; route: string;
                  policy: CanonicalPolicy): Future[CanonicalOutcome] {.async.} =
  hookCalls.add route
  ctx.response.setHeader("X-Hook-Set", "1")
  case ctx.request.queryParam("hook", "")
  of "redirect": return canonicalRedirect("/c/canonical", status = 0)
  of "missing": return canonicalNotFound()
  else: return canonicalContinue()

let app = manifestApp(DispatchRouteHandlers(
  dApix: apixHandler, dItem: itemHandler, dLatest: itemHandler,
  dSave: itemHandler, dDoc: docHandler, dNoStore: docHandler,
  dCanon: docHandler, dForm: itemHandler, dAny: anyHandler,
  dStream: streamHandler))
  # dTodo has no handler.

serverHooks = ServerHooks()
canonicalizer = canonicalize

proc request(target: string; httpMethod = "GET";
             headers: seq[(string, string)] = @[]; body = ""): RequestContext =
  let q = target.find('?')
  let path = if q < 0: target else: target[0 ..< q]
  let query = if q < 0: "" else: target[q + 1 .. ^1]
  newRequestContext(newSsrRequest(httpMethod, path, target, query,
    @[("Host", host)] & headers, "127.0.0.1", body))

proc serve(target: string; httpMethod = "GET";
           headers: seq[(string, string)] = @[]; body = ""): RequestContext =
  result = request(target, httpMethod, headers, body)
  waitFor app(result)

proc sameOrigin(contentType: string): seq[(string, string)] =
  ## The headers of a same-origin state-changing request with the
  ## anonymous CSRF cookie (the token goes in the header or the form).
  @[("Origin", "https://" & host), ("Sec-Fetch-Site", "same-origin"),
    ("Cookie", anonCsrfCookieName & "=" & token),
    ("Content-Type", contentType)]

proc error(ctx: RequestContext): string =
  parseJson(ctx.responseBody)["error"].getStr

proc pageData(html: string): JsonNode =
  let open = "<script type=\"application/json\" id=\"" & pageDataScriptId & "\">"
  let at = html.find(open)
  if at < 0: return newJNull()
  let start = at + open.len
  parseJson(html[start ..< html.find("</script>", start)])

suite "route dispatch: matching":
  test "a path no entry matches is 404":
    let ctx = serve("/nowhere")
    check ctx.response.status == 404
    check ctx.error == "not_found"

  test "a path only other methods serve is 405, Allow listing each method once, HEAD with GET":
    let ctx = serve("/items/latest", "DELETE")
    check ctx.response.status == 405
    check ctx.error == "method_not_allowed"
    check ctx.response.header("Allow") == "GET, HEAD, POST"

  test "a GET entry serves HEAD":
    let ctx = serve("/items/3?q=x", "HEAD")
    check ctx.response.status == 200
    check parseJson(ctx.responseBody)["id"] == %3

  test "an entry without a handler is 501":
    let ctx = serve("/todo?slug=x")
    check ctx.response.status == 501
    check ctx.error == "not_implemented"

  test "the rpc mount does not match a path that only starts with its text":
    let ctx = serve("/apix?slug=x")
    check ctx.response.status == 200
    check parseJson(ctx.responseBody)["slug"] == %"apix"
    # A POST there is the GET entry's 405, not a call into the mount.
    let post = serve("/apix", "POST", sameOrigin("application/json") &
                     @[(csrfHeaderName, token)], "{}")
    check post.response.status == 405
    check post.response.header("Allow") == "GET, HEAD"

suite "route dispatch: request decoding":
  test "a field comes from the path, else the body, else the query":
    let fromPath = decodeRequest[ItemRequest](@[("id", "1")],
      @[("id", "3"), ("q", "query")], %*{"id": 2, "q": "body"})
    check fromPath.id == 1
    check fromPath.q == "body"
    let fromQuery = decodeRequest[ItemRequest](@[("id", "1")],
      @[("q", "query"), ("tags", "a"), ("tags", "b")], nil)
    check fromQuery.q == "query"
    check fromQuery.tags == @["a", "b"]

  test "a missing required field is a bad request; a missing Option or seq is not":
    expect RpcBadRequest:
      discard decodeRequest[ItemRequest](@[("id", "1")], @[], nil)
    let r = decodeRequest[ItemRequest](@[("id", "1")], @[("q", "x")], nil)
    check r.mode.isNone
    check r.tags.len == 0

  test "a null Option in the body is unset":
    let r = decodeRequest[ItemRequest](@[("id", "1")], @[],
                                       %*{"q": "x", "mode": nil})
    check r.mode.isNone

  test "a body field the request type does not have is a bad request; an unknown query parameter is ignored":
    expect RpcBadRequest:
      discard decodeRequest[ItemRequest](@[("id", "1")], @[],
                                         %*{"q": "x", "zzz": 1})
    check decodeRequest[ItemRequest](@[("id", "1")], @[("q", "x"), ("zzz", "1")],
                                     nil).q == "x"

  test "a list field that is not an array is a bad request":
    expect RpcBadRequest:
      discard decodeRequest[ItemRequest](@[("id", "1")], @[],
                                         %*{"q": "x", "tags": "a"})

  test "through the dispatch: a missing field and a malformed body are 400":
    let missing = serve("/items/1")
    check missing.response.status == 400
    check missing.error == "bad_request"
    let malformed = serve("/items/1", "POST", sameOrigin("application/json") &
                          @[(csrfHeaderName, token)], "{not json")
    check malformed.response.status == 400
    check malformed.error == "bad_request"

  test "a valid write decodes its body and passes the anonymous CSRF check":
    let ctx = serve("/items/9", "POST", sameOrigin("application/json") &
                    @[(csrfHeaderName, token)], "{\"q\":\"saved\",\"mode\":\"m\"}")
    check ctx.response.status == 200
    check parseJson(ctx.responseBody) == %*{"id": 9, "q": "saved",
                                            "mode": "m", "tags": []}

suite "route dispatch: the handler's response":
  test "an RpcBadRequest from the handler is 400":
    let ctx = serve("/items/1?q=bad")
    check ctx.response.status == 400
    check ctx.error == "bad_request"

  test "the 400's detail is exactly the message the handler raised, also after an await":
    # Built without -d:release (as `just test-c` builds it), asyncdispatch
    # appends its "Async traceback", with the build's source paths, to the
    # message of an exception an `await` re-raises.  The detail is the
    # handler's message alone, as in a release build.
    for (q, why) in [("bad", "q may not be bad"), ("late", "q may not be late")]:
      let ctx = serve("/items/1?q=" & q)
      check ctx.response.status == 400
      check parseJson(ctx.responseBody) == %*{"error": "bad_request", "detail": why}

  test "a data response carries its entry's cache policy":
    let ctx = serve("/items/1?q=x")
    check ctx.response.status == 200
    check ctx.response.contentType == "application/json"
    check ctx.response.header("Cache-Control") == revalidate

  test "the request's Isonim-Context is echoed":
    let ctx = serve("/items/1?q=x", headers = @[(contextHeaderName, "inc-1:0")])
    check ctx.response.status == 200
    check ctx.response.header(contextHeaderName) == "inc-1:0"

  test "an any entry's response carries its entry's cache policy":
    let ctx = serve("/any/x")
    check ctx.response.status == 200
    check ctx.response.header("Cache-Control") == revalidate

suite "route dispatch: pages and their JSON variants":
  test "the page data goes in just before </body>":
    let ctx = serve("/docs/intro")
    check ctx.response.status == 200
    check ctx.response.contentType == "text/html; charset=utf-8"
    let script = pageDataScript($(%*{"slug": "intro"}))
    check ctx.responseBody ==
      "<!doctype html><html><body><p>doc</p>" & script & "</body></html>"

  test "a .json suffix on the last parameter answers the page's data as JSON":
    let ctx = serve("/docs/intro.json")
    check ctx.response.status == 200
    check ctx.response.contentType == "application/json"
    check parseJson(ctx.responseBody) == %*{"slug": "intro"}

  test "a parameter that is only .json is the parameter, not a suffix":
    let ctx = serve("/docs/.json")
    check ctx.response.contentType == "text/html; charset=utf-8"
    check pageData(ctx.responseBody) == %*{"slug": ".json"}

  test "Accept preferring JSON answers the page's data as JSON":
    let ctx = serve("/docs/intro", headers = @[("Accept", "application/json")])
    check ctx.response.contentType == "application/json"
    check parseJson(ctx.responseBody) == %*{"slug": "intro"}

  test "every 2xx answer of a page with a JSON variant has Vary naming Accept, after the policy's fields":
    let html = serve("/docs/intro")
    check html.response.header("Vary") ==
      "Cookie, Authorization, Accept-Language, Accept-Encoding, Accept"
    let json = serve("/docs/intro.json")
    check json.response.header("Vary") ==
      "Cookie, Authorization, Accept-Language, Accept-Encoding, Accept"

  test "Accept is appended to the Vary the handler set, and named only once":
    let added = serve("/ns/a?vary=Accept-Language")
    check added.response.header("Vary") == "Accept-Language, Accept"
    let kept = serve("/ns/a?vary=Origin,%20accept")
    check kept.response.header("Vary") == "Origin, accept"

suite "route dispatch: Accept negotiation (prefersJson)":
  test "the higher quality wins; a tie or no Accept is HTML":
    check prefersJson("application/json")
    check not prefersJson("text/html")
    check not prefersJson("")
    check not prefersJson("*/*")
    check not prefersJson("text/html, application/json")
    check prefersJson("text/html;q=0.5, application/json")
    check not prefersJson("application/json;q=0.5, text/html")

  test "a type/* range ranks above */*":
    check prefersJson("application/*;q=0.9, text/html;q=0.5")
    check not prefersJson("application/*;q=0.4, text/html;q=0.5")

  test "the q parameter's name is case-insensitive":
    check not prefersJson("application/json;Q=0.1, text/html;q=0.5")

  test "a range with an invalid qvalue is ignored":
    check not prefersJson("application/json;q=1.5, text/html;q=0.1")
    check not prefersJson("application/json;q=0.1234, text/html;q=0.1")
    check prefersJson("application/json;q=0.123, text/html;q=0.1")

suite "route dispatch: the canonicalization hook":
  test "the hook runs only for entries with a canonical policy":
    hookCalls.setLen(0)
    check serve("/docs/intro").response.status == 200
    check hookCalls.len == 0
    check serve("/c/intro").response.status == 200
    check hookCalls == @["dCanon"]

  test "a redirect without a status is 301, with the entry's cache policy":
    let ctx = serve("/c/intro?hook=redirect")
    check ctx.response.status == 301
    check ctx.response.location == "/c/canonical"
    check ctx.response.header("Cache-Control") == revalidate

  test "not found is 404 without what the hook set":
    let ctx = serve("/c/intro?hook=missing")
    check ctx.response.status == 404
    check ctx.error == "not_found"
    check ctx.response.header("X-Hook-Set") == ""

suite "route dispatch: no-JS forms":
  test "a progressive entry submitted as a form answers 303 to its target":
    let ctx = serve("/form", "POST",
                    sameOrigin("application/x-www-form-urlencoded"),
                    "id=4&q=hello&" & csrfFieldName & "=" & token)
    check ctx.response.status == 303
    check ctx.response.location == "/thanks"

  test "the same entry called by a generated client answers its data":
    let ctx = serve("/form", "POST", sameOrigin("application/json") &
                    @[(csrfHeaderName, token)],
                    "{\"id\":4,\"q\":\"hello\"}")
    check ctx.response.status == 200
    check parseJson(ctx.responseBody)["q"] == %"hello"

suite "route dispatch: a streaming page on a host with a body writer":
  test "after the first flush the cache policy is fixed, though only the host commits the response":
    var sent = ""
    proc write(data: openArray[char]) =
      for c in data: sent.add c
    proc flush() = discard
    proc unsent(): int = 0
    let ctx = request("/s/intro")
    ctx.setBodyWriter(newResponseBody(write, flush, unsent))
    waitFor app(ctx)
    check not ctx.response.committed
    check sent.startsWith("<html><body><p>shell</p>")
    check "<p>late=false</p>" in sent
    check ctx.response.header("Cache-Control") == revalidate
