## Reprobuild project file for isonim.
##
## **Typed-Cross-Project-Deps rollout — the keystone Nim CONSUMER of the
## isonim ecosystem (SC-11 develop-mode from-source sibling consumption).**
## ``isonim`` is the isomorphic reactive UI framework: its ``src/`` reactive
## core / DSL / SSR / routing tree is a Linux leaf, but the *editor* subtree
## (``src/isonim/editor/*``) imports FOUR landed workspace Nim libraries
## directly at build time (plus a fifth, ``nim_agent_harbor``, pulled in
## transitively — see the fifth bullet):
##
##   * ``isonim_render_serve`` — ``src/isonim/editor/preview_canvas.nim``,
##     ``streaming_preview.nim``, ``design_review/bridge_client.nim``
##     (``import isonim_render_serve`` + ``/ws_frame`` + ``/packet``).
##     Producer: ``isonim-render-serve/repro.nim`` → ``library
##     isonim_render_serve``.
##   * ``nim_acp`` — ``src/isonim/editor/agent_context.nim`` +
##     ``design_review/agent_routes.nim`` (``import nim_acp``). Producer:
##     ``nim-acp/repro.nim`` → ``library nim_acp``.
##   * ``nim_agents`` — ``src/isonim/editor/agent_harbor.nim`` +
##     ``design_review/agent_routes.nim`` (``import nim_agents``). Producer:
##     ``nim-agents/repro.nim`` → ``library nim_agents``.
##   * ``nim_everywhere`` — the cross-target platform seams consumed
##     pervasively (``src/isonim/editor/agent_context.nim`` and the async /
##     time / http facade the reactive core + SSR pull in). Producer:
##     ``nim-everywhere/repro.nim`` → ``library nim_everywhere``.
##   * ``nim_agent_harbor`` — NOT imported by isonim directly, but required
##     TRANSITIVELY: ``nim_agents`` ``import``s + re-``export``s it
##     (``nim-agents/src/nim_agents.nim`` + ``.../client.nim`` reference
##     ``nim_agent_harbor.HarborContentBlock``), so every edge that imports
##     ``nim_agents`` needs ``nim_agent_harbor`` on ``--path:`` too — dropping
##     the ``uses:`` edge makes ``nim_agents`` fail to compile with ``cannot
##     open file: nim_agent_harbor``. Producer:
##     ``nim-agent-harbor/repro.nim`` → ``library nim_agent_harbor``.
##
## The repo's own ``tests/config.nims`` resolves these with hand-maintained
## ``--path:../../nim-*/src`` / ``--path:../../isonim-render-serve/src``
## flags (and the ``Justfile`` recipes repeat them inline). This recipe
## expresses those six sibling dependencies the reprobuild-native way
## instead: ``uses: "<sibling>"`` names each PRODUCER project by its
## workspace directory name; reprobuild builds each from source (its
## ``library`` edge) and threads its ``src/`` root onto THIS repo's
## ``nim c --path:`` via the SC-11 ``nimPathDirs`` aux channel
## (Cross-Repo-Source-Consumption.md §4.2a) — replacing the hardcoded
## ``../../nim-*/src`` literals. Editing a sibling's ``src/`` invalidates +
## rebuilds this repo's affected test compiles (the reused SC-4 fold).
##
## All six siblings are in the rollout's AVAILABLE set (each ships a landed
## ``repro.nim`` with a ``library`` export), so this is proper SC-11
## develop-mode consumption — NOT a SKIP and NOT a hardcoded path.
##
## A Mode 1 / Mode 3 hybrid (per
## ``reprobuild-specs/Three-Mode-Convention-System.md``) modelled on the
## canonical Nim-consumer recipes ``nim-agents/repro.nim`` (four-sibling
## consumer) and ``nim-agent-harbor/repro.nim`` (single-sibling consumer):
##
## * Declares the toolchain floor via ``uses:`` (``nim`` + ``gcc``, or ``clang`` on macOS) plus the
##   six sibling ``uses:`` edges. Mirrors the nimble file's
##   ``requires "nim >= 2.0.0"``.
## * Declares ``library isonim`` — the importable umbrella
##   (``src/isonim.nim``) so the downstream isonim renderer repos
##   (isonim-tui / isonim-freya / isonim-gpui / isonim-android /
##   isonim-cocoa / ngx-isonim / isonim-examples) can consume it with
##   ``uses: "isonim"``. The exported path is ``src`` (convention default).
## * Emits, per HEADLESS-runnable test file under ``tests/``, a BUILD edge
##   (``buildNimUnittest.build``) that compiles ``build/test-bin/<stem>`` and
##   an EXECUTE edge (``edge.testBinary.run``) that runs it — the two-edge
##   test template from ``reprobuild-specs/Package-Model.md`` §"The test
##   template". BUILD halves collect into ``test-builds``; EXECUTE halves
##   into ``test`` so ``repro build test`` / ``repro test`` materialise the
##   runnable closure (each execute edge transitively depends on its build
##   edge).
##
## **Third-party / vendored deps (NOT ``uses:``).** The repo's non-SC-11
## dependencies are threaded via the edge ``paths:`` slot, mirroring exactly
## how ``tests/config.nims`` + the ``Justfile`` recipes resolve them — they
## are ordinary Nim source trees, not workspace ``library`` producers, so
## they are NOT ``uses:`` edges:
##
##   * Vendored under ``isonim/vendor/`` (on ``--path`` per ``config.nims``):
##     ``vendor/chronicles`` (the house logger; ``requires`` in the nimble
##     file), ``vendor/serialization``, ``vendor/json_serialization``,
##     ``vendor/db_connector/src`` (the moved-out-of-std ``db_postgres``).
##   * Workspace sibling source trees that are NOT SC-11 library producers
##     (no ``repro.nim``): ``../nim-faststreams`` (the nimble ``requires
##     "faststreams"`` dep) and ``../nim-stew``. Resolved by ``--path`` just
##     like ``config.nims`` does (its ``../../nim-faststreams`` becomes
##     ``../nim-faststreams`` from this repo root). If/when those land a
##     ``repro.nim`` with a ``library`` export they can be promoted to
##     ``uses:`` edges.
##
## **Chronicles defines.** ``config.nims`` sets ``-d:nimOldCaseObjects``
## and the three ``chronicles_*`` knobs
## (``chronicles_sinks=textlines[stderr]``, ``chronicles_runtime_filtering=on``,
## ``chronicles_log_level=TRACE``) on every compile. The engine build is
## hermetic (it does NOT read the repo's ``config.nims`` — the compile is
## driven by the explicit ``nim c`` argv the wrapper records), so every BUILD
## edge below passes those defines explicitly via the ``defines:`` slot to
## reproduce the repo's own compile.
##
## **C + JS back-end corpus.** The engine's ``nim.c`` typed-tool models the
## ``nim c`` (native / C back-end) compile; the ``nim.js`` typed-tool models
## the ``nim js`` (JavaScript back-end) compile, run under ``node`` (set (A),
## FUP-E2, below). The repo's Playwright browser (``.mjs`` / real-DOM) suites
## remain a separate surface neither edge can model. Every native edge
## compiles + runs to exit 0 under ``nim c``; every JS edge compiles under
## ``nim js`` + runs to exit 0 under ``node`` — both verified headless.
##
## ==========================================================================
## Test sets: JS-backend PROVISIONED (A); others documented-deferred (B/C)
## ==========================================================================
##
## (A) **JS-backend tests — PROVISIONED HEADLESS (FUP-E2) and RE-INCLUDED.**
##     Previously deferred wholesale ("the ``nim.c`` edge cannot model the JS
##     back-end"). Now modelled the reprobuild-native way: a ``nim.js`` BUILD
##     edge compiles each to ``build/js-test/<stem>.js`` and a ``node``
##     EXECUTE edge runs the emitted JS under node (keyed on exit status — Nim
##     ``unittest`` exits non-zero on failure). The runner is provisioned from
##     the flake dev shell: ``node`` (declared in ``uses:``) + ``nim js``
##     (the already-declared ``nim``). The re-included set is the repo's own
##     ``Justfile`` ``test-js`` list + the ``{.error.}``-headed
##     ``test_custom_elements`` (see ``isonimJsTestSpecs``); each is folded
##     into the ``test`` target AND a dedicated ``js-test`` target, verified
##     GREEN headless via ``repro build js-test`` under the automatic monitor
##     (43 actions asSucceeded, exit=0 — 1 tailwind extract + 21 ``nim js``
##     compiles + 21 node runs).
##
##     **Compile-time prerequisite (provisioned):** Utility-class suites need
##     the actual ``build/tailwind-styles.json``. The loader's optional default
##     map permits plain consumers but cannot supply utility styles. Modelled
##     as an ``isonim.tailwind_extract`` ``node`` BUILD edge
##     (``node tools/tailwind-extract.mjs`` → the real Tailwind v4 CLI) that
##     the provisioned JS compiles depend on; node_modules
##     (``@tailwindcss/cli``) is a bootstrap prerequisite the same way the
##     flake toolchain is (``just build-tailwind`` runs ``[ -d node_modules ]
##     || yarn install`` first; the extract itself is then offline).
##
##     STILL DEFERRED (documented, reproduced — NOT weakened, NOT re-included):
##       - ``tests/test_app_e2e.nim`` — pre-existing product bug: a non-void
##         trailing expression (``appendChild(section, ul): Node``) inside a
##         ``createRenderEffect do:`` block → compile-time ``type mismatch``
##         under the repo's OWN ``nim js`` (``:522``); provisioning-independent.
##       (FUP-J RE-INCLUDED: ``tests/test_editor_public_browser_imports.nim``
##       is no longer deferred. It was blocked by the same set-(C)
##       ``agent_harbor.nim(109)`` enum-skew product bug; the FUP-J fix to
##       ``agent_harbor.nim`` makes it compile clean on the JS back-end. As a
##       ``nim js`` COMPILE-ONLY recipe entry (``-o:`` without ``-r``) it is
##       modelled as a BUILD-only edge — see ``isonimJsCompileOnlySpecs``.)
##       - **Real browser / DOM** (un-runnable under headless node): the HMR
##         fixtures (``test_hmr*.nim`` build to JS bundles for Playwright), the
##         ``poc_datatable_host`` / ``poc_terminal_host`` browser hosts, and
##         the ``tests/*.mjs`` Playwright gallery/editor-chat suites — these
##         need a real browser/DOM, not a node runtime.
##
## (B) **Design-review external-service suite — PROVISIONED HEADLESS
##     (FUP-E1) and RE-INCLUDED.** Previously deferred wholesale as
##     "genuinely un-provisionable headless"; that claim is now falsified.
##     All three services come up headless with no display and no external
##     network, so the corpus is re-included as ``isonimDesignReviewSpecs``:
##       - **PostgreSQL** via the REV-M3 ``PgFixture``
##         (``tests/helpers/design_review_pg_fixture.nim``): an ephemeral
##         ``initdb`` cluster on a loopback port, migrations applied, torn
##         down per test. ``initdb``/``postgres``/``psql``/``pg_isready``/
##         ``createdb``/``pg_dump`` are on ``PATH`` from the flake dev shell
##         (``flake.nix`` ``postgresql_16``); ``process-compose`` boots the
##         same cluster for ``e2e_design_review_pg_process_compose``.
##       - the **render-serve bridge** via the in-process ``FakeBridge`` —
##         a real RFC-6455 ``Sec-WebSocket-Accept`` handshake +
##         ``isonim_render_serve/{packet,ws_frame,bridge}`` framing — so the
##         capture pipeline runs against a real ``ws://127.0.0.1:<port>``
##         endpoint with no external server.
##       - the **ACP agent** via ``tests/helpers/fake_acp_agent.nim`` — a
##         deterministic stdio JSON-RPC ACP server the daemon spawns through
##         ``ISONIM_ACP_AGENT_CMD`` (``NativeStdioAcpTransport``); no network,
##         no credentials.
##     The daemon/CLI/bench tests spawn three prerequisite tool binaries
##     (``build/bin/isonim-review``, ``build/bin/fake-acp-agent``,
##     ``build/bin/design_review_bench``); each is modelled as a BUILD edge
##     and wired to the execute edges via ``requiredBinaries`` (the
##     Bootstrap-And-Self-Build B3 channel), so the engine builds them first.
##     Every re-included design-review execute edge is routed through the
##     capacity-1 serial pool ``isonim.design-review-serial`` because each
##     spawns an ephemeral cluster + binds loopback ports (the fixture itself
##     warns that parallel files race on ports/PGDATA). The re-included set
##     was verified GREEN headless via the repo's own ``just
##     test-design-review-*`` recipes with the real services; ``repro build
##     test`` itself is not executed here because the ``repro`` binary is not
##     provisioned in this workspace (the same limitation recorded for
##     FUP-D), so these edges are modelled + recipe-verified, not
##     repro-executed.
##
##     STILL DEFERRED (documented, reproduced — NOT weakened):
##       - **Real remote ACP** (network + credentials):
##         ``e2e_design_review_chat_real_acp`` /
##         ``e2e_design_review_chat_real_codex_acp`` — ``skip()`` at runtime
##         unless ``claude-agent-acp``/``codex-acp`` + Anthropic/OpenAI creds
##         are present; un-exercisable on a headless, network-isolated host
##         (``codex-acp`` is on ``PATH`` from the flake, but no creds exist).
##       - **Real cross-repo backend binary**:
##         ``test_design_review_backend_launcher`` /
##         ``e2e_design_review_capture_web_real_bridge`` — each
##         ``require``s ``../isonim-examples/build/backends/
##         isonim-examples-web`` (hard-fails when absent); needs the sibling
##         isonim-examples web backend built, which is not staged here.
##       - **Browser / JS backend** (set A scope):
##         ``test_design_review_browser_agent_client_compiles`` (``nim js``)
##         + the ``tests/*.mjs`` Playwright gallery/editor-chat suites — a
##         separate backend the ``nim.c`` edge cannot model.
##       - the four **pre-existing broken files** listed in set (C), which
##         fail under the repo's own ``nim c -r`` on a clean tree — NOT a
##         provisioning gap.
##
## (B2) **Live-service editor tests — COMPILE-ONLY (BUILD edge kept, EXECUTE
##      edge deferred).** Three ``test-editor`` files COMPILE cleanly against
##      the SC-11 sibling library edges (so their BUILD edge is a genuine
##      compile-verification of the ``uses:`` edge) but cannot RUN headless in
##      the sandbox — they need a live service / sibling checkout the work-root
##      does not carry. They are emitted with their BUILD half ONLY (folded
##      into ``test-builds``); the EXECUTE half is deferred (documented), NOT
##      weakened:
##        - ``tests/test_editor_real_preview.nim`` — spawns the REAL
##          ``isonim-render-serve`` binary via ``startProcess`` and opens a
##          real WebSocket (``connect("127.0.0.1", Port(...))``) against its
##          bridge. Needs the bridge binary on PATH + live sockets — the same
##          live-bridge class as (B). Compile PROVES the
##          ``import isonim_render_serve`` SC-11 edge.
##        - ``tests/test_editor_streaming_preview.nim`` — likewise spawns the
##          real ``isonim-render-serve`` child + a real WebSocket handshake.
##          Compile PROVES the ``import isonim_render_serve/ws_frame`` SC-11
##          edge. (The pure-delta ``test_streaming_preview_element_tree_delta``
##          — no spawn — stays a FULL build+execute edge and passes.)
##        - ``tests/test_editor_release_gate.nim`` — a cross-repo RELEASE-GATE
##          meta-test: ``dirExists("../metacraft-web")`` hard-fails (by its own
##          design) when the sibling ``metacraft-web`` repo is not checked out
##          in the workspace (it is not here), and it ``readFile``s /
##          ``walkDirRec``s repo-relative paths (``docs/``, ``tests/``) that the
##          sandbox work-root does not stage. Compile-only.
##
## (C) **Pre-existing broken tests at HEAD — the FUP-J four are now FIXED +
##     RE-INCLUDED; the remainder stay deferred for OTHER reasons** (each
##     fails under the repo's OWN ``nim c -r`` on a clean tree — NOT
##     provisioning-blocked, NOT reprobuild-specific; NOT weakened here):
##       - **FUP-J product fix (RE-INCLUDED):**
##         ``tests/test_design_review_editor_agent_adapter_vm.nim`` reaches
##         ``src/isonim/editor/agent_harbor.nim``, whose ``applyAgentEvent``
##         ``case event.kind`` did NOT cover the ``aekMilestoneProgress`` /
##         ``aekWorkspaceReady`` variants that the LANDED ``nim_agents`` sibling
##         defines (``nim-agents/src/nim_agents/client.nim:52-53``) → compile
##         error ``agent_harbor.nim(109,3)`` "not all cases are covered". FIXED
##         by adding both case branches (progress → context note + loading;
##         workspace-ready → connected state + note) and qualifying the
##         now-ambiguous ``types.AgentFileDiff`` (the sibling grew a colliding
##         ``AgentFileDiff``). Re-included in ``isonimDesignReviewSpecs``.
##         ELH-M3 re-includes ``tests/test_editor_agent_harbor.nim`` as native
##         and JS build+execute edges: its three adapter/wire/ViewModel tests
##         pass on both backends, including neutral typed human input state.
##         ``tests/test_editor_viewmodels.nim`` remains deferred: the current
##         full native run has 73 passes and one pre-existing presentation-string
##         guard failure (``flex-`` / ``text-`` in unchanged ViewModel source).
##       - **FUP-J stale-assertion fix (RE-INCLUDED):**
##         ``tests/test_design_review_cli_init.nim`` hardcoded
##         ``countMigrations(f) == 8`` / "applied 8 migration(s)" /
##         ``after == 7|8`` but the repo ships NINE migrations
##         (``db/migrations/009_design_review_campaign_restart.sql``, CMP-M7).
##         Provisioning SUCCEEDS (postgres applies all 9); the product is
##         correct — the TEST expectations were bumped to 9. Re-included.
##       - **FUP-J stale-assertion fix (RE-INCLUDED):**
##         ``tests/test_migrated_chrome_briefs_parse.nim`` —
##         ``parsedBriefs.len == ExpectedSlugs.len`` failed: the migrated
##         chrome-brief corpus grew from 12 to 18 (``gallery-*`` + ``spec-pane-*``
##         added). The parser works; ``ExpectedSlugs`` was updated to the
##         current 18. Re-included.
##       - **FUP-J stale-assertion fix (RE-INCLUDED):**
##         ``tests/test_design_review_cli_campaign.nim`` — its three
##         ``inject_*`` subtests were CMP-M4-era and expected
##         inject-after-``start`` to SUCCEED (202 + an ``operator_injection``
##         note). CMP-M6/CMP-M7 made the campaign a single ACP turn whose
##         session is torn down (``dropSession`` + ``shutdownAndRelease``)
##         when the turn ends, and ``start --no-tail`` drains the SSE to that
##         ``end`` event before returning — so inject deterministically hits a
##         session-less campaign. The AUTHORITATIVE, documented CMP-M7 route
##         contract (``tests/test_design_review_campaign_routes.nim`` ::
##         ``test_inject_after_turn_end_returns_404`` /
##         ``test_inject_after_turn_end_does_not_record_event``) is: inject
##         after the single-turn teardown returns 404 ``no_active_session``
##         and records NO note ("be honest about session lifetime rather than
##         pretend at queueing"). The CMP-M4-era ``cli_campaign`` inject_*
##         assertions (expect success) are therefore STALE. Resolution: the
##         three subtests were updated to assert that same CMP-M7 outcome
##         end-to-end through the CLI (exit 5 / ``no_active_session`` in
##         stderr / no ``operator_injection`` note recorded), and renamed to
##         ``inject_after_turn_end_*_returns_404``. The product is UNCHANGED —
##         both the 202 (session live) and 404 (session gone) paths already
##         exist in ``campaign_routes.nim``; only the stale test expectations
##         moved to the current CMP-M7 contract. Re-included. (Exercising the
##         in-flight-inject success path is left to a future milestone: the
##         fake-ACP fixture exits too fast to hold a session open reliably.)
##       - **Same-root-cause (9-migration) stale assertions, FIXED alongside
##         cli_init (already in the DR set, RE-INCLUDED):**
##         ``tests/e2e_design_review_cli_init.nim`` (``count == 8`` → 9) and
##         ``tests/test_design_review_cli_db_health.nim`` (``schemaVersion == 8``
##         → 9, plus the "detects stale schema" case now injects a fake v10
##         beyond the shipped v9). FUP-E1 re-included both but only executed a
##         subset under repro, so their 9-migration staleness surfaced only under
##         this milestone's full cold ``repro build test``. Product correct; tests
##         bumped to the current state.
##       - **Concurrency race in multi-agent review — RESOLVED (FUP-N).**
##         ``tests/e2e_design_review_run_review.nim`` ::
##         ``e2e_concurrent_two_agent_reports_one_run`` spawns two ``run-review``
##         processes against one run and asserts BOTH record (2 reports). The
##         earlier flake was a genuine PRODUCT gap, not a test defect: whichever
##         agent finishes first transitions the run to ``complete``, after which
##         ``record_agent_report``'s guard rejected the second reviewer
##         (``run … in status complete not in allowed set``), so only one report
##         persisted. Fixed in migration 010
##         (``010_design_review_multi_agent_report.sql``) by adding the terminal
##         ``complete`` to ``record_agent_report``'s allowed-status set (and the
##         matching ``dispatchReview`` gate); ``complete`` stays terminal, no new
##         transition, the second report simply lands with its own audit event.
##         The test was already correct and is byte-identical to HEAD. Now 100%
##         over the review determinism loops; no longer a flake.
##       - ``tests/test_corner_cases.nim`` — a duplicate ``var sum`` in one
##         ``test`` block (lines 237 + 254) → "redefinition of 'sum'". Fails
##         under plain ``nim c`` too (it is in the ``Justfile`` ``test-c``
##         list, so ``just test-c`` is itself red at HEAD).
##     NOTE: ``test_flexbox`` was previously excluded here as "needs the
##     uninitialised ``src/isonim/layout/yoga`` C++ submodule". The submodule
##     being uninitialised was the defect, not a property of the test: nothing
##     in the repo ever provisioned it (no ``submodules:`` on
##     ``actions/checkout``, no setup recipe, README said only ``nimble
##     install``), and excluding its only consumer from every recipe is what
##     kept CI green over it. Provisioning now exists (``just setup``,
##     ``just check-submodules``, ``submodules: recursive`` in the workflows)
##     and ``test_flexbox`` compiles and passes, so it IS in ``test-c`` and
##     gets a normal edge pair.
##     Still out of the sanctioned scope: ``test_branded_ui`` (real API drift —
##     ``branded_ui.nim:212`` calls a two-arg ``textContent`` that no longer
##     exists) and ``test_faststreams_ssr`` (references the removed
##     ``renderToOutputStream``) — genuinely stale, so they get no edge. Both
##     re-verified against a fully provisioned checkout while fixing the sibling
##     gap below: the stated reasons are the actual compiler errors, so these
##     two exclusions stand.
##     The same sweep found the yoga pattern once more, in the tests that reach
##     the CROSS-REPO siblings rather than the submodule. Three tests were in no
##     ``Justfile`` recipe:
##       - ``test_faststreams_ssr`` — genuinely stale, as above.
##       - ``test_resource_async`` — no recorded reason, and none held; it
##         was put in ``test-c``, and was later deleted with the 1.x
##         resource module it tested.
##       - ``test_editor_real_preview`` — no recorded reason either, but this
##         one has a real environmental dependency rather than a false
##         justification: it launches ``../isonim-examples/build/backends/
##         isonim-examples-tui`` and fails ``[FAILED] real launcher feeds a
##         manifest the VM hit-tests back to a task row`` without it. Note
##         ``isonim-examples`` is a member of the isonim project manifest but is
##         NOT in ``tests/config.nims`` (it is a runtime, not a compile-time,
##         dependency), so ``.github/sibling-repos`` does not declare it and
##         ``check-siblings`` does not ask for it. Bringing this test into scope
##         means declaring that sibling and building its backend first; left
##         alone here, recorded so the exclusion is a decision and not an
##         accident.
##
## **Cross-repo siblings.** ``tests/config.nims`` resolves 8 sibling repos
## through ``$projectDir/../../``; ``.github/sibling-repos`` declared 4 and
## ``ci.yml`` ran no ``setup-dev-env`` at all, so CI had none of them. All 8 are
## load-bearing — three only transitively (``nim-agent-harbor`` via
## ``nim-agents``, ``isonim-cocoa`` via ``isonim-render-serve``, ``nim-stew`` via
## ``nim-faststreams``), which is why they were the ones omitted. ``just
## check-siblings`` now fails on either half: a declared sibling missing from
## disk, or a ``config.nims`` path missing from the declaration file. The root
## ``config.nims`` adds a ninth, ``isonim-tui-serve``, via
## ``isonim-render-serve``.
##
## **Tool provisioning.** ``defaultToolProvisioning "path"`` matches the
## canonical recipes: the nix dev shell puts ``nim`` + ``gcc`` (``clang`` on macOS) on ``PATH``,
## so the weak-local PATH resolver is the right default. It is also required
## for the ``uses:`` declarations to resolve at all ("typed tool provisioning
## is required for uses declarations").

