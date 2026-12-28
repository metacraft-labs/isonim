## The Layout section's visual box model.
##
## Editor spec "Editing Controls (Figma-Grade Affordances)" -> "Specialized
## Editors": "Visual box model -- nested rectangles for margin/padding/
## content; click any segment to type a value; click center to set all sides
## uniformly", and the clause under it that places the box model in Layout and
## says how its fields commit; "Numeric Inputs" and "Planned interaction
## parity" for the field contract; "Saving" for the act-time refusals, the
## automatic write and undo across writes.
##
## The writer cases use no mock writer: the editor example's production
## adapter (`demo_workspace.demoVectorEditAdapter`) writes the example's real
## foundation source held in memory, and a real EditorVM plans, journals,
## writes and undoes through it. The example's schema maps only the card's
## `padding` shorthand (and the long-tail properties); the fixture appends
## schema entries for the sides it edits -- `classes.destination-card.<side>`,
## the same kind of entry the example declares for `padding` -- so the same
## writer inserts a side's declaration into the `.destination-card` rule. That
## extends what the project maps, not how it writes.
##
## Mock justification: MockRenderer stands in for the browser DOM so the
## production inspector panel (`shell.renderInspectorPanel`, the Layout
## section, its rows and the box model) runs natively and under strict Node JS
## with real signals, owners and EditorVM; events are dispatched to the
## listeners the views registered, pointer events with their coordinates. One
## case gives the EditorVM an `inspectorSourceCommit` recording callback: it
## stands for the native source bridge, which the inspector calls and does not
## own, and no write is claimed there. The cases about reading the selection
## again give the editor a `RereadSource` of closures: it stands for the
## preview document, which only a browser has (its animations end there and it
## does the reading), and the time is the seam's test clock. The same behaviour
## with real animations is `tests/test_editor_capture_size_at_rest_gui.mjs`.
## The browser, the example's page and its
## writer are exercised by the editor-example Playwright case
## `e2e_box_model_edits_margin_and_padding_by_keyboard_and_pointer`, and the
## consumer's disclosure by metacraft-web-editor's
## `e2e_inspector_sections_are_keyboard_and_pointer_operable`.

import std/[options, sequtils, strutils, tables, unittest]

import isonim/core/[clock, computation, owner, signals]
import isonim/core/nondet as nondet
import isonim/services/[actions, deferred]
import nim_everywhere
import nim_everywhere/async_compat
import isonim/testing/mock_dom
import isonim/editor
import isonim/editor/demo_workspace
import isonim/editor/css_patch
import isonim/editor/selection_reread
import isonim/editor/views/shell
import isonim/editor/views/widgets/property_commit
import isonim/editor/views/widgets/section_box_model

const Sides = ["top", "right", "bottom", "left"]

proc cardProperty(name, value: string): PropertyInfo =
  ## A box property as the preview capture reports it: a computed value with
  ## no authored provenance, keyed by the card's schema prefix.
  PropertyInfo(name: name, value: value, origin: poInherited,
    originDetail: "iframe-dom:classes.destination-card:" & name,
    sourceFile: DemoFoundationSource, sourceLine: 9,
    schemaKey: "classes.destination-card." & name, directStyleAllowed: true)

proc boxElement(): ElementRef =
  ## The example's card with its box properties exposed, as the preview
  ## capture exposes them: margins 4px 8px, padding 18px, a 1px border.
  result = demoInspectorElement()
  for (name, value) in [("margin", "4px 8px"), ("margin-top", "4px"),
      ("margin-right", "8px"), ("margin-bottom", "4px"), ("margin-left", "8px"),
      ("padding-top", "18px"), ("padding-right", "18px"),
      ("padding-bottom", "18px"), ("padding-left", "18px"),
      ("border-width", "1px"), ("width", "420px"), ("height", "53px")]:
    result.properties.add cardProperty(name, value)

const MappedSides = ["padding-top", "padding-right", "padding-bottom",
  "padding-left", "margin-top", "margin-right", "margin-bottom", "margin-left",
  "margin"]

proc boxVm(foundation: ref string; writable = true; mapSides = true;
    element = boxElement(); alsoMapped: seq[string] = @[];
    orderless = false; responsive = false; silentDeclares = false): EditorVM =
  let vector = new(string)
  vector[] = "<svg/>"
  let story = StoryRef(group: "DestinationCard", name: "Default",
    kind: skComponent, index: 0)
  var schema = demoDesignSystemSchema()
  var adapter = demoVectorEditAdapter(vector, foundation)
  # A writer that does not report its rules' declarations.
  if orderless:
    adapter.ruleDeclarations = nil
    adapter.editRule = nil
  # A writer that names its rule but does not say whether it declares the
  # edited property.
  if silentDeclares:
    adapter.editRuleDeclares = nil
  if mapSides:
    for property in @MappedSides & alsoMapped:
      schema.nodes.add DesignSchemaNode(
        key: "classes.destination-card." & property,
        kind: dsnClassDefinition, name: "destination-card",
        component: "DestinationCard", property: property, value: "",
        sourceSpan: SourceSpan(file: DemoFoundationSource, line: 9, column: 1,
          endLine: 9, endColumn: 80),
        stories: @[story], components: @["DestinationCard"], usageCount: 4)
      adapter.schema.add WorkspaceEditableSchemaEntry(
        key: "classes.destination-card." & property, kind: wskSourceMap,
        file: DemoFoundationSource,
        path: "classes.destination-card." & property, story: story,
        property: property, removable: true)
  result = createEditorVM(newEditorWorkspace(
    title = "Wanderlust box model fixture",
    storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
      expanded: true, items: @[StoryItem(name: "Default", kind: skComponent,
        group: "DestinationCard")])],
    initialStory = some(story),
    foundationTokens = demoFoundationTokens(),
    designSystemSchema = schema,
    permissions = EditorWorkspacePermissions(readSource: true,
      writeSource: writable),
    # The example's breakpoints, for a case about a responsive override.
    responsiveBreakpoints =
      if responsive: demoResponsiveBreakpoints(foundation[]) else: @[],
    editAdapter = adapter))
  check result.selectInspectorElement(element)

proc findByAttr(node: MockNode; name, value: string): MockNode =
  if node == nil: return nil
  if node.kind == mnkElement and node.attributes.getOrDefault(name) == value:
    return node
  for child in node.children:
    let found = findByAttr(child, name, value)
    if found != nil: return found

proc findAllByAttr(node: MockNode; name: string; into: var seq[MockNode]) =
  if node == nil: return
  if node.kind == mnkElement and name in node.attributes: into.add node
  for child in node.children: findAllByAttr(child, name, into)

proc attr(node: MockNode; name: string): string =
  ## An attribute of ``node``, "" for a missing node: a control that is not
  ## there fails the check instead of crashing the suite.
  if node == nil: "" else: node.attributes.getOrDefault(name)

proc hasAttr(node: MockNode; name: string): bool =
  node != nil and name in node.attributes

proc display(node: MockNode): string =
  if node == nil: "" else: node.styles.getOrDefault("display")

proc textOf(node: MockNode): string =
  if node == nil: "" else: textContent(node)

proc inputOf(r: MockRenderer; node: MockNode): string =
  if node == nil: "" else: r.inputValue(node)

proc press(node: MockNode; key: string; shift = false; alt = false) =
  node.fireEventWith("keydown", MockEvent(`type`: "keydown", target: node,
    currentTarget: node, key: key, shiftKey: shift, altKey: alt))

proc pointer(node: MockNode; event: string; x: float; y = 0.0) =
  node.fireEventWith(event, MockEvent(`type`: event, target: node,
    currentTarget: node, clientX: x, clientY: y))

proc typeInto(r: MockRenderer; node: MockNode; value: string) =
  r.setInputValue(node, value)
  node.fireEvent("input")

template need(node: MockNode) {.dirty.} =
  ## A control the test drives must exist; a missing one fails here and ends
  ## the case instead of crashing on a nil node later.
  check node != nil
  if node == nil:
    dispose()
    return

proc value(vm: EditorVM; name: string): string =
  for prop in vm.inspector.selectedElement.val.properties:
    if prop.name == name: return prop.value

proc stacks(vm: EditorVM): (int, int) =
  (vm.inspector.undoStack.val.len, vm.inspector.redoStack.val.len)

proc field(panel: MockNode; label: string): MockNode =
  findByAttr(panel, "aria-label", label)

proc toggle(panel: MockNode): MockNode =
  findByAttr(panel, "aria-label", "Show box model controls")

proc boxMessage(panel: MockNode): MockNode =
  findByAttr(panel, "data-box-model-message", "true")

proc padRowInput(panel: MockNode; side: string): MockNode =
  findByAttr(findByAttr(panel, "data-property-row", "pad-" & side),
    "data-property-row-input", "true")

proc write(vm: EditorVM) =
  let saved = vm.applyWorkspaceFileEdits()
  check saved.ok
  check vm.inspector.pendingSourceEdits.val.len == 0

suite "box model values":
  test "field names, displayed values, typed values and steps":
    check boxModelFieldLabel("margin-top") == "Margin top"
    check boxModelFieldLabel("padding-left") == "Padding left"
    check boxModelFieldLabel("padding") == "Padding, all sides"
    check boxModelFieldLabel("margin") == "Margin, all sides"
    # Pixels show as a bare number; another unit keeps its unit; a keyword
    # or function is shown as written.
    check boxModelDisplayValue("18px") == "18"
    check boxModelDisplayValue("0") == "0"
    check boxModelDisplayValue("1.5rem") == "1.5rem"
    check boxModelDisplayValue("auto") == "auto"
    check boxModelDisplayValue("var(--wl-space-card)") == "var(--wl-space-card)"
    # A bare number is pixels; arithmetic is evaluated; anything else is
    # committed as typed for the property's validation to judge.
    check boxModelCssValue("24") == "24px"
    check boxModelCssValue(" 10+4 ") == "14px"
    check boxModelCssValue("2rem") == "2rem"
    check boxModelCssValue("6*4px") == "24px"
    check boxModelCssValue("auto") == "auto"
    check boxModelCssValue("") == ""
    check boxModelSteppedValue("18", 1.0) == "19px"
    check boxModelSteppedValue("1.5rem", 0.1) == "1.6rem"
    check boxModelSteppedValue("auto", 1.0) == ""
    # Authored precision is kept: a typed or shown value is not rounded.
    check boxModelCssValue("0.125rem") == "0.125rem"
    check boxModelDisplayValue("0.125rem") == "0.125rem"
    check boxModelDisplayValue("12.345px") == "12.345"
    check boxModelSteppedValue("0.125rem", 1.0) == "1.125rem"
    # A step does not carry binary rounding noise into the source.
    check boxModelSteppedValue("0.2", 0.1) == "0.3px"
    # A step is exact to the finer of the value's and the step's precision:
    # binary64 noise is dropped and authored digits finer than any fixed
    # rounding are kept.
    check boxModelSteppedValue("1.1", 0.1) == "1.2px"
    check boxModelSteppedValue("0.7rem", 0.1) == "0.8rem"
    check boxModelSteppedValue("0.3", -0.1) == "0.2px"
    check boxModelSteppedValue("-0.7px", -0.1) == "-0.8px"
    check boxModelSteppedValue("10.1", -10.0) == "0.1px"
    check boxModelSteppedValue("-0.1rem", 0.1) == "0rem"
    check boxModelSteppedValue("1.23456rem", 1.0) == "2.23456rem"
    check boxModelSteppedValue("1.234567px", 0.1) == "1.334567px"
    check boxModelStep(false, false) == 1.0
    check boxModelStep(true, false) == 10.0
    check boxModelStep(false, true) == 0.1

  test "a typed number is read as a property row reads it":
    # Editor spec "Numeric Inputs": "A number typed without arithmetic is
    # kept exactly as authored"; "Planned interaction parity": the box
    # model's fields read typed numbers and units as a property row does.
    for (typed, written) in [("+2", "+2px"), ("1.50px", "1.50px"),
        ("1e-2", "1e-2px"), ("-0", "-0px"), (".5", ".5px"), ("1E2", "1E2px"),
        ("+2PX", "+2PX"), ("10PX", "10PX"), ("2dvh", "2dvh"), ("2cm", "2cm"),
        ("2Pt", "2Pt"), ("1.50REM", "1.50REM"),
        # Arithmetic is evaluated and written formatted, in the typed unit.
        ("10/3rem", "3.3333rem"), ("1+1dvh", "2dvh"), ("1.0+1", "2px"),
        ("2^2px", "4px"), ("-(2+3)", "-5px"),
        # Not a number: committed as typed, for the validation to refuse.
        ("2 px", "2 px"), ("1px 2px", "1px 2px"), ("auto", "auto"),
        ("var(--wl-space-card)", "var(--wl-space-card)")]:
      check boxModelCssValue(typed) == written
    # A bare number is pixels, in the spelling the side writes them in.
    check boxModelCssValue("2", "18PX") == "2PX"
    check boxModelCssValue("2", "1.5rem") == "2px"
    # A unit the property does not take leaves the text as typed, so the
    # refusal names what was typed.
    check boxModelCssValue("1+1deg", property = "margin-top") == "1+1deg"
    check boxModelCssValue("1+1dvh", property = "margin-top") == "2dvh"
    # Shown as authored: pixels as a bare number in any case, any other unit
    # as written (editor spec "Specialized Editors").
    check boxModelDisplayValue("+2px") == "+2"
    check boxModelDisplayValue("1.50px") == "1.50"
    check boxModelDisplayValue("10PX") == "10"
    check boxModelDisplayValue("2DVH") == "2DVH"
    check boxModelDisplayValue("2REM") == "2REM"
    check boxModelDisplayValue("5Q") == "5Q"
    check boxModelDisplayValue("18PX") == "18"
    check boxModelDisplayValue("1.50rem") == "1.50rem"
    check boxModelDisplayValue("2 px") == "2 px"
    # Steps keep the unit as typed, move in every unit, and change nothing
    # when the value does not move.
    check boxModelSteppedValue("10PX", 1.0) == "11PX"
    check boxModelSteppedValue("2dvh", 1.0) == "3dvh"
    check boxModelSteppedValue("1.50", 1.0) == "2.5px"
    check boxModelSteppedValue("1e20px", 1.0) == ""
    check boxModelSteppedText("0", -1.0, some(0.0)) == ""
    check boxModelSteppedText("2 px", 1.0) == ""

suite "the box model disclosure":
  test "Layout has the disclosure, a button that is closed until it is opened":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let layout = findByAttr(panel, "data-inspector-section-body", "layout")
      need(layout)
      let toggle = layout.toggle
      need(toggle)
      # One disclosure, in Layout, a real button.
      var all: seq[MockNode] = @[]
      findAllByAttr(panel, "data-box-model-toggle", all)
      check all.len == 1
      check toggle.tag == "button"
      let box = findByAttr(layout, "data-box-model", "true")
      need(box)
      check attr(toggle, "aria-expanded") == "false"
      check display(box) == "none"
      check not vm.inspector.boxModelShown.val
      toggle.fireEvent("click")
      check vm.inspector.boxModelShown.val
      check attr(toggle, "aria-expanded") == "true"
      check display(box) == "flex"
      toggle.fireEvent("click")
      check attr(toggle, "aria-expanded") == "false"
      check display(box) == "none"
      dispose()

  test "the rings show the selection's margin, border, padding and content":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      for (label, shown) in [("Margin top", "4"), ("Margin right", "8"),
          ("Margin bottom", "4"), ("Margin left", "8"), ("Padding top", "18"),
          ("Padding right", "18"), ("Padding bottom", "18"),
          ("Padding left", "18"), ("Padding, all sides", "18"),
          ("Margin, all sides", "")]:
        let node = panel.field(label)
        check node != nil
        if node != nil:
          check node.tag == "input"
          check r.inputOf(node) == shown
          check "readonly" notin node.attributes
      # Margins that differ are Mixed.
      check attr(panel.field("Margin, all sides"), 
        "placeholder") == "Mixed"
      check textOf(findByAttr(panel, "data-box-model-border", "true")) ==
        "Border 1"
      check textOf(findByAttr(panel, "data-box-model-size", "true")) ==
        "420 \xC3\x97 53"
      # Everything was measured: no note.
      check display(findByAttr(panel, "data-box-model-unmeasured", "true")) == "none"
      dispose()

  test "a value the capture did not read at rest is shown as not measured":
    # The preview's capture leaves a state rule in force while a running
    # transition depends on it, and does not read what that rule may change
    # (`@withheld`, editor spec "Visual box model": the content box and the
    # sides are read at rest): the property carries the reason and no value,
    # the field shows nothing, the size shows `-`, and an edit that starts
    # from the field is refused with the reason. The reason is said in words
    # under the box, with what it applies to, since the fields and the size
    # show nothing (spec: a refused edit explains the refusal).
    const reason = "Not measured: an animation or transition on the page " &
      "affects this value."
    let captured = previewDomElementRef(
      StoryRenderMetadata(sourceFile: DemoFoundationSource, sourceLine: 9),
      "article", "component-edit-preview", "destination-card", "", "",
      "article.destination-card", DemoFoundationSource, 9,
      "block", "static", "", "", "18px", "4px 8px", "420px", "",
      "", "1px", "", "", "", "", "", "", "", "420", "",
      "", "card", "card", "classes.destination-card", "", "",
      computedStyles = "padding-top=;height=",
      sideRules = "@withheld\tpadding-top\x1fheight\x1fpadding-bottom\t" & reason)
    var byName = initTable[string, PropertyInfo]()
    for prop in captured.properties: byName[prop.name] = prop
    for name in ["padding-top", "height", "padding-bottom"]:
      check byName.hasKey(name)
      check byName[name].value == ""
      check byName[name].unmeasured == reason
    # Values it did read are as captured.
    check byName["width"].value == "420px"
    check byName["width"].unmeasured == ""
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name in ["padding-top", "height"]:
          prop.value = ""
          prop.unmeasured = reason
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      check r.inputOf(top) == ""
      check attr(top, "title") == reason
      check textOf(findByAttr(panel, "data-box-model-size", "true")) ==
        "420 \xC3\x97 -"
      let note = findByAttr(panel, "data-box-model-unmeasured", "true")
      check textOf(note) == reason & " (Padding top, Height)"
      check display(note) == "block"
      # The four sides cannot be compared: the all-sides field is not
      # `Mixed`, which says that they differ, but not measured, as they are.
      let all = panel.field("Padding, all sides")
      need(all)
      check r.inputOf(all) == ""
      check attr(all, "placeholder") == ""
      check attr(all, "readonly") == "true"
      check attr(all, "title") == reason
      r.typeInto(all, "30")
      all.press("Enter")
      check textOf(panel.boxMessage) == "Padding, all sides: " & reason
      # Margins that were measured and differ still are.
      check attr(panel.field("Margin, all sides"), "placeholder") == "Mixed"
      r.typeInto(top, "30")
      top.press("Enter")
      check textOf(panel.boxMessage) == "Padding top: " & reason
      check vm.stacks == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      # A side that was read stays editable.
      check r.inputOf(panel.field("Padding left")) == "18"
      check not panel.field("Padding left").hasAttr("readonly")
      dispose()

  test "a side the selection exposes only through its shorthand is shown and read-only":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      # The example's hand-built card exposes `padding` and no side.
      let vm = boxVm(foundation, element = demoInspectorElement())
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      check r.inputOf(top) == "18"
      check attr(top, "readonly") == "true"
      check attr(top, "title") ==
        "Can't change the top padding on this element."
      check r.inputOf(panel.field("Padding, all sides")) == "18"
      check not panel.field("Padding, all sides").hasAttr("readonly")
      # Typing into it anyway is refused with the reason, and nothing moves.
      r.typeInto(top, "30")
      top.press("Enter")
      check textOf(panel.boxMessage) ==
        "Padding top: Can't change the top padding on this element."
      check r.inputOf(top) == "18"
      check vm.stacks == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      dispose()

type FakePreview = ref object
  ## What a preview document does for `SelectionReread`: counts what is asked
  ## of it, and answers a read with the next outcome.
  reads, watches: int
  listening: int                   ## Sources that have not let go.
  open: bool                       ## Something a read must not disturb.
  changed: proc() {.closure.}      ## Set by the last `watch`.
  onRead: proc(): bool {.closure.} ## Reports a read; nil: it cannot be made.

proc source(preview: FakePreview): RereadSource =
  var released = false
  inc preview.listening
  RereadSource(
    read: proc(): bool =
      inc preview.reads
      preview.onRead != nil and preview.onRead(),
    blocked: proc(): bool = preview.open,
    watch: proc(changed: proc() {.closure.}) =
      inc preview.watches
      preview.changed = changed,
    release: proc() =
      if not released: dec preview.listening
      released = true)

template withTestClock(clock: untyped; body: untyped) =
  let clock = newTestBackend()
  nondet.install(clock)
  try: body
  finally: nondet.install(NondetBackend(nil))

