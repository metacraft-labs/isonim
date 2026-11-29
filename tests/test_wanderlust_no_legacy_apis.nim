## Grep gate for the Wanderlust example -- C target only (it reads the
## checkout's files).
##
## IsoNim's reactive core answers a ViewModel's asynchronous questions with
## async values (`isonim/services/async_value`): they drop the answer of a
## replaced question, derive loading and pending from what has arrived, and
## end with their owner. The older resource, suspense and transition API is
## deprecated. The framework itself still carries that API for its
## consumers, so this gate covers the example project only
## (`examples/wanderlust`, the project the editor opens by default, read as
## a template by IsoNim apps) and its test, and keeps two facts true there:
##
##  1. No file mentions the old resource, suspense or transition API
##     (`createResource`, `createDeferredResource`, `createServerResource`,
##     `ResourceState`, `SuspenseContext`, `newSuspenseContext`,
##     `useTransition`, `startTransition`, or an import of
##     `isonim/core/resource`, `suspense` or `transition`).
##  2. No example code keeps a generation counter (an identifier named
##     `gen`, `generation`, `epoch` or ending in `Generation`, `Gen` or
##     `Epoch` that is incremented) or a stale guard comparing against one,
##     a hand-written loading flag (a `createSignal` named loading, pending,
##     busy, fetching or in flight, or one holding an `AsyncState`), or a
##     phase enum (an enum named `*Phase`, `*State`, `*Status` or `*Stage`
##     with a loading, pending, fetching, in-flight, awaiting, waiting or
##     refreshing member): that is the wiring an async value replaces.
##
## Text after a `#` (a comment) is ignored, as are string literals for
## rule 2.
##
## Vacuity: the first suite runs the same scanner over planted snippets and
## requires each rule to fire on its snippet and stay quiet on a clean one,
## so a scanner that silently matches nothing fails here rather than
## passing the real tree.

import std/[os, strutils, unittest, sets]

type Finding = object
  file: string
  line: int
  rule: string
  text: string

proc `$`(f: Finding): string = f.file & ":" & $f.line & ": " & f.rule & ": " & f.text.strip

const legacyNames = ["createResource", "createDeferredResource",
  "createServerResource", "ResourceState", "SuspenseContext",
  "newSuspenseContext", "useTransition", "startTransition"]
const legacyModules = ["isonim/core/resource", "isonim/core/suspense",
  "isonim/core/transition"]
const flagWords = ["loading", "pending", "busy", "fetching", "inflight"]
const phaseMembers = ["loading", "pending", "fetching", "inflight", "in_flight",
  "awaiting", "waiting", "refreshing"]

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

proc incrementedCounter(code: string): string =
  ## The counter `code` increments (`inc x.gen`, `x.gen += 1`,
  ## `gen = gen + 1`, `.val` forms included), or "".
  let ids = identifiers(code)
  let s = code.strip
  if s.startsWith("inc ") or s.startsWith("inc(") or s.startsWith("inc\t"):
    # The last identifier of the incremented path, before `.val`.
    var path = s[3 .. ^1].strip(chars = {' ', '\t', '('})
    var name = ""
    for id in identifiers(path):
      if id == "val": break
      name = id
    if name.len > 0 and isGenName(name): return name
  if "+=" in s:
    let lhs = identifiers(s.split("+=")[0])
    let rhs = s.split("+=")[1].strip
    if lhs.len > 0 and rhs.startsWith("1"):
      let name = if lhs[^1] == "val" and lhs.len > 1: lhs[^2] else: lhs[^1]
      if isGenName(name): return name
  let eq = s.find(" = ")
  if eq > 0:
    let lhs = identifiers(s[0 ..< eq])
    let rhs = s[eq + 3 .. ^1].replace(" ", "")
    if lhs.len > 0:
      let name = if lhs[^1] == "val" and lhs.len > 1: lhs[^2] else: lhs[^1]
      if isGenName(name) and rhs.endsWith("+1") and name in identifiers(rhs):
        return name
  discard ids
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
  let s = code.replace(" ", "")
  let at = s.find("=enum")
  if at < 0: return ""
  var ids = identifiers(s[0 ..< at])
  if ids.len == 0: return ""
  let name = ids[0]
  for suffix in ["Phase", "State", "Status", "Stage"]:
    if name.endsWith(suffix): return name
  ""

