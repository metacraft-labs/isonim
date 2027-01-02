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
#                      are not padded;
#   emphasis-disabled  disables inline emphasis delimiter processing;
#   emphasis-intraword-underscore  allows intraword underscores to open emphasis;
#   nested-lists-flattened  drops nested itemBlocks rendering in prose HTML;
#   reference-links-disabled  disables reference-style link resolution;
#   thematic-break-disabled  disables thematic break recognition;
#   raw-html-unescaped  emits text spans without HTML escaping.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/prose-mutation.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

# Copy the sources into `$1` and apply mutant `$2` to its parser/renderer.
mutate() {
  local tree=$1 mutant=$2
  mkdir -p "$tree/src/isonim/content" "$tree/src/isonim/ssr" "$tree/src/isonim/core"
  cp src/isonim/content/{markdown,anchors,prose,fragments,highlight}.nim "$tree/src/isonim/content/"
  cp src/isonim/ssr/escape.nim "$tree/src/isonim/ssr/"
  cp src/isonim/core/large_text.nim "$tree/src/isonim/core/"
  cp tests/test_content_prose.nim "$tree/test_content_prose.nim"
  node - "$tree/src/isonim/content" "$mutant" <<'JS'
const fs = require('fs');
const path = require('path');
const [contentDir, mutant] = process.argv.slice(2);
const mutants = {
  'code-span': {
    file: 'markdown.nim',
    after: 'proc parseInlineSpans*',
    old: 'let width = tickRun(text, i)\n      let close = codeSpanEnd(text, i, width)',
    new: "let width = 1\n      let close = text.find('`', i + 1)",
  },
  'table-rows-unfitted': {
    file: 'markdown.nim',
    after: 'if startsTable(lines, i, ctx.renderers.math != nil):',
    old: 'rows.add fitTableRow(splitTableRow(lines[i], ctx.renderers.math != nil), headers.len)',
    new: 'rows.add splitTableRow(lines[i], ctx.renderers.math != nil)',
  },
  'table-rows-pad-only': {
    file: 'markdown.nim',
    after: 'proc fitTableRow(',
    old: 'result.setLen(columns)',
    new: 'if result.len < columns: result.setLen(columns)',
  },
  'table-rows-cut-only': {
    file: 'markdown.nim',
    after: 'proc fitTableRow(',
    old: 'result.setLen(columns)',
    new: 'if result.len > columns: result.setLen(columns)',
  },
  'emphasis-disabled': {
    file: 'markdown.nim',
    after: 'proc processEmphasis(',
    old: 'if not hasCandidate: return rawSpans',
    new: 'return rawSpans',
  },
  'emphasis-intraword-underscore': {
    file: 'markdown.nim',
    after: 'proc processEmphasis(',
    old: "if ch == '_': leftFlanking and (not rightFlanking or beforePunct)",
    new: "if ch == '_': leftFlanking",
  },
  'nested-lists-flattened': {
    file: 'prose.nim',
    after: 'proc renderBlocks(',
    old: 'if blk.itemBlocks.len > 0:',
    new: 'if false:',
  },
  'reference-links-disabled': {
    file: 'markdown.nim',
    after: 'proc referenceLink(',
    old: 'if linkDefs.len == 0: return',
    new: 'return',
  },
  'thematic-break-disabled': {
    file: 'markdown.nim',
    after: 'proc isThematicBreak*(',
    old: 'if leadingIndent(line) > 3: return false',
    new: 'return false',
  },
  'raw-html-unescaped': {
    file: 'prose.nim',
    after: 'proc spansHtml(',
    old: 'of ikText: result.addLarge escapeHtml(span.text)',
    new: 'of ikText: result.addLarge span.text',
  },
};
const m = mutants[mutant];
if (!m) throw new Error(`Unknown mutant ${mutant}`);
const file = path.join(contentDir, m.file);
const source = fs.readFileSync(file, 'utf8');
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
check_mutant emphasis-disabled 'inline emphasis and strong emphasis follow CommonMark delimiter-run rules'
check_mutant emphasis-intraword-underscore 'unmatched delimiters, intraword underscores, rule-of-3, escapes, and code stay literal'
check_mutant nested-lists-flattened 'nested bullet and ordered lists preserve indentation, task labels, and tight/loose handling'
check_mutant reference-links-disabled 'reference-style links resolve full, collapsed, and shortcut forms and omit definitions'
check_mutant thematic-break-disabled 'thematic breaks render <hr> and stay distinct from setext headings and indented lines'
check_mutant raw-html-unescaped 'raw HTML tags stay strictly escaped by default'
