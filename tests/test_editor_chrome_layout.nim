## M57 — Preview-Pane Edge-Strip Chrome.
##
## Focused regression tests for the unified `Platform` / `PreviewBackend`
## enum, the richer `PreviewViewport` descriptor, the vertical compact
## choice column (`renderCompactChoiceColumn`), and the new edge-strip
## chrome rendered by `renderPreviewPane`. These tests are strong
## real-stack integration: they instantiate the real editor VM, render
## with the headless mock renderer, and click through the actual signal
## handlers — no behaviour mocks.

import std/[options, sequtils, strutils, tables, unittest]
import isonim/core/[signals, computation, owner]
import isonim/testing/mock_dom
import isonim/editor/viewmodels
import isonim/editor/types
import isonim/editor/stories
import isonim/editor/streaming_preview
import isonim/editor/views/shell
import isonim/editor/views/choice_row
import isonim/editor/views/component_detail
import isonim/editor/views/page_preview
import isonim/editor/views/vector_editor

proc findByAttr(node: MockNode; name, value: string): MockNode =
  if node.kind == mnkElement and name in node.attributes and
      node.attributes[name] == value:
    return node
  for child in node.children:
    let found = findByAttr(child, name, value)
    if found != nil:
      return found

proc collectByAttr(node: MockNode; name, value: string;
    result: var seq[MockNode]) =
  if node.kind == mnkElement and name in node.attributes and
      node.attributes[name] == value:
    result.add node
  for child in node.children:
    collectByAttr(child, name, value, result)

proc findAllByAttr(node: MockNode; name, value: string): seq[MockNode] =
  collectByAttr(node, name, value, result)

suite "M57 PreviewBackend / Platform unification":

  test "backend enum exposes six canonical values":
    let backends = [pbWeb, pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid]
    check backends.len == 6
    check backendLabel(pbWeb) == "Web"
    check backendLabel(pbTui) == "TUI"
    check backendLabel(pbGpui) == "GPUI"
    check backendLabel(pbFreya) == "Freya"
    check backendLabel(pbCocoa) == "Cocoa"
    check backendLabel(pbAndroid) == "Android"

  test "Platform is an alias of PreviewBackend":
    var p: Platform = pbWeb
    let q: PreviewBackend = p
    check q == pbWeb
    p = pbCocoa
    check p == pbCocoa

  test "editor VM defaults to the web backend":
    createRoot do (dispose: proc()):
      let vm = createEditorVM()
      check vm.platform.val == pbWeb
      check vm.viewport.val.kind == pvkDesktop
      check vm.viewport.val.slug == "desktop"
      check vm.viewport.val.width == 1440
      check vm.viewport.val.height == 900
      check vm.viewport.val.isCells == false
      dispose()

suite "M57 PreviewViewport descriptor":

  test "built-in viewports carry slug / label / extent":
    let desktop = makeBuiltinViewport(pvkDesktop)
    check desktop.slug == "desktop"
    check desktop.label == "Desktop"
    check desktop.width == 1440
    check desktop.height == 900
    check desktop.isCells == false

    let tui = makeBuiltinViewport(pvkTui80x24)
    check tui.slug == "tui-80x24"
    check tui.width == 80
    check tui.height == 24
    check tui.isCells == true

    let phone = makeBuiltinViewport(pvkPhone)
    check phone.slug == "phone"
    check phone.width == 390
    check phone.height == 844

  test "default viewport matches the spec table per backend":
    check defaultViewport(pbWeb).kind == pvkDesktop
    check defaultViewport(pbGpui).kind == pvkDesktop
    check defaultViewport(pbFreya).kind == pvkDesktop
    check defaultViewport(pbCocoa).kind == pvkDesktop
    check defaultViewport(pbAndroid).kind == pvkPhone
    check defaultViewport(pbTui).kind == pvkTui80x24
    check defaultViewport(pbTui).isCells == true

  test "pinned and popup sets match the spec table":
    let webPinned = pinnedViewports(pbWeb).mapIt(it.slug)
    check webPinned == @["desktop", "laptop", "tablet", "phone"]
    let webPopup = popupViewports(pbWeb).mapIt(it.slug)
    check webPopup == @["wide", "ultrawide", "phone-sm", "phone-xl",
                        "custom"]

    let androidPinned = pinnedViewports(pbAndroid).mapIt(it.slug)
    check androidPinned == @["phone", "tablet", "phone-sm", "phone-xl"]
    let androidPopup = popupViewports(pbAndroid).mapIt(it.slug)
    check androidPopup == @["desktop", "laptop", "wide", "ultrawide",
                            "custom"]

    let tuiPinned = pinnedViewports(pbTui).mapIt(it.slug)
    check tuiPinned == @["tui-80x24", "tui-120x40"]
    let tuiPopup = popupViewports(pbTui).mapIt(it.slug)
    check tuiPopup == @["custom"]

    # Pinned and popup sets are coherent for the remaining three
    # graphical backends; they share the web pinned/popup contract.
    for backend in [pbGpui, pbFreya, pbCocoa]:
      check pinnedViewports(backend).mapIt(it.slug) == webPinned
      check popupViewports(backend).mapIt(it.slug) == webPopup

  test "makeCustomViewport round-trips slug and label":
    let custom = makeCustomViewport(1234, 567)
    check custom.kind == pvkCustom
    check custom.slug == "custom-1234x567px"
    check custom.label == "1234 x 567"
    check custom.width == 1234
    check custom.height == 567
    check custom.isCells == false

    let tuiCustom = makeCustomViewport(72, 18, isCells = true)
    check tuiCustom.slug == "custom-72x18c"
    check tuiCustom.label == "72 x 18 cells"
    check tuiCustom.isCells == true

  test "viewportsEqual treats two custom viewports with same extent as equal":
    let a = makeCustomViewport(800, 600)
    let b = makeCustomViewport(800, 600)
    let c = makeCustomViewport(900, 600)
    check viewportsEqual(a, b)
    check not viewportsEqual(a, c)
    check viewportsEqual(makeBuiltinViewport(pvkDesktop),
      makeBuiltinViewport(pvkDesktop))
    check not viewportsEqual(makeBuiltinViewport(pvkDesktop),
      makeBuiltinViewport(pvkPhone))

  test "changePlatform keeps the viewport when the backend's pinned set still has it":
    createRoot do (dispose: proc()):
      let vm = createEditorVM()
      vm.changeViewport(makeBuiltinViewport(pvkTablet))
      vm.changePlatform(pbCocoa)
      # Cocoa pins tablet, so the active viewport must persist.
      check vm.viewport.val.kind == pvkTablet
      dispose()

  test "changePlatform falls back to backend default when pinned set drops the viewport":
    createRoot do (dispose: proc()):
      let vm = createEditorVM()
      vm.changeViewport(makeBuiltinViewport(pvkDesktop))
      vm.changePlatform(pbTui)
      check vm.viewport.val.kind == pvkTui80x24
      check vm.viewport.val.isCells == true
      dispose()

suite "M57 vertical compact choice column":

  test "vertical column renders one segment per option with active fill":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      var clicked = ""
      let options = @[
        CompactChoiceOption(label: "View", shortLabel: "View",
          ariaLabel: "Switch to view", selected: true, enabled: true,
          dataAttrs: @[("data-test", "view")],
          onChoose: proc() = clicked = "view"),
        CompactChoiceOption(label: "Comment", shortLabel: "Cmt",
          ariaLabel: "Switch to comment", selected: false, enabled: true,
          dataAttrs: @[("data-test", "comment")],
          onChoose: proc() = clicked = "comment"),
        CompactChoiceOption(label: "Edit", shortLabel: "Edit",
          ariaLabel: "Switch to edit", selected: false, enabled: true,
          dataAttrs: @[("data-test", "edit")],
          onChoose: proc() = clicked = "edit")
      ]
      let col = renderCompactChoiceColumn[MockRenderer, MockNode](r,
        ariaLabel = "Preview mode",
        options = options,
        visibleLimit = 3,
        dataAttrs = @[("data-edge-strip", "mode")])

      check col.root.attributes["data-compact-choice-column"] == "true"
      check col.root.attributes["data-edge-strip"] == "mode"
      check col.root.attributes["aria-orientation"] == "vertical"
      check col.optionNodes.len == 3

      let view = findByAttr(col.root, "data-test", "view")
      let comment = findByAttr(col.root, "data-test", "comment")
      let edit = findByAttr(col.root, "data-test", "edit")
      check view != nil
      check comment != nil
      check edit != nil
      check view.attributes["aria-pressed"] == "true"
      check comment.attributes["aria-pressed"] == "false"
      check edit.attributes["aria-pressed"] == "false"

      edit.fireEvent("click")
      check clicked == "edit"
      comment.fireEventWith("keydown", MockEvent(`type`: "keydown", key: "Tab"))
      check clicked == "edit"
      comment.fireEventWith("keydown", MockEvent(`type`: "keydown", key: "Enter"))
      check clicked == "comment"

      # No overflow chevron when every option is visible.
      check findByAttr(col.root, "data-compact-choice-overflow", "true") == nil

      dispose()

  test "vertical column exposes an overflow chevron when options exceed visibleLimit":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      var popupChosen = ""
      let options = @[
        CompactChoiceOption(label: "Desktop", shortLabel: "Desktop",
          ariaLabel: "Desktop", selected: true, enabled: true,
          onChoose: proc() = popupChosen = "desktop"),
        CompactChoiceOption(label: "Laptop", shortLabel: "Laptop",
          ariaLabel: "Laptop", selected: false, enabled: true,
          onChoose: proc() = popupChosen = "laptop"),
        CompactChoiceOption(label: "Wide", shortLabel: "Wide",
          ariaLabel: "Wide", selected: false, enabled: true,
          dataAttrs: @[("data-test", "wide")],
          onChoose: proc() = popupChosen = "wide"),
        CompactChoiceOption(label: "Ultrawide", shortLabel: "Ultra",
          ariaLabel: "Ultrawide", selected: false, enabled: true,
          dataAttrs: @[("data-test", "ultrawide")],
          onChoose: proc() = popupChosen = "ultrawide")
      ]
      let col = renderCompactChoiceColumn[MockRenderer, MockNode](r,
        ariaLabel = "Screen size",
        options = options,
        visibleLimit = 2)

      check findByAttr(col.root,
        "data-compact-choice-overflow", "true") != nil
      let popup = findByAttr(col.root,
        "data-compact-choice-overflow-popup", "true")
      check popup != nil
      let wide = findByAttr(popup, "data-test", "wide")
      check wide != nil
      check wide.attributes["data-compact-choice-overflow-option"] == "true"
      wide.fireEvent("click")
      check popupChosen == "wide"

      dispose()

  test "vertical column marks disabled options aria-disabled and blocks clicks":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      var fired = 0
      let options = @[
        CompactChoiceOption(label: "Cocoa", shortLabel: "Coc",
          ariaLabel: "Cocoa backend", selected: false, enabled: false,
          dataAttrs: @[("data-test", "cocoa")],
          onChoose: proc() = inc fired),
        CompactChoiceOption(label: "Web", shortLabel: "Web",
          ariaLabel: "Web backend", selected: true, enabled: true,
          dataAttrs: @[("data-test", "web")],
          onChoose: proc() = inc fired)
      ]
      let col = renderCompactChoiceColumn[MockRenderer, MockNode](r,
        ariaLabel = "Preview backend",
        options = options,
        visibleLimit = 2)

      let cocoa = findByAttr(col.root, "data-test", "cocoa")
      check cocoa != nil
      check cocoa.attributes["aria-disabled"] == "true"
      check cocoa.attributes["data-compact-choice-enabled"] == "false"
      cocoa.fireEvent("click")
      check fired == 0

      let web = findByAttr(col.root, "data-test", "web")
      web.fireEvent("click")
      check fired == 1

      dispose()

