## REV-M9 — the benchmark child's controlled environment.
##
## The four benchmark tests run ``build/bin/design_review_bench`` in an
## environment built from scratch (``helpers/design_review_bench_env``).
## The binary loads libpq at run time, so where libpq is reachable only
## through the loader path the outer environment declares, a child that
## lacks that declaration fails with ``could not load: libpq.so(.5|)``
## and measures nothing.  These tests pin both halves of the contract:
## the loader path reaches the child unchanged, and nothing else from the
## outer environment does.

import std/[os, sets, strtabs, strutils, unittest]

import helpers/design_review_bench_env
import helpers/design_review_pg_fixture

const AmbientVars = ["PGPASSWORD", "PGSERVICE", "ISONIM_BENCH_AMBIENT_TOKEN"]

proc saveEnv(names: openArray[string]): seq[(string, bool, string)] =
  for name in names:
    result.add((name, existsEnv(name), getEnv(name)))

proc restoreEnv(saved: seq[(string, bool, string)]) =
  for (name, present, value) in saved:
    if present: putEnv(name, value)
    else: delEnv(name)

suite "REV-M9 bench child environment":
  test "bench_child_env_carries_the_loader_path_and_no_ambient_variables":
    let saved = saveEnv(LoaderPathVars & @AmbientVars)
    defer: restoreEnv(saved)
    for i, name in LoaderPathVars:
      putEnv(name, "/declared/libpq-" & $i & "/lib:/declared/other/lib")
    for name in AmbientVars:
      putEnv(name, "ambient-" & name)

    let env = benchChildEnv(54321)
    for i, name in LoaderPathVars:
      check env.hasKey(name)
      check env.getOrDefault(name) ==
        "/declared/libpq-" & $i & "/lib:/declared/other/lib"
    for name in AmbientVars:
      check not env.hasKey(name)
    var keys = initHashSet[string]()
    for key, _ in env.pairs: keys.incl key
    check keys == toHashSet(BenchChildVars & LoaderPathVars)
    check env.getOrDefault("ISONIM_REVIEW_PGPORT") == "54321"

  test "bench_child_env_omits_an_undeclared_loader_path":
    let saved = saveEnv(LoaderPathVars)
    defer: restoreEnv(saved)
    for name in LoaderPathVars: delEnv(name)
    let env = benchChildEnv(54321)
    for name in LoaderPathVars:
      check not env.hasKey(name)

  test "bench_child_loads_libpq_and_measures_against_real_postgres":
    let f = newPgFixture()
    defer: f.shutdown()
    let r = runBenchChild(f.port, ["--routine:record_capture",
      "--iterations:20", "--no-fixtures", "--no-write"])
    check "could not load" notin r.output
    check "record_capture p50=" in r.output.splitWhitespace().join(" ")
    check r.code == 0
    if r.code != 0:
      echo r.output
