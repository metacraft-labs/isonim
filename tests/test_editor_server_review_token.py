"""editor_server_review_token: the front proxy adds the review daemon's launch
token to what it forwards to the daemon (SEC-972).

The review daemon answers every request but `/health` only with its launch
token in `X-IsoNim-Review-Token` (`spec/isonim-editor.md` § Network access).
The claims, against the real launcher command line:

1. An `/api/` request reaches the daemon with the token from the daemon's
   token file, read at each request, so a rewritten file is picked up; a
   token the client sent is never forwarded. `--daemon-token-file`,
   `ISONIM_REVIEW_TOKEN_FILE` and the daemon's default path for the URL's
   port (`$XDG_RUNTIME_DIR/isonim-review/token-<port>`) each name the file.
2. A token file that is missing, a symlink, not mode 0600, or holds anything
   but a token is a 502 and nothing reaches the daemon, whatever the client
   sent.
3. The token is in none of the proxy's output and none of its replies.
4. A daemon URL whose host is not `localhost` or a loopback IP address as
   written gets no token: the request is a 502 and nothing is forwarded.
   The test writes 127.0.0.1 as one number (`2130706433`), which reaches
   the capture server, so the proxy reading the host would show.
5. With the real daemon (`build/bin/isonim-review`, which the proxy starts
   and gives a token file in a fresh private directory): a request through
   the proxy is admitted by the daemon, the same request straight to the
   daemon without the token is refused (401), and the directory is gone
   once the proxy has stopped.
6. The proxy's source-operation route asks the daemon to authorize the
   operation with the editor control credential. With no token to send (a
   daemon URL that is not loopback as written, or a missing token file) it
   is a 502 and nothing reaches the daemon, the control credential included;
   with the loopback URL and the token file, the request arrives with the
   token (the positive control).
7. The loopback check reads the URL as written, once: an `http` URL whose
   host is `localhost`, in 127.0.0.0/8 or `::1` is loopback; a zone after
   `%` on any address, a number that only resolves to 127.0.0.1, another
   scheme and other hosts are not. The source route connects to the host
   the check accepted: with a zone it is a 502 and nothing is sent.
8. The proxy's own calls to the daemon (the source route's authorization,
   and the readiness check of a daemon it started) go to the daemon and
   nowhere else: a daemon that answers by pointing to another listener gets
   the call, with the token, and the other listener gets nothing.
9. Those calls go to the daemon's address whatever the environment says
   about reaching other hosts: with `http_proxy` and `HTTP_PROXY` naming
   another listener (and no `no_proxy`), the daemon gets the call, with the
   token, and the other listener gets nothing.
10. A daemon URL naming `localhost` is 127.0.0.1, where the daemon listens:
   with the daemon on 127.0.0.1 and another listener on `::1` at the same
   port, the proxy's forwarded request and its own call reach the daemon,
   with the token, and the other listener gets nothing. (Skipped, saying
   so, where `::1` cannot be listened on.)

The daemon of claims 1-4 and 6 is a capture server on an ephemeral 127.0.0.1 port
given with `--daemon-url`. Every listener is on 127.0.0.1.
"""
import http.client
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
HEADER = 'X-IsoNim-Review-Token'


class CaptureDaemon(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address=('127.0.0.1', 0)):
        self.address_family = socket.AF_INET6 if ':' in address[0] else socket.AF_INET
        self.tokens = []
        self.controls = []
        # When set, every answer is a 302 to `location` plus the path.
        self.location = None
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def answer(self):
                outer.tokens.append(self.headers.get_all(HEADER) or [])
                outer.controls.append(self.headers.get_all('X-IsoNim-Control') or [])
                if outer.location is not None:
                    self.send_response(302)
                    self.send_header('Location', outer.location + self.path)
                    self.send_header('Content-Length', '0')
                    self.end_headers()
                    return
                body = b'{"ok":true}'
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                if self.command != 'HEAD':
                    self.wfile.write(body)

            def do_POST(self):
                self.rfile.read(int(self.headers.get('Content-Length', '0')))
                self.answer()

            do_GET = do_OPTIONS = answer

            def log_message(self, *args):
                pass

        super().__init__(address, Handler)
        threading.Thread(target=self.serve_forever, daemon=True).start()


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def ask(port, method='GET', path='/api/editor/state', headers=None):
    connection = http.client.HTTPConnection('127.0.0.1', port, timeout=10)
    try:
        body = b'{}' if method == 'POST' else None
        connection.request(method, path, body, {'Content-Type': 'application/json', **(headers or {})})
        response = connection.getresponse()
        return response.status, response.read().decode(errors='replace')
    finally:
        connection.close()


def write_token(path, text=None):
    token = secrets.token_hex(32)
    path.write_text(token + '\n' if text is None else text)
    path.chmod(0o600)
    return token


