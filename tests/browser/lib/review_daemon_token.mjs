// The review daemon's launch token, for tests that call the daemon directly.
//
// Every daemon request but `/health` needs the token in
// `X-IsoNim-Review-Token` (spec/isonim-editor.md § Network access, SEC-972).
// A daemon started without `--token-file` writes it to
// `$ISONIM_REVIEW_TOKEN_FILE`, else `<runtime>/isonim-review/token-<port>`,
// `<runtime>` being `$XDG_RUNTIME_DIR` or `~/.isonim/run`; `env` is the
// environment the daemon was started with, when it differs from this one.
// A page that calls the daemon gets the header on its requests to the
// daemon's origin, and on no other (`sendReviewTokenToDaemon`).
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

export const REVIEW_TOKEN_HEADER = "X-IsoNim-Review-Token";

export function reviewTokenFile(port, env = process.env) {
  if (env.ISONIM_REVIEW_TOKEN_FILE) return env.ISONIM_REVIEW_TOKEN_FILE;
  const runtime = env.XDG_RUNTIME_DIR || join(env.HOME || homedir(), ".isonim", "run");
  return join(runtime, "isonim-review", `token-${port}`);
}

export function reviewToken(port, env = process.env) {
  return readFileSync(reviewTokenFile(port, env), "ascii").trim();
}

export function reviewTokenHeaders(port, extra = {}, env = process.env) {
  return { ...extra, [REVIEW_TOKEN_HEADER]: reviewToken(port, env) };
}

// The token as a curl argument list fragment.
export function reviewTokenCurlArgs(port, env = process.env) {
  return `-H '${REVIEW_TOKEN_HEADER}: ${reviewToken(port, env)}'`;
}

// The daemon's origin for the token: `http://127.0.0.1:<port>`, the address
// the daemon listens on. A name is not one: what it reaches is not checked.
export function reviewDaemonOrigins(port) {
  return [`http://127.0.0.1:${port}`];
}

// Adds the launch token to the requests `context` (a Playwright browser
// context) sends to the daemon on `port`, and to no other request: a page's
// own origin, a CDN or any other host never sees it. Call before the
// context's first page navigates.
//
// A request to the daemon is sent from here, with the token, and the
// daemon's answer is handed to the page as it came; the token is on that
// request alone. An event stream, which never ends and so cannot be answered
// whole, goes on with the token.
export async function sendReviewTokenToDaemon(context, port, token = reviewToken(port)) {
  const origins = new Set(reviewDaemonOrigins(port));
  await context.route(
    (url) => origins.has(url.origin),
    async (route) => {
      const headers = { ...route.request().headers(), [REVIEW_TOKEN_HEADER]: token };
      if ((headers.accept || "").includes("text/event-stream")) {
        return route.continue({ headers });
      }
      const response = await route.fetch({ headers, maxRedirects: 0 });
      return route.fulfill({ response });
    },
  );
}
