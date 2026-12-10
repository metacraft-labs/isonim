## MockRenderer substitutes only the renderer so native and executed-JS tests
## inspect generic production toolbar bindings without browser globals. EditorVM,
## signals, ownership and actual click and keydown callbacks remain real; a
## keydown carries the key as the browser's ``KeyboardEvent.key`` spells it.
## CSS container sizing, visible bounds, focus order, real key presses and hit
## targets are tested by the mounted chat GUI.
import std/[unittest, tables, strutils]
import isonim/core/[computation, owner, signals]
import isonim/editor/[viewmodels, types]
import isonim/editor/views/shell
from isonim/editor/views/design_review_mount import
  mountSidebarHistoryButtonForEditor, mountGalleryHostForEditor
import isonim/testing/mock_dom

proc findByAttr(node: MockNode; name, value: string): MockNode =
  if node.kind == mnkElement and node.attributes.getOrDefault(name) == value:
    return node
  for child in node.children:
    result = findByAttr(child, name, value)
    if result != nil: return

proc press(node: MockNode; key: string): MockEvent =
  ## One ``keydown`` on ``node`` carrying ``key``; returns the event so the
  ## caller can read ``defaultPrevented``.
  result = MockEvent(`type`: "keydown", key: key, target: node,
    currentTarget: node)
  node.fireEventWith("keydown", result)

