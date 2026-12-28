## Phase G+1 — source-edit writeback for the section-based inspector.
##
## Phase A demolished the 12-sub-tab inspector and Phases B–H rebuilt
## the chrome as twelve ``section_*.nim`` widgets. The writeback did
## not come with it: not one section passed ``onChange`` to
## ``mountPropertyRow``, ``shell.nim``'s ``inspectorPropertyEditHandler``
## was never called, and typing a value in the mounted inspector was a
## silent no-op — no staging, no diagnostic, no refusal.
##
## This module is the missing half. It is deliberately a *transcription*
## of the decision ``component_edit.nim::renderPropertyInput`` already
## makes, not a second opinion about it. Two implementations that
## disagree about which source scope owns a property would disagree in
## exactly the cases nobody has a test for, so the scope-selection rule
## and the commit dispatch below are copied verbatim from that proc
## (``component_edit.nim`` ~1884-1935) and the correspondence is called
## out at each site. When that rule changes, both must change together;
## the old path is still mounted nowhere but is still the reference.
##
## Layering: this module imports ``viewmodels`` and ``choice_row`` but
## NOT ``property_row``, so ``property_row`` can import it for the
## wiring type without a cycle. It owns no view markup — it hands the
## row a thunk of choice chips, a commit closure, and two signals.
##
## Test fixture: ``tests/test_editor_viewmodels.nim`` §"inspector
## section writeback".

import std/[options, strutils, times, monotimes]

import isonim/core/signals
from isonim/core/batch import untrack
import isonim/core/nondet
import isonim/editor/types
import isonim/editor/property_labels
import isonim/editor/refusal_log
import isonim/editor/viewmodels
import isonim/editor/editable_cells
import isonim/editor/numeric_expression
import isonim/editor/views/choice_row

# --------------------------------------------------------------------------- #
#  Scope labelling.
#
#  ``sourceScopeAbbrev`` / ``sourceScopeRiskLabel`` are private `func`s in
#  ``component_edit.nim``. They are pure enum→string maps and importing
#  that 5000-line module to reach them would pull the whole legacy
#  inspector into every section. Transcribed instead, with the same
#  strings, so a chip in the new inspector reads identically to a chip
#  in the old one.
# --------------------------------------------------------------------------- #

func sourceScopeAbbrev*(kind: SourceScopeChoiceKind): string =
  ## The scope chip's word. Whole words, one spelling everywhere (they
  ## were three-letter codes -- Loc, Cls, Tok -- that read as noise).
  case kind
  of sskLocalInstance: "Local"
  of sskStoryFixture: "Fixture"
  of sskComponentSchemaApi: "Schema"
  of sskSharedClass: "Class"
  of sskComponentToken: "Token"
  of sskSemanticToken: "Semantic"
  of sskGlobalPrimitiveToken: "Primitive"

func sourceScopeDetails*(selected: Option[SourceScopeChoice]): string =
  ## Where the scope a field commits at lives: the scope chip's tooltip.
  ## These lines used to sit under every field as a note.
  if selected.isNone: return "It is not known what a change here applies to."
  let choice = selected.get
  result = choice.label
  if choice.ownerLabel.len > 0: result.add " \xC2\xB7 Owner: " & choice.ownerLabel
  if choice.sourceFile.len > 0:
    result.add "\nSource: " & choice.sourceFile
    if choice.sourceLine > 0: result.add ":" & $choice.sourceLine
  elif choice.schemaKey.len > 0:
    result.add "\nSchema: " & choice.schemaKey
  result.add "\nKnown uses: " &
    (if choice.usageCount > 0: $choice.usageCount else: "unknown")

func sourceScopeRiskLabel*(risk: SourceScopeRiskLevel): string =
  case risk
  of ssrNone: "none"
  of ssrLow: "low"
  of ssrMedium: "med"
  of ssrHigh: "high"

func sourceScopeApplyLabel*(kind: SourceScopeChoiceKind): string =
  ## The verb form used in the chip's ``aria-label``. Matches the old
  ## row's "Apply <label> source scope for <property>" phrasing, which
  ## is what ``e2e_style_manager_scope_choices_update_real_preview``
  ## resolves ("Apply local instance scope for padding").
  case kind
  of sskLocalInstance: "local instance"
  of sskStoryFixture: "story fixture"
  of sskComponentSchemaApi: "component schema"
  of sskSharedClass: "shared class"
  of sskComponentToken: "component token"
  of sskSemanticToken: "semantic token"
  of sskGlobalPrimitiveToken: "global primitive token"

# --------------------------------------------------------------------------- #
#  Property + scope resolution.
# --------------------------------------------------------------------------- #

proc inspectorProperty*(vm: EditorVM; property: string): Option[PropertyInfo] =
  ## The selected element's ``PropertyInfo`` for ``property``, or
  ## ``none`` when nothing is selected or the element does not expose
  ## it. The sections address properties by CSS name (the same string
  ## they already pass to ``inspectorBindingThunk``), so the lookup is
  ## by name rather than by index.
  # Not copied: the rows ask this several times per row on every change.
  for prop in vm.inspector.selectedElement.inPlace.properties:
    if prop.name == property:
      return some(prop)
  none(PropertyInfo)

