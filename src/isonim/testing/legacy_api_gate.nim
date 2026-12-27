## A source scan for code that still uses IsoNim's retired asynchronous API,
## for the "no legacy APIs" gate of a site or application built on IsoNim.
##
## IsoNim answers a ViewModel's asynchronous questions with async values
## (`isonim/services/async_value`): they drop the answer of a replaced
## question, derive loading and pending from what has arrived, and end with
## their owner. The older resource, suspense and transition API has been
## removed from IsoNim, so a use of it no longer compiles; the gate still
## reports one where the compiler does not look (a string literal, a branch
## that is never compiled, a module a site carries over from the old API),
## and keeps the hand-written wiring the async value replaced from coming
## back. This module holds the list of what counts as using it, so every
## consumer checks against the same list and a change to the list reaches
## them all. It has two rule families:
##
## 1. **Retired API**, in every scanned file. A mention of one of
##    `legacyNames` (rule `legacy-api`), or an `import`, `from` or `include`
##    of one of `legacyModules` (rule `legacy-import`). The statement is
##    parsed, so every form names its modules: a comma list
##    (`import a, b`), a bracket group (`import isonim/core/[types,
##    resource]`, over several lines too, reported on the line where the
##    module's path ends), an `as` alias, an `except` clause, a quoted path
##    and a path under a prefix (`pkg/isonim/core/resource`). String
##    literals are read too: a string that names the old API is still a
##    use of it.
## 2. **Hand-written async wiring**, in product code only (a `ScanRoot` with
##    `product = true`); this is the wiring an async value replaces:
##    - a generation counter, an identifier named `gen`, `generation` or
##      `epoch`, or ending in `Generation`, `Gen` or `Epoch`, that is
##      incremented (`inc x.gen`, `x.gen.inc`, `x.gen += 1`,
##      `gen = gen + 1`, `.val` forms included; rule `generation-counter`),
##      in any statement of a line: after a `;`, and in a one-line body
##      after a routine head (`proc bump() = inc gen`) or a block colon
##      (`if stale: inc gen`);
##    - a stale guard, an `==` or `!=` comparison against such a counter
##      (rule `generation-guard`), in the file that increments it, or, for
##      a counter that is an object field (`inc vm.loadGen`), in any
##      product file of the site that reads that field (`t == vm.loadGen`);
##    - a hand-written loading flag, a `createSignal` whose name contains
##      one of `flagWords`, or one holding an `AsyncState` (rule
##      `loading-flag`);
##    - a phase enum, an enum named `*Phase`, `*State`, `*Status` or
##      `*Stage` with a member containing one of `phaseMembers` (rule
##      `phase-enum <TypeName>`).
##    String literals are blanked for this family.
##
## Text after a `#` that is not inside a string (a comment) is ignored by
## both. The rules follow the counting method IsoNim's consumers were
## audited with, so a finding here is a finding there.
##
## *Anti-vacuity.* A gate that reads no files passes every tree, so
## `scanSite` also reports `coverageGaps`: a root that is missing or holds
## fewer files than its `minFiles`, a required file that was not read, or a
## scan that read nothing at all. A gate checks that both `findings` and
## `coverageGaps` are empty.
##
## *Using it.* One test file in the consumer, run in its test list:
##
## .. code-block:: nim
##   import std/[os, unittest]
##   import isonim/testing/legacy_api_gate
##
##   let site = currentSourcePath().parentDir.parentDir
##   let scan = scanSite(site,
##     [ScanRoot(dir: "src", product: true, minFiles: 7),
##      ScanRoot(dir: "tests", product: false, minFiles: 11)],
##     required = ["src/main.nim"],
##     skipFiles = [currentSourcePath()])
##   for f in scan.findings: checkpoint $f
##   for g in scan.coverageGaps: checkpoint g
##   check scan.findings.len == 0
##   check scan.coverageGaps.len == 0
##
## Pass the test file itself in `skipFiles` when it plants uses of the old
## API (to check the scanner fires on them with `scanSource`).
##
## This is a test-only module: no runtime module of IsoNim imports it, so an
## application that does not import it carries none of it.

