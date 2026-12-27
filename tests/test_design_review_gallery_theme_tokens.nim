## The design-review gallery overlay follows the editor's theme.
##
## The editor has a Light (default) and a Dark theme. Their colours are
## CSS custom properties (``--isonim-*``) that ``injectEditorStyles``
## (``src/isonim/editor/browser.nim``) sets once per ``data-theme``. The
## gallery overlay used to paint a fixed Studio Dark palette, so in the
## Light theme its drawer was a dark patch in a light editor, under a
## close chip that already followed the theme.
##
## These tests mount the production overlay under the MockRenderer,
## drive it through every state that paints its own colours (the grid
## with tiles of each status, a selected tile, the empty grid, the
## detail panel, compare mode, a dirty and a saved layout, the conflict
## dialog, the narrow toolbar and the full-tab view), and check that
##
## * every colour it writes, in a DSL style or a rewritten ``style``
##   attribute, is a ``var(--isonim-…)`` reference, with no fixed colour
##   outside a ``var()`` fallback;
## * every token it references is defined by BOTH theme blocks of
##   ``injectEditorStyles``, so each theme supplies a value for it; and
## * the colours its inline scripts set (the tile hover and the keyboard
##   focus ring, which the MockRenderer does not run) are theme tokens
##   too, read from the source.
##
## No mock beyond the MockRenderer the other gallery view tests use: the
## overlay's DSL output is the production code path, and the theme blocks
## are read from the production stylesheet source.

import std/[unittest, options, os, sets, strutils, tables]

import isonim/core/[signals, owner]
import isonim/testing/mock_dom
import isonim/editor/views/gallery_overlay

const
  RepoRoot = currentSourcePath().parentDir().parentDir()
  BrowserSource = staticRead(RepoRoot / "src/isonim/editor/browser.nim")
  GallerySource =
    staticRead(RepoRoot / "src/isonim/editor/views/gallery_overlay.nim")

proc themeBlock(source, selector: string): string =
  ## The body of the first CSS rule in ``source`` whose selector list
  ## ends with ``selector``, up to its closing brace.
  let at = source.find(selector & " {")
  doAssert at >= 0, "no theme block for " & selector
  let open = source.find('{', at)
  let close = source.find('}', open)
  source[open + 1 ..< close]

proc definedTokens(themeBody: string): HashSet[string] =
  for line in themeBody.splitLines:
    let t = line.strip
    if t.startsWith("--isonim-"):
      result.incl t[0 ..< t.find(':')]

proc isHexDigit(c: char): bool = c in HexDigits

proc fixedColours(text: string): seq[string] =
  ## Colour literals in ``text``: ``#rgb`` / ``#rrggbb`` / ``#rrggbbaa``
  ## and the ``rgb()`` / ``rgba()`` / ``hsl()`` / ``hsla()`` functions.
  var i = 0
  while i < text.len:
    if text[i] == '#':
      var j = i + 1
      while j < text.len and text[j].isHexDigit: inc j
      if j - i - 1 in [3, 4, 6, 8] and
          (j >= text.len or not (text[j].isAlphaNumeric or text[j] == '_')):
        result.add text[i ..< j]
      i = j
    else:
      inc i
  let lower = text.toLowerAscii
  for fn in ["rgb(", "rgba(", "hsl(", "hsla("]:
    if fn in lower:
      result.add fn

proc stripThemeVars(value: string; used: var HashSet[string]): string =
  ## ``value`` with every ``var(--isonim-name[, fallback])`` removed, the
  ## token names collected into ``used``. The fallback is skipped with
  ## its nested parentheses (``rgba(...)`` fallbacks).
  var i = 0
  while i < value.len:
    if value.continuesWith("var(--isonim-", i):
      var j = i + "var(".len
      var name = ""
      while j < value.len and value[j] notin {',', ')', ' '}:
        name.add value[j]
        inc j
      used.incl name
      var depth = 1
      while j < value.len and depth > 0:
        if value[j] == '(': inc depth
        elif value[j] == ')': dec depth
        inc j
      i = j
    else:
      result.add value[i]
      inc i

type Scan = object
  used: HashSet[string]
  findings: seq[string]

proc scanTree(node: MockNode; scan: var Scan; state: string) =
  if node == nil: return
  var values: seq[(string, string)]
  for prop, value in node.styles:
    values.add (prop, value)
  if node.attributes.hasKey("style"):
    values.add ("style", node.attributes["style"])
  for (prop, value) in values:
    let rest = stripThemeVars(value, scan.used)
    for colour in fixedColours(rest):
      scan.findings.add state & ": <" & node.tag & "> " & prop & " = " &
        value & " carries the fixed colour " & colour
  for child in node.children:
    scanTree(child, scan, state)

proc findByAttr(node: MockNode; key, value: string): MockNode =
  if node == nil: return nil
  if node.attributes.getOrDefault(key) == value:
    return node
  for child in node.children:
    let hit = findByAttr(child, key, value)
    if hit != nil: return hit
  nil