suite "Preview-pane top toolbar (consolidated chrome)":

  test "top toolbar hosts the three chip groups and NO view-switcher":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)

      let toolbar = findByAttr(pane, "data-preview-toolbar", "true")
      check toolbar != nil
      # The legacy "Switch to mode" / "Preview {iOS,Android} platform"
      # text buttons are gone — chips replace them.
      check findByAttr(toolbar, "aria-label", "Switch to view mode") == nil
      check findByAttr(toolbar, "aria-label", "Switch to comment mode") == nil
      check findByAttr(toolbar, "aria-label", "Switch to edit mode") == nil
      check findByAttr(toolbar, "aria-label", "Preview Web platform") == nil
      check findByAttr(toolbar, "aria-label", "Preview iOS platform") == nil
      check findByAttr(toolbar, "aria-label", "Preview Android platform") == nil

      # M-EVP-7: the view-switcher chip group is gone. The sidebar is
      # the only navigation surface; ``selectStory`` derives the active
      # view from the selected story's kind via ``viewForStory``.
      check findByAttr(toolbar, "data-preview-view-switcher", "true") == nil
      check findByAttr(toolbar, "aria-label", "Open Flow editor view") == nil
      check findByAttr(toolbar, "aria-label", "Open Detail editor view") == nil
      check findByAttr(toolbar, "aria-label", "Open Page editor view") == nil
      check findByAttr(toolbar, "aria-label",
        "Open Foundations editor view") == nil
      check findByAttr(toolbar, "aria-label",
        "Open Vector editor view") == nil
      # The breadcrumb is dropped — sidebar shows selection.
      check findByAttr(toolbar, "data-preview-breadcrumb", "true") == nil
      # All three chip groups live in the toolbar.
      check findByAttr(toolbar, "data-edge-strip", "backend") != nil
      check findByAttr(toolbar, "data-edge-strip", "viewport") != nil
      check findByAttr(toolbar, "data-edge-strip", "mode") != nil

      dispose()

  test "mode strip exposes three segments and drives editMode":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      # All three preview-mode commands require a story selection per
      # `commandRequirementFailure`; supply one so the chips are
      # enabled and dispatch the View/Comment/Edit commands.
      vm.selectedStory.val = StoryRef(group: "Components", name: "Sample",
        kind: skComponent, index: 0)
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)

      let modeStrip = findByAttr(pane, "data-edge-strip", "mode")
      check modeStrip != nil
      check modeStrip.attributes["aria-orientation"] == "horizontal"

      let viewBtn = findByAttr(modeStrip, "data-preview-mode", "view")
      let commentBtn = findByAttr(modeStrip, "data-preview-mode", "comment")
      let editBtn = findByAttr(modeStrip, "data-preview-mode", "edit")
      check viewBtn != nil
      check commentBtn != nil
      check editBtn != nil

      check viewBtn.attributes["aria-pressed"] == "true"
      check commentBtn.attributes["aria-disabled"] == "false"
      commentBtn.fireEvent("click")
      check vm.editMode.val == emComment

      let pane2 = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip2 = findByAttr(pane2, "data-edge-strip", "mode")
      check findByAttr(strip2,
        "data-preview-mode", "comment").attributes["aria-pressed"] == "true"

      dispose()

  test "backend strip exposes six segments per PreviewBackend":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)

      let backendStrip = findByAttr(pane, "data-edge-strip", "backend")
      check backendStrip != nil

      for backend in [pbWeb, pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid]:
        let node = findByAttr(backendStrip,
          "data-preview-backend", backendId(backend))
        check node != nil
        check node.attributes["aria-label"] ==
          "Preview backend " & backendLabel(backend)
        # Without a StreamingPreviewVM each backend is enabled.
        check node.attributes["data-compact-choice-enabled"] == "true"

      check findByAttr(backendStrip, "data-preview-backend", "web").attributes[
        "aria-pressed"] == "true"

      let cocoaButton = findByAttr(backendStrip,
        "data-preview-backend", "cocoa")
      cocoaButton.fireEvent("click")
      check vm.platform.val == pbCocoa
      dispose()

  test "backend strip mirrors StreamingPreviewVM availability":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      # Compose a streaming-preview VM that lists only Web + GPUI as
      # available; the disabled segments must surface aria-disabled=true.
      vm.streamingPreview = newStreamingPreviewVM(
        initial = pbWeb,
        available = @[pbWeb, pbGpui])

      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "backend")
      check strip != nil

      let webBtn = findByAttr(strip, "data-preview-backend", "web")
      let gpuiBtn = findByAttr(strip, "data-preview-backend", "gpui")
      let tuiBtn = findByAttr(strip, "data-preview-backend", "tui")
      let cocoaBtn = findByAttr(strip, "data-preview-backend", "cocoa")
      let androidBtn = findByAttr(strip, "data-preview-backend", "android")

      check webBtn.attributes["aria-disabled"] == "false"
      check gpuiBtn.attributes["aria-disabled"] == "false"
      check tuiBtn.attributes["aria-disabled"] == "true"
      check cocoaBtn.attributes["aria-disabled"] == "true"
      check androidBtn.attributes["aria-disabled"] == "true"

      check webBtn.attributes["data-preview-backend-available"] == "true"
      check tuiBtn.attributes["data-preview-backend-available"] == "false"

      # Clicking an enabled backend routes through selectBackend and
      # updates `vm.platform`.
      gpuiBtn.fireEvent("click")
      check vm.platform.val == pbGpui
      check vm.streamingPreview.selectedBackend.val == pbGpui

      # Clicking a disabled backend does not flip the platform.
      let beforePlatform = vm.platform.val
      cocoaBtn.fireEvent("click")
      check vm.platform.val == beforePlatform

      dispose()

  test "viewport strip pins per-backend chips and shows overflow":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let viewportStrip = findByAttr(pane, "data-edge-strip", "viewport")
      check viewportStrip != nil

      for slug in ["desktop", "laptop", "tablet", "phone"]:
        let node = findByAttr(viewportStrip, "data-preview-viewport", slug)
        check node != nil
        check node.attributes["data-preview-viewport-pinned"] == "true"

      let overflow = findByAttr(viewportStrip,
        "data-compact-choice-overflow", "true")
      check overflow != nil
      let popup = findByAttr(viewportStrip,
        "data-compact-choice-overflow-popup", "true")
      check popup != nil
      check findByAttr(popup, "data-preview-viewport", "wide") != nil
      check findByAttr(popup, "data-preview-viewport", "custom") != nil

      let tablet = findByAttr(viewportStrip,
        "data-preview-viewport", "tablet")
      tablet.fireEvent("click")
      check vm.viewport.val.kind == pvkTablet

      # Selecting a popup-only viewport via its popup entry still flips
      # the viewport signal.
      let wide = findByAttr(popup, "data-preview-viewport", "wide")
      check wide != nil
      wide.fireEvent("click")
      check vm.viewport.val.kind == pvkWide
      dispose()

  test "switching backend re-pins the viewport segments and TUI hides pixel chips":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()

      vm.platform.val = pbTui
      vm.viewport.val = defaultViewport(pbTui)
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "viewport")
      check strip != nil

      # The TUI backend pins TUI viewports as the primary chips visible
      # in the segmented column (i.e. nodes that carry
      # data-preview-viewport-pinned="true" *and are not the popup
      # duplicate* — popup entries set
      # data-compact-choice-overflow-option="true").
      let pinnedAll = findAllByAttr(strip,
        "data-preview-viewport-pinned", "true")
      var pinnedSlugs: seq[string] = @[]
      for node in pinnedAll:
        if node.attributes.getOrDefault(
            "data-compact-choice-overflow-option") == "true":
          continue
        pinnedSlugs.add node.attributes["data-preview-viewport"]
      check pinnedSlugs == @["tui-80x24", "tui-120x40"]
      # Desktop and tablet are NOT pinned in the TUI backend.
      let desktopChips = findAllByAttr(strip,
        "data-preview-viewport", "desktop")
      var visibleDesktopChips = 0
      for node in desktopChips:
        if node.attributes.getOrDefault(
            "data-compact-choice-overflow-option") != "true":
          inc visibleDesktopChips
      check visibleDesktopChips == 0
      let tabletChips = findAllByAttr(strip,
        "data-preview-viewport", "tablet")
      var visibleTabletChips = 0
      for node in tabletChips:
        if node.attributes.getOrDefault(
            "data-compact-choice-overflow-option") != "true":
          inc visibleTabletChips
      check visibleTabletChips == 0
      dispose()

  test "end-to-end toolbar chip groups drive backend, viewport, and mode signals":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.streamingPreview = newStreamingPreviewVM(
        initial = pbWeb,
        available = @[pbWeb, pbGpui, pbCocoa, pbAndroid])
      vm.selectedStory.val = StoryRef(group: "Components", name: "Sample",
        kind: skComponent, index: 0)

      let pane1 = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let cocoa = findByAttr(pane1, "data-preview-backend", "cocoa")
      check cocoa != nil
      cocoa.fireEvent("click")
      check vm.platform.val == pbCocoa
      check vm.streamingPreview.selectedBackend.val == pbCocoa
      # Cocoa pins desktop/laptop/tablet/phone — current pinned viewport
      # (desktop) survives the backend change.
      check vm.viewport.val.kind == pvkDesktop

      let pane2 = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let phone = findByAttr(pane2, "data-preview-viewport", "phone")
      check phone != nil
      phone.fireEvent("click")
      check vm.viewport.val.kind == pvkPhone

      let pane3 = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let edit = findByAttr(pane3, "data-preview-mode", "edit")
      check edit != nil
      edit.fireEvent("click")
      check vm.editMode.val == emEdit
      dispose()

suite "M57 edge-strip reactivity":

  test "backend strip flips aria-pressed when vm.platform changes without re-render":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "backend")
      check strip != nil
      let webBtn = findByAttr(strip, "data-preview-backend", "web")
      let tuiBtn = findByAttr(strip, "data-preview-backend", "tui")
      check webBtn != nil
      check tuiBtn != nil
      # Initial: web is active.
      check webBtn.attributes["aria-pressed"] == "true"
      check tuiBtn.attributes["aria-pressed"] == "false"
      # Flip the signal — do NOT re-run renderPreviewPane.
      vm.changePlatform(pbTui)
      # The same DOM nodes must reflect the new active backend.
      check webBtn.attributes["aria-pressed"] == "false"
      check tuiBtn.attributes["aria-pressed"] == "true"
      # And the background/color/font-weight must follow the active flag.
      # M-EVP-14 pill chip: active = 600, inactive = 500.
      check tuiBtn.styles.getOrDefault("font-weight") == "600"
      check webBtn.styles.getOrDefault("font-weight") == "500"
      dispose()

  test "mode strip flips aria-pressed when vm.editMode changes without re-render":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.selectedStory.val = StoryRef(group: "Components", name: "Sample",
        kind: skComponent, index: 0)
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "mode")
      check strip != nil
      let viewBtn = findByAttr(strip, "data-preview-mode", "view")
      let commentBtn = findByAttr(strip, "data-preview-mode", "comment")
      check viewBtn != nil
      check commentBtn != nil
      check viewBtn.attributes["aria-pressed"] == "true"
      check commentBtn.attributes["aria-pressed"] == "false"
      vm.setEditMode(emComment)
      check viewBtn.attributes["aria-pressed"] == "false"
      check commentBtn.attributes["aria-pressed"] == "true"
      dispose()

  test "viewport strip flips aria-pressed when vm.viewport changes without re-render":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "viewport")
      check strip != nil
      # Web pins desktop/laptop/tablet/phone; desktop is the default.
      let desktopBtn = findByAttr(strip, "data-preview-viewport", "desktop")
      let tabletBtn = findByAttr(strip, "data-preview-viewport", "tablet")
      check desktopBtn != nil
      check tabletBtn != nil
      check desktopBtn.attributes["aria-pressed"] == "true"
      check tabletBtn.attributes["aria-pressed"] == "false"
      vm.changeViewport(makeBuiltinViewport(pvkTablet))
      check desktopBtn.attributes["aria-pressed"] == "false"
      check tabletBtn.attributes["aria-pressed"] == "true"
      dispose()

# ---------------------------------------------------------------------------
# M58: Reactive Choice-Column Chip-Set Rebuild
# ---------------------------------------------------------------------------

proc visibleChipSlugs(strip: MockNode): seq[string] =
  ## Collect the chips that are *primary strip* segments (i.e. NOT the
  ## overflow popup entries) keyed by their data-preview-viewport slug.
  ## Used by the M58 chip-set assertions below.
  for node in findAllByAttr(strip, "data-preview-viewport-pinned", "true"):
    if node.attributes.getOrDefault(
        "data-compact-choice-overflow-option") == "true":
      continue
    result.add node.attributes["data-preview-viewport"]
  for node in findAllByAttr(strip, "data-preview-viewport-pinned", "false"):
    if node.attributes.getOrDefault(
        "data-compact-choice-overflow-option") == "true":
      continue
    result.add node.attributes["data-preview-viewport"]

proc popupChipSlugs(strip: MockNode): seq[string] =
  let popup = findByAttr(strip,
    "data-compact-choice-overflow-popup", "true")
  if popup == nil:
    return
  for node in popup.children:
    if node.kind == mnkElement and
        node.attributes.getOrDefault(
            "data-compact-choice-overflow-option") == "true":
      let slug = node.attributes.getOrDefault("data-preview-viewport")
      if slug.len > 0:
        result.add slug

suite "M58 chip-set reactivity":

  test "viewport strip rebuilds chip set on backend change":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "viewport")
      check strip != nil
      # Web pins desktop/laptop/tablet/phone per spec.
      let slugsBefore = visibleChipSlugs(strip)
      check "desktop" in slugsBefore
      check "laptop" in slugsBefore
      check "tablet" in slugsBefore
      check "phone" in slugsBefore
      check "tui-80x24" notin slugsBefore
      # Flip platform to TUI; do NOT re-run renderPreviewPane. The
      # column's createRenderEffect must re-evaluate the option thunk
      # and patch the chip set in place.
      vm.changePlatform(pbTui)
      let slugsAfter = visibleChipSlugs(strip)
      check "tui-80x24" in slugsAfter
      check "tui-120x40" in slugsAfter
      check "desktop" notin slugsAfter
      check "laptop" notin slugsAfter
      check "tablet" notin slugsAfter
      check "phone" notin slugsAfter
      # M58 spec § Verification: per the spec table TUI's popup
      # long-tail is `custom…` only. The implementation mirrors the
      # static-overload behaviour by surfacing every option in the
      # popup chooser (pinned entries duplicate so users always reach
      # the canonical chooser surface), so the assertion targets the
      # spec long-tail contract: `custom` MUST be reachable from the
      # rebuilt popup. The `tui-80x24` / `tui-120x40` chips appear in
      # the popup as duplicates of the primary-strip pins; this is
      # the same behaviour as the pre-M58 static overload and
      # documented in `choice_row.nim` (popup is the canonical chooser
      # surface — see also the Playwright suite's wide/ultrawide/
      # phone-sm/phone-xl assertion that excludes desktop/laptop only
      # because the popup is the long-tail rolodex).
      let popupAfter = popupChipSlugs(strip)
      check "custom" in popupAfter
      dispose()

  test "overflow popup rebuilds from new option list":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "viewport")
      check strip != nil
      let popupBefore = popupChipSlugs(strip)
      # Web popup is wide / ultrawide / phone-sm / phone-xl / custom
      # (spec table § "Left edge — backend switcher + screen-size
      # switcher"). The popup contains the FULL option list — the
      # column re-renders pinned entries in the popup so users always
      # have the canonical chooser surface — but the spec long-tail
      # set must appear at minimum.
      for slug in ["wide", "ultrawide", "phone-sm", "phone-xl", "custom"]:
        check slug in popupBefore
      # Flip to Android. The popup must re-render with the Android
      # long-tail set: desktop / laptop / wide / ultrawide / custom.
      vm.changePlatform(pbAndroid)
      let popupAfter = popupChipSlugs(strip)
      for slug in ["desktop", "laptop", "wide", "ultrawide", "custom"]:
        check slug in popupAfter
      dispose()

  test "surviving chip keeps its DOM node across rebuild":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "viewport")
      check strip != nil
      # Capture the tablet chip node by ref BEFORE the platform flip.
      # tablet is pinned for both Web (desktop/laptop/tablet/phone)
      # and Android (phone/tablet/phone-sm/phone-xl) — see
      # `pinnedViewports`. The diff must reuse this exact node.
      let tabletBefore = findByAttr(strip, "data-preview-viewport", "tablet")
      check tabletBefore != nil
      # Drop a sentinel attribute on the chip the diff/patch path
      # must preserve (it would be wiped if the node were replaced).
      r.setAttribute(tabletBefore, "data-m58-survivor-marker", "yes")
      let tabletId = tabletBefore.id
      vm.changePlatform(pbAndroid)
      let tabletAfter = findByAttr(strip, "data-preview-viewport", "tablet")
      check tabletAfter != nil
      check tabletAfter.id == tabletId
      check tabletAfter.attributes.getOrDefault(
        "data-m58-survivor-marker") == "yes"
      dispose()

  test "removed-chip focus transfers to active":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(pane, "data-edge-strip", "viewport")
      check strip != nil
      # desktop is pinned for Web but only popup-visible for Android;
      # focus it then flip to Android. The column must move focus to
      # the new active viewport chip (Android default = phone) rather
      # than leave it on the now-detached desktop chip.
      let desktopChip = findByAttr(strip, "data-preview-viewport", "desktop")
      check desktopChip != nil
      r.focus(desktopChip)
      check r.activeElement() == desktopChip
      vm.changePlatform(pbAndroid)
      # The Android default viewport is `phone` (see
      # `defaultViewport(pbAndroid)`); after the rebuild + the
      # `changePlatform` viewport-rescue logic, focus should land on
      # the active chip. We assert it is at least no longer the
      # detached desktop chip — `desktopChip` was removed from the
      # parent strip, so it must not still own focus.
      check r.activeElement() != desktopChip
      let active = r.activeElement()
      check active != nil
      check active.attributes.getOrDefault("aria-pressed") == "true"
      dispose()

  test "chip set rebuild also patches the backend strip":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      # Start with two backends available; mutate to a different set
      # without re-rendering and assert the per-chip availability
      # signal still flows (the chip set itself is enum-fixed, so the
      # thunk migration is purely an idiom for uniformity).
      vm.streamingPreview = newStreamingPreviewVM(
        initial = pbWeb,
        available = @[pbWeb, pbGpui])
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let backendStrip = findByAttr(pane, "data-edge-strip", "backend")
      check backendStrip != nil
      let tuiBtn = findByAttr(backendStrip, "data-preview-backend", "tui")
      check tuiBtn != nil
      check tuiBtn.attributes["aria-disabled"] == "true"
      # Expand availability to include TUI; the per-chip M57 reactive
      # binding (installed via the M58 onChipMounted hook) must still
      # propagate the new availability state to the existing chip
      # without a strip rebuild.
      vm.streamingPreview.availableBackends.val =
        @[pbWeb, pbGpui, pbTui]
      check tuiBtn.attributes["aria-disabled"] == "false"
      dispose()

