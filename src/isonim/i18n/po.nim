## gettext PO files whose messages are MessageFormat 2 patterns.
##
## A typed ID is `msgctxt "id:<ID>"`; a literal is its context (absent when
## it has none) and its source text; `msgstr` is the translation. Plurals live
## inside the pattern, so `msgid_plural` and `msgstr[n]` are refused. The
## header names `Language`, `Content-Type: text/plain; charset=UTF-8` and
## `X-L10N-Format: messageformat-2`, and has no `Plural-Forms`.
##
## The reader keeps every entry's lines as it read them, and the writer gives
## back an entry nobody changed exactly as read; a changed entry is written in
## the canonical layout. It runs in the Nim VM and on the C and JS backends.

import std/strutils
import ./msgkey, ./plural_source

type
  PoError* = object of ValueError
    line*: int

  PoEntry* = object
    translatorComments*: seq[string]  ## `# …`
    extractedComments*: seq[string]   ## `#. …`
    references*: seq[string]          ## `#: file:line …`, one per location
    flags*: seq[string]               ## `#, fuzzy, …`
    hasPrevCtx*, hasPrevId*: bool
    prevCtx*, prevId*: string         ## `#| msgctxt`, `#| msgid`
    hasCtx*: bool
    ctx*, msgid*, msgstr*: string
    obsolete*: bool                   ## `#~`
    raw: seq[string]                  ## the lines read, blank lines before it included
    readAs: string                    ## its canonical form when read

  PoCatalog* = object
    entries*: seq[PoEntry]            ## the header, if any, is entries[0]
    trailing: seq[string]

const formatHeader* = "X-L10N-Format"

proc poError(msg: string, line: int) {.noreturn.} =
  var e = newException(PoError, msg & " (line " & $line & ")")
  e.line = line
  raise e

proc quotePo*(s: string): string =
  result = "\""
  for c in s:
    case c
    of '\\': result.add "\\\\"
    of '"': result.add "\\\""
    of '\n': result.add "\\n"
    of '\t': result.add "\\t"
    of '\r': result.add "\\r"
    else: result.add c
  result.add '"'

proc unquotePo(s: string, line: int): string =
  let t = s.strip
  if t.len < 2 or t[0] != '"' or t[^1] != '"': poError("expected a quoted string", line)
  var i = 1
  while i < t.len - 1:
    let c = t[i]
    if c == '\\':
      inc i
      case t[i]
      of 'n': result.add '\n'
      of 't': result.add '\t'
      of 'r': result.add '\r'
      of '\\': result.add '\\'
      of '"': result.add '"'
      else: poError("unknown escape \\" & t[i], line)
    elif c == '"': poError("unescaped quote", line)
    else: result.add c
    inc i

proc field(keyword, value, prefix: string): string =
  ## `keyword "value"`, split after each newline when the value has several
  ## lines, as gettext writes it.
  let body = value.split('\n')
  if body.len <= 1 or (body.len == 2 and body[1].len == 0):
    return prefix & keyword & " " & quotePo(value) & "\n"
  result = prefix & keyword & " \"\"\n"
  for i, part in body:
    if i < body.high: result.add prefix & quotePo(part & "\n") & "\n"
    elif part.len > 0: result.add prefix & quotePo(part) & "\n"

proc canonical(e: PoEntry): string =
  for c in e.translatorComments: result.add(if c.len > 0: "# " & c & "\n" else: "#\n")
  for c in e.extractedComments: result.add "#. " & c & "\n"
  if e.references.len > 0: result.add "#: " & e.references.join(" ") & "\n"
  if e.flags.len > 0: result.add "#, " & e.flags.join(", ") & "\n"
  if e.hasPrevCtx: result.add field("msgctxt", e.prevCtx, "#| ")
  if e.hasPrevId: result.add field("msgid", e.prevId, "#| ")
  let p = if e.obsolete: "#~ " else: ""
  if e.hasCtx: result.add field("msgctxt", e.ctx, p)
  result.add field("msgid", e.msgid, p)
  result.add field("msgstr", e.msgstr, p)

proc isFuzzy*(e: PoEntry): bool = "fuzzy" in e.flags
proc isHeader*(e: PoEntry): bool = not e.hasCtx and e.msgid.len == 0 and not e.obsolete

