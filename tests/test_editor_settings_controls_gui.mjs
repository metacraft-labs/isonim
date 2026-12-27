/** The workspace settings dropdowns in a real browser: where they open, what
 * takes focus, what closes them, and that disposing the view removes the
 * listeners they put on the document and the window.
 *
 * No mocks: real headless Chromium (PLAYWRIGHT_CHROMIUM_EXECUTABLE) and the
 * production controls compiled with `nim js`
 * (tests/helpers/editor_settings_controls_page.nim, built by
 * `just editor-settings-controls-build`). The listener audit wraps
 * addEventListener/removeEventListener and forwards every call unchanged.
 */
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "../node_modules/playwright/index.mjs";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const bundle = path.resolve(repo,
  process.env.ISONIM_SETTINGS_CONTROLS_BUILD || "build/editor-settings-controls/page.js");
assert(existsSync(bundle), `${bundle} is missing; run just editor-settings-controls-build`);

const env = { ...process.env };
delete env.LD_LIBRARY_PATH;
const browser = await chromium.launch({
  headless: true,
  env,
  executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE,
});

const box = (page, selector) => page.locator(selector).evaluate((el) => {
  const r = el.getBoundingClientRect();
  return { left: r.left, bottom: r.bottom, top: r.top };
});
const near = (actual, expected, what) =>
  assert(Math.abs(actual - expected) < 0.01, `${what}: ${actual}, expected ${expected}`);
const focused = (page, selector) => page.waitForFunction(
  (s) => document.activeElement === document.querySelector(s), selector);
const hidden = (page, selector) => page.locator(selector).waitFor({ state: "hidden" });

/** One popup: `gap` is its distance below the trigger, `reserve` the width it
 * keeps free at the right edge of the window. */
async function checkPopup(page, { trigger, popup, search, gap, reserve }) {
  const open = async () => {
    await page.click(trigger);
    await page.locator(popup).waitFor({ state: "visible" });
  };
  await open();
  const t = await box(page, trigger);
  const p = await box(page, popup);
  const innerWidth = await page.evaluate(() => window.innerWidth);
  near(p.left, Math.max(8, Math.min(t.left, innerWidth - reserve)), `${popup} left`);
  near(p.top, t.bottom + gap, `${popup} top`);
  await focused(page, search);

  // Escape in the search field, Escape elsewhere, and a press outside close it.
  await page.keyboard.press("Escape");
  await hidden(page, popup);
  await open();
  await focused(page, search);
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press("Escape");
  await hidden(page, popup);
  await open();
  await page.mouse.click(600, 550);
  await hidden(page, popup);

  // A press inside keeps it open.
  await open();
  await page.click(search);
  assert(await page.locator(popup).isVisible(), `${popup} stays open for a press inside`);
}

const bar = {
  trigger: '[data-workspace-setting-trigger="language"]',
  popup: '[data-workspace-setting-dropdown="language"]',
  search: '[data-workspace-setting-search="language"]',
  gap: 4, reserve: 190,
};
const menu = {
  trigger: "[data-workspace-settings-menu-trigger]",
  popup: "[data-workspace-settings-menu]",
  search: "[data-workspace-settings-menu-search]",
  gap: 5, reserve: 330,
};

try {
  // The second position puts the controls at the right edge, so the popups
  // have to be moved left to stay in the window.
  for (const left of [40, 640]) {
    const page = await browser.newPage({ viewport: { width: 800, height: 600 } });
    page.setDefaultTimeout(10000);
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    await page.setContent(`<!doctype html><html><body style="margin:0">
      <div id="app" style="position:absolute;top:20px;left:${left}px"></div></body></html>`);
    await page.evaluate(() => {
      const live = (window.__liveListeners = []);
      const { addEventListener: add, removeEventListener: remove } = EventTarget.prototype;
      const global = (target) => target === document || target === window || target === undefined;
      EventTarget.prototype.addEventListener = function (type, handler, options) {
        // The browser driver's own listeners pass an options object.
        if (global(this) && options === true) live.push({ type, handler });
        return add.call(this, type, handler, options);
      };
      EventTarget.prototype.removeEventListener = function (type, handler, options) {
        const at = live.findIndex((l) => l.type === type && l.handler === handler);
        if (global(this) && at >= 0) live.splice(at, 1);
        return remove.call(this, type, handler, options);
      };
    });
    await page.addScriptTag({ content: readFileSync(bundle, "utf8") });
    await page.locator(bar.trigger).waitFor();

    const popupListeners = () => page.evaluate(() =>
      window.__liveListeners.filter((l) => ["mousedown", "keydown"].includes(l.type)).length);
    // Six popups (one dropdown in the bar, the menu, four dropdowns in it),
    // each with an outside-press and an Escape listener.
    assert.equal(await popupListeners(), 12, "each popup listens for a press and for Escape");

    await checkPopup(page, bar);
    // The search field filters, and choosing an option sets the value.
    await page.fill(bar.search, "bulg");
    const option = (v) => page.locator(`${bar.popup} [data-workspace-setting-option="${v}"]`);
    await option("en").waitFor({ state: "hidden" });
    await option("bg").click();
    assert.equal(await page.evaluate(() => window.__settingsPage.value("language")), "bg");
    await page.mouse.click(600, 550);
    await hidden(page, bar.popup);

    await checkPopup(page, menu);
    // A press in a dropdown opened from the menu keeps the menu open.
    await page.click('[data-workspace-setting-trigger="menuLanguage"]');
    await page.locator('[data-workspace-setting-dropdown="menuLanguage"]').waitFor({ state: "visible" });
    await page.click('[data-workspace-setting-dropdown="menuLanguage"] [data-workspace-setting-option="de"]');
    assert.equal(await page.evaluate(() => window.__settingsPage.value("menuLanguage")), "de");
    assert(await page.locator(menu.popup).isVisible(), "the menu stays open");

    await page.evaluate(() => window.__settingsPage.dispose());
    assert.equal(await popupListeners(), 0, "disposing the view removes its global listeners");
    assert.deepEqual(errors, [], "page errors");
    await page.close();
    console.log(`[OK] settings dropdowns with the controls at ${left}px`);
  }
} finally {
  await browser.close();
}
