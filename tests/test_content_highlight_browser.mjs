// Real Chromium over CDP, no npm dependency or doubles. Tests the generated
// artifact's cascade and line geometry, not a separately assembled stylesheet.
// Node >=20.10: https://nodejs.org/docs/latest/api/globals.html#websocket
// On Node 20 the caller enables --experimental-websocket.
import { spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import assert from "node:assert/strict";

const profile = await mkdtemp(join(tmpdir(), "isonim-code-css-"));
const chromium = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE || "chromium";
const browser = spawn(chromium, ["--headless", "--disable-gpu", "--no-first-run",
  "--no-default-browser-check", "--remote-debugging-port=0", `--user-data-dir=${profile}`, "about:blank"],
  { stdio: ["ignore", "ignore", "pipe"], env: { ...process.env, TMPDIR: profile } });
let socket;
let launchError;
let browserLog = "";
browser.stderr.on("data", chunk => { browserLog += chunk; });
const pending = new Map();
const events = new Map();
const failPending = error => {
  for (const waiter of pending.values()) waiter.reject(error);
  for (const waiter of events.values()) waiter.reject(error);
  pending.clear();
  events.clear();
};
browser.on("error", error => { launchError = error; failPending(error); });
// Observe closure before startup can fail, including spawn ENOENT.
const closed = new Promise(res => browser.once("close", (code, signal) => {
  failPending(launchError || new Error('Chromium closed: ' + code + ' ' + signal));
  res();
}));
const bounded = async (operation, label, milliseconds = 30000) => {
  let timer;
  try {
    return await Promise.race([operation, new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error(label + ' timed out')), milliseconds);
    })]);
  } finally { clearTimeout(timer); }
};
try {
  const endpoint = await bounded(new Promise((resolveEndpoint, reject) => {
    browser.once("error", reject);
    closed.then(() => reject(launchError || new Error("Chromium closed before exposing CDP: " + browserLog)));
    let log = "";
    browser.stderr.on("data", chunk => {
      log += chunk;
      const found = log.match(/DevTools listening on (ws:\/\/[^\s]+)/);
      if (found) resolveEndpoint(new URL(found[1]));
    });
  }), "Chromium startup");
  const page = await (await fetch(`http://${endpoint.host}/json/new?about:blank`, { method: "PUT", signal: AbortSignal.timeout(30000) })).json();
  socket = new WebSocket(page.webSocketDebuggerUrl);
  await bounded(new Promise((res, rej) => { socket.addEventListener("open", res); socket.addEventListener("error", rej); }), "CDP socket open");
  socket.addEventListener("close", () => failPending(new Error("CDP socket closed")));
  socket.addEventListener("error", () => failPending(new Error("CDP socket failed")));
  let id = 0;
  socket.addEventListener("message", event => {
    const message = JSON.parse(event.data);
    if (message.id) {
      const waiter = pending.get(message.id);
      pending.delete(message.id);
      if (!waiter) return;
      if (message.error) waiter.reject(new Error(JSON.stringify(message.error)));
      else waiter.resolve(message.result);
    } else if (events.has(message.method)) {
      events.get(message.method).resolve(message.params);
      events.delete(message.method);
    }
  });
  const send = (method, params = {}) => bounded(new Promise((res, rej) => {
    const n = ++id;
    pending.set(n, { resolve: res, reject: rej });
    socket.send(JSON.stringify({ id: n, method, params }));
  }), method);
  const evaluate = async expression => {
    const value = await send("Runtime.evaluate", { expression, returnByValue: true });
    assert.equal(value.exceptionDetails, undefined, JSON.stringify(value.exceptionDetails));
    return value.result.value;
  };
  await send("Page.enable");
  const loaded = new Promise((resolve, reject) => events.set("Page.loadEventFired", { resolve, reject }));
  // Register the rejection handler before navigation can fail or disconnect.
  loaded.catch(() => {});
  const navigation = await send("Page.navigate", { url: pathToFileURL(resolve(process.argv[2])).href });
  assert.equal(navigation.errorText, undefined);
  await bounded(loaded, "page load");
  const source = '+let n = 42;\n\n-/* comment */\nconst s = "<&>";\n';
  const rgb = (base, n) => {
    const value = base + n * 0x010101;
    return `rgb(${value >> 16}, ${(value >> 8) & 255}, ${value & 255})`;
  };
  let checks = 0;
  for (const system of ["light", "dark"]) {
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: system }] });
    for (const explicit of [null, "light", "dark"]) {
      await evaluate(explicit ? `document.documentElement.dataset.theme=${JSON.stringify(explicit)}` :
        'document.documentElement.removeAttribute("data-theme")');
      const values = await evaluate(`(() => {
        const one = s => { const el = document.querySelector(s); if (!el) throw Error(s); return getComputedStyle(el); };
        const lines = [...document.querySelectorAll('#decorated .code-line')];
        return {
          dark: matchMedia('(prefers-color-scheme: dark)').matches,
          colors: ['keyword','string','comment','number','added','removed','meta'].map(k => one('.tok-' + k).color),
          backgrounds: lines.map(el => getComputedStyle(el).backgroundColor),
          shadow: one('#decorated .code-line-added').boxShadow,
          text: document.querySelector('#decorated code').textContent,
          height: document.querySelector('#decorated').getBoundingClientRect().height,
          plainHeight: document.querySelector('#plain').getBoundingClientRect().height,
          tops: lines.map(el => el.getBoundingClientRect().top),
          heights: lines.map(el => el.getBoundingClientRect().height),
          endings: ['crlf','cr'].map(k => ({
            text: document.querySelector('#decorated-' + k + ' code').textContent,
            height: document.querySelector('#decorated-' + k).getBoundingClientRect().height,
            plainHeight: document.querySelector('#plain-' + k).getBoundingClientRect().height
          })),
          ordinary: ['diff', 'rust', 'typescript'].flatMap(lang =>
            ['lf', 'crlf', 'cr'].map(ending => {
              const el = document.querySelector('#ordinary-' + lang + '-' + ending);
              const plain = document.querySelector('#ordinary-' + lang + '-' + ending + '-plain');
              return { lang, ending, text: el.textContent, plainText: plain.textContent,
                height: el.getBoundingClientRect().height, plainHeight: plain.getBoundingClientRect().height,
                tokens: el.querySelectorAll('[class^="tok-"]').length,
                decorations: el.querySelectorAll('.code-line').length };
            }))
        };
      })()`);
      assert.equal(values.dark, system === "dark");
      const base = (explicit || system) === "dark" ? 0xc0d0e0 : 0x102030;
      assert.deepEqual(values.colors, Array.from({ length: 7 }, (_, n) => rgb(base, n)));
      assert.deepEqual(values.backgrounds, [rgb(base, 8), rgb(base, 7), rgb(base, 9), "rgba(0, 0, 0, 0)"]);
      assert.ok(values.shadow.includes(rgb(base, 7)));
      assert.equal(values.text, source);
      assert.equal(values.height, values.plainHeight);
      assert.equal(values.height, 96);
      assert.deepEqual(values.heights, [24, 24, 24, 24]);
      assert.deepEqual(values.tops.map(v => v - values.tops[0]), [0, 24, 48, 72]);
      for (const ending of values.endings) {
        assert.equal(ending.text, source);
        assert.equal(ending.height, 96);
        assert.equal(ending.height, ending.plainHeight);
      }
      for (const ordinary of values.ordinary) {
        const expected = ordinary.lang === 'diff' ? '+one\n\n-two\n' : '// one\n\nlet x = 1;\n';
        assert.equal(ordinary.text, expected, `ordinary text: ${ordinary.lang}/${ordinary.ending}`);
        assert.equal(ordinary.text, ordinary.plainText);
        assert.equal(ordinary.height, 72, `ordinary geometry: ${ordinary.lang}/${ordinary.ending}`);
        assert.equal(ordinary.height, ordinary.plainHeight);
        assert.ok(ordinary.tokens > 0);
        assert.equal(ordinary.decorations, 0);
      }
      checks++;
    }
  }
  console.log(`PASS: ${checks} real Chromium scheme/override combinations; token colors, line backgrounds, source and geometry`);
} finally {
  if (socket) socket.close();
  browser.kill();
  try { await bounded(closed, "Chromium shutdown", 5000); }
  catch {
    browser.kill("SIGKILL");
    await bounded(closed, "Chromium forced shutdown", 5000);
  }
  await rm(profile, { recursive: true, force: true });
}
