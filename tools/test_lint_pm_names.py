#!/usr/bin/env python3
"""Self-test of tools/lint_pm_names.py, then the check of this checkout.

The fixtures build the names they look for at run time, so this file names
no project-management repository itself.
"""
import atexit
import contextlib
import io
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lint_pm_names  # noqa: E402

PM = "-" + "pm"


def git(root, *args):
    subprocess.run(["git", *args], cwd=root, check=True, capture_output=True)


def fixture(files, untracked=()):
    tmp = Path(tempfile.mkdtemp(prefix="lint-pm-names-"))
    atexit.register(shutil.rmtree, tmp, True)
    git(tmp, "init", "-q")
    for name, data in files.items():
        path = tmp / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data if isinstance(data, bytes) else data.encode())
    if files:
        git(tmp, "add", "--", *files)
    for name, data in untracked:
        (tmp / name).write_text(data)
    return tmp


def expect(label, files, want, untracked=()):
    got = lint_pm_names.findings(fixture(files, untracked))
    if got != want:
        raise SystemExit(f"{label}: expected {want!r}, got {got!r}")
    with contextlib.redirect_stdout(io.StringIO()), \
            contextlib.redirect_stderr(io.StringIO()):
        status = lint_pm_names.main(["--root", str(fixture(files, untracked))])
    if status != (1 if want else 0):
        raise SystemExit(f"{label}: exit status {status} for {want!r}")


expect("clean tree", {"a.nim": "## Undo restores the value.\n"}, [])
expect("ordinary words", {
    "a.sh": "npm ci; rpm -q x; cmd --pm; x -pm; acme-pmx; acme-pm-2; a.pm\n"}, [])
expect("a citation in a comment", {
    "src/a.nim": "## line one\n## (acme" + PM + " issue 2026-01-01-x)\n"},
    ["src/a.nim:2: acme" + PM])
expect("any letter case", {"t.mjs": "// Acme" + PM.upper() + " issue\n"},
       ["t.mjs:1: Acme" + PM.upper()])
expect("a path inside the repository", {
    "x.sh": "# see reprobuild" + PM + "/spec/CLI/hooks.md\n"},
    ["x.sh:1: reprobuild" + PM])
expect("a dotted or hyphenated name", {"J": "x my.org-web" + PM + ": y\n"},
       ["J:1: my.org-web" + PM])
expect("a tracked file whose path names one", {
    "notes/acme" + PM + "/a.txt": "plain\n"},
    ["notes/acme" + PM + "/a.txt: path names acme" + PM])
expect("untracked files are not read", {"a.txt": "plain\n"}, [],
       untracked=[("b.txt", "acme" + PM + "\n")])
expect("binary files are not read", {
    "a.bin": b"\0\1acme" + PM.encode() + b"\n"}, [])

expect("this repository's own project-management name", {
    "tests/t.nim": "## isonim" + PM + " issue 2026-01-01-x\n"},
    ["tests/t.nim:1: isonim" + PM])

# This checkout: no tracked file names a project-management repository. The
# scan must have read the checkout, not an empty or wrong root: a clean result
# over a handful of files proves nothing.
root = Path(__file__).resolve().parent.parent
scanned = len(lint_pm_names.tracked_paths(root))
if scanned < 1000:
    raise SystemExit(f"test_lint_pm_names: only {scanned} tracked file(s) "
                     f"under {root}; expected the whole checkout")
found = lint_pm_names.findings(root)
if found:
    print("\n".join(found))
    raise SystemExit(f"test_lint_pm_names: {len(found)} name(s) of a "
                     "project-management repository in tracked files")
print(f"test_lint_pm_names: ok ({scanned} tracked files scanned)")
