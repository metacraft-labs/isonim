## The per-route policy tests `buildPolicyTests` derives from a manifest
## (src/isonim/routing/route_policy.nim, the table in its module doc).
##
## Each test builds `RouteSpec`s and their samples by hand, calls the real
## `buildPolicyTests` and checks the requests and expected outcomes it
## produces against the contract the module documents: which checks an
## entry gets, with which credentials, method, path, body and expected
## status.  No server: route_tests.nim runs these tests against one, which
## is the nginx lane's job (`just test-nginx`); this suite checks what is
## generated.  No mocks, no timing.
##
## No server function is registered here, so the `rpc` entry expands to no
## tests of its own; it only adds `POST` to the methods served under its
## mount.

import std/[json, unittest]
import isonim/routing/[route_spec, route_policy]

proc spec(name, httpMethod, path: string; kind = rkApi; auth = aOptional;
          csrf = csrfNone; cache = cpPrivateRevalidate;
          canonical = ccNone; progressive = false; target = "";
          json = false; stream = false; prefix = false;
          cacheOverrides: seq[CachePolicy] = @[]): RouteSpec =
  RouteSpec(name: name, kind: kind, httpMethod: httpMethod, path: path,
            auth: auth, csrf: csrf, cache: cache, canonical: canonical,
            progressive: progressive, target: target, json: json,
            stream: stream, prefix: prefix, cacheOverrides: cacheOverrides)

proc sample(path: string; query = ""; body: JsonNode = newJObject()): RouteSample =
  RouteSample(path: path, query: query, body: body)

proc only(tests: seq[RoutePolicyTest]; route: string;
          check: PolicyCheck): seq[RoutePolicyTest] =
  for t in tests:
    if t.route == route and t.check == check:
      result.add t

proc checksOf(tests: seq[RoutePolicyTest]; route: string): seq[PolicyCheck] =
  for t in tests:
    if t.route == route:
      result.add t.check

suite "route policy tests: wrong method (pcMethod)":
  test "one 405 test, with the first method no entry serves on the path, and Allow naming the entry's":
    let tests = buildPolicyTests(@[spec("rA", "GET", "/a")], @[sample("/a")])
    let m = tests.only("rA", pcMethod)
    check m.len == 1
    check m[0].httpMethod == "DELETE"
    check m[0].expectStatus == @[405]
    check m[0].expectAllow == "GET"
    check m[0].body == ""
    check m[0].contentType == ""

  test "the methods of other entries on the same path are skipped":
    let specs = @[spec("rDel", "DELETE", "/a", csrf = csrfSession),
                  spec("rGet", "GET", "/a")]
    let tests = buildPolicyTests(specs, @[sample("/a"), sample("/a")])
    let m = tests.only("rGet", pcMethod)
    check m.len == 1
    check m[0].httpMethod == "PATCH"
    check m[0].body == "{}"
    check m[0].contentType == "application/json"

  test "a path under the rpc mount is served POST by the mount":
    # DELETE, PATCH and PUT are served by entries, POST by the rpc mount:
    # the wrong method left is GET.
    let specs = @[spec("rRpc", "POST", "/api", kind = rkRpc),
                  spec("rDel", "DELETE", "/api/x", csrf = csrfSession),
                  spec("rPatch", "PATCH", "/api/x", csrf = csrfSession),
                  spec("rPut", "PUT", "/api/x", csrf = csrfSession)]
    let tests = buildPolicyTests(specs, @[sample("/api"), sample("/api/x"),
                                          sample("/api/x"), sample("/api/x")])
    let m = tests.only("rPut", pcMethod)
    check m.len == 1
    check m[0].httpMethod == "GET"

