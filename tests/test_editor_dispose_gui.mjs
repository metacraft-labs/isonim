/** Closing the whole production editor leaves nothing running in the page.
 *
 * The editor is `tests/helpers/editor_popup_workspace.nim` (the production
 * `mountEditor`, routing and shell) over a disposable copy of
 * `examples/source_project`, served by `tools/editor_server.py` with the real
 * isonim-review daemon. It is closed while it is busy: the Layers poll and the
 * DOM observers run, a popover is open, a sidebar drag is going on, and a
 * shortcut has just queued a focus change. The test first asserts that this
 * work exists, then that closing left none of it: no listener of the editor on
 * `window` or `document`, no mutation or resize observer, no timer and no
 * animation frame. Listeners on elements go with the elements and are not
 * counted. While it was open, the detail view had loaded several preview
 * documents and had to have one height observer, not one for each.
 *
 * Most of the editor's timers are plain browser timers, and an editor at rest
 * has none on the clock of `core/clock.nim`. So the workspace's `holdClockWork`
 * hook gives a mounted view one clock timer and one repeating clock frame, with
 * the cleanup editor views use; closing must cancel them through the clock.
 * `clockWork` counts what the clock's own tables still hold.
 *
 * The five assertions after `lifecycle` is recorded are those of the same step
 * in `test_editor_popup_gui.mjs`, which needs many earlier steps to get there.
 *
 * Not mocked. `tests/helpers/editor_control_peer.py` is configured as the
 * agent only because the daemon will not start without one; the test makes no
 * agent requests and the count is asserted to be zero. The popup workspace's
 * `unmount` hook calls the production `unmountEditor`. The audit in
 * `helpers/editor_resource_audit.mjs` forwards every call to the browser.
 */
import {spawn, spawnSync} from 'node:child_process';
import {mkdtempSync, cpSync, writeFileSync, mkdirSync, openSync, copyFileSync, existsSync, readFileSync} from 'node:fs';
import {chromium} from '../node_modules/playwright/index.mjs';
import assert from 'node:assert/strict';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
import {createHash} from 'node:crypto';
import {installResourceAudit} from './helpers/editor_resource_audit.mjs';

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const base = process.env.ISONIM_POPUP_ARTIFACTS || tmpdir();
const bundle = path.resolve(process.env.ISONIM_POPUP_BUILD || path.join(repo, 'build/editor-popup/editor.js'));
assert(existsSync(bundle), 'Run just editor-popup-build before this suite');
const daemon = path.join(repo, 'build/bin/isonim-review');
assert(existsSync(daemon), 'Run just isonim-review-build before this suite');

const root = mkdtempSync(base + '/editor-dispose-');
const project = root + '/project', pub = root + '/public';
cpSync(repo + '/examples/source_project', project, {recursive: true, filter: p => !p.includes('catalog-producer')});
mkdirSync(pub);
for (const [from, to] of [
  ['src/isonim/editor/index.html', 'index.html'],
  ['node_modules/fabric/dist/index.min.js', 'fabric.min.js'],
  ['node_modules/paper/dist/paper-core.min.js', 'paper-core.min.js'],
  ['node_modules/svgo/dist/svgo.browser.js', 'svgo.browser.js'],
]) copyFileSync(repo + '/' + from, pub + '/' + to);
copyFileSync(bundle, pub + '/editor.js');

const proof = {
  bundleSha256: createHash('sha256').update(readFileSync(pub + '/editor.js')).digest('hex'),
  cases: [], pageErrors: [], agentRequests: [],
};
const record = entry => { proof.cases.push(entry); writeFileSync(root + '/proof.json', JSON.stringify(proof, null, 2)); };

const build = spawnSync('python3', [repo + '/tools/build_source_catalog.py', project],
  {env: {...process.env, ISONIM_SOURCE_FRAMEWORK: repo}, encoding: 'utf8', timeout: 70000});
writeFileSync(root + '/catalog-build.log', (build.stdout || '') + (build.stderr || ''));
if (build.status !== 0) throw Error('Actual catalog build failed: ' + build.status + ' ' + build.stderr);
const config = root + '/agent.toml';
writeFileSync(config, '[agent]\nbackend="custom"\ncommand="python3"\nargs=["' + repo +
  '/tests/helpers/editor_control_peer.py"]\nprimer_enabled=false\n');
