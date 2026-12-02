"""editor_server_binds_loopback_by_default: the editor's front proxy listens on
loopback unless told otherwise, and never serves the browser bootstrap secret
beyond it.

The page the front proxy serves carries the secret that registers an editor
instance, so it may only reach clients on this host. These tests run the real
launcher module:

* the command line's default listen address, and `serve`'s, is loopback;
* the loopback decision for each address form (IPv4 127.0.0.0/8, ``::1``,
  ``localhost``, wildcard, empty, routable IPv4/IPv6, other host names);
* the launcher started with default arguments reports a loopback listener and
  serves the secret there (the positive control for the next case);
* the handler built for a non-loopback listen address serves a page with no
  secret. To avoid opening a socket on a network interface, that handler is
  served on 127.0.0.1: the secret is decided from the configured address when
  the handler is built (`instance_handler`, which `serve_proxy` uses), not
  from the socket, so the page is the one a remote client would get.

* `serve_proxy` itself, configured with a non-loopback address, serves a page
  with no secret. This is the one seam: a fresh copy of the launcher module
  has its listener class replaced by a subclass that records the configured
  address and listens on 127.0.0.1 with an ephemeral port instead, so the
  test opens no socket on a network interface. Everything else is the real
  `serve_proxy` (its handler wiring, request loop and shutdown on a daemon
  exit); the "daemon" that ends the loop is a real child process the test
  terminates.

No other substitutes: the external-daemon mode of the launcher points at an unused
loopback port, because these cases fetch only the page, never the API.
"""
import functools
import http.client
import importlib.util
import inspect
import os
import queue
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / 'tools/editor_server.py'
SECRET = 'feedface' * 8
BOOTSTRAP_META = b'isonim-editor-bootstrap'