suite "reading the selection again":
  test "the end of the awaited animations reads once, without an action":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview()
      preview.onRead = proc(): bool =
        reread.noteRead("card", preview.source, roWhole)
        true
      let first = preview.source
      reread.noteRead("card", first, roEnds, 200)
      check not reread.offered.val
      TestClock(b).advance(200)
      check preview.reads == 0 # nothing is read by the clock alone
      reread.animationsEnded(first)
      reread.animationsEnded(first)
      check preview.reads == 0 # not inside the ending's own delivery
      TestClock(b).advance(0)
      check preview.reads == 1
      check not reread.offered.val
      check preview.listening == 0
      check b.seamTimers.len == 0
      # A late ending of the replaced read is not another read.
      reread.animationsEnded(first)
      TestClock(b).advance(10_000)
      check preview.reads == 1
      check not reread.offered.val

  test "an animation that does not end is not waited for: Read again reads":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview()
      preview.onRead = proc(): bool =
        reread.noteRead("card", preview.source, roStays)
        true
      reread.noteRead("card", preview.source, roStays)
      check reread.offered.val
      TestClock(b).advance(3_600_000)
      check preview.reads == 0 # no polling
      check b.seamTimers.len == 0
      for i in 1 .. MaxAutomaticRereads + 2:
        reread.readAgain()
        TestClock(b).advance(0)
        check preview.reads == i # the user is never limited
        check reread.offered.val

  test "an endless animation that is taken away is read after, as an end":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview()
      preview.onRead = proc(): bool =
        reread.noteRead("card", preview.source, roWhole)
        true
      let first = preview.source
      reread.noteRead("card", first, roStays)
      reread.animationsEnded(first)
      TestClock(b).advance(0)
      check preview.reads == 1
      check not reread.offered.val

  test "while something is open the read waits for it to close":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview(open: true)
      preview.onRead = proc(): bool =
        reread.noteRead("card", preview.source, roWhole)
        true
      let first = preview.source
      reread.noteRead("card", first, roEnds, 200)
      reread.animationsEnded(first)
      TestClock(b).advance(0)
      check preview.reads == 0
      check preview.watches == 1
      TestClock(b).advance(60_000)
      check preview.reads == 0
      preview.changed() # an event, but it is still open
      TestClock(b).advance(0)
      check preview.reads == 0
      check preview.watches == 1
      preview.open = false
      preview.changed()
      preview.changed()
      TestClock(b).advance(0)
      check preview.reads == 1
      check b.seamTimers.len == 0

  test "a page that starts its animation again is read a bounded number of times":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview()
      var latest: RereadSource
      proc report(): bool =
        latest = preview.source
        reread.noteRead("card", latest, roEnds, 200)
        true
      preview.onRead = report
      discard report()
      for i in 1 .. MaxAutomaticRereads:
        check not reread.offered.val
        reread.animationsEnded(latest)
        TestClock(b).advance(0)
        check preview.reads == i
      check reread.offered.val
      # Every source made so far has let go of its listeners, the last too.
      check preview.listening == 0
      reread.animationsEnded(latest)
      TestClock(b).advance(60_000)
      check preview.reads == MaxAutomaticRereads
      # The user's read starts the count again.
      reread.readAgain()
      TestClock(b).advance(0)
      check preview.reads == MaxAutomaticRereads + 1
      check not reread.offered.val
      reread.animationsEnded(latest)
      TestClock(b).advance(0)
      check preview.reads == MaxAutomaticRereads + 2

  test "an end that does not come offers Read again":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview()
      let first = preview.source
      reread.noteRead("card", first, roEnds, 200)
      TestClock(b).advance(200 + RereadOverdueMs - 1)
      check not reread.offered.val
      TestClock(b).advance(1)
      check reread.offered.val
      check preview.reads == 0
      # It is still waited for, should it end after all. This read cannot be
      # made (the element is gone): nothing is offered or waited for.
      reread.animationsEnded(first)
      TestClock(b).advance(0)
      check preview.reads == 1
      check not reread.offered.val
      check preview.listening == 0
      check b.seamTimers.len == 0

  test "another selection, or the document's end, ends the wait":
    withTestClock(b):
      let reread = newSelectionReread()
      for documentGone in [false, true]:
        let preview = FakePreview(open: true)
        let first = preview.source
        reread.noteRead("card", first, roEnds, 200)
        reread.selectionIs("card")
        check preview.listening == 1
        reread.animationsEnded(first)
        if documentGone: reread.stop(first)
        else: reread.selectionIs("title")
        check preview.listening == 0
        check b.seamTimers.len == 0
        preview.open = false
        reread.animationsEnded(first)
        reread.recheck()
        reread.readAgain()
        TestClock(b).advance(10_000)
        check preview.reads == 0
        check not reread.offered.val

  test "a read that cannot be made offers Read again while a value is missing":
    withTestClock(b):
      for failure in ["refused", "raised"]:
        let reread = newSelectionReread()
        let preview = FakePreview()
        if failure == "raised":
          preview.onRead = proc(): bool = raise newException(ValueError, "page code")
        let first = preview.source
        reread.shows(true)
        reread.noteRead("card", first, roEnds, 200)
        reread.animationsEnded(first)
        try: TestClock(b).advance(0)
        except ValueError: discard
        check preview.reads == 1
        check reread.offered.val
        check b.seamTimers.len == 0 # and it is not tried in a loop

  test "Read again without a read to repeat looks the selection up in the views":
    withTestClock(b):
      let reread = newSelectionReread()
      # Two views, the second of which shows the element.
      let hidden = FakePreview()
      let shown = FakePreview()
      shown.onRead = proc(): bool =
        reread.shows(false)
        reread.noteRead("card", shown.source, roWhole)
        true
      reread.addLookUp(hidden.source)
      reread.addLookUp(shown.source)
      reread.selectionIs("card")
      reread.shows(true)
      TestClock(b).advance(RereadOverdueMs)
      check reread.offered.val
      check shown.reads == 0 # looked up only when asked
      reread.readAgain()
      TestClock(b).advance(0)
      check shown.reads == 1
      check reread.answer.val == raWhole
      # The element of the last read replaced by another: one press as well.
      let replaced = FakePreview()
      reread.shows(true)
      reread.noteRead("card", replaced.source, roStays)
      reread.readAgain()
      TestClock(b).advance(0)
      check replaced.reads == 1
      check shown.reads == 2
      check reread.answer.val == raWhole

  test "every press of Read again that nothing answers ends with the reason":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview() # shows no such element
      reread.addLookUp(preview.source)
      reread.shows(true)
      reread.noteRead("card", preview.source, roStays)
      for press in 1 .. 3:
        reread.readAgain()
        check reread.answer.val == raPending
        TestClock(b).advance(0)
        check reread.answer.val == raInPart
        check reread.offered.val
        check b.seamTimers.len == 0

  test "a looked-up read waits for a field being edited and is made once it is left":
    withTestClock(b):
      let reread = newSelectionReread()
      let shown = FakePreview(open: true)
      shown.onRead = proc(): bool =
        reread.shows(false)
        reread.noteRead("card", FakePreview().source, roWhole)
        true
      reread.addLookUp(shown.source)
      reread.shows(true)
      reread.readAgain()
      TestClock(b).advance(0)
      check shown.reads == 0
      shown.open = false
      if shown.changed != nil: shown.changed()
      TestClock(b).advance(0)
      check shown.reads == 1
      check shown.listening == 0
      check reread.answer.val == raWhole

  test "a value still shown as not measured after a whole read has a way out":
    withTestClock(b):
      let reread = newSelectionReread()
      reread.shows(true)
      reread.noteRead("card", FakePreview().source, roWhole)
      check reread.offered.val

  test "a press of Read again that is held back is answered in time":
    withTestClock(b):
      let reread = newSelectionReread()
      let preview = FakePreview(open: true)
      preview.onRead = proc(): bool =
        reread.shows(false)
        reread.noteRead("card", preview.source, roWhole)
        true
      reread.shows(true)
      reread.noteRead("card", preview.source, roStays)
      reread.readAgain()
      TestClock(b).advance(RereadHeldMs - 1)
      check reread.answer.val == raPending
      TestClock(b).advance(1)
      check reread.answer.val == raInPart
      check reread.offered.val
      check b.seamTimers.len == 0
      # And it is still made once that has closed.
      preview.open = false
      preview.changed()
      TestClock(b).advance(0)
      check preview.reads == 1
      check not reread.offered.val

  test "a value not measured that no read answers for offers Read again":
    withTestClock(b):
      let reread = newSelectionReread()
      reread.selectionIs("card")
      reread.shows(true)
      check not reread.offered.val # the preview may be about to read it
      TestClock(b).advance(RereadOverdueMs)
      check reread.offered.val
      # A read that measures everything ends that.
      let preview = FakePreview()
      reread.shows(false)
      reread.noteRead("card", preview.source, roWhole)
      check not reread.offered.val
      check b.seamTimers.len == 0

  test "undo, redo and Discard put back values not measured, which are read again":
    for path in ["undo", "redo", "Discard"]:
      checkpoint(path)
      withTestClock(b):
        createRoot proc(dispose: proc()) =
          let r = MockRenderer()
          let foundation = new(string)
          foundation[] = DemoFoundationInitialSource
          var element = boxElement()
          for prop in element.properties.mitems:
            if prop.name == "height":
              prop.value = ""
              prop.unmeasured = "Not measured: a reason."
          let vm = boxVm(foundation, element = element)
          let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
          let reread = vm.inspector.reread
          let preview = FakePreview()
          proc whileEditing(): RereadSource =
            result = preview.source
            result.blocked = proc(): bool = vm.previewReadAwaitsCommit()
          preview.onRead = proc(): bool =
            var now = vm.inspector.selectedElement.val
            for prop in now.properties.mitems:
              if prop.unmeasured.len > 0:
                prop.value = "53px"
                prop.unmeasured = ""
            check vm.refreshInspectorSelection(now)
            reread.noteRead("card", whileEditing(), roWhole)
            true
          let first = whileEditing()
          reread.noteRead("card", first, roEnds, 200)
          # An edit made while the height is not measured keeps that in its
          # history entry.
          let left = panel.field("Padding left")
          need(left)
          r.typeInto(left, "20")
          left.press("Enter")
          if path == "Discard": vm.workspaceEditStage.val = wesFailed
          else: vm.write()
          reread.animationsEnded(first)
          TestClock(b).advance(0)
          check preview.reads == 1
          check vm.value("height") == "53px"
          case path
          of "undo": check vm.inspector.undoCssPropertyEdit()
          of "redo":
            check vm.inspector.undoCssPropertyEdit()
            vm.write()
            TestClock(b).advance(0)
            check vm.value("height") == "53px"
            check vm.inspector.redoCssPropertyEdit()
          else: vm.inspector.discardCssPropertyEdits()
          let before = preview.reads
          check vm.value("height") == "" # as the history kept it
          if path != "Discard":
            TestClock(b).advance(0)
            check preview.reads == before # not before the step is written
            vm.write()
          TestClock(b).advance(0)
          check preview.reads == before + 1
          check vm.value("height") == "53px"
          check not reread.offered.val
          dispose()

  when not defined(js):
    # The lane is free once its action's future has settled, which takes a
    # turn of the event loop; a synchronous case can take one on C only.
    test "a read waits for a write a native project makes, and follows it":
      withTestClock(b):
        createRoot proc(dispose: proc()) =
          let r = MockRenderer()
          let foundation = new(string)
          foundation[] = DemoFoundationInitialSource
          let vm = boxVm(foundation)
          let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
          need(panel)
          let reread = vm.inspector.reread
          let preview = FakePreview()
          let first = preview.source
          first.blocked = proc(): bool = vm.previewReadAwaitsCommit()
          preview.onRead = proc(): bool =
            reread.noteRead("card", preview.source, roWhole)
            true
          reread.noteRead("card", first, roEnds, 200)
          vm.sourceWriteLane = newLane()
          let answer = newDeferred[int]("write")
          let write = createAction(proc(arg: int): PlatformFuture[int] =
            answer.future, lane = vm.sourceWriteLane)
          discard write.call(1)
          check vm.sourceWriteLane.busy
          reread.animationsEnded(first)
          TestClock(b).advance(0)
          check preview.reads == 0 # while the write runs
          answer.resolve(1)
          for turn in 1 .. 20:
            if not vm.sourceWriteLane.busy: break
            try: poll(0)
            except ValueError: discard # nothing left to run
          check not vm.sourceWriteLane.busy
          TestClock(b).advance(0)
          check preview.reads == 1 # and no other event follows
          dispose()

  test "the inspector says why and offers Read again; the values then appear":
    const reason = "Not measured: an animation or transition on the page " &
      "affects this value."
    withTestClock(b):
      createRoot proc(dispose: proc()) =
        let r = MockRenderer()
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        var element = boxElement()
        for prop in element.properties.mitems:
          if prop.name in ["padding-top", "height"]:
            prop.value = ""
            prop.unmeasured = reason
        let vm = boxVm(foundation, element = element)
        let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
        let note = findByAttr(panel, "data-inspector-reread", "true")
        let action = findByAttr(panel, "data-inspector-reread-action", "true")
        need(note)
        need(action)
        let said = findByAttr(note, "data-inspector-reread-reason", "true")
        # Rendered while empty, so that what it comes to say is announced.
        check display(note) == "flex"
        check attr(said, "role") == "status"
        check textOf(said) == ""
        check display(action) == "none"
        let preview = FakePreview()
        vm.inspector.reread.noteRead("card", preview.source, roEnds, 200)
        check display(action) == "none" # it will be read without an action
        vm.inspector.reread.noteRead("card", preview.source, roStays)
        check display(action) == "block"
        check textOf(said) == reason
        check action.tag == "button"
        check textOf(action) == "Read again"
        check attr(action, "aria-label") == "Read again the values not measured"
        let trail = vm.inspector.breadcrumbTrail.val
        vm.inspector.activeSection.val = isStroke
        # Another element's values are not taken for the selection's.
        var other = boxElement()
        other.id = "another"
        check not vm.refreshInspectorSelection(other)
        check vm.value("height") == ""
        # A read that measures nothing new says so.
        preview.onRead = proc(): bool =
          vm.inspector.reread.noteRead("card", preview.source, roStays)
          true
        action.fireEvent("click")
        check textOf(said) == "Reading again..."
        TestClock(b).advance(0)
        check textOf(said) == "Read again. " & reason
        check display(action) == "block"
        preview.onRead = proc(): bool =
          check vm.refreshInspectorSelection(boxElement())
          vm.inspector.reread.noteRead("card", preview.source, roWhole)
          true
        action.fireEvent("click")
        TestClock(b).advance(0)
        check preview.reads == 2
        check r.inputOf(panel.field("Padding top")) == "18"
        check not panel.field("Padding top").hasAttr("readonly")
        check textOf(said) == "Read again: every value is measured."
        check display(action) == "none"
        check vm.inspector.breadcrumbTrail.val == trail
        check vm.inspector.activeSection.val == isStroke
        dispose()

  test "closing the editor ends a press of Read again, made just now or held back":
    for held in [false, true]:
      withTestClock(b):
        createRoot proc(dispose: proc()) =
          let r = MockRenderer()
          let foundation = new(string)
          foundation[] = DemoFoundationInitialSource
          var element = boxElement()
          for prop in element.properties.mitems:
            if prop.name == "height":
              prop.value = ""
              prop.unmeasured = "Not measured."
          let vm = boxVm(foundation, element = element)
          let preview = FakePreview(open: held)
          vm.inspector.reread.addLookUp(preview.source)
          let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
          let action = findByAttr(panel, "data-inspector-reread-action", "true")
          need(action)
          TestClock(b).advance(RereadOverdueMs)
          check display(action) == "block"
          let others = b.seamTimers.len # not of the reading
          action.fireEvent("click")
          if held:
            TestClock(b).advance(0)
            check preview.watches == 1
          check b.seamTimers.len > others
          dispose()
          check b.seamTimers.len <= others
          check preview.listening == 0
          check preview.reads == 0

  test "a read waits for an edit until it is written, not for a refused write":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check not vm.previewReadAwaitsCommit()
      let top = panel.field("Padding top")
      need(top)
      r.typeInto(top, "30")
      top.press("Enter")
      check vm.previewReadAwaitsCommit()
      vm.workspaceEditStage.val = wesFailed
      check not vm.previewReadAwaitsCommit()
      vm.workspaceEditStage.val = wesDirty
      vm.write()
      check not vm.previewReadAwaitsCommit()
      vm.inspector.boxCanvasDraft.val = BoxCanvasDraft(property: "padding-top")
      check vm.previewReadAwaitsCommit()
      dispose()

suite "committing box model fields":
  test "a typed side commits through its row's pipeline and is written inside the rule":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      let generation = vm.autoSaveGeneration.val
      top.fireEvent("focus")
      r.typeInto(top, "24")
      top.press("Enter")
      check vm.value("padding-top") == "24px"
      check vm.stacks == (1, 0)
      check vm.autoSaveGeneration.val == generation + 1
      check r.inputOf(top) == "24"
      # The padding side shares its Layout row's wiring: the row follows.
      check r.inputOf(panel.padRowInput("top")) == "24"
      check display(panel.boxMessage) == "none"
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px; padding-top: 24px; }")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == DemoFoundationInitialSource
      check r.inputOf(top) == "18"
      # A margin side, and leaving the field commits as Enter does.
      let left = panel.field("Margin left")
      need(left)
      r.typeInto(left, "10+2")
      left.fireEvent("blur")
      check vm.value("margin-left") == "12px"
      check r.inputOf(left) == "12"
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px; margin-left: 12px; }")
      dispose()

  test "the centre sets every padding side at once with the shorthand":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let centre = panel.field("Padding, all sides")
      need(centre)
      r.typeInto(centre, "20")
      centre.press("Enter")
      check vm.value("padding") == "20px"
      # One declaration, one edit; the sides follow the shorthand.
      check vm.stacks == (1, 0)
      for side in Sides:
        check vm.value("padding-" & side) == "20px"
        check r.inputOf(panel.field("Padding " & side)) == "20"
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 20px; }")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == DemoFoundationInitialSource
      check r.inputOf(centre) == "18"
      dispose()

  test "the margin ring's corner sets every margin side at once with the shorthand":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let corner = panel.field("Margin, all sides")
      need(corner)
      # The sides differ (4px 8px): Mixed, until it sets them all.
      check r.inputOf(corner) == ""
      r.typeInto(corner, "6")
      corner.press("Enter")
      check vm.value("margin") == "6px"
      check vm.stacks == (1, 0)
      for side in Sides:
        check vm.value("margin-" & side) == "6px"
        check r.inputOf(panel.field("Margin " & side)) == "6"
      check r.inputOf(corner) == "6"
      check attr(corner, "placeholder") == ""
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px; margin: 6px; }")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == DemoFoundationInitialSource
      check r.inputOf(panel.field("Margin left")) == "8"
      check r.inputOf(corner) == ""
      dispose()

  test "arrow keys step by 1, by 10 with Shift and by 0.1 with Alt, one commit each":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      top.press("ArrowUp")
      check vm.value("padding-top") == "19px"
      top.press("ArrowUp", shift = true)
      check vm.value("padding-top") == "29px"
      top.press("ArrowDown", alt = true)
      check vm.value("padding-top") == "28.9px"
      check vm.stacks == (3, 0)
      check r.inputOf(top) == "28.9"
      # Padding does not step below zero.
      let bottom = panel.field("Padding bottom")
      need(bottom)
      r.typeInto(bottom, "3")
      bottom.press("Enter")
      bottom.press("ArrowDown", shift = true)
      check vm.value("padding-bottom") == "0px"
      # A margin may be negative.
      let margin = panel.field("Margin top")
      need(margin)
      margin.press("ArrowDown", shift = true)
      check vm.value("margin-top") == "-6px"
      dispose()

  test "a horizontal drag scrubs and commits once; a press without travel only focuses":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      # A click: no travel, no edit; the field takes focus.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 101)
      top.pointer("pointerup", 101)
      check vm.stacks == (0, 0)
      check r.activeElement() == top
      # A drag right increases (two units per pixel near the row), previews in
      # the field while it moves and commits one edit on release.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 104)
      top.pointer("pointermove", 110)
      check r.inputOf(top) == "38"
      check vm.value("padding-top") == "18px"
      check vm.stacks == (0, 0)
      top.pointer("pointerup", 110)
      check vm.value("padding-top") == "38px"
      check vm.stacks == (1, 0)
      # Left decreases, and padding stops at zero.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 20)
      check r.inputOf(top) == "0"
      top.pointer("pointerup", 20)
      check vm.value("padding-top") == "0px"
      check vm.stacks == (2, 0)
      # Cancelled: the value from before the drag, and no edit.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 120)
      check r.inputOf(top) == "40"
      top.fireEvent("pointercancel")
      check r.inputOf(top) == "0"
      top.pointer("pointerup", 120)
      check vm.stacks == (2, 0)
      # Escape during a drag cancels it too.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 110)
      top.press("Escape")
      check r.inputOf(top) == "0"
      top.pointer("pointerup", 110)
      check vm.stacks == (2, 0)
      check vm.value("padding-top") == "0px"
      dispose()

  test "Escape restores the committed value and an empty field commits nothing":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let right = panel.field("Margin right")
      need(right)
      r.typeInto(right, "40")
      right.press("Escape")
      check r.inputOf(right) == "8"
      right.fireEvent("blur")
      check vm.stacks == (0, 0)
      # Removing a declaration is Reset, in a row's menu.
      r.typeInto(right, "")
      right.press("Enter")
      check vm.stacks == (0, 0)
      check vm.value("margin-right") == "8px"
      check r.inputOf(right) == "8"
      # The value already in place is not an edit.
      r.typeInto(right, "8px")
      right.press("Enter")
      check vm.stacks == (0, 0)
      dispose()

const CardRule = ".destination-card { padding: 18px; }"

proc withCardRule(body: string): string =
  ## The example's foundation source with the card's rule set to ``body``.
  DemoFoundationInitialSource.replace(CardRule,
    ".destination-card { " & body & " }")

proc commitField(r: MockRenderer; panel: MockNode; label, value: string) =
  let node = panel.field(label)
  check node != nil
  if node == nil: return
  node.fireEvent("focus")
  r.typeInto(node, value)
  node.press("Enter")

proc sides(vm: EditorVM; prefix: string): seq[string] =
  for side in Sides: result.add vm.value(prefix & side)

proc followers(vm: EditorVM): seq[(string, string)] =
  ## What the preview sets after the last edit's own declaration.
  let history = vm.inspector.undoStack.val
  if history.len > 0: history[^1].sideFollowersAfter else: @[]

const BaseCard = ".destination-card"
const MediaCard = "@media (max-width: 640px) .destination-card"

proc measuredCard(sides: openArray[(string, (string, string))];
    padding = "18px"; matched = @[BaseCard, MediaCard]): ElementRef =
  ## The card as a capture that measured its sides reports it: each side's
  ## computed value and the declaration block that decides it
  ## (`decidingRule`), as the preview bridge's probe names it. ``padding`` is
  ## the shorthand as the rule authors it.
  result = boxElement()
  result.matchedRules = matched
  for prop in result.properties.mitems:
    if prop.name == "padding": prop.value = padding
    for (name, measured) in sides:
      if prop.name == name:
        prop.value = measured[0]
        prop.decidingRule = measured[1]

proc recaptured(vm: EditorVM; values: openArray[(string, string)]) =
  ## Select the card again as a fresh preview capture reports it: computed
  ## values, no provenance, nothing remembered from earlier edits.
  var element = boxElement()
  for prop in element.properties.mitems:
    for (name, value) in values:
      if prop.name == name: prop.value = value
  discard vm.selectInspectorElement(ElementRef())
  check vm.selectInspectorElement(element)

proc recorder(outcomes: ref seq[BoxModelCommitOutcome]):
    proc(outcome: BoxModelCommitOutcome) {.closure.} =
  result = proc(outcome: BoxModelCommitOutcome) = outcomes[].add outcome

