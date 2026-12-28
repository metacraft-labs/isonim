# IsoNim — Isomorphic reactive web framework for Nim

# `{{rq}}`: the RunQuota bridge (see runquota.just). Every heavy command in a
# recipe that does not go through `repro` (each `nim`, `node`, `npm`, `npx`,
# `yarn` and `nix build`, and each script that drives them) is prefixed with
# it, so it takes a lease from the host's shared budget; it is empty where
# RunQuota is absent. Recipes that call other recipes, and scripts that do
# (`benchmarks/bench-ab.sh`, `scripts/collect-metrics.sh`), are not prefixed:
# the recipes they run take their own leases. Long-running servers
# (`storybook`, `bench-results`) are not prefixed either.
import 'runquota.just'

# One-time provisioning for a fresh clone.  `git clone` does not populate
# submodules, and `src/isonim/layout/yoga` (facebook/yoga) is one: without it
# `isonim/layout/{flexbox,layout_engine,yoga_bindings}` — and every downstream
# consumer, notably isonim-tui's `layout/terminal_layout.nim` — cannot compile.
# Nothing else in this repo ran this, which is why fresh clones were broken.
setup:
    git -C "{{justfile_directory()}}" submodule update --init --recursive

# Native ORC build of the compact choice strip's tests under AddressSanitizer:
# a choice that rebuilds the strip's options must not free the running
# callback -- the strip's own chips (`test_choice_row_activation`) and a
# mounted property row's scope chips and Detach over repeated rounds
# (`test_editor_shared_scope_ownership`). `-d:useMalloc` lets ASan see every
# allocation; the runtime is linked statically so it comes first even when
# the shell preloads a library. Leaks are checked too (`tests/asan/lsan.supp`
# names only a preloaded shim's own allocations).
test-asan-compact-choice:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{justfile_directory()}}"
    mkdir -p build/asan
    for t in test_choice_row_activation test_editor_shared_scope_ownership; do
      {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native \
        --passC:-fsanitize=address --passC:-fno-omit-frame-pointer \
        --passL:-fsanitize=address --passL:-static-libasan \
        --out:build/asan/$t tests/$t.nim
      ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 \
        LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/asan/$t
    done

# Fail loudly when a declared submodule is not provisioned, instead of letting
# it surface as an opaque Nim error deep inside a consumer's import graph.
# Wired into CI ahead of the test recipes; also runnable by hand.
check-submodules:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{justfile_directory()}}"
    # `git submodule status` prefixes uninitialised entries with '-'.
    missing="$(git submodule status --recursive | grep '^-' | awk '{print $2}' || true)"
    if [ -n "$missing" ]; then
      echo "ERROR: git submodule(s) declared in .gitmodules but not initialised:" >&2
      echo "$missing" | sed 's/^/  - /' >&2
      echo "" >&2
      echo "A plain 'git clone' does not populate submodules. Run:" >&2
      echo "    just setup" >&2
      echo "(equivalently: git submodule update --init --recursive)" >&2
      echo "" >&2
      echo "In CI, give actions/checkout 'submodules: recursive'." >&2
      exit 1
    fi
    echo "[check-submodules] all $(git submodule status --recursive | wc -l | tr -d ' ') submodule(s) initialised"

# Fail loudly when a declared cross-repo sibling is not provisioned, and when
# `tests/config.nims`, or a test that `test-c` or `test-js` runs, reaches a
# sibling `.github/sibling-repos` does not declare. Same purpose as
# `check-submodules`, one layer out.
#
# Both halves were broken at once. ci.yml carried no `setup-dev-env`, so NO
# sibling was on disk; and `.github/sibling-repos` named 4 of the 8 that
# `tests/config.nims` resolves, so even adding the step would have provisioned
# half a workspace. Either half surfaces as `cannot open file: <nim module>`
# from inside src/ — a message that names neither this repo's declaration file
# nor the repo the module lives in.
#
# Wired into CI ahead of the test recipes; also runnable by hand.
check-siblings:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{justfile_directory()}}"

    decl_file=".github/sibling-repos"
    cfg="tests/config.nims"

    if [ ! -f "$decl_file" ]; then
      echo "ERROR: $decl_file is missing; CI has nothing to provision from." >&2
      exit 1
    fi

    # One repo per line. Strip comments and blanks, then strip the optional
    # `owner/` prefix and the optional `=<rev>` / `!=<rev>` pin, leaving the
    # bare name — which is what the clone is placed at (`../<name>`).
    declared="$(
      sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$decl_file" \
        | sed -e 's/!\{0,1\}=.*$//' -e 's#^.*/##' \
        | grep -v '^$' \
        | sort -u
    )"

    # PART 1 — everything declared must be on disk next to this checkout.
    missing=""
    for repo in $declared; do
      [ -d "../$repo" ] || missing="$missing $repo"
    done
    if [ -n "$missing" ]; then
      echo "ERROR: cross-repo sibling(s) declared in $decl_file but not present:" >&2
      for repo in $missing; do echo "  - ../$repo" >&2; done
      echo "" >&2
      echo "Nim resolves these through 'switch(\"path\", ...)' in $cfg." >&2
      echo "Absent, the compile fails deep inside src/ with 'cannot open file:'" >&2
      echo "naming a module, not a repo — which is what this check replaces." >&2
      echo "" >&2
      echo "Locally: clone each one adjacent to this repo (a workspace checkout" >&2
      echo "already has them), e.g.  git -C .. clone git@github.com:metacraft-labs/<name>" >&2
      echo "In CI: the job must run metacraft-labs/metacraft-github-actions/setup-dev-env," >&2
      echo "which clones every $decl_file entry at the revision repro.lock or the list records." >&2
      exit 1
    fi

    # PART 2 — everything ANY config.nims reaches must be declared. This is the
    # drift that made PART 1 insufficient on its own: a path added without a
    # matching declaration is a sibling CI will never clone.
    #
    # This used to read `tests/config.nims` ALONE, and matched the literal
    # prefix `../../`. Both were too narrow, and the narrowness was not
    # theoretical — the tree already had two configs it could not see:
    #
    #   demos/config.nims                      `$projectDir/../../nim-everywhere/src`
    #   benchmarks/keyed/isonim/src/config.nims  five `..` up, a different prefix
    #
    # so a sibling reached only from a demo or a benchmark was invisible to a
    # guard whose whole purpose is finding exactly that. Every config.nims in
    # the repo is scanned now, and each `$projectDir` path is RESOLVED against
    # its own directory rather than pattern-matched, so the number of `..` no
    # longer has to be guessed. Anything that lands outside the repo root is a
    # sibling reference, whatever depth it was written at.
    #
    # vendor/ and the yoga submodule are excluded: they are third-party trees
    # whose configs describe their own layout, not isonim's siblings.
    root_name="$(basename "$PWD")"
    reached=""
    cfg_count=0
    while IFS= read -r cfgfile; do
      cfg_count=$((cfg_count + 1))
      cfgdir="$(dirname "$cfgfile")"
      while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        # Normalise "<cfgdir>/<rel>" by string, not by realpath: the target need
        # not exist (PART 1 owns existence) and realpath -m is not portable.
        # Anchored at the repo's own directory NAME, so that a path staying
        # inside the repo still begins with it and only an escape does not.
        norm=""
        IFS='/' read -r -a parts <<< "$root_name/${cfgdir#./}/${rel}"
        for p in "${parts[@]}"; do
          case "$p" in
          ""|".") ;;
          "..") norm="${norm% *}" ;;
          *) norm="$norm $p" ;;
          esac
        done
        # Inside the repo -> not a sibling. Outside -> the path was rewritten
        # relative to the repo's PARENT, so it now starts with the repo's own
        # directory name for anything internal; a sibling starts with its own.
        set -- $norm
        [ "$#" -ge 1 ] || continue
        [ "$1" = "$root_name" ] && continue
        reached="$reached $1"
        # `thisDir() & "/.."` also means the directory of the config, spelled
        # for a config that modules in subdirectories read.
      done < <({ grep -o -E '\$projectDir[A-Za-z0-9_./-]*' "$cfgfile" || true
                 grep -v '^[[:space:]]*#' "$cfgfile" | grep -o -E 'thisDir\(\) & "/[A-Za-z0-9_./-]*' || true
               } | sed -e 's#^\$projectDir/\{0,1\}##' -e 's#^thisDir() & "/##')
    done < <(find . -name 'config.nims' -not -path './vendor/*' -not -path './src/isonim/layout/yoga/*' | sort)

    reached="$(printf '%s\n' $reached | grep -v '^$' | sort -u)"
    undeclared=""
    for repo in $reached; do
      printf '%s\n' "$declared" | grep -q -x -F "$repo" || undeclared="$undeclared $repo"
    done
    if [ -n "$undeclared" ]; then
      echo "ERROR: a config.nims resolves sibling(s) that $decl_file does not declare:" >&2
      for repo in $undeclared; do echo "  - $repo" >&2; done
      echo "" >&2
      echo "setup-dev-env clones exactly what $decl_file names, so an" >&2
      echo "undeclared sibling is one CI silently builds without." >&2
      echo "Add each name to $decl_file (one per line)." >&2
      exit 1
    fi
    echo "[check-siblings] $(printf '%s\n' "$reached" | wc -l | tr -d ' ') sibling(s) reached from $cfg_count config.nims file(s), all declared"

    # PART 3 — a sibling whose files a test reads at run time, which no
    # config.nims names. Read from the test files the `test-c` and `test-js`
    # recipes run: a quoted path that starts with `../<name>`, where <name> has a
    # hyphen, as every sibling read this way does and page links in tests do not.
    # Whole-line comments do not count, nor does a path a helper builds up.
    test_files="$(
      awk '/^test-(c|js):/ {p = 1; next} /^[^[:space:]#]/ {p = 0} p' Justfile \
        | grep -o -E 'tests/[A-Za-z0-9_./-]+\.(nim|py|sh|mjs)\b' | sort -u || true
    )"
    [ -n "$test_files" ] || { echo "ERROR: no test files found in the test-c and test-js recipes" >&2; exit 1; }
    undeclared=""
    while IFS=: read -r file repo; do
      [ -n "$repo" ] || continue
      printf '%s\n' "$declared" | grep -q -x -F "$repo" || undeclared="$undeclared $repo($file)"
    done < <(
      for file in $test_files; do
        { grep -v -E '^[[:space:]]*#' "$file" || true; } \
          | { grep -o -E "[\"']\.\./[A-Za-z0-9]+(-[A-Za-z0-9]+)+[/\"']" || true; } \
          | sed -e 's#^.\.\./##' -e "s#[/\"']\$##" -e "s#^#$file:#" | sort -u
      done
    )
    if [ -n "$undeclared" ]; then
      echo "ERROR: a test reads sibling(s) that $decl_file does not declare:" >&2
      for entry in $undeclared; do echo "  - $entry" >&2; done
      echo "Add each name to $decl_file (one per line)." >&2
      exit 1
    fi
    echo "[check-siblings] no test that test-c or test-js runs names an undeclared sibling"

    echo "[check-siblings] all $(printf '%s\n' "$declared" | wc -l | tr -d ' ') declared sibling(s) present"

# Generate build/tailwind.css + build/tailwind-styles.json from the
# isonim source via the real Tailwind CSS CLI. Utility-class consumers and
# the provisioned DSL suites need the actual extracted styles; the loader's
# optional default-map fallback is only for consumers needing no utilities.
build-tailwind: node-modules
    {{rq}} node tools/tailwind-extract.mjs

# The hermetic static-site builder (`lib.<system>.buildStaticSite`,
# nix/static-site.nix) on its fixture: build it in the Nix sandbox, then
# `--rebuild`, which fails unless the second build is byte-identical. Needs
# nix (and the fixture committed: a flake sees only tracked files), so it is
# not part of `just test`.
test-static-site-nix:
    #!/usr/bin/env bash
    set -euo pipefail
    system="$(nix eval --raw --impure --expr builtins.currentSystem)"
    check=".#checks.$system.static-site-fixture"
    out="$({{rq}} nix build --no-link --print-out-paths "$check")"
    {{rq}} nix build --no-link --rebuild "$check"
    for f in index.html about/index.html posts/hello-world/index.html sitemap.xml robots.txt build.json; do
      test -s "$out/$f" || { echo "static-site-fixture: $f missing in $out" >&2; exit 1; }
    done
    grep -q "<lastmod>" "$out/sitemap.xml"
    echo "static-site-fixture: $out, rebuilt byte-identical"

# Build everything the Reprobuild graph (`repro.nim`) declares except the test
# runs: every test binary and JS test bundle, the editor bundles and the tool
# binaries the tests spawn. Reprobuild leases each action from the host's
# RunQuota budget. CI's `CI (reprobuild)` workflow runs the same command.
build: node-modules
    repro build

# Run every test through the Reprobuild graph (`repro test`): every leg of
# `test-c` and `test-js` below (each suite under the memory managers, defines,
# sanitizer and runner the recipe gives it; `repro.nim` reads the two recipes
# and refuses to evaluate when it cannot model a line), plus the editor,
# design-review and browser suites the graph adds. Reprobuild leases each
# action from the host's RunQuota budget. `just test-c test-js` still runs the
# two recipes directly, without `repro`.
test: node-modules
    repro test

# The npm packages the Tailwind extract and the browser bundles need. It is a
# provisioning step, as the dev shell is (the graph's Tailwind edge expects
# `node_modules`); it does nothing once they are installed.
node-modules:
    [ -d node_modules ] || {{rq}} yarn install --frozen-lockfile

# Run tests on C target. `repro.nim` turns every command line of this recipe
# into a graph edge, so `just test` runs each of them; keep each line one
# command of a shape `repro.nim` models (it says which line it cannot).

