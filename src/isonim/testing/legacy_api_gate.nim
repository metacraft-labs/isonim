## A source scan for code that still uses IsoNim's retired asynchronous API,
## for the "no legacy APIs" gate of a site or application built on IsoNim.
##
## IsoNim answers a ViewModel's asynchronous questions with async values
## (`isonim/services/async_value`): they drop the answer of a replaced
## question, derive loading and pending from what has arrived, and end with
## their owner. The older resource, suspense and transition API is on its way
## out. This module holds the list of what counts as using it, so every
## consumer checks against the same list and a change to the list reaches
## them all. It has two rule families:
##
## 1. **Retired API**, in every scanned file. A mention of one of
##    `legacyNames` (rule `legacy-api`), or an `import`, `from` or `include`
##    of one of `legacyModules` (rule `legacy-import`). String literals are
##    read too: a string that names the old API is still a use of it.
## 2. **Hand-written async wiring**, in product code only (a `ScanRoot` with
##    `product = true`); this is the wiring an async value replaces:
##    - a generation counter, an identifier named `gen`, `generation` or
##      `epoch`, or ending in `Generation`, `Gen` or `Epoch`, that is
##      incremented (`inc x.gen`, `x.gen += 1`, `gen = gen + 1`, `.val`
##      forms included; rule `generation-counter`);
##    - a stale guard, an `==` or `!=` comparison against such a counter
##      (rule `generation-guard`);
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
    "isonim/core/transition"]
    ## Modules of the retired API.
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

proc incrementedCounter(code: string): string =
  ## The counter `code` increments (`inc x.gen`, `x.gen += 1`,
  ## `gen = gen + 1`, `.val` forms included), or "".
  let s = code.strip
  if s.startsWith("inc ") or s.startsWith("inc(") or s.startsWith("inc\t"):
    # The last identifier of the incremented path, before `.val`.
    let path = s[3 .. ^1].strip(chars = {' ', '\t', '('})
    var name = ""
    for id in identifiers(path):
      if id == "val": break
      name = id
    if name.len > 0 and isGenName(name): return name
  if "+=" in s:
    let lhs = identifiers(s.split("+=")[0])
    let rhs = s.split("+=")[1].strip
    if lhs.len > 0 and rhs.startsWith("1"):
      let name = counterOf(lhs)
      if isGenName(name): return name
  let eq = s.find(" = ")
  if eq > 0:
    let lhs = identifiers(s[0 ..< eq])
    let rhs = s[eq + 3 .. ^1].replace(" ", "")
    if lhs.len > 0:
      let name = counterOf(lhs)
      if isGenName(name) and rhs.endsWith("+1") and name in identifiers(rhs):
        return name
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

proc scanSource*(file, text: string; product: bool): seq[LegacyApiFinding] =
  ## Every finding in `text`, the contents of `file` (used only to label the
  ## findings). Rule family 1 always, family 2 when `product`. Findings are
  ## in line order.
  let lines = text.splitLines
  var counters = initHashSet[string]()
  if product:
    for l in lines:
      let c = incrementedCounter(stripComment(l, keepStrings = false))
      if c.len > 0: counters.incl c
  var phaseOpen = ""
  var phaseIndent = 0
  for i, l in lines:
    let n = i + 1
    let code = stripComment(l, keepStrings = true)
    for id in identifiers(code):
      if id in legacyNames:
        result.add LegacyApiFinding(file: file, line: n, rule: "legacy-api", text: l)
        break
    let head = code.strip
    for m in legacyModules:
      if code.contains(m) and (head.startsWith("import") or
                               head.startsWith("from") or
                               head.startsWith("include")):
        result.add LegacyApiFinding(file: file, line: n, rule: "legacy-import", text: l)
    if not product: continue
    let bare = stripComment(l, keepStrings = false)
    if incrementedCounter(bare).len > 0:
      result.add LegacyApiFinding(file: file, line: n, rule: "generation-counter", text: l)
    elif counters.len > 0 and comparesAgainst(bare, counters):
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
      result.findings.add scanSource(rel, readFile(dir / path), root.product)
      inc count
    if count < root.minFiles:
      result.coverageGaps.add root.dir & ": read " & $count &
        " files, at least " & $root.minFiles & " required"
  for r in required:
    if r notin result.files:
      result.coverageGaps.add r & ": required file not read"
  if result.files.len == 0:
    result.coverageGaps.add "no file read: the scan proves nothing"