suite "box model fields follow the property row's numeric rules":
  test "a typed number is written and shown as typed; arithmetic is formatted":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      r.commitField(panel, "Padding top", "1.50")
      check vm.value("padding-top") == "1.50px"
      check r.inputOf(top) == "1.50"
      # The Layout row that shares the side's wiring shows it the same way.
      check r.inputOf(panel.padRowInput("top")) == "1.50"
      vm.write()
      check foundation[] == withCardRule("padding: 18px; padding-top: 1.50px;")
      # Enter on the unchanged field writes nothing.
      top.press("Enter")
      check vm.stacks == (1, 0)
      for (typed, written, shown) in [("+2", "+2px", "+2"),
          ("1e-2", "1e-2px", "1e-2"), ("-0", "-0px", "-0"),
          ("10PX", "10PX", "10"),
          # No typed unit keeps the side's spelling of pixels, as a row
          # keeps the spelling it writes for its unit.
          ("1.0+1", "2PX", "2")]:
        r.commitField(panel, "Padding top", typed)
        check vm.value("padding-top") == written
        check r.inputOf(top) == shown
        check display(panel.boxMessage) == "none"
      r.commitField(panel, "Padding top", "12")
      check vm.value("padding-top") == "12PX"
      check vm.stacks == (7, 0)
      dispose()

  test "every unit the property takes is accepted, a spaced unit is refused":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let left = panel.field("Margin left")
      need(left)
      for (typed, written, shown) in [("2dvh", "2dvh", "2dvh"),
          ("3cm", "3cm", "3cm"), ("4PT", "4PT", "4PT"), ("1+1svh", "2svh", "2svh"),
          ("5Q", "5Q", "5Q")]:
        r.commitField(panel, "Margin left", typed)
        check vm.value("margin-left") == written
        check r.inputOf(left) == shown
        check display(panel.boxMessage) == "none"
      check vm.stacks == (5, 0)
      vm.write()
      check foundation[] == withCardRule("padding: 18px; margin-left: 5Q;")
      # A space between the number and its unit is two values, refused as
      # on a row and the text path; so is a unit margin does not take.
      for (typed, reason) in [("2 px", "a unit must touch its number (write `2px`)"),
          ("1+1deg", "`margin-left` cannot take '1'. A length needs a unit")]:
        r.commitField(panel, "Margin left", typed)
        check display(panel.boxMessage) == "block"
        check reason in textOf(panel.boxMessage)
        check vm.value("margin-left") == "5Q"
        check r.inputOf(left) == "5Q"
      check vm.stacks == (5, 0)
      dispose()

  test "a step or a scrub moves the value and drops the kept spelling":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      r.commitField(panel, "Padding top", "+2.50")
      check vm.value("padding-top") == "+2.50px"
      top.press("ArrowUp")
      check vm.value("padding-top") == "3.5px"
      check r.inputOf(top) == "3.5"
      top.press("ArrowDown", alt = true)
      check vm.value("padding-top") == "3.4px"
      top.press("ArrowDown", shift = true)
      check vm.value("padding-top") == "0px"
      check vm.stacks == (4, 0)
      # At the bound a step changes nothing and writes nothing.
      top.press("ArrowDown")
      check vm.stacks == (4, 0)
      # A unit the old parse did not read is stepped in its own unit.
      r.commitField(panel, "Padding top", "2DVH")
      top.press("ArrowUp", shift = true)
      check vm.value("padding-top") == "12DVH"
      check r.inputOf(top) == "12DVH"
      # A scrub from a kept spelling that ends where it started is no edit.
      r.commitField(panel, "Padding top", "1.50")
      let edits = vm.stacks
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 110)
      check r.inputOf(top) == "21.5"
      top.pointer("pointermove", 100)
      check r.inputOf(top) == "1.50"
      top.pointer("pointerup", 100)
      check vm.stacks == edits
      check vm.value("padding-top") == "1.50px"
      # One that moves writes the value formatted.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 104)
      top.pointer("pointerup", 104)
      check vm.value("padding-top") == "9.5px"
      dispose()

  test "an authored unit is shown as written, and retyping it in another case is an edit":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "2DVH"
        if prop.name == "margin-left": prop.value = "18PX"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      # Spec "Specialized Editors": any other unit is shown as written.
      check r.inputOf(top) == "2DVH"
      check r.inputOf(panel.field("Margin left")) == "18"
      # Enter on the unchanged field is no edit.
      top.fireEvent("focus")
      top.press("Enter")
      check vm.stacks == (0, 0)
      # The unit retyped in another case is written, as the Pad top row
      # writes it.
      r.commitField(panel, "Padding top", "2dvh")
      check vm.value("padding-top") == "2dvh"
      check r.inputOf(top) == "2dvh"
      check vm.stacks == (1, 0)
      vm.write()
      check foundation[] == withCardRule("padding: 18px; padding-top: 2dvh;")
      # Retyping the authored spelling writes it back.
      r.commitField(panel, "Padding top", "2DVH")
      check vm.value("padding-top") == "2DVH"
      check r.inputOf(top) == "2DVH"
      check vm.stacks == (2, 0)
      # A step keeps the unit as written.
      top.press("ArrowUp")
      check vm.value("padding-top") == "3DVH"
      check r.inputOf(top) == "3DVH"
      dispose()

  test "a scrub and a canvas drag of a side keep its unit as written":
    # The field shows `2DVH` as written; a scrub moves the number and keeps
    # that spelling of the unit, as a row's scrub keeps its unit's spelling.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "2DVH"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      check r.inputOf(top) == "2DVH"
      # Out and back is no edit.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 110)
      check r.inputOf(top) == "22DVH"
      top.pointer("pointermove", 100)
      check r.inputOf(top) == "2DVH"
      top.pointer("pointerup", 100)
      check vm.stacks == (0, 0)
      check vm.value("padding-top") == "2DVH"
      # A scrub of +4 (two units per pixel near the field) writes 10DVH.
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 104)
      check r.inputOf(top) == "10DVH"
      top.pointer("pointerup", 104)
      check vm.value("padding-top") == "10DVH"
      check r.inputOf(top) == "10DVH"
      check vm.stacks == (1, 0)
      vm.write()
      check foundation[] == withCardRule("padding: 18px; padding-top: 10DVH;")
      # A canvas drag of the side moves it at the authored ratio, in DVH.
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(20, 0, 5) == "12.5DVH"
      check r.inputOf(top) == "12.5DVH"
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok and outcomes[][0].changed
      check vm.value("padding-top") == "12.5DVH"
      check vm.stacks == (2, 0)
      dispose()

  test "a canvas drag reads every unit the field reads and keeps it as authored":
    check boxCanvasDragValue("padding-top", 20, 0, 5, "2DVH") == "2.5DVH"
    check boxCanvasDragValue("padding-top", 18, 0, 6, "18PX") == "24PX"
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "18.0px"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check r.inputOf(panel.field("Padding top")) == "18.0"
      # A drag that returns to where it started commits nothing.
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(18, 0, 6) == "24px"
      check vm.moveBoxCanvasDrag(18, 0, 0) == "18px"
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok and not outcomes[][0].changed
      check vm.stacks == (0, 0)
      check vm.value("padding-top") == "18.0px"
      dispose()

suite "shorthand sides follow the rule's declaration order":
  ## CSS cascade within one declaration block: an `!important` declaration
  ## over a normal one, otherwise the later one wins
  ## (https://www.w3.org/TR/css-cascade-4/#cascade-sort). Editor spec
  ## "Native project source capabilities": sides "respect declaration
  ## order"; "Visual box model": an all-sides field is `Mixed` when the sides
  ## differ. The writer is the example's own; each case asserts the file it
  ## wrote, so the expected sides are read off the real declaration order.
  test "a side declared after the shorthand keeps its value; undo, redo and recapture agree":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding top", "24")
      vm.write()
      check foundation[] == withCardRule("padding: 18px; padding-top: 24px;")
      r.commitField(panel, "Padding, all sides", "20")
      check vm.value("padding") == "20px"
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      check r.inputOf(panel.field("Padding top")) == "24"
      check r.inputOf(panel.padRowInput("top")) == "24"
      check r.inputOf(panel.field("Padding, all sides")) == ""
      check panel.field("Padding, all sides").attr("placeholder") == "Mixed"
      check vm.followers == @[("padding-top", "24px"), ("padding-right", "20px"),
        ("padding-bottom", "20px"), ("padding-left", "20px")]
      vm.write()
      check foundation[] == withCardRule("padding: 20px; padding-top: 24px;")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["24px", "18px", "18px", "18px"]
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.write()
      # Captured again: nothing from the earlier edits is on the selection,
      # and the file still decides.
      vm.recaptured({"padding": "20px", "padding-top": "24px", "padding-right": "20px",
        "padding-bottom": "20px", "padding-left": "20px"})
      r.commitField(panel, "Padding, all sides", "22")
      check vm.sides("padding-") == @["24px", "22px", "22px", "22px"]
      vm.write()
      check foundation[] == withCardRule("padding: 22px; padding-top: 24px;")
      # Reset of the later side: the shorthand decides it again.
      check vm.editCssProperty("padding-top", "", pesShared).status == pesAccepted
      check vm.value("padding-top") == "22px"
      vm.write()
      check foundation[] == withCardRule("padding: 22px;")
      dispose()

  test "a margin shorthand inserted after its side reaches it":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Margin top", "10")
      r.commitField(panel, "Margin, all sides", "6")
      check vm.sides("margin-") == @["6px", "6px", "6px", "6px"]
      check r.inputOf(panel.field("Margin, all sides")) == "6"
      vm.write()
      check foundation[] == withCardRule("padding: 18px; margin-top: 10px; margin: 6px;")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("margin-") == @["10px", "8px", "4px", "8px"]
      dispose()

  test "after Reset, a side set before the shorthand is overridden by it":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check vm.editCssProperty("padding", "", pesShared).status == pesAccepted
      vm.write()
      r.commitField(panel, "Padding top", "24")
      r.commitField(panel, "Padding, all sides", "20")
      vm.write()
      check foundation[] == withCardRule("padding-top: 24px; padding: 20px;")
      check vm.sides("padding-") == @["20px", "20px", "20px", "20px"]
      check r.inputOf(panel.field("Padding, all sides")) == "20"
      dispose()

  test "a side a later shorthand in the same rule overrides is refused at the act":
    ## Operator decision of 2026-11-05 (overridden side, option B): an edit of
    ## a side that a later or `!important` shorthand in the same rule still
    ## overrides would change nothing that renders, so it is refused at the
    ## act with that reason, and nothing changes (editor spec "Saving": a
    ## refusal the editor can know at the act is made at the act).
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      let declared = withCardRule("padding-top: 24px; padding: 18px;")
      foundation[] = declared
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding top", "30")
      check vm.stacks == (0, 0)
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.value("padding-top") == "18px"
      check r.inputOf(panel.field("Padding top")) == "18"
      check textOf(panel.boxMessage) == "Padding top: A later `padding` " &
        "declaration in `.destination-card` overrides padding-top, so this " &
        "edit would not change it. Nothing was changed."
      check foundation[] == declared
      # The shorthand itself can still be set, and reaches the side.
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["20px", "20px", "20px", "20px"]
      dispose()

  test "a corner radius declared after border-radius keeps its value":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = withCardRule("padding: 18px; border-radius: 14px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "border-radius":
          prop = cardProperty("border-radius", "14px")
      for corner in ["border-top-left-radius", "border-top-right-radius",
          "border-bottom-right-radius", "border-bottom-left-radius"]:
        element.properties.add cardProperty(corner, "14px")
      let vm = boxVm(foundation, element = element, alsoMapped = @[
        "border-radius", "border-top-left-radius"])
      check vm.editCssProperty("border-top-left-radius", "8px",
        pesShared).status == pesAccepted
      check vm.editCssProperty("border-radius", "12px",
        pesShared).status == pesAccepted
      vm.write()
      check foundation[] == withCardRule(
        "padding: 18px; border-radius: 12px; border-top-left-radius: 8px;")
      check vm.value("border-top-left-radius") == "8px"
      check vm.value("border-top-right-radius") == "12px"
      check vm.value("border-bottom-left-radius") == "12px"
      dispose()

  test "a side an @media rule decides is not moved by the base rule's shorthand":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(
        ".destination-card { font-size: 13px; }",
        ".destination-card { font-size: 13px; padding-top: 30px; }")
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "30px"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["30px", "20px", "20px", "20px"]
      check vm.followers == @[("padding-right", "20px"),
        ("padding-bottom", "20px"), ("padding-left", "20px")]
      dispose()

  test "!important decides over declaration order, on either declaration":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding-top: 24px !important; padding: 18px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "24px"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      check vm.followers[0] == ("padding-top", "24px !important")
      vm.write()
      check foundation[] == withCardRule("padding-top: 24px !important; padding: 20px;")
      # The shorthand important, the side after it: the shorthand decides.
      foundation[] = withCardRule("padding: 18px !important; padding-top: 24px;")
      vm.recaptured({"padding": "18px !important", "padding-top": "18px"})
      r.commitField(panel, "Padding top", "30")
      check vm.value("padding-top") == "18px"
      check vm.inspector.pendingSourceEdits.val.len == 0
      check textOf(panel.boxMessage) == "Padding top: The `!important` " &
        "`padding` declaration in `.destination-card` overrides padding-top, " &
        "so this edit would not change it. Nothing was changed."
      dispose()

  test "a side an @media rule decides keeps its value when the base rule is not in pixels":
    ## Case 1: `1rem` against a captured 30px top cannot be compared; the
    ## capture's measurement of which rule decides the side can.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding: 1rem;").replace(
        ".destination-card { font-size: 13px; }",
        ".destination-card { font-size: 13px; padding-top: 30px; }")
      let vm = boxVm(foundation, element = measuredCard({
        "padding-top": ("30px", MediaCard), "padding-right": ("16px", BaseCard),
        "padding-bottom": ("16px", BaseCard), "padding-left": ("16px", BaseCard)},
        padding = "1rem"))
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["30px", "20px", "20px", "20px"]
      check vm.followers == @[("padding-right", "20px"),
        ("padding-bottom", "20px"), ("padding-left", "20px")]
      check r.inputOf(panel.field("Padding, all sides")) == ""
      dispose()

  test "a side an @media rule decides with the base rule's own value is not moved":
    ## Case 3: the values coincide (18px both), so only the capture's
    ## measurement can say the @media rule decides the top.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(
        ".destination-card { font-size: 13px; }",
        ".destination-card { font-size: 13px; padding-top: 18px; }")
      let vm = boxVm(foundation, element = measuredCard({
        "padding-top": ("18px", MediaCard), "padding-right": ("18px", BaseCard),
        "padding-bottom": ("18px", BaseCard), "padding-left": ("18px", BaseCard)}))
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["18px", "20px", "20px", "20px"]
      check vm.followers.len == 3
      dispose()

  test "a side nothing declared is decided by the rule once it declares it":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = measuredCard({
        "margin-top": ("4px", "none"), "margin-right": ("8px", "none"),
        "margin-bottom": ("4px", "none"), "margin-left": ("8px", "none")}))
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Margin, all sides", "6")
      check vm.sides("margin-") == @["6px", "6px", "6px", "6px"]
      dispose()

  test "a side an edit declares is the rule's for the next edit, before any capture":
    ## The measurement on the selection follows the editor's own edits: the
    ## side Margin top declared is the rule's when Margin, all sides is
    ## inserted after it, so its undo puts the side back in the preview.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = measuredCard({
        "margin-top": ("4px", "none"), "margin-right": ("8px", "none"),
        "margin-bottom": ("4px", "none"), "margin-left": ("8px", "none")}))
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Margin top", "10")
      r.commitField(panel, "Margin, all sides", "6")
      let history = vm.inspector.undoStack.val
      check history[^1].sideFollowersBefore == @[("margin-top", "10px")]
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.value("margin-top") == "10px"
      dispose()

  test "a writer's rule the capture does not know by name is compared by value":
    ## The capture named the card's rule `article.destination-card`; the
    ## writer names it `.destination-card`. Trusting the measurement would
    ## say no side is the writer's and move nothing; the value comparison
    ## moves the sides the rule gave their values.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      const Spelled = "article.destination-card"
      let vm = boxVm(foundation, element = measuredCard({
        "padding-top": ("18px", Spelled), "padding-right": ("18px", Spelled),
        "padding-bottom": ("18px", Spelled), "padding-left": ("18px", Spelled)},
        matched = @[Spelled]))
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["20px", "20px", "20px", "20px"]
      check vm.followers.len == 4
      dispose()

  test "a var() shorthand before the edit: the rule after it decides every side":
    ## Case 2: the shorthand before the edit does not expand, but the rule the
    ## write produces does, and a later side still decides its own.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding: var(--wl-space-card); padding-top: 24px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        case prop.name
        of "padding": prop.value = "var(--wl-space-card)"
        of "padding-top": prop.value = "24px"
        of "padding-right", "padding-bottom", "padding-left": prop.value = "16px"
        else: discard
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      vm.write()
      check foundation[] == withCardRule("padding: 20px; padding-top: 24px;")
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      check vm.followers[0] == ("padding-top", "24px")
      dispose()

  test "a shorthand whose sides its text does not say still lets a later side decide":
    ## A multi-value list with `var()` gives the sides values its text does
    ## not spell out; each side is read on its own, so the later
    ## `padding-top` still decides the top after the edit.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding: var(--wl-space-card) 4px; padding-top: 24px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        case prop.name
        of "padding": prop.value = "var(--wl-space-card) 4px"
        of "padding-top": prop.value = "24px"
        of "padding-right", "padding-left": prop.value = "4px"
        of "padding-bottom": prop.value = "16px"
        else: discard
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      dispose()

  test "a shorthand set to a variable shows the variable on every side":
    ## Editor spec "Visual box model": a field shows a function as written,
    ## and the all-sides field the value the sides agree on.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "1.5rem")
      check vm.sides("padding-") == @["1.5rem", "1.5rem", "1.5rem", "1.5rem"]
      r.commitField(panel, "Padding, all sides", "var(--wl-space-card)")
      # A typed variable is written as typed, and the shorthand's own row
      # shows it; so do its sides.
      const token = "var(--wl-space-card)"
      check vm.value("padding") == token
      for side in Sides:
        check vm.value("padding-" & side) == token
        check r.inputOf(panel.field("Padding " & side)) == token
      check r.inputOf(panel.field("Padding, all sides")) == token
      # A canvas handle reads the side as shown: not a number, so a press is
      # refused rather than scaled from the earlier length.
      check vm.boxCanvasDragRefusal("padding-top") ==
        "Padding top: Type a numeric value to replace " & token & "."
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["1.5rem", "1.5rem", "1.5rem", "1.5rem"]
      dispose()

  test "a shorthand set to a variable without a writer's order shows it too":
    ## The same through `withShorthandSides` alone (no `ruleDeclarations`).
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, orderless = true)
      check vm.editCssProperty("padding", "var(--wl-space-card)",
        pesShared).status == pesAccepted
      check vm.sides("padding-") == @["var(--wl-space-card)",
        "var(--wl-space-card)", "var(--wl-space-card)", "var(--wl-space-card)"]
      dispose()

  test "`! important` with a space is a priority":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding-top: 24px ! important; padding: 18px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "24px"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      check vm.followers[0] == ("padding-top", "24px !important")
      dispose()

  test "a value edit keeps the declaration's !important in the file; undo and redo restore it exactly":
    ## The preview keeps the declaration's priority and adds none, so the
    ## written file does too (editor spec "Visual box model": the preview
    ## shows the same values before the write and after it, and through undo
    ## and redo).
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      # The shorthand, important; a side, important with a spaced, upper-case
      # priority; a side with none.
      let declared = withCardRule("padding: 18px !important; " &
        "padding-left: 6px ! IMPORTANT; margin-top: 4px;")
      foundation[] = declared
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-left": prop.value = "6px"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      vm.write()
      let shorthand = withCardRule("padding: 20px !important; " &
        "padding-left: 6px ! IMPORTANT; margin-top: 4px;")
      check foundation[] == shorthand
      r.commitField(panel, "Padding left", "9")
      vm.write()
      let longhand = withCardRule("padding: 20px !important; " &
        "padding-left: 9px ! IMPORTANT; margin-top: 4px;")
      check foundation[] == longhand
      # No priority is manufactured on a declaration that has none.
      r.commitField(panel, "Margin top", "7")
      vm.write()
      let plain = withCardRule("padding: 20px !important; " &
        "padding-left: 9px ! IMPORTANT; margin-top: 7px;")
      check foundation[] == plain
      # Undo, written each time, puts back exactly what each write replaced.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == longhand
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == shorthand
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == declared
      # Redo, written each time, puts every edit back with its priority.
      for expected in [shorthand, longhand, plain]:
        check vm.runEditorCommand(eckRedo).status == ecsSucceeded
        vm.write()
        check foundation[] == expected
      dispose()

  test "the example writer reads an unquoted url() whole and refuses an unterminated comment":
    ## Round-2 review residual R5: `url(a/*b)` is one token in CSS Syntax, so
    ## an edit replaces it whole, and a value whose comment never closes is
    ## refused at the writer with the reason, nothing written.
    ## (Round 3, R6: such a comment runs to the end of the file, so the rule
    ## it sits in is not a closed rule and the writer says so.)
    let vector = new(string)
    vector[] = "<svg/>"
    let foundation = new(string)
    let adapter = demoVectorEditAdapter(vector, foundation)
    var entry: WorkspaceEditableSchemaEntry
    for candidate in adapter.schema:
      if candidate.key == "classes.destination-card.padding": entry = candidate
    check entry.key.len > 0
    let plan = SourceEditPlan(file: DemoFoundationSource, property: "padding",
      schemaKey: entry.key, newValue: "url(c)")
    let url = adapter.patchFile(plan, withCardRule("padding: url(a/*b) !important;"), entry)
    check url.ok
    check url.patch.afterContent == withCardRule("padding: url(c) !important;")
    let open = adapter.patchFile(plan, withCardRule("padding: 18px /* open;"), entry)
    check not open.ok
    check open.diagnostics.len == 1
    # The comment never closes, so it runs to the end of the file and
    # swallows the rule's `}` (CSS Syntax): there is no closed rule to write.
    check "has no .destination-card rule" in open.diagnostics[0].message
    check "No source was changed." in open.diagnostics[0].message

  test "the example writer finds its rule and declarations past a }, ; or name inside a comment, string or url()":
    ## Round-3 review R6: the example writer's own rule finder read a `}` in
    ## a comment, string or unquoted url() as the rule's end, so a value set
    ## with no expected old value (as after Reset) was written inside the
    ## comment or string. It now reads them as CSS Syntax does
    ## (`css_patch.skipCssOpaque`).
    let vector = new(string)
    vector[] = "<svg/>"
    let foundation = new(string)
    let adapter = demoVectorEditAdapter(vector, foundation)
    var entry: WorkspaceEditableSchemaEntry
    for candidate in adapter.schema:
      if candidate.key == "classes.destination-card.padding": entry = candidate
    let plan = SourceEditPlan(file: DemoFoundationSource, property: "padding",
      schemaKey: entry.key, newValue: "20px")
    for (before, after) in [
        ("/* } */ padding: 18px;", "/* } */ padding: 20px;"),
        ("content: \"}\"; padding: 18px;", "content: \"}\"; padding: 20px;"),
        ("background: url(a}b); padding: 18px;", "background: url(a}b); padding: 20px;"),
        ("content: \"padding: 1px;\"; padding: 18px;", "content: \"padding: 1px;\"; padding: 20px;"),
        # The append path, as after Reset: no padding declared yet.
        ("/* } */ color: red;", "/* } */ color: red; padding: 20px;"),
        ("content: \"}\";", "content: \"}\"; padding: 20px;"),
        ("background: url(a}b);", "background: url(a}b); padding: 20px;")]:
      let written = adapter.patchFile(plan, withCardRule(before), entry)
      check written.ok
      check written.patch.afterContent == withCardRule(after)
    # Reset removes the one real declaration, not a name inside a string.
    var reset = plan
    reset.planKind = cspPropertyRemoval
    reset.newValue = ""
    let removed = adapter.patchFile(reset,
      withCardRule("content: \"padding: 1px;\"; padding: 18px;"), entry)
    check removed.ok
    check removed.patch.afterContent == withCardRule("content: \"padding: 1px;\";")

  test "without writer order, a side whose value the capture read still follows the shorthand":
    ## Approved wording: "Without either, every side follows the shorthand."
    ## A capture that read `var(--wl-space-card)` off the preview keeps it as
    ## the side's authored value (shown, and refusing a canvas drag), but that
    ## is no statement that the side is its own declaration
    ## (`authoredFromCapture`).
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name in ["padding-top", "padding-right", "padding-bottom",
            "padding-left"]:
          prop.value = "16px"
          prop.authoredValue = "var(--wl-space-card)"
          prop.authoredFromCapture = true
      let vm = boxVm(foundation, element = element, orderless = true)
      check vm.boxCanvasDragRefusal("padding-top") ==
        "Padding top: Type a numeric value to replace var(--wl-space-card)."
      check vm.editCssProperty("padding", "20px", pesShared).status == pesAccepted
      for prop in vm.inspector.selectedElement.val.properties:
        if prop.name in ["padding-top", "padding-right", "padding-bottom",
            "padding-left"]:
          check prop.value == "20px"
          check prop.authoredValue == "20px"
      dispose()

  test "a native catalog's owners decide which sides a shorthand edit moves":
    ## Case 4: the catalog states, per side, the declaration that decides it
    ## (`sourceDeclarations`, read into `sourceOwner`). Sides the shorthand
    ## owns follow it, authored value included, before the catalog is
    ## published again; a side its own later declaration owns does not.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        case prop.name
        of "padding": prop.authoredValue = "18px"
        of "padding-top":
          prop.value = "24px"; prop.authoredValue = "24px"
          prop.sourceOwner = "padding-top"
        of "padding-right", "padding-bottom", "padding-left":
          prop.authoredValue = "18px"; prop.sourceOwner = "padding"
        else: discard
      let vm = boxVm(foundation, element = element, orderless = true)
      check vm.editCssProperty("padding", "20px", pesShared).status == pesAccepted
      for prop in vm.inspector.selectedElement.val.properties:
        case prop.name
        of "padding-top":
          check prop.value == "24px"
          check prop.authoredValue == "24px"
        of "padding-right", "padding-bottom", "padding-left":
          check prop.value == "20px"
          check prop.authoredValue == "20px"
        else: discard
      dispose()

  test "a corner radius's order is read from the rule, with `!important`":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = withCardRule(
        "padding: 18px; border-top-left-radius: 8px ! important; border-radius: 14px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "border-radius":
          prop = cardProperty("border-radius", "14px")
      for corner in ["border-top-left-radius", "border-top-right-radius",
          "border-bottom-right-radius", "border-bottom-left-radius"]:
        element.properties.add cardProperty(corner,
          if corner == "border-top-left-radius": "8px" else: "14px")
      let vm = boxVm(foundation, element = element, alsoMapped = @[
        "border-radius", "border-top-left-radius"])
      check vm.editCssProperty("border-radius", "12px",
        pesShared).status == pesAccepted
      check vm.value("border-top-left-radius") == "8px"
      check vm.value("border-top-right-radius") == "12px"
      dispose()

suite "refusals":
  test "an invalid value is refused at the act, and the field is put back":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let left = panel.field("Padding left")
      need(left)
      let generation = vm.autoSaveGeneration.val
      for (text, reason) in [
          ("-4", "`padding-left` cannot take '-4px'. It cannot be negative."),
          ("4s", "`padding-left` cannot take '4s'. It takes a length or percentage")]:
        r.typeInto(left, text)
        left.press("Enter")
        check reason in textOf(panel.boxMessage)
        check attr(panel.boxMessage, "role") == "alert"
        check display(panel.boxMessage) == "block"
        check r.inputOf(left) == "18"
        check vm.value("padding-left") == "18px"
      check vm.stacks == (0, 0)
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.autoSaveGeneration.val == generation
      # The next accepted commit clears the reason.
      r.typeInto(left, "6")
      left.press("Enter")
      check vm.value("padding-left") == "6px"
      check display(panel.boxMessage) == "none"
      dispose()

  test "a side no project entry maps is refused with the writer's reason":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, mapSides = false)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Margin top")
      need(top)
      r.typeInto(top, "12")
      top.press("Enter")
      check "No project schema or source map entry can safely represent this edit" in
        textOf(panel.boxMessage)
      check r.inputOf(top) == "4"
      check vm.value("margin-top") == "4px"
      check vm.stacks == (0, 0)
      # The mapped shorthand is still written by the centre.
      let centre = panel.field("Padding, all sides")
      need(centre)
      r.typeInto(centre, "22")
      centre.press("Enter")
      check vm.value("padding") == "22px"
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 22px; }")
      dispose()

  test "a read-only workspace makes every field read-only with the reason":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, writable = false)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      for label in ["Margin top", "Padding left", "Padding, all sides"]:
        let node = panel.field(label)
        check node != nil
        if node != nil:
          check attr(node, "readonly") == "true"
          check attr(node, "title") ==
            "This project is view-only, so changes cannot be saved."
      let top = panel.field("Padding top")
      need(top)
      r.typeInto(top, "30")
      top.press("Enter")
      check textOf(panel.boxMessage) ==
        "Padding top: This project is view-only, so changes cannot be saved."
      check r.inputOf(top) == "18"
      top.press("ArrowUp")
      top.pointer("pointerdown", 100)
      top.pointer("pointermove", 130)
      top.pointer("pointerup", 130)
      check vm.value("padding-top") == "18px"
      check vm.stacks == (0, 0)
      dispose()

  test "another selection clears the reason":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let left = panel.field("Padding left")
      need(left)
      r.typeInto(left, "-1")
      left.press("Enter")
      check display(panel.boxMessage) == "block"
      var other = boxElement()
      other.id = "destination-card-copy"
      check vm.selectInspectorElement(other)
      check display(panel.boxMessage) == "none"
      dispose()

  test "another selection discards a draft and a drag made on the previous one":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let left = panel.field("Padding left")
      need(left)
      var other = boxElement()
      other.id = "destination-card-copy"
      for prop in other.properties.mitems:
        if prop.name == "padding-left": prop.value = "7px"
      # A typed value not yet committed belongs to the element it was typed
      # for: another selection shows its own value, and leaving the field
      # afterwards applies nothing to it.
      r.typeInto(left, "30")
      check vm.selectInspectorElement(other)
      check r.inputOf(left) == "7"
      left.fireEvent("blur")
      left.press("Enter")
      check vm.value("padding-left") == "7px"
      check vm.stacks == (0, 0)
      # So does a drag in progress: released on the new selection, it commits
      # nothing.
      check vm.selectInspectorElement(boxElement())
      check r.inputOf(left) == "18"
      left.pointer("pointerdown", 100)
      left.pointer("pointermove", 110)
      check r.inputOf(left) == "38"
      check vm.selectInspectorElement(other)
      check r.inputOf(left) == "7"
      left.pointer("pointerup", 110)
      check vm.value("padding-left") == "7px"
      check vm.stacks == (0, 0)
      dispose()

  test "a Mixed all-sides field cannot be scrubbed, and says so":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let margins = panel.field("Margin, all sides")
      need(margins)
      check r.inputOf(margins) == ""
      margins.pointer("pointerdown", 100)
      margins.pointer("pointermove", 120)
      margins.pointer("pointerup", 120)
      check textOf(panel.boxMessage) == "Margin, all sides: The sides " &
        "differ (Mixed); type a value to set them all."
      check r.inputOf(margins) == ""
      check vm.stacks == (0, 0)
      dispose()