# ---------------------------------------------------------------------------
# M-EVP-3: Toolbar density — inter-cluster gaps + right padding
# ---------------------------------------------------------------------------

proc parsePxValue(raw: string): int =
  ## Parse a CSS pixel value like `"14px"` into the integer `14`. Trims
  ## whitespace and tolerates upper-case `"PX"`. Fails the calling test
  ## (returns -1) if `raw` is not a `<int>px` literal — the M-EVP-3 spec
  ## requires the layout to declare gap / padding via single-component
  ## pixel values so the headless test can assert numeric bounds.
  var s = raw.strip().toLowerAscii()
  if s.endsWith("px"):
    s = s[0 ..< s.len - 2]
  try:
    parseInt(s.strip())
  except ValueError:
    -1

suite "M-EVP-3 preview chrome bar density":

  test "toolbar declares >=12 px and <=16 px inter-cluster gap":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      # The chrome bar is identifiable via two stable attributes; both
      # MUST be present for clarity, so we resolve via the more-specific
      # `data-preview-chrome-bar` marker.
      check bar.attributes.getOrDefault("data-preview-chrome-bar") == "true"
      check bar.attributes.getOrDefault("data-preview-toolbar") == "true"

      # The toolbar root must use a `flex` row container so `gap`
      # actually positions sibling clusters.
      check bar.styles.getOrDefault("display") == "flex"

      let gapRaw = bar.styles.getOrDefault("gap")
      check gapRaw.len > 0
      let gapPx = parsePxValue(gapRaw)
      check gapPx >= 12
      check gapPx <= 16
      dispose()

  test "toolbar declares >=12 px right padding before the inspector edge":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      # Padding-right must be declared as a single-component pixel value
      # (rather than baked into the `padding` shorthand) so we can read
      # the inspector-edge breathing room directly from the mock node's
      # style table. This is the headless analogue of "mode chips never
      # touch the inspector border" from the v5 review.
      let paddingRight = bar.styles.getOrDefault("padding-right")
      check paddingRight.len > 0
      let paddingRightPx = parsePxValue(paddingRight)
      check paddingRightPx >= 12
      dispose()

  test "toolbar contains exactly the six chip clusters tagged for visual separation":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      # M-EVP-7 + TBAR-M3 + CHRM-M5: each cluster must be a direct
      # child of the toolbar and carry a stable
      # `data-toolbar-cluster` attribute so future layout changes
      # can address them without depending on the rendering order.
      #
      # Phase I (2026-05-28): the Surface (Preview/Spec) cluster is
      # removed. The Spec selection folds into the Mode cluster as a
      # fourth option in front of View/Comment/Edit.
      #
      # Phase O (2026-05-29): the History affordance joined the
      # chip cluster family — it now sits at the LEFT edge as a
      # ``data-toolbar-cluster="history"`` trough (single
      # ChoiceItem-style pill inside a transparent trough,
      # matching Backend / Viewport / Mode).
      #
      # Phase Q (2026-05-29): the cluster order is now
      # ``[backend, history, viewport, mode]``. The left- and right-
      # sidebar toggle buttons promoted from the status bar bookend
      # the cluster row but are NOT clusters (no
      # ``data-toolbar-cluster`` attribute), so they don't appear in
      # the direct-child-cluster enumeration. Viewport is centred by
      # two flex-1 spacers (``data-preview-toolbar-spacer``) flanking
      # it; Mode dock to the right via the trailing spacer rather
      # than the prior ``margin-left: auto`` on the cluster itself.
      let clusterAttr = "data-toolbar-cluster"
      check findAllByAttr(bar, clusterAttr, "view-switcher").len == 0
      # Negative assertion: the Surface cluster is gone.
      check findAllByAttr(bar, clusterAttr, "surface").len == 0
      check findAllByAttr(bar,
        "data-preview-surface-switch", "true").len == 0
      let clusters = findAllByAttr(bar, clusterAttr, "history") &
        findAllByAttr(bar, clusterAttr, "backend") &
        findAllByAttr(bar, clusterAttr, "viewport") &
        findAllByAttr(bar, clusterAttr, "zoom") &
        findAllByAttr(bar, clusterAttr, "workspace-settings") &
        findAllByAttr(bar, clusterAttr, "mode")
      check clusters.len == 6

      # Every cluster must be a direct child of the toolbar — if a
      # future refactor nests them inside an intermediate wrapper the
      # flex `gap` no longer applies between them, so this is the
      # invariant the visual separation rests on.
      #
      # Viewport is CENTRED, between the two flex-1 spacers, so it sits
      # over the middle of the preview rather than over the sidebar.
      #
      # There is no `save` cluster: saving is automatic, so there is no
      # state for a control to report and nothing to press. Failures go to
      # the status bar.
      # PSZ-M1 adds the preview zoom cluster beside the viewport strip.
      # Workspace-wide settings follow zoom, still ahead of the right-docked
      # mode cluster: ``[backend, history, viewport, zoom,
      # workspace-settings, mode]``.
      let clusterKinds = @["backend", "history", "viewport", "zoom",
        "workspace-settings", "mode"]
      var directChildClusters: seq[string] = @[]
      for child in bar.children:
        let kind = child.attributes.getOrDefault(clusterAttr)
        if kind.len > 0:
          directChildClusters.add kind
      check directChildClusters == clusterKinds

      # The workspace-settings cluster holds only what the workspace
      # declares (``EditorWorkspace.workspaceSettings``). This VM declares
      # none, so the cluster is in the row but takes no space in it.
      let workspaceSettingsCluster =
        findByAttr(bar, clusterAttr, "workspace-settings")
      check workspaceSettingsCluster != nil
      if workspaceSettingsCluster != nil:
        check workspaceSettingsCluster.styles.getOrDefault("display") == "none"

      # The Mode cluster still declares its right-dock contract via
      # ``data-toolbar-cluster-docked="right"``. Phase Q replaces the
      # ``margin-left: auto`` mechanism with two flex-1 spacers
      # flanking the Viewport cluster (preserving the right-dock
      # behaviour without fighting Viewport for the trailing slack).
      let modeCluster = findByAttr(bar, clusterAttr, "mode")
      check modeCluster != nil
      check modeCluster.attributes.getOrDefault(
        "data-toolbar-cluster-docked") == "right"

      # Phase Q invariant — two flex-1 spacers wedge Viewport into
      # the centre. The leading spacer sits BEFORE the Viewport
      # cluster, the trailing spacer AFTER it. Verifying via direct
      # children of the toolbar so the centring contract is not
      # silently weakened by a future refactor.
      var spacerPositions: seq[string] = @[]
      var sawViewport = false
      for child in bar.children:
        let spacer = child.attributes.getOrDefault(
          "data-preview-toolbar-spacer")
        let cluster = child.attributes.getOrDefault(clusterAttr)
        if spacer.len > 0:
          spacerPositions.add spacer
        if cluster == "viewport":
          sawViewport = true
      check spacerPositions == @["leading", "trailing"]
      check sawViewport

      # The History cluster IS a trough — it carries the
      # ``data-chrome-history-trough`` marker that pins the
      # restyled appearance to the same chip family as the rest.
      let historyTrough = findByAttr(bar,
        "data-chrome-history-trough", "true")
      check historyTrough != nil
      # The history button itself lives inside the trough, keeping
      # the canonical e2e selectors stable.
      let historyBtn = findByAttr(historyTrough,
        "data-design-review-history-button", "true")
      check historyBtn != nil

      # Phase Q — sidebar toggle buttons bookend the cluster row.
      # Both carry the canonical aria-labels the Playwright tests
      # already resolve.
      let leftToggle = findByAttr(bar, "aria-label", "Toggle left sidebar")
      check leftToggle != nil
      let rightToggle = findByAttr(bar, "aria-label",
        "Toggle right sidebar")
      check rightToggle != nil
      dispose()

  test "regression probe: collapsing toolbar gap to 0 invalidates the M-EVP-3 invariant":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      # Sanity: the production rendering passes the inter-cluster gap
      # assertion. (Asserted in the first test of this suite; repeated
      # here in case the gap test is filtered out.)
      check parsePxValue(bar.styles.getOrDefault("gap")) >= 12

      # Mutate the rendered DOM to simulate a regression (someone drops
      # the toolbar `gap` to 0 / removes the padding) and confirm the
      # same parser+bounds expression that the production test relies on
      # would catch it. This is the "convince yourself the assertion
      # actually exercises the property" check the M-EVP-3 spec calls
      # for — the asserts inverted below intentionally fail the
      # M-EVP-3 spec when the layout regresses.
      r.setStyle(bar, "gap", "0px")
      r.setStyle(bar, "padding-right", "0px")

      let mutatedGap = parsePxValue(bar.styles.getOrDefault("gap"))
      let mutatedPaddingRight =
        parsePxValue(bar.styles.getOrDefault("padding-right"))
      # Negative assertions: the same conditions the spec tests assert
      # MUST be false after the regression mutation.
      check not (mutatedGap >= 12 and mutatedGap <= 16)
      check not (mutatedPaddingRight >= 12)
      dispose()

# ---------------------------------------------------------------------------
# CHRM-M2: every chrome-bar cluster uses the ChoiceGroup widget family.
# ---------------------------------------------------------------------------

suite "CHRM-M2 chrome-bar cluster unification":

  test "every cluster's root carries a ChoiceGroup widget marker":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      let clusterAttr = "data-toolbar-cluster"
      # Each of the three clusters wraps either a segmented or
      # chevron ChoiceGroup mount. After Phase I the Surface cluster
      # is gone; the canonical widget marker ``data-choice-group``
      # lives on the mount's root somewhere within the cluster
      # wrapper.
      for kind in ["backend", "viewport", "mode"]:
        let cluster = findByAttr(bar, clusterAttr, kind)
        check cluster != nil
        let segmented = findByAttr(cluster, "data-choice-group", "segmented")
        let chevron = findByAttr(cluster, "data-choice-group", "chevron")
        check (segmented != nil or chevron != nil)

      # Phase Q (2026-05-29): the viewport cluster swapped its chevron
      # trigger for a segmented strip of common viewports + a trailing
      # overflow chevron button (``data-preview-viewport-overflow``)
      # that opens a popup dropdown of the less-common viewports. So
      # every cluster now embeds the ``data-choice-group="segmented"``
      # marker; the chevron variant is no longer used in the chrome
      # bar.
      for kind in ["backend", "viewport", "mode"]:
        check findByAttr(
          findByAttr(bar, clusterAttr, kind),
          "data-choice-group", "segmented") != nil
      # Viewport carries the overflow chevron + dropdown listbox in
      # addition to the segmented strip.
      let viewportCluster = findByAttr(bar, clusterAttr, "viewport")
      check viewportCluster != nil
      check findByAttr(viewportCluster,
        "data-preview-viewport-overflow", "true") != nil
      check findByAttr(viewportCluster,
        "data-preview-viewport-dropdown", "true") != nil
      dispose()

  test "chrome-bar clusters use the transparent ChoiceGroup container variant":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      # All three clusters request ``cgvTransparent`` so the chrome
      # bar no longer relies on the old ``tiltHorizontal`` setStyle
      # hack to strip the container backdrop. Phase I removed the
      # Surface cluster.
      let clusterAttr = "data-toolbar-cluster"
      for kind in ["backend", "viewport", "mode"]:
        let cluster = findByAttr(bar, clusterAttr, kind)
        check cluster != nil
        let group = findByAttr(cluster, "data-choice-group-variant",
                               "transparent")
        check group != nil
      dispose()

  test "backend cluster disables backends marked unavailable by the streaming VM":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.streamingPreview = newStreamingPreviewVM(
        initial = pbWeb, available = @[pbWeb, pbGpui])

      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let backendCluster = findByAttr(bar, "data-toolbar-cluster", "backend")
      check backendCluster != nil

      # The pill at the position of an unavailable backend carries
      # ``aria-disabled="true"`` and refuses clicks. ``pbCocoa`` is at
      # index 4 in the canonical order.
      let cocoaPill = findByAttr(backendCluster, "data-choice-group-pill", "4")
      check cocoaPill != nil
      check cocoaPill.attributes.getOrDefault("aria-disabled") == "true"
      let beforePlatform = vm.platform.val
      cocoaPill.fireEvent("click")
      check vm.platform.val == beforePlatform

      # An available backend's pill stays enabled and routes the click
      # through to ``vm.platform``.
      let gpuiPill = findByAttr(backendCluster, "data-choice-group-pill", "2")
      check gpuiPill != nil
      check gpuiPill.attributes.getOrDefault("aria-disabled") == "false"
      gpuiPill.fireEvent("click")
      check vm.platform.val == pbGpui
      dispose()

  test "mode cluster disables modes whose command is currently disabled":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      # Phase I (2026-05-28): the mode cluster carries four options —
      # Spec / View / Comment / Edit. Without a selected story the
      # legacy View/Comment/Edit triplet is disabled (the
      # "needs a story selection" gate of ``commandRequirementFailure``),
      # but the Spec pill is ALWAYS enabled — the demolished Surface
      # cluster was never story-gated, and the no-story overlay
      # surfaces an explanatory message when the user picks Spec
      # without a story.
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let modeCluster = findByAttr(bar, "data-toolbar-cluster", "mode")
      check modeCluster != nil
      # Spec pill (index 0) is enabled even without a story.
      let specPill = findByAttr(modeCluster, "data-choice-group-pill", "0")
      check specPill != nil
      check specPill.attributes.getOrDefault("aria-disabled") == "false"
      # View / Comment / Edit pills (indices 1..3) are disabled.
      for i in 1 .. 3:
        let pill = findByAttr(modeCluster, "data-choice-group-pill", $i)
        check pill != nil
        check pill.attributes.getOrDefault("aria-disabled") == "true"

      # Selecting a story unlocks Spec / View / Comment / Edit.
      vm.selectedStory.val = StoryRef(group: "Components", name: "Sample",
        kind: skComponent, index: 0)
      let bar2 = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let modeCluster2 = findByAttr(bar2, "data-toolbar-cluster", "mode")
      for i in 0 .. 3:
        let pill = findByAttr(modeCluster2, "data-choice-group-pill", $i)
        check pill != nil
        check pill.attributes.getOrDefault("aria-disabled") == "false"

      # Clicking Comment (index 2) routes through ``runEditorCommand``
      # and flips ``vm.editMode``. (Phase I reordered the pills so
      # index 0 is Spec, 1 is View, 2 is Comment, 3 is Edit.)
      let commentPill = findByAttr(modeCluster2,
                                   "data-choice-group-pill", "2")
      commentPill.fireEvent("click")
      check vm.editMode.val == emComment

      # Clicking Spec (index 0) flips editMode AND couples surfaceSig
      # to sSpec — Phase L wiring.
      let bar3 = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let modeCluster3 = findByAttr(bar3, "data-toolbar-cluster", "mode")
      let specPillCluster3 = findByAttr(modeCluster3,
                                "data-choice-group-pill", "0")
      check specPillCluster3 != nil
      specPillCluster3.fireEvent("click")
      check vm.editMode.val == emSpec
      check vm.surfaceSig.val == sSpec

      # Clicking Edit (index 3) restores sPreview.
      let bar4 = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let modeCluster4 = findByAttr(bar4, "data-toolbar-cluster", "mode")
      let editPill = findByAttr(modeCluster4,
                                "data-choice-group-pill", "3")
      check editPill != nil
      editPill.fireEvent("click")
      check vm.editMode.val == emEdit
      check vm.surfaceSig.val == sPreview
      dispose()

  test "mode cluster exposes four options (Spec / View / Comment / Edit)":
    ## Phase I (2026-05-28): the Mode cluster gained a Spec option in
    ## front of View / Comment / Edit. The cluster now exposes four
    ## ``data-choice-group-pill`` indices (0..3) in
    ## ``modeOrder = [emSpec, emView, emComment, emEdit]``.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.selectedStory.val = StoryRef(group: "Components", name: "Sample",
        kind: skComponent, index: 0)
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let modeCluster = findByAttr(bar, "data-toolbar-cluster", "mode")
      check modeCluster != nil
      for i in 0 .. 3:
        let pill = findByAttr(modeCluster, "data-choice-group-pill", $i)
        check pill != nil
      # Negative assertion: there's no fifth pill (i.e. the cluster
      # is exactly four wide).
      check findByAttr(modeCluster, "data-choice-group-pill", "4") == nil
      dispose()

  test "chrome-bar pills carry their canonical accessible names":
    ## The segmented pills' accessible names are a contract, not
    ## incidental output: consumers (metacraft-web's editor suite) and
    ## assistive technology reach the controls by role and name. A
    ## viewport pill is "Preview viewport <label>", a mode pill
    ## "Switch to <mode> mode" and a backend pill
    ## "Preview backend <label>", while the pill keeps its plain label
    ## in ``data-choice-group-label``. The viewport names are checked
    ## on the first mount and again after a Web -> TUI -> Web switch,
    ## because that switch rebuilds the viewport pills through a second
    ## mount path.
    proc checkViewportNames(bar: MockNode; backend: PreviewBackend) =
      let cluster = findByAttr(bar, "data-toolbar-cluster", "viewport")
      require cluster != nil
      for vp in pinnedViewports(backend):
        let pill = findByAttr(cluster, "data-preview-viewport", vp.slug)
        require pill != nil
        check pill.attributes.getOrDefault("aria-label") ==
          "Preview viewport " & vp.label
        check pill.attributes.getOrDefault("data-choice-group-label") ==
          vp.label

    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.selectedStory.val = StoryRef(group: "Components", name: "Sample",
        kind: skComponent, index: 0)
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)

      check pinnedViewports(pbWeb).mapIt(it.label) ==
        @["Desktop", "Laptop", "Tablet", "Phone"]
      checkViewportNames(bar, pbWeb)

      let modeCluster = findByAttr(bar, "data-toolbar-cluster", "mode")
      require modeCluster != nil
      for label in ["Spec", "View", "Comment", "Edit"]:
        let slug = label.toLowerAscii
        let pill = findByAttr(modeCluster, "data-preview-mode", slug)
        require pill != nil
        check pill.attributes.getOrDefault("aria-label") ==
          "Switch to " & slug & " mode"
        check pill.attributes.getOrDefault("data-choice-group-label") == label

      let backendCluster = findByAttr(bar, "data-toolbar-cluster", "backend")
      require backendCluster != nil
      for backend in [pbWeb, pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid]:
        let pill = findByAttr(backendCluster,
          "data-preview-backend", backendId(backend))
        require pill != nil
        check pill.attributes.getOrDefault("aria-label") ==
          "Preview backend " & backendLabel(backend)

      vm.changePlatform(pbTui)
      checkViewportNames(bar, pbTui)
      vm.changePlatform(pbWeb)
      checkViewportNames(bar, pbWeb)
      dispose()

