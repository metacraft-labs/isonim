"""Shared launcher tests across real HTTP, process and filesystem boundaries.

A controlled upstream HTTP server supplies barriers to prove incremental forwarding,
errors, and disconnection without a provider/network timing dependency. The real
editor daemon is used for configuration/workspace checks. This is launcher proof;
Harbor/provider scenario E2E coverage is separate. A controlled native frontend also writes real temporary files and exchanges
upgrade bytes to verify preserved consumer routes. A tiny child process exercises
supervisor ownership, including descendants, without invoking a GUI compiler.
Copied real ps executables and actual missing/nonzero/hung replacements exercise
preflight and cleanup failure at real process/filesystem boundaries. The delayed
REST peer proves ownership and shutdown budgets, not provider behavior. A cache
fixture uses real foreign process identities to represent stale numeric IDs
without forcing kernel PID reuse; all ownership checks remain real. A loaded
host is represented by a slow `ps`: a wrapper that sleeps and then execs the
real `ps`, placed first on PATH. Host load cannot be produced on demand, and the
launcher only observes how long `ps` takes, so the wrapper changes timing only;
the enumeration it returns is the real one; the slow-final-ps test's wrapper
is fast for its first two calls (preflight, SIGTERM round) and slow after, as
on a host whose load rises during shutdown, and the slow-preflight test's
wrapper is slow only on its first call, so only the preflight sees the load.
The scope-bound, late-group,
supervisor-margin and slow-final-ps tests lower the loaded module's
DAEMON_SHUTDOWN_SECONDS (to 6 s, 8 s and nominal + margin), because a real
daemon that ignores SIGTERM or finishes late would otherwise hold each test for
the full 75 s budget; the bound is computed from that attribute, so the
arithmetic under test is the same.

Source catalog reads run the real `isonim-review source-project --snapshot`
against a real built copy of examples/source_project. A busy project is real
lock contention: the test holds the project directory's flock, as another
editor instance or native client would. The one substitute is the read-timeout
case: a wrapper around the real binary sleeps before running it, because a
real metadata read cannot be made to outlive the server's limit on demand; it
changes timing only, and the server's read limit is shortened through its own
ISONIM_SOURCE_READ_TIMEOUT_SECONDS setting so the case takes seconds, not a
minute.
"""
import importlib.util
import contextlib
import io
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / 'tools/editor_server.py'


def _policy_launcher():
    spec = importlib.util.spec_from_file_location('editor_launcher_policy', LAUNCHER)
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module


