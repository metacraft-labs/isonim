import isonim/editor/views/view_lifecycle
## IsoNim Editor — Component Detail View.
##
## Storybook-style: each variant gets its own section with title,
## description, and full-width rendering.

import std/strutils

import isonim/core/[computation, signals]
import isonim/dsl/ui
import isonim/editor/viewmodels
import isonim/editor/preview_identity
import isonim/editor/types
import isonim/editor/streaming_preview
import isonim/editor/views/canvas_mount
import isonim/editor/views/component_edit
import isonim/editor/views/choice_row
import isonim/editor/views/settings_controls
import isonim/editor/views/preview_mount
import isonim/editor/views/ct_icons

const
  bgBase = "var(--isonim-bg-base, #F7F5F0)"
  bgSurface = "var(--isonim-bg-surface, #F2EFE9)"
  bgCard = "var(--isonim-bg-card, #FCFBF8)"
  bgPreview = "var(--isonim-bg-preview, #F2EFE9)"
  border = "var(--isonim-border, #E5E0D7)"
  borderFaint = "var(--isonim-border-faint, #ECE8E1)"
  textPrimary = "var(--isonim-text-primary, #1D1C1A)"
  textSecondary = "var(--isonim-text-secondary, #4A4742)"
  textMuted = "var(--isonim-text-muted, #6B675F)"
  textDim = "var(--isonim-text-dim, #8D887E)"
  accent = "var(--isonim-accent, #775403)"
  green = "var(--isonim-ok, #1F7738)"
  red = "var(--isonim-error, #BE302A)"

proc detailPreviewDocument*(documentHtml: string;
    metadata: StoryRenderMetadata; mode: EditMode): string =
  ## What the detail view puts in its project frame's ``srcdoc``.
  ##
  ## Split out of the render effect so the rule is testable without a
  ## browser. The rule has two halves and BOTH are load-bearing:
  ##
  ## * outside View mode the document carries the selection bridge, so the
  ##   preview can be clicked. Without it the detail view was a dead canvas
  ##   under a live Layers panel and a live inspector -- the editor looked
  ##   wired and was not, which is worse than looking broken;
  ## * in View mode the document is handed over UNTOUCHED. View's whole
  ##   contract is that it renders exactly what ships, so a bridge injected
  ##   there would make the one mode that must not lie about the output lie
  ##   about the output.
  ##
  ## This is component_edit.nim's rule, reused rather than restated: a
  ## second copy of "when may we inject" is how the two views drifted apart
  ## in the first place.
  if mode == emView: documentHtml
  else: editablePreviewDocument(documentHtml, metadata, mode)

proc renderGenericComponentPreview[R, E](r: R; title, description: string): E =
  ## Generic dark-themed placeholder card. The real demo lives in the
  ## iframe `srcdoc` provided by the preview hook; this card only shows
  ## when no preview document is available.
  ui(r):
    tdiv(width = "360px", padding = "22px",
          background_color = bgCard, color = textPrimary,
          border = "1px solid " & border,
          border_radius = "14px",
          display = "flex", flex_direction = "column", gap = "14px"):
      tdiv(height = "100px", border_radius = "10px",
            background_color = "var(--isonim-accent-soft, #FFF8D4)",
            border = "1px solid " & border)
      span(font_size = "16px", font_weight = "600",
            letter_spacing = "-0.01em",
            color = textPrimary):
        text title
      span(font_size = "12px", color = textMuted, line_height = "1.45"):
        text description
      tdiv(display = "flex", gap = "8px"):
        tdiv(height = "26px", width = "76px", border_radius = "999px",
              background_color = accent)
        tdiv(height = "26px", width = "62px", border_radius = "999px",
              background_color = "transparent",
              border = "1px solid " & border)

proc sectionLabel[R, E](r: R; title: string): E =
  ui(r):
    span(font_size = "11px", font_weight = "700", color = textSecondary,
          text_transform = "uppercase", letter_spacing = "1px"):
      text title

proc renderVariantSection[R, E](r: R; name, description: string;
                                  component: E): E =
  ## A single variant: header annotation + full-width preview area.
  let section = ui(r):
    tdiv(display = "flex", flex_direction = "column",
          border = "1px solid " & border, border_radius = "8px",
          overflow = "hidden")

  # Annotation header
  let header = ui(r):
    tdiv(display = "flex", align_items = "baseline", gap = "12px",
          padding = "12px 16px",
          background_color = bgCard,
          border_bottom = "1px solid " & border):
      span(font_size = "14px", font_weight = "600", color = textPrimary):
        text name
      span(font_size = "12px", color = textMuted):
        text description
  r.appendChild(section, header)

  # Preview area (light bg to contrast with the component)
  let preview = ui(r):
    tdiv(padding = "24px", display = "flex",
          justify_content = "center",
          background_color = bgPreview,
          min_height = "120px")
  r.appendChild(preview, component)
  r.appendChild(section, preview)
  section

func nextOption(options: seq[string]; current: string): string =
  if options.len == 0:
    return current
  let index = options.find(current)
  if index < 0 or index == options.high:
    options[0]
  else:
    options[index + 1]

proc selectedComponentVariant(vm: EditorVM;
    variants: seq[ComponentVariantDefinition]): ComponentVariantDefinition =
  let selected = vm.variants.selectedVariant.val
  if selected >= 0 and selected < vm.variants.variants.val.len:
    let candidate = vm.variants.variants.val[selected]
    for variant in variants:
      if variant.component == candidate.component and
          variant.variantKey == candidate.variantKey:
        return candidate
  if variants.len > 0:
    variants[0]
  else:
    ComponentVariantDefinition()

proc componentVariantsForStory(vm: EditorVM;
    story: StoryRef): seq[ComponentVariantDefinition] =
  for variant in vm.variants.variants.val:
    if variant.story.group == story.group and variant.story.name == story.name:
      result.add variant

func jsString(value: string): string =
  value
    .replace("\\", "\\\\")
    .replace("\"", "\\\"")
    .replace("\n", "\\n")
    .replace("\r", "\\r")

func jsLiteral(value: string): string =
  "\"" & value.jsString & "\""

func componentPropertyValue(variant: ComponentVariantDefinition;
    name: string): string =
  for prop in variant.properties:
    if prop.name == name:
      return prop.value
  ""

func previewMutationValue(mutation: PreviewVariantMutation;
    sourceValue: string): string =
  for value in mutation.values:
    if value.sourceValue == sourceValue:
      return value.previewValue
  sourceValue

func previewMutationClassValues(mutation: PreviewVariantMutation): seq[string] =
  for value in mutation.values:
    if value.previewValue.len > 0 and value.previewValue notin result:
      result.add value.previewValue

