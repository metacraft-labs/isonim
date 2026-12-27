"""The editor launcher's consumer-bridge contract against metacraft-web.

The same real launcher, HTTP, process and filesystem boundaries as
test_editor_server.py (see its header for each controlled peer and why it is
there), run against the private metacraft-web consumer's bridge
(../metacraft-web/tools/serve_editor_dev_bridge.mjs). It is an explicit
acceptance check, outside the default `repro test` run, because a public
checkout of this repository has no metacraft-web sibling. Run it by naming its
collection: `repro build test-editor-server-metacraft-web`. A missing sibling
fails the run; it is never skipped.
"""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_editor_server  # noqa: E402  (the shared launcher harness)


def load_tests(loader, tests, pattern):
    # Only the metacraft-web case: the harness module's own test_ methods are
    # the default edge's, and this module must not run them a second time.
    return unittest.TestSuite([test_editor_server.LauncherTests(
        'metacraft_web_consumer_bridge_keeps_agent_streams_and_existing_routes')])


if __name__ == '__main__':
    unittest.main()
