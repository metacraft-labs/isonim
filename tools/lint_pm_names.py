#!/usr/bin/env python3
"""Refuse the name of a project-management repository in tracked files.

IsoNim is a public repository. Its plans, issue records and internal
specifications live in project-management repositories, whose names end in
`-pm`; a comment, a test or a document here states the requirement it guards
in the code's own terms and never names, links to or cites one of them.

Every file `git ls-files` lists is read (binary files and submodule entries
are skipped), as is every tracked path, and each word that ends in `-pm`, in
any letter case, is reported as `path:line: name`. The exit status is 1 when
there is one, and 0 otherwise.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

# A word made of letters, digits, `_`, `.` and `-` that ends in `-pm`: the
# `-pm` must follow a letter, digit or `_`, and must not run on into a longer
# word (`-pmx`, `-pm-2`). So `npm`, `rpm` and a `--pm` flag are not names.
PM_NAME = re.compile(
    rb"(?<![A-Za-z0-9_.-])[A-Za-z0-9_](?:[A-Za-z0-9_.-]*[A-Za-z0-9_])?-pm(?![A-Za-z0-9_-])",
    re.IGNORECASE,
)


def tracked_paths(root):
    out = subprocess.check_output(["git", "ls-files", "-z"], cwd=root)
    return [raw.decode("utf-8", "surrogateescape") for raw in out.split(b"\0") if raw]


def findings(root):
    """Every `-pm` name in the tracked files of `root`, as report lines."""
    result = []
    for relative in tracked_paths(root):
        for match in PM_NAME.finditer(relative.encode("utf-8", "surrogateescape")):
            result.append(f"{relative}: path names {match.group().decode()}")
        path = root / relative
        if path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        if b"\0" in data[:8192]:
            continue
        for match in PM_NAME.finditer(data):
            line = data.count(b"\n", 0, match.start()) + 1
            name = match.group().decode("utf-8", "replace")
            result.append(f"{relative}:{line}: {name}")
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path,
                        default=Path(__file__).resolve().parent.parent)
    root = parser.parse_args(argv).root.resolve()
    found = findings(root)
    for line in found:
        print(line)
    if found:
        print(f"lint_pm_names: {len(found)} name(s) of a project-management "
              "repository in tracked files; state the requirement in the code's "
              "own terms instead", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