const server = spawn('python3', [repo + '/tools/editor_server.py', '--directory', pub, '--project-root', project,
  '--port', '0', '--bind', '127.0.0.1', '--config', config, '--daemon-binary', daemon],
  {env: {...process.env, ISONIM_SOURCE_FRAMEWORK: repo}, stdio: ['ignore', 'pipe', openSync(root + '/server.log', 'w')]});

/** Ends the editor server and waits until it has gone, also when the test has
 * failed: node would then leave at once, with the server, and perhaps its
 * daemon, still running over this test's files.
 *
 * `tools/editor_server.py` has ended its daemon, by force if needed, within
 * about 80 seconds (see `ShutdownBudget`), so the limit is above that. A server
 * that needs longer fails the test, but does not hide an earlier failure. */
async function stopServer(child, limitMs = 90000) {
  if (child.exitCode !== null || child.signalCode !== null) return;
  const gone = new Promise(resolve => child.once('exit', () => resolve(true)));
  let timer;
  const late = new Promise(resolve => { timer = setTimeout(() => resolve(false), limitMs); });
  child.kill('SIGTERM');
  const stopped = await Promise.race([gone, late]);
  clearTimeout(timer);
  if (stopped) return;
  console.error('The editor server (pid ' + child.pid + ') was still running ' + limitMs / 1000 +
    ' s after SIGTERM. It is killed now; its daemon may be left behind. Server log: ' + root + '/server.log');
  process.exitCode = 1;
  child.kill('SIGKILL');
  await gone;
  // A daemon left behind still holds this pipe open, and node would wait for it.
  child.stdout.destroy();
}

