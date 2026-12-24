## The 1.x resource, suspense and transition API, and the streaming
## renderer's hand-filled slot, stay removed -- C target only (it reads the
## checkout's files).
##
## IsoNim used to carry a Solid 1.x style resource (`createResource`,
## `createDeferredResource`, the server variant `createServerResource`, their
## state enum and the owner registry behind it) and two placeholders that
## never did what their names promised (a pending counter and a transition
## that was only a batch). Async data now lives in async values
## (`createAsync`, `isonim/services/async_value`) and a View shows a value
## that is not ready through the loading boundary (`isonim/core/loading`);
## the old modules were deleted. The streaming renderer's hand-filled slot
## (`ssrSuspense`, whose replacement markup the caller sent with
## `resolveBoundary`; `renderToStringAsync` and the exported
## `SuspenseBoundary` with them) was removed the same way: content streamed
## after the shell is a loading boundary, `streamLoading` in
## `isonim/ssr/streaming`, which stays. This gate keeps them deleted:
##
##  1. The modules that held the API do not exist.
##  2. No file of the repository mentions one of `removedNames`, or names
##     one of `removedModules` as a path (`core/resource`, `core / suspense`
##     and so on), in code, comments, strings or documentation. Identifiers
##     are compared the way Nim compares them (the first letter exactly, the
##     rest ignoring case and underscores), so `create_resource` counts too.
##
## Why not `isonim/testing/legacy_api_gate`, which consumers run: that
## scanner reads only `.nim` files and skips comments, because a consumer's
## comments may describe its migration. Here no mention may remain, in any
## kind of file, so the scan is a plain word scan. The gate does reuse the
## shared lists: every name and module of `legacyNames` and `legacyModules`
## must be in this gate's lists (checked below), so the two cannot drift.
##
## Files read: every file git tracks, plus untracked files that are not
## ignored (`git ls-files --cached --others --exclude-standard`), so build
## output is never read and a new file is read before it is committed.
## Only text files are read (by extension, plus `Justfile` and dot files
## such as `.gitignore`).
##
## Allowed files, each because it must name the removed API to do its job:
##
##  - this file: it holds the lists and plants mentions for its self-test;
##  - `src/isonim/testing/legacy_api_gate.nim`: the shared list of retired
##    names that consumers' own gates check against;
##  - `tests/test_legacy_api_gate.nim`: the shared scanner's test, which
##    plants uses of the retired names to prove each rule fires;
##  - `tests/test_wanderlust_no_legacy_apis.nim`: the example project's
##    consumer gate, which lists the names in its header and plants them in
##    its self-test;
##  - `demos/solid-reference/`: a SolidJS application kept for comparison;
##    its `createResource` is SolidJS's own API, not IsoNim's.
##
## Vacuity: the self-test suite requires the scanner to report a planted
## mention of every name and every module path (and of a spelling that
## differs only in case and underscores) and to stay quiet on look-alikes;
## the temp-copy suite copies the repository's scanned files to a temporary
## directory, requires the copy to scan clean, then plants one mention and
## requires exactly that one finding; and the tree scan must read the
## required files and at least `minFiles` files.

import std/[os, osproc, strutils, tempfiles, unittest]
import isonim/testing/legacy_api_gate

