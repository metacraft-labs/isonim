## The editor control registry compares its credentials in constant time.
##
## Four parts, no mocks:
##
## * the helper (`isonim/server/constant_time`) accepts the right value and
##   rejects an equal-length wrong one whichever byte differs first (the first,
##   a middle or the last), plus a length mismatch and empty input; on both
##   backends, since the helper is shared and compiles for JS;
## * on the C backend, the real registry refuses a bootstrap secret and a
##   browser token that differ from the right one in a single byte at each of
##   those positions, and admits the right ones;
## * a structure check reads the registry's source and fails when a credential
##   (the bootstrap secret or a browser token) is compared with `==` or `!=`.
##   The behaviour of `!=` and of the helper is the same, so only the structure
##   check tells them apart; its self-test runs the checker on the early-exit
##   forms so it cannot pass by matching nothing;
## * a structure check reads the helper's own source. An early exit inside the
##   helper (`if a[i] != b[i]: return false`) keeps every answer right and is
##   invisible to the behaviour tests, so the checker requires the shape that
##   makes the helper constant-time: only the length check before the loop, a
##   loop over every index whose body neither leaves the loop nor branches, an
##   accumulator folded with `or` over `xor` of the two bytes, and a single
##   test of the accumulator after the loop. Its self-test runs it on the
##   early-exit and partial forms.
import std/[strutils, unittest]
import isonim/server/constant_time

const registrySource = staticRead("../src/isonim/editor/design_review/control_routes.nim")
const helperSource = staticRead("../src/isonim/server/constant_time.nim")

proc flipAt(value: string; position: int): string =
  ## `value` with the byte at `position` changed to a different hex digit.
  result = value
  result[position] = if value[position] == '0': '1' else: '0'

proc stripOuterParens(operand: string): string =
  ## Drops parentheses that open or close outside the operand itself.
  result = operand.strip()
  var depth = 0
  for c in result:
    if c == '(': inc depth
    elif c == ')': dec depth
  while depth < 0 and result.endsWith(")"):
    result.setLen(result.len - 1); inc depth
  while depth > 0 and result.startsWith("("):
    result = result[1 .. ^1]; dec depth
  result = result.strip()

proc isCredential(operand: string): bool =
  ## An operand that holds a credential: the presented `token`, a stored
  ## browser token or the bootstrap secret, read from a field or a JSON key.
  ## A length (`x.len`) is not a credential and may be compared freely.
  let operand = stripOuterParens(operand)
  if operand.endsWith(".len") or operand.endsWith(".len()"): return false
  operand == "token" or "browserToken" in operand or "browserBootstrap" in operand

proc credentialComparisons*(source: string): seq[string] =
  ## Every line of `source` that compares a credential with `==` or `!=`.
  ## A line is split into clauses at the boolean keywords, and each side of a
  ## comparison is checked with `isCredential`. Comment lines are skipped.
  for raw in source.splitLines():
    let line = raw.strip()
    if line.len == 0 or line.startsWith("#"): continue
    var clauses = " " & line.strip(leading = false, chars = {':'}) & " "
    for keyword in [" or ", " and ", " not ", " if ", " elif ", " while ", " return ", " = "]:
      clauses = clauses.replace(keyword, "\0")
    for clause in clauses.split('\0'):
      for op in ["==", "!="]:
        let at = clause.find(op)
        if at < 0: continue
        if isCredential(clause[0 ..< at]) or isCredential(clause[at + op.len .. ^1]):
          result.add line

proc indentOf(line: string): int =
  while result < line.len and line[result] == ' ': inc result

proc words(line: string): seq[string] =
  ## The identifiers and keywords of `line`, in order.
  var current = ""
  for c in line & " ":
    if c in IdentChars: current.add c
    elif current.len > 0:
      result.add current
      current = ""

