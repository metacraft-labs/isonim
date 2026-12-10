#!/usr/bin/env bash
# `just test-js` in an isonim checkout with no ../isonim-render-serve beside it
# must stop on a missing prerequisite that names the sibling and its remedy,
# not on `cannot open file: isonim_render_serve` from inside src/isonim/editor,
# which reads like a regression in the editor.
#
# It copies this working tree into a scratch directory, links every other
# sibling that is present beside this checkout next to the copy, and leaves
# isonim-render-serve out. Then:
#
#   1. `just test-js` in the copy fails, names ../isonim-render-serve and
#      `repro ws enable isonim`, and prints no Nim `Error: cannot open file`;
#   2. compiling an editor suite directly (`nim js tests/test_editor_control.nim`,
#      no `just`) fails with the editor's guard message, not `cannot open file`;
#   3. CONTROLS: with a stand-in isonim-render-serve beside the copy,
#      `require-siblings` passes and the guard no longer fires (the compile
#      then fails on the stand-in's missing symbols); `require-siblings`
#      refuses a sibling .github/sibling-repos does not declare.
#
# Needs nim, node, just and the other siblings `test_js_siblings` names, beside
# this checkout (the same as `just test-js` itself). Run by
# `just test-sibling-prerequisites`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/isonim-sibling-prereq.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
COPY="$WORK/isonim"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok - $*"; }

for tool in nim node just git; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is not on PATH"
done

# The working tree, tracked and untracked-but-not-ignored files, as they are.
mkdir -p "$COPY"
# Files deleted in the working tree are skipped (tar would refuse them).
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard) \
  | while IFS= read -r -d '' f; do [ -e "$ROOT/$f" ] && printf '%s\0' "$f"; done \
  | tar -C "$ROOT" --null --no-recursion -T - -cf - \
  | tar -C "$COPY" -xf -
[ -f "$COPY/Justfile" ] || fail "copying the working tree to $COPY failed"
[ -d "$ROOT/node_modules" ] && ln -s "$ROOT/node_modules" "$COPY/node_modules"

# Every declared sibling present beside this checkout, except the one under test.
siblings="$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$ROOT/.github/sibling-repos" \
  | sed -e 's/!\{0,1\}=.*$//' -e 's#^.*/##' | grep -v '^$' | sort -u)"
for repo in $siblings; do
  [ "$repo" = isonim-render-serve ] && continue
  [ -d "$ROOT/../$repo" ] && ln -s "$(cd "$ROOT/../$repo" && pwd)" "$WORK/$repo"
done
for repo in nim-everywhere nim-agents nim-acp nim-agent-harbor; do
  [ -e "$WORK/$repo" ] || fail "../$repo is not beside $ROOT; this test needs every other sibling test-js reaches"
done
[ ! -e "$WORK/isonim-render-serve" ] || fail "isonim-render-serve leaked into $WORK"

# 1. The reproducer: `just test-js` with the sibling absent.
set +e
(cd "$COPY" && RQ= timeout 1500 just test-js) > "$WORK/test-js.log" 2>&1
status=$?
set -e
if [ "$status" -eq 0 ]; then
  fail "just test-js passed without ../isonim-render-serve (see output above)"
fi
if grep -q "Error: cannot open file" "$WORK/test-js.log"; then
  grep -n "Error: cannot open file" "$WORK/test-js.log" | head -5 >&2
  fail "just test-js stopped on a Nim compile error, not on the missing prerequisite"
fi
grep -q -- "- ../isonim-render-serve" "$WORK/test-js.log" \
  || { tail -20 "$WORK/test-js.log" >&2; fail "just test-js did not name ../isonim-render-serve"; }
grep -q "repro ws enable isonim" "$WORK/test-js.log" \
  || { tail -20 "$WORK/test-js.log" >&2; fail "just test-js did not name the remedy"; }
grep -q "clone https://github.com/metacraft-labs/isonim-render-serve" "$WORK/test-js.log" \
  || { tail -20 "$WORK/test-js.log" >&2; fail "just test-js did not give the clone command"; }
pass "just test-js reports ../isonim-render-serve as a missing prerequisite (exit $status)"

# 2. The same gap met by a direct compile of an editor suite.
guard="the isonim-render-serve sibling checkout is missing"
set +e
(cd "$COPY" && timeout 600 nim js -d:nodejs --hints:off --out:"$WORK/editor_control.js" \
  tests/test_editor_control.nim) > "$WORK/nim.log" 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail "tests/test_editor_control.nim compiled without isonim-render-serve"
if grep -q "Error: cannot open file: isonim_render_serve" "$WORK/nim.log"; then
  grep -n "Error" "$WORK/nim.log" | head -5 >&2
  fail "the editor compile stopped on 'cannot open file', not on the guard"
fi
grep -q "$guard" "$WORK/nim.log" \
  || { grep -n "Error" "$WORK/nim.log" | head -5 >&2; fail "the editor compile did not print the guard message"; }
grep -q "repro ws enable isonim" "$WORK/nim.log" \
  || fail "the guard message does not name the remedy"
pass "a direct editor compile names the missing sibling and its remedy"

# 3. Controls: present (a stand-in with an empty module) and undeclared.
mkdir -p "$WORK/isonim-render-serve/src"
: > "$WORK/isonim-render-serve/src/isonim_render_serve.nim"
(cd "$COPY" && just require-siblings isonim-render-serve) > "$WORK/present.log" 2>&1 \
  || { cat "$WORK/present.log" >&2; fail "require-siblings refused a present sibling"; }
set +e
(cd "$COPY" && timeout 600 nim js -d:nodejs --hints:off --out:"$WORK/editor_control.js" \
  tests/test_editor_control.nim) > "$WORK/nim-present.log" 2>&1
set -e
if grep -q "$guard" "$WORK/nim-present.log"; then
  fail "the guard fired although isonim_render_serve.nim is on the search path"
fi
grep -q "Error" "$WORK/nim-present.log" \
  || fail "control: the compile against an empty stand-in module reported no error at all"
pass "control: with the sibling present, require-siblings passes and the guard is silent"

set +e
(cd "$COPY" && just require-siblings not-a-declared-sibling) > "$WORK/undeclared.log" 2>&1
status=$?
set -e
[ "$status" -ne 0 ] || fail "require-siblings accepted a sibling .github/sibling-repos does not declare"
grep -q "not declared in .github/sibling-repos" "$WORK/undeclared.log" \
  || { cat "$WORK/undeclared.log" >&2; fail "require-siblings did not say the sibling is undeclared"; }
pass "control: require-siblings refuses an undeclared sibling"

echo "PASS: $(basename "$0")"
