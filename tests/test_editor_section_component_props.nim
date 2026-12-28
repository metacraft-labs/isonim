## MockRenderer tests renderer-independent draft ownership and disposal. A
## recording completion callback isolates submission/lifetime without claiming
## filesystem or compiler persistence; the real mounted compound GUI tests
## those boundaries and captured pointer survival without replacing controls.
## Phase G — section_component_props widget unit test.

import std/[options, tables, unittest, strutils]

import isonim/core/[signals, computation, owner]
import isonim/editor/types
import isonim/editor/viewmodels
import isonim/editor/views/widgets/section_component_props
import isonim/editor/views/widgets/property_row
import isonim/testing/mock_dom

proc findByAttr(node: MockNode; attr, value: string): MockNode =
  if node == nil: return nil
  if node.kind == mnkElement and node.attributes.getOrDefault(attr) == value:
    return node
  for c in node.children:
    let hit = findByAttr(c, attr, value)
    if hit != nil: return hit
  return nil


proc domSelection(testId = ""; className = ""; declared = ""): ElementRef =
  # The real normalizer consumes the production preview payload format. Its
  # generated DOM identity is preserved, not erased to fake absence of schema.
  previewDomElementRef(StoryRenderMetadata(sourceFile:"stories.nim",sourceLine:1),
    tag="button",testId=testId,className=className,role="",elementPath="button",ancestry="",
    sourceFile="stories.nim",sourceLine=1,display="inline-flex",position="static",
    backgroundColor="rgb(17, 34, 51)",color="rgb(255, 255, 255)",padding="8px",
    margin="0px",width="120px",height="48px",borderRadius="4px",borderWidth="0px",
    borderStyle="none",borderColor="rgb(0, 0, 0)",fontSize="16px",fontWeight="400",
    lineHeight="normal",boxShadow="none",opacity="1",rectWidth="120",rectHeight="48",
    textContent="Continue",elementId="action",sourceKey="",schemaKey=declared,
    ancestorIds="",layerTreeJson="",computedStyles="padding-top=16px;flex-direction=row")