proc mkTile(captureId, previewId, status: string; score = none[float]();
            scoreStatus = ""; defects: seq[GalleryDefect] = @[]): GalleryTile =
  GalleryTile(
    captureId: captureId,
    runId: "run-" & captureId,
    previewId: previewId,
    score: score,
    status: status,
    pngUrl: "/api/design-review/get-capture-png?id=" & captureId,
    width: 320, height: 568,
    scoreStatus: scoreStatus,
    scoreBreakdown: @[GalleryScoreDimension(name: "chrome", score: 7.0)],
    defects: defects)

suite "gallery overlay theme":

  test "the light and dark theme blocks define the same tokens":
    # The gallery's colours are only as themed as the stylesheet: a token
    # one theme lacks would resolve to its Light fallback in both.
    let light = definedTokens(themeBlock(BrowserSource, "[data-theme=\"light\"]"))
    let dark = definedTokens(themeBlock(BrowserSource, "[data-theme=\"dark\"]"))
    check light.len > 20
    check light == dark

  test "every colour the overlay paints is a theme token":
    let light = definedTokens(themeBlock(BrowserSource, "[data-theme=\"light\"]"))
    let dark = definedTokens(themeBlock(BrowserSource, "[data-theme=\"dark\"]"))
    var scan: Scan
    createRoot do (dispose: proc()):
      let vm = createGalleryVM("render.task-app")
      let narrow = createSignal(false)
      let r = MockRenderer()
      let parent = createElement(r, "div")
      mountGalleryOverlay[MockRenderer, MockNode](r, parent, vm,
                                                  narrow = narrow)
      let root = parent.children[0]

      # The empty grid paints its own heading and subtitle.
      scanTree(root, scan, "empty grid")
      check findByAttr(root, "data-design-review-gallery-empty", "true") != nil

      # Tiles in every status colour, one with a scored review report.
      vm.tiles.val = @[
        mkTile("cap-ok", "p/a", "complete", some(8.5), "ok"),
        mkTile("cap-warn", "p/a", "pending", some(5.0), "warn",
               @[GalleryDefect(id: "d1", summary: "Clipped label",
                               severity: "warn")]),
        mkTile("cap-fail", "p/b", "capture_failed", some(2.0), "fail",
               @[GalleryDefect(id: "d2", summary: "Blank frame",
                               severity: "fail")])]
      scanTree(root, scan, "grid")

      # A selected tile rewrites its ``style`` with the selection ring.
      vm.multiSelect("cap-ok")
      scanTree(root, scan, "one selected")
      let selected = findByAttr(root, "data-design-review-gallery-tile",
                                "cap-ok")
      require selected != nil
      check "var(--isonim-accent" in selected.attributes["style"]

      # The detail panel, with its score rows and defects.
      vm.openDetail("cap-warn")
      scanTree(root, scan, "detail")
      vm.closeDetail()

      # Compare mode, two columns and the divider between them.
      vm.multiSelect("cap-fail")
      vm.compareSideBySide()
      check vm.mode.val == gmCompare
      scanTree(root, scan, "compare")
      vm.clearCompare()
      vm.mode.val = gmGrid

      # A dirty layout shows the Save chip; saving shows "Saved".
      vm.registerDragMove("cap-fail", 0, 0)
      scanTree(root, scan, "dirty")
      vm.markSaved("layout-1", 1)
      scanTree(root, scan, "saved")

      # The conflict dialog.
      vm.markConflict("layout-1", "{}")
      scanTree(root, scan, "conflict")
      vm.dismissConflict()

      # The narrow (drawer) toolbar rewrites the chip strip's style.
      narrow.val = true
      scanTree(root, scan, "narrow")
      narrow.val = false

      # The full-tab view and its back chip.
      vm.openFullTab("cap-ok")
      scanTree(root, scan, "full tab")

      # The surfaces the review named, positively: the overlay's ground,
      # border and text, and a tile's ground.
      check root.styles["background-color"] ==
        "var(--isonim-bg-base, #F7F5F0)"
      check root.styles["border"] ==
        "1px solid var(--isonim-border-strong, #D5CFC5)"
      check root.styles["color"] == "var(--isonim-text-primary, #1D1C1A)"
      let tile = findByAttr(root, "data-design-review-gallery-tile", "cap-warn")
      require tile != nil
      check tile.styles["background-color"] ==
        "var(--isonim-bg-card, #FCFBF8)"
      dispose()

    for finding in scan.findings:
      checkpoint finding
    check scan.findings.len == 0
    check scan.used.len > 10
    for token in scan.used:
      checkpoint token
      check token in light
      check token in dark

  test "the overlay's scripts set theme tokens, not fixed colours":
    # The tile hover and the keyboard focus ring are written by scripts
    # the overlay emits, which the MockRenderer does not run: check their
    # colours in the source. Comment lines are skipped; any colour left
    # in code must be a ``var(--isonim-…)`` fallback.
    var used: HashSet[string]
    var findings: seq[string]
    var lineNo = 0
    for line in GallerySource.splitLines:
      inc lineNo
      if line.strip.startsWith("#"):
        continue
      for colour in fixedColours(stripThemeVars(line, used)):
        findings.add "gallery_overlay.nim:" & $lineNo & ": " & colour
    for finding in findings:
      checkpoint finding
    check findings.len == 0
    let dark = definedTokens(themeBlock(BrowserSource, "[data-theme=\"dark\"]"))
    for token in used:
      checkpoint token
      check token in dark
