## Every `tests/test_*.nim` suite is run by some recipe of the Justfile.
##
## WHY.  The recipes name their suites by hand, and a suite that no recipe
## names is run by no gate: it rots unseen.  38 suites once sat in no
## recipe, and one of them (`test_branded_ui`) no longer compiled because
## the component it tests had changed under it.  A hand-kept list drifts
## the same way whenever a suite is added; this test fails when that
## happens again.
##
## WHAT THIS CHECKS.  isonim has many lanes (`test-c`, `test-js`,
## `test-editor`, `test-nginx`, the browser and design-review recipes, ...),
## so a suite counts as wired when ANY recipe reaches it, not only
## `just test`:
##   1. The corpus is the Justfile's text plus every script the Justfile
##      names by path (`tools/...`, `scripts/...`, `tests/...` with a
##      `.py`, `.sh`, `.mjs` or `.js` extension): some recipes run a
##      script that compiles and runs the suites itself.
##   2. A suite is reached when its stem (`test_signals`) occurs in the
##      corpus as a whole word, so `test_hmr` is not reached by a line that
##      names only `test_hmr_component`.
##   3. Every `tests/test_*.nim` on disk must be reached, except the suites
##      in `NotRunByAnyRecipe`, each of which says why.  A suite in that
##      list that a recipe does reach fails the test too, so the list
##      cannot go stale.
##   4. CONTROL.  The corpus must reach `test_signals` and this file.  If
##      it reaches neither, the scan read nothing and every verdict above
##      would be vacuous, so the run fails saying so.
##
## It reads text, so it cannot tell a recipe that runs a suite from one
## that only compiles it; the recipes here compile test files only to run
## them.  Suites in subdirectories of `tests/` (`tests/routing/t_*.nim`,
## ...) are not covered.
##
## SCRIPTS.  The same holds for the `tests/test_*` and `tests/verify_*`
## scripts with a `.mjs` or `.py` extension (browser and server tests,
## qualification drivers' browser halves).  Many are not named by the
## Justfile but started by a driver a recipe runs, so for them:
##   5. The driver corpus starts at the Justfile and `repro.nim` and follows
##      every file they name with a `.py`, `.sh`, `.mjs`, `.js` or `.nim`
##      extension under `tools/`, `scripts/` or `tests/`, then every such
##      file those name, and so on.  A name is resolved against the
##      repository root and, failing that, against the directory of the
##      file that names it (`Path(__file__).with_name('driver.py')`).
##      Comment lines (starting with `#`, `//`, `/*` or `*`) are dropped
##      first, so a script a comment only mentions is not reached, and
##      this file is not followed: its lists name scripts it does not run.
##   6. A script is reached when the walk arrives at it.  Every script on
##      disk must be reached, except those in `ScriptsNotRunByAnyRecipe`,
##      each with its reason; a listed script that is reached fails, as in 3.
##   7. CONTROL.  The walk must reach a script the Justfile names
##      (`tests/test_editor_server.py`), one only a `.nim` suite starts
##      (`tests/test_export_canonical.mjs`) and one only a driver named by
##      its bare file name starts (`tests/test_record_http_owner.mjs`).
##   8. Paths are kept in `/` form on every OS (`normalizedPath` writes `\`
##      on Windows), and the walk is also run when this file is compiled,
##      over a small fixture, so `nim check --os:windows` runs it with
##      Windows' separator.
##
## Like the suite check, it matches names, not invocations: a driver that
## only echoes a script's path, or names it in a string or docstring,
## counts as running it.
##
## Imports only the standard library.  NO MOCKS: the real Justfile and the
## real scripts (the compile-time fixture checks the path handling only).

import std/[algorithm, os, re, sets, strutils, unittest]

const
  RepoRoot = currentSourcePath().parentDir.parentDir
  ThisFile = "tests/" & currentSourcePath().extractFilename
    ## In `/` form, as every path the walk produces (rule 8).
  NotRunByAnyRecipe = [
    ("test_design_review_list_history_e2e",
     "needs the Linux-only owned Postgres fixture " &
     "(tests/helpers/owned_cli_pg_fixture.nim uses pidfds)"),
    ("test_design_review_save_brief_route",
     "needs the Linux-only owned Postgres fixture " &
     "(tests/helpers/owned_cli_pg_fixture.nim uses pidfds)"),
    ("test_editor_preview_streamed_zoom",
     "reads frames captured from a real GPUI launcher in a headless " &
     "Wayland session by the capture driver under tools/ (run by hand, " &
     "as its README says); it fails without them"),
    ("test_editor_real_preview",
     "needs a TUI launcher built in the isonim-examples sibling " &
     "(`just build-backends` there, or ISONIM_EXAMPLES_TUI_BIN)")]
    ## Suites no recipe runs, with the reason.  Keep it short: the remedy
    ## for a suite on it is a recipe that can run it.
  ScriptsNotRunByAnyRecipe = [
    ("tests/test_task_overhead_inputs.mjs",
     "takes the task-overhead build (tools/build_task_overhead.py, from " &
     "Git archives of a candidate commit and a real generated Tailwind map) " &
     "and a Playwright index as arguments; run by hand with the benchmark, " &
     "as docs/contributors/task-overhead.md describes")]
    ## `tests/{test,verify}_*.{mjs,py}` scripts no recipe or driver runs,
    ## with the reason.  The same rule: the remedy is a recipe.
  ScriptExtensions = ["py", "sh", "mjs", "js", "nim"]
    ## What the driver walk follows.