proc defaultScopeIndex*(choices: seq[SourceScopeChoice];
    prop: PropertyInfo): int =
  ## The scope a row commits at until the user picks one.
  ##
  ## 1. The scope whose owner authors the property's current value
  ##    (`SourceScopeChoice.authorsValue`), preferring one keyed by the
  ##    property's own identity. When the project cannot write that scope --
  ##    its writer refuses it, no schema entry represents it -- the default
  ##    is the head of the list (the local instance), never some other owner
  ##    the value would silently be rerouted to. A scope the project cannot
  ##    write is never the default (editor spec "Saving").
  ## 2. When no choice states that it authors the value, a property whose
  ##    provenance says a shared abstraction set it -- a shared-use count, a
  ##    token, or a project schema key it was authored under -- defaults to
  ##    the first editable non-local scope.
  ## 3. Otherwise, and in particular for a value captured off the rendered
  ##    preview with no provenance (`capturedWithoutProvenance`), the head of
  ##    the list. The capture keys every property ``<element key>.<property>``
  ##    so that a project writer can tell which element an edit is for; that
  ##    key says nothing about who set the value, and a shared owner that
  ##    merely could hold the property is offered, not pre-selected.
  ##
  ## Transcribed from the retired ``renderPropertyInput``
  ## (component_edit.nim), which accepted ``prop.schemaKey.len > 0`` on its
  ## own and took the first editable non-local scope. Once a consumer project
  ## declared an honest shared owner for a captured property (a class rule
  ## that styles the element but declares none of its padding), every edit of
  ## that row was pre-selected as a shared-rule edit and a local edit was
  ## written into the project's stylesheet.
  result = 0
  var authored = -1
  for i in 0 ..< choices.len:
    if choices[i].kind == sskLocalInstance or not choices[i].authorsValue:
      continue
    if choices[i].schemaKey.len > 0 and choices[i].schemaKey in [
        prop.schemaKey, prop.tokenName, prop.variantKey]:
      authored = i
      break
    if authored < 0:
      authored = i
  if authored >= 0:
    return if choices[authored].editable: authored else: 0
  let provenanceNamesShared = prop.sharedCount > 0 or
    prop.tokenName.len > 0 or
    (prop.schemaKey.len > 0 and
      not prop.originDetail.capturedWithoutProvenance)
  if not provenanceNamesShared:
    return
  for i in 0 ..< choices.len:
    if choices[i].kind != sskLocalInstance and choices[i].editable:
      return i

proc orderedScopeIndexes*(choices: seq[SourceScopeChoice];
    selectedIndex: int): seq[int] =
  ## VERBATIM from ``renderPropertyInput`` (component_edit.nim ~1943):
  ## local instance first, then shared class, then the selected scope
  ## if it is neither, then everything else in declaration order. The
  ## strip shows the head of this list and the overflow popup holds
  ## the tail, which is the spec's "common scopes remain visible,
  ## overflow lists less common or read-only scopes"
  ## (isonim-editor.md §"Edit Routing", ~1886).
  result = @[]
  for preferred in [sskLocalInstance, sskSharedClass]:
    for i in 0 ..< choices.len:
      if choices[i].kind == preferred and i notin result:
        result.add i
        break
  if selectedIndex >= 0 and selectedIndex notin result:
    result.add selectedIndex
  for i in 0 ..< choices.len:
    if i notin result:
      result.add i

# --------------------------------------------------------------------------- #
#  Commit.
# --------------------------------------------------------------------------- #

type
  PropertyCommitOutcome* = object
    ## The result of one row commit. ``ok`` is false for every refusal
    ## — a missing selection, a read-only workspace, an absent adapter,
    ## a non-editable scope, or a rejected value — and ``message`` is
    ## never empty when ``ok`` is false. The row renders ``message``
    ## inline; a refusal that reaches the user as blank UI is the
    ## defect this whole module exists to remove.
    ok*: bool
    message*: string
    scope*: SourceScopeChoiceKind
    committedValue*: string

func refusal(message: string; scope = sskLocalInstance): PropertyCommitOutcome =
  PropertyCommitOutcome(ok: false, message: message, scope: scope)

proc refusedEdit(diagnostics: seq[PropertyEditDiagnostic]; property: string;
    scope: SourceScopeChoiceKind): PropertyCommitOutcome =
  ## The refusal of an edit the view-model did not accept: its first message
  ## for the row, that message's detail for the console.
  for d in diagnostics:
    if d.message.len > 0:
      logRefusal(d.message, d.detail, d.file, d.line, d.property)
      return refusal(d.message, scope)
  refusal(cannotChangeText(property), scope)

proc localPreviewRefusal(elementId, domPath, property: string): string =
  ## Real preview capability check before any local transaction/cell mutation.
  ## Native and non-DOM compositions retain their existing admission boundary.
  when defined(js):
    var reason: cstring
    let id = cstring(elementId)
    let path = cstring(domPath)
    let prop = cstring(property)
    {.emit: [reason, """ = (function(id,path,property) {
      if (typeof document === 'undefined' || (!id && !path)) return '';
      for (const frame of document.querySelectorAll('iframe')) {
        try {
          // View-mode/unbridged frames cannot refuse a local declaration.
          // Check the capability before querying targets or forcing layout.
          if (typeof frame.contentWindow.__isonimLocalDeclarationRefusal !== 'function') continue;
          const doc = frame.contentDocument;
          if (!doc || !frame.getClientRects().length) continue;
          const target = (id && doc.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]')) ||
            (path && doc.querySelector(path));
          if (target)
            return frame.contentWindow.__isonimLocalDeclarationRefusal(id,path,property);
        } catch(e) {}
      }
      return '';
    })(""", id, ",", path, ",", prop, ");"].}
    result = $reason