suite "Phase G section_component_props":

  test "ratio literals remain text and time fields admit milliseconds":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let vm = createEditorVM()
      var permissions = vm.workspacePermissions.val
      permissions.writeSource = true
      vm.workspacePermissions.val = permissions
      vm.inspector.selectedElement.val = ElementRef(id: "card", tag: "div",
        properties: @[
          PropertyInfo(name: "aspect-ratio", value: "4 / 3",
            schemaKey: "Card.ratio", directStyleAllowed: true),
          PropertyInfo(name: "transition-duration", value: "0s",
            schemaKey: "Card.duration", directStyleAllowed: true)])
      var requests: seq[string]
      vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
          scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
        requests.add property & ":" & value
        done(true, "")
      mountSectionComponentProps[MockRenderer, MockNode](r, root, vm)
      let ratio = findByAttr(root, "data-property-row-css-property", "aspect-ratio")
      require ratio != nil
      check ratio.attributes["data-property-row-kind"] == "text"
      let ratioInput = findByAttr(ratio, "data-property-row-input", "true")
      check r.inputValue(ratioInput) == "4 / 3"
      r.setInputValue(ratioInput, "16 / 9")
      ratioInput.fireEvent("change")
      check requests == @["aspect-ratio:16 / 9"]
      let duration = findByAttr(root, "data-property-row-css-property", "transition-duration")
      require duration != nil
      let durationInput = findByAttr(duration, "data-property-row-input", "true")
      r.setInputValue(durationInput, "180ms")
      durationInput.fireEvent("change")
      check requests == @["aspect-ratio:16 / 9", "transition-duration:180ms"]
      check r.inputValue(durationInput) == "180"
      dispose()

  test "mounts empty-state when selection is not a component instance":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let vm = createEditorVM()
      mountSectionComponentProps[MockRenderer, MockNode](r, root, vm)

      check findByAttr(root, "data-component-props-body", "true") != nil
      check findByAttr(root, "data-component-props-list", "true") != nil
      let empty = findByAttr(root, "data-component-props-empty", "true")
      check empty != nil
      check empty.styles.getOrDefault("display") == "block"
      check empty.textContent == "This selection has no component options."

      vm.inspector.selectedElement.val = ElementRef(tag: "div",
        properties: @[
          PropertyInfo(name: "padding", value: "16px")])
      check empty.styles.getOrDefault("display") == "block"
      dispose()

  test "schema-backed properties populate the list":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let root = r.createElement("div")
      let vm = createEditorVM()
      mountSectionComponentProps[MockRenderer, MockNode](r, root, vm)

      vm.inspector.selectedElement.val = ElementRef(tag: "div",
        schemaKey: "Button",
        properties: @[
          PropertyInfo(name: "variant", value: "primary",
            schemaKey: "Button.variant"),
          PropertyInfo(name: "size", value: "md",
            schemaKey: "Button.size"),
          PropertyInfo(name: "padding", value: "16px")])
      check findByAttr(root, "data-property-row", "variant") != nil
      check findByAttr(root, "data-property-row", "size") != nil
      # ``padding`` has no schemaKey — it should not appear.
      check findByAttr(root, "data-property-row", "padding") == nil
      let empty = findByAttr(root, "data-component-props-empty", "true")
      check empty.styles.getOrDefault("display") == "none"
      dispose()

  test "isComponentInstance flags any schema-bound property":
    let withSchema = ElementRef(tag: "div", properties: @[
      PropertyInfo(name: "label", value: "Save", schemaKey: "Btn.label")])
    check isComponentInstance(withSchema)
    let plain = ElementRef(tag: "div", properties: @[
      PropertyInfo(name: "padding", value: "0")])
    check not isComponentInstance(plain)

  test "native declaration identities do not fabricate component schemas":
    let shared = ElementRef(tag:"div",properties: @[
      PropertyInfo(name:"border-radius",value:"4px",schemaKey:"classes.native.rule",nativeSourceShared:true),
      PropertyInfo(name:"background-color",value:"#fff",schemaKey:"tokens.native.panel",nativeSourceToken:true)])
    check not isComponentInstance(shared)
    check not isComponentInstance(ElementRef(schemaKey:"classes.native.rule"))
    check isComponentInstance(ElementRef(schemaKey:"Button"))
    createRoot do (dispose:proc()):
      let r=MockRenderer()
      let root=r.createElement("div")
      let vm=createEditorVM()
      vm.inspector.selectedElement.val=shared
      mountSectionComponentProps[MockRenderer,MockNode](r,root,vm)
      check findByAttr(root,"data-property-row","border-radius") == nil
      check findByAttr(root,"data-property-row","background-color") == nil
      vm.inspector.selectedElement.val=ElementRef(schemaKey:"Button",properties: shared.properties & @[
        PropertyInfo(name:"variant",value:"primary",schemaKey:"Button.variant"),
        PropertyInfo(name:"padding-top",value:"2em",schemaKey:"Button.paddingTop")])
      check findByAttr(root,"data-property-row","variant") != nil
      check findByAttr(root,"data-property-row","padding-top") != nil
      check findByAttr(root,"data-property-row","border-radius") == nil
      check findByAttr(root,"data-property-row","background-color") == nil
      dispose()

  test "numeric drafts retain their row while story and schema replacement dispose callbacks":
    createRoot do (dispose:proc()):
      let r=MockRenderer()
      let root=r.createElement("div")
      let vm=createEditorVM()
      var permissions = vm.workspacePermissions.val
      permissions.writeSource = true
      vm.workspacePermissions.val = permissions
      vm.selectedStory.val=StoryRef(group:"Cards",name:"First",kind:skComponent)
      vm.inspector.selectedElement.val=ElementRef(id:"panel",tag:"div",properties: @[
        PropertyInfo(name:"padding-top",value:"4px",authoredValue:"4px",
          schemaKey:"Panel.padding",directStyleAllowed:true)])
      var requests:seq[string]
      vm.inspectorSourceCommit=proc(element:ElementRef;property,value:string;
          scope:SourceScopeChoiceKind;done:proc(ok:bool;diagnostic:string) {.closure.}) =
        requests.add value
        done(true,"")
      mountSectionComponentProps[MockRenderer,MockNode](r,root,vm)
      let initialObservers = vm.inspector.selectedElement.observers.len
      let original=findByAttr(root,"data-property-row-input","true")
      let handle=findByAttr(root,"data-property-row-field-label","true")
      r.setInputValue(original,"5px")
      fireEvent(original,"change")
      check findByAttr(root,"data-property-row-input","true") == original
      fireEventWith(handle,"mousedown",MockEvent(`type`:"mousedown",clientX:0))
      fireEventWith(handle,"mousemove",MockEvent(`type`:"mousemove",clientX:1))
      check findByAttr(root,"data-property-row-input","true") == original
      fireEventWith(handle,"mouseup",MockEvent(`type`:"mouseup",clientX:1))
      check requests == @["5px","7px"]
      for generation in 1 .. 4:
        vm.inspector.selectedElement.val=ElementRef(id:"panel",tag:"div",properties: @[
          PropertyInfo(name:"padding-top",value: $(generation + 7) & "px",
            authoredValue: $(generation + 7) & "px",schemaKey:"Panel.padding",directStyleAllowed:true)])
        check vm.inspector.selectedElement.observers.len == initialObservers
      vm.selectedStory.val=StoryRef(group:"Cards",name:"Second",kind:skComponent)
      let replacement=findByAttr(root,"data-property-row-input","true")
      check replacement != original
      r.setInputValue(original,"99px")
      fireEvent(original,"change")
      check requests == @["5px","7px"]
      vm.inspector.selectedElement.val=ElementRef(id:"other",tag:"div",properties: @[
        PropertyInfo(name:"width",value:"20px",schemaKey:"Other.width",directStyleAllowed:true)])
      check findByAttr(root,"data-property-row","width") != nil
      check findByAttr(root,"data-property-row","padding-top") == nil
      dispose()
      check vm.inspector.selectedElement.observers.len == 0

  test "production normalized DOM identities keep CSS ownership without declaring components":
    for element in [domSelection(),domSelection(testId="action"),domSelection(className="panel rounded")]:
      check element.schemaKey.startsWith("dom.")
      check not isComponentInstance(element)
      check element.properties.len > 0
      createRoot do (dispose:proc()):
        let r=MockRenderer()
        let root=r.createElement("div")
        let vm=createEditorVM()
        vm.inspector.selectedElement.val=element
        mountSectionComponentProps[MockRenderer,MockNode](r,root,vm)
        check findByAttr(root,"data-property-row","padding-top") == nil
        vm.inspector.selectedElement.val=ElementRef(schemaKey:"Button",properties: element.properties & @[
          PropertyInfo(name:"variant",value:"primary",schemaKey:"Button.variant"),
          PropertyInfo(name:"size",value:"md",schemaKey:"Button.size")])
        check findByAttr(root,"data-property-row","variant") != nil
        check findByAttr(root,"data-property-row","size") != nil
        check findByAttr(root,"data-property-row","padding-top") == nil
        vm.inspector.selectedElement.val=element
        check findByAttr(root,"data-property-row","variant") == nil
        dispose()
  test "explicit DOM component declaration keeps its existing schema identity":
    let explicit=domSelection(declared="Button")
    check explicit.schemaKey == "Button"
    check isComponentInstance(explicit)

  test "a committed unit outside the row's list keeps the row numeric":
    # The numeric row takes the valid CSS units the property accepts: after
    # `12dvh` or `10PX` is committed the list is rebuilt from the property's
    # value, and the row must come back as a numeric row with the unit on its
    # chip, not as a text row (editor spec "Numeric Inputs": every numeric
    # CSS value uses the one control).
    proc chipText(n: MockNode): string =
      if n == nil: return ""
      if n.kind == mnkText: return n.text
      for c in n.children: result.add chipText(c)
    for (authored, field, chip) in [("12dvh", "12", "dvh"), ("10PX", "10", "px"),
        ("2cm", "2", "cm"), ("1.50px", "1.50", "px")]:
      checkpoint authored
      createRoot do (dispose: proc()):
        let r = MockRenderer()
        let root = r.createElement("div")
        let vm = createEditorVM()
        var permissions = vm.workspacePermissions.val
        permissions.writeSource = true
        vm.workspacePermissions.val = permissions
        proc select(value: string) =
          vm.inspector.selectedElement.val = ElementRef(id: "card", tag: "div",
            properties: @[PropertyInfo(name: "height", value: value,
              authoredValue: value, schemaKey: "Card.height",
              directStyleAllowed: true)])
        select("10px")
        var requests: seq[string]
        vm.inspectorSourceCommit = proc(element: ElementRef; property, value: string;
            scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
          requests.add value
          done(true, "")
        mountSectionComponentProps[MockRenderer, MockNode](r, root, vm)
        var row = findByAttr(root, "data-property-row-css-property", "height")
        require row != nil
        check row.attributes["data-property-row-kind"] == "numeric"
        let input = findByAttr(row, "data-property-row-input", "true")
        r.setInputValue(input, authored)
        input.fireEvent("change")
        check requests == @[authored]
        # The commit's result comes back as the property's value.
        select(authored)
        row = findByAttr(root, "data-property-row-css-property", "height")
        require row != nil
        check row.attributes["data-property-row-kind"] == "numeric"
        check r.inputValue(findByAttr(row, "data-property-row-input", "true")) == field
        check chipText(findByAttr(row, "data-property-row-unit", "true")) == chip
        dispose()

  test "a unitless zero steps, scrubs and takes typed numbers in the property's unit":
    # A unitless zero can be stepped. Editor spec "Numeric Inputs" (the
    # arrow keys step by 1, a scrub moves the value) and "Visual box model"
    # (a bare number is pixels): a row seeded from an authored unitless zero
    # of a length writes `1px`, of an angle `1deg`; a property that takes
    # unitless numbers keeps a bare number.
    proc chipText(n: MockNode): string =
      if n == nil: return ""
      if n.kind == mnkText: return n.text
      for c in n.children: result.add chipText(c)
    for (property, zero, gesture, written) in [
        ("padding-top", "0", "step", "1px"), ("padding-top", "-0", "step", "1px"),
        ("padding-top", "+0", "step", "1px"), ("padding-top", "0.0", "step", "1px"),
        ("padding-top", "0e0", "step", "1px"), ("margin-left", "0", "down", "-1px"),
        ("width", "0", "type", "5px"), ("padding-top", "0", "scrub", "8px"),
        ("rotate", "0", "step", "1deg"), ("rotate", "-0", "scrub", "8deg"),
        ("line-height", "0", "step", "1"), ("z-index", "0", "step", "1"),
        ("rotate", "1", "down", "0deg"), ("transition-duration", "1", "down", "0s"),
        ("padding-top", "1", "down", "0"),
        ("z-index", "0e0", "type", "5")]:
      checkpoint property & " " & zero & " " & gesture
      createRoot do (dispose: proc()):
        let r = MockRenderer()
        let root = r.createElement("div")
        let vm = createEditorVM()
        var permissions = vm.workspacePermissions.val
        permissions.writeSource = true
        vm.workspacePermissions.val = permissions
        vm.inspector.selectedElement.val = ElementRef(id: "card", tag: "div",
          properties: @[PropertyInfo(name: property, value: zero,
            authoredValue: zero, schemaKey: "Card." & property,
            directStyleAllowed: true)])
        var requests: seq[string]
        vm.inspectorSourceCommit = proc(element: ElementRef; prop, value: string;
            scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) =
          requests.add value
          done(true, "")
        mountSectionComponentProps[MockRenderer, MockNode](r, root, vm)
        let row = findByAttr(root, "data-property-row-css-property", property)
        require row != nil
        check row.attributes["data-property-row-kind"] == "numeric"
        let input = findByAttr(row, "data-property-row-input", "true")
        check r.inputValue(input) == zero
        case gesture
        of "step", "down":
          # As the browser's key handler steps a row (``numericStepText``).
          r.setInputValue(input, numericStepText(r.inputValue(input),
            if gesture == "down": -1.0 else: 1.0))
          input.fireEvent("input")
          input.fireEvent("change")
        of "type":
          r.setInputValue(input, "5")
          input.fireEvent("change")
        else:
          let handle = findByAttr(row, "data-property-row-slot", "label-scrubber")
          require handle != nil
          for (event, x) in [("mousedown", 100.0), ("mousemove", 104.0), ("mouseup", 104.0)]:
            fireEventWith(handle, event, MockEvent(`type`: event, clientX: x,
              clientY: 100.0))
        check requests == @[written]
        check chipText(findByAttr(row, "data-property-row-message", "true")) == ""
        check chipText(findByAttr(row, "data-property-row-unit", "true")) ==
          written.strip(trailing = false, chars = {'0'..'9', '-'})
        dispose()
