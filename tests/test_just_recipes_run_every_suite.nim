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
##
## Imports only the standard library.  NO MOCKS: the real Justfile and the
## real scripts.

import std/[algorithm, os, re, sets, strutils, unittest]

const
  RepoRoot = currentSourcePath().parentDir.parentDir
  ThisFile = "tests" / currentSourcePath().extractFilename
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

proc driverWalk(): HashSet[string] =
  ## Every file, relative to the repository root, that the Justfile or
  ## `repro.nim` names, or that a file so reached names (rule 5).
  let named = re("[A-Za-z0-9_][A-Za-z0-9_./-]*\\.(" &
                 ScriptExtensions.join("|") & ")\\b")
  var queue = @[("Justfile", ""), ("repro.nim", "")]
  result = initHashSet[string]()
  while queue.len > 0:
    let (name, fromDir) = queue.pop()
    var rel = ""
    for candidate in [normalizedPath(name), normalizedPath(fromDir / name)]:
      if candidate in ["Justfile", "repro.nim"] or
          candidate.split('/')[0] in ["tools", "scripts", "tests"]:
        if fileExists(RepoRoot / candidate):
          rel = candidate
          break
    if rel.len == 0 or rel in result: continue
    result.incl rel
    if rel == ThisFile: continue  # its lists name scripts it does not run
    for m in readFile(RepoRoot / rel).dropComments.findAll(named):
      queue.add (m, rel.parentDir)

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
