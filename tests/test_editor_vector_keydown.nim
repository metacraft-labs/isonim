## Vector editor ``role="button"`` controls activate on Enter and Space only.
##
## MockRenderer stands in for the DOM. The production view
## (``renderVectorEditor``) installs the keydown handlers; this test
## dispatches a keydown carrying ``KeyboardEvent.key`` and reads the
## ViewModel those handlers mutate. A no-argument keydown callback
## treats Tab and the arrow keys as activation, which is what this
## suite refuses.

import std/[options, tables, unittest]
import isonim/core/[signals, computation, owner]
import isonim/testing/mock_dom
import isonim/editor/viewmodels
import isonim/editor/types
import isonim/editor/views/vector_editor

proc findByAttr(node: MockNode; name, value: string): MockNode =
  if node.kind == mnkElement and name in node.attributes and
      node.attributes[name] == value:
    return node
  for child in node.children:
    let found = findByAttr(child, name, value)
    if found != nil:
      return found

proc press(node: MockNode; key: string): MockEvent =
  ## Dispatch keydown with an explicit key. ``fireEvent`` would
  ## synthesise an event whose key is empty, which cannot tell Tab
  ## from Enter.
  result = MockEvent(`type`: "keydown", key: key, target: node,
    currentTarget: node)
  fireEventWith(node, "keydown", result)

proc seedVectorUsages(usages: int; symbolName: string): seq[StoryGroup] =
  ## One vector symbol and ``usages`` pages that reference it, so the
  ## usage carousel (more than three usages) actually mounts.
  result.add StoryGroup(
    name: "Vector Symbols", kind: skVectorSymbol, expanded: true,
    description: "SVG icons",
    items: @[
      StoryItem(name: symbolName, description: "test symbol",
        kind: skVectorSymbol, group: "Vector Symbols")])
  var pageItems: seq[StoryItem]
  for i in 0 ..< usages:
    pageItems.add StoryItem(
      name: "Usage Page " & $(i + 1),
      description: "Page that references the symbol",
      kind: skPage, group: "Pages",
      usesVectorSymbols: @[symbolName])
  result.add StoryGroup(
    name: "Pages", kind: skPage, expanded: true,
    description: "Usage pages",
    items: pageItems)

suite "vector editor button keys":
  test "only Enter and Space activate role=button controls, and cancel the key":
    ## The carousel next button, a carousel dot, the grid and snap
    ## toggles, a tool button and the back button are ``role="button"``.
    ## Tab, an arrow key, Escape, Shift or a letter must leave the editor
    ## where it was, and must not cancel the key's default. Enter and
    ## Space each run the control and cancel the default.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      const symbolName = "CarouselSymbol"
      vm.sidebar.groups.val = seedVectorUsages(5, symbolName)
      let story = StoryRef(group: "Vector Symbols", name: symbolName,
        kind: skVectorSymbol, index: 0)
      check vm.openVectorEditor(story)
      check vm.activeView.val == evVectorEditor
      check vm.vectorEditorUsageIndex.val == 0
      check vm.vectorEditor.showGrid.val == true
      check vm.vectorEditor.snapToGrid.val == true
      check vm.vectorEditor.activeTool.val == vtSelect

      let view = renderVectorEditor[MockRenderer, MockNode](r, vm)
      let nextBtn = findByAttr(view, "data-vector-usage-next", "true")
      let prevBtn = findByAttr(view, "data-vector-usage-prev", "true")
      let dot = findByAttr(view, "data-vector-usage-dot", "3")
      let grid = findByAttr(view, "aria-label", "Toggle vector grid")
      let snap = findByAttr(view, "aria-label", "Toggle vector snap")
      let tool = findByAttr(view, "aria-label", "Select Pen vector tool")
      let back = findByAttr(view, "data-vector-editor-back", "true")
      check nextBtn != nil
      check prevBtn != nil
      check dot != nil
      check grid != nil
      check snap != nil
      check tool != nil
      check back != nil
      check dot.attributes.getOrDefault("role") == "button"

      proc expectUntouched() =
        ## One inert key must not move any of these. Checking only
        ## after the whole loop would hide a toggle that flipped twice.
        check vm.vectorEditorUsageIndex.val == 0
        check vm.vectorEditor.showGrid.val == true
        check vm.vectorEditor.snapToGrid.val == true
        check vm.vectorEditor.activeTool.val == vtSelect
        check vm.activeView.val == evVectorEditor
        check vm.vectorEditorTarget.val.isSome
      for node in [nextBtn, prevBtn, dot, grid, snap, tool, back]:
        for key in ["Tab", "ArrowLeft", "ArrowRight", "Escape", "Shift", "a"]:
          let ev = press(node, key)
          check ev.defaultPrevented == false
          expectUntouched()

      let enterNext = press(nextBtn, "Enter")
      check enterNext.defaultPrevented == true
      check vm.vectorEditorUsageIndex.val == 1
      let spaceNext = press(nextBtn, " ")
      check spaceNext.defaultPrevented == true
      check vm.vectorEditorUsageIndex.val == 2

      let enterPrev = press(prevBtn, "Enter")
      check enterPrev.defaultPrevented == true
      check vm.vectorEditorUsageIndex.val == 1
      let spacePrev = press(prevBtn, " ")
      check spacePrev.defaultPrevented == true
      check vm.vectorEditorUsageIndex.val == 0

      # The carousel rebuilds its dots when the index moves, so the
      # activation keys are sent to the dot that is on screen then.
      proc dotAt(index: int): MockNode =
        result = findByAttr(view, "data-vector-usage-dot", $index)
        check result != nil
      let dotEnter = dotAt(3)
      let evDotEnter = press(dotEnter, "Enter")
      check evDotEnter.defaultPrevented == true
      check vm.vectorEditorUsageIndex.val == 3
      vm.vectorEditorUsageIndex.val = 1
      let dotSpace = dotAt(3)
      let evDotSpace = press(dotSpace, " ")
      check evDotSpace.defaultPrevented == true
      check vm.vectorEditorUsageIndex.val == 3

      let evGridEnter = press(grid, "Enter")
      check evGridEnter.defaultPrevented == true
      check vm.vectorEditor.showGrid.val == false
      let evGridSpace = press(grid, " ")
      check evGridSpace.defaultPrevented == true
      check vm.vectorEditor.showGrid.val == true

      let evSnapEnter = press(snap, "Enter")
      check evSnapEnter.defaultPrevented == true
      check vm.vectorEditor.snapToGrid.val == false
      let evSnapSpace = press(snap, " ")
      check evSnapSpace.defaultPrevented == true
      check vm.vectorEditor.snapToGrid.val == true

      let evToolEnter = press(tool, "Enter")
      check evToolEnter.defaultPrevented == true
      check vm.vectorEditor.activeTool.val == vtPen
      vm.setVectorTool(vtSelect)
      check vm.vectorEditor.activeTool.val == vtSelect
      let evToolSpace = press(tool, " ")
      check evToolSpace.defaultPrevented == true
      check vm.vectorEditor.activeTool.val == vtPen

      let evBackEnter = press(back, "Enter")
      check evBackEnter.defaultPrevented == true
      check vm.activeView.val == evStoryboard
      check vm.vectorEditorTarget.val.isNone
      check vm.openVectorEditor(story)
      check vm.activeView.val == evVectorEditor
      let evBackSpace = press(back, " ")
      check evBackSpace.defaultPrevented == true
      check vm.activeView.val == evStoryboard
      check vm.vectorEditorTarget.val.isNone
      dispose()
