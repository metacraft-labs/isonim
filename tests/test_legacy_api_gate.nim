## The legacy API gate (`isonim/testing/legacy_api_gate`), C target: each
## rule fires on a planted use and stays quiet on clean code, a site scan
## labels its findings and honours its roots and skips, and the anti-vacuity
## report names every way a scan can read too little.
##
## The site-scan cases run over small trees written to a temporary
## directory, on the real filesystem, rather than over a stubbed walker: the
## walk, the skip rules and the relative labels are what is under test.

import std/[os, strutils, unittest]
import isonim/testing/legacy_api_gate

proc rules(text: string; product = true): seq[string] =
  for f in scanSource("x.nim", text, product): result.add f.rule

suite "legacy_api_gate -- rule 1, the retired API":
  test "every retired name is a finding":
    for name in legacyNames:
      checkpoint name
      check rules("let r = " & name & "(fetchIt)", product = false) == @["legacy-api"]

  test "one finding per line, however many names it has":
    check rules("let r = createResource(x); startTransition(y)", false) == @["legacy-api"]

  test "an import, from or include of a retired module":
    for m in legacyModules:
      checkpoint m
      check rules("import " & m, false) == @["legacy-import"]
      check rules("from " & m & " import nil", false) == @["legacy-import"]
      check rules("include " & m, false) == @["legacy-import"]
    check rules("import isonim/core/[signals]\nimport isonim/core/suspense", false) ==
      @["legacy-import"]

  test "a retired module in a bracket group":
    check rules("import isonim/core/[resource]", false) == @["legacy-import"]
    check rules("import isonim/core/[types, graph, signals, computation, resource]",
                false) == @["legacy-import"]
    check rules("import isonim/core/[ suspense ,signals ]", false) == @["legacy-import"]
    check rules("import isonim/core/[resource, suspense]", false) ==
      @["legacy-import", "legacy-import"]
    # The group sits deeper or shallower in the path.
    check rules("import isonim/[core/transition, services/async_value]", false) ==
      @["legacy-import"]
    check rules("import pkg/isonim/core/[signals, resource]", false) ==
      @["legacy-import"]
    check rules("import ../src/isonim/core/[transition]", false) == @["legacy-import"]

  test "a bracket group over several lines names the module's line":
    let src = "import std/os\nimport isonim/core/[\n  types,\n  signals,\n" &
      "  resource\n]\nlet a = 1\n"
    let found = scanSource("x.nim", src, false)
    check found.len == 1
    if found.len == 1:
      check found[0].rule == "legacy-import"
      check found[0].line == 5
      check found[0].text == "  resource"
    check rules("import isonim/core/[types,\n    suspense]\nlet a = 1", false) ==
      @["legacy-import"]

  test "the server resource module, in every import form":
    # `createServerResource` lived in `isonim/server/data_loading`: a file
    # that keeps the import after its last use still depends on the old API.
    check rules("import isonim/server/data_loading", false) == @["legacy-import"]
    check rules("import isonim/server/[data_loading]", false) == @["legacy-import"]
    check rules("import isonim/server/[pragma, rpc, data_loading]", false) ==
      @["legacy-import"]
    let src = "import isonim/server/[\n  pragma,\n  data_loading,\n  rpc\n]\n" &
      "let a = 1\n"
    let found = scanSource("x.nim", src, false)
    check found.len == 1
    if found.len == 1:
      check found[0].rule == "legacy-import"
      check found[0].line == 3
      check found[0].text == "  data_loading,"
    check rules("from isonim/server/data_loading import createServerResource",
                false) == @["legacy-api", "legacy-import"]
    check rules("from isonim/server/data_loading import nil", false) ==
      @["legacy-import"]

  test "the server umbrella, and modules that only share the name, are not":
    check rules("import isonim/server", false).len == 0
    check rules("import isonim/server/[pragma, rpc, context]", false).len == 0
    check rules("import myapp/server/data_loading", false).len == 0
    check rules("import isonim/server/my_data_loading", false).len == 0
    check rules("import isonim/server/[pragma, data_loading_view]", false).len == 0
    check rules("import app/data_loading", false).len == 0

  test "a module whose path only extends a retired one is not":
    # The path must end where the retired module's path ends: a longer
    # last component (or a longer first one) names another module.
    check rules("import isonim/server/data_loading_view", false).len == 0
    check rules("import isonim/core/resource_view", false).len == 0
    check rules("import isonim/core/resource_view as rv", false).len == 0
    check rules("from isonim/core/suspense2 import nil", false).len == 0
    check rules("import myisonim/core/resource", false).len == 0
    check rules("import isonim/server/[data_loading_view, pragma]", false).len == 0
    # The whole path still matches, whatever follows it on the line.
    check rules("import isonim/core/resource {.all.}", false) == @["legacy-import"]
    check rules("import isonim/core/resource # was here", false) == @["legacy-import"]
    check rules("import isonim/core/resource, std/os", false) == @["legacy-import"]
    check rules("include \"isonim/core/suspense\"", false) == @["legacy-import"]
    check rules("import pkg/isonim/server/data_loading", false) == @["legacy-import"]

  test "lists, aliases, except clauses, spaced and quoted paths":
    check rules("import std/os, isonim/core/[types, transition]", false) ==
      @["legacy-import"]
    check rules("import\n  std/os,\n  isonim/core/suspense\n", false) ==
      @["legacy-import"]
    check rules("import isonim/core/[types, resource as res]", false) ==
      @["legacy-import"]
    check rules("import isonim/core/[signals, suspense] except Thing", false) ==
      @["legacy-import"]
    check rules("from isonim / core / resource import nil", false) == @["legacy-import"]
    check rules("include \"isonim/core/suspense.nim\"", false) == @["legacy-import"]
    check rules("import \"isonim/core\"/[transition]", false) == @["legacy-import"]
    # Forms that matched before still match.
    check rules("import isonim/core/resource as res", false) == @["legacy-import"]
    check rules("import std/os, isonim/core/transition except Thing", false) ==
      @["legacy-import"]

  test "a bracket group of other modules, and other mentions, are not":
    check rules("import isonim/core/[types, signals, computation]", false).len == 0
    check rules("import isonim/core/[types, resource_view]", false).len == 0
    check rules("import isonim/[core/types, services/async_value]", false).len == 0
    check rules("from isonim/core/signals import resource", false).len == 0
    check rules("import isonim/core/[types] except resource", false).len == 0
    check rules("import isonim/core/[types] # resource", false).len == 0
    check rules("import isonim/core/[\n  types, # resource\n  signals]", false).len == 0
    check rules("let s = \"import isonim/core/[resource]\"", false).len == 0
    check rules("importer.add \"isonim/core/[suspense]\"", false).len == 0

  test "a string naming the retired API is a use; a comment is not":
    check rules("echo \"createResource\"", false) == @["legacy-api"]
    check rules("# createResource was the old way", false).len == 0
    check rules("discard 1 # useTransition", false).len == 0
    check rules("let s = \"#\" & $createServerResource", false) == @["legacy-api"]

  test "similar names and other modules are not":
    check rules("let r = createAsync(fetchIt)", false).len == 0
    check rules("let r = myCreateResourceLike(x)", false).len == 0
    check rules("import isonim/services/async_value", false).len == 0
    check rules("let p = \"isonim/core/suspense\"", false).len == 0

  test "a path that continues below a retired module names another module":
    check rules("import isonim/core/resource/view", false).len == 0
    check rules("import isonim/core/suspense/fallback as f", false).len == 0

  test "an import continued after a trailing slash names the module's line":
    let found = scanSource("x.nim", "import isonim/core/\n  resource\n", false)
    check found.len == 1
    if found.len == 1:
      check found[0].rule == "legacy-import"
      check found[0].line == 2

  test "a .nim suffix or a backslash separator on a path still names it":
    # On a continuation line, where only the parsed statement can see it.
    check rules("include \"a.nim\",\n  \"isonim/core/suspense.nim\"", false) ==
      @["legacy-import"]
    check rules("include \"isonim\\core\\resource.nim\"", false) ==
      @["legacy-import"]

  test "a bracket inside a quoted path does not open a group":
    check rules("import \"odd[dir/mod\",\n  isonim/core/resource", false) ==
      @["legacy-import"]

  test "`as` inside a prefix directory's name is not an alias":
    check rules("import std/os,\n  ../canvas/isonim/core/resource", false) ==
      @["legacy-import"]
    check rules("import std/os,\n  ../assets/isonim/core/resource", false) ==
      @["legacy-import"]

  test "a statement that only starts like an import keyword is not an import":
    check rules("includeDirs = @[\n  \"vendor/isonim/core/resource\"]", false).len == 0

  test "a one-line statement that only starts like an import keyword is not an import":
    # The module's whole path in a string on the statement's own line: the
    # line check that also catches forms the parser does not read
    # (`import isonim/core/resource {.all.}`) needs the keyword alone too.
    check rules("importer.add \"isonim/core/suspense\"", false).len == 0
    check rules("fromPaths = @[\"isonim/core/resource\"]", false).len == 0
    check rules("includeDirs.add \"x/isonim/core/transition\"", false).len == 0
    check rules("import_paths.add \"isonim/server/data_loading\"", false).len == 0

