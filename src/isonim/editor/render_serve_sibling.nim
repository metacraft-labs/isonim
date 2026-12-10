## Provisioning guard for the `isonim-render-serve` sibling checkout.
##
## The editor's streamed-preview modules (`preview_canvas`,
## `streaming_preview`, `design_review/bridge_client`) import
## `isonim_render_serve`, which lives in the separate repository
## `isonim-render-serve`, not in isonim. isonim's `tests/config.nims` puts
## `../../isonim-render-serve/src` on the search path, the repository is
## declared in `.github/sibling-repos` and as a dependency in `repro.lock`,
## and `repro ws enable isonim` checks it out beside isonim.
##
## Where it is not checked out, the import fails with
## `Error: cannot open file: isonim_render_serve`, which names a Nim module,
## not the repository, and reads like a regression in the importing module.
## Import this module directly before `import isonim_render_serve` (or one of
## its submodules): it stops the compile once, with the repository and the
## remedy, when no directory on the compiler's search path holds the module.
##
## Compile time only: it adds no code and no runtime import to either target.

{.used.}  # imported for its guard alone, so never an unused import

when (NimMajor, NimMinor) >= (2, 2):
  import std/[compilesettings, staticos]

  proc renderServeOnSearchPath(): bool {.compileTime.} =
    ## Whether a directory Nim searches for imports holds the
    ## `isonim_render_serve` module: the `--path` entries (`searchPaths`)
    ## and the Nimble package directories (`lazyPaths`).
    for dir in querySettingSeq(searchPaths) & querySettingSeq(lazyPaths):
      if staticFileExists(dir & "/isonim_render_serve.nim"):
        return true

  const renderServeFound* = renderServeOnSearchPath()
    ## Whether the `isonim_render_serve` module is importable.

  when not renderServeFound:
    {.error: "isonim: the isonim-render-serve sibling checkout is missing.\n" &
      "  The editor's streamed preview imports `isonim_render_serve`, from the\n" &
      "  repository isonim-render-serve, and no directory on the Nim search path\n" &
      "  holds it. isonim's tests/config.nims looks for it at\n" &
      "  ../isonim-render-serve/src, beside the isonim checkout.\n" &
      "  Fix: in a repro workspace, `repro ws enable isonim`; otherwise clone it\n" &
      "  beside isonim:\n" &
      "      git -C <directory holding isonim> clone https://github.com/metacraft-labs/isonim-render-serve\n" &
      "  (a consumer outside isonim's tests: pass --path:<that checkout>/src).".}
else:
  const renderServeFound* = true
    ## Nim before 2.2 has no `std/staticos`; the import reports itself.
