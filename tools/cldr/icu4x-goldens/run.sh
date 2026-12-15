#!/usr/bin/env bash
# Regenerate tests/i18n/fixtures/cldr/date-goldens.tsv (needs network and a
# Rust toolchain; the target directory goes outside the checkout).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
cache="${1:-$root/.cache/cldr-49}"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$root/.cache/icu4x-target}"
cargo run --quiet --release --manifest-path "$here/Cargo.toml" -- "$cache" \
  > "$root/tests/i18n/fixtures/cldr/date-goldens.tsv"
wc -l "$root/tests/i18n/fixtures/cldr/date-goldens.tsv"
