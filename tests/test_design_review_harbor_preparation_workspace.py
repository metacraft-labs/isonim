"""The Harbor preparation suite holds inside an enclosing Repro workspace.

A developer's isonim checkout usually sits in a Repro workspace that declares
the real ``agent-harbor``. Inside such a workspace the CLI refuses an explicit
``ISONIM_AGENT_HARBOR_SIBLING`` that differs from the declared role, and that
refusal is the product's intended behavior. The preparation suite brings its
own fixture Harbor, so it has to declare that Harbor itself rather than rely on
the checkout having no workspace above it.

This test builds such an enclosing workspace for real: a disposable workspace
declares its own ``agent-harbor`` checkout and holds a copy of the CLI in its
``isonim`` checkout. It confirms through the production role parser and the
real ``repro`` that the CLI there sees that declaration, then runs a case of the
preparation suite against that CLI copy (``ISONIM_TEST_CLI``). Nothing is
mocked; the case must pass exactly as it does outside any workspace.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from helpers.editor_workspace_roles import source_role, workspace_root
from helpers.repro_workspace_fixture import create_workspace, install_cli

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get('ISONIM_TEST_CLI', str(ROOT / 'build/bin/isonim')))
SUITE = ROOT / 'tests/test_design_review_harbor_preparation.py'
# A case whose setup prepares the fixture Harbor through the CLI, so a refused
# Harbor path fails it; it adds no further cold build of its own.
CASE = 'Preparation.test_failed_generation_can_retry_without_blocking_health'


class EnclosingWorkspace(unittest.TestCase):
    def test_suite_declares_its_own_harbor_inside_a_workspace_declaring_another(self):
        with tempfile.TemporaryDirectory(prefix='isonim-enclosing-workspace-') as scratch:
            workspace = create_workspace(Path(scratch).resolve(), ['isonim', 'agent-harbor'], files={
                'agent-harbor': {'Cargo.toml': '# the enclosing workspace\'s Harbor\n',
                                 'repro.nim': '# not the preparation fixture producer\n'}})
            cli = install_cli(workspace, CLI)
            # The CLI copy sees the enclosing declaration, as the product reads it.
            self.assertEqual(workspace_root(cli.parent), workspace)
            self.assertEqual(source_role(workspace / 'isonim', 'agent-harbor', required=False),
                             (workspace / 'agent-harbor').resolve())
            environ = {**os.environ, 'ISONIM_TEST_CLI': str(cli)}
            result = subprocess.run([sys.executable, str(SUITE), CASE], env=environ,
                                    capture_output=True, text=True, timeout=1200)
            output = result.stdout[-6000:] + result.stderr[-6000:]
            self.assertEqual(result.returncode, 0, output)
            self.assertIn('Ran 1 test', result.stderr, output)


if __name__ == '__main__':
    unittest.main()
