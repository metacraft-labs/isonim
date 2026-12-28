// tests/test_ssr_large_parts.nim, compiled for the browser and run in Chromium.
//
// How many arguments one call may have differs by engine and by what the stack
// already holds, so the suite that guards long string appends runs in a real
// page as well as in Node. No mocks: the page loads the compiled suite.
import assert from 'node:assert/strict';
import {test} from 'node:test';
import {execFileSync} from 'node:child_process';
import {readFileSync} from 'node:fs';
import {chromium} from './browser/node_modules/playwright/index.mjs';

const compiled = process.argv[2] ?? 'build/tests/test_ssr_large_parts.browser.js';

// The suite writes its report to the console, in the page and in a worker.
const inPage = page => page.addScriptTag({path: compiled});
const inWorker = (page, source) => page.evaluate(code => new Promise((done, fail) => {
  const url = URL.createObjectURL(new Blob([code + '\npostMessage("ended");'], {type: 'text/javascript'}));
  const worker = new Worker(url);
  worker.onmessage = () => done();
  worker.onerror = event => fail(new Error(event.message));
}), source);

for (const [where, run] of [['a page', inPage], ['a worker', inWorker]]) {
  test(`every case of the suite passes in ${where}`, async () => {
    const browser = await chromium.launch({
      headless: true,
      executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE ||
        execFileSync('which', ['chromium'], {encoding: 'utf8'}).trim(),
    });
    try {
      const page = await browser.newPage();
      const lines = [], errors = [];
      page.on('console', message => lines.push(...message.text().split('\n')));
      page.on('pageerror', error => errors.push(error.message));
      await page.goto('about:blank');
      await run(page, readFileSync(compiled, 'utf8'));
      // The report's last lines may still be on their way.
      await page.waitForTimeout(500);

      assert.deepEqual(errors, []);
      assert.deepEqual(lines.filter(line => line.includes('[FAILED]')), []);
      assert.ok(lines.filter(line => line.includes('[OK]')).length >= 18,
        `the suite reported its cases:\n${lines.join('\n')}`);
    } finally {
      await browser.close();
    }
  });
}
