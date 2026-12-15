## The user guide's "Control flow" section (`docs/users/content/guide/dsl.md`)
## against what the client-mode `ui(r)` DSL does.
##
## In client mode `processIfStmt`, `processForStmt` and `processCaseStmt` in
## `src/isonim/dsl/ui.nim` emit plain `if` / `for` / `case` statements: the
## structure is built once, when the block runs, and only attribute values
## and `text` arguments are wrapped in `createRenderEffect`. A list or a
## conditional that follows a signal is written with `forEachKeyed` /
## `indexEach` / `show` (`src/isonim/dsl/components.nim`).
##
## The guide used to present `if items.val.len == 0: ... else: for item in
## items.val: li: text item` as if it updated, and that example did not
## compile inside a proc (the `text` effect captured the `lent` loop
## variable). This test holds the section to the behaviour:
##
## 1. the behaviour itself: a `for`/`if` over a signal inside `ui(r)` is
##    built once (so the guide must say so);
## 2. the section says so, names the three reactive components, and none of
##    its examples reads a signal in an `if`/`for`/`case` header;
## 3. the section's `nim runnable` examples are written inside a proc, and,
##    compiled together with a driver that instantiates them over
##    `MockRenderer`, build and update exactly as the section describes.
##
## C only: (3) shells out to the `nim` that runs this test.

import std/[unittest, os, osproc, strutils]
import isonim/core/[signals, computation, owner]
import isonim/dsl/ui
import isonim/testing/mock_dom

const
  testsDir = currentSourcePath().parentDir()
  repoRoot = testsDir.parentDir()
  guidePath = repoRoot / "docs" / "users" / "content" / "guide" / "dsl.md"
  sectionHeading = "## Control flow"
  nimExe = getCurrentCompilerExe()

proc controlFlowSection(): string =
  ## The text of the guide's "Control flow" section, up to the next `## `.
  let md = readFile(guidePath)
  let start = md.find("\n" & sectionHeading & "\n")
  doAssert start >= 0, guidePath & ": no '" & sectionHeading & "' section"
  let body = start + 1 + sectionHeading.len
  let stop = md.find("\n## ", body)
  result = if stop < 0: md[body .. ^1] else: md[body ..< stop]

type Fence = object
  info: string ## The text after the opening backticks (`nim runnable`).
  code: string

proc fences(section: string): seq[Fence] =
  var inFence = false
  var current: Fence
  for line in section.splitLines():
    if line.startsWith("```"):
      if inFence:
        result.add current
        inFence = false
      else:
        current = Fence(info: line[3 .. ^1].strip(), code: "")
        inFence = true
    elif inFence:
      current.code.add line & "\n"

const driver = """

# ---- driver appended by tests/test_dsl_guide_control_flow.nim ----
import isonim/core/[signals, computation, owner]
import isonim/testing/mock_dom

createRoot(proc(dispose: proc()) =
  let r = MockRenderer()

  # The static example: `if` and `for` over plain values, inside a proc.
  let full = navMenu[MockRenderer, MockNode](r, false)
  doAssert full.tag == "ul", full.tag
  doAssert full.children.len == 4, $full.children.len
  doAssert full.textContent == "HomeSection 1Section 2Section 3",
    full.textContent
  let compact = navMenu[MockRenderer, MockNode](r, true)
  doAssert compact.children.len == 3, $compact.children.len
  doAssert compact.textContent == "Section 1Section 2Section 3",
    compact.textContent

  # The reactive example, driven as the section's prose describes it.
  let items = createSignal(@["a"])
  let view = itemList[MockRenderer, MockNode](r,
    proc(): seq[string] = items.val)
  doAssert view.tag == "div", view.tag
  doAssert view.children.len == 1 and view.children[0].tag == "ul"
  doAssert view.children[0].children.len == 1
  doAssert view.textContent == "a", view.textContent

  items.val = @["a", "b", "c"]
  doAssert view.children.len == 1 and view.children[0].tag == "ul"
  doAssert view.children[0].children.len == 3,
    $view.children[0].children.len
  for li in view.children[0].children:
    doAssert li.tag == "li", li.tag
  doAssert view.textContent == "abc", view.textContent

  items.val = @[]
  doAssert view.children.len == 1, $view.children.len
  doAssert view.children[0].tag == "span", view.children[0].tag
  doAssert view.textContent == "Nothing yet", view.textContent

  items.val = @["x", "y"]
  doAssert view.children.len == 1 and view.children[0].tag == "ul"
  doAssert view.textContent == "xy", view.textContent
  dispose()
)
echo "guide control flow examples: ok"
"""

suite "DSL guide, Control flow":
  test "a for/if over a signal inside ui(r) is built once":
    # The guide's former example, with the loop variable copied so that it
    # compiles at all. It pins the behaviour the section has to describe.
    var root: MockNode
    let items = createSignal(@["a"])
    createRoot(proc(dispose: proc()) =
      let r = MockRenderer()
      root = ui(r):
        tdiv:
          if items.val.len == 0:
            span: text "Nothing yet"
          else:
            for item0 in items.val:
              let item = item0
              li: text item
    )
    check root.children.len == 1
    items.val = @["a", "b", "c"]
    check root.children.len == 1
    items.val = @[]
    check root.children.len == 1
    check root.children[0].tag == "li"

  test "the section says if/for/case are evaluated once and names the reactive components":
    let section = controlFlowSection()
    let prose = section.toLowerAscii()
    check "evaluated **once**" in prose
    check "not wrapped in a `createrendereffect`" in prose
    for component in ["`forEachKeyed`", "`indexEach`", "`show`"]:
      checkpoint component
      check component in section

  test "no example in the section reads a signal in an if/for/case header":
    for fence in fences(controlFlowSection()):
      for line in fence.code.splitLines():
        let s = line.strip()
        if s.startsWith("if ") or s.startsWith("elif ") or
            s.startsWith("for ") or s.startsWith("case "):
          checkpoint line
          check ".val" notin s

  test "the section's runnable examples compile inside a proc and behave as described":
    var code = ""
    var runnable = 0
    for fence in fences(controlFlowSection()):
      if fence.info != "nim runnable":
        continue
      inc runnable
      checkpoint fence.code
      # Written inside a proc: the `ui(r)` call is indented under one.
      check "\nproc " in "\n" & fence.code
      var indentedUi = false
      for line in fence.code.splitLines():
        if line.startsWith("  ") and "ui(r)" in line:
          indentedUi = true
      check indentedUi
      code.add fence.code & "\n"
    check runnable >= 2
    if runnable >= 2:
      # Written next to this test, so that `tests/config.nims` gives it the
      # same search paths; the nimcache and binary go to a scratch directory.
      let tag = $getCurrentProcessId()
      let scratch = getTempDir() / ("isonim_guide_control_flow_" & tag)
      let src = testsDir / ("tguide_control_flow_" & tag & ".nim")
      createDir(scratch)
      writeFile(src, code & driver)
      try:
        let cmd = quoteShell(nimExe) & " c -r --hints:off" &
          " --nimcache:" & quoteShell(scratch / "nimcache") &
          " --out:" & quoteShell(scratch / "driver") &
          " " & quoteShell(src) & " 2>&1"
        let (output, exitCode) = execCmdEx(cmd, workingDir = repoRoot)
        checkpoint output
        check exitCode == 0
        check "guide control flow examples: ok" in output
      finally:
        removeFile(src)
        removeDir(scratch)
