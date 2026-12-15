## An action's result cannot be `void`: `createAction` refuses a `run` that
## returns `PlatformFuture[void]` at the caller's line, with a message that
## names the rule and the remedy, for the plain action
## (`isonim/services/actions`) and the optimistic one (the `guess` overload
## in `isonim/services/optimistic`).
##
## Without the refusal such a call compiled, and the first ask failed deep
## inside actions.nim with "undeclared field: 'value'", far from the call
## and silent about the rule.
##
## `nim check` runs on each fixture in `tests/actions/compile_fail/`; each
## must fail with its `# expect:` text in the first `Error:` line, and that
## line must be attributed to the fixture at its `# expect-line:`, the
## `createAction` call, not to a library module. The `createAction`
## fixtures also ask the refused action, and no error may come from inside
## the library for that either. The `void_call` fixtures ask an action whose
## type names a void result (`Action[A, void]`, `OptimisticAction[A, void]`):
## `call` refuses it with a type mismatch at the ask, for an editor or
## `nim check` that goes on past the first error.
##
## C backend only: it shells out to `nim check` (the dev shell provides
## it). No mocks: the real compiler over real fixture files.
import std/[os, osproc, strutils, unittest]

const testsDir = parentDir(currentSourcePath())
const repoRoot = parentDir(testsDir)

type FixtureExpect = object
  wants: seq[string]
    ## Every `# expect:` line; all must appear in the first error.
  wantLine: int

proc readExpect(path: string): FixtureExpect =
  for line in lines(path):
    if line.startsWith("# expect:"):
      result.wants.add line[len("# expect:") .. ^1].strip()
    elif line.startsWith("# expect-line:"):
      result.wantLine = parseInt(line[len("# expect-line:") .. ^1].strip())
  doAssert result.wants.len > 0, path & ": missing '# expect:' header"
  doAssert result.wantLine > 0, path & ": missing '# expect-line:' header"

proc nimCheck(path: string): tuple[output: string, exitCode: int] =
  let nim = findExe("nim")
  doAssert nim.len > 0, "nim not on PATH (run under nix develop)"
  result = execCmdEx(
    nim & " check --hints:off " & quoteShell(path) & " 2>&1",
    workingDir = repoRoot)

proc firstErrorLine(output: string): string =
  for line in output.splitLines:
    if " Error: " in line:
      return line
  return ""

suite "actions: a void result is refused at the call":
  test "createAction and call refuse a void result at the caller's line":
    var count = 0
    for path in walkFiles(testsDir / "actions" / "compile_fail" / "*.nim"):
      checkpoint extractFilename(path)
      let exp = readExpect(path)
      let (output, exitCode) = nimCheck(path)
      checkpoint output
      check exitCode != 0
      # The very first line is the refusal at the call (`createAction` or
      # `call`): no "template/generic instantiation" trail through the
      # library ahead of it.
      check output.startsWith(path & "(" & $exp.wantLine & ", ")
      let err = firstErrorLine(output)
      check err.startsWith(path & "(" & $exp.wantLine & ", ")
      for want in exp.wants:
        check want in err
      # No error from inside the library, the first ask's included (its
      # instantiation used to fail with "undeclared field: 'value'").
      check "undeclared field" notin output
      for line in output.splitLines:
        if " Error: " in line:
          check line.startsWith(path & "(")
      inc count
    # `createAction` and `call`, each for the plain and the optimistic
    # action.
    check count == 4