proc corpus(): string =
  ## The Justfile and every script it names by path.
  let justfile = readFile(RepoRoot / "Justfile")
  result = justfile
  var seen = initHashSet[string]()
  for m in justfile.findAll(re"(tools|scripts|tests)/[A-Za-z0-9_./-]+\.(py|sh|mjs|js)\b"):
    if m in seen: continue
    seen.incl m
    let path = RepoRoot / m
    if fileExists(path):
      result.add "\n"
      result.add readFile(path)

proc dropComments(text: string): string =
  ## `text` without its comment lines.
  for line in text.splitLines:
    let t = line.strip(trailing = false)
    if t.startsWith("#") or t.startsWith("//") or t.startsWith("/*") or
        t.startsWith("*"):
      continue
    result.add line
    result.add "\n"

proc slashed(path: string): string =
  ## `path` with `.` and `..` resolved, in `/` form on every OS.
  normalizedPath(path).replace('\\', '/')

proc parentOf(rel: string): string =
  ## The directory part of a `/`-form relative path ("" at the root).
  let i = rel.rfind('/')
  if i < 0: "" else: rel[0 ..< i]

proc isWordChar(c: char): bool = c in {'A'..'Z', 'a'..'z', '0'..'9', '_'}

proc namedFiles(text: string): seq[string] =
  ## The names in `text` with one of `ScriptExtensions`: within each run of
  ## `[A-Za-z0-9_./-]`, from its first word character to the last place an
  ## extension ends at a word boundary (the regex
  ## `[A-Za-z0-9_][A-Za-z0-9_./-]*\.(py|sh|mjs|js|nim)\b`, written without
  ## `std/re` so the walk also runs at compile time).
  var i = 0
  while i < text.len:
    if not (isWordChar(text[i]) or text[i] in {'.', '/', '-'}):
      inc i
      continue
    var j = i
    while j < text.len and (isWordChar(text[j]) or text[j] in {'.', '/', '-'}):
      inc j
    var first = i
    while first < j and not isWordChar(text[first]): inc first
    var last = -1
    for e in first + 1 ..< j:
      if text[e] != '.': continue
      for ext in ScriptExtensions:
        let stop = e + 1 + ext.len
        if stop <= j and text.continuesWith(ext, e + 1) and
            (stop == text.len or not isWordChar(text[stop])):
          last = max(last, stop)
    if last > 0:
      result.add text[first ..< last]
    i = j

proc driverWalk(exists: proc (rel: string): bool,
                read: proc (rel: string): string): HashSet[string] =
  ## Every file, as a `/`-form path relative to the repository root, that
  ## the Justfile or `repro.nim` names, or that a file so reached names
  ## (rule 5).  `exists` and `read` take such a path.
  var queue = @[("Justfile", ""), ("repro.nim", "")]
  result = initHashSet[string]()
  while queue.len > 0:
    let (name, fromDir) = queue.pop()
    var rel = ""
    let besideNamer = if fromDir.len == 0: name else: fromDir & "/" & name
    for candidate in [slashed(name), slashed(besideNamer)]:
      if (candidate in ["Justfile", "repro.nim"] or
          candidate.split('/')[0] in ["tools", "scripts", "tests"]) and
          exists(candidate):
        rel = candidate
        break
    if rel.len == 0 or rel in result: continue
    result.incl rel
    if rel == ThisFile: continue  # its lists name scripts it does not run
    for m in read(rel).dropComments.namedFiles:
      queue.add (m, parentOf(rel))

proc driverWalk(): HashSet[string] =
  ## The walk over this repository.
  driverWalk(proc (rel: string): bool = fileExists(RepoRoot / rel),
             proc (rel: string): string = readFile(RepoRoot / rel))

