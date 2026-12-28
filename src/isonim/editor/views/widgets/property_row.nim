## Phase D — Property row widget for the Editor sidebar redesign.
##
## Reusable property row that implements the spec's 4-slot pattern:
##
##   ``[label-scrubber]   [value-input + unit-chip]   [bind]   [⫶]``
##
## A single row hosts one of five control kinds (numeric, color,
## choice, text, boolean) plus three optional affordances (scrub-drag
## label, bind chip, more menu). The widget is built bottom-up to fit
## inside a section body — Phase G will sweep the legacy
## ``renderPropertyInput`` callers from ``component_edit.nim`` and
## reuse this widget instead.
##
## Design contract (mirrors the spec in
## ``isonim-specs/isonim-editor.md``
## § "Property row pattern" + § "Editing Controls"):
##
##   * **Label scrubber** is a 80px-wide span. For ``prkNumeric`` it
##     carries ``cursor: col-resize`` and accepts click-drag (mousedown
##     → mousemove → mouseup) that nudges the value by
##     ``numericStep`` per pixel. Shift multiplies the step by 10,
##     Alt divides by 10.
##   * **Value-input + unit-chip** is a flex-1 host. The visual fill
##     and metrics match the Figma reference: ``#1A1B22`` background,
##     4px radius, 4px x 8px padding, 12px font, 26px height.
##     - ``prkNumeric`` — text input + a right-aligned unit chip that
##       cycles available units on click.
##     - ``prkColor`` — 16x16 swatch + hex text input.
##     - ``prkChoice`` — embedded ``mountSegmentedChoice`` widget.
##     - ``prkText`` — plain text input.
##     - ``prkBoolean`` — checkbox toggle.
##   * **Bind affordance** is a 24px-wide ``◇`` button. When
##     ``binding.isSome``, the value-input area renders a "linked
##     chip" placeholder carrying ``data-property-row-linked="true"``
##     so Phase E.2 can upgrade the styling without re-touching this
##     widget.
##   * **More (⫶)** is a 20x20 button that calls ``config.onMore``.
##
## Reactive wiring uses ``createRenderEffect`` and ``setAttribute`` —
## NO ``setStyle`` calls outside reactive effects, NO raw
## ``createElement``. The widget delegates math-expression evaluation
## to ``parseNumericInput`` (``isonim/editor/numeric_expression``, the
## editor's one evaluator, shared with the text commit path) so the user
## can type ``100+50`` and get 150.
##
## Data attributes exposed on the row root (for Phase G / tests):
##
##   * ``data-property-row=<slug>``
##   * ``data-property-row-kind=<numeric|color|choice|text|boolean>``
##   * ``data-property-row-name=<display name>``
##   * ``data-property-row-linked=<true|false>``
##
## Test fixture: ``tests/test_editor_widget_property_row.nim``.

import std/[options, strutils]

import isonim/core/signals
import isonim/core/computation
import isonim/core/owner
import isonim/core/batch
import isonim/dsl/ui
import isonim/editor/types
import isonim/editor/numeric_precision
import isonim/editor/numeric_expression
import isonim/editor/css_value_notes
import isonim/editor/viewmodels
import isonim/editor/views/inspector_text
import isonim/editor/views/choice_row
import isonim/editor/views/ct_icons
import isonim/editor/views/widgets/choice_group
import isonim/editor/views/widgets/property_commit
import isonim/editor/views/widgets/anchored_popover
import isonim/editor/views/widgets/color_popover
import isonim/editor/views/widgets/variable_chip
import isonim/editor/views/widgets/property_actions
import isonim/editor/views/widgets/inspector_search
import isonim/editor/views/widgets/section_raw_css

# The math expression evaluator (``parseNumericInput``, ``evalMathExpr``)
# lives in ``isonim/editor/numeric_expression`` so the text commit path
# (``normalizePrimitiveInputValue``) evaluates typed arithmetic with it too.
export numeric_expression.parseNumericInput, numeric_expression.evalMathExpr,
  numeric_expression.inexactPlaces

# --------------------------------------------------------------------------- #
#  Public types.
# --------------------------------------------------------------------------- #

type
  PropertyRowKind* = enum
    prkNumeric        ## Scrubbable numeric with unit chip.
    prkColor          ## Color swatch + hex input.
    prkChoice         ## One-of-many segmented control.
    prkText           ## Free-form text input.
    prkBoolean        ## Checkbox toggle.

  PropertyUnitOption* = object
    ## A unit option for the numeric input's unit chip. ``label`` is
    ## the human-readable string shown on the chip (e.g. ``"px"``);
    ## ``code`` is the CSS unit token that gets appended to the value
    ## when the input is committed. ``code == ""`` is the ``auto``
    ## sentinel — no unit token gets appended.
    label*: string
    code*: string

  PropertyRowConfig* = object
    ## Discriminated configuration for a single property row. Each
    ## branch carries the reactive signal(s) for that control kind.
    name*: string
    case kind*: PropertyRowKind
    of prkNumeric:
      numericValue*: Signal[float]
      numericUnit*: Signal[PropertyUnitOption]
      availableUnits*: seq[PropertyUnitOption]
      numericMin*: Option[float]
      numericMax*: Option[float]
      numericStep*: float
    of prkColor:
      colorValue*: Signal[string]
      alphaValue*: Signal[float]
    of prkChoice:
      choiceValue*: Signal[string]
      choiceOptions*: seq[tuple[label: string; value: string]]
    of prkText:
      textValue*: Signal[string]
    of prkBoolean:
      booleanValue*: Signal[bool]

    # Optional binding — when set, the value-input slot collapses
    # into a "linked chip" placeholder so Phase E.2's variable picker
    # can find every row that is currently bound to a foundations
    # variable.
    binding*: Option[VariableBinding]

    # Optional REACTIVE binding source (VBIND-M2 hot-swap). When set,
    # the mount ignores the static ``binding`` above and instead reads
    # this closure INSIDE a ``createRenderEffect`` so the value slot
    # re-renders the chip vs. the literal control live whenever the
    # binding changes (a variable is linked/unlinked, or the selection
    # moves to/from a bound element) — without the parent section
    # having to re-mount the row. ``nil`` keeps the legacy static
    # behaviour (built once from ``binding``), so callers that pass
    # neither are byte-unchanged.
    bindingReactive*: proc(): Option[VariableBinding]

    # Callbacks — every callback is allowed to be ``nil``; the mount
    # treats a nil callback as a no-op.
    onChange*: proc()
    onBindRequest*: proc(x, y, w, h: float)
      ## VBIND-M2: fired when the bind affordance (the ``◇`` slot or the
      ## chip chevron) is clicked. The mount measures the affordance's
      ## document rect (``getBoundingClientRect`` + scroll on the JS
      ## side; zeros headless) and passes it so the parent can anchor
      ## the variable picker to this row. Nil is a no-op.
    onMore*: proc()
    onDetachRequest*: proc()
      ## Phase E.2 (2026-05-28): invoked when the linked chip's
      ## detach affordance is clicked. The parent (typically the
      ## inspector section) routes this to
      ## ``vm.detachPropertyBinding(key, detachedValue)``. Nil is a
      ## no-op so the chip still tolerates a missing handler — the
      ## detach affordance stays visible but inert.
    onVariableNameClick*: proc()
      ## Phase E.4 (2026-05-28): invoked when the linked chip's
      ## variable name is clicked. Parents route this to the inline
      ## variable editor (Phase E.4). Nil is a no-op.

    # --- Phase G+1: source-edit writeback ------------------------- #
    #
    # Everything below is optional. A config that leaves these zeroed
    # renders and behaves exactly as it did before Phase G+1 — which
    # is what ``tests/test_editor_widget_property_row.nim`` and any
    # non-inspector caller get. The inspector sections fill them from
    # ``property_commit.inspectorRowWiring``.
    authoredValue*: proc(): string {.closure.}
    numericCssValue*: proc(value: string): string {.closure.}
    numericFormat*: proc(value: float): string {.closure.}
    readOnlyReason*: proc(): string {.closure.}
    logReadOnly*: proc(shown: string) {.closure.}
      ## Told the reason a change was just refused with
      ## (``InspectorRowWiring.logReadOnly``).
    unmeasured*: proc(): string {.closure.}
      ## Why the row's value was not read (``InspectorRowWiring.unmeasured``):
      ## a numeric row then shows nothing rather than a number no one saw.
    cssProperty*: string
      ## The CSS property this row edits (``"padding-top"``,
      ## ``"font-size"``, …). The row had no representation for this
      ## at all: the property name existed only inside the three
      ## strings a section passed to the binding helpers, so the row
      ## could scrub and format a value but could not name what to
      ## commit it as. Empty means "not an inspector row".
    scopeOptions*: proc(): seq[CompactChoiceOption]
      ## Thunk of source-scope chips for the bind/scope slot. The spec
      ## (``isonim-specs/isonim-editor.md`` §"Property row pattern",
      ## ~1010) defines slot 3 as **Bind/scope** — "the source-scope
      ## mini-picker (Local / Shared / Component schema / Theme
      ## token)". Phases D–H shipped the bind half (the ``◇``) and not
      ## the scope half, which is why the sections had nowhere to say
      ## which source an edit should modify. Nil keeps the slot
      ## bind-only.
    sourceScopeChoices*: proc(): seq[SourceScopeChoice]
      ## Available destinations, visible before a scope choice also commits.
    selectedSourceScope*: proc(): Option[SourceScopeChoice]
      ## Read-only metadata from the exact scope that commits this row.
    commitMessage*: Signal[string]
    commitRejected*: Signal[int]
      ## See `InspectorRowWiring.commitRejected`: a refused commit must put
      ## the control back, or the panel keeps showing a value the document
      ## does not have.
      ## Refusal / diagnostic text for the last commit attempt,
      ## rendered inline under the row. Nil means the row has no
      ## message surface — acceptable only for rows that cannot
      ## commit at all.
    onAsyncCommitValue*: proc(value: string; done: proc(ok: bool) {.closure.}) {.closure.}
    onCommitValue*: proc(value: string)
      ## Called with the row's value rendered as the CSS string that
      ## should reach the source-edit pipeline (``"24px"``,
      ## ``"#F8FAFC"``, ``"flex"``, …). Distinct from ``onChange``,
      ## which stays a bare notification so existing callers are
      ## unaffected: both fire, ``onCommitValue`` first.
    clipboard*: Signal[PropertyClipboardEntry]
      ## The editor's property clipboard (see `InspectorRowWiring`). Drives
      ## the row's Copy property / Paste property actions; nil disables them
      ## with a reason.
    resetReason*: proc(): string {.closure.}
      ## Why Reset cannot run now, or "" when it can (see
      ## `InspectorRowWiring.resetReason`). Nil disables Reset with a reason.
    sourceWiring*: InspectorRowWiring
      ## The wiring the fields above were taken from, registered with the
      ## enclosing inspector section while the row is mounted so that the
      ## section's raw CSS commits through this very row
      ## (`section_raw_css.registerSectionCssRow`). Zeroed for a row that is
      ## not wired to the source pipeline.

# --------------------------------------------------------------------------- #
#  Visual contract — pulled from the spec's editing-control reference.
# --------------------------------------------------------------------------- #

const
  # Slot widths.
  # Phase H (2026-05-28): the label scrubber column shrinks from 80px
  # to a tight prefix-letter cell — the Figma reference puts a faded
  # single-letter prefix INSIDE the input (X / Y / W / H / etc.). The
  # outer slot stays present (preserves the
  # ``data-property-row-slot="label-scrubber"`` test contract + the
  # scrub-drag region) but its visual weight drops dramatically: the
  # column is now a 22px-wide gutter that holds the (short) property
  # name in textMuted, and the longer property names just truncate.
  prLabelWidth   = "22px"
  # The label lives INSIDE the field well now, as Figma's does: `X 0`,
  # `W 600`, `Opacity 100%`. The outside gutter it replaced was the source
  # of two problems at once -- it was 22px, too narrow for any real word, so
  # most rows rendered anonymous; and widening it to 88px ate the value
  # column and pushed every segmented control into a popup.
  #
  # A well that carries its own label needs neither.
  prFieldLabelWidth = "auto"
  prBindWidth    = "20px"
  prMoreWidth    = "18px"

  # Row metrics — single dense line, 24px tall to match the Figma
  # reference (was 26px). The wrapper carries a 2px vertical gutter
  # (was 4px) so adjacent rows pack tighter — the reference looks
  # 1.5x denser than the prior Phase D contract.
  prRowMinHeight = "28px"
  prRowGap       = "6px"
  prRowVPad      = "3px"

  # Input visual contract. Phase H: drop the visible border so the
  # input reads as a quiet rounded pill (Figma's pattern); the input
  # gets a subtle hover border via the injected stylesheet so
  # affordance is preserved without a constant 1px line.
  prInputBg      = "var(--isonim-bg-input, #FFFFFF)"
  prInputColor   = "var(--isonim-text-primary, #1D1C1A)"
  prInputBorder  = "1px solid transparent"
  prInputRadius  = "6px"
  prInputPadding = "0 8px"
  prInputHeight  = "28px"
  prInputFont    = "12px"

  # Inline prefix glyph (the "X" / "Y" / "W" / "H" letter sitting
  # inside the input). Faded so the value reads loudest.
  prPrefixColor   = "var(--isonim-text-muted, #6B675F)"
  prPrefixFont    = "11px"
  prPrefixWidth   = "12px"

  # Label scrubber (outer). Phase H: now a thin gutter — the property
  # name is rendered inside the input as a prefix; the outer slot
  # only exists to host the scrub-drag affordance.
  prLabelColor   = "var(--isonim-text-muted, #6B675F)"
  prLabelFont    = "11px"

  # Unit chip. Phase H: dropped background — the chip reads as plain
  # muted text right-aligned inside the input. Figma's pattern.
  # Refusal line. The theme's error colour (light red in Studio Dark,
  # deep red in Warm Light), on design request: amber read as a warning
  # rather than "this change was not made".
  prMessageColor = "var(--isonim-error, #BE302A)"
  prNoteColor    = "var(--isonim-text-muted, #646058)"

  prUnitBg       = "transparent"
  prUnitColor    = "var(--isonim-text-muted, #6B675F)"
  prUnitPadding  = "0 2px"
  prUnitFont     = "11px"
  prUnitRadius   = "0"

  # Bind affordance. Phase H: hidden by default; CSS rule in
  # ``injectEditorStyles`` flips opacity to 1 on row hover/focus.
  prBindColor    = "var(--isonim-text-muted, #6B675F)"
  prBindFont     = "13px"

  # More affordance. Same hover-reveal behaviour.
  prMoreColor    = "var(--isonim-text-muted, #6B675F)"
  prMoreFont     = "13px"

  # Section-search hit (editor spec "Section catalogue": sections with
  # matches "highlight the matched rows"). Accent at low alpha so the row's
  # controls stay readable.
  prSearchMatchBg = "var(--isonim-accent-pill-bg, #FCEEB0)"

  # Swatch.
  prSwatchSize   = "14px"
  prSwatchBorder = "1px solid var(--isonim-border, #E5E0D7)"

