## The lenient typed decoder of the browser clients
## (src/isonim/routing/json_decode.nim), on the C target.
##
## Its module doc promises: strings, booleans, integers, floats, enums by
## name, `Option`, `seq`, objects and refs to objects are decoded; a
## missing or mistyped field takes its type's default value (an `Option`,
## `none`), unknown fields are ignored, and nothing raises.  Each test
## checks one of those promises on the real `fromJsonLite` / `decodeInto`.
## The decoder is target-independent apart from the 64-bit rule, which
## tests/fixtures/json_decode_int64.nim covers on the JS target.  No mocks.

import std/[json, options, unittest]
import isonim/routing/json_decode

type
  Kind = enum
    kAlpha = "alpha", kBeta = "beta"

  Inner = object
    n*: int

  Rec = object
    s*: string
    b*: bool
    i*: int
    f*: float
    k*: Kind
    o*: Option[int]
    xs*: seq[int]
    inner*: ref Inner

suite "json_decode: values":
  test "every supported field kind is decoded":
    let r = fromJsonLite[Rec](%*{"s": "x", "b": true, "i": 3, "f": 1.5,
      "k": "beta", "o": 4, "xs": [1, 2], "inner": {"n": 9}})
    check r.s == "x"
    check r.b
    check r.i == 3
    check r.f == 1.5
    check r.k == kBeta
    check r.o == some(4)
    check r.xs == @[1, 2]
    check not r.inner.isNil
    check r.inner.n == 9

  test "a JSON integer decodes into a float field":
    # JSON.stringify writes 2.0 as 2, which parses as an integer.
    check fromJsonLite[float](%2) == 2.0
    check fromJsonLite[Rec](%*{"f": 2}).f == 2.0

  test "an integral number written with a fraction decodes into an integer field":
    check fromJsonLite[int](parseJson("3.0")) == 3

  test "an enum is decoded by its name":
    check fromJsonLite[Kind](%"beta") == kBeta
    check fromJsonLite[Kind](%"alpha") == kAlpha

  test "a boolean false is false":
    check not fromJsonLite[bool](%false)
    check not fromJsonLite[Rec](%*{"b": false}).b

suite "json_decode: missing and mistyped fields take the default":
  test "a mistyped field is its type's default":
    let r = fromJsonLite[Rec](%*{"s": 1, "b": "yes", "i": "3", "k": "gamma",
                                 "xs": "no"})
    check r.s == ""
    check not r.b
    check r.i == 0
    check r.k == kAlpha
    check r.xs.len == 0

  test "an Option is none when missing or null, nothing raises":
    check fromJsonLite[Rec](%*{}).o.isNone
    check fromJsonLite[Rec](%*{"o": nil}).o.isNone
    check fromJsonLite[Option[string]](newJNull()).isNone

  test "a document that is not an object gives the default object":
    let r = fromJsonLite[Rec](%*[1, 2])
    check r.s == ""
    check r.i == 0

  test "unknown fields are ignored":
    check fromJsonLite[Inner](%*{"n": 2, "zzz": true}).n == 2

suite "json_decode: decodeInto fills its target":
  test "a seq is replaced, not appended to":
    var xs = @[7, 8, 9]
    decodeInto(%*[1], xs)
    check xs == @[1]
