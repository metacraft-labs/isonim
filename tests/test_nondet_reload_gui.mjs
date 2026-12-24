/** The clock seams keep working after a hot reload.
 *
 * An editor hot reload loads the page's bundle a second time into the same
 * page. The installed clock survives that on purpose, so timers, their
 * cancellation and the time of day must work for code of both loads. After a
 * source edit the reload can install a new clock instead; then new timers run
 * and an old one still runs, once.
 *
 * No mocks: real headless Chromium (PLAYWRIGHT_CHROMIUM_EXECUTABLE), its own
 * timers, and the seams compiled with `nim js`
 * (tests/helpers/nondet_reload_page.nim, built by `just nondet-reload-build`).
 * The test clock in two cases is the subject, not a stand-in. The cases also
 * run without the reload, as a control: a failure there is not about
 * reloading.
 *
 * Some cases must do something before a timer runs. On a busy host the timer
 * can win, and then the attempt shows nothing. Those cases notice it and are
 * tried again, on a new page with a longer timer; an `again:` line says so.
 */
import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "../node_modules/playwright/index.mjs";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const build = path.resolve(repo, process.env.ISONIM_NONDET_RELOAD_BUILD || "build/nondet-reload");
const bundle = path.join(build, "page.js");
/** The same page after a source edit that changes the generated names. */
const edited = path.join(build, "edited.js");
for (const file of [bundle, edited])
  assert(existsSync(file), `${file} is missing; run just nondet-reload-build`);

const env = { ...process.env };
delete env.LD_LIBRARY_PATH;
const browser = await chromium.launch({
  headless: true,
  env,
  executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE,
});

const count = (page, name) =>
  page.evaluate((n) => window.__seamLog.fired.filter((f) => f === n).length, name);
/** Waits 10 s longer than the timer's own `delay`, for a busy host; ends early once it fired. */
const runs = (page, name, times = 1, delay = 0) => page.waitForFunction(
  ([n, t]) => window.__seamLog.fired.filter((f) => f === n).length >= t, [name, times], { timeout: delay + 10000 },
).then(() => true, () => false);

/** The timer ran before the case could do its part, so the attempt shows nothing. */
class TooSlow extends Error {}
/** The timers of such cases, in ms: the first attempt's, then those of the next ones. */
const waits = [700, 3000, 8000];

/** The names under which the page's loads keep their clock. */
const clocks = (page) => page.evaluate(() => Object.keys(window).filter((k) => /^currentClock_\d+$/.test(k)).length);

/** Run without a reload, and after reloading the same bundle. `wait` is one of `waits`. */
const cases = {
  "a timer set afterwards runs": async (page, reload) => {
    await reload();
    await page.evaluate(() => window.__seam.arm("later", 20));
    assert(await runs(page, "later"), "the timer never ran");
  },
  "a repeating timer set afterwards repeats": async (page, reload) => {
    await reload();
    await page.evaluate(() => window.__seam.armEvery("every", 20));
    assert(await runs(page, "every", 3), "the timer did not repeat");
  },
  "a frame requested afterwards runs": async (page, reload) => {
    await reload();
    await page.evaluate(() => window.__seam.armFrame("frame"));
    assert(await runs(page, "frame"), "the frame never ran");
  },
  "a timer set before still runs": async (page, reload, wait) => {
    await page.evaluate((ms) => window.__seam.arm("before", ms), wait);
    await reload();
    if (await count(page, "before")) throw new TooSlow("could not reload in time");
    assert(await runs(page, "before", 1, wait), "the timer never ran");
  },
  "a timer set before can be cancelled": async (page, reload, wait) => {
    await page.evaluate((ms) => { window.__id = window.__seam.arm("cancelled", ms); }, wait);
    await reload();
    // One call, so no timer runs between the look and the cancelling. "marker"
    // uses the browser's own timer, set later and due later, so once it has
    // run the cancelled timer has had its chance.
    const ranBefore = await page.evaluate((ms) => {
      const ran = window.__seamLog.fired.includes("cancelled");
      window.__seam.stop(window.__id);
      setTimeout(() => window.__seamLog.fired.push("marker"), ms + 200);
      return ran;
    }, wait);
    if (ranBefore) throw new TooSlow("could not cancel in time");
    assert(await runs(page, "marker", 1, wait), "the browser's own timer never ran");
    assert.equal(await count(page, "cancelled"), 0, "the cancelled timer ran");
  },
  "the time keeps advancing": async (page, reload) => {
    const before = await page.evaluate(() => window.__seam.now());
    await reload();
    const after = await page.evaluate(() => window.__seam.now());
    assert(before > 0 && after > before, `now was ${before}, then ${after}`);
  },
  "loading sets no timer": async (page, reload) => {
    // `attempt` counts the browser's own timers from before the first load.
    await reload();
    assert.equal(await page.evaluate(() => window.__browserTimers), 0);
    assert.equal(await clocks(page), 1);
    // Between two reads of the browser's own clock, so a pause does no harm.
    const [first, now, last] = await page.evaluate(() =>
      [performance.now(), window.__seam.now(), performance.now()]);
    assert(first <= now && now <= last, `the clock reads ${now}, the browser's own ${first} to ${last}`);
  },
  "a test clock stays a test clock": async (page, reload) => {
    await page.evaluate(() => { window.__seam.useTestClock(100); window.__seam.arm("before", 20); });
    await reload();
    await page.evaluate(() => {
      window.__seam.arm("after", 20);
      setTimeout(() => window.__seamLog.fired.push("marker"), 200);
    });
    // A real clock would have run "after" by the time the marker runs.
    assert(await runs(page, "marker"), "the browser's own timer never ran");
    assert.equal(await page.evaluate(() => window.__seam.now()), 100, "time moved by itself");
    assert.equal(await count(page, "before") + await count(page, "after"), 0, "a timer ran by itself");
    await page.evaluate(() => window.__seam.advance(20));
    assert.equal(await count(page, "before"), 1);
    assert.equal(await count(page, "after"), 1);
    assert.equal(await page.evaluate(() => window.__seam.now()), 120);
  },
};

