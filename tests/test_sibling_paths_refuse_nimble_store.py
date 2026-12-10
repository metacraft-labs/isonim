"""A test build reads faststreams and stew from the siblings, never from nimble.

`tests/config.nims` puts `../nim-faststreams` and `../nim-stew` (the checkouts
beside this one) on the search path. When a checkout is missing, Nim drops the
path without a word, and an import of `faststreams/...` or `stew/...` used to
fall through to the developer's nimble store (`~/.nimble/pkgs2`). The test then
compiled against whatever that store held: an old `faststreams-0.3.0` that
imports `stew/ranges/ptr_arith`, which newer stews no longer have, or a stew
that happens to compile. The result depended on the machine, not on the
revisions `.github/sibling-repos` pins.

Each case below copies the real `tests/config.nims` into a scratch workspace
(`<tmp>/ws/isonim/tests/`), gives Nim a nimble store holding such stale
packages, and compiles a probe that imports the package:

* sibling missing: the compile must fail, name the missing sibling, and must
  not have read anything from the nimble store;
* sibling present: the compile must succeed and the probe must run against the
  sibling's module, even though the store holds the same package.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / "tests/config.nims"

# A 40-hex checksum, as nimble names `pkgs2` entries `<name>-<ver>-<sha1>`.
STORE_HASH = "f2417efb" + "0" * 32

# package -> (sibling dir, module the probe imports, stale store content)
CASES = {
    "faststreams": (
        "nim-faststreams",
        "faststreams/outputs",
        # The real faststreams-0.3.0 `outputs.nim` line 11.
        'import stew/ranges/ptr_arith\nconst origin* = "nimble store"\n',
    ),
    "stew": (
        "nim-stew",
        "stew/ptrops",
        # A store stew that compiles: the build would go green against it.
        'const origin* = "nimble store"\n',
    ),
}


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


class SiblingPathsRefuseNimbleStore(unittest.TestCase):
    def workspace(self, temporary: str, package: str, with_sibling: bool):
        sibling, module, stale = CASES[package]
        root = Path(temporary)
        tests = root / "ws/isonim/tests"
        tests.mkdir(parents=True)
        shutil.copyfile(CONFIG, tests / "config.nims")
        write(tests / "probe.nim", f"import {module}\necho \"origin=\", origin\n")

        store = root / "home/.nimble/pkgs2"
        version = "0.3.0" if package == "faststreams" else "0.1.0"
        write(store / f"{package}-{version}-{STORE_HASH}" / f"{module}.nim", stale)
        write(store / f"{package}-{version}-{STORE_HASH}" / f"{package}.nimble",
              f'version = "{version}"\n')
        # The newer stew of the same store, which no longer has stew/ranges.
        write(store / f"stew-0.5.0-{'d' * 40}" / "stew/ptrops.nim",
              'const origin* = "nimble store"\n')
        write(store / f"stew-0.5.0-{'d' * 40}" / "stew.nimble", 'version = "0.5.0"\n')

        if with_sibling:
            write(root / "ws" / sibling / f"{module}.nim", 'const origin* = "sibling"\n')
        return root, tests / "probe.nim", store

    def compile(self, root: Path, probe: Path, store: Path):
        env = {k: v for k, v in os.environ.items()
               if k not in ("NIMBLE_DIR", "XDG_CONFIG_HOME", "XDG_CACHE_HOME")}
        env["HOME"] = str(root / "home")
        # Name the store on the command line too, so that it is consulted
        # whatever the toolchain's own nim.cfg says the nimble path is.
        return subprocess.run(
            ["nim", "c", "-r", "--hints:off", f"--nimblePath:{store}",
             f"--nimcache:{root / 'cache'}", f"--out:{root / 'probe'}", str(probe)],
            cwd=root, env=env, text=True, capture_output=True, timeout=600,
        )

    def test_missing_sibling_fails_and_names_it(self):
        for package, (sibling, module, _) in CASES.items():
            with self.subTest(package=package), tempfile.TemporaryDirectory(
                prefix="isonim-sibling-"
            ) as temporary:
                root, probe, store = self.workspace(temporary, package, with_sibling=False)
                result = self.compile(root, probe, store)
                output = result.stdout + result.stderr
                self.assertNotEqual(result.returncode, 0,
                                    f"compiled without ../{sibling}:\n{output}")
                self.assertNotIn(str(store), output,
                                 f"resolved {module} from the nimble store:\n{output}")
                self.assertNotIn("origin=nimble store", output)
                self.assertIn(sibling, output,
                              f"the failure does not name ../{sibling}:\n{output}")

    def test_present_sibling_wins_over_the_store(self):
        for package, (sibling, _, _) in CASES.items():
            with self.subTest(package=package), tempfile.TemporaryDirectory(
                prefix="isonim-sibling-"
            ) as temporary:
                root, probe, store = self.workspace(temporary, package, with_sibling=True)
                result = self.compile(root, probe, store)
                output = result.stdout + result.stderr
                self.assertEqual(result.returncode, 0, output)
                self.assertIn("origin=sibling", result.stdout, output)


if __name__ == "__main__":
    unittest.main()
