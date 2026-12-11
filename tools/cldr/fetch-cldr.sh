#!/usr/bin/env bash
# Fetch the CLDR 49 inputs of the generator (tools/cldr/gen_cldr.nim) into a
# cache directory. The generated tables under src/isonim/i18n/cldr/ are
# committed; this cache is not.
#
#   tools/cldr/fetch-cldr.sh [cache-dir]     # default: .cache/cldr-49
#
# Sources, pinned:
#   unicode-org/cldr      tag release-49 (96e54b273d2da4ec6fbad350ba19ff23fa24a588)
#     common/supplemental/plurals.xml, ordinals.xml (the plural rules and
#     their samples; also vendored under tests/i18n/fixtures/cldr/),
#     common/properties/scriptMetadata.txt (which scripts are right to left)
#   unicode-org/cldr-json tag 49.0.0, generated from the same release with
#     locale inheritance resolved: numbers, currencies, Gregorian calendar,
#     layout, likely subtags, parent locales, currency digits.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-.cache/cldr-49}"
cldr_rev=96e54b273d2da4ec6fbad350ba19ff23fa24a588
json_tag=49.0.0
locales=(en zh-Hans ja de es fr pt bg ar)

mkdir -p "$out/xml" "$out/json/supplemental"
get() { curl -fsSL --retry 3 -o "$2" "$1"; }

for f in plurals ordinals; do
  get "https://raw.githubusercontent.com/unicode-org/cldr/$cldr_rev/common/supplemental/$f.xml" "$out/xml/$f.xml"
done
get "https://raw.githubusercontent.com/unicode-org/cldr/$cldr_rev/common/properties/scriptMetadata.txt" "$out/xml/scriptMetadata.txt"
base="https://raw.githubusercontent.com/unicode-org/cldr-json/$json_tag/cldr-json"
for f in likelySubtags parentLocales currencyData; do
  get "$base/cldr-core/supplemental/$f.json" "$out/json/supplemental/$f.json"
done
for loc in "${locales[@]}"; do
  mkdir -p "$out/json/$loc"
  get "$base/cldr-numbers-full/main/$loc/numbers.json"    "$out/json/$loc/numbers.json"
  get "$base/cldr-numbers-full/main/$loc/currencies.json" "$out/json/$loc/currencies.json"
  get "$base/cldr-dates-full/main/$loc/ca-gregorian.json" "$out/json/$loc/ca-gregorian.json"
  get "$base/cldr-misc-full/main/$loc/layout.json"        "$out/json/$loc/layout.json"
done
echo "$json_tag" > "$out/json/TAG"
# Every input is checksum-pinned (SHA256SUMS beside this script): a changed
# upstream file fails here instead of reaching the generator.
(cd "$out" && sha256sum --quiet -c "$here/SHA256SUMS") \
  || { echo "checksum mismatch in $out" >&2; exit 1; }
echo "$cldr_rev" > "$out/xml/REV"
echo "fetched CLDR 49 into $out"