static:
  # Rule 8: the walk's path handling, run by the compiler for the target
  # OS (`nim check --os:windows tests/test_just_recipes_run_every_suite.nim`).
  const fixture = [
    ("Justfile", "test-x:\n    python3 tests/run_x.py\n" &
                 "# python3 tests/test_in_a_comment.py\n"),
    ("repro.nim", ""),
    ("tests/run_x.py",
     "run(['node', 'tests/test_a.mjs'])\n" &
     "runpy.run_path(Path(__file__).with_name('driver_b.py'))\n" &
     "run(['python3', 'helpers/../../tools/c.py'])\n"),
    ("tests/driver_b.py", "run(['node', 'test_b.mjs'])\n"),
    ("tools/c.py", ""),
    ("tests/test_a.mjs", ""),
    ("tests/test_b.mjs", ""),
    ("tests/test_in_a_comment.py", "")]
  proc inFixture(rel: string): bool =
    for (path, _) in fixture:
      if path == rel: return true
  proc fixtureText(rel: string): string =
    for (path, text) in fixture:
      if path == rel: return text
  let walked = driverWalk(inFixture, fixtureText)
  doAssert "tests/test_a.mjs" in walked, "walk: " & $walked
  doAssert "tests/test_b.mjs" in walked, "walk: " & $walked
  doAssert "tools/c.py" in walked, "walk: " & $walked
  doAssert "tests/test_in_a_comment.py" notin walked, "walk: " & $walked
  doAssert ThisFile == "tests/test_just_recipes_run_every_suite.nim"
  doAssert namedFiles("x ../tools/a.py.bak 'b.json' c.mjs") ==
    @["tools/a.py", "c.mjs"]

proc reaches(text, stem: string): bool =
  ## Whether `stem` occurs in `text` as a whole word.
  text.contains(re("(^|[^A-Za-z0-9_])" & stem & "([^A-Za-z0-9_]|$)"))

suite "the Justfile runs every tests/test_*.nim suite":
  let text = corpus()
  var suites: seq[string]
  for path in walkFiles(RepoRoot / "tests" / "test_*.nim"):
    suites.add path.extractFilename.changeFileExt("")
  suites.sort()

  test "control: the scan reaches a known suite and this one":
    check text.reaches("test_signals")
    check text.reaches(currentSourcePath().extractFilename.changeFileExt(""))
    check suites.len > 100

  test "every suite is reached by a recipe or listed with its reason":
    var excused = initHashSet[string]()
    for (stem, reason) in NotRunByAnyRecipe:
      excused.incl stem
      check reason.len > 0
    var unreached: seq[string]
    for stem in suites:
      if stem notin excused and not text.reaches(stem):
        unreached.add stem
    if unreached.len > 0:
      echo "  suites no recipe runs (add each to a recipe, or to " &
           "NotRunByAnyRecipe with the reason):"
      for stem in unreached:
        echo "    tests/", stem, ".nim"
    check unreached.len == 0

  test "every listed suite exists and is still reached by no recipe":
    for (stem, _) in NotRunByAnyRecipe:
      checkpoint(stem)
      check stem in suites
      check not text.reaches(stem)

suite "a recipe or its driver runs every tests/{test,verify}_* script":
  let walked = driverWalk()
  var scripts: seq[string]
  for kind in ["test", "verify"]:
    for ext in ["mjs", "py"]:
      for path in walkFiles(RepoRoot / "tests" / kind & "_*." & ext):
        scripts.add "tests/" & path.extractFilename
  scripts.sort()

  test "control: the walk reaches a script by each route":
    for script in ["tests/test_editor_server.py",
                   "tests/test_export_canonical.mjs",
                   "tests/test_record_http_owner.mjs"]:
      checkpoint(script)
      let reached = script in walked
      check reached
    check scripts.len > 150

  test "every script is reached by a recipe or listed with its reason":
    var excused = initHashSet[string]()
    for (script, reason) in ScriptsNotRunByAnyRecipe:
      excused.incl script
      check reason.len > 0
    var unreached: seq[string]
    for script in scripts:
      if script notin excused and script notin walked:
        unreached.add script
    if unreached.len > 0:
      echo "  scripts no recipe runs, directly or through a driver (add " &
           "each to a recipe, or to ScriptsNotRunByAnyRecipe with the reason):"
      for script in unreached:
        echo "    ", script
    check unreached.len == 0

  test "every listed script exists and is still reached by nothing":
    for (script, _) in ScriptsNotRunByAnyRecipe:
      checkpoint(script)
      let onDisk = script in scripts
      let reached = script in walked
      check onDisk
      check not reached
