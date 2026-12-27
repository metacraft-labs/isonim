## Grep gate for the Wanderlust example -- C target only (it reads the
## checkout's files).
##
## IsoNim's reactive core answers a ViewModel's asynchronous questions with
## async values (`isonim/services/async_value`): they drop the answer of a
## replaced question, derive loading and pending from what has arrived, and
## end with their owner. The older resource, suspense and transition API has
## been removed from the framework (`tests/test_stubs_removed.nim` keeps every
## file of the repository free of its names). This gate applies IsoNim's
## consumer rules to the example project (`examples/wanderlust`, the project
## the editor opens by default, read as a template by IsoNim apps) and its
## test, and keeps two facts true there:
##
##  1. No file mentions the old resource, suspense or transition API
##     (`createResource`, `createDeferredResource`, `createServerResource`,
##     `ResourceState`, `SuspenseContext`, `newSuspenseContext`,
##     `useTransition`, `startTransition`, or an import of
##     `isonim/core/resource`, `suspense` or `transition`, or of
##     `isonim/server/data_loading`).
##  2. No example code keeps a generation counter (an identifier named
##     `gen`, `generation`, `epoch` or ending in `Generation`, `Gen` or
##     `Epoch` that is incremented) or a stale guard comparing against one,
##     a hand-written loading flag (a `createSignal` named loading, pending,
##     busy, fetching or in flight, or one holding an `AsyncState`), or a
##     phase enum (an enum named `*Phase`, `*State`, `*Status` or `*Stage`
##     with a loading, pending, fetching, in-flight, awaiting, waiting or
##     refreshing member): that is the wiring an async value replaces.
##
## The rules, and the list of retired names they check, are IsoNim's
## (`isonim/testing/legacy_api_gate`, whose module documentation states each
## one), so this gate follows that list when it changes. Text after a `#`
## (a comment) is ignored, as are string literals for rule 2.
##
## Vacuity: the first suite runs the scanner over planted snippets and
## requires each rule to fire on its snippet and stay quiet on a clean one,
## and the last case requires the tree scan to have read the example's
## sources, so a scanner that silently matches nothing fails here rather
## than passing the real tree.

import std/[os, strutils, unittest]
import isonim/testing/legacy_api_gate

proc scan(file, text: string; product: bool): seq[LegacyApiFinding] =
  scanSource(file, text, product)

proc repoRoot(): string = currentSourcePath().parentDir.parentDir

const exampleTests = ["test_wanderlust_example.nim"]
  ## The example's own tests, scanned for rule 1 only.

proc scanExample(): LegacyApiScan =
  ## The example's sources, rules 1 and 2. Nothing under it is skipped:
  ## the example vendors nothing and keeps no build output.
  scanSite(repoRoot(),
    [ScanRoot(dir: "examples/wanderlust", product: true, minFiles: 8)],
    required = ["examples/wanderlust/components/viewmodels.nim"],
    skipDirs = [])

proc scanTree(): seq[LegacyApiFinding] =
  ## The example's sources (rules 1 and 2) and its test (rule 1).
  result = scanExample().findings
  for name in exampleTests:
    result.add scan("tests/" & name, readFile(repoRoot() / "tests" / name),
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
    let scanned = scanExample()
    for g in scanned.coverageGaps: checkpoint g
    check scanned.coverageGaps.len == 0
    var files = 0
    for path in walkDirRec(repoRoot() / "examples" / "wanderlust"):
      if path.endsWith(".nim"): inc files
    check files >= 8
    check fileExists(repoRoot() / "examples" / "wanderlust" / "components" /
      "viewmodels.nim")