test-c: build-tailwind
    # C-only (compiles Yoga's C++ sources). Deliberately first: it is the one
    # recipe entry that reaches the `src/isonim/layout/yoga` submodule, so an
    # unprovisioned checkout goes red here with the guard message from
    # `yoga_bindings.nim` instead of building green over a missing dependency.
    {{rq}} nim c -r tests/test_flexbox.nim
    {{rq}} nim c -r --mm:arc tests/test_traceparent_meta.nim
    {{rq}} nim c -r --mm:orc tests/test_traceparent_meta.nim
    python3 tests/test_traceparent_mutations.py
    python3 tests/test_tailwind_loader.py
    # Siblings come from ../nim-faststreams and ../nim-stew or the build fails
    # naming them; the nimble store never stands in (tests/config.nims).
    python3 tests/test_sibling_paths_refuse_nimble_store.py
    {{rq}} nim c -r tests/test_nimcache_is_worktree_local.nim
    {{rq}} nim c -r tests/test_credential_comparison_is_constant_time.nim
    {{rq}} nim c -r tests/test_signals.nim
    {{rq}} nim c -r tests/test_effects.nim
    {{rq}} nim c -r tests/test_glitch_free.nim
    # The opt-in deferred flush, under every memory manager.
    {{rq}} nim c -r --out:build/tests/test_deferred_flush tests/test_deferred_flush.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_deferred_flush_arc tests/test_deferred_flush.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_deferred_flush_refc tests/test_deferred_flush.nim
    # The split effect (compute and apply), under every memory manager.
    {{rq}} nim c -r --out:build/tests/test_split_effects tests/test_split_effects.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_split_effects_arc tests/test_split_effects.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_split_effects_refc tests/test_split_effects.nim
    # The split effect under AddressSanitizer (flags as test-asan-compact-choice,
    # except that `-d:isonimAsanStaticRuntime` asks tests/config.nims for the
    # static runtime, which it adds everywhere but macOS; the same holds for
    # every ASan line below in this recipe):
    # a cleanup taken from a captured variable must not be freed before it
    # runs. ORC checks leaks too. ARC does not: it has no cycle collector, and
    # the graph's closures capture the computations that hold them (a cycle by
    # design), so ARC's leak report is expected and is not a memory error.
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_split_effects_asan_orc tests/test_split_effects.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_split_effects_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_split_effects_asan_arc tests/test_split_effects.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_split_effects_asan_arc
    {{rq}} nim c -r tests/test_error_routing.nim
    # A Defect must stay unrouted under every memory manager, not only ORC.
    {{rq}} nim c -r --mm:arc --out:build/tests/test_error_routing_arc tests/test_error_routing.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_error_routing_refc tests/test_error_routing.nim
    {{rq}} nim c -r tests/test_owned_roots.nim
    # A cleanup that disposes the node being cleaned, or its owner: each node
    # ends once, in the unwind order, under every memory manager, and under
    # AddressSanitizer, since such a disposal must not free what the outer
    # one still walks. ORC checks leaks too; ARC does not, for the reason
    # given at the close-pending lines below (the graph's closures capture
    # the computations that hold them, a cycle ARC cannot collect).
    {{rq}} nim c -r --out:build/tests/test_reentrant_disposal tests/test_reentrant_disposal.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_reentrant_disposal_arc tests/test_reentrant_disposal.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_reentrant_disposal_refc tests/test_reentrant_disposal.nim
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_reentrant_disposal_asan_orc tests/test_reentrant_disposal.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_reentrant_disposal_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_reentrant_disposal_asan_arc tests/test_reentrant_disposal.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_reentrant_disposal_asan_arc
    # A computation whose run is marked running is not re-run inside that run:
    # a nested flush leaves it as it is and the run re-runs it once after.
    # The same memory managers and AddressSanitizer lines as above.
    {{rq}} nim c -r --out:build/tests/test_running_computation tests/test_running_computation.nim
    {{rq}} nim c -r --out:build/tests/test_running_computation_env tests/test_running_computation_env.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_running_computation_arc tests/test_running_computation.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_running_computation_env_arc tests/test_running_computation_env.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_running_computation_refc tests/test_running_computation.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_running_computation_env_refc tests/test_running_computation_env.nim
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_running_computation_asan_orc tests/test_running_computation.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_running_computation_asan_orc
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_running_computation_env_asan_orc tests/test_running_computation_env.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_running_computation_env_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_running_computation_asan_arc tests/test_running_computation.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_running_computation_asan_arc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_running_computation_env_asan_arc tests/test_running_computation_env.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_running_computation_env_asan_arc
    # Development diagnostics: on (the default of a debug build), off, and
    # compiled out of a release build.
    {{rq}} nim c -r --out:build/tests/test_diagnostics tests/test_diagnostics.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_diagnostics_arc tests/test_diagnostics.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_diagnostics_refc tests/test_diagnostics.nim
    {{rq}} nim c -r -d:isonimDiagnostics=false --out:build/tests/test_diagnostics_off tests/test_diagnostics.nim
    {{rq}} nim c -r -d:release --out:build/tests/test_diagnostics_release tests/test_diagnostics.nim
    {{rq}} nim c -r -d:isonimDiagnosticsEcho --out:build/tests/test_diagnostics_echo tests/test_diagnostics.nim
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_diagnostics_asan_orc tests/test_diagnostics.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_diagnostics_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_diagnostics_asan_arc tests/test_diagnostics.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_diagnostics_asan_arc
    {{rq}} nim c -r --out:build/tests/test_diagnostics_census tests/test_diagnostics_census.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_diagnostics_census_arc tests/test_diagnostics_census.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_diagnostics_census_refc tests/test_diagnostics_census.nim
    {{rq}} nim c -r -d:isonimDiagnostics=false --out:build/tests/test_diagnostics_census_off tests/test_diagnostics_census.nim
    {{rq}} nim c -r -d:release --out:build/tests/test_diagnostics_census_release tests/test_diagnostics_census.nim
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_diagnostics_census_asan_orc tests/test_diagnostics_census.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_diagnostics_census_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_diagnostics_census_asan_arc tests/test_diagnostics_census.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_diagnostics_census_asan_arc
    {{rq}} nim c -r tests/test_viewmodel_dispose.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_viewmodel_dispose_refc tests/test_viewmodel_dispose.nim
    # The async value primitive (futures, streams, placeholders, readiness
    # marks, the five statements about what the View shows, edge cases, and
    # the in-flight accessor and settle hook), under every memory manager.
    {{rq}} nim c -r tests/test_async_value.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_value_arc tests/test_async_value.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_value_refc tests/test_async_value.nim
    {{rq}} nim c -r tests/test_async_stream.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_stream_arc tests/test_async_stream.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_stream_refc tests/test_async_stream.nim
    {{rq}} nim c -r tests/test_async_provisional.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_provisional_arc tests/test_async_provisional.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_provisional_refc tests/test_async_provisional.nim
    {{rq}} nim c -r tests/test_async_fundamentals.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_fundamentals_arc tests/test_async_fundamentals.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_fundamentals_refc tests/test_async_fundamentals.nim
    {{rq}} nim c -r tests/test_async_edges.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_edges_arc tests/test_async_edges.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_edges_refc tests/test_async_edges.nim
    {{rq}} nim c -r tests/test_async_outcome.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_outcome_arc tests/test_async_outcome.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_outcome_refc tests/test_async_outcome.nim
    # A stream folded into an accumulator in place, and the linear cost of
    # a long stream.
    {{rq}} nim c -r tests/test_async_fold.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_fold_arc tests/test_async_fold.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_fold_refc tests/test_async_fold.nim
    # A future that has already settled is shown on a later turn, before
    # anything has created the event loop's dispatcher as after.
    {{rq}} nim c -r --out:build/tests/test_async_settled_future_timing tests/test_async_settled_future_timing.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_async_settled_future_timing_arc tests/test_async_settled_future_timing.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_async_settled_future_timing_refc tests/test_async_settled_future_timing.nim
    # A server function's answer held for a page the server renders: a
    # complete answer is shown in the render that asks (createServerValue).
    {{rq}} nim c -r --out:build/tests/test_server_value tests/test_server_value.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_server_value_arc tests/test_server_value.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_server_value_refc tests/test_server_value.nim
    # Async values, overlays and `mapKeyed` used from a module that does not
    # import `isonim/core/signals`: their generic signal writes compile there.
    {{rq}} nim c -r --out:build/tests/test_imports_without_signals tests/test_imports_without_signals.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_imports_without_signals_arc tests/test_imports_without_signals.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_imports_without_signals_refc tests/test_imports_without_signals.nim
    # Callback services adapted to async values (late callbacks dropped,
    # Uninstall once, a stopped flight's callbacks left installed and silent
    # until the next flight's), and the editor's agent-turn callbacks
    # expressed through the adapter.
    {{rq}} nim c -r tests/test_callbacks.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_callbacks_arc tests/test_callbacks.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_callbacks_refc tests/test_callbacks.nim
    {{rq}} nim c -r tests/test_callbacks_editor_example.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_callbacks_editor_example_arc tests/test_callbacks_editor_example.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_callbacks_editor_example_refc tests/test_callbacks_editor_example.nim
    # The editor's agent chat adapter: a finished turn's late events change
    # nothing, a malformed event payload becomes a status event. Its context
    # cases read the compiled Tailwind table, hence `build-tailwind` above;
    # the sibling libraries it imports are the ones tests/config.nims already
    # gives every test here.
    {{rq}} nim c -r --out:build/tests/test_design_review_editor_agent_adapter_vm tests/test_design_review_editor_agent_adapter_vm.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_design_review_editor_agent_adapter_vm_arc tests/test_design_review_editor_agent_adapter_vm.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_design_review_editor_agent_adapter_vm_refc tests/test_design_review_editor_agent_adapter_vm.nim
    # The adapter's close requested while a session is created: the held
    # close callback runs once, on live memory, under every memory manager.
    {{rq}} nim c -r --out:build/tests/test_editor_agent_adapter_close_pending tests/test_editor_agent_adapter_close_pending.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_editor_agent_adapter_close_pending_arc tests/test_editor_agent_adapter_close_pending.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_editor_agent_adapter_close_pending_refc tests/test_editor_agent_adapter_close_pending.nim
    # The same under AddressSanitizer (flags as test-asan-compact-choice): a
    # callback taken from a captured variable must not be freed before it
    # runs. ORC checks leaks too. ARC does not: it has no cycle collector, and
    # the reactive graph's closures capture the computations that hold them
    # (a cycle by design), so ARC's leak report is expected and is not a
    # memory error. Each build has a nimcache of its own: by default both would
    # share `.nimcache/tests/<module>_d` (config.nims), and `just test` runs
    # every line of this recipe in parallel.
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_editor_agent_adapter_close_pending_asan_orc --nimcache:build/nimcache/test_editor_agent_adapter_close_pending_asan_orc tests/test_editor_agent_adapter_close_pending.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_editor_agent_adapter_close_pending_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address -d:isonimAsanStaticRuntime --out:build/tests/test_editor_agent_adapter_close_pending_asan_arc --nimcache:build/nimcache/test_editor_agent_adapter_close_pending_asan_arc tests/test_editor_agent_adapter_close_pending.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_editor_agent_adapter_close_pending_asan_arc
    # The preview's layer-tree payload: a malformed one yields no rows.
    {{rq}} nim c -r --out:build/tests/test_editor_layer_tree_payload tests/test_editor_layer_tree_payload.nim
    # Actions on lanes: queue, coalesce and refuse, a failure cancelling
    # nothing, disposal dropping waiting runs, lane busy.
    {{rq}} nim c -r tests/test_actions.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_actions_arc tests/test_actions.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_actions_refc tests/test_actions.nim
    # Optimistic overlays: a guess shown in the frame of the ask, reverted
    # in the frame that reports a failure, kept until the base confirms it
    # or its timeout; stacking, question binding, policies, streams, owner.
    {{rq}} nim c -r tests/test_action.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_action_arc tests/test_action.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_action_refc tests/test_action.nim
    # An action whose result is void is refused at the caller's line, with
    # the rule and the remedy. C only: shells out to `nim check`.
    {{rq}} nim c -r tests/test_actions_void_result.nim
    # One answer built from many service calls: each outcome a chunk in
    # settle order with its item's index, failures as chunks, one finish,
    # cancel, empty input, and the concurrency limit.
    {{rq}} nim c -r tests/test_fan_out.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_fan_out_arc tests/test_fan_out.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_fan_out_refc tests/test_fan_out.nim
    # The loading boundary: the fallback while a value read under it has no
    # answer, the content kept while it is asked again, failures to the
    # error boundary, nesting, disposal; then the conformance suite every
    # renderer runs, here over MockRenderer.
    {{rq}} nim c -r --out:build/tests/test_loading_boundary tests/test_loading_boundary.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_loading_boundary_arc tests/test_loading_boundary.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_loading_boundary_refc tests/test_loading_boundary.nim
    {{rq}} nim c -r --out:build/tests/test_loading_boundary_conformance_mock tests/conformance/test_loading_boundary_conformance_mock.nim
    # The same suite over a fake renderer that drops detached nodes at the
    # end of a frame, and the error boundary on it: content kept behind the
    # error survives frame ends and comes back, through the renderer's own
    # placement step.
    {{rq}} nim c -r --out:build/tests/test_loading_boundary_conformance_frames tests/conformance/test_loading_boundary_conformance_frames.nim
    {{rq}} nim c -r --out:build/tests/test_error_boundary_frames tests/test_error_boundary_frames.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_error_boundary_frames_arc tests/test_error_boundary_frames.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_error_boundary_frames_refc tests/test_error_boundary_frames.nim
    # The loading boundary rendered on the server (fallback or content, keys
    # that do not depend on which); its hydration half runs in test-js.
    {{rq}} nim c -r --out:build/tests/test_loading_boundary_ssr tests/test_loading_boundary_ssr.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_loading_boundary_ssr_arc tests/test_loading_boundary_ssr.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_loading_boundary_ssr_refc tests/test_loading_boundary_ssr.nim
    # Async answers handed from the server's render to hydration: the async
    # value's synchronous take of a replayed answer (built with its define),
    # the server's recorder, and a loading boundary streamed after the shell
    # (their hydration halves run in test-js).
    {{rq}} nim c -r -d:isonimHydrateAnswers --out:build/tests/test_async_answered_now tests/test_async_answered_now.nim
    {{rq}} nim c -r -d:isonimHydrateAnswers --mm:arc --out:build/tests/test_async_answered_now_arc tests/test_async_answered_now.nim
    {{rq}} nim c -r -d:isonimHydrateAnswers --mm:refc --out:build/tests/test_async_answered_now_refc tests/test_async_answered_now.nim
    {{rq}} nim c -r --out:build/tests/test_answer_recorder tests/test_answer_recorder.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_answer_recorder_arc tests/test_answer_recorder.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_answer_recorder_refc tests/test_answer_recorder.nim
    {{rq}} nim c -r --out:build/tests/test_stream_loading tests/test_stream_loading.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_stream_loading_arc tests/test_stream_loading.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_stream_loading_refc tests/test_stream_loading.nim
    # The legacy API gate consumers run in their test lists: each rule on
    # planted uses and clean code, a site scan's labels and skips, the
    # anti-vacuity report, and that no runtime module imports it. C only:
    # it reads files.
    {{rq}} nim c -r --out:build/tests/test_legacy_api_gate tests/test_legacy_api_gate.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_legacy_api_gate_arc tests/test_legacy_api_gate.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_legacy_api_gate_refc tests/test_legacy_api_gate.nim
    # The removed 1.x resource, suspense and transition API stays removed: no
    # file of the repository names it, and its modules do not exist. C only:
    # it reads the checkout's files.
    {{rq}} nim c -r --out:build/tests/test_stubs_removed tests/test_stubs_removed.nim
    # The private flush observation leaf, enabled: real graphs, nested
    # flushes and flushes that end in an error (`just test-internal-flush-observation` adds the
    # omission proof and the semantic inverses).
    {{rq}} nim c -r -d:isonimInternalFlushObservation --out:build/tests/test_internal_flush_observation tests/test_internal_flush_observation.nim
    {{rq}} nim c -r tests/test_branded_task_app.nim
    {{rq}} nim c -r tests/test_clock.nim
    {{rq}} nim c -r --out:build/test_scheduler_queue tests/test_scheduler_queue.nim
    {{rq}} nim c -r tests/test_nondet_seams.nim
    python3 tests/test_core_layering.py
    {{rq}} nim c -r tests/test_context.nim
    {{rq}} nim c -r tests/test_rxcore.nim
    {{rq}} nim c -r --out:build/test_keyed_effect_lifetime tests/test_keyed_effect_lifetime.nim
    # Keyed lists: rows kept by key with their item and index updated in
    # place, the fewest node moves, duplicate keys, a list loaded page by
    # page; and emptying a list in one renderer call.
    {{rq}} nim c -r --out:build/tests/test_map_keyed tests/test_map_keyed.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_map_keyed_arc tests/test_map_keyed.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_map_keyed_refc tests/test_map_keyed.nim
    {{rq}} nim c -r --out:build/tests/test_keyed_clear tests/test_keyed_clear.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_keyed_clear_arc tests/test_keyed_clear.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_keyed_clear_refc tests/test_keyed_clear.nim
    {{rq}} nim c -r tests/test_dsl.nim
    {{rq}} nim c -r tests/test_ssr.nim
    {{rq}} nim c -r tests/test_escape_writers.nim
    {{rq}} nim c -r tests/test_streaming.nim
    {{rq}} nim c -r tests/test_dsl_ssr.nim
    {{rq}} nim c -r tests/test_ssr_large_parts.nim
    {{rq}} nim c -r tests/test_dsl_helper_calls.nim
    {{rq}} nim c -r tests/test_round_trip.nim
    {{rq}} nim c -r tests/test_benchmark.nim
    {{rq}} nim c -r tests/test_viewmodel.nim
    {{rq}} nim c -r tests/test_demo_vm.nim
    {{rq}} nim c -r tests/test_terminal.nim
    {{rq}} nim c -r tests/test_frame_renderer.nim
    {{rq}} nim c -r tests/test_native_renderer.nim
    {{rq}} nim c -r tests/test_renderer_element_nav.nim
    # The test renderers' own rules: MockRenderer's likeness to the DOM, and
    # FrameRenderer's frame ends and placement step.
    {{rq}} nim c -r tests/test_mock_dom.nim
    {{rq}} nim c -r tests/test_mock_frames.nim
    # An event-argument handler body is portable across the renderers.
    {{rq}} nim c -r --out:build/tests/test_event_handler_portability tests/test_event_handler_portability.nim
    # NH-M1: the shared reactive-root scaffold (`renderNative`).
    {{rq}} nim c -r tests/test_render_native_reactive.nim
    {{rq}} nim c -r tests/test_nginx_module.nim
    {{rq}} nim c -r tests/test_corner_cases.nim
    {{rq}} nim c -r tests/test_accessibility.nim
    {{rq}} nim c -r tests/test_router.nim
    {{rq}} nim c -r tests/test_navigator.nim
    {{rq}} nim c -r tests/test_ssr_routing.nim
    {{rq}} nim c -r tests/test_server_functions.nim
    {{rq}} nim c -r tests/test_server_function_async.nim
    # A write or flush on a nil `ctx.bodyWriter` raises ValueError (a 500),
    # not SIGSEGV; also under ngx-isonim's release flags, where the
    # compiler's nil checks are off.
    {{rq}} nim c -r --out:build/tests/test_response_body tests/test_response_body.nim
    {{rq}} nim c -r -d:release -d:danger --out:build/tests/test_response_body_danger tests/test_response_body.nim
    # `outputStream` exists only in ngx-isonim's module configuration.
    {{rq}} nim c -r -d:useFaststreams -d:isServer -d:asyncBackend=nginx --out:build/tests/test_response_body_faststreams tests/test_response_body_faststreams.nim
    {{rq}} nim c -r -d:useFaststreams -d:isServer -d:asyncBackend=nginx -d:release -d:danger --out:build/tests/test_response_body_faststreams_danger tests/test_response_body_faststreams.nim
    # Streaming pages on a host without a body writer (in-process).
    {{rq}} nim c -r -d:isonimRpcPrefix=/api/v1/rpc tests/routing/t_manifest_streaming_buffered.nim
    # Exceptions the application maps to a status (in-process).
    {{rq}} nim c -r -d:isonimRpcPrefix=/api/v1/rpc tests/routing/t_manifest_mapped_exceptions.nim
    # A signature-bound CSRF exemption on an entry without signature
    # authentication does not compile (isonim-auth.md §2.5).
    {{rq}} nim c -r tests/routing/t_manifest_csrf_binding.nim
    {{rq}} nim c -r tests/routing/t_csrf_binding_runtime.nim
    {{rq}} nim c -r tests/test_form_actions.nim
    {{rq}} nim c -r tests/test_rpc_dispatch.nim
    {{rq}} nim c -r tests/test_server_context.nim
    {{rq}} nim c -r tests/test_server_request_response.nim
    {{rq}} nim c -r tests/test_static_dist_dev_server.nim
    {{rq}} nim c -r tests/test_file_routes.nim
    # The manifest's helpers, policy tests, dispatch and the clients' decoder.
    {{rq}} nim c -r tests/test_route_spec.nim
    {{rq}} nim c -r tests/test_route_policy.nim
    {{rq}} nim c -r tests/test_route_dispatch.nim
    {{rq}} nim c -r tests/test_json_decode.nim
    # isonim/content and isonim/theming/dtcg: the content libraries static
    # sites, blogs and HTML email share (Markdown, front matter, anchors,
    # highlighting, directives, DTCG tokens). Pure, so they run on both
    # targets; the DTCG suite reads token files, so it is C-only.
    {{rq}} nim c -r tests/test_content_markdown.nim
    {{rq}} nim c -r tests/test_content_frontmatter.nim
    {{rq}} nim c -r tests/test_content_frontmatter_plain_flow_items.nim
    {{rq}} nim c -r tests/test_content_anchors.nim
    {{rq}} nim c -r tests/test_content_highlight.nim
    {{rq}} nim c -r --out:build/tests/test_highlight_langs tests/test_highlight_langs.nim
    {{rq}} nim c -r --out:build/tests/test_content_code tests/test_content_code.nim
    {{rq}} nim c -r --out:build/tests/test_content_highlight_theme tests/test_content_highlight_theme.nim
    {{rq}} nim c -r tests/test_content_directives.nim
    {{rq}} nim c -r --out:build/tests/test_content_extensions tests/test_content_extensions.nim
    {{rq}} nim c -r --out:build/tests/test_content_prose --nimcache:build/nimcache/test_content_prose tests/test_content_prose.nim
    {{rq}} nim c -r tests/test_theming_dtcg.nim
    # isonim/static: the static-site primitives (export, sitemap, robots, SEO
    # head, script policy, CSP, assets, build.json, feeds, image headers). The
    # exporter writes files, so its suite is C-only; the script policy, head,
    # feeds and image headers are pure. Image variants and OpenGraph images
    # run real tools: see test-content-tools.
    {{rq}} nim c -r tests/test_static_export.nim
    {{rq}} nim c -r tests/test_static_script_policy.nim
    {{rq}} nim c -r --out:build/tests/test_static_metadata --nimcache:build/nimcache/test_static_metadata tests/test_static_metadata.nim
    {{rq}} nim c -r --out:build/tests/test_static_feeds --nimcache:build/nimcache/test_static_feeds tests/test_static_feeds.nim
    {{rq}} nim c -r --out:build/tests/test_static_image_meta --nimcache:build/nimcache/test_static_image_meta tests/test_static_image_meta.nim
    {{rq}} nim c -r tests/test_http_types.nim
    {{rq}} nim c -r tests/test_streaming_stress.nim
    {{rq}} nim c -r tests/test_third_party.nim
    {{rq}} nim c -r tests/poc_monaco_host.nim
    # Injected-service primitives: streamed responses, simulated network
    # conditions and readiness marks.
    {{rq}} nim c -r tests/test_service_streams.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_service_streams_refc tests/test_service_streams.nim
    {{rq}} nim c -r tests/test_network_profile.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_network_profile_arc tests/test_network_profile.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_network_profile_refc tests/test_network_profile.nim
    {{rq}} nim c -r tests/test_readiness_marks.nim
    # Perceived-performance verdicts: fixtures, and the timeline recorded
    # from async values over the network simulator.
    {{rq}} nim c -r --out:build/tests/test_perf_verdicts tests/test_perf_verdicts.nim
    {{rq}} nim c -r --mm:arc --out:build/tests/test_perf_verdicts_arc tests/test_perf_verdicts.nim
    {{rq}} nim c -r --mm:refc --out:build/tests/test_perf_verdicts_refc tests/test_perf_verdicts.nim
    {{rq}} nim c -r -d:isonimDiagnostics=false --out:build/tests/test_perf_verdicts_off tests/test_perf_verdicts.nim
    {{rq}} nim c -r -d:release --out:build/tests/test_perf_verdicts_release tests/test_perf_verdicts.nim
    # NH-M0 & NH-M5 / HX-S-0: Native HCR shim tests (inactive path & active linked path)
    {{rq}} nim c -r tests/test_native_hcr_shim.nim
    # NH-M2: the native HMR runtime, in BOTH its gating configurations.
    # The pair is the point: the flag-on suite proves the machinery works,
    # the flag-off suite proves a production binary still has none of it
    # and still mounts build-once. Each file refuses to compile in the
    # other's configuration, so neither can pass vacuously.
    {{rq}} nim c -r -d:isonimHmr tests/test_native_hmr.nim
    {{rq}} nim c -r tests/test_native_hmr_inactive.nim
    # NH-M3: the {.uiComponent.} native arm. Compiles its own fixture six
    # times (three bodies x two backends), so it is slower than the rest
    # of this recipe — and it is the gate that gives every hash assertion
    # in the two files above a meaning, so it runs in the same lane.
    # No -d:isonimHmr here: the flag belongs to the fixture builds this
    # test performs, not to the test itself.
    {{rq}} nim c -r tests/test_uicomponent_native_arm.nim
    # NH-M3: the shared reconciliation engine, over the real NativeWidget
    # tree. No -d:isonimHmr: the reconciler is independent of the HMR
    # flag by design — a renderer may use it for any tree diff — and a
    # gate that needed the flag could not say so.
    {{rq}} nim c -r tests/test_native_reconciler.nim
    # Suites that sat in no recipe (`tests/test_just_recipes_run_every_suite.nim`
    # now fails when one does): the branded task UI over MockRenderer, the
    # theme tokens, DSL templates, the faststreams SSR writer, and headless
    # editor ViewModel and layout suites.
    {{rq}} nim c -r --out:build/tests/test_branded_ui tests/test_branded_ui.nim
    {{rq}} nim c -r --out:build/tests/test_theme tests/test_theme.nim
    {{rq}} nim c -r --out:build/tests/test_dsl_templates tests/test_dsl_templates.nim
    {{rq}} nim c -r -d:useFaststreams -d:isServer --out:build/tests/test_faststreams_ssr tests/test_faststreams_ssr.nim
    {{rq}} nim c -r --out:build/tests/test_editor_allowed_platforms tests/test_editor_allowed_platforms.nim
    {{rq}} nim c -r --out:build/tests/test_editor_choice_group_no_setstyle tests/test_editor_choice_group_no_setstyle.nim
    {{rq}} nim c -r --out:build/tests/test_editor_chrome_layout tests/test_editor_chrome_layout.nim
    {{rq}} nim c -r --out:build/tests/test_editor_vector_keydown tests/test_editor_vector_keydown.nim
    {{rq}} nim c -r --out:build/tests/test_editor_in_pane_mode_row_removed tests/test_editor_in_pane_mode_row_removed.nim
    {{rq}} nim c -r --out:build/tests/test_editor_no_document_html_for_non_web tests/test_editor_no_document_html_for_non_web.nim
    {{rq}} nim c -r --out:build/tests/test_editor_page_layout_invariance tests/test_editor_page_layout_invariance.nim
    {{rq}} nim c -r --out:build/tests/test_editor_preview_frame_source_label tests/test_editor_preview_frame_source_label.nim
    {{rq}} nim c -r --out:build/tests/test_editor_story_preview_frames tests/test_editor_story_preview_frames.nim
    {{rq}} nim c -r --out:build/tests/test_editor_preview_fullscreen tests/test_editor_preview_fullscreen.nim
    {{rq}} nim c -r --out:build/tests/test_editor_preview_renderer_fell_back tests/test_editor_preview_renderer_fell_back.nim
    {{rq}} nim c -r --out:build/tests/test_editor_preview_zoom tests/test_editor_preview_zoom.nim
    {{rq}} nim c -r --out:build/tests/test_editor_promo_features tests/test_editor_promo_features.nim
    {{rq}} nim c -r --out:build/tests/test_editor_property_labels tests/test_editor_property_labels.nim
    {{rq}} nim c -r --out:build/tests/test_editor_section_collapse_vm tests/test_editor_section_collapse_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_section_export tests/test_editor_section_export.nim
    {{rq}} nim c -r --out:build/tests/test_editor_spec_comment_vm tests/test_editor_spec_comment_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_spec_pane_edit_vm tests/test_editor_spec_pane_edit_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_spec_pane_vm tests/test_editor_spec_pane_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_spec_toolbar_vm tests/test_editor_spec_toolbar_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_status_bar_flow_vector tests/test_editor_status_bar_flow_vector.nim
    {{rq}} nim c -r --out:build/tests/test_editor_surface_toggle_vm tests/test_editor_surface_toggle_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_variable_binding_e2e tests/test_editor_variable_binding_e2e.nim
    {{rq}} nim c -r --out:build/tests/test_editor_variable_binding_inspector tests/test_editor_variable_binding_inspector.nim
    {{rq}} nim c -r --out:build/tests/test_editor_variable_binding_persistence tests/test_editor_variable_binding_persistence.nim
    {{rq}} nim c -r --out:build/tests/test_editor_variable_binding_vm tests/test_editor_variable_binding_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_variable_chip tests/test_editor_variable_chip.nim
    {{rq}} nim c -r --out:build/tests/test_editor_variable_picker_vm tests/test_editor_variable_picker_vm.nim
    {{rq}} nim c -r --out:build/tests/test_editor_large_text tests/test_editor_large_text.nim
    {{rq}} nim c -r --out:build/tests/test_editor_vendor_dist_check tests/test_editor_vendor_dist_check.nim
    {{rq}} nim c -r --out:build/tests/test_editor_viewport_resize_publisher tests/test_editor_viewport_resize_publisher.nim
    {{rq}} nim c -r --out:build/tests/test_editor_workspace_settings tests/test_editor_workspace_settings.nim
    # Every tests/test_*.nim is run by some recipe, or is listed with the
    # reason it is not.
    {{rq}} nim c -r --out:build/tests/test_just_recipes_run_every_suite tests/test_just_recipes_run_every_suite.nim
    {{rq}} bash tests/test_hx_s0_isonim_link_line_names_something_that_exists.sh

# NH-M2 / NH-M3: native hot module reload, both gating configurations,
# plus the {.uiComponent.} native arm.
test-hmr:
    {{rq}} nim c -r -d:isonimHmr tests/test_native_hmr.nim
    {{rq}} nim c -r tests/test_native_hmr_inactive.nim
    {{rq}} nim c -r tests/test_uicomponent_native_arm.nim

# Run native HCR integration tests (inactive shim & active librepro_hcr_agent linking)
test-hcr:
    {{rq}} nim c -r tests/test_native_hcr_shim.nim
    {{rq}} bash tests/test_hx_s0_isonim_link_line_names_something_that_exists.sh

test-hcr-shim:
    {{rq}} bash tests/test_hx_s0_isonim_link_line_names_something_that_exists.sh

