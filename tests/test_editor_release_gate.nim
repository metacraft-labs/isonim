import std/[json, os, osproc, streams, strutils, tables, tempfiles, unittest]

import isonim/editor/design_review/png_codec

const
  MatrixPath = "docs/contributors/editor-feature-matrix.json"
  MaturityStatuses = [
    "not_started",
    "prototype",
    "functional",
    "figma_grade",
    "validated_in_metacraft"
  ]
  RequiredFeatureIds = [
    "edit_commands",
    "css_editors",
    "layout_auto_grid_constraints_responsive",
    "component_dom_editing",
    "foundation_editors",
    "component_variant_editors",
    "style_class_cascade_token_manager",
    "inline_canvas_direct_manipulation",
    "svg_editors",
    "source_sync",
    "agent_edits",
    "browser_history",
    "pan_zoom",
    "search",
    "panels",
    "design_schema",
    "visual_review_gates",
    "package_imports"
  ]
  RequiredMatureCoreFeatureIds = [
    "edit_commands",
    "css_editors",
    "layout_auto_grid_constraints_responsive",
    "component_dom_editing",
    "inline_canvas_direct_manipulation",
    "source_sync",
    "agent_edits",
    "panels",
    "design_schema",
    "style_class_cascade_token_manager"
  ]
  RequiredCommands = [
    "direnv exec /home/zahary/metacraft/isonim nim c -r tests/test_editor_release_gate.nim",
    "direnv exec /home/zahary/metacraft/isonim just test-editor",
    "direnv exec /home/zahary/metacraft/isonim just editor-build",
    "direnv exec /home/zahary/metacraft/isonim just test-browser-editor-example",
    "direnv exec /home/zahary/metacraft/isonim just test-browser-editor-consumer",
    "direnv exec /home/zahary/metacraft/isonim just test-editor-visual-gates",
    "direnv exec /home/zahary/metacraft/metacraft-web just build-back-office-editor",
    "direnv exec /home/zahary/metacraft/metacraft-web nim c -r apps/back-office/tests/test_backoffice_editor_workspace.nim",
    "direnv exec /home/zahary/metacraft/metacraft-web nim c -r apps/back-office/tests/test_backoffice_editor_bridge_client.nim",
    "direnv exec /home/zahary/metacraft/metacraft-web just run-back-office-editor-test-matrix",
    "direnv exec /home/zahary/metacraft/nim-agents just test"
  ]
  RequiredHeuristics = [
    "density",
    "discoverability",
    "keyboardOperation",
    "panelResizing",
    "selectionLatency",
    "layoutJumping"
  ]
  BrowserBehaviorsRequiringPlaywright = [
    "pointer",
    "focus",
    "iframe",
    "canvas"
  ]
  ConsumerCoverageStatuses = [
    "covered",
    "covered_headless",
    "covered_indirectly",
    "workspace_api_compatible"
  ]
  WeakTestMarkers = [
    "." & "sk" & "ip(",
    "." & "on" & "ly(",
    "test" & ".sk" & "ip",
    "test" & ".on" & "ly",
    "suite" & ".sk" & "ip",
    "suite" & ".on" & "ly",
    "describe" & ".sk" & "ip",
    "describe" & ".on" & "ly",
    "it" & ".sk" & "ip(",
    "it" & ".on" & "ly(",
    "xit" & "(",
    "test" & ".to" & "do",
    "to" & "do(",
    "pending" & "(",
    "{." & "skip.",
    "{." & "disabled.",
    "{." & "ignore.",
    "test" & ".fix" & "me(",  # Playwright: a fixme test does not run
    "test" & ".fa" & "il(",   # Playwright: passes only when the test fails
    "sk" & "ip()",            # Nim unittest: reports the running test SKIPPED
    "xte" & "st(",            # Jest: a skipped test
    "fi" & "t(",              # Jasmine and Jest: a focused test
    "fdes" & "cribe(",        # Jasmine and Jest: a focused suite
    "xdes" & "cribe(",        # Jasmine and Jest: a skipped suite
    "describe" & ".fix" & "me(" # Playwright: test.describe.fixme, a suite
                              # that does not run
  ]
  # Keys of a test's options object that skip it, mark it pending or focus
  # it (node:test `{ skip }`, `{ todo }` and `{ only }`, which take a boolean
  # or a reason string). They are matched by pattern, not as fixed strings:
  # any spacing around the colon and any value but a literal `false`
  # (`optionMarkerFindings`).
  WeakTestOptionKeys = ["sk" & "ip", "to" & "do", "on" & "ly"]
  PlaceholderAssertions = [
    "check" & " true",
    "doAssert" & " true",
    "assert" & " true",
    "expect(true)" & ".toBe(true)",
    "expect(true)" & ".toEqual(true)"
  ]
  M49HeadlessProperties = [
    "letter-spacing",
    "text-transform",
    "background-image",
    "background-size",
    "outline-offset",
    "border-style",
    "box-shadow",
    "filter",
    "backdrop-filter",
    "transform",
    "transition-duration",
    "flex-wrap",
    "grid-auto-flow",
    "overflow-x",
    "overscroll-behavior",
    "aspect-ratio",
    "sm:gap"
  ]
  M49BrowserVisualProperties = [
    "letter-spacing",
    "text-transform",
    "background-image",
    "background-size",
    "border-style",
    "filter",
    "transform",
    "transition-duration",
    "flex-wrap",
    "aspect-ratio"
  ]
  M49MetacraftCoveredProperties = [
    "letter-spacing",
    "background-size",
    "filter",
    "transform",
    "transition-duration",
    "aspect-ratio"
  ]
  RequiredM55EvidenceIds = [
    "source_scope_model",
    "compact_inspector",
    "shared_design_system_editors",
    "component_api_editors",
    "multi_scope_save_revert"
  ]
  RequiredM55VisualBaselines = [
    "compact_inspector",
    "scope_selector",
    "impact_panel",
    "component_api_editor",
    "token_editor",
    "shared_edit_review"
  ]

proc stringItems(node: JsonNode): seq[string] =
  for item in node.getElems:
    result.add item.getStr

proc propertiesCovered(properties: seq[string]; coverage: openArray[string]): bool =
  for property in properties:
    if property notin coverage:
      return false
  true

proc matrix(): JsonNode =
  parseFile(MatrixPath)

proc rowId(row: JsonNode): string =
  row["id"].getStr

proc testName(entry: JsonNode): string =
  entry["name"].getStr

proc testFile(entry: JsonNode): string =
  entry["file"].getStr

func reporter(source: string): string =
  ## The name `checkFindings` gives the source of its findings: the called
  ## proc when `source` is the text of a call, such as `namedTestFindings`
  ## for `namedTestFindings(where, row, key)`, and `source` itself otherwise.
  let paren = source.find('(')
  if paren > 0: source[0 ..< paren] else: source

