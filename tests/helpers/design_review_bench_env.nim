## REV-M9 — the controlled environment the benchmark tests give
## ``build/bin/design_review_bench``.
##
## The bench child does not inherit the test's environment: it gets the
## ``ISONIM_REVIEW_PG*`` variables naming the fixture cluster, ``PATH``
## (for the ``psql`` seeders) and ``HOME``, so no ambient credential
## (``PGPASSWORD``, ``PGSERVICE``, tokens, ...) reaches it.
##
## The binary loads libpq at run time (``db_connector`` resolves
## ``libpq.so(.5|)`` with ``dlopen``).  Where libpq is not in the system
## loader's default search path — a Nix dev shell on NixOS, or any host
## whose PostgreSQL client library is provisioned outside ``/usr/lib`` —
## the outer environment declares its directory on the platform's loader
## search path, and the test process itself loads libpq through it.  The
## child needs that same declaration, so ``benchChildEnv`` carries those
## loader-path variables, unchanged, and nothing else from the outer
## environment.

import std/[os, osproc, streams, strtabs]

const
  RepoRootHere = currentSourcePath().parentDir().parentDir().parentDir()
  BenchBin* = RepoRootHere / "build" / "bin" / "design_review_bench"

  LoaderPathVars*: seq[string] =
    when defined(macosx): @["DYLD_LIBRARY_PATH", "DYLD_FALLBACK_LIBRARY_PATH"]
    elif defined(windows): @[] # DLLs resolve through PATH, carried below.
    else: @["LD_LIBRARY_PATH"]
    ## The variables through which the outer environment declares where
    ## the native loader finds libpq.

  BenchChildVars*: seq[string] = @["ISONIM_REVIEW_PGPORT",
    "ISONIM_REVIEW_PGHOST", "ISONIM_REVIEW_PGDB", "ISONIM_REVIEW_PGUSER",
    "ISONIM_REVIEW_PGSEEDUSER", "PATH", "HOME"]
    ## Every other variable the child gets.

proc benchChildEnv*(port: int): StringTableRef =
  ## The bench child's whole environment for a fixture on ``port``.
  result = newStringTable(modeCaseSensitive)
  result["ISONIM_REVIEW_PGPORT"] = $port
  result["ISONIM_REVIEW_PGHOST"] = "127.0.0.1"
  result["ISONIM_REVIEW_PGDB"] = "isonim_design_review"
  result["ISONIM_REVIEW_PGUSER"] = "design_review_app"
  result["ISONIM_REVIEW_PGSEEDUSER"] = "design_review_migrator"
  result["PATH"] = getEnv("PATH")
  result["HOME"] = getEnv("HOME")
  for name in LoaderPathVars:
    if existsEnv(name):
      result[name] = getEnv(name)

proc runBenchChild*(port: int; args: openArray[string]):
    tuple[code: int; output: string] =
  ## Runs the bench binary with ``args`` in ``benchChildEnv(port)`` and
  ## returns its exit code and combined stdout/stderr.  The binary is
  ## started directly, not through ``/bin/sh``: macOS strips ``DYLD_*``
  ## from the environment of its protected system shell.
  if not fileExists(BenchBin):
    raise newException(IOError,
      "design_review_bench binary not found at " & BenchBin &
      ".  Build it with `just bench-design-review-build`.")
  let p = startProcess(BenchBin, args = @args, env = benchChildEnv(port),
      options = {poStdErrToStdOut})
  defer: p.close()
  result.output = p.outputStream.readAll()
  result.code = p.waitForExit()