# Run tests on JS target.
#
# Keep the real extraction prerequisite: these utility-class consumers need
# the generated styles, even though plain custom-class consumers can compile
# without the optional default native map. An absent-map fallback does not
# qualify provisioned utility behavior.
#
# As for `test-c`, `repro.nim` turns every command line of this recipe into a
# graph edge that `just test` runs.
test-js: build-tailwind
    {{rq}} nim js -r tests/test_escape_writers.nim
    {{rq}} nim js -r --out:build/test_credential_comparison_is_constant_time.js tests/test_credential_comparison_is_constant_time.nim
    {{rq}} nim js -r -d:nodejs --out:build/tests/test_editor_large_text.js tests/test_editor_large_text.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_workspace_refresh.js tests/test_editor_workspace_refresh.nim
    python3 tools/run_nim_js_test.py build/test_editor_workspace_refresh.js
    # The C half of this headless suite is in test-c, with the other editor
    # ViewModel and layout suites.
    {{rq}} nim js -d:nodejs --out:build/tests/test_editor_workspace_settings.js tests/test_editor_workspace_settings.nim
    python3 tools/run_nim_js_test.py build/tests/test_editor_workspace_settings.js
    {{rq}} nim js -r --out:build/test_editor_control.js tests/test_editor_control.nim
    {{rq}} nim js -r tests/test_choice_row_activation.nim
    {{rq}} nim js -r --out:build/test_editor_vector_keydown.js tests/test_editor_vector_keydown.nim
    {{rq}} nim js -r tests/test_editor_view_builders_bind_at_definition.nim
    {{rq}} nim js -r tests/test_editor_vm_view_builders_bind_at_definition.nim
    {{rq}} nim js -r tests/test_ui_block_effects_bind_at_definition.nim
    {{rq}} nim js -r tests/test_loop_accessors.nim
    {{rq}} nim js --out:build/test_branded_task_app.js tests/test_branded_task_app.nim
    python3 tools/run_nim_js_test.py build/test_branded_task_app.js
    # The Storybook task demo: the entry point `build-storybook-components`
    # compiles, imported for JS, and its task manager mounted under Node.
    {{rq}} nim js -d:nodejs --out:build/test_storybook_components.js tests/test_storybook_components.nim
    python3 tools/run_nim_js_test.py build/test_storybook_components.js
    {{rq}} nim js -r --out:build/test_keyed_effect_lifetime.js tests/test_keyed_effect_lifetime.nim
    # Keyed lists (see test-c), and emptying one in the browser renderer.
    {{rq}} nim js -d:nodejs --out:build/test_map_keyed.js tests/test_map_keyed.nim
    python3 tools/run_nim_js_test.py build/test_map_keyed.js
    {{rq}} nim js -d:nodejs --out:build/test_keyed_clear.js tests/test_keyed_clear.nim
    python3 tools/run_nim_js_test.py build/test_keyed_clear.js
    {{rq}} nim js -d:nodejs --out:build/test_keyed_clear_web.js tests/test_keyed_clear_web.nim
    python3 tools/run_nim_js_test.py build/test_keyed_clear_web.js
    {{rq}} nim js -r tests/test_signals.nim
    {{rq}} nim js -r --out:build/test_frame_renderer.js tests/test_frame_renderer.nim
    {{rq}} nim js -r --out:build/test_mock_dom.js tests/test_mock_dom.nim
    {{rq}} nim js -r --out:build/test_mock_frames.js tests/test_mock_frames.nim
    {{rq}} nim js -r tests/test_effects.nim
    {{rq}} nim js -r tests/test_glitch_free.nim
    {{rq}} nim js -d:nodejs --out:build/test_deferred_flush.js tests/test_deferred_flush.nim
    python3 tools/run_nim_js_test.py build/test_deferred_flush.js
    {{rq}} nim js -d:nodejs --out:build/test_split_effects.js tests/test_split_effects.nim
    python3 tools/run_nim_js_test.py build/test_split_effects.js
    {{rq}} nim js -r tests/test_error_routing.nim
    {{rq}} nim js -r tests/test_owned_roots.nim
    {{rq}} nim js -r tests/test_reentrant_disposal.nim
    {{rq}} nim js -r tests/test_running_computation.nim
    {{rq}} nim js -r tests/test_running_computation_env.nim
    {{rq}} nim js -r tests/test_diagnostics.nim
    {{rq}} nim js -r -d:isonimDiagnostics=false tests/test_diagnostics.nim
    {{rq}} nim js -r -d:isonimDiagnosticsEcho tests/test_diagnostics.nim
    {{rq}} nim js -r tests/test_diagnostics_census.nim
    {{rq}} nim js -d:nodejs --out:build/test_viewmodel_dispose.js tests/test_viewmodel_dispose.nim
    python3 tools/run_nim_js_test.py build/test_viewmodel_dispose.js
    {{rq}} nim js -d:nodejs --out:build/test_async_value.js tests/test_async_value.nim
    python3 tools/run_nim_js_test.py build/test_async_value.js
    {{rq}} nim js -d:nodejs --out:build/test_async_stream.js tests/test_async_stream.nim
    python3 tools/run_nim_js_test.py build/test_async_stream.js
    {{rq}} nim js -d:nodejs --out:build/test_async_provisional.js tests/test_async_provisional.nim
    python3 tools/run_nim_js_test.py build/test_async_provisional.js
    {{rq}} nim js -d:nodejs --out:build/test_async_fundamentals.js tests/test_async_fundamentals.nim
    python3 tools/run_nim_js_test.py build/test_async_fundamentals.js
    {{rq}} nim js -d:nodejs --out:build/test_async_edges.js tests/test_async_edges.nim
    python3 tools/run_nim_js_test.py build/test_async_edges.js
    {{rq}} nim js -d:nodejs --out:build/test_async_outcome.js tests/test_async_outcome.nim
    python3 tools/run_nim_js_test.py build/test_async_outcome.js
    {{rq}} nim js -d:nodejs --out:build/test_async_fold.js tests/test_async_fold.nim
    python3 tools/run_nim_js_test.py build/test_async_fold.js
    {{rq}} nim js -d:nodejs --out:build/test_async_settled_future_timing.js tests/test_async_settled_future_timing.nim
    python3 tools/run_nim_js_test.py build/test_async_settled_future_timing.js
    {{rq}} nim js -d:nodejs --out:build/test_server_value.js tests/test_server_value.nim
    python3 tools/run_nim_js_test.py build/test_server_value.js
    {{rq}} nim js -d:nodejs --out:build/test_imports_without_signals.js tests/test_imports_without_signals.nim
    python3 tools/run_nim_js_test.py build/test_imports_without_signals.js
    {{rq}} nim js -d:nodejs --out:build/test_callbacks.js tests/test_callbacks.nim
    python3 tools/run_nim_js_test.py build/test_callbacks.js
    {{rq}} nim js -d:nodejs --out:build/test_callbacks_editor_example.js tests/test_callbacks_editor_example.nim
    python3 tools/run_nim_js_test.py build/test_callbacks_editor_example.js
    {{rq}} nim js -d:nodejs --out:build/test_design_review_editor_agent_adapter_vm.js tests/test_design_review_editor_agent_adapter_vm.nim
    python3 tools/run_nim_js_test.py build/test_design_review_editor_agent_adapter_vm.js
    {{rq}} nim js -d:nodejs --out:build/test_editor_agent_adapter_close_pending.js tests/test_editor_agent_adapter_close_pending.nim
    python3 tools/run_nim_js_test.py build/test_editor_agent_adapter_close_pending.js
    {{rq}} nim js -d:nodejs --out:build/test_editor_layer_tree_payload.js tests/test_editor_layer_tree_payload.nim
    python3 tools/run_nim_js_test.py build/test_editor_layer_tree_payload.js
    {{rq}} nim js -d:nodejs --out:build/test_actions.js tests/test_actions.nim
    python3 tools/run_nim_js_test.py build/test_actions.js
    {{rq}} nim js -d:nodejs --out:build/test_action.js tests/test_action.nim
    python3 tools/run_nim_js_test.py build/test_action.js
    {{rq}} nim js -d:nodejs --out:build/test_fan_out.js tests/test_fan_out.nim
    python3 tools/run_nim_js_test.py build/test_fan_out.js
    # The loading boundary (see test-c), and its conformance suite over
    # MockRenderer and over the web renderer.
    {{rq}} nim js -d:nodejs --out:build/test_loading_boundary.js tests/test_loading_boundary.nim
    python3 tools/run_nim_js_test.py build/test_loading_boundary.js
    {{rq}} nim js -d:nodejs --out:build/test_loading_boundary_conformance_mock.js tests/conformance/test_loading_boundary_conformance_mock.nim
    python3 tools/run_nim_js_test.py build/test_loading_boundary_conformance_mock.js
    {{rq}} nim js -d:nodejs --out:build/test_loading_boundary_conformance_web.js tests/conformance/test_loading_boundary_conformance_web.nim
    python3 tools/run_nim_js_test.py build/test_loading_boundary_conformance_web.js
    {{rq}} nim js -d:nodejs --out:build/test_loading_boundary_conformance_frames.js tests/conformance/test_loading_boundary_conformance_frames.nim
    python3 tools/run_nim_js_test.py build/test_loading_boundary_conformance_frames.js
    {{rq}} nim js -d:nodejs --out:build/test_error_boundary_frames.js tests/test_error_boundary_frames.nim
    python3 tools/run_nim_js_test.py build/test_error_boundary_frames.js
    # The loading boundary on the server and in hydration: hydrate adopts
    # the server's fallback (or content) without a miss.
    {{rq}} nim js -d:nodejs --out:build/test_loading_boundary_ssr.js tests/test_loading_boundary_ssr.nim
    python3 tools/run_nim_js_test.py build/test_loading_boundary_ssr.js
    # Async answers handed from the server's render to hydration (see
    # test-c): the synchronous take, the recorder, the handoff end to end and
    # the streamed loading boundary's hydration, over a DOM shim; and the
    # async value and boundary suites built with the handoff's define, which
    # must not change them.
    {{rq}} nim js -d:nodejs -d:isonimHydrateAnswers --out:build/test_async_answered_now.js tests/test_async_answered_now.nim
    python3 tools/run_nim_js_test.py build/test_async_answered_now.js
    {{rq}} nim js -d:nodejs --out:build/test_answer_recorder.js tests/test_answer_recorder.nim
    python3 tools/run_nim_js_test.py build/test_answer_recorder.js
    {{rq}} nim js -d:nodejs -d:isonimHydrateAnswers --out:build/test_answer_handoff.js tests/test_answer_handoff.nim
    python3 tools/run_nim_js_test.py build/test_answer_handoff.js
    {{rq}} nim js -d:nodejs -d:isonimHydrateAnswers --out:build/test_stream_loading.js tests/test_stream_loading.nim
    python3 tools/run_nim_js_test.py build/test_stream_loading.js
    {{rq}} nim js -d:nodejs -d:isonimHydrateAnswers --out:build/test_async_value_answers.js tests/test_async_value.nim
    python3 tools/run_nim_js_test.py build/test_async_value_answers.js
    {{rq}} nim js -d:nodejs -d:isonimHydrateAnswers --out:build/test_loading_boundary_ssr_answers.js tests/test_loading_boundary_ssr.nim
    python3 tools/run_nim_js_test.py build/test_loading_boundary_ssr_answers.js
    # The timing checks with futures that answer after their latency
    # (asynchronous: promise callbacks run between fake-clock steps).
    {{rq}} nim js -d:nodejs --out:build/test_async_timing_js.js tests/test_async_timing_js.nim
    python3 tools/run_nim_js_test.py build/test_async_timing_js.js
    {{rq}} nim js -r -d:isonimInternalFlushObservation --out:build/tests/test_internal_flush_observation.js tests/test_internal_flush_observation.nim
    {{rq}} nim js -r tests/test_clock.nim
    {{rq}} nim js --out:build/test_scheduler_queue.js tests/test_scheduler_queue.nim
    python3 tools/run_nim_js_test.py build/test_scheduler_queue.js
    {{rq}} nim js tests/test_nondet_seams.nim
    python3 tools/run_nim_js_test.py tests/test_nondet_seams.js
    {{rq}} nim js --out:build/nondet_partial_window_boot.js tests/fixtures/nondet_partial_window_boot.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_nondet_partial_window.mjs
    {{rq}} nim js -r tests/test_context.nim
    {{rq}} nim js -d:nodejs --out:build/test_service_streams.js tests/test_service_streams.nim
    python3 tools/run_nim_js_test.py build/test_service_streams.js
    {{rq}} nim js -d:nodejs --out:build/test_network_profile.js tests/test_network_profile.nim
    python3 tools/run_nim_js_test.py build/test_network_profile.js
    {{rq}} nim js -d:nodejs --out:build/test_perf_verdicts.js tests/test_perf_verdicts.nim
    python3 tools/run_nim_js_test.py build/test_perf_verdicts.js
    {{rq}} nim js -d:nodejs --out:build/test_readiness_marks.js tests/test_readiness_marks.nim
    python3 tools/run_nim_js_test.py build/test_readiness_marks.js
    {{rq}} nim js -r tests/test_rxcore.nim
    {{rq}} nim js -r tests/test_dsl.nim
    {{rq}} nim js -r tests/test_dsl_helper_calls.nim
    {{rq}} nim js -r tests/test_web.nim
    # The same handler bodies on WebRenderer (test-c runs the other renderers).
    {{rq}} nim js -r --out:build/tests/test_event_handler_portability.js tests/test_event_handler_portability.nim
    {{rq}} nim js -r tests/test_demo_vm.nim
    {{rq}} nim js -r tests/test_benchmark.nim
    {{rq}} nim js -r tests/test_viewmodel.nim
    {{rq}} nim js -r tests/test_terminal.nim
    {{rq}} nim js -r tests/test_hydration.nim
    {{rq}} nim js -r tests/test_ssr_hydration_e2e.nim
    {{rq}} bash tests/run_hydration_mutants.sh
    {{rq}} nim js -r tests/test_hydration_set_text.nim
    {{rq}} nim js -r tests/test_hydration_dsl_markup.nim
    {{rq}} nim js -r tests/test_ssr_large_parts.nim
    {{rq}} nim js -r tests/test_app_e2e.nim
    {{rq}} nim js -r tests/test_web_components_advanced.nim
    {{rq}} nim js -r tests/test_third_party.nim
    {{rq}} nim js -r tests/poc_monaco_host.nim
    {{rq}} nim js -r tests/test_accessibility.nim
    {{rq}} nim js -r tests/test_router.nim
    {{rq}} nim js -r tests/test_navigator.nim
    {{rq}} nim js -r tests/test_json_decode.nim
    # An application's own navigator does not compile the router in.
    {{rq}} nim js -d:release --out:build/navigator_only.js tests/fixtures/navigator_only.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" build/navigator_only.js
    # `grep -c` prints the count even when it is 0; a grep that cannot run
    # prints nothing, so the check fails instead of passing as a bare `! grep`
    # would.
    test "$(grep -cE 'currentPath|updateMatch|matchChain' build/navigator_only.js)" = 0
    {{rq}} nim js -r tests/test_server_functions.nim
    {{rq}} nim js -r tests/test_server_function_async.nim
    {{rq}} nim js -r tests/test_form_actions.nim
    # isonim/content (see test-c).
    {{rq}} nim js -r tests/test_content_markdown.nim
    {{rq}} nim js -r tests/test_content_frontmatter.nim
    {{rq}} nim js -r tests/test_content_frontmatter_plain_flow_items.nim
    {{rq}} nim js -r tests/test_content_anchors.nim
    {{rq}} nim js -r tests/test_content_highlight.nim
    {{rq}} nim js -r --out:build/tests/test_highlight_langs.js tests/test_highlight_langs.nim
    {{rq}} nim js -r --out:build/tests/test_content_code.js tests/test_content_code.nim
    {{rq}} nim js -r --out:build/tests/test_content_highlight_theme.js tests/test_content_highlight_theme.nim
    {{rq}} nim js -r tests/test_content_directives.nim
    {{rq}} nim js -r --out:build/tests/test_content_extensions.js tests/test_content_extensions.nim
    {{rq}} nim js -r --out:build/tests/test_content_prose.js --nimcache:build/nimcache/test_content_prose_js tests/test_content_prose.nim
    # isonim/static (see test-c).
    {{rq}} nim js -r tests/test_static_script_policy.nim
    {{rq}} nim js -r --out:build/tests/test_static_metadata.js --nimcache:build/nimcache/test_static_metadata_js tests/test_static_metadata.nim
    {{rq}} nim js -r --out:build/tests/test_static_feeds.js --nimcache:build/nimcache/test_static_feeds_js tests/test_static_feeds.nim
    {{rq}} nim js -r --out:build/tests/test_static_image_meta.js --nimcache:build/nimcache/test_static_image_meta_js tests/test_static_image_meta.nim
    # The Web Worker target's message codec and build guard.
    {{rq}} nim js -r tests/test_web_worker.nim
    # JS-only suites that sat in no recipe: custom elements, and the browser
    # hot module reload runtime (component, parametric component).
    {{rq}} nim js -d:nodejs --out:build/tests/test_custom_elements.js tests/test_custom_elements.nim
    python3 tools/run_nim_js_test.py build/tests/test_custom_elements.js
    # The custom-elements shim, imported by a module of its own over the
    # server-rendering shim, as a consumer's tests would.
    {{rq}} nim js -d:nodejs --out:build/tests/test_custom_elements_shim.js tests/test_custom_elements_shim.nim
    python3 tools/run_nim_js_test.py build/tests/test_custom_elements_shim.js
    {{rq}} nim js -d:nodejs --out:build/tests/test_hmr.js tests/test_hmr.nim
    python3 tools/run_nim_js_test.py build/tests/test_hmr.js
    {{rq}} nim js -d:nodejs --out:build/tests/test_hmr_component.js tests/test_hmr_component.nim
    python3 tools/run_nim_js_test.py build/tests/test_hmr_component.js
    {{rq}} nim js -d:nodejs --out:build/tests/test_hmr_component_parametric.js tests/test_hmr_component_parametric.nim
    python3 tools/run_nim_js_test.py build/tests/test_hmr_component_parametric.js
    # The same three with -d:isonimHmr: their active-path suites (the registry,
    # its memos, re-registration and pruning) compile only under the flag.
    {{rq}} nim js -d:nodejs -d:isonimHmr --out:build/tests/test_hmr_on.js tests/test_hmr.nim
    python3 tools/run_nim_js_test.py build/tests/test_hmr_on.js
    {{rq}} nim js -d:nodejs -d:isonimHmr --out:build/tests/test_hmr_component_on.js tests/test_hmr_component.nim
    python3 tools/run_nim_js_test.py build/tests/test_hmr_component_on.js
    {{rq}} nim js -d:nodejs -d:isonimHmr --out:build/tests/test_hmr_component_parametric_on.js tests/test_hmr_component_parametric.nim
    python3 tools/run_nim_js_test.py build/tests/test_hmr_component_parametric_on.js

# Run only signal tests
test-signals:
    {{rq}} nim c -r tests/test_signals.nim
    {{rq}} nim js -r tests/test_signals.nim

# Run only clock/scheduler tests
test-clock:
    python3 tests/test_scheduler_deferral.py
    {{rq}} nim c -r --out:build/test_scheduler_queue tests/test_scheduler_queue.nim
    {{rq}} nim js --out:build/test_scheduler_queue.js tests/test_scheduler_queue.nim
    python3 tools/run_nim_js_test.py build/test_scheduler_queue.js
    {{rq}} nim c -r tests/test_clock.nim
    {{rq}} nim c -r tests/test_nondet_seams.nim
    {{rq}} nim js tests/test_clock.nim
    python3 tools/run_nim_js_test.py tests/test_clock.js
    {{rq}} nim js tests/test_nondet_seams.nim
    python3 tools/run_nim_js_test.py tests/test_nondet_seams.js

# Run only context tests
test-context:
    {{rq}} nim c -r tests/test_context.nim
    {{rq}} nim js -r tests/test_context.nim

# Run only effect/memo/owner/batch tests
test-effects:
    {{rq}} nim c -r tests/test_effects.nim
    {{rq}} nim js -r tests/test_effects.nim
    {{rq}} nim c -r tests/test_error_routing.nim
    {{rq}} nim js -r tests/test_error_routing.nim
    {{rq}} nim c -r tests/test_owned_roots.nim
    {{rq}} nim js -r tests/test_owned_roots.nim
    {{rq}} nim c -r tests/test_reentrant_disposal.nim
    {{rq}} nim js -r tests/test_reentrant_disposal.nim
    {{rq}} nim c -r tests/test_running_computation.nim
    {{rq}} nim c -r tests/test_running_computation_env.nim
    {{rq}} nim js -r tests/test_running_computation.nim
    {{rq}} nim js -r tests/test_running_computation_env.nim
    {{rq}} nim c -r tests/test_diagnostics.nim
    {{rq}} nim js -r tests/test_diagnostics.nim

# Run only rxcore/renderer/mock-dom tests
test-rxcore:
    {{rq}} nim c -r tests/test_rxcore.nim
    {{rq}} nim js -r tests/test_rxcore.nim

# Covers CLDR 49 plural samples, number and date formatting, fallback
# chains, pseudo-locales, SHA-256, NFC, message keys, the MessageFormat 2
# scanner, T and Tn with their compile errors, the PO container, the
# extractor, and their
# byte-identical output across the backends (t_backend_parity builds its
# renderer for both backends itself, so it runs on C only).
# Run the i18n module's tests on the C and JS backends
test-i18n:
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_cldr_plural_samples.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_cldr_plural_samples.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_number_format.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_number_format.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_date_format.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_date_format.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_fallback_chain.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_fallback_chain.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_pseudo_locales.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_pseudo_locales.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_backend_parity.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_sha256.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_sha256.nim
    [ -f .cache/ucd-16.0.0/NormalizationTest.txt ] || tools/unicode/fetch-ucd.sh
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_nfc.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_nfc.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_literal_keys.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_literal_keys.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_mf2_scan.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_mf2_scan.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_literals.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_literals.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_literal_compile_errors.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_po.nim
    {{rq}} nim js -r -d:nodejs --outdir:build/i18n tests/i18n/t_po.nim
    {{rq}} nim c -r --outdir:build/i18n tests/i18n/t_extractor.nim

# Run only DSL/html/components tests
test-dsl: build-tailwind
    python3 tests/test_tailwind_loader.py
    {{rq}} nim c -r tests/test_dsl.nim
    {{rq}} nim js -r tests/test_dsl.nim
    {{rq}} nim c -r tests/test_dsl_ssr.nim
    {{rq}} nim c -r tests/test_ssr_large_parts.nim
    # The client hydrating what the string backend wrote, for the DSL forms
    # whose two sides differ (inline handlers, fragments). JS only (Node).
    {{rq}} nim js -r tests/test_hydration_dsl_markup.nim
    {{rq}} nim js -r tests/test_ssr_large_parts.nim
    # Static vocabulary checks. C only: shells out to `nim check`.
    {{rq}} nim c -r tests/test_dsl_vocabulary.nim
    # The user guide's "Control flow" section: it says `if`/`for`/`case` are
    # built once, and its examples compile inside a proc and update as it
    # describes. C only: shells out to `nim c -r` for the guide's examples.
    {{rq}} nim c -r tests/test_dsl_guide_control_flow.nim
    # Backend element hook (a renderer's typed `noteElement` overload), alone
    # and alongside the editor's scene-graph recording, which must both run.
    {{rq}} nim c -r tests/test_dsl_element_hook.nim
    {{rq}} nim c -r -d:isonimEditor tests/test_dsl_element_hook.nim
    # Without --variants the Tailwind extractor's JSON is byte-identical to
    # the pre-variants extractor (vendored under tests/fixtures/), on the
    # auto-scan and --content paths. Needs node_modules (build-tailwind).
    {{rq}} nim c -r tests/test_tailwind_extract_golden.nim
    # Variant-preserving Tailwind expansion, both modes against the fixture
    # map. C only: class expansion to setStyle calls is native-only.
    {{rq}} nim c -r -d:tailwindStylesPathOverride={{justfile_directory()}}/tests/dsl/tailwind/variant-styles.json tests/test_dsl_tailwind_variants.nim
    {{rq}} nim c -r -d:tailwindStylesPathOverride={{justfile_directory()}}/tests/dsl/tailwind/variant-styles.json -d:isonimTailwindVariants tests/test_dsl_tailwind_variants.nim
    # A renderer drawn through the app's stylesheet (`classesStyledByStylesheet`,
    # the WebAssembly frame renderer) gets a static class without its Tailwind
    # expansion, as under JS. C only, against a fixture map with `hidden`.
    {{rq}} nim c -r -d:tailwindStylesPathOverride={{justfile_directory()}}/tests/dsl/tailwind/stylesheet-styles.json tests/test_dsl_stylesheet_classes.nim

# Real compiler regression gate, isolated from any generated checkout map.
test-tailwind-loader:
    python3 tests/test_tailwind_loader.py

# A test build takes faststreams and stew from the sibling checkouts or fails
# naming the missing one; it never compiles against the nimble store.
test-sibling-paths:
    python3 tests/test_sibling_paths_refuse_nimble_store.py

# Pinned compiler, immutable sources and a real denied-link control in Nix.
# Explicit packaging gate; not part of the host-portable default test suite.
test-tailwind-loader-nix:
    #!/usr/bin/env bash
    set -euo pipefail
    system="$(nix eval --raw --impure --expr builtins.currentSystem)"
    {{rq}} nix build --no-link --option sandbox true ".#checks.$system.tailwind-loader"

# Run only server function tests
test-server:
    {{rq}} nim c -r tests/test_server_functions.nim
    {{rq}} nim c -r tests/test_server_function_async.nim
    {{rq}} nim js -r tests/test_server_functions.nim
    {{rq}} nim js -r tests/test_server_function_async.nim
    {{rq}} nim c -r tests/test_form_actions.nim
    {{rq}} nim js -r tests/test_form_actions.nim
    {{rq}} nim c -r tests/test_rpc_dispatch.nim
    {{rq}} nim c -r tests/test_server_context.nim
    {{rq}} nim c -r tests/test_server_request_response.nim
    {{rq}} nim c -r tests/test_static_dist_dev_server.nim

# Run SSR and round-trip tests
test-ssr:
    {{rq}} nim c -r tests/test_ssr.nim
    {{rq}} nim c -r tests/test_escape_writers.nim
    {{rq}} nim c -r --out:build/test_ssr_serializer_safety tests/test_ssr_serializer_safety.nim
    {{rq}} nim c -r tests/test_streaming.nim
    {{rq}} nim c -r --out:build/tests/test_loading_boundary_ssr tests/test_loading_boundary_ssr.nim
    {{rq}} nim c -r tests/test_dsl_ssr.nim
    {{rq}} nim c -r tests/test_ssr_large_parts.nim
    {{rq}} nim c -r tests/test_round_trip.nim

# Privileged policy qualification; full field-choice enforcement remains pending.
# Optional runner arguments retain qualification evidence in a chosen directory.
test-input-privacy-policy *args:
    python3 tools/test_input_privacy_policy.py {{args}}

# Focused escaping gate, including the actual optional native backend.
test-escape-writers:
    {{rq}} nim c -r tests/test_escape_writers.nim
    {{rq}} nim js -r tests/test_escape_writers.nim
    {{rq}} nim c -r -d:useFaststreams tests/test_escape_writers.nim

# The command-frame renderer a WebAssembly core draws through, on both
# backends: elision, its invalidation, the op manifest and event dispatch.
test-frame-renderer:
    {{rq}} nim c -r tests/test_frame_renderer.nim
    {{rq}} nim c -r -d:tailwindStylesPathOverride={{justfile_directory()}}/tests/dsl/tailwind/stylesheet-styles.json tests/test_dsl_stylesheet_classes.nim
    {{rq}} nim js -r --out:build/test_frame_renderer.js tests/test_frame_renderer.nim

# Run only web renderer tests (JS-only)
test-web:
    {{rq}} nim js -r tests/test_web.nim

# Actual native callback identity and removal, including a compiled inverse.
test-delegated-clear:
    python3 tools/test_delegated_clear.py

# --- Tailwind CSS extracts ---

# --- IsoNim Design Review CLI (REV-M1 + REV-M4) ---