template checkFindings(findings: seq[string]) =
  ## Fails the test whose body calls this when `findings` is not empty, and
  ## prints every finding under the line that produced them.
  ##
  ## unittest marks a test FAILED only when `check`, or the `fail` that it
  ## calls, expands in the test body itself, where the test's status is in
  ## scope. Inside a helper proc it only sets the exit code: the test still
  ## prints [OK], the run exits non-zero, and nothing says which test or which
  ## condition failed. So the helpers below never assert. They return
  ## findings, one precise message each, and this template, which expands in
  ## place, fails the test that called it. The `when` below turns a call from
  ## anywhere else into a compile error instead of a silent pass.
  when not declared(testStatusIMPL):
    {.error: "checkFindings must be called from a test body".}
  let found = findings
  if found.len > 0:
    let site = instantiationInfo()
    checkpoint site.filename & "(" & $site.line & "): " &
      reporter(astToStr(findings)) & " reported " & $found.len &
      " problem(s):"
    for finding in found:
      checkpoint "  " & finding
    fail()

proc checkedText(path: string; findings: var seq[string]): string =
  ## The contents of `path`, or "" plus a finding when it is not a file.
  if fileExists(path):
    readFile(path)
  else:
    findings.add "no such file: " & path
    ""

proc hasTestDeclaration(path, text, name: string): bool =
  if path.endsWith(".nim"):
    return text.contains("test \"" & name & "\":")
  if path.endsWith(".ts") or path.endsWith(".mjs"):
    return text.contains("test(\"" & name & "\"") or
      text.contains("test('" & name & "'")
  false

proc isKnownTestPath(path: string): bool =
  path.startsWith("tests/") or
    path.startsWith("../metacraft-web/apps/back-office/tests/")

proc namedTestFindings(where: string; row: JsonNode; key: string): seq[string] =
  ## Problems with the tests that `row[key]` names, `where` being the row's
  ## place in the matrix: each must be a .nim, .ts or .mjs file under a known
  ## test directory that declares a test of that name. Nothing when `row` has
  ## no `key`.
  if not row.hasKey(key):
    return
  let at = where & "." & key
  for entry in row[key].getElems:
    let file = testFile(entry)
    let name = testName(entry)
    if not isKnownTestPath(file):
      result.add at & ": " & file &
        " is not under tests/ or ../metacraft-web/apps/back-office/tests/"
    if not (file.endsWith(".nim") or file.endsWith(".ts") or
        file.endsWith(".mjs")):
      result.add at & ": " & file & " is not a .nim, .ts or .mjs file"
    # A missing file declares no test, so it gets one finding, not two.
    if not fileExists(file):
      result.add at & ": no such file: " & file
    elif not hasTestDeclaration(file, readFile(file), name):
      result.add at & ": " & file & " declares no test \"" & name & "\""

proc sourceFiles(root: string): seq[string] =
  for path in walkDirRec(root):
    if path.contains("node_modules") or path.endsWith("package-lock.json"):
      continue
    if path.endsWith(".nim") or path.endsWith(".ts") or
        path.endsWith(".md") or path.endsWith(".json"):
      result.add path

proc evidenceFile(evidence: string): string =
  let separator = evidence.find(":")
  if separator >= 0:
    evidence[0 ..< separator]
  else:
    evidence

proc evidenceDetail(evidence: string): string =
  let separator = evidence.find(":")
  if separator >= 0:
    evidence[separator + 1 .. ^1]
  else:
    ""

proc evidenceReferenceFindings(evidence: string): seq[string] =
  ## Problems with one evidence reference, `file` or `file:test name`: the
  ## file must exist, and a .nim, .ts or .mjs file must declare the test the
  ## reference names. A missing file gets one finding, not one per condition.
  let file = evidenceFile(evidence)
  if file.len == 0:
    result.add "\"" & evidence & "\" names no file"
  elif not fileExists(file):
    result.add "no such file: " & file
  else:
    let detail = evidenceDetail(evidence)
    if detail.len > 0 and (file.endsWith(".nim") or file.endsWith(".ts") or
        file.endsWith(".mjs")) and
        not hasTestDeclaration(file, readFile(file), detail):
      result.add file & " declares no test \"" & detail & "\""

proc evidenceListFindings(at: string; items: JsonNode): seq[string] =
  ## `evidenceReferenceFindings` for every reference in the array `items`,
  ## each prefixed with `at`, the array's place in the matrix.
  for item in items.getElems:
    for finding in evidenceReferenceFindings(item.getStr):
      result.add at & ": " & finding

proc hasBrowserBehavior(row: JsonNode): bool =
  if not row.hasKey("browserBehavior"):
    return false
  for behavior in row["browserBehavior"].getElems:
    if behavior.getStr in BrowserBehaviorsRequiringPlaywright:
      return true
  false

proc consumerCoverageFindings(where: string; row: JsonNode): seq[string] =
  ## Problems with `row`'s consumerCoverage: each consumer needs a known
  ## status and at least one evidence reference, and every reference must
  ## resolve. A part that is missing is reported once, and the parts that
  ## depend on it are not read.
  if not row.hasKey("consumerCoverage"):
    result.add where & ": has no consumerCoverage"
    return
  for consumer in ["isonimExample", "metacraftWeb"]:
    let at = where & ".consumerCoverage." & consumer
    if not row["consumerCoverage"].hasKey(consumer):
      result.add at & ": missing"
      continue
    let coverage = row["consumerCoverage"][consumer]
    if coverage["status"].getStr notin ConsumerCoverageStatuses:
      result.add at & ".status: needs one of " &
        ConsumerCoverageStatuses.join(", ") & "; got " & $coverage["status"]
    if not coverage.hasKey("evidence"):
      result.add at & ": has no evidence"
      continue
    if coverage["evidence"].getElems.len == 0:
      result.add at & ".evidence: needs at least one reference, got none"
    result.add evidenceListFindings(at & ".evidence", coverage["evidence"])

proc screenshotRecordFindings(where: string; row: JsonNode): seq[string] =
  ## Problems with the shape of `row`'s screenshotVisualAssertions record at
  ## any status: its required fields, its notes, and its snapshot files.
  if not row.hasKey("screenshotVisualAssertions"):
    result.add where & ": has no screenshotVisualAssertions"
    return
  let at = where & ".screenshotVisualAssertions"
  let screenshots = row["screenshotVisualAssertions"]
  for key in ["requiredForFigmaGrade", "status", "assertions", "notes"]:
    if not screenshots.hasKey(key):
      result.add at & ": has no " & key
  if screenshots.hasKey("notes") and screenshots["notes"].getStr.len <= 20:
    result.add at & ".notes: needs more than 20 characters, got " &
      $screenshots["notes"]
  if screenshots.hasKey("snapshotFiles"):
    for item in screenshots["snapshotFiles"].getElems:
      if not fileExists(item.getStr):
        result.add at & ".snapshotFiles: no such file: " & item.getStr

