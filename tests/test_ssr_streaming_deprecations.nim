## The hand-filled streaming slot of `isonim/ssr/streaming` is deprecated,
## and the compiler says so where it is used.
##
## WHAT THIS CHECKS.  `nim check` on a probe module
## (`tests/helpers/ssr_streaming_deprecated_uses.nim`) that uses, from
## outside the module, `ssrSuspense`, `resolveBoundary`,
## `renderToStringAsync`, the `SuspenseBoundary` type and `streamLoading`:
##
##   1. the probe compiles (exit 0), so the warnings below come from a
##      successful check and not from a broken one;
##   2. each of the four deprecated names gets a `[Deprecated]` warning
##      located in the probe that names it, and whose message points to
##      `streamLoading`, the boundary that replaces them;
##   3. `streamLoading` is not reported deprecated (negative control);
##   4. `isonim/ssr/streaming` itself yields no `[Deprecated]` warning, so
##      the module keeps its own plumbing on names that are not deprecated
##      and a build of it stays quiet.
##
## WHY.  A deprecation that the compiler does not report is invisible to the
## code that still uses the old names; a type alias in particular is easy to
## declare in a way that is never reported.  Running the compiler is the
## only way to see what a user of the module sees.
##
## The probe's nimcache follows the repository's rule (`config.nims`): a
## `nim check` of it keeps its intermediate files under this checkout's
## `.nimcache/tests/helpers/`.  Its search paths are passed explicitly,
## because `tests/config.nims` resolves them relative to the compiled
## module's directory, which for the probe is `tests/helpers/`.
##
## NO MOCKS: the real compiler on a real module.

import std/[os, osproc, streams, strutils, unittest]

const
  SelfSource = currentSourcePath()
  CompilerAtBuild = getCurrentCompilerExe()
  DeprecatedNames = ["ssrSuspense", "resolveBoundary",
                     "renderToStringAsync", "SuspenseBoundary"]
  Replacement = "streamLoading"

let root = SelfSource.parentDir.parentDir
let probe = root / "tests" / "helpers" / "ssr_streaming_deprecated_uses.nim"
let streamingModule = root / "src" / "isonim" / "ssr" / "streaming.nim"
let nimExe =
  if fileExists(CompilerAtBuild): CompilerAtBuild
  else: findExe("nim")
if nimExe.len == 0 or not fileExists(probe):
  echo "ssr-streaming-deprecations: no compiler (", CompilerAtBuild,
    ") or no probe (", probe, "): refusing to report a verdict"
  quit(2)

let args = @["check", "--hints:off", "--listFullPaths:on", "--colors:off",
             "--path:" & root / "src",
             "--path:" & root.parentDir / "nim-everywhere" / "src",
             probe]
let p = startProcess(nimExe, workingDir = root, args = args,
                     options = {poStdErrToStdOut})
let output = p.outputStream.readAll()
let code = p.waitForExit()
p.close()
echo "ssr-streaming-deprecations: `nim ", args.join(" "), "` exited ", code

proc deprecations(): seq[string] =
  for line in output.splitLines():
    if line.contains("[Deprecated]"):
      result.add line

proc locatedIn(line, file: string): bool =
  ## Nim prints `<file>(<line>, <col>) Warning: ...`.
  line.startsWith(file & "(")

proc reported(name: string): seq[string] =
  ## The deprecation warnings in the probe that name `name`: Nim words them
  ## `<message>; <name> is deprecated [Deprecated]`.
  for line in deprecations():
    if line.locatedIn(probe) and line.contains(name & " is deprecated"):
      result.add line

suite "ssr/streaming deprecations":
  test "the probe compiles":
    if code != 0:
      echo output
    check code == 0

  for name in DeprecatedNames:
    test name & " is reported deprecated, pointing to " & Replacement:
      let found = reported(name)
      if found.len == 0:
        echo "  no deprecation of ", name, " in:\n", output
      check found.len > 0
      for line in found:
        checkpoint line
        check line.contains(Replacement)

  test Replacement & " is not reported deprecated":
    check reported(Replacement).len == 0

  test "the module itself yields no deprecation warning":
    for line in deprecations():
      checkpoint line
      check not line.locatedIn(streamingModule)
