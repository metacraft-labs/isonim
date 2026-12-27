// test_review_token_reaches_only_the_daemon — a browser context given the
// review daemon's launch token (`sendReviewTokenToDaemon`) sends it on its
// requests to the daemon's origin and on no other (SEC-972).
//
// A real Chromium (Playwright) loads a page from one server that pulls a
// stylesheet and a script from a second one, the way the editor pages pull
// the Tailwind CDN, and an image and a `fetch` from a third, the daemon. All
// three are capture servers on ephemeral 127.0.0.1 ports. The claims:
//
//   1. Every request the daemon receives carries exactly the token.
//   2. No request to the page's server or the CDN carries the header.
//   3. Each server was reached (the page, both CDN files, the daemon's image
//      and fetch), so the absence in 2 is not an empty capture.
import test from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { randomBytes } from "node:crypto";
import { REVIEW_TOKEN_HEADER, sendReviewTokenToDaemon } from "./browser/lib/review_daemon_token.mjs";

const HEADER = REVIEW_TOKEN_HEADER.toLowerCase();

function capture(answer, host = "127.0.0.1", port = 0) {
  const seen = [];
  const server = createServer((req, res) => {
    seen.push({ path: req.url, token: req.headers[HEADER] });
    req.resume();
    answer(req, res);
  });
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, host, () => resolve({ server, seen, port: server.address().port }));
  });
}

test("test_the_launch_token_goes_to_the_daemon_and_no_other_origin", async () => {
  const { chromium } = await import("playwright");
  const token = randomBytes(32).toString("hex");
  const daemon = await capture((req, res) => {
    res.writeHead(200, { "access-control-allow-origin": "*", "content-type": "text/plain" });
    res.end("ok");
  });
  const cdn = await capture((req, res) => {
    const css = req.url.endsWith(".css");
    res.writeHead(200, { "content-type": css ? "text/css" : "text/javascript" });
    res.end(css ? "body { margin: 0 }" : "window.cdnLoaded = true;");
  });
  const page = await capture((req, res) => {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(`<!doctype html><html><head>
      <link rel="stylesheet" href="http://127.0.0.1:${cdn.port}/cdn.css">
      <script src="http://127.0.0.1:${cdn.port}/cdn.js"></script>
      </head><body><img src="http://127.0.0.1:${daemon.port}/thumb.png">
      <script>fetch("http://127.0.0.1:${daemon.port}/api/state")
        .then((r) => r.text()).then((t) => { document.title = "fetched:" + t; });</script>
      </body></html>`);
  });
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE } : {}),
  });
  try {
    const context = await browser.newContext();
    await sendReviewTokenToDaemon(context, daemon.port, token);
    const tab = await context.newPage();
    await tab.goto(`http://127.0.0.1:${page.port}/`);
    await tab.waitForFunction(() => document.title === "fetched:ok" && window.cdnLoaded === true);
    await tab.waitForFunction(() => document.images[0].complete);
  } finally {
    await browser.close();
    for (const s of [daemon, cdn, page]) s.server.close();
  }
  // 3: every server was reached.
  assert.ok(page.seen.some((r) => r.path === "/"), JSON.stringify(page.seen));
  assert.ok(cdn.seen.some((r) => r.path === "/cdn.css"), JSON.stringify(cdn.seen));
  assert.ok(cdn.seen.some((r) => r.path === "/cdn.js"), JSON.stringify(cdn.seen));
  assert.ok(daemon.seen.some((r) => r.path === "/thumb.png"), JSON.stringify(daemon.seen));
  assert.ok(daemon.seen.some((r) => r.path === "/api/state"), JSON.stringify(daemon.seen));
  // 1: the daemon got the token on every request.
  for (const r of daemon.seen) assert.equal(r.token, token, r.path);
  // 2: nobody else got the header.
  for (const r of [...page.seen, ...cdn.seen]) assert.equal(r.token, undefined, r.path);
});

