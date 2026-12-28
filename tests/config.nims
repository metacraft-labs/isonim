switch("path", "$projectDir/../src")
switch("path", "$projectDir/..")
switch("path", "$projectDir/../demos/isonim-replica/src")

# Local workspace paths for sibling repos
#
# These checkouts, listed in `.github/sibling-repos`, are the ONLY place a test
# build may take them from. Nim drops a `--path` that does not exist without a
# word, and then looks the import up in the nimble store (`~/.nimble/pkgs2`):
# with `../nim-faststreams` absent, `import faststreams/outputs` compiled
# against whatever faststreams the developer had once installed (an old 0.3.0
# that imports `stew/ranges/ptr_arith`, gone from newer stews), so the result
# depended on the machine. So the nimble store is switched off for every test
# build, and a sibling that is not on disk is named before the compile starts:
# a test importing it then fails with `cannot open file`, right after the
# line naming the missing checkout. `tests/test_sibling_paths_refuse_nimble_store.py`
# checks both halves; `just check-siblings` checks the whole list up front.
switch("noNimblePath")
block reportMissingSiblings:
  # `thisDir()` (this file's directory, `tests/`), not `projectDir()`: a test
  # in a subdirectory of `tests/` reads this file too, and its siblings are
  # still the ones beside the checkout.
  let workspace = thisDir() & "/../.."
  for sibling in ["nim-faststreams", "nim-stew", "nim-everywhere", "nim-acp",
                  "nim-agent-harbor", "nim-agents", "isonim-render-serve",
                  "isonim-tui-serve", "isonim-cocoa"]:
    # isonim-cocoa is reached only on macOS (see below).
    if sibling == "isonim-cocoa" and not defined(macosx):
      continue
    if not dirExists(workspace & "/" & sibling):
      echo "tests/config.nims: sibling checkout ../" & sibling &
        " is missing (listed in .github/sibling-repos); a test importing it" &
        " cannot compile. Clone it beside this checkout; the nimble store is" &
        " not consulted."
# AddressSanitizer runtime for the `test-c` ASan lines, which pass
# `-d:isonimAsanStaticRuntime`. The runtime is linked statically so it comes
# first even when the shell preloads a library. Apple's clang refuses
# `-static-libasan` ("static AddressSanitizer runtime is not supported on
# darwin"), so on macOS the dynamic runtime that `-fsanitize=address` links
# by itself is used instead.
when defined(isonimAsanStaticRuntime) and not defined(macosx):
  switch("passL", "-static-libasan")

switch("path", "$projectDir/../../nim-faststreams")
switch("path", "$projectDir/../../nim-stew")
switch("path", "$projectDir/../../nim-everywhere/src")
switch("path", "$projectDir/../../nim-acp/src")
switch("path", "$projectDir/../../nim-agent-harbor/src")
switch("path", "$projectDir/../../nim-agents/src")

# RS-M7: tests/test_editor_streaming_preview.nim imports
# isonim-render-serve via the streaming-preview widget.
switch("path", "$projectDir/../../isonim-render-serve/src")

# EPP-M5 / ETS-M4: the render-serve VideoToolbox encoder adapter
# imports ``isonim_cocoa/appkit/capture_videotoolbox`` unconditionally
# on macOS. The streaming_preview import chain pulls it in transitively
# (isonim_render_serve → adapters/h264_videotoolbox_encoder).
switch("path", "$projectDir/../../isonim-cocoa/src")

# REV-M3: vendored ``db_connector`` (provides ``db_connector/db_postgres``).
# Originally ``std/db_postgres`` in the stdlib; moved out of std in Nim
# 2.x.  Vendoring is the cheapest workaround while ``nimble install
# db_connector`` segfaults under the current Nim package manager (a known
# upstream issue on darwin); the source is the upstream
# ``github.com/nim-lang/db_connector`` mirrored into ``vendor/`` so the
# build is fully hermetic.
switch("path", "$projectDir/../vendor/db_connector/src")

# Phase B: vendored ``chronicles`` + its transitive deps so the daemon
# and CLI can emit structured logs without bringing the segfault-prone
# ``nimble install chronicles`` step into the build path.  See the
# isonim/AGENTS.md Phase B notes for the vendoring rationale.
switch("path", "$projectDir/../vendor/chronicles")
switch("path", "$projectDir/../vendor/serialization")
switch("path", "$projectDir/../vendor/json_serialization")
switch("define", "nimOldCaseObjects")
switch("define", "chronicles_sinks=textlines[stderr]")
switch("define", "chronicles_runtime_filtering=on")
switch("define", "chronicles_log_level=TRACE")
