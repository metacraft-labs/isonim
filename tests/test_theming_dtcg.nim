## isonim/theming/dtcg -- the W3C DTCG token loader and alias resolver.
## Dual-target where the code is (`loadTokensFromStrings`); `loadTokens`
## reads files and so runs on the C target only.
##
## Moved unchanged from isonim-docs' resolver suite with the module. It
## proves the resolver (a) merges a `brand`/`alias`/`mapped` layering,
## (b) resolves a 3-level `{alias}` chain across those layers down to the
## concrete primitive, (c) errors on a dangling reference, and (d) errors
## on a cyclic reference -- and that the required sibling design-system
## files resolve a real 3-level mapped->alias->brand chain to its real hex
## primitive. Missing runtime fixtures fail the suite. No test doubles.

import std/[unittest, os, json, sets]
import isonim/theming/dtcg

const
  # A hermetic brand/alias/mapped layering in the exact DTCG shape the
  # real design system uses: `{"$type","$value"}` leaves, `{dotted.path}`
  # aliases, and cross-layer references (alias -> brand, mapped -> alias).
  brandJson = """
  {
    "colors": {
      "grey": {
        "50":  { "$type": "color", "$value": "#f3f3f3" },
        "900": { "$type": "color", "$value": "#111111" }
      },
      "base": {
        "blue": { "$type": "color", "$value": "#0055ff" }
      }
    },
    "scale": {
      "0": { "$type": "number", "$value": 0 },
      "4": { "$type": "number", "$value": 16 }
    }
  }
  """
  aliasJson = """
  {
    "colors": {
      "neutral": {
        "50": { "$type": "color", "$value": "{colors.grey.50}" }
      },
      "brand": {
        "primary": { "$type": "color", "$value": "{colors.base.blue}" }
      }
    }
  }
  """
  mappedJson = """
  {
    "colors": {
      "ui": {
        "text":   { "primary": { "$type": "color", "$value": "{colors.neutral.50}" } },
        "accent": { "$type": "color", "$value": "{colors.brand.primary}" }
      }
    }
  }
  """

suite "isonim/theming/dtcg -- loader and alias resolver":

  test "merges layers and resolves a 3-level mapped->alias->brand chain to the concrete primitive":
    let ts = loadTokensFromStrings([brandJson, aliasJson, mappedJson])

    # colors.ui.text.primary  -> {colors.neutral.50}   (mapped -> alias)
    #                          -> {colors.grey.50}      (alias -> brand)
    #                          -> #f3f3f3               (concrete)
    check ts.resolve("colors.ui.text.primary") == "#f3f3f3"

    # A second independent 3-level chain through a different primitive,
    # to prove it isn't hard-coded to one path.
    check ts.resolve("colors.ui.accent") == "#0055ff"

    # Intermediate hops resolve too (alias -> brand, 2 levels).
    check ts.resolve("colors.neutral.50") == "#f3f3f3"
    check ts.resolve("colors.brand.primary") == "#0055ff"

    # A concrete primitive resolves to itself.
    check ts.resolve("colors.grey.900") == "#111111"

    # Non-color scalars resolve and stringify (number token).
    check ts.resolve("scale.4") == "16"
    check ts.resolve("scale.0") == "0"

  test "exposes a typed category for the resolved token":
    let ts = loadTokensFromStrings([brandJson, aliasJson, mappedJson])
    check ts.categoryOf("colors.ui.accent") == tcColor
    check ts.categoryOf("scale.4") == tcNumber
    let rt = ts.resolveToken("colors.ui.text.primary")
    check rt.category == tcColor
    check rt.value == "#f3f3f3"
    check rt.key == "colors.ui.text.primary"

  test "errors on a dangling reference":
    # mapped points at colors.neutral.50, but the alias layer is absent, so
    # the chain hits a token that does not exist.
    let ts = loadTokensFromStrings([brandJson, mappedJson])
    check ts.contains("colors.ui.text.primary")   # the token itself exists
    check not ts.contains("colors.neutral.50")     # its target does not
    expect TokenError:
      discard ts.resolve("colors.ui.text.primary")

  test "errors on a direct dangling alias to a missing path":
    let bad = """
    { "a": { "$type": "color", "$value": "{does.not.exist}" } }
    """
    let ts = loadTokensFromStrings([bad])
    expect TokenError:
      discard ts.resolve("a")

  test "errors on a cyclic reference":
    let cyclic = """
    {
      "a": { "$type": "color", "$value": "{b}" },
      "b": { "$type": "color", "$value": "{c}" },
      "c": { "$type": "color", "$value": "{a}" }
    }
    """
    let ts = loadTokensFromStrings([cyclic])
    expect TokenError:
      discard ts.resolve("a")

  test "resolves a real design-system 3-level chain":
    # The declared execute-edge inputs are the real sibling token files.
    # Missing prerequisites fail the test instead of turning it into a skip.
    # The generic loader consumes the REAL DTCG files unchanged and resolves a
    # real mapped -> alias -> brand chain to its real primitive.
    let dsRoot = "../codetracer-design-system"
    let brand = dsRoot / "brand" / "brand.json"
    let aliasF = dsRoot / "alias" / "alias.json"
    let mapped = dsRoot / "mapped" / "mapped.json"
    require fileExists(brand) and fileExists(aliasF) and fileExists(mapped)
    let ts = loadTokens(brand, aliasF, mapped)
    # colors.ui.text.primary.headings
    #   -> {colors.neutral.50} -> {colors.grey.50} -> #f3f3f3
    check ts.resolve("colors.ui.text.primary.headings") == "#f3f3f3"
    check ts.categoryOf("colors.ui.text.primary.headings") == tcColor
    # The merged set carries hundreds of tokens from all three layers.
    check ts.len > 100

