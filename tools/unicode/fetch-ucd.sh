#!/usr/bin/env bash
# Fetch the Unicode Character Database files tools/unicode/gen_nfc.nim reads.
#   tools/unicode/fetch-ucd.sh [cache-dir]      # default: .cache/ucd-16.0.0
# Unicode 16.0.0 is the version CLDR 49's data declares.
set -euo pipefail
out="${1:-.cache/ucd-16.0.0}"
mkdir -p "$out"
for f in UnicodeData.txt CompositionExclusions.txt NormalizationTest.txt; do
  curl -fsSL --retry 3 -o "$out/$f" "https://www.unicode.org/Public/16.0.0/ucd/$f"
done
curl -fsSL --retry 3 -o "$out/license.txt" https://www.unicode.org/license.txt
echo "fetched UCD 16.0.0 into $out"