/** Run after reloading the edited bundle, which installs a new clock. */
const editedCases = {
  "the reload installs a new clock": async (page, reload) => {
    await page.evaluate(() => window.__seam.now());
    assert.equal(await clocks(page), 1);
    await reload();
    assert.equal(await clocks(page), 2, "the edited bundle must not reuse the clock, or these cases show nothing");
  },
  "a timer set before runs once": async (page, reload, wait) => {
    await page.evaluate((ms) => window.__seam.arm("before", ms), wait);
    await reload();
    const ranBefore = await page.evaluate((ms) => {
      const ran = window.__seamLog.fired.includes("before");
      window.__seam.arm("after", 20);
      setTimeout(() => window.__seamLog.fired.push("marker"), ms + 200);
      return ran;
    }, wait);
    if (ranBefore) throw new TooSlow("could not reload in time");
    assert(await runs(page, "marker", 1, wait), "the browser's own timer never ran");
    assert.equal(await count(page, "before"), 1);
    assert.equal(await count(page, "after"), 1);
  },
  "a timer set afterwards runs": cases["a timer set afterwards runs"],
  "a repeating timer set afterwards repeats": cases["a repeating timer set afterwards repeats"],
  "a frame requested afterwards runs": cases["a frame requested afterwards runs"],
  "the time keeps advancing": cases["the time keeps advancing"],
};

/** One attempt on a new page. */
async function attempt(run, reloads, wait) {
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (error) => errors.push(String(error)));
  try {
    await page.setContent("<!doctype html><title>seams</title>");
    await page.evaluate(() => {
      const native = window.setTimeout;
      window.__browserTimers = 0;
      window.setTimeout = (...args) => { window.__browserTimers++; return native(...args); };
    });
    await page.addScriptTag({ path: bundle });
    await run(page, async () => {
      for (const file of reloads) await page.addScriptTag({ path: file });
    }, wait);
    assert.deepEqual(errors, []);
    assert.equal(await page.evaluate(() => window.__seamLog.loads), 1 + reloads.length);
  } finally {
    await page.close();
  }
}

/** Runs a case and prints its result; returns the number of failures. Only an
 * attempt that was too slow is repeated, any other failure counts at once. */
async function check(when, name, run, reloads) {
  for (let i = 0; ; i++) {
    try {
      await attempt(run, reloads, waits[i]);
      console.log(`[OK] ${when}: ${name}`);
      return 0;
    } catch (error) {
      if (error instanceof TooSlow && i + 1 < waits.length) {
        console.log(`again: ${when}: ${name}: ${error.message} (${waits[i]} ms), now with ${waits[i + 1]} ms`);
        continue;
      }
      console.log(`[FAILED] ${when}: ${name}: ${error.message.replace(/\s+/g, " ").slice(0, 200)}`);
      return 1;
    }
  }
}

let failed = 0;
for (const [when, set, reloads] of [
  ["without a reload", cases, []],
  ["after a reload", cases, [bundle]],
  ["after two reloads", cases, [bundle, bundle]],
  ["after an edit and a reload", editedCases, [edited]],
]) {
  const results = await Promise.all(
    Object.entries(set).map(([name, run]) => check(when, name, run, reloads)));
  failed += results.reduce((sum, n) => sum + n, 0);
}
await browser.close();
assert.equal(failed, 0, `${failed} case(s) failed`);
