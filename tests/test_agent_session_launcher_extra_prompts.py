#!/usr/bin/env python3
"""Unit tests for agent_session_launcher.py extra-instructions support."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import agent_session_launcher as launcher


class TestAgentSessionLauncherExtraPrompts(unittest.TestCase):
    def test_load_instructions_appends_extra_files_in_order(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "base.md"
            ext1 = Path(tmp) / "ext1.md"
            ext2 = Path(tmp) / "ext2.md"
            base.write_text("# Base\nCore", encoding="utf-8")
            ext1.write_text("## Ext 1\nFirst", encoding="utf-8")
            ext2.write_text("## Ext 2\nSecond", encoding="utf-8")

            combined = launcher.load_instructions(str(base), [str(ext1), str(ext2)])
            self.assertEqual(combined, "# Base\nCore\n\n## Ext 1\nFirst\n\n## Ext 2\nSecond")

            req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "session/new", "params": {}}) + "\n"
            out = json.loads(launcher.inject_instructions(req, combined))
            appended = out["params"]["_meta"]["systemPrompt"]["append"]
            self.assertIn("Core", appended)
            self.assertIn("First", appended)
            self.assertIn("Second", appended)
            self.assertLess(appended.index("Core"), appended.index("First"))
            self.assertLess(appended.index("First"), appended.index("Second"))

    def test_load_instructions_rejects_empty_or_missing_extra_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "base.md"
            empty = Path(tmp) / "empty.md"
            base.write_text("# Base", encoding="utf-8")
            empty.write_text("   \n", encoding="utf-8")

            with self.assertRaises(ValueError):
                launcher.load_instructions(str(base), [str(empty)])
            with self.assertRaises(FileNotFoundError):
                launcher.load_instructions(str(base), [str(Path(tmp) / "missing.md")])


if __name__ == "__main__":
    unittest.main()