import std/[algorithm, strutils]
import repro_project_dsl
import repro_dsl_stdlib/foreign_env

# ``ct_test_nim_unittest`` supplies the ``buildNimUnittest.build(...)``
# typed-tool used by every test BUILD edge and the ``edge.testBinary.run(...)``
# UFCS dispatch for the EXECUTE edges. It re-exports ``repro_project_dsl`` so
# the import order is unimportant. Like the other consumer sibling recipes
# this file does NOT import ``ct_test_runner_install`` (engine-coupled,
# reprobuild-internal): the execute edges route through the engine's default
# direct-binary runner (run the binary, key on exit status), which is exactly
# the exit-0 verification this corpus needs — Nim ``unittest`` prints
# per-suite results and exits non-zero on failure.
import ct_test_nim_unittest
import repro_dsl_stdlib/packages/python_unittest_runner
import repro_dsl_stdlib/packages/sh as sh

type
  IsonimTestSpec = object
    ## One entry per HEADLESS-runnable native test file. ``source`` is the
    ## repo-relative ``.nim`` path; ``binary`` is the
    ## ``build/test-bin/<stem>`` output.
    source: string
    binary: string

const answersDefineStems = ["test_async_answered_now", "test_answer_handoff",
                            "test_stream_loading"]
  ## The tests of the async answers handed over to hydration that are built
  ## with ``-d:isonimHydrateAnswers`` (the async value's synchronous take of
  ## a replayed answer is compiled only under it; the client's replay
  ## refuses to compile without it).

proc answersDefines(stem: string): seq[string] =
  ## The extra defines of `stem`'s build edges.
  if stem in answersDefineStems: @["isonimHydrateAnswers"] else: @[]

proc spec(stem: string): IsonimTestSpec =
  IsonimTestSpec(source: "tests/" & stem & ".nim",
    binary: "build/test-bin/" & stem)

# The HEADLESS native corpus — every entry compiles + runs to exit 0 under
# ``nim c`` on this Linux host (verified by a direct ``nim c -c`` sweep with
# the same paths + defines the edges below use). The JS-backend-only tests,
# the external-service design-review suites, and the two pre-existing broken
# files are DEFERRED per the module docstring (sets A / B / C); none is run
# off its backend and none is weakened.
const isonimTestSpecs: seq[IsonimTestSpec] = @[
  spec("test_editor_control"),
  spec("test_editor_control_routes"),
  spec("test_credential_comparison_is_constant_time"),
  spec("test_editor_agent_launch_cleanup"),
  # --- Reactive core: signals / effects / clock / context / rxcore ---
  spec("test_signals"),
  spec("test_effects"),
  spec("test_clock"),
  spec("test_context"),
  spec("test_rxcore"),
  # Re-entrant disposal: a cleanup that disposes the node being cleaned.
  spec("test_reentrant_disposal"),
  # A running computation is not re-run inside its own run.
  spec("test_running_computation"),
  # A computation disposed while it runs keeps its captures.
  spec("test_running_computation_env"),
  # Development diagnostics: stable codes, and the framework's own
  # workloads recording none.
  spec("test_diagnostics"),
  spec("test_diagnostics_census"),
  # Keyed lists: rows kept by key and updated in place; emptying in one call.
  spec("test_map_keyed"),
  spec("test_keyed_clear"),
  # The opt-in deferred flush: a pending flush drained by the async layer.
  spec("test_deferred_flush"),
  # The split effect: compute tracked, apply untracked with its value.
  spec("test_split_effects"),
  # Async answers handed over to hydration: the synchronous take (under its
  # define), the recorder, a loading boundary streamed after the shell.
  spec("test_async_answered_now"),
  spec("test_answer_recorder"),
  spec("test_stream_loading"),
  spec("test_service_streams"),     # injected-service primitives
  spec("test_network_profile"),
  spec("test_perf_verdicts"),
  spec("test_readiness_marks"),
  # --- DSL / SSR / streaming / round-trip ---
  spec("test_dsl"),
  spec("test_dsl_ssr"),
  spec("test_ssr_large_parts"),
  spec("test_dsl_helper_calls"),
  spec("test_ssr"),
  spec("test_ssr_routing"),
  spec("test_streaming"),
  spec("test_streaming_stress"),
  spec("test_round_trip"),
  spec("test_benchmark"),
  # --- Renderers / native / DOM-model / accessibility / theming ---
  spec("test_native_renderer"),
  spec("test_renderer_element_nav"),
  spec("test_nginx_module"),
  spec("test_terminal"),
  spec("test_accessibility"),
  spec("test_theme"),
  # --- Routing / server functions / HTTP ---
  spec("test_router"),
  spec("test_server_functions"),
  spec("test_server_function_async"),
  spec("test_file_routes"),
  # Shared content parsers, renderers and token loader.
  spec("test_content_markdown"),
  spec("test_content_frontmatter"),
  spec("test_content_frontmatter_plain_flow_items"),
  spec("test_content_anchors"),
  spec("test_content_highlight"),
  spec("test_highlight_langs"),
  spec("test_content_code"),
  spec("test_content_highlight_theme"),
  spec("test_content_directives"),
  spec("test_content_prose"),
  spec("test_content_extensions"),
  spec("test_theming_dtcg"),
  # --- isonim/static: static export, sitemap, robots, feeds, head, script policy ---
  spec("test_static_export"),
  spec("test_static_script_policy"),
  spec("test_static_metadata"),
  spec("test_static_feeds"),
  spec("test_static_image_meta"),
  spec("test_http_types"),
  spec("test_form_actions"),
  spec("test_third_party"),
  spec("test_viewmodel"),
  spec("test_demo_vm"),
  # --- Editor / ViewModel (headless) — no PG / bridge / agent ---
  spec("test_editor_workspace"),
  spec("test_editor_workspace_refresh"),
  spec("test_editor_public_api"),
  spec("test_editor_source_scope_labels"),
  spec("test_editor_renderer_boundaries"),
  spec("test_editor_preview_mount"),
  spec("test_editor_shell_views"),
  spec("test_editor_shell_controls"),
  spec("test_editor_loop_handlers"),
  spec("test_loop_accessors"),
  spec("test_choice_row_activation"),
  spec("test_editor_task_views"),
  spec("test_editor_interactivity"),
  spec("test_editor_responsive"),
  spec("test_editor_chrome_layout"),
  spec("test_editor_in_pane_mode_row_removed"),
  spec("test_editor_no_document_html_for_non_web"),
  spec("test_editor_user_project"),
  spec("test_editor_vendor_dist_check"),
  spec("test_editor_viewport_resize_publisher"),
  spec("test_editor_widget_property_row"),
  spec("test_css_values_tokenizer"),
  spec("test_css_values_math"),
  spec("test_css_values_math_corpus"),
  spec("test_css_values_grammar"),
  spec("test_css_values_substitution"),
  spec("test_css_values_bounded_work"),
  spec("test_css_values_corpus"),
  spec("test_css_values_verdicts"),
  spec("test_css_values_refusal_words"),
  spec("test_editor_aspect_ratio_zero_note"),
  spec("test_css_values_compound_fields"),
  spec("test_css_values_row_units"),
  spec("test_css_values_read_back"),
  spec("test_css_values_proposal_acceptance"),
  spec("test_editor_color_popover"),
  spec("test_editor_color_picker"),
  spec("test_editor_surface_toggle_vm"),
  spec("test_editor_chat_activity"),
  spec("test_editor_chat_tabs_vm"),
  spec("test_editor_chat_view_lifetime"),
  spec("test_editor_shell_chat_lifetime"),
  spec("test_editor_choice_group_vm"),
  spec("test_editor_choice_group_no_setstyle"),
  spec("test_editor_variable_binding_vm"),
  spec("test_editor_variable_chip"),
  spec("test_editor_variable_picker_vm"),
  spec("test_editor_large_text"),
  spec("test_editor_spec_comment_vm"),
  spec("test_editor_spec_pane_vm"),
  spec("test_editor_spec_pane_edit_vm"),
  spec("test_editor_spec_toolbar_vm"),
  spec("test_editor_section_appearance"),
  spec("test_editor_section_collapse_vm"),
  spec("test_editor_section_component_props"),
  spec("test_editor_section_effects"),
  spec("test_editor_section_export"),
  spec("test_editor_section_fill"),
  spec("test_editor_source_scope_row"),
  spec("test_editor_source_style_bindings"),
  spec("test_editor_source_markup"),
  spec("test_editor_section_layout"),
  spec("test_editor_section_position"),
  spec("test_editor_section_selection_colors"),
  spec("test_editor_section_source"),
  spec("test_editor_section_state"),
  spec("test_editor_source_write_receipts"),
  spec("test_editor_save_pipeline"),
  spec("test_editor_act_time_refusals"),
  spec("test_editor_inspector_controls"),
  spec("test_editor_reset_removal"),
  spec("test_editor_section_raw_css"),
  spec("test_editor_section_box_model"),
  spec("test_editor_section_layout_controls"),
  spec("test_editor_compound_values"),
  spec("test_editor_specialized_editors"),
  spec("test_editor_section_stroke"),
  spec("test_editor_section_typography"),
  # --- SC-11 sibling-exercising editor tests (the reason for the six
  #     ``uses:`` edges — each compiles a sibling ``src/`` root threaded via
  #     the ``nimPathDirs`` channel), FULL build+execute (headless-runnable):
  spec("test_editor_agent_context"),          # import nim_acp
  spec("test_editor_agent_harbor"),           # common wire + production ViewModel
  spec("test_streaming_preview_element_tree_delta"),  # import isonim_render_serve
]

# Compile-only edges (set B2 in the docstring): these COMPILE against the
# SC-11 sibling library edges — so their BUILD half is a real compile-
# verification of the ``uses:`` edge — but cannot RUN headless (live
# ``isonim-render-serve`` bridge / sibling ``metacraft-web`` checkout). Only
# the BUILD half is emitted (into ``test-builds``); the EXECUTE half is
# DEFERRED per the docstring, not weakened.
const isonimCompileOnlySpecs: seq[IsonimTestSpec] = @[
  spec("test_editor_real_preview"),           # import isonim_render_serve — spawns bridge
  spec("test_editor_streaming_preview"),      # import isonim_render_serve/ws_frame — spawns bridge
  spec("test_editor_release_gate"),           # dirExists("../metacraft-web") hard-fail
]