# --------------------------------------------------------------------------- #
#  Helpers.
# --------------------------------------------------------------------------- #

proc propertyRowSlug*(name: string): string =
  ## Lowercases and replaces spaces with dashes for the
  ## ``data-property-row`` attribute. Exposed because Phase G tests
  ## want the same slugger when querying for a row by name.
  result = newStringOfCap(name.len)
  for ch in name:
    if ch == ' ': result.add '-'
    else: result.add toLowerAscii(ch)

proc formatExactNumber*(value: float): string =
  ## Roundtrip representation for numeric rows whose precision is authored
  ## data: every significant binary64 digit, spelled the same natively and
  ## under JS (`numberTokenText`).
  numberTokenText(value)

proc formatNumeric(cfg: PropertyRowConfig; value: float): string =
  if cfg.numericFormat != nil: cfg.numericFormat(value) else: formatExactNumber(value)

func scrubSpeed*(dy: float): float =
  ## Figma's four scrub speeds, chosen by how far the pointer has moved
  ## VERTICALLY from where the drag began:
  ##
  ##   near the row   2x     coarse, for getting somewhere
  ##   a little below 1x     the default
  ##   further        1/2    fine
  ##   furthest       1/4    finest
  ##
  ## Vertical distance rather than a modifier because a drag is already
  ## holding the mouse button: the hand is committed, and reaching for a
  ## key mid-drag is the thing this replaces. Documented at
  ## help.figma.com "Adjust alignment, rotation, position and dimensions".
  let d = abs(dy)
  if d < 16.0: 2.0
  elif d < 48.0: 1.0
  elif d < 96.0: 0.5
  else: 0.25

func scrubbedValue*(startValue, dx, dy, step: float; shift, alt: bool;
                    minValue, maxValue: Option[float]): float =
  ## Where a scrub drag has taken the value. Pure, so the arithmetic is
  ## testable without a pointer.
  ##
  ## Right increases and left decreases, which is the direction every
  ## design tool uses and the direction the previous implementation did not
  ## have at all -- it added one step per `mousemove` whichever way the
  ## pointer went.
  var unit = step
  if unit <= 0.0: unit = 1.0
  # Shift is Figma's "big nudge"; Alt is this editor's own fine step, kept
  # because the arrow keys already spell it that way.
  if shift: unit *= 10.0
  if alt: unit /= 10.0
  # Exact to the precision of the start value and of the per-pixel movement
  # (`numeric_precision`): 3px of 0.1 from 1.1 is 1.4, not the binary64 sum.
  let perPixel = unit * scrubSpeed(dy)
  result = steppedNumber(startValue, dx * perPixel, perPixel)
  if minValue.isSome and result < minValue.get: result = minValue.get
  if maxValue.isSome and result > maxValue.get: result = maxValue.get

# --------------------------------------------------------------------------- #
#  PropertyRowConfig constructors — keeps the call sites in
#  ``component_edit.nim`` (Phase G) terse and the unit tests readable.
# --------------------------------------------------------------------------- #

proc propertyRowNumeric*(name: string;
                         value: Signal[float];
                         unit: Signal[PropertyUnitOption];
                         units: seq[PropertyUnitOption] = @[];
                         minValue = none(float);
                         maxValue = none(float);
                         step: float = 1.0;
                         binding = none(VariableBinding);
                         bindingReactive: proc(): Option[VariableBinding] = nil;
                         onChange: proc() = nil;
                         onBindRequest: proc(x, y, w, h: float) = nil;
                         onMore: proc() = nil;
                         onDetachRequest: proc() = nil;
                         onVariableNameClick: proc() = nil;
                         wiring = InspectorRowWiring()): PropertyRowConfig =
  var supportedUnits = units
  if wiring.cssProperty.len > 0:
    var codes = @["px", "em", "rem", "%", "vw", "vh", "ch", "deg", "ms", "s", ""]
    if wiring.numericCssValue != nil:
      codes = @[]
      for option in units: codes.add option.code
    for code in codes:
      if wiring.cssProperty == "opacity" and code != "%": continue
      let displayed = "1" & code
      let raw = if wiring.numericCssValue != nil: wiring.numericCssValue(displayed) else: displayed
      let prop = PropertyInfo(name: wiring.cssProperty, directStyleAllowed: true)
      let parsed = parseCssPropertyValue(wiring.cssProperty, raw)
      if validateCssPropertyValue(prop, PropertyEditRequest(property: wiring.cssProperty,
          newValue: raw, kind: pekCss), parsed).len > 0: continue
      var present = false
      for available in supportedUnits:
        if available.code == code: present = true
      if not present: supportedUnits.add PropertyUnitOption(label: (if code.len == 0: "number" else: code), code: code)
  PropertyRowConfig(
    name: name, kind: prkNumeric,
    numericValue: value, numericUnit: unit, availableUnits: supportedUnits,
    numericMin: minValue, numericMax: maxValue, numericStep: step,
    binding: binding,
    bindingReactive: bindingReactive,
    onChange: onChange, onBindRequest: onBindRequest, onMore: onMore,
    onDetachRequest: onDetachRequest,
    onVariableNameClick: onVariableNameClick,
    numericCssValue: wiring.numericCssValue, numericFormat: wiring.numericFormat,
    cssProperty: wiring.cssProperty, authoredValue: wiring.authoredValue, readOnlyReason: wiring.readOnlyReason,
    logReadOnly: wiring.logReadOnly,
    unmeasured: wiring.unmeasured,
    scopeOptions: wiring.scopeOptions, sourceScopeChoices: wiring.sourceScopeChoices,
    selectedSourceScope: wiring.selectedSourceScope,
    commitMessage: wiring.commitMessage,
    commitRejected: wiring.commitRejected,
    onCommitValue: wiring.commit, onAsyncCommitValue: wiring.commitAsync,
    clipboard: wiring.clipboard, resetReason: wiring.resetReason,
    sourceWiring: wiring)

proc propertyRowColor*(name: string;
                       value: Signal[string];
                       alpha: Signal[float];
                       binding = none(VariableBinding);
                       bindingReactive: proc(): Option[VariableBinding] = nil;
                       onChange: proc() = nil;
                       onBindRequest: proc(x, y, w, h: float) = nil;
                       onMore: proc() = nil;
                       onDetachRequest: proc() = nil;
                       onVariableNameClick: proc() = nil;
                       wiring = InspectorRowWiring()): PropertyRowConfig =
  PropertyRowConfig(
    name: name, kind: prkColor,
    colorValue: value, alphaValue: alpha,
    binding: binding,
    bindingReactive: bindingReactive,
    onChange: onChange, onBindRequest: onBindRequest, onMore: onMore,
    onDetachRequest: onDetachRequest,
    onVariableNameClick: onVariableNameClick,
    cssProperty: wiring.cssProperty, authoredValue: wiring.authoredValue, readOnlyReason: wiring.readOnlyReason,
    logReadOnly: wiring.logReadOnly,
    unmeasured: wiring.unmeasured,
    scopeOptions: wiring.scopeOptions, sourceScopeChoices: wiring.sourceScopeChoices,
    selectedSourceScope: wiring.selectedSourceScope,
    commitMessage: wiring.commitMessage,
    commitRejected: wiring.commitRejected,
    onCommitValue: wiring.commit, onAsyncCommitValue: wiring.commitAsync,
    clipboard: wiring.clipboard, resetReason: wiring.resetReason,
    sourceWiring: wiring)

proc propertyRowChoice*(name: string;
                        value: Signal[string];
                        options: seq[tuple[label: string; value: string]];
                        binding = none(VariableBinding);
                        bindingReactive: proc(): Option[VariableBinding] = nil;
                        onChange: proc() = nil;
                        onBindRequest: proc(x, y, w, h: float) = nil;
                        onMore: proc() = nil;
                        onDetachRequest: proc() = nil;
                        onVariableNameClick: proc() = nil;
                       wiring = InspectorRowWiring()): PropertyRowConfig =
  PropertyRowConfig(
    name: name, kind: prkChoice,
    choiceValue: value, choiceOptions: options,
    binding: binding,
    bindingReactive: bindingReactive,
    onChange: onChange, onBindRequest: onBindRequest, onMore: onMore,
    onDetachRequest: onDetachRequest,
    onVariableNameClick: onVariableNameClick,
    cssProperty: wiring.cssProperty, authoredValue: wiring.authoredValue, readOnlyReason: wiring.readOnlyReason,
    logReadOnly: wiring.logReadOnly,
    unmeasured: wiring.unmeasured,
    scopeOptions: wiring.scopeOptions, sourceScopeChoices: wiring.sourceScopeChoices,
    selectedSourceScope: wiring.selectedSourceScope,
    commitMessage: wiring.commitMessage,
    commitRejected: wiring.commitRejected,
    onCommitValue: wiring.commit, onAsyncCommitValue: wiring.commitAsync,
    clipboard: wiring.clipboard, resetReason: wiring.resetReason,
    sourceWiring: wiring)

proc propertyRowText*(name: string;
                      value: Signal[string];
                      binding = none(VariableBinding);
                      bindingReactive: proc(): Option[VariableBinding] = nil;
                      onChange: proc() = nil;
                      onBindRequest: proc(x, y, w, h: float) = nil;
                      onMore: proc() = nil;
                      onDetachRequest: proc() = nil;
                      onVariableNameClick: proc() = nil;
                      wiring = InspectorRowWiring()): PropertyRowConfig =
  PropertyRowConfig(
    name: name, kind: prkText,
    textValue: value,
    binding: binding,
    bindingReactive: bindingReactive,
    onChange: onChange, onBindRequest: onBindRequest, onMore: onMore,
    onDetachRequest: onDetachRequest,
    onVariableNameClick: onVariableNameClick,
    cssProperty: wiring.cssProperty, authoredValue: wiring.authoredValue, readOnlyReason: wiring.readOnlyReason,
    logReadOnly: wiring.logReadOnly,
    unmeasured: wiring.unmeasured,
    scopeOptions: wiring.scopeOptions, sourceScopeChoices: wiring.sourceScopeChoices,
    selectedSourceScope: wiring.selectedSourceScope,
    commitMessage: wiring.commitMessage,
    commitRejected: wiring.commitRejected,
    onCommitValue: wiring.commit, onAsyncCommitValue: wiring.commitAsync,
    clipboard: wiring.clipboard, resetReason: wiring.resetReason,
    sourceWiring: wiring)

proc propertyRowBoolean*(name: string;
                         value: Signal[bool];
                         binding = none(VariableBinding);
                         bindingReactive: proc(): Option[VariableBinding] = nil;
                         onChange: proc() = nil;
                         onBindRequest: proc(x, y, w, h: float) = nil;
                         onMore: proc() = nil;
                         onDetachRequest: proc() = nil;
                         onVariableNameClick: proc() = nil;
                         wiring = InspectorRowWiring()): PropertyRowConfig =
  PropertyRowConfig(
    name: name, kind: prkBoolean,
    booleanValue: value,
    binding: binding,
    bindingReactive: bindingReactive,
    onChange: onChange, onBindRequest: onBindRequest, onMore: onMore,
    onDetachRequest: onDetachRequest,
    onVariableNameClick: onVariableNameClick,
    cssProperty: wiring.cssProperty, authoredValue: wiring.authoredValue, readOnlyReason: wiring.readOnlyReason,
    logReadOnly: wiring.logReadOnly,
    unmeasured: wiring.unmeasured,
    scopeOptions: wiring.scopeOptions, sourceScopeChoices: wiring.sourceScopeChoices,
    selectedSourceScope: wiring.selectedSourceScope,
    commitMessage: wiring.commitMessage,
    commitRejected: wiring.commitRejected,
    onCommitValue: wiring.commit, onAsyncCommitValue: wiring.commitAsync,
    clipboard: wiring.clipboard, resetReason: wiring.resetReason,
    sourceWiring: wiring)

# --------------------------------------------------------------------------- #
#  Mount.
# --------------------------------------------------------------------------- #

proc kindAttr(kind: PropertyRowKind): string =
  case kind
  of prkNumeric: "numeric"
  of prkColor:   "color"
  of prkChoice:  "choice"
  of prkText:    "text"
  of prkBoolean: "boolean"

proc inlinePrefixGlyph*(name: string): string =
  ## Phase H (2026-05-28): return the short prefix string that sits
  ## INSIDE the input pill — Figma's pattern. Single-letter property
  ## names ("X", "Y", "W", "H") render as-is; short alphabetic names
  ## ("Gap", "Pad", "Opacity") use their first letter; the empty
  ## string disables the prefix entirely (long / non-alphabetic
  ## names just leave the input to host the value uncluttered).
  ##
  ## Exported so per-section tests can assert the same prefix map
  ## without recreating the rules.
  if name.len == 0:
    return ""
  if name.len <= 2:
    return name.toUpperAscii
  # Heuristic: the prefix is the first letter for short, well-known
  # property labels. The dispatch table avoids over-shortening
  # uncommon labels (e.g. "Overflow", "Blend mode") which we leave
  # blank — the value control there is descriptive enough.
  let lower = name.toLowerAscii
  case lower
  of "gap": return "G"
  of "pad top": return "T"
  of "pad right": return "R"
  of "pad bottom": return "B"
  of "pad left": return "L"
  of "rotation": return "\xE2\x86\xBB" # U+21BB CLOCKWISE OPEN CIRCLE ARROW
  # `opacity` and `corner radius` used to return "%" and a half-filled
  # circle. The first put a per-cent sign next to a per-cent unit and the
  # second was unreadable; both now fall through to their names, which the
  # field has room for.
  else:
    return ""

