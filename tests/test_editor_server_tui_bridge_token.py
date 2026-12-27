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
5. Every request whose `Host` is not exactly one of the proxy's own
   (`127.0.0.1:<port>`, `localhost:<port>`, any letter case), or that has
   no `Host` or two, is a 421 before anything else, whatever its method and
   path (the page, the source catalog, `/artifacts/`, `/assets/`, `/live`,
   `/api/`, an upgrade), with or without an own `Origin`: nothing reaches
   the daemon, a launcher or a kept frontend, and no page or bootstrap
   secret is served.
6. A POST or OPTIONS request with a foreign `Origin` is a 403 on every path,
   not only `/api/`, and a kept frontend sees nothing; one with the
   proxy's own `Origin` is forwarded with that `Origin`.
7. The page's `isonim-review-api` meta tag names the proxy's own origin the
   page was asked for, never a `Host` value, and the bootstrap meta tag
   carries the secret HTML-escaped.
8. A token file that is a symlink, or is not mode 0600, is a 502 that
   forwards nothing, as a malformed one is.
9. An `/api/` request reaches the daemon without the browser's `Origin`.
   A kept frontend receives the `Origin` only when it is exactly the
   proxy's own: a GET or HEAD outside `/api/` with a foreign one, or with
   two, is served without it.

The launcher is a capture server on 127.0.0.1:8112, the tui-term bridge port
(`BRIDGE_PORTS`), the daemon a capture server on an ephemeral port given
with `--daemon-url`, and the kept frontend (claims 5 and 6) a capture
server the proxy starts with `--frontend-command`, which listens on the
127.0.0.1 port the proxy gives it. No other substitutes.
"""
import http.server
import json
import os
from pathlib import Path
import re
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


def request(port, method='GET', path='/', hosts=None, origins=()):
    """A raw request: ``hosts`` None sends the proxy's own Host, a tuple
    sends each (none for ``()``)."""
    if hosts is None:
        hosts = (f'127.0.0.1:{port}',)
    text = f'{method} {path} HTTP/1.1\r\n'
    for host in hosts:
        text += f'Host: {host}\r\n'
    for origin in origins:
        text += f'Origin: {origin}\r\n'
    if method not in ('GET', 'HEAD'):
        text += 'Content-Length: 0\r\n'
    return exchange(port, text + 'Connection: close\r\n\r\n')


def status_of(reply):
    return reply.split('\r\n')[0].split(' ')[1] if reply else ''


# The kept frontend's stand-in: listens on 127.0.0.1:$PORT, answers 200 with
# a page, and appends each request's method, path and Origin to the file
# named by argv[1].
CAPTURE_FRONTEND = r"""
import http.server, json, os, sys
log = sys.argv[1]
class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self):
        with open(log, 'a') as f:
            f.write(json.dumps([self.command, self.path, self.headers.get('Origin')]) + '\n')
        body = b'<html><head></head><body>frontend</body></html>'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    do_GET = do_POST = do_OPTIONS = answer
    def log_message(self, *args):
        pass