suite "scope, raw CSS, search and native projects":
  test "a padding side commits at the scope chosen on its row, which the box model shows":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      top.fireEvent("focus")
      # Closed, the box model mounts no scope chips (nor a hidden overflow
      # menu); open, it shows the focused field's.
      check findByAttr(panel, "aria-label",
        "Apply shared class scope for padding-top in the box model") == nil
      panel.toggle.fireEvent("click")
      let note = findByAttr(panel, "data-box-model-scope", "true")
      need(note)
      check textOf(note).startsWith("Padding top (padding-top) · Shared class")
      let boxShared = findByAttr(panel, "aria-label",
        "Apply shared class scope for padding-top in the box model")
      need(boxShared)
      check attr(boxShared, "aria-pressed") == "true"
      # Choose the local instance on the row (which re-commits the row's value
      # there): the box model's field commits there too, and says so.
      let rowLocal = findByAttr(findByAttr(panel, "data-property-row", "pad-top"),
        "aria-label", "Apply local instance scope for padding-top")
      need(rowLocal)
      rowLocal.fireEvent("click")
      check vm.stacks == (1, 0)
      check textOf(note).startsWith("Padding top (padding-top) · Local instance")
      let boxLocal = findByAttr(panel, "aria-label",
        "Apply local instance scope for padding-top in the box model")
      need(boxLocal)
      check attr(boxLocal, "aria-pressed") == "true"
      r.typeInto(top, "26")
      top.press("Enter")
      check vm.value("padding-top") == "26px"
      check vm.stacks == (2, 0)
      check vm.inspector.undoStack.val[^1].record.newValue == "26px"
      check vm.inspector.undoStack.val[^1].record.sourceScope == sskLocalInstance
      # Choosing a scope in the box model re-commits the field's value there,
      # as a row's chip does, and the row follows.
      let shared = findByAttr(panel, "aria-label",
        "Apply shared class scope for padding-top in the box model")
      need(shared)
      shared.fireEvent("click")
      check vm.stacks == (3, 0)
      check vm.inspector.undoStack.val[^1].record.sourceScope == sskSharedClass
      check vm.inspector.undoStack.val[^1].record.newValue == "26px"
      check textOf(note).startsWith("Padding top (padding-top) · Shared class")
      check attr(findByAttr(findByAttr(panel, "data-property-row", "pad-top"),
        "aria-label", "Apply shared class scope for padding-top"),
        "aria-pressed") == "true"
      # Focus follows to the margin: its own scope is shown.
      let margin = panel.field("Margin bottom")
      need(margin)
      margin.fireEvent("focus")
      check textOf(note).startsWith("Margin bottom (margin-bottom) · ")
      dispose()

  test "the margin sides are Layout's raw CSS; the search finds the box model by margin":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let raw = findByAttr(panel, "aria-label", "Show raw CSS for Layout section")
      need(raw)
      raw.fireEvent("click")
      let text = r.inputOf(findByAttr(panel, "aria-label",
        "Edit raw CSS for Layout section"))
      for side in Sides:
        check ("margin-" & side & ": " & vm.value("margin-" & side) & ";") in text
      raw.fireEvent("click")
      let layoutRow = findByAttr(panel, "data-inspector-section-row", "layout")
      need(layoutRow)
      let toggle = panel.toggle
      need(toggle)
      vm.inspector.setSectionSearch("margin")
      check display(layoutRow) == "flex"
      check attr(toggle, "data-inspector-search-match") == "true"
      vm.inspector.setSectionSearch("box model")
      check display(layoutRow) == "flex"
      # The border ring is Stroke's to edit: a border property does not list
      # Layout.
      vm.inspector.setSectionSearch("border-width")
      check display(layoutRow) == "none"
      check attr(toggle, "data-inspector-search-match") == "false"
      vm.inspector.setSectionSearch("")
      check display(layoutRow) == "flex"
      check attr(toggle, "data-inspector-search-match") == "false"
      dispose()

  test "a native source project receives the field's commit, and its refusal puts the field back":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      var sent: seq[(string, string, SourceScopeChoiceKind)] = @[]
      var answer = true
      vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
          scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
        sent.add (property, value, scope)
        if answer: done(true, "")
        else: done(false, "The project changed padding-right on disk.")
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let right = panel.field("Padding right")
      need(right)
      r.typeInto(right, "2rem")
      right.press("Enter")
      check sent.len == 1
      if sent.len == 1:
        check sent[0][0] == "padding-right"
        check sent[0][1] == "2rem"
      check display(panel.boxMessage) == "none"
      answer = false
      r.typeInto(right, "30")
      right.press("Enter")
      check sent.len == 2
      check textOf(panel.boxMessage) ==
        "Padding right: The project changed padding-right on disk."
      check r.inputOf(right) == "18"
      dispose()

  test "a native source project is not asked to write what the editor can refuse itself":
    ## The native bridge decides its own writes, so the inspector checks what
    ## it can know before calling it: the selection exposes the property and
    ## the workspace is writable.
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      for writable in [true, false]:
        let vm = boxVm(foundation, writable = writable,
          element = if writable: demoInspectorElement() else: boxElement())
        var sent = 0
        vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
            scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
          inc sent
          done(true, "")
        let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
        let top = panel.field("Padding top")
        need(top)
        r.typeInto(top, "30")
        top.press("Enter")
        check sent == 0
        check textOf(panel.boxMessage) == "Padding top: " &
          (if writable: "Can't change the top padding on this element."
           else: "This project is view-only, so changes cannot be saved.")
        check r.inputOf(top) == "18"
      # A declaration the native project says it cannot write is read-only
      # with its reason, and is not sent.
      block:
        var element = boxElement()
        for prop in element.properties.mitems:
          if prop.name == "padding-top":
            prop.authoredValue = "18px"
            prop.nativeEditRefusal = "the declaration is inside an @media rule."
        let vm = boxVm(foundation, element = element)
        vm.hasAsyncSourceProject = true
        vm.sourceAdapterReady.val = true
        var sent = 0
        vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
            scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
          inc sent
          done(true, "")
        let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
        let top = panel.field("Padding top")
        need(top)
        check attr(top, "title") ==
          "Read-only: the declaration is inside an @media rule."
        r.typeInto(top, "30")
        top.press("Enter")
        check sent == 0
        check textOf(panel.boxMessage) ==
          "Padding top: Read-only: the declaration is inside an @media rule."
      # An invalid value is refused by its validation before the bridge.
      let vm = boxVm(foundation)
      var sent = 0
      vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
          scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
        inc sent
        done(true, "")
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let left = panel.field("Padding left")
      need(left)
      r.typeInto(left, "-3")
      left.press("Enter")
      check sent == 0
      check "`padding-left` cannot take '-3px'. It cannot be negative." in
        textOf(panel.boxMessage)
      check r.inputOf(left) == "18"
      dispose()

# The selection overlay's margin and padding handles (editor spec "Visual box
# model": "drag handles on canvas for live preview"). The preview frame draws
# them and previews a drag there; these cases drive what the frame asks the
# editor -- `beginBoxCanvasDrag`, `moveBoxCanvasDrag`, `commitBoxCanvasDrag`,
# `cancelBoxCanvasDrag`, exactly the calls `component_edit`'s bridge makes --
# against the mounted production inspector, whose box model shows the drag and
# commits it. The frame side (handles, capture, Escape, the preview rule) is
# the editor-example Playwright case
# `e2e_canvas_box_handles_preview_commit_cancel_and_refusal`.