suite "legacy_api_gate -- rule 2, hand-written async wiring":
  test "a generation counter and its stale guard":
    let counter = "proc onInput(d: var Debouncer): int =\n  inc d.gen\n  d.gen\n" &
      "proc shouldFire(d: Debouncer; token: int): bool =\n  token == d.gen\n"
    let found = scanSource("x.nim", counter, true)
    check found.len == 2
    check found[0].rule == "generation-counter"
    check found[0].line == 2
    check found[1].rule == "generation-guard"
    check found[1].line == 5

  test "every increment form":
    check rules("vm.loadGeneration += 1") == @["generation-counter"]
    check rules("epoch = epoch + 1") == @["generation-counter"]
    check rules("inc(searchGen)") == @["generation-counter"]
    check rules("inc vm.requestEpoch.val") == @["generation-counter"]
    check rules("vm.fetchGen.val += 1") == @["generation-counter"]
    check rules("generation = generation + 1") == @["generation-counter"]

  test "a counter incremented in a one-line body, and its guard":
    let src = "var gripLoadGen = 0\n" &
      "proc bumpGen() = inc gripLoadGen\n" &
      "proc fresh(t: int): bool = t == gripLoadGen\n"
    let found = scanSource("x.nim", src, true)
    check found.len == 2
    if found.len == 2:
      check found[0].rule == "generation-counter"
      check found[0].line == 2
      check found[1].rule == "generation-guard"
      check found[1].line == 3

  test "every increment form after a routine head on the same line":
    for head in ["proc bump() = ", "proc bump*(d: var D) {.inline.} = ",
                 "func bump(d: var D) = ", "template bump() = ",
                 "iterator ticks(d: var D): int = ", "method bump(d: D) = ",
                 "d.onReload = proc () = "]:
      for body in ["inc d.gen", "inc(d.gen)", "inc d.gen, 1", "d.gen.inc",
                   "d.gen.inc()", "d.gen += 1", "d.gen = d.gen + 1",
                   "inc d.loadGen.val", "d.loadGen.val.inc"]:
        checkpoint head & body
        check rules(head & body) == @["generation-counter"]

  test "every increment form after a semicolon or a block colon":
    for before in ["refresh(); ", "x = 2; ", "if stale: ", "else: ",
                   "of akReload: ", "while true: ", "defer: ", "try: ",
                   "(discard 1; ", "a += 2; "]:
      for body in ["inc searchEpoch", "inc(searchEpoch)", "searchEpoch.inc",
                   "searchEpoch += 1", "searchEpoch = searchEpoch + 1"]:
        checkpoint before & body
        check rules(before & body) == @["generation-counter"]
    check rules("yield vm.pollGen; inc vm.pollGen") == @["generation-counter"]
    check rules("inc gen, step") == @["generation-counter"]

  test "an increment form inside a template or an iterator body":
    let src = "template bump(vm: untyped) =\n  vm.gen.inc\n" &
      "iterator polls(vm: var Vm): int =\n" &
      "  while true: (yield vm.gen; inc vm.gen)\n" &
      "proc fresh(vm: Vm; t: int): bool = t == vm.gen\n"
    check rules(src) == @["generation-counter", "generation-counter",
                          "generation-guard"]

  test "an inc that is not an increment of a counter stays quiet":
    check rules("proc inc(x: var Gen) = discard").len == 0
    check rules("proc inc(gen: var int; by = 1) = gen = gen + by").len == 0
    check rules("template inc(epoch: untyped) = discard").len == 0
    check rules("proc incGen() = discard").len == 0
    check rules("let step = inc\napply(gens, inc)").len == 0
    check rules("proc bump() = inc count; count.inc").len == 0
    check rules("let nextGen = gen + 1").len == 0
    check rules("proc next(): int = gen + 1").len == 0
    check rules("vm.incGen(); gen.increase(); gen.inc2()").len == 0
    check rules("echo \"x; inc gen\"").len == 0
    check rules("refresh() # ; inc gen").len == 0
    check rules("if a == b: discard").len == 0
    check rules("proc bump() = d.gen.inc", product = false).len == 0

  test "a guard with != and a guard before the increment":
    check rules("if token != gen: return\ninc gen") ==
      @["generation-guard", "generation-counter"]

  test "a guard with the counter on the left":
    check rules("inc gen\nif gen == token: discard") ==
      @["generation-counter", "generation-guard"]

  test "an increment that opens a parenthesised statement list":
    check rules("(inc gen; refresh())") == @["generation-counter"]

  test "a call named inc inside a comparison is not an increment":
    check rules("if before != inc(gen): discard").len == 0

  test "a decrement is not an increment":
    check rules("gen = gen - 1").len == 0
    check rules("vm.loadEpoch = vm.loadEpoch - 1").len == 0

  test "an escaped quote does not end a string":
    check rules("echo \"a \\\" ; inc gen\"").len == 0

  test "a counter that is never incremented guards nothing":
    check rules("let gen = 3\nif token == gen: discard").len == 0
    check rules("inc count\nif count == 2: discard").len == 0

  test "hand-written loading flags":
    check rules("let isLoading = createSignal(false)") == @["loading-flag"]
    check rules("  state: createSignal(asIdle)") == @["loading-flag"]
    check rules("let s = createSignal[AsyncState](asReady)") == @["loading-flag"]
    for w in flagWords:
      checkpoint w
      check rules("let " & w & "Now = createSignal(false)") == @["loading-flag"]
    check rules("let query = createSignal(\"\")").len == 0
    # A field of an object constructor, named before its `:`.
    check rules("  isFetching: createSignal(false),") == @["loading-flag"]

  test "phase enums, on one line or over several":
    check rules("type\n  LoadPhase* = enum\n    lpIdle, lpLoading, lpReady\n") ==
      @["phase-enum LoadPhase"]
    check rules("type FetchStatus = enum fsIdle, fsFetching") == @["phase-enum FetchStatus"]
    check rules("type\n  SaveStage = enum\n    ssIdle\n    ssAwaitingAck\n") ==
      @["phase-enum SaveStage"]
    for m in phaseMembers:
      checkpoint m
      check rules("type XState = enum xIdle, x_" & m).len == 1

  test "a phase enum ends at its dedent":
    check rules("type\n  ViewState = enum\n    vsOpen, vsClosed\nlet waiting = 1\n").len == 0

  test "a phase enum ends at a sibling declaration":
    check rules("type\n  ViewState = enum\n    vsOpen, vsClosed\n" &
                "  Pane = object\n    waiting: bool\n").len == 0

  test "a phase enum is one finding, however many members wait":
    check rules("type\n  LoadPhase = enum\n    lpIdle\n    lpLoading\n    lpPending\n") ==
      @["phase-enum LoadPhase"]

  test "clean code, strings and comments stay quiet":
    check rules("let gen = 3\nlet q = createSignal(\"\")").len == 0
    check rules("type SearchMode* = enum smClient, smServer").len == 0
    check rules("echo \"inc gen\"").len == 0
    check rules("# inc d.gen").len == 0
    check rules("let isLoading = 1 # createSignal(false)").len == 0

  test "rule 2 is for product code only":
    check rules("inc d.gen", product = false).len == 0
    check rules("let isLoading = createSignal(false)", product = false).len == 0
    check rules("type LoadPhase = enum lpLoading", product = false).len == 0

  test "a finding prints as file:line: rule: text":
    let f = scanSource("src/a.nim", "\n  inc d.gen  ", true)[0]
    check $f == "src/a.nim:2: generation-counter: inc d.gen"