proc implementationReferenceFindings(where: string; row: JsonNode): seq[string] =
  ## Problems with `row`'s implementationReferences: there must be at least
  ## one, and each must be an existing file.
  if not row.hasKey("implementationReferences"):
    result.add where & ": has no implementationReferences"
    return
  let at = where & ".implementationReferences"
  if row["implementationReferences"].getElems.len == 0:
    result.add at & ": needs at least one file, got none"
  for item in row["implementationReferences"].getElems:
    if not fileExists(item.getStr):
      result.add at & ": no such file: " & item.getStr

proc evidenceArrayFindings(where: string; entry: JsonNode; key: string): seq[string] =
  ## Problems with the evidence array `entry[key]`: it must exist, hold at
  ## least one reference, and every reference must resolve.
  if not entry.hasKey(key):
    result.add where & ": has no " & key
    return
  let at = where & "." & key
  if entry[key].getElems.len == 0:
    result.add at & ": needs at least one reference, got none"
  result.add evidenceListFindings(at, entry[key])

func baselineToken(id: string): string =
  id.replace("_", "-")

proc m55VisualBaselineFindings(where: string; baseline: JsonNode): seq[string] =
  ## Problems with one M55 visual baseline: it must be passing, name an
  ## existing PNG snapshot whose name carries the baseline's id, state at
  ## least two assertions of more than 20 characters, and cite evidence that
  ## resolves.
  if baseline["status"].getStr != "passing":
    result.add where & ".status: needs \"passing\", got " & $baseline["status"]
  let snapshotFile = baseline["snapshotFile"].getStr
  if not snapshotFile.endsWith(".png"):
    result.add where & ".snapshotFile: needs a .png file, got " & snapshotFile
  let token = "m55-" & baselineToken(baseline["id"].getStr)
  if not snapshotFile.contains(token):
    result.add where & ".snapshotFile: needs a name containing " & token &
      ", got " & snapshotFile
  if not fileExists(snapshotFile):
    result.add where & ".snapshotFile: no such file: " & snapshotFile
  if not baseline.hasKey("assertions"):
    result.add where & ": has no assertions"
  else:
    let assertions = baseline["assertions"].getElems
    if assertions.len < 2:
      result.add where & ".assertions: needs at least 2, got " & $assertions.len
    for assertion in assertions:
      if assertion.getStr.len <= 20:
        result.add where & ".assertions: needs more than 20 characters, got " &
          $assertion
  result.add evidenceArrayFindings(where, baseline, "evidence")

proc figmaGradeFindings(where: string; row: JsonNode): seq[string] =
  ## Problems that keep `row` from the figma_grade or validated_in_metacraft
  ## status it claims. Nothing for a row at a lower status.
  let status = row["status"].getStr
  if status notin ["figma_grade", "validated_in_metacraft"]:
    return
  let claim = " at status " & status
  if row["headlessTests"].getElems.len == 0:
    result.add where & ".headlessTests: needs at least one test" & claim &
      ", got none"
  result.add namedTestFindings(where, row, "headlessTests")
  if row["mockOnly"].getBool:
    result.add where & ".mockOnly: needs false" & claim & ", got true"
  if row["placeholderUi"].getBool:
    result.add where & ".placeholderUi: needs false" & claim & ", got true"
  let at = where & ".screenshotVisualAssertions"
  let screenshots = row["screenshotVisualAssertions"]
  if screenshots["status"].getStr != "passing":
    result.add at & ".status: needs \"passing\"" & claim & ", got " &
      $screenshots["status"]
  if screenshots["assertions"].getElems.len == 0:
    result.add at & ".assertions: needs at least one" & claim & ", got none"
  if not screenshots.hasKey("evidence"):
    result.add at & ": has no evidence, which it needs" & claim
  else:
    if screenshots["evidence"].getElems.len == 0:
      result.add at & ".evidence: needs at least one reference" & claim &
        ", got none"
    result.add evidenceListFindings(at & ".evidence", screenshots["evidence"])
  let example = row["consumerCoverage"]["isonimExample"]["status"]
  if example.getStr != "covered":
    result.add where & ".consumerCoverage.isonimExample.status: needs " &
      "\"covered\"" & claim & ", got " & $example
  if status == "validated_in_metacraft":
    let metacraft = row["consumerCoverage"]["metacraftWeb"]["status"]
    if metacraft.getStr != "covered":
      result.add where & ".consumerCoverage.metacraftWeb.status: needs " &
        "\"covered\"" & claim & ", got " & $metacraft
  if hasBrowserBehavior(row):
    if row["playwrightTests"].getElems.len == 0:
      result.add where & ".playwrightTests: needs at least one test for " &
        "its browser behavior, got none"
    result.add namedTestFindings(where, row, "playwrightTests")

const HelperDeclarationKeywords = [
  "const", "let", "var", "function", "proc", "func", "template", "macro"
]

func startsToken(text: string; at: int): bool =
  ## True when the match at `at` begins a token instead of continuing a longer
  ## identifier: `exit` holds the letters of `xit`, but calling `exit` does
  ## not disable a test.
  at == 0 or text[at - 1] notin IdentChars

func bareCallName(marker: string): string =
  ## The function name when `marker` calls a test framework's global function
  ## by bare name (an identifier and an opening parenthesis, like Jasmine's
  ## `pending`), or "" for a dotted or pragma marker.
  if marker.len > 1 and marker[^1] == '(' and marker[0] in IdentStartChars and
      marker[0 ..< ^1].allCharsInSet(IdentChars):
    result = marker[0 ..< ^1]

func declaresName(text, name: string): bool =
  ## True when `text` declares its own binding called `name`: a JavaScript or
  ## TypeScript `const`, `let`, `var` or `function`, or a Nim `proc`, `func`,
  ## `template`, `macro`, `let`, `var` or `const`.
  var at = text.find(name)
  while at >= 0:
    let after = at + name.len
    if text.startsToken(at) and
        (after == text.len or text[after] notin IdentChars):
      var stop = at - 1
      while stop >= 0 and text[stop] in Whitespace:
        dec stop
      var start = stop
      while start >= 0 and text[start] in IdentChars:
        dec start
      if stop > start and text[start + 1 .. stop] in HelperDeclarationKeywords:
        return true
    at = text.find(name, at + 1)
  false

func lineOf(text: string; at: int): int =
  ## The one-based line number of byte offset `at` in `text`.
  result = 1
  for i in 0 ..< at:
    if text[i] == '\n':
      inc result

