## `SsrRequest` and `SsrResponse` (isonim/server/request.nim and
## response.nim): the values a renderer, a server function and a route
## handler read and shape, checked against what the module docs promise.
##
## Request: the URL Standard's urlencoded parser for query strings, RFC 6265
## cookies (several `Cookie` headers, quoted values), the first `Host`, the
## first header of a name, case-sensitive cookie names, `mediaType` without
## parameters and lower-cased, and the safe methods of RFC 9110 §9.2.1.
##
## Response: the final-status range, the validation that keeps a value
## taken from the request from splitting the response, the headers the
## module owns, `Set-Cookie` formatting (RFC 6265 §4.1), redirects,
## snapshots, the CSP nonce and the setters' refusal once committed.

import std/[unittest, options, strutils]
import isonim/server/[request, response]

proc req(headers: seq[(string, string)]; query = ""; httpMethod = "GET"): SsrRequest =
  newSsrRequest(httpMethod, "/p", "/p", query, headers, "127.0.0.1")

suite "SsrRequest: query strings (URL Standard urlencoded parsing)":
  test "plus is a space, %XX a byte, also at the very end of a value":
    check decodeFormComponent("a+b") == "a b"
    check decodeFormComponent("%41") == "A"
    check decodeFormComponent("x%2B") == "x+"
    check decodeFormComponent("%2") == "%2"      # not an escape: kept
    check decodeFormComponent("%G1") == "%G1"

  test "empty pairs are skipped, a pair without = has an empty value":
    check parseQuery("a=1&&b=2&") == @[("a", "1"), ("b", "2")]
    check parseQuery("&") == newSeq[(string, string)]()
    check parseQuery("flag&x=") == @[("flag", ""), ("x", "")]

  test "the first = splits the name from the value":
    check parseQuery("k=a=b") == @[("k", "a=b")]

  test "queryParam: the first value of a name, else the default":
    let r = req(@[], query = "a=1&a=2&b=x+y")
    check r.queryParam("a") == "1"
    check r.queryParam("b") == "x y"
    check r.queryParam("missing", "fallback") == "fallback"
    check r.queryParam("missing") == ""
    check r.hasQueryParam("a") and not r.hasQueryParam("c")

suite "SsrRequest: headers, Host and cookies (RFC 6265 §5.4)":
  test "header: the first one of a name, case-insensitive; headerValues: all":
    let r = req(@[("X-A", "one"), ("x-a", "two"), ("Other", "z")])
    check r.header("x-A") == "one"
    check r.headerValues("X-A") == @["one", "two"]
    check r.headerValues("missing").len == 0
    check r.hasHeader("other") and not r.hasHeader("missing")

  test "host is the first Host header":
    let r = req(@[("Host", "first.test"), ("host", "second.test")])
    check r.host == "first.test"

  test "cookies from every Cookie header, quotes removed, malformed pairs dropped":
    let r = req(@[("Cookie", "a=1; b=\"two\""), ("cookie", "c=3;novalue; =x ;d= 4 ")])
    check r.cookies == @[("a", "1"), ("b", "two"), ("c", "3"), ("d", "4")]
    check r.cookie("b") == "two"
    check r.hasCookie("d") and not r.hasCookie("novalue")

  test "cookie names compare case-sensitively":
    let r = req(@[("Cookie", "Sid=upper; sid=lower")])
    check r.cookie("sid") == "lower"
    check r.cookie("SID") == ""

  test "mediaType: no parameters, lower-cased":
    check req(@[("Content-Type", "Application/JSON; charset=UTF-8")]).mediaType == "application/json"
    check req(@[("Content-Type", " text/plain ")]).mediaType == "text/plain"
    check req(@[]).mediaType == ""

  test "the safe methods are GET, HEAD and OPTIONS (RFC 9110 §9.2.1)":
    check isSafeMethod("GET") and isSafeMethod("HEAD") and isSafeMethod("OPTIONS")
    check not isSafeMethod("POST") and not isSafeMethod("DELETE")

suite "SsrResponse: status, content type and headers":
  test "the final status is 200 to 599":
    let r = newSsrResponse()
    check r.status == 200
    r.status = 200
    r.status = 599
    check r.status == 599
    for bad in [100, 101, 199, 600, 0, -1]:
      expect ValueError:
        r.status = bad
    check r.status == 599

  test "an empty content type is refused, the default is HTML":
    let r = newSsrResponse()
    check r.contentType == defaultContentType
    expect ValueError:
      r.contentType = ""
    r.contentType = "application/json"
    check r.contentType == "application/json"

  test "control characters and DEL cannot reach a header value; a tab can":
    let r = newSsrResponse()
    for bad in ["a\r\nSet-Cookie: x=1", "a\nb", "a\0b", "a\x7Fb", "a\x01b"]:
      expect ValueError:
        r.setHeader("X-Echo", bad)
      expect ValueError:
        r.addHeader("X-Echo", bad)
    r.setHeader("X-Echo", "a\tb")
    check r.header("X-Echo") == "a\tb"
    expect ValueError:
      r.setHeader("Bad Name", "v")
    expect ValueError:
      r.setHeader("", "v")

  test "the headers the module owns cannot be set directly":
    let r = newSsrResponse()
    for name in ["Content-Type", "content-length", "Location", "Transfer-Encoding",
                 "Connection"]:
      expect ValueError:
        r.setHeader(name, "x")
      expect ValueError:
        r.addHeader(name, "x")
    check r.headers.len == 0

  test "setHeader replaces every header of the name, case-insensitively; addHeader keeps them":
    let r = newSsrResponse()
    r.addHeader("Vary", "Cookie")
    r.addHeader("vary", "Accept")
    check r.headers.len == 2
    r.setHeader("VARY", "Origin")
    check r.headers == @[("VARY", "Origin")]
    r.addHeader("X-A", "1")
    r.removeHeader("x-a")
    check r.header("X-A") == ""

