/** Ends an editor server that a test has started with `tools/editor_server.py`. */

/** How long a server may take to end after SIGTERM.
 *
 * `tools/editor_server.py` ends its daemon, by force if needed, within about 80
 * seconds with the values in `tools/editor_shutdown.json`: twice
 * `http_request_seconds`, plus `harbor_teardown_seconds`, plus twice
 * `supervisor_margin_seconds` (see `ShutdownBudget`). The rest is for closing
 * the HTTP server and its source jobs first, and for a slow machine. Raise this
 * with those values. */
const STOP_LIMIT_MS = 90000;

/** How long to wait before saying that the server is still running. */
const NOTICE_MS = 15000;

/** Sends SIGTERM to `server` and waits until it has gone. Call it in a `finally`:
 * after a failed test node would leave at once, with the server, and perhaps
 * its daemon, still running over the test's files.
 *
 * A server that needs longer than the limit fails the test and leaves an earlier
 * failure in place; node prints that failure only after this wait. The server's
 * exit status is not checked: it is 143 after a clean end, and 1 when the daemon
 * had to be ended by force. `log` is the server's log file, named in the
 * messages. The server's stdout must be a pipe that this process reads. */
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