suite "legacy_api_gate -- scanning a site":
  let site = getTempDir() / ("isonim-legacy-api-gate-" & $getCurrentProcessId())
  setup:
    removeDir(site)
    createDir(site / "src" / "core")
    createDir(site / "src" / "vendor")
    createDir(site / "tests")
    writeFile(site / "src" / "main.nim", "let a = 1\n")
    writeFile(site / "src" / "core" / "vm.nim", "inc vm.gen\n")
    writeFile(site / "src" / "vendor" / "old.nim", "let r = createResource(x)\n")
    writeFile(site / "src" / "notes.md", "createResource\n")
    writeFile(site / "tests" / "t.nim", "inc d.gen\nimport isonim/core/transition\n")
    writeFile(site / "tests" / "config.nims", "switch(\"path\", \"..\")\n")
  teardown:
    removeDir(site)

  test "findings are labelled relative to the site, product rules per root":
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true),
                               ScanRoot(dir: "tests", product: false)])
    var got: seq[string]
    for f in scan.findings: got.add $f
    check got == @["src/core/vm.nim:1: generation-counter: inc vm.gen",
                   "tests/t.nim:2: legacy-import: import isonim/core/transition"]
    check "src/main.nim" in scan.files
    check "tests/config.nims" in scan.files
    check "src/notes.md" notin scan.files
    check scan.coverageGaps.len == 0

  test "vendored code is skipped by default, and only when asked":
    let byDefault = scanSite(site, [ScanRoot(dir: "src", product: true)])
    check "src/vendor/old.nim" notin byDefault.files
    let noSkips = scanSite(site, [ScanRoot(dir: "src", product: true)], skipDirs = [])
    check "src/vendor/old.nim" in noSkips.files
    check noSkips.findings.len == 2

  test "a skipped file is matched by identity":
    let scan = scanSite(site, [ScanRoot(dir: "tests", product: false)],
                        skipFiles = [site / "tests" / "t.nim"])
    check scan.files == @["tests/config.nims"]
    check scan.findings.len == 0

  test "a skipped file does not hide another file of the same name":
    writeFile(site / "src" / "t.nim", "let a = 2\n")
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true),
                               ScanRoot(dir: "tests", product: false)],
                        skipFiles = [site / "tests" / "t.nim"])
    check "tests/t.nim" notin scan.files
    check "src/t.nim" in scan.files

  test "a counter field incremented in one file guards in another":
    createDir(site / "src" / "vm")
    writeFile(site / "src" / "vm" / "model.nim",
      "type Vm* = object\n  loadGen*: int\n" &
      "proc reload*(vm: var Vm) = inc vm.loadGen\n")
    writeFile(site / "src" / "vm" / "view.nim",
      "proc fresh*(vm: Vm; t: int): bool =\n  t == vm.loadGen\n")
    writeFile(site / "tests" / "t2.nim", "check t == vm.loadGen\n")
    # A plain variable of the same name in another file is not that field.
    writeFile(site / "src" / "vm" / "other.nim",
      "proc first(loadGen: int): bool = loadGen == 0\n")
    # Nor is a `nil` check of a reference field that shares the name.
    writeFile(site / "src" / "vm" / "widget.nim",
      "if field.loadGen != nil: field.loadGen.reset()\n")
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true),
                               ScanRoot(dir: "tests", product: false)])
    var got: seq[string]
    for f in scan.findings: got.add $f
    check "src/vm/model.nim:3: generation-counter: proc reload*(vm: var Vm) = inc vm.loadGen" in got
    check "src/vm/view.nim:2: generation-guard: t == vm.loadGen" in got
    check got.len == 4

  test "a counter field read through .val or [] guards in another file":
    createDir(site / "src" / "vm")
    writeFile(site / "src" / "vm" / "model.nim",
      "proc reload*(vm: var Vm) =\n  inc vm.loadGen.val\n")
    writeFile(site / "src" / "vm" / "a.nim",
      "proc a(t: int): bool = t == vm.loadGen.val\n")
    writeFile(site / "src" / "vm" / "b.nim",
      "proc b(t: int): bool = vm.loadGen[] == t\n")
    writeFile(site / "src" / "vm" / "c.nim",
      "proc c(t: int): bool = t != vm.loadGen\n")
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true)])
    var got: seq[string]
    for f in scan.findings: got.add $f
    check "src/vm/a.nim:1: generation-guard: proc a(t: int): bool = t == vm.loadGen.val" in got
    check "src/vm/b.nim:1: generation-guard: proc b(t: int): bool = vm.loadGen[] == t" in got
    check "src/vm/c.nim:1: generation-guard: proc c(t: int): bool = t != vm.loadGen" in got
    check got.len == 5   # the three guards and the two increments

  test "a plain counter, or one beside a longer field name, stays in its file":
    createDir(site / "src" / "vm")
    writeFile(site / "src" / "vm" / "plain.nim", "inc loadGen\n")
    writeFile(site / "src" / "vm" / "history.nim",
      "inc epoch; history.epochs.add epoch\n")
    writeFile(site / "src" / "vm" / "view.nim",
      "proc fresh(vm: Vm; t: int): bool = t == vm.loadGen\n" &
      "proc same(vm: Vm; e: int): bool = e == vm.epoch\n")
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true)])
    check "src/vm/view.nim" in scan.files
    for f in scan.findings:
      checkpoint $f
      check f.file != "src/vm/view.nim"

  test "a counter field incremented only outside product code guards nothing":
    writeFile(site / "tests" / "bump.nim", "inc vm.loadGen\n")
    writeFile(site / "src" / "view.nim",
      "proc fresh(vm: Vm; t: int): bool = t == vm.loadGen\n")
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true),
                               ScanRoot(dir: "tests", product: false)])
    check "src/view.nim" in scan.files
    for f in scan.findings:
      checkpoint $f
      check f.file != "src/view.nim"

  test "vacuity: too few files, a missing root, a required file not read":
    let scan = scanSite(site,
      [ScanRoot(dir: "src", product: true, minFiles: 3),
       ScanRoot(dir: "site", product: true, minFiles: 1),
       ScanRoot(dir: "docs", product: true)],
      required = ["src/main.nim", "src/build.nim"])
    check scan.coverageGaps == @[
      "src: read 2 files, at least 3 required",
      "site: directory missing, at least 1 files required",
      "src/build.nim: required file not read"]

  test "vacuity: a scan that reads nothing is a gap even with no minimum":
    let scan = scanSite(site, [ScanRoot(dir: "docs", product: true)])
    check scan.files.len == 0
    check scan.coverageGaps == @["no file read: the scan proves nothing"]

  test "vacuity: enough files and every required one is no gap":
    let scan = scanSite(site, [ScanRoot(dir: "src", product: true, minFiles: 2)],
                        required = ["src/main.nim", "src/core/vm.nim"])
    check scan.coverageGaps.len == 0

suite "legacy_api_gate -- it stays out of applications":
  test "no module of IsoNim's runtime imports it":
    let src = currentSourcePath().parentDir.parentDir / "src" / "isonim"
    var importers: seq[string]
    var read = 0
    for path in walkDirRec(src, relative = true):
      if not path.endsWith(".nim"): continue
      inc read
      if path.replace('\\', '/') == "testing/legacy_api_gate.nim": continue
      for line in readFile(src / path).splitLines:
        let s = line.strip
        if (s.startsWith("import") or s.startsWith("from") or
            s.startsWith("include")) and "legacy_api_gate" in s:
          importers.add path
    check read > 100
    check importers.len == 0
