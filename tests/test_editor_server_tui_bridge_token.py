"""editor_server_tui_bridge_token: who may use the front proxy's bridges and
API, and the tui-term launch token it adds to `/tui-bridge` upgrades.

The tui-term launcher requires its launch token on every WebSocket upgrade
(the subprotocol `isonim-tui-serve.token.<token>`). The editor tab offers no
subprotocol, so the proxy adds the token, from the file the launcher wrote
with `--token-file`, and serves its own page only. The claims, against the
real launcher command line:

1. A WebSocket upgrade is forwarded only when it carries exactly one
   `Origin`, the proxy's own (`http://127.0.0.1:<port>` or
   `http://localhost:<port>`). A foreign origin, none, `null`, another port,
   another scheme, a trailing slash or a second `Origin` line is a 403, on
   `/tui-bridge` and `/bridge/<backend>` alike, and nothing reaches the
   launcher.
2. An `/api/` request with a foreign `Origin` is a 403 and the daemon sees
   nothing; with the proxy's own, or none (a command-line client), it is
   forwarded.
3. A `/tui-bridge` upgrade reaches the launcher with
   `isonim-tui-serve.token.<token>` after the subprotocols the browser
   offered, any token entry of the browser's own dropped, and the browser's
   `Origin` unchanged. The file is read at each upgrade, so a rewritten
   file is picked up; `--tui-term-token-file` and
   `ISONIM_TUI_TERM_TOKEN_FILE` both name it. A missing or malformed file
   is a 502 and nothing is forwarded. Other bridges get no token.
4. The token is in none of the server's output and none of its replies.

The launcher is a capture server on 127.0.0.1:8112, the tui-term bridge port
(`BRIDGE_PORTS`), and the daemon a capture server on an ephemeral port given
with `--daemon-url`. No other substitutes.
"""
import http.server
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / 'tools/editor_server.py'
TUI_TERM_PORT = 8112
PREFIX = 'isonim-tui-serve.token.'


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


class CaptureLauncher:
    """Answers every upgrade with a stub 101; records each request head."""

    def __init__(self, port):
        self.heads = []
        self.listener = socket.socket()
        # SO_REUSEADDR: an earlier run's connections may still sit in TIME_WAIT.
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(('127.0.0.1', port))
        self.listener.listen()
        self.listener.settimeout(0.2)
        self.stopping = False
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.thread.start()

    def run(self):
        while not self.stopping:
            try:
                stream, _ = self.listener.accept()
            except OSError:
                continue
            with stream:
                stream.settimeout(5)
                head = b''
                while b'\r\n\r\n' not in head:
                    chunk = stream.recv(4096)
                    if not chunk:
                        break
                    head += chunk
                self.heads.append(head.decode('latin-1'))
                stream.sendall(b'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n')

    def header(self, index, name):
        for line in self.heads[index].split('\r\n')[1:]:
            key, _, value = line.partition(':')
            if key.strip().lower() == name.lower():
                return value.strip()
        return None

    def close(self):
        self.stopping = True
        self.thread.join(5)
        self.listener.close()


class CaptureDaemon(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self):
        self.seen = []
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                outer.seen.append((self.path, self.headers.get('Origin')))
                body = b'{"ok":true}'
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        super().__init__(('127.0.0.1', 0), Handler)
        threading.Thread(target=self.serve_forever, daemon=True).start()


def exchange(port, request):
    """Send one raw request; the reply's head and body, as text."""
    with socket.create_connection(('127.0.0.1', port), timeout=10) as client:
        client.sendall(request.encode('latin-1'))
        reply = b''
        while b'\r\n\r\n' not in reply:
            chunk = client.recv(4096)
            if not chunk:
                break
            reply += chunk
        head, _, body = reply.partition(b'\r\n\r\n')
        length = 0
        for line in head.split(b'\r\n')[1:]:
            key, _, value = line.partition(b':')
            if key.strip().lower() == b'content-length':
                length = int(value)
        while len(body) < length:
            chunk = client.recv(4096)
            if not chunk:
                break
            body += chunk
        return (head + b'\r\n\r\n' + body).decode('latin-1')


def upgrade(port, path, origins=(), protocols=None):
    request = (f'GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n'
               'Upgrade: websocket\r\nConnection: Upgrade\r\n'
               'Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n')
    for origin in origins:
        request += f'Origin: {origin}\r\n'
    if protocols is not None:
        request += f'Sec-WebSocket-Protocol: {protocols}\r\n'
    return exchange(port, request + '\r\n')


def api_get(port, origins=()):
    request = f'GET /api/editor/state HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n'
    for origin in origins:
        request += f'Origin: {origin}\r\n'
    return exchange(port, request + '\r\n')


