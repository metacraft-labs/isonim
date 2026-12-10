{
  description = "IsoNim - Isomorphic reactive web framework for Nim";

  inputs = {
    # metacraft-labs/devops-modules is the central input: nixpkgs, flake-parts
    # and git-hooks are its revisions, so this flake, and every site built with
    # `lib.<system>.buildStaticSite`, uses the organisation's shared toolchain
    # rather than a nixpkgs of its own. tests/test_flake_inputs.py
    nixos-modules.url = "github:metacraft-labs/devops-modules";
    # Its nixpkgs-unstable, the channel this flake has always tracked (and the
    # one its git-hooks-nix follows): the dev shell's agent adapters follow
    # unstable, and codex-acp does not build on its nixos-26.05 revision.
    nixpkgs.follows = "nixos-modules/nixpkgs-unstable";
    flake-parts.follows = "nixos-modules/flake-parts";
    git-hooks.follows = "nixos-modules/git-hooks-nix";
    # Unused here (the outputs are flake-parts). It stays as a follows, pinning
    # nothing, because isonim-docs' flake reads `isonim.inputs.flake-utils`.
    flake-utils.follows = "nixos-modules/flake-utils";

    codetracer-js-recorder.url = "github:metacraft-labs/codetracer-js-recorder/agents";
    nix-nim-development.url = "github:metacraft-labs/nix-nim-development/agents";
    nim-everywhere = {
      url = "github:metacraft-labs/nim-everywhere/agents";
      flake = false;
    };
  };

  outputs =
    inputs@{ self, flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } (
      {
        config,
        lib,
        withSystem,
        ...
      }:
      {
        systems = [
          "x86_64-linux"
          "aarch64-linux"
          "x86_64-darwin"
          "aarch64-darwin"
        ];

        # `lib.<system>.buildStaticSite`: compile a site's exporter against
        # isonim/static and run it in the sandbox (nix/static-site.nix).
        flake.lib = lib.genAttrs config.systems (
          system: withSystem system ({ buildStaticSite, ... }: { inherit buildStaticSite; })
        );

        perSystem =
          {
            config,
            system,
            pkgs,
            inputs',
            ...
          }:
          let
            # Consume the shared compiler with its own locked builder API. Keep
            # this shell's remaining packages on the shared nixpkgs (devops-modules).
            nim = inputs'.nix-nim-development.packages.nim;
            # Expose the binary under both the legacy ``claude-code-acp`` name
            # (which our Nim transport prefers via ``findExe``) and the new
            # ``claude-agent-acp`` name.
            claudeCodeAcp =
              pkgs.runCommand "claude-code-acp-compat"
                {
                  nativeBuildInputs = [ pkgs.makeWrapper ];
                }
                ''
                  mkdir -p $out/bin
                  for bin in ${pkgs.claude-agent-acp}/bin/*; do
                    ln -s "$bin" "$out/bin/$(basename "$bin")"
                  done
                  if [ ! -e $out/bin/claude-code-acp ]; then
                    ln -s ${pkgs.claude-agent-acp}/bin/claude-agent-acp $out/bin/claude-code-acp
                  fi
                '';
            # The committed `.pre-commit-config.yaml` is what the pre-commit hook
            # runs, with the flake's pre-commit: the flake provides the tools, the
            # committed config provides the rules. git-hooks.nix's own installer
            # refuses to replace a committed config and then installs nothing.
            installGitHooks = ''
              bash ${./scripts/install-git-hooks.sh} ${pkgs.lib.getExe preCommit.config.package} || exit $?
            '';
            # The hooks are installed into
            # `git rev-parse --show-toplevel` of the directory the shell is entered
            # from, so `nix develop /path/to/<this repo>` run inside another checkout
            # would plant this repository's hooks there. `ownRepoOnly` runs a snippet
            # only when that toplevel is this repository, recognised by a `flake.nix`
            # identical to the one this shell was evaluated from; anything it cannot
            # establish counts as another repository, so it fails safe.
            # tests/test_dev_shell_writes_nothing_elsewhere.sh
            ownRepoOnly = script: ''
              _own_repo_root="$(${pkgs.git}/bin/git rev-parse --show-toplevel 2>/dev/null || true)"
              if [ -n "$_own_repo_root" ] && [ -f "$_own_repo_root/flake.nix" ] \
                && [ "$(${pkgs.coreutils}/bin/sha256sum "$_own_repo_root/flake.nix" | ${pkgs.coreutils}/bin/cut -d' ' -f1)" \
                  = "${builtins.hashFile "sha256" ./flake.nix}" ]; then
              # A clone where git-hooks.nix's own installer once ran keeps its RELATIVE
              # core.hooksPath `.git/hooks`, in the config every worktree shares. A linked
              # worktree cannot resolve it (there `.git` is a file), so git silently runs
              # no hooks there. Point it at the common hooks directory instead.
              if [ "$(${pkgs.git}/bin/git config --local --get core.hooksPath 2>/dev/null)" = .git/hooks ]; then
                ${pkgs.git}/bin/git config --local core.hooksPath "$(${pkgs.git}/bin/git rev-parse --path-format=absolute --git-common-dir)/hooks"
              fi
              # Resolve the legacy hooks path before the installer asks Git for it.
              ${script}
              # `pre-commit install` (and git-hooks.nix's installer, where it once ran)
              # moves each Reprobuild hook dispatcher aside to `<hook>.legacy` and puts
              # its shim in the slot, so the managed hook (for pre-push, the publication
              # gate) runs only by accident. Put the dispatcher back and chain the shim as
              # `<hook>.repro-local`, which the dispatcher runs: the layout
              # `repro hooks ensure --vcs` produces.
              _hooks="$(${pkgs.git}/bin/git rev-parse --path-format=absolute --git-path hooks 2>/dev/null || true)"
              for _legacy in "$_hooks"/*.legacy; do
                [ -f "$_legacy" ] && grep -q 'reprobuild hook dispatcher' "$_legacy" || continue
                _slot="''${_legacy%.legacy}"
                if [ -f "$_slot" ] && grep -q 'reprobuild hook dispatcher' "$_slot"; then
                  rm -f "$_legacy"
                elif [ ! -e "$_slot" ] || grep -Eq '^# File generated by (pre-commit|prek)' "$_slot"; then
                  if [ -f "$_slot.repro-local" ] && { ! grep -Eq '^# File generated by (pre-commit|prek)' "$_slot.repro-local" \
                    || { [ -e "$_slot" ] && [ "$(grep -E '^# (File generated by|ID:)' "$_slot.repro-local" | sed 's/^\(# File generated by [a-z-]*\):.*/\1/')" != "$(grep -E '^# (File generated by|ID:)' "$_slot" | sed 's/^\(# File generated by [a-z-]*\):.*/\1/')" ]; }; }; then
                    echo "git-hooks: $_slot.repro-local is your own hook or another generator's shim; run 'repro hooks ensure --vcs' to reconcile." >&2
                    continue
                  fi
                  if [ -e "$_slot" ]; then mv -f "$_slot" "$_slot.repro-local"; fi
                  mv -f "$_legacy" "$_slot"
                else
                  echo "git-hooks: $_slot is not a pre-commit shim; run 'repro hooks ensure --vcs' to reconcile." >&2
                fi
              done
              unset _hooks _legacy _slot
              fi
              unset _own_repo_root
            '';

            # IsoNim's own Nim sources, and nothing else, for the static-site
            # builder below: a change elsewhere in the repository does not rebuild
            # every site built with it.
            isonimSrc = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = ./src;
            };
            # Exported as `lib.<system>.buildStaticSite` (above) and exercised by
            # `checks.static-site-fixture` (below).
            buildStaticSite = import ./nix/static-site.nix {
              inherit (pkgs) lib stdenv;
              inherit nim;
              inherit isonimSrc;
              nimEverywhereSrc = inputs.nim-everywhere;
            };

            # The repo's pre-commit hooks. Entering the default dev shell from inside
            # this repository writes the (gitignored) .pre-commit-config.yaml symlink
            # and installs them; CI's shared lint workflow runs the same set from this
            # shell.
            preCommit = inputs.git-hooks.lib.${system}.run {
              src = ./.;
              hooks = {
                check-added-large-files.enable = true;
                check-merge-conflicts.enable = true;
                lint = {
                  enable = true;
                  name = "just lint";
                  entry = "just lint";
                  language = "system";
                  pass_filenames = false;
                };
              };
            };
          in
          {
            # ``claude-code-acp`` (now upstream-renamed to ``claude-agent-acp``)
            # depends on the unfree ``claude-code`` package; we therefore opt
            # in to unfree just for this dev shell.
            _module.args.pkgs = import inputs.nixpkgs {
              inherit system;
              config.allowUnfree = true;
            };
            _module.args.buildStaticSite = buildStaticSite;

            devShells.default = pkgs.mkShell {
              NIM_EVERYWHERE_SRC = toString inputs.nim-everywhere;
              # Owner integration gates import the supported installed SDK; the
              # ordinary application graph does not evaluate recording modules.
              CT_ARTIFACT = "${inputs'.codetracer-js-recorder.packages.default}/lib/codetracer-js-recorder";
              packages =
                (with pkgs; [
                  nimble
                  # RS-M7 real render bridge uses the pinned in-process WebP ABI.
                  libwebp
                  pkg-config
                  nodejs
                  # TBAR-M5b: yarn 1 manages the editor's runtime JS deps
                  # (``@tiptap/core``, ``@tiptap/starter-kit``, ``tiptap-markdown``,
                  # ``xterm``).  The editor-vendor Nix derivation calls
                  # ``yarn install --offline`` against ``fetchYarnDeps`` to
                  # produce the UMD bundles consumed by ``editor-build``.
                  yarn
                  # TBAR-M5b: esbuild bundles the per-library entry scripts
                  # into UMD ``globalThis``-attaching bundles. Available
                  # for use both inside the Nix derivation and from the dev
                  # shell when debugging the bundling step.
                  esbuild
                  # TBAR-M5b: pre-fetch yarn deps for the Nix derivation
                  # via ``prefetch-yarn-deps`` (used to compute the
                  # ``fetchYarnDeps`` hash when ``yarn.lock`` changes).
                  prefetch-yarn-deps
                  just
                  # The Justfile's test recipes run Python drivers
                  # (``tools/run_nim_js_test.py``, ``tests/test_editor_*.py``,
                  # ...), so the shell must provide the interpreter rather than
                  # rely on one happening to be on the host's PATH.
                  python3
                  # REV-M3: userspace PostgreSQL substrate.  ``postgresql_16``
                  # provides ``initdb``, ``postgres``, ``psql``, ``pg_isready``,
                  # ``pg_dump``, ``pg_restore`` on $PATH.  ``process-compose``
                  # orchestrates the local dev cluster (see process-compose.yaml).
                  postgresql_16
                  process-compose
                  # Programs the test graph starts (repro.nim `uses:` names each
                  # one, and path-mode provisioning resolves it here, so a test
                  # never depends on what the host happens to install):
                  # ``git`` (GUI proofs record HEAD; the workspace fixtures build
                  # real repositories), ``perl`` for ``shasum -a 256`` (capture
                  # digests; the same spelling works on macOS), and ``curl``
                  # (the design-review HTTP route tests).
                  git
                  perl
                  curl
                  # Phase A: ACP-speaking Claude Code adapter. Exposes both
                  # ``claude-code-acp`` (legacy/expected name) and
                  # ``claude-agent-acp`` (current upstream name) on $PATH.
                  claudeCodeAcp
                  # Codex-backed ACP adapter — sibling backend selectable
                  # via ``[agent].backend = "codex"`` in the review config
                  # (or the ``--agent-backend=codex`` CLI flag). Lives on
                  # PATH alongside claude-agent-acp so users can switch
                  # without re-entering the shell.
                  codex-acp
                ])
                ++ [ nim ]
                # ``chromium`` and ``chromedriver`` only build on Linux in
                # nixpkgs; Darwin users supply system Chrome / a Homebrew
                # chromedriver. Gate them here so ``nix develop`` works on
                # macOS too.
                ++ pkgs.lib.optionals pkgs.stdenv.isLinux (
                  with pkgs;
                  [
                    chromium
                    chromedriver
                    # ``ps`` / ``pgrep`` for the owned-process tests. Linux only:
                    # macOS ships BSD ``ps``/``pgrep`` in /bin and /usr/bin, which
                    # is what those tests expect there.
                    procps
                  ]
                );

              shellHook = ''
                ${pkgs.lib.optionalString pkgs.stdenv.isLinux ''
                  export LD_LIBRARY_PATH="${pkgs.libwebp}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
                  # Every Playwright suite here launches the shell's nixpkgs
                  # chromium through PLAYWRIGHT_CHROMIUM_EXECUTABLE. Without it,
                  # Playwright looks for its own downloaded headless shell, whose
                  # revision is tied to the npm package version and which cannot
                  # start on NixOS anyway. Exporting it once here means no recipe
                  # has to remember to pass it; the `_require-dev-chromium`
                  # Justfile recipe refuses to run a suite when it is missing.
                  export PLAYWRIGHT_CHROMIUM_EXECUTABLE="''${PLAYWRIGHT_CHROMIUM_EXECUTABLE:-${pkgs.chromium}/bin/chromium}"
                ''}
                ${pkgs.lib.optionalString pkgs.stdenv.isDarwin ''
                  export DYLD_FALLBACK_LIBRARY_PATH="${pkgs.libwebp}/lib''${DYLD_FALLBACK_LIBRARY_PATH:+:$DYLD_FALLBACK_LIBRARY_PATH}"
                ''}
                ${ownRepoOnly installGitHooks}
                echo "IsoNim dev shell — nim $(nim --version 2>&1 | head -1), node $(node --version)"
                # REV-M3 dev-cluster defaults; users may override in their own
                # .envrc (see .envrc.example).
                export ISONIM_REVIEW_PGDATA="''${ISONIM_REVIEW_PGDATA:-$PWD/.dev/postgres}"
                export ISONIM_REVIEW_PGPORT="''${ISONIM_REVIEW_PGPORT:-5533}"
              '';
            };

            # Optional build-time content adapters. The core library and default
            # shell do not depend on these executables. Tests require their paths,
            # so entering the wrong shell fails visibly instead of skipping work.
            # libvips (image variants) and resvg with a bundled font (OpenGraph
            # images) are the static-site adapters of the same kind.
            devShells.content-tools = pkgs.mkShell {
              inputsFrom = [ config.devShells.default ];
              packages = [
                pkgs.katex
                pkgs.d2
                pkgs.graphviz
                pkgs.vips
                pkgs.resvg
              ];
              ISONIM_KATEX = "${pkgs.katex}/bin/katex";
              ISONIM_D2 = "${pkgs.d2}/bin/d2";
              ISONIM_DOT = "${pkgs.graphviz}/bin/dot";
              ISONIM_VIPS = pkgs.lib.getExe' pkgs.vips "vips";
              ISONIM_RESVG = pkgs.lib.getExe pkgs.resvg;
              ISONIM_OG_FONT = "${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans.ttf";
              ISONIM_OG_FONT_BOLD = "${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans-Bold.ttf";
            };

            packages.nginx-module = pkgs.callPackage ./nix/nginx-module.nix { inherit nim; };

            # TBAR-M5b: vendored UMD bundles for the editor's TipTap + xterm
            # runtime deps.  Output: ``$out/{tiptap,xterm}.umd.js`` +
            # ``$out/MANIFEST.txt``.  Consumed by the ``editor-build`` recipe
            # in ``isonim-examples/Justfile`` via ``nix build --print-out-paths
            # ~/metacraft/isonim#editor-vendor`` + ``cp -L``.
            packages.editor-vendor = pkgs.callPackage ./nix/editor-vendor.nix { };

            # The builder exercised end to end on a fixture site. `nix build
            # .#checks.<system>.static-site-fixture --rebuild` checks that a second
            # build is byte-identical (`just test-static-site-nix`).
            checks.static-site-fixture = buildStaticSite {
              name = "isonim-static-site-fixture";
              src = pkgs.lib.fileset.toSource {
                root = ./tests/fixtures/static-site-nix;
                fileset = ./tests/fixtures/static-site-nix;
              };
              exporter = "site.nim";
              sourceDateEpoch = self.lastModified;
              env.ISONIM_SITE_REVISION = self.shortRev or self.dirtyShortRev or "unknown";
            };

            # Exercise the real JS loader in the sandbox, including its same-Nim
            # metadata query. An empty PATH during compilation proves that query
            # needs no separately provisioned helper, Python, Node or C compiler.
            checks.tailwind-loader =
              let
                probe = ./tests/fixtures/tailwind-loader-nix/probe.nim;
                styles = pkgs.writeText "tailwind-loader-map.json" ''
                  {"sandbox-color":{"color":"#123456"}}
                '';
              in
              pkgs.runCommand "isonim-tailwind-loader-check"
                {
                  nativeBuildInputs = [
                    nim
                    pkgs.nodejs
                  ];
                }
                ''
                  mkdir -p "$out"
                  # Keep the fixture's module name valid: a standalone store file
                  # has a hash-prefixed basename that Nim correctly rejects.
                  cp ${probe} "$TMPDIR/probe.nim"
                  # A literal empty map would also report no styles but would
                  # bypass the metadata query this sandbox check must exercise.
                  if [ -e ${isonimSrc}/build/tailwind-styles.json ] || \
                     [ -L ${isonimSrc}/build/tailwind-styles.json ]; then
                    echo "missing-map fixture unexpectedly contains a map entry" >&2
                    exit 1
                  fi
                  nimArgs=(js -d:nodejs --hints:off --skipUserCfg:on --skipParentCfg:on --skipProjCfg:on --path:${inputs.nim-everywhere}/src)
                  PATH=/nonexistent ${nim}/bin/nim "''${nimArgs[@]}" \
                    --path:${isonimSrc}/src --nimcache:"$TMPDIR/missing-cache" \
                    --out:"$out/missing.js" "$TMPDIR/probe.nim"
                  ${pkgs.nodejs}/bin/node "$out/missing.js" > "$out/missing.txt"
                  PATH=/nonexistent ${nim}/bin/nim "''${nimArgs[@]}" \
                    --path:${isonimSrc}/src --nimcache:"$TMPDIR/provided-cache" \
                    -d:expectedMap -d:tailwindStylesPathOverride=${styles} \
                    --out:"$out/provided.js" "$TMPDIR/probe.nim"
                  ${pkgs.nodejs}/bin/node "$out/provided.js" > "$out/provided.txt"
                  cmp "$out/missing.txt" "$out/provided.txt"
                  grep -Fx '<div class="custom-class">Hello</div>' "$out/missing.txt"

                  # Same source bytes, with a real named link to a denied target.
                  mkdir -p "$TMPDIR/denied/src" "$TMPDIR/denied/build" "$TMPDIR/denied/target"
                  cp -R ${isonimSrc}/src/. "$TMPDIR/denied/src/"
                  cp ${styles} "$TMPDIR/denied/target/map.json"
                  ln -s "$TMPDIR/denied/target/map.json" "$TMPDIR/denied/build/tailwind-styles.json"
                  chmod 111 "$TMPDIR/denied/build"
                  chmod 000 "$TMPDIR/denied/target"
                  trap 'chmod 700 "$TMPDIR/denied/build" "$TMPDIR/denied/target"' EXIT
                  if [ -r "$TMPDIR/denied/build/tailwind-styles.json" ]; then
                    echo "permission fixture did not deny the real map" >&2
                    exit 1
                  fi
                  if PATH=/nonexistent ${nim}/bin/nim "''${nimArgs[@]}" \
                    --path:"$TMPDIR/denied/src" --nimcache:"$TMPDIR/denied-cache" \
                    --out:"$TMPDIR/denied.js" "$TMPDIR/probe.nim" > "$out/denied.log" 2>&1; then
                    echo "denied-target map compiled instead of refusing" >&2
                    exit 1
                  fi
                  grep 'cannot open file: .*tailwind-styles.json' "$out/denied.log"
                '';
          };
      }
    );
}