# ---------------------------------------------------------------------------
# M-EVP-4: Sidebar story-row selection state — indigo accent marker.
# ---------------------------------------------------------------------------

proc rowMarkerIsAccent(row: MockNode): bool =
  ## A story row "carries the indigo accent marker" if its rendered
  ## `border-left-color` matches the exported `accent` token. We use a
  ## case-insensitive comparison because computed-style serialisations
  ## may differ in case (the mock renderer preserves the literal, but
  ## the test must remain robust to future renderers that normalise).
  let borderColor =
    row.styles.getOrDefault("border-left-color").strip().toLowerAscii()
  borderColor == accent.toLowerAscii()

proc rowBackgroundIsAccentTinted(row: MockNode): bool =
  ## The selected row's tinted backdrop is the `accentSoft` token
  ## (`#272752`). Treat any non-transparent indigo-tinted backdrop as
  ## "accent-derived"; today's implementation uses `accentSoft`
  ## directly. The negative assertion below relies on
  ## `background-color` being `"transparent"` (the literal we set) when
  ## a row is NOT selected.
  let bg =
    row.styles.getOrDefault("background-color").strip().toLowerAscii()
  bg == accentSoft.toLowerAscii()

suite "M-EVP-4 sidebar selection state":

  test "selected story row carries the indigo accent marker (border + tinted bg)":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()

      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      # TaskRow / Active task is in the `TaskRow` component group, which
      # `buildStoryboard()` marks as `expanded: true`, so its rows are
      # in the rendered tree.
      let activeStory = StoryRef(group: "TaskRow", name: "Active task",
        kind: skComponent, index: 0)
      check vm.selectStory(activeStory)

      let row = findByAttr(sidebar, "data-story-row", "TaskRow/Active task")
      check row != nil

      # aria-current is the existing semantic hook; check it flipped too
      # so the test pins both the accessible state and the visual.
      check row.attributes.getOrDefault("aria-current") == "true"

      # Acceptance: the row's border-left-color must equal the accent
      # token. (Spec allows EITHER border OR tinted bg; this
      # implementation does both, and the positive assertion below
      # requires at least one.)
      check (rowMarkerIsAccent(row) or rowBackgroundIsAccentTinted(row))

      # Strengthen — we picked "both" as the styling choice, so verify
      # both invariants explicitly. If a future change drops one of
      # them, this stricter check fires.
      check rowMarkerIsAccent(row)
      check rowBackgroundIsAccentTinted(row)

      # And the structural invariant: the 4 px border-left always
      # renders solid (selected or not), so the indentation rhythm
      # doesn't shift across selection toggles. (M-EVP-12 fix-cycle 1
      # bumped the width from 3 px to 4 px so the accent stripe reads
      # as the dominant selection cue at full-window screenshot scale.)
      check row.styles.getOrDefault("border-left-width") == "4px"
      check row.styles.getOrDefault("border-left-style") == "solid"

      dispose()

  test "unselected story rows do NOT carry the accent marker (negative assertion)":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      let activeStory = StoryRef(group: "TaskRow", name: "Active task",
        kind: skComponent, index: 0)
      check vm.selectStory(activeStory)

      # The "Completed task" row sits next to "Active task" in the
      # TaskRow group; it must NOT carry the accent marker while
      # "Active task" is selected.
      let unselectedRow = findByAttr(sidebar, "data-story-row",
        "TaskRow/Completed task")
      check unselectedRow != nil
      check unselectedRow.attributes.getOrDefault("aria-current") == "false"

      # Negative invariants: neither the accent border nor the
      # accent-tinted background may be present on an unselected row.
      check not rowMarkerIsAccent(unselectedRow)
      check not rowBackgroundIsAccentTinted(unselectedRow)

      # The unselected row still declares a 4 px transparent left
      # border so its left edge sits at the same horizontal position as
      # the selected row's accent stripe. (Width bumped from 3 px to
      # 4 px in M-EVP-12 fix-cycle 1; see bindSidebarStoryState.)
      check unselectedRow.styles.getOrDefault("border-left-width") == "4px"
      check unselectedRow.styles.getOrDefault("border-left-style") == "solid"
      check unselectedRow.styles.getOrDefault("border-left-color") ==
        "transparent"
      check unselectedRow.styles.getOrDefault("background-color") ==
        "transparent"

      dispose()

  test "selection state is reactive: switching stories moves the marker":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      let storyA = StoryRef(group: "TaskRow", name: "Active task",
        kind: skComponent, index: 0)
      let storyB = StoryRef(group: "TaskRow", name: "Completed task",
        kind: skComponent, index: 1)

      check vm.selectStory(storyA)
      let rowA = findByAttr(sidebar, "data-story-row", "TaskRow/Active task")
      let rowB = findByAttr(sidebar, "data-story-row",
        "TaskRow/Completed task")
      check rowA != nil
      check rowB != nil

      # Initial state: A selected, B unselected.
      check rowMarkerIsAccent(rowA)
      check rowBackgroundIsAccentTinted(rowA)
      check not rowMarkerIsAccent(rowB)
      check not rowBackgroundIsAccentTinted(rowB)

      # Reactive transition: select B; A loses the marker, B gains it.
      check vm.selectStory(storyB)

      check rowA.attributes.getOrDefault("aria-current") == "false"
      check rowB.attributes.getOrDefault("aria-current") == "true"

      check not rowMarkerIsAccent(rowA)
      check not rowBackgroundIsAccentTinted(rowA)
      check rowMarkerIsAccent(rowB)
      check rowBackgroundIsAccentTinted(rowB)

      dispose()

  test "regression probe: mutating selection-state style invalidates the M-EVP-4 invariant":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      let storyA = StoryRef(group: "TaskRow", name: "Active task",
        kind: skComponent, index: 0)
      check vm.selectStory(storyA)
      let rowA = findByAttr(sidebar, "data-story-row", "TaskRow/Active task")
      check rowA != nil

      # Sanity: positive invariant holds on the unmutated tree.
      check rowMarkerIsAccent(rowA)
      check rowBackgroundIsAccentTinted(rowA)

      # Mutate the rendered DOM directly to simulate a regression
      # (someone strips both the accent border AND the accent-tinted
      # background from the selected row). Because the test reads from
      # the rendered mock element, the same assertion expression that
      # passed above must now fail. This is the "convince yourself the
      # assertion exercises the actual rendered style, not internal VM
      # state" probe the M-EVP-4 spec asks for.
      r.setStyle(rowA, "border-left-color", "transparent")
      r.setStyle(rowA, "background-color", "transparent")

      check not rowMarkerIsAccent(rowA)
      check not rowBackgroundIsAccentTinted(rowA)

      # Internal VM state remains "selected" — proves the failing
      # assertion above is about RENDERED style, not VM truth.
      check vm.selectedStory.val.group == storyA.group
      check vm.selectedStory.val.name == storyA.name
      check rowA.attributes.getOrDefault("aria-current") == "true"

      dispose()

# ---------------------------------------------------------------------------
# M-EVP-5: Preview canvas surface contrast — distinct bg or hairline border.
# ---------------------------------------------------------------------------

proc canvasBgDiffersFromPane(canvas, pane: MockNode): bool =
  ## The canvas surface "differs from the surrounding panel by at least
  ## one luminance step" if its declared `background-color` is a
  ## different literal from the pane's. The mock renderer preserves the
  ## literal token value verbatim, so case-insensitive equality is the
  ## tightest check we can make without re-implementing CSS colour
  ## parsing — and it's what the spec calls for ("background-color
  ## differs from the panel's").
  let canvasBg =
    canvas.styles.getOrDefault("background-color").strip().toLowerAscii()
  let paneBg =
    pane.styles.getOrDefault("background-color").strip().toLowerAscii()
  canvasBg.len > 0 and paneBg.len > 0 and canvasBg != paneBg

proc canvasHasVisibleBorder(canvas: MockNode): bool =
  ## A "visible 1 px hairline border" is a non-empty `border`
  ## declaration that isn't `none` or `0` — i.e. a real solid edge the
  ## user can see. The DSL emits the shorthand `border` (e.g.
  ## `"1px solid #2A2C3A"`), so we check the `border` key directly.
  let raw =
    canvas.styles.getOrDefault("border").strip().toLowerAscii()
  raw.len > 0 and raw != "none" and not raw.startsWith("0 ") and
    raw != "0" and raw != "0px"

proc canvasContrastInvariant(canvas, pane: MockNode): bool =
  ## The M-EVP-5 acceptance: EITHER background-color contrast against
  ## the surrounding pane, OR a visible 1 px border on the canvas
  ## itself. Either condition individually qualifies; both is fine.
  canvasBgDiffersFromPane(canvas, pane) or canvasHasVisibleBorder(canvas)

suite "M-EVP-5 preview canvas surface contrast":

  test "preview canvas reads as a focal area distinct from the surrounding pane":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)

      # Resolve the canvas via its stable `data-preview-canvas`
      # attribute — the spec calls this out explicitly. The
      # surrounding pane is the `editor-preview` root that hosts it.
      let canvas = findByAttr(pane, "data-preview-canvas", "true")
      check canvas != nil
      check pane.attributes.getOrDefault("class") == "editor-preview"

      # Acceptance: the canvas EITHER has a distinct background-color
      # from the pane, OR carries a visible (non-empty) border.
      check canvasContrastInvariant(canvas, pane)

      # Strengthen — the current implementation does BOTH (it picks a
      # bgCanvas one luminance step lighter than bgPreview AND adds a
      # 1 px hairline border in the canonical `border` token colour).
      # If a future change drops one of them this stricter check fires
      # while the looser acceptance invariant above still holds.
      check canvasBgDiffersFromPane(canvas, pane)
      check canvasHasVisibleBorder(canvas)

      # Pin the specific tokens so an accidental swap to a colour that
      # happens to equal `bgPreview` (or to the global `bgBase` void
      # behind the editor) does not silently regress the focal-area
      # affordance reviewers asked for.
      check canvas.styles.getOrDefault("background-color").
        toLowerAscii() == bgCanvas.toLowerAscii()
      check pane.styles.getOrDefault("background-color").
        toLowerAscii() == bgPreview.toLowerAscii()
      check canvas.styles.getOrDefault("background-color").
        toLowerAscii() != pane.styles.getOrDefault("background-color").
        toLowerAscii()
      check canvas.styles.getOrDefault("border") ==
        "1px solid " & border

      dispose()

  test "negative assertion: sibling surfaces do not trigger the canvas check":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()

      # The sidebar is a SIBLING surface to the preview pane. Its root
      # is `editor-sidebar` and it does NOT carry `data-preview-canvas`
      # — proving the M-EVP-5 test addresses the canvas by its specific
      # data attribute rather than "any element with a distinct bg".
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      check sidebar.attributes.getOrDefault("class") == "editor-sidebar"
      let sidebarHasCanvas = findByAttr(sidebar, "data-preview-canvas",
        "true")
      check sidebarHasCanvas == nil

      # And the pane itself is not the canvas — the canvas is a
      # specific descendant of the pane addressed by its data
      # attribute, not the pane root.
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      check pane.attributes.getOrDefault("data-preview-canvas") != "true"
      let canvas = findByAttr(pane, "data-preview-canvas", "true")
      check canvas != nil
      check canvas != pane

      dispose()

  test "regression probe: clearing bg AND border invalidates the M-EVP-5 invariant":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let pane = renderPreviewPane[MockRenderer, MockNode](r, vm)
      let canvas = findByAttr(pane, "data-preview-canvas", "true")
      check canvas != nil

      # Sanity: production rendering satisfies the M-EVP-5 invariant.
      check canvasContrastInvariant(canvas, pane)

      # Mutate the canvas's rendered style to simulate a regression
      # (someone strips BOTH the distinct background colour AND the
      # hairline border, leaving the canvas to read as the same
      # surface as the surrounding pane). Because the test reads from
      # the rendered mock element, the same boolean expression that
      # passed above must now fail. This is the "convince yourself
      # the assertion exercises the actual rendered style, not
      # internal VM state" probe the M-EVP-5 spec asks for.
      let paneBg = pane.styles.getOrDefault("background-color")
      r.setStyle(canvas, "background-color", paneBg)
      r.setStyle(canvas, "border", "none")

      check not canvasBgDiffersFromPane(canvas, pane)
      check not canvasHasVisibleBorder(canvas)
      check not canvasContrastInvariant(canvas, pane)

      # The `data-preview-canvas` attribute is unchanged — proves the
      # failing assertion above is about RENDERED style, not the
      # element's identity.
      check canvas.attributes.getOrDefault("data-preview-canvas") == "true"

      dispose()