import std/[os, strutils, sets]

type
  LegacyApiFinding* = object
    ## One use of the retired API, or of hand-written async wiring.
    file*: string ## the file, as the caller named it (`scanSite`: relative
                  ## to the site root, `/`-separated)
    line*: int    ## 1-based line number
    rule*: string ## `legacy-api`, `legacy-import`, `generation-counter`,
                  ## `generation-guard`, `loading-flag` or
                  ## `phase-enum <TypeName>`
    text*: string ## the whole source line

  ScanRoot* = object
    ## A directory `scanSite` reads, relative to the site root.
    dir*: string     ## for example `src`
    product*: bool   ## product code: rule family 2 applies as well
    minFiles*: int   ## the scan must read at least this many files here

  LegacyApiScan* = object
    ## What `scanSite` found.
    findings*: seq[LegacyApiFinding]
    files*: seq[string]        ## every file read, relative to the site
                               ## root, `/`-separated, in walk order
    coverageGaps*: seq[string] ## why the scan proves too little, one line
                               ## each; empty when it covered the site

const
  legacyNames* = ["createResource", "createDeferredResource",
    "createServerResource", "ResourceState", "SuspenseContext",
    "newSuspenseContext", "useTransition", "startTransition"]
    ## Identifiers of the retired API.
  legacyModules* = ["isonim/core/resource", "isonim/core/suspense",
    "isonim/core/transition", "isonim/server/data_loading"]
    ## Modules of the retired API. `isonim/server/data_loading` held
    ## `createServerResource`; the `isonim/server` umbrella no longer
    ## re-exports it, so importing the umbrella is not a use.
  flagWords* = ["loading", "pending", "busy", "fetching", "inflight"]
    ## A `createSignal` whose name contains one of these (any case) is a
    ## hand-written loading flag.
  phaseMembers* = ["loading", "pending", "fetching", "inflight", "in_flight",
    "awaiting", "waiting", "refreshing"]
    ## A phase enum member containing one of these (any case) makes it a
    ## hand-written loading phase.
  defaultSkipDirs* = ["vendor", "build", "nimcache", ".nimcache",
    "node_modules", "public"]
    ## Directory names `scanSite` does not descend into by default:
    ## vendored code and build output.

proc `$`*(f: LegacyApiFinding): string =
  ## `file:line: rule: text`, the form a gate prints for each finding.
  f.file & ":" & $f.line & ": " & f.rule & ": " & f.text.strip

proc stripComment(line: string; keepStrings: bool): string =
  ## The code of `line`: text before a `#` that is not inside a string.
  ## With `keepStrings` false, string contents are blanked as well.
  var inStr = false
  for i, c in line:
    if c == '"' and (i == 0 or line[i - 1] != '\\'):
      inStr = not inStr
      result.add c
    elif c == '#' and not inStr:
      return
    elif inStr and not keepStrings:
      result.add ' '
    else:
      result.add c

proc identifiers(code: string): seq[string] =
  ## The identifiers of `code`, in order (dotted paths split at the dots).
  var cur = ""
  for c in code & " ":
    if c in IdentChars: cur.add c
    else:
      if cur.len > 0 and cur[0] notin Digits: result.add cur
      cur = ""

proc isGenName(id: string): bool =
  id in ["gen", "generation", "epoch"] or id.endsWith("Generation") or
    id.endsWith("Gen") or id.endsWith("Epoch")

proc counterOf(lhs: seq[string]): string =
  ## The counter an assignment target names: its last identifier, or the
  ## one before a trailing `.val` (a signal's value).
  if lhs[^1] == "val" and lhs.len > 1: lhs[^2] else: lhs[^1]

proc isGenPath(path: seq[string]): string =
  ## The counter `path` (an incremented expression's identifiers) names
  ## when it is one, else "".
  if path.len == 0: return ""
  let name = counterOf(path)
  if isGenName(name): name else: ""

