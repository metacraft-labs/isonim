"""Real CLI/socket/Repro producer tests for optional runtime preparation.

No process, filesystem, HTTP client or Repro calls are mocked. A temporary public
producer builds a deliberately limited HTTP health peer, rather than modifying
private Harbor sources or invoking a model. Its filesystem barrier holds the
actual producer action at a known cold boundary; it is latency injection, not a
replacement for preparation, ownership or admission. Real Harbor REST/provider
behavior remains covered by the official scenario native and full GUI suites.
Producer interfaces are first materialized through the actual CLI; their output
executable is then removed and the action barrier reset. Thus compiler/tool
prerequisites are separate from the bounded held-action assertions. Cold HTTP
readiness and responsiveness are also checked during that real materialization.
The handoff control pauses only its owned daemon with SIGSTOP and modifies the
actual private result file before admission; no metadata/process API is replaced.
Control snapshots here are explicit protocol fixtures for authority/registry
continuity; mounted editor catalog behavior is covered in the GUI suite.

The fixture producer is this suite's own Harbor, so the suite declares it: a
disposable Repro workspace declares the producer as its ``agent-harbor`` and
holds a copy of the CLI in its ``isonim`` checkout. Inside a workspace the
declared role is authoritative and the CLI refuses an explicit Harbor path that
differs from it, so a CLI run from a checkout whose enclosing workspace declares
the real Harbor would refuse the fixture. The copy resolves the fixture as
declared whatever workspace, if any, encloses the checkout under test.
"""
import concurrent.futures
import http.client
import json
import os
from pathlib import Path
import queue
import secrets
import signal
import socket
import subprocess
import tempfile
import threading
import time
import unittest
import unittest.mock

from helpers.editor_process_observer import process_observer
from helpers.repro_workspace_fixture import create_workspace, install_cli
from helpers.review_daemon_token import headers as review_headers

ROOT = Path(__file__).resolve().parents[1]
# The preparation helper's supervisor (tools/owned_child.py) notices the
# helper's exit on its next poll, reports it, ends the helper's group and
# reaps it; until then the helper's pid still names it, as a zombie. The
# whole preparation bound and the policy's margin cover that.
_POLICY = json.loads((ROOT / 'tools/editor_shutdown.json').read_text())
PREPARATION_REAP_SECONDS = (_POLICY['supervisors']['preparation']['stop_seconds']
                            + _POLICY['supervisors']['preparation']['sweep_seconds']
                            + _POLICY['supervisor_margin_seconds'])
CLI = Path(os.environ.get('ISONIM_TEST_CLI', str(ROOT / 'build/bin/isonim')))


def request(port, path, data=None, token='', timeout=2):
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=timeout)
    try:
        headers = {'Content-Type': 'application/json', 'X-IsoNim-Control': token}
        if path != '/health':
            headers = review_headers(port, headers)
        conn.request('GET' if data is None else 'POST', path,
                     None if data is None else json.dumps(data), headers)
        response = conn.getresponse()
        return response.status, json.loads(response.read())
    finally:
        conn.close()


def wait_for(predicate, seconds=15):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(.02)
    raise AssertionError('bounded real-process condition did not become true')


# Processes below the daemon are not this test's children. Each is found in the
# test's own process tree (helpers/editor_process_observer.py), recorded with
# its start time, and signalled only through ``observer.signal``, which sends
# nothing once the pid belongs to another process.


def process_exited(observer, pid, start):
    """Whether the process recorded as (pid, start) is gone or a zombie. Only
    asks; a pid that now names another process counts as gone."""
    try:
        if observer.parent_and_start(pid)[1] != start:
            return True
    except (OSError, ValueError, IndexError):
        return True
    state=subprocess.run(['ps','-o','stat=','-p',str(pid)],capture_output=True,text=True).stdout.strip()
    try:
        if observer.parent_and_start(pid)[1] != start:
            return True
    except (OSError, ValueError, IndexError):
        return True
    # Session-leader/process-group suffixes (e.g. Zs, Z+) still mean a zombie:
    # the owning parent must reap it when invalidating this completed generation.
    return state == '' or state.startswith('Z')


def process_reaped(observer, pid, start):
    """Whether the process recorded as (pid, start) has been reaped: its pid
    is gone or names another process. Unlike ``process_exited``, a zombie
    still counts as present: a signal to an unreaped process is delivered."""
    try:
        return observer.parent_and_start(pid)[1] != start
    except (OSError, ValueError, IndexError):
        return True