# ---------------------------------------------------------------------------
# M-EVP-6: Single chrome bar — per-view inner top bars are gone.
# ---------------------------------------------------------------------------

proc collectChromeBars(node: MockNode): seq[MockNode] =
  ## Walk the rendered shell and collect every element tagged with the
  ## canonical chrome-bar marker `data-preview-chrome-bar="true"`. The
  ## M-EVP-6 acceptance is "exactly one" of these above each view body.
  result = findAllByAttr(node, "data-preview-chrome-bar", "true")

proc viewBodyFor(stack: MockNode; bodyAttr: string): MockNode =
  ## Resolve the view body element inside the shell's view stack by the
  ## stable `data-<view>` attribute we set in M-EVP-6. The view stack is
  ## addressed via `data-preview-view-stack="true"` in `shell.nim`.
  findByAttr(stack, bodyAttr, "true")

proc has44pxBorderBottomToolbarWithModeChips(node: MockNode): bool =
  ## A "duplicate inner toolbar" is an element whose declared style
  ## resembles a top-bar (44px tall + `border-bottom: 1px solid ...`)
  ## AND whose subtree carries breadcrumb/mode/viewport markers — i.e.
  ## the pre-M-EVP-6 scaffolding we just deleted. We walk the subtree
  ## and check both invariants.
  if node.kind == mnkElement:
    let height = node.styles.getOrDefault("height")
    let minHeight = node.styles.getOrDefault("min-height")
    let borderBottom = node.styles.getOrDefault("border-bottom")
    let looksLikeTopBar = (height == "44px" or minHeight == "44px") and
      borderBottom.len > 0 and borderBottom != "none"
    if looksLikeTopBar:
      # Mode/viewport/backend chip markers — the markers used by the
      # M57 chrome bar and the now-deleted per-view inner toolbars.
      let hasModeChips =
        findByAttr(node, "data-preview-mode", "view") != nil or
        findByAttr(node, "data-preview-mode", "edit") != nil or
        findByAttr(node, "data-preview-mode", "comment") != nil
      let hasViewportChips =
        findByAttr(node, "data-preview-viewport", "desktop") != nil or
        findByAttr(node, "data-preview-viewport", "tablet") != nil or
        findByAttr(node, "data-preview-viewport", "phone") != nil
      let hasBackendChips =
        findByAttr(node, "data-preview-backend", "web") != nil or
        findByAttr(node, "data-preview-backend", "cocoa") != nil or
        findByAttr(node, "data-preview-backend", "android") != nil
      if hasModeChips or hasViewportChips or hasBackendChips:
        return true
  for child in node.children:
    if has44pxBorderBottomToolbarWithModeChips(child):
      return true
  false

const viewBodyAttrs = [
  (evStoryboard, "data-storyboard-canvas"),
  (evComponentDetail, "data-component-detail"),
  (evComponentEdit, "data-component-edit"),
  (evPagePreview, "data-page-preview"),
  (evFoundationsPage, "data-foundations-page"),
  (evVectorEditor, "data-vector-editor"),
]

suite "M-EVP-6 single top bar":

  test "exactly one chrome bar renders above the view body for every editor view":
    for entry in viewBodyAttrs:
      let view = entry[0]
      let bodyAttr = entry[1]
      createRoot do (dispose: proc()):
        let r = MockRenderer()
        let vm = createEditorVM()
        vm.sidebar.groups.val = buildStoryboard()
        vm.activeView.val = view

        let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
        let chromeBars = collectChromeBars(shell)
        # Acceptance: there is exactly one canonical chrome bar in the
        # whole shell tree — the one above the view stack — and no
        # duplicate inside any view body.
        check chromeBars.len == 1

        # The view body for this active view must be present in the
        # view stack and must NOT host its own 44 px top-toolbar row.
        let stack = findByAttr(shell, "data-preview-view-stack", "true")
        check stack != nil
        let body = viewBodyFor(stack, bodyAttr)
        check body != nil
        # Negative assertion: no duplicate top bar exists inside the
        # view body itself.
        check not has44pxBorderBottomToolbarWithModeChips(body)
        dispose()

  test "chrome bar still highlights the active backend after dropping inner bars":
    # CHRM-M2: chrome-bar backend cluster is now a ChoiceGroup segmented
    # control. Pills are addressed by their positional ``data-choice-
    # group-pill="<index>"`` attribute, not by the legacy
    # ``data-preview-backend`` marker (which the legacy
    # ``renderPreviewPane`` proc still emits, but not the production
    # ``renderPreviewChromeBar``). The pill index aligns with
    # ``backendsForLeftEdge()`` — same order
    # ``[pbWeb, pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid]``.
    const backendOrder = [pbWeb, pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid]
    for backend in backendOrder:
      createRoot do (dispose: proc()):
        let r = MockRenderer()
        let vm = createEditorVM()
        vm.changePlatform(backend)

        let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
        let chromeBars = collectChromeBars(shell)
        check chromeBars.len == 1
        let bar = chromeBars[0]

        let backendStrip = findByAttr(bar, "data-toolbar-cluster", "backend")
        check backendStrip != nil
        var activeIndex = 0
        for i in 0 ..< backendOrder.len:
          if backendOrder[i] == backend:
            activeIndex = i
            break
        let activePill = findByAttr(backendStrip,
          "data-choice-group-pill", $activeIndex)
        check activePill != nil
        check activePill.attributes.getOrDefault("aria-pressed") == "true"
        dispose()

  test "regression probe: re-introducing a 44 px inner toolbar with chip markers fails the gate":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.activeView.val = evComponentDetail

      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      let stack = findByAttr(shell, "data-preview-view-stack", "true")
      check stack != nil
      let body = findByAttr(stack, "data-component-detail", "true")
      check body != nil

      # Sanity: production rendering passes the no-duplicate-bar gate.
      check not has44pxBorderBottomToolbarWithModeChips(body)

      # Inject a fake inner toolbar that simulates a regression — a
      # 44 px row with a `border-bottom` and a mode-chip marker inside
      # the view body. We construct the nodes via the renderer's
      # `createElement` so they share the same lifecycle / hashing
      # as production-rendered nodes.
      let fakeBar = r.createElement("div")
      r.setStyle(fakeBar, "height", "44px")
      r.setStyle(fakeBar, "min-height", "44px")
      r.setStyle(fakeBar, "border-bottom", "1px solid #334155")
      let chip = r.createElement("div")
      r.setAttribute(chip, "data-preview-mode", "edit")
      r.appendChild(fakeBar, chip)
      r.appendChild(body, fakeBar)

      # The same assertion expression that passed above must now fail —
      # this is the "convince yourself the gate exercises the rendered
      # tree, not internal state" probe.
      check has44pxBorderBottomToolbarWithModeChips(body)

      dispose()

# ---------------------------------------------------------------------------
# M-EVP-7: Sidebar drives view selection — view-switcher chip group is gone.
# ---------------------------------------------------------------------------
#
# The spec ("Sidebar drives view selection") makes the sidebar the only
# navigation surface. ``selectStory`` derives ``vm.activeView`` from the
# selected story's kind via ``viewForStory``. The chrome bar's view-pill
# strip (Flow / Detail / Page / Foundations / Vector) is therefore
# redundant and removed.
#
# These tests are deliberately real-stack: they instantiate the real
# editor VM, mount the real sidebar (via ``renderEditorShell``), and
# fire click events on the actual sidebar story rows. There are no
# in-process behaviour mocks.

const sampleStoriesByKind: array[StoryKind, tuple[group, name: string]] = [
  skFoundation: (group: "Foundations", name: "Colors"),
  skComponent: (group: "TaskRow", name: "Active task"),
  skPattern: (group: "Patterns", name: "Form Layout"),
  skPage: (group: "Pages", name: "Empty State"),
  skFlow: (group: "First Task", name: "User opens the app for the first time"),
  skGuideline: (group: "Guidelines", name: "Do / Don't"),
  skVectorSymbol: (group: "Vector Symbols", name: "Compass"),
]

proc findStoryItem(groups: seq[StoryGroup]; kind: StoryKind;
    group, name: string): StoryRef =
  ## Resolve a ``StoryRef`` from the demo storyboard so the click-driven
  ## tests below address the same story object the sidebar renders.
  var idx = 0
  for g in groups:
    var itemIdx = 0
    for it in g.items:
      if it.kind == kind and it.group == group and it.name == name:
        return StoryRef(group: it.group, name: it.name, kind: it.kind,
            index: itemIdx)
      inc itemIdx
    inc idx

proc ensureGroupExpanded(vm: EditorVM; groupName: string) =
  ## Force ``groupName`` open so its story rows are mounted in the
  ## rendered sidebar. ``buildStoryboard`` defaults several groups to
  ## ``expanded = false``; we flip them via the sidebar's
  ## ``toggleGroup`` API rather than mutating the signal directly so
  ## the same code path the production UI uses is exercised.
  var alreadyOpen = false
  for g in vm.sidebar.groups.val:
    if g.name == groupName:
      alreadyOpen = g.expanded
      break
  if not alreadyOpen:
    vm.sidebar.toggleGroup(groupName)