proc currentUnitLabel(config: PropertyRowConfig): string =
  ## Returns the human label of the current unit chip. Defers to
  ## ``availableUnits`` when the signal-carried unit's label is empty
  ## (the caller may seed the signal from a literal string and only
  ## populate ``availableUnits``).
  if config.kind != prkNumeric:
    return ""
  let active = config.numericUnit.val
  if active.label.len > 0: return active.label
  if config.availableUnits.len > 0: return config.availableUnits[0].label
  ""

proc currentUnitCode*(config: PropertyRowConfig): string =
  ## The CSS unit token for the active unit chip — the ``code`` side
  ## of ``PropertyUnitOption``, as opposed to ``currentUnitLabel``'s
  ## display side. ``"deg"`` vs. ``"°"``, and ``""`` for the ``auto``
  ## sentinel. Phase G+1 needs the code: the chip may read ``°`` but
  ## the source-edit pipeline must receive ``deg``.
  if config.kind != prkNumeric:
    return ""
  let active = config.numericUnit.val
  if active.label.len > 0 or active.code.len > 0:
    return active.code
  if config.availableUnits.len > 0: return config.availableUnits[0].code
  ""

proc nextUnit(config: PropertyRowConfig): PropertyUnitOption =
  ## Walks the ``availableUnits`` sequence and returns the unit after
  ## the currently-active one (wraps at the end). Falls back to the
  ## active unit when ``availableUnits`` is empty.
  if config.availableUnits.len == 0:
    return config.numericUnit.val
  let activeCode = config.numericUnit.val.code
  var idx = -1
  for i in 0 ..< config.availableUnits.len:
    if config.availableUnits[i].code == activeCode:
      idx = i
      break
  let nextIdx =
    if idx < 0: 0
    else: (idx + 1) mod config.availableUnits.len
  config.availableUnits[nextIdx]

type
  WrittenNumber = object
    ## How a numeric row spells its value when that is not the formatted
    ## number and the unit chip's code (editor spec "Numeric Inputs": "A
    ## number typed without arithmetic is kept exactly as authored"; "A
    ## typed unit is kept"). The text path writes `+2px`, `1.50px`,
    ## `1e-2px`, `-0px` and `10PX` as typed, and the row writes them the
    ## same way.
    number: string  ## The number as typed or authored, when it is one CSS
                    ## number token typed without arithmetic; else "".
    value: float    ## The value ``number`` spells.
    unit: string    ## The unit as typed or authored (`PX`); else "".
    code: string    ## The unit code ``unit`` spells (`px`).

func sameNumber(a, b: float): bool =
  ## The same value. `-0` and `0` are one value (the row's value signal does
  ## not tell them apart either); their spellings differ, and the spelling
  ## is compared as text where it matters (``writtenNumberText``).
  a == b

proc writtenNumberText(cfg: PropertyRowConfig; written: WrittenNumber;
    value: float): string =
  ## The number a row holding ``value`` writes and shows: as authored while
  ## the value is the one authored, else formatted.
  if written.number.len > 0 and sameNumber(written.value, value): written.number
  else: formatNumeric(cfg, value)

proc writtenUnitText(cfg: PropertyRowConfig; written: WrittenNumber): string =
  ## The unit a row writes: as typed while the chip still holds that unit
  ## (CSS units are ASCII case-insensitive, CSS Values 4 §6), else the
  ## chip's code.
  let code = currentUnitCode(cfg)
  if written.unit.len > 0 and written.code == code: written.unit else: code

proc numericUnitAccepted*(cssProperty, unit: string): bool =
  ## Whether ``cssProperty`` accepts a number in ``unit`` (`1dvh`), by the
  ## validator a text-row or Raw CSS commit uses. For a section that seeds a
  ## numeric row from authored text (Component properties).
  if cssProperty.len == 0: return false
  let raw = "1" & unit
  let prop = PropertyInfo(name: cssProperty, directStyleAllowed: true)
  validateCssPropertyValue(prop, PropertyEditRequest(property: cssProperty,
    newValue: raw, kind: pekCss), parseCssPropertyValue(cssProperty, raw)).len == 0

proc unitAcceptedByProperty(cfg: PropertyRowConfig; unit: string): bool =
  ## Whether the row's property accepts a length of ``unit`` (`1dvh`), by
  ## the same validator as a text-row or Raw CSS commit (editor spec
  ## "Planned interaction parity": every exposed property uses the same
  ## validation for keyboard and pointer input).
  if cfg.cssProperty.len == 0: return false
  let displayed = "1" & unit
  let raw =
    if cfg.numericCssValue != nil: cfg.numericCssValue(displayed) else: displayed
  if raw.len == 0: return false
  let prop = PropertyInfo(name: cfg.cssProperty, directStyleAllowed: true)
  let parsed = parseCssPropertyValue(cfg.cssProperty, raw)
  validateCssPropertyValue(prop, PropertyEditRequest(property: cfg.cssProperty,
    newValue: raw, kind: pekCss), parsed).len == 0

proc typedUnitOption(cfg: PropertyRowConfig; unit: string):
    tuple[ok: bool, option: PropertyUnitOption] =
  ## The chip entry a typed ``unit`` selects. No unit keeps the chip's. A
  ## chip unit is matched in any case (`PX` is `px`). Another unit is
  ## admitted when the property accepts it (`dvh`, `cm`, `pt`): it is shown
  ## on the chip, lower case, without joining the chip's cycle, which keeps
  ## offering only its own units.
  if unit.len == 0: return (true, cfg.numericUnit.val)
  let code = unit.toLowerAscii()
  for option in cfg.availableUnits:
    if option.code.len > 0 and option.code.toLowerAscii() == code:
      return (true, option)
  if unitAcceptedByProperty(cfg, unit):
    return (true, PropertyUnitOption(label: code, code: code))
  (false, PropertyUnitOption())

proc bareNumberUnit(cfg: PropertyRowConfig): Option[PropertyUnitOption] =
  ## The unit a bare nonzero number takes in a row whose chip holds no unit
  ## although its property takes no unitless number: a unitless zero, which
  ## CSS reads as a length or an angle (`padding-top: 0`, `rotate: 0`), seeds
  ## such a chip. Pixels for a length, degrees for an angle, seconds for a
  ## time: a step from `0` writes `1px`, not the `1` the property refuses
  ## (editor spec "Numeric Inputs": the arrow keys step by 1; "Visual box
  ## model": a bare number is pixels). None for a chip that holds a unit and
  ## for a property that takes unitless numbers (`line-height`, `z-index`,
  ## `opacity`), where a bare number stays a number.
  if cfg.cssProperty.len == 0 or cfg.numericCssValue != nil: return
  if currentUnitCode(cfg).len > 0: return
  if unitAcceptedByProperty(cfg, ""): return
  for code in ["px", "deg", "s"]:
    if unitAcceptedByProperty(cfg, code):
      let option = typedUnitOption(cfg, code)
      if option.ok: return some(option.option)

proc bareValueUnit(cfg: PropertyRowConfig; value: float):
    Option[PropertyUnitOption] =
  ## The unit a bare ``value`` takes in a row whose chip holds no unit
  ## (``bareNumberUnit``): every nonzero value, and a zero too where the
  ## property refuses a bare zero (`rotate: 0`, `transition-duration: 0`;
  ## `1` stepped down writes `0deg`, not a `0` the validator refuses). A
  ## zero in a length (`padding-top: 0`) stays bare, as typed.
  let bare = bareNumberUnit(cfg)
  if bare.isNone: return
  if value != 0.0: return bare
  let prop = PropertyInfo(name: cfg.cssProperty, directStyleAllowed: true)
  if validateCssPropertyValue(prop, PropertyEditRequest(property: cfg.cssProperty,
      newValue: "0", kind: pekCss), parseCssPropertyValue(cfg.cssProperty,
      "0")).len > 0:
    return bare

proc measureAnchorRect*[E](node: E): tuple[x, y, w, h: float] =
  ## VBIND-M2: return ``node``'s bounding rectangle in DOCUMENT
  ## coordinates (viewport rect + ``window.scrollX/Y``) so a caller can
  ## anchor the variable picker to a bind affordance. JS-only; on the
  ## native/headless path there is no layout, so the zero rect is
  ## returned (the picker's headless path anchors from the rect the
  ## test supplies instead). Mirrors ``openVariablePicker``'s own
  ## measurement so the row anchor and the picker agree.
  result = (0.0, 0.0, 0.0, 0.0)
  when defined(js):
    var rx = 0.0
    var ry = 0.0
    var rw = 0.0
    var rh = 0.0
    {.emit: ["""
      (function (el) {
        if (!el || !el.getBoundingClientRect) return;
        el.focus({preventScroll: true});
        var rc = el.getBoundingClientRect();
        var sx = window.scrollX || 0;
        var sy = window.scrollY || 0;
        """, rx, """ = rc.left;
        """, ry, """ = rc.top;
        """, rw, """ = rc.width;
        """, rh, """ = rc.height;
      })(""", node, """);
    """].}
    result = (rx, ry, rw, rh)
  else:
    discard node

proc numericStepText*(raw: string; delta: float): string =
  ## The field text after an arrow step of ``delta`` on ``raw``: a number
  ## with an optional unit (`1.1px` + 0.1 is `1.2px`), stepped exactly
  ## (``steppedNumber``) and spelled as the browser spells a number
  ## (``numberTokenText``). "" when ``raw`` is not a number with a unit, or
  ## when the step leaves the value as it was (`1e20px` + 1: binary64 has
  ## no number between): a step that changes nothing writes nothing, adds
  ## no history entry and does not respell what was typed.
  let text = raw.strip()
  var i = 0
  if i < text.len and text[i] in {'+', '-'}: inc i
  var digits = 0
  while i < text.len and text[i] in {'0'..'9'}:
    inc i
    inc digits
  if i < text.len and text[i] == '.':
    inc i
    while i < text.len and text[i] in {'0'..'9'}:
      inc i
      inc digits
  if digits == 0: return ""
  if i < text.len and text[i] in {'e', 'E'} and i + 1 < text.len and
      (text[i + 1] in {'0'..'9'} or (text[i + 1] in {'+', '-'} and
      i + 2 < text.len and text[i + 2] in {'0'..'9'})):
    i += 2
    while i < text.len and text[i] in {'0'..'9'}: inc i
  let unit = text[i ..< text.len]
  if unit.len > 0 and unit != "%" and
      not unit.allCharsInSet({'a'..'z', 'A'..'Z'}):
    return ""
  var value = 0.0
  try: value = parseFloat(text[0 ..< i])
  except ValueError: return ""
  let next = steppedNumber(value, delta)
  if next == value: return ""
  numberTokenText(next) & unit

type
  TypedFieldNumber* = object
    ## A number typed into a numeric text field that holds its unit in its
    ## text (the box model, a compound value's number fields), read as a
    ## property row reads its field.
    value*: float
    number*: string
      ## The number as the field writes it: exactly as typed when typed
      ## without arithmetic (`+2`, `1.50`, `1e-2`, `-0`), else formatted.
    unit*: string
      ## The unit as typed (`px`, `PX`, `dvh`, `%`), or "" for none.

proc readTypedFieldNumber*(raw: string): Option[TypedFieldNumber] =
  ## ``raw`` read as a property row reads a typed value: one expression and
  ## a unit spelled as CSS spells one, in the case it was typed
  ## (``parseNumericDimension``), its number kept as typed when it has no
  ## arithmetic (``keptNumberText``). None when it is not a number: a
  ## keyword, a function, garbage, several values, or a number separated
  ## from its unit by a space (`2 px`, which CSS reads as two values). Editor
  ## spec "Numeric Inputs" and "Planned interaction parity": the box model
  ## and compound number fields read typed numbers as the row does.
  let parsed = parseNumericDimension(raw)
  if parsed.value.isNone: return
  let value = parsed.value.get
  let kept = keptNumberText(parsed.number, value, value)
  some(TypedFieldNumber(value: value,
    number: (if kept.len > 0: kept else: formatExactNumber(value)),
    unit: parsed.unit))

proc stepTypedFieldNumber*(raw: string; delta: float;
    minimum = none(float); maximum = none(float)): Option[TypedFieldNumber] =
  ## ``raw`` (``readTypedFieldNumber``) moved by one arrow step of ``delta``
  ## and held within the bounds, as a row steps (``numericStepText``): exact
  ## to the finer of the value's and the step's precision, formatted, its
  ## unit kept as typed. None when ``raw`` is not a number, or when the step
  ## leaves the value as it was (at a bound, or `1e20px` + 1): a step that
  ## changes nothing writes nothing.
  let typed = readTypedFieldNumber(raw)
  if typed.isNone: return
  var next = steppedNumber(typed.get.value, delta)
  if minimum.isSome and next < minimum.get: next = minimum.get
  if maximum.isSome and next > maximum.get: next = maximum.get
  if next == typed.get.value: return
  some(TypedFieldNumber(value: next, number: formatExactNumber(next),
    unit: typed.get.unit))