proc earlyExitViolations*(source: string): seq[string] =
  ## Why `constantTimeEquals` in `source` may answer before it has looked at
  ## every byte, or an empty list when its shape is the constant-time one:
  ##
  ## * before the loop, only `if a.len != b.len:` / `return false` and
  ##   `var diff = 0`;
  ## * the loop is `for i in 0 ..< a.len:` (every index);
  ## * its body has no `return`, `break`, `continue`, branch (`if`, `elif`,
  ##   `else`, `case`, `of`, `when`), nested loop, `and`, `raise`, or
  ##   comparison operator, and folds `diff = diff or (... a[i] xor ... b[i])`;
  ## * after the loop, only `diff == 0`.
  var lines: seq[string]
  var inProc = false
  for raw in source.splitLines():
    if raw.startsWith("proc constantTimeEquals"):
      inProc = true
      continue
    if not inProc: continue
    let text = raw.strip()
    if text.len == 0 or text.startsWith("#"): continue
    if indentOf(raw) == 0: break
    lines.add raw
  if not inProc: return @["constantTimeEquals not found"]
  var i = 0
  var loopIndent = -1
  # Before the loop: the documented length check and the accumulator.
  while i < lines.len:
    let text = lines[i].strip()
    if text.startsWith("for "):
      loopIndent = indentOf(lines[i])
      if text != "for i in 0 ..< a.len:":
        result.add "the loop does not cover every index: " & text
      inc i
      break
    if text == "if a.len != b.len:" and i + 1 < lines.len and
        lines[i + 1].strip() == "return false" and indentOf(lines[i + 1]) > indentOf(lines[i]):
      i += 2
      continue
    if text != "var diff = 0":
      result.add "statement before the loop: " & text
    inc i
  if loopIndent < 0: return result & @["no loop over the bytes"]
  # The loop body: straight-line accumulation only.
  var body: seq[string]
  while i < lines.len and indentOf(lines[i]) > loopIndent:
    body.add lines[i].strip()
    inc i
  const forbidden = ["return", "break", "continue", "if", "elif", "else", "case", "of",
    "when", "while", "for", "and", "raise", "discard", "result"]
  for text in body:
    for word in words(text):
      if word in forbidden: result.add "loop body uses `" & word & "`: " & text
    for op in ["==", "!=", "<", ">"]:
      if op in text: result.add "loop body compares with `" & op & "`: " & text
  if body.len != 1 or not body[0].startsWith("diff = diff or ") or
      "xor" notin body[0] or "a[i]" notin body[0] or "b[i]" notin body[0]:
    result.add "loop body is not `diff = diff or (a[i] xor b[i])`: " & body.join(" / ")
  # After the loop: the one test of the accumulator.
  var after: seq[string]
  while i < lines.len:
    after.add lines[i].strip()
    inc i
  if after != @["diff == 0"]:
    result.add "after the loop: " & after.join(" / ")

const canonicalHelper = """
proc constantTimeEquals*(a, b: string): bool =
  ## doc
  if a.len != b.len:
    return false
  var diff = 0
  for i in 0 ..< a.len:
    diff = diff or (ord(a[i]) xor ord(b[i]))
  diff == 0
"""