suite "route policy tests: credentials (pcAuth, pcRole)":
  test "a public GET entry is tested without credentials and gets no auth test":
    let tests = buildPolicyTests(@[spec("rA", "GET", "/a", auth = aPublic)],
                                 @[sample("/a")])
    let c = tests.only("rA", pcCache)
    check c.len == 1
    check c[0].credentials == crNone
    check tests.only("rA", pcAuth).len == 0

  test "a signature entry is refused 401 without credentials":
    let tests = buildPolicyTests(@[spec("rHook", "POST", "/hook",
                                        auth = aSignature,
                                        csrf = csrfExempt("billing-webhook"))],
                                 @[sample("/hook")])
    let a = tests.only("rHook", pcAuth)
    check a.len == 1
    check a[0].credentials == crNone
    check a[0].expectStatus == @[401]
    check tests.only("rHook", pcCache)[0].credentials == crSignature

  test "a role test sends a session one role short: user for staff, staff for admin":
    let specs = @[spec("rStaff", "GET", "/s", auth = aStaff),
                  spec("rAdmin", "GET", "/ad", auth = aAdmin)]
    let tests = buildPolicyTests(specs, @[sample("/s"), sample("/ad")])
    check tests.only("rStaff", pcRole)[0].credentials == crUser
    check tests.only("rAdmin", pcRole)[0].credentials == crStaff
    check tests.only("rStaff", pcRole)[0].expectStatus == @[403]

  test "a csrfSession mutation anyone may call is tested with a session":
    let tests = buildPolicyTests(@[spec("rP", "POST", "/p", auth = aPublic,
                                        csrf = csrfSession)], @[sample("/p")])
    check tests.only("rP", pcCache)[0].credentials == crUser

suite "route policy tests: CSRF and Origin (pcCsrf, pcOrigin)":
  test "a csrfAnon mutation gets a missing-token test and a foreign-Origin test":
    let tests = buildPolicyTests(@[spec("rA", "POST", "/a", csrf = csrfAnon)],
                                 @[sample("/a")])
    let c = tests.only("rA", pcCsrf)
    check c.len == 1
    check not c[0].sendCsrfToken
    check c[0].expectStatus == @[403]
    let o = tests.only("rA", pcOrigin)
    check o.len == 1
    check o[0].foreignOrigin
    check o[0].sendCsrfToken
    check o[0].expectStatus == @[403]

  test "an exempt mutation gets neither":
    let tests = buildPolicyTests(@[spec("rHook", "POST", "/hook",
                                        auth = aSignature,
                                        csrf = csrfExempt("billing-webhook"))],
                                 @[sample("/hook")])
    check tests.only("rHook", pcCsrf).len == 0
    check tests.only("rHook", pcOrigin).len == 0

suite "route policy tests: request shape":
  test "a DELETE carries no body; its required fields go in the query":
    let tests = buildPolicyTests(@[spec("rD", "DELETE", "/d/:id",
                                        csrf = csrfSession)],
                                 @[sample("/d/1", "why=sample",
                                          %*{"why": "sample"})])
    let c = tests.only("rD", pcCache)[0]
    check c.path == "/d/1?why=sample"
    check c.body == ""
    check c.contentType == ""

  test "a POST carries its fields as a JSON body and keeps the bare path":
    let tests = buildPolicyTests(@[spec("rP", "POST", "/p", csrf = csrfSession)],
                                 @[sample("/p", "n=1", %*{"n": 1})])
    let c = tests.only("rP", pcCache)[0]
    check c.path == "/p"
    check parseJson(c.body) == %*{"n": 1}
    check c.contentType == "application/json"

suite "route policy tests: no-JS forms (pcNoJsForm)":
  test "a progressive POST is posted form-encoded and expects 303 to its target, / by default":
    let tests = buildPolicyTests(
      @[spec("rF", "POST", "/f", csrf = csrfAnon, progressive = true),
        spec("rT", "POST", "/t", csrf = csrfAnon, progressive = true,
             target = "/thanks")],
      @[sample("/f", "", %*{"name": "sample", "n": 1}), sample("/t")])
    let f = tests.only("rF", pcNoJsForm)
    check f.len == 1
    check f[0].asForm
    check f[0].contentType == "application/x-www-form-urlencoded"
    check f[0].body == "name=sample&n=1"
    check f[0].expectStatus == @[303]
    check f[0].expectLocation == "/"
    check tests.only("rT", pcNoJsForm)[0].expectLocation == "/thanks"

  test "a form-encoded value is percent-encoded":
    let tests = buildPolicyTests(
      @[spec("rF", "POST", "/f", csrf = csrfAnon, progressive = true)],
      @[sample("/f", "", %*{"q": "a b&c"})])
    check tests.only("rF", pcNoJsForm)[0].body == "q=a+b%26c"