proc opensStatement(s: string; at: int): bool =
  ## True when a statement can start at `at` in `s`, a single statement
  ## (no `;`): at its start, or after the `=` that opens a routine's or a
  ## lambda's one-line body, the `:` that opens a block's one-line body, or
  ## an opening parenthesis (`(a; b)` statement lists).
  var i = at - 1
  while i >= 0 and s[i] in {' ', '\t'}: dec i
  if i < 0: return true
  case s[i]
  of ':', '(': true
  of '=':
    # A lone `=`, not the end of `==`, `!=`, `<=`, `+=` or another operator.
    i == 0 or s[i - 1] notin {'=', '!', '<', '>', '+', '-', '*', '/', '%',
                              '&', '|', '^', '~', '@', '$', '.', ':'}
  else: false

proc incCounter(s: string): string =
  ## The counter an `inc` call in `s` (one statement) increments, or "":
  ## `inc x.gen`, `inc(x.gen)`, `inc x.gen, 2` where a statement can start
  ## (see `opensStatement`), and the method-call form `x.gen.inc`,
  ## `x.gen.inc()`, `x.gen.inc 2` anywhere. `.val` is skipped in both.
  var at = s.find("inc")
  while at >= 0:
    let after = at + 3
    let boundaryAfter = after >= s.len or s[after] notin IdentChars
    let boundaryBefore = at == 0 or s[at - 1] notin IdentChars
    if boundaryAfter and boundaryBefore:
      if at > 0 and s[at - 1] == '.':
        # `x.gen.inc`: the dotted path before the dot.
        var b = at - 1
        while b > 0 and s[b - 1] in IdentChars + {'.'}: dec b
        let name = isGenPath(identifiers(s[b ..< at - 1]))
        if name.len > 0: return name
      elif after < s.len and s[after] in {' ', '\t', '('} and
           opensStatement(s, at):
        # `inc x.gen` / `inc(x.gen, 2)`: the dotted path that follows.
        var b = after
        while b < s.len and s[b] in {' ', '\t', '('}: inc b
        var e = b
        while e < s.len and s[e] in IdentChars + {'.'}: inc e
        let name = isGenPath(identifiers(s[b ..< e]))
        if name.len > 0: return name
    at = s.find("inc", at + 3)
  ""

proc incrementedCounter(code: string): string =
  ## The counter `code` increments (`inc x.gen`, `x.gen.inc`, `x.gen += 1`,
  ## `gen = gen + 1`, `.val` forms included), or "". Every statement of the
  ## line is read: those after a `;`, and a one-line body after a routine
  ## head (`proc bump() = inc gen`) or a block colon (`if stale: inc gen`).
  for part in code.split(';'):
    let s = part.strip
    let inced = incCounter(s)
    if inced.len > 0: return inced
    var at = s.find("+=")
    while at >= 0:
      if s[at + 2 .. ^1].strip.startsWith("1"):
        let name = isGenPath(identifiers(s[0 ..< at]))
        if name.len > 0: return name
      at = s.find("+=", at + 2)
    # `gen = gen + 1`: tried at every ` = `, since a routine head or a
    # lambda (`proc bump() = gen = gen + 1`) puts other ` = ` before it.
    var eq = s.find(" = ")
    while eq > 0:
      let name = isGenPath(identifiers(s[0 ..< eq]))
      let rhs = s[eq + 3 .. ^1].replace(" ", "")
      if name.len > 0 and rhs.endsWith("+1") and name in identifiers(rhs):
        return name
      eq = s.find(" = ", eq + 3)
  ""

proc comparesAgainst(code: string; counters: HashSet[string]): bool =
  ## True when `code` compares (== or !=) against one of `counters`.
  for op in ["==", "!="]:
    var at = code.find(op)
    while at >= 0:
      let left = identifiers(code[0 ..< at])
      let right = identifiers(code[at + 2 .. ^1])
      if (left.len > 0 and left[^1] in counters) or
         (right.len > 0 and right[0] in counters) or
         (right.len > 1 and right[0] notin counters and right[1] in counters and
          code[at + 2 .. ^1].strip.startsWith(right[0] & ".")):
        return true
      at = code.find(op, at + 2)
  false

