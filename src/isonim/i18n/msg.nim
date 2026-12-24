## The message type and source-text literals.
##
## `Msg` is the one message value: a `MsgId` (the message's key) plus its
## bound arguments, resolved only when it is rendered, so one `Msg` renders in
## any locale. `T"Save draft"`, `T("Open", ctx = "verb")`,
## `T("{$user} replied", user = name)` and `Tn("{$count} file",
## "{$count} files", count = n)` make one from a MessageFormat 2 source
## message written at the call site. Everything about the literal is checked
## at compile time: that it is a literal, that it is MessageFormat 2, that
## every argument is bound and of the kind its annotation asks for, that no
## argument is bound twice or to nothing, and that no two different messages
## share a key.

import std/[macros, macrocache, strutils, algorithm, times, json]
import ./msgkey, ./decimal, ./mf2/scan, ./plural_source
when defined(isonimI18nExtract):
  import ./sha256

export MsgId, decimal, times

type
  MsgArgKind* = enum
    makText, makNumber, makDateTime

  MsgArg* = object
    name*: string
    case kind*: MsgArgKind
    of makText: text*: string
    of makNumber: number*: I18nDecimal
    of makDateTime: dateTime*: DateTime

  MsgForm* = enum
    mfLiteral   ## named by its source text (`T`, `Tn`)
    mfTypedId   ## named by an ID (`T(..., id = ...)`, catalogs)
    mfVerbatim  ## not translated (`verbatim`)

  Msg* = object
    ## A message and its bound arguments. There is no conversion from
    ## `string`: a plain string passed where a `Msg` is required is a type
    ## error, and text that is deliberately not translated is `verbatim(s)`.
    id*: MsgId
    form*: MsgForm
    source*: string     ## the source-locale MessageFormat 2 pattern
    args*: seq[MsgArg]

const isonimI18nKeyBits* {.intdefine.} = 64
  ## Test-only: the number of key bits the collision registry compares, so a
  ## test can force two known texts to collide. Never set it in a build.

const isonimI18nExtractDir* {.strdefine.} = ""
  ## With `-d:isonimI18nExtract`, the directory each `T`/`Tn` expansion writes
  ## its extraction record to (one JSON file per message and call site); the
  ## extractor compiles the program without linking and merges them.

proc verbatim*(s: string): Msg =
  ## A `Msg` that renders `s` unchanged in every locale and is listed nowhere
  ## for translation.
  Msg(form: mfVerbatim, source: s)

proc msgArg*(name: string, v: string): MsgArg =
  MsgArg(name: name, kind: makText, text: v)
proc msgArg*(name: string, v: SomeNumber | I18nDecimal): MsgArg =
  MsgArg(name: name, kind: makNumber, number: toDecimal(v))
proc msgArg*(name: string, v: DateTime): MsgArg =
  MsgArg(name: name, kind: makDateTime, dateTime: v)

const
  keyRegistry = CacheTable"isonim.i18n.keys"
  reservedNames = ["ctx", "comment", "id", "vars", "countArg"]

proc site(n: NimNode): string =
  let li = n.lineInfoObj
  li.filename & ":" & $li.line

proc registryKey(k: KeyBytes): string =
  ## The key as the registry compares it: all 64 bits, or fewer under the
  ## test-only hook.
  let hex = keyHex(k)
  if isonimI18nKeyBits >= 64: hex
  else: hex[0 ..< max(1, isonimI18nKeyBits div 4)]

proc register(k: KeyBytes, identity, signature, shown, where, source: string) =
  ## Records the key of one expansion; a different identity under the same
  ## key, one explicit ID with two texts, or the same message with another
  ## signature is a compile error naming both sites.
  let rk = registryKey(k)
  # The source is compared as its key hashes it (NFC, CR LF as LF), so two
  # spellings of one text are one message, not "two texts".
  let record = identity & "\x1F" & signature & "\x1F" & where & "\x1F" & shown &
               "\x1F" & normalizeText(source)
  if rk in keyRegistry:
    let prev = keyRegistry[rk].strVal.split('\x1F')
    if prev[0] != identity:
      error("message key collision: " & shown.escape & " (" & where &
            ") and " & prev[3].escape & " (" & prev[2] & ") have the key " &
            rk & "; give one of them an explicit id = \"…\"")
    if prev[4] != normalizeText(source) and identity.startsWith("tn\x00"):
      error("two Tn messages with the same forms differ in their vars: " &
            shown.escape & " (" & where & ") and " & prev[3].escape & " (" &
            prev[2] & "); give one of them a ctx")
    if prev[4] != normalizeText(source):
      error("the explicit id \"" & identity.split('\x00')[^1] & "\" names two texts: " &
            shown.escape & " (" & where & ") and " & prev[3].escape & " (" &
            prev[2] & "); one id is one message")
    # Defensive: one text has one signature (kinds come from its
    # annotations), so this holds whenever the texts above agree.
    if prev[1] != signature:
      error("the message " & shown.escape & " has the arguments (" & signature &
            ") here (" & where & ") but (" & prev[1] & ") at " & prev[2])
  else:
    keyRegistry[rk] = newLit(record)

