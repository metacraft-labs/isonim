import unittest
import std/[json, strutils]
import isonim/ssr/escape
import isonim/ssr/markers
import isonim/ssr/renderer
import isonim/ssr/serializer
import isonim/rxcore

suite "SSR - Escape":
  test "test_escape_html_owasp":
    check escapeHtml("<script>alert('xss')</script>") ==
      "&lt;script&gt;alert('xss')&lt;/script&gt;"
    check escapeHtml("a & b") == "a &amp; b"
    check escapeHtml("no special chars") == "no special chars"
    check escapeAttr("say \"hello\"") == "say &quot;hello&quot;"
    check escapeAttr("a & b") == "a &amp; b"
    check escapeAttr("no special chars") == "no special chars"

suite "SSR - Render":
  test "test_render_to_string_basic":
    let html = renderToString(proc(): string =
      ssrElement("div", {"class": "container"},
        ssrElement("h1", children = escapeHtml("Hello World")))
    )
    check "<div" in html
    check "class=\"container\"" in html
    check "<h1>Hello World</h1>" in html
    check "</div>" in html

  test "test_hydration_markers_present":
    let html = renderToString(proc(): string =
      ssrElement("div", needsId = true, children =
        ssrElement("span", needsId = true, children = "dynamic"))
    )
    check "data-hk=\"1\"" in html
    check "data-hk=\"2\"" in html

  test "test_hydration_script_generation":
    let script = generateHydrationScript()
    check "<script>" in script
    check "window._$HY" in script
    check "data-hk" in script
    check "click" in script
    check "input" in script
    check "<!--xs-->" in script
    # With nonce
    let scriptNonce = generateHydrationScript(nonce = "abc123")
    check "nonce=\"abc123\"" in scriptNonce
    # The nonce is an attribute value: a `"` or `&` in it is escaped, so it
    # cannot end the attribute early and add another one.
    let scriptQuoted = generateHydrationScript(nonce = "n0\" data-x=\"1&")
    check scriptQuoted.startsWith(
      "<script nonce=\"n0&quot; data-x=&quot;1&amp;\">")
    check "data-x=\"" notin scriptQuoted

  test "test_ssr_for_component":
    let items = @["apple", "banana", "cherry"]
    let html = renderToString(proc(): string =
      ssrElement("ul", children =
        ssrFor(items, proc(item: string, index: int): string =
          ssrElement("li", children = escapeHtml(item))))
    )
    check "<ul>" in html
    check "<li>apple</li>" in html
    check "<li>banana</li>" in html
    check "<li>cherry</li>" in html
    check "</ul>" in html

  test "test_ssr_show_component":
    # Condition true: renders body
    let htmlTrue = renderToString(proc(): string =
      ssrShow(true,
        body = proc(): string = ssrElement("p", children = "visible"),
        fallback = proc(): string = ssrElement("p", children = "hidden"))
    )
    check "<p>visible</p>" in htmlTrue
    check "hidden" notin htmlTrue

    # Condition false: renders fallback
    let htmlFalse = renderToString(proc(): string =
      ssrShow(false,
        body = proc(): string = ssrElement("p", children = "visible"),
        fallback = proc(): string = ssrElement("p", children = "hidden"))
    )
    check "<p>hidden</p>" in htmlFalse
    check "visible" notin htmlFalse

    # Condition false, no fallback: empty
    let htmlNoFallback = renderToString(proc(): string =
      ssrShow(false,
        body = proc(): string = ssrElement("p", children = "visible"))
    )
    check htmlNoFallback == ""

  test "test_ssr_resource_serialization":
    let data = %*{"name": "Alice", "age": 30}
    let script = serializeResourceData("user-1", data)
    check "<script>" in script
    check "_$HY.r[\"user-1\"]=" in script
    check "</script>" in script

    # Multiple resources
    let multi = serializeResources(@[
      ("res-a", %*{"x": 1}),
      ("res-b", %*{"y": 2})
    ])
    check "_$HY.r[\"res-a\"]=" in multi
    check "_$HY.r[\"res-b\"]=" in multi
    # Single script block
    var scriptCount = 0
    for i in 0 ..< multi.len - 7:
      if multi[i ..< i + 8] == "<script>":
        inc scriptCount
    check scriptCount == 1

    # Empty resources
    check serializeResources(@[]) == ""