proc componentPreviewVariantScript(vm: EditorVM;
    preview: ProjectPreview): string =
  if preview.variantMutations.len == 0:
    return ""
  let story = vm.selectedStory.val
  let variants = vm.componentVariantsForStory(story)
  if variants.len == 0:
    return ""
  let variant = vm.selectedComponentVariant(variants)
  for mutation in preview.variantMutations:
    if mutation.component != variant.component:
      continue
    if mutation.variantKey.len > 0 and
        mutation.variantKey != variant.variantKey:
      continue
    if mutation.selector.len == 0 or mutation.property.len == 0:
      continue
    let sourceValue = variant.componentPropertyValue(mutation.property)
    if sourceValue.len == 0:
      continue
    let previewValue = mutation.previewMutationValue(sourceValue)
    result.add "var node = doc.querySelector(" & mutation.selector.jsLiteral &
      ");\n"
    result.add "if (node) {\n"
    case mutation.kind
    of pvmkClassToken:
      if mutation.classPrefix.len == 0:
        result.add "}\n"
        continue
      for classValue in mutation.previewMutationClassValues():
        result.add "  node.classList.remove(" &
          (mutation.classPrefix & classValue).jsLiteral & ");\n"
      result.add "  node.classList.add(" &
        (mutation.classPrefix & previewValue).jsLiteral & ");\n"
    of pvmkAttribute:
      if mutation.attributeName.len == 0:
        result.add "}\n"
        continue
      result.add "  node.setAttribute(" & mutation.attributeName.jsLiteral &
        ", " & previewValue.jsLiteral & ");\n"
    of pvmkTextContent:
      result.add "  node.textContent = " & previewValue.jsLiteral & ";\n"
    result.add "}\n"

func componentPropertyMutationsForProp(
    mutations: seq[PreviewVariantMutation];
    component, variantKey, propName: string): seq[PreviewVariantMutation] =
  for m in mutations:
    if m.component != component:
      continue
    if m.variantKey.len > 0 and m.variantKey != variantKey:
      continue
    if m.property != propName:
      continue
    if m.selector.len == 0:
      continue
    result.add m

func componentPropertyMutationsJsLiteral(
    mutations: seq[PreviewVariantMutation]): string =
  ## Serialize the property's preview mutations as a JSON literal so the live
  ## preview JS handler can apply them to the iframe without going through the
  ## reactive signal store.
  result = "["
  for i, m in mutations:
    if i > 0: result.add ","
    result.add "{\"selector\":" & m.selector.jsLiteral
    result.add ",\"kind\":" & $m.kind.ord
    result.add ",\"attributeName\":" & m.attributeName.jsLiteral
    result.add ",\"classPrefix\":" & m.classPrefix.jsLiteral
    result.add ",\"values\":["
    for j, v in m.values:
      if j > 0: result.add ","
      result.add "{\"sourceValue\":" & v.sourceValue.jsLiteral
      result.add ",\"previewValue\":" & v.previewValue.jsLiteral & "}"
    result.add "]}"
  result.add "]"

proc attachComponentPropertyLivePreview[R, E](r: R; inputNode, frame: E;
    mutationsJson: string) =
  ## Mirror what variantScript does on commit, but without committing: on each
  ## `input` event, apply the matching preview mutations directly to the iframe
  ## DOM. This lets the user see live changes while typing without triggering
  ## a reactive rebuild that would steal focus from the input.
  when isDomViewHost(E):
    {.emit: ["""
      (function () {
        const input = """, inputNode, """;
        const frame = """, frame, """;
        const toJsString = (raw) => Array.isArray(raw)
          ? String.fromCharCode.apply(null, raw)
          : String(raw || '');
        const json = toJsString(""", mutationsJson, """);
        if (!input || !frame) return;
        if (input.__isonimComponentPropertyLivePreviewInstalled) return;
        input.__isonimComponentPropertyLivePreviewInstalled = true;
        let mutations;
        try { mutations = JSON.parse(json); } catch (_) { mutations = []; }
        if (!Array.isArray(mutations) || mutations.length === 0) return;
        input.addEventListener('input', () => {
          try {
            const doc = frame.contentDocument;
            if (!doc) return;
            const value = input.value || '';
            for (const m of mutations) {
              const node = doc.querySelector(m.selector);
              if (!node) continue;
              let previewValue = value;
              for (const v of m.values) {
                if (v.sourceValue === value) {
                  previewValue = v.previewValue;
                  break;
                }
              }
              if (m.kind === 0) {
                if (!m.classPrefix) continue;
                for (const v of m.values) {
                  if (v.previewValue) {
                    node.classList.remove(m.classPrefix + v.previewValue);
                  }
                }
                if (previewValue) {
                  node.classList.add(m.classPrefix + previewValue);
                }
              } else if (m.kind === 1) {
                if (m.attributeName) {
                  node.setAttribute(m.attributeName, previewValue);
                }
              } else if (m.kind === 2) {
                node.textContent = previewValue;
              }
            }
          } catch (_) {}
        });
      })();
    """].}
  else:
    discard r
    discard inputNode
    discard frame
    discard mutationsJson

proc renderComponentPropertyInput[R, E](r: R; vm: EditorVM; frame: E;
    variant: ComponentVariantDefinition;
    prop: ComponentPropertyDefinition;
    previewMutations: seq[PreviewVariantMutation]): E =
  let component = variant.component
  let variantKey = variant.variantKey
  let propName = prop.name
  let propOptions = componentPropertyOptions(prop)
  proc choosePropertyOption(nextValue: string): proc() =
    let capturedValue = nextValue
    result = proc() =
      discard vm.editComponentProperty(component, variantKey, propName,
        capturedValue, cpemManual)
  if propOptions.len > 0:
    var choices: seq[CompactChoiceOption] = @[]
    for option in propOptions:
      # Shown in plain words (a platform by its backend's display name);
      # the stored value chosen stays `option`.
      let optionLabel = componentPropertyOptionLabel(prop.kind, option)
      choices.add CompactChoiceOption(
        label: optionLabel,
        shortLabel: optionLabel,
        ariaLabel: "Apply component property " & propName & " option " &
          optionLabel,
        selected: option == prop.value,
        enabled: true,
        onChoose: choosePropertyOption(option))
    let choiceRow = renderCompactChoiceRow[R, E](r, prop.name,
      "Choose component property " & prop.name, choices, visibleLimit = 3,
      labelWidth = "82px", minHeight = "30px")
    result = choiceRow.root
    r.setAttribute(result, "data-component-property-control", prop.name)
    r.setAttribute(result, "data-component-property-options", $propOptions.len)
    r.setAttribute(result, "title",
      componentPropertyKindLabel(prop.kind) & ". " & prop.documentation & " " &
        prop.usageGuidance)
    return

  var inputNode: E
  var cycleNode: E
  let commit = proc() =
    discard vm.editComponentProperty(component, variantKey, propName,
      r.inputValue(inputNode), cpemManual)
  let cycle = proc() =
    let next = nextOption(propOptions, r.inputValue(inputNode))
    r.setInputValue(inputNode, next)
    discard vm.editComponentProperty(component, variantKey, propName, next,
      cpemManual)
  result = ui(r):
    tdiv(display = "grid",
          grid_template_columns = "82px minmax(0, 1fr) 30px",
          align_items = "center", gap = "6px",
          min_height = "30px", max_width = "100%",
          overflow = "hidden"):
      label(font_size = "10px", color = textMuted,
            white_space = "nowrap", overflow = "hidden",
            text_overflow = "ellipsis"):
        text prop.name
      input(ref = inputNode,
            class = "editor-input",
            height = "24px",
            background_color = bgSurface,
            border = "1px solid " & border,
            border_radius = "4px",
            padding = "0 6px",
            font_size = "11px",
            color = textPrimary,
            outline = "none",
            min_width = "0",
            onchange = commit,
            onblur = commit)
      tdiv(ref = cycleNode, role = "button", tabindex = "0",
            height = "23px",
            display = "flex", align_items = "center",
            justify_content = "center",
            border = "1px solid " & border,
            border_radius = "4px",
            background_color = bgSurface,
            color = textMuted, font_size = "10px",
            cursor = "pointer"):
        text ">"
  r.setInputValue(inputNode, prop.value)
  r.setAttribute(inputNode, "aria-label", "Edit component property " & prop.name)
  r.setAttribute(inputNode, "data-component-property-control", prop.name)
  r.setAttribute(cycleNode, "aria-label", "Cycle component property " & prop.name)
  r.setAttribute(cycleNode, "title",
    componentPropertyKindLabel(prop.kind) & ". " & prop.documentation & " " &
      prop.usageGuidance)
  let propMutations = componentPropertyMutationsForProp(previewMutations,
    component, variantKey, propName)
  if propMutations.len > 0:
    r.attachComponentPropertyLivePreview(inputNode, frame,
      componentPropertyMutationsJsLiteral(propMutations))
  r.addEventListener(cycleNode, "click", cycle)
  r.addEventListener(cycleNode, "keydown", cycle)

