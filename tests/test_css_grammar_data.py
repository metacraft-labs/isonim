#!/usr/bin/env python3
"""The CSS definitions the repository ships are what the pinned data gives.

Runs the real generator on the real data files, in a copy where a test changes
one of them. Nothing is mocked and nothing is downloaded.
"""

import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
DATA = "tools/css-grammar"
GENERATED = "src/isonim/css/values/definitions.nim"


def check(root):
    return subprocess.run([sys.executable, str(root / DATA / "generate.py"), "--check"],
                          capture_output=True, text=True, timeout=60)


class GrammarData(unittest.TestCase):
    def copy(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        shutil.copytree(REPO / DATA, root / DATA)
        (root / GENERATED).parent.mkdir(parents=True)
        shutil.copy(REPO / GENERATED, root / GENERATED)
        return root

    def test_the_generated_file_is_what_the_data_gives(self):
        result = check(REPO)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_one_changed_definition_is_noticed(self):
        root = self.copy()
        path = root / GENERATED
        text = path.read_text(encoding="utf-8")
        changed = text.replace('("float", "', '("float", "sideways | ', 1)
        self.assertNotEqual(text, changed)
        path.write_text(changed, encoding="utf-8")
        self.assertNotEqual(check(root).returncode, 0)

    def test_a_reference_nothing_defines_is_refused(self):
        root = self.copy()
        path = root / DATA / "webref.json"
        data = json.loads(path.read_text(encoding="utf-8"))
        del data["types"]["color"]
        path.write_text(json.dumps(data), encoding="utf-8")
        result = check(root)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("color: no definition", result.stderr)

    def test_every_local_entry_is_used_and_says_why(self):
        local = json.loads((REPO / DATA / "local.json").read_text(encoding="utf-8"))
        text = (REPO / GENERATED).read_text(encoding="utf-8")
        for kind in ("properties", "types"):
            for name, entry in local[kind].items():
                self.assertIn(f'("{name}", ', text)
                self.assertGreater(len(entry["reason"]), 20, name)

    def test_no_vendor_prefix_but_the_listed_ones(self):
        text = (REPO / GENERATED).read_text(encoding="utf-8")
        found = set(re.findall(r"(?<![\w-])-(?:webkit|moz|ms|o)-[\w-]+", text))
        self.assertEqual(found, {"-webkit-box", "-webkit-inline-box", "-webkit-legacy"})


if __name__ == "__main__":
    unittest.main()