suite "SSR - Element helpers":
  test "attribute names and values are escaped":
    check ssrElement("a", {"title": "x\"y&z"}) == "<a title=\"x&quot;y&amp;z\"></a>"
    check ssrElement("a", {"x<y>": "1"}) == "<a x&lt;y&gt;=\"1\"></a>"

  test "void elements close themselves and take no children":
    for tag in ["area", "base", "br", "col", "embed", "hr", "img", "input",
                "keygen", "link", "menuitem", "meta", "param", "source",
                "track", "wbr"]:
      check ssrElement(tag, {"id": "v"}, children = "ignored") ==
        "<" & tag & " id=\"v\" />"
    check ssrElement("div", children = "x") == "<div>x</div>"
    check ssrElement("span") == "<span></span>"

  test "a boolean attribute is present only for a value other than empty or false":
    check ssrAttribute("disabled", "true", isBoolean = true) == " disabled"
    check ssrAttribute("disabled", "disabled", isBoolean = true) == " disabled"
    check ssrAttribute("disabled", "false", isBoolean = true) == ""
    check ssrAttribute("disabled", "", isBoolean = true) == ""

  test "an attribute with a value is written escaped, an empty one not at all":
    check ssrAttribute("title", "say \"hi\" & go") ==
      " title=\"say &quot;hi&quot; &amp; go\""
    check ssrAttribute("title", "") == ""

  test "styles are joined with semicolons and their values escaped":
    check ssrStyle([("color", "red")]) == "color:red"
    check ssrStyle([("color", "red"), ("width", "1px"), ("height", "2px")]) ==
      "color:red;width:1px;height:2px"
    check ssrStyle([("font-family", "\"A&B\"")]) == "font-family:&quot;A&amp;B&quot;"
    check ssrStyle([]) == ""

  test "a class list holds the active names, space-separated and escaped":
    check ssrClassList([("a", true), ("b", false), ("c", true), ("d", true)]) ==
      "a c d"
    check ssrClassList([("off", false)]) == ""
    check ssrClassList([("x<y", true)]) == "x&lt;y"

  test "ssrFor passes each item's index":
    let html = ssrFor(@["a", "b", "c"], proc(item: string, index: int): string =
      item & $index)
    check html == "a0b1c2"

suite "SSR - Hydratable renders":
  test "renderToString prefixes every key with its render id":
    let html = renderToString(proc(): string =
      ssrElement("div", needsId = true, children =
        ssrElement("span", needsId = true)), renderId = "r7-")
    check "data-hk=\"r7-1\"" in html
    check "data-hk=\"r7-2\"" in html

  test "renderToString disposes the root it renders in":
    var cleaned = 0
    discard renderToString(proc(): string =
      onCleanup(proc() = inc cleaned)
      "<p></p>")
    check cleaned == 1

  test "a nested hydratable render gives the outer one its count and prefix back":
    var keys: seq[string]
    withHydrationKeys("o"):
      keys.add nextHydrationKey()
      withHydrationKeys("i"):
        keys.add nextHydrationKey()
        keys.add nextHydrationKey()
      keys.add nextHydrationKey()
    check keys == @["o1", "i1", "i2", "o2"]
    check not hydrationKeysActive()

  test "a later part of a page continues the count where the earlier ended":
    var used = 0
    withHydrationKeys(""):
      check hydrationKeysUsed() == 0
      discard nextHydrationKey()
      discard nextHydrationKey()
      used = hydrationKeysUsed()
    check used == 2
    var next = ""
    withHydrationKeysFrom("", used + 1):
      next = nextHydrationKey()
    check next == "3"

  test "resetHydrationCounter restarts the current render's count":
    var keys: seq[string]
    withHydrationKeys("p"):
      keys.add nextHydrationKey()
      keys.add nextHydrationKey()
      resetHydrationCounter()
      keys.add nextHydrationKey()
    check keys == @["p1", "p2", "p1"]

  test "hydration keys count from 1":
    expect AssertionDefect:
      discard beginHydratableRender("", firstKey = 0)

  test "the hydration script records the listed events":
    let script = generateHydrationScript(@["click", "input", "keydown"])
    check "[\"click\",\"input\",\"keydown\"].forEach" in script
    check "[\"click\",\"input\"].forEach" in generateHydrationScript()
    check "[\"click\",\"input\",\"change\",\"submit\",\"keydown\"].forEach" in
      generateHydrationScript(recordingHydrationEvents)

suite "SSR - Resource scripts":
  test "a one-character nonce is still put on the element":
    check serializeResourceData("x", %1, nonce = "a").startsWith("<script nonce=\"a\">")

  test "a resource named __proto__ is stored as an own enumerable entry":
    let script = serializeResourceData("__proto__", %*{"v": 1})
    check "_$HY.r[\"__proto__\"]" notin script
    check script == "<script>Object.defineProperty(_$HY.r,\"__proto__\"," &
      "{value:JSON.parse(\"{\\\"v\\\":1}\"),enumerable:true,writable:true," &
      "configurable:true});</script>"
