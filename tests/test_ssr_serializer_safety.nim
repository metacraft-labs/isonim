## Resource scripts must remain HTML-safe for untrusted keys and JSON strings.
## No mocks: browser execution is also exercised by the experiments SSR fixture.
import std/[json, strutils]
import isonim/ssr/serializer
let payload = "</script><script>globalThis.injected=1</script>"
for script in [serializeResourceData(payload, %payload), serializeResources([(payload, %payload)])]:
  doAssert script.startsWith("<script>_$HY.r[")
  doAssert script.endsWith(";</script>")
  doAssert script.count("</script>") == 1
  doAssert not script.contains(payload)
  doAssert script.contains("\\u003c/script>")
let quote = serializeResourceData("x\";globalThis.injected=1;//", %"ok")
doAssert quote.contains("x\\\";globalThis.injected=1;//")
echo "SSR resource script safety passed"

# A nonce is put on the element when given (a page under a nonce-based CSP
# runs only the inline scripts that carry it), escaped as an attribute; with
# none the output is unchanged.
let withNonce = serializeResources([("x", %1)], nonce = "n0\"x")
doAssert withNonce.startsWith("<script nonce=\"n0&quot;x\">_$HY.r[")
doAssert withNonce.count("</script>") == 1
doAssert serializeResourceData("x", %1, nonce = "n1").startsWith("<script nonce=\"n1\">")
doAssert serializeResources([("x", %1)]) == "<script>_$HY.r[\"x\"]=JSON.parse(\"1\");</script>"
echo "SSR resource script nonce passed"