http.server.HTTPServer(('127.0.0.1', int(os.environ['PORT'])), Handler).serve_forever()
"""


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
        # The review daemon's launch token file (the proxy adds its token to
        # every `/api/` request; `test_editor_server_review_token.py`).
        self.review_token_file = self.directory / 'review.token'
        self.review_token_file.write_text(secrets.token_hex(32) + '\n')
        self.review_token_file.chmod(0o600)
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

    def frontend_seen(self):
        log = self.directory / 'frontend.log'
        if not log.exists():
            return []
        return [json.loads(line) for line in log.read_text().splitlines()]

    def start(self, by_flag=True, frontend=False, bootstrap=None):
        port = free_port()
        args = [sys.executable, str(LAUNCHER), '--directory', str(self.directory),
                '--project-root', str(self.directory), '--port', str(port), '--bind', '127.0.0.1',
                '--daemon-url', f'http://127.0.0.1:{self.daemon.server_port}',
                '--daemon-token-file', str(self.review_token_file)]
        env = dict(os.environ)
        env.pop('ISONIM_TUI_TERM_TOKEN_FILE', None)
        env.pop('ISONIM_EDITOR_BROWSER_BOOTSTRAP', None)
        if bootstrap is not None:
            env['ISONIM_EDITOR_BROWSER_BOOTSTRAP'] = bootstrap
        if by_flag:
            args += ['--tui-term-token-file', str(self.token_file)]
        else:
            env['ISONIM_TUI_TERM_TOKEN_FILE'] = str(self.token_file)
        if frontend:
            script = self.directory / 'capture_frontend.py'
            script.write_text(CAPTURE_FRONTEND)
            args += ['--frontend-command', sys.executable, str(script), str(self.directory / 'frontend.log')]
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
        # The daemon is never handed the browser's Origin.
        self.assertEqual([origin for _, origin in self.daemon.seen], [None, None])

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
                    self.token_file.chmod(0o600)
                self.assertIn(' 502 ', self.ask(port, '/tui-bridge', (own,)).split('\r\n')[0])
        time.sleep(.1)
        self.assertEqual(self.launcher.heads, [])

    def test_a_request_to_another_host_is_a_421_before_anything_else(self):
        secret = secrets.token_hex(16)
        (self.directory / 'artifacts').mkdir()
        (self.directory / 'artifacts' / 'x.txt').write_text('artifact')
        for frontend in (False, True):
            with self.subTest(frontend=frontend):
                port = self.start(frontend=frontend, bootstrap=secret)
                own = f'http://127.0.0.1:{port}'
                foreign = (('evil.example',), (f'evil.example:{port}',), (f'127.0.0.1:{port + 1}',),
                           ('127.0.0.1',), (f'127.0.0.2:{port}',), (f'[::1]:{port}',),
                           (f'127.0.0.1:{port}.evil.example',), ('',), (),
                           (f'127.0.0.1:{port}', 'evil.example'))
                paths = ('/', '/index.html', '/api/editor/state', '/api/editor/source/catalog',
                         '/artifacts/x.txt', '/assets/x', '/live', '/live/x', '/other')
                for hosts in foreign:
                    for method in ('GET', 'HEAD', 'POST', 'OPTIONS'):
                        for path in paths:
                            for origins in ((), (own,)):
                                reply = request(port, method, path, hosts, origins)
                                type(self).texts.append(reply)
                                self.assertEqual(status_of(reply), '421', (hosts, method, path, reply))
                                self.assertNotIn(secret, reply)
                                self.assertNotIn('Editor', reply)
                    upgrade_text = ('GET /tui-bridge HTTP/1.1\r\n' + ''.join(f'Host: {h}\r\n' for h in hosts) +
                                    f'Origin: {own}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
                                    'Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n')
                    self.assertEqual(status_of(exchange(port, upgrade_text)), '421', hosts)
                time.sleep(.1)
                self.assertEqual(self.daemon.seen, [])
                self.assertEqual(self.launcher.heads, [])
                # The startup probe is the frontend's only request so far.
                self.assertEqual([seen[1] for seen in self.frontend_seen()], ['/'] if frontend else [])
                # The own hosts, in any letter case, are served.
                for host in (f'127.0.0.1:{port}', f'localhost:{port}', f'LocalHost:{port}'):
                    self.assertEqual(status_of(request(port, 'GET', '/', (host,))), '200', host)
                    self.assertEqual(status_of(request(port, 'GET', '/api/editor/state', (host,))), '200', host)
                (self.directory / 'frontend.log').unlink(missing_ok=True)
                self.daemon.seen.clear()

    def test_a_non_get_request_from_another_origin_is_refused_on_every_path(self):
        port = self.start(frontend=True)
        own = f'http://127.0.0.1:{port}'
        (self.directory / 'frontend.log').unlink(missing_ok=True)
        for method in ('POST', 'OPTIONS'):
            for path in ('/', '/index.html', '/save', '/api/editor/state', '/api/editor/publish'):
                for origin in ('http://evil.example', 'null', f'http://127.0.0.1:{port + 1}'):
                    with self.subTest(method=method, path=path, origin=origin):
                        self.assertEqual(status_of(request(port, method, path, origins=(origin,))), '403')
        time.sleep(.1)
        self.assertEqual(self.frontend_seen(), [])
        self.assertEqual(self.daemon.seen, [])
        # The proxy's own origin is forwarded to the frontend, with it.
        self.assertEqual(status_of(request(port, 'POST', '/save', origins=(own,))), '200')
        self.assertEqual(status_of(request(port, 'POST', '/save')), '200')
        self.assertEqual(self.frontend_seen(), [['POST', '/save', own], ['POST', '/save', None]])
        # A plain GET of the page from another origin is not refused for it.
        self.assertEqual(status_of(request(port, 'GET', '/', origins=('http://evil.example',))), '200')

    def test_only_the_own_origin_is_forwarded_to_the_frontend(self):
        port = self.start(frontend=True)
        own = f'http://127.0.0.1:{port}'
        (self.directory / 'frontend.log').unlink(missing_ok=True)
        # A GET outside /api/ is served whatever its Origin (the page may be
        # loaded from anywhere), but a foreign one, or two, never reach the
        # frontend.
        foreign = (('http://evil.example',), ('null',), (f'http://127.0.0.1:{port + 1}',), (own, own),
                   (own, 'http://evil.example'))
        for origins in foreign:
            for path in ('/', '/index.html', '/app.js'):
                with self.subTest(path=path, origins=origins):
                    self.assertEqual(status_of(request(port, 'GET', path, origins=origins)), '200')
        # Positive control: the own origin, alone, is forwarded.
        self.assertEqual(status_of(request(port, 'GET', '/app.js', origins=(own,))), '200')
        seen = self.frontend_seen()
        self.assertEqual([entry[2] for entry in seen], [None] * (3 * len(foreign)) + [own], seen)

    def test_the_page_names_its_own_origin_never_a_host_value(self):
        secret = 'a"b<c>&' + secrets.token_hex(8)
        escaped = secret.replace('&', '&amp;').replace('"', '&quot;').replace('<', '&lt;').replace('>', '&gt;')
        for frontend in (False, True):
            with self.subTest(frontend=frontend):
                port = self.start(frontend=frontend, bootstrap=secret)
                for host in (f'127.0.0.1:{port}', f'localhost:{port}', f'LOCALHOST:{port}'):
                    page = request(port, 'GET', '/', (host,))
                    self.assertEqual(status_of(page), '200', page)
                    metas = re.findall(r'<meta name="isonim-review-api" content="([^"]*)">', page)
                    self.assertEqual(metas, [f'http://{host.lower()}'], page)
                    if not frontend:
                        self.assertIn(f'<meta name="isonim-editor-bootstrap" content="{escaped}">', page)
                        self.assertNotIn(secret, page)

    def test_a_token_file_that_is_a_symlink_or_not_0600_is_a_502(self):
        port = self.start()
        own = f'http://127.0.0.1:{port}'
        target = self.directory / 'real.token'
        target.write_text(self.token + '\n')
        target.chmod(0o600)
        for label in ('symlink', '0644', '0400', '0660'):
            with self.subTest(label):
                self.token_file.unlink(missing_ok=True)
                if label == 'symlink':
                    self.token_file.symlink_to(target)
                else:
                    self.token_file.write_text(self.token + '\n')
                    self.token_file.chmod(int(label, 8))
                self.assertIn(' 502 ', self.ask(port, '/tui-bridge', (own,)).split('\r\n')[0])
        time.sleep(.1)
        self.assertEqual(self.launcher.heads, [])
        self.token_file.unlink()
        self.write_token()
        self.assertIn(' 101 ', self.ask(port, '/tui-bridge', (own,)).split('\r\n')[0])

    def test_zz_no_output_and_no_reply_carries_a_token(self):
        # Runs last (unittest orders by name) over every earlier case's output.
        self.assertGreaterEqual(len(type(self).tokens), 5)
        self.assertTrue(type(self).texts)
        for token in type(self).tokens:
            for text in type(self).texts:
                self.assertNotIn(token, text)


if __name__ == '__main__':
    unittest.main()