proc attachNumericKeySteps*[R, E](r: R; inputNode: E; step: float) =
  ## Arrow-key stepping on a numeric input.
  ##
  ## The old inspector had this (``component_edit.nim``'s
  ## ``attachPrimitiveInputKeys``); the section rows did not, so
  ## ArrowUp on a property row did nothing at all. Same contract as
  ## the old one: ArrowUp / ArrowDown move the value by one step,
  ## Shift multiplies the step by 10, Alt divides it by 10, and the
  ## unit suffix (if the user typed one) is preserved.
  ##
  ## It is a ``{.emit.}`` block for the same reason the old one was:
  ## the renderer's ``addEventListener`` hands Nim a ``proc()`` with
  ## no event object, so there is no way to read ``event.key`` or the
  ## modifier flags from the Nim side. Rather than invent a callback
  ## shape for it, the handler rewrites ``input.value`` and dispatches
  ## a ``change`` event — which the Nim-side commit handler above is
  ## already listening for. The parse, the clamp, the signal write and
  ## the source-edit commit all stay in Nim; only the key decoding is
  ## in JS. The arithmetic is Nim's too: the handler calls
  ## ``steppedNumber`` (``numeric_precision``), so a step is exact to the
  ## precision of the value and of the step (`1.1px` + 0.1 writes `1.2px`,
  ## not the binary64 sum `1.2000000000000002px`), as a scrub is.
  ##
  ## Headless builds get nothing, which is correct: there is no key
  ## event to decode and the headless tests drive the value signal and
  ## the commit path directly.
  when defined(js):
    let stepCallback = proc(raw: cstring; delta: float): cstring =
      cstring(numericStepText($raw, delta))
    {.emit: ["""
      (function () {
        const input = """, inputNode, """;
        if (!input || typeof input.addEventListener !== 'function' || input.__isonimRowKeyStepsInstalled) return;
        input.__isonimRowKeyStepsInstalled = true;
        input.addEventListener('focus', function () { if (typeof input.select === 'function') input.select(); });
        const baseStep = Number(""", step, """) || 1;
        const stepped = """, stepCallback, """;
        input.addEventListener('keydown', (event) => {
          if (event.key !== 'ArrowUp' && event.key !== 'ArrowDown') return;
          let magnitude = baseStep;
          if (event.shiftKey) magnitude = baseStep * 10;
          else if (event.altKey) magnitude = baseStep / 10;
          const delta = event.key === 'ArrowUp' ? magnitude : -magnitude;
          // The step and its text are Nim's (``numericStepText``): "" for a
          // field that holds no number, or a step that changes nothing.
          const next = stepped(String(input.value || ''), delta);
          if (!next) {
            if (/^\s*[+-]?(?:\d|\.\d)/.test(String(input.value || ''))) {
              // A step that changes nothing leaves the field's own text to
              // the row, as Enter would: what is already written writes
              // nothing and the field shows it again; no respelled text is
              // ever made up for it.
              input.dispatchEvent(new Event('change', { bubbles: true }));
              event.preventDefault();
            }
            return;
          }
          input.value = next;
          input.dispatchEvent(new Event('input', { bubbles: true }));
          input.dispatchEvent(new Event('change', { bubbles: true }));
          event.preventDefault();
        });
      })();
    """].}
  else:
    discard r
    discard inputNode
    discard step