// A request to the daemon's origin that the daemon answers with a redirect to
// another origin: the redirected request must not carry the token. The
// daemon redirects an image, a `fetch` and a top-level navigation to a
// fourth capture server (another 127.0.0.1 port, so another origin). Claims:
// the elsewhere server got all three, none with the header; the daemon got
// the three originals, each with the token.
test("test_a_redirect_from_the_daemon_carries_no_token_to_another_origin", async () => {
  const { chromium } = await import("playwright");
  const token = randomBytes(32).toString("hex");
  const elsewhere = await capture((req, res) => {
    const image = req.url.startsWith("/image");
    res.writeHead(200, {
      "access-control-allow-origin": "*",
      "content-type": image ? "image/gif" : "text/html",
    });
    // A 1x1 GIF for the image, a page for the navigation, text for `fetch`.
    res.end(image ? Buffer.from("R0lGODlhAQABAAAAACw=", "base64")
      : req.url.startsWith("/landed") ? "<!doctype html><title>landed</title>" : "moved");
  });
  const daemon = await capture((req, res) => {
    const to = { "/img": "/image", "/api/moved": "/fetched", "/go": "/landed" }[req.url];
    if (to) {
      res.writeHead(req.url === "/api/moved" ? 307 : 302, {
        location: `http://127.0.0.1:${elsewhere.port}${to}`,
        "access-control-allow-origin": "*",
      });
      res.end();
    } else {
      res.writeHead(404);
      res.end();
    }
  });
  const page = await capture((req, res) => {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(`<!doctype html><html><body>
      <img src="http://127.0.0.1:${daemon.port}/img">
      <script>fetch("http://127.0.0.1:${daemon.port}/api/moved")
        .then((r) => r.text()).then((t) => { document.title = "fetched:" + t; });</script>
      </body></html>`);
  });
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE } : {}),
  });
  try {
    const context = await browser.newContext();
    await sendReviewTokenToDaemon(context, daemon.port, token);
    const tab = await context.newPage();
    await tab.goto(`http://127.0.0.1:${page.port}/`);
    await tab.waitForFunction(() => document.title === "fetched:moved");
    await tab.waitForFunction(() => document.images[0].complete);
    await tab.goto(`http://127.0.0.1:${daemon.port}/go`);
    await tab.waitForFunction(() => document.title === "landed");
  } finally {
    await browser.close();
    for (const s of [daemon, elsewhere, page]) s.server.close();
  }
  for (const path of ["/img", "/api/moved", "/go"]) {
    assert.ok(daemon.seen.some((r) => r.path === path), JSON.stringify(daemon.seen.map((r) => r.path)));
  }
  for (const path of ["/image", "/fetched", "/landed"]) {
    assert.ok(elsewhere.seen.some((r) => r.path === path), JSON.stringify(elsewhere.seen.map((r) => r.path)));
  }
  for (const r of daemon.seen) assert.equal(r.token, token, r.path);
  for (const r of elsewhere.seen) assert.equal(r.token === undefined, true, `${r.path} carried the header`);
});

// The token goes to the daemon's own address, `http://127.0.0.1:<port>`,
// and not to a name for it: with the daemon on 127.0.0.1 and another
// listener on `::1` at the same port, a page's `fetch` to
// `http://localhost:<port>` carries no token to whichever of them it
// reaches, while its `fetch` to `http://127.0.0.1:<port>` carries it to the
// daemon. (Skipped, saying so, where `::1` cannot be listened on.)
test("test_a_name_for_the_daemon_gets_no_token", async (t) => {
  const { chromium } = await import("playwright");
  const token = randomBytes(32).toString("hex");
  const answer = (req, res) => {
    res.writeHead(200, { "access-control-allow-origin": "*", "content-type": "text/plain" });
    res.end("ok");
  };
  const daemon = await capture(answer);
  let other;
  try {
    other = await capture(answer, "::1", daemon.port);
  } catch (error) {
    daemon.server.close();
    t.skip(`no listener on [::1]:${daemon.port} here: ${error.code}`);
    return;
  }
  const page = await capture((req, res) => {
    res.writeHead(200, { "content-type": "text/html" });
    res.end(`<!doctype html><html><body><script>
      Promise.all([fetch("http://localhost:${daemon.port}/api/by-name"),
                   fetch("http://127.0.0.1:${daemon.port}/api/by-address")])
        .then(() => { document.title = "fetched"; });</script></body></html>`);
  });
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE
      ? { executablePath: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE } : {}),
  });
  try {
    const context = await browser.newContext();
    await sendReviewTokenToDaemon(context, daemon.port, token);
    const tab = await context.newPage();
    await tab.goto(`http://127.0.0.1:${page.port}/`);
    await tab.waitForFunction(() => document.title === "fetched");
  } finally {
    await browser.close();
    for (const s of [daemon, other, page]) s.server.close();
  }
  const all = [...daemon.seen, ...other.seen];
  assert.ok(all.some((r) => r.path === "/api/by-name"), JSON.stringify(all));
  for (const r of all.filter((r) => r.path === "/api/by-name")) {
    assert.equal(r.token, undefined, `${r.path} carried the header`);
  }
  const byAddress = daemon.seen.filter((r) => r.path === "/api/by-address");
  assert.equal(byAddress.length, 1, JSON.stringify(daemon.seen));
  assert.equal(byAddress[0].token, token);
});
