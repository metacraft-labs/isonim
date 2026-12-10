#!/usr/bin/env python3
"""The flake takes its shared inputs from devops-modules and builds with flake-parts.

metacraft-dev-guidelines `policies/writing-nix-flakes.md` §1 makes
`metacraft-labs/devops-modules` (the `nixos-modules` input) the central input:
a flake follows its `nixpkgs`, `flake-parts` and `git-hooks` instead of pinning
its own. §2 requires `flake-parts`. A flake that pins `nixpkgs` itself builds
every consumer of `lib.<system>.buildStaticSite` with a compiler and toolchain
that are not the organisation's shared revision.

Asserted on the committed `flake.lock`, which is what Nix evaluates, and on
`flake.nix`:

* `nixos-modules` is locked to github:metacraft-labs/devops-modules;
* `nixpkgs` (its nixpkgs-unstable), `flake-parts` and `git-hooks` are
  `follows` into `nixos-modules`, as is `flake-utils`, kept only as the name
  downstream flakes read through `isonim.inputs`;
* no root input locks nixpkgs, git-hooks.nix, flake-parts or flake-utils
  directly;
* the outputs are built with `flake-parts.lib.mkFlake`, not flake-utils.

Needs only Python; nothing is fetched. `nix build
.#checks.<system>.static-site-fixture --rebuild` (`just test-static-site-nix`)
and `nix develop` check that the outputs still build.

    python3 tests/test_flake_inputs.py
"""
import json
import pathlib
import re
import unittest

REPO = pathlib.Path(__file__).resolve().parent.parent
LOCK = json.loads((REPO / "flake.lock").read_text())
FLAKE_NIX = (REPO / "flake.nix").read_text()
NODES = LOCK["nodes"]
ROOT_INPUTS = NODES[LOCK["root"]]["inputs"]

CENTRAL = "nixos-modules"
# Inputs devops-modules provides, by the name this flake uses and the path it
# follows. nixpkgs is devops-modules' nixpkgs-unstable, the channel this flake
# tracks. `flake-utils` is unused here; it stays a follows because isonim-docs
# reads `isonim.inputs.flake-utils`.
FOLLOWED = {
    "nixpkgs": [CENTRAL, "nixpkgs-unstable"],
    "flake-parts": [CENTRAL, "flake-parts"],
    "git-hooks": [CENTRAL, "git-hooks-nix"],
    "flake-utils": [CENTRAL, "flake-utils"],
}
# Repositories that only devops-modules may pin.
SHARED_REPOS = {
    ("NixOS", "nixpkgs"),
    ("cachix", "git-hooks.nix"),
    ("hercules-ci", "flake-parts"),
    ("numtide", "flake-utils"),
}


def _strip_nix_comments(text):
    return "\n".join(re.sub(r"#.*", "", line) for line in text.splitlines())


class FlakeInputsFollowDevopsModules(unittest.TestCase):
    def test_central_input_is_devops_modules(self):
        self.assertIn(CENTRAL, ROOT_INPUTS, "flake.lock has no nixos-modules input")
        ref = ROOT_INPUTS[CENTRAL]
        self.assertIsInstance(ref, str, "nixos-modules must be a locked input, not a follows")
        node = NODES[ref]
        self.assertEqual(
            (node["original"].get("type"), node["original"].get("owner"), node["original"].get("repo")),
            ("github", "metacraft-labs", "devops-modules"),
            f"nixos-modules is not github:metacraft-labs/devops-modules: {node['original']}",
        )
        self.assertEqual(node["locked"].get("type"), "github", node["locked"])
        self.assertRegex(node["locked"].get("rev", ""), r"^[0-9a-f]{40}$")
        self.assertTrue(node["locked"].get("narHash", "").startswith("sha256-"))

    def test_shared_inputs_follow_devops_modules(self):
        for name, path in FOLLOWED.items():
            with self.subTest(input=name):
                self.assertIn(name, ROOT_INPUTS, f"flake.lock has no {name} input")
                self.assertEqual(
                    ROOT_INPUTS[name],
                    path,
                    f"{name} must follow {'/'.join(path)}, not be pinned by this flake",
                )
                # The followed path exists in devops-modules' own inputs.
                target = NODES[ROOT_INPUTS[CENTRAL]]["inputs"]
                self.assertIn(path[1], target, f"devops-modules has no {path[1]} input")

    def test_no_root_input_pins_a_shared_repository(self):
        for name, ref in ROOT_INPUTS.items():
            if isinstance(ref, list):
                continue
            original = NODES[ref].get("original", {})
            with self.subTest(input=name):
                self.assertNotIn(
                    (original.get("owner"), original.get("repo")),
                    SHARED_REPOS,
                    f"root input {name} pins {original.get('owner')}/{original.get('repo')} itself",
                )

    def test_outputs_use_flake_parts(self):
        code = _strip_nix_comments(FLAKE_NIX)
        self.assertTrue("flake-parts.lib.mkFlake" in code, "outputs are not built with flake-parts")
        self.assertFalse("flake-utils.lib" in code, "outputs still use flake-utils")
        self.assertRegex(
            code,
            r'nixos-modules\.url\s*=\s*"github:metacraft-labs/devops-modules"',
            "flake.nix does not declare nixos-modules",
        )
        for name, path in FOLLOWED.items():
            with self.subTest(input=name):
                self.assertRegex(
                    code,
                    rf'{re.escape(name)}\.follows\s*=\s*"{re.escape("/".join(path))}"',
                    f"flake.nix does not make {name} follow {'/'.join(path)}",
                )


if __name__ == "__main__":
    unittest.main(verbosity=2)
