## isonim/ssr/serializer.nim
##
## Data sent with a server-rendered page for the client to read while it
## hydrates (`_$HY.r`). The payload is the JSON text of a JSON value, with
## `<`, U+2028 and U+2029 escaped, read with `JSON.parse`: nothing in it can
## end the script element or open another one, and no part of it is
## evaluated as code.

import std/[json, strutils]

import ../core/large_text
import ./escape

proc scriptJson(value: JsonNode): string =
  # HTML parses script terminators even inside JavaScript string literals.
  # Escape payload characters, never the surrounding script element itself.
  ($value).replaceLarge("<", "\\u003c").replaceLarge("\u2028", "\\u2028").replaceLarge("\u2029", "\\u2029")

proc scriptStringLiteral*(text: string): string =
  ## `text` as a JavaScript string literal that is safe inside a `<script>`
  ## element: a JSON string with `<`, U+2028 and U+2029 escaped.
  scriptJson(%text)

proc scriptOpenTag*(nonce = ""): string =
  ## `<script>`, with the response's CSP nonce when there is one: a page
  ## served under a nonce-based Content-Security-Policy runs only the inline
  ## scripts that carry it.
  if nonce.len > 0: "<script nonce=\"" & escapeAttr(nonce) & "\">"
  else: "<script>"

proc resourceAssignment(id: string; data: JsonNode): string =
  # JSON.parse preserves own __proto__ properties. A JavaScript object literal
  # would instead interpret that spelling as a prototype declaration.
  let key = scriptJson(%id)
  let value = "JSON.parse(" & scriptJson(%($data)) & ")"
  if id == "__proto__":
    "Object.defineProperty(_$HY.r," & key & ",{value:" & value &
      ",enumerable:true,writable:true,configurable:true});"
  else:
    "_$HY.r[" & key & "]=" & value & ";"

proc serializeResourceData*(id: string; data: JsonNode; nonce = ""): string =
  ## Serializes resource data as a <script> tag for client hydration.
  ## The client reads _$HY.r[id] to restore resource state. `nonce` is the
  ## response's CSP nonce, put on the element when not empty.
  result = scriptOpenTag(nonce) & resourceAssignment(id, data) & "</script>"

proc serializeResources*(resources: openArray[(string, JsonNode)];
                         nonce = ""): string =
  ## Serializes multiple resources into a single script block, with the
  ## response's CSP nonce when `nonce` is not empty.
  if resources.len == 0: return ""
  result = scriptOpenTag(nonce)
  for (id, data) in resources:
    result.addLarge resourceAssignment(id, data)
  result.add "</script>"