proc scan(file, text: string; product: bool): seq[Finding] =
  ## Every finding of `text` (the contents of `file`). Rule 1 always,
  ## rule 2 when `product`.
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
        result.add Finding(file: file, line: n, rule: "legacy-api", text: l)
        break
    for m in legacyModules:
      if code.contains(m) and (code.strip.startsWith("import") or
                               code.strip.startsWith("from") or
                               code.strip.startsWith("include")):
        result.add Finding(file: file, line: n, rule: "legacy-import", text: l)
    if not product: continue
    let bare = stripComment(l, keepStrings = false)
    if incrementedCounter(bare).len > 0:
      result.add Finding(file: file, line: n, rule: "generation-counter", text: l)
    elif counters.len > 0 and comparesAgainst(bare, counters):
      result.add Finding(file: file, line: n, rule: "generation-guard", text: l)
    if isLoadingFlag(bare):
      result.add Finding(file: file, line: n, rule: "loading-flag", text: l)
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
          result.add Finding(file: file, line: n, rule: "phase-enum " & phaseOpen, text: l)
          phaseOpen = ""
          break

proc repoRoot(): string = currentSourcePath().parentDir.parentDir

proc scanTree(): seq[Finding] =
  ## The example's sources (rules 1 and 2) and its test (rule 1).
  let root = repoRoot()
  let example = root / "examples" / "wanderlust"
  for path in walkDirRec(example, relative = true):
    if not (path.endsWith(".nim") or path.endsWith(".nims")): continue
    let rel = "examples/wanderlust/" & path
    result.add scan(rel, readFile(example / path), product = true)
  const tests = ["test_wanderlust_example.nim"]
  for name in tests:
    result.add scan("tests/" & name, readFile(root / "tests" / name),
      product = false)

suite "wanderlust_no_legacy_apis -- the scanner sees what it must (vacuity)":
  test "each rule fires on its planted use":
    check scan("x.nim", "let r = createResource(fetchIt)", false).len == 1
    check scan("x.nim", "import isonim/core/suspense", false).len == 1
    check scan("x.nim", "  startTransition(proc() = discard)", false).len == 1
    let counter = "proc onInput(d: var Debouncer): int =\n  inc d.gen\n  d.gen\n" &
      "proc shouldFire(d: Debouncer; token: int): bool =\n  token == d.gen\n"
    let found = scan("x.nim", counter, true)
    check found.len == 2
    check found[0].rule == "generation-counter"
    check found[1].rule == "generation-guard"
    check scan("x.nim", "vm.loadGeneration += 1", true)[0].rule == "generation-counter"
    check scan("x.nim", "epoch = epoch + 1", true)[0].rule == "generation-counter"
    check scan("x.nim", "let isLoading = createSignal(false)", true)[0].rule == "loading-flag"
    check scan("x.nim", "  state: createSignal(asIdle)", true)[0].rule == "loading-flag"
    let phase = "type\n  LoadPhase* = enum\n    lpIdle, lpLoading, lpReady\n"
    check scan("x.nim", phase, true)[0].rule == "phase-enum LoadPhase"

  test "clean code, comments and test-only rule 2 stay quiet":
    check scan("x.nim", "# createResource was the old way", false).len == 0
    check scan("x.nim", "let gen = 3\nlet q = createSignal(\"\")", true).len == 0
    check scan("x.nim", "inc d.gen", false).len == 0 # rule 2 is example code only
    check scan("x.nim", "type TripStatus* = enum tsPlanning, tsUpcoming", true).len == 0
    check scan("x.nim", "echo \"inc gen\"", true).len == 0

suite "wanderlust_no_legacy_apis -- the checkout":
  test "the example uses no old resource/suspense/transition API and keeps no hand-written async wiring":
    let findings = scanTree()
    for f in findings: checkpoint $f
    check findings.len == 0

  test "the scan covers the example (a scan that reads nothing would pass)":
    var files = 0
    for path in walkDirRec(repoRoot() / "examples" / "wanderlust"):
      if path.endsWith(".nim"): inc files
    check files >= 8
    check fileExists(repoRoot() / "examples" / "wanderlust" / "components" /
      "viewmodels.nim")
