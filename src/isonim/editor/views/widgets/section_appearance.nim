## Phase G — Appearance section body widget.
##
## Section catalogue (spec § "Section catalogue"):
##
##   * Opacity — numeric with ``%`` unit, 0-100 range.
##   * Corner radius — numeric with ``px`` unit.
##   * Blend mode — choice (normal / multiply / screen / overlay / …).
##   * Individual corner radii toggle — when on, four numeric inputs.

import std/[options, strutils]

import isonim/core/signals
import isonim/core/computation
import isonim/dsl/ui
import isonim/editor/types
import isonim/editor/numeric_precision
import isonim/editor/numeric_expression
import isonim/editor/viewmodels
import isonim/editor/views/widgets/property_commit
import isonim/editor/views/widgets/property_row
import isonim/editor/views/widgets/section_position

const
  pctUnit = PropertyUnitOption(label: "%", code: "%")
  pxUnit = PropertyUnitOption(label: "px", code: "px")

proc opacityPercent(ratio: float): float =
  ## The percent shown for an authored ratio: the shortest one that converts
  ## back to exactly that ratio (`ratioToPercent`), so `0.07` shows `7` and
  ## `0.0035` shows `0.35`, and re-entering it is not an edit. Distinct
  ## fractions and authored percent literals stay precise.
  ratioToPercent(ratio)