proc literalText(n: NimNode, what: string): string =
  if n.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
    error(what & " takes a string literal, not `" & n.repr &
          "`: a run-time string cannot be extracted, keyed or checked; " &
          "use a message with arguments, or verbatim(…)", n)
  n.strVal

type Options = object
  ctx, comment, id, countArg: string
  hasId: bool
  vars: seq[(string, string)]          # name, :function
  named: seq[(string, NimNode)]

proc readOptions(args: NimNode, what: string): Options =
  for a in args:
    if a.kind != nnkExprEqExpr:
      error(what & ": arguments are named (`name = value`), not `" & a.repr & "`", a)
    let name = $a[0]
    case name
    of "ctx":
      result.ctx = literalText(a[1], what & "'s ctx")
      if result.ctx.len == 0:
        # gettext holds an empty context and none apart; the key does not.
        error(what & ": a context may not be empty; leave ctx out", a)
    of "comment": result.comment = literalText(a[1], what & "'s comment")
    of "id":
      result.id = literalText(a[1], what & "'s id")
      result.hasId = true
    of "countArg":
      if what != "Tn": error("countArg is an option of Tn, not of " & what, a)
      result.countArg = literalText(a[1], "Tn's countArg")
    of "vars":
      if a[1].kind != nnkTableConstr:
        error(what & ": vars is a table of names and kinds: vars = {\"gender\": String}", a[1])
      for e in a[1]:
        let kind = $e[1]
        var fn = ""
        case kind
        of "String": fn = "string"
        of "Number": fn = "number"
        else: error(what & ": a declared variable is String or Number, not " & kind, e[1])
        result.vars.add (literalText(e[0], what & "'s vars"), fn)
    else: result.named.add (name, a[1])
  if result.ctx.startsWith("id:"):
    error(what & ": a context may not begin with \"id:\"", args)
  result.vars.sort()

proc withDeclarations(source: string, vars: seq[(string, string)]): string =
  ## `vars` as `.input` declarations sorted by name, before the pattern
  ## (quoted when it was a simple message).
  if vars.len == 0: return source
  for (n, fn) in vars: result.add inputDeclaration(n, fn)
  let s = scanMf2(source)
  result.add(if s.complex: source else: "{{" & source & "}}")

proc buildMsg(source, shownText: string, key: KeyBytes, form: MsgForm,
              identity: string, opts: Options, at: NimNode,
              what: string): NimNode =
  var scan: Mf2Scan
  try: scan = scanMf2(source)
  except Mf2ScanError as e:
    error(what & ": " & shownText.escape & " is not MessageFormat 2: " & e.msg, at)
  let params = parameters(scan)
  var signature: seq[string]
  for (n, k) in params:
    if n in reservedNames:
      error(what & ": {$" & n & "} uses a name reserved for an option; " &
            "call it " & n & "Text or another name", at)
    signature.add n & ":" & $k
  for (n, v) in opts.named:
    var found = false
    for (p, _) in params:
      if p == n: found = true
    if not found:
      error(what & ": the argument `" & n & "` matches no placeholder or " &
            "declared variable of " & shownText.escape, v)
  register(key, identity, signature.join(","), shownText, site(at), source)
  when defined(isonimI18nExtract):
    if form != mfVerbatim:
      if isonimI18nExtractDir.len == 0:
        error("-d:isonimI18nExtract needs -d:isonimI18nExtractDir=<dir>", at)
      var record = %*{"key": keyHex(key), "form": $form,
                      "hasCtx": opts.ctx.len > 0, "ctx": opts.ctx,
                      "msgid": source, "comment": opts.comment,
                      "site": site(at), "params": signature}
      if opts.hasId: record["id"] = %opts.id
      let siteHash = toHex(sha256(site(at)))[0 ..< 12]
      writeFile(isonimI18nExtractDir & "/" & keyHex(key) & "-" & siteHash & ".json",
                $record & "\n")
  var argList = newNimNode(nnkBracket)
  var checks = newStmtList()
  for (n, k) in params:
    if not validIdentifier(n):
      error(what & ": {$" & n & "} is not a Nim identifier, so it cannot be bound", at)
    var expr: NimNode = nil
    for (nn, v) in opts.named:
      if nn == n: expr = v
    if expr == nil:
      expr = ident(n)
      let msg = what & ": the placeholder {$" & n & "} of " & shownText.escape &
                " is not bound: pass " & n & " = … or declare `" & n &
                "` at the call site"
      checks.add quote do:
        when not declared(`expr`): {.error: `msg`.}
    let kindMsg = what & ": {$" & n & "} of " & shownText.escape & " is " &
                  $k & ", but the argument is "
    case k
    of akNumber:
      checks.add quote do:
        when not (typeof(`expr`) is SomeNumber or typeof(`expr`) is I18nDecimal):
          {.error: `kindMsg` & $typeof(`expr`).}
    of akDateTime:
      checks.add quote do:
        when not (typeof(`expr`) is DateTime):
          {.error: `kindMsg` & $typeof(`expr`).}
    of akText:
      checks.add quote do:
        when not (typeof(`expr`) is string or typeof(`expr`) is SomeNumber or
                  typeof(`expr`) is I18nDecimal):
          {.error: `kindMsg` & $typeof(`expr`).}
    argList.add newCall(bindSym"msgArg", newLit(n), expr)
  let idLit = newLit(uint64(toMsgId(key)))
  let formLit = newLit(form)
  let srcLit = newLit(source)
  result = quote do:
    block:
      `checks`
      Msg(id: MsgId(`idLit`), form: `formLit`, source: `srcLit`, args: @`argList`)