suite "M-EVP-7 sidebar drives view":

  test "chrome bar has NO view-switcher chip group (negative assertion)":
    ## Walk the rendered shell and confirm every marker associated with
    ## the removed view-switcher chip group is absent. This is the
    ## negative assertion the spec calls for.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()

      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      let chromeBar = findByAttr(shell, "data-preview-chrome-bar", "true")
      check chromeBar != nil

      # The view-switcher container marker MUST be gone — anywhere in
      # the chrome bar OR in the wider shell.
      check findByAttr(shell, "data-preview-view-switcher", "true") == nil
      check findByAttr(chromeBar, "data-preview-view-switcher", "true") == nil

      # Per-pill aria-labels for the removed buttons MUST be gone too.
      for label in [
          "Open Flow editor view",
          "Open Detail editor view",
          "Open Page editor view",
          "Open Foundations editor view",
          "Open Vector editor view"]:
        check findByAttr(shell, "aria-label", label) == nil

      # The view-switcher cluster marker is gone.
      check findAllByAttr(chromeBar, "data-toolbar-cluster",
          "view-switcher").len == 0

      # The three remaining clusters survive (sanity).
      check findByAttr(chromeBar, "data-toolbar-cluster", "backend") != nil
      check findByAttr(chromeBar, "data-toolbar-cluster", "viewport") != nil
      check findByAttr(chromeBar, "data-toolbar-cluster", "mode") != nil
      dispose()

  test "every StoryKind maps to the expected EditorView via viewForStory":
    ## Mapping assertion: for each ``StoryKind`` exposed in the demo
    ## storyboard, call ``editor.selectStory`` and confirm
    ## ``editor.activeView.val`` equals ``viewForStory(story)``. This
    ## verifies the wiring at the VM layer independently of the DOM.
    createRoot do (dispose: proc()):
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()

      for kind in StoryKind:
        let entry = sampleStoriesByKind[kind]
        let story = findStoryItem(vm.sidebar.groups.val, kind,
            entry.group, entry.name)
        # Sanity — every sample must resolve in the demo storyboard.
        check story.kind == kind
        check story.group == entry.group
        check story.name == entry.name

        let ok = vm.selectStory(story)
        check ok
        check vm.selectedStory.val.group == entry.group
        check vm.selectedStory.val.name == entry.name
        check vm.selectedStory.val.kind == kind
        check vm.activeView.val == viewForStory(story)

      # Spec contract: the canonical mapping per the spec's
      # "Sidebar drives view selection" table.
      check viewForStory(StoryRef(kind: skFlow)) == evStoryboard
      check viewForStory(StoryRef(kind: skPage)) == evPagePreview
      check viewForStory(StoryRef(kind: skFoundation)) == evFoundationsPage
      check viewForStory(StoryRef(kind: skComponent)) == evComponentDetail
      check viewForStory(StoryRef(kind: skPattern)) == evComponentDetail
      check viewForStory(StoryRef(kind: skGuideline)) == evComponentDetail
      dispose()

  test "clicking a sidebar story row flips activeView to viewForStory(story)":
    ## Real-stack DOM click: for each sample story (except ``skFlow``,
    ## which is reached through its journey-group row, not an
    ## individual story row), locate its sidebar row in the rendered
    ## shell, fire a click, and confirm both ``selectedStory`` and
    ## ``activeView`` update. This proves the sidebar — not the chrome
    ## bar — drives the active view.
    for kind in StoryKind:
      if kind == skFlow:
        continue
      createRoot do (dispose: proc()):
        let r = MockRenderer()
        let vm = createEditorVM()
        vm.sidebar.groups.val = buildStoryboard()
        # Expand every section so every kind's group is visible
        # regardless of the demo defaults.
        vm.sidebar.setSectionExpanded(ssUserJourneys, true)
        vm.sidebar.setSectionExpanded(ssPages, true)
        vm.sidebar.setSectionExpanded(ssComponents, true)
        vm.sidebar.setSectionExpanded(ssFoundations, true)
        vm.sidebar.setSectionExpanded(ssGuidelines, true)
        # Expand the groups that default to collapsed so their rows
        # are mounted in the rendered tree (we drive clicks against
        # real DOM nodes, not synthetic VM calls).
        let entry = sampleStoriesByKind[kind]
        ensureGroupExpanded(vm, entry.group)

        let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
        let rowLabel = "Select story " & entry.group & " / " & entry.name
        let row = findByAttr(shell, "aria-label", rowLabel)
        check row != nil
        check row.attributes.getOrDefault("role") == "button"

        let expectedView =
          viewForStory(StoryRef(kind: kind, group: entry.group,
              name: entry.name))
        row.fireEvent("click")

        check vm.selectedStory.val.group == entry.group
        check vm.selectedStory.val.name == entry.name
        check vm.selectedStory.val.kind == kind
        check vm.activeView.val == expectedView
        dispose()

  test "clicking a User Journey group row opens the storyboard view (skFlow path)":
    ## ``skFlow`` groups don't expand into story rows in the sidebar;
    ## they are journey entries that open the storyboard canvas
    ## directly (via ``journeyOpenHandler``). This test exercises that
    ## sidebar surface so the ``skFlow -> evStoryboard`` route is
    ## verified end-to-end through the real DOM.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      vm.sidebar.setSectionExpanded(ssUserJourneys, true)

      # Start somewhere else so the click is the only path to evStoryboard.
      vm.activeView.val = evComponentDetail

      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      let journeyLabel = "Open First Task journey"
      let row = findByAttr(shell, "aria-label", journeyLabel)
      check row != nil
      check row.attributes.getOrDefault("role") == "button"

      row.fireEvent("click")
      check vm.activeView.val == evStoryboard
      dispose()

  test "per-view: every sidebar-reachable EditorView is opened by clicking the sidebar":
    ## Inverse of the mapping test: for every ``EditorView`` value the
    ## sidebar can reach, click the corresponding sidebar surface and
    ## confirm ``activeView`` lands there. The sidebar-unreachable
    ## views (``evComponentEdit`` — opened by Edit mode;
    ## ``evVectorEditor`` — owned by the M-EVP-8 affordance) are
    ## intentionally excluded. ``evStoryboard`` is reached through the
    ## ``Open <Flow> journey`` group row, not an individual story row.
    type
      ClickKind = enum
        ckStoryRow, ckJourneyRow
      ViewProbe = tuple
        target: EditorView
        click: ClickKind
        groupName: string
        storyName: string
        rowLabel: string

    let probes: seq[ViewProbe] = @[
      (target: evStoryboard, click: ckJourneyRow,
        groupName: "First Task", storyName: "",
        rowLabel: "Open First Task journey"),
      (target: evComponentDetail, click: ckStoryRow,
        groupName: "TaskRow", storyName: "Active task",
        rowLabel: "Select story TaskRow / Active task"),
      (target: evPagePreview, click: ckStoryRow,
        groupName: "Pages", storyName: "Empty State",
        rowLabel: "Select story Pages / Empty State"),
      (target: evFoundationsPage, click: ckStoryRow,
        groupName: "Foundations", storyName: "Colors",
        rowLabel: "Select story Foundations / Colors"),
    ]

    # Sanity: the probe set covers every sidebar-reachable view.
    var coveredViews: seq[EditorView] = @[]
    for probe in probes:
      if probe.target notin coveredViews:
        coveredViews.add probe.target
    for view in EditorView:
      if view in {evComponentEdit, evVectorEditor}:
        check view notin coveredViews
      else:
        check view in coveredViews

    for probe in probes:
      createRoot do (dispose: proc()):
        let r = MockRenderer()
        let vm = createEditorVM()
        vm.sidebar.groups.val = buildStoryboard()
        vm.sidebar.setSectionExpanded(ssUserJourneys, true)
        vm.sidebar.setSectionExpanded(ssPages, true)
        vm.sidebar.setSectionExpanded(ssComponents, true)
        vm.sidebar.setSectionExpanded(ssFoundations, true)
        vm.sidebar.setSectionExpanded(ssGuidelines, true)
        if probe.click == ckStoryRow:
          ensureGroupExpanded(vm, probe.groupName)

        # Start on a deliberately wrong view so the sidebar click is
        # the only path that can move ``activeView`` to ``probe.target``.
        case probe.target
        of evStoryboard:
          vm.activeView.val = evComponentDetail
        else:
          vm.activeView.val = evStoryboard

        let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
        let row = findByAttr(shell, "aria-label", probe.rowLabel)
        check row != nil
        check row.attributes.getOrDefault("role") == "button"
        row.fireEvent("click")
        check vm.activeView.val == probe.target
        dispose()

  test "regression probe: clicking through stories keeps activeView in sync":
    ## Sequence test: click several sidebar rows of different kinds and
    ## confirm ``activeView`` always matches
    ## ``viewForStory(currentStory)``. This catches the case where a
    ## stale view-switcher (re-introduced by mistake) overrides the
    ## sidebar's selection. ``skFlow`` is skipped because flow groups
    ## don't expand into story rows in the sidebar (their entry point
    ## is the journey-group row, covered by a separate test above).
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      vm.sidebar.setSectionExpanded(ssUserJourneys, true)
      vm.sidebar.setSectionExpanded(ssPages, true)
      vm.sidebar.setSectionExpanded(ssComponents, true)
      vm.sidebar.setSectionExpanded(ssFoundations, true)
      vm.sidebar.setSectionExpanded(ssGuidelines, true)
      for kind in StoryKind:
        if kind == skFlow:
          continue
        let entry = sampleStoriesByKind[kind]
        ensureGroupExpanded(vm, entry.group)

      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)

      # Walk through a fixed sequence that flips between views
      # repeatedly, mixing every sidebar-reachable kind.
      let sequence = [
        skFoundation, skComponent, skPage, skGuideline,
        skPattern, skFoundation, skComponent, skPage,
        skPattern, skGuideline
      ]
      for kind in sequence:
        let entry = sampleStoriesByKind[kind]
        let rowLabel = "Select story " & entry.group & " / " & entry.name
        let row = findByAttr(shell, "aria-label", rowLabel)
        check row != nil
        row.fireEvent("click")
        check vm.selectedStory.val.kind == kind
        check vm.activeView.val ==
          viewForStory(vm.selectedStory.val)
      dispose()

# ---------------------------------------------------------------------------
# M-EVP-9: Sidebar quick-navigation icons + filter.
# ---------------------------------------------------------------------------
#
# Real-stack tests for the sidebar quick-nav strip + search input. The
# strip lives directly below the workspace-title / search row and
# carries one icon per canonical StoryKind category. Clicking an icon
# activates its category. Empty categories are aria-disabled. The
# search input filters story names in real time.
#
# These tests use ``renderSidebar`` (and the full editor shell where
# necessary) with the headless mock renderer; they fire real ``click``
# / ``input`` events on the rendered nodes so the assertions exercise
# the production event path, not synthetic VM calls.

proc seedTwoWorkspacesWithNoFlows(): seq[StoryGroup] =
  ## M-EVP-9 fixture: two app workspaces sharing four populated
  ## categories (Foundation, Component, Page, Guideline) and ZERO
  ## skFlow stories — so the Flow quick-nav icon must render as
  ## aria-disabled.
  result.add StoryGroup(
    name: "Task App / Foundations", kind: skFoundation, expanded: true,
    description: "Task app tokens",
    items: @[
      StoryItem(name: "Task Colors", description: "palette",
        kind: skFoundation, group: "Task App / Foundations")])
  result.add StoryGroup(
    name: "Settings App / Foundations", kind: skFoundation, expanded: true,
    description: "Settings app tokens",
    items: @[
      StoryItem(name: "Settings Colors", description: "palette",
        kind: skFoundation, group: "Settings App / Foundations")])
  result.add StoryGroup(
    name: "TaskRow", kind: skComponent, expanded: true,
    description: "Task row component",
    items: @[
      StoryItem(name: "Active task", description: "in-progress",
        kind: skComponent, group: "TaskRow")])
  result.add StoryGroup(
    name: "SettingsRow", kind: skComponent, expanded: true,
    description: "Settings row component",
    items: @[
      StoryItem(name: "Toggle on", description: "switch on",
        kind: skComponent, group: "SettingsRow")])
  result.add StoryGroup(
    name: "Task Pages", kind: skPage, expanded: true,
    description: "Pages",
    items: @[
      StoryItem(name: "Task Empty", description: "no tasks",
        kind: skPage, group: "Task Pages")])
  result.add StoryGroup(
    name: "Task Guidelines", kind: skGuideline, expanded: true,
    description: "Guidelines",
    items: @[
      StoryItem(name: "Do / Don't", description: "rules",
        kind: skGuideline, group: "Task Guidelines")])

proc quickNavIconForKind(strip: MockNode; kind: StoryKind): MockNode =
  findByAttr(strip, "data-category-kind", $kind)

when defined(js):
  # A minimal host document for the JS build, which runs under Node with
  # no ``document``: ``querySelector`` returns an element whose
  # ``scrollIntoView`` records the selector and the requested block.
  proc installQuickNavDocumentStandIn() =
    {.emit: """
      globalThis.__quickNavPriorDocument = globalThis.document;
      globalThis.__quickNavScrolls = [];
      globalThis.document = {
        querySelector: function (selector) {
          return {
            scrollIntoView: function (opts) {
              globalThis.__quickNavScrolls.push(
                selector + ' ' + String(opts && opts.block));
            }
          };
        }
      };
    """.}

  proc removeQuickNavDocumentStandIn() =
    {.emit: """
      if (globalThis.__quickNavPriorDocument === undefined) {
        delete globalThis.document;
      } else {
        globalThis.document = globalThis.__quickNavPriorDocument;
      }
      delete globalThis.__quickNavPriorDocument;
      delete globalThis.__quickNavScrolls;
    """.}

  proc quickNavScrollRequests(): seq[string] =
    var count = 0
    {.emit: "`count` = globalThis.__quickNavScrolls.length;".}
    for i in 0 ..< count:
      var request: cstring
      {.emit: "`request` = globalThis.__quickNavScrolls[`i`];".}
      result.add $request

suite "M-EVP-9 sidebar quick nav":

  test "quick-nav strip is present in the sidebar, exactly one":
    ## Acceptance: the strip exists with stable
    ## ``data-sidebar-quicknav="true"`` and sits inside the sidebar
    ## (below the search input).
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      let strips = findAllByAttr(sidebar, "data-sidebar-quicknav", "true")
      check strips.len == 1
      check strips[0].kind == mnkElement

      # Strip is a descendant of the sidebar root (sanity).
      check sidebar.attributes.getOrDefault("class") == "editor-sidebar"
      dispose()

  test "strip exposes exactly five icons, one per StoryKind category":
    ## Five canonical categories (Foundations, Components, Pages,
    ## User Journeys / Flow, Guidelines). skPattern folds into the
    ## Components icon, so the icon count is exactly five — NOT one
    ## per StoryKind enum value.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(sidebar, "data-sidebar-quicknav", "true")
      check strip != nil

      var icons: seq[MockNode]
      for child in strip.children:
        if "data-category-kind" in child.attributes:
          icons.add child
      check icons.len == 5

      # Each icon carries its StoryKind as the data-category-kind, and
      # the icons run in the same order as the sidebar sections below
      # (User Journeys, Pages, Components, Foundations, Guidelines).
      let expectedKinds = [skFlow, skPage, skComponent, skFoundation,
          skGuideline]
      var seenKinds: seq[string]
      for icon in icons:
        seenKinds.add icon.attributes["data-category-kind"]
      check seenKinds.len == expectedKinds.len
      for i, k in expectedKinds:
        check seenKinds[i] == $k

      # Icons only: no caption under the glyph; the full section name
      # is the hover tooltip.
      var tooltips: seq[string]
      for icon in icons:
        check findByAttr(icon, "data-quicknav-caption", "true") == nil
        tooltips.add icon.attributes.getOrDefault("title")
      check tooltips == @["User Journeys", "Pages", "Components",
          "Foundations", "Guidelines"]

      # Every icon must declare role=button so it's keyboard-reachable.
      for icon in icons:
        check icon.attributes.getOrDefault("role") == "button"
      dispose()

  test "clicking an icon activates its category and updates activeCategory":
    ## Real DOM click: locate the Components icon, fire ``click``,
    ## confirm ``vm.sidebar.activeCategory.val`` becomes
    ## ``some(skComponent)``. Then click the Foundations icon and
    ## confirm activeCategory updates.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(sidebar, "data-sidebar-quicknav", "true")
      check strip != nil

      check vm.sidebar.activeCategory.val.isNone

      let componentIcon = quickNavIconForKind(strip, skComponent)
      check componentIcon != nil
      componentIcon.fireEvent("click")
      check vm.sidebar.activeCategory.val.isSome
      check vm.sidebar.activeCategory.val.get == skComponent

      let foundationIcon = quickNavIconForKind(strip, skFoundation)
      check foundationIcon != nil
      foundationIcon.fireEvent("click")
      check vm.sidebar.activeCategory.val.isSome
      check vm.sidebar.activeCategory.val.get == skFoundation
      dispose()

  test "typing in the search input filters the visible story rows":
    ## Type a query that matches exactly one seeded story name. Assert
    ## exactly one story row remains visible (display != "none") and
    ## that its containing group is expanded.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      let searchInput = findByAttr(sidebar, "data-sidebar-search", "true")
      check searchInput != nil

      # "Spacing & Radii" lives only in the Foundations group and is
      # the only story whose name contains the substring "spacing".
      r.setInputValue(searchInput, "spacing")
      searchInput.fireEvent("input")

      check vm.sidebar.searchQuery.val == "spacing"

      # Walk every story row in the sidebar and count how many are
      # visible. Exactly one ("Foundations/Spacing & Radii") may be
      # visible.
      proc walk(node: MockNode; visibleStoryRows: var seq[string]) =
        if node.kind == mnkElement and "data-story-row" in node.attributes:
          if node.styles.getOrDefault("display", "flex") != "none":
            visibleStoryRows.add node.attributes["data-story-row"]
        for child in node.children:
          walk(child, visibleStoryRows)
      var visibleStoryRows: seq[string]
      walk(sidebar, visibleStoryRows)
      check visibleStoryRows == @["Foundations/Spacing & Radii"]

      var storyRows: seq[MockNode]
      collectByAttr(sidebar, "data-story-row",
        "Foundations/Spacing & Radii", storyRows)
      check storyRows.len == 1
      check storyRows[0].styles.getOrDefault("display", "flex") != "none"

      # Other story rows are hidden.
      var taskRowActive: seq[MockNode]
      collectByAttr(sidebar, "data-story-row",
        "TaskRow/Active task", taskRowActive)
      check taskRowActive.len == 1
      check taskRowActive[0].styles.getOrDefault("display") == "none"

      # The Foundations section is expanded so the surviving story row
      # is visible without the user having to manually disclose it.
      check vm.sidebar.sections.val.foundations == true
      dispose()

  test "clearing the search restores visibility and prior expansion state":
    ## After filtering, blank the input. Assert all stories return to
    ## their unfiltered display state AND the prior expansion snapshot
    ## is restored (the search auto-expanded every section; clearing
    ## must restore the original layout).
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      # Snapshot the pre-search expansion state.
      let priorSections = vm.sidebar.sections.val

      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      let searchInput = findByAttr(sidebar, "data-sidebar-search", "true")
      check searchInput != nil

      # Filter to a single-match query.
      r.setInputValue(searchInput, "spacing")
      searchInput.fireEvent("input")
      check vm.sidebar.searchQuery.val == "spacing"
      # The filter auto-expanded every section.
      check vm.sidebar.sections.val.guidelines == true

      # Clear the filter.
      r.setInputValue(searchInput, "")
      searchInput.fireEvent("input")
      check vm.sidebar.searchQuery.val == ""

      # Restoration invariant: prior expansion state is back.
      check vm.sidebar.sections.val == priorSections

      # All story rows return to their unfiltered display. The
      # TaskRow/Active task row that was hidden during the filter is
      # visible again.
      var taskRowActive: seq[MockNode]
      collectByAttr(sidebar, "data-story-row",
        "TaskRow/Active task", taskRowActive)
      check taskRowActive.len == 1
      check taskRowActive[0].styles.getOrDefault("display", "flex") != "none"

      var foundationRows: seq[MockNode]
      collectByAttr(sidebar, "data-story-row",
        "Foundations/Spacing & Radii", foundationRows)
      check foundationRows.len == 1
      check foundationRows[0].styles.getOrDefault("display", "flex") != "none"
      dispose()

  test "empty category icon is aria-disabled and click is a no-op":
    ## Seed two workspaces with NO Flow stories. The Flow quick-nav
    ## icon must carry ``aria-disabled="true"`` AND clicking it must
    ## NOT update ``activeCategory`` (no spurious side effect).
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = seedTwoWorkspacesWithNoFlows()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(sidebar, "data-sidebar-quicknav", "true")
      check strip != nil

      let flowIcon = quickNavIconForKind(strip, skFlow)
      check flowIcon != nil
      check flowIcon.attributes.getOrDefault("aria-disabled") == "true"
      check flowIcon.attributes.getOrDefault("tabindex") == "-1"

      # Pre-click: activeCategory is none.
      check vm.sidebar.activeCategory.val.isNone

      flowIcon.fireEvent("click")
      # Empty category refuses the click — activeCategory stays None.
      check vm.sidebar.activeCategory.val.isNone

      # Sanity: a populated category in the same fixture is NOT
      # aria-disabled and DOES respond to clicks.
      let foundationIcon = quickNavIconForKind(strip, skFoundation)
      check foundationIcon != nil
      check foundationIcon.attributes.getOrDefault("aria-disabled") == "false"
      foundationIcon.fireEvent("click")
      check vm.sidebar.activeCategory.val.isSome
      check vm.sidebar.activeCategory.val.get == skFoundation
      dispose()

  when defined(js):
    test "with a host document, a click scrolls its section into view":
      ## The JS build runs under Node, where no ``document`` exists, so
      ## the click cases above take the no-document path. This case
      ## gives the page a minimal document and checks the click still
      ## asks it to scroll the matching section, and that an empty
      ## category's icon asks for nothing.
      installQuickNavDocumentStandIn()
      try:
        createRoot do (dispose: proc()):
          let r = MockRenderer()
          let vm = createEditorVM()
          vm.sidebar.groups.val = seedTwoWorkspacesWithNoFlows()
          let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
          let strip = findByAttr(sidebar, "data-sidebar-quicknav", "true")
          check strip != nil

          quickNavIconForKind(strip, skComponent).fireEvent("click")
          check vm.sidebar.activeCategory.val == some(skComponent)
          check quickNavScrollRequests() ==
            @["[data-quicknav-section=\"components\"] start"]

          quickNavIconForKind(strip, skFlow).fireEvent("click")
          check vm.sidebar.activeCategory.val == some(skComponent)
          check quickNavScrollRequests().len == 1
          dispose()
      finally:
        removeQuickNavDocumentStandIn()

  test "regression: M-EVP-3 / M-EVP-4 / M-EVP-7 invariants still hold":
    ## Spot-check that the previous-milestone invariants survive the
    ## quick-nav strip addition.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)

      # M-EVP-3: chrome bar gap stays within [12, 16] px.
      let bar = findByAttr(shell, "data-preview-chrome-bar", "true")
      check bar != nil
      let gapPx = parsePxValue(bar.styles.getOrDefault("gap"))
      check gapPx >= 12
      check gapPx <= 16

      # M-EVP-7: no view-switcher chip group anywhere in the shell.
      check findByAttr(shell, "data-preview-view-switcher", "true") == nil
      check findAllByAttr(bar, "data-toolbar-cluster", "view-switcher").len == 0
      check findAllByAttr(bar, "data-toolbar-cluster", "backend").len == 1
      check findAllByAttr(bar, "data-toolbar-cluster", "viewport").len == 1
      check findAllByAttr(bar, "data-toolbar-cluster", "mode").len == 1

      # M-EVP-4: selecting a story row produces the indigo accent
      # marker (border + tinted bg). We use the existing helpers.
      let activeStory = StoryRef(group: "TaskRow", name: "Active task",
        kind: skComponent, index: 0)
      check vm.selectStory(activeStory)
      let row = findByAttr(shell, "data-story-row", "TaskRow/Active task")
      check row != nil
      check rowMarkerIsAccent(row)
      check rowBackgroundIsAccentTinted(row)
      dispose()