proc mountSectionAppearance*[R, E](r: R; parent: E; vm: EditorVM) =
  let opacity = createSignal(100.0)
  let radius = createSignal(0.0)
  let blend = createSignal("normal")
  let perCorner = createSignal(false)
  let radiusTL = createSignal(0.0)
  let radiusTR = createSignal(0.0)
  let radiusBR = createSignal(0.0)
  let radiusBL = createSignal(0.0)
  let opacityUnit = createSignal(pctUnit)
  let radiusUnit = createSignal(pxUnit)
  let radiusTLUnit = createSignal(pxUnit)
  let radiusTRUnit = createSignal(pxUnit)
  let radiusBRUnit = createSignal(pxUnit)
  let radiusBLUnit = createSignal(pxUnit)

  createRenderEffect proc() =
    let props = vm.inspector.properties.val
    let raw = findPropertyValue(props, "opacity", "1")
    let parsed = parseLeadingFloat(raw, 1.0)
    # ``opacity: 1`` is shown as 100 % on the unit-chip row; we keep the
    # ratio→percentage conversion local to the section so the inspector
    # signal speaks user units.
    opacity.val = if raw.strip().endsWith("%"): parsed else: opacityPercent(parsed)
    # Read the source once; reading the local radius draft here would make
    # this seeding effect overwrite a typed/scrubbed value before submission.
    let authoredRadius = parseLeadingFloat(findPropertyValue(props, "border-radius", "0"), 0.0)
    radius.val = authoredRadius
    blend.val = findPropertyValue(props, "mix-blend-mode", "normal")
    radiusTL.val = parseLeadingFloat(findPropertyValue(props,
      "border-top-left-radius", $authoredRadius), authoredRadius)
    radiusTR.val = parseLeadingFloat(findPropertyValue(props,
      "border-top-right-radius", $authoredRadius), authoredRadius)
    radiusBR.val = parseLeadingFloat(findPropertyValue(props,
      "border-bottom-right-radius", $authoredRadius), authoredRadius)
    radiusBL.val = parseLeadingFloat(findPropertyValue(props,
      "border-bottom-left-radius", $authoredRadius), authoredRadius)

  # The two things Figma puts on one line under Appearance.
  var opacityWiring = vm.inspectorRowWiring("opacity")
  let opacityAuthoredValue = opacityWiring.authoredValue
  opacityWiring.authoredValue = proc(): string =
    let authored = opacityAuthoredValue()
    if authored.len == 0: return ""
    if authored.strip().endsWith("%"): return authored.strip()
    # A value that is not a number (`var(--a)`, `calc(0.5)`) is shown as
    # written, as every numeric row shows one; only a ratio is a percentage.
    if parseNumericDimension(authored.strip()).value.isNone: return authored.strip()
    formatExactNumber(opacityPercent(parseLeadingFloat(authored, 1.0))) & "%"
  discard r.mountPropertyRow(parent,
    propertyRowNumeric(
    name = "Opacity", value = opacity, unit = opacityUnit,
    units = @[pctUnit],
    minValue = some(0.0), maxValue = some(100.0), step = 1.0,
    bindingReactive = vm.inspectorBindingThunk("opacity"),
    onBindRequest = vm.inspectorBindRequestHandler("opacity"),
    onDetachRequest = vm.inspectorDetachRequestHandler("opacity"),
    wiring = opacityWiring))
  discard r.mountPropertyRow(parent,
    propertyRowNumeric(
    name = "Corner radius", value = radius, unit = radiusUnit,
    units = @[pxUnit], minValue = some(0.0),
    bindingReactive = vm.inspectorBindingThunk("border-radius"),
    onBindRequest = vm.inspectorBindRequestHandler("border-radius"),
    onDetachRequest = vm.inspectorDetachRequestHandler("border-radius"),
    wiring = vm.inspectorRowWiring("border-radius")))
  discard r.mountPropertyRow(parent, propertyRowChoice(
    name = "Blend mode", value = blend,
    options = @[
      (label: "Normal", value: "normal"),
      (label: "Multiply", value: "multiply"),
      (label: "Screen", value: "screen"),
      (label: "Overlay", value: "overlay"),
      (label: "Darken", value: "darken"),
      (label: "Lighten", value: "lighten")],
    bindingReactive = vm.inspectorBindingThunk("mix-blend-mode"),
    onBindRequest = vm.inspectorBindRequestHandler("mix-blend-mode"),
    onDetachRequest = vm.inspectorDetachRequestHandler("mix-blend-mode"),
    wiring = vm.inspectorRowWiring("mix-blend-mode")))
  discard r.mountPropertyRow(parent, propertyRowBoolean(
    name = "Per-corner", value = perCorner))

  var perCornerHostEl: E
  let perCornerHost = ui(r):
    tdiv(ref = perCornerHostEl,
         `data-appearance-percorner-host` = "true",
         display = "none", flex_direction = "column")
  r.appendChild(parent, perCornerHost)
  discard r.mountPropertyRow(perCornerHostEl, propertyRowNumeric(
    name = "TL", value = radiusTL, unit = radiusTLUnit, units = @[pxUnit],
    bindingReactive = vm.inspectorBindingThunk("border-top-left-radius"),
    onBindRequest = vm.inspectorBindRequestHandler("border-top-left-radius"),
    onDetachRequest = vm.inspectorDetachRequestHandler("border-top-left-radius"),
    wiring = vm.inspectorRowWiring("border-top-left-radius")))
  discard r.mountPropertyRow(perCornerHostEl, propertyRowNumeric(
    name = "TR", value = radiusTR, unit = radiusTRUnit, units = @[pxUnit],
    bindingReactive = vm.inspectorBindingThunk("border-top-right-radius"),
    onBindRequest = vm.inspectorBindRequestHandler("border-top-right-radius"),
    onDetachRequest = vm.inspectorDetachRequestHandler("border-top-right-radius"),
    wiring = vm.inspectorRowWiring("border-top-right-radius")))
  discard r.mountPropertyRow(perCornerHostEl, propertyRowNumeric(
    name = "BR", value = radiusBR, unit = radiusBRUnit, units = @[pxUnit],
    bindingReactive = vm.inspectorBindingThunk("border-bottom-right-radius"),
    onBindRequest =
      vm.inspectorBindRequestHandler("border-bottom-right-radius"),
    onDetachRequest = vm.inspectorDetachRequestHandler("border-bottom-right-radius"),
    wiring = vm.inspectorRowWiring("border-bottom-right-radius")))
  discard r.mountPropertyRow(perCornerHostEl, propertyRowNumeric(
    name = "BL", value = radiusBL, unit = radiusBLUnit, units = @[pxUnit],
    bindingReactive = vm.inspectorBindingThunk("border-bottom-left-radius"),
    onBindRequest =
      vm.inspectorBindRequestHandler("border-bottom-left-radius"),
    onDetachRequest = vm.inspectorDetachRequestHandler("border-bottom-left-radius"),
    wiring = vm.inspectorRowWiring("border-bottom-left-radius")))
  createRenderEffect proc() =
    r.setStyle(perCornerHostEl, "display",
      if perCorner.val: "flex" else: "none")