const
  removedNames* = [
    # core/resource and server/data_loading
    "createResource", "createDeferredResource", "createServerResource",
    "DeferredResource", "ResourceFetcherInfo", "ResourceState",
    "ownedResourceStates", "resourceStates",
    # core/suspense
    "SuspenseContext", "newSuspenseContext", "registerPending",
    "resolvePending", "inSuspense",
    # core/transition
    "startTransition", "useTransition", "TransitionState",
    # ssr/streaming's hand-filled slot, replaced by `streamLoading`
    "ssrSuspense", "resolveBoundary", "renderToStringAsync",
    "SuspenseBoundary"]
    ## Identifiers of the removed API. The bare type name `Resource` is not
    ## in the list: it is an ordinary English word in this repository's
    ## prose and data (the SSR serializer's "resource data", agent prompt
    ## "Resource:" lines, `RESOURCE.jsonl` evidence files), and code that
    ## used the removed type also used one of the names above.
  removedModules* = ["core/resource", "core/suspense", "core/transition",
                     "server/data_loading"]
    ## Paths (the last two segments) of the removed modules.
  removedFiles = ["src/isonim/core/resource.nim",
                  "src/isonim/core/suspense.nim",
                  "src/isonim/core/transition.nim",
                  "src/isonim/server/data_loading.nim"]
  allowedFiles = ["tests/test_stubs_removed.nim",
                  "src/isonim/testing/legacy_api_gate.nim",
                  "tests/test_legacy_api_gate.nim",
                  "tests/test_wanderlust_no_legacy_apis.nim"]
  allowedDirs = ["demos/solid-reference/"]
  textExtensions = [".nim", ".nims", ".nimble", ".md", ".txt", ".py",
    ".mjs", ".cjs", ".js", ".ts", ".tsx", ".json", ".html", ".css", ".sh",
    ".yml", ".yaml", ".toml", ".cfg", ".nix", ".sql", ".org", ".test"]
  requiredFiles = ["README.md", "AGENTS.md", "Justfile", "repro.nim",
                   "src/isonim/core/graph.nim", "src/isonim/server.nim",
                   "tests/test_context.nim", "tests/test_corner_cases.nim",
                   "docs/users/README.md", "prompts/ai-assistant.md"]
  minFiles = 1000

type Finding = tuple[file: string; line: int; what: string]

proc nimNormalized(id: string): string =
  ## `id` as Nim compares identifiers: the first character exactly, the
  ## rest with case and underscores ignored
  ## (https://nim-lang.org/docs/manual.html#lexical-analysis-identifier-equality).
  for i, c in id:
    if i == 0: result.add c
    elif c != '_': result.add c.toLowerAscii

proc tokens(line: string): seq[tuple[at: int; id: string]] =
  ## The identifier-like words of `line` with their start offsets.
  var i = 0
  while i < line.len:
    if line[i] in IdentChars:
      let start = i
      while i < line.len and line[i] in IdentChars: inc i
      result.add (start, line[start ..< i])
    else:
      inc i

proc scanText*(file, text: string): seq[Finding] =
  ## Every line of `text` that mentions a removed name or module path.
  var names: seq[string]
  for n in removedNames: names.add nimNormalized(n)
  var modules: seq[(string, string)]
  for m in removedModules:
    let parts = m.split('/')
    modules.add (nimNormalized(parts[0]), nimNormalized(parts[1]))
  let lines = text.splitLines
  for i, line in lines:
    let toks = tokens(line)
    var what = ""
    for k, t in toks:
      let norm = nimNormalized(t.id)
      if norm in names:
        what = t.id
        break
      if k + 1 < toks.len:
        # A path `a/b`, with blanks allowed around the slash, or a bracket
        # group `a/[x, b]` closed on the same line.
        let gap = line[t.at + t.id.len ..< toks[k + 1].at].replace(" ", "")
        var members: seq[string]
        if gap == "/":
          members.add toks[k + 1].id
        elif gap == "/[":
          let close = line.find(']', toks[k + 1].at)
          for m in toks[k + 1 .. ^1]:
            if close >= 0 and m.at > close: break
            members.add m.id
        for m in members:
          if (norm, nimNormalized(m)) in modules:
            what = t.id & "/" & m
            break
        if what.len > 0: break
    if what.len > 0:
      result.add (file, i + 1, what)

proc isText(rel: string): bool =
  let name = rel.extractFilename
  name == "Justfile" or (name.startsWith(".") and '.' notin name[1 .. ^1]) or
    name.splitFile.ext in textExtensions

proc isAllowed(rel: string): bool =
  if rel in allowedFiles: return true
  for d in allowedDirs:
    if rel.startsWith(d): return true
  false

proc scannedFiles(root: string): seq[string] =
  ## The repository's text files, relative to `root`, that the gate reads.
  let (output, code) = execCmdEx("git -C " & quoteShell(root) &
    " ls-files -z --cached --others --exclude-standard")
  doAssert code == 0, "git ls-files failed: " & output
  for rel in output.split('\0'):
    if rel.len > 0 and isText(rel) and not isAllowed(rel) and
       fileExists(root / rel):
      result.add rel

proc scanFiles(root: string; files: openArray[string]): seq[Finding] =
  for rel in files:
    result.add scanText(rel, readFile(root / rel))

let repoRoot = currentSourcePath().parentDir.parentDir

