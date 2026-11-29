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
## Imports only the standard library.  NO MOCKS: the real Justfile and the
## real scripts.

import std/[algorithm, os, re, sets, unittest]

const
  RepoRoot = currentSourcePath().parentDir.parentDir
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