class ReviewTokenInjection(unittest.TestCase):
    texts = []
    tokens = []

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        (self.directory / 'index.html').write_text('<html><head></head><body>Editor</body></html>')
        self.daemon = CaptureDaemon()
        self.addCleanup(self.daemon.server_close)
        self.addCleanup(self.daemon.shutdown)

    def tearDown(self):
        self.temp.cleanup()

    def start(self, args=(), env=None, daemon_host='127.0.0.1'):
        port = free_port()
        command = [sys.executable, str(LAUNCHER), '--directory', str(self.directory),
                   '--project-root', str(self.directory), '--port', str(port), '--bind', '127.0.0.1',
                   '--daemon-url', f'http://{daemon_host}:{self.daemon.server_port}', *args]
        environment = dict(os.environ)
        environment.pop('ISONIM_REVIEW_TOKEN_FILE', None)
        environment.update(env or {})
        output = tempfile.TemporaryFile(mode='w+')
        child = subprocess.Popen(command, stdout=output, stderr=output, env=environment)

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

    def remember(self, token):
        type(self).tokens.append(token)
        return token

    def test_an_api_request_carries_the_token_read_at_each_request(self):
        token_file = self.directory / 'review.token'
        first = self.remember(write_token(token_file))
        port = self.start(('--daemon-token-file', str(token_file)))
        other = self.remember(secrets.token_hex(32))
        for method in ('GET', 'POST', 'OPTIONS'):
            status, reply = ask(port, method, headers={HEADER: other})
            type(self).texts.append(reply)
            self.assertEqual(status, 200, method)
        self.assertEqual(self.daemon.tokens, [[first]] * 3)
        second = self.remember(write_token(token_file))
        self.assertEqual(ask(port)[0], 200)
        self.assertEqual(self.daemon.tokens[-1], [second])

    def test_the_token_file_may_come_from_the_environment_or_the_default_path(self):
        named = self.directory / 'named.token'
        token = self.remember(write_token(named))
        port = self.start(env={'ISONIM_REVIEW_TOKEN_FILE': str(named)})
        self.assertEqual(ask(port)[0], 200)
        self.assertEqual(self.daemon.tokens, [[token]])
        runtime = self.directory / 'runtime'
        (runtime / 'isonim-review').mkdir(parents=True, mode=0o700)
        default = runtime / 'isonim-review' / f'token-{self.daemon.server_port}'
        token = self.remember(write_token(default))
        port = self.start(env={'XDG_RUNTIME_DIR': str(runtime)})
        self.assertEqual(ask(port)[0], 200)
        self.assertEqual(self.daemon.tokens[-1], [token])

    def test_a_missing_or_unsafe_token_file_is_a_502_that_forwards_nothing(self):
        good = self.directory / 'good.token'
        token = self.remember(write_token(good))
        cases = {}
        cases['missing'] = self.directory / 'missing.token'
        cases['symlink'] = self.directory / 'link.token'
        cases['symlink'].symlink_to(good)
        cases['open'] = self.directory / 'open.token'
        write_token(cases['open'])
        cases['open'].chmod(0o644)
        for name, text in (('upper', token.upper() + '\n'), ('short', token[:63] + '\n'),
                           ('two', token + '\n' + token + '\n'), ('empty', '')):
            cases[name] = self.directory / f'{name}.token'
            write_token(cases[name], text)
        for name, path in cases.items():
            with self.subTest(name=name):
                port = self.start(('--daemon-token-file', str(path)))
                for method in ('GET', 'POST', 'OPTIONS'):
                    status, reply = ask(port, method, headers={HEADER: token})
                    type(self).texts.append(reply)
                    self.assertEqual(status, 502, (name, method))
                self.assertEqual(self.daemon.tokens, [])
        # Positive control: the same proxy setup with the good file.
        port = self.start(('--daemon-token-file', str(good)))
        self.assertEqual(ask(port)[0], 200)
        self.assertEqual(self.daemon.tokens, [[token]])

    def test_a_daemon_url_that_is_not_loopback_gets_no_token(self):
        token_file = self.directory / 'review.token'
        token = self.remember(write_token(token_file))
        for host in ('2130706433', '127.1'):
            with self.subTest(host=host):
                port = self.start(('--daemon-token-file', str(token_file)), daemon_host=host)
                for method in ('GET', 'POST', 'OPTIONS'):
                    status, reply = ask(port, method)
                    type(self).texts.append(reply)
                    self.assertEqual(status, 502, (host, method))
                self.assertEqual(self.daemon.tokens, [])
        # Positive control: the same proxy setup with the loopback address.
        port = self.start(('--daemon-token-file', str(token_file)))
        self.assertEqual(ask(port)[0], 200)
        self.assertEqual(self.daemon.tokens, [[token]])

    def test_the_source_route_sends_nothing_without_the_daemon_s_token(self):
        token_file = self.directory / 'review.token'
        token = self.remember(write_token(token_file))
        control = {'X-IsoNim-Control': 'control-credential-' + secrets.token_hex(8)}
        # The source route is served only with a daemon binary; the daemon
        # is asked to authorize before the binary is used.
        source = ('--daemon-binary', str(self.directory / 'no-such-binary'))
        cases = [(host, ('--daemon-token-file', str(token_file)))
                 for host in ('2130706433', '127.1', '[::1%2eexample.invalid]', '[::1%25lo]')]
        cases.append(('127.0.0.1', ('--daemon-token-file', str(self.directory / 'missing.token'))))
        for host, args in cases:
            with self.subTest(host=host, args=args):
                port = self.start((*args, *source), daemon_host=host)
                status, reply = ask(port, 'POST', '/api/editor/source/operation', control)
                type(self).texts.append(reply)
                self.assertEqual(status, 502, (host, reply))
                self.assertEqual(self.daemon.tokens, [])
        # Positive control: the loopback URL with the token file reaches the
        # daemon, with the token.
        port = self.start(('--daemon-token-file', str(token_file), *source))
        ask(port, 'POST', '/api/editor/source/operation', control)
        self.assertEqual(self.daemon.tokens, [[token]])

    def test_the_loopback_check_reads_the_url_as_written(self):
        sys.path.insert(0, str(ROOT / 'tools'))
        try:
            import editor_server
        finally:
            sys.path.pop(0)
        for url in ('http://localhost:1/', 'http://LOCALHOST:1/', 'http://127.0.0.1:1/',
                    'http://127.0.0.2:1/', 'http://[::1]:1/'):
            with self.subTest(url=url):
                self.assertTrue(editor_server.is_loopback_url(url))
        for url in ('http://127.0.0.1%25lo:1/', 'http://2130706433:1/', 'http://127.1:1/',
                    'http://192.0.2.1:1/', 'http://[2001:db8::1]:1/', 'http://[2001:db8::1%25lo]:1/',
                    'http://[::1%25lo]:1/', 'http://[::1%2eexample.invalid]:1/',
                    'http://[::ffff:127.0.0.1]:1/', 'https://127.0.0.1:1/', '//127.0.0.1:1/',
                    'http://localhost.example.invalid:1/', 'http://:1/', 'not a url'):
            with self.subTest(url=url):
                self.assertFalse(editor_server.is_loopback_url(url))
        # The host a call connects to is the one checked, in its usual form.
        self.assertEqual(editor_server.daemon_endpoint('http://[::1]:5/base/'), ('::1', 5, '/base'))
        self.assertEqual(editor_server.daemon_endpoint('http://127.0.0.2:5'), ('127.0.0.2', 5, ''))

    def other_listener(self):
        other = CaptureDaemon()
        self.addCleanup(other.server_close)
        self.addCleanup(other.shutdown)
        return other, f'http://127.0.0.1:{other.server_port}'

    def readiness_check(self, token_file):
        """`await_daemon` on a daemon that printed `READY <capture port>`."""
        sys.path.insert(0, str(ROOT / 'tools'))
        try:
            import editor_server
        finally:
            sys.path.pop(0)

        class Running:
            returncode = None

            def poll(self):
                return None
        lines = __import__('queue').Queue()
        lines.put(f'READY {self.daemon.server_port}')
        try:
            editor_server.await_daemon(Running(), lines, 10, str(token_file))
        except (RuntimeError, OSError):
            pass  # The capture server is not the daemon: no 204.

    def test_the_proxy_s_own_calls_follow_the_daemon_nowhere(self):
        token_file = self.directory / 'review.token'
        token = self.remember(write_token(token_file))
        control = {'X-IsoNim-Control': 'control-credential-' + secrets.token_hex(8)}
        other, elsewhere = self.other_listener()
        self.daemon.location = elsewhere
        port = self.start(('--daemon-token-file', str(token_file),
                           '--daemon-binary', str(self.directory / 'no-such-binary')))
        status, reply = ask(port, 'POST', '/api/editor/source/operation', control)
        type(self).texts.append(reply)
        self.assertNotEqual(status, 200, reply)
        self.readiness_check(token_file)
        self.assertEqual(self.daemon.tokens, [[token], [token]])
        self.assertEqual(self.daemon.controls[0], [control['X-IsoNim-Control']])
        self.assertEqual(other.tokens, [])
        self.assertEqual(other.controls, [])

    def test_the_proxy_s_own_calls_reach_the_daemon_whatever_the_environment(self):
        token_file = self.directory / 'review.token'
        token = self.remember(write_token(token_file))
        control = {'X-IsoNim-Control': 'control-credential-' + secrets.token_hex(8)}
        other, elsewhere = self.other_listener()
        routes = {'http_proxy': elsewhere, 'HTTP_PROXY': elsewhere, 'no_proxy': '', 'NO_PROXY': ''}
        port = self.start(('--daemon-token-file', str(token_file),
                           '--daemon-binary', str(self.directory / 'no-such-binary')), env=routes)
        status, reply = ask(port, 'POST', '/api/editor/source/operation', control)
        type(self).texts.append(reply)
        saved = {name: os.environ.get(name) for name in routes}
        os.environ.update(routes)
        try:
            self.readiness_check(token_file)
        finally:
            for name, value in saved.items():
                if value is None:
                    os.environ.pop(name, None)
                else:
                    os.environ[name] = value
        self.assertEqual(self.daemon.tokens, [[token], [token]])
        self.assertEqual(self.daemon.controls[0], [control['X-IsoNim-Control']])
        self.assertEqual(other.tokens, [])
        self.assertEqual(other.controls, [])

    def test_localhost_is_the_address_the_daemon_listens_on(self):
        sys.path.insert(0, str(ROOT / 'tools'))
        try:
            import editor_server
        finally:
            sys.path.pop(0)
        self.assertEqual(editor_server.daemon_endpoint('http://localhost:5/'), ('127.0.0.1', 5, ''))
        token_file = self.directory / 'review.token'
        token = self.remember(write_token(token_file))
        control = {'X-IsoNim-Control': 'control-credential-' + secrets.token_hex(8)}
        try:
            other = CaptureDaemon(('::1', self.daemon.server_port))
        except OSError as error:
            self.skipTest(f'no listener on [::1]:{self.daemon.server_port} here: {error}')
        self.addCleanup(other.server_close)
        self.addCleanup(other.shutdown)
        port = self.start(('--daemon-token-file', str(token_file),
                           '--daemon-binary', str(self.directory / 'no-such-binary')), daemon_host='localhost')
        self.assertEqual(ask(port)[0], 200)
        status, reply = ask(port, 'POST', '/api/editor/source/operation', control)
        type(self).texts.append(reply)
        self.assertEqual(self.daemon.tokens, [[token], [token]])
        self.assertEqual(other.tokens, [])

    def test_with_the_real_daemon_the_proxy_s_requests_are_admitted(self):
        binary = ROOT / 'build/bin/isonim-review'
        if not binary.exists():
            self.fail('build/bin/isonim-review missing; run `just isonim-review-build`')
        port = free_port()
        output = tempfile.TemporaryFile(mode='w+')
        environment = dict(os.environ)
        environment.pop('ISONIM_REVIEW_TOKEN_FILE', None)
        before = set(Path(tempfile.gettempdir()).glob('isonim-review-*'))
        ours = []
        child = subprocess.Popen([sys.executable, str(LAUNCHER), '--directory', str(self.directory),
                                  '--project-root', str(self.directory), '--port', str(port), '--bind', '127.0.0.1',
                                  '--daemon-binary', str(binary)], stdout=output, stderr=output, env=environment)
        try:
            deadline = time.monotonic() + 60
            text = ''
            while time.monotonic() < deadline and f'Editor listening on http://127.0.0.1:{port}/' not in text:
                self.assertIsNone(child.poll(), text)
                time.sleep(.1)
                output.seek(0)
                text = output.read()
            ready = re.search(r'^READY (\d+)$', text, re.M)
            self.assertIsNotNone(ready, text)
            daemon_port = int(ready[1])
            # Through the proxy: admitted (the daemon's own 404 for an
            # unknown path, not its 401).
            status, reply = ask(port, 'GET', '/api/agent/no-such')
            self.assertEqual(status, 404, reply)
            self.assertEqual(ask(port, 'OPTIONS', '/api/agent/sessions')[0], 204)
            # Straight to the daemon without the token: refused.
            self.assertEqual(ask(daemon_port, 'GET', '/api/agent/no-such')[0], 401)
            self.assertEqual(ask(daemon_port, 'OPTIONS', '/api/agent/sessions')[0], 401)
            created = [p for p in set(Path(tempfile.gettempdir()).glob('isonim-review-*')) - before
                       if (p / 'token').exists()]
            self.assertEqual(len(created), 1, created)
            ours = created
            self.assertEqual(ours[0].stat().st_mode & 0o777, 0o700)
            self.assertEqual((ours[0] / 'token').stat().st_mode & 0o777, 0o600)
        finally:
            child.terminate()
            child.wait(20)
            output.seek(0)
            type(self).texts.append(output.read())
            output.close()
        for directory in ours:
            self.assertFalse(directory.exists(), f'{directory} outlived the proxy')

    def test_zz_no_output_and_no_reply_carries_a_token(self):
        self.assertTrue(type(self).texts)
        for token in type(self).tokens:
            for text in type(self).texts:
                self.assertNotIn(token, text)


if __name__ == '__main__':
    unittest.main()