proc renderComponentStateButton[R, E](r: R; vm: EditorVM;
    variant: ComponentVariantDefinition;
    state: ComponentStateControl): E =
  let component = variant.component
  let variantKey = variant.variantKey
  let stateKey = state.key
  let stateOptions = state.options
  let currentValue = state.value
  proc chooseStateOption(nextValue: string): proc() =
    let capturedValue = nextValue
    result = proc() =
      discard vm.editComponentStateControl(component, variantKey, stateKey,
        capturedValue, cpemManual)
  if stateOptions.len > 0:
    var choices: seq[CompactChoiceOption] = @[]
    for option in stateOptions:
      choices.add CompactChoiceOption(
        label: option,
        shortLabel: option,
        ariaLabel: "Apply component state " & state.key & " option " & option,
        selected: option == currentValue,
        enabled: true,
        onChoose: chooseStateOption(option))
    let choiceRow = renderCompactChoiceRow[R, E](r, state.label,
      "Choose component state " & state.key, choices, visibleLimit = 2,
      labelWidth = "64px", minHeight = "26px")
    result = choiceRow.root
    r.setAttribute(result, "data-component-state-control", state.key)
    r.setAttribute(result, "title",
      componentStateKindLabel(state.kind) & " state routed through schema " &
        state.schemaKey)
    return

  let activate = proc() =
    let next = nextOption(stateOptions, currentValue)
    discard vm.editComponentStateControl(component, variantKey, stateKey, next,
      cpemManual)
  result = ui(r):
    tdiv(role = "button", tabindex = "0",
          min_height = "24px",
          padding = "4px 7px",
          border = "1px solid " & border,
          border_radius = "4px",
          background_color = (if currentValue in ["true", "success", "error"]:
      bgSurface else: bgCard),
          color = textSecondary,
          font_size = "10px",
          cursor = "pointer",
          overflow = "hidden",
          white_space = "nowrap",
          text_overflow = "ellipsis"):
      text (state.label & ": " & state.value)
  r.setAttribute(result, "aria-label", "Set component state " & state.key)
  r.setAttribute(result, "data-component-state-control", state.key)
  r.setAttribute(result, "title",
    componentStateKindLabel(state.kind) & " state routed through schema " &
      state.schemaKey)
  r.addEventListener(result, "click", activate)
  r.addEventListener(result, "keydown", activate)

proc renderCreateStateStoryButton[R, E](r: R; vm: EditorVM;
    cell: ComponentVariantMatrixCell): E =
  let component = cell.component
  let variantKey = cell.variantKey
  let stateKey = cell.stateKey
  let create = proc() =
    discard vm.createStoryForComponentState(component, variantKey, stateKey)
  result = ui(r):
    tdiv(role = "button", tabindex = "0",
          margin_top = "5px",
          padding = "3px 6px",
          border_radius = "4px",
          background_color = accent,
          color = "var(--isonim-accent-on, #FFFFFF)",
          font_size = "10px",
          cursor = "pointer"):
      text "Create story"
  r.setAttribute(result, "aria-label", "Create story for " & component & " " &
    stateKey & " state")
  r.setAttribute(result, "data-create-state-story", cell.createStoryCommand)
  r.addEventListener(result, "click", create)
  r.addEventListener(result, "keydown", create)

proc renderComponentEditRefusal[R, E](r: R; vm: EditorVM;
    shownComponent: Signal[string]): E =
  ## Why the last component commit was refused, where it was made: beside
  ## the property and state controls it came from (editor spec "Saving": a
  ## refusal the editor can know at the act is made at the act, "with the
  ## reason where it was made"). A refused commit -- a property or state
  ## choice, or Create story -- changes nothing, so without this line the
  ## user saw nothing happen and was not told why. It shows the refusals of
  ## the component the panel shows (`shownComponent`), and is hidden when
  ## there are none. The full text is in `title` too, as the status bar's
  ## refusal carries it.
  result = ui(r):
    tdiv(role = "alert",
          `data-component-edit-refusal` = "true",
          display = "none",
          padding = "8px 10px",
          border = "1px solid " & red,
          border_radius = "6px",
          background_color = bgCard,
          color = red,
          font_size = "11px",
          line_height = "1.4"):
      text ""
  let node = result
  createRenderEffect proc() =
    let component = shownComponent.val
    var messages: seq[string]
    for diagnostic in vm.variants.diagnostics.val:
      if diagnostic.message.len > 0 and
          (diagnostic.component.len == 0 or diagnostic.component == component):
        messages.add diagnostic.message
    let message = messages.join(" ")
    r.setTextContent(node, message)
    r.setAttribute(node, "title", message)
    r.setStyle(node, "display", if message.len > 0: "block" else: "none")

