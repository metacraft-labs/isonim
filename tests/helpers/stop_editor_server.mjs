/** Ends an editor server that a test has started with `tools/editor_server.py`. */

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const POLICY_FILE = fileURLToPath(new URL('../../tools/editor_shutdown.json', import.meta.url));
const policy = JSON.parse(readFileSync(POLICY_FILE, 'utf8'));

/** How long the server waits for one of its supervisors: `stop_seconds` from
 * SIGTERM to SIGKILL of the child's group, then `sweep_seconds` for leftovers.
 * Throws, naming the policy file, when either value is missing. */
function supervisorBound(name) {
  const budget = policy.supervisors?.[name];
  const stop = budget?.stop_seconds, sweep = budget?.sweep_seconds;
  if (!Number.isFinite(stop) || !Number.isFinite(sweep) || stop < 0 || sweep < 0)
    throw new Error(POLICY_FILE + ': supervisors.' + name +
      ' needs stop_seconds and sweep_seconds of 0 or more');
  return stop + sweep;
}

/** The timeout of the `source-project --recover` run in
 * `EditorHTTPServer.server_close` (`tools/editor_server.py`). */
const SOURCE_RECOVERY_SECONDS = 5;

/** For a slow machine. */
const SLOW_MACHINE_SECONDS = 10;

/** How long a server may take to end after SIGTERM, from the values in
 * `tools/editor_shutdown.json`.
 *
 * `tools/editor_server.py` first closes its HTTP server. That asks the
 * supervisors of its app backend and of its source job (at most one runs at
 * a time) to stop, all at once, then waits for each in turn within its
 * bound, and may then run a source recovery. Then it stops its daemon
 * through the `launcher` supervisor, waits that supervisor's bound and no
 * longer, and exits. With the shipped values this is
 * 5 + 2 + 5 + 101 + 10 = 123 seconds.
 *
 * This assumes that no request is starting an app backend or a source job
 * when the signal arrives, as in the tests, which stop the server after
 * their last request. A request that is holds a lock the close needs until
 * the start is over: up to 20 seconds for a source job and about 40 for an
 * app backend, on top of this limit. */
const STOP_LIMIT_MS = 1000 * (supervisorBound('app_backend') + supervisorBound('source_job') +
  SOURCE_RECOVERY_SECONDS + supervisorBound('launcher') + SLOW_MACHINE_SECONDS);

/** How long to wait before saying that the server is still running. */
const NOTICE_MS = 15000;

/** Sends SIGTERM to `server` and waits until it has gone. Call it in a `finally`:
 * after a failed test node would leave at once, with the server, and perhaps
 * its daemon, still running over the test's files.
 *
 * A server that needs longer than the limit fails the test and leaves an earlier
 * failure in place; node prints that failure only after this wait. The server's
 * exit status is not checked: it is 143 after a clean end and non-zero
 * otherwise, 1 when the daemon had to be ended by force or its supervisor
 * outlived its bound. `log` is the server's log file, named in the messages.
 * The server's stdout must be a pipe that this process reads. */
export async function stopEditorServer(server, log) {
  if (server.exitCode !== null || server.signalCode !== null) {
    // A daemon that outlived the server would hold this pipe open.
    server.stdout.destroy();
    return;
  }
  const gone = new Promise(resolve => server.once('exit', () => resolve(true)));
  let timer;
  const late = new Promise(resolve => { timer = setTimeout(() => resolve(false), STOP_LIMIT_MS); });
  // An outer `timeout` may end this process first; this line then says why.
  const notice = setTimeout(() => console.error('Still waiting for the editor server (pid ' + server.pid +
    ') to end after SIGTERM. Server log: ' + log), NOTICE_MS);
  server.kill('SIGTERM');
  const stopped = await Promise.race([gone, late]);
  clearTimeout(timer);
  clearTimeout(notice);
  if (stopped) return;
  console.error('The editor server (pid ' + server.pid + ') was still running ' + STOP_LIMIT_MS / 1000 +
    ' s after SIGTERM. It is killed now; its daemon may be left behind. Server log: ' + log);
  process.exitCode = 1;
  server.kill('SIGKILL');
  await gone;
  // A daemon left behind still holds this pipe open, and node would wait for it.
  server.stdout.destroy();
}