proc isLoadingFlag(code: string): bool =
  if "createSignal" notin code: return false
  if "AsyncState" in code: return true
  for a in ["asIdle", "asLoading", "asReady", "asError"]:
    if ("createSignal(" & a) in code.replace(" ", ""): return true
  let colon = code.find({':', '='})
  if colon < 0: return false
  for id in identifiers(code[0 ..< colon]):
    let low = id.toLowerAscii
    for w in flagWords:
      if w in low: return true
  false

proc phaseEnumName(code: string): string =
  ## The type name when `code` declares an enum named *Phase/*State/
  ## *Status/*Stage, else "".
  if code.replace(" ", "").find("=enum") < 0: return ""
  # The name is the first identifier before the `=`, after a `type` keyword
  # on the same line (`type LoadPhase = enum ...`).
  var ids = identifiers(code[0 ..< code.find('=')])
  if ids.len > 0 and ids[0] == "type": ids.delete(0)
  if ids.len == 0: return ""
  let name = ids[0]
  for suffix in ["Phase", "State", "Status", "Stage"]:
    if name.endsWith(suffix): return name
  ""

proc fieldPathCounter(ids: seq[string]): string =
  ## The counter an operand's identifiers name when it is read as an object
  ## field (`vm.loadGen`, `vm.loadGen.val`), else "".
  let at = if ids.len > 1 and ids[^1] == "val": ids.len - 2 else: ids.len - 1
  if at >= 1 and isGenName(ids[at]): ids[at] else: ""

proc isFieldUse(code, name: string): bool =
  ## True when `code` reads `name` as an object field (`.name`).
  var at = code.find(name)
  while at >= 0:
    let e = at + name.len
    if at > 0 and code[at - 1] == '.' and (e >= code.len or code[e] notin IdentChars):
      return true
    at = code.find(name, e)
  false

proc comparesAgainstField(code: string; fields: HashSet[string]): bool =
  ## True when `code` compares (== or !=) an operand that reads one of
  ## `fields` as an object field (`t == vm.loadGen`), other than against
  ## `nil`.
  for op in ["==", "!="]:
    var at = code.find(op)
    while at >= 0:
      # The operand before the operator, a dotted path (`x.gen`, `x.gen[]`).
      var i = at - 1
      while i >= 0 and code[i] in {' ', '\t'}: dec i
      if i >= 1 and code[i] == ']' and code[i - 1] == '[': i -= 2
      let e = i + 1
      while i >= 0 and code[i] in IdentChars + {'.'}: dec i
      let left = identifiers(code[i + 1 ..< e])
      # The operand after it.
      var b = at + 2
      while b < code.len and code[b] in {' ', '\t'}: inc b
      var j = b
      while j < code.len and code[j] in IdentChars + {'.'}: inc j
      let right = identifiers(code[b ..< j])
      # A `nil` check reads a reference field that only shares the name.
      if left != @["nil"] and right != @["nil"]:
        for side in [left, right]:
          let name = fieldPathCounter(side)
          if name.len > 0 and name in fields: return true
      at = code.find(op, at + 2)
  false

proc countersOf(text: string): HashSet[string] =
  ## Every counter `text` increments.
  for l in text.splitLines:
    let c = incrementedCounter(stripComment(l, keepStrings = false))
    if c.len > 0: result.incl c

proc fieldCountersOf(text: string): HashSet[string] =
  ## The counters `text` increments as object fields (`inc vm.loadGen`).
  for l in text.splitLines:
    let bare = stripComment(l, keepStrings = false)
    let c = incrementedCounter(bare)
    if c.len > 0 and isFieldUse(bare, c): result.incl c

type ImportHit = tuple[line: int; module: string]
  ## A retired module an import statement names, and the line (1-based) on
  ## which its path ends.