macro T*(text: string, args: varargs[untyped]): Msg =
  ## A message named by its source text: `T"Save draft"`,
  ## `T("Open", ctx = "verb")`, `T("{$user} replied", user = name)`. Options:
  ## `ctx`, `comment`, `id`, `vars = {"gender": String}`; every other named
  ## argument binds a placeholder, and an unbound placeholder binds the
  ## symbol of its name at the call site.
  let raw = literalText(text, "T")
  let opts = readOptions(args, "T")
  var source: string
  try: source = withDeclarations(raw, opts.vars)
  except Mf2ScanError as e:
    error("T: " & raw.escape & " is not MessageFormat 2: " & e.msg, text)
  var parts: PluralParts
  if not opts.hasId and readPluralSource(normalizeText(source), parts):
    # A catalog reader would take the entry for a Tn message, whose key differs.
    error("T: this is the message Tn writes; write Tn(" & parts.singular.escape &
          ", " & parts.plural.escape & ", " & parts.count & " = …)", text)
  if opts.hasId:
    buildMsg(source, raw, idKeyBytes(opts.id), mfTypedId, "id\x00" & opts.id,
             opts, text, "T")
  else:
    buildMsg(source, raw, literalKeyBytes(opts.ctx, source), mfLiteral,
             "lit\x00" & opts.ctx & "\x00" & normalizeText(source), opts, text, "T")

macro Tn*(singular, plural: string, args: varargs[untyped]): Msg =
  ## A plural message from its two source forms, as gettext's `ngettext`:
  ## `Tn("{$count} file", "{$count} files", count = n)`. The counting
  ## argument is the one variable both forms use; when they share none or
  ## several, `countArg = "count"` names it. The message is
  ## `.input {$count :number}` `.match $count` `one {{…}}` `* {{…}}`.
  let one = literalText(singular, "Tn")
  let other = literalText(plural, "Tn")
  let opts = readOptions(args, "Tn")
  var used: array[2, seq[string]]
  for k, (form, n) in [(one, singular), (other, plural)]:
    try:
      let sc = scanMf2(form)
      if sc.complex:
        error("Tn: each form is a simple pattern, not " & form.escape, n)
      for (name, _) in parameters(sc): used[k].add name
    except Mf2ScanError as e:
      error("Tn: " & form.escape & " is not MessageFormat 2: " & e.msg, n)
  var count = opts.countArg
  if count.len == 0:
    var shared: seq[string]
    for v in used[0]:
      if v in used[1]: shared.add v
    if shared.len != 1:
      error("Tn: " & (if shared.len == 0: "the two forms share no variable"
                      else: "the two forms share " & shared.join(", ")) &
            "; name the counting one with countArg = \"…\"", singular)
    count = shared[0]
  var declarations = ""
  for (n, fn) in opts.vars: declarations.add inputDeclaration(n, fn)
  let source = pluralSource(declarations,
                            PluralParts(count: count, singular: one, plural: other))
  let shown = one & " / " & other
  if opts.hasId:
    buildMsg(source, shown, idKeyBytes(opts.id), mfTypedId, "id\x00" & opts.id,
             opts, singular, "Tn")
  else:
    buildMsg(source, shown,
             pluralKeyBytes(opts.ctx, count, one, other), mfLiteral,
             "tn\x00" & opts.ctx & "\x00" & count & "\x00" &
               normalizeText(one) & "\x00" & normalizeText(other),
             opts, singular, "Tn")