proc mountPropertyRow*[R, E](r: R; parent: E;
                              config: PropertyRowConfig): E =
  ## Mount a property row inside ``parent``. Returns the row's root
  ## element so the caller can capture refs or query data-attrs.
  ##
  ## Mount steps:
  ##   1. Build the row root via ``ui(r):`` with the 4-slot grid.
  ##   2. Build per-kind slot contents (numeric input + unit chip,
  ##      color swatch + hex input, segmented choice, text input, or
  ##      checkbox).
  ##   3. Wire event listeners for commits + the scrub-drag handler.
  ##   4. Mirror ``data-property-row-linked`` from
  ##      ``config.binding.isSome`` on the root.
  ##   5. ``appendChild(parent, root)``.
  let cfg = config
  let kindStr = kindAttr(cfg.kind)
  let slug = propertyRowSlug(cfg.name)
  let isLinked = cfg.binding.isSome

  var labelNode: E
  var fieldLabelNode: E
  var valueSlot: E
  var scopeSlot: E
  var bindNode: E
  var moreNode: E
  var messageNode: E
  var noteNode: E

  # Phase G+1: the root is now a column — the 4-slot line, plus a
  # refusal line beneath it. The root keeps every
  # ``data-property-row*`` attribute it carried before, and the slot
  # elements keep theirs, so the widget's attribute contract is
  # unchanged; the headless fixture resolves them with a recursive
  # ``findByAttr`` and does not care about nesting depth.
  #
  # A refusal needs somewhere to land. Without it the only honest
  # option is to drop the message, and a property row that swallows
  # "this workspace is read-only" is the exact defect this phase
  # exists to remove.
  # A row is ANONYMOUS when nothing on it says what it edits. Typography was
  # the proof: font size, line height, letter spacing and paragraph spacing
  # rendered as four unlabelled numbers in a column (19, 30.4, -0.01, 0),
  # identifiable only by hovering each one for its `title`.
  #
  # Choice rows were exempted at first, on the theory that the value names
  # the row -- "Visible", "Normal". It does not hold: decoration, transform
  # and list style all read **None**, so three consecutive rows said the
  # same word and named nothing. The value only identifies a row when its
  # vocabulary happens to be unique, which is not a property anything
  # enforces.
  #
  # So every kind writes its name except where a glyph already carries it.
  # Figma gets away without labels here because it has an icon for each of
  # these; we do not, and an unlabelled control is worse than a wider one.
  let writesOwnLabel = inlinePrefixGlyph(cfg.name).len == 0
  let root = ui(r):
    tdiv(
      `data-property-row` = slug,
      `data-property-row-kind` = kindStr,
      `data-property-row-name` = cfg.name,
      `data-property-row-linked` = (if isLinked: "true" else: "false"),
      `data-property-row-css-property` = cfg.cssProperty,
      display = "flex",
      flex_direction = "column",
      width = "100%"):
     tdiv(
      `data-property-row-line` = "true",
      display = "flex",
      flex_direction = "row",
      align_items = "center",
      gap = prRowGap,
      padding = prRowVPad & " 0",
      min_height = prRowMinHeight,
      width = "100%"):
      # Phase H: the label slot is now a thin scrub gutter rather
      # than a full label column. The display text moved inside the
      # input as a prefix glyph (see prkNumeric / prkText). The slot
      # still carries the ``data-property-row-slot="label-scrubber"``
      # attribute and the col-resize cursor + scrub event handlers,
      # so headless scrub-drag tests remain green. We render the
      # name as the slot's accessible title (hover tooltip) for long
      # labels that don't fit in the inline prefix.
      # The scrub handle. It carries no text and takes no width: the label
      # it used to hold now sits inside the field well, and the drag target
      # moved with it (the well's own label is `cursor: col-resize`).
      #
      # The element stays because `data-property-row-slot="label-scrubber"`
      # is the contract the scrub tests and the headless fixture resolve,
      # and because a zero-width span is a cheaper thing to keep than a
      # rename is to land across every probe.
      span(
        ref = labelNode,
        `data-property-row-slot` = "label-scrubber",
        title = cfg.name,
        display = "none")
      tdiv(
        ref = valueSlot,
        `data-property-row-slot` = "value",
        display = "flex",
        flex = "1",
        align_items = "center",
        gap = "4px",
        min_width = "0",
        overflow = "hidden")
      # Bind/scope slot, left half: the source-scope mini-picker the
      # spec prescribes (isonim-editor.md ~1010). Empty and
      # zero-width when the row has no ``scopeOptions`` thunk, so a
      # non-inspector row lays out exactly as before.
      tdiv(
        ref = scopeSlot,
        `data-property-row-slot` = "scope",
        display = "flex",
        align_items = "center",
        min_width = "0",
        overflow = "visible")
      tdiv(
        ref = bindNode,
        role = "button",
        tabindex = "0",
        `data-property-row-slot` = "bind",
        `aria-label` = "Bind " & cfg.name & " to variable",
        display = "flex",
        align_items = "center",
        justify_content = "center",
        min_width = prBindWidth,
        max_width = prBindWidth,
        height = prInputHeight,
        color = prBindColor,
        font_size = prBindFont,
        cursor = "pointer",
        user_select = "none"):
        # extended-icon-set/link: binding a value to a variable. Was a
        # "◇" text glyph; the design system has no variable icon.
        r.newCtIconHost(ctExtLink, "14px")
      tdiv(
        ref = moreNode,
        role = "button",
        tabindex = "0",
        `data-property-row-slot` = "more",
        `aria-label` = "More actions for " & cfg.name,
        display = "flex",
        align_items = "center",
        justify_content = "center",
        min_width = prMoreWidth,
        max_width = prMoreWidth,
        height = prInputHeight,
        color = prMoreColor,
        font_size = prMoreFont,
        cursor = "pointer",
        user_select = "none"):
        r.newCtIconHost(ctExtSettingMenuVertical, "14px")

  # ------------------------------------------------------------------------- #
  #  Phase G+1: the commit path.
  #
  #  ``commitValue`` is what makes a keystroke reach the source-edit
  #  pipeline. Every kind renders its current state as the CSS string
  #  the property should take and hands it to ``cfg.onCommitValue``;
  #  the section built that closure from
  #  ``property_commit.inspectorRowWiring``, which resolves the scope
  #  and dispatches to ``editCssProperty`` or
  #  ``editSharedDesignProperty``.
  #
  #  ``onChange`` still fires, unchanged, after it. The two are
  #  separate because ``onChange`` is a bare notification with no
  #  value and 37 existing call sites; making it carry the commit
  #  would have changed its meaning under every one of them.
  # ------------------------------------------------------------------------- #

  # How a numeric row spells its value (``WrittenNumber``): set by a typed
  # or pasted value and by the authored source, read by the field and the
  # commit.
  let written = createSignal(WrittenNumber())
  # The value a numeric row shows when it is not a number (`var(--a)`,
  # `auto`), as the source or a typed commit holds it; "" while the row holds
  # a number. Owned by the numeric control (``unparsedSource``); read by the
  # row's value for Copy property and a scope re-commit, which must carry
  # that value, not the number the row last held.
  let numericText = createSignal("")

  proc readTypedNumber(raw: string): Option[tuple[value: float,
      option: PropertyUnitOption, spelled: WrittenNumber]] =
    ## A typed or pasted numeric value: its value clamped to the row's
    ## bounds, the chip entry its unit selects and how it is written. None
    ## when it is not one expression with a unit the row admits.
    let parsed = parseNumericDimension(raw)
    if parsed.value.isNone: return
    let typedUnit = typedUnitOption(cfg, parsed.unit)
    if not typedUnit.ok: return
    var v = parsed.value.get
    if cfg.numericMin.isSome and v < cfg.numericMin.get: v = cfg.numericMin.get
    if cfg.numericMax.isSome and v > cfg.numericMax.get: v = cfg.numericMax.get
    var unit = typedUnit
    # A bare number in a row whose chip holds no unit, in a property that
    # takes no plain number, takes that property's unit (``bareValueUnit``):
    # a step from `0` writes `1px`. A bare zero stays as typed where the
    # property takes a bare zero (a length).
    if parsed.unit.len == 0:
      let bare = bareValueUnit(cfg, v)
      if bare.isSome: unit.option = bare.get
    # A number typed without arithmetic is kept as typed, sign, trailing
    # zeros and exponent included; arithmetic, and a value the bounds
    # changed, is written by its value. A typed unit keeps its spelling; no
    # typed unit keeps the spelling the row already writes for its unit.
    let prior = untrack(proc(): WrittenNumber = written.val)
    let priorCode = untrack(proc(): string = currentUnitCode(cfg))
    var spelled = WrittenNumber(value: v, code: unit.option.code,
      number: keptNumberText(parsed.number, parsed.value.get, v))
    if parsed.unit.len > 0: spelled.unit = parsed.unit
    elif prior.code == priorCode and unit.option.code == priorCode:
      spelled.unit = prior.unit
    some((v, unit.option, spelled))

  proc currentCssValue(): string =
    ## The row's value as CSS text. For a numeric row that is the
    ## number plus the active unit chip's code — the unit lives in a
    ## separate signal from the magnitude, so ``24`` and ``px`` have
    ## to be rejoined here or the pipeline receives a unitless length.
    ## A number or unit typed as authored is written as authored
    ## (``WrittenNumber``).
    case cfg.kind
    of prkNumeric:
      let shownText = numericText.val
      if shownText.len > 0: return shownText
      let spelled = written.val
      let value = cfg.numericValue.val
      var unitText = writtenUnitText(cfg, spelled)
      # A nonzero value in a row whose chip holds a unitless zero of a length
      # or an angle (a scrub from `0`) is written in the property's unit
      # (``bareNumberUnit``), never as a bare number the property refuses.
      if unitText.len == 0:
        let bare = bareValueUnit(cfg, value)
        if bare.isSome: unitText = bare.get.code
      let displayed = writtenNumberText(cfg, spelled, value) & unitText
      if cfg.numericCssValue != nil: cfg.numericCssValue(displayed) else: displayed
    of prkColor:
      cfg.colorValue.val
    of prkChoice:
      cfg.choiceValue.val
    of prkText:
      cfg.textValue.val
    of prkBoolean:
      if cfg.booleanValue.val: "true" else: "false"

  var rowAlive = true
  var valueSlotGeneration = 0
  # The numeric control's commit of typed text, for Paste property (a paste
  # is committed exactly as if it had been typed); nil until it mounts.
  var numericTypedCommit: proc(text: string) {.closure.} = nil
  onCleanup(proc() = rowAlive = false)
  proc commitText(value: string; restore: proc() {.closure.} = nil) =
    ## Commit ``value``, and put the control back if the pipeline refuses it.
    ##
    ## `restore` is supplied by the caller because only the caller still
    ## holds the previous value: every kind's input handler writes the new
    ## value into its signal BEFORE committing, so by the time we are here
    ## the old one is gone. A refused edit that leaves the typed value in
    ## the field makes the panel disagree with the document -- grip showed
    ## `42` in Font size while the element stayed at `34`, with a one-line
    ## message the eye slides past as the only correction.
    if not rowAlive: return
    let readOnly = if cfg.readOnlyReason != nil: cfg.readOnlyReason() else: ""
    if readOnly.len > 0:
      if cfg.logReadOnly != nil: cfg.logReadOnly(readOnly)
      if restore != nil: restore()
      return
    if cfg.onAsyncCommitValue != nil:
      let submittedGeneration = valueSlotGeneration
      cfg.onAsyncCommitValue(value, proc(ok: bool) =
        # A native result belongs to the submitted target. Rebuilt selection
        # controls must not receive an old draft's rollback or notification.
        if not rowAlive or submittedGeneration != valueSlotGeneration: return
        if not ok:
          if restore != nil: restore()
        elif cfg.onChange != nil: cfg.onChange())
      return
    let hadRejections =
      if cfg.commitRejected != nil: cfg.commitRejected.val else: 0
    if cfg.onCommitValue != nil:
      cfg.onCommitValue(value)
    if cfg.commitRejected != nil and
       cfg.commitRejected.val != hadRejections:
      if restore != nil:
        restore()
      return
    if cfg.onChange != nil:
      cfg.onChange()

  proc commitValue(restore: proc() {.closure.} = nil) =
    ## Commit the row's current value (see `commitText`).
    commitText(currentCssValue(), restore)

  # ------------------------------------------------------------------------- #
  #  Value-slot content per kind. When ``binding.isSome`` we render a
  #  "linked chip" placeholder instead of the kind-specific control
  #  so Phase E.2 can upgrade the visual without touching this widget.
  # ------------------------------------------------------------------------- #

  proc buildValueSlot(activeBinding: Option[VariableBinding]) =
    inc valueSlotGeneration
    numericTypedCommit = nil
    var literalInput: E
    ## VBIND-M2: (re)build the value slot for the current binding
    ## state. Called once for the static path, or from a render
    ## effect for the reactive (hot-swap) path so the chip vs.
    ## literal control follows the binding live.
    r.setAttribute(root, "data-property-row-linked",
      if activeBinding.isSome: "true" else: "false")
    if activeBinding.isSome:
      # Phase E.2 (2026-05-28): the placeholder chip is now the real
      # ``variable_chip`` widget — tinted purple background, accent
      # border, clickable name + chevron + hoverable detach affordance.
      # The chip widget exposes ``extraRootAttr`` + ``extraNameAttr``
      # hooks so the property row can preserve the legacy
      # ``data-property-row-linked-chip="true"`` +
      # ``data-property-row-linked-variable=<key>`` selectors that
      # landed in Phase D — those data-attrs are the contract between
      # property_row and the Phase D headless tests.
      let binding = activeBinding.get
      var chipRootRef: E
      # VBIND-M2: the chevron re-opens the picker anchored to the
      # chip. Measure the chip's rect at click time and forward it.
      let onBind = cfg.onBindRequest
      let chevronCb =
        if onBind != nil:
          (proc() =
            let rc = measureAnchorRect(chipRootRef)
            onBind(rc.x, rc.y, rc.w, rc.h))
        else:
          nil
      let nameCb = cfg.onVariableNameClick
      let detachCb = cfg.onDetachRequest
      let chipConfig = variableChipConfig(
        binding = binding,
        usageCount = 0,
        onChevronClick = chevronCb,
        onNameClick = nameCb,
        onDetach = detachCb,
        extraRootAttr = "data-property-row-linked-chip=true",
        extraNameAttr = "data-property-row-linked-variable=" &
          binding.variableKey)
      chipRootRef = r.mountVariableChip(valueSlot, chipConfig)
    else:
      case cfg.kind
      of prkNumeric:
        var inputNode: E
        var unitNode: E
        let prefix = inlinePrefixGlyph(cfg.name)
        let row = ui(r):
          tdiv(`data-property-row-pill` = "true",
                `data-property-row-field` = "true",
                display = "flex", flex = "1",
                align_items = "center", gap = "4px",
                min_width = "0",
                height = prInputHeight,
                padding = prInputPadding,
                background_color = prInputBg,
                border = prInputBorder,
                border_radius = prInputRadius,
                overflow = "hidden"):
            # Phase H: inline prefix glyph — the "X" / "Y" / "W" / "H"
            # / etc. letter sits inside the input as a faded prefix,
            # mirroring the Figma reference. Hidden when no prefix is
            # configured for this property name (long names like
            # "Overflow" render without a glyph).
            # The field's own label, inside the well, as Figma's are: `X 0`,
            # `W 600`, `Opacity 100%`. It is also the SCRUB TARGET -- the
            # drag handle now sits where the name is, which is where a hand
            # reaches for it, rather than in a gutter outside the control.
            span(
              ref = fieldLabelNode,
              `data-property-row-prefix` = "true",
              `data-property-row-field-label` = "true",
              title = cfg.name,
              color = prPrefixColor,
              font_size = prPrefixFont,
              user_select = "none",
              flex_shrink = "0",
              white_space = "nowrap",
              overflow = "hidden",
              text_overflow = "ellipsis",
              max_width = "58%",
              cursor = (if cfg.kind == prkNumeric: "col-resize"
                        else: "default")):
              # A one- or two-letter glyph where the catalogue has one (X, Y,
              # W, H) because Figma uses those too and they read faster than
              # the word; the full name otherwise.
              text (if prefix.len > 0: prefix else: inspectorFieldName(cfg.name))
            input(
              ref = inputNode,
              `data-property-row-input` = "true",
              `aria-label` = "Edit " & cfg.name,
              flex = "1",
              min_width = "0",
              background_color = "transparent",
              border = "none",
              outline = "none",
              color = prInputColor,
              font_size = prInputFont,
              font_family = "inherit",
              padding = "0",
              height = "100%",
              text_align = "right")
            tdiv(
              ref = unitNode,
              role = "button",
              tabindex = "0",
              `data-property-row-unit` = "true",
              `aria-label` = "Cycle " & cfg.name & " unit",
              display = "flex",
              align_items = "center",
              justify_content = "center",
              padding = prUnitPadding,
              background_color = prUnitBg,
              color = prUnitColor,
              font_size = prUnitFont,
              border_radius = prUnitRadius,
              cursor = "pointer",
              user_select = "none",
              white_space = "nowrap",
              flex_shrink = "0"):
              text currentUnitLabel(cfg)
        r.appendChild(valueSlot, row)
        literalInput = inputNode
        let unparsedSource = createSignal("")
        createRenderEffect proc() =
          numericText.val = unparsedSource.val
        onCleanup(proc() = numericText.val = "")
        if cfg.authoredValue != nil:
          createRenderEffect proc() =
            let source = cfg.authoredValue()
            if source.len == 0: return
            let parsed = parseNumericDimension(source)
            if parsed.value.isSome:
              # Unitless zero is a valid CSS length; retain the field's current
              # length unit for its next real gesture instead of treating it as
              # an unsupported expression. A unit the property accepts but the
              # chip does not offer (`100dvh`) is shown on the chip, as a typed
              # one is (``typedUnitOption``).
              var supported = parsed.unit.len == 0 and parsed.value.get == 0
              var code = untrack(proc(): string = currentUnitCode(cfg))
              if parsed.unit.len == 0:
                for unit in cfg.availableUnits:
                  if unit.code.len == 0:
                    cfg.numericUnit.val = unit
                    code = ""
                    supported = true
                    break
              else:
                let unit = typedUnitOption(cfg, parsed.unit)
                if unit.ok:
                  cfg.numericUnit.val = unit.option
                  code = unit.option.code
                  supported = true
              if supported:
                let value = parsed.value.get
                unparsedSource.val = ""
                written.val = WrittenNumber(value: value, code: code,
                  number: keptNumberText(parsed.number, value, value),
                  unit: parsed.unit)
                cfg.numericValue.val = value
              else: unparsedSource.val = source
            else: unparsedSource.val = source
        proc shown(value: float): string =
          writtenNumberText(cfg, untrack(proc(): WrittenNumber = written.val), value)
        proc unread(): bool =
          ## The capture did not read the value (``unmeasured``): nothing is
          ## shown for it.
          cfg.unmeasured != nil and cfg.unmeasured().len > 0
        proc shownNow(): string =
          ## What the field shows for the row's committed state: an authored
          ## or typed value that is not a number as written, else the number.
          let raw = untrack(proc(): string = unparsedSource.val)
          if raw.len > 0: raw
          elif untrack(unread): ""
          else: shown(untrack(proc(): float = cfg.numericValue.val))
        r.setInputValue(inputNode,
          if untrack(unread): "" else: shown(cfg.numericValue.val))

        # Reactive bind — when ``numericValue`` mutates externally the
        # input mirrors it (e.g. variable updates, undo). When the user
        # types and presses Enter the commit handler writes the parsed
        # math expression back through ``numericValue.val``.
        createRenderEffect proc() =
          let v = cfg.numericValue.val
          let spelled = written.val
          let displayed = if unparsedSource.val.len > 0: unparsedSource.val
                          elif unread(): ""
                          else: writtenNumberText(cfg, spelled, v)
          r.setInputValue(inputNode, displayed)
          r.setAttribute(inputNode, "data-committed-value", displayed)

        # A kept spelling belongs to the value it spells: once the value
        # moves (a scrub, a step, an undo, a caller's write), it is dropped,
        # so a value that later returns is written by its value, not by a
        # spelling it no longer came from.
        createRenderEffect proc() =
          let v = cfg.numericValue.val
          let spelled = untrack(proc(): WrittenNumber = written.val)
          if spelled.number.len > 0 and not sameNumber(spelled.value, v):
            var dropped = spelled
            dropped.number = ""
            written.val = dropped

        createRenderEffect proc() =
          r.setTextContent(unitNode, currentUnitLabel(cfg))

        var valueSlotActive = true
        onCleanup(proc() = valueSlotActive = false)

        # Typed or pasted text that is not a number with a unit the row
        # admits (`var(--a)`, `auto`, `calc(100% - 8px)`, `2 px`, `10deg` in
        # a width). Editor spec "Planned interaction parity": every exposed
        # property uses the same validation, source writeback, preview
        # synchronization and undo history, and a refused source edit
        # restores the control and explains the refusal. So the text is
        # committed as typed through the row's own commit -- the path a text
        # row or Raw CSS takes for the property -- and is written, or refused
        # with the validator's or the writer's reason. It is never dropped
        # without one. Empty text, or the text the field already shows,
        # commits nothing (as in the box model: removing a declaration is
        # Reset). A row whose number is written into a larger value
        # (``numericCssValue``: Rotation's angle inside `transform`) cannot
        # write other text there, and says so.
        # The text a refusal put back in the field. Leaving the field right
        # after a refusal re-reads that text; that is not a new commit, and
        # the refusal's reason stays until the user commits something.
        var restoredText = ""
        proc clearRefusal(text: string) =
          ## A commit that writes nothing -- an empty field, or the value
          ## already in place -- clears the reason of an earlier refusal (a
          ## read-only row keeps saying why it is read-only).
          let restored = restoredText
          restoredText = ""
          if text.len > 0 and text == restored: return
          if cfg.commitMessage != nil and (cfg.readOnlyReason == nil or
              untrack(cfg.readOnlyReason).len == 0):
            cfg.commitMessage.val = ""

        proc commitTypedText(raw: string) =
          let text = raw.strip()
          let priorRaw = unparsedSource.val
          if text.len == 0 or text == priorRaw:
            # The value already in place, or nothing: no edit, and a reason
            # shown for an earlier refusal no longer applies.
            clearRefusal(text)
            r.setInputValue(inputNode, shownNow())
            return
          var units: seq[string]
          for option in cfg.availableUnits:
            if option.code.len > 0: units.add option.code
          let refusal =
            if cfg.cssProperty.len == 0 or cfg.numericCssValue != nil:
              cfg.name & " takes a number" &
                (if units.len > 0: " in " & units.join(", ") else: "") &
                "; " & text & " is not one."
            else: ""
          if refusal.len > 0:
            if cfg.commitMessage != nil: cfg.commitMessage.val = refusal
            restoredText = shownNow()
            r.setInputValue(inputNode, restoredText)
            return
          unparsedSource.val = text
          r.setInputValue(inputNode, text)
          restoredText = ""
          commitText(text, proc() =
            unparsedSource.val = priorRaw
            restoredText = shownNow()
            r.setInputValue(inputNode, restoredText))

        let commit = proc() =
          if not valueSlotActive: return
          let raw = r.inputValue(inputNode)
          let typed = readTypedNumber(raw)
          if typed.isSome:
            let (v, nextUnit, spelled) = typed.get
            let priorValue = cfg.numericValue.val
            let priorUnit = cfg.numericUnit.val
            let priorRaw = unparsedSource.val
            let priorWritten = written.val
            # Nothing to write when the row would write what it already
            # writes: the same value, unit and spelling. A row showing a value
            # that is not a number (`var(--a)`) writes a typed number even
            # when it equals the number the row last held.
            if priorRaw.len == 0 and sameNumber(v, priorValue) and
                nextUnit.code == priorUnit.code and
                writtenNumberText(cfg, spelled, v) ==
                  writtenNumberText(cfg, priorWritten, priorValue) and
                (if spelled.unit.len > 0: spelled.unit else: nextUnit.code) ==
                  writtenUnitText(cfg, priorWritten):
              clearRefusal(raw.strip())
              r.setInputValue(inputNode, shown(v))
              return
            batch(proc() =
              unparsedSource.val = ""
              written.val = spelled
              cfg.numericUnit.val = nextUnit
              cfg.numericValue.val = v)
            r.setInputValue(inputNode, shown(v))
            restoredText = ""
            commitValue(proc() =
              batch(proc() =
                written.val = priorWritten
                cfg.numericValue.val = priorValue
                cfg.numericUnit.val = priorUnit
                unparsedSource.val = priorRaw)
              restoredText = shownNow()
              r.setInputValue(inputNode, restoredText))
          else:
            commitTypedText(raw)
        r.addEventListener(inputNode, "change", commit)
        r.addEventListener(inputNode, "blur", commit)
        numericTypedCommit = proc(text: string) =
          r.setInputValue(inputNode, text)
          commit()
        attachNumericKeySteps(r, inputNode, cfg.numericStep)

        let cycleUnit = proc() =
          if not valueSlotActive: return
          # A value that is not a number has no unit to change, as it has no
          # number to scrub.
          if unparsedSource.val.len > 0:
            if cfg.commitMessage != nil: cfg.commitMessage.val = "Type a numeric value to replace this expression."
            return
          let nxt = nextUnit(cfg)
          let priorUnit = cfg.numericUnit.val
          if nxt.code == priorUnit.code: return
          # The typed spelling of a unit belongs to that unit: cycling away
          # drops it, so cycling back writes the chip's code (`px`, not `PX`).
          let priorWritten = written.val
          batch(proc() =
            if priorWritten.unit.len > 0:
              var dropped = priorWritten
              dropped.unit = ""
              written.val = dropped
            cfg.numericUnit.val = nxt)
          commitValue(proc() =
            batch(proc() =
              written.val = priorWritten
              cfg.numericUnit.val = priorUnit))
        r.addEventListener(unitNode, "click", cycleUnit)
        installPopoverTrigger(unitNode)

        # ---- Scrub-drag on the label -------------------------------- #
        #
        # Headless tests exercise the scrub via three synthetic events
        # fired in sequence on the label node — ``mousedown`` arms the
        # drag, ``mousemove`` nudges the value by ``numericStep``,
        # ``mouseup`` disarms. The Nim-side handlers update the signal
        # on every move so callers can observe the value transition
        # without leaving the test process.
        # Scrub-drag on the label. Figma's model: drag right to increase,
        # left to decrease, with four speeds chosen by how far the pointer
        # has strayed vertically.
        var active = true
        var dragArmed = false
        var dragStartX = 0.0
        var dragStartY = 0.0
        var dragStartValue = 0.0
        var dragStartWritten: WrittenNumber
        var dragMoved = false

        let applyScrub = proc(x, y: float; shift, alt: bool) =
          if not dragArmed: return
          let v = scrubbedValue(dragStartValue,
            x - dragStartX, y - dragStartY,
            cfg.numericStep, shift, alt,
            cfg.numericMin, cfg.numericMax)
          dragMoved = v != dragStartValue
          cfg.numericValue.val = v
          r.setInputValue(inputNode, shown(v))

        let scrubStart = proc(x, y: float; shift, alt: bool) =
          if not active or unparsedSource.val.len > 0:
            if cfg.commitMessage != nil: cfg.commitMessage.val = "Type a numeric value to replace this expression."
            return
          dragArmed = true
          dragMoved = false
          dragStartX = x
          dragStartY = y
          dragStartValue = cfg.numericValue.val
          dragStartWritten = written.val
        let scrubEnd = proc(x, y: float; shift, alt: bool) =
          if not dragArmed: return
          dragArmed = false
          # ONE commit, at the end.
          #
          # The previous version committed on every `mousemove`, which was
          # survivable while saving was manual and is not now: a scrub
          # across a 400px panel would stage and write several hundred
          # edits. The signal updates live so the preview follows the
          # pointer; the source is written once, when the hand stops.
          if dragMoved:
            # A scrub from a unitless zero of a length or an angle moves it
            # into the property's unit, which the chip then shows
            # (``bareNumberUnit``).
            let priorUnit = cfg.numericUnit.val
            let bare = bareValueUnit(cfg, cfg.numericValue.val)
            if bare.isSome: cfg.numericUnit.val = bare.get
            commitValue(proc() =
              batch(proc() =
                written.val = dragStartWritten
                cfg.numericValue.val = dragStartValue
                cfg.numericUnit.val = priorUnit)
              r.setInputValue(inputNode, shown(dragStartValue)))
          else:
            # Back where it started: nothing is written, and the value keeps
            # the spelling it had.
            written.val = dragStartWritten
            r.setInputValue(inputNode, shown(dragStartValue))
        # On the in-field label, and on the legacy gutter node too: the
        # gutter is display:none now, but the headless scrub tests resolve
        # `label-scrubber` and firing at it must still drive the drag.
        let cancelScrub = proc() =
          if not dragArmed: return
          dragArmed = false
          batch(proc() =
            written.val = dragStartWritten
            cfg.numericValue.val = dragStartValue)
          r.setInputValue(inputNode, shown(dragStartValue))
        onCleanup(proc() =
          cancelScrub()
          active = false)
        when defined(js):
          let startCallback = scrubStart
          let moveCallback = applyScrub
          let endCallback = scrubEnd
          let cancelCallback = cancelScrub
          var cleanup: proc()
          {.emit: ["""
            """, cleanup, """ = (function(handle, input, start, move, end, cancel) {
              if(!handle || typeof handle.addEventListener !== 'function') return function() {};
              let pointer = null;
              function stop(e, abort) {
                if(pointer === null || (e.pointerId != null && e.pointerId !== pointer)) return;
                const id = pointer; pointer = null;
                if(abort) cancel(); else end(e.clientX, e.clientY, e.shiftKey, e.altKey);
                if(handle.hasPointerCapture(id)) handle.releasePointerCapture(id);
              }
              function down(e) {
                if(e.button !== 0 || pointer !== null) return;
                pointer = e.pointerId;
                handle.setPointerCapture(pointer);
                start(e.clientX, e.clientY, e.shiftKey, e.altKey);
                e.preventDefault();
              }
              function moving(e) {
                if(e.pointerId === pointer) move(e.clientX,e.clientY,e.shiftKey,e.altKey);
              }
              const up = e => stop(e,false), aborted = e => stop(e,true);
              function key(e) {
                if(pointer === null && e.target !== input) return;
                if(e.key === 'Escape') { aborted(e); input.value = input.getAttribute('data-committed-value') || input.value; e.preventDefault(); }
                if(e.key === 'Enter' && e.target === input) { input.dispatchEvent(new Event('change',{bubbles:true})); e.preventDefault(); }
              }
              // A section header may retain focus during pointer capture and
              // contain its keyboard events. An active drag still owns Escape.
              function capturedKey(e) {
                if(pointer !== null && e.key === 'Escape') key(e);
              }
              function blurred() { if(pointer !== null) aborted({}); }
              handle.addEventListener('pointerdown',down);
              handle.addEventListener('pointermove',moving);
              handle.addEventListener('pointerup',up);
              handle.addEventListener('pointercancel',aborted);
              handle.addEventListener('lostpointercapture',aborted);
              window.addEventListener('blur',blurred);
              document.addEventListener('keydown',key);
              document.addEventListener('keydown',capturedKey,true);
              return function() {
                blurred();
                handle.removeEventListener('pointerdown',down);
                handle.removeEventListener('pointermove',moving);
                handle.removeEventListener('pointerup',up);
                handle.removeEventListener('pointercancel',aborted);
                handle.removeEventListener('lostpointercapture',aborted);
                window.removeEventListener('blur',blurred);
                document.removeEventListener('keydown',key);
                document.removeEventListener('keydown',capturedKey,true);
              };
            })(""", fieldLabelNode, ",", inputNode, ",", startCallback, ",", moveCallback, ",", endCallback, ",", cancelCallback, ");"].}
          onCleanup(proc() = cleanup())
        var fallbackHandles = @[labelNode]
        when defined(js):
          var browserHandle = false
          {.emit: [browserHandle, " = typeof ", fieldLabelNode, ".addEventListener === 'function';"].}
          if not browserHandle: fallbackHandles.add fieldLabelNode
        else: fallbackHandles.add fieldLabelNode
        for handle in fallbackHandles:
            r.addPointerListener(handle, "mousedown", scrubStart)
            r.addPointerListener(handle, "mousemove", applyScrub)
            r.addPointerListener(handle, "mouseup", scrubEnd)
            r.addEventListener(handle, "pointercancel", cancelScrub)

      of prkColor:
        var swatchNode: E
        var hexInput: E
        let row = ui(r):
          tdiv(`data-property-row-field` = "true",
                display = "flex", flex = "1",
                align_items = "center", gap = "6px",
                min_width = "0",
                height = prInputHeight,
                padding = prInputPadding,
                background_color = prInputBg,
                border = prInputBorder,
                border_radius = prInputRadius,
                overflow = "hidden"):
            # Its name, like every other field. The swatch says "a colour";
            # it does not say WHICH colour -- a Stroke section with two of
            # them had one row reading `Color` in the old outside gutter and
            # nothing at all once the gutter went.
            span(`data-property-row-field-label` = "true",
                  title = cfg.name,
                  color = prPrefixColor, font_size = prPrefixFont,
                  user_select = "none", flex_shrink = "0",
                  white_space = "nowrap", overflow = "hidden",
                  text_overflow = "ellipsis", max_width = "40%"):
              text inspectorFieldName(cfg.name)
            tdiv(
              ref = swatchNode,
              role = "button",
              tabindex = "0",
              `data-property-row-swatch` = "true",
              `aria-label` = "Open " & cfg.name & " color picker",
              width = prSwatchSize,
              height = prSwatchSize,
              border = prSwatchBorder,
              border_radius = "3px",
              cursor = "pointer",
              flex_shrink = "0",
              background_color = cfg.colorValue.val)
            input(
              ref = hexInput,
              `data-property-row-input` = "true",
              `aria-label` = "Edit " & cfg.name & " hex value",
              flex = "1",
              min_width = "0",
              background_color = "transparent",
              border = "none",
              outline = "none",
              color = prInputColor,
              font_size = prInputFont,
              font_family = "monospace",
              padding = "0",
              height = "100%")
        r.appendChild(valueSlot, row)
        r.setInputValue(hexInput, cfg.colorValue.val)

        createRenderEffect proc() =
          let v = cfg.colorValue.val
          r.setInputValue(hexInput, v)
          r.setAttribute(swatchNode, "data-property-row-swatch-value", v)
          # Update the inline background-color via setAttribute("style",
          # ...) — this is inside a reactive effect, so the
          # no-setStyle-outside-reactive-effects invariant holds. We
          # rewrite the full style attribute so we don't leak through
          # the no-setStyle scan in widgets/.
          r.setAttribute(swatchNode, "style",
            "width: " & prSwatchSize & "; height: " & prSwatchSize &
            "; border: " & prSwatchBorder & "; border-radius: 3px;" &
            " cursor: pointer; flex-shrink: 0; background-color: " & v & ";")

        let commit = proc() =
          let raw = r.inputValue(hexInput).strip()
          let normalized = normalizedHexColor(raw)
          if normalized.len == 0:
            r.setInputValue(hexInput, cfg.colorValue.val)
            return
          let previous = cfg.colorValue.val
          if normalized == normalizedHexColor(previous): return
          cfg.colorValue.val = normalized
          commitValue(proc() =
            cfg.colorValue.val = previous
            r.setInputValue(hexInput, previous))
        r.addEventListener(hexInput, "change", commit)
        r.addEventListener(hexInput, "blur", commit)

        literalInput = hexInput
        let colorState = createColorPopoverState()
        discard mountColorPopover(r, valueSlot, swatchNode, colorState,
          proc(): string = cfg.colorValue.val,
          proc(value: string): bool =
            if not rowAlive: return false
            let reason = if cfg.readOnlyReason != nil: cfg.readOnlyReason() else: ""
            if reason.len > 0:
              if cfg.logReadOnly != nil: cfg.logReadOnly(reason)
              colorState.diagnostic.val = "The color edit was refused. " & reason
              return false
            if cfg.onAsyncCommitValue != nil:
              let submittedGeneration = valueSlotGeneration
              # Enter in a channel / HSL field commits and keeps the picker
              # open; read the popup's choice now, before completion.
              let closeOnSuccess = colorState.commitCloses
              colorState.pending.val = true
              var completed = false
              var accepted = false
              cfg.onAsyncCommitValue(value, proc(ok: bool) =
                completed = true
                accepted = ok
                if not rowAlive or submittedGeneration != valueSlotGeneration: return
                colorState.pending.val = false
                if ok:
                  cfg.colorValue.val = value
                  if closeOnSuccess: colorState.open.val = false
                  # Still open after a committed Enter: Cancel / Escape now
                  # return to the committed colour, also when the source
                  # confirmed it asynchronously.
                  else: colorState.markColorDraftCommitted()
                  if cfg.onChange != nil: cfg.onChange()
                else:
                  colorState.diagnostic.val = "The source color edit was refused.")
              # A commit that completed before returning reports its result,
              # so the popup does not mistake a confirmed edit for a refusal.
              return completed and accepted
            let rejected = if cfg.commitRejected != nil: cfg.commitRejected.val else: 0
            # Refusal must not transiently mutate the reactive value: that
            # rebuilds this slot and disposes the still-open error/draft UI.
            if cfg.onCommitValue != nil: cfg.onCommitValue(value)
            if cfg.commitRejected != nil and cfg.commitRejected.val != rejected:
              return false
            cfg.colorValue.val = value
            if cfg.onChange != nil: cfg.onChange()
            true)

      of prkChoice:
        var labels: seq[string] = @[]
        var values: seq[string] = @[]
        for opt in cfg.choiceOptions:
          labels.add opt.label
          values.add opt.value
        var initialIdx = -1
        let current = cfg.choiceValue.val
        for i in 0 ..< values.len:
          if values[i] == current:
            initialIdx = i
            break
        let vm = createSegmentedChoiceVM(labels, initialIndex = initialIdx)
        vm.currentUnlistedLabel = createSignal("")
        if initialIdx < 0:
          vm.currentUnlistedLabel.val = current
          vm.activeIndex.val = -1
        # A choice row gets the same in-well label as a numeric one. Without
        # it, decoration / transform / list style all read "None" and named
        # nothing -- three consecutive rows saying the same word.
        var choiceWrap: E
        let wrapped = ui(r):
          tdiv(ref = choiceWrap,
                `data-property-row-field` = "true",
                display = "flex", flex = "1", align_items = "center",
                gap = "6px", min_width = "0",
                height = prInputHeight,
                padding = prInputPadding,
                background_color = prInputBg,
                border = prInputBorder,
                border_radius = prInputRadius,
                overflow = "hidden"):
            span(`data-property-row-field-label` = "true",
                  title = cfg.name,
                  color = prPrefixColor, font_size = prPrefixFont,
                  user_select = "none", flex_shrink = "0",
                  white_space = "nowrap", overflow = "hidden",
                  text_overflow = "ellipsis", max_width = "52%"):
              text inspectorFieldName(cfg.name)
        r.appendChild(valueSlot, wrapped)
        let host = ui(r):
          tdiv(
            `data-property-row-choice-host` = "true",
            display = "flex",
            flex = "1",
            align_items = "center",
            justify_content = "flex-end",
            min_width = "0")
        r.appendChild(choiceWrap, host)
        let onPick = proc(i: int) {.closure.} =
          if rowAlive and i >= 0 and i < values.len and values[i] != cfg.choiceValue.val:
            let previous = cfg.choiceValue.val
            cfg.choiceValue.val = values[i]
            commitValue(proc() = cfg.choiceValue.val = previous)
        # Segmented strips only fit while their labels do. The container
        # clips rather than scrolls, so an overlong strip does not compress
        # -- it slices the last option mid-word. The grip pilot showed
        # "Auto" as "Au", "Overlay" as "O" and "Line-through" as
        # "Line-thro". A truncated option reads as a rendering fault, and it
        # is not clickable either.
        #
        # Counting options is not enough: None / Underline / Line-through is
        # only three and still overflows, while None / Disc / Decimal fits.
        # So estimate the width the pills need and compare it with the room
        # the row has.
        #
        # The constants are CALIBRATED, not guessed. Measured in the grip
        # pilot at the default 320px panel, where the choice host is 196px:
        #
        #   Visible/Hidden/Scroll/Auto      23 chars, 4 pills -> 230px
        #   Left/Center/Right/Justify       22 chars, 4 pills -> 229px
        #   None/Underline/Line-through     25 chars, 3 pills -> 222px
        #   None/Disc/Decimal               15 chars, 3 pills -> 177px
        #
        # which fit `5.0 * chars + 34 * pills` closely, rounded UP at every
        # step. Rounding up is the point: being wrong toward the popup costs
        # one click, being wrong toward the strip cuts a label in half.
        #
        # The panel is resizable down to 200px, so a strip that just fits
        # here will not fit there. That is the remaining gap, and it argues
        # for the bias rather than against it.
        var pillWidth = 0.0
        for opt in cfg.choiceOptions:
          pillWidth += float(opt.label.len) * 5.0 + 34.0
        # The well holds the label now, so the pills share the field rather
        # than the row. Measured at the default 320px panel: the choice host
        # inside the well is ~118px once the label and the bind/more
        # affordances have taken theirs.
        let roomForPills = 118.0
        if pillWidth > roomForPills:
          r.mountChevronChoice(host, vm, onPick, variant = cgvTransparent)
        else:
          r.mountSegmentedChoice(host, vm, onPick, variant = cgvTransparent,
            quietActive = true)  # short strips: accent text, no fill

        # When the bound signal is updated externally, mirror the
        # selection into the VM so the segmented control stays in
        # sync.
        createRenderEffect proc() =
          let v = cfg.choiceValue.val
          var matched = false
          for i in 0 ..< values.len:
            if values[i] == v:
              vm.currentUnlistedLabel.val = ""
              vm.activate(i)
              matched = true
              break
          if not matched:
            vm.currentUnlistedLabel.val = v
            vm.activeIndex.val = -1

      of prkText:
        var inputNode: E
        let row = ui(r):
          tdiv(`data-property-row-field` = "true",
                display = "flex", flex = "1",
                align_items = "center", gap = "6px",
                min_width = "0",
                height = prInputHeight,
                padding = prInputPadding,
                background_color = prInputBg,
                border = prInputBorder,
                border_radius = prInputRadius,
                overflow = "hidden"):
            # Its name, like every other field. Without it Font family
            # rendered as a bare font stack -- `-apple-system, "Segoe UI",
            # system-u` -- overflowing a well that said nothing about what
            # it was.
            span(`data-property-row-field-label` = "true",
                  title = cfg.name,
                  color = prPrefixColor, font_size = prPrefixFont,
                  user_select = "none", flex_shrink = "0",
                  white_space = "nowrap", overflow = "hidden",
                  text_overflow = "ellipsis", max_width = "46%"):
              text inspectorFieldName(cfg.name)
            input(
              ref = inputNode,
              `data-property-row-input` = "true",
              `aria-label` = "Edit " & cfg.name,
              flex = "1",
              min_width = "0",
              background_color = "transparent",
              border = "none",
              outline = "none",
              color = prInputColor,
              font_size = prInputFont,
              font_family = "inherit",
              text_align = "right",
              text_overflow = "ellipsis",
              padding = "0",
              height = "100%")
        r.appendChild(valueSlot, row)
        literalInput = inputNode
        r.setInputValue(inputNode, cfg.textValue.val)

        createRenderEffect proc() =
          let v = cfg.textValue.val
          r.setInputValue(inputNode, v)

        let commit = proc() =
          if not rowAlive: return
          let value = r.inputValue(inputNode)
          let previous = cfg.textValue.val
          if value == previous: return
          cfg.textValue.val = value
          commitValue(proc() = cfg.textValue.val = previous)
        r.addEventListener(inputNode, "change", commit)
        r.addEventListener(inputNode, "blur", commit)
        when defined(js):
          let textSignal = cfg.textValue
          {.emit: ["if (typeof ", inputNode, ".addEventListener === 'function') ", inputNode, ".addEventListener('keydown', function(e) { if(e.key === 'Enter') { e.preventDefault(); ", inputNode, ".dispatchEvent(new Event('change', {bubbles:true})); } else if(e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); ", inputNode, ".value = ", textSignal, ".val; } });"].}

      of prkBoolean:
        var checkboxNode: E
        let row = ui(r):
          tdiv(display = "flex", flex = "1",
                align_items = "center",
                gap = "8px",
                min_width = "0",
                height = prInputHeight):
            input(
              ref = checkboxNode,
              class = "isonim-checkbox",
              `data-property-row-input` = "true",
              `aria-label` = "Toggle " & cfg.name)
            # Phase H: the boolean kind has no inline-prefix pattern —
            # the checkbox already encodes the value visually. The
            # label sits to the right of the checkbox as muted text so
            # the row reads "[☑] Per-corner" inline.
            span(
              `data-property-row-boolean-label` = "true",
              color = prLabelColor,
              font_size = prInputFont,
              user_select = "none",
              overflow = "hidden",
              text_overflow = "ellipsis",
              white_space = "nowrap"):
              text cfg.name
        r.appendChild(valueSlot, row)
        # The DSL's ``input`` does not natively expose ``type`` (it
        # could collide with the Nim ``type`` keyword). Apply it via
        # ``setAttribute`` so the rendered DOM is a real checkbox.
        r.setAttribute(checkboxNode, "type", "checkbox")
        createRenderEffect proc() =
          let v = cfg.booleanValue.val
          if v: r.setAttribute(checkboxNode, "checked", "")
          else: r.removeAttribute(checkboxNode, "checked")
          when defined(js):
            {.emit: [checkboxNode, ".checked = ", v, ";"].}
          r.setAttribute(checkboxNode, "data-property-row-boolean-value",
            if v: "true" else: "false")

        let toggle = proc() =
          cfg.booleanValue.val = not cfg.booleanValue.val
          commitValue()
        r.addEventListener(checkboxNode, "click", toggle)

    # This watcher belongs to the current value-slot subtree. A binding or
    # selection refresh replaces its inputs even when the readonly reason
    # stays equal, so a row-level watcher cannot initialize the new controls.
    if cfg.readOnlyReason != nil and literalInput != nil:
      createRenderEffect proc() =
        let readonly = cfg.readOnlyReason().len > 0
        if readonly: r.setAttribute(literalInput, "readonly", "")
        else: r.removeAttribute(literalInput, "readonly")
        when defined(js):
          {.emit: [literalInput, ".readOnly = ", readonly, ";"].}

  # ------------------------------------------------------------------------- #
  #  Build the value slot. When ``bindingReactive`` is supplied the build
  #  runs inside a render effect (VBIND-M2 hot-swap) so linking/unlinking a
  #  variable — or moving the selection to/from a bound element — swaps the
  #  chip and the literal control live, without the section re-mounting the
  #  row. With no ``bindingReactive`` the slot is built once from the static
  #  ``binding`` — byte-identical to before.
  #
  #  The build must run on EVERY pass of this effect, unconditionally.
  #  ``buildValueSlot`` creates nested computations — the numeric/text
  #  input's value bind, the unit-chip label bind, the colour swatch bind
  #  — and those are owned by this effect. ``updateComputation`` calls
  #  ``cleanNode`` before each re-run, which recursively disposes owned
  #  computations and unlinks them from their sources. So by the time this
  #  body runs, the previous pass's value binds are already dead. An
  #  earlier "skip the rebuild when the binding signature is unchanged"
  #  guard therefore did not save work — it permanently severed the row
  #  from its value signal. Every numeric row in the inspector froze at
  #  its mount-time value on the first selection change, which is why
  #  X / Y / W / H / opacity / font-size all read 0 (or their fallback)
  #  no matter what was selected. The guard is unsound by construction in
  #  this ownership model; if the DOM churn ever matters, the fix is to
  #  own the value-slot computations outside this effect, not to skip the
  #  rebuild.
  # ------------------------------------------------------------------------- #
  if cfg.bindingReactive != nil:
    let bindingReactive = cfg.bindingReactive
    createRenderEffect proc() =
      let active = bindingReactive()
      r.clearChildren(valueSlot)
      # Initial reads inside control construction belong to each control's
      # value effects, not to the binding decision. Tracking a numeric draft
      # here destroys its own captured pointer handle on the first move.
      untrack(proc() = buildValueSlot(active))
  else:
    buildValueSlot(cfg.binding)

  # ------------------------------------------------------------------------- #
  #  Wire the bind + more affordances. Both forward to the
  #  caller-supplied closure — Phase E.2 (variable picker) and Phase
  #  G (overflow menu) plug the real handlers in.
  # ------------------------------------------------------------------------- #
  let bindHandler = proc() =
    if cfg.onBindRequest != nil:
      let rc = measureAnchorRect(bindNode)
      cfg.onBindRequest(rc.x, rc.y, rc.w, rc.h)
  r.addEventListener(bindNode, "click", bindHandler)
  installPopoverTrigger(bindNode)

  # The row's property actions (editor spec "Property row pattern": "More
  # (⫶): overflow for Copy property, Paste property, Reset, and Right-click
  # -> Detach Variable"; "Universal Patterns": "right-click property ->
  # Copy"). The More button and a right-click on the row open the same menu.
  # It was an enabled, focusable button that no section gave a handler, so a
  # click did nothing at all.
  #
  # A paste goes through the row's own commit: the pasted value is put into
  # the control exactly as if it had been typed there, so validation, source
  # write-back, preview and undo are the ones the control already has, and a
  # value this property cannot take is refused with the row's own message.
  proc refusePaste(message: string) =
    if cfg.commitMessage != nil: cfg.commitMessage.val = message

  proc pasteValue(raw: string) =
    if not rowAlive: return
    let value = raw.strip()
    let refusal = "Cannot paste " & value & " into " & cfg.name & "."
    case cfg.kind
    of prkNumeric:
      # As if typed into the field: a number is read as the field reads it,
      # and other text is committed as typed for the property to validate,
      # or refused with its reason (``commitTypedText``).
      if value.len > 0 and numericTypedCommit != nil:
        numericTypedCommit(value)
        return
      let typed = readTypedNumber(value)
      if typed.isNone:
        refusePaste(refusal)
        return
      let (v, nextUnit, spelled) = typed.get
      let priorValue = cfg.numericValue.val
      let priorUnit = cfg.numericUnit.val
      let priorWritten = written.val
      batch(proc() =
        written.val = spelled
        cfg.numericUnit.val = nextUnit
        cfg.numericValue.val = v)
      commitValue(proc() =
        batch(proc() =
          written.val = priorWritten
          cfg.numericValue.val = priorValue
          cfg.numericUnit.val = priorUnit))
    of prkColor:
      let color = normalizedSourceColor(value)
      if color.len == 0:
        refusePaste(refusal)
        return
      let previous = cfg.colorValue.val
      cfg.colorValue.val = color
      commitValue(proc() = cfg.colorValue.val = previous)
    of prkChoice:
      var known = false
      for option in cfg.choiceOptions:
        if option.value == value: known = true
      if not known:
        refusePaste(refusal)
        return
      let previous = cfg.choiceValue.val
      cfg.choiceValue.val = value
      commitValue(proc() = cfg.choiceValue.val = previous)
    of prkText:
      let previous = cfg.textValue.val
      cfg.textValue.val = value
      commitValue(proc() = cfg.textValue.val = previous)
    of prkBoolean:
      if value notin ["true", "false"]:
        refusePaste(refusal)
        return
      let previous = cfg.booleanValue.val
      cfg.booleanValue.val = value == "true"
      commitValue(proc() = cfg.booleanValue.val = previous)

  # Reset commits an empty value through this row's own commit, which plans
  # it as removing the declaration that sets the property: the same
  # validation, write-back, preview and undo entry as a typed value.
  var resetAction: proc() {.closure.} = nil
  if cfg.resetReason != nil:
    resetAction = proc() = commitText("")
  let actionsConfig = PropertyActionsConfig(
    name: cfg.name,
    clipboard: cfg.clipboard,
    copyValue: proc(): string = currentCssValue(),
    copyProperty: cfg.cssProperty,
    paste: proc(value: string) = pasteValue(value),
    unavailableReason: proc(): string =
      if cfg.cssProperty.len == 0:
        "Nothing can be pasted into this row."
      elif cfg.readOnlyReason != nil: cfg.readOnlyReason()
      else: "",
    resetReason: cfg.resetReason,
    reset: resetAction,
    detach: cfg.onDetachRequest,
    isBound: proc(): bool =
      if cfg.bindingReactive != nil: cfg.bindingReactive().isSome
      else: cfg.binding.isSome)
  # Mounted on first use, owned by the row: the inspector has dozens of rows
  # and almost none of their menus are ever opened.
  let rowOwner = getOwner()
  var actionsMenu: PropertyActionsMenu[E]
  var actionsMounted = false
  proc toggleActions() =
    if not rowAlive: return
    if cfg.onMore != nil:
      cfg.onMore()
      return
    if not actionsMounted:
      actionsMounted = true
      runWithOwner(rowOwner, proc() =
        actionsMenu = mountPropertyActionsMenu[R, E](r, root, moreNode, actionsConfig))
    if actionsMenu.state.isOpen.val: actionsMenu.close()
    else: actionsMenu.open()
  r.addEventListener(moreNode, "click", proc() = toggleActions())
  installPopoverTrigger(moreNode)
  r.addEventListener(root, "contextmenu", proc(ev: auto) =
    mixin preventDefault
    # Inside the row's text field the browser's own Cut / Copy / Paste menu
    # is what the user is asking for.
    if isEditableEventTarget(ev): return
    when compiles(ev.preventDefault()):
      ev.preventDefault()
    elif defined(js):
      proc prevent(event: typeof(ev)) {.importjs: "#.preventDefault()".}
      prevent(ev)
    if actionsMounted and actionsMenu.state.isOpen.val: return
    toggleActions())

  # Section search (editor spec "Section catalogue": "filters sections by
  # name and properties by label ... highlight the matched rows"). The row
  # registers its label and CSS property with the section it is mounted in.
  let search = registerInspectorSearchText(cfg.name & " " & cfg.cssProperty)
  # The section's raw CSS commits each declaration through the row that
  # edits its property (editor spec "Universal Patterns": Raw CSS toggle).
  registerSectionCssRow(cfg.sourceWiring)
  if search != nil:
    let searchable = cfg.name & " " & cfg.cssProperty
    createRenderEffect proc() =
      let hit = searchTextMatches(searchable, search.query())
      r.setAttribute(root, "data-inspector-search-match",
        if hit: "true" else: "false")
      r.setStyle(root, "background-color", if hit: prSearchMatchBg else: "")

  # ------------------------------------------------------------------------- #
  #  Phase G+1: the bind/scope slot's scope half.
  #
  #  The spec's slot 3 is "Bind/scope — the source-scope mini-picker
  #  (Local / Shared / Component schema / Theme token)". Phases D-H
  #  built the bind side and left the scope side out, which is why the
  #  sections had no way to express which source an edit modifies.
  #
  #  Rendered with ``renderCompactChoiceRow`` at ``visibleLimit = 1``,
  #  the same call shape the old inspector's row used — the head of
  #  the ordered scope list is visible and the rest is in the overflow
  #  popup, which is the spec's "common scopes remain visible, overflow
  #  lists less common or read-only scopes".
  #
  #  Choosing a scope also RE-COMMITS at the new scope. The old row did
  #  this (its ``scopeChoiceHandler`` called ``commitScope``, which
  #  wrote the value), and it is the behaviour
  #  ``e2e_style_manager_scope_choices_update_real_preview`` describes:
  #  clicking "Apply shared class scope for padding" changes the
  #  rendered padding. A picker that only records a preference and
  #  waits for the next keystroke would look inert.
  # ------------------------------------------------------------------------- #
  var scopeStrip: E
  var hasScopeStrip = false
  if cfg.scopeOptions != nil:
    # The scope chip sits on the field's own line, after the field: one
    # property, one row (it had a line of its own under every field). A
    # row in a side-by-side pair is too narrow for both, so there the line
    # wraps and the chip drops under the field (browser.nim, "scope chip").
    let scopeOptionsThunk = cfg.scopeOptions
    let rowName = cfg.name
    proc thenCommit(inner: proc()): proc() =
      ## Its own proc so each chip keeps its own ``inner``: a closure
      ## made in the loop below would share one environment across the
      ## iterations and every chip would run the last chip's callback.
      result = proc() =
        if inner != nil: inner()
        commitValue()
    # Detach (editor spec "Inspector UI for Shared Properties": a shared
    # property shows "[Detach]", which "breaks the element out of the shared
    # value and gives it an inline override"; "Edit Routing -- Detach from
    # token": only this element changes). Choosing the local-instance chip
    # already re-commits the row's current value there, which is exactly
    # that override, so Detach is that chip's own action, offered by name
    # while the row commits at a shared scope and the local instance can be
    # written. It is updated from the strip's own option snapshot below
    # rather than by a second scope computation per row.
    var detachNode: E
    var detachAction: proc() = nil
    let detachEl = ui(r):
      tdiv(
        ref = detachNode,
        role = "button",
        tabindex = "0",
        `data-property-row-detach` = "true",
        display = "none",
        align_items = "center",
        height = prInputHeight,
        padding = "0 4px",
        color = prMoreColor,
        font_size = "10px",
        cursor = "pointer",
        user_select = "none",
        white_space = "nowrap"):
        text "Detach"
    proc detach() =
      # Run a reference of our own. The action chooses the local scope, and
      # the selection change that follows rebuilds the scope options, which
      # reassigns `detachAction`: called through the variable, the running
      # closure's environment was freed under it (ARC/ORC) and the commit it
      # makes next read a freed row config. `callOwned` (choice_row.nim,
      # which guards the chips' own handlers) takes it as a `sink`, a counted
      # reference; a plain `let` copy may be inferred a cursor and is not.
      if detachAction != nil: callOwned(detachAction)
    r.addEventListener(detachNode, "click", proc() = detach())
    bindChoiceKeyboard(r, detachNode, true, proc() = detach())
    proc scopeAttr(option: CompactChoiceOption; name: string): string =
      for (key, value) in option.dataAttrs:
        if key == name: return value
    var initialOptionCount = 0
    proc wrappedScopeOptions(): seq[CompactChoiceOption] =
      result = scopeOptionsThunk()
      initialOptionCount = result.len
      var shared = -1
      var local = -1
      for i, option in result.mpairs:
        option.onChoose = thenCommit(option.onChoose)
        let kind = option.scopeAttr("data-source-scope-kind")
        if kind == $sskLocalInstance:
          if option.enabled: local = i
        elif option.selected and kind.len > 0:
          shared = i
      if shared >= 0 and local >= 0:
        detachAction = result[local].onChoose
        let label = "Detach " & cfg.cssProperty & " from " &
          result[shared].scopeAttr("data-source-scope-label")
        r.setAttribute(detachNode, "aria-label", label)
        r.setAttribute(detachNode, "title", label)
        r.setStyle(detachNode, "display", "inline-flex")
      else:
        detachAction = nil
        r.setStyle(detachNode, "display", "none")
    r.appendChild(scopeSlot, detachEl)
    let strip = renderCompactChoiceRow[R, E](r, "",
      "Choose source scope for " & rowName, wrappedScopeOptions,
      visibleLimit = 1, labelWidth = "0", minHeight = prInputHeight)
    r.setAttribute(strip.root, "data-property-row-scope-selector", "true")
    # Kept from the old row so a selector that knows the legacy
    # inspector still resolves the control in the new one.
    r.setAttribute(strip.root, "data-inspector-scope-selector", "true")
    r.setAttribute(strip.root, "data-compact-choice-strip", "true")
    # The strip has just resolved its initial options. Resolving the whole
    # scope/admission graph a second time solely to count it duplicates work.
    r.setAttribute(strip.root, "data-source-scope-count", $initialOptionCount)
    r.appendChild(scopeSlot, strip.root)
    scopeStrip = strip.root
    hasScopeStrip = true

  # Shared edits expose their actual destination and mapped impact before the
  # next value commit. This projection never plans or writes source itself.
  if cfg.sourceScopeChoices != nil:
    var impactText: E
    let impact = ui(r):
      tdiv(`data-property-source-impact` = cfg.cssProperty,
           display = "none", width = "100%", min_width = "0",
           box_sizing = "border-box",
           padding = "4px 6px", border_radius = "4px",
           background_color = "var(--isonim-bg-surface, #F2EFE9)",
           color = "var(--isonim-text-secondary, #4A4742)", font_size = "10px",
           line_height = "1.4", overflow_wrap = "anywhere"):
        span(ref = impactText, white_space = "pre-line"): text ""
    r.appendChild(root, impact)
    let sourceScopes = cfg.sourceScopeChoices
    let selectedScope = cfg.selectedSourceScope
    createRenderEffect proc() =
      let selected = if selectedScope != nil: selectedScope() else: none(SourceScopeChoice)
      var descriptions: seq[string]
      for choice in sourceScopes():
        if choice.kind in {sskLocalInstance, sskStoryFixture}: continue
        let active = selected.isSome and selected.get.kind == choice.kind
        if not choice.editable and not active: continue
        let owner = if choice.ownerLabel.len > 0: choice.ownerLabel else: choice.label
        var location = choice.sourceFile
        if location.len > 0 and choice.sourceLine > 0:
          location.add ":" & $choice.sourceLine
        if choice.schemaKey.len > 0:
          if location.len > 0: location.add " · "
          location.add choice.schemaKey
        if location.len == 0: location = "Source mapping unavailable"
        var uses = choice.affectedComponents
        for story in choice.affectedStories:
          let label = story.group & " / " & story.name
          if label notin uses: uses.add label
        let count = if choice.usageCount > 0: $choice.usageCount & " mapped uses"
          else: "Usage count unavailable"
        let mapped = if uses.len > 0: uses.join(", ") else: "Mapped uses unavailable"
        descriptions.add choice.label & (if active: " (selected)" else: " (available)") &
          " — " & owner & "\n" & location & "\n" & count & ": " & mapped &
          "\nOther uses of this shared source may change."
      r.setTextContent(impactText, descriptions.join("\n\n"))
      r.setStyle(impact, "display", if descriptions.len > 0: "block" else: "none")
      # Where the value is written, on the scope chip's tooltip. The impact
      # box above stays for rows without a chip; the Inspector hides it.
      if hasScopeStrip:
        var details = sourceScopeDetails(selected)
        if descriptions.len > 0: details.add "\n\n" & descriptions.join("\n\n")
        r.setAttribute(scopeStrip, "title", details)

  if hasScopeStrip and cfg.sourceScopeChoices == nil and
      cfg.selectedSourceScope != nil:
    let selectedOnly = cfg.selectedSourceScope
    createRenderEffect proc() =
      r.setAttribute(scopeStrip, "title", sourceScopeDetails(selectedOnly()))

  # ------------------------------------------------------------------------- #
  #  Phase G+1: the refusal line.
  #
  #  ``commitMessage`` is non-empty exactly when the last commit was
  #  refused — read-only workspace, no adapter, a non-editable scope, a
  #  rejected value. The line is ``display: none`` while it is empty,
  #  so an accepted edit leaves the row looking as it did.
  #
  #  This is the whole point of the phase. The founder's report was
  #  "nothing happens"; a row that refuses in silence and a row that
  #  does nothing are the same row from the outside.
  # ------------------------------------------------------------------------- #
  if cfg.commitMessage != nil:
    let messageSignal = cfg.commitMessage
    let messageEl = ui(r):
      tdiv(
        ref = messageNode,
        `data-property-row-message` = "true",
        role = "status",
        `aria-live` = "polite",
        # Directly under the field and aligned with its left edge, with
        # room below, so it reads as belonging to this field and not to
        # the next one (Nikolay, 2026-12-05).
        padding = "2px 0 8px",
        font_size = "11px",
        line_height = "14px",
        color = prMessageColor):
        text ""
    r.appendChild(root, messageEl)
    createRenderEffect proc() =
      let refusal = messageSignal.val
      let reason = if cfg.readOnlyReason != nil: cfg.readOnlyReason() else: ""
      let text = if refusal.len > 0: refusal else: reason
      r.setTextContent(messageNode, text)
      r.setAttribute(messageNode, "data-property-row-message-visible",
        if text.len > 0: "true" else: "false")
      r.setStyle(messageNode, "color",
        if refusal.len > 0: prMessageColor else: "var(--isonim-text-muted, #646058)")
      r.setStyle(messageNode, "opacity",
        if refusal.len > 0: "1" else: "0.78")
      r.setStyle(messageNode, "display", if text.len > 0: "block" else: "none")

  if cfg.kind == prkText and cfg.cssProperty.len > 0:
    # A valid value that does not do what it says (editor spec "Value
    # validation"): said here, and the edit stands.
    let noteEl = ui(r):
      tdiv(ref = noteNode, `data-property-row-note` = "true",
        role = "status", `aria-live` = "polite",
        display = "none", padding = "2px 0 8px", font_size = "11px",
        line_height = "14px", color = prNoteColor):
        text ""
    r.appendChild(root, noteEl)
    createRenderEffect proc() =
      let note = cssValueNote(cfg.cssProperty, cfg.textValue.val)
      r.setTextContent(noteNode, note)
      r.setStyle(noteNode, "display", if note.len > 0: "block" else: "none")

  if cfg.readOnlyReason != nil:
    createRenderEffect proc() =
      let reason = cfg.readOnlyReason()
      r.setAttribute(root, "data-property-row-readonly", if reason.len > 0: "true" else: "false")
      r.setAttribute(root, "data-property-row-readonly-reason", reason)
    when defined(js):
      {.emit: ["""(function(root,slot) {
        if(!slot || !slot.addEventListener) return;
        function guard(event) {
          if(root.getAttribute('data-property-row-readonly') !== 'true') return;
          const target=event.target,closest=selector=>target && target.closest && target.closest(selector);
          // Disclosure and uncommitted inspection drafts do not edit source.
          // Their Apply callback independently checks the current owner/reason.
          if(closest('[data-property-row-swatch]') || closest('[data-color-popover]')) return;
          if(closest('[data-choice-group-trigger]')) return;
          if(closest('[data-choice-group-popup]') && event.type==='keydown' && ['ArrowUp','ArrowDown','Home','End','Tab','Escape'].includes(event.key)) return;
          const input=closest('input,textarea');
          if(input && input.readOnly) {
            if(event.type==='pointerdown' || event.type==='click') return;
            if(event.type==='keydown' && (['ArrowLeft','ArrowRight','Home','End'].includes(event.key) ||
                ((event.ctrlKey || event.metaKey) && ['a','c'].includes(event.key.toLowerCase())))) return;
          }
          if(event.type==='keydown' && ['Tab','Escape'].includes(event.key)) return;
          event.preventDefault();event.stopImmediatePropagation();
        }
        slot.addEventListener('pointerdown',guard,true);slot.addEventListener('click',guard,true);slot.addEventListener('keydown',guard,true);
        slot.__isonimReadOnlyCleanup=()=>{slot.removeEventListener('pointerdown',guard,true);slot.removeEventListener('click',guard,true);slot.removeEventListener('keydown',guard,true);};
      })(""",root,",",valueSlot,");"].}
      onCleanup(proc() = {.emit: ["if (",valueSlot,".__isonimReadOnlyCleanup) ",valueSlot,".__isonimReadOnlyCleanup();"].})

  r.appendChild(parent, root)
  result = root

proc mountPropertyRowPair*[R, E](r: R; parent: E;
    left, right: PropertyRowConfig): tuple[left: E, right: E] =
  ## Two fields side by side, as Figma pairs X|Y, W|H and opacity|radius.
  ##
  ## Pairing is not decoration. A 320px panel showing one full-width field
  ## per line spends most of its width on empty space and most of its height
  ## on rows -- the Typography section alone ran to eleven of them, so the
  ## sections below it were off screen. Two columns halves that, and the
  ## pairs are the ones a designer reads together anyway: a width without
  ## its height is half a question.
  var leftHost, rightHost: E
  let row = ui(r):
    tdiv(`data-property-row-pair` = "true",
          display = "flex", flex_direction = "row",
          align_items = "flex-start", gap = "6px",
          width = "100%"):
      tdiv(ref = leftHost, display = "flex", flex = "1 1 0",
            min_width = "0", flex_direction = "column")
      tdiv(ref = rightHost, display = "flex", flex = "1 1 0",
            min_width = "0", flex_direction = "column")
  r.appendChild(parent, row)
  (r.mountPropertyRow(leftHost, left), r.mountPropertyRow(rightHost, right))
