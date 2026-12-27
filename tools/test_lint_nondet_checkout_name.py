#!/usr/bin/env python3
"""The nondeterminism lint must not depend on the checkout's directory name.

Allowlist entries name files as `<repository>/<path from the git toplevel>`,
where `<repository>` comes from the `origin` remote. A linked worktree or a
second clone usually lives in a directory with some other name, and the lint
must accept the same allowlist there.

No mocks: each case copies this repository's real sources into a fresh git
checkout under a different directory name and runs the real scanner over them
and over the real sibling nim-everywhere sources.
"""
from __future__ import annotations
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import lint_nondet as lint

PROJECT = Path(__file__).resolve().parents[1]
ALLOWLIST = PROJECT / 'tools' / 'nondet_allowlist.json'
NIM_EVERYWHERE_SRC = PROJECT.parent / 'nim-everywhere' / 'src'
# Deliberately not the repository's name.
CHECKOUT_NAME = 'checkout-under-another-name'


def git(*args: str, cwd: Path, stdin: bytes | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(['git', *args], cwd=cwd, input=stdin, capture_output=True, check=True)


def copy_checkout(destination: Path, origin: str | None) -> Path:
    """Copy the files git owns here (tracked and untracked-not-ignored) into a
    new git repository at `destination`, optionally with an `origin` remote."""
    listing = git('ls-files', '-z', '--cached', '--others', '--exclude-standard', cwd=PROJECT)
    names = {name.decode() for name in listing.stdout.split(b'\0') if name}
    names.add('.gitignore')
    for name in sorted(names):
        source = PROJECT / name
        target = destination / name
        # Submodule entries are directories, and a deleted tracked file has no
        # bytes; neither is part of what the lint scans.
        if source.is_symlink():
            target.parent.mkdir(parents=True, exist_ok=True)
            os.symlink(os.readlink(source), target)
        elif source.is_file():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)
    git('init', '-q', str(destination), cwd=destination.parent)
    # Stage what is tracked here, so a tracked file that matches an ignore
    # pattern stays part of the copy's inventory too.
    tracked = git('ls-files', '-z', '--cached', cwd=PROJECT).stdout.split(b'\0')
    staged = [name for name in tracked
              if name and (destination / name.decode()).is_file()]
    git('add', '-f', '--pathspec-from-file=-', '--pathspec-file-nul',
        cwd=destination, stdin=b'\0'.join(staged))
    if origin is not None:
        git('remote', 'add', 'origin', origin, cwd=destination)
    return destination


def run_lint(checkout: Path) -> subprocess.CompletedProcess:
    # The checkout's own scanner, so its trusted-backend path is the copied one.
    command = [sys.executable, str(checkout / 'tools' / 'lint_nondet.py'),
               '--allowlist', str(ALLOWLIST), str(checkout / 'src'), str(NIM_EVERYWHERE_SRC)]
    return subprocess.run(command, capture_output=True, text=True)


@unittest.skipUnless(NIM_EVERYWHERE_SRC.is_dir(),
                     f'sibling nim-everywhere sources not found at {NIM_EVERYWHERE_SRC}')
class CheckoutNameTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        base = Path(cls.temp.name)
        cls.origin = git('remote', 'get-url', 'origin', cwd=PROJECT).stdout.decode().strip()
        cls.with_origin = copy_checkout(base / 'with-origin' / CHECKOUT_NAME, cls.origin)
        cls.without_origin = copy_checkout(base / 'without-origin' / CHECKOUT_NAME, None)
        cls.reference = run_lint(PROJECT)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_differently_named_checkout_matches_this_checkout(self):
        self.assertEqual(self.reference.returncode, 0, self.reference.stderr)
        result = run_lint(self.with_origin)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, self.reference.stdout)

    def test_without_origin_the_directory_name_decides(self):
        # Positive control: the copy really carries another name, and only the
        # remote makes it match the allowlist.
        result = run_lint(self.without_origin)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn('allowance count mismatch', result.stderr)


class RemoteNameTests(unittest.TestCase):
    def test_remote_url_forms(self):
        cases = {
            'https://github.com/example/isonim': 'isonim',
            'https://github.com/example/isonim.git': 'isonim',
            'git@github.com:example/isonim.git': 'isonim',
            'git@github.com:isonim.git': 'isonim',
            'https://github.com/example/isonim/': 'isonim',
            'https://github.com/example/isonim.git/': 'isonim',
            '/srv/git/isonim': 'isonim',
            '/srv/git/isonim.git': 'isonim',
            '/srv/git/isonim/.git': 'isonim',
            '../isonim': 'isonim',
        }
        for url, name in cases.items():
            with self.subTest(url=url):
                self.assertEqual(lint.repository_name(url), name)

    def test_unusable_url_has_no_name(self):
        for url in ['', '/', '.git']:
            with self.subTest(url=url):
                self.assertEqual(lint.repository_name(url), '')


if __name__ == '__main__':
    unittest.main()