proc depthAt(s: string; a, b: int): seq[int] =
  ## The bracket depth of each character of `s[a ..< b]` (index 0 for `a`),
  ## and -1 inside a string literal. A bracket in a string does not count.
  var depth = 0
  var inStr = false
  for i in a ..< b:
    if s[i] == '"':
      inStr = not inStr
      result.add -1
    elif inStr:
      result.add -1
    else:
      if s[i] == ']': dec depth
      result.add depth
      if s[i] == '[': inc depth

proc findWord(s: string; w: string; a, b: int): int =
  ## The index of the first keyword `w` in `s[a ..< b]` that stands alone
  ## (no identifier character on either side) at bracket depth 0 outside a
  ## string, or -1.
  let depths = depthAt(s, a, b)
  var i = a
  while i + w.len <= b:
    if depths[i - a] == 0 and s.continuesWith(w, i) and
       (i == 0 or s[i - 1] notin IdentChars) and
       (i + w.len >= s.len or s[i + w.len] notin IdentChars):
      return i
    inc i
  -1

proc splitTop(s: string; a, b: int): seq[(int, int)] =
  ## The ranges of `s[a ..< b]` between commas at bracket depth 0.
  let depths = depthAt(s, a, b)
  var start = a
  for i in a ..< b:
    if s[i] == ',' and depths[i - a] == 0:
      result.add (start, i)
      start = i + 1
  result.add (start, b)

proc normalizedPath(s: string): string =
  ## A module path as written (`isonim / core / resource`,
  ## `"isonim/core/resource.nim"`), without blanks, quotes or `.nim`, with
  ## `/` separators.
  for c in s:
    if c notin {' ', '\t', '"'}: result.add(if c == '\\': '/' else: c)
  result.removeSuffix(".nim")

proc isLegacyPath(path, m: string): bool =
  ## True when `path` names the retired module `m`: the path itself, or
  ## that path under a prefix (`pkg/`, `../src/`).
  path == m or path.endsWith("/" & m)

proc expandModules(s: string; lineOf: seq[int]; a, b: int; prefix: string;
                   hits: var seq[ImportHit]) =
  ## Adds a hit for each retired module the import item `s[a ..< b]` names.
  ## An item is a path, possibly with an `as` alias, or a path prefix and a
  ## bracket group of items (`isonim/core/[types, resource as r]`), expanded
  ## to one path per item of the group.
  var b = b
  let alias = findWord(s, "as", a, b)
  if alias >= 0: b = alias
  let depths = depthAt(s, a, b)
  var open = -1
  for i in a ..< b:
    if s[i] == '[' and depths[i - a] == 0:
      open = i
      break
  if open < 0:
    var last = b - 1
    while last > a and s[last] in {' ', '\t'}: dec last
    let path = normalizedPath(prefix & s[a ..< b])
    for m in legacyModules:
      if isLegacyPath(path, m): hits.add (lineOf[max(last, a)], m)
    return
  # The group ends at the `]` back at the depth of its `[`.
  var close = b
  for i in open + 1 ..< b:
    if s[i] == ']' and depths[i - a] == 0:
      close = i
      break
  let groupPrefix = prefix & s[a ..< open]
  for (x, y) in splitTop(s, open + 1, close):
    expandModules(s, lineOf, x, y, groupPrefix, hits)

proc importKeyword(code: string): string =
  ## `import`, `from` or `include` when `code` (one line, comment stripped)
  ## starts with that statement, else "".
  let head = code.strip(trailing = false)
  for kw in ["import", "from", "include"]:
    if head.startsWith(kw) and
       (head.len == kw.len or head[kw.len] notin IdentChars):
      return kw
  ""

proc needsMoreLines(s: string): bool =
  ## True when the import statement `s` continues on the next line: inside
  ## an open bracket group, or after a trailing `,`, `/` or keyword.
  var depth = 0
  var inStr = false
  for c in s:
    if c == '"': inStr = not inStr
    elif not inStr and c == '[': inc depth
    elif not inStr and c == ']': dec depth
  if depth > 0: return true
  let t = s.strip(leading = false)
  if t.len == 0: return false
  if t[^1] in {',', '/'}: return true
  for kw in ["import", "include", "from", "except"]:
    if t.endsWith(kw) and (t.len == kw.len or t[t.len - 1 - kw.len] notin IdentChars):
      return true
  false

