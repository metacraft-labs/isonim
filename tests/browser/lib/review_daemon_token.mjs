// The review daemon's launch token, for tests that call the daemon directly.
//
// Every daemon request but `/health` needs the token in
// `X-IsoNim-Review-Token` (spec/isonim-editor.md § Network access, SEC-972).
// A daemon started without `--token-file` writes it to
// `$ISONIM_REVIEW_TOKEN_FILE`, else `<runtime>/isonim-review/token-<port>`,
// `<runtime>` being `$XDG_RUNTIME_DIR` or `~/.isonim/run`; `env` is the
// environment the daemon was started with, when it differs from this one.
// A page that calls the daemon gets the header from its browser context
// (`newContext({ extraHTTPHeaders: reviewTokenHeaders(port) })`).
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