proc populateComponentPropertyPanel[R, E](r: R; vm: EditorVM; panel, frame: E;
    previewMutations: seq[PreviewVariantMutation];
    refusal: E; shownComponent: Signal[string]) =
  r.clearChildren(panel)
  let story = vm.selectedStory.val
  if story.kind notin {skComponent, skPattern}:
    r.setStyle(panel, "display", "none")
    return
  let variants = vm.componentVariantsForStory(story)
  if variants.len == 0:
    r.setStyle(panel, "display", "none")
    return
  let variant = vm.selectedComponentVariant(variants)
  let componentKey = variant.component
  shownComponent.val = componentKey
  let coverage = vm.stateCoverageDiagnostics(componentKey)
  let pendingCount = vm.inspector.pendingSourceEdits.val.len
  vm.variants.stateDiagnostics.val = coverage
  r.setStyle(panel, "display", "flex")

  let header = ui(r):
    tdiv(display = "flex", justify_content = "space-between",
          align_items = "baseline", gap = "12px",
          margin_top = "16px", padding_bottom = "8px",
          border_bottom = "1px solid " & borderFaint):
      tdiv(display = "flex", flex_direction = "column", gap = "4px"):
        span(font_size = "15px", font_weight = "700", color = textPrimary,
              letter_spacing = "-0.005em"):
          text "Component properties"
        # v4: bump caption from textMuted to textSecondary so the row reads
        # at a glance; reviewers flagged the previous tone as "near-illegible".
        span(font_size = "11px", color = textSecondary, line_height = "1.4"):
          text ("Schema-backed controls for " & variant.component & " / " &
            variant.variantKey)
      tdiv(display = "flex", align_items = "center", gap = "6px"):
        span(font_size = "10px", color = textDim):
          text ($coverage.len & " diagnostics")
        span(font_size = "10px", color = textDim):
          text ($pendingCount & " component plan(s) staged")
        # No Save or Revert control: a property choice is written
        # automatically (editor spec "Saving"); Mod+Z takes it back.
  r.appendChild(panel, header)
  # Kept across rebuilds of the panel, with its own effect: a refused commit
  # changes nothing the panel reads, so the panel is not rebuilt for it.
  r.appendChild(panel, refusal)

  # Property cards: show the first 3 by default; gate the rest behind a
  # native <details> disclosure so the panel stays compact.
  let visiblePropCount = min(3, variant.properties.len)
  let props = ui(r):
    tdiv(display = "grid",
          grid_template_columns = "repeat(auto-fit, minmax(230px, 1fr))",
          gap = "8px")
  for i in 0 ..< visiblePropCount:
    let prop = variant.properties[i]
    let row = ui(r):
      tdiv(display = "flex", flex_direction = "column", gap = "4px",
            padding = "8px",
            border = "1px solid " & borderFaint,
            border_radius = "6px",
            background_color = bgCard,
            min_width = "0"):
        discard
    r.appendChild(row, renderComponentPropertyInput[R, E](r, vm, frame,
      variant, prop, previewMutations))
    # v4: split the kind tag from the usage guidance into two visually
    # distinct spans so the kind reads as a tag (uppercase, accent-on-muted)
    # and the body reads as a sentence. The previous "Boolean - usage..."
    # single-line span concatenated visually with the input above it
    # ("valueBoolean", "displaytype") — reviewers consistently flagged this.
    let guidance = ui(r):
      tdiv(display = "flex", flex_direction = "column", gap = "2px",
            margin_top = "2px"):
        span(font_size = "9px", font_weight = "700",
              letter_spacing = "0.5px",
              text_transform = "uppercase",
              color = textMuted):
          text componentPropertyKindLabel(prop.kind)
        span(font_size = "10px", color = textDim, line_height = "1.35"):
          text prop.usageGuidance
    r.appendChild(row, guidance)
    r.appendChild(props, row)
  r.appendChild(panel, props)

  if variant.properties.len > visiblePropCount:
    let hiddenCount = variant.properties.len - visiblePropCount
    let disclosure = ui(r):
      details()
    let summaryNode = ui(r):
      summary(list_style = "none", cursor = "pointer",
            padding = "6px 10px", border_radius = "6px",
            background_color = bgCard,
            border = "1px solid " & borderFaint,
            font_size = "11px", font_weight = "600",
            color = accent, display = "inline-block",
            margin_top = "2px"):
        text ("Show all variants (+" & $hiddenCount & ")")
    r.appendChild(disclosure, summaryNode)
    let detailsGrid = ui(r):
      tdiv(display = "grid",
            grid_template_columns = "repeat(auto-fit, minmax(230px, 1fr))",
            gap = "8px", margin_top = "8px")
    for i in visiblePropCount ..< variant.properties.len:
      let prop = variant.properties[i]
      let row = ui(r):
        tdiv(display = "flex", flex_direction = "column", gap = "4px",
              padding = "8px",
              border = "1px solid " & borderFaint,
              border_radius = "6px",
              background_color = bgCard,
              min_width = "0"):
          discard
      r.appendChild(row, renderComponentPropertyInput[R, E](r, vm, frame,
        variant, prop, previewMutations))
      # v4: same split as the visible-prop card above.
      let guidance = ui(r):
        tdiv(display = "flex", flex_direction = "column", gap = "2px",
              margin_top = "2px"):
          span(font_size = "9px", font_weight = "700",
                letter_spacing = "0.5px",
                text_transform = "uppercase",
                color = textMuted):
            text componentPropertyKindLabel(prop.kind)
          span(font_size = "10px", color = textDim, line_height = "1.35"):
            text prop.usageGuidance
      r.appendChild(row, guidance)
      r.appendChild(detailsGrid, row)
    r.appendChild(disclosure, detailsGrid)
    r.appendChild(panel, disclosure)

  let states = ui(r):
    tdiv(display = "flex", flex_direction = "column", gap = "7px"):
      span(font_size = "11px", font_weight = "700", color = textSecondary,
            text_transform = "uppercase"):
        text "States"
      tdiv(display = "grid",
            grid_template_columns = "repeat(auto-fit, minmax(112px, 1fr))",
            gap = "6px"):
        discard
  let stateGrid = states
  # v3: cap the visible state grid at four entries; the rest go behind a
  # native disclosure. The story-selected-wide reviewer flagged 13 stacked
  # state rows as "filler" pulling weight from the preview.
  let visibleStateCount = min(4, variant.stateControls.len)
  for i in 0 ..< visibleStateCount:
    let state = variant.stateControls[i]
    r.appendChild(stateGrid, renderComponentStateButton[R, E](r, vm, variant,
      state))
  r.appendChild(panel, states)
  if variant.stateControls.len > visibleStateCount:
    let hiddenStates = variant.stateControls.len - visibleStateCount
    let statesDisclosure = ui(r):
      details()
    let statesSummary = ui(r):
      summary(list_style = "none", cursor = "pointer",
            padding = "6px 10px", border_radius = "6px",
            background_color = bgCard,
            border = "1px solid " & borderFaint,
            font_size = "11px", font_weight = "600",
            color = accent, display = "inline-block",
            margin_top = "2px"):
        text ("Show all states (+" & $hiddenStates & ")")
    r.appendChild(statesDisclosure, statesSummary)
    let hiddenStateGrid = ui(r):
      tdiv(display = "grid",
            grid_template_columns = "repeat(auto-fit, minmax(112px, 1fr))",
            gap = "6px", margin_top = "8px")
    for i in visibleStateCount ..< variant.stateControls.len:
      let state = variant.stateControls[i]
      r.appendChild(hiddenStateGrid, renderComponentStateButton[R, E](r, vm,
        variant, state))
    r.appendChild(statesDisclosure, hiddenStateGrid)
    r.appendChild(panel, statesDisclosure)

  let matrix = ui(r):
    tdiv(display = "flex", flex_direction = "column", gap = "7px"):
      span(font_size = "11px", font_weight = "700", color = textSecondary,
            text_transform = "uppercase"):
        text "Variant matrix"
      tdiv(display = "grid",
            grid_template_columns = "repeat(auto-fit, minmax(132px, 1fr))",
            gap = "6px"):
        discard
  r.setAttribute(matrix, "data-component-variant-matrix", "true")
  let matrixCells = variantMatrixPreviews(vm, componentKey)
  for matrixCell in matrixCells:
    let cell = matrixCell
    let cellNode = ui(r):
      tdiv(padding = "7px",
            border = "1px solid " & (if cell.covered: borderFaint else: red),
            border_radius = "6px",
            background_color = bgCard,
            min_height = "58px",
            display = "flex", flex_direction = "column",
            justify_content = "space-between",
            gap = "4px"):
        span(font_size = "10px", color = textSecondary,
              white_space = "nowrap", overflow = "hidden",
              text_overflow = "ellipsis"):
          text cell.label
        span(font_size = "10px", color = (if cell.covered: green else: red)):
          text (if cell.covered: "covered" else: "missing story")
    r.setAttribute(cellNode, "data-component-variant-matrix-cell",
      cell.variantKey & ":" & cell.stateKey)
    if not cell.covered:
      r.appendChild(cellNode, renderCreateStateStoryButton[R, E](r, vm, cell))
    r.appendChild(matrix, cellNode)
  r.appendChild(panel, matrix)

  if coverage.len > 0:
    let diagnostics = ui(r):
      tdiv(display = "flex", flex_direction = "column", gap = "5px",
            padding = "8px",
            border = "1px solid " & borderFaint,
            border_radius = "6px",
            background_color = bgCard):
        span(font_size = "11px", font_weight = "700", color = textSecondary):
          text "State coverage diagnostics"
    for coverageDiagnostic in coverage[0 .. min(coverage.high, 3)]:
      let diagnostic = coverageDiagnostic
      let item = ui(r):
        span(font_size = "10px", color = textMuted, line_height = "1.35"):
          text (diagnostic.message & " " & diagnostic.suggestion)
      r.appendChild(diagnostics, item)
    r.appendChild(panel, diagnostics)