# --- JS-backend suite (set (A), FUP-E2) ------------------------------------
# The repo's ``nim js`` matrix (``Justfile`` ``test-js``) runs each of these
# on the JavaScript back-end under node (``nim js -r`` shells out to ``node``).
# Provisioned + re-included headless here: a ``nim.js`` BUILD edge compiles
# each to ``build/js-test/<stem>.js`` and a ``node`` EXECUTE edge runs it
# under node, keyed on exit status (Nim ``unittest`` exits non-zero on
# failure). Every stem below compiles + runs to exit 0 under ``nim js -r`` on
# this Linux host with ``node`` from the flake dev shell — verified by a
# direct ``nim js -r`` sweep of the whole ``test-js`` list + ``test-js``-only
# ``test_custom_elements`` (its ``{.error.}`` head requires the JS back-end).
#
# ``test_app_e2e`` stays DEFERRED (documented, reproduced, NOT weakened —
# set (A) tail in the docstring): a pre-existing non-void
# ``createRenderEffect do:`` block → compile-time ``type mismatch`` under the
# repo's own ``nim js``.
#
# FUP-J — ``test_editor_public_browser_imports`` is now RE-INCLUDED (see
# ``isonimJsCompileOnlySpecs`` below). It was previously blocked by the same
# set-(C) ``agent_harbor.nim`` ``aekMilestoneProgress``/``aekWorkspaceReady``
# enum-skew product bug; the FUP-J fix to ``agent_harbor.nim`` (plus the
# ``types.AgentFileDiff`` qualification) makes it compile clean on the JS
# back-end. It is a ``nim js`` COMPILE-ONLY recipe entry (``-o:`` without
# ``-r``), so it is modelled as a BUILD-only edge (no node run).
const isonimJsTestSpecs: seq[string] = @[
  "test_editor_chat_view_lifetime",
  "test_editor_renderer_boundaries",
  "test_editor_preview_mount",
  "test_editor_shell_views",
  "test_editor_shell_controls",
  "test_editor_source_markup",
  "test_editor_section_source",
  "test_editor_section_appearance", "test_editor_section_component_props", "test_editor_section_layout", "test_editor_section_position",
  "test_editor_color_popover",
  "test_editor_color_picker",
  "test_editor_widget_property_row", "test_editor_section_fill", "test_editor_source_scope_row",
  "test_css_values_tokenizer", "test_css_values_math",
  "test_css_values_math_corpus", "test_css_values_grammar",
  "test_css_values_substitution",
  "test_css_values_bounded_work", "test_css_values_corpus",
  "test_css_values_verdicts", "test_css_values_refusal_words",
  "test_editor_aspect_ratio_zero_note",
  "test_css_values_compound_fields",
  "test_css_values_row_units",
  "test_css_values_read_back",
  "test_css_values_proposal_acceptance",
  "test_editor_chat_activity",
  "test_editor_control",
  "test_credential_comparison_is_constant_time",
  "test_editor_workspace_refresh",
  "test_editor_source_write_receipts",
  "test_editor_save_pipeline",
  "test_editor_act_time_refusals",
  "test_editor_inspector_controls",
  "test_editor_reset_removal",
  "test_editor_section_raw_css",
  "test_editor_section_box_model",
  "test_editor_section_layout_controls",
  "test_editor_compound_values",
  "test_editor_specialized_editors",
  "test_editor_agent_harbor",
  "test_browser_agent_lifecycle",
  "test_browser_agent_turn_ends_during_creation",
  # Reactive core (dual-backend; also in the native corpus above).
  "test_signals", "test_effects", "test_clock", "test_context", "test_rxcore",
  "test_reentrant_disposal",
  "test_running_computation", "test_running_computation_env",
  "test_diagnostics", "test_diagnostics_census",
  # Keyed lists (dual-backend), and emptying one in the browser renderer
  # over a DOM shim (JS-only).
  "test_map_keyed", "test_keyed_clear", "test_keyed_clear_web",
  # The opt-in deferred flush (dual-backend).
  "test_deferred_flush",
  # The split effect (dual-backend).
  "test_split_effects",
  # Async answers handed over to hydration (dual-backend), and the handoff
  # end to end over a DOM shim (JS-only).
  "test_async_answered_now", "test_answer_recorder", "test_answer_handoff",
  "test_stream_loading",
  # DSL / SSR-hydration / web-component / router / server-fn.
  "test_dsl", "test_ssr_large_parts", "test_web", "test_demo_vm", "test_benchmark", "test_viewmodel",
  "test_terminal", "test_hydration", "test_ssr_hydration_e2e",
  "test_web_components_advanced", "test_third_party", "poc_monaco_host",
  "test_accessibility", "test_router", "test_server_functions",
  "test_server_function_async",
  # Pure shared content suites run on both backends.
  "test_content_markdown",
  "test_content_frontmatter",
  "test_content_frontmatter_plain_flow_items",
  "test_content_anchors",
  "test_content_highlight",
  "test_highlight_langs",
  "test_content_code",
  "test_content_highlight_theme",
  "test_content_directives",
  "test_content_prose",
  "test_content_extensions",
  # isonim/static: the script policy, SEO head, feeds and image headers are
  # pure (dual-backend).
  "test_static_script_policy",
  "test_static_metadata",
  "test_static_feeds",
  "test_static_image_meta",
  # Per-item captures and activation are contracts on both backends.
  "test_choice_row_activation", "test_loop_accessors",
  # JS-back-end-only (``{.error.}`` head unless ``defined(js)``).
  "test_custom_elements", "test_custom_elements_shim",
  "test_editor_section_stroke", "test_editor_section_effects",
]

# FUP-J — JS COMPILE-ONLY stems: the ``Justfile`` ``test-editor`` recipe
# checks these compile on the JS back-end (``nim js ... -o:<out>`` with no
# ``-r``) rather than running them under node. Modelled as a ``nim.js``
# BUILD-only edge (folded into ``test-builds`` / ``js-test-builds``); there is
# no ``node`` EXECUTE edge because the recipe never runs the emitted JS.
const isonimJsCompileOnlySpecs: seq[string] = @[
  "test_editor_public_browser_imports",
]

# --- Design-review external-service suite (set (B), FUP-E1) -----------------
# Re-included: provisioned headless (PgFixture ephemeral cluster + in-process
# FakeBridge + fake-acp-agent stdio). Each execute edge runs in the capacity-1
# serial pool ``isonim.design-review-serial`` (per-test ephemeral clusters +
# loopback ports must not race). ``needs`` names the prerequisite tool
# binaries the test subprocess spawns at runtime — threaded to the execute
# edge via ``requiredBinaries`` (Bootstrap-And-Self-Build B3) so the engine
# builds them first. Verified green headless via ``just test-design-review-*``.
type
  DrNeed = enum
    drNeedsReview   ## spawns ``build/bin/isonim-review`` (CLI / serve daemon)
    drNeedsFakeAcp  ## spawns ``build/bin/fake-acp-agent`` (stdio ACP agent)
    drNeedsBench    ## spawns ``build/bin/design_review_bench``
  DrSpec = object
    stem:  string
    needs: set[DrNeed]

proc dr(stem: string; needs: set[DrNeed] = {}): DrSpec =
  DrSpec(stem: stem, needs: needs)

const isonimDesignReviewSpecs: seq[DrSpec] = @[
  # Optional local-runtime selection and actual public Repro producer fixtures.
  # The private-repository live acceptance target is explicit in the Justfile.
  dr("test_daemon_ready_handshake"),
  dr("test_design_review_local_harbor"),
  dr("test_design_review_harbor_build"),
  # PostgreSQL fixture (initdb ephemeral cluster) — self-provisioning, no bin.
  dr("test_design_review_pg_schema"),
  dr("test_design_review_pg_routines"),
  dr("test_design_review_pg_roles"),
  dr("smoke_design_review_pg_dump_restore"),
  dr("e2e_design_review_pg_process_compose"),  # via process-compose on PATH
  dr("test_design_review_process_compose_probe"),  # process-compose on PATH, no PG
  dr("test_owned_cli_pg_root_sweep"),              # the PG fixture's root sweep, no PG
  # Pure parse / ViewModel (MockRenderer / git / fs) — no service, no bin.
  dr("test_design_review_brief_format"),
  dr("test_design_review_brief_index"),
  dr("test_design_review_reviewer_output"),
  dr("test_design_review_brief_at_revision"),
  dr("test_design_review_gallery_vm"),
  dr("test_design_review_gallery_no_setstyle"),
  dr("test_design_review_gallery_drag_rearrange_vm"),
  dr("test_design_review_gallery_side_by_side_vm"),
  dr("test_design_review_gallery_theme_tokens"),
  # FUP-J — product fix: ``src/isonim/editor/agent_harbor.nim`` now covers
  # the ``aekMilestoneProgress`` / ``aekWorkspaceReady`` variants the landed
  # ``nim_agents`` sibling defines (and qualifies the newly-ambiguous
  # ``types.AgentFileDiff``). Pure VM test, no service.
  dr("test_design_review_editor_agent_adapter_vm"),
  # The adapter's close requested while a session is created: the held
  # close callback runs once, with its captured state. Pure VM test.
  dr("test_editor_agent_adapter_close_pending"),
  dr("test_design_review_class_quota"),
  dr("test_migrated_task_app_brief_parses"),
  dr("test_migrated_settings_app_brief_parses"),
  # FUP-J — stale-assertion fix: the migrated chrome-brief corpus grew to
  # 18 (``gallery-*`` + ``spec-pane-*`` added); ``ExpectedSlugs`` updated
  # to match. Pure parse test, no service.
  dr("test_migrated_chrome_briefs_parse"),
  dr("test_no_dangling_references_to_old_brief_path"),
  dr("test_design_review_cli_config"),
  # Capture pipeline — in-process FakeBridge + PgFixture, no CLI subprocess.
  # The clean-tree gate, workspace-pin and brief_at_revision tests build
  # hermetic reprobuild workspaces and read them through ``repro``
  # (``repro workspace status`` / ``list``), which must be on PATH or
  # named by ``ISONIM_REVIEW_REPRO``.
  dr("test_design_review_clean_tree"),
  dr("test_design_review_workspace_pin"),
  # Campaign start / round pins (migration 012): the same gate + pin as
  # capture over hermetic reprobuild workspaces, and the pin routines
  # against an ephemeral PgFixture.
  dr("test_design_review_campaign_pins"),
  dr("test_design_review_campaign_pins_pg"),
  dr("test_design_review_capture_store"),
  dr("test_design_review_bridge_client"),
  dr("test_design_review_png_codec"),
  dr("test_design_review_capture_native_dimensions"),
  dr("test_design_review_record_capture_idempotent"),
  # CLI + serve-daemon over PgFixture — spawn the isonim-review binary.
  dr("test_design_review_isonim_review_cli",      {drNeedsReview}),
  dr("test_design_review_cli_db_health",          {drNeedsReview}),
  dr("test_design_review_cli_serve_smoke",        {drNeedsReview}),
  dr("test_design_review_cli_seed_run",           {drNeedsReview}),
  dr("test_design_review_config_agent_backend",   {drNeedsReview}),
  # Which process a test may signal when it knows it from a pid file.
  dr("test_recorded_process"),
  # FUP-J — stale-assertion fix: the repo ships NINE migrations
  # (``009_design_review_campaign_restart.sql``, CMP-M7); the test's
  # hardcoded ``== 8`` counts were updated to ``9``.
  dr("test_design_review_cli_init",               {drNeedsReview}),
  dr("e2e_design_review_cli_init",                {drNeedsReview}),
  dr("e2e_design_review_cli_serve_lifecycle",     {drNeedsReview}),
  # HTTP API routes over the serve daemon + PgFixture.
  dr("test_design_review_api_list_history",       {drNeedsReview}),
  dr("test_design_review_api_fetch_run",          {drNeedsReview}),
  dr("test_design_review_api_get_capture_png",    {drNeedsReview}),
  dr("test_design_review_api_brief_has_history",  {drNeedsReview}),
  dr("test_design_review_api_save_layout",        {drNeedsReview}),
  dr("test_design_review_api_promote_layout",     {drNeedsReview}),
  dr("test_design_review_api_list_layouts",       {drNeedsReview}),
  dr("test_design_review_gallery_fetch_on_open",  {drNeedsReview}),
  dr("test_design_review_daemon_discovery",       {drNeedsReview}),
  dr("test_design_review_brief_has_history_signal", {drNeedsReview}),
  dr("test_design_review_list_history_e2e",       {drNeedsReview}),
  dr("test_design_review_save_brief_route",       {drNeedsReview}),
  # run-review + capture e2e — real CLI subprocess + PgFixture (+ FakeBridge).
  dr("test_design_review_agent_dispatch",         {drNeedsReview}),
  dr("e2e_design_review_run_review",              {drNeedsReview}),
  dr("e2e_design_review_capture_fullsweep",       {drNeedsReview}),
  dr("e2e_full_pipeline_run_through_task_app_brief", {drNeedsReview}),
  dr("e2e_full_pipeline_round_trip_two_runs_visible_in_gallery", {drNeedsReview}),
  dr("e2e_pipeline_refuses_dirty_workspace",      {drNeedsReview}),
  # Chat / agent-routes / campaigns — serve daemon + fake-acp-agent stdio.
  dr("test_design_review_daemon_agent_routes",    {drNeedsReview, drNeedsFakeAcp}),
  dr("test_design_review_daemon_cors",            {drNeedsReview, drNeedsFakeAcp}),
  dr("test_design_review_daemon_route_guard",     {drNeedsReview}),
  dr("test_design_review_agent_methods_fail_cleanly", {drNeedsReview, drNeedsFakeAcp}),
  dr("test_design_review_agent_environment",      {}),
  dr("test_design_review_daemon_token_file",      {drNeedsReview}),
  dr("test_design_review_daemon_clients",         {}),
  dr("test_editor_agent_route_ownership",         {}),
  dr("test_editor_scenario_protocol",             {}),
  dr("test_design_review_cli_chat",               {drNeedsReview, drNeedsFakeAcp}),
  dr("test_design_review_streaming_sse",          {drNeedsReview, drNeedsFakeAcp}),
  dr("test_design_review_chat_priming",           {drNeedsReview, drNeedsFakeAcp}),
  dr("test_design_review_campaign_routes",        {drNeedsReview, drNeedsFakeAcp}),
  # FUP-J — stale-assertion fix (RE-INCLUDED): the three ``inject_*``
  # subtests were CMP-M4-era and expected ``campaign inject`` after
  # ``start`` to SUCCEED (202 + an ``operator_injection`` note). CMP-M7's
  # single-turn model tears the ACP session down when the turn ends, and
  # ``start --no-tail`` drains the SSE to that ``end`` event before it
  # returns — so inject now deterministically hits a session-less
  # campaign. The authoritative CMP-M7 route contract (enshrined by
  # ``test_design_review_campaign_routes`` above:
  # ``test_inject_after_turn_end_returns_404`` /
  # ``_does_not_record_event``) is 404 ``no_active_session`` + no note.
  # The subtests were updated to assert that CMP-M7 outcome end-to-end
  # through the CLI (exit 5 / ``no_active_session`` / no note recorded);
  # the product is unchanged. Re-included.
  dr("test_design_review_cli_campaign",           {drNeedsReview, drNeedsFakeAcp}),
  dr("e2e_campaign_start_and_tick",               {drNeedsReview, drNeedsFakeAcp}),
  # Benchmark threshold suite — design_review_bench binary + PgFixture.
  dr("test_design_review_bench_child_env",        {drNeedsBench}),
  dr("test_design_review_bench_thresholds_respected", {drNeedsBench}),
  dr("e2e_design_review_bench_runner",            {drNeedsBench}),
  dr("e2e_design_review_bench_regression",        {drNeedsBench}),
  dr("e2e_design_review_bench_published",         {drNeedsBench}),
]

# --- The ``Justfile``'s ``test-c`` and ``test-js`` recipes -------------------
# ``just test`` is ``repro test``, so this graph has to run at least what the
# two recipes the former ``just test`` ran (``test-c`` + ``test-js``) run: every
# suite under the memory manager, defines, sanitizer and runner its line gives
# it. Rather than keep a second copy of ~340 command lines here, the graph
# reads the two recipes from the ``Justfile`` (``staticRead`` below) and turns
# each command line into edges:
#
#   * ``nim c -r [--mm:M] [-d:D]... [--out:O] [--nimcache:N] <source>``: a
#     ``buildNimUnittest`` build edge with the same memory manager and defines,
#     and an execute edge that runs the binary;
#   * ``nim js -r [...] <source>``: a ``nim.js`` build edge with ``-d:nodejs``
#     (``-r`` implies it) and a ``node`` execute edge;
#   * ``nim js [...] --out:O <source>`` directly followed by
#     ``python3 tools/run_nim_js_test.py O``: the build edge and the runner,
#     which also fails on ``[FAILED]`` lines Nim's JS target can exit 0 with;
#   * any other ``nim js`` without ``-r``: a build edge whose output stays
#     where the recipe puts it, because the lines after it read it there;
#   * ``python3 <script>.py``: a ``pythonUnittest`` execute edge;
#   * any other line (a sanitizer build-and-run joined by ``&&``, a ``bash``
#     script, ``node`` on a script, a negated ``grep``): a shell edge that runs
#     the line as written, after the ``nim js`` build directly above it and
#     after every build whose output it names.
#
# A ``nim`` line with an option this table does not list, a line that
# continues onto the next, or a ``{{...}}`` other than ``{{rq}}`` stops the
# evaluation with the line it could not model: a new line in either recipe is
# either modelled exactly or refused, never dropped. Where a leg is exactly a
# suite the graph already runs (the same source, memory manager and defines,
# and a runner at least as strict), that edge stands for it instead of a
# second build.
type
  JustLegKind = enum
    jlNimC      ## ``nim c -r``: build + run
    jlNimJs     ## ``nim js``: build, + ``node`` (``-r``) or the JS test runner
    jlPython    ## ``python3 <script>.py``
    jlShell     ## anything else, run as written
  JustLeg = object
    recipe: string        ## ``test-c`` or ``test-js``
    line: string          ## the command line, ``{{rq}} `` removed
    kind: JustLegKind
    source: string        ## the ``.nim`` source (``nim`` legs) or the script
    output: string        ## where the recipe's own line writes its output
    mm: string            ## ``--mm:`` or ""
    defines: seq[string]  ## ``-d:`` values (``nodejs`` added for ``nim js -r``)
    run: bool             ## ``-r``
    pyRunner: bool        ## a ``nim js`` leg paired with run_nim_js_test.py
    name: string          ## unique per recipe: names the edges and binaries

const jsTestRunner = "tools/run_nim_js_test.py"

proc stemOf(path: string): string =
  ## ``tests/routing/t_x.nim`` -> ``t_x``.
  result = path
  let slash = result.rfind('/')
  if slash >= 0: result = result[slash + 1 .. ^1]
  let dot = result.rfind('.')
  if dot > 0: result = result[0 ..< dot]

proc justRecipeLines(justfile, recipe: string): seq[string] =
  ## The command lines of ``recipe``: its indented body, without comments,
  ## blank lines, a leading ``@``/``-`` or the ``{{rq}}`` bridge prefix.
  var inBody = false
  var found = false
  for raw in justfile.splitLines:
    if raw.len > 0 and raw[0] notin {' ', '\t'}:
      if inBody: break
      if raw.startsWith(recipe & ":") or raw.startsWith(recipe & " "):
        let colon = raw.find(':')
        if colon > 0 and raw[0 ..< colon].strip == recipe and
            (colon + 1 >= raw.len or raw[colon + 1] != '='):
          inBody = true
          found = true
      continue
    if not inBody: continue
    var line = raw.strip
    if line.len == 0 or line.startsWith("#"): continue
    while line.len > 0 and line[0] in {'@', '-'}: line = line[1 .. ^1]
    line = line.replace("{{rq}} ", "")
    doAssert "{{" notin line, "repro.nim cannot expand the Justfile " &
      "interpolation in this `" & recipe & "` line: " & line
    doAssert not line.endsWith("\\"), "repro.nim models one command per " &
      "line; this `" & recipe & "` line continues onto the next: " & line
    result.add line
  doAssert found and result.len > 0,
    "the Justfile has no `" & recipe & ":` recipe with command lines"