suite "stubs_removed -- self-test":
  test "every removed name is reported":
    for n in removedNames:
      checkpoint n
      check scanText("x.nim", "let r = " & n & "(x)").len == 1
      check scanText("x.md", "See `" & n & "` for details.").len == 1
      check scanText("x.nim", "# " & n & " was the old way").len == 1

  test "a spelling Nim treats as the same identifier is reported":
    check scanText("x.nim", "create_resource(f)").len == 1
    check scanText("x.nim", "startTRANSITION(f)").len == 1
    check scanText("x.nim", "Suspense_Context").len == 1
    check scanText("x.nim", "x.owned_resource_states").len == 1

  test "every removed module path is reported":
    for m in removedModules:
      checkpoint m
      check scanText("x.nim", "import isonim/" & m).len == 1
      let parts = m.split('/')
      check scanText("x.md", "`isonim/" & parts[0] & " / " & parts[1] & ".nim`").len == 1
      check scanText("x.nim", "import isonim/" & parts[0] & "/[types, " &
                     parts[1] & "]").len == 1
    check scanText("x.nim", "import isonim/core/[signals]").len == 0
    check scanText("x.nim", "import isonim/core/[signals], std/os").len == 0

  test "one finding per line, with its line number":
    let found = scanText("x.nim", "let a = 1\nlet r = createResource(f); startTransition(g)\n")
    check found.len == 1
    if found.len == 1:
      check found[0].line == 2
      check found[0].what == "createResource"

  test "look-alikes are not reported":
    check scanText("x.nim", "let r = createAsync(f)").len == 0
    check scanText("x.nim", "type EmailAsyncResource = ref object").len == 0
    check scanText("x.nim", "resourceStatesView, isResource, Resources").len == 0
    check scanText("x.py", "BLOCKED: resource admission").len == 0
    check scanText("x.nim", "import isonim/core/[types, resource_view]").len == 0
    check scanText("x.mjs", "const startCssTransition = () => 1").len == 0
    check scanText("x.md", "resource and suspense were removed").len == 0
    check scanText("x.nim", "ctx.streamLoading(body, fallback)").len == 0
    check scanText("x.nim", "StreamBoundary(id: id)").len == 0

  test "the hand-filled streaming slot's names are reported":
    check scanText("x.nim", "ssrSuspense(); SuspenseBoundary").len == 1
    check scanText("x.nim", "ctx.ssr_suspense(fb, c)").len == 1
    check scanText("x.nim", "sr.ctx.resolveBoundary(id, html)").len == 1
    check scanText("x.md", "`renderToStringAsync` returned the shell").len == 1
    check scanText("x.nim", "var b: Suspense_Boundary").len == 1

  test "the shared retired-API lists are covered by this gate's lists":
    for n in legacyNames:
      checkpoint n
      check n in removedNames
    for m in legacyModules:
      checkpoint m
      check m.split('/')[^2 .. ^1].join("/") in removedModules

suite "stubs_removed -- the repository":
  let files = scannedFiles(repoRoot)

  test "the removed modules do not exist":
    for f in removedFiles:
      checkpoint f
      check not fileExists(repoRoot / f)

  test "the scan read the repository":
    checkpoint "files read: " & $files.len
    check files.len >= minFiles
    for r in requiredFiles:
      checkpoint r
      check r in files

  test "no file mentions the removed API":
    let found = scanFiles(repoRoot, files)
    for f in found:
      checkpoint f.file & ":" & $f.line & ": " & f.what
    check found.len == 0

suite "stubs_removed -- a temporary copy":
  test "a copy scans clean, and a planted mention is the one finding":
    let files = scannedFiles(repoRoot)
    let copy = createTempDir("isonim_stubs_removed_", "")
    defer: removeDir(copy)
    for rel in files:
      createDir((copy / rel).parentDir)
      copyFile(repoRoot / rel, copy / rel)
    check scanFiles(copy, files).len == 0
    # Plant one mention in a comment of a real source file.
    let target = "src/isonim/core/graph.nim"
    check target in files
    writeFile(copy / target, readFile(copy / target) &
      "\n# planted: newSuspenseContext\n")
    let found = scanFiles(copy, files)
    check found.len == 1
    if found.len == 1:
      check found[0].file == target
      check found[0].what == "newSuspenseContext"
    # And a module path in a document.
    writeFile(copy / "README.md", readFile(copy / "README.md") &
      "\nSee isonim/server/data_loading.\n")
    check scanFiles(copy, files).len == 2
