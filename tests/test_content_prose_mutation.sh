#!/usr/bin/env bash
# Run the actual prose suite against copied parsers, each carrying one known
# defect, and require the named test to catch it. No live source edits, mocks
# or assertions tailored to a mutant. Each mutant gets a fresh copy of the
# sources; compilation must succeed and the named assertion must fail on both
# backends. The mutants:
#
#   code-span          the inline code branch has the original
#                      one-backtick opening/closing logic;
#   table-rows-unfitted  body rows keep the cells they were written with
#                      instead of the header's count (GFM example 204);
#   table-rows-pad-only  short rows are padded, but long rows keep their
#                      excess cells;
#   table-rows-cut-only  long rows lose their excess cells, but short rows
#                      are not padded.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/prose-mutation.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

# Copy the sources into `$1` and apply mutant `$2` to its parser.
mutate() {
  local tree=$1 mutant=$2
  mkdir -p "$tree/src/isonim/content" "$tree/src/isonim/ssr" "$tree/src/isonim/core"
  cp src/isonim/content/{markdown,anchors,prose,fragments,highlight}.nim "$tree/src/isonim/content/"
  cp src/isonim/ssr/escape.nim "$tree/src/isonim/ssr/"
  cp src/isonim/core/large_text.nim "$tree/src/isonim/core/"
  cp tests/test_content_prose.nim "$tree/test_content_prose.nim"
  node - "$tree/src/isonim/content/markdown.nim" "$mutant" <<'JS'
const fs = require('fs');
const [file, mutant] = process.argv.slice(2);
const source = fs.readFileSync(file, 'utf8');
const mutants = {
  'code-span': {
    after: 'proc parseInlineSpans*',
    old: 'let width = tickRun(text, i)\n      let close = codeSpanEnd(text, i, width)',
    new: "let width = 1\n      let close = text.find('`', i + 1)",
  },
  'table-rows-unfitted': {
    after: 'if startsTable(lines, i, ctx.renderers.math != nil):',
    old: 'rows.add fitTableRow(splitTableRow(lines[i], ctx.renderers.math != nil), headers.len)',
    new: 'rows.add splitTableRow(lines[i], ctx.renderers.math != nil)',
  },
  'table-rows-pad-only': {
    after: 'proc fitTableRow(',
    old: 'result.setLen(columns)',
    new: 'if result.len < columns: result.setLen(columns)',
  },
  'table-rows-cut-only': {
    after: 'proc fitTableRow(',
    old: 'result.setLen(columns)',
    new: 'if result.len > columns: result.setLen(columns)',
  },
};
const m = mutants[mutant];
if (!m) throw new Error(`Unknown mutant ${mutant}`);
const start = source.indexOf(m.after);
const pos = start < 0 ? -1 : source.indexOf(m.old, start);
if (pos < 0) throw new Error(`The ${mutant} mutation site no longer matches`);
fs.writeFileSync(file, source.slice(0, pos) + m.new + source.slice(pos + m.old.length));
JS
}

# Require the prose suite to reject mutant `$1` through the test named `$2`.
check_mutant() {
  local mutant=$1 test_name=$2
  local tree="$scratch/$mutant"
  mutate "$tree" "$mutant"
  for backend in c js; do
    local output="$tree/test-$backend" status
    local flags=()
    if [ "$backend" = js ]; then output="$output.js"; flags=(-d:nodejs); fi
    nim "$backend" "${flags[@]}" --path:"$tree/src" --out:"$output" \
      --nimcache:"$tree/nimcache-$backend" "$tree/test_content_prose.nim" \
      >"$tree/compile-$backend.log" 2>&1 || { cat "$tree/compile-$backend.log"; exit 1; }
    set +e
    if [ "$backend" = js ]; then node "$output" >"$tree/run-$backend.log" 2>&1
    else "$output" >"$tree/run-$backend.log" 2>&1; fi
    status=$?
    set -e
    if [ "$status" -eq 0 ]; then
      echo "FAIL: $backend accepted the $mutant mutant" >&2
      exit 1
    fi
    if ! grep -F "[FAILED] $test_name" "$tree/run-$backend.log"; then
      cat "$tree/run-$backend.log"
      echo "FAIL: $backend failed the $mutant mutant for a reason other than the required test" >&2
      exit 1
    fi
    echo "PASS: $backend compiled the $mutant mutant and rejected it (exit $status)"
  done
}

check_mutant code-span 'double-backtick spans retain embedded ticks and trim one surrounding space'
rows_test="every table row has the header's cell count, as GFM specifies"
check_mutant table-rows-unfitted "$rows_test"
check_mutant table-rows-pad-only "$rows_test"
check_mutant table-rows-cut-only "$rows_test"