def owned_through(observer, pid, owner):
    """The start time of ``pid`` if it is in the test's own tree and in the
    session of a child that a supervisor owned by ``owner`` started:
    owner -> supervisor -> session leader -> ... -> pid. None otherwise."""
    table = observer.snapshot()
    if pid not in table:
        return None
    start = table[pid][1]
    session = os.getsid(pid)
    if observer.parent_and_start(pid)[1] != start or session not in table:
        return None  # The pid was reused while its session was read.
    supervisor = table[session][0]
    if supervisor in table and table[supervisor][0] == owner:
        return start
    return None


class Preparation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # One private fixture source path keeps the real Repro compiler interface
        # prerequisite stable across serial cases. Every case removes the built
        # executable and resets the producer action barrier independently.
        cls.temp = tempfile.TemporaryDirectory(prefix='isonim-runtime-readiness-')
        # The producer is declared, not merely passed by path: the CLI runs
        # from the disposable workspace's isonim checkout, where the explicit
        # ISONIM_AGENT_HARBOR_SIBLING names the declared agent-harbor checkout.
        cls.workspace = create_workspace(Path(cls.temp.name), ['isonim', 'agent-harbor'])
        cls.cli = install_cli(cls.workspace, CLI)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def setUp(self):
        self.root = Path(self.temp.name)
        self.repo = self.workspace / 'agent-harbor'
        for path in ['release','fail','leave-leftover','starts','producer-port','runtime-port','runtime-pid','runtime-state','build/bin/ah']:
            (self.repo/path).unlink(missing_ok=True)
        (self.repo / 'Cargo.toml').write_text('# discovery marker\n')
        (self.repo / 'repro.nim').write_text('''import repro_project_dsl
import repro_dsl_stdlib/packages/python3
import repro_dsl_stdlib/packages/sh
package testHarbor:
  defaultToolProvisioning "path"
  uses:
    "python3 >=3.9"
    "sh"
  executable ah:
    name: "ah"
  build:
    discard shell(command = "python3 build.py", extraInputs = @["build.py", "peer.py"],
      extraOutputs = @["build/bin/ah"], cacheable = false)
''')
        (self.repo / 'build.py').write_text('''import json,os,pathlib,shutil,socket,time
root=pathlib.Path.cwd()
socket_=socket.socket();socket_.bind(('127.0.0.1',0));socket_.listen()
(root/'producer-port').write_text(str(socket_.getsockname()[1]))
with (root/'starts').open('a') as f:f.write(str(os.getpid())+'\\n')
(root/'authority.json').write_text(json.dumps({k:k in os.environ for k in ['ISONIM_EDITOR_BROWSER_BOOTSTRAP','ISONIM_INTERNAL_HARBOR_EPOCH','ISONIM_REVIEW_TOKEN_FILE']}))
while not (root/'release').exists():time.sleep(.02)
if (root/'fail').exists():raise SystemExit(19)
(root/'build/bin').mkdir(parents=True,exist_ok=True)
shutil.copyfile(root/'peer.py',root/'build/bin/ah');(root/'build/bin/ah').chmod(0o700)
''')
        (self.repo / 'peer.py').write_text('''#!/usr/bin/env python3
import http.server,json,os,pathlib,subprocess,sys
if sys.argv[1:]==['--version']:
 print('ah readiness fixture 1.0.0');raise SystemExit(0)
if pathlib.Path(__file__).resolve().parents[2].joinpath('leave-leftover').exists():
 # The service then ignores SIGTERM, so its supervisor spends its stop on it,
 # and leaves a process in a session of its own that ignores SIGTERM too:
 # once the service is gone it is an orphan the supervisor must sweep.
 import signal;signal.signal(signal.SIGTERM,signal.SIG_IGN)
 subprocess.Popen([sys.executable,'-c','import signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);time.sleep(120)'],start_new_session=True)
class Handler(http.server.BaseHTTPRequestHandler):
 def do_GET(self):
  self.send_response(200);self.end_headers();self.wfile.write(b'{"ok":true}')
 def log_message(self,*args):pass
port=int(sys.argv[sys.argv.index('--rest-port')+1])
server=http.server.HTTPServer(('127.0.0.1',port),Handler)
root=pathlib.Path(__file__).resolve().parents[2]
root.joinpath('runtime-port').write_text(str(port))
root.joinpath('runtime-pid').write_text(str(os.getpid()))
root.joinpath('runtime-state').write_text(str(pathlib.Path(os.environ['AH_DAEMON_DB_PATH']).parent))
server.serve_forever()
''')
        self.environ = dict(os.environ)
        for key in ['ISONIM_ACP_AGENT_CMD', 'ISONIM_HARBOR_URL', 'ISONIM_LOCAL_HARBOR',
                    'ISONIM_AGENT_BACKEND', 'ISONIM_AGENT_COMMAND']:
            self.environ.pop(key, None)
        self.environ['ISONIM_AGENT_HARBOR_SIBLING'] = str(self.repo)
        # The editor keeps its Reprobuild consumer in the user cache. Keep this
        # fixture's consumer inside the temporary root so it is removed with it.
        self.environ['XDG_CACHE_HOME'] = str(self.root / 'cache')
        if self._testMethodName == 'test_cold_prepare_singleflight_responsive_scope_recheck_and_post_ready_retry':
            alias = self.root / 'linked-agent-harbor'
            if not alias.exists(): alias.symlink_to(self.repo, target_is_directory=True)
            self.assertEqual(alias.resolve(), self.repo)
            self.environ['ISONIM_AGENT_HARBOR_SIBLING'] = str(alias)
        self.environ['ISONIM_EDITOR_BROWSER_BOOTSTRAP'] = 'test-browser-authority'
        # Each daemon writes its launch token to the file
        # `ISONIM_REVIEW_TOKEN_FILE` names (`start`), which the Harbor runtime
        # and its producer must not inherit. The test reads the token through
        # its own copy of the variable, restored after the test.
        environ_patch = unittest.mock.patch.dict(os.environ)
        environ_patch.start()
        self.addCleanup(environ_patch.stop)
        self.environ['ISONIM_REVIEW_PORT'] = '0'
        self.config = self.root / 'review.toml'
        self.config.write_text('[store]\npath = ' + json.dumps(str(self.root / 'store')) + '\n')
        self.daemons = []
        self.observer = process_observer(arguments_for={Path(self.cli).resolve()})
        self.addCleanup(self.stop_all)
        if self._testMethodName != 'test_explicit_url_only_selects_rest_backend_without_local_helper':
            (self.repo/'release').touch()
            warm,port=self.start()
            with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
                pending=pool.submit(request,port,'/api/agent/sessions',{},'',300)
                deadline=time.monotonic()+300
                while not pending.done():
                    self.assertLess(time.monotonic(),deadline,'owning producer prerequisite failed to finish')
                    started=time.monotonic()
                    status,health=request(port,'/health',timeout=1)
                    self.assertEqual(status,503) # Agent-only fixture deliberately has no PG.
                    self.assertFalse(health['postgres_reachable'])
                    self.assertFalse(health['schema_version_current'])
                    self.assertLess(time.monotonic()-started,1)
                    time.sleep(.1)
                status,session=pending.result()
                self.assertEqual(status,200,repr(session)+' '+repr([line[:500] for line in warm._diagnostics if 'Error:' in line or 'failed' in line][-12:]))
                self.assertEqual(session['backend'],'harbor')
                self.assertEqual(request(port,'/api/agent/close',{'sessionId':session['sessionId']})[0],200)
                # The consumer landed in the redirected cache, not the user's.
                self.assertTrue(any((self.root/'cache/isonim/harbor-consumer').iterdir()))
            self.stop_all()
            self.daemons.clear()
            for path in ['release','starts','producer-port','runtime-port','runtime-pid','runtime-state','build/bin/ah']:
                (self.repo/path).unlink(missing_ok=True)

    def start(self, environ=None):
        # One token file per daemon (they run one at a time), named in its
        # environment and in this process's, where `review_headers` reads it.
        environ = dict(environ or self.environ)
        token_file = str(self.root / f'review-{secrets.token_hex(4)}.token')
        environ['ISONIM_REVIEW_TOKEN_FILE'] = os.environ['ISONIM_REVIEW_TOKEN_FILE'] = token_file
        process = subprocess.Popen([str(self.cli), 'serve', '--agent-routes-only', '--config', str(self.config)],
                                   env=environ, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.PIPE, text=True)
        self.daemons.append(process)
        lines = queue.Queue()
        process._diagnostics = []
        def drain():
            for line in process.stderr:
                process._diagnostics.append(line.rstrip("\n"))
                lines.put(line.rstrip('\n'))
        reader = threading.Thread(target=drain)
        reader.start()
        process._reader = reader
        start = time.monotonic()
        while time.monotonic() - start < 15:
            try:
                line = lines.get(timeout=.1)
            except queue.Empty:
                if process.poll() is not None:
                    self.fail('CLI exited before readiness')
                continue
            if line.startswith('READY ') and line[6:].isdigit() and 1 <= int(line[6:]) <= 65535:
                return process, int(line[6:])
        self.fail('CLI failed unchanged 15 second readiness deadline')

    def stop_all(self):
        for process in self.daemons:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                    raise AssertionError('owned preparation did not stop within 15 seconds')
            process._reader.join(timeout=1)
            self.assertFalse(process._reader.is_alive())
            process.stderr.close()

    def rpc(self, port, method, params, token):
        status, reply = request(port, '/api/editor/rpc', {'jsonrpc':'2.0', 'id':1,
                               'method':method, 'params':params}, token)
        self.assertEqual(status, 200)
        return reply

    def helper(self, daemon):
        """(pid, preparation directory, start time) of the one preparation
        helper. The daemon (this test's child) starts each helper under an
        owned-child supervisor: daemon -> supervisor -> helper, all in the
        test's own tree. Arguments are read only for the CLI's own program."""
        table = self.observer.snapshot()
        matches = []
        for pid, (ppid, start, argv, _executable) in table.items():
            if ppid in table and table[ppid][0] == daemon.pid and argv and '--internal-harbor-runtime' in argv:
                matches.append((pid, argv[-1], start))
        self.assertEqual(len(matches), 1)
        return matches[0]

    def end_helper_process(self, pid, start):
        """SIGTERM to a recorded helper-tree process; refused if it is gone."""
        self.assertTrue(self.observer.signal(pid, start, signal.SIGTERM),
                        'the recorded process is gone, or its pid now names another process')

    def assert_responsive(self, port, scope):
        for path, data, token in [('/health', None, ''), ('/api/editor/rpc',
                {'jsonrpc':'2.0','id':2,'method':'editor.stories','params':scope}, scope['controlToken'])]:
            start = time.monotonic()
            status, reply = request(port, path, data, token, timeout=1)
            self.assertEqual(status,200 if data else 503)
            self.assertLess(time.monotonic() - start, 1)
            if not data:
                self.assertFalse(reply['postgres_reachable'])
                self.assertFalse(reply['schema_version_current'])
            if data:
                self.assertEqual(reply['result'], [{'name':'Current story'}])

    def test_ready_handoff_rejects_escaping_and_prefix_lookalike_executable_aliases(self):
        for outside_directory in [self.root / 'installed', self.repo.with_name('agent-harbor-installed')]:
            outside_directory.mkdir(exist_ok=True)
            outside = outside_directory / 'ah'
            outside.write_text('#!/bin/sh\nprintf "outside source\\n"\n')
            outside.chmod(0o700)
            for path in ['release', 'producer-port', 'runtime-pid']:
                (self.repo / path).unlink(missing_ok=True)
            daemon, port = self.start()
            with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
                pending = pool.submit(request, port, '/api/agent/sessions', {}, '', 120)
                wait_for(lambda: (self.repo / 'producer-port').exists(), 90)
                helper_pid, directory, helper_start = self.helper(daemon)
                metadata = Path(directory) / 'ready.json'
                daemon.send_signal(signal.SIGSTOP)  # our own child; Popen refuses a reaped one
                try:
                    (self.repo / 'release').touch()
                    wait_for(metadata.exists, 90)
                    original = json.loads(metadata.read_text())
                    self.assertEqual(original['pid'], helper_pid)
                    self.assertEqual(Path(original['executable']).resolve(), (self.repo / 'build/bin/ah').resolve())
                    self.assertEqual(metadata.stat().st_mode & 0o777, 0o600)
                    alias = self.repo / 'build/bin/handoff-alias'
                    alias.unlink(missing_ok=True)
                    alias.symlink_to(outside)
                    self.assertEqual(alias.resolve(), outside)
                    # Preserve the real generation authority and private-file
                    # metadata; only the producer identity claim is poisoned.
                    poisoned = {**original, 'executable': str(alias)}
                    metadata.write_text(json.dumps(poisoned))
                    self.assertEqual(metadata.stat().st_nlink, 1)
                    self.assertEqual(metadata.stat().st_mode & 0o777, 0o600)
                finally:
                    daemon.send_signal(signal.SIGCONT)
                status, result = pending.result()
                self.assertEqual(status, 500)
                self.assertEqual(result['error'], 'agent_init_failed')
                self.assertEqual(result['reason'], 'Unexpected local Harbor executable')
                wait_for(lambda: process_exited(self.observer, helper_pid, helper_start), 15)
            self.stop_all()
            self.daemons.clear()

    def test_cold_prepare_singleflight_responsive_scope_recheck_and_post_ready_retry(self):
        daemon, port = self.start()
        self.assertFalse((self.repo / 'starts').exists())
        status, _ = request(port, '/api/agent/sessions', {'editor':{'instance':'missing'}})
        self.assertEqual(status, 403)
        self.assertFalse((self.repo / 'starts').exists())
        scope = self.rpc(port, 'editor.register', {'workspace':'fixture-workspace',
            'state':{'revision':1,'stories':[{'name':'Current story'}]}}, 'test-browser-authority')['result']
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            scoped = pool.submit(request, port, '/api/agent/sessions', {'editor':scope}, scope['browserToken'], 120)
            unscoped = pool.submit(request, port, '/api/agent/sessions', {}, '', 120)
            last_poll=[0]
            def producer_started():
                if time.monotonic()-last_poll[0]>1:
                    self.assertIn('result',self.rpc(port,'editor.poll',scope,scope['browserToken']))
                    self.assert_responsive(port,scope)
                    last_poll[0]=time.monotonic()
                if (self.repo / 'producer-port').exists():return True
                for pending in [scoped,unscoped]:
                    if pending.done():self.fail('session returned before producer barrier: '+repr(pending.result())+' diagnostics: '+repr([line[:500] for line in daemon._diagnostics if 'Error:' in line or 'failed' in line][-12:]))
                return False
            wait_for(producer_started, 90)
            helper_pid, directory, helper_start = self.helper(daemon)
            self.assertEqual(Path(directory).stat().st_mode & 0o777, 0o700)
            for _ in range(4):
                self.assert_responsive(port, scope)
            self.assertEqual(len((self.repo / 'starts').read_text().splitlines()), 1)
            self.assertEqual(json.loads((self.repo / 'authority.json').read_text()),
                             {'ISONIM_EDITOR_BROWSER_BOOTSTRAP':False,'ISONIM_INTERNAL_HARBOR_EPOCH':False,
                              'ISONIM_REVIEW_TOKEN_FILE':False})
            aborted = socket.create_connection(('127.0.0.1',port),timeout=1)
            aborted.sendall(f'POST /api/agent/sessions HTTP/1.1\r\nHost: localhost:{port}\r\n'
                            f'X-IsoNim-Review-Token: {review_headers(port)["X-IsoNim-Review-Token"]}\r\n'
                            'Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}'.encode())
            # The production handler emits this safe lifecycle diagnostic only
            # after validating admission and before awaiting shared preparation.
            # The two earlier requests are already waiting; the third record
            # proves this exact additional connection reached that boundary.
            wait_for(lambda: sum('agent session waiting for backend preparation' in line
                for line in daemon._diagnostics)==3,2)
            self.assert_responsive(port,scope)
            aborted.shutdown(socket.SHUT_RDWR)
            aborted.close()
            self.assertTrue(self.rpc(port,'editor.disconnect',scope,scope['browserToken'])['result']['disconnected'])
            (self.repo / 'release').touch()
            self.assertEqual(scoped.result()[0], 403)
            status, first = unscoped.result()
            self.assertEqual(status,200)
            self.assertEqual(first['backend'],'harbor')
            self.assertEqual(first['sessionState'],'draft')
            metadata = Path(directory) / 'ready.json'
            self.assertEqual(metadata.stat().st_mode & 0o777,0o600)
            result = json.loads(metadata.read_text())
            self.assertEqual(result['pid'],helper_pid)
            self.assertEqual(Path(result['executable']).resolve(),(self.repo/'build/bin/ah').resolve())
            self.end_helper_process(helper_pid, helper_start)
            wait_for(lambda:process_exited(self.observer,helper_pid,helper_start),15)
            # Once its supervisor has reaped it, the recorded helper is gone: a
            # second signal to its identity is refused and sends nothing, even
            # if its pid were reused.
            wait_for(lambda:process_reaped(self.observer,helper_pid,helper_start),
                     PREPARATION_REAP_SECONDS)
            self.assertFalse(self.observer.signal(helper_pid, helper_start, signal.SIGTERM))
            # Kill/retry preserves an existing draft's identity and only admits a
            # new session against the new owned runtime generation.
            status, second = request(port,'/api/agent/sessions',{},timeout=120)
            self.assertEqual(status,200)
            self.assertEqual(second['backend'],'harbor')
            self.assertNotEqual(first['sessionId'],second['sessionId'])
            self.assertEqual(len((self.repo/'starts').read_text().splitlines()),2)
            second_helper,_,second_start=self.helper(daemon)
            self.assertNotEqual((second_helper,second_start),(helper_pid,helper_start))
            self.assertFalse(Path(directory).exists())
            service_pid=int((self.repo/'runtime-pid').read_text())
            service_start=owned_through(self.observer,service_pid,second_helper)
            self.assertIsNotNone(service_start,
                            'the Harbor service is not owned through the helper')
            state_directory=Path((self.repo/'runtime-state').read_text())
            self.assertEqual(state_directory.stat().st_mode & 0o777,0o700)
            self.end_helper_process(service_pid, service_start)
            wait_for(lambda:process_exited(self.observer,second_helper,second_start),15)
            # Reaped means reported: the supervisor reports the exit first.
            wait_for(lambda:process_reaped(self.observer,second_helper,second_start),
                     PREPARATION_REAP_SECONDS)
            status,third=request(port,'/api/agent/sessions',{},timeout=120)
            self.assertEqual(status,200)
            self.assertEqual(third['backend'],'harbor')
            self.assertEqual(len((self.repo/'starts').read_text().splitlines()),3)
            self.assertNotEqual(self.helper(daemon)[::2],(second_helper,second_start))
            self.assertEqual(len({s['sessionId'] for s in [first,second,third]}),3)
            for session in [first,second,third]:
                self.assertEqual(request(port,'/api/agent/close',{'sessionId':session['sessionId']})[0],200)
            daemon.terminate()
            self.assertEqual(daemon.wait(timeout=15),0)
            daemon._reader.join(timeout=1)
            shutdowns=[line for line in daemon._diagnostics if 'agent client shutdown begin' in line]
            self.assertEqual(len(shutdowns),3, 'aborted admission created an orphan or unnecessary session')
            for session in [first,second,third]:
                self.assertEqual(sum(session['sessionId'] in line for line in shutdowns),1)

    def test_retry_while_the_old_generation_still_ends_its_leftovers(self):
        # The service ignores SIGTERM and leaves a process that ignores it
        # too. Killed outright, a helper leaves its Harbor supervisor behind
        # as an orphan of the helper's supervisor. The Harbor supervisor
        # spends its sweep (5 s) on that process, and its stop (5 s) too when
        # the service itself receives the SIGTERM, so it stays busy for 5 to
        # 10 s, and the helper's supervisor waits for it. A session
        # admitted in that window gets a new generation, the daemon stays
        # responsive while it is prepared, and the daemon's stop waits for a
        # replaced generation that is still ending its leftovers. Each
        # admission waits for the helper's reap: the supervisor reports the
        # exit first, then reaps, then sweeps.
        def supervisor_of(pid):
            parent = self.observer.parent_and_start(pid)[0]
            return parent, self.observer.parent_and_start(parent)[1]
        def helpers():
            table = self.observer.snapshot()
            return {pid for pid, (ppid, _start, argv, _executable) in table.items()
                    if ppid in table and table[ppid][0] == daemon.pid and argv
                    and '--internal-harbor-runtime' in argv}
        def starts():
            return len((self.repo/'starts').read_text().splitlines())
        (self.repo/'leave-leftover').touch()
        (self.repo/'release').touch()
        daemon,port = self.start()
        status,first = request(port,'/api/agent/sessions',{},timeout=120)
        self.assertEqual((status,first['backend']),(200,'harbor'))
        self.assertEqual(starts(),1)
        helper,_,helper_start = self.helper(daemon)
        supervisor,supervisor_start = supervisor_of(helper)
        self.assertTrue(self.observer.signal(helper,helper_start,signal.SIGKILL))
        wait_for(lambda:process_reaped(self.observer,helper,helper_start),PREPARATION_REAP_SECONDS)
        self.assertFalse(process_exited(self.observer,supervisor,supervisor_start),
                         'the old supervisor was not still ending its leftovers')
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            pending = pool.submit(request,port,'/api/agent/sessions',{},'',120)
            while not pending.done():
                began = time.monotonic()
                self.assertEqual(request(port,'/health',timeout=1)[0],503)
                self.assertLess(time.monotonic()-began,1,'the daemon stopped answering during the retry')
                time.sleep(.1)
            status,second = pending.result()
        self.assertEqual((status,second['backend']),(200,'harbor'))
        self.assertEqual(starts(),2,'the retry reused the generation whose helper had exited')
        second_helper,_,second_start = self.helper(daemon)
        self.assertNotEqual(second_helper,helper)
        # The second generation is replaced while its supervisor still ends
        # what its helper left, and the daemon is stopped at once.
        second_supervisor,second_supervisor_start = supervisor_of(second_helper)
        (self.repo/'release').unlink()  # The third generation's build waits.
        self.assertTrue(self.observer.signal(second_helper,second_start,signal.SIGKILL))
        wait_for(lambda:process_reaped(self.observer,second_helper,second_start),PREPARATION_REAP_SECONDS)
        self.assertFalse(process_exited(self.observer,second_supervisor,second_supervisor_start),
                         'the second supervisor was not still ending its leftovers')
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            pool.submit(request,port,'/api/agent/sessions',{},'',30)
            # A third helper means the second generation was replaced: the
            # replacement comes before the new start.
            wait_for(lambda:len(helpers())==1,10)
            self.assertFalse(process_exited(self.observer,second_supervisor,second_supervisor_start),
                             'the second supervisor ended before the daemon was stopped; this proves nothing')
            daemon.terminate()
            self.assertEqual(daemon.wait(timeout=30),0)
        self.assertTrue(process_exited(self.observer,second_supervisor,second_supervisor_start),
                        "the daemon's stop did not wait for the replaced generation")

    def test_shutdown_cancels_real_blocked_producer_and_reclaims_its_listener(self):
        daemon,port = self.start()
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            pending=pool.submit(request,port,'/api/agent/sessions',{},'',120)
            wait_for(lambda:(self.repo/'producer-port').exists(),90)
            _,directory,_=self.helper(daemon)
            producer_port=int((self.repo/'producer-port').read_text())
            daemon.terminate()
            self.assertEqual(daemon.wait(timeout=15),0)
            self.assertFalse(Path(directory).exists())
            with self.assertRaises(OSError):
                conn=http.client.HTTPConnection('127.0.0.1',producer_port,timeout=1)
                try:conn.connect()
                finally:conn.close()
            try:pending.result()
            except (OSError,http.client.HTTPException):pass

    def test_failed_generation_can_retry_without_blocking_health(self):
        daemon,port=self.start()
        (self.repo/'fail').touch();(self.repo/'release').touch()
        status,reply=request(port,'/api/agent/sessions',{},timeout=120)
        self.assertEqual(status,503)
        health_status,health=request(port,'/health')
        self.assertEqual(health_status,503)
        self.assertFalse(health['postgres_reachable'])
        (self.repo/'fail').unlink()
        status,reply=request(port,'/api/agent/sessions',{},timeout=120)
        self.assertEqual(status,200)
        self.assertEqual(reply['backend'],'harbor')
        self.assertEqual(request(port,'/api/agent/close',{'sessionId':reply['sessionId']})[0],200)

    def test_explicit_url_only_selects_rest_backend_without_local_helper(self):
        environ=dict(self.environ)
        environ['ISONIM_HARBOR_URL']='http://127.0.0.1:1'
        environ['ISONIM_AGENT_HARBOR_SIBLING']=str(self.root/'invalid-sibling')
        daemon,port=self.start(environ)
        status,reply=request(port,'/api/agent/sessions',{})
        self.assertEqual(status,200)
        self.assertEqual(reply['backend'],'harbor')
        self.assertEqual(reply['sessionState'],'draft')
        self.assertFalse((self.repo/'starts').exists())
        self.assertEqual(request(port,'/api/agent/close',{'sessionId':reply['sessionId']})[0],200)


if __name__ == '__main__':
    unittest.main(verbosity=2)