func optionMarkerFindings(path, text: string): seq[string] =
  ## Every key of an object literal in `text` that skips, pends or focuses a
  ## test: one of `WeakTestOptionKeys`, starting a token, right after the
  ## `{` or `,` that opens the entry (whitespace between), followed by a
  ## colon at any spacing and a value that is not a literal `false` --
  ## `{ skip:true }`, `{ skip: "reason" }`, `{ todo: "reason" }`,
  ## `{ only: true }` and `{skip: process.env.CI}` alike. Only JavaScript and
  ## TypeScript files take these options; in Nim, `name: value` is a type
  ## annotation or a named argument.
  if not (path.endsWith(".ts") or path.endsWith(".mjs") or
      path.endsWith(".js")):
    return
  for key in WeakTestOptionKeys:
    var at = text.find(key)
    while at >= 0:
      let after = at + key.len
      var before = at - 1
      while before >= 0 and text[before] in Whitespace:
        dec before
      var colon = after
      while colon < text.len and text[colon] in Whitespace:
        inc colon
      var value = colon + 1
      while value < text.len and text[value] in Whitespace:
        inc value
      let isKey = text.startsToken(at) and before >= 0 and
        text[before] in {'{', ','} and colon < text.len and
        text[colon] == ':' and
        (after == text.len or text[after] notin IdentChars)
      let isFalse = text.continuesWith("false", value) and
        (value + 5 == text.len or text[value + 5] notin IdentChars)
      if isKey and not isFalse:
        result.add path & ":" & $text.lineOf(at) & ": { " & key & ": " &
          text[value ..< min(text.len, value + 12)].splitLines()[0].strip() &
          " }"
      at = text.find(key, at + 1)

func nimSkipStatementFindings(path, text: string): seq[string] =
  ## Every Nim unittest `skip` written as a bare statement (the command form,
  ## without parentheses), which reports the running test SKIPPED just as
  ## the call with parentheses does: a line of a `.nim` file holding nothing
  ## but that word, before an optional comment.
  if not path.endsWith(".nim"):
    return
  var line = 0
  for raw in text.splitLines():
    inc line
    var code = raw
    let comment = code.find('#')
    if comment >= 0:
      code = code[0 ..< comment]
    if code.strip() == "sk" & "ip":
      result.add path & ":" & $line & ": " & "sk" & "ip"

func weakMarkerFindings(path, text: string): seq[string] =
  ## Every weak-test marker and placeholder assertion in `text`, the contents
  ## of the test file `path`, as "path:line: marker".
  ##
  ## A marker that starts with an identifier character counts only where it
  ## starts a token. A marker that calls a framework global by bare name does
  ## not count in a file that declares a binding of that name itself, because
  ## the call reaches the file's own helper: the consumer spec's `pending`
  ## helper returns how many source edits are still queued, and calling it
  ## marks no test as pending. The same name called on an object (after a
  ## dot) still counts.
  for marker in WeakTestMarkers:
    let callName = bareCallName(marker)
    let ownHelper = callName.len > 0 and text.declaresName(callName)
    var at = text.find(marker)
    while at >= 0:
      let tokenStart = marker[0] notin IdentChars or text.startsToken(at)
      let bareCall = at == 0 or text[at - 1] != '.'
      if tokenStart and not (ownHelper and bareCall):
        result.add path & ":" & $text.lineOf(at) & ": " & marker
      at = text.find(marker, at + 1)
  for marker in PlaceholderAssertions:
    var at = text.find(marker)
    while at >= 0:
      result.add path & ":" & $text.lineOf(at) & ": " & marker
      at = text.find(marker, at + 1)
  result.add optionMarkerFindings(path, text)
  result.add nimSkipStatementFindings(path, text)

proc collectSnapshotFiles(node: JsonNode; into: var seq[string]) =
  ## Every visual baseline `node` names, in document order, each once: the
  ## values of its `snapshotFile` keys and the items of its `snapshotFiles`
  ## arrays, at any depth (the M43 rows' screenshot evidence and the M55
  ## gate's baselines alike).
  case node.kind
  of JObject:
    for key, value in node.pairs:
      if key == "snapshotFile" and value.kind == JString:
        if value.getStr notin into: into.add value.getStr
      elif key == "snapshotFiles" and value.kind == JArray:
        for item in value.getElems:
          if item.kind == JString and item.getStr notin into:
            into.add item.getStr
      else:
        collectSnapshotFiles(value, into)
  of JArray:
    for item in node.getElems:
      collectSnapshotFiles(item, into)
  else:
    discard

const
  BaselinePixelDiffScript = "tests/browser/baseline_pixel_diff.mjs"
  MinDistinctPixelRatio = 0.002
    ## Two baselines of one size show distinct states only when the visual
    ## test's comparison finds more than this share of their pixels
    ## different. Below it they are one state captured twice, whatever their
    ## bytes. Measured at isonim `c0b00cee`, the closest two of the 16
    ## baselines are 12251 of 1296000 pixels apart (0.95%), and the scope
    ## chooser, the smallest state one capture adds over another, is about
    ## 1.3%; two captures of one state differ by anti-aliasing noise, a few
    ## pixels. 0.2% (2592 pixels of a 1440 x 900 capture) sits between the
    ## two, well clear of each.

proc baselinePixelDistances(paths: openArray[string];
                            findings: var seq[string]): JsonNode =
  ## What `tests/browser/baseline_pixel_diff.mjs` measures for `paths`: each
  ## image's size, and the pixels the visual test's own comparison finds
  ## different between every two of one size. nil, with a finding, when it
  ## cannot be measured.
  let node = findExe("node")
  if node.len == 0:
    findings.add "cannot compare the visual baselines by their pixels: " &
      "no `node` on PATH (the dev shell provides it)"
    return nil
  if not fileExists(BaselinePixelDiffScript):
    findings.add "no such file: " & BaselinePixelDiffScript
    return nil
  var args = @[BaselinePixelDiffScript]
  args.add paths
  let process = startProcess(node, args = args,
                             options = {poUsePath, poStdErrToStdOut})
  let output = process.outputStream.readAll
  let code = process.waitForExit
  process.close
  if code != 0:
    findings.add "cannot compare the visual baselines by their pixels: " &
      BaselinePixelDiffScript & " exited " & $code & ": " & output.strip
    return nil
  try:
    result = parseJson(output)
  except JsonParsingError:
    findings.add "cannot compare the visual baselines by their pixels: " &
      BaselinePixelDiffScript & " printed no JSON: " & output.strip
    return nil