suite "canvas margin and padding handles":
  test "a handle follows the pointer: padding grows into the content, margin away from it":
    check boxCanvasHandles.len == 8
    # A padding handle on the content edge: down for top, up for bottom,
    # right for left, left for right add padding.
    check boxCanvasDragValue("padding-top", 18, 0, 6) == "24px"
    check boxCanvasDragValue("padding-bottom", 18, 0, -6) == "24px"
    check boxCanvasDragValue("padding-left", 18, 6, 0) == "24px"
    check boxCanvasDragValue("padding-right", 18, -6, 0) == "24px"
    # A margin handle on the margin edge: outwards adds margin.
    check boxCanvasDragValue("margin-top", 4, 0, -6) == "10px"
    check boxCanvasDragValue("margin-bottom", 4, 0, 6) == "10px"
    check boxCanvasDragValue("margin-left", 8, -2, 0) == "10px"
    check boxCanvasDragValue("margin-right", 8, 2, 0) == "10px"
    # The other axis is ignored; the value is whole pixels.
    check boxCanvasDragValue("padding-top", 18, 40, 2.6) == "21px"
    check boxCanvasDragValue("padding-top", 18.4, 0, 0) == "18px"
    # Padding stops at zero; a margin may go negative, without "-0".
    check boxCanvasDragValue("padding-top", 18, 0, -40) == "0px"
    check boxCanvasDragValue("margin-top", 4, 0, 10) == "-6px"
    check boxCanvasDragValue("margin-top", 0, 0, 0.2) == "0px"
    # Another unit keeps its authored digits: a drag that returns to the
    # start gives back the authored value, however many decimals it has.
    check boxCanvasDragValue("padding-top", 19.75296, 0, 0, "1.23456rem") == "1.23456rem"
    check boxCanvasDragValue("padding-top", 16, 0, 1, "1.00001rem") == "1.06251rem"
    # Not a handle, or not a number: no value.
    check boxCanvasDragValue("border-top", 1, 0, 1) == ""
    check boxCanvasDragValue("padding-top", NaN, 0, 1) == ""
    check boxCanvasDragValue("padding-top", 1, Inf, 1) == ""
    # Shift at the press drags every side: the shorthand.
    check boxCanvasDragProperty("padding-left", false) == "padding-left"
    check boxCanvasDragProperty("padding-left", true) == "padding"
    check boxCanvasDragProperty("margin-top", true) == "margin"
    check boxCanvasDragProperty("gap", false) == ""

  test "a side's drag shows in its field as it moves and commits one edit on release":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      let centre = panel.field("Padding, all sides")
      need(top)
      need(centre)
      let generation = vm.autoSaveGeneration.val
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(18, 0, 3) == "21px"
      check vm.moveBoxCanvasDrag(18, 0, 6) == "24px"
      # The field shows the drag, the all-sides field sees the sides differ,
      # and nothing is committed yet.
      check r.inputOf(top) == "24"
      check attr(top, "data-box-model-draft") == "true"
      check attr(top, "data-committed-value") == "18"
      check r.inputOf(centre) == ""
      check r.inputOf(panel.field("Padding left")) == "18"
      check r.inputOf(panel.padRowInput("top")) == "18"
      check vm.value("padding-top") == "18px"
      check vm.stacks == (0, 0)
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1
      check outcomes[][0].ok
      check vm.value("padding-top") == "24px"
      check vm.stacks == (1, 0)
      check vm.autoSaveGeneration.val == generation + 1
      check vm.inspector.boxCanvasDraft.val.property == ""
      check r.inputOf(top) == "24"
      check attr(top, "data-box-model-draft") == "false"
      # Its Layout row shares the wiring, and follows.
      check r.inputOf(panel.padRowInput("top")) == "24"
      check display(panel.boxMessage) == "none"
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px; padding-top: 24px; }")
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == DemoFoundationInitialSource
      check r.inputOf(top) == "18"
      dispose()

  test "a padding side's drag commits at the scope chosen on its Layout row":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let rowLocal = findByAttr(findByAttr(panel, "data-property-row", "pad-top"),
        "aria-label", "Apply local instance scope for padding-top")
      need(rowLocal)
      rowLocal.fireEvent("click")
      check vm.stacks == (1, 0)
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(18, 0, 8) == "26px"
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok
      check vm.stacks == (2, 0)
      check vm.inspector.undoStack.val[^1].record.newValue == "26px"
      check vm.inspector.undoStack.val[^1].record.sourceScope == sskLocalInstance
      dispose()

  test "Shift at the press drags every side, with the shorthand, as one edit":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check vm.beginBoxCanvasDrag("padding-left", true) == "padding"
      check vm.moveBoxCanvasDrag(18, 6, 0) == "24px"
      for label in ["Padding top", "Padding right", "Padding bottom",
          "Padding left", "Padding, all sides"]:
        check r.inputOf(panel.field(label)) == "24"
      check r.inputOf(panel.field("Margin top")) == "4"
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok
      check vm.value("padding") == "24px"
      check vm.stacks == (1, 0)
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 24px; }")
      dispose()

  test "a margin handle commits its margin side":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check vm.beginBoxCanvasDrag("margin-bottom", false) == "margin-bottom"
      check vm.moveBoxCanvasDrag(4, 0, 10) == "14px"
      check r.inputOf(panel.field("Margin bottom")) == "14"
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok
      check vm.value("margin-bottom") == "14px"
      check vm.stacks == (1, 0)
      vm.write()
      check foundation[] == DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }",
        ".destination-card { padding: 18px; margin-bottom: 14px; }")
      dispose()

  test "cancelling, or releasing without moving, commits nothing and puts the fields back":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let right = panel.field("Padding right")
      need(right)
      let outcomes = new(seq[BoxModelCommitOutcome])
      # Escape, pointer cancellation or a lost capture.
      check vm.beginBoxCanvasDrag("padding-right", false) == "padding-right"
      check vm.moveBoxCanvasDrag(18, -12, 0) == "30px"
      check r.inputOf(right) == "30"
      vm.cancelBoxCanvasDrag()
      check r.inputOf(right) == "18"
      check attr(right, "data-box-model-draft") == "false"
      check not vm.commitBoxCanvasDrag(recorder(outcomes))
      # A press that never moved.
      check vm.beginBoxCanvasDrag("padding-right", false) == "padding-right"
      check not vm.commitBoxCanvasDrag(recorder(outcomes))
      # A drag back to where it started commits nothing either.
      check vm.beginBoxCanvasDrag("padding-right", false) == "padding-right"
      check vm.moveBoxCanvasDrag(18, 0, 0) == "18px"
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok and not outcomes[][0].changed
      check vm.value("padding-right") == "18px"
      check vm.stacks == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      # Not a handle, or nothing selected: no drag starts.
      check vm.beginBoxCanvasDrag("gap", false) == ""
      vm.clearInspectorSelection()
      check vm.beginBoxCanvasDrag("padding-top", false) == ""
      dispose()

  test "another selection discards a drag started on the previous one":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      var other = boxElement()
      other.id = "destination-card-copy"
      for prop in other.properties.mitems:
        if prop.name == "padding-top": prop.value = "7px"
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(18, 0, 6) == "24px"
      check vm.selectInspectorElement(other)
      # The new selection's field shows its own value, not the drag.
      check r.inputOf(top) == "7"
      check attr(top, "data-box-model-draft") == "false"
      # The frame's next move learns the drag is over; the release commits
      # nothing, to either element.
      check vm.moveBoxCanvasDrag(18, 0, 8) == ""
      check not vm.commitBoxCanvasDrag(recorder(outcomes))
      # Released straight after the selection changed: the same.
      check vm.selectInspectorElement(boxElement())
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(18, 0, 6) == "24px"
      check vm.selectInspectorElement(other)
      check not vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 0
      check vm.value("padding-top") == "7px"
      check vm.stacks == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "a refused drag puts the field back and says why":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, mapSides = false)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(18, 0, 12) == "30px"
      check r.inputOf(top) == "30"
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1
      check not outcomes[][0].ok
      check "No project schema or source map entry can safely represent this edit" in
        outcomes[][0].message
      check textOf(panel.boxMessage) == "Padding top: " & outcomes[][0].message
      check r.inputOf(top) == "18"
      check vm.value("padding-top") == "18px"
      check vm.stacks == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "a read-only workspace refuses a drag with the reason":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, writable = false)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.beginBoxCanvasDrag("margin-left", true) == "margin"
      check vm.moveBoxCanvasDrag(8, -4, 0) == "12px"
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1
      check not outcomes[][0].ok
      check outcomes[][0].message == "This project is view-only, so changes cannot be saved."
      check textOf(panel.boxMessage) ==
        "Margin, all sides: This project is view-only, so changes cannot be saved."
      check vm.stacks == (0, 0)
      dispose()

  test "without a mounted box model a release is refused, not lost":
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    var vm: EditorVM
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      vm = boxVm(foundation)
      discard renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check vm.inspector.boxCanvasCommit != nil
      dispose()
    # Disposing the panel takes its commit with it.
    check vm.inspector.boxCanvasCommit == nil
    let outcomes = new(seq[BoxModelCommitOutcome])
    check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
    check vm.moveBoxCanvasDrag(18, 0, 6) == "24px"
    check vm.commitBoxCanvasDrag(recorder(outcomes))
    check outcomes[].len == 1
    check not outcomes[][0].ok
    check outcomes[][0].message ==
      "The box model is not available to commit padding-top."
    check vm.value("padding-top") == "18px"
    check vm.stacks == (0, 0)

  test "a native source project receives the drag's commit, and its later answer settles it":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      var asked: seq[(string, string)] = @[]
      var answer: proc(ok: bool; diagnostic: string)
      vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
          scope: SourceScopeChoiceKind;
          done: proc(ok: bool; diagnostic: string) {.closure.}) =
        asked.add (property, value)
        answer = done
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.beginBoxCanvasDrag("padding-bottom", false) == "padding-bottom"
      check vm.moveBoxCanvasDrag(18, 0, -2) == "20px"
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check asked == @[("padding-bottom", "20px")]
      # Nothing is settled until the project answers.
      check outcomes[].len == 0
      check answer != nil
      if answer != nil: answer(false, "Refused by the project.")
      check outcomes[].len == 1
      check not outcomes[][0].ok
      check outcomes[][0].message == "Refused by the project."
      check textOf(panel.boxMessage) == "Padding bottom: Refused by the project."
      dispose()

  test "a drag keeps the side's authored unit, as the field's scrub does":
    # Pixels, or no authored value, give whole pixels.
    check boxCanvasDragValue("padding-top", 18, 0, 6, "18px") == "24px"
    check boxCanvasDragValue("padding-top", 18, 0, 6, "18") == "24px"
    check boxCanvasDragValue("padding-top", 18, 0, 6) == "24px"
    # Another unit moves by the whole pixels dragged at its used ratio:
    # 1.5rem used as 24px is 1/16rem per pixel.
    check boxCanvasDragValue("padding-top", 24, 0, 6, "1.5rem") == "1.875rem"
    check boxCanvasDragValue("padding-top", 24, 0, 5.6, "1.5rem") == "1.875rem"
    check boxCanvasDragValue("padding-left", 40, 4, 0, "10%") == "11%"
    check boxCanvasDragValue("margin-top", 16, 0, 32, "1em") == "-1em"
    # A drag back to the start gives back the authored value, at its
    # precision; padding still stops at zero.
    check boxCanvasDragValue("padding-top", 20.8, 0, 0, "1.3rem") == "1.3rem"
    check boxCanvasDragValue("padding-top", 24, 0, -40, "1.5rem") == "0rem"
    # A zero has no ratio: pixels.
    check boxCanvasDragValue("padding-top", 0, 0, 6, "0rem") == "6px"
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.value = "1.5rem"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      let top = panel.field("Padding top")
      need(top)
      check r.inputOf(top) == "1.5rem"
      check vm.beginBoxCanvasDrag("padding-top", false) == "padding-top"
      check vm.moveBoxCanvasDrag(24, 0, 6) == "1.875rem"
      check r.inputOf(top) == "1.875rem"
      let outcomes = new(seq[BoxModelCommitOutcome])
      check vm.commitBoxCanvasDrag(recorder(outcomes))
      check outcomes[].len == 1 and outcomes[][0].ok
      check vm.value("padding-top") == "1.875rem"
      check vm.stacks == (1, 0)
      dispose()

  test "a side that is not a number is refused at the press with the field's reason":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "margin-left": prop.value = "auto"
        if prop.name == "padding-top": prop.value = "var(--wl-space-card)"
      let vm = boxVm(foundation, element = element)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check vm.boxCanvasDragRefusal("margin-left") ==
        "Margin left: Type a numeric value to replace auto."
      check vm.boxCanvasDragRefusal("padding-top") ==
        "Padding top: Type a numeric value to replace var(--wl-space-card)."
      # Shift (every side) starts from the same side, and is refused too.
      for allSides in [false, true]:
        check vm.beginBoxCanvasDrag("margin-left", allSides) == ""
        check vm.beginBoxCanvasDrag("padding-top", allSides) == ""
      check vm.inspector.boxCanvasDraft.val.property == ""
      check vm.moveBoxCanvasDrag(200, -6, 0) == ""
      check r.inputOf(panel.field("Margin left")) == "auto"
      # A numeric side of the same element still drags.
      check vm.boxCanvasDragRefusal("margin-right") == ""
      check vm.beginBoxCanvasDrag("margin-right", false) == "margin-right"
      check vm.moveBoxCanvasDrag(8, 2, 0) == "10px"
      vm.cancelBoxCanvasDrag()
      check vm.boxCanvasDragRefusal("gap") == ""
      check vm.stacks == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      dispose()

suite "the preview reload an unshown edit needs":
  test "an unshown edit keeps its reload across a write that fails after the patch stage":
    # Editor spec "Saving": an edit the preview could not show is shown by the
    # next write's reload, even when other edits written with it were shown.
    # Here the first write fails at formatting, after its files were patched;
    # the edits stay pending, and the write that then succeeds must still
    # reload the preview although a later commit was shown. The failure is
    # injected through the example writer's own `formatFiles` step (no mock:
    # the writer, the journal and the pipeline are the real ones).
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      var failFormat = true
      vm.workspaceEditAdapter.formatFiles = proc(files: seq[string]): WorkspaceOperationResult =
        if failFormat:
          WorkspaceOperationResult(ok: false, message: "The formatter refused.")
        else:
          WorkspaceOperationResult(ok: true)
      check commitInspectorValue(vm, "padding", "20px", sskSharedClass).ok
      # As `commitInspectorValue` records a commit the preview could not show.
      vm.previewMissesPendingEdits.val = true
      let generation = vm.livePreviewReloadGeneration.val
      let failed = vm.applyWorkspaceFileEdits()
      check not failed.ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      check vm.previewMissesPendingEdits.val
      check vm.livePreviewReloadGeneration.val == generation
      # A later commit the preview did show, then the write that succeeds.
      check commitInspectorValue(vm, "margin", "6px", sskSharedClass).ok
      check vm.previewShowsPendingEdits.val
      failFormat = false
      check vm.applyWorkspaceFileEdits().ok
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.livePreviewReloadGeneration.val == generation + 1
      check not vm.previewMissesPendingEdits.val
      check not vm.previewShowsPendingEdits.val
      dispose()

# --- An accepted agent proposal for a shorthand ---------------------------

proc paddingProposal(source, value: string): SourceEditPlan =
  ## The plan the "Padding, all sides" field makes at the shared class scope
  ## over ``source``, taken from an identical editor, owned by no history
  ## entry: an agent proposal carries it so.
  let scratch = new(string)
  scratch[] = source
  let vm = boxVm(scratch)
  doAssert vm.editCssProperty("padding", value, pesShared).status ==
    pesAccepted
  result = vm.inspector.pendingSourceEdits.val[^1]
  result.historyId = 0

proc inspectorPadding(value: string; topWritten: bool): CSSPropertyEditTransaction =
  ## The same edit committed through the inspector after the same history
  ## (padding-top 24px, written or still pending), on an identical editor:
  ## the sides and the preview followers a commit settles.
  let scratch = new(string)
  scratch[] = DemoFoundationInitialSource
  let vm = boxVm(scratch)
  doAssert vm.editCssProperty("padding-top", "24px", pesShared).status ==
    pesAccepted
  if topWritten:
    doAssert vm.applyWorkspaceFileEdits().ok
  doAssert vm.editCssProperty("padding", value, pesShared).status ==
    pesAccepted
  vm.inspector.undoStack.val[^1]

# Templates, so their checks belong to the test that expands them.
template acceptPadding(vm: EditorVM; plan: SourceEditPlan) =
  block:
    let id = vm.chat.addAgentEditProposal(AgentEditProposal(title: "Padding",
      summary: "Set the padding", sourceEdits: @[plan],
      selectedEditIndexes: @[0], validity: aepvCurrent))
    check vm.acceptAgentProposedEdit(id).ok

template previewShows(vm: EditorVM; want: string;
    settled: CSSPropertyEditTransaction) =
  block:
    let request = vm.inspector.previewValueRequest.val
    check request.property == "padding"
    check request.value == want
    check request.followers == settled.sideFollowersAfter
    check request.followers.len > 0
    check request.rule == settled.previewRule
    check request.rule.len > 0

suite "a written agent proposal for a shorthand settles its sides as a commit does":
  ## A proposal belongs to no history entry, but once written the inspector's
  ## sides and the preview's followers are exactly what the same edit
  ## committed through the inspector gives (the rule's declaration order,
  ## above), and an undo of an edit it superseded shows that state.
  test "after a written padding-top, a proposal for padding keeps the top":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      check vm.editCssProperty("padding-top", "24px", pesShared).status ==
        pesAccepted
      vm.write()
      let expected = inspectorPadding("20px", topWritten = true)
      vm.acceptPadding(paddingProposal(foundation[], "20px"))
      check foundation[] == withCardRule("padding: 20px; padding-top: 24px;")
      check vm.value("padding") == "20px"
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      # The inspector commit of the same edit settles the same sides.
      var committed: seq[string] = @[]
      for side in Sides:
        for prop in expected.afterElement.properties:
          if prop.name == "padding-" & side: committed.add prop.value
      check vm.sides("padding-") == committed
      vm.previewShows("20px", expected)
      dispose()

  test "with a pending padding-top, a proposal for padding keeps the top":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let plan = paddingProposal(foundation[], "20px")
      check vm.editCssProperty("padding-top", "24px", pesShared).status ==
        pesAccepted
      vm.acceptPadding(plan)
      check foundation[] == withCardRule("padding: 20px; padding-top: 24px;")
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.previewShows("20px", inspectorPadding("20px", topWritten = false))
      dispose()

  test "undoing a superseded padding edit shows the state the proposal left, and redo the edit's":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      check vm.editCssProperty("padding-top", "24px", pesShared).status ==
        pesAccepted
      vm.write()
      let topWritten = foundation[]
      let plan = paddingProposal(topWritten, "20px")
      check vm.editCssProperty("padding", "22px", pesShared).status ==
        pesAccepted
      vm.acceptPadding(plan)
      let accepted = withCardRule("padding: 20px; padding-top: 24px;")
      check foundation[] == accepted
      check vm.inspector.undoStack.val[^1].superseded
      let at20 = inspectorPadding("20px", topWritten = true)
      let at22 = inspectorPadding("22px", topWritten = true)
      # Undo of the superseded 22px edit: nothing moves, and the preview is
      # told the proposal's state -- not the sides the 22px edit found.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check foundation[] == accepted
      check vm.value("padding") == "20px"
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.previewShows("20px", at20)
      check vm.inspector.historyNotice.val.startsWith("Undone:")
      # Redo writes 22px over the proposal, with the 22px edit's sides.
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.inspector.historyNotice.val == ""
      check vm.sides("padding-") == @["24px", "22px", "22px", "22px"]
      vm.previewShows("22px", at22)
      vm.write()
      check foundation[] == withCardRule("padding: 22px; padding-top: 24px;")
      # Its own undo returns to the proposal's state.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.previewShows("20px", at20)
      vm.write()
      check foundation[] == accepted
      dispose()

proc cardRuleText(foundation: ref string): string =
  let at = foundation[].find(".destination-card {")
  foundation[][at .. foundation[].find("}", at)]

template previewAsks(vm: EditorVM; asked, want: string;
    sideFollowers: seq[(string, string)]) =
  block:
    let request = vm.inspector.previewValueRequest.val
    check request.property == asked
    check request.value == want
    check request.followers == sideFollowers

suite "an undo or redo under a written proposal shows what the rule renders":
  ## On a rule written over several lines the example writer appends a side to
  ## the last declaration's line, and a proposal rewrites only the shorthand's
  ## line, so the side edit's own undo still runs. When that undo removes the
  ## side's declaration, the shorthand the proposal wrote decides the side;
  ## the inspector and the preview show that, settled by the rule's
  ## declaration order, whichever element was selected.
  const Lines = ".destination-card {\n  padding: 18px;\n  color: red;\n}"
  const TopAdded = ".destination-card {\n  padding: 18px;\n  color: red; padding-top: 24px; }"
  const Proposed = ".destination-card {\n  padding: 20px;\n  color: red; padding-top: 24px; }"
  const TopUndone = ".destination-card {\n  padding: 20px;\n  color: red;\n}"

  proc linesSource(rule: string): string =
    DemoFoundationInitialSource.replace(CardRule, rule)

  test "M4 undoing a side edit the proposal's shorthand now decides":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = linesSource(Lines)
      let vm = boxVm(foundation)
      check vm.editCssProperty("padding-top", "24px", pesShared).status ==
        pesAccepted
      vm.write()
      check foundation.cardRuleText == TopAdded
      vm.acceptPadding(paddingProposal(foundation[], "20px"))
      check foundation.cardRuleText == Proposed
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["20px", "20px", "20px", "20px"]
      vm.previewAsks("padding-top", "20px", @[("padding-top", "20px")])
      vm.write()
      check foundation.cardRuleText == TopUndone
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.previewAsks("padding-top", "24px", @[("padding-top", "24px")])
      vm.write()
      check foundation.cardRuleText == Proposed
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["20px", "20px", "20px", "20px"]
      vm.write()
      check foundation.cardRuleText == TopUndone
      dispose()

  test "M5 control: a side declared on its own line is restored in place":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      let own = ".destination-card {\n  padding: 18px;\n  padding-top: 18px;\n}"
      foundation[] = linesSource(own)
      let vm = boxVm(foundation)
      check vm.editCssProperty("padding-top", "24px", pesShared).status ==
        pesAccepted
      vm.write()
      check foundation.cardRuleText == own.replace("padding-top: 18px", "padding-top: 24px")
      vm.acceptPadding(paddingProposal(foundation[], "20px"))
      let proposed = ".destination-card {\n  padding: 20px;\n  padding-top: 24px;\n}"
      check foundation.cardRuleText == proposed
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["18px", "20px", "20px", "20px"]
      vm.previewAsks("padding-top", "18px", @[("padding-top", "18px")])
      vm.write()
      check foundation.cardRuleText == proposed.replace("padding-top: 24px", "padding-top: 18px")
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.previewAsks("padding-top", "24px", @[("padding-top", "24px")])
      vm.write()
      check foundation.cardRuleText == proposed
      dispose()

  test "M6 the proposal is accepted while another element is selected":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = linesSource(Lines)
      let vm = boxVm(foundation)
      check vm.editCssProperty("padding-top", "24px", pesShared).status ==
        pesAccepted
      vm.write()
      let plan = paddingProposal(foundation[], "20px")
      check vm.selectInspectorElement(ElementRef(id: "other", tag: "p",
        sourceKey: "other", sourceFile: DemoFoundationSource, sourceLine: 1))
      vm.acceptPadding(plan)
      check foundation.cardRuleText == Proposed
      # The card's latest snapshot is settled by the rule's declaration
      # order, not spread over every side.
      var recorded: seq[string] = @[]
      for side in Sides:
        for prop in vm.inspector.undoStack.val[^1].afterElement.properties:
          if prop.name == "padding-" & side: recorded.add prop.value
      check recorded == @["24px", "20px", "20px", "20px"]
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      check vm.sides("padding-") == @["20px", "20px", "20px", "20px"]
      vm.previewAsks("padding-top", "20px", @[("padding-top", "20px")])
      vm.write()
      check foundation.cardRuleText == TopUndone
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      check vm.sides("padding-") == @["24px", "20px", "20px", "20px"]
      vm.previewAsks("padding-top", "24px", @[("padding-top", "24px")])
      vm.write()
      check foundation.cardRuleText == Proposed
      dispose()

suite "an edit of a rule another declaration decides for the element":
  # Editor spec "Saving": an edit changes the one declaration that owns the
  # property for the selected element, and a refusal the editor can know at
  # the act is made there. The element carries what the preview's cascade
  # resolver measured when the selection was captured
  # (`PropertyInfo.cascadeDecider`, `cascadeHomes`, `cascadeConditions`); the
  # browser half is `tests/test_editor_shorthand_order_gui.mjs`.
  proc decided(decider: string; conditions = ""; homes: seq[string] = @[];
      matched = @[".destination-card", "#wl-card"]): ElementRef =
    result = boxElement()
    result.matchedRules = matched
    for prop in result.properties.mitems:
      if prop.name == "padding":
        prop.cascadeDecider = decider
        prop.cascadeConditions = conditions
        prop.cascadeHomes = homes

  proc paddingOf(vm: EditorVM): PropertyInfo =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == "padding": return prop

  proc sharedChoice(vm: EditorVM): SourceScopeChoice =
    for choice in vm.sourceScopeChoices(vm.paddingOf()):
      if choice.kind == sskSharedClass: return choice

  test "refused at the act, naming the deciding rule, at every scope the writer puts in that rule":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = decided("#wl-card"))
      const why = "`#wl-card` decides padding for this element ahead of " &
        "`.destination-card`, so changing it in `.destination-card` would " &
        "not change what this element renders"
      # The row's shared scope is shown disabled with the reason and is not
      # the default.
      let shared = vm.sharedChoice()
      check not shared.editable
      check why in shared.reason
      let refused = vm.editSharedDesignProperty("padding", "20px", sskSharedClass)
      check refused.status == pesRejected
      check refused.diagnostics.len == 1 and why in refused.diagnostics[0].message
      # The editor example's writer puts a local edit of the card's padding
      # in the same rule: refused too, with the same reason, through the
      # row's commit.
      let local = commitInspectorValue(vm, "padding", "20px", sskLocalInstance)
      check not local.ok
      check why in local.message
      # And the multi-edit admission (a section's raw CSS) answers the same.
      check why in vm.propertyValueCommitRefusal("padding", "20px", sskSharedClass)
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.undoStack.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      check vm.paddingOf().value == "18px"
      dispose()

  test "the element's inline style is named":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = decided("style"))
      let refused = vm.editSharedDesignProperty("padding", "20px", sskSharedClass)
      check refused.status == pesRejected
      check refused.diagnostics.len == 1 and
        "The element's inline style decides padding for this element" in
          refused.diagnostics[0].message
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "accepted where the written rule decides, or would by a normal declaration":
    createRoot proc(dispose: proc()) =
      for element in [decided(".destination-card"),
          decided("#wl-card", homes = @[".destination-card"]),
          # Nothing measured: an unsound or missing answer refuses nothing.
          decided("")]:
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = boxVm(foundation, element = element)
        check vm.sharedChoice().editable
        check commitInspectorValue(vm, "padding", "20px", sskSharedClass).ok
        check vm.inspector.pendingSourceEdits.val.len == 1
      dispose()

  test "not refused when the capture cannot speak for the written rule":
    createRoot proc(dispose: proc()) =
      # The written rule is not among the rules the capture saw match, or it
      # saw two by that name; or the writer does not name its rule.
      for (element, orderless) in [
          (decided("#wl-card", matched = @["#wl-card"]), false),
          (decided("#wl-card", matched = @[".destination-card",
            ".destination-card", "#wl-card"]), false),
          (decided("#wl-card"), true)]:
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = boxVm(foundation, element = element, orderless = orderless)
        check commitInspectorValue(vm, "padding", "20px", sskSharedClass).ok
      dispose()

  test "a deciding rule under a condition the written rule does not share is not refused":
    createRoot proc(dispose: proc()) =
      # The edit still changes what renders wherever the condition does not
      # hold (another width).
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = decided(
        "@media (min-width: 1000px) #wl-card", "@media (min-width: 1000px)",
        matched = @[".destination-card", "@media (min-width: 1000px) #wl-card"]))
      check commitInspectorValue(vm, "padding", "20px", sskSharedClass).ok
      dispose()

  test "a removal is not refused":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = decided("#wl-card"))
      # Reset removes a declaration nothing renders: allowed at the row's
      # default scope (the local instance, as the shared one is disabled for
      # a value edit), where this writer removes it from the card rule.
      check vm.propertyResetRefusal("padding", sskLocalInstance) == ""
      check commitInspectorValue(vm, "padding", "", sskLocalInstance).ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      dispose()

