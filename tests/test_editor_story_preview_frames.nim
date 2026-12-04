## The selected story's preview frames: one list, and it names the frames the
## views actually mount.
##
## The Layers producer (`installSceneGraphReader`, views/shell.nim) and the
## control host's preview capture (control_browser.nim) read only the iframes
## matched by `selectedStoryPreviewFrameSelector`. If a view renamed the
## attribute it stamps on its preview iframe, or a reader went back to a
## literal selector of its own, nothing would fail to compile: the panel would
## just go empty for that view, or the two readers would disagree. This file
## checks the three facts that keep them in step:
##
## - the selector is built from `selectedStoryPreviewFrameAttributes`, one
##   `iframe[<attribute>]` per entry, and nothing else;
## - each attribute is stamped by the view that owns that preview frame;
## - neither reader carries its own copy of the frame list, and the storyboard
##   flow card's thumbnail attribute is not in it.
##
## No mocks: the checks read the module's constants and the source text of
## the views and readers (`staticRead`). The emitted JavaScript in shell.nim
## and control_browser.nim cannot be exercised from a C test; the packaged
## editor's browser test `e2e_layers_panel_walks_only_the_selected_story_preview`
## (tests/browser/specs/editor-example.spec.ts) covers the walk itself.
import std/[strutils, unittest]
import isonim/editor/preview_identity

const
  componentDetailSource = staticRead("../src/isonim/editor/views/component_detail.nim")
  componentEditSource = staticRead("../src/isonim/editor/views/component_edit.nim")
  pagePreviewSource = staticRead("../src/isonim/editor/views/page_preview.nim")
  foundationsPageSource = staticRead("../src/isonim/editor/views/foundations_page.nim")
  storyboardSource = staticRead("../src/isonim/editor/views/storyboard.nim")
  shellSource = staticRead("../src/isonim/editor/views/shell.nim")
  controlBrowserSource = staticRead("../src/isonim/editor/control_browser.nim")

proc stampsOnIframe(source, attribute: string): bool =
  ## Whether `source` has the DSL spelling of `attribute = "true"` among the
  ## arguments of an `iframe(...)` call. The views write each iframe's
  ## arguments one per line right after `iframe(`, so the stamp has to sit
  ## within a few lines of the nearest `iframe(` before it.
  let stamp = "`" & attribute & "` = \"true\""
  var cursor = 0
  while true:
    let at = source.find(stamp, cursor)
    if at < 0: return false
    let opened = source.rfind("iframe(", last = at)
    if opened >= 0 and source[opened ..< at].count('\n') <= 8:
      return true
    cursor = at + stamp.len

suite "selected story preview frames":
  test "the selector lists exactly the declared attributes":
    var expected: seq[string]
    for attribute in selectedStoryPreviewFrameAttributes:
      expected.add "iframe[" & attribute & "]"
    check selectedStoryPreviewFrameSelector == expected.join(",")
    check selectedStoryPreviewFrameAttributes.len == 4

  test "each attribute is stamped by the view that owns that frame":
    check stampsOnIframe(componentDetailSource, "data-component-project-frame")
    check stampsOnIframe(componentEditSource, "data-component-edit-frame")
    check stampsOnIframe(pagePreviewSource, "data-page-project-frame")
    check stampsOnIframe(foundationsPageSource, "data-foundation-project-frame")

  test "a flow card thumbnail is not a selected story frame":
    check stampsOnIframe(storyboardSource, "data-flow-mini-preview")
    check "data-flow-mini-preview" notin selectedStoryPreviewFrameAttributes
    check "data-flow-mini-preview" notin selectedStoryPreviewFrameSelector

  test "both readers use the shared selector, not a copy of it":
    for source in [shellSource, controlBrowserSource]:
      check "selectedStoryPreviewFrameSelector" in source
      for attribute in selectedStoryPreviewFrameAttributes:
        check ("iframe[" & attribute & "]") notin source