proc sameStateBaselineFindings(paths: openArray[string]): seq[string] =
  ## A finding for every visual baseline among `paths` that is missing or
  ## empty, and for every two that show the same thing: byte for byte the
  ## same, or the same size with no more than `MinDistinctPixelRatio` of
  ## their pixels different by the visual test's own comparison. A baseline
  ## is the evidence for its own state, so two that look the same show one
  ## state twice, whatever their names claim, and two captures of one state
  ## need not be the same bytes.
  var present: seq[string]
  var bytes: seq[(string, string)]
  for path in paths:
    let text = checkedText(path, result)
    if fileExists(path) and text.len == 0:
      result.add "empty visual baseline: " & path
    if text.len > 0:
      present.add path
      bytes.add (path, text)
  var reported: seq[(string, string)]
  for i in 0 ..< bytes.len:
    for j in i + 1 ..< bytes.len:
      if bytes[i][1] == bytes[j][1]:
        result.add bytes[i][0] & " and " & bytes[j][0] &
          " are the same image"
        reported.add (bytes[i][0], bytes[j][0])
  if present.len < 2:
    return
  let measured = baselinePixelDistances(present, result)
  if measured.isNil:
    return
  var pixelsOf: Table[string, int]
  for image in measured["images"].getElems:
    pixelsOf[image["path"].getStr] =
      image["width"].getInt * image["height"].getInt
  for pair in measured["pairs"].getElems:
    let left = pair["left"].getStr
    let right = pair["right"].getStr
    if (left, right) in reported:
      continue
    let different = pair["differentPixels"].getInt
    let pixels = pixelsOf.getOrDefault(left)
    if pixels > 0 and different.float <= MinDistinctPixelRatio * pixels.float:
      result.add left & " and " & right & " show the same thing: " &
        $different & " of " & $pixels & " pixels differ, no more than " &
        formatFloat(MinDistinctPixelRatio * 100, ffDecimal, 1) & "%"

const MissingSiblingDiagnostic = """
test_editor_release_gate requires the metacraft-web sibling repo to be
present at ../metacraft-web (relative to isonim). The release-gate
manifest in docs/contributors/editor-feature-matrix.json declares cross-repo test
files; without the sibling, the gate cannot verify the editor is
releaseable. Per the user's real-environment-tests rule, this is a
hard failure, not a skip. Clone the sibling via the workspace tooling
(e.g. `workspace init metacraft-web` or `repo sync`), then re-run.
"""