def load_launcher():
    spec = importlib.util.spec_from_file_location('editor_launcher_bind', LAUNCHER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


LAUNCHER_MODULE = load_launcher()


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def fetch_page(port):
    connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
    try:
        connection.request('GET', '/')
        response = connection.getresponse()
        return response.status, response.read()
    finally:
        connection.close()


class LoopbackDefaultTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        (self.directory / 'index.html').write_text('<html><head></head><body>Editor</body></html>')

    def tearDown(self):
        self.temp.cleanup()

    def test_default_arguments_bind_loopback(self):
        args = LAUNCHER_MODULE.build_parser().parse_args(
            ['--directory', str(self.directory), '--project-root', str(self.directory), '--port', '0'])
        self.assertTrue(LAUNCHER_MODULE.is_loopback_bind(args.bind), args.bind)
        self.assertEqual(args.bind, '127.0.0.1')
        default = inspect.signature(LAUNCHER_MODULE.serve).parameters['bind'].default
        self.assertTrue(LAUNCHER_MODULE.is_loopback_bind(default), default)

    def test_loopback_decision_for_each_address_form(self):
        for bind in ('127.0.0.1', '127.1.2.3', '127.255.255.254', '::1', 'localhost', 'LocalHost'):
            with self.subTest(bind=bind):
                self.assertTrue(LAUNCHER_MODULE.is_loopback_bind(bind))
                self.assertEqual(LAUNCHER_MODULE.served_bootstrap(bind, SECRET), SECRET)
        for bind in ('', '0.0.0.0', '::', '10.0.0.1', '192.0.2.1', '128.0.0.1', '2001:db8::1',
                     'example.invalid', 'localhost.example.invalid', '[::1]'):
            with self.subTest(bind=bind):
                self.assertFalse(LAUNCHER_MODULE.is_loopback_bind(bind))
                self.assertEqual(LAUNCHER_MODULE.served_bootstrap(bind, SECRET), '')

    def test_launcher_with_default_arguments_listens_on_loopback_and_serves_the_secret_there(self):
        port = free_port()
        output = tempfile.TemporaryFile(mode='w+')
        child = subprocess.Popen(
            [sys.executable, str(LAUNCHER), '--directory', str(self.directory),
             '--project-root', str(self.directory), '--port', str(port),
             '--daemon-url', f'http://127.0.0.1:{free_port()}'],
            stdout=output, stderr=output,
            env=dict(os.environ, ISONIM_EDITOR_BROWSER_BOOTSTRAP=SECRET))
        try:
            deadline = time.monotonic() + 30
            listening = ''
            while time.monotonic() < deadline and not listening:
                self.assertIsNone(child.poll(), 'launcher exited early')
                output.seek(0)
                listening = next((line for line in output.read().splitlines()
                                  if line.startswith('Editor listening on ')), '')
                time.sleep(.05)
            self.assertEqual(listening, f'Editor listening on http://127.0.0.1:{port}/')
            status, page = fetch_page(port)
            self.assertEqual(status, 200)
            self.assertIn(BOOTSTRAP_META, page)
            self.assertIn(SECRET.encode(), page)
        finally:
            child.terminate()
            child.wait(10)
            output.close()

    def serve_handler(self, bind):
        """Serve the handler `serve_proxy` would build for `bind`, on loopback."""
        handler = LAUNCHER_MODULE.instance_handler(bind, f'http://127.0.0.1:{free_port()}',
                                                   browser_bootstrap=SECRET)
        server = LAUNCHER_MODULE.EditorHTTPServer(
            ('127.0.0.1', 0), functools.partial(handler, directory=str(self.directory)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server.server_address[1]

    def test_page_for_a_non_loopback_bind_carries_no_bootstrap_secret(self):
        # Positive control: the same handler for a loopback bind serves it.
        status, page = fetch_page(self.serve_handler('127.0.0.1'))
        self.assertEqual(status, 200)
        self.assertIn(SECRET.encode(), page)
        for bind in ('0.0.0.0', '::', '', '192.0.2.1', 'example.invalid'):
            with self.subTest(bind=bind):
                status, page = fetch_page(self.serve_handler(bind))
                self.assertEqual(status, 200)
                self.assertIn(b'Editor', page)
                self.assertNotIn(SECRET.encode(), page)
                self.assertNotIn(BOOTSTRAP_META, page)

    def serve_through_serve_proxy(self, bind):
        """The page `serve_proxy` serves when configured to listen on `bind`.

        The listener class of a private copy of the launcher module is
        replaced so that the socket is opened on 127.0.0.1 with an ephemeral
        port whatever `bind` says (see the module docstring); the handler is
        whatever `serve_proxy` builds for `bind`.
        """
        module = load_launcher()
        listening = queue.Queue()

        class LoopbackListener(module.EditorHTTPServer):
            address_family = socket.AF_INET

            def __init__(self, address, handler):
                self.configured_bind = address[0]
                super().__init__(('127.0.0.1', 0), handler)
                listening.put((self.configured_bind, self.server_port))

        module.EditorHTTPServer = LoopbackListener
        module.EditorHTTPServer6 = LoopbackListener
        stopper = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
        self.addCleanup(stopper.wait, 10)
        self.addCleanup(stopper.terminate)
        outcome = []

        def run():
            try:
                module.serve_proxy(self.directory, 0, bind, f'http://127.0.0.1:{free_port()}',
                                   daemon=stopper, browser_bootstrap=SECRET)
            except RuntimeError as error:
                outcome.append(str(error))

        thread = threading.Thread(target=run, daemon=True)
        thread.start()
        configured, port = listening.get(timeout=10)
        self.assertEqual(configured, bind)
        try:
            return fetch_page(port)
        finally:
            stopper.terminate()
            thread.join(10)
            self.assertFalse(thread.is_alive(), 'serve_proxy did not stop when its daemon exited')
            self.assertEqual(len(outcome), 1)
            self.assertIn('Editor daemon exited', outcome[0])

    def test_serve_proxy_for_a_non_loopback_bind_serves_no_bootstrap_secret(self):
        # Positive control: the same path configured for loopback serves it.
        status, page = self.serve_through_serve_proxy('127.0.0.1')
        self.assertEqual(status, 200)
        self.assertIn(SECRET.encode(), page)
        for bind in ('0.0.0.0', '::', '192.0.2.1'):
            with self.subTest(bind=bind):
                status, page = self.serve_through_serve_proxy(bind)
                self.assertEqual(status, 200)
                self.assertIn(b'Editor', page)
                self.assertNotIn(SECRET.encode(), page)
                self.assertNotIn(BOOTSTRAP_META, page)


if __name__ == '__main__':
    unittest.main()