suite "the preview resolver's whole answer decides which rule an edit may write":
  # Editor spec "Visual box model" (a side another rule decides "is not
  # changed by the edit") and "Saving" (a scope the project cannot write for
  # the property is shown disabled, with the reason). The resolver now states,
  # longhand by longhand at rest, which declarations decide the property
  # (`cascadeDeciders`, flow-relative properties, `all` and animations
  # included) and every rule an edit would decide it in (`cascadeHomes`,
  # `cascadeStated`); the browser half is
  # `tests/test_editor_shorthand_order_gui.mjs`. No mocks: the editor
  # example's real writer and view model.
  proc stated(deciders: seq[string]; homes: seq[string] = @[];
      decider = ""; conditions = ""; via = ""; undecided = "";
      matched = @[".destination-card", "#wl-card"];
      unsure: seq[string] = @[]): ElementRef =
    result = boxElement()
    result.matchedRules = matched
    for prop in result.properties.mitems:
      if prop.name == "padding":
        prop.cascadeStated = true
        prop.cascadeDecider = decider
        prop.cascadeDeciders = deciders
        prop.cascadeHomes = homes
        prop.cascadeConditions = conditions
        prop.cascadeVia = via
        prop.cascadeUndecided = undecided
        prop.cascadeUnsure = unsure

  proc sharedChoice(vm: EditorVM): SourceScopeChoice =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == "padding":
        for choice in vm.sourceScopeChoices(prop):
          if choice.kind == sskSharedClass: return choice

  # Templates, so each `check` belongs to the test that expands it.
  template refusedWith(selected: ElementRef; why: string) =
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = selected)
      let shared = vm.sharedChoice()
      check not shared.editable
      check why in shared.reason
      let refused = vm.editSharedDesignProperty("padding", "20px", sskSharedClass)
      check refused.status == pesRejected
      check refused.diagnostics.len == 1 and why in refused.diagnostics[0].message
      check vm.inspector.pendingSourceEdits.val.len == 0
      check foundation[] == DemoFoundationInitialSource
      dispose()

  template admitted(selected: ElementRef) =
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = selected)
      check vm.sharedChoice().editable
      check commitInspectorValue(vm, "padding", "20px", sskSharedClass).ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      dispose()

  test "the deciding rule is refused where a later declaration in it still wins":
    # `.destination-card { padding: 18px; padding-block: 3px }`: the rule
    # decides padding-top through `padding-block`, and an edit of the
    # declaration written before it changes nothing.
    refusedWith(stated(@[".destination-card"], homes = @[],
      decider = ".destination-card", via = "padding-block-start"),
      "`.destination-card` decides padding for this element through its " &
        "later `padding-block-start` declaration")

  test "another rule deciding through a flow-relative property is named with it":
    refusedWith(stated(@["#wl-card"], decider = "#wl-card",
      via = "padding-block-start"),
      "`#wl-card` decides padding for this element (through its " &
        "`padding-block-start` declaration) ahead of `.destination-card`")

  test "a rule an edit decides one longhand in is admitted, the decider not":
    admitted(stated(@["#wl-card", ".destination-card"],
      homes = @[".destination-card"]))
    # Stated, the homes are the whole answer: the decider itself, not among
    # them, is refused even though it is named.
    refusedWith(stated(@[".destination-card"], decider = ".destination-card"),
      "through its later")

  test "different declarations deciding the longhands are each named":
    refusedWith(stated(@["#wl-card", "style"]),
      "`#wl-card`, the element's inline style decide padding for this " &
        "element ahead of `.destination-card`")

  test "an animation is named as the declaration that decides":
    refusedWith(stated(@["@animation rvgrow"], decider = "@animation rvgrow"),
      "The CSS animation `rvgrow` decides padding for this element ahead of " &
        "`.destination-card`")
    refusedWith(stated(@["@animation"], decider = "@animation"),
      "A script animation decides padding")

  test "an answer the resolver cannot give refuses the rule's edit with its reason":
    refusedWith(stated(@[], undecided = "a script animation sets it, and " &
      "its keyframes cannot be read"),
      "The preview cannot tell which declaration decides padding for this " &
        "element (a script animation sets it, and its keyframes cannot be " &
        "read), so changing it in `.destination-card` would not change")

  test "a deciding rule under a condition the written rule does not share admits it":
    admitted(stated(@["#wl-card", "@media (min-width: 1px) #wl-card"],
      conditions = "@media (min-width: 1px)",
      matched = @[".destination-card", "#wl-card",
        "@media (min-width: 1px) #wl-card"]))

  test "a rule only a state rule at rest overrides is refused, naming it":
    # `.destination-card:not(:hover) { padding: 12px }` decides at rest.
    refusedWith(stated(@[".destination-card:not(:hover)"],
      decider = ".destination-card:not(:hover)",
      homes = @[".destination-card:not(:hover)"],
      matched = @[".destination-card", ".destination-card:not(:hover)"]),
      "`.destination-card:not(:hover)` decides padding for this element " &
        "ahead of `.destination-card`")

  test "the capture's answer line is read into the property":
    let line = "@cascade\tpadding\t\t@media (min-width: 1px)\x1f\t" &
      ".destination-card\x1f#wl-card\t#wl-card\x1f@animation rvgrow\t" &
      "padding-block-start\t"
    let element = previewDomElementRef(StoryRenderMetadata(), "article", "card",
      "destination-card", "", "", "", "", 1, "", "", "", "", "18px", "", "", "",
      "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "",
      computedStyles = "padding-top=18px",
      sideRules = line & "\n@cascade\tpadding-top\t.destination-card\t\t")
    var found = 0
    for prop in element.properties:
      if prop.name == "padding":
        inc found
        check prop.cascadeStated
        check prop.cascadeDecider == ""
        check prop.cascadeConditions == "@media (min-width: 1px)\x1f"
        check prop.cascadeHomes == @[".destination-card", "#wl-card"]
        check prop.cascadeDeciders == @["#wl-card", "@animation rvgrow"]
        check prop.cascadeVia == "padding-block-start"
        check prop.cascadeUndecided == ""
      if prop.name == "padding-top":
        inc found
        # The earlier four-field form states only a decider.
        check not prop.cascadeStated
        check prop.cascadeDecider == ".destination-card"
        check prop.cascadeDeciders == @[".destination-card"]
    check found == 2

  # The resolver tells rules apart by where they are, not by name: a decider
  # whose name another rule carries, or a shadow tree's rule, is named with
  # its place (`name @in place`), never the writer's rule name; a name some of
  # whose rules an edit would decide in and some not is `cascadeUnsure`.
  test "a decider named like the writer's rule in another style sheet is not the writer's rule":
    # A later sheet's `.destination-card { padding-block: 3px }` decides, and
    # both rules of the name declare padding: the writer's `.destination-card`
    # is not among the homes, and the reason names the deciding rule by its
    # place, never as deciding "ahead of" a rule of its own name (review F4).
    refusedWith(stated(@[".destination-card @in rule 1 of style sheet 2"],
      decider = ".destination-card @in rule 1 of style sheet 2",
      via = "padding-block-start",
      matched = @[".destination-card", ".destination-card"]),
      "A rule named `.destination-card` (rule 1 of style sheet 2) decides " &
        "padding for this element through its `padding-block-start` " &
        "declaration, but an edit of padding in no rule named " &
        "`.destination-card` would decide it")

  test "a writer's rule name some rules of which are homes and some not is refused as undecidable":
    refusedWith(stated(@[".destination-card @in rule 1 of style sheet 2"],
      decider = ".destination-card @in rule 1 of style sheet 2",
      matched = @[".destination-card", ".destination-card"],
      unsure = @[".destination-card"]),
      "The preview cannot tell whether changing padding in " &
        "`.destination-card` would change what this element renders: " &
        "`.destination-card` names more than one rule that may style it")

  test "a writer's rule name every rule of which is a home is admitted":
    admitted(stated(@[".destination-card @in rule 1 of style sheet 2"],
      decider = ".destination-card @in rule 1 of style sheet 2",
      homes = @[".destination-card"],
      matched = @[".destination-card", ".destination-card"]))

  test "a name the capture matches twice is not judged without a stated answer":
    var element = stated(@["#wl-card"], decider = "#wl-card",
      matched = @[".destination-card", ".destination-card", "#wl-card"])
    for prop in element.properties.mitems:
      if prop.name == "padding": prop.cascadeStated = false
    admitted(element)

  test "a shadow tree's rule is named with its tree":
    refusedWith(stated(@[":host @in its own shadow tree"],
      decider = ":host @in its own shadow tree"),
      "`:host` (its own shadow tree) decides padding for this element ahead " &
        "of `.destination-card`")

  test "the capture's unsure field is read into the property":
    let line = "@cascade\tpadding\t\t\t\t.destination-card @in rule 1 of " &
      "style sheet 2\t\t\t.destination-card\x1f@container (min-width: 1px) .x"
    let element = previewDomElementRef(StoryRenderMetadata(), "article", "card",
      "destination-card", "", "", "", "", 1, "", "", "", "", "18px", "", "", "",
      "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "",
      computedStyles = "padding-top=18px", sideRules = line)
    var found = 0
    for prop in element.properties:
      if prop.name == "padding":
        inc found
        check prop.cascadeStated
        check prop.cascadeUnsure == @[".destination-card",
          "@container (min-width: 1px) .x"]
        check prop.cascadeDeciders == @[".destination-card @in rule 1 of style sheet 2"]
        check cascadeDeciderRule(prop.cascadeDeciders[0]) == ".destination-card"
    check found == 1

suite "the writer says whether its rule declares the property (review F6)":
  # Two rules carry the writer's name: one the writer writes, and one
  # elsewhere. The preview answers twice -- with the writer's rule taken to be
  # the one of its name that declares the property (`cascadeHomes`), and over
  # every rule of the name (`cascadeHomesAny`, ...). Which holds is the
  # writer's statement (`editRuleDeclares`): the first where its rule declares
  # the property, the second where it does not, and both, conservatively,
  # where it does not say. No mocks: the example's writer and view model.
  proc twinElement(): ElementRef =
    # The preview's answer for a later twin that sets padding and decides:
    # taken as the writer's, its rule is a home; over every rule of the
    # name, an edit of one decides and of the other does not.
    result = boxElement()
    result.matchedRules = @[".destination-card", ".destination-card"]
    for prop in result.properties.mitems:
      if prop.name == "padding":
        prop.cascadeStated = true
        prop.cascadeDecider = ".destination-card"
        prop.cascadeDeciders = @[".destination-card"]
        prop.cascadeHomes = @[".destination-card"]
        prop.cascadeAnyStated = true
        prop.cascadeDecidersAny = @[".destination-card @in rule 1 of style sheet 2"]
        prop.cascadeUnsureAny = @[".destination-card"]

  proc classChoice(vm: EditorVM): SourceScopeChoice =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == "padding":
        for choice in vm.sourceScopeChoices(prop):
          if choice.kind == sskSharedClass: return choice

  test "the statement reads the rule's declarations by name":
    check ruleDeclaresStatement(["padding"], "padding-top") == wrdDeclares
    check ruleDeclaresStatement(["padding-top"], "padding") == wrdDeclares
    check ruleDeclaresStatement(["all"], "padding-top") == wrdDeclares
    check ruleDeclaresStatement(["color"], "padding-top") == wrdDeclaresNot
    check ruleDeclaresStatement(["padding-bottom"], "padding-top") == wrdDeclaresNot
    check ruleDeclaresStatement(["padding-block"], "padding-top") == wrdUnknown
    check ruleDeclaresStatement(["padding-inline-start"], "padding") == wrdDeclares
    check ruleDeclaresStatement(["inline-size"], "width") == wrdUnknown

  test "the example writer reads only its rule's own top-level declarations (review F8)":
    # resolver2 round-3 review F8 (its cases C1, C9, C2, C3): a `;` or `:`
    # inside a comment or a string is text, and a nested block's
    # declarations are not the rule's own; a rule with a nested block does
    # not say whether it declares the property.
    let entry = WorkspaceEditableSchemaEntry(key: "classes.destination-card.padding-top",
      kind: wskSourceMap, file: DemoFoundationSource,
      path: "classes.destination-card.padding-top", property: "padding-top")
    let plan = SourceEditPlan(file: DemoFoundationSource, property: "padding-top",
      schemaKey: entry.key, sourceScope: sskSharedClass, scope: pesShared)
    for (body, names, nested, statement) in [
        ("color: rgb(9, 9, 9); /* x; padding-top: 1px */", @["color"], false, wrdDeclaresNot),
        ("color: rgb(9, 9, 9); --note: \"; padding-top: 1px\";", @["color", "--note"], false, wrdDeclaresNot),
        ("color: rgb(9, 9, 9) /* padding-top: 1px */;", @["color"], false, wrdDeclaresNot),
        ("color: rgb(9, 9, 9); & .x { color: red; padding-top: 2px; }", @["color"], true, wrdUnknown),
        ("color: rgb(9, 9, 9); @media (min-width: 1px) { color: red; padding-top: 2px; }", @["color"], true, wrdUnknown),
        ("color: rgb(9, 9, 9); &:hover { padding-top: 2px; } margin: 0", @["color", "margin"], true, wrdUnknown),
        ("/* lead */ padding-top: 1px; color: red", @["padding-top", "color"], false, wrdDeclares)]:
      let content = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", ".destination-card { " & body & " }")
      let read = demoRuleDeclarations(content, entry)
      check read.ok
      var got: seq[string] = @[]
      for declaration in read.declarations: got.add declaration.property
      check got == names
      check read.nested == nested
      let foundation = new(string)
      foundation[] = content
      let vector = new(string)
      vector[] = "<svg/>"
      let adapter = demoVectorEditAdapter(vector, foundation)
      check adapter.editRuleDeclares(plan, entry) == statement

  test "a writer's rule that declares the property: the twin elsewhere is not the writer's":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = twinElement())
      check vm.classChoice().editable
      check commitInspectorValue(vm, "padding", "20px", sskSharedClass).ok
      check vm.inspector.pendingSourceEdits.val.len == 1
      dispose()

  test "a writer's rule that declares none of it: the twin that does decides, and the edit is refused":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource.replace(
        ".destination-card { padding: 18px; }", ".destination-card { color: rgb(9, 9, 9); }")
      let vm = boxVm(foundation, element = twinElement())
      let shared = vm.classChoice()
      check not shared.editable
      check "cannot tell" in shared.reason
      check "`.destination-card` (rule 1 of style sheet 2)" in shared.reason
      check vm.editSharedDesignProperty("padding", "20px", sskSharedClass).status == pesRejected
      check vm.inspector.pendingSourceEdits.val.len == 0
      dispose()

  test "a writer that does not say: the edit is refused as undecidable":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = twinElement(), silentDeclares = true)
      let shared = vm.classChoice()
      check not shared.editable
      check "cannot tell" in shared.reason
      check vm.editSharedDesignProperty("padding", "20px", sskSharedClass).status == pesRejected
      dispose()

  test "the capture's answers over every rule of a name are read into the property":
    let line = "@cascade\tpadding\t.destination-card\t\t.destination-card\t" &
      ".destination-card\t\t\t\t\t.destination-card\t" &
      ".destination-card @in rule 1 of style sheet 2"
    let element = previewDomElementRef(StoryRenderMetadata(), "article", "card",
      "destination-card", "", "", "", "", 1, "", "", "", "", "18px", "", "", "",
      "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "",
      computedStyles = "padding-top=18px", sideRules = line)
    var found = 0
    for prop in element.properties:
      if prop.name == "padding":
        inc found
        check prop.cascadeAnyStated
        check prop.cascadeHomes == @[".destination-card"]
        check prop.cascadeHomesAny.len == 0
        check prop.cascadeUnsureAny == @[".destination-card"]
        check prop.cascadeDecidersAny == @[".destination-card @in rule 1 of style sheet 2"]
    check found == 1

suite "the example writer's own rule: written twice, and its nested blocks (resolver3)":
  # Editor spec "Saving": a refusal the editor can know at the act is made at
  # the act, and a scope the project's writer refuses for the element is shown
  # disabled with the writer's reason; an edit changes the one declaration
  # that owns the property. No mocks: the example's writer and view model.
  proc sideEntry(property: string): WorkspaceEditableSchemaEntry =
    WorkspaceEditableSchemaEntry(key: "classes.destination-card." & property,
      kind: wskSourceMap, file: DemoFoundationSource,
      path: "classes.destination-card." & property, property: property,
      removable: true)

  proc writer(content: string): WorkspaceEditAdapter =
    let foundation = new(string)
    foundation[] = content
    let vector = new(string)
    vector[] = "<svg/>"
    demoVectorEditAdapter(vector, foundation)

  test "a selector written twice at the top level, or not at all, is refused at the act, with the writer's reason (S7)":
    # Review round 2 (its fault O3): with the card rule only inside an
    # at-rule, the writer has no top-level rule to write either.
    for (source, why) in [
        (DemoFoundationInitialSource & "\n.destination-card { padding-top: 3px; }\n",
         "has 2 .destination-card rules"),
        (DemoFoundationInitialSource.replace(".destination-card { padding: 18px; }",
          "@media (min-width: 1px) { .destination-card { padding: 18px; } }"),
         "has no .destination-card rule")]:
      createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = source
        let before = foundation[]
        let vm = boxVm(foundation)
        var shared: SourceScopeChoice
        for prop in vm.inspector.selectedElement.val.properties:
          if prop.name == "padding":
            for choice in vm.sourceScopeChoices(prop):
              if choice.kind == sskSharedClass: shared = choice
        check shared.kind == sskSharedClass
        check not shared.editable
        check why in shared.reason
        let edit = vm.editSharedDesignProperty("padding", "20px", sskSharedClass)
        check edit.status == pesRejected
        check edit.diagnostics.len == 1 and why in edit.diagnostics[0].message
        check vm.inspector.pendingSourceEdits.val.len == 0
        check vm.inspector.undoStack.val.len == 0
        vm.write()
        check foundation[] == before
        dispose()

  test "the writer's statement: one top-level rule, and a responsive override, are not refused":
    let entry = sideEntry("padding")
    let plan = SourceEditPlan(file: DemoFoundationSource, property: "padding",
      schemaKey: entry.key, newValue: "20px", sourceScope: sskSharedClass)
    check writer(DemoFoundationInitialSource).editRefusal(plan, entry) == ""
    let twice = DemoFoundationInitialSource & "\n.destination-card { padding-top: 3px; }\n"
    check "has 2 .destination-card rules" in writer(twice).editRefusal(plan, entry)
    # No top-level rule at all: the card rule is only inside an at-rule.
    let none = DemoFoundationInitialSource.replace(".destination-card { padding: 18px; }",
      "@media (min-width: 1px) { .destination-card { padding: 18px; } }")
    check "has no .destination-card rule" in writer(none).editRefusal(plan, entry)
    # An override is written into its own `@media` rule (`setDemoOverride`).
    var responsive = plan
    responsive.breakpointCondition = "(max-width: 640px)"
    check writer(twice).editRefusal(responsive, entry) == ""
    check writer(none).editRefusal(responsive, entry) == ""
    # A Reset of the class rule's declaration needs the one rule too.
    var reset = plan
    reset.planKind = cspPropertyRemoval
    reset.newValue = ""
    check "has 2 .destination-card rules" in writer(twice).editRefusal(reset, entry)
    check "has no .destination-card rule" in writer(none).editRefusal(reset, entry)

  test "a read in place is tracked as a val read is, and reads the value written last":
    # The inspector's rows read the selected element in place (`inPlace`):
    # the JS backend's `val` deep-copies it, subtree and matched rules, on
    # every read. A computation that reads it in place still re-runs when
    # the element is written, and reads the new one.
    createRoot proc(dispose: proc()) =
      let selected = createSignal(ElementRef(id: "card",
        properties: @[PropertyInfo(name: "padding", value: "18px")]))
      var runs = 0
      let padding = createMemo(proc(): string =
        inc runs
        for prop in selected.inPlace.properties:
          if prop.name == "padding": return prop.value
        "")
      check padding.val == "18px"
      check runs == 1
      selected.val = ElementRef(id: "card",
        properties: @[PropertyInfo(name: "padding", value: "24px")])
      check padding.val == "24px"
      check runs == 2
      check selected.inPlace.id == "card"
      dispose()

  test "the example writer answers from the source it holds now, after the source changes":
    # The writer reads its class rules once per source text it holds, not
    # once per question: the inspector asks it about every scope of every
    # row each time the selection changes. A changed source, set through the
    # shared reference or written by the writer itself, is read again.
    let entry = sideEntry("padding")
    let plan = SourceEditPlan(file: DemoFoundationSource, property: "padding",
      schemaKey: entry.key, newValue: "20px", sourceScope: sskSharedClass,
      scope: pesShared)
    let foundation = new(string)
    foundation[] = DemoFoundationInitialSource
    let vector = new(string)
    vector[] = "<svg/>"
    let adapter = demoVectorEditAdapter(vector, foundation)
    proc ask(): tuple[refusal, rule: string; declares: WorkspaceRuleDeclares] =
      (adapter.editRefusal(plan, entry), adapter.editRule(plan, entry),
       adapter.editRuleDeclares(plan, entry))
    let first = ask()
    check first.refusal == ""
    check first.rule == ".destination-card"
    check first.declares == wrdDeclares
    check ask() == first
    foundation[] = DemoFoundationInitialSource & "\n.destination-card { padding-top: 3px; }\n"
    let twice = ask()
    check "has 2 .destination-card rules" in twice.refusal
    check twice.rule == ""
    check twice.declares == wrdUnknown
    check adapter.writeFile(DemoFoundationSource,
      DemoFoundationInitialSource.replace(".destination-card { padding: 18px; }",
        ".destination-card { margin: 0; }")).ok
    let moved = ask()
    check moved.refusal == ""
    check moved.rule == ".destination-card"
    check moved.declares == wrdDeclaresNot
    check adapter.writeFile(DemoFoundationSource, DemoFoundationInitialSource).ok
    check ask() == first

  test "the example writer writes its rule's own declaration, not a nested block's":
    # A nested block's declaration is another rule's: an edit of the class
    # rule's side changes or adds the rule's own top-level declaration.
    let entry = sideEntry("padding-top")
    let plan = SourceEditPlan(file: DemoFoundationSource, property: "padding-top",
      schemaKey: entry.key, newValue: "20px")
    for (before, after) in [
        ("padding: 18px; padding-top: 1.50em; & .x { padding-top: 2px; }",
         "padding: 18px; padding-top: 20px; & .x { padding-top: 2px; }"),
        ("color: red; & .x { padding-top: 2px; }",
         "color: red; & .x { padding-top: 2px; } padding-top: 20px;"),
        ("color: red; &:hover { padding-top: 2px; } padding-top: 1.50em;",
         "color: red; &:hover { padding-top: 2px; } padding-top: 20px;"),
        ("color: red; @media (min-width: 1px) { padding-top: 2px; }",
         "color: red; @media (min-width: 1px) { padding-top: 2px; } padding-top: 20px;"),
        ("color: red; & .x { content: \"}\"; padding-top: 2px; }",
         "color: red; & .x { content: \"}\"; padding-top: 2px; } padding-top: 20px;"),
        # A nested block's prelude is not a declaration either, also where
        # one of the rule's own declarations follows the block (review N3:
        # the block's braces end the prelude).
        ("color: red; @media (padding-top: 1px) { & .x { padding-top: 2px; } }",
         "color: red; @media (padding-top: 1px) { & .x { padding-top: 2px; } } padding-top: 20px;"),
        ("color: red; @media (padding-top: 1px) { & .x { padding-top: 2px; } } color: blue;",
         "color: red; @media (padding-top: 1px) { & .x { padding-top: 2px; } } color: blue; padding-top: 20px;"),
        ("color: red; @media (padding-top: 1px) { color: green; } padding-top: 1.50em;",
         "color: red; @media (padding-top: 1px) { color: green; } padding-top: 20px;")]:
      let content = withCardRule(before)
      let written = writer(content).patchFile(plan, content, entry)
      check written.ok
      check written.patch.afterContent == withCardRule(after)

  test "Reset removes the rule's own declaration, never a nested block's":
    let entry = sideEntry("padding-top")
    let reset = SourceEditPlan(file: DemoFoundationSource, property: "padding-top",
      schemaKey: entry.key, planKind: cspPropertyRemoval)
    let nested = withCardRule("color: red; & .x { padding-top: 2px; }")
    let refused = writer(nested).patchFile(reset, nested, entry)
    check not refused.ok
    check refused.diagnostics.len == 1 and
      "nested in the .destination-card rule" in refused.diagnostics[0].message
    let own = withCardRule("color: red; padding-top: 2px; &:hover { color: blue; }")
    let removed = writer(own).patchFile(reset, own, entry)
    check removed.ok
    check removed.patch.afterContent == withCardRule("color: red; &:hover { color: blue; }")

  test "Reset counts only the rule's own top-level declarations, and gives the act's reason (round 2)":
    # Review residuals 1 and 2: Reset found its declaration across the whole
    # file, so a nested block's or another rule's declaration of the
    # property made it "2 declarations", and for a selector written twice
    # it gave another reason than the act (`editRefusal`) did.
    let entry = sideEntry("padding-top")
    let reset = SourceEditPlan(file: DemoFoundationSource, property: "padding-top",
      schemaKey: entry.key, planKind: cspPropertyRemoval)
    for (before, after) in [
        ("padding-top: 1px; &:hover { padding-top: 2px; }",
         "&:hover { padding-top: 2px; }"),
        ("color: red; @media (min-width: 1px) { padding-top: 2px; } padding-top: 1px;",
         "color: red; @media (min-width: 1px) { padding-top: 2px; }")]:
      let content = withCardRule(before)
      let removed = writer(content).patchFile(reset, content, entry)
      check removed.ok
      check removed.patch.afterContent == withCardRule(after)
    # Another rule's declaration of the property is not this entry's.
    let elsewhere = withCardRule("padding-top: 1px;") & ".hero { padding-top: 3px; }\n"
    let kept = writer(elsewhere).patchFile(reset, elsewhere, entry)
    check kept.ok
    check kept.patch.afterContent == elsewhere.replace(
      ".destination-card { padding-top: 1px; }", ".destination-card { }")
    # Two declarations in the rule's own top level stay ambiguous.
    let twice = withCardRule("padding-top: 1px; padding-top: 2px;")
    let ambiguous = writer(twice).patchFile(reset, twice, entry)
    check not ambiguous.ok
    check "the .destination-card rule has 2 padding-top declarations" in
      ambiguous.diagnostics[0].message
    # A selector written twice: the write refuses with the act's reason.
    let twoRules = withCardRule("padding-top: 1px;") &
      ".destination-card { padding-top: 3px; }\n"
    let act = writer(twoRules).editRefusal(reset, entry)
    check "has 2 .destination-card rules" in act
    let write = writer(twoRules).patchFile(reset, twoRules, entry)
    check not write.ok
    check act in write.diagnostics[0].message