suite "IsoNim editor maturity gate":

  test "release_gate_prerequisites_present":
    if not dirExists("../metacraft-web"):
      echo MissingSiblingDiagnostic
    require dirExists("../metacraft-web")

  test "editor_quality_matrix_blocks_overclaimed_features":
    let doc = matrix()
    check doc["maturityGate"].getStr == "M45 Mature Dogfood Release Gate"
    check not doc.hasKey("releaseGate")
    check doc["status"].getStr == "mature_dogfood_release_gate"
    check doc.hasKey("matureReleaseGate")
    check doc["matureReleaseGate"]["milestone"].getStr == "M45"
    check doc["policy"]["headlessFirst"].getBool
    check doc["policy"]["playwrightRequiredForBrowserBehavior"].getBool
    check doc["policy"]["functionalRowsRequireAutomatedTests"].getBool
    check not doc["policy"]["mockOnlyFigmaGradeAllowed"].getBool
    check not doc["policy"]["placeholderFigmaGradeAllowed"].getBool
    check not doc["policy"]["weakTestsAllowedForFigmaGrade"].getBool
    check doc["policy"]["figmaGradeRequiresVisualAssertions"].getBool

    for status in MaturityStatuses:
      check status in stringItems(doc["statusValues"])
    check doc["statusValues"].getElems.len == MaturityStatuses.len
    for status in stringItems(doc["statusValues"]):
      check status in MaturityStatuses

    for heuristic in RequiredHeuristics:
      check doc["acceptanceHeuristics"].hasKey(heuristic)
      check doc["acceptanceHeuristics"][heuristic]["criteria"].getElems.len > 0

    var byId: Table[string, JsonNode]
    for row in doc["features"].getElems:
      byId[rowId(row)] = row

    for featureId in RequiredFeatureIds:
      check byId.hasKey(featureId)

    for row in doc["features"].getElems:
      let where = "features[" & rowId(row) & "]"
      check row["status"].getStr in MaturityStatuses
      check row["status"].getStr != "completed"
      check row["targetWorkflow"].getStr.len > 40
      check row["implementation"].getStr.len > 24
      check row.hasKey("knownLimitations")
      check row.hasKey("mockOnly")
      check row.hasKey("placeholderUi")
      check row.hasKey("browserBehavior")
      check row.hasKey("headlessTests")
      check row.hasKey("playwrightTests")
      check row.hasKey("playwrightRequired")
      checkFindings implementationReferenceFindings(where, row)

      if row["status"].getStr in ["functional", "figma_grade", "validated_in_metacraft"]:
        check not row["mockOnly"].getBool
        check row["headlessTests"].getElems.len > 0
        checkFindings namedTestFindings(where, row, "headlessTests")

      if row["playwrightRequired"].getBool or hasBrowserBehavior(row):
        check row["playwrightTests"].getElems.len > 0
        checkFindings namedTestFindings(where, row, "playwrightTests")
      else:
        check row.hasKey("playwrightReason")
        check row["playwrightReason"].getStr.len > 24

      checkFindings screenshotRecordFindings(where, row)
      checkFindings consumerCoverageFindings(where, row)
      checkFindings figmaGradeFindings(where, row)

  test "editor_quality_matrix_distinguishes_functional_from_figma_grade":
    let doc = matrix()
    var statusCounts = initTable[string, int]()

    for row in doc["features"].getElems:
      let status = row["status"].getStr
      statusCounts[status] = statusCounts.getOrDefault(status) + 1

      if row["placeholderUi"].getBool or
          row["screenshotVisualAssertions"]["assertions"].getElems.len == 0:
        check status notin ["figma_grade", "validated_in_metacraft"]

      if status == "functional":
        check row["headlessTests"].getElems.len > 0
        check row["implementation"].getStr.len > 24
        check row["knownLimitations"].getStr.len > 24

    check statusCounts.getOrDefault("functional") > 0
    check statusCounts.getOrDefault("prototype") == 0
    check statusCounts.getOrDefault("not_started") == 0
    check statusCounts.getOrDefault("figma_grade") == 0
    check statusCounts.getOrDefault("validated_in_metacraft") > 0

  test "mature_editor_release_gate_requires_figma_grade_core_features":
    let doc = matrix()
    let promoted = stringItems(doc["matureReleaseGate"][
      "promotedCoreFeatures"])
    var byId: Table[string, JsonNode]

    for row in doc["features"].getElems:
      byId[rowId(row)] = row
      check row["status"].getStr in [
        "functional",
        "figma_grade",
        "validated_in_metacraft"
      ]
      check not row["mockOnly"].getBool
      check not row["placeholderUi"].getBool
      check row["knownLimitations"].getStr.len > 40
      checkFindings implementationReferenceFindings(
        "features[" & rowId(row) & "]", row)

    for featureId in RequiredMatureCoreFeatureIds:
      check featureId in promoted
      check byId.hasKey(featureId)
      if byId.hasKey(featureId):
        let row = byId[featureId]
        let where = "features[" & featureId & "]"
        check row["status"].getStr == "validated_in_metacraft"
        check row["screenshotVisualAssertions"]["status"].getStr == "passing"
        check row["screenshotVisualAssertions"]["assertions"].getElems.len >= 2
        check row["screenshotVisualAssertions"].hasKey("evidence")
        check row["screenshotVisualAssertions"]["evidence"].getElems.len >= 2
        check row["consumerCoverage"]["isonimExample"]["status"].getStr ==
          "covered"
        check row["consumerCoverage"]["metacraftWeb"]["status"].getStr ==
          "covered"
        checkFindings namedTestFindings(where, row, "headlessTests")
        if row["playwrightRequired"].getBool or hasBrowserBehavior(row):
          checkFindings namedTestFindings(where, row, "playwrightTests")
        checkFindings evidenceListFindings(
          where & ".screenshotVisualAssertions.evidence",
          row["screenshotVisualAssertions"]["evidence"])

  test "m48_write_bridge_hardening_evidence_is_versioned_and_bounded":
    let doc = matrix()
    let protocol = readFile("docs/contributors/editor-write-bridge-protocol.md")
    check protocol.contains("isonim.write-bridge.v1")
    check protocol.contains("symlink-owned files")
    check protocol.contains("remote multi-user collaboration")

    var sourceSync: JsonNode
    for row in doc["features"].getElems:
      if row["id"].getStr == "source_sync":
        sourceSync = row
        break
    check not sourceSync.isNil
    check sourceSync["implementation"].getStr.contains("M48 versioned")
    check sourceSync["knownLimitations"].getStr.contains(
      "Remote multi-user collaboration")
    check stringItems(sourceSync["implementationReferences"]).contains(
      "docs/contributors/editor-write-bridge-protocol.md")

  test "m49_long_tail_property_matrix_is_honest_and_evidenced":
    let doc = matrix()
    var findings: seq[string]
    let guide = checkedText(
      "docs/contributors/editor-long-tail-property-evidence.md", findings)
    checkFindings findings
    check doc.hasKey("longTailPropertyEvidence")
    check guide.contains("M49 Long-Tail CSS and Property Evidence")

    let validStatuses = [
      "validated",
      "read_only",
      "browser_limited",
      "consumer_unvalidated",
      "unsupported"
    ]
    let requiredFamilies = [
      "typography",
      "color_and_background",
      "border_shadow_and_effects",
      "filters",
      "transforms_and_transitions",
      "grid_and_flex",
      "overflow_position_and_sizing",
      "responsive_variants",
      "pseudo_state_variants",
      "container_queries"
    ]
    for family in requiredFamilies:
      check guide.contains(family)

    for row in doc["longTailPropertyEvidence"].getElems:
      let status = row["status"].getStr
      let properties = stringItems(row["representativeProperties"])
      check status in validStatuses
      check row["family"].getStr in requiredFamilies
      check properties.len > 0
      check row["limitations"].getStr.len > 30
      check row["implementationReferences"].getElems.len > 0
      for item in row["implementationReferences"].getElems:
        check fileExists(item.getStr)

      if row["headlessValidation"].getBool:
        check properties.propertiesCovered(M49HeadlessProperties)
      if row["browserBehavior"].getBool:
        check properties.propertiesCovered(M49BrowserVisualProperties)
      if row["visualEvidence"].getBool:
        check properties.propertiesCovered(M49BrowserVisualProperties)
      if row["metacraftEvidence"].getStr == "covered":
        check properties.propertiesCovered(M49MetacraftCoveredProperties)

      if status == "validated":
        check row["headlessValidation"].getBool
        check row["browserBehavior"].getBool
        check row["visualEvidence"].getBool
        check row["sourceWrite"].getStr in ["writable", "token_or_schema"]
        check row["metacraftEvidence"].getStr == "covered"
        check properties.propertiesCovered(M49MetacraftCoveredProperties)
      else:
        check row["metacraftEvidence"].getStr != "covered" or
          row["sourceWrite"].getStr != "none"
      if row["family"].getStr == "pseudo_state_variants":
        check status in ["browser_limited", "read_only"]
        check row["sourceWrite"].getStr == "none"
        check not row["headlessValidation"].getBool
        check not row["browserBehavior"].getBool
        check not row["visualEvidence"].getBool
        check row["metacraftEvidence"].getStr == "not_covered"

    checkFindings namedTestFindings("long-tail property tests", %*{
      "headlessTests": [{
        "name": "long_tail_property_schema_and_source_plans",
        "file": "tests/test_editor_viewmodels.nim"
      }]
    }, "headlessTests")
    checkFindings namedTestFindings("long-tail property tests", %*{
      "playwrightTests": [{
        "name": "e2e_long_tail_css_property_visual_evidence",
        "file": "tests/browser/specs/editor-example.spec.ts"
      }, {
        "name": "metacraft_long_tail_properties_validate_real_components",
        "file": "tests/browser/specs/metacraft-web-editor.spec.ts"
      }]
    }, "playwrightTests")

  test "mature_editor_full_matrix_passes_in_example_and_metacraft":
    let doc = matrix()
    let commands = stringItems(doc["maturityGateCommands"])
    for command in RequiredCommands:
      check command in commands

    var findings: seq[string]
    let metacraftJust = checkedText("../metacraft-web/Justfile", findings)
    checkFindings findings
    check metacraftJust.contains("run-back-office-editor ")
    check metacraftJust.contains("run-back-office-editor-dev ")
    check metacraftJust.contains("run-back-office-editor-bridge-prod ")
    check metacraftJust.contains("run-back-office-editor-test-matrix:")

  test "m55_design_system_editing_gate_has_individual_evidence":
    let doc = matrix()
    check doc.hasKey("m55DesignSystemEditingGate")
    let gate = doc["m55DesignSystemEditingGate"]
    check gate["milestone"].getStr == "M55"
    check gate["releaseLabel"].getStr ==
      "end-to-end design-system editing quality gate"
    check gate["figmaWebflowGradeClaim"].getBool == false
    check gate["overclaimPolicy"]["requiresVisualEvidence"].getBool
    check gate["overclaimPolicy"]["requiresSourceWriteEvidence"].getBool
    check gate["overclaimPolicy"]["requiresConsumerEvidence"].getBool

    var byId: Table[string, JsonNode]
    for entry in gate["featureEvidence"].getElems:
      byId[entry["id"].getStr] = entry
      let where = "m55DesignSystemEditingGate.featureEvidence[" &
        entry["id"].getStr & "]"
      check entry["status"].getStr in [
        "functional",
        "validated_in_metacraft"
      ]
      check entry["claimLevel"].getStr == "functional"
      check not entry["figmaWebflowGradeClaim"].getBool
      check entry["limitations"].getStr.len > 50
      check entry["limitations"].getStr.contains("not")
      for key in [
        "headlessEvidence",
        "browserEvidence",
        "sourceWriteEvidence",
        "consumerEvidence",
        "visualEvidence"
      ]:
        checkFindings evidenceArrayFindings(where, entry, key)

    for featureId in RequiredM55EvidenceIds:
      check byId.hasKey(featureId)

    var visualById: Table[string, JsonNode]
    var seenVisualPaths: Table[string, bool]
    var visualBytesById: Table[string, string]
    for baseline in gate["visualBaselines"].getElems:
      let visualId = baseline["id"].getStr
      let snapshotFile = baseline["snapshotFile"].getStr
      visualById[visualId] = baseline
      checkFindings m55VisualBaselineFindings(
        "m55DesignSystemEditingGate.visualBaselines[" & visualId & "]",
        baseline)
      check not seenVisualPaths.hasKey(snapshotFile)
      seenVisualPaths[snapshotFile] = true
      visualBytesById[visualId] = readFile(snapshotFile)

    for visualId in RequiredM55VisualBaselines:
      check visualById.hasKey(visualId)

    for leftId, leftBytes in visualBytesById:
      check leftBytes.len > 0
      for rightId, rightBytes in visualBytesById:
        if leftId < rightId:
          check leftBytes != rightBytes

  test "every_visual_baseline_is_an_image_of_its_own":
    # The M55 check above compares the M55 baselines among themselves; the
    # M43 baselines the feature rows name are captured in the same visual
    # test, and two of them were once byte-identical to M55 ones (captured
    # back to back from one page state). Every baseline the matrix names is
    # compared with every other, by what it shows: the visual test's own
    # pixel comparison, so a second capture of one state is caught even
    # when its bytes differ.
    var paths: seq[string]
    collectSnapshotFiles(matrix(), paths)
    check paths.len >= RequiredM55VisualBaselines.len
    checkFindings sameStateBaselineFindings(paths)

  test "m55_gate_rejects_figma_webflow_overclaim_without_release_evidence":
    let doc = matrix()
    let gate = doc["m55DesignSystemEditingGate"]
    check gate["overclaimPolicy"]["blockedTerms"].getElems.len >= 2

    for entry in gate["featureEvidence"].getElems:
      let claimLevel = entry["claimLevel"].getStr
      if entry["figmaWebflowGradeClaim"].getBool or
          claimLevel in ["figma_grade", "webflow_grade",
            "validated_in_metacraft"]:
        check entry["visualEvidence"].getElems.len > 0
        check entry["sourceWriteEvidence"].getElems.len > 0
        check entry["consumerEvidence"].getElems.len > 0
        check entry["browserEvidence"].getElems.len > 0
      else:
        check claimLevel == "functional"
        check entry["limitations"].getStr.contains("Figma") or
          entry["limitations"].getStr.contains("Webflow") or
          entry["limitations"].getStr.contains("parity")

  test "no_weak_editor_quality_tests":
    let doc = matrix()
    var scanned: Table[string, bool]

    for row in doc["features"].getElems:
      for key in ["headlessTests", "playwrightTests"]:
        for entry in row[key].getElems:
          scanned[testFile(entry)] = true
    scanned["tests/test_editor_release_gate.nim"] = true

    var findings: seq[string]
    for path in scanned.keys:
      # A test file the matrix names that is not there is a finding, as in
      # the other checks, rather than an exception that ends the scan.
      let text = checkedText(path, findings)
      findings.add weakMarkerFindings(path, text)
    checkFindings findings

  test "weak_test_scan_and_baseline_checks_catch_their_plants":
    # Each marker form the scan must catch, planted in a file of the kind it
    # belongs to, and a near miss beside it that must not count. The plants
    # are built by concatenation so this file holds none of them and the
    # scan of this file above stays clean.
    let sk = "sk" & "ip"
    let caught = [
      ("plant.spec.ts", "xdes" & "cribe(\"suite\", () => {});"),
      ("plant.spec.ts", "test.describe" & ".fix" & "me(\"suite\", () => {});"),
      ("plant.mjs", "test(\"t\", { " & sk & ":true }, () => {});"),
      ("plant.mjs", "test(\"t\", { " & sk & ": \"later\" }, () => {});"),
      ("plant.mjs", "test(\"t\", {" & sk & " :process.env.CI}, () => {});"),
      ("plant.mjs", "test(\"t\", { " & "to" & "do: \"later\" }, () => {});"),
      ("plant.mjs", "test(\"t\", { timeout: 5, " & "on" & "ly: true }, () => {});"),
      ("plant.nim", "  test \"t\":\n    " & sk & "\n"),
      ("plant.nim", "  test \"t\":\n    " & sk & "  # not yet\n")]
    for (path, text) in caught:
      checkpoint path & ": " & text
      check weakMarkerFindings(path, text).len == 1
    let clean = [
      # Not starting a token: a longer name that ends in the marker.
      ("plant.spec.ts", "const subdes" & "cribe = 1; mydes" & "cribe(1);"),
      # A false option runs the test.
      ("plant.mjs", "test(\"t\", { " & sk & ": false, " & "on" & "ly:false }, () => {});"),
      # Not an option key: a longer key, a value, a type annotation.
      ("plant.mjs", "f({ " & sk & "Count: 1, mode: \"" & sk & "\" });"),
      ("plant.ts", "function f(a, b) { let " & sk & ": boolean = true; }"),
      # Nim: an identifier that merely holds the word, a named argument.
      ("plant.nim", "  let " & sk & "ped = 1\n  run(" & sk & " = true)\n"),
      # The option form in Nim is a type annotation, not an option.
      ("plant.nim", "proc f(" & sk & ": bool) = discard\n")]
    for (path, text) in clean:
      checkpoint path & ": " & text
      check weakMarkerFindings(path, text).len == 0

    # A missing file is a finding, not an exception.
    var missing: seq[string]
    check checkedText("tests/no-such-test-file.spec.ts", missing) == ""
    check missing == @["no such file: tests/no-such-test-file.spec.ts"]

    # Two baselines that show the same thing are a finding, whether their
    # bytes are equal or not; distinct ones are not. The images are drawn
    # here: a striped ground with a few marks, the same with five pixels
    # changed (a second capture of one state: other bytes, the same
    # picture), the same with a 60 x 40 panel added (another state), and
    # one of another size.
    proc drawn(width, height: int; panel = false;
               changed: openArray[(int, int)] = []): string =
      var image = PngImage(width: width, height: height,
                           pixels: newSeq[byte](width * height * 4))
      proc put(x, y: int; r, g, b: byte) =
        let at = (y * width + x) * 4
        image.pixels[at] = r
        image.pixels[at + 1] = g
        image.pixels[at + 2] = b
        image.pixels[at + 3] = 255
      for y in 0 ..< height:
        for x in 0 ..< width:
          let shade = byte(if (y div 10) mod 2 == 0: 245 else: 225)
          put(x, y, shade, shade, shade)
      for x in 20 ..< 120:
        put(x, 50, 30, 30, 30)
      if panel:
        for y in 20 ..< 60:
          for x in 130 ..< 190:
            put(x, y, 79, 70, 229)
      for (x, y) in changed:
        put(x, y, 20, 20, 20)
      let encoded = encodePng32(image)
      result = newString(encoded.len)
      for i, b in encoded:
        result[i] = char(b)
    let dir = createTempDir("isonim-gate-", "")
    try:
      let ground = drawn(200, 100)
      writeFile(dir / "a.png", ground)
      writeFile(dir / "b.png", ground)
      writeFile(dir / "near.png", drawn(200, 100,
        changed = [(5, 5), (150, 80), (90, 20), (199, 0), (0, 99)]))
      writeFile(dir / "panel.png", drawn(200, 100, panel = true))
      writeFile(dir / "tall.png", drawn(100, 200))
      check readFile(dir / "near.png") != ground
      check sameStateBaselineFindings(
        [dir / "a.png", dir / "panel.png", dir / "tall.png"]).len == 0
      check sameStateBaselineFindings(
        [dir / "a.png", dir / "b.png", dir / "panel.png"]) ==
        @[dir / "a.png" & " and " & dir / "b.png" & " are the same image"]
      let near = sameStateBaselineFindings(
        [dir / "a.png", dir / "near.png", dir / "panel.png"])
      checkpoint $near
      check near.len == 1
      check near.len == 1 and near[0].startsWith(
        dir / "a.png" & " and " & dir / "near.png" & " show the same thing: ")
      check sameStateBaselineFindings([dir / "gone.png"]) ==
        @["no such file: " & dir / "gone.png"]
      # A file that is not a PNG cannot be compared by its pixels: that is
      # a finding too, not a pass.
      writeFile(dir / "text.png", "not an image")
      let unreadable = sameStateBaselineFindings(
        [dir / "a.png", dir / "text.png"])
      checkpoint $unreadable
      check unreadable.len == 1 and
        unreadable[0].contains("not a PNG: " & dir / "text.png")
    finally:
      removeDir(dir)

  test "mature_editor_docs_are_actionable_for_new_consumers":
    var findings: seq[string]
    let guide = checkedText("docs/contributors/editor-dogfood-release.md",
      findings)
    let readme = checkedText("README.md", findings)
    let metacraftJust = checkedText("../metacraft-web/Justfile", findings)
    checkFindings findings

    for required in [
      "Add a design-system schema",
      "Add a token category",
      "Add a component variant",
      "Add a property editor",
      "Add a direct manipulation command",
      "Add an AI proposal scope",
      "New Consumer Project Checklist",
      "Required schema files",
      "Required source maps",
      "Required design-token mappings",
      "Required tests",
      "compact inspector, scope selector, impact panel",
      "run-back-office-editor-dev",
      "run-back-office-editor-test-matrix"
    ]:
      check guide.contains(required)

    check readme.contains("IsoNim Editor")
    check readme.contains("docs/contributors/editor-dogfood-release.md")
    check metacraftJust.contains("run-back-office-editor-test-matrix:")

  test "editor_framework_consumer_boundary_is_preserved":
    var findings: seq[string]
    let publicApi = checkedText("src/isonim/editor.nim", findings)
    let browserApi = checkedText("src/isonim/editor/browser.nim", findings)
    let browserImportTest = checkedText(
      "tests/test_editor_public_browser_imports.nim", findings)
    checkFindings findings

    check publicApi.contains("export types")
    check publicApi.contains("export viewmodels")
    check publicApi.contains("export workspace")
    check not publicApi.contains("examples/")
    check not publicApi.contains("demos/")
    check not browserApi.contains("examples/")
    check not browserApi.contains("demos/")

    check browserImportTest.contains("import isonim/editor")
    check browserImportTest.contains("import isonim/editor/browser")
    check not browserImportTest.contains("isonim/editor/browser_vector_adapter")
    check not browserImportTest.contains("isonim/editor/views/")
    check not browserImportTest.contains("isonim/editor/viewmodels")
    check not browserImportTest.contains("isonim/editor/types")

    for path in sourceFiles("src/isonim/editor"):
      if path.endsWith("src/isonim/editor/main.nim"):
        continue
      let text = readFile(path).toLowerAscii
      check not text.contains("metacraft-web")
      # The framework must not import or reference consumer code
      # (CodeTracer is a downstream consumer of IsoNim). Spec
      # citations to the ``codetracer-specs`` repo are an accepted
      # pattern across milestones — they document where to find the
      # canonical IsoNim Editor spec, not a coupling to the consumer.
      # Narrow the check to real coupling (imports, qualified refs)
      # while still allowing ``codetracer-specs/...`` in docstrings.
      check not text.contains("import codetracer")
      check not text.contains("import \"codetracer")
      check not text.contains("from codetracer")
      check not text.contains("include codetracer")
      # Reject any other ``codetracer`` mention that is not a
      # citation of the ``codetracer-specs`` spec repo.
      let withoutSpecCitations = text.replace("codetracer-specs", "")
      check not withoutSpecCitations.contains("codetracer")

    let metacraftFiles = [
      "../metacraft-web/apps/back-office/src/backoffice_editor/workspace.nim",
      "../metacraft-web/apps/back-office/src/backoffice_editor/main.nim",
      "../metacraft-web/apps/back-office/tests/test_backoffice_editor_workspace.nim"
    ]
    for path in metacraftFiles:
      check fileExists(path)
      let text = if fileExists(path): readFile(path) else: ""
      check not text.contains("isonim/editor/viewmodels")
      check not text.contains("isonim/editor/types")
      check not text.contains("isonim/editor/workspace")
      check not text.contains("isonim/editor/views/")
      check not text.contains("isonim/editor/browser_vector_adapter")

    let doc = matrix()
    let commands = stringItems(doc["maturityGateCommands"])
    for command in RequiredCommands:
      check command in commands
    check "isonim/editor" in stringItems(doc["policy"]["publicConsumerImports"])
    check "isonim/editor/browser" in stringItems(doc["policy"]["publicConsumerImports"])
