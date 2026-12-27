## The editor build bakes its brief index into a build artifact, not into a
## tracked source file.
##
## `just editor-build` runs `editor-bake-briefs` first, which indexes a
## `briefs/` tree (the examples sibling by default, `$ISONIM_BRIEFS` when set)
## and compiles the result into the editor bundle. An ordinary build must leave
## the git tree as it found it, so the bake writes a JSON document under
## `build/` (`$ISONIM_BRIEF_INDEX_OUT` overrides the path) and the bundle
## compiles that document in with `-d:isonimBriefIndexJson`. The checked-in
## `brief_index_static.nim` stays the fallback index for every other build
## (unit tests and fixture bundles that do not bake), and changes only when
## it is refreshed on purpose with `just editor-bake-briefs-snapshot`.
##
## These tests drive the real Justfile recipes with `just`: the bake runs for
## real against a fixture `briefs/` tree whose index differs from the
## checked-in one, so a recipe that still regenerated the tracked module would
## change it and fail the first test. The bundle compile commands are read
## from `just --dry-run`, which prints each recipe line with its variables
## expanded and runs nothing, and the define they carry is compiled into a
## probe that must report exactly the fixture's briefs.

import std/[algorithm, json, os, osproc, strtabs, strutils, tempfiles, unittest]

const
  Root = currentSourcePath().parentDir.parentDir
  Fixture = Root / "tests" / "fixtures" / "design_review" / "briefs_valid"
  Probe = Root / "tests" / "helpers" / "consumer_brief_index_probe.nim"
  StaticModule = Root / "src" / "isonim" / "editor" / "design_review" /
    "brief_index_static.nim"
  Define = "-d:isonimBriefIndexJson="

proc run(cmd: string; env: StringTableRef = nil): string =
  ## Run ``cmd`` from the repository root; a non-zero exit fails the test.
  let (output, code) = execCmdEx(cmd, workingDir = Root, env = env)
  doAssert code == 0, cmd & "\n" & output
  output

proc bakeEnv(outPath: string): StringTableRef =
  ## The process environment plus the two bake overrides.
  result = newStringTable(modeCaseSensitive)
  for k, v in envPairs():
    result[k] = v
  result["ISONIM_BRIEFS"] = Fixture
  result["ISONIM_BRIEF_INDEX_OUT"] = outPath

proc trackedChanges(): string =
  ## Tracked files that differ from HEAD, as git reports them.
  run("git status --porcelain --untracked-files=no")

proc fixtureIds(): seq[string] =
  for kind, path in walkDir(Fixture):
    if kind == pcDir:
      for f in walkFiles(path / "*.md"):
        for line in readFile(f).splitLines:
          if line.startsWith("briefId: "):
            result.add line["briefId: ".len .. ^1].strip
  result.sort()

proc snapshotIds(): seq[string] =
  ## Brief ids of the checked-in index, read from the module's JSON text.
  for line in readFile(StaticModule).splitLines:
    let field = line.strip
    if field.startsWith("\"briefId\": "):
      result.add field.split(": ", 1)[1].strip(chars = {'"', ','})
  result.sort()

proc bundleCompileLine(dryRun, entry: string): string =
  ## The single ``nim js`` line of a dry run that compiles ``entry``.
  var found: seq[string]
  for line in dryRun.splitLines:
    if "nim js" in line and line.strip.endsWith(entry):
      found.add line
  doAssert found.len == 1, "expected one `nim js` line for " & entry &
    ", found " & $found.len & ":\n" & dryRun
  found[0]

proc defineValue(line: string): string =
  ## The path ``-d:isonimBriefIndexJson`` names on ``line``, unquoted; empty
  ## when the line carries no such define.
  let at = line.find(Define)
  if at < 0:
    return ""
  var rest = line[at + Define.len .. ^1]
  if rest.startsWith("\""):
    return rest[1 ..< rest.find('"', 1)]
  if rest.startsWith("'"):
    return rest[1 ..< rest.find('\'', 1)]
  rest.split(' ')[0]

proc restoreModule(before: string): string =
  ## Put the checked-in module back if a bake rewrote it, and return what the
  ## bake left there. A regressed recipe must fail the test without leaving
  ## the checkout modified (``require`` quits, so this cannot be a ``defer``).
  result = readFile(StaticModule)
  if result != before:
    writeFile(StaticModule, before)

proc bakeRestoring(outPath, before: string) =
  ## Run the real bake recipe; restore the checked-in module even if it fails.
  try:
    discard run("just editor-bake-briefs", bakeEnv(outPath))
  except CatchableError, AssertionDefect:
    discard restoreModule(before)
    raise

suite "editor brief bake":
  test "baking the editor's briefs leaves every tracked file unchanged":
    let scratch = createTempDir("isonim-bake-clean-", "")
    defer: removeDir(scratch)
    let outPath = scratch / "build" / "brief-index.json"
    let expected = fixtureIds()
    # Vacuity guard: the fixture's index is not the checked-in one, so a bake
    # that still regenerated the tracked module would have to change it.
    check expected.len == 3
    check snapshotIds().len > expected.len
    check snapshotIds() != expected
    let before = readFile(StaticModule)
    let changesBefore = trackedChanges()
    bakeRestoring(outPath, before)
    let changesAfter = trackedChanges()
    let moduleUnchanged = restoreModule(before) == before
    check moduleUnchanged
    check changesAfter == changesBefore
    # The index went to the artifact instead, and it is the fixture's.
    require fileExists(outPath)
    let doc = parseFile(outPath)
    var ids: seq[string]
    for b in doc["briefs"].items:
      ids.add b["briefId"].getStr()
      # The artifact ships inside bundles: no checkout's absolute path.
      let source = b["sourceFile"].getStr()
      check not source.isAbsolute
      check source.startsWith(Fixture.lastPathPart & "/")
      check fileExists(Fixture.parentDir / source)
    ids.sort()
    check ids == expected

  test "the editor bundles compile in the index the bake wrote":
    let scratch = createTempDir("isonim-bake-bundle-", "")
    defer: removeDir(scratch)
    let outPath = scratch / "build" / "brief-index.json"
    let dryRun = run("just --dry-run editor-daemon-chat-build 2>&1",
      bakeEnv(outPath))
    let editorLine = bundleCompileLine(dryRun, "src/isonim/editor/main.nim")
    let daemonLine = bundleCompileLine(dryRun,
      "tests/helpers/editor_daemon_chat_browser.nim")
    check defineValue(editorLine) == outPath
    check defineValue(daemonLine) == outPath
    # The define makes a bundle carry the document at that path: bake the
    # fixture there and compile the probe with the bundle's own define.
    let before = readFile(StaticModule)
    bakeRestoring(outPath, before)
    let moduleUnchanged = restoreModule(before) == before
    check moduleUnchanged
    require fileExists(outPath)
    let exe = scratch / "probe"
    discard run("nim c --hints:off --path:src " &
      Define & quoteShell(defineValue(editorLine)) &
      " --nimcache:" & quoteShell(scratch / "cache") &
      " -o:" & quoteShell(exe) & " " & quoteShell(Probe))
    var ids = run(quoteShell(exe)).strip.splitLines
    ids.sort()
    check ids == fixtureIds()