proc isShellCompound(line: string): bool =
  for op in ["&&", "||", "|", ";", ">", "<", "$(", "`"]:
    if op in line: return true

proc parseNimLeg(recipe, line: string): JustLeg =
  let words = line.splitWhitespace
  result = JustLeg(recipe: recipe, line: line, source: words[^1])
  result.kind = if words[1] == "c": jlNimC else: jlNimJs
  doAssert result.source.endsWith(".nim"), "repro.nim expects the `" &
    recipe & "` line to end with the .nim source: " & line
  for w in words[2 ..< ^1]:
    if w == "-r": result.run = true
    elif w.startsWith("--mm:"): result.mm = w["--mm:".len .. ^1]
    elif w.startsWith("-d:"): result.defines.add w["-d:".len .. ^1]
    elif w.startsWith("--out:"): result.output = w["--out:".len .. ^1]
    elif w.startsWith("--nimcache:"): discard  # each edge names its own
    else:
      doAssert false, "repro.nim does not model the option `" & w &
        "` of this `" & recipe & "` line (add it to parseNimLeg): " & line
  if result.kind == jlNimC:
    doAssert result.run, "repro.nim models `nim c` lines of `" & recipe &
      "` only with -r (build and run): " & line
  elif result.run:
    result.defines.add "nodejs"
  if result.output.len == 0:
    # Nim's default: the binary, or the .js file, next to the source.
    result.output =
      if result.kind == jlNimJs: result.source[0 ..< ^4] & ".js"
      else: result.source[0 ..< ^4]

proc parseJustLegs(justfile, recipe: string): seq[JustLeg] =
  let lines = justRecipeLines(justfile, recipe)
  var names: seq[string] = @[]
  var i = 0
  while i < lines.len:
    let line = lines[i]
    let words = line.splitWhitespace
    var leg: JustLeg
    if not isShellCompound(line) and words.len >= 3 and words[0] == "nim" and
        words[1] in ["c", "js"]:
      leg = parseNimLeg(recipe, line)
      if leg.kind == jlNimJs and not leg.run and i + 1 < lines.len and
          lines[i + 1] == "python3 " & jsTestRunner & " " & leg.output:
        leg.pyRunner = true
        leg.line.add "\n" & lines[i + 1]
        inc i
      # Without ``--out:`` the name is the source's, plus the memory manager
      # and the defines the line gives (``-d:a=b`` -> ``_a_b``), so two lines
      # that run one source under different defines stay two edges.
      if "--out:" in line:
        leg.name = stemOf(leg.output)
      else:
        leg.name = stemOf(leg.source)
        if leg.mm.len > 0: leg.name.add "_" & leg.mm
        for w in words:
          if w.startsWith("-d:"):
            leg.name.add '_'
            for ch in w["-d:".len .. ^1]:
              leg.name.add(if ch in {'a'..'z', 'A'..'Z', '0'..'9'}: ch else: '_')
    elif not isShellCompound(line) and words.len == 2 and
        words[0] == "python3" and words[1].endsWith(".py"):
      leg = JustLeg(recipe: recipe, line: line, kind: jlPython,
        source: words[1], name: stemOf(words[1]))
    else:
      # Named after the last file it names, and its place in the recipe.
      var named = words[^1]
      for w in words:
        if '/' in w: named = w
      leg = JustLeg(recipe: recipe, line: line, kind: jlShell,
        name: stemOf(named.strip(chars = {'"', '\'', ')'})) & "_line" &
          $(result.len + 1))
    doAssert leg.name notin names, "two `" & recipe & "` lines would build " &
      "the same graph output `" & leg.name & "`; give one an explicit " &
      "--out: (" & line & ")"
    names.add leg.name
    result.add leg
    inc i

proc legKey(kind: JustLegKind; source, mm: string;
            defines: openArray[string]): string =
  ## What makes two legs the same suite run: the backend, the source, the
  ## memory manager and the defines (in any order).
  var d = @defines
  d.sort()
  $kind & "|" & source & "|" & mm & "|" & d.join(",")

const justTestLegs = parseJustLegs(staticRead("Justfile"), "test-c") &
  parseJustLegs(staticRead("Justfile"), "test-js")

# Reprobuild refuses a build step the network, the host's unix sockets
# included, unless the step declares why it needs it.
const nixDevelopNetworkEscapeHatch = "the step hands the build to the " &
  "Nix daemon over its unix socket; the daemon fetches and substitutes"

