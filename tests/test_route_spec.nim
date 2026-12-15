## The helpers of the typed route manifest's generated code
## (src/isonim/routing/route_spec.nim): pattern parameters, the `.json`
## suffix rule, path and query encoding, building a path, a query string
## and a JSON body from a request object, the samples of the generated
## policy tests, and the page-data script.
##
## Each test checks a promise of the module's doc comments on the real
## procs.  The samples are also checked end to end: a sample path, matched
## against its pattern and decoded by the dispatch's own `decodeRequest`,
## gives a request of the declared type (a sample must be "a value valid
## for the request field's type").  No mocks, no timing.

import std/[json, options, strutils, unittest]
import isonim/routing/[match, route_spec, route_dispatch]

type
  Color = enum
    cRed = "red", cBlue = "blue"

  TopicRequest = object
    slug*: string
    id*: int
    page*: Option[int]
    tags*: seq[string]

  ColorRequest = object
    color*: Color
    flag*: bool
    note*: string

  NoteRequest = object
    id*: int
    title*: string
    draft*: bool
    color*: Color
    extra*: Option[string]
    labels*: seq[string]

suite "route_spec: pattern parameters":
  test "patternParams lists the :param names in order":
    check patternParams("/t/:slug/:id") == @["slug", "id"]
    check patternParams("/latest").len == 0

  test "a bare ':' segment names no parameter":
    check patternParams("/a/:/b").len == 0

  test "jsonSuffixApplies only when the pattern ends in a parameter":
    check jsonSuffixApplies("/t/:slug/:id")
    check not jsonSuffixApplies("/latest")
    check not jsonSuffixApplies("/u/:username/summary")

suite "route_spec: encoding":
  test "encodePathSegment keeps the RFC 3986 unreserved characters and percent-encodes the rest":
    check encodePathSegment("aZ09-._~") == "aZ09-._~"
    check encodePathSegment("a b/c?") == "a%20b%2Fc%3F"
    check encodePathSegment("é") == "%C3%A9"

  test "encodeQueryComponent is form encoding: space as +, * kept, ~ encoded":
    check encodeQueryComponent("a b") == "a+b"
    check encodeQueryComponent("x*y") == "x*y"
    check encodeQueryComponent("a~b&c=d") == "a%7Eb%26c%3Dd"

suite "route_spec: building requests":
  test "buildPath fills each :param from the request field of that name, percent-encoded":
    let req = TopicRequest(slug: "hello world/2", id: 7)
    check buildPath("/t/:slug/:id", req) == "/t/hello%20world%2F2/7"

  test "buildPathFrom raises ValueError for a :param the values lack":
    expect ValueError:
      discard buildPathFrom("/t/:slug/:id", [("slug", "x")])

  test "the path of a pattern without segments is /":
    check buildPathFrom("/", newSeq[(string, string)]()) == "/"

  test "fieldValues leaves an unset Option out and gives a set one, one pair per seq element":
    let unset = fieldValues(TopicRequest(slug: "s", id: 1))
    check unset == @[("slug", "s"), ("id", "1")]
    let full = fieldValues(TopicRequest(slug: "s", id: 1, page: some(3),
                                        tags: @["a", "b"]))
    check full == @[("slug", "s"), ("id", "1"), ("page", "3"),
                    ("tags", "a"), ("tags", "b")]

  test "queryString joins the fields other than the excluded ones with &":
    let req = TopicRequest(slug: "s", id: 1, page: some(2), tags: @["x y"])
    check queryString(req, ["slug", "id"]) == "page=2&tags=x+y"
    check queryStringFrom([("a", "1"), ("b", "2"), ("c", "3")], ["b"]) == "a=1&c=3"

  test "bodyJson holds the fields other than the excluded ones; an unset Option is left out":
    let unset = bodyJson(TopicRequest(slug: "s", id: 1), ["slug"])
    check unset == %*{"id": 1, "tags": []}
    let full = bodyJson(TopicRequest(slug: "s", id: 1, page: some(4)), ["slug"])
    check full == %*{"id": 1, "page": 4, "tags": []}

suite "route_spec: samples for the policy tests":
  test "a sample path decodes to the request type through the dispatch":
    for pattern in ["/n/:id/:title/:draft/:color", "/n/:color/:id"]:
      let path = samplePath[NoteRequest](pattern)
      let m = matchPath(parsePattern(pattern), path)
      check m.matched
      # The fields the path does not carry come from the sample body.
      let req = decodeRequest[NoteRequest](m.params, @[],
                                           sampleBody[NoteRequest](pattern))
      check req.color == cRed

  test "an enum path parameter is sampled by one of its names":
    check samplePath[ColorRequest]("/c/:color") == "/c/red"

  test "sampleBody holds every non-path field but Options and seqs":
    let body = sampleBody[NoteRequest]("/n/:id")
    check not body.hasKey("id")
    check not body.hasKey("extra")
    check not body.hasKey("labels")
    check body["title"] == %"sample"
    check body["color"] == %"red"
    check body.hasKey("draft")

  test "sampleQuery leaves the path parameters, Options and seqs out":
    check sampleQuery[NoteRequest]("/n/:id/:title") == "draft=true&color=red"

  test "a sample body and query decode to the request type through the dispatch":
    let pattern = "/n/:id"
    let path = samplePath[NoteRequest](pattern)
    let m = matchPath(parsePattern(pattern), path)
    let fromBody = decodeRequest[NoteRequest](m.params, @[],
                                              sampleBody[NoteRequest](pattern))
    check fromBody.title == "sample"
    var query: seq[(string, string)]
    for kv in sampleQuery[NoteRequest](pattern).split('&'):
      let p = kv.split('=', 1)
      query.add((p[0], p[1]))
    let fromQuery = decodeRequest[NoteRequest](m.params, query, nil)
    check fromQuery.color == cRed

suite "route_spec: page data":
  test "the page-data script escapes < so </script> cannot end it early":
    let s = pageDataScript("{\"x\":\"</script><b>\"}")
    check s == "<script type=\"application/json\" id=\"isonim-page-data\">" &
      "{\"x\":\"\\u003c/script>\\u003cb>\"}</script>"
    check parseJson(escapeScriptJson("{\"x\":\"<\"}"))["x"] == %"<"
