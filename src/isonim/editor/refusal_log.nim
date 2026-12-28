## The technical side of a refusal.
##
## A refusal says on screen what the user can and cannot do. What a programmer
## needs to set the project up -- which owner, key or file is missing -- goes to
## the browser console instead, once per act. Call it where the user acts, never
## where a row or tooltip is drawn, or every render would log it again.

type Refusal* = object
  ## Why something is refused, or empty when it is not. ``detail`` belongs to
  ## ``text``: the two are always set and passed on together.
  text*: string
    ## What the user reads.
  detail*: string
    ## What a programmer needs besides, or "".

func refused*(text: string; detail = ""): Refusal =
  Refusal(text: text, detail: detail)

func len*(refusal: Refusal): int = refusal.text.len
  ## 0 when nothing is refused.

const InlineDeclarationDetail* =
  "The native source writer cannot edit this inline declaration."

func noDeclarationDetail*(property: string): string =
  "No editable source declaration in this project owns " & property & "."

proc refusalLogLine*(message, detail: string; file = ""; line = 0;
    property = ""; schemaKey = ""): string =
  ## One console line, or "" when there is no detail to add.
  if detail.len == 0: return ""
  result = "IsoNim editor: " & message & " Detail: " & detail
  var where: seq[string] = @[]
  if property.len > 0: where.add "property " & property
  if file.len > 0:
    where.add "file " & file & (if line > 0: ":" & $line else: "")
  if schemaKey.len > 0: where.add "key " & schemaKey
  for i, part in where:
    result.add (if i == 0: " [" else: ", ") & part
  if where.len > 0: result.add "]"

proc logRefusal*(message, detail: string; file = ""; line = 0;
    property = ""; schemaKey = "") =
  ## Writes `refusalLogLine` to the browser console. A native build has no
  ## console of its own and writes nothing.
  let text = refusalLogLine(message, detail, file, line, property, schemaKey)
  if text.len == 0: return
  when defined(js):
    let shown = text.cstring
    {.emit: ["console.warn(", shown, ");"].}