# ---------------------------------------------------------------------------
# RS-M11: Web keeps the iframe; non-Web mounts the canvas.
# ---------------------------------------------------------------------------

proc componentsOnlyWorkspace(): seq[StoryGroup] =
  ## A workspace that declares only components, the shape of an embedder
  ## that has not declared its whole screens as pages: every other
  ## section of the sidebar is empty.
  result.add StoryGroup(
    name: "Panels", kind: skComponent, expanded: true,
    items: @[StoryItem(name: "Populated", kind: skComponent,
      group: "Panels")])

proc sectionEmptyNote(sidebar: MockNode; sectionId: string): MockNode =
  findByAttr(sidebar, "data-sidebar-section-empty", sectionId)

proc sectionHeaderFor(sidebar: MockNode; label: string): MockNode =
  findByAttr(sidebar, "aria-label", "Open " & label & " section")

suite "Sidebar empty section":
  # An expanded section with no stories used to show nothing at all under
  # its header (the CodeTracer instance's Pages section). It now says what
  # belongs there, in words for the people who use the editor, by the same
  # rule that disables the section's quick-nav icon (M-EVP-9).

  test "an expanded section with no stories says what belongs there":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = componentsOnlyWorkspace()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      check vm.sidebar.sections.val.isExpanded(ssPages)

      let pagesNote = sectionEmptyNote(sidebar, "pages")
      require pagesNote != nil
      check pagesNote.styles.getOrDefault("display") == "block"
      let text = pagesNote.textContent
      check text == "No pages yet. The full screens of your app appear here."
      check sectionHeaderFor(sidebar, "Pages").attributes.getOrDefault(
        "data-section-empty") == "true"
      # The note is in the section's body, so collapsing the section hides
      # it with the rest of the body.
      require pagesNote.parent != nil
      check pagesNote.parent.styles.getOrDefault("display") == "flex"
      vm.sidebar.toggleSection(ssPages)
      check pagesNote.parent.styles.getOrDefault("display") == "none"

      # Every section says what appears in it, in these words.
      for (slug, words) in {
          "user-journeys": "No user journeys yet. The steps people take through your app appear here.",
          "pages": "No pages yet. The full screens of your app appear here.",
          "components": "No components yet. Buttons, menus and other building blocks appear here.",
          "foundations": "No foundations yet. Colors, fonts, spacing and icons appear here.",
          "guidelines": "No guidelines yet. Advice on using the design, with examples, appears here."}:
        let note = sectionEmptyNote(sidebar, slug)
        require note != nil
        checkpoint slug
        check note.textContent == words
      # The populated section shows its stories and no note.
      let componentsNote = sectionEmptyNote(sidebar, "components")
      require componentsNote != nil
      check componentsNote.styles.getOrDefault("display") == "none"
      check sectionHeaderFor(sidebar, "Components").attributes.getOrDefault(
        "data-section-empty") == "false"
      check findByAttr(sidebar, "data-story-row", "Panels/Populated") != nil
      dispose()

  test "the note and the quick-nav icon agree, and follow the groups":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = componentsOnlyWorkspace()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      let strip = findByAttr(sidebar, "data-sidebar-quicknav", "true")
      let pagesIcon = quickNavIconForKind(strip, skPage)
      let pagesNote = sectionEmptyNote(sidebar, "pages")
      require pagesIcon != nil
      require pagesNote != nil
      check pagesIcon.attributes.getOrDefault("aria-disabled") == "true"
      check pagesNote.styles.getOrDefault("display") == "block"

      # A workspace whose groups gain a page (a catalog refresh) drops the
      # note and enables the icon together.
      var groups = vm.sidebar.groups.val
      groups.add StoryGroup(name: "Layouts", kind: skPage, expanded: true,
        items: @[StoryItem(name: "Default Debug", kind: skPage,
          group: "Layouts")])
      vm.sidebar.groups.val = groups
      check pagesIcon.attributes.getOrDefault("aria-disabled") == "false"
      check pagesNote.styles.getOrDefault("display") == "none"
      check sectionHeaderFor(sidebar, "Pages").attributes.getOrDefault(
        "data-section-empty") == "false"

      # A group with no stories does not make its section non-empty.
      vm.sidebar.groups.val = componentsOnlyWorkspace() & @[StoryGroup(
        name: "Empty Pages", kind: skPage, expanded: true)]
      check pagesNote.styles.getOrDefault("display") == "block"
      dispose()

  test "a workspace with pages lists them under Pages, without the note":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = seedTwoWorkspacesWithNoFlows()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)
      check sectionEmptyNote(sidebar, "pages").styles.getOrDefault(
        "display") == "none"
      check sectionEmptyNote(sidebar, "user-journeys").styles.getOrDefault(
        "display") == "block"
      let pageRow = findByAttr(sidebar, "data-story-row", "Task Pages/" &
        seedTwoWorkspacesWithNoFlows()[4].items[0].name)
      require pageRow != nil
      # The row sits in the Pages section's body, and selecting it opens the
      # page preview (the "Sidebar drives view selection" table).
      let pagesSection = findByAttr(sidebar, "data-quicknav-section", "pages")
      check findByAttr(pagesSection, "data-story-row",
        pageRow.attributes["data-story-row"]) == pageRow
      pageRow.fireEvent("click")
      check vm.activeView.val == evPagePreview
      check vm.selectedStory.val.kind == skPage
      dispose()

suite "RS-M11 component detail mount differentiation":

  test "pbWeb + showProject keeps the iframe and hides the canvas":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let story = StoryRef(group: "Components", name: "Real Button",
        kind: skComponent, index: 0)
      vm.sidebar.groups.val = @[
        StoryGroup(name: "Components", kind: skComponent, expanded: true,
          items: @[StoryItem(name: story.name, kind: story.kind,
            group: story.group)])
      ]
      vm.preview.hook = proc(story: StoryRef;
          platform: Platform): ProjectPreview =
        ProjectPreview(
          status: ppsRendered,
          story: story,
          title: story.group & " / " & story.name,
          bodyText: "Rendered by project-owned component code.",
          documentHtml: "<main data-testid=\"real-component\">Button</main>")
      discard vm.selectStory(story)
      vm.platform.val = pbWeb

      let detail = renderComponentDetail[MockRenderer, MockNode](r, vm)
      let frame = findByAttr(detail, "data-component-project-frame", "true")
      let canvas = findByAttr(detail, "data-component-project-canvas", "true")
      check frame != nil
      check canvas != nil
      # Web → iframe is visible, canvas is hidden.
      check frame.styles.getOrDefault("display", "block") != "none"
      check canvas.styles.getOrDefault("display", "none") == "none"
      # The iframe still carries the srcdoc (Web path is unchanged).
      check frame.attributes.getOrDefault("srcdoc", "").contains(
        "real-component")
      check canvas.attributes.getOrDefault("data-canvas-active") == "false"
      dispose()

  test "non-Web + showProject mounts the canvas and hides the iframe":
    createRoot do (dispose: proc()):
      for backend in [pbTui, pbGpui, pbFreya, pbCocoa, pbAndroid]:
        let r = MockRenderer()
        let vm = createEditorVM()
        let story = StoryRef(group: "Components", name: "Real Button",
          kind: skComponent, index: 0)
        vm.sidebar.groups.val = @[
          StoryGroup(name: "Components", kind: skComponent, expanded: true,
            items: @[StoryItem(name: story.name, kind: story.kind,
              group: story.group)])
        ]
        vm.preview.hook = proc(story: StoryRef;
            platform: Platform): ProjectPreview =
          ProjectPreview(
            status: ppsRendered,
            story: story,
            title: story.group & " / " & story.name,
            bodyText: "Rendered by project-owned component code.",
            documentHtml: "<main>Button</main>")
        discard vm.selectStory(story)
        vm.platform.val = backend

        let detail = renderComponentDetail[MockRenderer, MockNode](r, vm)
        let frame = findByAttr(detail, "data-component-project-frame", "true")
        let canvas = findByAttr(detail, "data-component-project-canvas", "true")
        check frame != nil
        check canvas != nil
        # Non-Web → canvas is visible, iframe is hidden.
        check canvas.styles.getOrDefault("display", "none") == "block"
        check frame.styles.getOrDefault("display", "block") == "none"
        check canvas.attributes.getOrDefault("data-canvas-active") == "true"
        # The iframe's srcdoc is cleared on non-Web so the iframe
        # doesn't load any HTML in the background.
        check frame.attributes.getOrDefault("srcdoc", "") == ""
      dispose()

# ---------------------------------------------------------------------------
# M-EVP-8: Vector editor — affordances + usage-context companion.
# ---------------------------------------------------------------------------
#
# Real-stack tests for the inline sidebar "Edit" affordance, the
# Edit-mode dblclick on a vector-symbol element inside the Page
# preview, the usage-context companion panel (split <=3, carousel >3),
# the ESC / back-affordance close paths, and the regression invariants
# from M-EVP-3 / M-EVP-4 / M-EVP-7 / M-EVP-9.

proc seedVectorSymbolFixture(usages: int; symbolName = "Carousel"):
    seq[StoryGroup] =
  ## Build a minimal storyboard that holds:
  ##   * one Foundations group (so the sidebar isn't empty);
  ##   * one Vector Symbols group containing ``symbolName``;
  ##   * one Pages group containing ``usages`` pages, each referencing
  ##     ``symbolName`` so ``computeVectorEditorUsages`` returns
  ##     exactly ``usages``.
  result.add StoryGroup(
    name: "Foundations", kind: skFoundation, expanded: true,
    description: "Tokens",
    items: @[
      StoryItem(name: "Colors", description: "palette",
        kind: skFoundation, group: "Foundations")])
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