let browser;
try {
  const origin = await new Promise((resolve, reject) => {
    let out = '';
    server.stdout.on('data', chunk => {
      out += chunk;
      const m = out.match(/Editor listening on (http:\/\/[^\s]+)\//);
      if (m) resolve(m[1]);
    });
    server.once('exit', code => reject(Error('server exit ' + code)));
    setTimeout(() => reject(Error('startup timeout')), 70000).unref();
  });
  const env = {...process.env};
  delete env.LD_LIBRARY_PATH;
  browser = await chromium.launch({headless: true, env, executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  for (const width of [1440, 900]) {
    const page = await browser.newPage({viewport: {width, height: 900}});
    page.setDefaultTimeout(30000);
    page.on('pageerror', e => proof.pageErrors.push(e.message));
    page.on('request', r => { if (new URL(r.url()).pathname.startsWith('/api/agent/')) proof.agentRequests.push(r.url()); });
    await page.addInitScript(installResourceAudit);
    // Every document the detail view's preview frame has loaded.
    await page.addInitScript(() => {
      const documents = window.__detailDocuments = new Set();
      document.addEventListener('load', e => {
        if (e.target.matches?.('[data-component-project-frame]')) documents.add(e.target.contentDocument);
      }, true);
    });
    await page.goto(origin);
    await page.waitForFunction(() => !!window.__popupAcceptance);
    await page.locator('[data-scene-graph-row="action"]').waitFor();
    await page.locator('[data-toolbar-cluster="mode"] [aria-label="Switch to edit mode"]').click();
    const frame = page.locator('.editor-preview iframe').filter({visible: true}).first().contentFrame();
    await frame.locator('#isonim-editor-selection-style').waitFor({state: 'attached'});
    await frame.locator('#action').waitFor();
    await page.locator('[data-scene-graph-row="action"]').click();

    // ---- Work that is going on when the editor is closed ----
    const popover = page.locator('[data-color-popover-open="true"]');
    await page.locator('[data-fill-row-swatch="0"]').click();
    await popover.waitFor();
    const dragHandle = page.locator('[data-resize-handle="left-sidebar"]');
    const dragRect = await dragHandle.boundingBox();
    assert(dragRect, 'The left sidebar has a resize handle');
    await page.mouse.move(dragRect.x + dragRect.width / 2, dragRect.y + 40);
    await page.mouse.down();
    assert.equal(await page.evaluate(() => document.body.style.cursor), 'col-resize', 'A sidebar drag is going on');
    // The pointer press closed the popover. Opening it by keyboard sends no
    // mouseup and no outside pointerdown, so the drag goes on beside it.
    await page.locator('[data-fill-row-swatch="0"]').focus();
    await page.keyboard.press('Enter');
    await popover.waitFor();
    assert.equal(await page.evaluate(() => document.body.style.cursor), 'col-resize', 'The drag still goes on');
    // The clock's own work: exactly the timer and the frame given to the view.
    const clockWork = async () => JSON.parse(await page.evaluate(() => window.__popupAcceptance.clockWork()));
    await page.waitForFunction(() => {
      const work = JSON.parse(window.__popupAcceptance.clockWork());
      return work.timers === 0 && work.frames === 0;
    });
    await page.evaluate(() => window.__popupAcceptance.holdClockWork());
    const clockBefore = await clockWork();
    assert.deepEqual(clockBefore, {timers: 1, frames: 1}, 'The clock has a timer and a frame to run');
    await page.waitForFunction(() => window.__detailDocuments.size >= 2);
    const resourcesBefore = await page.evaluate(() => window.__actualUiResources());
    // `resizeFrame` in views/component_detail.nim makes the height observer.
    const heightObservers = resourcesBefore.observers.filter(o => o.stack.includes('resizeFrame')).length;
    assert(resourcesBefore.listeners.length > 5);
    assert(resourcesBefore.observers.length > 0);
    assert(resourcesBefore.pending.some(r => r.schedule === 'setInterval'));
    assert(await page.evaluate(() => window.__actualPopoverListenerCount()) > 0, 'The open popover listens on the document');

    // ---- Close it, in the same task that queued the shortcut's focus ----
    const lifecycle = await page.evaluate(() => {
      const focus = HTMLElement.prototype.focus, attempts = [];
      HTMLElement.prototype.focus = function (...args) {
        attempts.push({tag: this.tagName, connected: this.isConnected});
        return focus.apply(this, args);
      };
      const timeouts = () => window.__actualUiResources().pending.filter(r => r.schedule === 'setTimeout').length;
      const before = timeouts();
      document.body.dispatchEvent(new KeyboardEvent('keydown', {key: 'k', code: 'KeyK', ctrlKey: true, bubbles: true}));
      const queued = timeouts() - before;
      const first = window.__popupAcceptance.unmount(), second = window.__popupAcceptance.unmount();
      return {
        queued, first, second, attempts: attempts.slice(),
        listeners: window.__actualPopoverListenerCount(),
        shells: document.querySelectorAll('[data-isonim-editor]').length,
        sameClient: window.__popupAcceptance.sameClient(),
        resources: window.__actualUiResources(),
        clock: JSON.parse(window.__popupAcceptance.clockWork()),
        cursor: document.body.style.cursor, userSelect: document.body.style.userSelect,
      };
    });
    record({width, before: {
      listeners: resourcesBefore.listeners.length, observers: resourcesBefore.observers.length, heightObservers,
      pending: resourcesBefore.pending.map(r => r.schedule), queued: lifecycle.queued, clock: clockBefore}, lifecycle});
    assert.equal(heightObservers, 1, 'One height observer for the loaded preview, not one for each document');
    assert(lifecycle.queued > 0, 'The shortcut queued a timer before the editor was closed');
    assert(lifecycle.first);assert(!lifecycle.second);assert.equal(lifecycle.listeners,0);assert.equal(lifecycle.shells,0);assert.deepEqual(lifecycle.attempts,[]);assert(lifecycle.sameClient);
    assert.equal(lifecycle.cursor,'');assert.equal(lifecycle.userSelect,'');
    assert.deepEqual(lifecycle.resources.listeners,[],'Whole UI disposal removes actual parent UI registrations');
    assert.deepEqual(lifecycle.resources.observers,[],'Whole UI disposal disconnects actual UI observers');
    assert.deepEqual(lifecycle.resources.pending,[],'Whole UI disposal cancels actual queued UI work and polling');
    assert.deepEqual(lifecycle.clock, {timers: 0, frames: 0}, 'Whole UI disposal leaves the clock nothing to run');
    await page.mouse.up();
    await page.close();
  }

  assert.deepEqual(proof.pageErrors, []);
  assert.deepEqual(proof.agentRequests, []);
  console.log(JSON.stringify({ok: true, cases: proof.cases.map(c => ({width: c.width, before: c.before})), artifacts: root}));
} finally {
  try {
    if (browser) await browser.close();
  } finally {
    await stopServer(server);
  }
}