package isonim:
  config:
    contentTools: variant bool = false

  devEnv:
    when not defined(windows):
      useFlakeDevShell()

  defaultToolProvisioning "path"

  uses:
    # Toolchain floor — the PATH-resolvable binaries the build needs.
    # ``nim`` compiles every test binary (the ``buildNimUnittest.build``
    # edges below, matching the nimble file's ``requires "nim >= 2.0.0"``);
    # the C back-end ``nim c`` shells out to is ``clang`` on macOS and
    # ``gcc`` elsewhere.
    # Sufficient for the path-mode resolver under ``nix develop``.
    "nim >=2.0"
    when defined(macosx):
      "clang >=14"
    else:
      "gcc >=12"

    # FUP-E2 JS-backend suite: ``node`` runs the ``nim js`` output (the
    # ``build/js-test/<stem>.js`` files) and drives the Tailwind extract
    # (``tools/tailwind-extract.mjs``). Declaring it here makes the engine
    # provision it (path-mode: resolve ``node`` on PATH from the flake dev
    # shell) AND injects the ``node`` typed-tool into this project file — the
    # same mechanism ``codetracer/reprobuild.nim`` uses (``"node >=20"`` in
    # its ``uses:`` block powers its ``node(...)`` webpack/stylus edges). The
    # ``nim.js`` typed-tool comes from the already-declared ``nim`` above.
    # Built-in CDP WebSocket client in test_content_highlight_browser.mjs needs
    # Node >=20.10 (the flake dev shell provides 24.x); keep >=20 to match repro.lock.
    "node >=20"
    "python3 >=3.9"
    # Recipes run through `just`; CI admits the Windows binary for this role
    # (ci/admit-native-windows-just-tool.ps1).
    "just >=1"
    # The tools the shell edges run besides the ones above. A shell edge gets
    # exactly this package's `uses:` tools on its PATH, so each one it calls
    # is named here:
    #   * the editor bundle edges (`just editor-*-build`,
    #     `just source-editor-build`): `mkdir -p` and `cp` for the bundle
    #     directory and its static files;
    #   * their `build-tailwind` prerequisite: `yarn install` when
    #     `node_modules` is missing, and `npx tailwindcss`, which
    #     `tools/tailwind-extract.mjs` starts;
    #   * `isonim.tool_build.isonim`: `cp`.
    "mkdir"
    "cp"
    "yarn"
    "npx"
    # The programs the test edges themselves start (the `test` collection):
    #   * `git`: the GUI proofs record `git rev-parse HEAD`
    #     (`tests/test_editor_*_gui.mjs`, `test_editor_color_parity.mjs`),
    #     `tests/helpers/native_literal_fixture.py` lists the protected tracked
    #     sources, and the design-review workspace fixtures and the
    #     clean-tree gate read and build real repositories;
    #   * `shasum`: the gallery / list-history tests digest their seeded
    #     captures with `shasum -a 256`, as `campaign_routes.nim` does;
    #   * `ps`: the editor tests read pid/ppid of the process trees they
    #     start, to find their own descendants
    #     (`tests/helpers/editor_process_observer.py`,
    #     `test_design_review_harbor_preparation.py`,
    #     `test_editor_source_bindings_gui.mjs`,
    #     `test_editor_selection_keys_gui.mjs`,
    #     `e2e_design_review_editor_chat.mjs`; `test_editor_native_acp_shutdown.py`
    #     through the observer), and `test_runquota_bridge.sh` reads the
    #     command of the one daemon it started before it stops it. Only
    #     `test_design_review_harbor_preparation.py` signals a process it
    #     found so: the one preparation helper whose own ready file names
    #     its pid, and the service whose pid file the run wrote, to test
    #     recovery;
    #   * `pgrep`: no test calls it now; it stays declared (and locked)
    #     beside `ps`;
    #   * `curl`: the design-review HTTP route tests drive the serve daemon
    #     with it (`tests/helpers/design_review_http_fixture.nim`).
    # The flake dev shell provides each of them (`flake.nix`), so path-mode
    # provisioning resolves them to the shell's packages, not the host's.
    "git"
    "shasum"
    "ps"
    "pgrep"
    "curl"
    # `nix`: the content-tools edges (`contentTools` variant) run
    # `nix develop .#content-tools`. Windows has no flake dev env.
    when not defined(windows):
      "nix"

    # The six landed sibling Nim-library producers (SC-11 develop-mode
    # from-source consumption). ``src/isonim/editor/*`` import each of these;
    # naming the workspace project here makes reprobuild build the sibling
    # from source (its ``library`` edge) and thread its ``src/`` root onto
    # this repo's ``nim c --path:`` via the ``nimPathDirs`` aux channel —
    # replacing ``tests/config.nims``'s hardcoded ``--path:../../nim-*/src``
    # / ``--path:../../isonim-render-serve/src``.
    "isonim-render-serve"   # library isonim_render_serve
    "nim-acp"               # library nim_acp
    "nim-agents"            # library nim_agents
    "nim-agent-harbor"      # library nim_agent_harbor — needed transitively:
                            # ``nim_agents`` ``import``s + ``export``s
                            # ``nim_agent_harbor`` (nim_agents.nim / client.nim),
                            # so every edge importing nim_agents needs it on
                            # ``--path:`` (dropping it breaks nim_agents compile).
    "nim-everywhere"        # library nim_everywhere
    "isonim-tui-serve"      # library isonim_tui_serve — needed transitively:
                            # ``isonim_render_serve`` takes its WebSocket
                            # frames and its HTTP server from it.

  # Library declaration — the ``src/`` tree is importable when this package
  # is consumed via ``uses: "isonim"``. The umbrella is ``src/isonim.nim``
  # (consumers ``import isonim``); the submodules under ``src/isonim/``
  # (``core/*``, ``dsl/*``, ``ssr/*``, ``editor/*``, …) are importable too.
  # The exported path is ``src`` (convention default). This is the anchor
  # the downstream isonim renderer repos (isonim-tui / isonim-freya /
  # isonim-gpui / isonim-android / isonim-cocoa / ngx-isonim /
  # isonim-examples) consume.
  #
  # ``sourceGitlinks`` names the submodule the exported source cannot be
  # compiled without: ``layout/yoga_bindings.nim`` compiles the vendored
  # Yoga C++ sources from ``src/isonim/layout/yoga`` (facebook/yoga). A
  # consumer gets an owned copy of ``src/`` with Yoga at that place, taken
  # at the commit this repository's gitlink records (or from an initialized
  # submodule checkout, as found). The consumer's checkout of this repo is
  # never initialized or changed.
  library isonim:
    sourceGitlinks:
      "src/isonim/layout/yoga"

  build:
    # Two-edge test template (Package-Model.md §"The test template"): one
    # compile-only BUILD edge + one EXECUTE edge per test file. BUILD halves
    # collect into ``test-builds`` (compile-only verification); EXECUTE
    # halves collect into ``test`` so ``repro test`` / ``repro build test``
    # materialise the runnable closure (each execute edge transitively
    # depends on its build edge).
    #
    # ``paths`` reproduces exactly what ``tests/config.nims`` + the
    # ``Justfile`` recipes put on ``--path`` for the native corpus, MINUS
    # the six sibling ``src`` roots (those are threaded by the SC-11
    # ``nimPathDirs`` channel off the ``uses:`` edges):
    #   * ``src`` + ``.``               — the repo's own module roots.
    #   * ``vendor/{chronicles,serialization,json_serialization}`` +
    #     ``vendor/db_connector/src`` — the vendored third-party trees.
    #   * ``../nim-faststreams`` + ``../nim-stew`` — workspace sibling
    #     source trees that are NOT SC-11 ``library`` producers (no
    #     ``repro.nim``), so resolved by ``--path`` (config.nims's
    #     ``../../nim-*`` → ``../nim-*`` from this repo root).
    #
    # ``defines`` reproduces the four ``-d:`` knobs ``config.nims`` bakes
    # into every compile (the engine build does not read ``config.nims``).
    const isonimPaths = @[
      "src", ".",
      "vendor/chronicles",
      "vendor/serialization",
      "vendor/json_serialization",
      "vendor/db_connector/src",
      "../nim-faststreams",
      "../nim-stew",
    ]
    const isonimDefines = @[
      "nimOldCaseObjects",
      "chronicles_sinks=textlines[stderr]",
      "chronicles_runtime_filtering=on",
      "chronicles_log_level=TRACE",
    ]

    # An edge that runs a ``just`` recipe already holds the lease Reprobuild
    # took for it. ``RQ=`` switches the recipe's own ``{{rq}}`` bridge
    # (runquota.just) off inside it, so it does not ask the host for a second
    # lease while it holds the first.
    const inGraphJustEnv = [("RQ", "")]

    var testBuildActions: seq[BuildActionDef] = @[]
    var sourceLabelActions: seq[BuildActionDef] = @[]
    var currentShellActions: seq[BuildActionDef] = @[]
    var rendererBoundaryActions: seq[BuildActionDef] = @[]
    var previewMountActions: seq[BuildActionDef] = @[]
    var inspectorFoundationActions: seq[BuildActionDef] = @[]
    var chatLifetimeActions: seq[BuildActionDef] = @[]
    var testExecuteActions: seq[BuildActionDef] = @[]
    # Execute edges that resolve the private Agent Harbor producer through the
    # workspace declaration and refuse, by design, a workspace that declares a
    # repository it has not checked out. They form the ``full-workspace``
    # opt-in collection, outside the default build and ``repro test``; see
    # "What a bare ``repro build`` builds" at the end of this recipe.
    var fullWorkspaceActions: seq[BuildActionDef] = @[]
    var contentNativeActions: seq[BuildActionDef] = @[]
    var contentJsActions: seq[BuildActionDef] = @[]
    var popupHeadlessActions: seq[BuildActionDef] = @[]
    var c2HeadlessActions: seq[BuildActionDef] = @[]
    var c3HeadlessActions: seq[BuildActionDef] = @[]
    var c4aHeadlessActions: seq[BuildActionDef] = @[]
    # The edges that already run a leg of ``test-c`` / ``test-js``, by
    # ``legKey``; ``strict`` marks a JS edge that runs through the JS test
    # runner rather than plain ``node``.
    var coveredLegs: seq[tuple[key: string; edge: BuildActionDef;
                               strict: bool]] = @[]

    proc emitTest(source, binary: string; executeToo: bool;
                  buildActions, executeActions: var seq[BuildActionDef]) =
      var lastSlash = -1
      for i in 0 ..< binary.len:
        if binary[i] == '/' or binary[i] == '\\':
          lastSlash = i
      let stem =
        if lastSlash >= 0: binary[lastSlash + 1 .. ^1]
        else: binary
      let edge = buildNimUnittest.build(
        source = source,
        binary = binary,
        defines = isonimDefines & answersDefines(stem),
        paths = isonimPaths,
        actionId = "isonim.test_build." & stem,
        # ``src`` + the nimble file are declared inputs so the monitor
        # tracks the transitively imported ``src/isonim/**`` module tree
        # (the reactive core / DSL / editor modules the tests pull in).
        extraInputs = @["src", "isonim.nimble"] & (if stem == "test_editor_renderer_boundaries": @["tests/test_editor_source_scope_labels.nim", "tests/test_editor_shell_chat_lifetime.nim", "tests/helpers/editor_source_scope_label_cases.nim"] else: @[]) & (if stem == "test_editor_source_scope_labels": @["tests/helpers/editor_source_scope_label_cases.nim"] else: @[]) & (if stem == "test_static_export": @["tests/fixtures/static-export"] else: @[]) & (if stem == "test_static_image_meta": @["tests/fixtures/images"] else: @[]) & (if stem in ["test_highlight_langs", "test_content_highlight_theme"]: @["tests/fixtures/highlight"] else: @[]) & (if stem == "test_content_highlight_theme": @["tests/fixtures/highlight_theme_fixture.nim"] else: @[]))
      buildActions.add(edge.action)
      # ``registerImplicitName = false``: the BUILD edge already owns the
      # binary basename as the implicit target name; the explicit
      # ``actionId`` is the execute edge's selector (two-edge shape).
      if executeToo:
        let executeEdge = edge.testBinary.run(
          actionId = "isonim.test_execute." & stem,
          extraInputs = (if stem == "test_theming_dtcg": @["../codetracer-design-system/brand/brand.json", "../codetracer-design-system/alias/alias.json", "../codetracer-design-system/mapped/mapped.json"] else: @[]),
          registerImplicitName = false)
        executeActions.add(executeEdge)
        if stem.startsWith("test_content_") or stem in ["test_highlight_langs", "test_theming_dtcg"]:
          contentNativeActions.add(executeEdge)
        if stem in ["test_editor_shell_views", "test_editor_shell_controls"]: currentShellActions.add(executeEdge)
        if stem == "test_editor_renderer_boundaries": rendererBoundaryActions.add(executeEdge)
        if stem == "test_editor_preview_mount": previewMountActions.add(executeEdge)
        if stem in ["test_editor_source_markup", "test_editor_source_style_bindings", "test_editor_control_routes"]: inspectorFoundationActions.add(executeEdge)
        if stem in ["test_editor_chat_view_lifetime", "test_editor_shell_chat_lifetime", "test_editor_chat_tabs_vm", "test_editor_chat_activity"]: chatLifetimeActions.add(executeEdge)
        if stem in ["test_editor_section_source", "test_editor_source_scope_labels", "test_editor_source_scope_row", "test_editor_section_component_props"]: sourceLabelActions.add(executeEdge)
        if stem in ["test_editor_section_appearance", "test_editor_section_component_props", "test_editor_section_layout", "test_editor_section_position", "test_editor_section_stroke", "test_editor_section_effects"]: c4aHeadlessActions.add(executeEdge)
        if stem in ["test_editor_color_picker", "test_editor_color_popover"]:
          c3HeadlessActions.add(executeEdge)
        if stem in ["test_effects", "test_editor_widget_property_row", "test_editor_color_popover", "test_editor_section_fill", "test_editor_source_scope_row"]:
          c2HeadlessActions.add(executeEdge)
        if source in ["tests/test_editor_color_popover.nim", "tests/test_signals.nim"]:
          popupHeadlessActions.add(executeEdge)

    # Full build+execute edges — the headless-runnable corpus.
    for s in isonimTestSpecs:
      emitTest(s.source, s.binary, executeToo = true,
        testBuildActions, testExecuteActions)
      coveredLegs.add((legKey(jlNimC, s.source, "",
        answersDefines(stemOf(s.source))), testExecuteActions[^1], true))
    # Compile-only edges — BUILD half only (set B2); EXECUTE deferred.
    for s in isonimCompileOnlySpecs:
      emitTest(s.source, s.binary, executeToo = false,
        testBuildActions, testExecuteActions)

    # Compilation is the behavior under test: the driver copies real source
    # into an isolated layout and checks missing/invalid/provided map inputs.
    # Its temporary probe binaries are not prerequisites of another action.
    # Common contracts run on every host; POSIX also exercises permissions/links.
    let tailwindLoaderEdge = pythonUnittest.run(
      source = "tests/test_tailwind_loader.py",
      actionId = "isonim.tailwind_loader",
      extraInputs = @["src"])
    testExecuteActions.add(tailwindLoaderEdge)
    coveredLegs.add((legKey(jlPython, "tests/test_tailwind_loader.py", "", []),
      tailwindLoaderEdge, true))
    discard collect("test-tailwind-loader", @[tailwindLoaderEdge])

    # --- Design-review external-service suite (set (B), FUP-E1) ------------
    # Prerequisite tool binaries the design-review daemon/CLI/bench tests
    # spawn at runtime. Modelled as BUILD edges (folded into ``test-builds``)
    # and wired to the execute edges below via ``requiredBinaries`` so the
    # engine builds them first. They compile with the same paths/defines as
    # the test corpus (the ``uses:`` siblings supply the sibling ``src``
    # roots via the ``nimPathDirs`` channel).
    const drReviewBin = "build/bin/isonim-review"
    const drFakeAcpBin = "build/bin/fake-acp-agent"
    const drBenchBin = "build/bin/design_review_bench"

    let reviewToolEdge = buildNimUnittest.build(
      source = "tools/isonim_review/main.nim",
      binary = drReviewBin,
      defines = isonimDefines,
      paths = isonimPaths,
      actionId = "isonim.tool_build.isonim_review",
      extraInputs = @["src", "tools", "db", "isonim.nimble"])
    testBuildActions.add(reviewToolEdge.action)
    let sourceMetadataEdge = sh.shell(
      command = "python3 tests/test_editor_source_metadata_transactions.py", cacheable = false,
      actionId = "isonim.source_metadata_execute",
      after = @[reviewToolEdge.action],
      extraInputs = @["tests/test_editor_source_metadata_transactions.py", "tests/helpers/own_child_group.py", "tests/fixtures/editor_inspector_project",
        "tools/build_source_catalog.py", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/isonim_review/source_project_lock.nim", drReviewBin])
    testExecuteActions.add(sourceMetadataEdge)

    # The frontend compiler reads the generated Tailwind input.
    let tailwindStylesEdge = node(
      args = @["tools/tailwind-extract.mjs"],
      actionId = "isonim.tailwind_extract",
      extraInputs = @["tools/tailwind-extract.mjs", "package.json", "src"],
      extraOutputs = @["build/tailwind-styles.json", "build/tailwind.css"])
    testBuildActions.add(tailwindStylesEdge)

    var inspectorNativeSourceActions: seq[BuildActionDef] = @[]
    for stem in ["test_editor_inspector_source", "test_editor_source_style_provider"]:
      let edge = sh.shell(
        command = "python3 tests/" & stem & ".py", cacheable = false,
        actionId = "isonim.inspector_native_execute." & stem,
        after = @[reviewToolEdge.action],
        extraInputs = @["tests/" & stem & ".py", "tests/fixtures/editor_inspector_project",
          "tools/build_source_catalog.py", "tools/isonim_review", "src", drReviewBin])
      inspectorNativeSourceActions.add(edge)
      testExecuteActions.add(edge)
    let sourceBindingsGuiEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s node tests/test_editor_source_bindings_gui.mjs", cacheable = false,
      actionId = "isonim.inspector_bindings_gui_execute", after = @[reviewToolEdge.action, tailwindStylesEdge],
      extraInputs = @["tests/test_editor_source_bindings_gui.mjs", "tests/fixtures/editor_inspector_project",
        "examples/source_project/editor.nim", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py", "src",
        "build/tailwind-styles.json", drReviewBin])
    inspectorNativeSourceActions.add(sourceBindingsGuiEdge)
    testExecuteActions.add(sourceBindingsGuiEdge)
    discard collect("test-editor-inspector-native-source", inspectorNativeSourceActions)

    let controlCliEdge = sh.shell(
      command = "cp build/bin/isonim-review build/bin/isonim",
      actionId = "isonim.tool_build.isonim",
      after = @[reviewToolEdge.action],
      extraInputs = @[drReviewBin], extraOutputs = @["build/bin/isonim"])
    testBuildActions.add(controlCliEdge)
    let controlBrowserEdge = sh.shell(
      command = "just editor-control-build", extraEnv = inGraphJustEnv,
      actionId = "isonim.control_build.browser",
      extraInputs = @["src", "tests/helpers/editor_control_workspace.nim", "Justfile", "package.json"],
      extraOutputs = @["build/editor-control"])
    testBuildActions.add(controlBrowserEdge)
    let chatBrowserEdge = sh.shell(
      command = "just editor-chat-build", extraEnv = inGraphJustEnv,
      actionId = "isonim.chat_activity_build.browser",
      extraInputs = @["src", "tests/helpers/editor_chat_workspace.nim", "Justfile", "package.json"],
      extraOutputs = @["build/editor-chat"])
    testBuildActions.add(chatBrowserEdge)
    testExecuteActions.add(node(
      args = @["tests/test_editor_chat_activity_gui.mjs"],
      actionId = "isonim.chat_activity_execute.gui",
      after = @[chatBrowserEdge],
      extraInputs = @["tests/test_editor_chat_activity_gui.mjs", "tests/fixtures/chat-session-events.json", "build/editor-chat"]))
    let admissionGuiEdge = sh.shell(
      command = "node tests/test_editor_admission_gui.mjs", cacheable = false,
      actionId = "isonim.chat_activity_execute.admission_gui",
      after = @[chatBrowserEdge],
      extraInputs = @["tests/test_editor_admission_gui.mjs", "build/editor-chat"])
    testExecuteActions.add(admissionGuiEdge)
    discard collect("test-editor-admission", @[admissionGuiEdge])
    # The deferred flush drains before the next paint (headless Chromium).
    let deferredPaintBuildEdge = sh.shell(
      command = "just deferred-flush-paint-build",
      actionId = "isonim.deferred_flush_paint_build.browser",
      extraInputs = @["src", "tests/helpers/deferred_flush_paint.nim", "tests/config.nims", "Justfile"],
      extraOutputs = @["build/deferred-flush-paint"])
    testBuildActions.add(deferredPaintBuildEdge)
    testExecuteActions.add(sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_deferred_flush_paint.mjs", cacheable = false,
      actionId = "isonim.deferred_flush_paint_execute.browser",
      after = @[deferredPaintBuildEdge],
      extraInputs = @["tests/test_deferred_flush_paint.mjs", "build/deferred-flush-paint", "package.json"]))
    let popupBrowserEdge = sh.shell(
      command = "just editor-popup-build", extraEnv = inGraphJustEnv,
      actionId = "isonim.popup_build.browser",
      extraInputs = @["src", "tests/helpers/editor_popup_workspace.nim", "tests/helpers/core_owner_hmr.nim", "Justfile", "package.json"],
      extraOutputs = @["build/editor-popup"])
    testBuildActions.add(popupBrowserEdge)

    let inspectorBrowserEdge = sh.shell(
      command = "just editor-inspector-build", extraEnv = inGraphJustEnv, actionId = "isonim.c2_build.inspector",
      after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/helpers/editor_popup_workspace.nim", "Justfile", "package.json", "build/tailwind-styles.json"],
      extraOutputs = @["build/editor-inspector"])
    testBuildActions.add(inspectorBrowserEdge)
    let c3GuiEdge = sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_color_picker_gui.mjs", cacheable = false,
      actionId = "isonim.c3_execute.color_picker_gui",
      after = @[inspectorBrowserEdge, reviewToolEdge.action],
      extraInputs = @["tests/test_editor_color_picker_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tests/helpers/shown_tooltip.mjs", "tests/helpers/stop_editor_server.mjs", "tests/fixtures/editor_inspector_project", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py",
        "build/editor-inspector", drReviewBin])
    testExecuteActions.add(c3GuiEdge)
    let c2GuardEdge = sh.shell(
      command = "python3 tests/test_nim_js_guard.py", cacheable = false,
      actionId = "isonim.c2_execute.js_guard_controls",
      extraInputs = @["tests/test_nim_js_guard.py", "tools/run_nim_js_test.py"])
    testExecuteActions.add(c2GuardEdge)
    c2HeadlessActions.add(c2GuardEdge)
    var c2SourceActions: seq[BuildActionDef] = @[]
    for stem in ["test_editor_fill_readonly_gui", "test_editor_inspector_source_gui", "test_editor_native_reset_gui", "test_editor_native_compiled_reset_gui", "test_editor_native_compiled_scope_sides_gui"]:
      let edge = sh.shell(
        command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/" & stem & ".mjs", cacheable = false,
        actionId = "isonim.c2_execute." & stem,
        after = @[inspectorBrowserEdge, reviewToolEdge.action],
        extraInputs = @["tests/" & stem & ".mjs", "tests/helpers/editor_control_peer.py",
          "tests/helpers/shown_tooltip.mjs", "tests/helpers/stop_editor_server.mjs", "tests/fixtures/editor_inspector_project", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py",
          "build/editor-inspector", drReviewBin])
      c2SourceActions.add(edge)
      testExecuteActions.add(edge)

    let popupGeometryEdge = sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_popover_geometry.mjs", cacheable = false,
      actionId = "isonim.popup_execute.geometry",
      extraInputs = @["tests/test_editor_popover_geometry.mjs", "src/isonim/editor/views/widgets/anchored_popover.js"])
    let popupOwnerHmrEdge = sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_core_owner_hmr.mjs", cacheable = false,
      actionId = "isonim.popup_execute.owner_hmr",
      after = @[popupBrowserEdge],
      extraInputs = @["tests/test_core_owner_hmr.mjs", "tests/helpers/core_owner_hmr.nim", "build/editor-popup/core-owner-hmr.js"])
    let popupGuiEdge = sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_popup_gui.mjs", cacheable = false,
      actionId = "isonim.popup_execute.gui",
      after = @[popupBrowserEdge, reviewToolEdge.action],
      extraInputs = @["tests/test_editor_popup_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py", "examples/source_project",
        "build/editor-popup", drReviewBin])
    let popupSelectionRestoreEdge = sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_selection_restore_gui.mjs", cacheable = false,
      actionId = "isonim.popup_execute.selection_restore",
      after = @[popupBrowserEdge, reviewToolEdge.action],
      extraInputs = @["tests/test_editor_selection_restore_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py", "examples/source_project",
        "build/editor-popup", drReviewBin])
    testExecuteActions.add(popupOwnerHmrEdge)
    testExecuteActions.add(popupGeometryEdge)
    testExecuteActions.add(popupSelectionRestoreEdge)
    testExecuteActions.add(popupGuiEdge)
    # Explicit integration with the real metacraft-web consumer adapter. It is
    # outside default tests: public developers need not have the private repo.
    # An explicit invocation fails if its required sibling/import is absent.
    let colorSourceEdge = sh.shell(
      command = "just test-editor-color-source", extraEnv = inGraphJustEnv, cacheable = false,
      actionId = "isonim.popup_execute.consumer_source",
      extraInputs = @["tests/test_editor_color_source.nim", "Justfile"])
    discard collect("test-editor-color-source", @[colorSourceEdge])
    let sourceBrowserEdge = sh.shell(
      command = "just source-editor-build", extraEnv = inGraphJustEnv,
      actionId = "isonim.source_build.browser",
      extraInputs = @["src", "examples/source_project", "tools/build_source_catalog.py", "Justfile", "package.json"],
      extraOutputs = @["build/editor-source", "examples/source_project/.isonim/catalog.json"])
    testBuildActions.add(sourceBrowserEdge)
    # Explicit real-account acceptance target: no automatic availability skip and
    # no model playback. Keep account-dependent inference out of the default suite.
    let authoringBrowserEdge = sh.shell(
      command = "just editor-authoring-build", extraEnv = inGraphJustEnv,
      actionId = "isonim.authoring_build.browser",
      extraInputs = @["src", "tests/helpers/editor_authoring_workspace.nim", "Justfile", "package.json"],
      extraOutputs = @["build/editor-authoring"])
    let preparationClockPythonEdge = pythonUnittest.run(
      source = "tests/test_editor_preparation_clock.py",
      actionId = "isonim.scenario_execute.preparation_clock_python",
      extraInputs = @["tests/test_editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.py"])
    # Honor the same host-selected Node used by the official browser/scenario
    # runners. Tests always execute; an unsupported selected runtime fails.
    let preparationClockNodeEdge = sh.shell(
      command = "\"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_preparation_clock.mjs", cacheable = false,
      actionId = "isonim.scenario_execute.preparation_clock_node",
      extraInputs = @["tests/test_editor_preparation_clock.mjs", "tests/helpers/editor_preparation_clock.mjs"])
    testExecuteActions.add(preparationClockPythonEdge)
    testExecuteActions.add(preparationClockNodeEdge)
    discard collect("test-editor-preparation-clock", @[preparationClockPythonEdge, preparationClockNodeEdge])
    let authoringEvidenceEdge = pythonUnittest.run(
      source = "tests/test_editor_authoring_evidence.py",
      actionId = "isonim.authoring_execute.evidence",
      extraInputs = @["tests/test_editor_authoring_evidence.py", "tests/helpers/editor_authoring_evidence.py"])
    testExecuteActions.add(authoringEvidenceEdge)
    let scenarioCleanupEdge = pythonUnittest.run(
      source = "tests/test_editor_scenario_cleanup.py",
      actionId = "isonim.authoring_execute.cleanup",
      extraInputs = @[
        "tests/helpers/editor_provider_closure.py", "tests/helpers/editor_scenario_registration.py",
        "tests/helpers/editor_sdk_runtime.py", "tests/helpers/editor_workspace_roles.py",
        "tests/helpers/harbor_consumer.py",
        "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs", "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py"])
    let closeAckEdge = node(
      args = @["tests/test_editor_close_ack.mjs"],
      actionId = "isonim.authoring_execute.close_ack",
      extraInputs = @["tests/test_editor_close_ack.mjs", "tests/helpers/editor_close_ack.mjs"])
    fullWorkspaceActions.add(scenarioCleanupEdge)
    testExecuteActions.add(closeAckEdge)
    let authoringResponsesEdge = pythonUnittest.run(
      source = "tests/test_editor_authoring_responses.py",
      actionId = "isonim.authoring_execute.responses",
      extraInputs = @["tests/helpers/editor_authoring_responses.py"])
    let assistantEvidenceEdge = pythonUnittest.run(
      source = "tests/test_editor_authoring_assistant_evidence.py",
      actionId = "isonim.authoring_execute.assistant_text",
      extraInputs = @[
        "tests/helpers/editor_authoring_responses.py",
        "tests/helpers/editor_authoring_assistant_evidence.py", "tests/helpers/editor_authoring_evidence.py"])
    testExecuteActions.add(assistantEvidenceEdge)
    let providerClosureEdge = pythonUnittest.run(
      source = "tests/test_editor_provider_closure.py",
      actionId = "isonim.authoring_execute.provider_closure",
      extraInputs = @["tests/helpers/own_child_group.py", "tests/helpers/editor_provider_closure.py", "tests/helpers/editor_provider_wire.py"])
    testExecuteActions.add(providerClosureEdge)
    let sdkProtocolEdge = node(
      args = @["tests/test_editor_sdk_protocol_observer.mjs"],
      actionId = "isonim.authoring_execute.sdk_protocol",
      extraInputs = @["tests/test_editor_sdk_protocol_observer.mjs", "tests/helpers/editor_sdk_native_observer.mjs"])
    let sdkKernelEdge = node(
      args = @["tests/test_editor_sdk_kernel_evidence.mjs"],
      actionId = "isonim.authoring_execute.sdk_kernel",
      extraInputs = @["tests/test_editor_sdk_kernel_evidence.mjs", "tests/helpers/editor_sdk_kernel_evidence.mjs"])
    testExecuteActions.add(sdkKernelEdge)
    testExecuteActions.add(authoringResponsesEdge)
    testExecuteActions.add(sdkProtocolEdge)
    discard collect("test-editor-authoring-evidence", @[preparationClockPythonEdge, preparationClockNodeEdge, authoringEvidenceEdge, scenarioCleanupEdge, closeAckEdge, authoringResponsesEdge, assistantEvidenceEdge, sdkProtocolEdge, sdkKernelEdge, providerClosureEdge])
    # Runtime selection is a fresh host fact, never a cached pass. The consumer
    # actually authenticates this declared output and every selected package byte.
    # Explicit provider selection stays caller-owned; missing/incompatible fails.
    let sdkRuntimeEdge = sh.shell(
      command = "python3 tests/helpers/editor_sdk_runtime.py build/editor-sdk-runtime.json",
      actionId = "isonim.authoring_runtime.sdk_closure", cacheable = false,
      extraInputs = @["tests/helpers/editor_sdk_runtime.py"],
      extraOutputs = @["build/editor-sdk-runtime.json"])
    let sdkRuntimeValidationEdge = sh.shell(
      command = "python3 tests/test_editor_sdk_runtime.py",
      actionId = "isonim.authoring_execute.sdk_runtime_validation", cacheable = false,
      after = @[sdkRuntimeEdge],
      extraInputs = @["build/editor-sdk-runtime.json", "tests/test_editor_sdk_runtime.py", "tests/helpers/editor_sdk_runtime.py"])
    let sdkNativeEdge = sh.shell(
      command = "python3 tests/test_editor_sdk_native_controls.py",
      actionId = "isonim.authoring_execute.sdk_native", cacheable = false,
      after = @[sdkRuntimeValidationEdge, sdkProtocolEdge, sdkKernelEdge],
      extraInputs = @["build/editor-sdk-runtime.json", "tests/test_editor_sdk_native_controls.py",
        "tests/helpers/editor_sdk_native_initialization.mjs", "tests/helpers/editor_sdk_runtime.py",
        "tests/helpers/editor_sdk_native_observer.mjs", "tests/helpers/editor_sdk_delivery_evidence.mjs", "tests/helpers/editor_sdk_kernel_evidence.mjs",
        "tests/helpers/editor_real_provider.py", "tests/helpers/editor_provider_wire.py", "tests/helpers/editor_provider_closure.py", "tools/agent_session_launcher.py", "prompts/ai-assistant.md"])
    discard collect("editor-authoring-runtime", @[sdkRuntimeEdge])
    discard collect("test-editor-sdk-native", @[sdkNativeEdge])
    let responseSequencingEdge = sh.shell(
      command = "python3 tests/test_editor_authoring_response_sequencing.py",
      actionId = "isonim.authoring_execute.response_sequencing", cacheable = false,
      after = @[controlCliEdge, authoringBrowserEdge, authoringResponsesEdge, assistantEvidenceEdge],
      extraInputs = @["tests/test_editor_authoring_response_sequencing.py", "tests/test_editor_scripted_terminal_fence.py", "tests/test_editor_authoring_real_gui.mjs",
        "tests/scenarios/agent-harbor/authoring-response-sequencing.yaml", "tests/helpers/editor_authoring_operations.py",
        "tests/helpers/editor_authoring_responses.py", "tests/helpers/editor_authoring_assistant_evidence.py", "tests/helpers/editor_close_ack.mjs",
        "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs", "tests/helpers/editor_scenario_provider.py", "tests/helpers/editor_provider_wire.py", "tests/helpers/editor_provider_closure.py",
        "tests/helpers/editor_sdk_runtime.py", "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py", "tests/helpers/editor_scenario_barrier.py",
        "tools/editor_agent_env.py", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "build/bin/isonim", "build/editor-authoring",
        "../web-site-prototypes/grip/isonim/src", "../web-site-prototypes/grip/isonim/tools",
        "../web-site-prototypes/grip/isonim/.isonim/source-project.json"])
    discard collect("test-editor-authoring-response-sequencing", @[responseSequencingEdge])
    let authoringRealEdge = sh.shell(
      command = "python3 tests/test_editor_authoring_real.py", cacheable = false,
      actionId = "isonim.authoring_execute.real_claude",
      after = @[controlCliEdge, authoringBrowserEdge, authoringEvidenceEdge, scenarioCleanupEdge, closeAckEdge, authoringResponsesEdge, assistantEvidenceEdge, sdkNativeEdge],
      extraInputs = @["build/editor-sdk-runtime.json", "tests/test_editor_authoring_real.py", "tests/test_editor_authoring_real_gui.mjs",
        "tests/helpers/editor_sdk_runtime.py", "tests/helpers/editor_sdk_native_observer.mjs", "tests/helpers/editor_sdk_delivery_evidence.mjs", "tests/helpers/editor_sdk_kernel_evidence.mjs",
        "tests/helpers/editor_authoring_operations.py", "tests/helpers/editor_authoring_responses.py", "tests/helpers/editor_authoring_assistant_evidence.py",
        "tests/helpers/editor_authoring_evidence.py", "tests/helpers/editor_close_ack.mjs",
        "tests/helpers/editor_real_provider.py", "tests/helpers/editor_provider_wire.py", "tests/helpers/editor_provider_closure.py", "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs",
        "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py", "prompts/ai-assistant.md",
        "tools/agent_session_launcher.py", "tools/editor_agent_env.py", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json",
        "build/bin/isonim", "build/editor-authoring", "../web-site-prototypes/grip/isonim/src",
        "../web-site-prototypes/grip/isonim/tools", "../web-site-prototypes/grip/isonim/.isonim/source-project.json"])
    discard collect("test-editor-authoring-real", @[authoringRealEdge])
    # Official private Harbor scenarios: absence of the sibling is optional;
    # provider/build/runtime failure when present remains a real failed test.
    let scenarioHostEdge = buildNimUnittest.build(
      source = "tests/test_editor_scenario_host.nim",
      binary = "build/bin/editor-scenario-host",
      defines = isonimDefines,
      paths = isonimPaths,
      actionId = "isonim.scenario_build.native_host",
      extraInputs = @["src", "tests/test_editor_scenario_host.nim"])
    testBuildActions.add(scenarioHostEdge.action)
    let scenarioNativeEdge = pythonUnittest.run(
      source = "tests/test_editor_scenarios.py",
      actionId = "isonim.scenario_execute.native",
      after = @[controlCliEdge, sourceBrowserEdge, scenarioHostEdge.action, preparationClockPythonEdge, preparationClockNodeEdge],
      extraInputs = @[
        "tests/helpers/editor_process_observer.py", "tests/helpers/editor_provider_closure.py",
        "tests/helpers/editor_sdk_runtime.py", "tests/helpers/editor_workspace_roles.py",
        "tests/helpers/harbor_consumer.py", "tests/helpers/own_child_group.py",
        "tests/test_editor_scenarios.py", "tests/helpers/editor_context_evidence.py", "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs",
        "tests/helpers/editor_scenario_provider.py", "tests/helpers/editor_scenario_barrier.py",
        "tests/helpers/editor_scenario_network_probe.py", "tests/helpers/editor_scenario_filesystem_probe.py", "tests/helpers/editor_scenario_registration.py", "repro.nim",
        "tests/scenarios/agent-harbor/editor-workflows.yaml", "tests/scenarios/agent-harbor/README.md", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json",
        "tools/editor_agent_env.py", "tools/agent_session_launcher.py", "prompts/ai-assistant.md", "examples/source_project", "build/bin/editor-scenario-host",
        "build/bin/isonim", "build/editor-source"])
    fullWorkspaceActions.add(scenarioNativeEdge)
    let harborOutputModesEdge = pythonUnittest.run(
      source = "tests/test_editor_harbor_output_modes.py",
      actionId = "isonim.scenario_execute.harbor_output_modes",
      after = @[controlCliEdge, sourceBrowserEdge, preparationClockPythonEdge],
      extraInputs = @[
        "tests/helpers/editor_provider_closure.py", "tests/helpers/editor_workspace_roles.py",
        "tests/helpers/harbor_consumer.py",
        "tests/test_editor_harbor_output_modes.py", "tests/helpers/editor_scenario_runtime.py",
        "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py", "tests/helpers/editor_preparation_clock.py",
        "tests/helpers/editor_scenario_registration.py", "tests/helpers/editor_sdk_runtime.py",
        "tests/helpers/editor_scenario_provider.py", "tests/helpers/editor_scenario_barrier.py",
        "tests/helpers/editor_scenario_network_probe.py", "tests/helpers/editor_scenario_filesystem_probe.py",
        "tests/scenarios/agent-harbor/editor-workflows.yaml", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/editor_agent_env.py",
        "tools/agent_session_launcher.py", "tools/build_source_catalog.py", "examples/source_project",
        "prompts/ai-assistant.md", drReviewBin, "build/bin/isonim", "build/editor-source", "repro.nim"])
    fullWorkspaceActions.add(harborOutputModesEdge)
    discard collect("test-editor-harbor-output-modes", @[harborOutputModesEdge])
    let scenarioStressEdge = pythonUnittest.run(
      source = "tests/test_editor_scenario_stress.py",
      actionId = "isonim.scenario_execute.stream_ownership",
      after = @[controlCliEdge, sourceBrowserEdge, scenarioHostEdge.action, preparationClockPythonEdge, preparationClockNodeEdge],
      extraInputs = @[
        "tests/helpers/editor_process_observer.py", "tests/helpers/editor_provider_closure.py",
        "tests/helpers/editor_sdk_runtime.py", "tests/helpers/editor_workspace_roles.py",
        "tests/helpers/harbor_consumer.py", "tests/helpers/own_child_group.py",
        "tests/test_editor_scenario_stress.py", "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs",
        "tests/helpers/editor_scenario_provider.py", "tests/helpers/editor_scenario_barrier.py",
        "tests/helpers/editor_scenario_network_probe.py", "tests/helpers/editor_scenario_filesystem_probe.py", "tests/helpers/editor_scenario_registration.py", "repro.nim", "tests/scenarios/agent-harbor/editor-workflows.yaml",
        "tests/scenarios/agent-harbor/README.md", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/editor_agent_env.py", "tools/agent_session_launcher.py", "prompts/ai-assistant.md",
        "examples/source_project", "build/bin/editor-scenario-host", "build/bin/isonim", "build/editor-source"])
    fullWorkspaceActions.add(scenarioStressEdge)
    let scenarioGuiEdge = pythonUnittest.run(
      source = "tests/run_editor_scenarios_gui.py",
      actionId = "isonim.scenario_execute.gui",
      after = @[controlCliEdge, sourceBrowserEdge, preparationClockPythonEdge, preparationClockNodeEdge],
      extraInputs = @[
        "tests/helpers/editor_process_observer.py", "tests/helpers/editor_sdk_runtime.py",
        "tests/helpers/editor_workspace_roles.py", "tests/helpers/harbor_consumer.py",
        "tests/helpers/own_child_group.py",
        "tests/run_editor_scenarios_gui.py", "tests/test_editor_scenarios_gui.mjs",
        "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs", "tests/helpers/editor_scenario_provider.py", "tests/helpers/editor_provider_wire.py", "tests/helpers/editor_provider_closure.py",
        "tests/helpers/editor_scenario_barrier.py", "tests/helpers/editor_scenario_network_probe.py", "tests/helpers/editor_scenario_filesystem_probe.py", "tests/helpers/editor_scenario_registration.py", "repro.nim",
        "tests/scenarios/agent-harbor/editor-workflows.yaml", "tests/scenarios/agent-harbor/README.md",
        "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/editor_agent_env.py", "tools/agent_session_launcher.py", "prompts/ai-assistant.md", "examples/source_project",
        "build/bin/isonim", "build/editor-source"])
    fullWorkspaceActions.add(scenarioGuiEdge)

    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_source_project.py",
      actionId = "isonim.source_execute.native",
      after = @[controlCliEdge],
      extraInputs = @["tests/helpers/own_child_group.py", "tests/test_editor_source_project.py", "examples/source_project", "tools/build_source_catalog.py", "build/bin/isonim"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_native_acp_shutdown.py",
      actionId = "isonim.source_execute.native_acp_shutdown",
      after = @[controlCliEdge],
      extraInputs = @["tests/helpers/own_child_group.py", "tests/test_editor_native_acp_shutdown.py", "tests/helpers/review_daemon_token.py",
        "tests/helpers/editor_process_observer.py",
        "tests/helpers/editor_control_peer.py",
        "tools/editor_agent_env.py", "build/bin/isonim"]))
    testExecuteActions.add(node(
      args = @["tests/test_editor_source_gui.mjs"],
      actionId = "isonim.source_execute.gui_cli",
      after = @[controlCliEdge, sourceBrowserEdge],
      extraInputs = @["tests/test_editor_source_gui.mjs", "tests/helpers/editor_control_peer.py", "examples/source_project",
        "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "build/bin/isonim", "build/editor-source"]))

    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_css_grammar_data.py",
      actionId = "isonim.css_values_execute.grammar_data",
      extraInputs = @["tests/test_css_grammar_data.py", "tools/css-grammar",
        "src/isonim/css/values/definitions.nim"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_agent_env.py",
      actionId = "isonim.control_execute.agent_env",
      after = @[reviewToolEdge.action],
      extraInputs = @["tools/editor_agent_env.py", "tests/test_editor_agent_env.py",
        "tests/helpers/review_daemon_token.py", drReviewBin]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_cli_wait.py",
      actionId = "isonim.control_execute.cli_wait",
      after = @[controlCliEdge],
      extraInputs = @["tests/test_editor_cli_wait.py", "tools/isonim_review/cmd_editor.nim", "build/bin/isonim"]))
    testExecuteActions.add(node(
      args = @["tests/test_editor_control_gui.mjs"],
      actionId = "isonim.control_execute.gui_cli",
      after = @[controlCliEdge, controlBrowserEdge],
      extraInputs = @["tests/test_editor_control_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/editor_agent_env.py", "build/bin/isonim", "build/editor-control"]))

    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_owned_child.py",
      actionId = "isonim.chat_execute.owned_child",
      extraInputs = @["tests/test_owned_child.py", "tools/owned_child.py"]))
    testExecuteActions.add(node(
      args = @["--test", "tests/test_own_child_group.mjs"],
      actionId = "isonim.chat_execute.own_child_group",
      extraInputs = @["tests/test_own_child_group.mjs", "tools/own_child_group.mjs"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_server.py",
      actionId = "isonim.chat_execute.editor_server",
      after = @[reviewToolEdge.action],
      extraInputs = @["tests/test_editor_server.py", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", drReviewBin,
        "examples/source_project", "tools/build_source_catalog.py", "tests/helpers/editor_control_peer.py", "src"]))
    # The launcher's consumer-bridge contract against the private
    # metacraft-web consumer (../metacraft-web). Outside default tests, as
    # ``colorSourceEdge`` is: an explicit acceptance edge that fails, never
    # skips, when the sibling is absent. Uncacheable because its subject is a
    # sibling this graph does not declare.
    let editorServerMetacraftWebEdge = sh.shell(
      command = "python3 tests/test_editor_server_metacraft_web.py", cacheable = false,
      actionId = "isonim.chat_execute.editor_server_metacraft_web",
      after = @[reviewToolEdge.action],
      extraInputs = @["tests/test_editor_server_metacraft_web.py", "tests/test_editor_server.py",
        "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", drReviewBin, "examples/source_project",
        "tools/build_source_catalog.py", "tests/helpers/editor_control_peer.py", "src"])
    discard collect("test-editor-server-metacraft-web", @[editorServerMetacraftWebEdge])
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_server_artifacts.py",
      actionId = "isonim.chat_execute.editor_server_artifacts",
      extraInputs = @["tests/test_editor_server_artifacts.py", "tools/editor_server.py", "tools/owned_child.py",
        "tools/editor_shutdown.json"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_server_binds_loopback_by_default.py",
      actionId = "isonim.chat_execute.editor_server_loopback",
      extraInputs = @["tests/test_editor_server_binds_loopback_by_default.py", "tools/editor_server.py", "tools/owned_child.py",
        "tools/editor_shutdown.json"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_server_tui_bridge_token.py",
      actionId = "isonim.chat_execute.editor_server_tui_bridge_token",
      extraInputs = @["tests/test_editor_server_tui_bridge_token.py", "tools/editor_server.py", "tools/owned_child.py",
        "tools/editor_shutdown.json"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_editor_server_review_token.py",
      actionId = "isonim.chat_execute.editor_server_review_token",
      after = @[reviewToolEdge.action],
      extraInputs = @["tests/test_editor_server_review_token.py", "tools/editor_server.py", "tools/owned_child.py",
        "tools/editor_shutdown.json", drReviewBin]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_agent_session_launcher.py",
      actionId = "isonim.chat_execute.launcher",
      extraInputs = @["tests/test_agent_session_launcher.py", "tools/agent_session_launcher.py"]))
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_harbor_route_lifecycle.py",
      actionId = "isonim.chat_execute.route_lifecycle",
      after = @[reviewToolEdge.action],
      extraInputs = @["tests/test_harbor_route_lifecycle.py", "tests/helpers/review_daemon_token.py",
        "tests/helpers/editor_context_snapshot.nim",
        "tests/helpers/editor_context_evidence.py", "tests/helpers/editor_context_wire.nim",
        "tests/test_design_review_class_quota.nim", "tools/tailwind-extract.mjs", "package.json", "src", drReviewBin]))
    fullWorkspaceActions.add(pythonUnittest.run(
      source = "tests/test_editor_process_observer.py",
      actionId = "isonim.chat_execute.process_observer",
      extraInputs = @[
        "tests/helpers/editor_provider_closure.py", "tests/helpers/editor_workspace_roles.py",
        "tests/helpers/harbor_consumer.py",
        "tests/test_editor_process_observer.py", "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py",
        "tests/helpers/editor_context_evidence.py", "tests/test_editor_harbor_scenario.py",
        "tests/helpers/editor_scenario_runtime.py", "tests/helpers/editor_sdk_runtime.py",
        "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_scenario_registration.py",
        "tests/helpers/owned_cli_pg_processes.py"]))
    # Optional private producer acceptance. With the sibling present, the built
    # official scenario provider must be configured and all real boundaries run.
    # The script delegates producer compilation/environment to the local launcher.
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_design_review_harbor_preparation.py",
      actionId = "isonim.chat_execute.harbor_preparation",
      after = @[controlCliEdge],
      extraInputs = @["tests/test_design_review_harbor_preparation.py", "tests/helpers/review_daemon_token.py",
        "tests/helpers/repro_workspace_fixture.py", "tools/editor_shutdown.json",
        "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py",
        "isonim.nimble", "tools/isonim_review", drReviewBin, "build/bin/isonim"]))
    # The same suite from inside a workspace that declares another Harbor: it
    # declares its own fixture Harbor rather than rely on having no workspace.
    testExecuteActions.add(pythonUnittest.run(
      source = "tests/test_design_review_harbor_preparation_workspace.py",
      actionId = "isonim.chat_execute.harbor_preparation_workspace",
      after = @[controlCliEdge],
      extraInputs = @["tests/test_design_review_harbor_preparation_workspace.py",
        "tests/test_design_review_harbor_preparation.py", "tests/helpers/review_daemon_token.py",
        "tests/helpers/repro_workspace_fixture.py", "tools/editor_shutdown.json",
        "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py",
        "tests/helpers/editor_workspace_roles.py", "isonim.nimble", "tools/isonim_review", drReviewBin,
        "build/bin/isonim"]))

    fullWorkspaceActions.add(pythonUnittest.run(
      source = "tests/test_editor_harbor_scenario.py",
      actionId = "isonim.chat_execute.harbor_scenario",
      after = @[reviewToolEdge.action],
      extraInputs = @[
        "tests/helpers/editor_workspace_roles.py", "tests/helpers/harbor_consumer.py",
        "tests/test_editor_harbor_scenario.py", "tests/helpers/review_daemon_token.py",
        "tests/helpers/editor_context_evidence.py",
        "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py",
        "tests/scenarios/agent-harbor/editor-session-continuity.yaml", drReviewBin]))

    let fakeAcpToolEdge = buildNimUnittest.build(
      source = "tests/helpers/fake_acp_agent.nim",
      binary = drFakeAcpBin,
      defines = isonimDefines,
      paths = isonimPaths,
      actionId = "isonim.tool_build.fake_acp_agent",
      extraInputs = @["src", "tests/helpers", "isonim.nimble"])
    testBuildActions.add(fakeAcpToolEdge.action)

    let benchToolEdge = buildNimUnittest.build(
      source = "bench/design_review_bench.nim",
      binary = drBenchBin,
      defines = isonimDefines,
      paths = isonimPaths,
      actionId = "isonim.tool_build.design_review_bench",
      extraInputs = @["src", "bench", "db", "isonim.nimble"])
    testBuildActions.add(benchToolEdge.action)

    # Per design-review test: a BUILD edge (into ``test-builds``) + an
    # EXECUTE edge routed through the capacity-1 serial pool, declaring the
    # tool binaries it spawns via ``requiredBinaries``.
    const designReviewPool = "isonim.design-review-serial"
    for s in isonimDesignReviewSpecs:
      let source = "tests/" & s.stem & ".nim"
      let binary = "build/test-bin/" & s.stem
      let edge = buildNimUnittest.build(
        source = source,
        binary = binary,
        defines = isonimDefines,
        paths = isonimPaths,
        actionId = "isonim.dr_build." & s.stem,
        # ``db`` (migrations SQL) + ``tests/helpers`` (the PgFixture /
        # FakeBridge / fake-acp helpers) are declared inputs alongside
        # ``src`` so a fixture/migration edit invalidates the affected
        # design-review edges.
        # ``src`` compiles in tools/editor_shutdown.json (shutdown_policy's
        # staticRead), so every edge declares it. The review tool's modules
        # (tools/isonim_review: config, cmd_init, cmd_db_health, local_harbor
        # and the files they compile in) are imported by many of these tests,
        # directly or through tests/helpers (design_review_http_fixture), so
        # every edge declares the folder rather than a per-test list that
        # would miss the next importer. The Harbor build and local Harbor
        # tests import local_harbor, which embeds tools/owned_child.py.
        extraInputs = @["src", "db", "tests/helpers", "isonim.nimble",
          "tools/editor_shutdown.json", "tools/isonim_review"] &
          (if s.stem in ["test_design_review_harbor_build",
                         "test_design_review_local_harbor"]:
            @["tools/owned_child.py"]
          else: @[]))
      testBuildActions.add(edge.action)
      var req: seq[string] = @[]
      if drNeedsReview in s.needs: req.add drReviewBin
      if drNeedsFakeAcp in s.needs: req.add drFakeAcpBin
      if drNeedsBench in s.needs: req.add drBenchBin
      let executeEdge = edge.testBinary.run(
        actionId = "isonim.dr_execute." & s.stem,
        pool = designReviewPool,
        poolUnits = 1'u32,
        requiredBinaries = req,
        registerImplicitName = false)
      testExecuteActions.add(executeEdge)
      coveredLegs.add((legKey(jlNimC, source, "", []), executeEdge, true))

    # --- JS-backend suite (set (A), FUP-E2) --------------------------------
    # Two edges per JS test: a ``nim.js`` BUILD edge (compile the JS back-end
    # to ``build/js-test/<stem>.js``) + a ``node`` EXECUTE edge (run the
    # emitted JS under node). BUILD halves fold into ``test-builds``; EXECUTE
    # halves into ``test``. The JS compiles reuse the SAME ``isonimPaths`` +
    # ``isonimDefines`` as the C corpus — ``tests/config.nims`` applies both
    # sets to ``nim js -r`` too, so the edge reproduces the repo's own JS
    # compile environment (the engine build does not read ``config.nims``).
    #
    # Provisioned utility-class suites must consume actual extracted styles;
    # the optional default-map fallback is not a substitute for those inputs.
    # The repo generates them with ``just build-tailwind``
    # (``node tools/tailwind-extract.mjs`` → the real Tailwind v4 CLI), modelled
    # as a ``node`` BUILD edge retained in the JS consumers' ``after`` lists.
    # node_modules (``@tailwindcss/cli`` + deps) is a
    # bootstrap prerequisite the same way the flake dev shell is — the repo's
    # own ``build-tailwind`` recipe runs ``[ -d node_modules ] || yarn
    # install`` before the extract; once installed the extract is offline
    # (``npx`` resolves the local install, no network).

    # Production flex-direction selection metadata prerequisite. No source/ACK
    # substitution; standard Just entries execute the strict JS guard.
    let flexMetadataHeadlessEdge = sh.shell(
      command = "just test-editor-flex-metadata-headless", extraEnv = inGraphJustEnv, cacheable = false,
      actionId = "isonim.flex_metadata_execute.headless",
      after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/test_editor_flex_metadata.nim", "tools/run_nim_js_test.py",
        "Justfile", "tests/config.nims", "config.nims", "build/tailwind-styles.json"])
    let flexMetadataBrowserEdge = sh.shell(
      command = "just editor-flex-metadata-build", extraEnv = inGraphJustEnv,
      actionId = "isonim.flex_metadata_build.browser",
      after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/helpers/editor_flex_metadata_workspace.nim",
        "tests/helpers/editor_popup_workspace.nim", "Justfile", "build/tailwind-styles.json"],
      extraOutputs = @["build/editor-flex-metadata"])
    let flexMetadataGuiEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_flex_metadata_gui.mjs",
      cacheable = false, actionId = "isonim.flex_metadata_execute.gui",
      after = @[flexMetadataBrowserEdge, reviewToolEdge.action],
      extraInputs = @["tests/test_editor_flex_metadata_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tests/helpers/stop_editor_server.mjs", "tests/fixtures/editor_inspector_project", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py",
        "build/editor-flex-metadata", drReviewBin])
    testBuildActions.add(flexMetadataBrowserEdge)
    testExecuteActions.add(flexMetadataHeadlessEdge)
    testExecuteActions.add(flexMetadataGuiEdge)
    discard collect("test-editor-flex-metadata", @[flexMetadataHeadlessEdge, flexMetadataGuiEdge])
    discard collect("test-editor-flex-metadata-headless", @[flexMetadataHeadlessEdge])
    discard collect("test-editor-flex-metadata-source", @[flexMetadataGuiEdge])

    # JS execute/build halves are ALSO folded into a dedicated ``js-test`` /
    # ``js-test-builds`` target so ``repro build js-test`` materialises just
    # the JS-backend closure (tailwind extract + ``nim js`` compiles + node
    # runs) — the reprobuild-native analogue of the ``Justfile`` ``test-js``
    # recipe — without pulling the native + design-review corpus.

    # Remaining section/source parity: real source/compiler/browser boundaries.
    let c4aCompoundEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_inspector_compounds_gui.mjs",
      cacheable = false, actionId = "isonim.c4a_execute.compounds",
      after = @[inspectorBrowserEdge, reviewToolEdge.action],
      extraInputs = @["tests/test_editor_inspector_compounds_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tests/helpers/stop_editor_server.mjs", "tests/fixtures/editor_inspector_project", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py",
        "build/editor-inspector", drReviewBin])
    let c4aGestureEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_inspector_gestures_gui.mjs",
      cacheable = false, actionId = "isonim.c4a_execute.gestures",
      after = @[inspectorBrowserEdge, reviewToolEdge.action],
      extraInputs = @["tests/test_editor_inspector_gestures_gui.mjs", "tests/helpers/editor_control_peer.py",
        "tests/helpers/stop_editor_server.mjs", "tests/fixtures/editor_inspector_project", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py",
        "build/editor-inspector", drReviewBin])
    let c4aColorEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_color_parity.mjs",
      cacheable = false, actionId = "isonim.c4a_execute.color_parity",
      after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/test_editor_color_parity.mjs", "tests/helpers/editor_color_validation.nim",
        "config.nims", "tests/config.nims", "build/tailwind-styles.json"])
    var c4aGuiActions = @[c4aCompoundEdge, c4aGestureEdge, c4aColorEdge]
    # The values case runs a native catalog build, `--describe` and the GUI
    # scrub. The editor-stabilisation run `source-style-values-gui-t600`
    # (2026-11-04, isonim 15f6d922f, 24-core host, load 75-94) passed in
    # 285 s against the former 180 s limit, so it declares 420 s.
    for (name, limit) in [("test_editor_source_style_gui", "180s"),
                          ("test_editor_source_style_values_gui", "420s")]:
      let gripEdge = sh.shell(
        command = "timeout --signal=TERM --kill-after=15s " & limit & " \"${ISONIM_SCENARIO_NODE:-node}\" tests/" & name & ".mjs",
        cacheable = false, actionId = "isonim.c4a_execute." & name,
        after = @[tailwindStylesEdge, reviewToolEdge.action],
        extraInputs = @["src", "tests/" & name & ".mjs", "tests/helpers/editor_source_style_workspace.nim",
          "tests/helpers/editor_control_peer.py", "tests/helpers/stop_editor_server.mjs", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json", "tools/build_source_catalog.py",
          "../web-site-prototypes/grip/isonim", "build/tailwind-styles.json", drReviewBin])
      c4aGuiActions.add(gripEdge)
    for action in c4aGuiActions: testExecuteActions.add(action)

    var jsBuildActions: seq[BuildActionDef] = @[tailwindStylesEdge]
    var jsExecuteActions: seq[BuildActionDef] = @[]
    for stem in isonimJsTestSpecs:
      let jsSource = "tests/" & stem & ".nim"
      let jsOut = "build/js-test/" & stem & ".js"
      let pureContent = stem.startsWith("test_content_") or stem == "test_highlight_langs"
      let jsCompileEdge = nim.js(
        source = jsSource,
        output = jsOut,
        # ``nodejs``: ``nim js`` defaults to the BROWSER target, where Nim's
        # ``quit(1)`` (emitted by a failing ``unittest`` ``check``) is a no-op,
        # so ``node`` would exit 0 even on an assertion failure. The repo's own
        # ``nim js -r`` sweep escapes this because ``-r`` auto-adds
        # ``-d:nodejs`` (emits ``process.exit``); this compile-only edge has no
        # ``-r``, so it must add ``-d:nodejs`` itself for ``node`` to propagate
        # the failing exit code to the ``isonim.js_execute.<stem>`` edge.
        defines = isonimDefines & @["nodejs"] & answersDefines(stem),
        paths = isonimPaths,
        hintsOff = true,
        warningsOff = true,
        actionId = "isonim.js_build." & stem,
        after = (if pureContent: @[] else: @[tailwindStylesEdge]),
        extraInputs = @["src", "isonim.nimble"] & (if pureContent: @[] else: @["build/tailwind-styles.json"]) & (if stem == "test_editor_renderer_boundaries": @["tests/test_editor_source_scope_labels.nim", "tests/test_editor_shell_chat_lifetime.nim", "tests/helpers/editor_source_scope_label_cases.nim"] else: @[]) & (if stem == "test_static_image_meta": @["tests/fixtures/images"] else: @[]) & (if stem in ["test_highlight_langs", "test_content_highlight_theme"]: @["tests/fixtures/highlight"] else: @[]) & (if stem == "test_content_highlight_theme": @["tests/fixtures/highlight_theme_fixture.nim"] else: @[]))
      testBuildActions.add(jsCompileEdge)
      jsBuildActions.add(jsCompileEdge)
      let guardedC2 = stem in ["test_effects", "test_editor_widget_property_row", "test_editor_color_popover", "test_editor_section_fill", "test_editor_source_scope_row"]
      let pyRunner = stem in ["test_editor_shell_views", "test_editor_shell_controls", "test_editor_renderer_boundaries", "test_editor_preview_mount", "test_editor_source_markup", "test_editor_workspace_refresh", "test_editor_source_write_receipts", "test_editor_save_pipeline", "test_editor_act_time_refusals", "test_editor_aspect_ratio_zero_note", "test_editor_inspector_controls", "test_editor_reset_removal", "test_editor_section_raw_css", "test_editor_section_box_model", "test_editor_section_layout_controls", "test_editor_compound_values", "test_editor_specialized_editors"] or guardedC2 or stem in ["test_editor_chat_view_lifetime", "test_editor_chat_tabs_vm", "test_editor_chat_activity"] or stem == "test_editor_color_picker" or stem in ["test_editor_section_source", "test_editor_section_appearance", "test_editor_section_component_props", "test_editor_section_layout", "test_editor_section_position", "test_editor_section_stroke", "test_editor_section_effects"] or stem in ["test_map_keyed", "test_keyed_clear", "test_keyed_clear_web", "test_deferred_flush", "test_split_effects"] or stem in ["test_async_answered_now", "test_answer_recorder", "test_answer_handoff", "test_stream_loading"] or stem.startsWith("test_css_values_")
      let jsExecuteEdge =
        if pyRunner:
          sh.shell(command = "python3 tools/run_nim_js_test.py " & jsOut, cacheable = false,
            actionId = "isonim.js_execute." & stem, after = @[jsCompileEdge],
            extraInputs = @[jsOut, "tools/run_nim_js_test.py"])
        else:
          node(args = @[jsOut], actionId = "isonim.js_execute." & stem,
            after = @[jsCompileEdge], extraInputs = @[jsOut])
      if stem in ["test_editor_shell_views", "test_editor_shell_controls"]: currentShellActions.add(jsExecuteEdge)
      if stem == "test_editor_renderer_boundaries": rendererBoundaryActions.add(jsExecuteEdge)
      if stem == "test_editor_preview_mount": previewMountActions.add(jsExecuteEdge)
      if stem == "test_editor_source_markup": inspectorFoundationActions.add(jsExecuteEdge)
      if guardedC2: c2HeadlessActions.add(jsExecuteEdge)
      if stem in ["test_editor_color_picker", "test_editor_color_popover"]:
        c3HeadlessActions.add(jsExecuteEdge)
      testExecuteActions.add(jsExecuteEdge)
      if stem in ["test_editor_chat_view_lifetime", "test_editor_chat_tabs_vm", "test_editor_chat_activity"]: chatLifetimeActions.add(jsExecuteEdge)
      if stem in ["test_editor_section_source", "test_editor_source_scope_row", "test_editor_section_component_props"]: sourceLabelActions.add(jsExecuteEdge)
      if stem in ["test_editor_section_appearance", "test_editor_section_component_props", "test_editor_section_layout", "test_editor_section_position", "test_editor_section_stroke", "test_editor_section_effects"]: c4aHeadlessActions.add(jsExecuteEdge)
      jsExecuteActions.add(jsExecuteEdge)
      coveredLegs.add((legKey(jlNimJs, jsSource, "",
        @["nodejs"] & answersDefines(stem)), jsExecuteEdge, pyRunner))
      if pureContent: contentJsActions.add(jsExecuteEdge)
      if stem in ["test_editor_color_popover", "test_signals"]: popupHeadlessActions.add(jsExecuteEdge)

    # FUP-J — JS compile-only stems: a ``nim.js`` BUILD edge with NO node
    # execute edge (the ``test-editor`` recipe compiles but never runs these).
    for stem in isonimJsCompileOnlySpecs:
      let jsSource = "tests/" & stem & ".nim"
      let jsOut = "build/js-test/" & stem & ".js"
      let jsCompileOnlyEdge = nim.js(
        source = jsSource,
        output = jsOut,
        defines = isonimDefines & @["nodejs"],
        paths = isonimPaths,
        hintsOff = true,
        warningsOff = true,
        actionId = "isonim.js_build." & stem,
        after = @[tailwindStylesEdge],
        extraInputs = @["src", "build/tailwind-styles.json", "isonim.nimble"])
      testBuildActions.add(jsCompileOnlyEdge)
      jsBuildActions.add(jsCompileOnlyEdge)

    let sourceLabelsBrowserEdge = sh.shell(
      command = "just editor-source-labels-build", extraEnv = inGraphJustEnv, cacheable = false,
      actionId = "isonim.source_labels_build.browser", after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/helpers/editor_source_scope_browser.nim", "Justfile", "build/tailwind-styles.json"],
      extraOutputs = @["build/editor-source-labels"])
    let sourceLabelsGuiEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_source_scope_gui.mjs",
      cacheable = false, actionId = "isonim.source_labels_execute.gui", after = @[sourceLabelsBrowserEdge],
      extraInputs = @["tests/test_editor_source_scope_gui.mjs", "build/editor-source-labels"])
    testBuildActions.add(sourceLabelsBrowserEdge)
    testExecuteActions.add(sourceLabelsGuiEdge)
    discard collect("test-editor-source-labels-gui", @[sourceLabelsGuiEdge])
    let previewMountBrowserEdge = sh.shell(
      command = "just editor-preview-mount-build", extraEnv = inGraphJustEnv, cacheable = false,
      actionId = "isonim.preview_mount_build.browser", after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/helpers/editor_preview_mount_browser.nim", "Justfile", "build/tailwind-styles.json"],
      extraOutputs = @["build/editor-preview-mount"])
    let previewMountGuiEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_preview_mount_gui.mjs && timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_page_preview_mount_gui.mjs",
      cacheable = false, actionId = "isonim.preview_mount_execute.gui", after = @[previewMountBrowserEdge],
      extraInputs = @["tests/test_editor_preview_mount_gui.mjs", "tests/test_editor_page_preview_mount_gui.mjs", "build/editor-preview-mount"])
    testBuildActions.add(previewMountBrowserEdge)
    testExecuteActions.add(previewMountGuiEdge)
    discard collect("test-editor-preview-mount", previewMountActions)
    discard collect("test-editor-preview-mount-gui", @[previewMountGuiEdge])
    let rendererBoundaryBrowserEdge = sh.shell(
      command = "just editor-renderer-boundaries-build", extraEnv = inGraphJustEnv, cacheable = false,
      actionId = "isonim.renderer_boundary_build.browser", after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/helpers/editor_renderer_boundary_browser.nim", "Justfile", "build/tailwind-styles.json"],
      extraOutputs = @["build/editor-renderer-boundaries"])
    let rendererBoundaryGuiEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_renderer_boundary_gui.mjs",
      cacheable = false, actionId = "isonim.renderer_boundary_execute.gui", after = @[rendererBoundaryBrowserEdge],
      extraInputs = @["tests/test_editor_renderer_boundary_gui.mjs", "build/editor-renderer-boundaries"])
    testBuildActions.add(rendererBoundaryBrowserEdge)
    testExecuteActions.add(rendererBoundaryGuiEdge)
    discard collect("test-editor-shell-current", currentShellActions)
    discard collect("test-editor-renderer-boundaries", rendererBoundaryActions)
    discard collect("test-editor-renderer-boundaries-gui", @[rendererBoundaryGuiEdge])
    let chatLifetimeBrowserEdge = sh.shell(
      command = "just editor-chat-lifetime-build", extraEnv = inGraphJustEnv, cacheable = false,
      actionId = "isonim.chat_lifetime_build.browser", after = @[tailwindStylesEdge],
      extraInputs = @["src", "tests/helpers/editor_chat_lifetime_browser.nim", "Justfile", "build/tailwind-styles.json"],
      extraOutputs = @["build/editor-chat-lifetime"])
    let chatLifetimeGuiEdge = sh.shell(
      command = "timeout --signal=TERM --kill-after=15s 180s \"${ISONIM_SCENARIO_NODE:-node}\" tests/test_editor_chat_lifetime_gui.mjs",
      cacheable = false, actionId = "isonim.chat_lifetime_execute.gui", after = @[chatLifetimeBrowserEdge],
      extraInputs = @["tests/test_editor_chat_lifetime_gui.mjs", "build/editor-chat-lifetime"])
    testBuildActions.add(chatLifetimeBrowserEdge)
    testExecuteActions.add(chatLifetimeGuiEdge)
    discard collect("test-editor-chat-lifetime-headless", chatLifetimeActions)
    discard collect("test-editor-chat-lifetime-gui", @[chatLifetimeGuiEdge])
    discard collect("test-editor-source-labels", sourceLabelActions)
    discard collect("test-editor-c4a-headless", c4aHeadlessActions)
    discard collect("test-editor-c4a-compounds", @[c4aCompoundEdge])
    discard collect("test-editor-c4a-gestures", @[c4aGestureEdge])
    discard collect("test-editor-c4a-color", @[c4aColorEdge])
    discard collect("test-editor-c4a-grip", c4aGuiActions[3 .. ^1])
    discard collect("test-editor-c4a", c4aHeadlessActions & c4aGuiActions)
    discard collect("test-editor-c3-headless", c3HeadlessActions)
    discard collect("test-editor-c3-source", @[c3GuiEdge])
    discard collect("test-editor-c3", c3HeadlessActions & @[c3GuiEdge, popupGuiEdge])
    discard collect("test-editor-c2-headless", c2HeadlessActions)
    discard collect("test-editor-c2-source", c2SourceActions)
    discard collect("test-editor-c2-lifetime", @[popupOwnerHmrEdge, popupGeometryEdge, popupSelectionRestoreEdge])
    discard collect("test-editor-c2", c2HeadlessActions & c2SourceActions & @[popupOwnerHmrEdge, popupGeometryEdge, popupSelectionRestoreEdge, popupGuiEdge])
    discard collect("test-editor-popup", popupHeadlessActions & @[popupOwnerHmrEdge, popupGeometryEdge, popupSelectionRestoreEdge, popupGuiEdge])
    discard collect("test-editor-inspector", currentShellActions & popupHeadlessActions & inspectorNativeSourceActions & inspectorFoundationActions & c2HeadlessActions & c3HeadlessActions & c4aHeadlessActions & c2SourceActions & c4aGuiActions & sourceLabelActions & chatLifetimeActions & rendererBoundaryActions & previewMountActions & @[flexMetadataHeadlessEdge, flexMetadataGuiEdge, sourceLabelsGuiEdge, chatLifetimeGuiEdge, rendererBoundaryGuiEdge, previewMountGuiEdge, c3GuiEdge, popupOwnerHmrEdge, popupGeometryEdge, popupSelectionRestoreEdge, popupGuiEdge, sourceMetadataEdge])
    # Keep the original inventory order/action IDs. This additional real
    # resource case is a separate required execute edge, never a shell rebuild.
    # Repro fixtures compile outside private /tmp; Just handles temporary
    # compiler checkouts before its own build recipes begin.
    let scenarioResourcesEdge = pythonUnittest.run(
      source = "tests/test_editor_scenario_resources.py",
      actionId = "isonim.scenario_execute.resource_visibility",
      after = @[controlCliEdge, sourceBrowserEdge, scenarioHostEdge.action, preparationClockPythonEdge, preparationClockNodeEdge],
      extraInputs = @[
        "tests/helpers/editor_provider_closure.py", "tests/helpers/editor_sdk_runtime.py",
        "tests/helpers/editor_workspace_roles.py", "tests/helpers/harbor_consumer.py",
        "tests/test_editor_scenario_resources.py", "tests/helpers/editor_scenario_runtime.py",
        "tests/helpers/editor_preparation_clock.py", "tests/helpers/editor_preparation_clock.mjs",
        "tests/helpers/editor_process_observer.py", "tests/helpers/own_child_group.py", "tests/helpers/editor_context_evidence.py",
        "tests/helpers/editor_scenario_provider.py", "tests/helpers/editor_scenario_barrier.py",
        "tests/helpers/editor_scenario_network_probe.py", "tests/helpers/editor_scenario_filesystem_probe.py", "tests/helpers/editor_scenario_registration.py", "repro.nim",
        "tests/scenarios/agent-harbor/editor-workflows.yaml", "tools/editor_server.py", "tools/owned_child.py", "tools/editor_shutdown.json",
        "tools/editor_agent_env.py", "tools/agent_session_launcher.py", "prompts/ai-assistant.md",
        "examples/source_project", "build/bin/editor-scenario-host", "build/bin/isonim", "build/editor-source"])
    fullWorkspaceActions.add(scenarioResourcesEdge)
    discard collect("test-editor-scenarios-native", @[scenarioNativeEdge, scenarioResourcesEdge])
    discard collect("test-editor-scenarios-stress", @[scenarioStressEdge])
    discard collect("test-editor-scenarios-gui", @[scenarioGuiEdge])
    discard collect("test-editor-scenarios", @[scenarioNativeEdge, scenarioResourcesEdge, scenarioStressEdge, scenarioGuiEdge])
    # The mutation gate intentionally compiles a disposable modified source
    # tree at runtime, so it is a test boundary rather than a build prerequisite.
    let proseMutation = sh.shell(
      command = "bash tests/test_content_prose_mutation.sh", cacheable = false,
      actionId = "isonim.content_prose_mutation",
      extraInputs = @["tests/test_content_prose_mutation.sh", "tests/test_content_prose.nim",
        "src/isonim/content/markdown.nim", "src/isonim/content/anchors.nim",
        "src/isonim/content/prose.nim", "src/isonim/content/highlight.nim",
        "src/isonim/content/fragments.nim", "src/isonim/ssr/escape.nim",
        "src/isonim/core/large_text.nim"])
    testExecuteActions.add(proseMutation)
    discard collect("test-content-prose-mutation", @[proseMutation])
    # Browser styling is a separate opt-in gate, with a typed compiler edge
    # producing the real fixture generator before its HTML and CDP run edges.
    let highlightFixtureCompile = nim.c(
      source = "tests/render_highlight_fixture.nim", output = "build/tests/render_highlight_fixture",
      defines = isonimDefines, paths = isonimPaths, hintsOff = true,
      actionId = "isonim.highlight_fixture.compile",
      extraInputs = @["src", "isonim.nimble", "tests/fixtures/highlight", "tests/fixtures/highlight_theme_fixture.nim"])
    let highlightFixtureRender = sh.shell(
      command = "build/tests/render_highlight_fixture build/tests/highlight.html",
      extraInputs = @["build/tests/render_highlight_fixture"], extraOutputs = @["build/tests/highlight.html"],
      after = @[highlightFixtureCompile], actionId = "isonim.highlight_fixture.render")
    let highlightBrowser = node(
      args = @["--experimental-websocket", "tests/test_content_highlight_browser.mjs", "build/tests/highlight.html"],
      after = @[highlightFixtureRender],
      extraInputs = @["tests/test_content_highlight_browser.mjs", "build/tests/highlight.html"],
      actionId = "isonim.highlight_browser.execute")
    let highlightBrowserFailures = node(
      args = @["tests/test_content_highlight_browser_failures.mjs", "build/tests/highlight.html"],
      after = @[highlightFixtureRender],
      extraInputs = @["tests/test_content_highlight_browser_failures.mjs", "tests/test_content_highlight_browser.mjs", "build/tests/highlight.html"],
      actionId = "isonim.highlight_browser.failures")
    testBuildActions.add(highlightFixtureCompile)
    discard collect("test-content-highlight-browser", @[highlightBrowser, highlightBrowserFailures])
    let highlightMutation = sh.shell(
      command = "bash tests/test_content_highlight_mutation.sh", cacheable = false,
      actionId = "isonim.content_highlight_mutation",
      extraInputs = @["tests/test_content_highlight_mutation.sh", "tests/test_highlight_langs.nim",
        "tests/test_content_code.nim", "tests/fixtures/highlight",
        "src/isonim/content/markdown.nim", "src/isonim/content/anchors.nim",
        "src/isonim/content/prose.nim", "src/isonim/content/highlight.nim",
        "src/isonim/content/fragments.nim", "src/isonim/ssr/escape.nim",
        "src/isonim/core/large_text.nim", "src/isonim/testing/mock_dom.nim"])
    testExecuteActions.add(highlightMutation)
    discard collect("test-content-highlight-mutation", @[highlightMutation])
    # Native CLI integration is an explicit optional target. Pure parser and
    # fragment tests above remain in normal C/JS content gates; no tool absence
    # can become a skipped success, and a default core build needs no CLI.
    if contentTools.value:
      var contentToolActions: seq[BuildActionDef] = @[]
      for stem in ["test_content_math", "test_content_diagrams",
          "test_static_image_variants", "test_static_ogimage_render"]:
        let binary = "build/test-bin/" & stem
        let edge = buildNimUnittest.build(
          source = "tests/" & stem & ".nim", binary = binary,
          defines = isonimDefines, paths = isonimPaths,
          extraInputs = @["src/isonim/content", "src/isonim/static",
            "src/isonim/ssr/escape.nim", "src/isonim/core/large_text.nim",
            "tests/helpers/content_tool_fixture.nim", "tests/fixtures/images"])
        let execute = sh.shell(
          command = "nix develop .#content-tools --command " & binary,
          networkEscapeHatch = nixDevelopNetworkEscapeHatch,
          cacheable = false, actionId = "isonim.content_tools_execute." & stem,
          after = @[edge.action], extraInputs = @[binary, "flake.nix", "flake.lock"])
        appendRegisteredActionToolIdentityRefs(execute.id, ["nix"])
        contentToolActions.add(execute)
        testBuildActions.add(edge.action)
        testExecuteActions.add(execute)
      let toolsMutation = sh.shell(
        command = "nix develop .#content-tools --command python3 tests/test_content_tools_mutation.py",
        networkEscapeHatch = nixDevelopNetworkEscapeHatch,
        cacheable = false, actionId = "isonim.content_tools_mutation",
        extraInputs = @["tests/test_content_tools_mutation.py", "tests/test_content_math.nim",
          "tests/test_content_diagrams.nim", "tests/helpers/content_tool_fixture.nim",
          "src/isonim/content", "src/isonim/static", "src/isonim/ssr/escape.nim",
          "src/isonim/core/large_text.nim", "flake.nix", "flake.lock"])
      appendRegisteredActionToolIdentityRefs(toolsMutation.id, ["nix"])
      testExecuteActions.add(toolsMutation)
      discard collect("test-content-tools", contentToolActions)
      discard collect("test-content-tools-mutation", @[toolsMutation])
    discard collect("test-content", contentNativeActions & contentJsActions & @[proseMutation, highlightMutation])
    discard collect("test-content-c", contentNativeActions)
    discard collect("test-content-js", contentJsActions)
    # --- Every leg of the ``Justfile``'s ``test-c`` and ``test-js`` --------
    # (``justTestLegs``; see the comment above its definition.) A leg the
    # graph already runs is represented by that edge; every other one gets
    # edges of its own under ``build/just/``. ``test-c`` and ``test-js``
    # collect each recipe's legs, so ``repro build test-c`` runs what
    # ``just test-c`` runs.
    var recipeLegActions = [newSeq[BuildActionDef](), newSeq[BuildActionDef]()]
    var builtJs: seq[tuple[output: string, edge: BuildActionDef]] = @[]
    # The last shell leg that compiled each ``.nim`` source. A shell line
    # compiles without ``--nimcache:``, so two of them on one source (the
    # sanitizer lines under ``--mm:orc`` and ``--mm:arc``) share the
    # checkout-local nimcache that ``config.nims`` keys by module and
    # debug/release only. The recipe ran them one after the other; run in
    # parallel they overwrite each other's object files and the link fails.
    # Each such leg therefore runs after the previous one on its source.
    var shellBySource: seq[tuple[source: string, edge: BuildActionDef]] = @[]
    for i, leg in justTestLegs:
      let slot = if leg.recipe == "test-c": 0 else: 1
      let tag = leg.recipe.replace("-", "_")
      let key = legKey(leg.kind, leg.source, leg.mm, leg.defines)
      # An existing JS edge stands only for a leg that runs its output, and
      # for a runner-paired leg only when it uses the runner too; a leg that
      # only builds is read at its own path by the lines after it.
      let coverable =
        case leg.kind
        of jlNimC, jlPython: true
        of jlNimJs: leg.run or leg.pyRunner
        of jlShell: false
      var covered = false
      if coverable:
        for (k, edge, strict) in coveredLegs:
          if k == key and (leg.kind != jlNimJs or strict or not leg.pyRunner):
            recipeLegActions[slot].add edge
            covered = true
            break
      if covered: continue
      case leg.kind
      of jlNimC:
        let binary = "build/just/" & leg.name & "__" & tag
        let edge = buildNimUnittest.build(
          source = leg.source, binary = binary,
          defines = isonimDefines & leg.defines, paths = isonimPaths,
          mm = leg.mm,
          actionId = "isonim." & tag & "_build." & leg.name,
          extraInputs = @["src", "isonim.nimble"])
        testBuildActions.add(edge.action)
        let run = edge.testBinary.run(
          actionId = "isonim." & tag & "." & leg.name,
          registerImplicitName = false)
        testExecuteActions.add(run)
        recipeLegActions[slot].add run
      of jlNimJs:
        # A leg that runs its output (``-r``, or the runner line paired with
        # it) builds under ``build/just/``; one that only builds keeps the
        # recipe's path, which the lines after it read.
        let jsOut =
          if leg.run or leg.pyRunner: "build/just/" & leg.name & "__" & tag & ".js"
          else: leg.output
        let compile = nim.js(
          source = leg.source, output = jsOut,
          defines = isonimDefines & leg.defines, paths = isonimPaths,
          hintsOff = true, warningsOff = true,
          actionId = "isonim." & tag & "_build." & leg.name,
          after = @[tailwindStylesEdge],
          extraInputs = @["src", "isonim.nimble", "build/tailwind-styles.json"])
        testBuildActions.add(compile)
        builtJs.add((leg.output, compile))
        let run =
          if leg.pyRunner:
            sh.shell(command = "python3 " & jsTestRunner & " " & jsOut,
              cacheable = false, actionId = "isonim." & tag & "." & leg.name,
              after = @[compile], extraInputs = @[jsOut, jsTestRunner])
          elif leg.run:
            node(args = @[jsOut], actionId = "isonim." & tag & "." & leg.name,
              after = @[compile], extraInputs = @[jsOut])
          else:
            compile
        testExecuteActions.add(run)
        recipeLegActions[slot].add run
      of jlPython:
        let run = pythonUnittest.run(source = leg.source,
          actionId = "isonim." & tag & "." & leg.name,
          extraInputs = @[leg.source])
        testExecuteActions.add(run)
        recipeLegActions[slot].add run
      of jlShell:
        # After the build directly above (the recipe line that produced what
        # this one runs) and every build whose output the line names.
        var deps: seq[BuildActionDef] = @[]
        var inputs: seq[string] = @[]
        if i > 0 and justTestLegs[i - 1].recipe == leg.recipe and
            justTestLegs[i - 1].kind == jlNimJs and
            not justTestLegs[i - 1].run and not justTestLegs[i - 1].pyRunner:
          deps.add builtJs[^1].edge
          inputs.add builtJs[^1].output
        var named: seq[string] = @[]
        for w in leg.line.splitWhitespace:
          named.add w.strip(chars = {'"', '\'', '(', ')'})
        for (output, edge) in builtJs:
          if output in named and output notin inputs:
            deps.add edge
            inputs.add output
        var sources: seq[string] = @[]
        for w in named:
          if w.endsWith(".nim") and w notin sources: sources.add w
        for (source, edge) in shellBySource:
          if source in sources: deps.add edge
        let run = sh.shell(command = leg.line, cacheable = false,
          actionId = "isonim." & tag & "." & leg.name,
          after = deps, extraInputs = inputs)
        for source in sources:
          var replaced = false
          for entry in shellBySource.mitems:
            if entry.source == source:
              entry.edge = run
              replaced = true
          if not replaced: shellBySource.add (source, run)
        testExecuteActions.add(run)
        recipeLegActions[slot].add run
    discard collect("test-c", recipeLegActions[0])
    discard collect("test-js", recipeLegActions[1])
    discard collect("test", testExecuteActions)
    discard collect("full-workspace", fullWorkspaceActions)
    # --- What a bare ``repro build`` builds --------------------------------
    # Without a default, a bare ``repro build`` builds every edge outside the
    # ``test`` collection, which takes in the acceptance edges that only run
    # with what a normal host does not have: the metacraft-web consumer checks
    # (``test-editor-color-source``, ``test-editor-server-metacraft-web``: the
    # private ``../metacraft-web`` sibling) and the real-account authoring chain (``editor-authoring-runtime``,
    # ``test-editor-sdk-native``, ``test-editor-authoring-real``: a supported
    # Claude ACP provider and its account). The default is therefore every
    # edge except the ``test`` runs and that chain. Each of them still runs,
    # unchanged, when its collection is named:
    # ``repro build test-editor-color-source`` and so on. Naming the
    # collection is the opt-in; a switch read from the environment would not
    # be one, because the graph is cached across invocations that differ
    # only in their environment.
    #
    # The ``full-workspace`` collection is the same kind of opt-in. Its edges
    # (the official Agent Harbor scenarios, the scenario cleanup, the process
    # observer and the Harbor scenario) resolve the ``agent-harbor`` producer
    # through the workspace declaration, and the product refuses a workspace
    # in which a declared repository is not checked out
    # (``tools/isonim_review/workspace_roles.py``). That refusal is correct and
    # stays; these edges therefore run only in a complete workspace, when
    # ``repro build full-workspace`` is named. Their build prerequisites
    # (``isonim.scenario_build.native_host`` and the shared producers) stay in
    # the default build, as ``isonim.authoring_build.browser`` does for the
    # real-account chain.
    let optInAcceptance = [colorSourceEdge, editorServerMetacraftWebEdge, sdkRuntimeEdge,
      sdkRuntimeValidationEdge, sdkNativeEdge, authoringRealEdge,
      highlightBrowser, highlightBrowserFailures]
    var notDefault: seq[string] = @[]
    for action in testExecuteActions: notDefault.add action.id
    for action in optInAcceptance: notDefault.add action.id
    for action in fullWorkspaceActions: notDefault.add action.id
    var defaultActions: seq[BuildActionDef] = @[]
    for action in registeredBuildActions():
      if action.id notin notDefault: defaultActions.add action
    defaultBuildAction(collect("default", defaultActions))
    discard collect("test-builds", testBuildActions)
    discard collect("js-test", jsExecuteActions)
    discard collect("js-test-builds", jsBuildActions)