suite "route policy tests: canonical entries":
  test "a canonical page accepts the canonical redirect on its served answers":
    let tests = buildPolicyTests(
      @[spec("rT", "GET", "/t/:slug/:id", kind = rkPage,
             canonical = ccTopicSlug, json = true)],
      @[sample("/t/sample/1")])
    check tests.only("rT", pcCache)[0].expectStatus == @[200, 301, 302, 308]
    check tests.only("rT", pcJsonAccept)[0].expectStatus == @[200, 301, 302, 308]
    check tests.only("rT", pcJsonSuffix)[0].expectStatus == @[200, 301, 302, 308]

  test "a page without a canonical policy expects any 2xx":
    let tests = buildPolicyTests(
      @[spec("rT", "GET", "/t/:id", kind = rkPage, json = true)],
      @[sample("/t/1")])
    check tests.only("rT", pcCache)[0].expectStatus.len == 0
    check tests.only("rT", pcJsonAccept)[0].expectStatus.len == 0
    check tests.only("rT", pcAuthBeforeCanonical).len == 0

  test "authentication runs before canonicalization: 401 without credentials, 403 one role short":
    let tests = buildPolicyTests(
      @[spec("rT", "GET", "/t/:slug/:id", kind = rkPage, auth = aStaff,
             canonical = ccTopicSlug)],
      @[sample("/t/sample/1")])
    let a = tests.only("rT", pcAuthBeforeCanonical)
    check a.len == 2
    check a[0].credentials == crNone
    check a[0].expectStatus == @[401]
    check a[1].credentials == crUser
    check a[1].expectStatus == @[403]

suite "route policy tests: JSON variants of a page":
  test "the .json suffix goes on the last path parameter, the query after it":
    let tests = buildPolicyTests(
      @[spec("rT", "GET", "/t/:id", kind = rkPage, json = true,
             cache = cpPrivateNoStore)],
      @[sample("/t/1", "page=1")])
    let s = tests.only("rT", pcJsonSuffix)
    check s.len == 1
    check s[0].path == "/t/1.json?page=1"
    check s[0].expectJson
    check s[0].expectLocationSuffix == ".json"
    check s[0].expectCacheControl == cacheControl(cpPrivateNoStore)
    let a = tests.only("rT", pcJsonAccept)
    check a.len == 1
    check a[0].accept == "application/json"
    check a[0].path == "/t/1?page=1"
    check tests.only("rT", pcCache)[0].jsonVariant

  test "a page whose pattern ends in a static segment has no suffix test, only Accept":
    let tests = buildPolicyTests(
      @[spec("rL", "GET", "/latest", kind = rkPage, json = true)],
      @[sample("/latest")])
    check tests.only("rL", pcJsonSuffix).len == 0
    check tests.only("rL", pcJsonAccept).len == 1

suite "route policy tests: streaming entries":
  test "a streaming page keeps its served-answer checks and is marked a stream page":
    let tests = buildPolicyTests(
      @[spec("rS", "GET", "/s/:id", kind = rkPage, stream = true,
             cacheOverrides = @[cpPrivateNoStore])],
      @[sample("/s/1")])
    check tests.only("rS", pcCache).len == 1
    check tests.only("rS", pcCache)[0].streamPage
    check tests.only("rS", pcCacheOverride).len == 1

  test "a streaming data entry gets only refusal checks and is not a stream page":
    let tests = buildPolicyTests(
      @[spec("rE", "GET", "/e/:id", stream = true, auth = aSession,
             cacheOverrides = @[cpPrivateNoStore])],
      @[sample("/e/1")])
    check tests.only("rE", pcCache).len == 0
    check tests.only("rE", pcCacheOverride).len == 0
    check tests.only("rE", pcAuth).len == 1
    for t in tests:
      check not t.streamPage

suite "route policy tests: per-response cache policies (pcCacheOverride)":
  test "each declared override is one test with that policy's headers":
    let tests = buildPolicyTests(
      @[spec("rA", "GET", "/a", cacheOverrides = @[cpPrivateNoStore, cpNone])],
      @[sample("/a")])
    let o = tests.only("rA", pcCacheOverride)
    check o.len == 2
    check o[0].overridePolicy == cpPrivateNoStore
    check o[0].expectCacheControl == cacheControl(cpPrivateNoStore)
    check o[1].overridePolicy == cpNone
    check o[1].expectCacheControl == ""

  test "an any entry has only its override tests, as a GET with the entry's credentials":
    let tests = buildPolicyTests(
      @[spec("rX", "*", "/x", kind = rkAny, auth = aSession, prefix = true,
             cacheOverrides = @[cpPrivateNoStore])],
      @[sample("/x")])
    check tests.checksOf("rX") == @[pcCacheOverride]
    let o = tests.only("rX", pcCacheOverride)[0]
    check o.httpMethod == "GET"
    check o.credentials == crUser
    check o.expectCacheControl == cacheControl(cpPrivateNoStore)
