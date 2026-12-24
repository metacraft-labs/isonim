## The MessageFormat 2 message a `Tn` literal compiles to, written and read
## back. A catalog stores the message; its key hashes the count name and the
## two forms, so a reader recovers them from the text. One module does both,
## so the two cannot disagree. Runs in the Nim VM and on the C and JS backends.

import std/strutils
import ./mf2/scan

type PluralParts* = object
  count*, singular*, plural*: string

proc inputDeclaration*(name, function: string): string =
  ".input {$" & name & " :" & function & "}\n"

proc pluralSource*(declarations: string, parts: PluralParts): string =
  ## The message of `Tn(singular, plural)`, after the declarations of `vars`.
  declarations & inputDeclaration(parts.count, "number") &
    ".match $" & parts.count & "\none {{" & parts.singular & "}}\n* {{" &
    parts.plural & "}}"

proc isSimplePattern(text: string): bool =
  try: not scanMf2(text).complex
  except Mf2ScanError: false

proc readPluralSource*(source: string, parts: var PluralParts): bool =
  ## Whether `source` is exactly what `pluralSource` writes, after any leading
  ## `.input` declarations, and its parts if so.
  const
    input = ".input {$"
    between = "}}\n* {{"
  var at = 0
  var count = ""
  while source.continuesWith(input, at):
    let ends = source.find('\n', at)
    if ends < 0: return false
    let declaration = source[at .. ends]
    let nameEnd = declaration.find(' ', input.len)
    if nameEnd < 0: return false
    count = declaration[input.len ..< nameEnd]
    if declaration != inputDeclaration(count, "number") and
       declaration != inputDeclaration(count, "string"): return false
    at = ends + 1
  if count.len == 0: return false
  let head = inputDeclaration(count, "number") & ".match $" & count & "\none {{"
  let start = at - inputDeclaration(count, "number").len
  if start < 0 or not source.continuesWith(head, start): return false
  let body = source[start + head.len .. ^1]
  let split = body.find(between)
  if split < 0 or not body.endsWith("}}") or
     body.len < split + between.len + 2: return false
  parts = PluralParts(count: count, singular: body[0 ..< split],
                      plural: body[split + between.len ..< body.len - 2])
  isSimplePattern(parts.singular) and isSimplePattern(parts.plural)