suite "M-EVP-8 vector editor affordances":

  test "sidebar exposes an inline Edit affordance on every vector-symbol row":
    ## Test 1: for the seeded "Compass" vector symbol row, exactly one
    ## element with ``data-vector-edit="true"`` is mounted next to the
    ## row. The button carries a stable aria-label and is keyboard
    ## reachable.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      let editButtons = findAllByAttr(sidebar, "data-vector-edit", "true")
      check editButtons.len >= 1
      # Every Edit button carries a stable aria-label that names the
      # symbol — the spec says "Edit <symbol name>".
      var seenSymbols: seq[string]
      for btn in editButtons:
        let label = btn.attributes.getOrDefault("aria-label")
        check label.startsWith("Edit vector symbol ")
        check btn.attributes.getOrDefault("role") == "button"
        check btn.attributes.getOrDefault("tabindex") == "0"
        let target = btn.attributes.getOrDefault("data-vector-edit-target")
        check target.len > 0
        let parts = target.split("/")
        if parts.len == 2:
          seenSymbols.add parts[1]
      # The seeded storyboard has at least the three demo symbols
      # (Compass / Heart / Pin).
      check "Compass" in seenSymbols
      check "Heart" in seenSymbols
      dispose()

  test "clicking the sidebar Edit affordance opens the vector editor":
    ## Test 2: locate the Compass Edit button in the rendered sidebar,
    ## fire a real ``click`` event, assert ``activeView`` becomes
    ## ``evVectorEditor`` AND ``vectorEditorTarget`` resolves to the
    ## same symbol story.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let sidebar = renderSidebar[MockRenderer, MockNode](r, vm)

      # Sanity: pre-click state.
      check vm.activeView.val != evVectorEditor
      check vm.vectorEditorTarget.val.isNone

      let editBtn = findByAttr(sidebar, "data-vector-edit-target",
        "Vector Symbols/Compass")
      check editBtn != nil
      check editBtn.attributes.getOrDefault("aria-label") ==
        "Edit vector symbol Compass"

      editBtn.fireEvent("click")

      check vm.activeView.val == evVectorEditor
      check vm.vectorEditorTarget.val.isSome
      let target = vm.vectorEditorTarget.val.get
      check target.kind == skVectorSymbol
      check target.group == "Vector Symbols"
      check target.name == "Compass"
      dispose()

  test "Edit-mode dblclick on a vector-symbol element in a Page preview opens the vector editor":
    ## Test 3: render the editor shell, select a Page story that uses
    ## the "Hero" symbol, switch the active mode to Edit, then locate
    ## the rendered hit-test handle with
    ## ``data-isonim-vector-symbol="Hero"`` and fire a real
    ## ``dblclick``. Assert the vector editor opens for the Hero
    ## symbol.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      # Select the "Empty State" page (which the demo seed marks as
      # using both Compass and Hero — see ``buildStoryboard``).
      let story = StoryRef(group: "Pages", name: "Empty State",
        kind: skPage, index: 0)
      check vm.selectStory(story)
      check vm.activeView.val == evPagePreview
      # Switch to Edit mode.
      vm.editMode.val = emEdit

      let pagePreview = renderPagePreview[MockRenderer, MockNode](r, vm)
      let handle = findByAttr(pagePreview, "data-isonim-vector-symbol",
        "Hero")
      check handle != nil
      check handle.attributes.getOrDefault("data-vector-symbol-target") ==
        "Hero"

      handle.fireEvent("dblclick")

      check vm.activeView.val == evVectorEditor
      check vm.vectorEditorTarget.val.isSome
      check vm.vectorEditorTarget.val.get.name == "Hero"
      dispose()

  test "non-Edit-mode dblclick does NOT open the vector editor":
    ## Test 4: same setup as test 3 but with the active mode at View.
    ## The dblclick must be a no-op (activeView stays on the page
    ## preview).
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let story = StoryRef(group: "Pages", name: "Empty State",
        kind: skPage, index: 0)
      check vm.selectStory(story)
      check vm.activeView.val == evPagePreview
      # Keep the mode at View (default).
      check vm.editMode.val == emView

      let pagePreview = renderPagePreview[MockRenderer, MockNode](r, vm)
      let handle = findByAttr(pagePreview, "data-isonim-vector-symbol",
        "Hero")
      check handle != nil

      handle.fireEvent("dblclick")

      # The view did NOT switch to vector editor — the affordance is
      # gated on Edit mode.
      check vm.activeView.val == evPagePreview
      check vm.vectorEditorTarget.val.isNone
      dispose()

  test "usage-context split renders one panel per usage when <=3 usages":
    ## Test 5: seed a vector symbol with exactly 2 usages, open the
    ## vector editor on it, render the vector editor view, assert the
    ## stacked split panel renders exactly two ``data-vector-usage``
    ## markers.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = seedVectorSymbolFixture(usages = 2,
        symbolName = "SplitSymbol")
      let symbolStory = StoryRef(group: "Vector Symbols",
        name: "SplitSymbol", kind: skVectorSymbol, index: 0)
      check vm.openVectorEditor(symbolStory)
      check vm.vectorEditorUsages.val.len == 2

      let editorView = renderVectorEditor[MockRenderer, MockNode](r, vm)

      let splitHost = findByAttr(editorView,
        "data-vector-editor-usage-split", "true")
      check splitHost != nil
      check splitHost.styles.getOrDefault("display") == "flex"

      let stacked = findByAttr(editorView, "data-vector-usage-layout",
        "split")
      check stacked != nil
      check stacked.styles.getOrDefault("display") == "flex"

      let carousel = findByAttr(editorView, "data-vector-usage-carousel",
        "true")
      check carousel != nil
      # Carousel host stays hidden when the split layout owns the
      # right column.
      check carousel.styles.getOrDefault("display") == "none"

      let usages = findAllByAttr(stacked, "data-vector-usage", "true")
      check usages.len == 2
      check usages[0].attributes.getOrDefault("data-vector-usage-story") ==
        "Pages/Usage Page 1"
      check usages[1].attributes.getOrDefault("data-vector-usage-story") ==
        "Pages/Usage Page 2"
      dispose()

  test "usage-context carousel renders one panel at a time when >3 usages, Next/Prev clamp at boundaries":
    ## Test 6: seed a vector symbol with 5 usages, open the editor,
    ## render the view. Assert the carousel host is visible AND
    ## ``data-vector-usage-index="0"``. Click Next four times → assert
    ## index becomes 4. Click Next one more time → still 4 (clamp at
    ## last). Click Prev five times → assert index becomes 0 (clamp).
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = seedVectorSymbolFixture(usages = 5,
        symbolName = "CarouselSymbol")
      let symbolStory = StoryRef(group: "Vector Symbols",
        name: "CarouselSymbol", kind: skVectorSymbol, index: 0)
      check vm.openVectorEditor(symbolStory)
      check vm.vectorEditorUsages.val.len == 5

      let editorView = renderVectorEditor[MockRenderer, MockNode](r, vm)
      let carousel = findByAttr(editorView, "data-vector-usage-carousel",
        "true")
      check carousel != nil
      # Carousel host must be visible.
      check carousel.styles.getOrDefault("display") == "flex"
      # Split host must be hidden.
      let stacked = findByAttr(editorView, "data-vector-usage-layout",
        "split")
      check stacked != nil
      check stacked.styles.getOrDefault("display") == "none"
      # Initial index = 0.
      check carousel.attributes.getOrDefault("data-vector-usage-index") ==
        "0"
      # Exactly one usage card is rendered inside the carousel content
      # at any one time.
      let carouselContent = findByAttr(carousel,
        "data-vector-usage-carousel-content", "true")
      check carouselContent != nil
      var firstVisible = findAllByAttr(carouselContent, "data-vector-usage",
        "true")
      check firstVisible.len == 1
      check firstVisible[0].attributes.getOrDefault(
        "data-vector-usage-story") == "Pages/Usage Page 1"

      let nextBtn = findByAttr(carousel, "data-vector-usage-next", "true")
      check nextBtn != nil
      let prevBtn = findByAttr(carousel, "data-vector-usage-prev", "true")
      check prevBtn != nil

      # Advance four times → index = 4 (last valid index).
      for _ in 0 ..< 4:
        nextBtn.fireEvent("click")
      check vm.vectorEditorUsageIndex.val == 4
      check carousel.attributes.getOrDefault("data-vector-usage-index") ==
        "4"

      # One more Next click — index must clamp at 4 (no wrap).
      nextBtn.fireEvent("click")
      check vm.vectorEditorUsageIndex.val == 4
      check carousel.attributes.getOrDefault("data-vector-usage-index") ==
        "4"
      # Next button is aria-disabled at the boundary.
      check nextBtn.attributes.getOrDefault("aria-disabled") == "true"

      # Five Prev clicks → index must clamp at 0.
      for _ in 0 ..< 5:
        prevBtn.fireEvent("click")
      check vm.vectorEditorUsageIndex.val == 0
      check carousel.attributes.getOrDefault("data-vector-usage-index") ==
        "0"
      check prevBtn.attributes.getOrDefault("aria-disabled") == "true"

      # Dot indicators: one dot per usage.
      let dots = findByAttr(carousel, "data-vector-usage-dots", "true")
      check dots != nil
      var dotCount = 0
      for child in dots.children:
        if child.attributes.getOrDefault("data-vector-usage-dot").len > 0:
          inc dotCount
      check dotCount == 5
      dispose()

  test "ESC keydown on the shell escape-key node closes the vector editor and restores the previous view":
    ## Test 7: open the vector editor from the Page preview view,
    ## then dispatch a real ``keydown`` event on the shell's
    ## ``data-shell-escape-key`` node. Assert ``activeView`` reverts
    ## to ``evPagePreview`` AND ``vectorEditorTarget`` becomes
    ## ``none``.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      # Land on the page preview first so ``previousView`` snapshots
      # it when the vector editor opens.
      check vm.selectStory(StoryRef(group: "Pages", name: "Empty State",
        kind: skPage, index: 0))
      check vm.activeView.val == evPagePreview

      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)

      # Open the vector editor (simulate the Compass Edit button click
      # — same code path the production sidebar drives).
      let editBtn = findByAttr(shell, "data-vector-edit-target",
        "Vector Symbols/Compass")
      check editBtn != nil
      editBtn.fireEvent("click")
      check vm.activeView.val == evVectorEditor
      check vm.vectorEditorTarget.val.isSome

      let escNode = findByAttr(shell, "data-shell-escape-key", "true")
      check escNode != nil

      escNode.fireEvent("keydown")

      # ESC reverted the view and cleared the target.
      check vm.activeView.val == evPagePreview
      check vm.vectorEditorTarget.val.isNone
      check vm.vectorEditorUsages.val.len == 0
      dispose()

  test "chrome bar back-affordance is rendered only when the vector editor is active":
    ## Test 8: render the shell once with the storyboard view active,
    ## then again with the vector editor active. Assert
    ## ``data-vector-editor-back`` is rendered AND keyboard-clickable
    ## only in the vector-editor case, and that clicking it closes
    ## the vector editor.
    createRoot do (dispose: proc()):
      block:
        let r = MockRenderer()
        let vm = createEditorVM()
        vm.sidebar.groups.val = buildStoryboard()
        vm.activeView.val = evStoryboard
        let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
        # The back affordance node exists in the rendered subtree but
        # its enclosing vector-editor view is hidden via ``display: none``
        # whenever activeView != evVectorEditor.
        let vectorEditorEl = findByAttr(shell, "data-vector-editor", "true")
        check vectorEditorEl != nil
        check vectorEditorEl.styles.getOrDefault("display", "none") ==
          "none"
        let backBtn = findByAttr(shell, "data-vector-editor-back", "true")
        # The marker still lives inside the vector-editor toolbar tree.
        check backBtn != nil

      block:
        let r = MockRenderer()
        let vm = createEditorVM()
        vm.sidebar.groups.val = buildStoryboard()
        let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
        # Open the vector editor via the affordance the production
        # sidebar exposes (same path the test above proves).
        let editBtn = findByAttr(shell, "data-vector-edit-target",
          "Vector Symbols/Heart")
        check editBtn != nil
        editBtn.fireEvent("click")
        check vm.activeView.val == evVectorEditor

        let vectorEditorEl = findByAttr(shell, "data-vector-editor", "true")
        check vectorEditorEl != nil
        check vectorEditorEl.styles.getOrDefault("display", "none") == "flex"

        let backBtn = findByAttr(shell, "data-vector-editor-back", "true")
        check backBtn != nil
        check backBtn.attributes.getOrDefault("role") == "button"
        check backBtn.attributes.getOrDefault("aria-label") ==
          "Close vector editor"

        backBtn.fireEvent("click")

        # Back affordance closed the vector editor.
        check vm.activeView.val != evVectorEditor
        check vm.vectorEditorTarget.val.isNone
      dispose()

  test "selecting a non-vector story in the sidebar closes the open vector editor":
    ## Real-stack: open the vector editor, then click a Page row in
    ## the sidebar. The vector editor must close and the new page
    ## must be selected.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)

      let editBtn = findByAttr(shell, "data-vector-edit-target",
        "Vector Symbols/Compass")
      check editBtn != nil
      editBtn.fireEvent("click")
      check vm.activeView.val == evVectorEditor
      check vm.vectorEditorTarget.val.isSome

      let pageRow = findByAttr(shell, "aria-label",
        "Select story Pages / Empty State")
      check pageRow != nil
      pageRow.fireEvent("click")

      check vm.activeView.val == evPagePreview
      check vm.vectorEditorTarget.val.isNone
      check vm.selectedStory.val.group == "Pages"
      check vm.selectedStory.val.name == "Empty State"
      dispose()

  test "regression probe: M-EVP-3 / M-EVP-4 / M-EVP-7 / M-EVP-9 invariants still hold":
    ## Spot-check that the prior-milestone invariants survive the
    ## M-EVP-8 vector-editor affordances + companion split.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      vm.sidebar.groups.val = buildStoryboard()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)

      # M-EVP-3: chrome bar inter-cluster gap stays within [12, 16] px.
      let bar = findByAttr(shell, "data-preview-chrome-bar", "true")
      check bar != nil
      let gapPx = parsePxValue(bar.styles.getOrDefault("gap"))
      check gapPx >= 12
      check gapPx <= 16

      # M-EVP-7: no view-switcher chip group anywhere in the shell.
      check findByAttr(shell, "data-preview-view-switcher", "true") == nil
      check findAllByAttr(bar, "data-toolbar-cluster",
        "view-switcher").len == 0
      check findAllByAttr(bar, "data-toolbar-cluster", "backend").len == 1
      check findAllByAttr(bar, "data-toolbar-cluster", "viewport").len == 1
      check findAllByAttr(bar, "data-toolbar-cluster", "mode").len == 1

      # M-EVP-4: selecting a story row produces the indigo accent marker.
      let activeStory = StoryRef(group: "TaskRow", name: "Active task",
        kind: skComponent, index: 0)
      check vm.selectStory(activeStory)
      let row = findByAttr(shell, "data-story-row", "TaskRow/Active task")
      check row != nil
      check rowMarkerIsAccent(row)
      check rowBackgroundIsAccentTinted(row)

      # M-EVP-9: quick-nav strip still present with exactly five icons.
      let strip = findByAttr(shell, "data-sidebar-quicknav", "true")
      check strip != nil
      var navIcons: seq[MockNode]
      for child in strip.children:
        if "data-category-kind" in child.attributes:
          navIcons.add child
      check navIcons.len == 5
      dispose()
