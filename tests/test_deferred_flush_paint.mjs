/** The deferred flush drains before the next paint, in a real browser.
 *
 * No mocks: real headless Chromium (PLAYWRIGHT_CHROMIUM_EXECUTABLE, as the
 * other browser tests use), and the page is the real reactive core and
 * `core/deferred` compiled with `nim js` (tests/helpers/deferred_flush_paint.nim,
 * built by `just deferred-flush-paint-build`): once alone, and once with the
 * nondeterminism seam installing its clock backend as the platform hook.
 *
 * A requestAnimationFrame callback is the last script before a paint, and the
 * callbacks of one frame run back to back with only microtasks between them.
 * So the write is made in one frame callback and read in the next one of the
 * same frame: a drain on a timer (a macrotask) would run only after that frame
 * is painted, and the read would see the old value.
 */
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "../node_modules/playwright/index.mjs";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const bundles = (
  process.env.ISONIM_DEFERRED_PAINT_BUILDS ||
  "build/deferred-flush-paint/page.js,build/deferred-flush-paint/page-nondet.js"
).split(",");

const env = { ...process.env };
delete env.LD_LIBRARY_PATH;
const browser = await chromium.launch({
  headless: true,
  env,
  executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE,
});
let failed = 0;
try {
  for (const bundle of bundles) {
    const file = path.resolve(repo, bundle);
    assert(existsSync(file), `${bundle} is missing; run just deferred-flush-paint-build`);
    const page = await browser.newPage();
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    await page.setContent("<!doctype html><html><body><p>deferred flush</p></body></html>");
    await page.addScriptTag({ content: readFileSync(file, "utf8") });
    await page.waitForFunction(() => window.__deferredPaint !== undefined, null, { timeout: 10000 });
    const seen = await page.evaluate(() => window.__deferredPaint);
    await page.close();
    try {
      assert.deepEqual(errors, [], "page errors");
      // In the frame callback that wrote, the effect has not run yet: the
      // write was deferred.
      assert.equal(seen.frameWrite, 0, "the write in the first frame callback is deferred");
      // The next callback of the same frame, before the paint, sees it.
      assert.equal(seen.frameNext, 1, "a later callback of the same frame sees the effect");
      // A write made in a task is seen by a frame callback queued in that turn.
      assert.equal(seen.turnFrame, 2, "a frame callback queued with the write sees the effect");
      // One run per window, plus the first run.
      assert.equal(seen.runs, 3, "the effect runs once per deferred write");
      assert.equal(seen.pendingAtEnd, false, "no window left open");
      console.log(`[OK] ${bundle}: the drain runs before the paint (${JSON.stringify(seen)})`);
    } catch (error) {
      failed++;
      console.log(`[FAILED] ${bundle}: ${error.message} (${JSON.stringify(seen)})`);
    }
  }
} finally {
  await browser.close();
}
if (failed) process.exit(1);
