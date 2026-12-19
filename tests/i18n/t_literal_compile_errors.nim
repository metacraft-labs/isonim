## t_literal_compile_errors: each program under compile_fail/literals/ must
## fail to compile with the messages its `# expect:` lines name, and its
## `_ok` twin must compile. Runs on the C backend; it drives the compiler.

import std/[unittest, os, osproc, strutils, algorithm]

const
  here = currentSourcePath().parentDir
  caseDir = here / "compile_fail" / "literals"
  srcDir = here / ".." / ".." / "src"
  expectedCases = 11

proc check(file: string): (int, string) =
  var flags = ""
  for line in readFile(file).splitLines:
    if line.startsWith("# flags: "): flags = line["# flags: ".len .. ^1]
  let cmd = quoteShell(getCurrentCompilerExe()) & " check --hints:off " &
            "--path:" & quoteShell(srcDir) & " " & flags & " " & quoteShell(file)
  let (output, code) = execCmdEx(cmd, options = {poStdErrToStdOut})
  (code, output)

suite "literal compile errors":
  test "every case fails with its message; every twin compiles":
    var cases: seq[string]
    for f in walkFiles(caseDir / "*.nim"):
      if not f.endsWith("_ok.nim"): cases.add f
    cases.sort()
    # Vacuity guard: the pinned set of cases ran, each with a twin.
    check cases.len == expectedCases
    for c in cases:
      let (code, output) = check(c)
      var expects: seq[string]
      for line in readFile(c).splitLines:
        if line.startsWith("# expect: "): expects.add line["# expect: ".len .. ^1]
      check expects.len > 0
      check code != 0
      for e in expects:
        if e notin output:
          checkpoint c.extractFilename & ": missing " & e.escape & "\n" & output
          fail()
      let twin = c.changeFileExt("") & "_ok.nim"
      check fileExists(twin)
      let (tcode, toutput) = check(twin)
      if tcode != 0:
        checkpoint twin.extractFilename & " does not compile:\n" & toutput
        fail()