suite "Responsive preview toolbar":
  test "responsive toolbar preserves all viewport choices and reactive label":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      check bar.styles["height"] == "44px"
      let label = findByAttr(bar, "data-preview-viewport-current", "true")
      check label != nil
      for vp in pinnedViewports(pbWeb) & popupViewports(pbWeb):
        let option = findByAttr(bar, "data-preview-viewport-dropdown-option", vp.slug)
        check option != nil
        check option.attributes["data-preview-viewport-dropdown-option-label"] == vp.label
        option.fireEvent("click")
        check vm.viewport.val.slug == vp.slug
        check label.textContent == vp.label
      vm.changePlatform(pbTui)
      for vp in pinnedViewports(pbTui) & popupViewports(pbTui):
        let option = findByAttr(bar, "data-preview-viewport-dropdown-option", vp.slug)
        check option != nil
        option.fireEvent("click")
        check vm.viewport.val.slug == vp.slug
        check label.textContent == vp.label
      vm.changePlatform(pbWeb)
      check findByAttr(bar, "data-preview-viewport-dropdown-option", "desktop") != nil
      dispose()

  test "role=button controls act on Enter and Space, not on Tab or a modifier":
    # Editor spec, "Preview-pane chrome layout": Tab and Shift+Tab move focus
    # and change nothing, a modifier key pressed alone changes nothing, and
    # Enter and Space activate. The sidebar toggles, the backend, viewport and
    # mode chips and the history pill are role="button" elements, which get no
    # keyboard activation from the browser and read the key themselves.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let history = findByAttr(bar, "data-design-review-history-button", "true")
      require history != nil
      # Everything one of these controls can change.
      proc state(): string =
        $vm.panels.val & " " & $vm.platform.val & " " & vm.viewport.val.slug &
          " " & $vm.editMode.val & " " & history.attributes["aria-pressed"]
      # Shift+Tab reaches a control as a Shift press and then a Tab press.
      proc passesOver(node: MockNode) =
        let before = state()
        for key in ["Tab", "Shift", "Control", "Alt", "Meta"]:
          let ev = node.press(key)
          check not ev.defaultPrevented
          check state() == before
      # The activation key's default is cancelled, so Space does not also
      # scroll the page.
      proc activates(node: MockNode; key: string) =
        let before = state()
        let ev = node.press(key)
        check ev.defaultPrevented
        check state() != before

      for label in ["Toggle left sidebar", "Toggle right sidebar"]:
        let toggle = findByAttr(bar, "aria-label", label)
        require toggle != nil
        passesOver(toggle)
        activates(toggle, "Enter")
        activates(toggle, " ")
      check vm.panels.val.sidebar and vm.panels.val.inspector

      passesOver(history)
      activates(history, "Enter")
      check history.attributes["aria-pressed"] == "true"
      activates(history, " ")
      check history.attributes["aria-pressed"] == "false"

      let spec = findByAttr(bar, "data-preview-mode", "spec")
      require spec != nil
      passesOver(spec)
      activates(spec, "Enter")
      check vm.editMode.val == emSpec
      # A disabled chip (View needs a selected story) refuses both keys.
      let view = findByAttr(bar, "data-preview-mode", "view")
      require view != nil
      check view.attributes["aria-disabled"] == "true"
      for key in ["Enter", " "]:
        discard view.press(key)
        check vm.editMode.val == emSpec

      let tablet = findByAttr(bar, "data-preview-viewport", "tablet")
      require tablet != nil
      passesOver(tablet)
      activates(tablet, " ")
      check vm.viewport.val.slug == "tablet"

      let tui = findByAttr(bar, "data-preview-backend", "tui")
      require tui != nil
      passesOver(tui)
      activates(tui, "Enter")
      check vm.platform.val == pbTui
      activates(findByAttr(bar, "data-preview-backend", "web"), " ")
      check vm.platform.val == pbWeb
      dispose()

  test "the history pill's sidebar copy takes the same keys as the pill":
    # Where the centre column, and with it the chrome bar, is hidden (768 px
    # or narrower), a copy of the history pill in the sidebar header opens the
    # gallery instead. It is the same control: a role="button" element that
    # toggles the same gallery, so it follows the same keyboard rule.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let pill = findByAttr(bar, "data-design-review-history-button", "true")
      let slot = r.createElement("div")
      mountSidebarHistoryButtonForEditor[MockRenderer, MockNode](r, slot, vm)
      let copy = findByAttr(slot, "data-design-review-history-button-sidebar",
        "true")
      require pill != nil
      require copy != nil
      for key in ["Tab", "Shift", "Control", "Alt", "Meta"]:
        let ev = copy.press(key)
        check not ev.defaultPrevented
        check copy.attributes["aria-pressed"] == "false"
        check pill.attributes["aria-pressed"] == "false"
      # Each activation toggles the gallery, which both controls show, and
      # cancels the key's default, so Space does not also scroll the page.
      for (key, open) in [("Enter", "true"), (" ", "false")]:
        let ev = copy.press(key)
        check ev.defaultPrevented
        check copy.attributes["aria-pressed"] == open
        check pill.attributes["aria-pressed"] == open
      dispose()

  test "the history pill's sidebar copy wears the pill's theme colours":
    # The copy stands in for the chrome-bar pill at 768 px and narrower, so
    # it takes the pill's colours from the same theme variables: the
    # trough's surface behind the pill, the pill's idle glyph colour and
    # its transparent border. Studio Dark literals here left a dark chip in
    # the Light theme. Comparing with the rendered pill, not with literals,
    # keeps the two in step when the palette moves.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let bar = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      let trough = findByAttr(bar, "data-chrome-history-trough", "true")
      let pill = findByAttr(bar, "data-design-review-history-button", "true")
      let slot = r.createElement("div")
      mountSidebarHistoryButtonForEditor[MockRenderer, MockNode](r, slot, vm)
      let copy = findByAttr(slot, "data-design-review-history-button-sidebar",
        "true")
      require trough != nil
      require pill != nil
      require copy != nil
      check copy.styles["background-color"] ==
        trough.styles["background-color"]
      check copy.styles["color"] == pill.styles["color"]
      check copy.styles["border"] == pill.styles["border"]
      # Theme variables, so each theme's token set applies to the copy.
      check copy.styles["background-color"].startsWith("var(--isonim-")
      check copy.styles["color"].startsWith("var(--isonim-")
      dispose()

  test "the gallery's drawer close chip wears the theme's colours":
    # At 768 px and narrower the open gallery is a drawer over the editor,
    # with a close chip at its top-right corner. The chip was painted in
    # fixed Studio Dark colours, a dark patch in the Light theme; its text,
    # ground and border are now the theme's popup tokens, so each theme's
    # token set applies to it.
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let parent = r.createElement("div")
      discard mountGalleryHostForEditor[MockRenderer, MockNode](r, parent, vm)
      let chip = findByAttr(parent, "data-design-review-gallery-close", "true")
      require chip != nil
      check chip.styles["color"] == "var(--isonim-text-primary, #1D1C1A)"
      check chip.styles["background-color"] ==
        "var(--isonim-bg-popup, #FCFBF8)"
      check chip.styles["border"] ==
        "1px solid var(--isonim-border-popup, #E5E0D7)"
      dispose()