# Build the isonim-review CLI. Compiles tools/isonim_review/main.nim to
# build/bin/isonim-review. Used by REV-M1's CLI integration tests and
# by the capture / review loop (REV-M5+).
#
# REV-M4 added imports of ``db_connector/db_postgres`` for ``init`` /
# ``db-health`` / ``serve`` so the binary now links against libpq at
# runtime. The ``--path:vendor/db_connector/src`` switch keeps the
# build hermetic against the vendored copy under ``vendor/``.
#
# ``--path:../isonim-cocoa/src``: on macOS isonim-render-serve's H.264
# encoder adapter imports ``isonim_cocoa/appkit/capture_videotoolbox``, so
# the build needs the isonim-cocoa sibling there. Off macOS that import is
# compiled out and the path is never searched, so the switch is harmless
# and needs no host guard.
isonim-review-build:
    mkdir -p build/bin
    {{rq}} nim c -d:release \
        --path:src \
        --path:vendor/db_connector/src \
        --path:vendor/chronicles \
        --path:vendor/serialization \
        --path:vendor/json_serialization \
        --path:../isonim-render-serve/src \
        --path:../isonim-cocoa/src \
        --path:../nim-everywhere/src \
        --path:../nim-faststreams \
        --path:../nim-stew \
        --path:../nim-acp/src \
        --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off --out:build/bin/isonim-review tools/isonim_review/main.nim
    cp build/bin/isonim-review build/bin/isonim
    @echo "Built: build/bin/isonim-review and build/bin/isonim"

# Read-only metadata and recovery across genuine native compiler transactions.
test-editor-source-metadata: isonim-review-build
    python3 tests/test_editor_source_metadata_transactions.py

# Run REV-M1's design-review unit + integration tests.
test-design-review: isonim-review-build
    {{rq}} nim c -r tests/test_design_review_brief_format.nim
    {{rq}} nim c -r tests/test_design_review_brief_index.nim
    {{rq}} nim c -r tests/test_design_review_consumer_brief_index.nim
    {{rq}} nim c -r tests/test_editor_bake_briefs_tree_clean.nim
    {{rq}} nim c -r tests/test_design_review_isonim_review_cli.nim

# REV-M4: run all CLI-layer tests (config loader, init, db-health,
# serve smoke, plus the two e2e tests that drive a real process-compose
# cluster).  PG tests use the REV-M3 ephemeral fixture; the binary
# must be built first via ``isonim-review-build``.
test-design-review-cli: isonim-review-build
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/test_design_review_cli_config.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/test_design_review_cli_init.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/test_design_review_cli_db_health.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/test_design_review_process_compose_probe.nim
    {{rq}} nim c -r tests/test_owned_cli_pg_root_sweep.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/test_design_review_cli_serve_smoke.nim
    {{rq}} nim c -r --out:build/tests/test_recorded_process tests/test_recorded_process.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/e2e_design_review_cli_init.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src tests/e2e_design_review_cli_serve_lifecycle.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:vendor/chronicles --path:vendor/serialization --path:vendor/json_serialization --path:../nim-faststreams --path:../nim-stew --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -d:nimOldCaseObjects --hints:off tests/test_design_review_cli_seed_run.nim

# REV-M5: run every REV-M5 capture-pipeline test.  Unit tests boot
# fake WebSocket servers + ephemeral reprobuild workspaces (the gate and
# the workspace pin read them through `repro`, which must be on PATH or
# named by $ISONIM_REVIEW_REPRO); the idempotency and e2e tests use the
# REV-M3 PgFixture + a real `isonim-review` subprocess.  All paths use
# the same `--path:` set the CLI build uses.
test-design-review-capture: isonim-review-build
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_clean_tree.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_workspace_pin.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_capture_store.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_bridge_client.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_png_codec.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_capture_native_dimensions.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_record_capture_idempotent.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/e2e_design_review_capture_fullsweep.nim

# REV-M5 (follow-up): exercise the per-backend launcher path against
# the real `isonim-examples-web` binary.  Runs the unit tests for
# `backend_launcher` (port allocation, spawn, shutdown idempotency,
# binary lookup) plus the end-to-end test that drives `isonim-review
# capture --backends web` against a real PgFixture + real launcher.
#
# Requires the sibling repo's web launcher binary to exist at
# `../isonim-examples/build/backends/isonim-examples-web`.  Rebuild
# via `direnv exec ~/metacraft/isonim-examples just build-backends`.
test-design-review-real-backend: isonim-review-build
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_backend_launcher.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/e2e_design_review_capture_web_real_bridge.nim

# REV-M5: convenience target — drive a capture against the running
# dev cluster + a user-spawned `isonim-render-serve` bridge.  The
# default bridge URL matches the milestone document.
isonim-review-capture brief="render.fixture" bridge="ws://127.0.0.1:8093": isonim-review-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    ./build/bin/isonim-review capture --brief "{{brief}}" --bridge "{{bridge}}"

# REV-M6: run every REV-M6 run-review test (reviewer-output parser,
# brief_at_revision, agent_dispatch with PG, and the e2e CLI tests).
# Same `--path:` set the CLI build uses; PG tests use PgFixture.
test-design-review-run-review: isonim-review-build
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_reviewer_output.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_brief_at_revision.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/test_design_review_agent_dispatch.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --path:../isonim-render-serve/src --path:../nim-everywhere/src --hints:off tests/e2e_design_review_run_review.nim

# Phase B — convenience target: drive the chat subcommand against a
# locally-running daemon.  Defaults to the canned-output fake ACP agent
# so a stray ``just isonim-review-chat`` doesn't burn Anthropic credit.
isonim-review-chat prompt='hi' daemon='http://127.0.0.1:8113': isonim-review-build fake-acp-agent-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_ACP_AGENT_CMD="${ISONIM_ACP_AGENT_CMD:-$PWD/build/bin/fake-acp-agent}"
    ./build/bin/isonim-review --log-level=debug chat --daemon='{{daemon}}' '{{prompt}}'

# Phase B — build the deterministic ACP fake server used by the chat /
# agent-routes tests.  Independent of the main binary so a Phase B
# test failure doesn't require a full ``isonim-review`` rebuild.
fake-acp-agent-build:
    mkdir -p build/bin
    {{rq}} nim c -d:release --hints:off -o:build/bin/fake-acp-agent \
        tests/helpers/fake_acp_agent.nim
    @echo "Built: build/bin/fake-acp-agent"

# Phase B — run every chat / agent-route test.  No PG required;
# ``isonim-review serve --agent-routes-only`` is used throughout.
test-design-review-local-harbor:
    mkdir -p build/bin
    {{rq}} nim c -r --out:build/bin/test-design-review-local-harbor --path:src --path:../nim-everywhere/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src --hints:off tests/test_design_review_local_harbor.nim

# Real process/socket/flood/EOF/descriptor ownership boundaries.
test-daemon-ready-handshake:
    mkdir -p build/bin
    {{rq}} nim c -r --threads:on --out:build/bin/test-daemon-ready-handshake tests/test_daemon_ready_handshake.nim

# Actual CLI and cold producer responsiveness, singleflight and teardown.
# The suite declares its fixture Harbor in a disposable Repro workspace; the
# second file runs a case of it from inside a workspace declaring another one.
test-design-review-harbor-preparation: isonim-review-build
    python3 tests/test_design_review_harbor_preparation.py
    python3 tests/test_design_review_harbor_preparation_workspace.py

# Real Repro producer/consumer build, source mutation, and failure boundaries.
test-design-review-harbor-build:
    mkdir -p build/bin
    {{rq}} nim c -r --out:build/bin/test-design-review-harbor-build --path:src --path:../nim-everywhere/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src --hints:off tests/test_design_review_harbor_build.nim


# Private-repository acceptance: explicitly requires the selected local checkout.
test-design-review-harbor-live:
    mkdir -p build/bin
    {{rq}} nim c -r --out:build/bin/test-design-review-harbor-live --path:src --path:../nim-everywhere/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src --hints:off tests/test_design_review_harbor_live.nim


# Opt-in live private Harbor/provider acceptance; the producer CLI must be built.
test-design-review-harbor-persistent provider harbor="../agent-harbor":
    mkdir -p build/bin
    nim c --out:build/bin/test-harbor-persistent-live --path:src --path:../nim-everywhere/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src ../nim-agents/tests/test_harbor_persistent_live.nim
    python3 tests/run_harbor_persistent_live.py --harbor-repo "$(realpath '{{harbor}}')" --ah "$(realpath '{{harbor}}/build/bin/ah')" --provider "{{provider}}" --driver "$(realpath build/bin/test-harbor-persistent-live)"

test-editor-server: isonim-review-build
    python3 tests/test_owned_child.py
    {{rq}} node --test tests/test_own_child_group.mjs
    python3 tests/test_editor_server.py
    python3 tests/test_editor_server_artifacts.py
    python3 tests/test_editor_server_binds_loopback_by_default.py
    python3 tests/test_editor_server_tui_bridge_token.py
    python3 tests/test_editor_server_review_token.py
    python3 tests/test_editor_native_acp_shutdown.py

# Explicit required sibling: the launcher's consumer-bridge contract against
# metacraft-web's dev bridge. A missing ../metacraft-web fails; never skipped.
test-editor-server-metacraft-web: isonim-review-build
    python3 tests/test_editor_server_metacraft_web.py

# Real editor routes and sibling producer, official deterministic agent only.
# Public workspaces skip only when the optional private checkout is absent.
# Private workspaces set ISONIM_HARBOR_SCENARIO_PROVIDER to built mock-agent.
test-editor-harbor-scenario:
    python3 tests/helpers/editor_scenario_checkout.py _editor-harbor-scenario

_editor-harbor-scenario: isonim-review-build
    python3 tests/test_editor_process_observer.py
    python3 tests/test_editor_harbor_scenario.py

test-design-review-chat: isonim-review-build fake-acp-agent-build
    {{rq}} nim c -r --path:src tests/test_design_review_class_quota.nim
    {{rq}} nim c -r tests/test_editor_scenario_protocol.nim
    {{rq}} nim c -r --path:src --path:vendor/db_connector/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src tests/test_editor_agent_route_ownership.nim
    {{rq}} nim c -r tests/test_editor_agent_harbor.nim
    {{rq}} nim js -r tests/test_editor_agent_harbor.nim
    python3 tests/test_owned_child.py
    python3 tests/test_editor_server.py
    python3 tests/test_editor_server_binds_loopback_by_default.py
    python3 tests/test_editor_server_tui_bridge_token.py
    python3 tests/test_editor_server_review_token.py
    python3 tests/test_agent_session_launcher.py
    python3 tests/test_agent_session_launcher_extra_prompts.py
    python3 tests/test_harbor_route_lifecycle.py
    python3 tests/test_editor_process_observer.py
    python3 tests/test_editor_harbor_scenario.py
    {{rq}} nim js -r --path:src tests/test_browser_agent_lifecycle.nim
    {{rq}} nim js -r --path:src tests/test_browser_agent_turn_ends_during_creation.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_daemon_agent_routes.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_daemon_cors.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_daemon_route_guard.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_agent_methods_fail_cleanly.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_agent_environment.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_daemon_token_file.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_daemon_clients.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_cli_chat.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_streaming_sse.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_chat_priming.nim

# Phase B — optional smoke that requires a real ``claude-agent-acp``
# binary on PATH and Anthropic credentials configured.  Runs in CI
# only when the dev shell + secrets are present; locally it skips
# itself when either prerequisite is missing.
test-design-review-chat-real-acp: isonim-review-build
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/e2e_design_review_chat_real_acp.nim

# Phase C — optional smoke that requires a real ``codex-acp`` binary
# on PATH (now exposed by the dev shell) and OpenAI / ChatGPT auth
# configured.  Skips cleanly when either prerequisite is missing.
test-design-review-chat-real-codex-acp: isonim-review-build
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/e2e_design_review_chat_real_codex_acp.nim

# Phase C — unit tests for the ``[agent].backend`` selector, and for the
# ``[agent]`` extra prompt files and directory. No
# binaries needed (the CLI-driven test skips when the binary isn't
# built yet, but ``just isonim-review-build`` resolves that too).
test-design-review-config-agent-backend: isonim-review-build
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_config_agent_backend.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_assistant_extra_prompts.nim

# REV-M6: convenience target — invoke `isonim-review run-review` against
# the running dev cluster.  Defaults to the canned backend so a typo in
# `claude-code` doesn't kick off a real model call.
isonim-review-run-review run="" cannedPath="canned.md" agentBackend="canned" agentVersion="v1": isonim-review-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    if [ -z "{{run}}" ]; then
      echo "usage: just isonim-review-run-review run=<run_id> [cannedPath=...] [agentBackend=canned|claude-code] [agentVersion=...]"
      exit 2
    fi
    ./build/bin/isonim-review run-review --run "{{run}}" \
      --agent-backend "{{agentBackend}}" \
      --canned-path "{{cannedPath}}" \
      --agent-version "{{agentVersion}}"

# REV-M4: invoke the CLI's ``init`` against the running dev cluster.
# Idempotent — re-running this against an already-migrated DB prints
# ``skip ...`` lines and exits 0.  ``ISONIM_REVIEW_PGPORT`` defaults
# to 5533 (the dev cluster's port); override via environment.
isonim-review-init: isonim-review-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    ./build/bin/isonim-review init --migrations "$PWD/db/migrations"

# REV-M4: run the layered health probes against the running dev
# cluster.  Exits 0 if every DB probe is green, non-zero otherwise.
# The ``--json`` flag emits machine-readable output.
isonim-review-health *FLAGS: isonim-review-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    ./build/bin/isonim-review db-health --migrations "$PWD/db/migrations" {{FLAGS}}

# REV-M4: start the long-running HTTP daemon.  Listens on
# 127.0.0.1:8113 by default; override via ISONIM_REVIEW_PORT.
# ``GET /health`` returns the same JSON as ``isonim-review-health
# --json``; REV-M7/M8 will populate ``/api/design-review/*``.
isonim-review-serve: isonim-review-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    export ISONIM_REVIEW_PORT="${ISONIM_REVIEW_PORT:-8113}"
    exec ./build/bin/isonim-review serve --migrations "$PWD/db/migrations"

# --- REV-M3 userspace PostgreSQL dev cluster ---
#
# Defaults come from the dev shell:
#   ISONIM_REVIEW_PGDATA="$PWD/.dev/postgres"
#   ISONIM_REVIEW_PGPORT=5533
# Override in your private ``.env`` or per-command.

# Boot the design-review Postgres cluster (process-compose, detached).
# Defaults are exported by the Nix dev shell; this target re-exports
# them so ``just dev-pg-start`` also works under ``nix-shell -p`` or in
# a non-direnv environment.
#
# process-compose listens only on a unix socket in a private (0700)
# directory of this checkout, ``$ISONIM_REVIEW_PC_SOCKET`` (default
# ``.dev/process-compose/pc.sock``), and ``dev-pg-stop``/``-reset`` and
# ``isonim-review db-health`` address it there. Without a socket it would
# listen on TCP localhost:8080, where a plain ``process-compose down``
# stops whichever instance answers, whoever started it.
dev-pg-start:
    #!/usr/bin/env bash
    set -euo pipefail
    export ISONIM_REVIEW_PGDATA="${ISONIM_REVIEW_PGDATA:-$PWD/.dev/postgres}"
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    export ISONIM_REVIEW_MIGRATIONS_DIR="${ISONIM_REVIEW_MIGRATIONS_DIR:-$PWD/db/migrations}"
    socket="${ISONIM_REVIEW_PC_SOCKET:-$PWD/.dev/process-compose/pc.sock}"
    # 103 bytes and its NUL fill macOS's sun_path (Linux allows 107); the
    # health probe in tools/isonim_review/cmd_db_health.nim uses the same limit.
    if [ "${#socket}" -gt 103 ]; then
      echo "dev-pg-start: socket path longer than a unix socket allows; set ISONIM_REVIEW_PC_SOCKET to a shorter path: $socket" >&2
      exit 1
    fi
    mkdir -p -- "$(dirname -- "$socket")"
    chmod 700 -- "$(dirname -- "$socket")"
    # ``-D`` is process-compose's --detached (NOT --hide-disabled, which
    # is the same letter in lowercase).
    process-compose up -D -f process-compose.yaml --tui=false \
      -u "$socket" -L "$(dirname -- "$socket")/process-compose.log"

# Graceful shutdown of this checkout's cluster, through its own socket.
# Leaves $ISONIM_REVIEW_PGDATA intact for next run.
dev-pg-stop:
    #!/usr/bin/env bash
    set -euo pipefail
    socket="${ISONIM_REVIEW_PC_SOCKET:-$PWD/.dev/process-compose/pc.sock}"
    if [ ! -S "$socket" ]; then
      echo "dev-pg-stop: no process-compose socket at $socket; nothing to stop"
      exit 0
    fi
    # A socket nobody listens on is left by a process-compose that died: it
    # names no running instance, so remove it rather than fail. Only a
    # refused connection (exit 3) says that; a live instance that is slow to
    # answer is asked to stop as usual.
    listening=0
    python3 -c '
    import socket, sys
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(2)
    try:
        s.connect(sys.argv[1])
    except (ConnectionRefusedError, FileNotFoundError):
        sys.exit(3)
    except OSError:
        pass
    ' "$socket" 2>/dev/null || listening=$?
    if [ "$listening" -eq 3 ]; then
      echo "dev-pg-stop: no process-compose listens on $socket; removing the stale socket"
      rm -f -- "$socket"
      exit 0
    fi
    process-compose down -u "$socket" -L "$(dirname -- "$socket")/client.log"

# Full wipe: stop + rm -rf the project-local data dir.  Use when the
# migration history is dirty or the cluster won't start. It refuses while
# any server still runs on the data dir (one started some other way, or
# one the stop did not end), as Postgres's own pg_ctl reports it.
dev-pg-reset: dev-pg-stop
    #!/usr/bin/env bash
    set -euo pipefail
    export ISONIM_REVIEW_PGDATA="${ISONIM_REVIEW_PGDATA:-$PWD/.dev/postgres}"
    if [ -d "$ISONIM_REVIEW_PGDATA" ]; then
      if ! command -v pg_ctl >/dev/null 2>&1; then
        echo "dev-pg-reset: pg_ctl is needed to confirm no server runs on $ISONIM_REVIEW_PGDATA" >&2
        exit 1
      fi
      # pg_ctl status: 0 running, 3 not running, 4 no usable data directory
      # (a half-initialised one, say). A running server always holds
      # postmaster.pid, so status 4 without it is safe to wipe.
      status=0
      pg_ctl status -D "$ISONIM_REVIEW_PGDATA" >/dev/null 2>&1 || status=$?
      if [ "$status" -eq 4 ] && [ ! -e "$ISONIM_REVIEW_PGDATA/postmaster.pid" ]; then
        status=3
      fi
      if [ "$status" -ne 3 ]; then
        echo "dev-pg-reset: a server may still run on $ISONIM_REVIEW_PGDATA (pg_ctl status $status); not wiping it" >&2
        exit 1
      fi
    fi
    rm -rf -- "$ISONIM_REVIEW_PGDATA"

# Interactive ``psql`` against the running dev cluster.
dev-pg-psql:
    #!/usr/bin/env bash
    psql -h 127.0.0.1 -p "${ISONIM_REVIEW_PGPORT:-5533}" isonim_design_review

# Run every REV-M3 PG integration test.  Each test owns its own
# ephemeral cluster via ``tests/helpers/design_review_pg_fixture.nim``
# so this target can run in CI without any prior ``dev-pg-start``.
test-design-review-pg:
    {{rq}} nim c -r tests/test_design_review_pg_schema.nim
    {{rq}} nim c -r tests/test_design_review_pg_routines.nim
    {{rq}} nim c -r tests/test_design_review_pg_roles.nim
    {{rq}} nim c -r tests/smoke_design_review_pg_dump_restore.nim
    {{rq}} nim c -r tests/e2e_design_review_pg_process_compose.nim

# --- IsoNim Editor ---

# The brief index the editor bundles compile in (`-d:isonimBriefIndexJson`).
# A build artifact, so baking never modifies a tracked file. Override the path
# with $ISONIM_BRIEF_INDEX_OUT; a relative path is taken from the invocation
# directory.
brief_index_json := absolute_path(env_var_or_default("ISONIM_BRIEF_INDEX_OUT", justfile_directory() / "build" / "brief-index.json"))

# REV-M2: bake the brief index the editor bundle carries, before compiling it.
# The default brief path is the sibling `isonim-examples/briefs/` if it exists;
# otherwise the bake produces an empty index. Override via $ISONIM_BRIEFS. The
# index is written to `brief_index_json` (above), not to the checked-in
# `brief_index_static.nim`: that module is only the fallback for builds that do
# not bake (unit tests, fixture bundles), refreshed on purpose with
# `editor-bake-briefs-snapshot`.
#
# The same run also renders the module the snapshot recipe would write, next to
# the JSON, and warns when it differs from the checked-in one while the default
# briefs are baked: the fallback is then stale, and only a refresh brings the
# builds that use it back in line. A warning, not a failure, because the briefs
# live in another repository and change on their own schedule.
editor-bake-briefs:
    @echo "==> Baking brief index → {{brief_index_json}}"
    mkdir -p "$(dirname "{{brief_index_json}}")"
    {{rq}} nim r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        src/isonim/editor/design_review/brief_index_build.nim \
        --briefs:"${ISONIM_BRIEFS:-../isonim-examples/briefs}" \
        --json-out:"{{brief_index_json}}" \
        --out:"{{brief_index_json}}.snapshot.nim"
    @if [ -z "${ISONIM_BRIEFS:-}" ] && ! cmp -s "{{brief_index_json}}.snapshot.nim" src/isonim/editor/design_review/brief_index_static.nim; then \
        echo "warning: src/isonim/editor/design_review/brief_index_static.nim is stale against ../isonim-examples/briefs; run 'just editor-bake-briefs-snapshot' and commit it" >&2; \
    fi

# Refresh the checked-in fallback index from the same briefs. This is the one
# recipe that rewrites `brief_index_static.nim`; run it when the fallback is
# meant to change, and commit the result.
editor-bake-briefs-snapshot:
    {{rq}} nim r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        src/isonim/editor/design_review/brief_index_build.nim \
        --briefs:"${ISONIM_BRIEFS:-../isonim-examples/briefs}" \
        --out:src/isonim/editor/design_review/brief_index_static.nim