proc importHits(codeLines: seq[string]): seq[ImportHit] =
  ## Every retired module the `import`, `from` and `include` statements of
  ## `codeLines` (comment-stripped lines, strings kept) name. A statement is
  ## read from the line it starts on through its continuation lines: an open
  ## bracket group, or a line ending in `,`, `/` or a keyword (`import`,
  ## `include`, `from`, `except`). `import a, b/[c, d] except x`,
  ## `from a import b` and `include a, "b"` name `a`, `b/c`, `b/d` and `b`;
  ## what follows `except` or `from`'s `import` names symbols, not modules.
  for start, first in codeLines:
    let kw = importKeyword(first)
    if kw.len == 0: continue
    var s = ""
    var lineOf: seq[int]
    var n = start
    while true:
      for c in codeLines[n]:
        s.add c
        lineOf.add n + 1
      if not needsMoreLines(s) or n + 1 >= codeLines.len: break
      s.add ' '
      lineOf.add n + 1
      inc n
    let a = s.find(kw) + kw.len
    var b = s.len
    if kw == "from":
      let imp = findWord(s, "import", a, b)
      if imp >= 0: b = imp
    elif kw == "import":
      let exc = findWord(s, "except", a, b)
      if exc >= 0: b = exc
    for (x, y) in splitTop(s, a, b):
      expandModules(s, lineOf, x, y, "", result)

proc containsModulePath(code, m: string): bool =
  ## True when `code` contains the module path `m` as whole path
  ## components: not preceded by an identifier character (`myisonim/...`)
  ## and not followed by one or by `/` (`.../resource_view`,
  ## `.../suspense2`, `.../resource/x`). A blank, `,`, `]`, a quote, a
  ## pragma, `.nim` or the end of the line may follow it.
  var at = code.find(m)
  while at >= 0:
    let e = at + m.len
    if (at == 0 or code[at - 1] notin IdentChars) and
       (e >= code.len or code[e] notin IdentChars + {'/'}):
      return true
    at = code.find(m, at + 1)
  false

proc scanText(file, text: string; product: bool;
              fields: HashSet[string]): seq[LegacyApiFinding] =
  ## `scanSource`, with a stale guard also reported where it reads one of
  ## `fields` (counter fields incremented in other files of the site).
  let lines = text.splitLines
  var codeLines: seq[string]
  for l in lines: codeLines.add stripComment(l, keepStrings = true)
  let imports = importHits(codeLines)
  var counters = initHashSet[string]()
  if product: counters = countersOf(text)
  var phaseOpen = ""
  var phaseIndent = 0
  for i, l in lines:
    let n = i + 1
    let code = codeLines[i]
    for id in identifiers(code):
      if id in legacyNames:
        result.add LegacyApiFinding(file: file, line: n, rule: "legacy-api", text: l)
        break
    let head = code.strip
    for m in legacyModules:
      # The parsed statement (`importHits`), or, as before it, an import
      # line that contains the module's whole path anywhere (this also
      # catches forms the parser does not read, such as a pragma after the
      # path: `import isonim/core/resource {.all.}`).
      if (n, m) in imports or
         (containsModulePath(code, m) and (head.startsWith("import") or
                                head.startsWith("from") or
                                head.startsWith("include"))):
        result.add LegacyApiFinding(file: file, line: n, rule: "legacy-import", text: l)
    if not product: continue
    let bare = stripComment(l, keepStrings = false)
    if incrementedCounter(bare).len > 0:
      result.add LegacyApiFinding(file: file, line: n, rule: "generation-counter", text: l)
    elif (counters.len > 0 and comparesAgainst(bare, counters)) or
         (fields.len > 0 and comparesAgainstField(bare, fields)):
      result.add LegacyApiFinding(file: file, line: n, rule: "generation-guard", text: l)
    if isLoadingFlag(bare):
      result.add LegacyApiFinding(file: file, line: n, rule: "loading-flag", text: l)
    # Phase enums: the declaration, then its members up to the dedent (or
    # on the same line).
    let indent = l.len - l.strip(trailing = false).len
    if phaseOpen.len > 0 and bare.strip.len > 0 and indent <= phaseIndent:
      phaseOpen = ""
    let name = phaseEnumName(bare)
    if name.len > 0:
      phaseOpen = name
      phaseIndent = indent
    if phaseOpen.len > 0:
      let members = if name.len > 0: bare[bare.find("enum") + 4 .. ^1] else: bare
      for id in identifiers(members):
        let low = id.toLowerAscii
        var hit = false
        for m in phaseMembers:
          if m in low: hit = true
        if hit:
          result.add LegacyApiFinding(file: file, line: n,
                                      rule: "phase-enum " & phaseOpen, text: l)
          phaseOpen = ""
          break

