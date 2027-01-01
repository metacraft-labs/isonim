// Real child-process failure controls. A nonexistent executable and the actual
// `false` executable exercise failed spawn/early exit; no browser API is mocked.
import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, rmSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";

const scratch = mkdtempSync(join(tmpdir(), "isonim-browser-failure-"));
try {
  for (const [executable, diagnostic] of [[join(scratch, "missing-chromium"), "ENOENT"], ["false", "Chromium closed before exposing CDP"]]) {
    const start = Date.now();
    const child = spawnSync(process.execPath, ["--experimental-websocket", "tests/test_content_highlight_browser.mjs", "missing.html"], {
      env: { ...process.env, TMPDIR: scratch, PLAYWRIGHT_CHROMIUM_EXECUTABLE: executable },
      encoding: "utf8", timeout: 10000,
    });
    assert.equal(child.error, undefined, String(child.error));
    assert.notEqual(child.status, 0);
    assert.ok(child.stderr.includes(diagnostic), child.stderr);
    assert.ok(Date.now() - start < 8000);
    assert.deepEqual(readdirSync(scratch), [], "failure leaked a browser profile");
  }
  console.log("PASS: missing executable and real early process exit fail promptly and remove profiles");
  // A valid browser must reject incorrect CSS through the same computed-style
  // assertions, not merely be able to launch and load a fixture.
  const source = readFileSync(process.argv[2], "utf8");
  const rule = ".tok-keyword { color: var(--code-keyword); }";
  assert.equal(source.split(rule).length, 2);
  const mutant = join(scratch, "mutant.html");
  writeFileSync(mutant, source.replace(rule, ".tok-keyword { color: #ff0000; }"));
  const child = spawnSync(process.execPath, ["--experimental-websocket", "tests/test_content_highlight_browser.mjs", mutant], {
    env: { ...process.env, TMPDIR: scratch }, encoding: "utf8", timeout: 30000,
  });
  assert.equal(child.error, undefined, String(child.error));
  assert.notEqual(child.status, 0);
  assert.ok(child.stderr.includes("ERR_ASSERTION"), child.stderr);
  assert.deepEqual(readdirSync(scratch), ["mutant.html"]);
  console.log("PASS: changing the keyword CSS color makes the real computed-style assertion fail");
  // Reintroduce the ordinary highlighted CRLF bug in the real artifact. The
  // browser must reject the changed text/geometry, not just token colours.
  const boundary = '<pre id="ordinary-diff-crlf"><code><span class="tok-added">+one</span>\r\n';
  assert.equal(source.split(boundary).length, 2);
  writeFileSync(mutant, source.replace(boundary,
    '<pre id="ordinary-diff-crlf"><code><span class="tok-added">+one\r</span>\n'));
  const newlineChild = spawnSync(process.execPath, ["--experimental-websocket", "tests/test_content_highlight_browser.mjs", mutant], {
    env: { ...process.env, TMPDIR: scratch }, encoding: "utf8", timeout: 30000,
  });
  assert.equal(newlineChild.error, undefined, String(newlineChild.error));
  assert.notEqual(newlineChild.status, 0);
  assert.ok(newlineChild.stderr.includes("ERR_ASSERTION"), newlineChild.stderr);
  assert.ok(newlineChild.stderr.includes("ordinary text: diff/crlf"), newlineChild.stderr);
  assert.deepEqual(readdirSync(scratch), ["mutant.html"]);
  console.log("PASS: splitting ordinary highlighted CRLF makes the real browser text assertion fail");
} finally { rmSync(scratch, { recursive: true, force: true }); }