proc renderComponentDetail*[R, E](r: R; vm: EditorVM): E =
  ## M-EVP-6: per-view inner toolbar (breadcrumb + Edit/Code buttons)
  ## removed. The canonical chrome bar lives in `renderPreviewChromeBar`
  ## above the view stack; the component detail body starts directly at
  ## the scrollable content area.
  let page = ui(r):
    tdiv(class = "editor-preview",
          `data-component-detail` = "true",
          flex = "1", display = "flex", flex_direction = "column",
          min_width = "0", height = "100%",
          background_color = bgBase, overflow_y = "auto")

  # Scrollable content
  let content = ui(r):
    tdiv(padding = "24px 32px", display = "flex",
          flex_direction = "column", gap = "24px")

  var projectSection: E
  var projectName: E
  var projectDescription: E
  var projectFrame: E
  # M-EVP-13: canvas + overlay DOM is now produced by `renderCanvasMount`
  # (shared with page_preview.nim and foundations_page.nim). The helper
  # returns refs to the canvas, overlay layer, and the M-EVP-10 / -12
  # affordance children. Component-detail keeps the iframe + canvas-row
  # layout below and adopts the helper's wrapper as the canvas slot.
  let canvasMnt = renderCanvasMount[R, E](r, "data-component-project-canvas")
  let projectCanvas = canvasMnt.canvas
  let canvasWrapper = canvasMnt.wrapper
  let canvasOverlay = canvasMnt.overlay
  let breadcrumb = canvasMnt.breadcrumb
  let projectPreviewSection = ui(r):
    tdiv(ref = projectSection,
          display = "none", flex_direction = "column",
          border = "1px solid " & border, border_radius = "8px",
          overflow = "hidden"):
      # v3: the card-header (story name + description) was duplicating the
      # page-header breadcrumb above AND the iframe srcdoc's own header.
      # Carry projectName / projectDescription as off-screen ARIA nodes so
      # the createRenderEffect chain below keeps working without painting
      # the duplicate row.
      tdiv(position = "absolute", left = "-9999px",
            width = "1px", height = "1px", overflow = "hidden"):
        span(ref = projectName, font_size = "0", color = textPrimary):
          text ""
        span(ref = projectDescription, font_size = "0", color = textPrimary):
          text ""
  var previewRow: E
  let previewRowNode = ui(r):
    # M-EVP-13: the row hosting iframe-or-canvas. Setting `align-items:
    # stretch` lets the canvas wrapper fill the full row height once
    # `min-height` is established below; the iframe also continues to
    # auto-grow via its existing __isonimAutoHeightInstalled shim.
    tdiv(ref = previewRow,
          padding = "28px 24px 24px", display = "flex",
          align_items = "stretch",
          justify_content = "center",
          background_color = bgPreview,
          min_height = "480px"):
      iframe(ref = projectFrame,
          title = "Component preview",
          width = "1280",
          height = "1",
          border = "0",
          scrolling = "no",
          `data-component-project-frame` = "true",
          background_color = "#FFFFFF")
  # The detail view's project frame is an EDITING surface, not only a
  # preview, so it needs the same selection bridge the edit view installs.
  #
  # It did not have one, and the asymmetry was invisible from the outside:
  # the Layers panel and the inspector are both live over this frame (the
  # scene-graph reader picks the VISIBLE frame, which in `view=detail` is
  # this one, and a Layers click populates the inspector normally), so the
  # editor looked fully wired while clicking the preview itself did nothing
  # at all. Measured on the grip pilot: 61 Layers rows and 34 property rows
  # over a canvas where no click ever selected anything.
  #
  # `view=detail` is also where selecting a story in the sidebar LANDS, so
  # this was the first thing a user touched.
  r.installPreviewSelectionBridge(projectFrame, vm)
  # Mount the shared canvas+overlay subtree into the preview row.
  r.appendChild(previewRow, canvasWrapper)
  r.appendChild(projectPreviewSection, renderStorySettingsBar[R, E](r, vm))
  r.appendChild(projectPreviewSection, previewRowNode)
  # M-EVP-12 fix-cycle 2: Selection breadcrumb panel — production
  # parity with the iframe path's `#isonim-editor-selection-breadcrumb`,
  # but lifted OUT of the canvas overlay so it can never overlap or be
  # visually trapped inside the selection-outline rectangle. We reuse the
  # helper's breadcrumb element but restyle its outer margin so it stays
  # row-aligned with the rest of the projectPreviewSection's column
  # layout.
  r.setStyle(breadcrumb, "margin", "0 24px 16px 24px")
  r.setStyle(breadcrumb, "max-width", "calc(100% - 64px)")
  r.appendChild(projectPreviewSection, breadcrumb)
  r.appendChild(content, projectPreviewSection)

  var propertyPanel: E
  let componentProperties = ui(r):
    tdiv(ref = propertyPanel,
          class = "component-property-schema-panel",
          display = "none",
          flex_direction = "column",
          gap = "12px",
          padding = "12px",
          border = "1px solid " & border,
          border_radius = "8px",
          background_color = bgSurface)
  r.setAttribute(componentProperties, "aria-label",
    "Component property schema and variant matrix")
  # The component the property panel shows, and the line under its header
  # that says why a commit made there was refused.
  let shownComponent = createSignal("")
  let componentEditRefusal = renderComponentEditRefusal[R, E](r, vm,
    shownComponent)
  r.appendChild(content, componentProperties)

  let genericContent = ui(r):
    tdiv(display = "flex", flex_direction = "column", gap = "24px")
  var renderedVariants = false
  for group in vm.sidebar.groups.val:
    if group.kind == skComponent and not renderedVariants:
      for item in group.items:
        let preview = renderGenericComponentPreview[R, E](r, item.name,
          item.description)
        let section = renderVariantSection[R, E](r, item.name,
          item.description, preview)
        r.appendChild(genericContent, section)
      renderedVariants = true

  if not renderedVariants:
    let preview = renderGenericComponentPreview[R, E](r,
      "Component preview",
      "Select a component story from the workspace sidebar.")
    let section = renderVariantSection[R, E](r,
      "Component preview",
      "Project-owned component state",
      preview)
    r.appendChild(genericContent, section)
  r.appendChild(content, genericContent)

  var lastProjectSrcdoc = ""
  var lastProjectShellKey = ""
  var lastRestoredDetailSelection = ""
  let mountState = newPreviewMountState()
  # The selected element is read in its own effect below rather than in the
  # srcdoc effect, for the reason spelled out in component_edit.nim: this
  # effect builds the project's whole preview document, and on the JS backend
  # a Nim `string` is an array of char codes, so re-running it for a click
  # copied and compared a ~700_000-element array. Same bug, same shape, same
  # fix -- the two views share the document rule via `detailPreviewDocument`,
  # and now they share the dependency rule too.
  let detailSelectedElementId = createMemo(proc(): string =
    vm.inspector.selectedElement.val.id)
  # Bumped when the frame is actually reloaded, so a restore still happens
  # even though the selected id did not change.
  let detailSrcdocGeneration = createSignal(0)
  when isDomViewHost(E):
    let bridgeBinding = newBridgeBinding()
  # projectFrame's view resources are owned by installPreviewSelectionBridge
  # above, in this same owner; a second ownViewResources only re-ran a no-op.
  createRenderEffect proc() =
    let story = vm.selectedStory.val
    let preview = vm.preview.current.val
    let title =
      if story.kind in {skComponent, skPattern, skFoundation, skGuideline} and
          preview.title.len > 0:
        preview.title
      elif story.kind in {skComponent, skPattern, skFoundation, skGuideline} and
          story.group.len > 0 and story.name.len > 0:
        story.group & " / " & story.name
      else:
        "Component preview"
    # M-EVP-1: widen the gate so backend switching also reaches `skGuideline`
    # stories (and any other kind that `viewmodels.viewForStory` routes to
    # `evComponentDetail`). The gate keys off "the project supplied a
    # documentHtml" so any chip click that produces fresh HTML repaints
    # the iframe (Web) or the canvas (non-Web via the launcher).
    let showProject = preview.documentHtml.len > 0 and
      story.kind in {skComponent, skPattern, skGuideline}
    # RS-M11: when the selected backend is non-Web, the canvas takes
    # over from the iframe inside the same `projectSection`. Web keeps
    # the iframe srcdoc path intact (no behavioural change there).
    let useCanvas = showProject and vm.platform.val != pbWeb

    r.setTextContent(projectName,
      if story.kind in {skComponent, skPattern, skGuideline}: story.name else: "")
    let projectDescriptionText =
      if story.kind in {skComponent, skPattern, skGuideline} and
          preview.bodyText.len > 0:
        preview.bodyText
      else:
        "Project-owned component state"
    r.setTextContent(projectDescription, projectDescriptionText)
    # The duplicate painted card header is retired. Keep the real story
    # description attached to the preview's accessible identity instead.
    r.setAttribute(projectFrame, "aria-description", projectDescriptionText)
    r.setAttribute(projectFrame, "title", "Component preview " & title)
    r.setAttribute(projectFrame, "height", "1")
    let reloadGeneration = vm.livePreviewReloadGeneration.val
    let detailActive = vm.activeView.val == evComponentDetail
    var projectSrcdocChanged = false
    if preview.reuseDocumentShell:
      if showProject and vm.platform.val == pbWeb:
        if detailActive:
          let baseDoc = detailPreviewDocument(preview.documentHtml,
            preview.metadata, vm.editMode.val)
          let shellKey = $reloadGeneration & "\n" & baseDoc
          projectSrcdocChanged =
            shellKey.len != lastProjectShellKey.len or shellKey != lastProjectShellKey
          if projectSrcdocChanged:
            let nextProjectSrcdoc = identifiedPreviewDocument(baseDoc, story, reloadGeneration)
            r.setAttribute(projectFrame, "srcdoc",
              requestedPreviewMountDocument(projectFrame, mountState, nextProjectSrcdoc))
            lastProjectShellKey = shellKey
            lastProjectSrcdoc = nextProjectSrcdoc
            detailSrcdocGeneration.update(proc(previous: int): int = previous + 1)
          mountPreviewInto(projectFrame, story, vm.previewMount, mountState,
                           projectSrcdocChanged, proc(): bool =
                             vm.platform.val == pbWeb and vm.activeView.val == evComponentDetail and
                             vm.selectedStory.val == story,
                           generation = reloadGeneration)
        elif lastProjectShellKey.len > 0:
          unmountMountedStory(projectFrame, mountState)
        else:
          mountState.cancelPendingPreviewMount()
      else:
        if vm.platform.val != pbWeb or detailActive:
          if lastProjectSrcdoc.len > 0 or lastProjectShellKey.len > 0:
            r.setAttribute(projectFrame, "srcdoc",
              requestedPreviewMountDocument(projectFrame, mountState, ""))
            lastProjectSrcdoc = ""
            lastProjectShellKey = ""
            detailSrcdocGeneration.update(proc(previous: int): int = previous + 1)
          mountState.cancelPendingPreviewMount()
        elif lastProjectShellKey.len > 0:
          unmountMountedStory(projectFrame, mountState)
        else:
          mountState.cancelPendingPreviewMount()
    else:
      lastProjectShellKey = ""
      # CHRM-M5 Fix B: explicitly gate the iframe-srcdoc path on
      # ``platform == pbWeb``. Pre-CHRM-M5 this branch fired
      # whenever ``not useCanvas`` and ``showProject`` held, which
      # already collapsed to Web in practice (``useCanvas`` is
      # ``showProject and platform != pbWeb``). The explicit gate
      # documents the post-CHRM-M5 invariant that the
      # ``documentHtml`` srcdoc path is Web-only — every non-Web
      # backend uses the canvas live stream above; if the canvas
      # isn't active the section stays hidden via ``showProject``.
      let nextProjectSrcdoc =
        if showProject and vm.platform.val == pbWeb:
          identifiedPreviewDocument(detailPreviewDocument(preview.documentHtml,
            preview.metadata, vm.editMode.val), story, reloadGeneration)
        else:
          ""
      # Length first: `!=` on a Nim string walks two char arrays element by
      # element, and two documents of different length cannot be equal.
      projectSrcdocChanged =
        nextProjectSrcdoc.len != lastProjectSrcdoc.len or
        nextProjectSrcdoc != lastProjectSrcdoc
      if projectSrcdocChanged:
        r.setAttribute(projectFrame, "srcdoc",
          requestedPreviewMountDocument(projectFrame, mountState, nextProjectSrcdoc))
        lastProjectSrcdoc = nextProjectSrcdoc
        # Notify restoration without subscribing this producer to its own
        # output. Reading .val here would rebuild the document/panel again.
        detailSrcdocGeneration.update(proc(previous: int): int = previous + 1)

      # Mount the project's UI, exactly as the edit view does.
      if showProject and vm.platform.val == pbWeb and detailActive:
        mountPreviewInto(projectFrame, story, vm.previewMount, mountState,
                         projectSrcdocChanged, proc(): bool =
                           vm.platform.val == pbWeb and vm.activeView.val == evComponentDetail and
                           vm.selectedStory.val == story)
      else:
        mountState.cancelPendingPreviewMount()
    r.setStyle(projectFrame, "width", "100%")
    r.setStyle(projectFrame, "min-height", "1px")
    r.setStyle(projectFrame, "overflow", "hidden")
    # Re-seed the in-iframe selection after a srcdoc swap. Replacing the
    # srcdoc builds a fresh document, so whatever the bridge had marked is
    # gone; without this the Layers panel keeps showing a selection that the
    # preview no longer draws. Guarded on a CHANGE in either the document or
    # the id so an unrelated re-render does not re-enter the bridge.
    # RS-M11: iframe stays for Web, canvas takes over for non-Web.
    r.setStyle(projectFrame, "display",
               if useCanvas: "none" else: "block")
    # ERV-M1: canvas + overlay visibility (and device-frame chrome) is
    # owned by the shared helper so page_preview.nim /
    # foundations_page.nim use the exact same toggle. The helper sets
    # ``data-canvas-active`` plus the white-card / hairline-border /
    # drop-shadow chrome that mirrors the iframe deviceFrame from
    # page_preview.nim, giving the canvas the same "nice frame" the
    # user reported missing for non-Web backends.
    r.applyCanvasFitStyle(canvasMnt, useCanvas)
    if useCanvas:
      # ERV-M1 fix: size the wrapper explicitly to viewport pixels —
      # matches page_preview's working pattern. The previous
      # content-driven approach left the flex-child wrapper at 0×0
      # because a block-level canvas with explicit pixel CSS dims
      # doesn't drive ``flex: 0 0 auto`` parent's auto-size in this
      # column-stack layout. Canvas CSS dims = intrinsic/dpr =
      # viewport_px under the VRS-M2 DPR contract, so explicit
      # viewport-px wrapper sizing snaps the canvas flush with no
      # letterbox.
      let vp = vm.viewport.val
      let radius =
        case vp.kind
        of pvkDesktop, pvkLaptop, pvkWide, pvkUltrawide,
            pvkTui80x24, pvkTui120x40: "8px"
        else: "18px"
      if vp.isCells:
        r.setStyle(canvasWrapper, "width", "100%")
        r.setStyle(canvasWrapper, "height", "100%")
        r.setStyle(canvasWrapper, "min-width", "320px")
        r.setStyle(canvasWrapper, "min-height", "320px")
        r.setStyle(canvasWrapper, "flex", "1 1 auto")
        r.setStyle(canvasWrapper, "border-radius", "8px")
      else:
        let vw = previewViewportWidth(vp)
        let vh = previewViewportHeight(vp)
        r.setStyle(canvasWrapper, "width", $vw & "px")
        r.setStyle(canvasWrapper, "height", $vh & "px")
        r.setStyle(canvasWrapper, "min-width", $vw & "px")
        r.setStyle(canvasWrapper, "min-height", $vh & "px")
        r.setStyle(canvasWrapper, "flex", "0 0 auto")
        r.setStyle(canvasWrapper, "border-radius", radius)
    r.setStyle(projectSection, "display", if showProject: "flex" else: "none")
    r.setStyle(genericContent, "display", if showProject: "none" else: "flex")
    r.populateComponentPropertyPanel(vm, propertyPanel, projectFrame,
      preview.variantMutations, componentEditRefusal, shownComponent)

    # RS-M11 Pattern A + M-EVP-13: when the canvas takes over (non-Web
    # backend), open a real WebSocket from the editor bundle to that
    # backend's render-serve launcher. The shared helper handles the
    # attach/detach lifecycle and idempotent backend-change
    # reconciliation; we provide the M-EVP-11 vector-symbol dblclick
    # callback that walks the sidebar for the matching skVectorSymbol
    # story and mirrors the resulting activeView under the
    # `__isonimTestMode === true` gate.
    when isDomViewHost(E):
      let editor = vm
      let onVectorDbl = proc(componentPath: string) =
        var story: StoryRef
        if not editor.findVectorSymbolStoryByComponentPath(
            componentPath, story):
          return
        discard editor.openVectorEditor(story)
        when isDomViewHost(E):
          let activeView = $editor.activeView.val
          let targetPath =
            if editor.vectorEditorTarget.val.isSome:
              componentPath
            else:
              ""
          {.emit: ["""
            try {
              if (window.__isonimTestMode === true) {
                window.__isonimEditorActiveView = """,
                  activeView.cstring, """;
                window.__isonimVectorEditorTarget = """,
                  targetPath.cstring, """;
              }
            } catch (_) {}
          """].}
      bridgeBinding.attachIfNeeded(vm, projectCanvas, useCanvas, onVectorDbl)
      # VRS-M2: fire a resize over the bridge whenever the user's
      # viewport pill changes. Mirrors the page_preview path —
      # ``publishResize`` short-circuits on Web and on TUI's cell
      # path; otherwise it routes through the installed publisher
      # closure into the launcher's resizingSink.
      if useCanvas and vm.streamingPreview != nil:
        let vp = vm.viewport.val
        publishResize(vm.streamingPreview,
                      previewViewportWidth(vp),
                      previewViewportHeight(vp))

    when isDomViewHost(E):
      if detailActive:
        let frame = projectFrame
        let variantScript = vm.componentPreviewVariantScript(preview)
        {.emit: ["""
          (function (frame, sourceRaw) {
            const source = Array.isArray(sourceRaw)
              ? String.fromCharCode.apply(null, sourceRaw)
              : String(sourceRaw || '');
            if (!frame) return;
            const apply = () => {
              if (!source) return;
              try {
                const doc = frame.contentDocument;
                if (!doc) return;
                Function('doc', source)(doc);
              } catch (_) {
                // Preview variant metadata is best-effort; broken consumer
                // selectors must not break the editor shell.
              }
            };
            frame.__isonimApplyPreviewVariants = apply;
            if (!frame.__isonimPreviewVariantListenerInstalled) {
              frame.__isonimPreviewVariantListenerInstalled = true;
              frame.addEventListener('load', () => {
                if (frame.__isonimApplyPreviewVariants) {
                  frame.__isonimApplyPreviewVariants();
                }
              });
            }
            globalThis.__isonimFrameView(frame, apply);
          })(""", frame, ", ", variantScript, """);
        """].}
        {.emit: ["""
          const frame = """, frame,
            """;
          if (frame && !frame.__isonimAutoHeightInstalled) {
            frame.__isonimAutoHeightInstalled = true;
            frame.style.overflow = 'hidden';
            frame.setAttribute('scrolling', 'no');
            // One observer, on the body of the document that is loaded now.
            // Loading another document and closing the view both end it.
            let heightObserver = null, observedDoc = null;
            const stopObserving = () => {
              if (heightObserver) heightObserver.disconnect();
              heightObserver = observedDoc = null;
            };
            globalThis.__isonimViewCleanup(frame, stopObserving);
            const resizeFrame = () => {
              // A load can still arrive after the view was closed.
              if (frame.__isonimViewDisposed) return;
              try {
                const doc = frame.contentDocument;
                if (doc !== observedDoc) stopObserving();
                if (!doc) return;
                const body = doc.body;
                const html = doc.documentElement;
                if (!body || !html) return;
                body.style.overflow = 'hidden';
                html.style.overflow = 'hidden';
                const height = Math.max(
                  body.scrollHeight, body.offsetHeight,
                  html.clientHeight, html.scrollHeight, html.offsetHeight
                );
                if (height > 0) {
                  frame.style.height = `${height}px`;
                  frame.setAttribute('height', String(height));
                }
                if (typeof ResizeObserver !== 'undefined' && !heightObserver) {
                  heightObserver = new ResizeObserver(() => {
                    try {
                      const b = doc.body;
                      const h = doc.documentElement;
                      if (!b || !h) return;
                      const nextH = Math.max(
                        b.scrollHeight, b.offsetHeight,
                        h.scrollHeight, h.offsetHeight
                      );
                      if (nextH > 0 && `${nextH}px` !== frame.style.height) {
                        frame.style.height = `${nextH}px`;
                        frame.setAttribute('height', String(nextH));
                      }
                    } catch (_) {}
                  });
                  heightObserver.observe(body);
                  observedDoc = doc;
                }
              } catch (_) {
                // Cross-origin frames keep their declared height.
              }
            };
            frame.__isonimResizeDetailFrame = resizeFrame;
            frame.addEventListener('load', resizeFrame);
            globalThis.__isonimFrameView(frame, resizeFrame);
          } else if (frame && frame.__isonimResizeDetailFrame) {
            globalThis.__isonimFrameView(frame, frame.__isonimResizeDetailFrame);
          }
        """].}

  # M-EVP-10 + M-EVP-13: overlay render-effect — hover label,
  # selection outline, breadcrumb, and (in emEdit) the 8 handles. The
  # implementation lives in the shared `canvas_mount` helper so
  # page_preview.nim / foundations_page.nim get the same overlay
  # behaviour without copy-pasting.
  # Selection restore, split out of the srcdoc effect above: reads a string
  # memo and an int, so a click no longer rebuilds the preview document.
  createRenderEffect proc() =
    let detailSelectedId = detailSelectedElementId.val
    let generation = detailSrcdocGeneration.val
    let stamp = detailSelectedId & "@" & $generation
    # Active view only; see the note on the mount above.
    if vm.activeView.val == evComponentDetail and
        detailSelectedId.len > 0 and stamp != lastRestoredDetailSelection:
      lastRestoredDetailSelection = stamp
      r.restorePreviewSelection(projectFrame, detailSelectedId, proc(): bool =
        vm.activeView.val == evComponentDetail and
          detailSelectedElementId.val == detailSelectedId and
          detailSrcdocGeneration.val == generation)
    elif vm.activeView.val != evComponentDetail or detailSelectedId.len == 0:
      lastRestoredDetailSelection = ""
      r.restorePreviewSelection(projectFrame, "", proc(): bool = false)

  bindCanvasOverlayEffect(r, vm, canvasMnt)

  # === Props / API Table ===
  let propsLabel = sectionLabel[R, E](r, "PROPERTIES")
  r.appendChild(content, propsLabel)

  let propsTable = ui(r):
    tdiv(background_color = bgCard, border = "1px solid " & border,
          border_radius = "8px", overflow = "hidden"):
      tdiv(display = "flex", padding = "8px 16px",
            background_color = bgSurface,
            border_bottom = "1px solid " & border):
        span(width = "120px", font_size = "10px", font_weight = "600",
              color = textSecondary):
          text "Name"
        span(width = "100px", font_size = "10px", font_weight = "600",
              color = textSecondary):
          text "Type"
        span(width = "80px", font_size = "10px", font_weight = "600",
              color = textSecondary):
          text "Default"
        span(flex = "1", font_size = "10px", font_weight = "600",
              color = textSecondary):
          text "Description"
  r.appendChild(content, propsTable)

  let propDefs = @[
    ("name", "string", "\"\"", "Destination display name"),
    ("country", "string", "\"\"", "Country name"),
    ("tagline", "string", "\"\"", "Short description shown below name"),
    ("rating", "float", "0.0", "Star rating (0.0 - 5.0)"),
    ("reviewCount", "int", "0", "Number of user reviews"),
    ("pricePerNight", "int", "0", "Average price per night in USD"),
    ("tags", "seq[string]", "@[]", "Category tags (Beach, Culture, etc.)"),
    ("isSaved", "bool", "false", "Whether user has saved this destination"),
  ]
  for prop in propDefs:
    let n = prop[0]; let t = prop[1]; let d = prop[2]; let desc = prop[3]
    let row = ui(r):
      tdiv(display = "flex", padding = "8px 16px",
            border_bottom = "1px solid " & borderFaint):
        span(width = "120px", font_size = "12px", color = accent,
              font_family = "'JetBrains Mono', monospace"):
          text n
        span(width = "100px", font_size = "11px", color = textMuted,
              font_family = "monospace"):
          text t
        span(width = "80px", font_size = "11px", color = textDim,
              font_family = "monospace"):
          text d
        span(flex = "1", font_size = "11px", color = textSecondary):
          text desc
    r.appendChild(propsTable, row)

  # === Usage Guidelines ===
  let guideLabel = sectionLabel[R, E](r, "USAGE GUIDELINES")
  r.appendChild(content, guideLabel)

  let guidelines = @[
    (true, "Use DestinationCard in a scrollable grid or carousel for discovery"),
    (false, "Use DestinationCard for trip itinerary items — use TripCard instead"),
    (true, "Show the save heart icon on all cards to encourage wishlisting"),
    (false, "Truncate the tagline — let it wrap to 2 lines naturally"),
    (true, "Show tags relevant to the user's search filters"),
    (false, "Show more than 4 tags — it clutters the card"),
  ]
  for guideline in guidelines:
    let isDo = guideline[0]; let gdesc = guideline[1]
    let rule = ui(r):
      tdiv(display = "flex", align_items = "center", gap = "10px",
            padding = "10px 16px", background_color = bgCard,
            border_radius = "6px",
            border_left = (if isDo: "3px solid " & green else: "3px solid " & red)):
        span(font_size = "12px", font_weight = "600",
              color = (if isDo: green else: red),
              display = "inline-flex", align_items = "center", gap = "4px",
              flex_shrink = "0"):
          if isDo:
            r.newCtIconHost(ctUiCheckSm, "14px")
            text "Do"
          else:
            r.newCtIconHost(ctUiCloseSm, "14px")
            text "Don't"
        span(font_size = "12px", color = textSecondary):
          text gdesc
    r.appendChild(content, rule)

  # === Accessibility ===
  let a11yLabel = sectionLabel[R, E](r, "ACCESSIBILITY")
  r.appendChild(content, a11yLabel)

  let a11yNotes = @[
    ("Keyboard", "Tab focuses the card, Enter opens detail, Space toggles save"),
    ("ARIA", "role=\"article\" with aria-label for destination name and rating"),
    ("Screen Reader", "Announces: name, country, rating, price, saved status"),
    ("Color", "Rating stars use both color and shape; save uses fill and icon change"),
  ]
  for a11yNote in a11yNotes:
    let atopic = a11yNote[0]; let adesc = a11yNote[1]
    let note = ui(r):
      tdiv(display = "flex", align_items = "flex-start", gap = "10px",
            padding = "10px 16px", background_color = bgCard,
            border_radius = "6px"):
        tdiv(padding = "2px 8px", border_radius = "4px",
              background_color = bgSurface, font_size = "10px",
              font_weight = "600", color = textSecondary,
              white_space = "nowrap"):
          text atopic
        span(font_size = "12px", color = textSecondary, line_height = "1.4"):
          text adesc
    r.appendChild(content, note)

  # === Related ===
  let relLabel = sectionLabel[R, E](r, "RELATED")
  r.appendChild(content, relLabel)

  let relGrid = ui(r):
    tdiv(display = "flex", gap = "12px"):
      for rel in ["TripCard", "SearchBar", "FilterChip", "ReviewCard"]:
        tdiv(padding = "10px 16px", background_color = bgCard,
              border = "1px solid " & border, border_radius = "6px",
              cursor = "pointer"):
          span(font_size = "12px", color = accent):
            text rel
  r.appendChild(content, relGrid)

  r.appendChild(page, content)
  page