class TuiBridgeTokenTests(unittest.TestCase):
    tokens = []
    texts = []

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        (self.directory / 'index.html').write_text('<html><head></head><body>Editor</body></html>')
        self.token_file = self.directory / 'tui-term.token'
        self.token = self.write_token()
        try:
            self.launcher = CaptureLauncher(TUI_TERM_PORT)
        except OSError as error:
            self.fail(f'tui-term bridge port {TUI_TERM_PORT} is held by another listener: {error}')
        self.addCleanup(self.launcher.close)
        self.daemon = CaptureDaemon()
        self.addCleanup(self.daemon.server_close)
        self.addCleanup(self.daemon.shutdown)

    def tearDown(self):
        self.temp.cleanup()

    def write_token(self):
        token = secrets.token_hex(32)
        type(self).tokens.append(token)
        self.token_file.write_text(token + '\n')
        self.token_file.chmod(0o600)
        return token

    def start(self, by_flag=True):
        port = free_port()
        args = [sys.executable, str(LAUNCHER), '--directory', str(self.directory),
                '--project-root', str(self.directory), '--port', str(port), '--bind', '127.0.0.1',
                '--daemon-url', f'http://127.0.0.1:{self.daemon.server_port}']
        env = dict(os.environ)
        env.pop('ISONIM_TUI_TERM_TOKEN_FILE', None)
        if by_flag:
            args += ['--tui-term-token-file', str(self.token_file)]
        else:
            env['ISONIM_TUI_TERM_TOKEN_FILE'] = str(self.token_file)
        output = tempfile.TemporaryFile(mode='w+')
        child = subprocess.Popen(args, stdout=output, stderr=output, env=env)

        def stop():
            child.terminate()
            child.wait(10)
            output.seek(0)
            type(self).texts.append(output.read())
            output.close()
        self.addCleanup(stop)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            self.assertIsNone(child.poll(), 'launcher exited early')
            output.seek(0)
            if f'Editor listening on http://127.0.0.1:{port}/' in output.read():
                return port
            time.sleep(.05)
        self.fail('launcher did not start')

    def ask(self, *args, **kwargs):
        reply = upgrade(*args, **kwargs)
        type(self).texts.append(reply)
        return reply

    def test_an_upgrade_from_another_origin_is_refused_before_it_is_forwarded(self):
        port = self.start()
        own = f'http://127.0.0.1:{port}'
        for origins in ((), ('http://evil.example',), ('null',), ('',),
                        (f'http://127.0.0.1:{port + 1}',), (f'{own}/',), (f'https://127.0.0.1:{port}',),
                        (f'HTTP://127.0.0.1:{port}',), (f'{own}, http://evil.example',),
                        (own, own), (own, 'http://evil.example'), (f'http://[::1]:{port}',)):
            for path in ('/tui-bridge', '/bridge/gpui', '/bridge/nosuchbackend'):
                with self.subTest(path=path, origins=origins):
                    reply = self.ask(port, path, origins)
                    self.assertTrue(reply.startswith('HTTP/1.0 403') or reply.startswith('HTTP/1.1 403'), reply)
        time.sleep(.1)
        self.assertEqual(self.launcher.heads, [])
        for own_origin in (own, f'http://localhost:{port}'):
            self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (own_origin,)).split('\r\n')[0])
        self.assertEqual(len(self.launcher.heads), 2)

    def test_an_api_request_from_another_origin_is_refused(self):
        port = self.start()
        reply = api_get(port, ('http://evil.example',))
        self.assertIn(' 403 ', reply.split('\r\n')[0])
        time.sleep(.1)
        self.assertEqual(self.daemon.seen, [])
        for origins in ((f'http://127.0.0.1:{port}',), ()):
            self.assertIn(' 200 ', api_get(port, origins).split('\r\n')[0])
        self.assertEqual([path for path, _ in self.daemon.seen], ['/api/editor/state'] * 2)

    def test_the_tui_bridge_upgrade_carries_the_launch_token_read_at_request_time(self):
        port = self.start()
        own = f'http://127.0.0.1:{port}'
        self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (own,)))
        self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (own,), 'isonim-tui-serve'))
        self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (own,), f'isonim-tui-serve, {PREFIX}{"0" * 64}'))
        second = self.write_token()
        self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (own,)))
        protocols = [self.launcher.header(i, 'Sec-WebSocket-Protocol') for i in range(4)]
        self.assertEqual(protocols, [
            f'{PREFIX}{self.token}',
            f'isonim-tui-serve, {PREFIX}{self.token}',
            f'isonim-tui-serve, {PREFIX}{self.token}',
            f'{PREFIX}{second}',
        ])
        for i in range(4):
            self.assertEqual(self.launcher.header(i, 'Origin'), own)
            self.assertEqual(self.launcher.header(i, 'Host'), f'127.0.0.1:{TUI_TERM_PORT}')
            self.assertTrue(self.launcher.heads[i].startswith('GET / HTTP/1.1\r\n'))
            self.assertEqual(self.launcher.heads[i].lower().count('sec-websocket-protocol:'), 1)

    def test_the_token_file_may_come_from_the_environment(self):
        port = self.start(by_flag=False)
        self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (f'http://127.0.0.1:{port}',)))
        self.assertEqual(self.launcher.header(0, 'Sec-WebSocket-Protocol'), f'{PREFIX}{self.token}')

    def test_a_missing_or_malformed_token_file_is_a_502_that_forwards_nothing(self):
        port = self.start()
        own = f'http://127.0.0.1:{port}'
        for label, text in (('missing', None), ('empty', ''), ('not a token', 'hello\n'),
                            ('no newline', 'ab' * 32), ('upper case', 'AB' * 32 + '\n'),
                            ('two lines', 'ab' * 32 + '\n' + 'cd' * 32 + '\n')):
            with self.subTest(label):
                if text is None:
                    self.token_file.unlink(missing_ok=True)
                else:
                    self.token_file.write_text(text)
                self.assertIn(' 502 ', self.ask(port, '/tui-bridge', (own,)).split('\r\n')[0])
        time.sleep(.1)
        self.assertEqual(self.launcher.heads, [])

    def test_zz_no_output_and_no_reply_carries_a_token(self):
        # Runs last (unittest orders by name) over every earlier case's output.
        self.assertGreaterEqual(len(type(self).tokens), 5)
        self.assertTrue(type(self).texts)
        for token in type(self).tokens:
            for text in type(self).texts:
                self.assertNotIn(token, text)


if __name__ == '__main__':
    unittest.main()
