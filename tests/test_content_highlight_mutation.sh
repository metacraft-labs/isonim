#!/usr/bin/env bash
# Compile the real assertion suites against isolated production-source mutants.
# No doubles and no live source edits; compile failures cannot satisfy a control.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/highlight-mutation.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/src/isonim/content" "$scratch/src/isonim/ssr" "$scratch/src/isonim/core" "$scratch/fixtures"
cp src/isonim/content/{markdown,anchors,prose,fragments,highlight}.nim "$scratch/src/isonim/content/"
cp src/isonim/ssr/escape.nim "$scratch/src/isonim/ssr/"
cp src/isonim/core/large_text.nim "$scratch/src/isonim/core/"
cp -R tests/fixtures/highlight "$scratch/fixtures/"
cp tests/test_{highlight_langs,content_code}.nim "$scratch/"
for mutation in registry lines ordinary-crlf interpolation toml python-lines diff-hunks yaml-breaks yaml-comments yaml-plain yaml-number-start yaml-decimal-dot; do
  cp src/isonim/content/{highlight,prose}.nim "$scratch/src/isonim/content/"
  node - "$scratch/src/isonim/content" "$mutation" <<'JS'
const fs = require('fs');
const dir = process.argv[2];
const [module, before, after, count = 1] = {
  registry: ['highlight', 'result.registerLanguage("rust",', 'result.registerLanguage("disabled-rust",'],
  lines: ['prose', 'if number in attrs.highlightLines:', 'if false and number in attrs.highlightLines:'],
  'ordinary-crlf': ['prose', "if not decorated and '\\r' notin code:", 'if not decorated:', 2],
  interpolation: ['highlight', 'if nestedDelimiter.len > 0:', 'if false and nestedDelimiter.len > 0:'],
  toml: ['highlight', 'closingQuotes = (if mode == lmToml: 2 else: 0)', 'closingQuotes = 0'],
  'python-lines': ['highlight', "mode in {lmPython, lmYaml} and code[result] == '\\r'", "mode == lmYaml and code[result] == '\\r'"],
  'diff-hunks': ['highlight', 'remaining = hunkCounts(line, code.len)', 'remaining = (0, 0)'],
  'yaml-breaks': ['highlight', "while result < code.len and code[result] notin {'\\r', '\\n'}: inc result", "while result < code.len and code[result] != '\\n': inc result"],
  'yaml-comments': ['highlight', "mode in {lmPython, lmYaml} and code[result] == '\\r'", "mode == lmPython and code[result] == '\\r'"],
  'yaml-plain': ['highlight', "if inFlow and code[j] in {',', '[', ']', '{', '}'}: break", "if code[j] in {' ', '\\t'}: break\n    if inFlow and code[j] in {',', '[', ']', '{', '}'}: break"],
  'yaml-number-start': ['highlight', "code[digit] == '.' and", "false and code[digit] == '.' and"],
  'yaml-decimal-dot': ['highlight', "mode == lmYaml and digits == {'0' .. '9'}", "false and mode == lmYaml and digits == {'0' .. '9'}"],
}[process.argv[3]];
const file = dir + '/' + module + '.nim';
const source = fs.readFileSync(file, 'utf8');
if (source.split(before).length !== count + 1) throw Error('Unexpected mutation site count');
fs.writeFileSync(file, source.split(before).join(after));
JS
  suite=test_highlight_langs
  case "$mutation" in
    registry) assertion='[FAILED] rust real fixture has exact classified spans and lossless text' ;;
    lines) suite=test_content_code; assertion='[FAILED] metadata composes line highlights diff marks and escaped title' ;;
    ordinary-crlf) suite=test_content_code; assertion='[FAILED] ordinary highlighted CRLF stays outside token spans in HTML and trees' ;;
    interpolation) assertion='[FAILED] Nix interpolation tracks nested strings comments braces and indented escapes' ;;
    toml) assertion='[FAILED] TOML multiline closing runs include one or two content quotes' ;;
    python-lines) assertion='[FAILED] physical line endings terminate Python comments and line oriented records' ;;
    diff-hunks) assertion='[FAILED] Diff hunk counts distinguish changed header text from file metadata' ;;
    yaml-breaks) assertion='[FAILED] YAML CR block scalar ends before next mapping entry' ;;
    yaml-comments) assertion='[FAILED] YAML CR ends YAML comment before boolean' ;;
    yaml-plain) assertion='[FAILED] YAML quote after whitespace remains part of plain scalar' ;;
    yaml-number-start) assertion='[FAILED] YAML leading-dot float retains its numeric class' ;;
    yaml-decimal-dot) assertion='[FAILED] YAML zero trailing-dot decimal retains its numeric class' ;;
  esac
  for backend in c js; do
    output="$scratch/$mutation-$backend"
    flags=()
    if [ "$backend" = js ]; then output="$output.js"; flags=(-d:nodejs); fi
    nim "$backend" "${flags[@]}" --path:"$PWD/src" --path:"$scratch/src" \
      --out:"$output" --nimcache:"$scratch/cache-$mutation-$backend" "$scratch/$suite.nim" \
      >"$scratch/compile.log" 2>&1 || { cat "$scratch/compile.log"; exit 1; }
    set +e
    if [ "$backend" = js ]; then node "$output" >"$scratch/run.log" 2>&1
    else "$output" >"$scratch/run.log" 2>&1; fi
    status=$?
    set -e
    if [ "$status" -eq 0 ] || ! grep -F "$assertion" "$scratch/run.log"; then
      cat "$scratch/run.log"
      echo "FAIL: $mutation/$backend did not reject the required behavior" >&2
      exit 1
    fi
    if [ "$mutation" = interpolation ]; then
      grep -F '[FAILED] Python f strings track same quotes nested fields comments and format text' "$scratch/run.log"
    fi
    if [ "$mutation" = yaml-number-start ]; then
      grep -F '[FAILED] YAML negative leading-dot float includes its sign' "$scratch/run.log"
      grep -F '[FAILED] YAML positive leading-dot float includes its sign' "$scratch/run.log"
    fi
    if [ "$mutation" = yaml-decimal-dot ]; then
      grep -F '[FAILED] YAML trailing-dot decimal exponent stays in one token' "$scratch/run.log"
    fi
    echo "PASS: $mutation/$backend compiled and the real named assertion rejected it"
  done
done
