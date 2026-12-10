#!/usr/bin/env bash
# The flake's pre-commit hook set is the named MCL standard hook set
# (`mcl-standard-hooks`, devops-modules `git-hooks/standard-hooks.nix`) taken
# whole, plus this repository's own merge-conflict check and `just lint`
# (metacraft-dev-guidelines repo-requirements §4).
#
# The expected membership is read from the standard-hooks source that
# flake.lock pins, not listed here, so the test follows the set when the pin
# moves. The generated set is `lib.<system>.preCommit` of this flake: its
# `config.rawConfig` is what git-hooks.nix writes as `.pre-commit-config.yaml`.
#
# Asserted:
#   - flake.lock pins `standard-hooks-src` to a commit;
#   - every member the pinned set enables is a hook of the generated config,
#     and the config holds nothing else but `check-merge-conflicts` and `lint`;
#   - the set's committed-binaries tier keeps its strict defaults: the
#     1024 KB ceiling on ADDED files (no `--enforce-all`) and the `.ct` ban;
#   - `lint` is still `just lint`, run once over the repository (no file
#     arguments), and provides `just` to the hook.
#
# Evaluation only: nothing is built and no hook runs. Needs `nix` and
# `python3`. Extra flags for the flake commands (for example
# `--override-input ...` where github: inputs cannot be fetched) go in
# ISONIM_NIX_FLAKE_ARGS.
#
#   bash tests/test_flake_standard_hooks.sh
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail() { echo "FAIL: $*" >&2; exit 1; }
command -v nix >/dev/null || fail "nix is not on PATH (prerequisite, not a skip)"
read -r -a flake_args <<<"${ISONIM_NIX_FLAKE_ARGS:-}"
nix_flags=(--extra-experimental-features 'nix-command flakes')
system="$(nix "${nix_flags[@]}" eval --impure --raw --expr builtins.currentSystem)"

# The locked standard-hooks source, as resolved (with any overrides applied).
meta="$(nix "${nix_flags[@]}" flake metadata --json --no-write-lock-file "${flake_args[@]}" "path:$REPO")" \
  || fail "nix flake metadata failed"
locked="$(python3 -c '
import json, sys
locks = json.load(sys.stdin)["locks"]
nodes = locks["nodes"]
ref = nodes[locks["root"]].get("inputs", {}).get("standard-hooks-src")
node = nodes.get(ref) if isinstance(ref, str) else None
if not node or not node.get("locked", {}).get("rev"):
    sys.exit(1)
print(json.dumps(node["locked"]))
' <<<"$meta")" \
  || fail "flake.lock pins no standard-hooks-src: the flake does not adopt the named mcl-standard-hooks set from a pinned devops-modules commit"
echo "standard-hooks-src: $(python3 -c 'import json,sys; l=json.load(sys.stdin); print(l.get("owner", l.get("url", "")), l.get("repo", ""), l["rev"])' <<<"$locked")"

# Members of the named set, and whether the set enables each by default.
# standard-hooks.nix is evaluated with a stand-in for the two `lib` priority
# helpers its `enable` fields use; nothing else of pkgs or lib is forced.
expected_json="$(nix "${nix_flags[@]}" eval --impure --json --expr "
  let
    src = (builtins.fetchTree (builtins.fromJSON ''$locked'')).outPath;
    stub = throw \"standard-hooks.nix forced pkgs/src while reading enable\";
    lib = { mkDefault = x: x; mkOverride = _: x: x; };
    set = import (src + \"/git-hooks/standard-hooks.nix\") { pkgs = stub; inherit lib; src = stub; };
  in builtins.mapAttrs (_: h: let e = builtins.tryEval (h.enable or false); in !e.success || e.value) set
")" || fail "could not evaluate the pinned git-hooks/standard-hooks.nix"

generated_json="$(nix "${nix_flags[@]}" eval --json --no-write-lock-file "${flake_args[@]}" \
  "path:$REPO#lib.$system.preCommit.config" --apply '
  c: {
    hooks = map (h: {
      inherit (h) id entry;
      args = h.args or [ ];
      pass_filenames = h.pass_filenames or true;
    }) (builtins.head c.rawConfig.repos).hooks;
    lintPackages = map (p: p.pname or p.name) c.hooks.lint.extraPackages;
  }')" || fail "the flake exposes no lib.$system.preCommit (the generated hook set)"

python3 - "$expected_json" "$generated_json" <<'EOF'
import json, sys
expected, generated = json.loads(sys.argv[1]), json.loads(sys.argv[2])
hooks = {h["id"]: h for h in generated["hooks"]}
print("named set (pinned):", " ".join(sorted(expected)))
print("generated hooks:   ", " ".join(sorted(hooks)))
problems = []
required = {name for name, on in expected.items() if on}
missing = sorted(required - set(hooks))
if missing:
    problems.append("members of mcl-standard-hooks missing from the generated set: " + ", ".join(missing))
own = {"check-merge-conflicts", "lint"}
extra = sorted(set(hooks) - set(expected) - own)
if extra:
    problems.append("hooks outside the named set and this repository's own: " + ", ".join(extra))
for name in sorted(own - set(hooks)):
    problems.append(f"this repository's own hook {name} is gone")
large = hooks.get("check-added-large-files")
if large:
    if "--maxkb=1024" not in large["args"]:
        problems.append(f"check-added-large-files lost the 1024 KB ceiling: {large['args']}")
    if "--enforce-all" in large["args"]:
        problems.append("check-added-large-files passes --enforce-all")
ban = hooks.get("ban-added-ct-recordings")
if ban and "--preset ct-recordings" not in ban["entry"]:
    problems.append(f"ban-added-ct-recordings is not the set's ct-recordings ban: {ban['entry']}")
lint = hooks.get("lint")
if lint:
    if lint["entry"] != "just lint":
        problems.append(f"lint entry is {lint['entry']!r}, not 'just lint'")
    if lint["pass_filenames"]:
        problems.append("lint passes file names; `just lint` checks the whole repository")
    if not any(p.startswith("just") for p in generated["lintPackages"]):
        problems.append(f"lint does not provide just: {generated['lintPackages']}")
if problems:
    for p in problems:
        print("FAIL:", p, file=sys.stderr)
    sys.exit(1)
print(f"PASS: the generated set is mcl-standard-hooks ({len(required)} hooks) plus check-merge-conflicts and just lint")
EOF