proc applyPreviewStyle*(elementId, domPath, property, value: string;
    sourceScope = sskLocalInstance; condition = ""; rule = ""): bool
    {.discardable.} =
  ## Show the change in the preview, now. True when the preview shows it.
  ##
  ## Without this the editor accepted a value, staged it, wrote it to source --
  ## and the thing you were looking at did not move. Every part of the pipeline
  ## worked and the one signal a person actually reads was missing, which is
  ## indistinguishable from nothing having happened.
  ##
  ## **Through the project's own reactivity where it can be, on the rule where
  ## it cannot.** This used to set an inline style with
  ## `!important`, which was fast and which lied: an inline `!important`
  ## outranks every rule, so the preview showed the requested value whether or
  ## not the stylesheet could produce it. That is how a `font-size` written
  ## into a rule whose `@media` twin resets it looked correct for seven seconds
  ## and then reverted when the rebuild landed -- the editor agreeing with you
  ## about a change the site would not show.
  ##
  ## The preview now resolves the rule the cascade is actually using for this
  ## element and property, and sets the declaration there, through the CSSOM.
  ## Measured at ~4ms from the call to the recalculated pixels. Two
  ## consequences follow, and both are the point:
  ##
  ## * it no longer waits for the file. The value is on screen before the
  ##   auto-save debounce has finished, never mind the ~3s `nim js` rebuild;
  ## * a declaration the cascade discards now looks discarded, immediately,
  ##   because it is being applied where the cascade can discard it.
  ##
  ## The DOM path travels with the element id because a frame that has just
  ## loaded has NEITHER. `data-isonim-element-id` is stamped lazily by the
  ## scene-graph walk, so a document rebuilt by a rebuild carries no ids until
  ## something walks it -- which happens after the body is parsed, and
  ## therefore after it has been painted with the old value. The path is
  ## resolvable immediately, which is what lets the re-apply happen before the
  ## first paint rather than visibly after it.
  ##
  ## Recorded as well as dispatched, keyed by element and property, so a frame
  ## rebuilt before the source catches up gets the edit back on start. The
  ## records are short strings rather than the whole stylesheet, and
  ## re-applying is idempotent. They are forgotten when the preview's
  ## document is recomputed from a source that carries them
  ## (`forgetPreviewDeclarations`): a record outliving that is replayed over
  ## a later write made by a path that records nothing.
  ##
  ## A responsive override (``condition``, a `@media` prelude) is set in the
  ## element's rule repeated under that condition -- the rule is added to the
  ## preview's stylesheet when it has none yet -- and is recorded under its
  ## own key, beside the element's unconditional value.
  ##
  ## ``rule`` names the rule the project's writer writes, when the editor
  ## knows it (`WorkspaceRuleDeclarations.rule`): a shared edit is shown in
  ## that rule, so the preview renders what the written file will. Without
  ## it the declaration is set on the rule the cascade uses -- importance,
  ## layers, specificity and order -- and where that cannot be told soundly
  ## (a sheet that cannot be read, a declaring rule under a condition the
  ## preview cannot evaluate, a shadow tree, an inline style that decides
  ## the property) nothing is set and this returns false: the preview is
  ## not shown a value in a rule the write may not touch, and the caller
  ## lets the write's reload show the result instead. So too for a name that
  ## is not a CSS property, with no cell behind it: an inline text edit's
  ## `text` is set on no rule, and this returns false.
  if sourceScope == sskLocalInstance and condition.len == 0 and
      localPreviewRefusal(elementId, domPath, property).len > 0: return
  when defined(js):
    # The cell first, the rule second.
    #
    # A value the DSL authored -- `padding = "12px"`, the text of a heading --
    # is a cell in this bundle's registry, and writing it is a signal write:
    # the render effect that reads it re-runs and updates that node. Nothing is
    # patched, nothing is re-serialised, and the preview is showing the
    # project's own render of the new value.
    #
    # Most of a design system is not authored that way. `.tagline`'s size comes
    # from a rule in the stylesheet, and no cell exists for it, so those fall
    # through to setting the declaration on the rule the cascade uses. The
    # fallback is not a lesser path -- it is the right answer for a value that
    # lives in CSS rather than in the block.
    let scopeName = $sourceScope
    let writeCell = proc(sceneId: cstring): bool =
      if sceneId.len == 0: return false
      setEditableValue($sceneId, property, value)
    var applied = false
    {.emit: [applied, """ = (function (writeCell) {
      // No document (a test runner): no preview, nothing to disagree with.
      if (typeof document === 'undefined' || typeof window === 'undefined') return true;
      const toJsString = (raw) => Array.isArray(raw)
        ? String.fromCharCode.apply(null, raw)
        : String(raw || '');
      const id = toJsString(""", elementId, """);
      const path = toJsString(""", domPath, """);
      const property = toJsString(""", property, """);
      const value = toJsString(""", value, """);
      const scope = toJsString(""", scopeName, """);
      const condition = toJsString(""", condition, """);
      const rule = toJsString(""", rule, """);
      if (!id || !property) return false;

      // Resolve once, here, and hand the scene id to the cell registry.
      // `data-isonim-src` is the key the `ui` macro registered the cell under,
      // stamped on the element by the same macro pass.
      const frames = [...document.querySelectorAll('iframe')];
      let target = null;
      for (const frame of frames) {
        let doc = null;
        try { doc = frame.contentDocument; } catch (e) { continue; }
        if (!doc) continue;
        target = doc.querySelector(
          '[data-isonim-element-id="' + CSS.escape(id) + '"]');
        if (!target && path) {
          try { target = doc.querySelector(path); } catch (e) {}
        }
        if (target) break;
      }
      if (!condition && scope === 'sskLocalInstance' && target &&
          writeCell(target.getAttribute('data-isonim-src') || '')) {
        return true;
      }

      // No cell: the value lives in the stylesheet. Remember it as well as
      // applying it, so a frame rebuilt before the source catches up gets it
      // back on start. Short records rather than a stylesheet, and applying
      // twice is a no-op; forgotten when the preview's document is rebuilt
      // from a source that carries them (`forgetPreviewDeclarations`).
      const store = window.__isonimPreviewDeclarations ||
        (window.__isonimPreviewDeclarations = {});
      const key = id + '|' + property + (condition ? '|' + condition : '');
      const record = { id: id, path: path, property: property, value: value,
                       scope: scope, condition: condition, rule: rule };
      // The frame's listener says whether it could show it (`applied`) and,
      // for a removal, where it removed the declaration (`removedFrom`).
      const detail = Object.assign({}, record);
      window.dispatchEvent(new CustomEvent('isonim-preview-set-declaration', {
        detail: detail
      }));
      // A removal is recorded too, as the removal of that declaration from
      // the rule it was removed from: a frame rebuilt from a document that
      // still declares it (a Reset's write requests no reload, and the
      // preview's document predates it) has to lose it again. Re-resolving
      // the rule instead would find a lower rule and remove a declaration
      // nothing removed, so a removal whose place is not known is not kept.
      // An emptied override is recorded as before: its rule is the
      // override's own.
      //
      // The records replay in the order the frame applied them: a record
      // made again moves to the end. Updated in place, a key keeps its first
      // position, and a shorthand recorded again (its removal, or a value)
      // replayed BEFORE the sides recorded since its first commit: `padding:
      // 20px` committed (its sides recorded after it as followers), then
      // Reset, replayed the sides' 20px over the removal on the next
      // rebuild. In the order applied, a replay does what the frame did --
      // a shorthand set or removed after its sides resets them in its rule,
      // a side set after its shorthand stays -- so no record needs to know
      // which properties another covers.
      delete store[key];
      if (value === '' && !condition) {
        if (detail.removedFrom) store[key] = Object.assign(record, { removedFrom: detail.removedFrom });
      } else store[key] = record;
      return detail.applied === true;
      })(""", writeCell, ");"].}
    result = applied
  else:
    # No preview to show it in, and nothing in one that could disagree.
    discard elementId
    discard property
    discard value
    discard rule
    result = true