suite "a canvas gesture is refused at the act where a row's commit would be":
  # Editor spec "Saving": a refusal the editor can know at the act is made at
  # the act, so a refused change never reaches the preview, the history or the
  # journal. The canvas stages through `applyDirectCanvasOperation`; the frame
  # puts a refused release back and shows this reason (the canvas resize GUI's
  # read-only cases).
  const readOnly = "This project is view-only, so changes cannot be saved."

  proc staged(vm: EditorVM): (int, int) =
    (vm.inspector.undoStack.val.len, vm.inspector.pendingSourceEdits.val.len)

  test "a read-only workspace refuses every staging gesture with the row's reason":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, writable = false)
      # The row refuses with this reason too.
      let row = commitInspectorValue(vm, "padding", "20px", sskSharedClass)
      check not row.ok
      check row.message == readOnly
      for operation in [
          DirectCanvasOperation(kind: dcokResize, property: "width", value: "280px"),
          DirectCanvasOperation(kind: dcokResize, property: "height", value: "80px"),
          DirectCanvasOperation(kind: dcokSpacing, property: "padding", value: "20px"),
          DirectCanvasOperation(kind: dcokSpacing, property: "gap", value: "12px"),
          DirectCanvasOperation(kind: dcokReorder, property: "order", value: "1"),
          DirectCanvasOperation(kind: dcokInlineText, property: "text", value: "Hello"),
          DirectCanvasOperation(kind: dcokContextCommand, command: dcccReset,
            property: "padding"),
          DirectCanvasOperation(kind: dcokContextCommand, command: dcccPasteStyles,
            property: "padding", value: "20px"),
          DirectCanvasOperation(kind: dcokContextCommand, command: dcccDetach,
            property: "padding", value: "18px"),
          DirectCanvasOperation(kind: dcokContextCommand, command: dcccPromote,
            property: "padding", value: "18px"),
          DirectCanvasOperation(kind: dcokContextCommand, command: dcccWrap,
            property: "padding", value: "18px")]:
        let outcome = vm.applyDirectCanvasOperation(operation)
        check not outcome.ok
        check outcome.diagnostics.len == 1 and
          outcome.diagnostics[0].message == readOnly
        check vm.staged() == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      # A command that stages nothing is not a source change.
      check vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokContextCommand, command: dcccCopyStyles)).ok
      check vm.staged() == (0, 0)
      # Commands that run another editor command are that command's to
      # refuse (here the workspace grants none of them); they stage nothing.
      for command in [dcccCreateVariant, dcccDuplicate, dcccDelete]:
        let ran = vm.applyDirectCanvasOperation(DirectCanvasOperation(
          kind: dcokContextCommand, command: command))
        check not ran.ok
        check ran.commandState.diagnostic.len > 0
        check vm.staged() == (0, 0)
      dispose()

  test "a canvas gesture asks the row's other act-time questions of the plan it stages":
    createRoot proc(dispose: proc()) =
      # The card's padding is decided by `#wl-card` (as the preview's cascade
      # measured it): a row commit of padding at the card rule is refused, and
      # so is the spacing handle's, with the same reason, before staging.
      var element = boxElement()
      element.matchedRules = @[".destination-card", "#wl-card"]
      for prop in element.properties.mitems:
        if prop.name == "padding": prop.cascadeDecider = "#wl-card"
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, element = element)
      let row = commitInspectorValue(vm, "padding", "20px", sskSharedClass)
      check not row.ok
      let outcome = vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokSpacing, property: "padding", value: "20px"))
      check not outcome.ok
      check outcome.diagnostics.len == 1 and
        "`#wl-card` decides padding for this element" in outcome.diagnostics[0].message
      check vm.staged() == (0, 0)
      check foundation[] == DemoFoundationInitialSource
      dispose()

  test "a writable workspace stages the same gesture":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      check vm.applyDirectCanvasOperation(DirectCanvasOperation(
        kind: dcokSpacing, property: "padding", value: "20px")).ok
      check vm.staged() == (1, 1)
      dispose()

suite "a shorthand edit moves only the sides it decides":
  ## Editor spec "Visual box model": "a shorthand edit moves the sides the
  ## shorthand decides", "The preview shows the same values, before the
  ## write and after it", and the reverse case "A value edit of a side that a
  ## later or `!important` shorthand in the same rule still overrides is
  ## refused at the act with that reason, and nothing changes"; "Edit Mode"'s
  ## spacing handle: a release another declaration decides for the element
  ## is refused at the act ("Saving").
  const AllLater = "padding: 18px; padding-top: 24px; padding-right: 2px; " &
    "padding-bottom: 3px; padding-left: 4px;"
  const Overridden = "The `padding-top`, `padding-right`, `padding-bottom` " &
    "and `padding-left` declarations in `.destination-card` override " &
    "`padding`, so this edit would not change it."

  proc laterSides(): ElementRef =
    result = boxElement()
    for prop in result.properties.mitems:
      case prop.name
      of "padding-top": prop.value = "24px"
      of "padding-right": prop.value = "2px"
      of "padding-bottom": prop.value = "3px"
      of "padding-left": prop.value = "4px"
      else: discard

  test "the all-sides field is refused at the act when every side is declared after it":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule(AllLater)
      let vm = boxVm(foundation, element = laterSides())
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      r.commitField(panel, "Padding, all sides", "20")
      check textOf(panel.boxMessage) == "Padding, all sides: " & Overridden &
        " Nothing was changed."
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.undoStack.val.len == 0
      check vm.sides("padding-") == @["24px", "2px", "3px", "4px"]
      check foundation[] == withCardRule(AllLater)
      dispose()

  test "a spacing drag asks which sides the shorthand moves, changing nothing":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      # One side declared after the shorthand: the other three move.
      foundation[] = withCardRule("padding: 18px; padding-left: 4px;")
      var element = boxElement()
      for prop in element.properties.mitems:
        if prop.name == "padding-left": prop.value = "4px"
      var vm = boxVm(foundation, element = element)
      let partial = vm.canvasShorthandSides("padding", "19px")
      check partial.refusal == ""
      check partial.known
      check partial.sides == @["padding-top", "padding-right", "padding-bottom"]
      # Every side declared after it: none moves, with the field's reason.
      foundation[] = withCardRule(AllLater)
      vm = boxVm(foundation, element = laterSides())
      let none = vm.canvasShorthandSides("padding", "19px")
      check none.refusal == Overridden
      check none.sides.len == 0
      # The shorthand alone: every side.
      foundation[] = withCardRule("padding: 18px;")
      vm = boxVm(foundation)
      check vm.canvasShorthandSides("padding", "19px").sides ==
        @["padding-top", "padding-right", "padding-bottom", "padding-left"]
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.undoStack.val.len == 0
      check foundation[] == withCardRule("padding: 18px;")
      dispose()

  test "a native catalog's owners: a shorthand every side owns itself against is refused":
    ## The catalog states which declaration decides each side
    ## (`sourceOwner`); a side it says nothing about follows the shorthand.
    var element = boxElement()
    proc owned(element: var ElementRef; owners: openArray[(string, string)]) =
      for prop in element.properties.mitems:
        for (name, owner) in owners:
          if prop.name == name: prop.sourceOwner = owner
    element.owned({"padding": "padding", "padding-top": "padding-top",
      "padding-right": "padding-right", "padding-bottom": "padding-bottom",
      "padding-left": "padding-left"})
    check element.nativeShorthandOverridden("padding") == "The `padding-top`, " &
      "`padding-right`, `padding-bottom` and `padding-left` declarations in " &
      "its rule override `padding`, so this edit would not change it."
    # A side the shorthand decides: the edit moves it, so it is not refused.
    element.owned({"padding-left": "padding"})
    check element.nativeShorthandOverridden("padding") == ""
    # The shorthand not a declaration of the rule: a shorthand added would
    # decide every side, so it is not refused.
    var bare = boxElement()
    bare.owned({"padding-top": "padding-top", "padding-right": "padding-right",
      "padding-bottom": "padding-bottom", "padding-left": "padding-left"})
    check bare.nativeShorthandOverridden("padding") == ""
    check bare.nativeShorthandOverridden("padding-top") == ""

suite "text that is not a number, typed into a padding row or its box field":
  # A typed var() value is written, not silently dropped, and `2 px` is
  # refused. Editor spec "Planned interaction parity": every exposed editable
  # property uses the same validation, source writeback, preview
  # synchronization and undo history, and "a refused source edit restores the
  # control and preview and explains the refusal"; "Visual box model": "A
  # field is not a second editing path: it commits through the same pipeline
  # as the property row of its property." Through the example's production
  # writer.
  test "a var() is written and undone through the same pipeline; `2 px` is refused with the same reason":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      # The row's value slot is rebuilt when the selection's properties
      # change, so its input is looked up again for every step.
      proc row(): MockNode = panel.padRowInput("top")
      proc rowMessage(): MockNode =
        findByAttr(findByAttr(panel, "data-property-row", "pad-top"),
          "data-property-row-message", "true")
      proc typeRow(text: string) =
        let input = row()
        r.setInputValue(input, text)
        input.fireEvent("change")
        if row() == input: input.fireEvent("blur")
      let top = panel.field("Padding top")
      need(row())
      need(top)
      need(rowMessage())
      # The row: written as typed, one undo entry, shown as written. (A
      # custom property the project defines no token for, so the row stays a
      # literal row rather than a bound one.)
      typeRow("var(--pad)")
      check vm.value("padding-top") == "var(--pad)"
      check vm.stacks == (1, 0)
      check vm.inspector.undoStack.val[^1].record.newValue == "var(--pad)"
      check textOf(rowMessage()) == ""
      check r.inputOf(row()) == "var(--pad)"
      check r.inputOf(top) == "var(--pad)"
      vm.write()
      check foundation[] == withCardRule(
        "padding: 18px; padding-top: var(--pad);")
      # Upper case and a fallback are written as typed too.
      typeRow("VAR(--pad, 12px)")
      check vm.value("padding-top") == "VAR(--pad, 12px)"
      check vm.stacks == (2, 0)
      vm.write()
      # `2 px` is two values: refused with the reason the text path gives,
      # nothing staged, and the field shows the source's value again.
      let reason = vm.propertyValueCommitRefusal("padding-top", "2 px",
        sskSharedClass)
      # It names the space (numvar review R9), on the text path as here.
      check reason == "`2 px`: a unit must touch its number (write `2px`)."
      check vm.commitInspectorValue("padding-top", "2 px", sskSharedClass).message == reason
      typeRow("2 px")
      check vm.stacks == (2, 0)
      check vm.inspector.pendingSourceEdits.val.len == 0
      check textOf(rowMessage()) == reason
      check r.inputOf(row()) == "VAR(--pad, 12px)"
      check vm.value("padding-top") == "VAR(--pad, 12px)"
      # The box field refuses it with the same reason.
      r.commitField(panel, "Padding top", "2 px")
      check textOf(panel.boxMessage) == "Padding top: " & reason
      check vm.stacks == (2, 0)
      # A number typed over the var() is written, even the row's old number.
      typeRow("18")
      check vm.value("padding-top") == "18px"
      check vm.stacks == (3, 0)
      vm.write()
      # Undo goes back through each write.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check vm.value("padding-top") == "VAR(--pad, 12px)"
      check r.inputOf(row()) == "VAR(--pad, 12px)"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == DemoFoundationInitialSource
      check r.inputOf(row()) == "18"
      dispose()

proc numericRow(panel: MockNode; property: string): MockNode =
  ## The numeric property row that edits ``property``.
  proc walk(node: MockNode): MockNode =
    if node == nil: return nil
    if node.kind == mnkElement and
        node.attributes.getOrDefault("data-property-row-css-property") == property and
        node.attributes.getOrDefault("data-property-row-kind") == "numeric":
      return node
    for child in node.children:
      let found = walk(child)
      if found != nil: return found
  walk(panel)

suite "a numeric row shows a value that is not a number as written":
  # numvar review R1 and R3. A keyword or a reference the source holds is
  # what the row shows -- after the row writes it, after an undo or a redo
  # puts it back and after the row is rebuilt -- as a native project's row
  # and a box field show it (editor spec "Visual box model": "any other
  # unit, keyword or function as written"); a number typed over it is
  # written, never dropped as "the value already in place". Through the
  # example's production writer.
  proc input(panel: MockNode; property: string): MockNode =
    findByAttr(panel.numericRow(property), "data-property-row-input", "true")
  proc message(panel: MockNode; property: string): string =
    textOf(findByAttr(panel.numericRow(property), "data-property-row-message", "true"))
  proc typeRow(r: MockRenderer; panel: MockNode; property, text: string) =
    let node = panel.input(property)
    r.setInputValue(node, text)
    node.fireEvent("change")
    if panel.input(property) == node: node.fireEvent("blur")
  proc chooseLocal(panel: MockNode; property: string) =
    let chip = findByAttr(panel.numericRow(property), "aria-label",
      "Apply local instance scope for " & property)
    check chip != nil
    if chip != nil: chip.fireEvent("click")

  test "a CSS-wide keyword typed into a padding row is shown; the number shown before it is written":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation)
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      need(panel.input("padding-top"))
      check r.inputOf(panel.input("padding-top")) == "18"
      for keyword in ["inherit", "initial", "unset"]:
        checkpoint keyword
        r.typeRow(panel, "padding-top", keyword)
        check vm.value("padding-top") == keyword
        check r.inputOf(panel.input("padding-top")) == keyword
        check r.inputOf(panel.field("Padding top")) == keyword
        vm.write()
      check vm.stacks == (3, 0)
      # 18 is the number the row held before the keywords: it is written.
      r.typeRow(panel, "padding-top", "18")
      check vm.value("padding-top") == "18px"
      check vm.stacks == (4, 0)
      check panel.message("padding-top") == ""
      vm.write()
      # Undo and redo put the keyword back, shown as written.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check vm.value("padding-top") == "unset"
      check r.inputOf(panel.input("padding-top")) == "unset"
      check vm.runEditorCommand(eckRedo).status == ecsSucceeded
      vm.write()
      check r.inputOf(panel.input("padding-top")) == "18"
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      # A rebuilt panel shows the keyword too.
      let again = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      check r.inputOf(again.input("padding-top")) == "unset"
      # Retyping the keyword is the value already in place: nothing is
      # written, and a reason shown for an earlier refusal is cleared.
      r.typeRow(panel, "padding-top", "2 px")
      check panel.message("padding-top").len > 0
      check vm.stacks == (3, 1)
      r.typeRow(panel, "padding-top", "unset")
      check vm.stacks == (3, 1)
      check panel.message("padding-top") == ""
      # The unit chip has nothing to change on a keyword, and says so.
      findByAttr(panel.numericRow("padding-top"), "data-property-row-unit",
        "true").fireEvent("click")
      check vm.stacks == (3, 1)
      check panel.message("padding-top") ==
        "Type a numeric value to replace this expression."
      dispose()

  test "width `auto` is shown as `auto`, and `0` typed over it is written":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      let vm = boxVm(foundation, alsoMapped = @["width"])
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      need(panel.input("width"))
      # The shared class scope does not write this property family; the
      # local instance does.
      panel.chooseLocal("width")
      vm.write()
      let (undo0, _) = vm.stacks
      r.typeRow(panel, "width", "auto")
      check vm.value("width") == "auto"
      check r.inputOf(panel.input("width")) == "auto"
      check vm.stacks == (undo0 + 1, 0)
      vm.write()
      r.typeRow(panel, "width", "0")
      check vm.value("width") == "0px"
      check vm.stacks == (undo0 + 2, 0)
      check r.inputOf(panel.input("width")) == "0"
      vm.write()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check r.inputOf(panel.input("width")) == "auto"
      dispose()

  test "an opacity that is not a number is shown as written, not as 100%":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = DemoFoundationInitialSource
      var element = boxElement()
      element.properties.add cardProperty("opacity", "var(--fade)")
      let vm = boxVm(foundation, element = element, alsoMapped = @["opacity"])
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      need(panel.input("opacity"))
      check r.inputOf(panel.input("opacity")) == "var(--fade)"
      # Choosing the local instance re-commits the value the row shows:
      # the reference, not the number the section reads for it.
      panel.chooseLocal("opacity")
      check vm.value("opacity") == "var(--fade)"
      vm.write()
      let (undo0, _) = vm.stacks
      r.typeRow(panel, "opacity", "50")
      check vm.value("opacity") == "0.5"
      check r.inputOf(panel.input("opacity")) == "50"
      vm.write()
      r.typeRow(panel, "opacity", "inherit")
      check vm.value("opacity") == "inherit"
      check r.inputOf(panel.input("opacity")) == "inherit"
      check vm.stacks == (undo0 + 2, 0)
      vm.write()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check vm.value("opacity") == "var(--fade)"
      check r.inputOf(panel.input("opacity")) == "var(--fade)"
      dispose()