suite "isonim/theming/dtcg -- token categories":

  test "every DTCG $type maps to its category":
    # One token per `$type` string the category enum names.
    var doc = newJObject()
    for c in TokenCategory:
      if c == tcOther: continue
      doc[$c] = %*{"$type": $c, "$value": "x"}
    let ts = loadTokensFromStrings([$doc])
    for c in TokenCategory:
      if c == tcOther: continue
      check ts.categoryOf($c) == c
    check ts.categoryOf("dimension") == tcDimension
    check ts.categoryOf("shadow") == tcShadow
    check ts.categoryOf("fontFamilies") == tcFontFamily

  test "an unknown or missing $type is tcOther":
    let ts = loadTokensFromStrings(["""
    {
      "d": { "$type": "duration", "$value": "200ms" },
      "untyped": { "$value": "plain" }
    }
    """])
    check ts.categoryOf("d") == tcOther
    check ts.categoryOf("untyped") == tcOther
    check ts.resolveToken("untyped").category == tcOther

  test "categoryOf and resolveToken raise TokenError for an unknown key":
    let ts = loadTokensFromStrings([brandJson])
    expect TokenError:
      discard ts.categoryOf("no.such.token")
    expect TokenError:
      discard ts.resolveToken("no.such.token")

suite "isonim/theming/dtcg -- concrete values":

  test "only a string wrapped in braces on both ends is an alias":
    let ts = loadTokensFromStrings(["""
    {
      "open":  { "$type": "text", "$value": "{not an alias" },
      "close": { "$type": "text", "$value": "not an alias}" },
      "mid":   { "$type": "text", "$value": "a {b} c" }
    }
    """])
    check ts.resolve("open") == "{not an alias"
    check ts.resolve("close") == "not an alias}"
    check ts.resolve("mid") == "a {b} c"

  test "numbers, booleans and null render as a CSS emitter would":
    let ts = loadTokensFromStrings(["""
    {
      "intFloat":  { "$type": "number", "$value": 16.0 },
      "fraction":  { "$type": "number", "$value": 1.5 },
      "negative":  { "$type": "number", "$value": -0.25 },
      "yes":       { "$type": "text", "$value": true },
      "no":        { "$type": "text", "$value": false },
      "nothing":   { "$type": "text", "$value": null }
    }
    """])
    # An integral float drops its fraction, so 16.0 emits as 16.
    check ts.resolve("intFloat") == "16"
    check ts.resolve("fraction") == "1.5"
    check ts.resolve("negative") == "-0.25"
    check ts.resolve("yes") == "true"
    check ts.resolve("no") == "false"
    check ts.resolve("nothing") == ""

  test "a composite value resolves to its JSON, losing nothing":
    let ts = loadTokensFromStrings(["""
    {
      "type": {
        "heading": {
          "$type": "typography",
          "$value": { "fontFamily": "Inter", "fontSize": 24, "lineHeight": 1.25 }
        }
      },
      "ui": { "heading": { "$type": "typography", "$value": "{type.heading}" } }
    }
    """])
    let expected = %*{"fontFamily": "Inter", "fontSize": 24, "lineHeight": 1.25}
    check parseJson(ts.resolve("type.heading")) == expected
    # Through an alias too.
    check parseJson(ts.resolve("ui.heading")) == expected
    check ts.categoryOf("ui.heading") == tcTypography

suite "isonim/theming/dtcg -- flattening and merging":

  test "a node with $value is a leaf: its other keys are not tokens":
    let ts = loadTokensFromStrings(["""
    {
      "a": {
        "$type": "color",
        "$value": "#010203",
        "nested": { "$type": "color", "$value": "#040506" }
      }
    }
    """])
    check ts.len == 1
    check "a" in ts
    check "a.nested" notin ts
    check ts.resolve("a") == "#010203"

  test "$-prefixed metadata keys are ignored, never flattened":
    let ts = loadTokensFromStrings(["""
    {
      "$description": "top-level metadata",
      "colors": {
        "$description": "group metadata",
        "$extensions": {
          "vendor": { "hidden": { "$type": "color", "$value": "#ffffff" } }
        },
        "red": { "$type": "color", "$value": "#ff0000",
                 "$extensions": { "x": { "$value": "y" } } }
      }
    }
    """])
    check ts.len == 1
    var all: seq[string]
    for k in ts.keys: all.add k
    check all == @["colors.red"]

  test "len counts every token of every layer":
    let ts = loadTokensFromStrings([brandJson, aliasJson, mappedJson])
    # brand: 5 tokens, alias: 2, mapped: 2.
    check ts.len == 9
    check loadTokensFromStrings([brandJson]).len == 5
    check loadTokensFromStrings(newSeq[string]()).len == 0

  test "keys yields every dotted path of the merged set":
    let ts = loadTokensFromStrings([brandJson, aliasJson, mappedJson])
    var got: seq[string]
    for k in ts.keys: got.add k
    check got.toHashSet == toHashSet([
      "colors.grey.50", "colors.grey.900", "colors.base.blue",
      "scale.0", "scale.4",
      "colors.neutral.50", "colors.brand.primary",
      "colors.ui.text.primary", "colors.ui.accent"])
    check got.len == ts.len

  test "merges any number of layers, in any order":
    let extra = """
    { "colors": { "ui": { "link": { "$type": "color", "$value": "{colors.ui.accent}" } } } }
    """
    for docs in [@[brandJson, aliasJson, mappedJson, extra],
                 @[extra, mappedJson, aliasJson, brandJson]]:
      let ts = loadTokensFromStrings(docs)
      check ts.len == 10
      # A 4-level chain: extra -> mapped -> alias -> brand.
      check ts.resolve("colors.ui.link") == "#0055ff"
