"""editor_server_binds_loopback_by_default: the editor's front proxy listens on
loopback only.

The page the front proxy serves carries the secret that registers an editor
instance, and the proxy presents the tui-term launcher's launch token on the
page's behalf, so it may only be reached from this host. These tests run the
real launcher module:

* the command line's default listen address, and `serve`'s, is loopback;
* the loopback decision for each address form (IPv4 127.0.0.0/8, ``::1``,
  ``localhost``, wildcard, empty, routable IPv4/IPv6, other host names), and
  `require_loopback_bind` refusing every address that is not loopback;
* ``localhost`` is accepted only when it resolves to loopback addresses
  alone: this host's resolver is used for the positive case, and, since a
  test cannot reconfigure the resolver, a fresh copy of the module whose
  ``socket.getaddrinfo`` answers a non-loopback address (or nothing) for
  the negative ones;
* the launcher started with default arguments reports a loopback listener and
  serves the secret there (the positive control for the refusals);
* the launcher given a non-loopback ``--bind`` exits non-zero with a message
  naming the address and prints no listening line. Only addresses this host
  cannot listen on are given to it (a TEST-NET address, a documentation IPv6
  address, an ``.invalid`` name), so a launcher that failed to refuse fails
  to bind instead of listening on a network interface; the wildcard and
  empty forms are covered by the next two cases;
* `serve` refuses a non-loopback address before it builds or starts anything
  (a daemon binary that records being run is never run);
* ``localhost`` is listened on at the address it was checked to resolve to
  (an IPv4 one if any), never by name, so it is not resolved again; and a
  listener that reports a non-loopback address after binding is refused
  and closed (a fresh copy of the module with a recording listener, bound
  on 127.0.0.1 whatever it is asked);
* `serve_proxy` refuses one before its listener is constructed. To observe
  that without opening a socket on a network interface, a fresh copy of the
  launcher module has its listener class replaced by one that records being
  constructed and listens on 127.0.0.1 whatever it is asked; each refused
  call is given a daemon that has already exited, so a `serve_proxy` that
  failed to refuse returns at once. The loopback case, the positive control,
  constructs it and serves the page.

No other substitutes: the external-daemon mode of the launcher points at an unused
loopback port, because these cases fetch only the page, never the API.
"""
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
LOOPBACK_BINDS = ('127.0.0.1', '127.1.2.3', '127.255.255.254', '::1', 'localhost', 'LocalHost')
NON_LOOPBACK_BINDS = ('', '0.0.0.0', '::', '10.0.0.1', '192.0.2.1', '128.0.0.1', '2001:db8::1',
                      'example.invalid', 'localhost.example.invalid', '[::1]')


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
        for bind in LOOPBACK_BINDS:
            with self.subTest(bind=bind):
                self.assertTrue(LAUNCHER_MODULE.is_loopback_bind(bind))
                LAUNCHER_MODULE.require_loopback_bind(bind)
        for bind in NON_LOOPBACK_BINDS:
            with self.subTest(bind=bind):
                self.assertFalse(LAUNCHER_MODULE.is_loopback_bind(bind))
                with self.assertRaisesRegex(ValueError, 'not a loopback address'):
                    LAUNCHER_MODULE.require_loopback_bind(bind)

    def test_localhost_must_resolve_to_loopback_only(self):
        self.assertTrue(LAUNCHER_MODULE.resolves_to_loopback_only('localhost'))
        module = load_launcher()
        real = socket.getaddrinfo

        class Resolver:
            def __init__(self, answers):
                self.answers = answers

            def __getattr__(self, name):
                return getattr(socket, name)

            def getaddrinfo(self, host, *args, **kwargs):
                if self.answers is None:
                    raise socket.gaierror('no such name')
                return [(socket.AF_INET6 if ':' in a else socket.AF_INET, socket.SOCK_STREAM, 6, '', (a, 0))
                        for a in self.answers]

        for answers in (['192.0.2.1'], ['127.0.0.1', '192.0.2.1'], ['::1', '2001:db8::1'], [], None):
            with self.subTest(answers=answers):
                module.socket = Resolver(answers)
                for bind in ('localhost', 'LocalHost'):
                    with self.assertRaisesRegex(ValueError, 'does not resolve to loopback'):
                        module.require_loopback_bind(bind)
                # A numeric loopback address needs no resolution.
                module.require_loopback_bind('127.0.0.1')
        module.socket = Resolver(['127.0.0.1', '::1', '::1%lo'])
        module.require_loopback_bind('localhost')
        self.assertIs(socket.getaddrinfo, real)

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

    def test_launcher_refuses_a_non_loopback_bind(self):
        for bind in ('192.0.2.1', '2001:db8::1', 'example.invalid'):
            with self.subTest(bind=bind):
                port = free_port()
                result = subprocess.run(
                    [sys.executable, str(LAUNCHER), '--directory', str(self.directory),
                     '--project-root', str(self.directory), '--port', str(port), '--bind', bind,
                     '--daemon-url', f'http://127.0.0.1:{free_port()}'],
                    capture_output=True, text=True, timeout=30,
                    env=dict(os.environ, ISONIM_EDITOR_BROWSER_BOOTSTRAP=SECRET))
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn('not a loopback address', result.stderr)
                self.assertIn(repr(bind), result.stderr)
                self.assertNotIn('Editor listening', result.stdout)
                self.assertNotIn(SECRET, result.stdout + result.stderr)

    def test_serve_refuses_a_non_loopback_bind_before_starting_anything(self):
        marker = self.directory / 'daemon-ran'
        daemon = self.directory / 'daemon.sh'
        daemon.write_text(f'#!/bin/sh\ntouch {marker}\n')
        daemon.chmod(0o755)
        for bind in ('0.0.0.0', '192.0.2.1'):
            with self.subTest(bind=bind):
                with self.assertRaisesRegex(ValueError, 'not a loopback address'):
                    LAUNCHER_MODULE.serve(self.directory, self.directory, 0, bind,
                                          daemon_binary=daemon, startup_timeout=5)
                self.assertFalse(marker.exists(), 'the daemon was started')

    def test_localhost_listens_on_the_checked_address_never_the_name(self):
        module = load_launcher()
        asked = queue.Queue()

        class Resolver:
            def __init__(self, answers):
                self.answers = answers

            def __getattr__(self, name):
                return getattr(socket, name)

            def getaddrinfo(self, host, *args, **kwargs):
                return [(socket.AF_INET6 if ':' in a else socket.AF_INET, socket.SOCK_STREAM, 6, '', (a, 0))
                        for a in self.answers]

        class RecordingListener(module.EditorHTTPServer):
            address_family = socket.AF_INET

            def __init__(self, address, handler):
                asked.put(address[0])
                super().__init__(('127.0.0.1', 0), handler)

        module.EditorHTTPServer = RecordingListener
        module.EditorHTTPServer6 = RecordingListener
        exited = subprocess.Popen([sys.executable, '-c', 'pass'])
        exited.wait(10)
        for answers, address in ((['127.0.0.1'], '127.0.0.1'), (['::1', '127.0.0.2'], '127.0.0.2'),
                                 (['::1'], '::1')):
            with self.subTest(answers=answers):
                module.socket = Resolver(answers)
                self.assertEqual(module.require_loopback_bind('localhost'), address)
                with self.assertRaisesRegex(RuntimeError, 'daemon exited'):
                    module.serve_proxy(self.directory, 0, 'localhost', f'http://127.0.0.1:{free_port()}',
                                       daemon=exited, browser_bootstrap=SECRET)
                self.assertEqual(asked.get(timeout=10), address)
        self.assertTrue(asked.empty())

    def test_serve_proxy_refuses_a_listener_not_bound_to_loopback(self):
        module = load_launcher()
        bound = queue.Queue()

        class OffLoopbackListener(module.EditorHTTPServer):
            address_family = socket.AF_INET

            def __init__(self, address, handler):
                super().__init__(('127.0.0.1', 0), handler)

            def server_bind(self):
                # Listens on 127.0.0.1 and reports what a re-resolved name
                # could have bound instead.
                super().server_bind()
                bound.put(self.server_port)
                self.server_address = ('192.0.2.1', self.server_port)

        module.EditorHTTPServer = OffLoopbackListener
        exited = subprocess.Popen([sys.executable, '-c', 'pass'])
        exited.wait(10)
        with self.assertRaisesRegex(ValueError, "bound to '192.0.2.1', not a loopback address"):
            module.serve_proxy(self.directory, 0, '127.0.0.1', f'http://127.0.0.1:{free_port()}',
                               daemon=exited, browser_bootstrap=SECRET)
        # The refused listener is closed: nothing answers on its port.
        port = bound.get(timeout=10)
        with socket.socket() as probe:
            self.assertNotEqual(probe.connect_ex(('127.0.0.1', port)), 0)
        # Positive control: one reporting its real loopback address is kept.
        module.EditorHTTPServer = load_launcher().EditorHTTPServer
        with self.assertRaisesRegex(RuntimeError, 'daemon exited'):
            module.serve_proxy(self.directory, 0, '127.0.0.1', f'http://127.0.0.1:{free_port()}',
                               daemon=exited, browser_bootstrap=SECRET)

    def test_serve_proxy_refuses_a_non_loopback_bind_before_listening(self):
        module = load_launcher()
        constructed = queue.Queue()

        class RecordingListener(module.EditorHTTPServer):
            address_family = socket.AF_INET

            def __init__(self, address, handler):
                constructed.put(address[0])
                super().__init__(('127.0.0.1', 0), handler)
                constructed.put(self.server_port)

        module.EditorHTTPServer = RecordingListener
        module.EditorHTTPServer6 = RecordingListener
        exited = subprocess.Popen([sys.executable, '-c', 'pass'])
        exited.wait(10)
        for bind in ('0.0.0.0', '::', '192.0.2.1', ''):
            with self.subTest(bind=bind):
                with self.assertRaisesRegex(ValueError, 'not a loopback address'):
                    module.serve_proxy(self.directory, 0, bind, f'http://127.0.0.1:{free_port()}',
                                       daemon=exited, browser_bootstrap=SECRET)
                self.assertTrue(constructed.empty(), 'the listener was constructed')
        # Positive control: the loopback address listens and serves the page.
        stopper = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])
        self.addCleanup(stopper.wait, 10)
        self.addCleanup(stopper.terminate)
        outcome = []

        def run():
            try:
                module.serve_proxy(self.directory, 0, '127.0.0.1', f'http://127.0.0.1:{free_port()}',
                                   daemon=stopper, browser_bootstrap=SECRET)
            except RuntimeError as error:
                outcome.append(str(error))

        thread = threading.Thread(target=run, daemon=True)
        thread.start()
        self.assertEqual(constructed.get(timeout=10), '127.0.0.1')
        port = constructed.get(timeout=10)
        try:
            status, page = fetch_page(port)
            self.assertEqual(status, 200)
            self.assertIn(SECRET.encode(), page)
        finally:
            stopper.terminate()
            thread.join(10)
        self.assertFalse(thread.is_alive(), 'serve_proxy did not stop when its daemon exited')
        self.assertEqual(len(outcome), 1)
        self.assertIn('Editor daemon exited', outcome[0])


if __name__ == '__main__':
    unittest.main()