proc parsePo*(text: string): PoCatalog =
  ## Reads a PO file; raises `PoError` with the line number on malformed
  ## input and on gettext plural forms. An entry ends at a blank line, or
  ## where a line that continues no string follows its `msgstr`.
  let lines = text.split('\n')
  var pending: seq[string]   # the blank lines before the entry, then its lines
  var e = PoEntry()
  var started = false
  var target = ""            # the field a continuation string appends to
  var ctxLine = 0
  template finish() =
    if started:
      e.raw = pending
      e.readAs = canonical(e)
      result.entries.add e
      e = PoEntry()
      pending = @[]
      started = false
      target = ""
  for idx, raw in lines:
    let n = idx + 1
    let line = raw.strip(leading = false)
    if line.len == 0:
      finish()
      pending.add raw
      continue
    var body = line
    var obsolete, previous, comment = false
    if body.startsWith("#~"):
      obsolete = true
      body = body[2 .. ^1].strip(trailing = false)
    elif body.startsWith("#|"):
      previous = true
      body = body[2 .. ^1].strip(trailing = false)
    elif body.startsWith("#"):
      comment = true
    let continuation = not comment and body.startsWith("\"")
    if started and target == "msgstr" and not continuation: finish()
    pending.add raw
    started = true
    if comment:
      let kind = if body.len > 1: body[1] else: ' '
      let rest = if body.len > 2: body[2 .. ^1].strip else: ""
      case kind
      of '.': e.extractedComments.add rest
      of ':': e.references.add rest.splitWhitespace
      of ',':
        for f in rest.split(','):
          if f.strip.len > 0: e.flags.add f.strip
      else: e.translatorComments.add body[1 .. ^1].strip
      continue
    if obsolete: e.obsolete = true
    if continuation:
      let s = unquotePo(body, n)
      case target
      of "msgctxt": e.ctx.add s
      of "msgid": e.msgid.add s
      of "msgstr": e.msgstr.add s
      of "prev msgctxt": e.prevCtx.add s
      of "prev msgid": e.prevId.add s
      else: poError("a string continues no keyword", n)
      continue
    let sp = body.find(' ')
    if sp < 0: poError("expected a keyword and a string", n)
    let kw = body[0 ..< sp]
    if kw == "msgid_plural" or kw.startsWith("msgstr["):
      poError("gettext plural forms are not used: write the plurals in the " &
              "MessageFormat 2 pattern with .match", n)
    let s = unquotePo(body[sp + 1 .. ^1], n)
    if previous:
      case kw
      of "msgctxt": e.hasPrevCtx = true; e.prevCtx = s; target = "prev msgctxt"
      of "msgid": e.hasPrevId = true; e.prevId = s; target = "prev msgid"
      else: poError("unknown keyword after #|: " & kw, n)
      continue
    case kw
    of "msgctxt":
      if target in ["msgctxt", "msgid"]: poError("msgctxt after the entry's msgid", n)
      e.hasCtx = true; e.ctx = s; target = "msgctxt"; ctxLine = n
    of "msgid":
      if target == "msgid": poError("a second msgid", n)
      if e.hasCtx and e.ctx.len == 0:
        poError("an empty msgctxt: leave the line out for a message without a context", ctxLine)
      e.msgid = s; target = "msgid"
    of "msgstr":
      if target != "msgid": poError("msgstr without msgid", n)
      e.msgstr = s; target = "msgstr"
    else: poError("unknown keyword: " & kw, n)
  finish()
  result.trailing = pending

proc `$`*(c: PoCatalog): string =
  ## The catalog as PO text: unchanged entries exactly as read.
  var outLines: seq[string]
  for e in c.entries:
    if e.raw.len > 0 and canonical(e) == e.readAs:
      outLines.add e.raw
    else:
      var k = 0
      while k < e.raw.len and e.raw[k].strip.len == 0:
        outLines.add e.raw[k]
        inc k
      if k == 0 and outLines.len > 0: outLines.add ""
      outLines.add canonical(e).strip(leading = false, chars = {'\n'}).split('\n')
  outLines.add c.trailing
  outLines.join("\n")

proc headerFields*(c: PoCatalog): seq[(string, string)] =
  if c.entries.len == 0 or not c.entries[0].isHeader: return
  for line in c.entries[0].msgstr.split('\n'):
    let k = line.find(':')
    if k > 0: result.add (line[0 ..< k].strip, line[k + 1 .. ^1].strip)

proc newHeader*(language: string): PoEntry =
  PoEntry(msgstr: "Language: " & language & "\n" &
                  "Content-Type: text/plain; charset=UTF-8\n" &
                  formatHeader & ": messageformat-2\n")

proc containerErrors*(c: PoCatalog): seq[string] =
  ## Departures from the MessageFormat 2 PO container: a missing or wrong
  ## header, `Plural-Forms`, a literal whose context begins with `id:` is
  ## not distinguishable from a typed ID and is not checked here.
  let h = c.headerFields
  if h.len == 0: return @["the catalog has no header"]
  var format, ctype = ""
  var lang = false
  for (k, v) in h:
    case k.toLowerAscii
    of "plural-forms": result.add "the header has Plural-Forms; plurals live in the pattern"
    of "x-l10n-format": format = v
    of "content-type": ctype = v
    of "language": lang = v.len > 0
    else: discard
  if format != "messageformat-2": result.add "the header lacks " & formatHeader & ": messageformat-2"
  if "charset=utf-8" notin ctype.toLowerAscii: result.add "the header lacks charset=UTF-8"
  if not lang: result.add "the header lacks Language"

proc typedId*(e: PoEntry): string =
  ## The ID of a typed-ID entry, or "" for a literal.
  if e.hasCtx and e.ctx.startsWith("id:"): e.ctx[3 .. ^1] else: ""

proc entryKey*(e: PoEntry): KeyBytes =
  ## The key of an entry's message, from the entry alone: a typed ID's, a
  ## `Tn` literal's when the text is what `Tn` writes, else a literal's.
  var parts: PluralParts
  if e.typedId.len > 0: idKeyBytes(e.typedId)
  elif readPluralSource(normalizeText(e.msgid), parts):
    pluralKeyBytes(e.ctx, parts.count, parts.singular, parts.plural)
  else: literalKeyBytes(e.ctx, e.msgid)