suite "credential_comparison_is_constant_time":
  const secret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

  test "the helper accepts the right value and rejects one byte off at any position":
    check constantTimeEquals(secret, secret)
    check constantTimeEquals(secret, secret[0 .. ^1])
    for position in [0, secret.len div 2, secret.len - 1]:
      let wrong = secret.flipAt(position)
      check wrong.len == secret.len
      check not constantTimeEquals(wrong, secret)
      check not constantTimeEquals(secret, wrong)

  test "the helper rejects a length mismatch and empty input against a secret":
    check not constantTimeEquals(secret[0 .. ^2], secret)
    check not constantTimeEquals(secret & "0", secret)
    check not constantTimeEquals("", secret)
    check not constantTimeEquals(secret, "")
    # Two empty strings are equal; callers reject an empty credential first.
    check constantTimeEquals("", "")

  test "no credential comparison in the registry uses == or !=":
    check credentialComparisons(registrySource).len == 0
    # The checks the registry makes, so a refactor that drops them does not
    # pass this test by having nothing left to compare.
    check registrySource.count("constantTimeEquals(") >= 3
    check "constantTimeEquals(token, reg.browserBootstrap)" in registrySource
    check "constantTimeEquals(token, instance.browserToken)" in registrySource

  test "the helper itself has no early exit":
    check earlyExitViolations(helperSource).len == 0
    check "proc constantTimeEquals" in helperSource

  test "the helper's structure check flags early exits and partial folds":
    check earlyExitViolations(canonicalHelper).len == 0
    proc mutated(old, new: string): string =
      doAssert old in canonicalHelper
      canonicalHelper.replace(old, new)
    let loopLine = "    diff = diff or (ord(a[i]) xor ord(b[i]))\n"
    for mutant in [
        # An early return on the first differing byte.
        mutated(loopLine, "    if a[i] != b[i]: return false\n" & loopLine),
        mutated(loopLine, "    if a[i] != b[i]:\n      return false\n" & loopLine),
        # Leaving the loop once a difference is seen.
        mutated(loopLine, loopLine & "    if diff != 0: break\n"),
        # A branch on per-byte equality without leaving the loop.
        mutated(loopLine, "    if a[i] == b[i]: discard\n    else: diff = 1\n"),
        mutated(loopLine, "    diff = diff or (if a[i] == b[i]: 0 else: 1)\n"),
        # Not every index, or no accumulation over them.
        mutated("for i in 0 ..< a.len:", "for i in 0 ..< a.len - 1:"),
        mutated(loopLine, "    diff = ord(a[i]) xor ord(b[i])\n"),
        mutated(loopLine, "    diff = diff or ord(a[i])\n"),
        # An early answer before or after the loop.
        mutated("  var diff = 0\n", "  if a == b: return true\n  var diff = 0\n"),
        mutated("  diff == 0\n", "  return diff == 0 and a == b\n"),
        # No loop at all.
        mutated(loopLine, "").replace("  for i in 0 ..< a.len:\n", "  diff = ord(a == b)\n")]:
      check earlyExitViolations(mutant).len > 0

  test "the structure check flags the early-exit forms it exists to catch":
    check credentialComparisons("  if token.len == 0 or token != instance.browserToken:").len == 1
    check credentialComparisons("  if reg.browserBootstrap.len == 0 or token != reg.browserBootstrap:").len == 1
    check credentialComparisons("  if instance.browserToken == token: discard").len == 1
    check credentialComparisons("""  if replaced{"browserToken"}.getStr() != instance.browserToken: return""").len == 1
    check credentialComparisons("  if (token == reg.browserBootstrap) and ready: discard").len == 1
    # Lengths, unrelated values and comments are not credential comparisons.
    check credentialComparisons("  if token.len == 0 or not constantTimeEquals(token, instance.browserToken):").len == 0
    check credentialComparisons("  if workspace.len == 0: raise").len == 0
    check credentialComparisons("# never compare token != instance.browserToken").len == 0

when not defined(js):
  import std/json
  import isonim/editor/design_review/control_routes

  proc register(reg: EditorControlRegistry; token: string): JsonNode =
    reg.rpcDispatch(%* {"jsonrpc": "2.0", "id": 1, "method": "editor.register",
      "params": {"workspace": "work", "state": {"revision": 0}}}, token)

  proc poll(reg: EditorControlRegistry; browser: JsonNode; token: string): JsonNode =
    reg.rpcDispatch(%* {"jsonrpc": "2.0", "id": 2, "method": "editor.poll",
      "params": {"workspace": browser["workspace"], "instance": browser["instance"],
        "epoch": browser["epoch"]}}, token)

  suite "credential_comparison_is_constant_time: the registry":
    const secret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    test "the bootstrap secret is refused one byte off at any position and admitted exactly":
      let reg = newEditorControlRegistry(secret)
      for position in [0, secret.len div 2, secret.len - 1]:
        check reg.register(secret.flipAt(position))["error"]["message"].getStr == "browser_bootstrap_required"
      for wrong in ["", secret[0 .. ^2], secret & "0"]:
        check reg.register(wrong)["error"]["message"].getStr == "browser_bootstrap_required"
      check reg.register(secret).hasKey("result")

    test "a browser token is refused one byte off at any position and admitted exactly":
      let reg = newEditorControlRegistry(secret)
      let browser = reg.register(secret)["result"]
      let token = browser["browserToken"].getStr
      for position in [0, token.len div 2, token.len - 1]:
        check reg.poll(browser, token.flipAt(position))["error"]["message"].getStr == "browser_credential_required"
      for wrong in ["", token[0 .. ^2], token & "0"]:
        check reg.poll(browser, wrong)["error"]["message"].getStr == "browser_credential_required"
      check reg.poll(browser, token).hasKey("result")