# A launcher that owns a process runs its `ps` preflight before it serves, and
# that preflight may take up to PS_PREFLIGHT_SECONDS on a loaded host. On top
# of it the launcher gets one supervisor margin to start and answer.
_POLICY_LAUNCHER = _policy_launcher()
READY_PREFLIGHT_SECONDS = _POLICY_LAUNCHER.PS_PREFLIGHT_SECONDS
READY_STARTUP_MARGIN_SECONDS = _POLICY_LAUNCHER.SHUTDOWN_POLICY['supervisor_margin_seconds']
READY_SECONDS = READY_PREFLIGHT_SECONDS + READY_STARTUP_MARGIN_SECONDS


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def request(port, path='/', method='GET', body=None):
    connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
    connection.request(method, path, json.dumps(body) if body is not None else None,
                        {'Content-Type': 'application/json'})
    response = connection.getresponse()
    data = response.read()
    connection.close()
    return response.status, data


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.directory = Path(self.temp.name)
        (self.directory / 'index.html').write_text('<html><head><meta name="isonim-review-api" content="http://127.0.0.1:9999"></head><body>Editor</body></html>')
        self.children = []
        self.allow_end = threading.Event()
        self.stream_started = threading.Event()
        self.created_payload = None
        self.created = threading.Event()
        self.allow_create = threading.Event(); self.allow_create.set()
        self.stopped = threading.Event()
        self.stop_delay = 0
        self.stop_times = []
        self.created_ids = []
        self.stopped_ids = []
        self.peer_lock = threading.Lock()
        owner = self
        class Peer(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_POST(self):
                payload = json.loads(self.rfile.read(int(self.headers.get('Content-Length', 0))))
                if self.path == '/api/v1/sessions':
                    owner.created_payload = payload
                    with owner.peer_lock:
                        backend_id = 'backend-'+str(len(owner.created_ids)+1)
                        owner.created_ids.append(backend_id)
                    owner.created.set()
                    owner.allow_create.wait(28)
                    value = {'session_id': backend_id, 'status': 'queued'}
                elif self.path.endswith('/stop'):
                    with owner.peer_lock:
                        owner.stop_times.append(time.monotonic())
                    time.sleep(owner.stop_delay)
                    owner.allow_end.set()
                    value = {}
                else: value = {'accepted': True, 'sessionId': 'backend'}
                data = json.dumps(value).encode()
                self.send_response(200); self.send_header('Content-Length', str(len(data)))
                self.end_headers(); self.wfile.write(data); self.wfile.flush()
                if self.path.endswith("/stop"):
                    with owner.peer_lock:
                        owner.stopped_ids.append(self.path.split("/")[-2])
                    owner.stopped.set()
            def do_GET(self):
                if self.path == '/api/stream' or self.path.endswith('/events'):
                    self.send_response(200)
                    self.send_header('Content-Type', 'text/event-stream')
                    self.end_headers()
                    self.wfile.write(b'data: first\n\n' if self.path == '/api/stream' else b'id: 1\ndata: {"type":"log","message":"started"}\n\n')
                    self.wfile.flush()
                    owner.stream_started.set()
                    owner.allow_end.wait(5)
                    try:
                        self.wfile.write(b'data: second\n\n')
                    except (BrokenPipeError, ConnectionResetError): pass
                else:
                    self.send_response(409)
                    self.send_header('Content-Type', 'application/json')
                    self.send_header('Content-Length', '20')
                    self.end_headers()
                    self.wfile.write(b'{"error":"conflict"}')
        self.peer = ThreadingHTTPServer(('127.0.0.1', 0), Peer)
        self.peer.daemon_threads = True
        threading.Thread(target=self.peer.serve_forever, daemon=True).start()

    def tearDown(self):
        self.allow_create.set()
        self.allow_end.set()
        for child, output in reversed(self.children):
            if child.poll() is None:
                child.terminate()
                try: child.wait(10)
                except subprocess.TimeoutExpired:
                    child.kill(); child.wait()
            output.close()
        self.peer.shutdown()
        self.peer.server_close()
        self.temp.cleanup()

    def launch(self, extra=(), env=None):
        port = free_port()
        if '--daemon-url' in extra and 'ISONIM_REVIEW_TOKEN_FILE' not in (env or {}):
            # The stand-in daemon's launch token file, which the proxy reads.
            token_dir = Path(tempfile.mkdtemp(prefix='isonim-review-token-'))
            self.addCleanup(shutil.rmtree, token_dir, True)
            (token_dir / 'token').write_text(secrets.token_hex(32) + '\n')
            (token_dir / 'token').chmod(0o600)
            env = dict(env or {}, ISONIM_REVIEW_TOKEN_FILE=str(token_dir / 'token'))
        output = tempfile.TemporaryFile(mode='w+')
        child = subprocess.Popen([sys.executable, str(LAUNCHER),
            '--directory', str(self.directory), '--project-root', str(self.directory),
            '--port', str(port), *extra], stdout=output, stderr=output,
            env=dict(os.environ, **(env or {})))
        self.children.append((child, output))
        return child, port, output

    def wait_ready(self, child, port, output):
        deadline = time.monotonic() + READY_SECONDS
        last = 'no response'
        while time.monotonic() < deadline:
            if child.poll() is not None:
                output.seek(0)
                self.fail(output.read())
            try:
                status = request(port)[0]
                if status == 200: return
                last = f'HTTP {status}'
            except OSError as error:
                last = repr(error)
            time.sleep(.05)
        self.fail(f'editor launcher did not answer GET / with 200 on 127.0.0.1:{port} within '
                  f'{READY_SECONDS} s (ps preflight {READY_PREFLIGHT_SECONDS} s + startup margin '
                  f'{READY_STARTUP_MARGIN_SECONDS} s); last result: {last}')

    def external(self, extra=()):
        child, port, output = self.launch(('--daemon-url', f'http://127.0.0.1:{self.peer.server_port}', *extra))
        self.wait_ready(child, port, output)
        return child, port, output

    def test_same_origin_and_incremental_sse(self):
        child, port, output = self.external()
        status, html = request(port)
        self.assertEqual(status, 200)
        # The page names the proxy's own origin, never the daemon's.
        self.assertIn(f'<meta name="isonim-review-api" content="http://127.0.0.1:{port}">'.encode(), html)
        self.assertNotIn(str(self.peer.server_port).encode(), html)
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
        connection.request('GET', '/api/stream')
        response = connection.getresponse()
        self.assertEqual(response.status, 200)
        self.assertEqual(response.readline(), b'data: first\n')
        self.assertFalse(self.allow_end.is_set(), 'first event must arrive before upstream finishes')
        self.allow_end.set()
        self.assertIn(b'data: second', response.read())
        connection.close()
        self.assertEqual(request(port, '/api/failure'), (409, b'{"error":"conflict"}'))
        child.terminate(); self.assertEqual(child.wait(10), 143)
        # The explicitly external service remains usable.
        self.assertEqual(request(self.peer.server_port, '/api/failure')[0], 409)
        with self.assertRaises(OSError): request(port)

    def test_disconnected_stream_does_not_block_other_requests(self):
        _, port, _ = self.external()
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
        connection.request('GET', '/api/stream')
        response = connection.getresponse()
        self.assertEqual(response.readline(), b'data: first\n')
        response.close(); connection.close()
        self.assertEqual(request(port, '/api/failure')[0], 409)
        self.allow_end.set()

    def test_unreachable_upstream_is_502(self):
        child, port, output = self.launch(('--daemon-url', f'http://127.0.0.1:{free_port()}'))
        self.wait_ready(child, port, output)
        self.assertEqual(request(port, '/api/failure')[0], 502)

    def test_startup_and_bind_failures_are_errors(self):
        child, _, output = self.launch(('--daemon-binary', '/nonexistent/isonim-review'))
        self.assertEqual(child.wait(10), 1)
        output.seek(0); self.assertIn('No such file', output.read())
        with socket.socket() as occupied:
            occupied.bind(('127.0.0.1', 0)); occupied.listen()
            output2 = tempfile.TemporaryFile(mode='w+')
            bad = subprocess.Popen([sys.executable, str(LAUNCHER), '--directory', str(self.directory),
                '--project-root', str(self.directory), '--port', str(occupied.getsockname()[1]),
                '--daemon-url', f'http://127.0.0.1:{self.peer.server_port}'], stdout=output2, stderr=output2)
            self.children.append((bad, output2))
            self.assertEqual(bad.wait(10), 1)
            output2.seek(0); self.assertIn('Address already in use', output2.read())

    def test_command_descendants_are_owned_on_sigterm(self):
        other, other_port, _ = self.external()
        script = self.directory / 'child.py'
        pidfile = self.directory / 'pid'
        script.write_text('import subprocess,sys,time,signal\nfrom pathlib import Path\np=subprocess.Popen([sys.executable,"-c","import socket,time,os; os.setpgrp(); s=socket.socket(); s.bind((\\\"127.0.0.1\\\",0)); s.listen(); from pathlib import Path; Path(\\\"'+str(self.directory/'listener')+'\\\").write_text(str(s.getsockname()[1])); time.sleep(60)"])\nPath(sys.argv[1]).write_text(str(p.pid))\ndef stop(signum,frame):\n Path(sys.argv[1]+\".stopping\").write_text(\"yes\"); time.sleep(.3); raise SystemExit(0)\nsignal.signal(signal.SIGTERM,stop)\ntry: time.sleep(60)\nfinally: p.terminate(); p.wait()\n')
        child, _, _ = self.launch(('--daemon-url', f'http://127.0.0.1:{self.peer.server_port}',
            '--command', sys.executable, str(script), str(pidfile)))
        for _ in range(100):
            if pidfile.exists() and (self.directory/'listener').exists(): break
            time.sleep(.05)
        self.assertTrue(pidfile.exists())
        listener = int((self.directory/'listener').read_text())
        with socket.create_connection(('127.0.0.1', listener), timeout=1): pass
        child.terminate()
        for _ in range(100):
            if Path(str(pidfile)+'.stopping').exists(): break
            time.sleep(.005)
        self.assertTrue(Path(str(pidfile)+'.stopping').exists())
        child.send_signal(signal.SIGTERM)
        self.assertEqual(child.wait(10), 143)
        with self.assertRaises(OSError): socket.create_connection(('127.0.0.1', listener), timeout=1)
        self.assertIsNone(other.poll())
        self.assertEqual(request(other_port)[0], 200, 'another editor instance was stopped')

    def test_native_frontend_proxy_preserves_write_and_upgrade_routes(self):
        script = self.directory / 'frontend.py'
        script.write_text((
          'import http.server,json,os\n'
          'from pathlib import Path\n'
          'class Handler(http.server.BaseHTTPRequestHandler):\n'
          ' def do_GET(self):\n'
          "  if self.headers.get('Upgrade') == 'websocket':\n"
          "   self.send_response(101); self.send_header('Upgrade','websocket'); self.send_header('Connection','Upgrade'); self.end_headers()\n"
          '   self.wfile.write(self.rfile.read(4)); self.wfile.flush(); return\n'
          '  page=b\'<html><head><meta name="isonim-review-api" content="http://127.0.0.1:7777"></head><body>Native</body></html>\'\n'
          "  self.send_response(200); self.send_header('Content-Type','text/html'); self.send_header('Content-Length',str(len(page))); self.end_headers(); self.wfile.write(page)\n"
          ' def do_POST(self):\n'
          "  value=self.rfile.read(int(self.headers['Content-Length']))\n"
          "  Path('saved.json').write_bytes(value)\n"
          "  self.send_response(201); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(value))); self.end_headers(); self.wfile.write(value)\n"
          "server=http.server.ThreadingHTTPServer((os.environ['ISONIM_EDITOR_BIND'],int(os.environ['PORT'])),Handler)\n"
          "Path('frontend-port').write_text(str(server.server_port))\n"
          'server.serve_forever()\n'
        ))
        child, port, output = self.external(('--frontend-command', sys.executable, str(script)))
        status, html = request(port)
        self.assertEqual(status, 200)
        self.assertIn(b'Native', html)
        self.assertIn(f'<meta name="isonim-review-api" content="http://127.0.0.1:{port}">'.encode(), html)
        frontend_port = int((self.directory/'frontend-port').read_text())
        self.assertNotIn(f':{frontend_port}'.encode(), html)
        value = {'token': 'edited'}
        status, saved = request(port, '/__isonim_save', 'POST', value)
        self.assertEqual(status, 201)
        self.assertEqual(json.loads(saved), value)
        self.assertEqual(json.loads((self.directory/'saved.json').read_text()), value)
        self.assertEqual(request(port, '/api/failure')[0], 409)
        with socket.create_connection(('127.0.0.1', port), timeout=2) as connection:
            # The proxy forwards an upgrade only from its own page's origin.
            connection.sendall(f'GET /__isonim_reload HTTP/1.1\r\nHost: localhost:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
                               f'Origin: http://127.0.0.1:{port}\r\n\r\n'.encode())
            head = b''
            while b'\r\n\r\n' not in head: head += connection.recv(4096)
            self.assertIn(b'101 Switching Protocols', head)
            connection.sendall(b'ping')
            self.assertEqual(connection.recv(4), b'ping')
        child.terminate(); self.assertEqual(child.wait(10), 143)
        with self.assertRaises(OSError): request(frontend_port)
        with self.assertRaises(OSError): request(port)

    def test_consumer_bridges_keep_agent_streams_and_existing_routes(self):
        self.consumer_bridge_keeps_agent_streams_and_existing_routes(
            'isonim-examples', 'tools/editor-server.mjs')

    def metacraft_web_consumer_bridge_keeps_agent_streams_and_existing_routes(self):
        # The same contract against the private metacraft-web consumer. Not a
        # ``test_`` method, so the default run (``repro test``) does not
        # collect it: a public checkout has no ../metacraft-web. It runs only
        # through tests/test_editor_server_metacraft_web.py, the explicit
        # ``test-editor-server-metacraft-web`` acceptance edge, where an
        # absent sibling fails the run instead of being skipped.
        self.consumer_bridge_keeps_agent_streams_and_existing_routes(
            'metacraft-web', 'tools/serve_editor_dev_bridge.mjs')

    def consumer_bridge_keeps_agent_streams_and_existing_routes(self, consumer, script):
        node = shutil.which('node')
        self.assertIsNotNone(node, 'Node is required by the consumer bridge tests')
        extra = ['--command', node, str(ROOT.parent / consumer / script)]
        if consumer == 'metacraft-web': extra += [str(self.directory), '0']
        # The consumer bridge's CLI port must be the same public port.
        if consumer == 'metacraft-web':
            child, port, output = self.launch(('--daemon-url',
                f'http://127.0.0.1:{self.peer.server_port}', *extra))
            # Node bridge supports PORT when supervised; standalone CLI
            # remains available for its existing tests and users.
            self.wait_ready(child, port, output)
        else:
            child, port, output = self.external(extra)
        status, html = request(port)
        self.assertEqual(status, 200)
        self.assertNotIn(str(self.peer.server_port).encode(), html)
        self.assertIn(b'isonim-review-api', html)
        self.assertEqual(request(port, '/api/failure'), (409, b'{"error":"conflict"}'))
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=2)
        connection.request('GET', '/api/stream')
        response = connection.getresponse()
        self.assertEqual(response.readline(), b'data: first\n')
        self.assertFalse(self.allow_end.is_set())
        self.allow_end.set()
        self.assertIn(b'data: second', response.read())
        connection.close(); self.allow_end.clear()
        if consumer == 'metacraft-web':
            status, health = request(port, '/__isonim-dev-bridge/health')
            self.assertEqual(status, 200)
            self.assertTrue(json.loads(health)['ok'])
            status, state = request(port, '/__isonim-dev-bridge/status', 'POST', {})
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(state)['workspaceRoot'], str(self.directory))
        else:
            # Real upgrade byte forwarding to the established GPUI
            # route, using a controlled TCP peer only for the bridge.
            # The consumer's bridge table fixes 8103; it reads no
            # port override. SO_REUSEADDR: the GPUI upgrade test just
            # before this one leaves its 8103 connections in TIME_WAIT.
            with socket.socket() as listener:
                listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                try:
                    listener.bind(('127.0.0.1', 8103))
                except OSError as error:
                    self.fail(f'GPUI bridge port 8103 is held by another listener: {error}')
                listener.listen()
                captured = []
                def upgrade_peer():
                    stream, _ = listener.accept()
                    with stream:
                        captured.append(stream.recv(4096))
                        stream.sendall(b'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n')
                thread = threading.Thread(target=upgrade_peer, daemon=True); thread.start()
                with socket.create_connection(('127.0.0.1', port), timeout=2) as client:
                    client.sendall(f'GET /bridge/gpui HTTP/1.1\r\nHost: localhost:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
                                   f'Origin: http://127.0.0.1:{port}\r\n\r\n'.encode())
                    self.assertIn(b'101 Switching Protocols', client.recv(4096))
                thread.join(2)
                self.assertIn(b'GET / HTTP/1.1', captured[0])
        child.terminate(); self.assertEqual(child.wait(10), 143)
        with self.assertRaises(OSError): request(port)

    def test_bridge_gpui_upgrade_returns_101_and_pipes_frames(self):
        # The GPUI bridge route (BRIDGE_PORTS, the same port
        # bridgePortForBackend names). Without a frontend, the server answered
        # the upgrade with a static 404, so the streamed canvas never opened.
        # The controlled peer on 8103 stands in for the launcher, and only
        # for the launcher: it checks the rewritten upgrade request, answers
        # 101, sends one server frame and reads the browser's frame back.
        _, port, _ = self.external()
        with socket.socket() as listener:
            # SO_REUSEADDR: an earlier run's connections to 8103 may still sit in TIME_WAIT.
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(('127.0.0.1', 8103)); listener.listen(); listener.settimeout(10)
            seen = {}
            def launcher():
                stream, _ = listener.accept()
                with stream:
                    stream.settimeout(10)
                    head = b''
                    while b'\r\n\r\n' not in head:
                        head += stream.recv(4096)
                    seen['head'] = head
                    stream.sendall(b'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n')
                    stream.sendall(b'\x82\x04gpui')  # one unmasked binary frame carrying "gpui"
                    received = b''
                    while len(received) < 4:
                        received += stream.recv(4 - len(received))
                    seen['frame'] = received
            thread = threading.Thread(target=launcher, daemon=True); thread.start()
            with socket.create_connection(('127.0.0.1', port), timeout=10) as client:
                client.sendall(f'GET /bridge/gpui HTTP/1.1\r\nHost: localhost:{port}\r\nUpgrade: websocket\r\n'
                               'Connection: Upgrade\r\nSec-WebSocket-Version: 13\r\n'
                               'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
                               f'Origin: http://127.0.0.1:{port}\r\n\r\n'.encode())
                reply = b''
                while b'\r\n\r\n' not in reply:
                    reply += client.recv(4096)
                status_line, _, rest = reply.partition(b'\r\n\r\n')
                self.assertTrue(status_line.startswith(b'HTTP/1.1 101 '), reply)
                frame = rest
                while len(frame) < 6:
                    frame += client.recv(6 - len(frame))
                self.assertEqual(frame, b'\x82\x04gpui')
                client.sendall(b'ping')
            thread.join(10)
        self.assertTrue(seen['head'].startswith(b'GET / HTTP/1.1\r\n'), seen['head'])
        self.assertIn(b'Host: 127.0.0.1:8103\r\n', seen['head'])
        self.assertIn(b'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n', seen['head'])
        self.assertEqual(seen['frame'], b'ping')
        # A backend the table does not name is not bridged.
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
        connection.request('GET', '/bridge/nosuchbackend', headers={'Upgrade': 'websocket', 'Connection': 'Upgrade',
                                                                     'Origin': f'http://127.0.0.1:{port}'})
        self.assertEqual(connection.getresponse().status, 404)
        connection.close()

    def test_real_daemon_uses_project_and_preserves_explicit_config(self):
        # External Harbor mode creates a local draft before contacting the peer.
        # Invalid sibling proves explicit backend config wins in the real daemon.
        config = self.directory / '.isonim' / 'config.toml'
        config.parent.mkdir()
        promptfile = self.directory / 'instructions.md'
        promptfile.write_text('Explicit authoring instructions')
        config.write_text('[agent]\nbackend="harbor"\nharbor_url="http://127.0.0.1:'+str(self.peer.server_port)+'"\nprimer_enabled=false\nassistant_prompt_path="'+str(promptfile)+'"\n')
        child, port, output = self.launch(('--daemon-binary', str(ROOT/'build/bin/isonim-review')) ,
            {'ISONIM_AGENT_HARBOR_SIBLING': '/nonexistent/harbor', 'HOME': str(self.directory)})
        self.wait_ready(child, port, output)
        status, body = request(port, '/api/agent/sessions', 'POST', {})
        self.assertEqual(status, 200, body)
        session = json.loads(body)
        self.assertTrue(session['sessionId'].startswith('draft-'))
        output.seek(0)
        lines = output.read()
        self.assertNotIn('building workspace Agent Harbor', lines)
        self.assertIn('assistantPromptPath='+str(promptfile), lines)
        # Deliver the first prompt through the real daemon and common library;
        # inspect the actual wire workspace, rather than a launcher argument.
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
        connection.request('POST', '/api/agent/prompts', json.dumps({'sessionId': session['sessionId'],
            'messages': [{'role': 'user', 'content': [{'type': 'text', 'text': 'hello'}]}]}))
        response = connection.getresponse()
        self.assertEqual(response.status, 200)
        arrived = self.stream_started.wait(5)
        output.seek(0)
        self.assertTrue(arrived, output.read())
        self.assertEqual(self.created_payload['workspace_path'], str(self.directory))
        ready = next(line for line in lines.splitlines() if line.startswith('READY '))
        daemon_port = int(ready.split()[1])
        # The daemon is alive behind the proxy (`/health` needs no launch token;
        # without Postgres it answers 503).
        self.assertIn(request(daemon_port, '/health')[0], (200, 503))
        child.terminate(); self.assertEqual(child.wait(10), 143)
        self.assertTrue(self.stopped.wait(2), 'active provider was not closed on launcher shutdown')
        response.close(); connection.close()
        with self.assertRaises(OSError): request(daemon_port)
    def test_shutdown_during_backend_creation_closes_late_session(self):
        config = self.directory / 'config.toml'
        config.write_text('[agent]\nbackend="harbor"\nharbor_url="http://127.0.0.1:'+str(self.peer.server_port)+'"\nprimer_enabled=false\n')
        child, port, output = self.launch(('--daemon-binary', str(ROOT/'build/bin/isonim-review'), '--config', str(config)))
        self.wait_ready(child, port, output)
        status, body = request(port, '/api/agent/sessions', 'POST', {})
        session = json.loads(body)['sessionId']
        self.allow_create.clear()
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
        connection.request('POST', '/api/agent/prompts', json.dumps({'sessionId':session, 'text':'hello'}))
        response = connection.getresponse()
        self.assertTrue(self.created.wait(5))
        self.stop_delay = 8
        child.terminate()
        # Hold first-session creation beyond daemon shutdown admission so a
        # removed draft cannot publish a provider after its owner exits.
        time.sleep(24)
        self.assertIsNone(child.poll(), 'owner exited before late backend could be closed')
        child.send_signal(signal.SIGTERM)
        self.allow_create.set()
        self.assertEqual(child.wait(10), 143)
        self.assertTrue(self.stopped.wait(2), 'late created provider was leaked')
        self.assertEqual(self.stopped_ids, self.created_ids)
        response.close(); connection.close()

    def test_shutdown_closes_multiple_slow_sessions_concurrently(self):
        # Two real REST stops each take 16s: serial shutdown would exceed the
        # old supervisor's 30s deadline. Both requests must arrive together.
        config = self.directory / 'parallel.toml'
        config.write_text('[agent]\nbackend="harbor"\nharbor_url="http://127.0.0.1:'+str(self.peer.server_port)+'"\nprimer_enabled=false\n')
        child, port, output = self.launch(('--daemon-binary', str(ROOT/'build/bin/isonim-review'), '--config', str(config)))
        self.wait_ready(child, port, output)
        connections = []
        try:
            for index in range(2):
                self.created.clear()
                self.stream_started.clear()
                status, body = request(port, '/api/agent/sessions', 'POST', {})
                self.assertEqual(status, 200)
                connection = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
                connection.request('POST', '/api/agent/prompts', json.dumps({'sessionId':json.loads(body)['sessionId'], 'text':'hello'}))
                response = connection.getresponse()
                connections.append((connection,response))
                self.assertTrue(self.created.wait(5))
                self.assertTrue(self.stream_started.wait(5))
            self.stop_delay = 16
            child.terminate()
            self.assertEqual(child.wait(25), 143)
            self.assertEqual(len(self.created_ids), 2)
            self.assertEqual(len(set(self.created_ids)), 2)
            self.assertCountEqual(self.stopped_ids, self.created_ids)
            self.assertEqual(len(self.stop_times), 2)
            self.assertLess(max(self.stop_times)-min(self.stop_times), 2,
                            'independent provider stops were serialized')
            self.assertTrue(self.stopped.is_set())
        finally:
            for connection,response in connections:
                response.close(); connection.close()

    def test_cleanup_freezes_ps_and_signals_on_enumeration_failure(self):
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        original = os.environ['PATH']
        ps = shutil.which('ps')
        python = sys.executable
        try:
            # PATH disappearance after a real child starts cannot alter the
            # executable used by cleanup. No mocked process API is involved.
            with launcher.owned_process([python, '-c', 'import time;time.sleep(60)']) as child:
                os.environ['PATH'] = str(self.directory)
            self.assertIsNotNone(child.poll())
            os.environ['PATH'] = original
            # A real executable that breaks after successful preflight must
            # diagnose enumeration failure and still terminate the known owner.
            controlled_ps = self.directory / 'ps'
            os.environ['PATH'] = str(self.directory)
            for failure in ('missing', 'nonzero', 'hung'):
                shutil.copyfile(ps, controlled_ps); controlled_ps.chmod(0o755)
                diagnostics = io.StringIO()
                with contextlib.redirect_stderr(diagnostics):
                    with launcher.owned_process([python, '-c', 'import time;time.sleep(60)']) as child:
                        controlled_ps.unlink()
                        if failure != 'missing':
                            controlled_ps.write_text('#!'+python+'\n'+
                                ('import sys;sys.exit(19)\n' if failure == 'nonzero' else 'import time;time.sleep(60)\n'))
                            controlled_ps.chmod(0o755)
                self.assertIsNotNone(child.poll())
                self.assertIn('enumeration failed', diagnostics.getvalue())
                self.assertIn('signalling known groups', diagnostics.getvalue())
                marker = self.directory / 'must-not-launch'
                with self.assertRaisesRegex(RuntimeError, 'ps'):
                    with launcher.owned_process([python, '-c',
                            'from pathlib import Path;Path('+repr(str(marker))+').touch()']):
                        self.fail('broken ps preflight launched a child')
                self.assertFalse(marker.exists())
                controlled_ps.unlink(missing_ok=True)
            with self.assertRaisesRegex(RuntimeError, 'require.*ps'):
                with launcher.owned_process([python, '-c', 'raise Exception("must not launch")']):
                    self.fail('missing dependency launched a child')
        finally:
            os.environ['PATH'] = original

    def _slow_ps(self, delay):
        real_ps = shutil.which('ps')
        bin_dir = self.directory / 'slow-bin'; bin_dir.mkdir(exist_ok=True)
        wrapper = bin_dir / 'ps'
        wrapper.write_text('#!'+sys.executable+'\nimport os,sys,time\ntime.sleep('+repr(delay)+')\n'
                           'os.execv('+repr(real_ps)+',['+repr(real_ps)+']+sys.argv[1:])\n')
        wrapper.chmod(0o755)
        return bin_dir

    def test_slow_ps_on_a_loaded_host_still_launches(self):
        # `ps` slower than the shutdown enumeration limit is how a loaded host
        # looks to the launcher. The preflight must still start the child, and
        # cleanup must still reap it through its degraded known-group path.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        delay = launcher.SHUTDOWN_POLICY['enumeration_seconds'] + 1
        self.assertLess(delay, launcher.PS_PREFLIGHT_SECONDS)
        bin_dir = self._slow_ps(delay)
        original = os.environ['PATH']
        marker = self.directory / 'launched'
        os.environ['PATH'] = str(bin_dir) + os.pathsep + original
        try:
            started = time.monotonic()
            try:
                with contextlib.redirect_stderr(io.StringIO()):
                    with launcher.owned_process([sys.executable, '-c',
                            'from pathlib import Path;import time;Path('+repr(str(marker))+').touch();time.sleep(60)']) as child:
                        self.assertGreaterEqual(time.monotonic() - started, delay, 'slow ps wrapper was not used')
                        deadline = time.monotonic() + 10
                        while not marker.exists() and time.monotonic() < deadline:
                            time.sleep(0.05)
                        self.assertTrue(marker.exists(), 'launched child did not run')
            except RuntimeError as error:
                self.fail(f'slow but working ps refused the launch: {error}')
            self.assertIsNotNone(child.poll(), 'owned child survived cleanup')
        finally:
            os.environ['PATH'] = original

    def test_preflight_ps_slower_than_the_supervisor_margin_still_launches(self):
        # At load about 185 a preflight `ps` took 5.29 s, past the 5 s
        # supervisor margin. Only the first call is slow here, so the
        # shutdown that follows runs at normal speed.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        delay = launcher.SHUTDOWN_POLICY['supervisor_margin_seconds'] + 1.5
        self.assertLess(delay, launcher.PS_PREFLIGHT_SECONDS)
        real_ps = shutil.which('ps')
        counter = self.directory / 'preflight-calls'; counter.write_text('0')
        bin_dir = self.directory / 'first-slow-bin'; bin_dir.mkdir()
        (bin_dir / 'ps').write_text('#!'+sys.executable+'\nimport os,sys,time,pathlib\n'
            'c=pathlib.Path('+repr(str(counter))+'); n=int(c.read_text())+1; c.write_text(str(n))\n'
            'if n==1: time.sleep('+repr(delay)+')\n'
            'os.execv('+repr(real_ps)+',['+repr(real_ps)+']+sys.argv[1:])\n')
        (bin_dir / 'ps').chmod(0o755)
        marker = self.directory / 'launched'
        original = os.environ['PATH']
        os.environ['PATH'] = str(bin_dir) + os.pathsep + original
        try:
            started = time.monotonic()
            try:
                with contextlib.redirect_stderr(io.StringIO()):
                    with launcher.owned_process([sys.executable, '-c',
                            'from pathlib import Path;import time;Path('+repr(str(marker))+').touch();time.sleep(60)']) as child:
                        self.assertGreaterEqual(time.monotonic() - started, delay, 'slow preflight ps was not used')
                        deadline = time.monotonic() + 10
                        while not marker.exists() and time.monotonic() < deadline:
                            time.sleep(0.05)
                        self.assertTrue(marker.exists(), 'launched child did not run')
            except RuntimeError as error:
                self.fail(f'preflight ps slower than the supervisor margin refused the launch: {error}')
            self.assertIsNotNone(child.poll(), 'owned child survived cleanup')
        finally:
            os.environ['PATH'] = original

    def test_hung_preflight_ps_is_refused_in_bounded_time(self):
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        hung = self.directory / 'hung-preflight'; hung.mkdir()
        (hung / 'ps').write_text('#!'+sys.executable+'\nimport time;time.sleep(300)\n')
        (hung / 'ps').chmod(0o755)
        marker = self.directory / 'must-not-launch'
        original = os.environ['PATH']
        os.environ['PATH'] = str(hung)
        try:
            started = time.monotonic()
            with self.assertRaisesRegex(RuntimeError, 'POSIX ps preflight failed: .*timed out'):
                with launcher.owned_process([sys.executable, '-c',
                        'from pathlib import Path;Path('+repr(str(marker))+').touch()']):
                    self.fail('hung ps preflight launched a child')
            elapsed = time.monotonic() - started
        finally:
            os.environ['PATH'] = original
        self.assertFalse(marker.exists())
        self.assertLess(elapsed, launcher.PS_PREFLIGHT_SECONDS + 2, f'refusal took {elapsed:.1f} s')

    def _group_descendant(self, name):
        # A descendant that moves to its own process group of the session,
        # records its PID, and records SIGTERM before exiting on it.
        record = self.directory / name
        terminated = self.directory / (name + '-term')
        script = self.directory / (name + '.py')
        script.write_text('import os,signal,sys,time\n'
            'os.setpgid(0,0)\n'
            'def term(*_):\n'
            ' open(%r,"w").close(); sys.exit(0)\n'
            'signal.signal(signal.SIGTERM,term)\n'
            'open(%r,"w").write(str(os.getpid())); os.rename(%r,%r)\n'
            'time.sleep(120)\n' % (str(terminated), str(record)+'.tmp', str(record)+'.tmp', str(record)))
        return record, terminated, script

    def _wait_gone(self, pid, seconds=5):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                os.kill(pid, 0)
                with open(f'/proc/{pid}/stat') as stat:
                    if stat.read().split()[2] == 'Z': return True
            except (ProcessLookupError, FileNotFoundError):
                return True
            time.sleep(0.05)
        return False

    def test_slow_ps_at_shutdown_still_reaps_a_descendant_in_another_group(self):
        # A descendant that moved to its own process group (as Repro action
        # workers do) is reachable only through enumeration: it is not in the
        # leader's group and nothing cached it. With `ps` slower than the
        # 1 s enumeration limit, shutdown must still find and signal it.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        delay = launcher.SHUTDOWN_POLICY['enumeration_seconds'] + 1
        self.assertLess(delay, launcher.SHUTDOWN_POLICY['supervisor_margin_seconds'])
        bin_dir = self._slow_ps(delay)
        original = os.environ['PATH']
        record, terminated, script = self._group_descendant('descendant')
        child_code = ('import subprocess,sys,time\n'
            'subprocess.Popen([sys.executable,'+repr(str(script))+'])\n'
            'time.sleep(120)\n')
        descendant = None
        os.environ['PATH'] = str(bin_dir) + os.pathsep + original
        try:
            diagnostics = io.StringIO()
            with contextlib.redirect_stderr(diagnostics):
                with launcher.owned_process([sys.executable, '-c', child_code]) as child:
                    deadline = time.monotonic() + 20
                    while not record.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(record.exists(), 'descendant did not start')
                    descendant = int(record.read_text())
                    self.assertEqual(os.getsid(descendant), child.pid)
                    self.assertNotEqual(os.getpgid(descendant), child.pid)
            self.assertIsNotNone(child.poll())
            if not self._wait_gone(descendant):
                self.fail('descendant in another process group survived shutdown: ' + diagnostics.getvalue())
            # Found by enumeration in the SIGTERM round, not only killed later.
            self.assertTrue(terminated.exists(), 'descendant was never sent SIGTERM: ' + diagnostics.getvalue())
        finally:
            os.environ['PATH'] = original
            if descendant is not None:
                with contextlib.suppress(ProcessLookupError): os.kill(descendant, signal.SIGKILL)

    def test_graceful_exit_with_a_slow_final_ps_stays_within_one_enumeration_limit(self):
        # A daemon exits cleanly just inside its graceful window and `ps`
        # turns slow only after the SIGTERM round (load rising during
        # shutdown). The final reclaim `ps` may use the rest of the window or
        # enumeration_seconds, whichever is larger, not the whole allowance.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        margin = launcher.SHUTDOWN_POLICY['supervisor_margin_seconds']
        limit = launcher.SHUTDOWN_POLICY['enumeration_seconds']
        launcher.DAEMON_SHUTDOWN_SECONDS = 1 + margin
        exit_after, slow = launcher.DAEMON_SHUTDOWN_SECONDS - 0.5, margin - 1
        real_ps = shutil.which('ps')
        counter = self.directory / 'ps-calls'; counter.write_text('0')
        bin_dir = self.directory / 'rising-bin'; bin_dir.mkdir()
        (bin_dir / 'ps').write_text('#!'+sys.executable+'\nimport os,sys,time,pathlib\n'
            'c=pathlib.Path('+repr(str(counter))+'); n=int(c.read_text())+1; c.write_text(str(n))\n'
            'if n>2: time.sleep('+repr(slow)+')\n'
            'os.execv('+repr(real_ps)+',['+repr(real_ps)+']+sys.argv[1:])\n')
        (bin_dir / 'ps').chmod(0o755)
        ready = self.directory / 'daemon-ready'
        daemon = ('import signal,sys,time\n'
            'got=[]\n'
            'signal.signal(signal.SIGTERM,lambda *_: got.append(time.monotonic()))\n'
            'open('+repr(str(ready))+',"w").close()\n'
            'while not got: time.sleep(0.01)\n'
            'while time.monotonic() < got[0] + '+repr(exit_after)+': time.sleep(0.01)\n'
            'sys.exit(0)\n')
        original = os.environ['PATH']
        os.environ['PATH'] = str(bin_dir) + os.pathsep + original
        try:
            diagnostics = io.StringIO()
            with contextlib.redirect_stderr(diagnostics):
                with launcher.owned_process([sys.executable, '-c', daemon], require_clean_exit=True) as child:
                    deadline = time.monotonic() + 20
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(ready.exists(), 'daemon did not start')
                    started = time.monotonic()
            elapsed = time.monotonic() - started
        finally:
            os.environ['PATH'] = original
        self.assertEqual(child.returncode, 0)
        self.assertGreaterEqual(int(counter.read_text()), 3, 'final reclaim ps did not run')
        self.assertLess(elapsed, launcher.DAEMON_SHUTDOWN_SECONDS + limit + 0.75,
                        f'graceful shutdown took {elapsed:.2f} s: ' + diagnostics.getvalue())

    def test_group_created_after_sigterm_is_reaped_by_the_kill_round(self):
        # A leader that ignores SIGTERM and, on it, starts a descendant in its
        # own process group (a provider spawned during shutdown). Only a `ps`
        # in the SIGKILL rounds can find that group, so the graceful wait must
        # leave the unspent enumeration allowance before the deadline.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        launcher.DAEMON_SHUTDOWN_SECONDS = 8
        record, _, script = self._group_descendant('late')
        ready = self.directory / 'late-ready'
        leader = ('import signal,subprocess,sys,time\n'
            'got=[]\n'
            'signal.signal(signal.SIGTERM,lambda *_: got.append(1))\n'
            'open('+repr(str(ready))+',"w").close()\n'
            'while not got: time.sleep(0.05)\n'
            'time.sleep(1.5)\n'
            'subprocess.Popen([sys.executable,'+repr(str(script))+'])\n'
            'while True: time.sleep(1)\n')
        descendant = None
        try:
            diagnostics = io.StringIO()
            with contextlib.redirect_stderr(diagnostics):
                with launcher.owned_process([sys.executable, '-c', leader]) as child:
                    deadline = time.monotonic() + 20
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(ready.exists(), 'leader did not start')
                    started = time.monotonic()
            elapsed = time.monotonic() - started
            self.assertIsNotNone(child.poll())
            self.assertTrue(record.exists(), 'leader did not start its late descendant before the kill round')
            descendant = int(record.read_text())
            if not self._wait_gone(descendant, 2):
                self.fail('process group created after SIGTERM survived shutdown: ' + diagnostics.getvalue())
            self.assertLess(elapsed, launcher.DAEMON_SHUTDOWN_SECONDS + 1, f'scope took {elapsed:.1f} s')
        finally:
            if descendant is not None:
                with contextlib.suppress(ProcessLookupError): os.kill(descendant, signal.SIGKILL)

    def test_exhausted_enumeration_names_the_limit_it_hit(self):
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        with launcher.owned_process([sys.executable, '-c', 'import time;time.sleep(60)']) as child:
            budget = launcher.ShutdownBudget()
            budget.enumeration_remaining = 0
            spent = io.StringIO()
            with contextlib.redirect_stderr(spent):
                groups = launcher.owned_session_groups(child.pid, budget=budget)
        self.assertEqual(groups, {child.pid})
        margin = launcher.SHUTDOWN_POLICY['supervisor_margin_seconds']
        self.assertIn(f'enumeration allowance of {margin} s spent', spent.getvalue())

    def test_hung_ps_at_shutdown_stays_within_the_supervisor_margin(self):
        # All enumerations of one shutdown share the supervisor margin, so a
        # `ps` that hangs after a good preflight cannot stretch the shutdown
        # by one full limit per signal round.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        margin = launcher.SHUTDOWN_POLICY['supervisor_margin_seconds']
        controlled = self.directory / 'hung-bin'; controlled.mkdir()
        ps = controlled / 'ps'
        shutil.copyfile(shutil.which('ps'), ps); ps.chmod(0o755)
        original = os.environ['PATH']
        os.environ['PATH'] = str(controlled)
        try:
            diagnostics = io.StringIO()
            with contextlib.redirect_stderr(diagnostics):
                with launcher.owned_process([sys.executable, '-c', 'import time;time.sleep(60)']) as child:
                    ps.unlink()
                    ps.write_text('#!'+sys.executable+'\nimport time;time.sleep(60)\n'); ps.chmod(0o755)
                    started = time.monotonic()
            elapsed = time.monotonic() - started
            self.assertIsNotNone(child.poll())
            self.assertIn('signalling known groups', diagnostics.getvalue())
            self.assertLess(elapsed, margin + 2, f'shutdown spent {elapsed:.1f} s enumerating')
        finally:
            os.environ['PATH'] = original

    def test_hung_ps_and_slow_daemon_stay_within_one_scope_budget(self):
        # A daemon that outlives its budget and a `ps` that hangs after a good
        # preflight. The known groups must get SIGTERM before `ps` runs, and
        # the SIGTERM round's `ps` must run inside the graceful window, so the
        # allowance it spends is not added on top of the wait.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        launcher.DAEMON_SHUTDOWN_SECONDS = 6
        margin = launcher.SHUTDOWN_POLICY['supervisor_margin_seconds']
        self.assertLess(margin, launcher.DAEMON_SHUTDOWN_SECONDS)
        controlled = self.directory / 'hung-bin'; controlled.mkdir()
        ps = controlled / 'ps'
        shutil.copyfile(shutil.which('ps'), ps); ps.chmod(0o755)
        original = os.environ['PATH']
        record = self.directory / 'term-received'
        ready = self.directory / 'daemon-ready'
        daemon = ('import signal,time\n'
            'def term(*_):\n'
            ' open('+repr(str(record))+',"w").write(repr(time.monotonic()))\n'
            'signal.signal(signal.SIGTERM,term)\n'
            'open('+repr(str(ready))+',"w").close()\n'
            'while True: time.sleep(1)\n')
        os.environ['PATH'] = str(controlled)
        try:
            diagnostics = io.StringIO()
            with contextlib.redirect_stderr(diagnostics):
                with launcher.owned_process([sys.executable, '-c', daemon]) as child:
                    deadline = time.monotonic() + 20
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(ready.exists(), 'daemon did not start')
                    ps.unlink()
                    ps.write_text('#!'+sys.executable+'\nimport time;time.sleep(60)\n'); ps.chmod(0o755)
                    started = time.monotonic()
            elapsed = time.monotonic() - started
            self.assertIsNotNone(child.poll())
            self.assertIn('exceeded shutdown budget', diagnostics.getvalue())
            self.assertTrue(record.exists(), 'daemon never received SIGTERM')
            term_delay = float(record.read_text()) - started
            self.assertLess(term_delay, 1, f'SIGTERM waited {term_delay:.1f} s for ps')
            # The hung `ps` spends the whole allowance inside the graceful
            # window; the SIGKILL rounds then skip enumeration.
            self.assertLess(elapsed, launcher.DAEMON_SHUTDOWN_SECONDS + 1,
                            f'one scope took {elapsed:.1f} s to shut down')
        finally:
            os.environ['PATH'] = original

    def test_daemon_finishing_inside_the_supervisor_margin_exits_cleanly(self):
        # The daemon's own worst case is 2 * http_request_seconds +
        # harbor_teardown_seconds; the supervisor margin on top of it is the
        # daemon's slack too. A daemon that finishes 2 s past its nominal
        # budget, inside the margin, must not be killed.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        margin = launcher.SHUTDOWN_POLICY['supervisor_margin_seconds']
        nominal, overshoot = 3, 2
        self.assertLess(overshoot, margin)
        launcher.DAEMON_SHUTDOWN_SECONDS = nominal + margin
        ready = self.directory / 'daemon-ready'
        daemon = ('import signal,sys,time\n'
            'got=[]\n'
            'signal.signal(signal.SIGTERM,lambda *_: got.append(time.monotonic()))\n'
            'open('+repr(str(ready))+',"w").close()\n'
            'while not got: time.sleep(0.01)\n'
            'while time.monotonic() < got[0] + '+repr(nominal + overshoot)+': time.sleep(0.01)\n'
            'sys.exit(0)\n')
        diagnostics = io.StringIO()
        try:
            with contextlib.redirect_stderr(diagnostics):
                with launcher.owned_process([sys.executable, '-c', daemon], require_clean_exit=True) as child:
                    deadline = time.monotonic() + 20
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                    self.assertTrue(ready.exists(), 'daemon did not start')
        except RuntimeError as error:
            self.fail(f'daemon inside the supervisor margin was killed: {error} | {diagnostics.getvalue()}')
        self.assertEqual(child.returncode, 0)

    def test_missing_or_failing_ps_is_refused_with_a_clear_error(self):
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        original = os.environ['PATH']
        marker = self.directory / 'must-not-launch'
        command = [sys.executable, '-c', 'from pathlib import Path;Path('+repr(str(marker))+').touch()']
        empty = self.directory / 'no-ps'; empty.mkdir()
        failing = self.directory / 'failing-ps'; failing.mkdir()
        (failing / 'ps').write_text('#!'+sys.executable+'\nimport sys;sys.exit(19)\n')
        (failing / 'ps').chmod(0o755)
        cases = ((empty, 'Owned editor processes require the POSIX ps executable'),
                 (failing, r'POSIX ps preflight failed: .*exit status 19'))
        try:
            for directory, message in cases:
                os.environ['PATH'] = str(directory)
                with self.assertRaisesRegex(RuntimeError, message):
                    with launcher.owned_process(command):
                        self.fail('broken ps preflight launched a child')
                self.assertFalse(marker.exists())
        finally:
            os.environ['PATH'] = original

    def test_cached_groups_revalidate_real_member_session_before_signalling(self):
        # Adversarial cached identity state represents a recycled group ID.
        # Both processes and all kernel identity calls are real; no PID reuse
        # or process API is mocked. The foreign session must remain running.
        spec = importlib.util.spec_from_file_location('editor_launcher', LAUNCHER)
        launcher = importlib.util.module_from_spec(spec); spec.loader.exec_module(launcher)
        bad_ps = self.directory / 'broken-ps'
        bad_ps.write_text('#!'+sys.executable+'\nimport sys;sys.exit(19)\n')
        bad_ps.chmod(0o755)
        with launcher.owned_process([sys.executable, '-c', 'import time;time.sleep(60)']) as owner:
            with launcher.owned_process([sys.executable, '-c', 'import time;time.sleep(60)']) as foreign:
                cache = {owner.pid: {owner.pid}, foreign.pid: {foreign.pid}}
                self.assertEqual(launcher.owned_session_groups(owner.pid, str(bad_ps), cache), {owner.pid})
                launcher.signal_owned_session(owner.pid, signal.SIGTERM, str(bad_ps), cache)
                owner.wait(2)
                self.assertIsNone(foreign.poll(), 'stale cached group killed another session')

    def test_daemon_cli_rejects_invalid_ports(self):
        for port in ('-1', '65536', 'abc'):
            result = subprocess.run([str(ROOT/'build/bin/isonim-review'), 'serve', '--port', port],
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn('--port', result.stderr)



class SourceCatalogReadTests(unittest.TestCase):
    """Editor spec "Native project source capabilities": reads "wait for the
    editor's active transaction or report that the project is busy". A busy
    project and a read that outlived its limit are transient, with their own
    codes; neither is reported as an invalid source contract."""

    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        base = Path(cls.temp.name)
        cls.project = base / 'project'
        shutil.copytree(ROOT / 'examples/source_project', cls.project,
                        ignore=shutil.ignore_patterns('catalog-producer', 'catalog.json'))
        build = subprocess.run([sys.executable, str(ROOT / 'tools/build_source_catalog.py'), str(cls.project)],
                               env=dict(os.environ, ISONIM_SOURCE_FRAMEWORK=str(ROOT)),
                               capture_output=True, text=True, timeout=180)
        assert build.returncode == 0, build.stdout + build.stderr
        cls.static = base / 'static'
        cls.static.mkdir()
        (cls.static / 'index.html').write_text('<html><head></head><body>Editor</body></html>')
        cls.config = base / 'agent.toml'
        cls.config.write_text('[agent]\nbackend="custom"\ncommand="python3"\nargs=' +
                              json.dumps([str(ROOT / 'tests/helpers/editor_control_peer.py')]) +
                              '\nprimer_enabled=false\n')
        # Changes timing only: sleeps, then runs the real binary with the same arguments.
        cls.slow = base / 'slow-isonim-review'
        cls.slow.write_text('#!/bin/sh\ncase "$*" in *source-project*--snapshot*) sleep 4;; esac\n'
                            'exec ' + str(ROOT / 'build/bin/isonim-review') + ' "$@"\n')
        cls.slow.chmod(0o755)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def setUp(self):
        self.children = []

    def tearDown(self):
        for child, output in reversed(self.children):
            if child.poll() is None:
                child.terminate()
                try: child.wait(10)
                except subprocess.TimeoutExpired:
                    child.kill(); child.wait()
            output.close()

    def serve(self, binary, env=None):
        port = free_port()
        output = tempfile.TemporaryFile(mode='w+')
        child = subprocess.Popen([sys.executable, str(LAUNCHER), '--directory', str(self.static),
            '--project-root', str(self.project), '--port', str(port), '--bind', '127.0.0.1',
            '--config', str(self.config), '--daemon-binary', str(binary)],
            stdout=output, stderr=output, env=dict(os.environ, ISONIM_SOURCE_FRAMEWORK=str(ROOT), **(env or {})))
        self.children.append((child, output))
        for _ in range(600):
            if child.poll() is not None:
                output.seek(0); self.fail(output.read())
            try:
                if request(port)[0] == 200: return port
            except OSError: pass
            time.sleep(.05)
        output.seek(0); self.fail('editor did not become ready: ' + output.read())

    def catalog(self, port):
        connection = http.client.HTTPConnection('127.0.0.1', port, timeout=120)
        connection.request('GET', '/api/editor/source/catalog')
        response = connection.getresponse()
        body = json.loads(response.read())
        retry_after = response.getheader('Retry-After')
        connection.close()
        return response.status, body, retry_after

    def test_read_on_a_busy_project_reports_busy_then_serves_the_catalog(self):
        port = self.serve(ROOT / 'build/bin/isonim-review')
        holder = os.open(self.project, os.O_RDONLY)
        try:
            import fcntl
            fcntl.flock(holder, fcntl.LOCK_EX)
            status, body, retry_after = self.catalog(port)
        finally:
            os.close(holder)
        self.assertEqual(status, 503, body)
        self.assertEqual(body.get('code'), 'source-project-busy', body)
        self.assertEqual(retry_after, '1')
        self.assertNotIn('contract is invalid', body.get('diagnostic', ''))
        # Transient: once the other owner is gone the same read succeeds.
        status, body, _ = self.catalog(port)
        self.assertEqual(status, 200, body)
        self.assertIn('catalog', body)

    def test_read_that_outlives_the_limit_reports_a_timeout_not_an_invalid_contract(self):
        port = self.serve(self.slow, {'ISONIM_SOURCE_READ_TIMEOUT_SECONDS': '1'})
        status, body, retry_after = self.catalog(port)
        self.assertEqual(status, 503, body)
        self.assertEqual(body.get('code'), 'source-read-timeout', body)
        self.assertEqual(retry_after, '1')
        self.assertNotIn('contract is invalid', body.get('diagnostic', ''))

    def test_read_within_the_limit_serves_the_catalog(self):
        port = self.serve(self.slow, {'ISONIM_SOURCE_READ_TIMEOUT_SECONDS': '30'})
        status, body, _ = self.catalog(port)
        self.assertEqual(status, 200, body)
        self.assertIn('catalog', body)


if __name__ == '__main__': unittest.main()