suite "a source class declaration reaches the inspector as authored":
  # The preview's capture reads a declaration back as the browser serialises
  # it (`padding-top: 1.50px` as `1.5px`, `width: 50.0%` as the used pixels);
  # where the example's production writer reads the rule the preview measures
  # as deciding the property (`WorkspaceEditAdapter.ruleDeclarations`), and
  # the preview's stylesheet holds that same declaration there
  # (`previewDeclared`), the inspector shows and keeps the declaration as
  # authored (editor spec "Numeric Inputs": "A number typed without arithmetic
  # is kept exactly as authored"; "Visual box model": "Typed and shown values
  # keep their authored precision").
  const NoDeclared = "-"
  proc measured(values: openArray[(string, string)];
      decider = BaseCard; matched = @[BaseCard, MediaCard];
      declared: openArray[(string, string)] = []): ElementRef =
    ## The card as the preview bridge captures it: computed values, the
    ## rule its cascade resolver and side probe measure as deciding each
    ## listed property, what that rule's block holds for it in the preview's
    ## stylesheet (``declared``, by default the captured value; `NoDeclared`
    ## where the capture reads nothing: another rule sets the property
    ## through `all` or a logical property), and every other property
    ## decided by nothing.
    result = boxElement()
    result.matchedRules = matched
    for (name, value) in values:
      if not result.properties.anyIt(it.name == name):
        result.properties.add cardProperty(name, value)
    for prop in result.properties.mitems:
      prop.originDetail = "computed:" & prop.name
      for (name, value) in values:
        if prop.name == name:
          prop.value = value
          prop.cascadeDecider = decider
          if name.startsWith("padding-") or name.startsWith("margin-") or
              name.endsWith("-radius"):
            prop.decidingRule = decider
          var text = value
          for (other, held) in declared:
            if other == name: text = held
          if text != NoDeclared and decider notin ["", "style", "none"]:
            prop.previewDeclaredRule = decider
            prop.previewDeclared = text
  proc authored(vm: EditorVM; name: string): string =
    for prop in vm.inspector.selectedElement.val.properties:
      if prop.name == name: return prop.authoredValue
  proc rowInput(panel: MockNode; property: string): MockNode =
    findByAttr(panel.numericRow(property), "data-property-row-input", "true")
  proc chip(panel: MockNode; property: string): MockNode =
    findByAttr(panel.numericRow(property), "data-property-row-unit", "true")
  const Mapped = @["width", "height", "border-top-left-radius"]

  test "an authored number is shown as written, and a unit chip click keeps it":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding: 18px; padding-top: 1.50px;")
      let vm = boxVm(foundation,
        element = measured([("padding-top", "1.5px")]))
      check vm.authored("padding-top") == "1.50px"
      check vm.value("padding-top") == "1.5px"
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      need(panel.rowInput("padding-top"))
      check r.inputOf(panel.rowInput("padding-top")) == "1.50"
      check r.inputOf(panel.field("Padding top")) == "1.50"
      panel.chip("padding-top").fireEvent("click")
      check vm.value("padding-top") == "1.50em"
      check vm.authored("padding-top") == "1.50em"
      check r.inputOf(panel.rowInput("padding-top")) == "1.50"
      vm.write()
      check foundation[] == withCardRule("padding: 18px; padding-top: 1.50em;")
      # The capture after the write reads the written declaration.
      discard vm.selectInspectorElement(ElementRef())
      check vm.selectInspectorElement(measured([("padding-top", "24px")],
        declared = [("padding-top", "1.5em")]))
      check vm.authored("padding-top") == "1.50em"
      check r.inputOf(panel.rowInput("padding-top")) == "1.50"
      # Undo puts the authored spelling back.
      check vm.runEditorCommand(eckUndo).status == ecsSucceeded
      vm.write()
      check foundation[] == withCardRule("padding: 18px; padding-top: 1.50px;")
      check r.inputOf(panel.rowInput("padding-top")) == "1.50"
      dispose()

  # Templates, so a failed check fails the test that runs them.
  template spelling(body0, name0, captured0, held0, expected0: string) =
    let (body, name, captured, held, expected) =
      (body0, name0, captured0, held0, expected0)
    createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = withCardRule(body)
        let vm = boxVm(foundation, alsoMapped = Mapped,
          element = measured([(name, captured)], declared = [(name, held)]))
        check vm.authored(name) == expected
        # Only the measured property: nothing else is read for it.
        for prop in vm.inspector.selectedElement.val.properties:
          if prop.name != name: check prop.authoredValue == ""
        dispose()

  test "every authored spelling of a side, a shorthand and a non-box property":
    # body, property, captured value, the preview stylesheet's text, shown.
    for (body, name, captured, held, expected) in [
        ("padding-top: +2px;", "padding-top", "2px", "2px", "+2px"),
        ("padding-top: 1e-2px;", "padding-top", "0.01px", "0.01px", "1e-2px"),
        ("padding-top: 2PX;", "padding-top", "2px", "2px", "2PX"),
        ("padding-top: 1.50em;", "padding-top", "24px", "1.5em", "1.50em"),
        ("padding-top: 0px;", "padding-top", "0px", "0px", "0px"),
        ("padding-top: -0px;", "padding-top", "0px", "0px", "-0px"),
        ("padding: 1.50px;", "padding-left", "1.5px", "1.5px", "1.50px"),
        ("padding: 1.50px;", "padding", "1.5px", "1.5px", "1.50px"),
        ("padding: 1.50px 2px;", "padding", "1.5px 2px", "1.5px 2px",
          "1.50px 2px"),
        ("padding: 4px; padding-left: 2.50px;", "padding-left", "2.5px",
          "2.5px", "2.50px"),
        ("padding-left: 2.50px; padding: 4px;", "padding-left", "4px", "4px",
          "4px"),
        ("padding-top: 1.50px !important; padding: 4px;", "padding-top",
          "1.5px", "1.5px", "1.50px"),
        ("padding: 18px; margin-top: auto;", "margin-top", "0px", "auto",
          "auto"),
        ("padding: 18px; margin-bottom: 1.50px;", "margin-bottom", "1.5px",
          "1.5px", "1.50px"),
        ("padding: 18px; margin: 1e-2px;", "margin-right", "0.01px", "0.01px",
          "1e-2px"),
        ("padding: 18px; margin-top: 0px;", "margin-top", "0px", "0px", "0px"),
        ("padding: 18px; border-top-left-radius: 4.50PX;",
          "border-top-left-radius", "4.5px", "4.5px", "4.50PX"),
        ("padding: 18px; width: 50.0%;", "width", "210px", "50%", "50.0%"),
        ("padding: 18px; width: 200.50PX;", "width", "200.5px", "200.5px",
          "200.50PX"),
        ("padding: 18px; width: auto;", "width", "420px", "auto", "auto"),
        ("padding: 18px; width: calc(10% + 1.50px);", "width", "43.5px",
          "calc(10% + 1.5px)", "calc(10% + 1.50px)")]:
      checkpoint body & " -> " & name
      block:
        spelling(body, name, captured, held, expected)

  template withheld(body0, name0, captured0, held0, decider0: string;
      matched0: seq[string]) =
    let (body, name, captured, held, decider, matched) =
      (body0, name0, captured0, held0, decider0, matched0)
    createRoot proc(dispose: proc()) =
        let foundation = new(string)
        foundation[] = withCardRule(body)
        let vm = boxVm(foundation, alsoMapped = Mapped,
          element = measured([(name, captured)], decider, matched,
            declared = [(name, held)]))
        check vm.authored(name) == ""
        check vm.value(name) == captured
        dispose()

  test "nothing is read where the source and the capture do not agree":
    # body, property, captured value, the preview stylesheet's text, the
    # rule the preview measures as deciding it, the matching rules.
    for (body, name, captured, held, decider, matched) in [
        # A declaration nothing measured as deciding the property.
        ("padding-top: 1.50px;", "padding-top", "1.5px", "1.5px", "",
          @[BaseCard]),
        # Another rule decides it.
        ("padding-top: 1.50px;", "padding-top", "3px", "3px", MediaCard,
          @[BaseCard, MediaCard]),
        ("padding-top: 1.50em;", "padding-top", "24px", "24px", MediaCard,
          @[BaseCard, MediaCard]),
        # ... even where that rule holds the same value as the writer's.
        ("padding-top: 1.50em;", "padding-top", "24px", "1.5em", MediaCard,
          @[BaseCard, MediaCard]),
        # The inline style decides it.
        ("padding-top: 1.50px;", "padding-top", "3px", "3px", "style",
          @[BaseCard]),
        ("padding: 18px; width: 50%;", "width", "300px", "300px", "style",
          @[BaseCard]),
        # Two matching rules share the writer's rule's name.
        ("padding-top: 1.50px;", "padding-top", "1.5px", "1.5px", BaseCard,
          @[BaseCard, BaseCard]),
        # Declared twice: the browser may have dropped either one.
        ("padding-top: 1.50px; padding-top: 2.50px;", "padding-top", "2.5px",
          "2.5px", BaseCard, @[BaseCard]),
        # A logical property in the same rule also sets it.
        ("padding-top: 1.50px; padding-block: 3px;", "padding-top", "3px",
          "3px", BaseCard, @[BaseCard]),
        ("padding: 18px; width: 200.50px; inline-size: 300px;", "width",
          "300px", "300px", BaseCard, @[BaseCard]),
        # Another matching rule sets it through a logical property or `all`,
        # which the preview's cascade resolver does not rank: the capture
        # reads no declaration for it (review r1: `.destination-card.rvx
        # { padding-block: 3px }`, `inline-size: 300px`,
        # `border-start-start-radius: 3px`, `all: initial`).
        ("padding-top: 1.50em;", "padding-top", "3px", NoDeclared, BaseCard,
          @[BaseCard, ".destination-card.rvx"]),
        ("padding: 18px; width: 50%;", "width", "300px", NoDeclared, BaseCard,
          @[BaseCard, ".destination-card.rvx"]),
        ("padding: 18px; border-top-left-radius: 1.50em;",
          "border-top-left-radius", "3px", NoDeclared, BaseCard,
          @[BaseCard, ".destination-card.rvx"]),
        ("padding-top: 1.50em;", "padding-top", "0px", NoDeclared, BaseCard,
          @[BaseCard, ".destination-card.rvx"]),
        # The preview's block holds another value than the source: a script
        # changed it in place, or the source changed and the preview has not
        # rendered it (review r1: 3em, 30%, U2).
        ("padding-top: 1.50em;", "padding-top", "42px", "3em", BaseCard,
          @[BaseCard]),
        ("padding: 18px; width: 50.0%;", "width", "417.594px", "30%",
          BaseCard, @[BaseCard]),
        ("padding-top: 2.50em;", "padding-top", "24px", "1.5em", BaseCard,
          @[BaseCard]),
        # Every token of a value and every side of a shorthand is compared,
        # not the first only (review r2, q1 and q3).
        ("padding-top: calc(1.50em + 2px);", "padding-top", "23px",
          "calc(1.5em + 3px)", BaseCard, @[BaseCard]),
        ("padding: 1.50em 2.50em;", "padding", "21px 35px", "1.5em 3em",
          BaseCard, @[BaseCard]),
        ("padding: 1.50em 2.50em 1.50em 2.50em;", "padding",
          "21px 35px 21px 35px", "1.5em 2.5em 1.5em 3em", BaseCard,
          @[BaseCard]),
        # An animation or a transition on the element sets the property: the
        # capture reads no declaration for it, whichever rule sets the
        # animation (review r2: n-anim-own, n-anim-other, n-anim-width,
        # y-anim-running; the browser half is the shorthand-order GUI).
        ("padding-top: 1.50em; animation: grow 1ms forwards;", "padding-top",
          "3px", NoDeclared, BaseCard, @[BaseCard]),
        ("padding: 18px; width: 50.0%;", "width", "300px", NoDeclared,
          BaseCard, @[BaseCard, ".destination-card.rvx"]),
        # The preview's block names another unit for the same number.
        ("padding-top: 1.50em;", "padding-top", "24px", "1.5rem", BaseCard,
          @[BaseCard]),
        # An authored unitless zero: the stylesheet holds `0px`, and the row
        # keeps the rendered pixels, which it steps and cycles (review r2).
        ("padding-top: 0;", "padding-top", "0px", "0px", BaseCard, @[BaseCard]),
        ("padding-top: -0;", "padding-top", "0px", "0px", BaseCard, @[BaseCard]),
        ("padding: 0;", "padding-left", "0px", "0px", BaseCard, @[BaseCard]),
        ("padding: 18px; margin-top: 0;", "margin-top", "0px", "0px", BaseCard,
          @[BaseCard]),
        ("padding: 18px; margin: 0;", "margin-bottom", "0px", "0px", BaseCard,
          @[BaseCard]),
        # A side declared after the shorthand overrides part of it.
        ("padding: 4px; padding-left: 2.50px;", "padding", "4px 4px 4px 2.5px",
          "4px 4px 4px 2.5px", BaseCard, @[BaseCard]),
        # ... also where the preview still renders the shorthand alone (the
        # side was written outside the editor): the source's `padding: 4px`
        # no longer gives every side.
        ("padding: 4px; padding-left: 2.50px;", "padding", "4px", "4px",
          BaseCard, @[BaseCard]),
        # A substitution is the capture's to read: it measures that the
        # side depends on that very name (an alias or an in-place change of
        # the rule renders the same).
        ("--a: 3px; padding-top: var(--a);", "padding-top", "3px", "var(--a)",
          BaseCard, @[BaseCard]),
        ("--w: 210px; padding: 18px; width: var(--w);", "width", "210px",
          "var(--w)", BaseCard, @[BaseCard]),
        # The preview has not rendered what the source holds.
        ("padding-top: 3px;", "padding-top", "1.5px", "1.5px", BaseCard,
          @[BaseCard]),
        # The block holds it, but the element renders other pixels (a
        # declaration the capture cannot see, such as a running transition).
        ("padding-top: 3px;", "padding-top", "1.5px", "3px", BaseCard,
          @[BaseCard]),
        # A property the rule does not declare: computed only.
        ("padding: 18px;", "margin-top", "0px", "0px", "none", @[BaseCard]),
        ("padding: 18px;", "height", "53px", "53px", BaseCard, @[BaseCard])]:
      checkpoint body & " -> " & name & " decided by " & decider & " held " & held
      block:
        withheld(body, name, captured, held, decider, matched)

  template stepsZero(body0, name0, after0: string) =
    # The box field shares the row's wiring and steps natively (the row's
    # own arrow keys are a browser listener, covered by the shorthand-order
    # GUI).
    let (body, name, after) = (body0, name0, after0)
    createRoot proc(dispose: proc()) =
        let r = MockRenderer()
        let foundation = new(string)
        foundation[] = withCardRule(body)
        let vm = boxVm(foundation,
          element = measured([(name, "0px")], matched = @[BaseCard]))
        let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
        let label = (if name.startsWith("margin"): "Margin " else: "Padding ") &
          name.split('-')[1]
        let input = panel.field(label)
        check input != nil
        if input == nil:
          dispose()
          return
        check r.inputOf(input) == "0"
        check r.inputOf(panel.rowInput(name)) == "0"
        check textOf(panel.chip(name)) == "px"
        input.press("ArrowUp")
        check vm.value(name) == after
        check vm.inspector.pendingSourceEdits.val.len == 1
        dispose()

  test "the stylesheet's report counts only for the rule that decides":
    # Review r2, q2: the capture names the rule it read the stylesheet's
    # text from; a report from another rule (one the side probe named while
    # the cascade resolver names the writer's) is not that rule's block.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = withCardRule("padding: 18px; padding-top: 1.50em;")
      var element = measured([("padding-top", "24px")],
        declared = [("padding-top", "1.5em")])
      for prop in element.properties.mitems:
        if prop.name == "padding-top": prop.previewDeclaredRule = MediaCard
      let vm = boxVm(foundation, element = element)
      check vm.authored("padding-top") == ""
      # The same report from the deciding rule is shown (control).
      let control = boxVm(foundation, element = measured([("padding-top", "24px")],
        declared = [("padding-top", "1.5em")]))
      check control.authored("padding-top") == "1.50em"
      dispose()

  test "an authored zero is stepped and its unit cycled as pixels":
    # Review r2: an authored `padding-top: 0` showed no unit chip and ArrowUp
    # was refused ("Unsupported keyword '1'"); the rendered `0px` steps to
    # `1px` and the chip offers `em`, as at base, and so does `0px` and `-0`.
    for (body, name, after) in [
        ("padding-top: 0;", "padding-top", "1px"),
        ("padding-top: 0px;", "padding-top", "1px"),
        ("padding-top: -0;", "padding-top", "1px"),
        ("padding: 0;", "padding-top", "1px"),
        ("padding: 18px; margin-top: 0;", "margin-top", "1px"),
        ("padding: 18px; margin-top: 0px;", "margin-top", "1px"),
        ("padding: 18px; margin: 0;", "margin-top", "1px")]:
      checkpoint body & " -> " & name
      block:
        stepsZero(body, name, after)

  test "a value with provenance, a variant, an async source project, a writer that does not read rules, and an unmapped property":
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = withCardRule("padding: 18px; padding-top: 1.50px;")
      # A value another source states is kept.
      var element = measured([("padding-top", "1.5px")])
      for prop in element.properties.mitems:
        if prop.name == "padding-top":
          prop.originDetail = "class:destination-card"
          prop.authoredValue = "1.5px"
      let stated = boxVm(foundation, element = element)
      check stated.authored("padding-top") == "1.5px"
      # A variant's (a state or mode's) value is not the base declaration.
      var variant = measured([("padding-top", "1.5px")])
      for prop in variant.properties.mitems:
        if prop.name == "padding-top": prop.variantKey = "hover"
      check boxVm(foundation, element = variant).authored("padding-top") == ""
      # A native (async) source project states its own authored values; the
      # editor reads nothing for it.
      let native = boxVm(foundation, element = measured([("padding-top", "1.5px")]))
      check native.authored("padding-top") == "1.50px"
      native.hasAsyncSourceProject = true
      discard native.selectInspectorElement(ElementRef())
      check native.selectInspectorElement(measured([("padding-top", "1.5px")]))
      check native.authored("padding-top") == ""
      # The capture's own reading of a variable is kept as it read it.
      foundation[] = withCardRule("--a: 3px; padding: 18px; padding-top: var(--a);")
      var read = measured([("padding-top", "3px")])
      for prop in read.properties.mitems:
        if prop.name == "padding-top":
          prop.authoredValue = "var(--a)"
          prop.authoredFromCapture = true
      check boxVm(foundation, element = read).authored("padding-top") == "var(--a)"
      foundation[] = withCardRule("padding: 18px; padding-top: 1.50px;")
      # No `ruleDeclarations`: nothing to read.
      let orderless = boxVm(foundation, orderless = true,
        element = measured([("padding-top", "1.5px")]))
      check orderless.authored("padding-top") == ""
      # The example maps only the card's `padding` shorthand: its writer
      # reads the rule for a side through the shorthand's entry. A side with
      # no entry for itself or its shorthand (margin, there) is not read.
      foundation[] = withCardRule("padding: 1.50px; margin-top: 2.50px;")
      let shorthandOnly = boxVm(foundation, mapSides = false,
        element = measured([("padding-top", "1.5px"),
          ("margin-top", "2.5px")]))
      check shorthandOnly.authored("padding-top") == "1.50px"
      check shorthandOnly.authored("margin-top") == ""
      dispose()

  test "a capture after an accepted, unwritten edit reads what the write will leave":
    createRoot proc(dispose: proc()) =
      let r = MockRenderer()
      let foundation = new(string)
      foundation[] = withCardRule("padding: 18px; width: 200.50px;")
      let vm = boxVm(foundation, alsoMapped = @["width"],
        element = measured([("width", "200.5px")]))
      check vm.authored("width") == "200.50px"
      let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
      need(panel.rowInput("width"))
      check r.inputOf(panel.rowInput("width")) == "200.50"
      check vm.commitInspectorValue("width", "300.0px", sskLocalInstance).ok
      check vm.value("width") == "300.0px"
      check vm.authored("width") == "300.0px"
      check r.inputOf(panel.rowInput("width")) == "300.0"
      check vm.inspector.pendingSourceEdits.val.len == 1
      discard vm.selectInspectorElement(ElementRef())
      check vm.selectInspectorElement(measured([("width", "300px")],
        declared = [("width", "300.0px")]))
      check vm.authored("width") == "300.0px"
      dispose()

  test "a shared and a responsive edit of a shown authored value show the edit":
    # Review r4: a shared-scope commit (`editSharedDesignProperty`) and an
    # override the preview shows (`commitResponsiveOverride`) set the
    # property's authored value to the edit's text, not only its value.
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      foundation[] = withCardRule("padding: 18px; margin: 1.50px;")
      let vm = boxVm(foundation, element = measured([("margin", "1.5px")]))
      check vm.authored("margin") == "1.50px"
      check vm.commitInspectorValue("margin", "3.0px", sskSharedClass).ok
      check vm.value("margin") == "3.0px"
      check vm.authored("margin") == "3.0px"
      vm.write()
      check foundation[] == withCardRule("padding: 18px; margin: 3.0px;")
      dispose()
    createRoot proc(dispose: proc()) =
      let foundation = new(string)
      # The example's `padding` entry takes breakpoint overrides.
      foundation[] = withCardRule("padding: 1.50px;")
      let vm = boxVm(foundation, element = measured([("padding", "1.5px")]),
        responsive = true)
      vm.viewport.val = makeBuiltinViewport(pvkPhone)
      check vm.activeBreakpoint.val.condition.len > 0
      check vm.authored("padding") == "1.50px"
      let outcome = commitResponsiveOverrideValue(vm, "padding", "6.0px", "mobile")
      checkpoint outcome.message
      check outcome.ok
      check vm.value("padding") == "6.0px"
      check vm.authored("padding") == "6.0px"
      dispose()

suite "an authored value holding an escaped semicolon is read back whole":
  # `var(--a\;b)` is one value: an escaped `;` is part of a custom
  # property's name (CSS Syntax 3 §4.3.7), not the end of the declaration.
  # Editor spec "Visual box model": a field shows "any other unit, keyword or
  # function as written", and the preview shows the same values. Through
  # the example's production writer.
  test "a var() whose name escapes `;` is shown whole by the row, the box field and the model":
    for (property, label) in [("padding-top", "Padding top"),
        ("margin-bottom", "Margin bottom"), ("padding-left", "Padding left")]:
      checkpoint property
      createRoot proc(dispose: proc()) =
        const value = r"var(--a\;b)"
        let r = MockRenderer()
        let foundation = new(string)
        foundation[] = DemoFoundationInitialSource
        let vm = boxVm(foundation)
        let panel = renderInspectorPanel[MockRenderer, MockNode](r, vm)
        proc row(): MockNode =
          findByAttr(findByAttr(panel, "data-property-row-css-property",
            property), "data-property-row-input", "true")
        proc model(): string =
          for prop in vm.inspector.selectedElement.val.properties:
            if prop.name == property: return prop.value
        need(row())
        let input = row()
        r.setInputValue(input, value)
        input.fireEvent("change")
        if row() == input: input.fireEvent("blur")
        check vm.inspector.pendingSourceEdits.val.len == 1
        check model() == value
        check r.inputOf(row()) == value
        check r.inputOf(panel.field(label)) == value
        vm.write()
        check foundation[] == withCardRule(
          "padding: 18px; " & property & ": " & value & ";")
        # After the write, as after the reload it causes.
        check model() == value
        check r.inputOf(row()) == value
        check r.inputOf(panel.field(label)) == value
        dispose()