proc forgetPreviewDeclarations*() =
  ## Forget every value `applyPreviewStyle` is keeping for a rebuilt frame:
  ## the source the preview is rebuilt from now carries them
  ## (`EditorVM.previewSourceCaughtUp`).
  ##
  ## A record answers "what must a frame rebuilt from a document that
  ## predates this edit show". Once the document is recomputed from the
  ## written source, that document answers it. Kept, the record is a value
  ## from before the write, and the reload puts it back over whatever the
  ## file says by then: an undo's `width: 300px` replayed over the reload of
  ## a canvas resize that wrote 270px. The records are keyed by element and
  ## property and every recording path replaces its own, so only a path that
  ## records nothing (the canvas resize and spacing handles, an agent
  ## proposal) ever found a stale one -- which is why it looked like content
  ## the history had seen before.
  ##
  ## A frame showing the values keeps them: this forgets what to put back, it
  ## changes no document.
  when defined(js):
    {.emit: """
      if (typeof window !== 'undefined' && window.__isonimPreviewDeclarations)
        window.__isonimPreviewDeclarations = {};
    """.}

proc previewOverrideValue*(elementId, domPath, property,
    condition: string): string =
  ## What the preview's stylesheet declares for ``property`` in the
  ## element's rule repeated under ``condition`` (a `@media` prelude), or ""
  ## when it declares nothing there. A responsive override's commit expects
  ## the source to say the same (`SourceEditPlan.expectedOldValue`), and its
  ## undo puts this value back. Outside a browser there is no preview to ask.
  when defined(js):
    var found: cstring
    let id = cstring(elementId)
    let path = cstring(domPath)
    let prop = cstring(property)
    let media = cstring(condition)
    {.emit: [found, """ = (function(id, path, property, condition) {
      if (typeof document === 'undefined' || !property || !condition) return '';
      for (const frame of document.querySelectorAll('iframe')) {
        try {
          if (typeof frame.contentWindow.__isonimOverrideValue !== 'function') continue;
          const doc = frame.contentDocument;
          const target = (id && doc.querySelector('[data-isonim-element-id="' + CSS.escape(id) + '"]')) ||
            (path && doc.querySelector(path));
          if (target) return frame.contentWindow.__isonimOverrideValue(id, path, property, condition) || '';
        } catch (e) {}
      }
      return '';
    })(""", id, ",", path, ",", prop, ",", media, ");"].}
    result = $found
  else:
    discard elementId
    discard domPath
    discard property
    discard condition

