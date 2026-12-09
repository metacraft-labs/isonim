// Measures how far apart visual baselines are, by what they show.
//
// Usage: node tests/browser/baseline_pixel_diff.mjs <a.png> <b.png> ...
//
// Prints one JSON object on stdout:
//
//   { "images": [{ "path", "width", "height" }, ...],
//     "pairs":  [{ "left", "right", "differentPixels" }, ...] }
//
// with a pair for every two images of the same size (images of different
// sizes cannot show the same capture). `differentPixels` is the count the
// visual test's own comparison reports: Playwright's `toHaveScreenshot`
// image comparator, from the Playwright install the visual test runs with
// (tests/browser/node_modules), at its default per-pixel `threshold`, which
// the visual test does not change. So two baselines measured here as N
// pixels apart are N pixels apart for the test too, whatever their bytes.
// See https://playwright.dev/docs/api/class-pageassertions#page-assertions-to-have-screenshot-1
//
// The release gate (tests/test_editor_release_gate.nim) runs this and
// decides which distances make two baselines one state; this script only
// measures. It exits non-zero, with the reason on stderr, when a file is
// not a PNG or the comparator cannot be loaded, so the gate reports that
// instead of passing on a measurement it did not make.

import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const require = createRequire(new URL("./package.json", import.meta.url));

// Playwright does not publish its comparator as an API; it moved between
// releases (`lib/utils` up to 1.59, the `utils` of `lib/coreBundle` from
// 1.60). Take it from wherever the installed release keeps it, and fail
// loudly when neither place has it.
function loadComparator() {
  const places = [
    () => require("playwright-core/lib/utils").getComparator,
    () => require("playwright-core/lib/coreBundle").utils.getComparator,
  ];
  for (const place of places) {
    try {
      const getComparator = place();
      if (typeof getComparator === "function")
        return getComparator("image/png");
    } catch {
      // Not in this release; try the next place.
    }
  }
  throw new Error(
    "cannot load Playwright's image comparator from tests/browser/node_modules " +
      "(run `npm install` in tests/browser)",
  );
}

// Width and height from the PNG's IHDR chunk, which the PNG specification
// places first, right after the 8-byte signature:
// https://www.w3.org/TR/png-3/#5PNG-file-signature
function pngSize(path, bytes) {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (
    bytes.length < 24 ||
    !signature.every((b, i) => bytes[i] === b) ||
    bytes.toString("latin1", 12, 16) !== "IHDR"
  )
    throw new Error(`not a PNG: ${path}`);
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) };
}

// The comparator reports a mismatch as a message; with no pixels allowed
// to differ, a null result means none do, and otherwise the message starts
// with the count ("N pixels (ratio R of all image pixels) are different.").
function differentPixels(compare, left, right) {
  const result = compare(left, right, { maxDiffPixels: 0 });
  if (result === null) return 0;
  const match = /(\d+) pixels \(ratio [\d.]+ of all image pixels\) are different/.exec(
    result.errorMessage ?? "",
  );
  if (!match)
    throw new Error(`unrecognised comparator result: ${result.errorMessage}`);
  return Number(match[1]);
}

function main(paths) {
  const compare = loadComparator();
  const images = paths.map((path) => {
    const bytes = readFileSync(path);
    return { path, bytes, ...pngSize(path, bytes) };
  });
  const pairs = [];
  for (let i = 0; i < images.length; i++) {
    for (let j = i + 1; j < images.length; j++) {
      const [a, b] = [images[i], images[j]];
      if (a.width !== b.width || a.height !== b.height) continue;
      pairs.push({
        left: a.path,
        right: b.path,
        differentPixels: differentPixels(compare, a.bytes, b.bytes),
      });
    }
  }
  process.stdout.write(
    JSON.stringify({
      images: images.map(({ path, width, height }) => ({ path, width, height })),
      pairs,
    }) + "\n",
  );
}

try {
  main(process.argv.slice(2));
} catch (error) {
  process.stderr.write(`${error.message}\n`);
  process.exit(1);
}