# Build the editor (Nim → JS).
# REV-M2: pre-runs `editor-bake-briefs` and compiles the index it wrote into
# the JS bundle, so the bundle carries a fresh build-time snapshot of the
# project's brief index.
editor-build: node-deps editor-bake-briefs
    mkdir -p build/editor
    {{rq}} nim js -d:isonimBriefIndexJson="{{brief_index_json}}" --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor/editor.js src/isonim/editor/main.nim
    cp src/isonim/editor/index.html build/editor/index.html
    mkdir -p build/editor/fonts && cp src/isonim/editor/fonts/*.woff2 build/editor/fonts/
    cp node_modules/fabric/dist/index.min.js build/editor/fabric.min.js
    cp node_modules/paper/dist/paper-core.min.js build/editor/paper-core.min.js
    cp node_modules/svgo/dist/svgo.browser.js build/editor/svgo.browser.js
    # PSZ-M3: the TUI backend's terminal (xterm.js) and the spec pane's TipTap
    # are the editor-vendor bundles, which index.html loads from vendor/. They
    # come from the nix flake (.#editor-vendor). With nix on PATH the step is
    # required: a failed nix build fails editor-build. Without nix it is skipped
    # with a message, the editor still builds, and its TUI backend cannot attach
    # (xterm is missing). ISONIM_EDITOR_VENDOR=required makes a missing nix an
    # error too, for a build that serves the TUI backend.
    if command -v nix >/dev/null 2>&1; then \
     vendor_out=$({{rq}} nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths .#editor-vendor) || { echo "editor-build: nix build .#editor-vendor failed" >&2; exit 1; }; \
     mkdir -p build/editor/vendor && \
     chmod -f u+w build/editor/vendor/* 2>/dev/null; \
     cp -L "$vendor_out/tiptap.umd.js" build/editor/vendor/tiptap.umd.js && \
     cp -L "$vendor_out/xterm.umd.js"  build/editor/vendor/xterm.umd.js && \
     cp -L "$vendor_out/xterm.css"     build/editor/vendor/xterm.css; \
    elif [ "${ISONIM_EDITOR_VENDOR:-}" = required ]; then \
     echo "editor-build: nix is not on PATH, and ISONIM_EDITOR_VENDOR=required needs it for .#editor-vendor" >&2; exit 1; \
    else \
     echo "editor-build: nix is not on PATH; skipped build/editor/vendor (xterm.js, TipTap). The TUI backend's terminal cannot attach in this build. Set ISONIM_EDITOR_VENDOR=required to make this an error." >&2; \
    fi
    @echo "Built: build/editor/ — open build/editor/index.html"

# The packaged editor example mounted without its in-page chat adapter, so its
# chat uses the default daemon transport (the example's own adapter is
# authoritative and never calls the agent API). Same assets as build/editor;
# only editor.js differs. Served by the daemon cases of
# tests/e2e_design_review_editor_chat.mjs. It carries the brief index
# `editor-build` baked, like build/editor.
editor-daemon-chat-build: editor-build
    mkdir -p build/editor-daemon-chat
    cp -Rf build/editor/. build/editor-daemon-chat/
    {{rq}} nim js -d:isonimBriefIndexJson="{{brief_index_json}}" --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-daemon-chat/editor.js tests/helpers/editor_daemon_chat_browser.nim

# REV-M2: Run the brief-tab VM and source-scan tests.
test-design-review-brief-tab:
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_brief_tab_vm.nim
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_brief_tab_no_setstyle.nim

# Phase C — Editor AI sidebar wired to the daemon's /api/agent/*.
# Runs the VM-level adapter tests, the JS-side compile smoke, and the
# real-browser e2e harness that drives the daemon + editor bundle
# through Playwright: the packaged example must answer in the page with no
# agent API request, and the daemon cases run on the same example mounted
# without its adapter (`editor-daemon-chat-build`). The adapter tests also run
# in `test-c` (ORC, ARC, refc) and `test-js` (Node); their context cases need
# the Tailwind table.
test-design-review-editor-chat: _require-dev-chromium node-deps build-tailwind isonim-review-build fake-acp-agent-build editor-daemon-chat-build
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src --path:../nim-everywhere/src \
        --path:../isonim-render-serve/src \
        -d:nimOldCaseObjects --hints:off \
        tests/test_design_review_editor_agent_adapter_vm.nim
    {{rq}} nim js --compileOnly --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src --path:../nim-everywhere/src \
        --path:../isonim-render-serve/src \
        -d:nimOldCaseObjects --hints:off \
        tests/test_design_review_browser_agent_client_compiles.nim
    NODE_PATH=tests/browser/node_modules \
        node --test tests/e2e_design_review_editor_chat.mjs

# REV-M7: Run every REV-M7 gallery + API test.
#
# The four API tests boot the real ``isonim-review serve`` daemon
# against an ephemeral ``PgFixture`` and exercise the four new
# ``/api/design-review/*`` routes through ``std/httpclient`` — no
# in-process shims.  The ViewModel + source-scan tests run pure-Nim
# under the MockRenderer.  The Playwright e2e spins up the daemon and
# drives Chromium against a minimal mount page.
test-design-review-gallery: _require-dev-chromium node-deps isonim-review-build
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_gallery_vm.nim
    {{rq}} nim c -r --path:src --path:. --hints:off \
        tests/test_design_review_gallery_no_setstyle.nim
    # ``gmFullScreen`` is reachable from the toolbar chip AND from a
    # shift-click.  These tests keep it from regressing back into a
    # state that renders nothing, and keep ESC bound.
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_gallery_full_screen.nim
    # The overlay paints only the editor theme's colour tokens, so it
    # follows the Light and Dark themes.
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_gallery_theme_tokens.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_list_history.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_fetch_run.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_get_capture_png.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_brief_has_history.nim
    {{rq}} node --test tests/e2e_design_review_gallery_overlay.mjs
    {{rq}} node --test tests/test_review_token_reaches_only_the_daemon.mjs

# REV-M8: Layout-persistence API + CLI + drag/multi-select VM tests.
test-design-review-layouts: _require-dev-chromium node-deps isonim-review-build
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_gallery_drag_rearrange_vm.nim
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_gallery_side_by_side_vm.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_save_layout.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_promote_layout.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_api_list_layouts.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../nim-everywhere/src --path:../isonim-render-serve/src \
        --hints:off \
        tests/test_design_review_gallery_fetch_on_open.nim
    # Pins the production Save-layout chip to the production HTTP
    # client: mounts ``mountGalleryHostForEditor`` under the
    # MockRenderer and asserts on the bytes that reach a stub daemon
    # socket.  Red if ``onSave`` is ever dropped from the mount site
    # again (the nil-``onSave`` fallback clears the dirty flag without
    # persisting, which is how the chip shipped as a placebo).
    {{rq}} nim c -r --path:. --path:src --path:../nim-everywhere/src \
        --path:../isonim-render-serve/src --hints:off \
        tests/test_design_review_gallery_save_layout_wired.nim
    {{rq}} node --test tests/e2e_design_review_gallery_save_layout.mjs
    {{rq}} node --test tests/e2e_design_review_gallery_promote_layout.mjs
    {{rq}} node --test tests/e2e_design_review_gallery_conflict.mjs
    {{rq}} node --test tests/e2e_design_review_gallery_side_by_side.mjs

# REV-M8: Production-mount (real editor bundle + daemon discovery) tests.
test-design-review-gallery-production: _require-dev-chromium node-deps isonim-review-build editor-build
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --hints:off \
        tests/test_design_review_daemon_discovery.nim
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src \
        --path:../isonim-render-serve/src --hints:off \
        tests/test_design_review_brief_has_history_signal.nim
    # Daemon answers that arrive for a brief the user has moved on from
    # change nothing (history button, tiles, saved layout), and a saved
    # layout does not replace an arrangement not saved yet.
    {{rq}} nim js -d:nodejs --path:src --path:. --path:../nim-everywhere/src --hints:off \
        --out:build/test_design_review_late_answers.js \
        tests/test_design_review_late_answers.nim
    python3 tools/run_nim_js_test.py build/test_design_review_late_answers.js
    {{rq}} node --test tests/e2e_design_review_history_button_in_real_editor.mjs

# Build and serve the editor on loopback. `bind` may name another loopback
# address; any other is refused. From another machine:
# `ssh -L 8090:127.0.0.1:8090 <host>`.
editor-serve bind="127.0.0.1": editor-build
    @echo "Serving editor on http://{{bind}}:8090"
    python3 tools/editor_server.py --directory build/editor --project-root examples/wanderlust --port 8090 --bind "{{bind}}"

# Screenshot all views at all sizes → build/editor/screenshots/
editor-screenshot: node-deps
    {{rq}} node tools/editor-screenshot.mjs

# Screenshot a specific view (shell, sidebar-only, inspector-only, preview-only)
editor-screenshot-view view: node-deps
    {{rq}} node tools/editor-screenshot.mjs --view {{view}}

# Screenshot at a specific size (wide, laptop, medium, tablet, narrow, mobile)
editor-screenshot-size size: node-deps
    {{rq}} node tools/editor-screenshot.mjs --size {{size}}

# Screenshot a specific view at a specific size
editor-shot view size: node-deps
    {{rq}} node tools/editor-screenshot.mjs --view {{view}} --size {{size}}

# Quick screenshot — shell at wide, skip rebuild
editor-quick: node-deps
    {{rq}} node tools/editor-screenshot.mjs --view shell --size wide --no-build

# List available views and sizes
editor-screenshot-list:
    {{rq}} node tools/editor-screenshot.mjs --list

# Coherent synchronous story navigation and ownership, on both targets.
test-editor-story-navigation: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_story_navigation tests/test_editor_story_navigation.nim
    {{rq}} nim js --out:build/test_editor_story_navigation.js tests/test_editor_story_navigation.nim
    python3 tools/run_nim_js_test.py build/test_editor_story_navigation.js

# Real component preview document generations preserve selection restoration.
test-editor-preview-generation: node-deps build-tailwind
    mkdir -p build/editor-generation
    {{rq}} nim js --out:build/editor-generation/fixture.js tests/test_editor_component_generation_fixture.nim
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} node tests/test_editor_component_generation.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" python3 tools/test_editor_preview_generation_mutants.py

# Run editor ViewModel tests
test-editor: node-deps test-css-values test-design-review-local-harbor test-design-review-harbor-build test-editor-control test-editor-source test-editor-chat-activity test-editor-story-navigation test-editor-preview-generation test-editor-choice-group
    {{rq}} nim c -r tests/test_editor_workspace.nim
    {{rq}} nim c -r tests/test_wanderlust_example.nim
    {{rq}} nim js -d:nodejs --out:build/test_wanderlust_example.js tests/test_wanderlust_example.nim
    python3 tools/run_nim_js_test.py build/test_wanderlust_example.js
    {{rq}} nim c -r tests/test_wanderlust_no_legacy_apis.nim
    {{rq}} nim c -r tests/test_editor_public_api.nim
    {{rq}} nim js --path:src -o:build/test_editor_public_browser_imports.js tests/test_editor_public_browser_imports.nim
    {{rq}} nim c -r tests/test_editor_release_gate.nim
    {{rq}} node --test tests/test_editor_visual_review_brief.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} node --test tests/test_scene_graph_walk_cost.mjs
    {{rq}} nim c -r tests/test_editor_viewmodels.nim
    {{rq}} nim c -r tests/test_editor_vector_readout.nim
    {{rq}} nim c -r --path:../nim-acp/src tests/test_editor_agent_context.nim
    {{rq}} nim c -r tests/test_editor_agent_harbor.nim
    {{rq}} nim c -r tests/test_editor_user_project.nim
    {{rq}} nim c -r tests/test_editor_shell_views.nim
    {{rq}} nim c -r tests/test_editor_status_bar_page_story.nim
    {{rq}} nim c -r tests/test_editor_shell_controls.nim
    {{rq}} nim c -r tests/test_editor_loop_handlers.nim
    {{rq}} nim c -r tests/test_loop_accessors.nim
    {{rq}} nim c -r tests/test_choice_row_activation.nim
    {{rq}} nim c -r tests/test_editor_view_builders_bind_at_definition.nim
    {{rq}} nim c -r tests/test_editor_vm_view_builders_bind_at_definition.nim
    {{rq}} nim c -r tests/test_ui_block_effects_bind_at_definition.nim
    {{rq}} nim c -r tests/test_editor_task_views.nim
    {{rq}} nim c -r tests/test_editor_interactivity.nim
    {{rq}} nim c -r tests/test_editor_responsive.nim
    {{rq}} nim c -r tests/test_editor_streaming_preview.nim
    {{rq}} nim c -r tests/test_streaming_preview_element_tree_delta.nim
    {{rq}} nim c -r tests/test_scene_graph_hooks.nim
    {{rq}} nim c -r tests/test_editor_css_patch.nim
    {{rq}} nim c -r tests/test_editor_css_shadow.nim
    # Twice on purpose: the edit regime's claim is that a production build does
    # not emit it, which only the un-flagged run can check.
    {{rq}} nim c -r tests/test_editor_edit_regime.nim
    {{rq}} nim c -r -d:isonimEditor tests/test_editor_edit_regime.nim
    {{rq}} nim c -r tests/test_style_provenance.nim

# Run packaged editor browser tests.
test-browser-editor-example: node-deps editor-build
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_example_reset_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_undo_batch_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/e2e_editor_css_values_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/e2e_css_values_budget.mjs
    cd tests/browser && {{rq}} npm install && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=editor-example

# Run the M43 visual screenshot, pixel, layout, and review brief gates.
test-editor-visual-gates: editor-build
    {{rq}} node --test tests/test_editor_visual_review_brief.mjs
    cd tests/browser && {{rq}} npm install && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=editor-example --grep "e2e_editor_visual_baselines_cover_all_primary_modes|e2e_editor_ui_quality_no_overlap_or_unexpected_scrollbars|e2e_long_tail_css_property_visual_evidence"

# Run live consumer browser contract tests against metacraft-web.
test-browser-editor-consumer:
    cd ../metacraft-web && just build-back-office-editor
    cd tests/browser && {{rq}} npm install && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=metacraft-web-editor

# Run all editor browser tests.
test-browser-editor: test-browser-editor-example test-browser-editor-consumer

# --- Benchmarks ---

# REV-M9: Build the design-review benchmark binary.  Compiles
# ``bench/design_review_bench.nim`` to ``build/bin/design_review_bench``.
# Used by ``just bench-design-review`` and by the four bench threshold
# tests under ``tests/test_design_review_bench_*``.
bench-design-review-build:
    mkdir -p build/bin
    {{rq}} nim c -d:release --path:vendor/db_connector/src --hints:off \
        --out:build/bin/design_review_bench bench/design_review_bench.nim
    @echo "Built: build/bin/design_review_bench"

# REV-M9: Run the four design-review hot-path benchmarks against the
# running process-compose Postgres cluster.  Asserts ``pg_isready``
# first so we fail fast with a clear message if the cluster is down,
# seeds the three idempotent fixtures, runs each routine 1000 times,
# compares against ``bench/thresholds.toml``, and exits non-zero on any
# threshold violation.  Outputs JSON to ``bench-results/<isodate>.json``
# and ``bench-results/benchmark_results.json`` (github-action-benchmark
# format) regardless of pass/fail.
bench-design-review: bench-design-review-build
    #!/usr/bin/env bash
    set -e
    export ISONIM_REVIEW_PGPORT="${ISONIM_REVIEW_PGPORT:-5533}"
    export ISONIM_REVIEW_PGHOST="${ISONIM_REVIEW_PGHOST:-127.0.0.1}"
    if ! pg_isready -h "$ISONIM_REVIEW_PGHOST" -p "$ISONIM_REVIEW_PGPORT" -q; then
      echo "bench-design-review: process-compose Postgres not running on" \
        "$ISONIM_REVIEW_PGHOST:$ISONIM_REVIEW_PGPORT" >&2
      echo "  Start it with 'just dev-pg-start' and retry." >&2
      exit 2
    fi
    exec ./build/bin/design_review_bench --iterations:1000

# REV-M10: Run every REV-M10 acceptance test.  Four parser/scan tests
# (run anywhere; no DB required) plus three e2e tests that spawn the
# real ``isonim-review`` CLI subprocess against an ephemeral
# PgFixture and a fake WebSocket bridge.  The CLI binary must be
# built first via ``isonim-review-build``.
test-design-review-acceptance: isonim-review-build
    {{rq}} nim c -r --path:. --path:src --hints:off \
        tests/test_migrated_task_app_brief_parses.nim
    {{rq}} nim c -r --path:. --path:src --hints:off \
        tests/test_migrated_settings_app_brief_parses.nim
    {{rq}} nim c -r --path:. --path:src --hints:off \
        tests/test_migrated_chrome_briefs_parse.nim
    {{rq}} nim c -r --path:. --path:src --hints:off \
        tests/test_no_dangling_references_to_old_brief_path.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../isonim-render-serve/src --path:../nim-everywhere/src \
        --hints:off tests/e2e_full_pipeline_run_through_task_app_brief.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../isonim-render-serve/src --path:../nim-everywhere/src \
        --hints:off tests/e2e_full_pipeline_round_trip_two_runs_visible_in_gallery.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --path:../isonim-render-serve/src --path:../nim-everywhere/src \
        --hints:off tests/e2e_pipeline_refuses_dirty_workspace.nim

# CMP-M2: Run the campaign storage + route + CLI + e2e tests.  The
# route + CLI + e2e tests spawn a real ``isonim-review serve`` daemon
# against an ephemeral PgFixture and a fake-ACP backend.  The campaign-pin
# tests (migration 012) read hermetic reprobuild workspaces through
# ``repro`` and an ephemeral PgFixture; they need no daemon.
test-design-review-campaigns: isonim-review-build fake-acp-agent-build
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --hints:off tests/test_design_review_campaign_pins.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src \
        --hints:off tests/test_design_review_campaign_pins_pg.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_campaign_routes.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/test_design_review_cli_campaign.nim
    {{rq}} nim c -r --path:. --path:src \
        --path:vendor/db_connector/src --path:vendor/chronicles \
        --path:vendor/serialization --path:vendor/json_serialization \
        --path:../nim-faststreams --path:../nim-stew \
        --path:../nim-acp/src --path:../nim-agent-harbor/src \
        --path:../nim-agents/src \
        -d:nimOldCaseObjects \
        -d:chronicles_sinks=textlines[stderr] \
        -d:chronicles_runtime_filtering=on \
        -d:chronicles_log_level=TRACE \
        --hints:off tests/e2e_campaign_start_and_tick.nim

# REV-M9: Run every bench-threshold test.  These tests run the benchmark
# with abbreviated fixtures (--iterations:200) and assert that the
# documented thresholds are satisfied.  They use the same PG cluster as
# ``bench-design-review``; ``just dev-pg-start`` must already be up.
test-design-review-bench: bench-design-review-build
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --hints:off \
        tests/test_design_review_bench_child_env.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --hints:off \
        tests/test_design_review_bench_thresholds_respected.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --hints:off \
        tests/e2e_design_review_bench_runner.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --hints:off \
        tests/e2e_design_review_bench_regression.nim
    {{rq}} nim c -r --path:. --path:src --path:vendor/db_connector/src --hints:off \
        tests/e2e_design_review_bench_published.nim

# Build js-framework-benchmark entry. The benchmark imports
# `nim_everywhere/js_collections` transitively; resolve via an
# explicit --path so the build doesn't depend on `nimble develop`
# state. We invoke nim directly here rather than via the
# benchmarks/.../build.sh wrapper because the wrapper is intended to
# stay path-agnostic (so it works whether nimble develop has linked
# nim_everywhere or not).
bench-build:
    mkdir -p benchmarks/keyed/isonim/dist
    {{rq}} nim js -d:danger --path:$PWD/../nim-everywhere/src \
      -o:benchmarks/keyed/isonim/dist/main.raw.js \
      benchmarks/keyed/isonim/src/main.nim
    {{rq}} npx terser benchmarks/keyed/isonim/dist/main.raw.js --compress --mangle \
      -o benchmarks/keyed/isonim/dist/main.js

# Build the HMR-enabled benchmark entry. Same workload as
# bench-build, but compiled with -d:isonimHmr so the HMR runtime is
# linked in. Use this to quantify HMR's bundle-size cost.
bench-build-hmr:
    mkdir -p benchmarks/keyed/isonim-hmr/dist
    {{rq}} nim js -d:danger -d:isonimHmr --path:$PWD/../nim-everywhere/src \
      -o:benchmarks/keyed/isonim-hmr/dist/main.raw.js \
      benchmarks/keyed/isonim-hmr/src/main.nim
    {{rq}} npx terser benchmarks/keyed/isonim-hmr/dist/main.raw.js --compress --mangle \
      -o benchmarks/keyed/isonim-hmr/dist/main.js

# Show benchmark bundle size (raw, minified, gzipped)
bench-size:
    @echo "Raw:      $(wc -c < benchmarks/keyed/isonim/dist/main.raw.js 2>/dev/null || echo '?') bytes"
    @echo "Minified: $(wc -c < benchmarks/keyed/isonim/dist/main.js) bytes"
    @echo "Gzipped:  $(gzip -c benchmarks/keyed/isonim/dist/main.js | wc -c) bytes"

# Install the root package.json dependencies from yarn.lock, once, with the
# same command `build-tailwind` uses; a no-op when they are installed. Every
# recipe that runs a script importing from the root node_modules (Playwright
# in the tests/*.mjs GUI suites, acorn and parse5 in the client-routing
# checks, terser in the bundler) or copies from it (fabric, paper and svgo
# into the editor hosts) depends on this, so a fresh checkout installs the
# locked packages instead of failing at the import. yarn.lock is the
# canonical lock: `npm ci` refuses package-lock.json, which is out of date.
node-deps:
    @test -x node_modules/.bin/terser || {{rq}} yarn install --frozen-lockfile

# In-process micro-benchmark of the reactive core (no DOM): selection,
# rebuild and memory, one line per case. CORE_BENCH_ITERATIONS and
# CORE_BENCH_WARMUP override the sample counts (defaults 7 and 2).
core-bench:
    mkdir -p build/bench
    {{rq}} nim js -d:danger -d:nodejs --hints:off -o:build/bench/core_bench.js benchmarks/core/core_bench.nim
    {{rq}} node --expose-gc build/bench/core_bench.js

# Keyed lists in process: emptying, swapping two rows and updating one, at
# 1 000 and 10 000 rows, over a constant-time in-memory renderer (times and
# renderer operation counts; see the file's header). C, then JS under node.
keyed-bench:
    mkdir -p build/bench
    {{rq}} nim c -d:danger --hints:off -o:build/bench/keyed_bench benchmarks/core/keyed_bench.nim
    build/bench/keyed_bench
    {{rq}} nim js -d:danger -d:nodejs --hints:off -o:build/bench/keyed_bench.js benchmarks/core/keyed_bench.nim
    {{rq}} node build/bench/keyed_bench.js

# Bundle-size check of the js-framework-benchmark app: prints raw, minified
# and gzip bytes and fails when gzip grows past benchmarks/baseline.json by
# more than its budget.
size-check: node-deps
    python3 benchmarks/size_check.py

# The benchmark half of the core regression gate: the micro-benchmark and
# the size check. Run it together with `just test-c` and `just test-js`
# whenever the reactive core changes.
core-gate-bench: core-bench size-check

# Run benchmark tests
bench-test:
    {{rq}} nim c -r tests/test_benchmark.nim
    {{rq}} nim js -r tests/test_benchmark.nim

# Set up the krausest benchmark runner (clone + install, one-time)
bench-setup:
    @echo "Setting up benchmark runner..."
    BENCH_SETUP_ONLY=1 {{rq}} bash benchmarks/run-comparison.sh
    @echo "Runner ready at benchmarks/runner/"

# Run IsoNim vs SolidJS comparison benchmark. Builds both isonim
# variants (vanilla + HMR-enabled) so the comparison includes the
# HMR overhead measurement alongside the SolidJS reference.
bench-compare: bench-build bench-build-hmr
    {{rq}} bash benchmarks/run-comparison.sh

# Run comparison with fewer iterations (quick check)
bench-compare-quick: bench-build bench-build-hmr
    BENCH_ITERATIONS=3 {{rq}} bash benchmarks/run-comparison.sh

# Interleaved A/B run of the browser suite: two revisions (built in
# throwaway worktrees) and SolidJS, alternating on one host, with median,
# spread and a noise verdict per benchmark (rule in
# benchmarks/bench_ab_report.py). Exits 1 when B is slower than A beyond
# noise or its bundle is larger.
bench-ab rev_a rev_b:
    bash benchmarks/bench-ab.sh {{rev_a}} {{rev_b}}

# View benchmark results (starts HTTP server)
bench-results:
    @if [ ! -d benchmarks/runner ]; then echo "Run 'just bench-compare' first"; exit 1; fi
    @echo "Starting server... Open http://localhost:8080/webdriver-ts-results/dist/index.html"
    cd benchmarks/runner && npm start

# Build and report benchmark metrics
bench-framework: bench-build bench-size

# Run headless E2E app tests (Node.js DOM shim)
test-app-e2e:
    {{rq}} nim js -r tests/test_app_e2e.nim

# Build demo app for browser testing
demo-build:
    {{rq}} nim js --path:../nim-everywhere/src -o:demos/isonim-replica/dist/main.js demos/isonim-replica/src/main.nim

# Build the nginx fixture (tests/nginx/README.md): the sibling ngx-isonim
# module with the fixture's route manifest, server functions and SSR
# hydration app compiled in (built in ngx-isonim's dev shell), and the
# fixture's browser clients. Keep `build-tailwind` so these provisioned clients
# use the real generated utility styles, as the main JS suite does.
build-nginx-fixture: build-tailwind
    {{rq}} bash tests/nginx/build_fixture.sh

# Server functions over HTTP, the typed route manifest and the SSR
# -> hydrate -> interact round trip against real nginx with the
# real ngx-isonim module: the route-manifest test (its generated policy
# tests run against nginx), the route-manifest negotiation test (the
# JSON variants, per-response cache policies, handler-raised not-found), the
# streaming-page test (its in-process twin for a host without a
# writer, t_manifest_streaming_buffered.nim, is in `test-c`, and its mutants
# in run_streaming_mutants.sh), the nginx-rpc and ssr-hydration Playwright
# projects, and the falsifying mutations of those projects.  Needs the
# ngx-isonim sibling checkout and nix; not part of `just test`.
test-nginx: build-nginx-fixture
    {{rq}} nim c -r -d:isonimRpcPrefix=/api/v1/rpc tests/test_route_manifest.nim
    {{rq}} nim c -r -d:isonimRpcPrefix=/api/v1/rpc tests/routing/t_manifest_negotiation.nim
    {{rq}} nim c -r -d:isonimRpcPrefix=/api/v1/rpc tests/routing/t_manifest_streaming.nim
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=nginx-rpc --project=ssr-hydration
    {{rq}} bash tests/nginx/run_mutants.sh
    {{rq}} bash tests/routing/run_negotiation_mutants.sh
    {{rq}} bash tests/routing/run_streaming_mutants.sh

# CI: `just test-nginx`, its full output also in test-logs/test-nginx.log
# (.github/workflows/nginx-tests.yml uploads that directory).
ci-test-nginx:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p test-logs
    just test-nginx 2>&1 | tee test-logs/test-nginx.log

# Build the HMR fixture bundle (JS target with -d:isonimHmr).
build-hmr-fixture:
    mkdir -p tests/browser/hmr_fixture
    {{rq}} nim js -d:isonimHmr --path:src --path:../nim-everywhere/src -o:tests/browser/hmr_fixture/main.js tests/browser/hmr_fixture/main.nim

# Run the HMR Playwright spec (requires: just build-hmr-fixture).
test-browser-hmr: build-hmr-fixture
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=hmr

# Build the parametric-HMR fixture (JS target with -d:isonimHmr). The
# fixture exercises the parametric `{.uiComponent.}` dispatch and
# `mountUiHot` via two independent panel mounts.
build-hmr-parametric-fixture:
    mkdir -p tests/browser/hmr_parametric_fixture
    {{rq}} nim js -d:isonimHmr --path:src --path:../nim-everywhere/src -o:tests/browser/hmr_parametric_fixture/main.js tests/browser/hmr_parametric_fixture/main.nim

# Run the parametric-HMR Playwright spec.
test-browser-hmr-parametric: build-hmr-parametric-fixture
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=hmr-parametric

# Build the SSE-transport fixture: the dev server, the "before" and
# "after" client bundles, and the seeded main.js. The Playwright
# project triggers a rebuild via the dev server's POST /__isonim/trigger
# endpoint to swap before → after at runtime.
build-hmr-transport-fixture:
    mkdir -p build
    {{rq}} nim c -d:isServer --path:src --path:../nim-everywhere/src --path:../nim-faststreams --path:../nim-stew -o:build/isonim_test_server tests/browser/hmr_transport_fixture/server.nim
    {{rq}} nim js -d:isonimHmr --path:src --path:../nim-everywhere/src -o:tests/browser/hmr_transport_fixture/before.js tests/browser/hmr_transport_fixture/app.nim
    {{rq}} nim js -d:isonimHmr -d:transportFixtureAfter --path:src --path:../nim-everywhere/src -o:tests/browser/hmr_transport_fixture/after.js tests/browser/hmr_transport_fixture/app.nim
    cp tests/browser/hmr_transport_fixture/before.js tests/browser/hmr_transport_fixture/main.js

# Run the SSE-transport Playwright spec.
test-browser-hmr-transport: build-hmr-transport-fixture
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=hmr-transport

# Run Playwright browser tests (requires: just demo-build && cd tests/browser && npm install)
test-browser: test-browser-demo test-browser-ssr test-ssr-large-parts-browser test-browser-hmr test-browser-hmr-parametric test-browser-hmr-transport

# --- Playwright: one-shot entry points ------------------------------------
#
# `playwright.config.ts` refuses to start with a hard error naming the
# missing artifact and the recipe that builds it, so these two targets are
# the supported way in: `browser-test-deps` produces every build input the
# in-repo Playwright projects serve, and `test-browser-all` builds then runs.
#
# The one-time setup that is NOT a build (do it once per checkout):
#
#   git submodule update --init --depth 1 src/isonim/layout/yoga
#   repro exec -- npm --prefix tests/browser install
#   repro exec -- npx --prefix tests/browser playwright install chromium
#
# Without the submodule `repro exec` itself fails, and `repro exec` is what
# puts node on PATH. See tests/browser/README.md.

# Build every artifact the six static in-repo Playwright projects serve.
# (`metacraft-web-editor` is excluded: it serves a bundle from the
# metacraft-web sibling repo — see `test-browser-editor-consumer`;
# `nginx-rpc` and `ssr-hydration` run against real nginx in `test-nginx`.)
#
# `build-tailwind` first so browser fixtures and their bundles consume real,
# current utility styles. Plain components' optional default-map fallback does
# not replace the CSS/map inputs these provisioned fixtures exercise.

# Build every artifact the six static in-repo Playwright projects serve.
browser-test-deps: build-tailwind demo-build build-hmr-fixture build-hmr-parametric-fixture build-hmr-transport-fixture build-web-worker-fixture build-worker-steps-fixture editor-build

# Separate from `browser-test-deps` because it is the only step here that
# touches the network.

# Install the browser-test npm deps + a chromium build.
# On Linux the dev shell provides nixpkgs' chromium, and the suite drives it
# through PLAYWRIGHT_CHROMIUM_EXECUTABLE (the smoke/demo/all recipes below).
# Playwright's own download is a glibc build that cannot start on NixOS hosts
# -- including the NixOS self-hosted CI runners -- so it is fetched only when
# no chromium is on PATH (macOS).
browser-test-install:
    {{rq}} npm --prefix tests/browser install
    if ! command -v chromium >/dev/null 2>&1; then {{rq}} npx --prefix tests/browser playwright install chromium; fi

# Precondition for every Playwright recipe whose test reads
# PLAYWRIGHT_CHROMIUM_EXECUTABLE without a fallback of its own: on Linux,
# refuse to start unless it names an executable file. The dev shell exports it
# (flake.nix shellHook) as nixpkgs' chromium. Without this check an unset
# variable makes Playwright fall back silently to its own downloaded headless
# shell, which fails at browser launch when the cached revision does not match
# the npm package, and cannot start on NixOS at all. Other platforms use
# Playwright's download (see `browser-test-install`), so they pass through.
_require-dev-chromium:
    #!/usr/bin/env bash
    set -euo pipefail
    [ "$(uname -s)" = Linux ] || exit 0
    exe="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-}"
    if [ -z "$exe" ]; then
      echo "error: PLAYWRIGHT_CHROMIUM_EXECUTABLE is not set. Run this recipe inside the isonim dev shell (nix develop, or repro exec --), which exports it as nixpkgs' chromium." >&2
      exit 1
    fi
    if [ ! -f "$exe" ] || [ ! -x "$exe" ]; then
      echo "error: PLAYWRIGHT_CHROMIUM_EXECUTABLE=$exe is not an executable file." >&2
      exit 1
    fi

# Build everything, then run the six static in-repo Playwright projects (51 tests).
test-browser-all: node-deps browser-test-deps test-ssr-large-parts-browser test-editor-vector-canvas-gui test-editor-agent-highlight-fallback-gui test-editor-settings-controls-gui
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_example_reset_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_undo_batch_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/e2e_editor_css_values_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/e2e_css_values_budget.mjs
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=demo-app --project=hmr --project=hmr-parametric --project=hmr-transport --project=web-worker --project=worker-steps --project=editor-example

# The gate run on every push: the three HMR projects, 25 tests, ~20s of
# browser time once the Nim fixtures are built.
#
# `demo-app` is deliberately NOT here, and is not skipped either — it runs in
# `test-browser-all`, and it is currently red on a real product defect
# diagnosed in tests/browser/README.md. A permanently red required gate
# teaches people to ignore CI, which is how this suite came to rot in the
# first place. Move it in as soon as it is fixed. (`ssr-hydration` needs
# real nginx and runs in `test-nginx`.)
#
# `editor-example` is out for cost, not colour: its 14 screenshot and layout
# tests take ~4 minutes on their own, against a runner pool that is small and
# permanently saturated. It runs nightly.

# The CI gate: the three HMR Playwright projects, 25 tests, ~56s cold.
test-browser-smoke: build-tailwind build-hmr-fixture build-hmr-parametric-fixture build-hmr-transport-fixture
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=hmr --project=hmr-parametric --project=hmr-transport

# Run Playwright demo app tests only
test-browser-demo: demo-build
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=demo-app

# The Web Worker build target's fixture (IsoNim.md § Web Worker
# Target): a compile module built as a worker chunk (preview.worker.js), the
# page script that drives it through a WorkerBridge (main.js), and the
# negative control with the same module linked into the page script
# (main.inline.js), each recorded in the directory's bundle manifest, whose
# size report closes the recipe.
build-web-worker-fixture: node-deps
    rm -rf build/web-worker-fixture
    {{rq}} node tools/isonim-bundle.mjs build --kind worker --minify --entry tests/browser/web_worker_fixture/preview_worker.nim --out build/web-worker-fixture/preview.worker.js -- --path:src --path:../nim-everywhere/src
    {{rq}} node tools/isonim-bundle.mjs build --kind main --minify --entry tests/browser/web_worker_fixture/main.nim --out build/web-worker-fixture/main.js -- --path:src --path:../nim-everywhere/src
    {{rq}} node tools/isonim-bundle.mjs build --kind main --minify --entry tests/browser/web_worker_fixture/main.nim --out build/web-worker-fixture/main.inline.js -- -d:previewInline --path:src --path:../nim-everywhere/src
    cp tests/browser/web_worker_fixture/index.html tests/browser/web_worker_fixture/inline.html tests/browser/web_worker_fixture/beacon.js build/web-worker-fixture/
    {{rq}} node tools/isonim-bundle.mjs report build/web-worker-fixture

# The Web Worker target's stepwise handler and supervised bridge
# (tests/browser/specs/worker-steps.spec.ts): a stepwise worker chunk and the
# page script driving it through a supervised bridge.
build-worker-steps-fixture: node-deps
    rm -rf build/worker-steps-fixture
    {{rq}} node tools/isonim-bundle.mjs build --kind worker --minify --entry tests/browser/worker_steps_fixture/steps_worker.nim --out build/worker-steps-fixture/steps.worker.js -- --path:src --path:../nim-everywhere/src
    {{rq}} node tools/isonim-bundle.mjs build --kind main --minify --entry tests/browser/worker_steps_fixture/steps_main.nim --out build/worker-steps-fixture/steps_main.js -- --path:src --path:../nim-everywhere/src
    cp tests/browser/worker_steps_fixture/index.html build/worker-steps-fixture/

# Run the Web Worker target's Playwright spec.
test-browser-web-worker: build-web-worker-fixture
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=web-worker

# Run the Playwright SSR hydration round trip against real nginx (the nginx
# fixture; needs the ngx-isonim sibling and nix, as `test-nginx` does)
test-browser-ssr: build-nginx-fixture
    cd tests/browser && PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} npx playwright test --project=ssr-hydration

# Build and serve SolidJS demo
demo-solid:
    @echo "TODO: implement after M9"

# Build and serve IsoNim demo
demo-isonim:
    @echo "TODO: implement after M10"

# Build IsoNim components for Storybook (Nim -> JS)
build-storybook-components:
    mkdir -p demos/isonim-replica/storybook/dist
    {{rq}} nim js --path:../nim-everywhere/src -o:demos/isonim-replica/storybook/dist/components.js demos/isonim-replica/src/storybook_components.nim

# Run Storybook for visual component development (builds components first)
storybook: build-storybook-components
    cd demos/isonim-replica/storybook && npx storybook dev -p 6006

# Build Storybook static site (builds components first)
storybook-build: build-storybook-components
    cd demos/isonim-replica/storybook && {{rq}} npx storybook build

# Build standalone Web Components demo (Nim -> JS)
build-web-components:
    mkdir -p demos/web-components/dist
    {{rq}} nim js --path:../nim-everywhere/src -o:demos/web-components/dist/components.js demos/web-components/src/components.nim

# Build and serve the standalone Web Components demo page
demo-web-components: build-web-components
    @echo "Serving demos/web-components/ on http://localhost:8080"
    cd demos/web-components && python3 -m http.server 8080

# Collect benchmark metrics (sizes + test counts)
bench-metrics:
    ./scripts/collect-metrics.sh --all

# Collect bundle size metrics only
bench-metrics-sizes:
    ./scripts/collect-metrics.sh --sizes

# Collect test count metrics only
bench-metrics-tests:
    ./scripts/collect-metrics.sh --tests

# Build all bundles, collect metrics, and report
bench-all: bench-build demo-build build-web-components
    @echo "=== Bundle Size Metrics ==="
    ./scripts/collect-metrics.sh --sizes
    @echo ""
    @echo "=== Test Count Metrics ==="
    ./scripts/collect-metrics.sh --tests

# Check the actual native renderer, browser editor and review CLI entry graphs.
# No test executable is built or run here. Browser checking needs the same real
# generated Tailwind source input as the shipping browser build. The
# doc-comment check of the reactive core runs first (`check-design-notes`).
lint: lint-pm-names build-tailwind check-design-notes
    {{rq}} nim check --styleCheck:usages --styleCheck:error --path:src --path:../nim-everywhere/src src/isonim/renderers/native.nim
    {{rq}} nim check --backend:js --styleCheck:usages --styleCheck:error --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src src/isonim/editor/browser.nim
    {{rq}} nim check --styleCheck:usages --styleCheck:error --path:src --path:vendor/db_connector/src --path:vendor/chronicles --path:vendor/serialization --path:vendor/json_serialization --path:../isonim-render-serve/src --path:../nim-everywhere/src --path:../nim-faststreams --path:../nim-stew --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -d:nimOldCaseObjects -d:chronicles_sinks=textlines[stderr] -d:chronicles_runtime_filtering=on -d:chronicles_log_level=TRACE tools/isonim_review/main.nim
    python3 tools/lint_source_syntax.py

# Shared typed command host, native scoped RPC and real mounted browser/CLI gate.
test-editor-control: node-deps isonim-review-build editor-control-build
    {{rq}} nim c -r tests/test_editor_control.nim
    {{rq}} nim js -r --out:build/test_editor_control.js tests/test_editor_control.nim
    {{rq}} nim c -r tests/test_editor_control_routes.nim
    {{rq}} nim c -r tests/test_credential_comparison_is_constant_time.nim
    {{rq}} nim c -r tests/test_editor_agent_launch_cleanup.nim
    python3 tests/test_editor_agent_env.py
    python3 tests/test_editor_cli_wait.py
    {{rq}} node tests/test_editor_control_gui.mjs

# Isolated mounted control acceptance bundle; does not bake/alter project briefs.
editor-control-build: node-deps
    mkdir -p build/editor-control
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-control/editor.js tests/helpers/editor_control_workspace.nim
    {{rq}} node --check build/editor-control/editor.js
    cp src/isonim/editor/index.html build/editor-control/index.html
    cp node_modules/fabric/dist/index.min.js build/editor-control/fabric.min.js
    cp node_modules/paper/dist/paper-core.min.js build/editor-control/paper-core.min.js
    cp node_modules/svgo/dist/svgo.browser.js build/editor-control/svgo.browser.js

# Real source-project consumer, isolated from all existing editor assets.
source-editor-build: node-deps
    mkdir -p build/editor-source
    python3 tools/build_source_catalog.py examples/source_project
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-source/editor.js examples/source_project/editor.nim
    {{rq}} node --check build/editor-source/editor.js
    cp src/isonim/editor/index.html build/editor-source/index.html
    cp node_modules/fabric/dist/index.min.js build/editor-source/fabric.min.js
    cp node_modules/paper/dist/paper-core.min.js build/editor-source/paper-core.min.js
    cp node_modules/svgo/dist/svgo.browser.js build/editor-source/svgo.browser.js

# Serves on loopback only; see editor-serve.
source-editor-serve bind="127.0.0.1": isonim-review-build source-editor-build
    python3 tools/editor_server.py --directory build/editor-source --project-root examples/source_project --port 8095 --bind "{{bind}}"

# Native persistence/compiler and full mounted GUI acceptance, no substitute compiler.
test-editor-source: node-deps isonim-review-build source-editor-build
    {{rq}} nim c -r tests/test_editor_workspace_refresh.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_workspace_refresh.js tests/test_editor_workspace_refresh.nim
    python3 tools/run_nim_js_test.py build/test_editor_workspace_refresh.js
    {{rq}} nim js -d:nodejs --out:build/test_editor_source_write_lane.js tests/test_editor_source_write_lane.nim
    python3 tools/run_nim_js_test.py build/test_editor_source_write_lane.js
    python3 tests/test_editor_source_project.py
    python3 tests/test_editor_native_acp_shutdown.py
    {{rq}} node tests/test_editor_source_gui.mjs

# Full native/JS ChoiceGroup ownership metadata and activation regressions.
test-editor-choice-group:
    mkdir -p build
    {{rq}} nim c -r --out:build/test_editor_choice_group_vm tests/test_editor_choice_group_vm.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_choice_group_vm.js tests/test_editor_choice_group_vm.nim
    python3 tools/run_nim_js_test.py build/test_editor_choice_group_vm.js

# Production mounted chat state/keyboard/layout verification, isolated assets.
editor-chat-build: node-deps
    mkdir -p build/editor-chat
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-chat/editor.js tests/helpers/editor_chat_workspace.nim
    {{rq}} node --check build/editor-chat/editor.js
    cp src/isonim/editor/index.html build/editor-chat/index.html
    cp node_modules/fabric/dist/index.min.js build/editor-chat/fabric.min.js
    cp node_modules/paper/dist/paper-core.min.js build/editor-chat/paper-core.min.js
    cp node_modules/svgo/dist/svgo.browser.js build/editor-chat/svgo.browser.js

test-editor-chat-activity: _require-dev-chromium node-deps editor-chat-build
    {{rq}} nim c -r tests/test_editor_chat_activity.nim
    {{rq}} nim js -r --out:build/test_editor_chat_activity.js tests/test_editor_chat_activity.nim
    {{rq}} nim c -r tests/test_editor_preview_toolbar.nim
    {{rq}} nim js -r --out:build/test_editor_preview_toolbar.js tests/test_editor_preview_toolbar.nim
    {{rq}} node tests/test_editor_chat_activity_gui.mjs
    {{rq}} node tests/test_editor_admission_gui.mjs

# Optional private Harbor acceptance: absence is the only allowed automatic skip.
# When the sibling exists, missing/broken official provider and builds fail.
test-editor-preparation-clock:
    python3 tests/test_editor_preparation_clock.py
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_preparation_clock.mjs

editor-scenario-host-build:
    {{rq}} nim c --out:build/bin/editor-scenario-host tests/test_editor_scenario_host.nim

# Output-mode compatibility through the owned current sibling and real provider.
test-editor-harbor-output-modes:
    python3 tests/helpers/editor_scenario_checkout.py _editor-harbor-output-modes

_editor-harbor-output-modes: isonim-review-build source-editor-build
    python3 tests/test_editor_harbor_output_modes.py

test-editor-scenarios-native:
    python3 tests/helpers/editor_scenario_checkout.py _editor-scenarios-native

_editor-scenarios-native: test-editor-preparation-clock isonim-review-build source-editor-build editor-scenario-host-build
    python3 tests/test_editor_scenarios.py
    python3 tests/test_editor_scenario_resources.py

test-editor-scenarios-gui:
    python3 tests/helpers/editor_scenario_checkout.py _editor-scenarios-gui

_editor-scenarios-gui: test-editor-preparation-clock isonim-review-build source-editor-build
    python3 tests/run_editor_scenarios_gui.py

test-editor-scenarios-stress:
    python3 tests/helpers/editor_scenario_checkout.py _editor-scenarios-stress

_editor-scenarios-stress: test-editor-preparation-clock isonim-review-build source-editor-build editor-scenario-host-build
    python3 tests/test_editor_scenario_stress.py

test-editor-scenarios: test-editor-scenarios-native test-editor-scenarios-gui test-editor-scenarios-stress

# The `full-workspace` opt-in collection of repro.nim: the edges that need a
# complete workspace (every repository the isonim project declares checked
# out). Not part of `just test`; see AGENTS.md.
full-workspace: test-editor-scenarios test-editor-harbor-output-modes test-editor-harbor-scenario test-editor-preparation-clock
    python3 tests/test_editor_scenario_cleanup.py


# Opt-in real Claude authoring acceptance; missing credentials/provider FAIL this
# explicitly requested gate. It never substitutes playback for model inference.
editor-authoring-build: node-deps
    mkdir -p build/editor-authoring
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-authoring/editor.js tests/helpers/editor_authoring_workspace.nim
    {{rq}} node --check build/editor-authoring/editor.js
    cp src/isonim/editor/index.html build/editor-authoring/index.html
    cp node_modules/fabric/dist/index.min.js build/editor-authoring/fabric.min.js
    cp node_modules/paper/dist/paper-core.min.js build/editor-authoring/paper-core.min.js
    cp node_modules/svgo/dist/svgo.browser.js build/editor-authoring/svgo.browser.js

test-editor-authoring-evidence: test-editor-preparation-clock
    python3 tests/test_editor_authoring_evidence.py
    python3 tests/test_editor_scenario_cleanup.py
    {{rq}} node tests/test_editor_close_ack.mjs
    python3 tests/test_editor_authoring_responses.py
    python3 tests/test_editor_authoring_assistant_evidence.py
    python3 tests/test_editor_provider_closure.py
    {{rq}} node tests/test_editor_sdk_protocol_observer.mjs
    {{rq}} node tests/test_editor_sdk_kernel_evidence.mjs

# Fresh runtime fact: ambient explicit provider is rederived and hashed. An old
# dev-shell provider is a clear failure; no guessed private store path or skip.
editor-authoring-runtime:
    python3 tests/helpers/editor_sdk_runtime.py build/editor-sdk-runtime.json

test-editor-sdk-native: editor-authoring-runtime
    python3 tests/test_editor_sdk_runtime.py
    python3 tests/test_editor_sdk_native_controls.py

test-editor-authoring-response-sequencing: isonim-review-build editor-authoring-build test-editor-authoring-evidence
    python3 tests/test_editor_authoring_response_sequencing.py

test-editor-authoring-real: isonim-review-build editor-authoring-build test-editor-authoring-evidence test-editor-sdk-native
    python3 tests/test_editor_authoring_real.py

# M7: real production browser bundle, pinned two-process canary before corpus.
# First corpus is a candidate; human baseline acceptance remains a separate gate.
test-editor-chat-visual output="build/chat-visual-campaign": test-editor-chat-contract editor-chat-build
    just test-editor-chat-visual-readiness "{{output}}"
    python3 tools/chat-visual-campaign.py --output "{{output}}"
    python3 tests/test_chat_visual_tools.py --captures "{{output}}"

test-editor-chat-visual-tools output="build/chat-visual-campaign":
    just test-editor-chat-visual-readiness "{{output}}"
    python3 tests/test_chat_visual_tools.py --captures "{{output}}"

test-editor-chat-visual-readiness output="build/chat-visual-readiness": node-deps
    mkdir -p "{{output}}"
    rm -f "{{output}}/readiness.cid"
    docker run --rm --cidfile "{{output}}/readiness.cid" --platform linux/amd64 --network none --ipc private --shm-size 1g --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$(pwd):/workspace:ro" -w /workspace mcr.microsoft.com/playwright@sha256:eac9b0a5312cdab40ee8c2429df5bf19bffdccf8f3bf3c42268e173f97541645 node --test tests/test_chat_capture_frames.mjs

# Optional private contract authority; when present malformed DTOs fail.
test-editor-chat-contract:
    python3 tools/validate-chat-event-corpus.py

# Entering the dev shell from another git repository must write nothing there,
# and entering it here keeps Reprobuild's managed hooks in their slots (needs
# `repro` on PATH). Runs `nix develop`, so it is not part of the in-shell test
# recipes.
test-dev-shell:
    {{rq}} bash tests/test_dev_shell_writes_nothing_elsewhere.sh
    {{rq}} bash tests/test_dev_shell_linked_worktree.sh
    {{rq}} bash tests/test_dev_shell_keeps_repro_hooks.sh

# The clock seams across a hot reload: the page, and the same page after an
# edit that changes the names in its bundle.
nondet-reload-build:
    mkdir -p build/nondet-reload
    {{rq}} nim js --path:src --path:../nim-everywhere/src -o:build/nondet-reload/page.js tests/helpers/nondet_reload_page.nim
    {{rq}} nim js -d:nondetReloadEdited --path:src --path:../nim-everywhere/src -o:build/nondet-reload/edited.js tests/helpers/nondet_reload_page.nim

test-nondet-reload-gui: _require-dev-chromium node-deps nondet-reload-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_nondet_reload_gui.mjs

# The opt-in deferred flush drains before the next paint, in headless
# Chromium: the page alone, and with the nondeterminism seam's clock hook.
deferred-flush-paint-build:
    mkdir -p build/deferred-flush-paint
    {{rq}} nim js --path:src --path:../nim-everywhere/src --out:build/deferred-flush-paint/page.js tests/helpers/deferred_flush_paint.nim
    {{rq}} nim js -d:deferredPaintWithNondet --path:src --path:../nim-everywhere/src --out:build/deferred-flush-paint/page-nondet.js tests/helpers/deferred_flush_paint.nim

test-deferred-flush-paint: _require-dev-chromium node-deps deferred-flush-paint-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_deferred_flush_paint.mjs

# The workspace settings dropdowns in headless Chromium: placement, focus, what
# closes them, and the removal of their document and window listeners.
editor-settings-controls-build:
    mkdir -p build/editor-settings-controls
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-settings-controls/page.js tests/helpers/editor_settings_controls_page.nim

test-editor-settings-controls-gui: _require-dev-chromium node-deps editor-settings-controls-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_settings_controls_gui.mjs

# Functional inspector popup geometry, focus and private-source acceptance.
editor-popup-build: nondet-reload-build
    mkdir -p build/editor-popup
    {{rq}} nim js -d:isonimCatalogOnlyPopup --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-popup/editor.js tests/helpers/editor_popup_workspace.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-popup/editor.js
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src -o:build/editor-popup/core-owner-hmr.js tests/helpers/core_owner_hmr.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-popup/core-owner-hmr.js

test-editor-popup: _require-dev-chromium node-deps isonim-review-build editor-popup-build
    {{rq}} nim c -r --out:build/test_editor_color_popover tests/test_editor_color_popover.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_color_popover.js tests/test_editor_color_popover.nim
    python3 tools/run_nim_js_test.py build/test_editor_color_popover.js
    {{rq}} nim c -r --out:build/test_signals_popup tests/test_signals.nim
    {{rq}} nim js -r --out:build/test_signals_popup.js tests/test_signals.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_core_owner_hmr.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_nondet_reload_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_popover_geometry.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_selection_restore_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_history_focus_resize_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_dispose_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_popup_gui.mjs

# Closing the whole editor while it is busy leaves no listener, observer, timer
# or frame behind (also in test-editor-popup).
test-editor-dispose: _require-dev-chromium node-deps isonim-review-build editor-popup-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_dispose_gui.mjs

# Sidebar drags that cross onto the preview iframe, and inspector focus across
# browser Back/Forward, in the mounted production editor (also in test-editor-popup).
test-editor-history-focus-resize: _require-dev-chromium node-deps isonim-review-build editor-popup-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_history_focus_resize_gui.mjs

# Explicit required sibling: metacraft-web's production adapter is imported;
# this never silently skips or substitutes an IsoNim-native writer.
test-editor-color-source:
    test -f ../metacraft-web/apps/back-office/src/backoffice_editor/workspace.nim
    {{rq}} nim c -r --path:../metacraft-web/apps/back-office/src --path:../metacraft-web/packages/metacraft-design/src --out:build/test_editor_color_source tests/test_editor_color_source.nim

# Authoritative native-inspector composition; legacy popup tests opt in above.
editor-inspector-build: build-tailwind
    mkdir -p build/editor-inspector
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-inspector/editor.js tests/helpers/editor_popup_workspace.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-inspector/editor.js

# The CSS value library and the editor's use of it, natively and as JS, and the
# generated definitions.
test-css-values:
    #!/usr/bin/env bash
    set -euo pipefail
    python3 tests/test_css_grammar_data.py
    for stem in test_css_values_tokenizer test_css_values_math test_css_values_math_corpus test_css_values_grammar test_css_values_substitution test_css_values_bounded_work test_css_values_corpus test_css_values_verdicts test_css_values_refusal_words test_editor_aspect_ratio_zero_note test_css_values_compound_fields test_css_values_row_units test_css_values_read_back test_css_values_proposal_acceptance; do
      {{rq}} nim c -r --out:build/"$stem" tests/"$stem".nim
      {{rq}} nim js -d:nodejs --out:build/"$stem".js tests/"$stem".nim
      python3 tools/run_nim_js_test.py build/"$stem".js
    done

# Only the accepted C2 unittest units use the semantic JS outcome guard.
test-editor-c2-headless:
    #!/usr/bin/env bash
    set -euo pipefail
    python3 tests/test_nim_js_guard.py
    for stem in test_effects test_editor_widget_property_row test_editor_color_popover test_editor_section_fill test_editor_source_scope_row; do
      {{rq}} nim c -r --out:build/"$stem" tests/"$stem".nim
      {{rq}} nim js -d:nodejs --out:build/"$stem".js tests/"$stem".nim
      python3 tools/run_nim_js_test.py build/"$stem".js
    done

# Genuine temporary source, authenticated native transactions/compiler/preview.
test-editor-c2-source: _require-dev-chromium node-deps isonim-review-build editor-inspector-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_fill_readonly_gui.mjs
    # Source-backed Inspector, native-field and persistence acceptance on
    # the same bundle. They run before the longer source suite below, so
    # a stop in that suite does not leave them unrun.
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_source_breakpoint_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_source_overridden_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_source_scheme_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_native_field_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_native_dirty_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/verify_ux_inspector_persistence.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_source_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_source_lease_stall_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_native_reset_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_native_compiled_reset_gui.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_native_compiled_scope_sides_gui.mjs

test-editor-c2-lifetime: _require-dev-chromium node-deps isonim-review-build editor-popup-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_core_owner_hmr.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_popover_geometry.mjs
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_selection_restore_gui.mjs

test-editor-c2: test-editor-c2-headless test-editor-c2-source test-editor-c2-lifetime test-editor-popup

# ColorPicker draft coordinates and existing source popup compatibility.
test-editor-c3-headless:
    {{rq}} nim c -r --out:build/test_editor_color_picker tests/test_editor_color_picker.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_color_picker.js tests/test_editor_color_picker.nim
    python3 tools/run_nim_js_test.py build/test_editor_color_picker.js
    {{rq}} nim c -r --out:build/test_editor_color_popover tests/test_editor_color_popover.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_color_popover.js tests/test_editor_color_popover.nim
    python3 tools/run_nim_js_test.py build/test_editor_color_popover.js

# Actual default-native ColorPicker/source/compiler acceptance.
test-editor-c3-source: _require-dev-chromium node-deps isonim-review-build editor-inspector-build
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_color_picker_gui.mjs

test-editor-c3: test-editor-c3-headless test-editor-c3-source test-editor-popup

# Actual production preview capture and selected metadata normalization.
editor-flex-metadata-build: build-tailwind
    mkdir -p build/editor-flex-metadata
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-flex-metadata/editor.js tests/helpers/editor_flex_metadata_workspace.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-flex-metadata/editor.js

test-editor-flex-metadata-headless: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_flex_metadata tests/test_editor_flex_metadata.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_flex_metadata.js tests/test_editor_flex_metadata.nim
    python3 tools/run_nim_js_test.py build/test_editor_flex_metadata.js

test-editor-flex-metadata-source: _require-dev-chromium node-deps isonim-review-build editor-flex-metadata-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_flex_metadata_gui.mjs

test-editor-flex-metadata: test-editor-flex-metadata-headless test-editor-flex-metadata-source

# Remaining approved inspector section parity; real source suites follow.
test-editor-c4a-headless: build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    for stem in test_editor_section_appearance test_editor_section_component_props test_editor_section_layout test_editor_section_position test_editor_section_typography test_editor_section_stroke test_editor_section_state test_editor_section_effects; do
      {{rq}} nim c -r --out:build/"$stem" tests/"$stem".nim
      {{rq}} nim js -d:nodejs --out:build/"$stem".js tests/"$stem".nim
      python3 tools/run_nim_js_test.py build/"$stem".js
    done

# Actual source/compiler/preview/undo controls; each original GUI bound retained.
test-editor-c4a-compounds: _require-dev-chromium node-deps isonim-review-build editor-inspector-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_compounds_gui.mjs

# Additive bounded ordinary-property matrix: 39 real source/compiler edits,
# undo/redo/reload and refusal. Original compounds/gesture bounds stay 180s.
test-editor-c4a-properties: _require-dev-chromium node-deps isonim-review-build editor-inspector-build
    {{rq}} timeout --signal=TERM --kill-after=15s 240s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_properties_gui.mjs

# Remaining ordinary controls and actual DSL schema/state admission:21 source
# edits plus undo/redo/reload/refusal. Existing GUI bounds are unchanged.
test-editor-c4a-remaining: _require-dev-chromium node-deps isonim-review-build editor-inspector-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_remaining_gui.mjs

# Catalog-only actual inline declaration ownership and physical State workflow.
# Separate finite180s entry; original source and inspector bounds stay unchanged.
test-editor-inline-preview-headless:
    {{rq}} nim c -r --out:build/test_editor_section_state tests/test_editor_section_state.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_section_state.js tests/test_editor_section_state.nim
    python3 tools/run_nim_js_test.py build/test_editor_section_state.js

test-editor-inline-preview: _require-dev-chromium node-deps test-editor-inline-preview-headless isonim-review-build editor-popup-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inline_preview_gui.mjs

# The vector canvas (editor spec "Opening the vector editor", and the drag
# contract of "Visual box model"): a drag, rotation, resize, skew or Pencil
# stroke cancelled by Escape, pointer cancellation or a lost capture records
# nothing (drag-cancel); the Select tool's moves and transforms are one edit
# each (move); Pencil and Text edits, the one undo timeline, and every
# toolbar action on screen at 1440, 900 and 769px (canvas-edits); edits
# refused in a workspace read-only for source changes (refusal). The editor
# example's real vector view, Fabric adapter and writer, in the shorthand
# host. Run nightly by `test-browser-all`.
test-editor-vector-canvas-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_vector_drag_cancel_gui.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_vector_move_gui.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_vector_canvas_edits_gui.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_vector_refusal_gui.mjs

# What an edit in the inspector, on the Foundations page or from an accepted
# agent proposal writes to the source, read back after the write: a
# token edit writes only that token's declaration; scrubbing, arrow keys and
# typed values in a numeric field each make one edit; a proposal is refused
# where a commit would be; shorthand sides follow the rule's declaration
# order through the write, undo and redo. The editor example's real writer
# and its source in memory.
# Shorthand order runs about 300 cases and takes about 20 minutes.
test-editor-source-writes-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 600s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_foundation_token_write_gui.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 600s "${ISONIM_SCENARIO_NODE:-node}" tests/verify_ux_numeric_input_parity.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_proposal_token_gui.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 3600s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_shorthand_order_gui.mjs

# Edit mode's hover and selection outlines are drawn over the page and leave
# the page's element, its transitions and its nodes alone. On screen they have
# the right width and distance from the element, also scrolled, zoomed and
# under a transform, and they follow the element when the page moves it.
test-editor-edit-outline-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_edit_outline_gui.mjs

# The width-aware CSS writer against real Chromium: about 500 generated and
# hand-written sheets, each rendered before and after the write. A write
# must render the new value, and a refusal must be one the cascade explains.
test-editor-css-cascade-chromium: _require-dev-chromium node-deps
    mkdir -p build
    {{rq}} nim c --hints:off -d:release --path:src --out:build/css_cascade_probe tests/helpers/css_cascade_probe.nim
    ISONIM_CSS_CASCADE_PROBE="$PWD/build/css_cascade_probe" {{rq}} timeout --signal=TERM --kill-after=15s 900s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_css_cascade_chromium.mjs

# The agent highlight in a document without the preview's bridge: the
# control bridge's fixed overlay at the element's box, following it every
# frame, hidden while the element is out of the document, removed with its
# frame loop when the highlight moves on. The shorthand host's real control
# bridge. Run nightly by `test-browser-all`.
test-editor-agent-highlight-fallback-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 600s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_agent_highlight_fallback_gui.mjs

# The selection overlay's canvas handles (editor spec "Edit Mode" and "Visual
# box model": the handles' drag contract): the width and height handles move
# their edge by the distance dragged for content-box and border-box, at 50%
# and 200% preview scale, on a zoomed element and under a transform on body;
# min-/max- clamps are written as shown and named; an !important rule, flex
# sizing, an edge the layout pins, an inline box and a rotated element are
# refused at the press; margin, padding and spacing handles follow a zoomed
# card and a percentage gap; Escape and pointer cancellation restore. The
# editor example's real writer.
test-editor-canvas-resize-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_canvas_resize_gui.mjs

# A canvas handle drag starts from the element's value at rest and a context
# command sends the element's own value at rest: a hover, focus or
# fragment-target rule, or a transition the pointer leaving the element set
# going, gives neither. The editor example's real writer.
test-editor-canvas-at-rest-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_canvas_at_rest_gui.mjs

# The selection's captured width and height are its size at rest: a rule
# that applies only while a descendant or a sibling is hovered, or the
# transition it sets going, does not change them. The editor example's real
# writer.
test-editor-capture-size-at-rest-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_capture_size_at_rest_gui.mjs

# A read of the preview at rest that cannot put the page back is reported in
# the status bar in plain words with Reload preview, later reads of that page
# are refused with the reason until it is reloaded, and a scroll position
# alone that cannot be put back keeps the selection. The editor example's real
# writer.
test-editor-capture-fault-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_capture_fault_gui.mjs

# The status bar's notice for a preview read that could not put the page
# back (its words, its Reload preview and Dismiss actions), and a source
# conflict naming its scope in plain words rather than the enum. Native and
# strict executed Node JS.
test-editor-capture-fault-notice:
    {{rq}} nim c -r --out:build/test_editor_capture_fault_notice tests/test_editor_capture_fault_notice.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_capture_fault_notice.js tests/test_editor_capture_fault_notice.nim
    python3 tools/run_nim_js_test.py build/test_editor_capture_fault_notice.js

# The preview shows what the last write put in the file after a canvas resize
# that follows an undo or a redo (editor spec "Visual box model"). Same host as
# the canvas resize cases.
test-editor-preview-follows-write-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 1800s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_preview_follows_write_gui.mjs

# Undoing an inline text edit, written or still pending, and redoing it puts
# the source's text back in the preview, not only in the file; the preview's
# declaration path refuses `text`, which is not a CSS property, and a CSS
# undo is still shown without a reload. Same host as the canvas resize cases,
# with the card title mapped.
test-editor-inline-text-undo-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 600s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inline_text_undo_gui.mjs

# Revert and Discard put what the file holds back in the preview, and a
# rebuild of the frame (View, then Edit) keeps it: a padding or inline text
# edit left pending by a failed write or within the automatic write's delay,
# a pending edit over a written one, and an undo not yet written, also once a
# later edit has ended redo; Discard with nothing pending is refused. Same host as the inline text undo cases.
test-editor-revert-discard-preview-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 900s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_revert_discard_preview_gui.mjs

# The editor's tooltip shows a control's title in place of the browser's,
# and leaves an embedded document alone: the editable preview keeps its
# title, and nothing is shown for it, while the pointer is in it. Same host
# as the canvas resize cases, served with the editor's own index.html.
test-editor-tooltip-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 300s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_tooltip_gui.mjs

# A written Reset (or any removal) stays removed when the preview is rebuilt
# without a write, View then Edit, in a document preview and a mounted one
# (editor spec "Visual box model").
test-editor-reset-rebuild-gui: _require-dev-chromium node-deps
    mkdir -p build/editor-shorthand build/editor-reset-mount
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim
    {{rq}} nim js --hints:off --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-reset-mount/editor.js tests/helpers/editor_reset_mount_browser.nim
    {{rq}} timeout --signal=TERM --kill-after=15s 3600s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_reset_rebuild_gui.mjs

test-editor-c4a-gestures: _require-dev-chromium node-deps isonim-review-build editor-inspector-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_inspector_gestures_gui.mjs

test-editor-c4a-color: _require-dev-chromium node-deps build-tailwind
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_color_parity.mjs

test-editor-c4a-grip: _require-dev-chromium node-deps isonim-review-build build-tailwind
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_source_style_gui.mjs
    # The values case runs a native catalog build, `--describe` and the GUI
    # scrub. The editor-stabilisation run `source-style-values-gui-t600`
    # (2026-11-04, isonim 15f6d922f, 24-core host, load 75-94) passed in
    # 285 s against the former 180 s limit; the case declares 420 s.
    {{rq}} timeout --signal=TERM --kill-after=15s 420s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_source_style_values_gui.mjs

# Undo/redo restores exactly the source lines each written inspector edit
# wrote, refuses unsafe restorations, and never re-targets a sibling edit that
# shares the value text. Native and strict executed Node JS.
test-editor-source-write-receipts:
    {{rq}} nim c -r --out:build/test_editor_source_write_receipts tests/test_editor_source_write_receipts.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_source_write_receipts.js tests/test_editor_source_write_receipts.nim
    python3 tools/run_nim_js_test.py build/test_editor_source_write_receipts.js

# Every commit path (component property/state, foundation token, vector,
# canvas command) schedules the automatic write, and a write keeps those
# histories: undo after it restores exactly the written lines. Native and
# strict executed Node JS.
test-editor-save-pipeline:
    {{rq}} nim c -r --out:build/test_editor_save_pipeline tests/test_editor_save_pipeline.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_save_pipeline.js tests/test_editor_save_pipeline.nim
    python3 tools/run_nim_js_test.py build/test_editor_save_pipeline.js
    # What a native composition asks its worker for a commit, an undo and a
    # redo (`source_browser` is browser-only: strict Node JS alone).
    {{rq}} nim js -d:nodejs --out:build/test_editor_native_history_requests.js tests/test_editor_native_history_requests.nim
    python3 tools/run_nim_js_test.py build/test_editor_native_history_requests.js

# A refusal happens when the user acts, not at the write: an edit no project
# schema entry can write is refused at the commit (and its scope shown
# disabled), an undo/redo the write transaction would refuse is refused at the
# keystroke, and the Foundations page Undo is the shared undo command. Native
# and strict executed Node JS.
test-editor-act-time-refusals:
    {{rq}} nim c -r --out:build/test_editor_act_time_refusals tests/test_editor_act_time_refusals.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_act_time_refusals.js tests/test_editor_act_time_refusals.nim
    python3 tools/run_nim_js_test.py build/test_editor_act_time_refusals.js

# Which shared source scope a property row offers, commits at by default and
# lets Reset at, once a project declares an honest shared owner for a value
# captured off the preview: only the element's own owners are offered, a
# captured unauthored value defaults to the local instance, a scope the
# writer refuses is disabled with its reason, and Detach overrides locally.
# Native and strict executed Node JS.
test-editor-shared-scope-ownership: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_shared_scope_ownership tests/test_editor_shared_scope_ownership.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_shared_scope_ownership.js tests/test_editor_shared_scope_ownership.nim
    python3 tools/run_nim_js_test.py build/test_editor_shared_scope_ownership.js

# The inspector's section search, its property Copy / Paste / Reset menu
# (row More button and right-click) and the colour picker's typed RGB / HSL
# fields committing on Enter. Native and strict executed Node JS.
test-editor-inspector-controls:
    {{rq}} nim c -r --out:build/test_editor_inspector_controls tests/test_editor_inspector_controls.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_inspector_controls.js tests/test_editor_inspector_controls.nim
    python3 tools/run_nim_js_test.py build/test_editor_inspector_controls.js

# Reset to default: an empty commit removes the declaration that owns the
# property through the editor example's real writer (admission per schema
# entry, act-time refusal, undo through the write receipt); plus the
# inspector-controls review notes (text-field right-click, deliberate Alpha 0%,
# asynchronous Cancel point). Native and strict executed Node JS.
test-editor-reset-removal: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_reset_removal tests/test_editor_reset_removal.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_reset_removal.js tests/test_editor_reset_removal.nim
    python3 tools/run_nim_js_test.py build/test_editor_reset_removal.js

# A section's raw CSS (editor spec "Universal Patterns": Raw CSS toggle): the
# toggle between rows and CSS text, commits through the section's rows and the
# editor example's real writer, act-time refusals (invalid text, a property
# of another section, a writer-refused scope, a read-only workspace), undo
# across writes. Native and strict executed Node JS.
test-editor-section-raw-css: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_section_raw_css tests/test_editor_section_raw_css.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_section_raw_css.js tests/test_editor_section_raw_css.nim
    python3 tools/run_nim_js_test.py build/test_editor_section_raw_css.js

# The Layout section's visual box model (editor spec "Specialized Editors":
# Visual box model): the disclosure, the rings' values, typed/arrow/scrub
# commits through the property rows' pipelines and the editor example's real
# writer, the all-sides shorthands, act-time refusals, scope shared with the
# padding rows, raw CSS and search coverage, a native project's bridge.
# Native and strict executed Node JS.
test-editor-section-box-model: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_section_box_model tests/test_editor_section_box_model.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_section_box_model.js tests/test_editor_section_box_model.nim
    python3 tools/run_nim_js_test.py build/test_editor_section_box_model.js

# The Layout section's auto layout, grid, constraint and responsive override
# controls (editor spec "Layout auto layout, grid, constraint and responsive
# controls"): the entry points and the disclosure, contextual sub-panels,
# rows committing through their pipelines and the editor example's real
# writer, responsive overrides written inside the project's breakpoint and
# undone exactly, and every act-time refusal. Native and strict executed
# Node JS.
test-editor-section-layout-controls: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_section_layout_controls tests/test_editor_section_layout_controls.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_section_layout_controls.js tests/test_editor_section_layout_controls.nim
    python3 tools/run_nim_js_test.py build/test_editor_section_layout_controls.js

# The specialized editors (editor spec "Specialized Editors"): Fill's gradient
# editor with its background position and repeat rows, the Effects section's
# shadow editor and Bezier curve editor, and the compound values they read
# and write. Each commits through its property row's pipeline and the editor
# example's real writer, and every act-time refusal changes nothing. Native
# and strict executed Node JS.
test-editor-specialized-editors: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_compound_values tests/test_editor_compound_values.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_compound_values.js tests/test_editor_compound_values.nim
    python3 tools/run_nim_js_test.py build/test_editor_compound_values.js
    {{rq}} nim c -r --out:build/test_editor_specialized_editors tests/test_editor_specialized_editors.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_specialized_editors.js tests/test_editor_specialized_editors.nim
    python3 tools/run_nim_js_test.py build/test_editor_specialized_editors.js

# Reset, set, undo, undo in the packaged editor example: its real example
# writer, served from build/editor, physical pointer and keyboard input. Then
# edits made within one debounce, undone and redone one by one; CSS values,
# wrong and valid; and the time to judge one.
test-editor-example-reset-gui: node-deps editor-build
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_example_reset_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_undo_batch_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/e2e_editor_css_values_gui.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/e2e_css_values_budget.mjs

test-editor-c4a: test-editor-selection-keys test-editor-source-write-receipts test-editor-save-pipeline test-editor-act-time-refusals test-editor-shared-scope-ownership test-editor-inspector-controls test-editor-reset-removal test-editor-section-raw-css test-editor-section-box-model test-editor-section-layout-controls test-editor-specialized-editors test-editor-c4a-headless test-editor-c4a-compounds test-editor-c4a-properties test-editor-c4a-remaining test-editor-inline-preview test-editor-c4a-gestures test-editor-c4a-color test-editor-c4a-grip

# Source ownership presentation; real native/JS signals and shell, no transports.
test-editor-source-labels: build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    for stem in test_editor_section_source test_editor_source_scope_labels test_editor_source_scope_row test_editor_section_component_props; do
      {{rq}} nim c -r --out:build/$stem tests/$stem.nim
    done
    for stem in test_editor_section_source test_editor_source_scope_row test_editor_section_component_props; do
      {{rq}} nim js -d:nodejs --out:build/$stem.js tests/$stem.nim
      python3 tools/run_nim_js_test.py build/$stem.js
    done

editor-source-labels-build: build-tailwind
    mkdir -p build/editor-source-labels
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-source-labels/editor.js tests/helpers/editor_source_scope_browser.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-source-labels/editor.js

test-editor-source-labels-gui: _require-dev-chromium node-deps editor-source-labels-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_source_scope_gui.mjs

# Captured callback ownership; no provider/worker/filesystem outcomes.
test-editor-chat-lifetime-headless: build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    for stem in test_editor_chat_view_lifetime test_editor_shell_chat_lifetime test_editor_chat_tabs_vm test_editor_chat_activity; do
      {{rq}} nim c -r --out:build/$stem tests/$stem.nim
    done
    for stem in test_editor_chat_view_lifetime test_editor_chat_tabs_vm test_editor_chat_activity; do
      {{rq}} nim js -d:nodejs --out:build/$stem.js tests/$stem.nim
      python3 tools/run_nim_js_test.py build/$stem.js
    done

editor-chat-lifetime-build: build-tailwind
    mkdir -p build/editor-chat-lifetime
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-chat-lifetime/editor.js tests/helpers/editor_chat_lifetime_browser.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-chat-lifetime/editor.js

test-editor-chat-lifetime-gui: _require-dev-chromium node-deps editor-chat-lifetime-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_chat_lifetime_gui.mjs

# Logical renderer mounts execute without browser globals; DOM peers stay real.
test-editor-renderer-boundaries: build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src tests/test_editor_renderer_boundaries.nim
    {{rq}} nim js -d:nodejs --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:tests/test_editor_renderer_boundaries.js tests/test_editor_renderer_boundaries.nim
    python3 tools/run_nim_js_test.py tests/test_editor_renderer_boundaries.js

editor-renderer-boundaries-build: build-tailwind
    mkdir -p build/editor-renderer-boundaries
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-renderer-boundaries/editor.js tests/helpers/editor_renderer_boundary_browser.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-renderer-boundaries/editor.js

test-editor-renderer-boundaries-gui: _require-dev-chromium node-deps editor-renderer-boundaries-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_renderer_boundary_gui.mjs

# Current full shell logical controls: native and strict executed Node JS.
test-editor-shell-current: build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    {{rq}} nim c -r --out:build/test_editor_shell_views tests/test_editor_shell_views.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_shell_views.js tests/test_editor_shell_views.nim
    python3 tools/run_nim_js_test.py build/test_editor_shell_views.js
    {{rq}} nim c -r --out:build/test_editor_shell_controls tests/test_editor_shell_controls.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_shell_controls.js tests/test_editor_shell_controls.nim
    python3 tools/run_nim_js_test.py build/test_editor_shell_controls.js

editor-preview-mount-build: build-tailwind
    mkdir -p build/editor-preview-mount
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-preview-mount/editor.js tests/helpers/editor_preview_mount_browser.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" --check build/editor-preview-mount/editor.js

test-editor-preview-mount-gui: _require-dev-chromium node-deps editor-preview-mount-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_preview_mount_gui.mjs
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_page_preview_mount_gui.mjs

# Requested-document ownership on real reactive roots; strict Node execution.
# The late-load test drives a stand-in frame's load events in Node.
test-editor-preview-mount: build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    {{rq}} nim c -r --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/test_editor_preview_mount tests/test_editor_preview_mount.nim
    # The same under AddressSanitizer (flags as test-asan-compact-choice): a
    # pending mount that runs from its own slot must keep what it captured
    # until it returns. ORC checks leaks too; ARC does not, since it has no
    # cycle collector (see the close-pending lines in test-c).
    {{rq}} nim c --hints:off --mm:orc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address --passL:-static-libasan --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src --out:build/tests/test_editor_preview_mount_asan_orc tests/test_editor_preview_mount.nim && ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=suppressions=tests/asan/lsan.supp {{rq}} build/tests/test_editor_preview_mount_asan_orc
    {{rq}} nim c --hints:off --mm:arc -d:useMalloc --debugger:native --passC:-fsanitize=address --passC:-fno-omit-frame-pointer --passL:-fsanitize=address --passL:-static-libasan --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src --out:build/tests/test_editor_preview_mount_asan_arc tests/test_editor_preview_mount.nim && ASAN_OPTIONS=detect_leaks=0:halt_on_error=1 {{rq}} build/tests/test_editor_preview_mount_asan_arc
    {{rq}} nim js -d:nodejs --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/test_editor_preview_mount.js tests/test_editor_preview_mount.nim
    python3 tools/run_nim_js_test.py build/test_editor_preview_mount.js
    {{rq}} nim js -d:nodejs --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/test_editor_preview_mount_late_load.js tests/test_editor_preview_mount_late_load.nim
    python3 tools/run_nim_js_test.py build/test_editor_preview_mount_late_load.js

# Full committed inspector closure; every prerequisite owning entry remains.
test-editor-inspector: test-editor-shell-current test-editor-inspector-native-source test-editor-c2 test-editor-c3 test-editor-c4a test-editor-flex-metadata test-editor-source-labels test-editor-source-labels-gui test-editor-chat-lifetime-headless test-editor-chat-lifetime-gui test-editor-renderer-boundaries test-editor-renderer-boundaries-gui test-editor-preview-mount test-editor-preview-mount-gui test-editor-source-metadata
    #!/usr/bin/env bash
    set -euo pipefail
    for stem in test_editor_source_markup test_editor_source_style_bindings test_editor_control_routes; do
      {{rq}} nim c -r --out:build/$stem tests/$stem.nim
    done
    {{rq}} nim js -d:nodejs --out:build/test_editor_source_markup.js tests/test_editor_source_markup.nim
    python3 tools/run_nim_js_test.py build/test_editor_source_markup.js

# Real native guarded-source transactions and disposable compiled GRIP provider.
test-editor-inspector-native-source: _require-dev-chromium node-deps isonim-review-build build-tailwind
    #!/usr/bin/env bash
    set -euo pipefail
    export PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}"
    python3 tests/test_editor_inspector_source.py
    python3 tests/test_editor_source_style_provider.py
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_source_bindings_gui.mjs

# Finite Selection Colors key admission and native bind/unlink/compiler matrix.
# Separate180s entry preserves the original bindings and compounds bounds.
test-editor-selection-keys-headless: build-tailwind
    {{rq}} nim c -r --out:build/test_editor_section_selection_colors tests/test_editor_section_selection_colors.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_section_selection_colors.js tests/test_editor_section_selection_colors.nim
    python3 tools/run_nim_js_test.py build/test_editor_section_selection_colors.js

test-editor-selection-keys: _require-dev-chromium node-deps test-editor-selection-keys-headless isonim-review-build
    {{rq}} timeout --signal=TERM --kill-after=15s 180s "${ISONIM_SCENARIO_NODE:-node}" tests/test_editor_selection_keys_gui.mjs

# Structural IDs and compiler manifest parity, both real backends.
manifest-check: build-tailwind
    {{rq}} bash tools/check_manifest.sh
    {{rq}} bash tools/check_experiments.sh --manifest-only

test-experiments: build-tailwind
    {{rq}} nim c -r --out:build/test_export_permutations tests/test_export_permutations.nim
    {{rq}} nim c -r -d:isServer -d:isNginxTest --out:build/test_experiment_ssr tests/test_experiment_ssr.nim
    {{rq}} bash tools/check_experiments.sh

# Exported HTML JavaScript and canonical links through real HTTP + Chromium.
test-export-permutations-browser:
    {{rq}} nim c -r -d:exportPermutationBrowser --out:build/test_export_permutations_browser tests/test_export_permutations.nim

test-experiment-mutants: build-tailwind
    {{rq}} node tools/test_experiment_mutants.mjs

test-ssr-large-parts-browser: browser-test-deps
    {{rq}} nim js --out:build/tests/test_ssr_large_parts.browser.js tests/test_ssr_large_parts.nim
    {{rq}} node tests/test_ssr_large_parts_browser.mjs

test-stable-ids: manifest-check
    {{rq}} nim c -r --out:build/test_iid_stability tests/test_iid_stability.nim
    {{rq}} nim c -r --out:build/test_iid_instances tests/test_iid_instances.nim
    {{rq}} nim c -r -d:isonimStableIds --out:build/test_iid_keyed tests/test_iid_keyed.nim
    {{rq}} node tests/test_iid_browser.mjs

test-stable-id-mutants: build-tailwind
    {{rq}} node tools/test_iid_mutants.mjs

# Platform boundaries include real layout and networking under Chromium.
test-nondet: test-scripted-rpc-body test-http-response test-http-response-mutants test-replay-ssr-guard
    python3 tests/test_core_layering.py
    {{rq}} nim c -r --out:build/test_nondet_default tests/test_nondet_default.nim
    {{rq}} nim js --out:build/test_nondet_default.js tests/test_nondet_default.nim
    python3 tools/run_nim_js_test.py build/test_nondet_default.js
    python3 tools/test_nondet_mutants.py
    python3 tools/test_rectangle_mutant.py
    python3 tools/test_environment_iana.py
    python3 tools/test_environment_metadata.py
    python3 tools/test_boot_date_observation.py
    python3 tools/test_nondet_bridge.py
    python3 tools/test_replay_reads.py
    {{rq}} nim c -r tests/test_nondet_seams.nim
    {{rq}} nim js tests/test_nondet_seams.nim
    python3 tools/run_nim_js_test.py tests/test_nondet_seams.js
    {{rq}} nim js --out:build/nondet_partial_window_boot.js tests/fixtures/nondet_partial_window_boot.nim
    {{rq}} "${ISONIM_SCENARIO_NODE:-node}" tests/test_nondet_partial_window.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} node tests/test_nondet_browser.mjs
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" python3 tests/test_storage_observation_mutation.py
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" python3 tests/test_frame_observation_mutation.py
    python3 tools/test_history_observation.py

# Production browser adapter composition, retained chats and control bridge.
test-editor-workspace-adapters-gui: node-deps editor-build
    mkdir -p build/editor-workspace-adapters
    {{rq}} nim js --path:src --path:. --path:../nim-everywhere/src --path:../isonim-render-serve/src --path:../nim-acp/src --path:../nim-agent-harbor/src --path:../nim-agents/src -o:build/editor-workspace-adapters/editor.js tests/helpers/editor_workspace_adapters_browser.nim
    cp src/isonim/editor/index.html build/editor-workspace-adapters/index.html
    cp build/editor/fabric.min.js build/editor-workspace-adapters/
    cp build/editor/paper-core.min.js build/editor/svgo.browser.js build/editor-workspace-adapters/
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} node tests/test_editor_workspace_adapters_gui.mjs

# Doc comments of the reactive core's learn-first modules (async values,
# streams, ViewModels, owners, error routing, the flush): every exported
# symbol and field documented, nim doc clean on C and JS, and no internal
# document named. The self-test shows each rule rejects a mutation.
check-design-notes:
    {{rq}} nim r --hints:off tools/check_design_notes.nim
    {{rq}} nim r --hints:off tools/check_design_notes.nim --self-test

# No tracked file names a project-management repository (a name ending in
# `-pm`, any case): this repository is public, so a comment or test states the
# requirement it guards in the code's own terms. The self-test also checks
# this checkout.
lint-pm-names:
    python3 tools/test_lint_pm_names.py
    python3 tools/lint_pm_names.py

# Include additional site src/ roots with tools/lint_nondet.py directly.
lint-nondet:
    python3 tools/test_lint_nondet.py
    python3 tools/test_lint_nondet_checkout_name.py
    python3 tools/lint_nondet.py --allowlist tools/nondet_allowlist.json src ../nim-everywhere/src

test-strict-nondet:
    {{rq}} bash tools/check_strict_nondet.sh

# Optional editor preference persistence, including real Chromium denial paths.
test-editor-nondet-storage:
    {{rq}} nim c -r --out:build/test_editor_nondet_storage tests/test_editor_nondet_storage.nim
    {{rq}} nim js -d:nodejs --out:build/test_editor_nondet_storage.js tests/test_editor_nondet_storage.nim
    python3 tools/run_nim_js_test.py build/test_editor_nondet_storage.js
    {{rq}} nim js --out:build/editor_storage_browser_fixture.js tests/editor_storage_browser_fixture.nim
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" {{rq}} node tools/check_editor_storage_browser.cjs
# Shared SSR/client event registration and privacy against actual Chromium.
test-listen: build-tailwind
    {{rq}} bash tools/check_listen.sh

# Parent lifecycle owns both SSR adoption and fallback-render roots.
test-hydration-owner: build-tailwind
    {{rq}} bash tools/check_hydration_owner.sh

# Optional signal checkpoints: real native/JS graph, actual Chromium, mutations.
test-signal-checkpoints minimum_available_mib="0" minimum_free_mib="0":
    nim c -r -d:isonimRecordable tests/test_signal_checkpoints.nim
    nim c -r --mm:arc -d:isonimRecordable --out:build/checkpoints_arc tests/test_signal_checkpoints.nim
    nim js -d:isonimRecordable -d:isonimStrictNondet --out:build/test_signal_checkpoints.js tests/test_signal_checkpoints.nim
    python3 tools/run_nim_js_test.py build/test_signal_checkpoints.js
    nim js -d:isonimRecordable -d:isonimStrictNondet --out:build/checkpoints_browser.js tests/fixtures/checkpoints_browser.nim
    PLAYWRIGHT_CHROMIUM_EXECUTABLE="${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-$(command -v chromium)}" node tests/test_signal_checkpoints_browser.mjs
    python3 tools/test_signal_checkpoint_mutants.py --minimum-available-mib {{minimum_available_mib}} --minimum-free-mib {{minimum_free_mib}}

# Exact ordinary-bundle comparison against the checkpoint foundation's parent.
verify_xr_m5_zero_cost_default parent="d2193dc4935039f5faa0836e0a26eed9e15f1a72":
    bash tools/verify_signal_checkpoints_zero_cost.sh {{parent}}

# The shared prose contract, independently selectable on both targets.
test-content-prose:
    {{rq}} nim c -r --out:build/tests/test_content_prose --nimcache:build/nimcache/test_content_prose tests/test_content_prose.nim
    {{rq}} nim js -r --out:build/tests/test_content_prose.js --nimcache:build/nimcache/test_content_prose_js tests/test_content_prose.nim

# Negative control: restore the original code-span logic in an isolated copy.
test-content-prose-mutation:
    {{rq}} bash tests/test_content_prose_mutation.sh

# Build-time highlighting: real languages, rendering and token palettes on C/JS.
test-content-highlight:
    {{rq}} nim c -r --out:build/tests/test_highlight_langs tests/test_highlight_langs.nim
    {{rq}} nim js -r --out:build/tests/test_highlight_langs.js tests/test_highlight_langs.nim
    {{rq}} nim c -r --out:build/tests/test_content_code tests/test_content_code.nim
    {{rq}} nim js -r --out:build/tests/test_content_code.js tests/test_content_code.nim
    {{rq}} nim c -r --out:build/tests/test_content_highlight_theme tests/test_content_highlight_theme.nim
    {{rq}} nim js -r --out:build/tests/test_content_highlight_theme.js tests/test_content_highlight_theme.nim

# Chromium must be installed (or PLAYWRIGHT_CHROMIUM_EXECUTABLE supplied).
test-content-highlight-browser:
    {{rq}} nim c --out:build/tests/render_highlight_fixture tests/render_highlight_fixture.nim
    build/tests/render_highlight_fixture build/tests/highlight.html
    {{rq}} node --experimental-websocket tests/test_content_highlight_browser.mjs build/tests/highlight.html
    {{rq}} node tests/test_content_highlight_browser_failures.mjs build/tests/highlight.html

# Falsifying controls run real suites against copied production-source mutants.
test-content-highlight-mutation:
    {{rq}} bash tests/test_content_highlight_mutation.sh

# Optional native adapters (KaTeX, D2, Graphviz, libvips, resvg): Nix
# supplies paths; missing configuration fails.
test-content-tools:
    nix develop .#content-tools --command {{rq}} nim c -r --out:build/tests/test_content_math tests/test_content_math.nim
    nix develop .#content-tools --command {{rq}} nim c -r --out:build/tests/test_content_diagrams tests/test_content_diagrams.nim
    nix develop .#content-tools --command {{rq}} nim c -r --out:build/tests/test_static_image_variants --nimcache:build/nimcache/test_static_image_variants tests/test_static_image_variants.nim
    nix develop .#content-tools --command {{rq}} nim c -r --out:build/tests/test_static_ogimage_render --nimcache:build/nimcache/test_static_ogimage_render tests/test_static_ogimage_render.nim

test-content-tools-mutation:
    nix develop .#content-tools --command python3 tests/test_content_tools_mutation.py

# Actual public no-body GET and direct empty/non-empty scripted RPC controls.
test-scripted-rpc-body:
    {{rq}} nim js --out:build/scripted_rpc_body_fixture.js tests/scripted_rpc_body_fixture.nim
    {{rq}} node tests/test_scripted_rpc_body.mjs
    {{rq}} nim js -d:isonimRecordable --out:build/scripted_rpc_body_fixture_recordable.js tests/scripted_rpc_body_fixture.nim
    SCRIPTED_RPC_BODY_FIXTURE=build/scripted_rpc_body_fixture_recordable.js {{rq}} node tests/test_scripted_rpc_body.mjs
    {{rq}} node tests/test_scripted_rpc_body_mutation.mjs

# Real generated Nim HTTP/RPC buffered facades and native browser response.
test-http-response:
    {{rq}} nim js --out:build/http_response_fixture.js tests/http_response_fixture.nim
    {{rq}} node tests/test_http_response_browser.mjs
    {{rq}} nim js -d:isonimRecordable --out:build/http_response_fixture_recordable.js tests/http_response_fixture.nim
    HTTP_RESPONSE_FIXTURE=build/http_response_fixture_recordable.js {{rq}} node tests/test_http_response_browser.mjs

test-http-response-mutants:
    {{rq}} node tests/test_http_response_mutations.mjs

# Explicit recorder-library integration; missing CT_ARTIFACT is an error.
test-environment-owner:
    python3 tools/test_environment_metadata.py --owner

# Strict same-instance clock metadata integration with the real owner codec.
test-boot-date-owner:
    python3 tools/test_boot_date_observation.py --owner

# Explicit owner Recorder/runtime/cursor integration; missing artifact is fatal.
test-nondet-bridge-owner:
    python3 tools/test_nondet_bridge_owner.py

# Explicit mandatory owner-artifact acceptance gate for the internal read backend.
# Ordinary test-nondet remains artifact/history-free.
test-replay-reads-owner: test-replay-ssr-guard
    python3 tools/test_listener_delivery_owner.py
    python3 tools/test_replay_reads_owner.py
    python3 tools/test_replay_viewport_owner.py
    python3 tools/test_replay_media_owner.py
    python3 tools/test_replay_measure_owner.py
    python3 tools/test_replay_wall_owner.py
    python3 tools/test_replay_timers_owner.py
    python3 tools/test_replay_frames_owner.py
    python3 tools/test_replay_navigation_owner.py
    python3 tools/test_replay_storage_output_owner.py
    python3 tools/test_replay_scheduler_owner.py
    python3 tools/test_record_media_owner.py
    python3 tools/test_record_measure_owner.py
    python3 tools/test_record_timers_owner.py
    python3 tools/test_record_frames_owner.py
    python3 tools/test_record_storage_owner.py
    python3 tools/test_record_history_owner.py
    python3 tools/test_record_upload_owner.py
    python3 tools/test_record_http_owner.py

# Artifact-free ordinary/recordable SSR byte fidelity and private-guard inverse.
test-replay-ssr-guard:
    python3 tools/test_replay_ssr_guard.py

# Deliberate private stable-IID geometry preparation; real owner is mandatory.
test-replay-measure-owner:
    python3 tools/test_replay_measure_owner.py

# Deliberate private wall clock preparation; real owner is mandatory.
test-replay-wall-owner:
    python3 tools/test_replay_wall_owner.py

# Deliberate private Record primitives, strict owner codec and public Replay.
test-record-clocks-owner:
    python3 tools/test_record_clocks_owner.py

# Deliberate private timeout preparation; real owner is mandatory.
test-replay-timers-owner:
    python3 tools/test_replay_timers_owner.py

# Deliberate private delivered-frame preparation; real owner is mandatory.
test-replay-frames-owner:
    python3 tools/test_replay_frames_owner.py

# Explicit private native navigation/actual-owner preparation gate.
test-replay-navigation-owner:
    python3 tools/test_replay_navigation_owner.py

# Explicit native storage output/actual-owner preparation gate.
test-replay-storage-output-owner:
    python3 tools/test_replay_storage_output_owner.py

# Explicit actual queue/checked owner Clock2 preparation gate.
test-replay-scheduler-owner:
    python3 tools/test_replay_scheduler_owner.py

# Native HTTP composition preserves historical Chromium outcomes/Promise turns.
test-ne-http-projection:
    cd ../nim-everywhere && {{rq}} nim js -d:extractedHttpComposition --path:src tests/http_projection_fixture.nim
    {{rq}} node tests/test_ne_http_projection_browser.mjs
    cd ../nim-everywhere && {{rq}} node tests/test_http_projection_mutations.mjs --browser

# Fixed RPC helpers retain native construction, projection and settlement timing.
test-rpc-projection:
    {{rq}} nim js -d:extractedRpcComposition --out:build/rpc_projection_fixture.js tests/rpc_projection_fixture.nim
    {{rq}} node tests/test_rpc_projection.mjs
    {{rq}} node tests/test_rpc_projection_browser.mjs
    {{rq}} node tests/test_rpc_network_browser.mjs
    python3 tools/check_rpc_raw_effects.py
    {{rq}} node tests/test_rpc_projection_mutations.mjs

# Fixed private media originals; actual owner/strict reader/public Replay.
test-record-media-owner:
    python3 tools/test_record_media_owner.py

# Fixed private viewport originals; actual owner/strict reader/public Replay.
test-record-layout-owner:
    python3 tools/test_record_layout_owner.py

# Two real owner runs must compile changed non-leaf inputs and retain both runs.
test-record-layout-freshness:
    python3 tools/test_record_layout_freshness.py

# Previously registered native callbacks refuse before unsupported private reads.
test-listener-delivery-owner:
    python3 tools/test_listener_delivery_owner.py

# Fixed native registered-IID measurement; strict codec and public Replay.
test-record-measure-owner:
    python3 tools/test_record_measure_owner.py

# Fixed captured-native one-shot preparation and actual public owner Replay.
test-record-timers-owner:
    python3 tools/test_record_timers_owner.py

# Fixed captured-native frame timestamps and actual public owner Replay.
test-record-frames-owner:
    python3 tools/test_record_frames_owner.py

# Deliberate private typed native storage preparation; real owner is mandatory.
test-record-storage-owner:
    python3 tools/test_record_storage_owner.py

# Captured native History and ordinary typed observation through actual owner.
test-record-history-owner:
    python3 tools/test_record_history_owner.py

# Explicit public UI metadata across native/web/SSR, including real Chromium.
test-public-directive *args:
    python3 tools/test_public_directive.py {{args}}

# Private actual-owner upload bridge; requires the supported owner artifact.
test-record-upload-owner:
    python3 tools/test_record_upload_owner.py

# Fixed private Record HTTP/RPC preparation; installed owner artifact required.
test-record-http-owner:
    python3 tools/test_record_http_owner.py

# Fixed private Replay HTTP/RPC preparation; installed owner artifact required.
test-replay-http-owner:
    python3 tools/test_replay_http_owner.py

# Installed-owner private application tripwires; no generic installer/startup.
test-record-refusals-owner:
    python3 tools/test_record_refusals_owner.py

# Explicit private renderer metadata, with real native and SSR browser controls.
test-client-creation-ordinals:
    python3 tools/test_client_creation_ordinals.py

# USED renderer/Link output stays identical when creation metadata is unused.
test-client-creation-used-ordinary: build-tailwind
    python3 tools/test_client_creation_used_ordinary.py

# Explicit typed renderer/context and shared-source Link, using native Chromium.
test-client-routing: node-deps
    python3 tools/test_client_routing.py

# Effects, native omission and exact dormant ordinary output.
test-client-routing-contract:
    python3 tools/test_client_routing_contract.py

# Fixed entry/source/output admission and genuine refusal inverses.
test-client-routing-admission: node-deps
    python3 tools/test_client_routing_admission.py

# Actual production branded app, real DOM input/lifetime and source inverses.
test-branded-task-app: build-tailwind
    python3 tools/test_branded_task_app.py

# Separate hard intended-appearance oracle; never swallowed into a green suite.
test-branded-task-app-style: build-tailwind
    python3 tools/test_branded_task_app.py --style

# Explicit private full-component lifecycle qualification; no recording activation.
test-client-routing-task-lifecycle: build-tailwind
    python3 tools/test_client_routing_task_lifecycle.py

# Explicit private live target preparation; no automatic recording activation.
test-client-target-resolver: build-tailwind
    python3 tools/test_client_target_resolver.py

# Same production weak listener map; actual Chromium and compiler inverses.
test-registered-handler:
    python3 tools/test_registered_handler.py

# The original qualification (1d642b52 against 239e39fe), from Git objects.
test-registered-handler-historical:
    python3 tools/test_registered_handler.py --historical

# Private actual-owner document loading; real parser/resource/upload boundaries.
test-record-document-progress-owner:
    python3 tools/test_record_document_progress_owner.py

# Real helper/process bookkeeping coverage; no compiler/browser qualification.
test-record-env-resume:
    python3 -I -B tests/test_record_env_resume.py

# Pure frozen boot/experiment projection through the actual Recorder and codec.
test-record-env-owner: build-tailwind
    python3 tools/test_record_env_owner.py

# Explicit infrastructure-only and correction scopes; the owner target stays full.
test-record-env-native-provenance:
    python3 tools/test_record_env_owner.py --native-provenance-control

test-record-env-focused-corrections:
    python3 tools/test_record_env_owner.py --focused-corrections

# Owned existing scalar listener observation; real native events and lease lifetimes.
test-listener-observer-owner:
    python3 tools/test_listener_observer_owner.py

# Opt-in passive outer-flush observation: real graphs, omission and strict inverses.
test-internal-flush-observation minimum_available_mib="0" minimum_free_mib="0":
    python3 tools/test_internal_flush_observation.py --minimum-available-mib {{minimum_available_mib}} --minimum-free-mib {{minimum_free_mib}}

# The gate for the `{{rq}}` bridge: each bridged recipe it runs (`test-c`,
# `test-js` and their prerequisites, and recipes that reach `npx` and
# `nim js`) takes a lease for every heavy command, and two sessions at once
# stay inside one budget (`tests/test_runquota_bridge.sh`, with stand-in
# tools and a private RunQuota daemon); then the same run with `{{rq}}`
# stripped from the Justfile, which must fail. Needs `runquota` with the
# `run` verb and `runquotad` on PATH (or in RUNQUOTA_BIN_DIR).
test-runquota-bridge:
    bash tests/test_runquota_bridge.sh --require
    bash tests/test_runquota_bridge.sh --require --mutate-drop-bridge