suite "SsrResponse: Set-Cookie (RFC 6265 §4.1)":
  test "every attribute is written":
    check formatSetCookie("sid", "abc", CookieOptions(path: "/", domain: "forum.test",
      maxAge: some(60), expires: "Wed, 21 Oct 2026 07:28:00 GMT", secure: true,
      httpOnly: true, sameSite: sameSiteStrict)) ==
      "sid=abc; Path=/; Domain=forum.test; Max-Age=60; " &
      "Expires=Wed, 21 Oct 2026 07:28:00 GMT; Secure; HttpOnly; SameSite=Strict"
    check formatSetCookie("gone", "", CookieOptions(maxAge: some(0))) == "gone=; Max-Age=0"
    check formatSetCookie("plain", "v") == "plain=v"

  test "a value outside cookie-octet is refused":
    for bad in ["a,b", "a;b", "a b", "a\"b", "a\\b", "a\x7Fb"]:
      expect ValueError:
        discard formatSetCookie("n", bad)
    check formatSetCookie("n", "!#$%&'()*+-./09:<=>?@AZ[]^_`az{|}~") ==
      "n=!#$%&'()*+-./09:<=>?@AZ[]^_`az{|}~"

  test "a cookie name must be a token, an attribute value has no ; or controls":
    expect ValueError:
      discard formatSetCookie("", "v")
    expect ValueError:
      discard formatSetCookie("a=b", "v")
    expect ValueError:
      discard formatSetCookie("n", "v", CookieOptions(path: "/a;Domain=evil.test"))
    expect ValueError:
      discard formatSetCookie("n", "v", CookieOptions(domain: "a\r\nb"))

  test "setCookie adds one Set-Cookie header per cookie":
    let r = newSsrResponse()
    r.setCookie("a", "1")
    r.setCookie("b", "2", CookieOptions(httpOnly: true))
    check r.headers == @[("Set-Cookie", "a=1"), ("Set-Cookie", "b=2; HttpOnly")]

suite "SsrResponse: redirects, snapshots, the CSP nonce and commitment":
  test "a redirect takes 301, 302, 303, 307 or 308 and a non-empty location":
    let r = newSsrResponse()
    for bad in [200, 300, 304, 305, 309]:
      expect ValueError:
        r.redirect("/x", bad)
    expect ValueError:
      r.redirect("")
    expect ValueError:
      r.redirect("/a\r\nX-Injected: 1")
    check not r.isRedirect
    r.redirect("/next", 307)
    check r.status == 307 and r.location == "/next" and r.isRedirect
    check r.wireHeaders == @[("Location", "/next")]

  test "wireHeaders: the headers, then Location for a redirect only":
    let r = newSsrResponse()
    r.setHeader("X-A", "1")
    check r.wireHeaders == @[("X-A", "1")]
    r.redirect("/to")
    check r.wireHeaders == @[("X-A", "1"), ("Location", "/to")]

  test "restore puts back the status, content type, headers and redirect":
    let r = newSsrResponse()
    r.setHeader("X-Keep", "1")
    let snap = r.snapshot()
    r.status = 404
    r.contentType = "text/plain"
    r.setHeader("X-Drop", "1")
    r.redirect("/elsewhere", 303)
    r.restore(snap)
    check r.status == 200
    check r.contentType == defaultContentType
    check r.headers == @[("X-Keep", "1")]
    check not r.isRedirect and r.location == ""
    check r.wireHeaders == @[("X-Keep", "1")]

  test "the CSP nonce is generated once per response":
    let r = newSsrResponse()
    let n = r.cspNonce
    check n.len == 24
    check r.cspNonce == n
    check r.cspNonceSource == "'nonce-" & n & "'"
    check newSsrResponse().cspNonce != n

  test "every setter refuses once the response is committed":
    let r = newSsrResponse()
    r.markCommitted()
    check r.committed
    expect ResponseCommittedError:
      r.status = 201
    expect ResponseCommittedError:
      r.contentType = "text/plain"
    expect ResponseCommittedError:
      r.setHeader("X-A", "1")
    expect ResponseCommittedError:
      r.addHeader("X-A", "1")
    expect ResponseCommittedError:
      r.removeHeader("X-A")
    expect ResponseCommittedError:
      r.setCookie("a", "1")
    expect ResponseCommittedError:
      r.redirect("/x")
    expect ResponseCommittedError:
      r.restore(r.snapshot())
    check r.headers.len == 0 and r.status == 200