proc scanSource*(file, text: string; product: bool): seq[LegacyApiFinding] =
  ## Every finding in `text`, the contents of `file` (used only to label the
  ## findings). Rule family 1 always, family 2 when `product`. Findings are
  ## in line order. A stale guard is reported against the counters `text`
  ## itself increments; `scanSite` adds those of the other product files.
  scanText(file, text, product, initHashSet[string]())

proc isSkipped(path: string; skipFiles: openArray[string]): bool =
  for s in skipFiles:
    if fileExists(s) and sameFile(path, s): return true
  false

proc scanSite*(siteRoot: string; roots: openArray[ScanRoot];
               required: openArray[string] = [];
               skipDirs: openArray[string] = defaultSkipDirs;
               skipFiles: openArray[string] = []): LegacyApiScan =
  ## Scans the `.nim` and `.nims` files under each of `roots` (directories
  ## relative to `siteRoot`) with `scanSource`, without descending into a
  ## directory named in `skipDirs` and without reading the files in
  ## `skipFiles` (paths; a file is matched by identity, not by name).
  ##
  ## `coverageGaps` names each root that is missing while it has a
  ## `minFiles`, or holds fewer files than that; each of `required` (paths
  ## relative to `siteRoot`, `/`-separated, for example `src/main.nim`) that
  ## was not read; and a scan that read no file at all.
  ##
  ## A counter field incremented in one product file (`inc vm.loadGen`) is
  ## a counter in all of them: a guard that reads it as a field
  ## (`t == vm.loadGen`) is reported in any product file. A plain variable
  ## of the same name in another file is not: only fields cross files.
  var read: seq[tuple[rel, text: string; product: bool]]
  for root in roots:
    let dir = siteRoot / root.dir
    if not dirExists(dir):
      if root.minFiles > 0:
        result.coverageGaps.add root.dir & ": directory missing, at least " &
          $root.minFiles & " files required"
      continue
    var count = 0
    for path in walkDirRec(dir, relative = true):
      if not (path.endsWith(".nim") or path.endsWith(".nims")): continue
      let parts = path.split({'/', '\\'})
      var skip = false
      for d in skipDirs:
        if d in parts[0 ..< ^1]: skip = true
      if skip or isSkipped(dir / path, skipFiles): continue
      let rel = root.dir.replace('\\', '/') & "/" & parts.join("/")
      result.files.add rel
      read.add (rel, readFile(dir / path), root.product)
      inc count
    if count < root.minFiles:
      result.coverageGaps.add root.dir & ": read " & $count &
        " files, at least " & $root.minFiles & " required"
  var counters = initHashSet[string]()
  for f in read:
    if f.product: counters.incl fieldCountersOf(f.text)
  for f in read:
    result.findings.add scanText(f.rel, f.text, f.product, counters)
  for r in required:
    if r notin result.files:
      result.coverageGaps.add r & ": required file not read"
  if result.files.len == 0:
    result.coverageGaps.add "no file read: the scan proves nothing"