proc commitInspectorValue*(vm: EditorVM; property, rawValue: string;
    scope: SourceScopeChoiceKind): PropertyCommitOutcome =
  ## Commit ``rawValue`` for ``property`` at ``scope``.
  ##
  ## The dispatch is VERBATIM from ``renderPropertyInput``'s
  ## ``commitScope`` (component_edit.nim ~1919):
  ##
  ##   let nextValue = normalizePrimitiveInputValue(propName, <input>)
  ##   if kind == sskLocalInstance:
  ##     vm.applyInspectorValue(propName, nextValue, pesLocal)
  ##   else:
  ##     discard vm.editSharedDesignProperty(propName, nextValue, kind)
  ##
  ## where ``applyInspectorValue`` (component_edit.nim:1625) is
  ## ``vm.editCssProperty(propName, normalizePrimitiveInputValue(...),
  ## scope, peoInspector)``. The normalisation is what turns ``6*4px``
  ## into ``24px`` — ``normalizePrimitiveInputValue`` evaluates it with
  ## the numeric field's evaluator (``numeric_expression``), and it is
  ## reached here exactly as the old path reached it.
  ##
  ## What is NOT verbatim, and is the point of the exercise: the old
  ## path discarded both results. Every refusal below was already being
  ## computed and thrown away.
  let previewStarted = nondet.now()
  let element = vm.inspector.selectedElement.val
  if element.tag.len == 0:
    # Plain words: the row the message sits under already names the field.
    return refusal("Select an element first.", scope)

  let found = vm.inspectorProperty(property)
  if found.isNone:
    return refusal(cannotChangeText(property), scope)

  # A preview left changed by a read that could not put it back decides
  # nothing more: which rule an edit lands in, and whether the preview shows
  # it, are read from its rules, and those are not the page's. Refused with
  # the read's reason, in the status bar too, until it is replaced.
  if vm.previewRefusesReads():
    vm.refusePreviewRead(pcaEdit, vm.layerLabel(element.id))
    return refusal(previewCaptureFaultMessage(vm.previewCaptureFault.val), scope)

  # The permission gate, read before the edit rather than at Save.
  # `applyWorkspaceFileEdits` refuses a read-only workspace with this
  # exact sentence (viewmodels.nim:7731) but only once the user tries
  # to save, which is several interactions after the one that needs
  # the answer. Staging an edit that can never be written is itself a
  # silent failure, so the row says so at the keystroke.
  if not vm.workspacePermissions.val.writeSource:
    return refusal("This project is view-only, so changes cannot be saved.", scope)

  if vm.hasAsyncSourceProject:
    return refusal("The editor must confirm the source edit before applying it.", scope)

  if scope == sskLocalInstance:
    let reason = localPreviewRefusal(element.id, element.domPath, property)
    if reason.len > 0: return refusal(reason, scope)
  let normalized = normalizePrimitiveInputValue(property, rawValue)

  # The shorthand sides this edit's rule decides, as the source renders
  # them: returned by the edit itself, so the preview sets exactly the
  # values this commit produced.
  var followers: seq[(string, string)] = @[]
  # The rule the writer writes, when it says (`previewRule`).
  var rule = ""
  if scope == sskLocalInstance:
    let res = vm.editCssProperty(property, normalized, pesLocal, peoInspector)
    if res.status != pesAccepted:
      return refusedEdit(res.diagnostics, property, scope)
    followers = res.sideFollowers
  else:
    let res = vm.editSharedDesignProperty(property, normalized, scope)
    if res.status != pesAccepted:
      return refusedEdit(res.diagnostics, property, scope)
    followers = res.sideFollowers
    rule = res.previewRule

  # An accepted edit with no adapter is staged but unwritable. That is
  # a weaker condition than the two above — the journal is real and
  # Revert works — so it reports as a warning-shaped message rather
  # than as a rejection, but it still reports.
  if not vm.sourceAdapterReady.val:
    return PropertyCommitOutcome(ok: false,
      message: "This change is not saved. " & vm.sourceNotReadyText(),
      scope: scope, committedValue: normalized)

  # Show it. Before anything is written, before anything is debounced: the
  # value is accepted, so the preview should already look like it.
  let selected = vm.inspector.selectedElement.val
  let previewId =
    if selected.id.len > 0: selected.id
    elif selected.sourceKey.len > 0: selected.sourceKey
    else: selected.schemaKey
  if previewId.len > 0:
    var shown = applyPreviewStyle(previewId, selected.domPath, property,
      normalized, scope, rule = rule)
    # A shorthand set through the CSSOM resets every longhand in its block,
    # and a side set there wins in the CSSOM whatever the source's order: set
    # the sides the edited rule decides to what the source renders, in order
    # (`withRuleOrderedSides`).
    for (side, sideValue) in followers:
      if not applyPreviewStyle(previewId, selected.domPath, side, sideValue,
          scope, rule = rule):
        shown = false
    # The write that follows must not reload the preview out from under this
    # -- unless the preview could not show it (`applyPreviewStyle`): then that
    # reload is what shows the written result.
    if shown: vm.previewShowsPendingEdits.val = true
    else: vm.previewMissesPendingEdits.val = true

  # The edit is staged; the browser layer debounces it into a write. Placed
  # after every refusal so a rejected edit never schedules one.
  if scope != sskLocalInstance:
    vm.recordEditorTiming(epbkPropertyEditPreview,
      int(max(0'i64, (nondet.now() - previewStarted).inMilliseconds)), "source-plan:" & property)
  vm.noteCommitForAutoSave()

  PropertyCommitOutcome(ok: true, message: "", scope: scope,
    committedValue: normalized)

# --------------------------------------------------------------------------- #
#  Row wiring — what a section hands to ``mountPropertyRow``.
# --------------------------------------------------------------------------- #

type
  InspectorRowWiring* = object
    ## One property row's connection to the source-edit pipeline.
    ## Built once per row by ``inspectorRowWiring`` and splatted into
    ## ``PropertyRowConfig`` by the row constructors. A zeroed value
    ## (``cssProperty == ""``) leaves the row exactly as it behaved
    ## before Phase G+1, which is what the widget's own test fixture
    ## and any non-inspector caller get.
    cssProperty*: string
    scopeSelected*: Signal[SourceScopeChoiceKind]
    commitMessage*: Signal[string]
    commitRejected*: Signal[int]
      ## Bumped every time a commit is REFUSED. The row snapshots this
      ## counter around its call to `commit` and, when it advances, puts its
      ## own control back the way it was. Without it a refused edit left the
      ## typed value sitting in the field: the panel said 42, the element was
      ## still 34, and the only thing saying so was a one-line message the
      ## eye slides past. A control that keeps a value the system rejected is
      ## lying about the document.
    scopeOptions*: proc(): seq[CompactChoiceOption]
    sourceScopeChoices*: proc(): seq[SourceScopeChoice]
      ## Read-only destinations; choosing one may immediately commit a value.
    selectedSourceScope*: proc(): Option[SourceScopeChoice]
      ## Optional read-only projection of the exact choice used by commit.
    commit*: proc(value: string)
    authoredValue*: proc(): string {.closure.}
    numericCssValue*: proc(value: string): string {.closure.}
    numericFormat*: proc(value: float): string {.closure.}
      ## Optional numeric display-to-CSS adapter; nil preserves ordinary rows.
    readOnlyReason*: proc(): string {.closure.}
      ## Why the row cannot be edited now, or "". Reactive; asked while drawing.
    logReadOnly*: proc(shown: string) {.closure.}
      ## Logs the technical side of `readOnlyReason` when a change was just
      ## refused with it (``shown``); nothing when another reason was shown.
      ## Call it through `logReadOnlyRefusal`, never while drawing.
    unmeasured*: proc(): string {.closure.}
      ## Why the preview's capture did not read the row's value at rest
      ## (``PropertyInfo.unmeasured``), where the source states no
      ## declaration either: a numeric row then shows nothing. Nil or "":
      ## the row shows its value.
    commitAsync*: proc(value: string; done: proc(ok: bool) {.closure.}) {.closure.}
    clipboard*: Signal[PropertyClipboardEntry]
      ## The editor's property clipboard, behind the row's Copy property /
      ## Paste property actions. Nil (a zeroed wiring) leaves them disabled.
    resetReason*: proc(): string {.closure.}
      ## Why the row's Reset cannot run now, or "" when the empty commit it
      ## makes would be admitted and written (`propertyResetRefusal` at the
      ## scope the row commits at). Reads source files: ask it when the user
      ## reaches for Reset, untracked. Nil (a zeroed wiring) disables Reset.
    resetAdmission*: proc(): string {.closure.}
      ## `resetReason` without the question that reads source files, for a
      ## control that shows Reset's availability reactively.

proc logReadOnlyRefusal*(wiring: InspectorRowWiring; shown: string) =
  ## The user tried a change and was told ``shown``.
  if wiring.logReadOnly != nil: wiring.logReadOnly(shown)

proc inspectorRowWiring*(vm: EditorVM; property: string): InspectorRowWiring =
  ## Wire one row to ``property``.
  ##
  ## ``scopeSelected`` seeds lazily: the scope choices depend on the
  ## selected element, which changes under the row, so the thunk
  ## recomputes ``defaultScopeIndex`` on every read and only honours a
  ## user's explicit pick while it stays applicable. That mirrors the
  ## old row, which recomputed the whole strip each time the inspector
  ## re-rendered a property.
  let capturedProperty = property
  let selected = createSignal(sskLocalInstance)
  let userPicked = createSignal(false)
  let message = createSignal("")
  let rejected = createSignal(0)

  proc selectedPreviewRefusal(property: string): string =
    # The selected element's id and path, read in place (`inPlace`).
    localPreviewRefusal(vm.inspector.selectedElement.inPlace.id,
      vm.inspector.selectedElement.inPlace.domPath, property)

  proc currentChoices(found: Option[PropertyInfo]): seq[SourceScopeChoice] =
    if found.isNone: return @[]
    result = vm.sourceScopeChoices(found.get)
    if not vm.hasAsyncSourceProject:
      discard vm.viewport.val
      discard vm.previewRenderedWidth.val
      discard vm.preview.sourceGeneration.val
      let reason = selectedPreviewRefusal(capturedProperty)
      if reason.len > 0:
        for choice in result.mitems:
          if choice.kind == sskLocalInstance:
            choice.editable = false
            choice.reason = reason
            choice.detail = ""

  proc effectiveScope(choices: seq[SourceScopeChoice];
      found: Option[PropertyInfo]): SourceScopeChoiceKind =
    if choices.len == 0:
      return sskLocalInstance
    if userPicked.val:
      for choice in choices:
        if choice.kind == selected.val:
          return selected.val
    if found.isNone:
      return sskLocalInstance
    let idx = defaultScopeIndex(choices, found.get)
    if idx >= 0 and idx < choices.len: choices[idx].kind else: sskLocalInstance

  proc effectiveScope(): SourceScopeChoiceKind =
    let found = vm.inspectorProperty(capturedProperty)
    effectiveScope(currentChoices(found), found)

  proc commit(value: string) =
    let outcome = commitInspectorValue(vm, capturedProperty, value,
      effectiveScope())
    message.val = outcome.message
    if not outcome.ok:
      rejected.val = rejected.val + 1

  proc scopeChoiceHandler(choice: SourceScopeChoice): proc() =
    # Each displayed choice owns its callback values; capturing loop variables
    # would make every chip act on the last choice in the list.
    result = proc() =
      if choice.editable:
        selected.val = choice.kind
        userPicked.val = true
        message.val = ""
      else:
        message.val =
          if choice.reason.len > 0: choice.reason
          else: ScopeUnavailableText

  proc scopeOptions(): seq[CompactChoiceOption] =
    let found = vm.inspectorProperty(capturedProperty)
    let prop = if found.isSome: found.get else: PropertyInfo()
    # One snapshot for this operation, not a cache across renders or commits.
    let choices = currentChoices(found)
    if choices.len == 0:
      return @[]
    let active = effectiveScope(choices, found)
    var selectedIndex = -1
    for i in 0 ..< choices.len:
      if choices[i].kind == active:
        selectedIndex = i
        break
    result = @[]
    # Every chip refers to the same selection/story. Signal reads return
    # value snapshots on JS; do not copy the complete element per option.
    let targetId = vm.inspector.selectedElement.inPlace.id
    let story = vm.selectedStory.val
    let storyLabel = story.group & " / " & story.name
    for i in orderedScopeIndexes(choices, selectedIndex):
      let choice = choices[i]
      let kind = choice.kind
      let editable = choice.editable
      let label = choice.label
      let risk = choice.riskLevel.sourceScopeRiskLabel()
      # A disabled chip cannot be chosen, so its click never reaches
      # `scopeChoiceHandler`'s message: the reason travels on the chip
      # itself, where the pointer and assistive technology find it.
      var refusalAttrs: seq[(string, string)] = @[]
      if not editable and choice.reason.len > 0:
        refusalAttrs = @[("title", choice.reason),
          ("data-source-scope-reason", choice.reason)]
      result.add CompactChoiceOption(
        label: label & (if kind == sskSemanticToken and prop.tokenName.len > 0: " " & prop.tokenName else: "") & " " & risk &
          (if kind == sskSemanticToken and prop.nativeSourceToken: ". Known direct matches; inherited or unsupported references may also change." else: ""),
        shortLabel: (if kind == sskSemanticToken and prop.nativeSourceToken: prop.tokenName else: kind.sourceScopeAbbrev()) &
          (if kind in {sskSharedClass,sskSemanticToken} and choice.usageCount > 0: "·" & $choice.usageCount & (if prop.nativeSourceToken: "+" else: "") else: ""),
        # Same phrasing as the old row so a caller (or a test) that
        # knows one knows the other.
        ariaLabel: "Apply " & kind.sourceScopeApplyLabel() &
          " scope for " & capturedProperty,
        selected: i == selectedIndex,
        enabled: editable,
        dataAttrs: @[("data-source-scope-editable",
          if editable: "true" else: "false"),
          ("data-source-scope-kind", $kind),
          ("data-source-scope-label", kind.sourceScopeApplyLabel()),
          ("data-source-scope-schema", choice.schemaKey),
          ("data-source-scope-token", prop.tokenName),
          ("data-source-scope-count", $choice.usageCount),
          ("data-source-scope-target", targetId),
          ("data-source-scope-story", storyLabel)] &
          refusalAttrs,
        onChoose: scopeChoiceHandler(choice))

  let asyncCommit = proc(value: string; done: proc(ok: bool) {.closure.}) =
    # Sections can mount before attachSourceProject installs its connection.
    # Resolve the optional boundary when the user edits, never at row creation.
    if vm.inspectorSourceCommit != nil:
      let element = vm.inspector.selectedElement.val
      vm.inspectorSourceCommit(element, capturedProperty, value, effectiveScope(),
        proc(ok: bool; diagnostic: string) =
          message.val = diagnostic
          if not ok: rejected.val = rejected.val + 1
          done(ok))
    else:
      let before = rejected.val
      commit(value)
      done(rejected.val == before)

  proc readOnlyRefusal(): Refusal =
    if not vm.workspacePermissions.val.writeSource:
      return refused("This project is view-only, so changes cannot be saved.")
    # A value the preview's capture did not read at rest (`unmeasured`):
    # an edit would start from a value no one has seen, unless the source
    # states the declaration (`authoredValue`), which is the value at rest.
    block:
      let unmeasured = vm.inspectorProperty(capturedProperty)
      if unmeasured.isSome and unmeasured.get.unmeasured.len > 0 and
          unmeasured.get.authoredValue.len == 0:
        return refused(unmeasured.get.unmeasured)
    let ready = vm.sourceAdapterReady.val
    if not vm.hasAsyncSourceProject:
      discard vm.viewport.val
      discard vm.previewRenderedWidth.val
      discard vm.preview.sourceGeneration.val
      if effectiveScope() == sskLocalInstance:
        return refused(selectedPreviewRefusal(capturedProperty))
      return
    if not ready: return refused(vm.sourceNotReadyText())
    let property = vm.inspectorProperty(capturedProperty)
    if property.isSome and property.get.origin == poSetStyle:
      return refused(cannotChangeText(capturedProperty), InlineDeclarationDetail)
    if property.isSome and property.get.nativeEditRefusal.len > 0:
      return refused("Read-only: " & property.get.nativeEditRefusal)
    # An explicit binding that offers the property owns it even with no
    # declaration (after Reset): the worker inserts a typed value into the
    # binding's rule.
    if property.isSome and (property.get.authoredValue.len > 0 or
        property.get.nativeSourceOffered): return
    # The project offers no declaration of it for this element. Where the
    # preview's cascade says which declaration decides it, say so, as what the
    # preview measures rather than as the reason: usually that rule (one the
    # project does not opt in, or the inline style) is why a shared rule that
    # also sets it is not offered, but a producer that cannot rank a page rule
    # withholds the shared rule even where that rule itself decides.
    let decider = if property.isSome: property.get.cascadeDecider else: ""
    result = refused(cannotChangeText(capturedProperty),
      noDeclarationDetail(capturedProperty))
    if decider.len > 0:
      result.text.add " It is set by " & cascadeDeciderPhrase(decider) & "."

  proc readOnlyReason(): string = readOnlyRefusal().text

  InspectorRowWiring(
    cssProperty: capturedProperty,
    scopeSelected: selected,
    commitMessage: message,
    commitRejected: rejected,
    scopeOptions: scopeOptions,
    sourceScopeChoices: proc(): seq[SourceScopeChoice] =
      currentChoices(vm.inspectorProperty(capturedProperty)),
    selectedSourceScope: proc(): Option[SourceScopeChoice] =
      let found = vm.inspectorProperty(capturedProperty)
      let choices = currentChoices(found)
      let active = effectiveScope(choices, found)
      for choice in choices:
        if choice.kind == active: return some(choice)
      none(SourceScopeChoice),
    commit: commit, commitAsync: asyncCommit,
    clipboard: vm.inspector.propertyClipboard,
    authoredValue: proc(): string =
      let property = vm.inspectorProperty(capturedProperty)
      if property.isNone: return ""
      let found = property.get
      if found.authoredValue.len > 0: return found.authoredValue
      # Existing synchronous adapters already provide authoring units in value.
      # Unitless display transforms (such as opacity percent) remain section-owned.
      let parsed = parseCssPropertyValue(capturedProperty, found.value)
      if parsed.unit.len > 0: return found.value
      # A value that is not a number -- a reference or function
      # (`var(--space)`, `calc(100% - 8px)`), a keyword (`auto`, `normal`,
      # `inherit`) -- is shown as written by a numeric row, as a native
      # project's authored value is and as a box field shows it (editor spec
      # "Visual box model"): after the row commits it, after an undo or
      # another write puts it back, and when the row is rebuilt. A number
      # typed over it is then written. A unitless number stays
      # section-owned (opacity's percentage, a line-height ratio).
      let text = found.value.strip()
      if text.len > 0 and parseNumericDimension(text).value.isNone: text
      else: "",
    readOnlyReason: readOnlyReason,
    logReadOnly: proc(shown: string) =
      let refusal = untrack(readOnlyRefusal)
      if shown.len > 0 and refusal.text == shown:
        logRefusal(refusal.text, refusal.detail, property = capturedProperty),
    unmeasured: proc(): string =
      let property = vm.inspectorProperty(capturedProperty)
      if property.isNone or property.get.authoredValue.len > 0: return ""
      property.get.unmeasured,
    resetReason: proc(): string =
      let reason = readOnlyReason()
      if reason.len > 0: return reason
      vm.propertyResetRefusal(capturedProperty, effectiveScope()),
    resetAdmission: proc(): string =
      let reason = readOnlyReason()
      if reason.len > 0: return reason
      vm.propertyResetRefusal(capturedProperty, effectiveScope(),
        checkWrite = false))

proc commitResponsiveOverrideValue*(vm: EditorVM; property, rawValue,
    modeKey: string): PropertyCommitOutcome =
  ## Commit a responsive override of ``property`` for the mode ``modeKey``
  ## (editor spec "Full CSS Property Inspector": the Layout section's
  ## responsive overrides): the same act-time refusals, preview, history and
  ## automatic write as a row commit, through `commitResponsiveOverride`.
  let target = vm.responsiveOverrideTarget(modeKey)
  let selected = vm.inspector.selectedElement.val
  let previous = previewOverrideValue(selected.id, selected.domPath, property,
    target.breakpoint.condition)
  let outcome = vm.commitResponsiveOverride(property, rawValue, previous,
    target)
  if not outcome.ok:
    logRefusal(outcome.message, outcome.detail, property = property)
    return refusal(outcome.message, sskSharedClass)
  if not vm.sourceAdapterReady.val:
    return PropertyCommitOutcome(ok: false,
      message: "This change is not saved. " & vm.sourceNotReadyText(),
      scope: sskSharedClass, committedValue: outcome.plan.newValue)
  let previewId =
    if selected.id.len > 0: selected.id
    elif selected.sourceKey.len > 0: selected.sourceKey
    else: selected.schemaKey
  if previewId.len > 0:
    applyPreviewStyle(previewId, selected.domPath, property,
      outcome.plan.newValue, sskSharedClass, outcome.plan.breakpointCondition)
    vm.previewShowsPendingEdits.val = true
  vm.noteCommitForAutoSave()
  PropertyCommitOutcome(ok: true, message: "", scope: sskSharedClass,
    committedValue: outcome.plan.newValue)
