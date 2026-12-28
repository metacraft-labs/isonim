## IsoNim Editor — all ViewModel types.
##
## Pure state machines using IsoNim reactive primitives.
## No CSS, no colors, no rendering — only signals, memos, and enums.
## Created via withViewModel inside createRoot.

import isonim/core/nondet as nondet
import std/[algorithm, hashes, json, math, options, sequtils, sets, strutils, tables]
from std/unicode import runeLen, runeSubStr, Rune, toUTF8
import isonim/core/[signals, computation, batch]
import isonim/viewmodel
import isonim/services/[async_value, streams, actions]
import isonim/editor/types
import isonim/editor/property_labels
import isonim/editor/preview_zoom
import isonim/editor/preview_fullscreen
import isonim/editor/html_classes
import isonim/editor/css_patch
import isonim/editor/css_color_literal
import isonim/editor/css_value_grammar
import isonim/editor/numeric_expression
import isonim/editor/numeric_precision
import isonim/editor/design_review/context_policy
import isonim/editor/element_semantics
import isonim/editor/streaming_preview
import isonim/editor/selection_reread
import nim_agents/activity
from nim_everywhere/platform import parseJsonText
from nim_agents/client import AgentEvent, aekCompleted, aekThoughtChunk
import isonim/dsl/tailwind
import isonim/editor/agent_context

when defined(js):
  # `Element` only. A plain `import std/dom` collides with this module's own
  # `NodeType`, and a whole DOM namespace is more than one field's type needs.
  from std/dom import Element
  from std/jsffi import JsObject

type
  LayerIdKey* = distinct string
    ## Fast hash key for layer IDs. On the JS backend, `std/hashes.hash(string)`
    ## runs 64-bit `hashFarm` via emulated `BigInt` arithmetic, costing seconds
    ## on thousands of long CSS-path IDs; 32-bit FNV-1a with `Math.imul` avoids
    ## `BigInt` allocations while keeping full string equality on lookup.

proc `==`*(a, b: LayerIdKey): bool {.inline.} =
  string(a) == string(b)

proc hash*(k: LayerIdKey): Hash {.inline.} =
  when defined(js):
    let s = string(k)
    var h: int32 = -2128831035'i32
    let n = s.len
    var i = 0
    while i < n:
      {.emit: [h, " = Math.imul(", h, " ^ ", s, "[", i, "], 16777619) | 0;"].}
      inc i
    Hash(h)
  else:
    hashes.hash(string(k))

## Where a project mounts a story's UI, and the hook that does it.
##
## A real DOM element in the browser, and a stand-in everywhere else. The
## editor's ViewModels compile natively for their tests, so this cannot name
## `std/dom` unconditionally -- but the field must exist on both backends, or
## the record's shape would differ between them.
when defined(js):
  type PreviewMountHost* = Element
else:
  type PreviewMountHost* = RootRef

type PreviewMountHook* = proc(story: StoryRef; host: PreviewMountHost) {.closure.}
  ## Mount a story's UI into `host`, live.
  ##
  ## The project's alternative to handing the editor a string of HTML. A string
  ## cannot be edited without rewriting and recompiling the source that produced
  ## it; a mounted tree can, because the values in it are cells the editor
  ## writes and the framework's own reactivity carries the change to the DOM.
  ##
  ## The project keeps ownership of what it renders: it is handed an element
  ## inside the preview frame and decides what goes in it. The editor never
  ## parses, rewrites or re-serialises the project's markup.

import isonim/editor/style_provenance_decode
from isonim/core/graph import trackRead

export types
export streaming_preview
export style_provenance_decode

template inPlace*[T](s: Signal[T]): untyped =
  ## The value of ``s``, read as `val` reads it -- tracked inside a
  ## computation -- but not copied: for a read-only use within the
  ## expression, such as a field read, a loop over a field or a non-`var`
  ## argument.
  ##
  ## On the JS backend `val` returns a deep copy, and an `ElementRef` is a
  ## whole subtree with its matched rules. The inspector's rows ask the
  ## selected element for one property, its id or its rules several times
  ## per row each time it changes (`property_commit.inspectorRowWiring`), so
  ## every commit and every undo of an inspector value copied it hundreds
  ## of times: on the example's card, about 0.7 s of the 2 s such a step
  ## held the main thread.
  ##
  ## Keep nothing it returns past the expression: a later write of ``s``
  ## replaces the value, which the kept one no longer follows. Use `val` to
  ## keep a snapshot.
  let signalRead = s
  trackRead(signalRead)
  signalRead.value

# ===========================================================================
# All ViewModel types (single type block for forward references)
# ===========================================================================

type
  SidebarVM* = ref object of ViewModel
    groups*: Signal[seq[StoryGroup]]
    sections*: Signal[SidebarSectionExpansion]
    searchQuery*: Signal[string]
      ## M-EVP-9: real-time filter query for the sidebar story tree.
      ## Lowercased on read by ``matchesSidebarSearch`` so the
      ## case-insensitive substring check is consistent across the
      ## render effects.
    activeCategory*: Signal[Option[StoryKind]]
      ## M-EVP-9: the currently focused category (set by clicking a
      ## quick-nav icon). Used to scroll the matching section group
      ## into view and to collapse non-matching sections.
    priorExpansion*: Signal[Option[SidebarSectionExpansion]]
      ## M-EVP-9: snapshot of the expansion state taken when the
      ## search query becomes non-empty. Restored when the query is
      ## cleared so the user's manual collapse / expand state isn't
      ## lost by the filter's auto-expand behaviour.
    expandedFolders*: Signal[Table[string, bool]]
      ## Set of expanded sidebar folder keys (`"<group>/<folderPath>"`).
      ## Folders also auto-expand transiently whenever `searchQuery` matches
      ## a story inside them, without mutating this manual set.
    filteredItems*: Memo[seq[StoryGroup]]

  StoryboardCommandKind* = enum
    sckNone, sckZoomIn, sckZoomOut, sckFit

  StoryboardCommand* = object
    kind*: StoryboardCommandKind
    serial*: int ## Distinguishes repeated presses of the same control.

  StoryboardVM* = ref object of ViewModel
    ## Canvas showing screen thumbnails connected by flow arrows.
    canvasItems*: Signal[seq[CanvasItem]]
    connections*: Signal[seq[FlowConnection]]
    zoom*: Signal[float]        ## Canvas zoom level (0.25..4.0)
    panX*, panY*: Signal[float] ## Canvas pan offset
    selectedItem*: Signal[int]  ## Index into canvasItems (-1 = none)
    hoveredItem*: Signal[int]
    command*: Signal[StoryboardCommand]
      ## The chrome bar's zoom and Fit controls ask the mounted storyboard
      ## canvas, which alone knows its laid-out size and content extent, to
      ## zoom about its centre or fit its content (``requestStoryboard``).

  PreviewValueRequest* = object
    ## "Put this value on the element in the preview."
    ##
    ## Undo and redo change what the file should say, and the thing the user is
    ## looking at has to follow -- but the ViewModels cannot touch a DOM, and
    ## the code that can (`views/widgets/property_commit`) is a per-row widget
    ## with no business being driven by a global command. So the VM publishes
    ## the request and the preview view applies it, through exactly the same
    ## path a fresh edit takes.
    ##
    ## `generation` is what makes a repeat fire. Undoing and redoing the same
    ## property lands on values that alternate, and a signal comparing equal
    ## payloads would drop every second one.
    generation*: int
    elementId*, domPath*, property*, value*: string
    sourceScope*: SourceScopeChoiceKind
    followers*: seq[(string, string)]
      ## Declarations to set right after this one, in order: the shorthand
      ## sides the edit's rule decides (`sideFollowersBefore/After`).
    condition*: string
      ## The `@media` prelude of a responsive override
      ## (`SourceEditPlan.breakpointCondition`): the value is shown in the
      ## element's rule repeated under that condition, not in the rule the
      ## cascade uses at the preview width. Empty for every other edit.
    rule*: string
      ## The rule the project's writer writes, when the editor knows it
      ## (`CSSPropertyEditTransaction.previewRule`); "" otherwise.
    andThen*: seq[PreviewValueRequest]
      ## More values to show, in order, after this one and its followers, as
      ## part of the same request. Revert and Discard withdraw every edit
      ## that is not written at once, and the preview shows the value each
      ## one leaves, as undoing them one by one would
      ## (`InspectorVM.discardCssPropertyEdits`). One request rather than one
      ## per edit: the preview view decides once, for all of them, whether
      ## the preview has to be reloaded (`EditorVM.notePreviewValueApplied`),
      ## and several writes of this signal inside one `batch` would reach the
      ## view as the last of them only. The `generation` and `andThen` of
      ## these values are not read. Empty for every other request.

  BoxCanvasDraft* = object
    ## A drag of a canvas margin or padding handle that has not been released
    ## (see `InspectorVM.boxCanvasDraft`).
    handle*: string
      ## The side the handle sits on, as its longhand (`padding-top`).
    property*: string
      ## What the drag edits: ``handle``, or its shorthand (`padding`) for a
      ## drag that moves every side.
    value*: string
      ## The CSS value the drag previews; "" until the pointer has moved.
    authored*: string
      ## The dragged side's value as its field showed it at the press
      ## (`1.5rem`); the drag keeps its unit.
    selection*: string
      ## The story and element the drag was started on. A drag belongs to
      ## that selection; another one discards it.

  InspectorVM* = ref object of ViewModel
    designSystemSchema*: Signal[DesignSystemSchema]
    selectedElement*: Signal[ElementRef]
    reread*: SelectionReread
      ## When the selection is read again after a read left values out
      ## (`PropertyInfo.unmeasured`), and whether the inspector offers it.
    previewValueRequest*: Signal[PreviewValueRequest]
      ## Set by undo/redo; applied by the preview view. See
      ## `PreviewValueRequest`.
    historyNotice*: Signal[string]
      ## Why the last undo or redo moved nothing that can be seen, or "".
      ## Undoing an edit that an accepted agent proposal replaced before it
      ## was written withdraws nothing: the file keeps the proposal. The
      ## status bar says so, so the keystroke is not read as ignored.
      ## Cleared by the next undo, redo or staged edit.
    breadcrumbTrail*: Signal[seq[BreadcrumbEntry]]
      ## The status-bar element path. Display state, not selection:
      ## it is the ancestor chain of the last selection that arrived
      ## from outside the breadcrumb, and it *keeps* the entries below
      ## the selected one while the user walks it, so clicking a middle
      ## segment does not delete the way back down. The one selection
      ## stays ``selectedElement``.
    breadcrumbWalkId*: Signal[string]
      ## Non-empty while the breadcrumb itself drove the current
      ## selection. It holds the id the breadcrumb asked for, so the
      ## echo that comes back from the preview bridge (which re-selects
      ## the same element with a freshly truncated ancestor chain) is
      ## recognised as part of the same walk rather than as a new
      ## selection from outside.
    layers*: Signal[seq[ElementLayerRow]]
    layersRevision*: int
      ## Rises whenever the published fields of `layers` may have changed. The
      ## browser keeps the element list it publishes until this number changes.
    layerSearch*: Signal[string]
    sectionSearch*: Signal[string]
    preSearchExpandedSections*: seq[InspectorSection]
      ## The open/closed state the inspector had when a section search
      ## began. A search opens the sections whose rows match; clearing it
      ## puts the inspector back the way it was (``setSectionSearch``).
    propertyClipboard*: Signal[PropertyClipboardEntry]
      ## "Copy property" / "Paste property" (editor spec "Universal
      ## Patterns"). One per editor, so a value copied on one element
      ## pastes onto another.
    expandedSections*: Signal[seq[InspectorSection]]
    rawCssSections*: Signal[seq[InspectorSection]]
      ## Sections switched to raw CSS text editing by their Raw CSS toggle
      ## (editor spec "Universal Patterns": "Raw CSS toggle -- switch to raw
      ## CSS text editing for any section"). A section listed here shows its
      ## declarations as CSS text in place of its rows. Per editor session;
      ## every section starts on its rows.
    boxModelShown*: Signal[bool]
      ## Whether the Layout section's visual box model is open (editor spec
      ## "Specialized Editors": "Visual box model"; its disclosure is the
      ## `Show box model controls` button). Per editor session; closed when
      ## the editor opens.
    layoutControlsShown*: Signal[bool]
      ## Whether the Layout section's auto layout, grid, constraint and
      ## responsive override controls are open (its disclosure is the
      ## `Show layout auto grid constraint controls` button). Per editor
      ## session; closed when the editor opens.
    advancedControlsShown*: Signal[seq[string]]
      ## The properties whose specialized editor is open (editor spec
      ## "Specialized Editors": the gradient editor for `background-image`,
      ## the shadow editor for `box-shadow`, the Bezier curve editor for
      ## `transition-timing-function`; each disclosure is the `Show advanced
      ## <property> controls` button). Per editor session; every one is
      ## closed when the editor opens.
    boxCanvasDraft*: Signal[BoxCanvasDraft]
      ## The margin or padding side a canvas handle is dragging, and the
      ## value it previews (editor spec "Visual box model": "drag handles on
      ## canvas for live preview"). Empty when no drag is in progress. The
      ## preview bridge writes it; the box model shows it in its fields and
      ## commits it on release (`section_box_model`).
    boxCanvasCommit*: proc(property, value: string;
        done: proc(ok, changed: bool; message: string) {.closure.}) {.closure.}
      ## Where a canvas handle's drag is committed on release: the box
      ## model installs it while it is mounted, so the drag commits through
      ## the same row pipeline as the box model's field for that property.
      ## Nil while no box model is mounted.
    sectionsUserSet*: Signal[seq[InspectorSection]]
    revealSectionRequest*: Signal[int]
      ## Bumped when something asks for the Source section to be scrolled
      ## into view. A counter rather than a bool because the same request
      ## can be made twice and must work the second time.
      ## Sections whose open/closed state the USER decided, by clicking the
      ## header. Per-kind defaults are applied only to sections absent from
      ## this list, so selecting a second element never reverses a choice the
      ## person just made. Same shape as the Layers panel's "seed a node open
      ## the first time it is seen" rule, and for the same reason: a default
      ## that re-asserts itself is not a default, it is an override.
    focusedControlId*: Signal[string]
      ## The inspector control that last held keyboard focus, as the key the
      ## view derives from it (``data-isonim-focus-id``, or the property row
      ## and the control's accessible name). Kept after focus leaves the
      ## inspector, so a browser-history entry can be stamped with it when
      ## the editor navigates away and the control refocused on Back.
    focusRestoreRequest*: Signal[int]
      ## Bumped when ``focusedControlId`` should be given keyboard focus
      ## again (browser-history traversal back to an entry that recorded
      ## one). A counter for the same reason as ``revealSectionRequest``.
    commandPaletteHooksReady*: Signal[bool]
    expandedLayerIds*: Signal[seq[string]]
    hoveredElementId*: Signal[string]
    activeSection*: Signal[InspectorSection]
    editDiagnostics*: Signal[seq[PropertyEditDiagnostic]]
    pendingSourceEdits*: Signal[seq[SourceEditPlan]]
    sourcePreviews*: Signal[seq[CSSSourcePreview]]
    conflicts*: Signal[seq[CSSSourceConflict]]
    undoStack*: Signal[seq[CSSPropertyEditTransaction]]
    redoStack*: Signal[seq[CSSPropertyEditTransaction]]
    unwrittenUndos*: seq[CSSPropertyEditTransaction]
      ## Entries undone after their write, while the plan of that undo is
      ## still pending, as they were when undone. A new edit ends redo
      ## (`pruneCutOffRedo` and each history's own commit) and takes them off
      ## the redo stack, but does not write the undo: Revert and Discard
      ## still drop its plan, and the file keeps the edit, so they put the
      ## entry back from here (`unwrittenUndosToPutBack`). An entry whose
      ## undo is no longer pending (written, or withdrawn by a redo) is
      ## ignored and dropped the next time one is added.
    lastHistoryId*: int
      ## Last ``SourceEditPlan.historyId`` handed to a history entry. One
      ## counter for the inspector, component-property, foundation and vector
      ## histories, so ids order every entry on one timeline.
    lastWriteSequence*: int
      ## Last ``SourceWriteReceipt.sequence`` handed out.
    hasElement*: Memo[bool]
    properties*: Memo[seq[PropertyInfo]]
    filteredLayers*: Memo[seq[ElementLayerRow]]
    visibleSections*: Memo[seq[InspectorSection]]
    propertyEditors*: Memo[seq[CSSPropertyEditorVM]]
    denseRowContract*: Memo[InspectorDenseRowContract]
    largeControlContracts*: Memo[seq[InspectorLargeControlContract]]
    isDirty*: Memo[bool]
    ## CSS-specific state
    displayMode*: Signal[DisplayMode]
    flexDirection*: Signal[FlexDirection]
    selectionVisible*: Signal[bool]
      ## Phase B (2026-05-28): drives the selection-header visibility
      ## toggle (``◐``). The handler in ``renderSelectionHeader``
      ## flips this flag; downstream phases will wire it to the
      ## preview compositor + the iframe overlay. Defaults to
      ## ``true`` so first-load matches the eye-open visual state.
    propertyBindings*: Signal[Table[PropertyBindingKey, VariableBinding]]
      ## Phase E.1 (2026-05-28): per-(element × property) bindings to
      ## design-system variables. Empty when the property carries a
      ## literal value. The signal lives on the inspector so the
      ## "linked chip" UI (Phase E.2) reactively follows the current
      ## selection. Phase E.4 will mirror these bindings into the
      ## source file; for now the signal is the single source of
      ## truth at the VM layer.
    availableVariables*: Memo[seq[FoundationTokenEntry]]
      ## Phase E.1 (2026-05-28): flat list of every foundation token
      ## available to the variable picker (Phase E.3). Projects
      ## ``EditorVM.foundations.tokens`` so the picker stays in sync
      ## as foundations are edited.
    requestVariablePicker*: proc(key: PropertyBindingKey;
        x, y, w, h: float) {.closure.}
      ## VBIND-M2 link flow: shell-wired hook that opens the variable
      ## picker anchored at the ``(x, y, w, h)`` document rect for the
      ## given ``(element × property)`` key. ``nil`` until the shell
      ## mounts the picker and wires this (see ``renderEditorShell``);
      ## the inspector sections invoke it through
      ## ``requestInspectorVariablePicker``. Keeping the seam a plain
      ## rect-based callback keeps ``viewmodels`` free of any renderer /
      ## DOM dependency and lets headless tests wire their own hook.
    variableBindingHistory*: Signal[seq[PropertyBindingHistoryEntry]]
      ## VBIND-M5: previously-linked variable history, most-recent-first
      ## per (element × property). Rehydrated from the workspace sidecar
      ## in ``applyWorkspace`` and kept live as bindings are made/detached
      ## so the picker (VBIND-M6) can render a "Previously linked" group.
      ## Empty for every pilot until a binding is recorded / seeded, so it
      ## is byte-inert by default.
    bindingRevision*: int
      ## Changes on explicit binding mutation or rehydration, guarding async unlink.
    onBindingsChanged*: proc() {.closure.}
      ## VBIND-M5 SAVE SEAM: fired after ``bindPropertyToVariable`` /
      ## ``detachPropertyBinding`` mutate the persisted state. The
      ## FRAMEWORK does not touch the filesystem — the CONSUMER (pilot)
      ## wires this to snapshot ``collectWorkspaceBindingMetadata`` →
      ## ``bindingSidecarJson`` and write the sidecar wherever that pilot
      ## stores it (demo project dir, docs dev-server route, …). ``nil``
      ## (the default) is a no-op, so a pilot that never wires it — and
      ## editor_chrome / task_app, which never bind — is byte-unchanged.

  VectorEditorVM* = ref object of ViewModel
    ## Embedded vector editor for SVG symbols.
    activeTool*: Signal[VectorTool]
    symbols*: Signal[seq[VectorSymbol]]
    document*: Signal[VectorDocument]
    adapter*: Signal[VectorAdapterContract]
    diagnostics*: Signal[seq[VectorDiagnostic]]
    undoStack*: Signal[seq[VectorEditTransaction]]
    redoStack*: Signal[seq[VectorEditTransaction]]
    unwrittenUndos*: seq[VectorEditTransaction]
      ## As `InspectorVM.unwrittenUndos`, for this history.
    historySteps*: Signal[int]
      ## Counts the undo and redo steps of the vector history, written once
      ## a step is complete (its document and both stacks are current), so a
      ## reader sees an undo or redo as such: a commit changes the stacks
      ## but not this count. The vector view follows it to load the open
      ## symbol again from its file after a step it holds no canvas for.
    historyStepSymbol*: string
      ## The symbol whose edit the last undo or redo step took back or made
      ## again (its name), written before ``historySteps``. The vector view
      ## reloads the open symbol only after a step of its own edit
      ## (``openVectorSymbolSource``); the document cannot say that, since it
      ## stays the open symbol's whichever symbol's edit a step changed.
    searchFilter*: Signal[string]
    filteredSymbols*: Memo[seq[VectorSymbol]]
    selectedSymbol*: Signal[int] ## Index into symbols (-1 = none)
    isEditing*: Memo[bool]
    isDirty*: Memo[bool]
    zoom*: Signal[float]
    panX*, panY*: Signal[float]
    showGrid*: Signal[bool]
    snapToGrid*: Signal[bool]
    gridSize*: Signal[float]

  FoundationEditorVM* = ref object of ViewModel
    tokens*: Signal[seq[FoundationTokenEntry]]
    selectedCategory*: Signal[FoundationTokenKind]
    storyCategories*: Signal[set[FoundationTokenKind]]
      ## M2: category scope imposed by the currently-selected foundation
      ## story (``StoryItem.foundationCategories``). Empty = no story scope
      ## (legacy single-category behaviour: filter by ``selectedCategory``).
      ## Non-empty = the foundations view shows every token whose ``kind``
      ## is in this set, so a "Spacing & Radii" story surfaces spacing and
      ## radius tokens together while a "Colors" story hides the font
      ## tokens. Set by ``selectStory`` and reset by ``applyWorkspace``.
    selectedTokenKey*: Signal[string]
    searchFilter*: Signal[string]
    impacts*: Signal[seq[FoundationTokenImpact]]
    diagnostics*: Signal[seq[FoundationEditDiagnostic]]
    undoStack*: Signal[seq[FoundationEditHistoryEntry]]
    redoStack*: Signal[seq[FoundationEditHistoryEntry]]
    unwrittenUndos*: seq[FoundationEditHistoryEntry]
      ## As `InspectorVM.unwrittenUndos`, for this history.
    availableCategories*: Memo[seq[FoundationTokenKind]]
    filteredTokens*: Memo[seq[FoundationTokenEntry]]
    selectedToken*: Memo[FoundationTokenEntry]
    isDirty*: Memo[bool]
    hasDiagnostics*: Memo[bool]

  ComponentVariantEditorVM* = ref object of ViewModel
    variants*: Signal[seq[ComponentVariantDefinition]]
    diagnostics*: Signal[seq[ComponentVariantDiagnostic]]
    stateDiagnostics*: Signal[seq[ComponentStateCoverageDiagnostic]]
    selectedVariant*: Signal[int]
    undoStack*: Signal[seq[ComponentVariantEditHistoryEntry]]
    redoStack*: Signal[seq[ComponentVariantEditHistoryEntry]]
    unwrittenUndos*: seq[ComponentVariantEditHistoryEntry]
      ## As `InspectorVM.unwrittenUndos`, for this history.
    variantMatrix*: Memo[seq[ComponentVariantMatrixCell]]
    hasDiagnostics*: Memo[bool]

  AgentTurn* = object
    ## One prompt sent through a turn source: the question a turn answers.
    ## `number` tells a turn from the one before it, so the same text sent
    ## twice is two turns.
    number*: int
    prompt*: string
    context*: AgentPromptContext

  AgentTurnSource* = proc(turn: AgentTurn): ServiceStream[string] {.closure.}
    ## Starts a turn. The stream yields the turn's stop reason and then
    ## finishes; it fails when the transport fails, and stays open when
    ## delivery ended without a terminal event (the backend may still be
    ## running). Cancelling it silences the transport's callbacks.

  AgentTurnCall = ref object
    source: AgentTurnSource

  AgentChatVM* = ref object of ViewModel
    cancelSupported*: Signal[bool]
    activity*: Signal[ActivityTimeline]
    placeholdersDismissed*: Signal[bool]
    scrollPosition*: float
    followOutput*: bool
    pendingPromptText*: string
    promptAdmitted*: bool
    promptGeneration*: int
    controlConversationId*: Signal[string]
    messages*: Signal[seq[ChatMessage]]
    sessionStatus*: Signal[AsyncState]
    accumulatedEdits*: Signal[seq[EditRecord]]
    inputText*: Signal[string]
    connectionState*: Signal[string]
    planEntries*: Signal[seq[string]]
    toolCalls*: Signal[seq[string]]
    proposedEdits*: Signal[seq[AgentEditProposal]]
    permissionRequests*: Signal[seq[AgentPermissionRequest]]
    lastPromptContext*: Signal[AgentPromptContext]
    promptIncludesScreenshots*: Signal[bool]
    promptIncludesDomSnapshots*: Signal[bool]
    designSystemConstraints*: Signal[seq[string]]
    backend*: Signal[AgentBackendSelection]
    stopReason*: Signal[string]
    messageCount*: Memo[int]
    promptAdapter*: AgentPromptAdapter
    cancelAdapter*: AgentCancelAdapter
    asyncAgentAdapter*: bool
    promptInFlightState: Signal[bool]
      ## Set by an adapter that tracks its own flight instead of a turn source.
    turnQuestion: Signal[Option[AgentTurn]]
    turnCall: AgentTurnCall
    turn*: AsyncValue[seq[string]]
      ## The current turn of a turn source (`configureAgentTurnSource`).
    closingSessionState: Signal[bool]
    cancelAsyncAdapter*: proc() {.closure.}
    closeAdapter*: proc(done: proc(ok: bool) {.closure.}) {.closure.}
    proposalStaging*: proc(plan: var SourceEditPlan): string {.closure.}
      ## Installed by the editor that owns this chat (`adoptChat`): what the
      ## editor records on each plan of a proposal when it arrives, which is
      ## when the proposal is staged -- the agent wrote it against the source
      ## as it was then. It records the priority of the declaration the plan
      ## targets (`SourceEditPlan.expectedPriority`), so the acceptance
      ## refuses a priority that appeared or disappeared before it (editor
      ## spec "Saving"). It returns why the plan contradicts the source as it
      ## is when it arrives, or "": an `!important` the agent states that the
      ## declaration does not carry, or the converse. Nil for a chat no
      ## editor owns: its plans keep what the agent stated.

  ChatSession* = ref object
    ## One Assistant-tab chat. Each session owns its own ``AgentChatVM``
    ## (messages, proposals, permissions, …). The Assistant tab strip in
    ## ``shell.nim`` renders one tab per session; the active session is
    ## selected via ``EditorVM.activeChatId`` and exposed through the
    ## ``EditorVM.chat`` accessor below for backward compatibility with
    ## every existing ``vm.chat.*`` call site.
    id*: string
    title*: Signal[string]
    vm*: AgentChatVM

  ReviewResultsVM* = ref object of ViewModel
    violations*: Signal[seq[Violation]]
    annotations*: Signal[seq[ReviewAnnotation]]
    errorCount*: Memo[int]
    warningCount*: Memo[int]
    hasIssues*: Memo[bool]

  ProjectPreviewVM* = ref object of ViewModel
    hook*: ProjectPreviewHook
    current*: Memo[ProjectPreview]
    sourceGeneration*: Signal[int]
      ## Bumped when the PROJECT's code is replaced under a running editor --
      ## a hot bundle swap. `hook` is a closure compiled from project source,
      ## and `current` reads it as a plain field, so replacing the closure
      ## cannot invalidate the memo on its own: nothing the memo tracked
      ## changed. This signal is what the memo tracks in order to be told.
      ##
      ## It is deliberately not a hash of the project's output. The editor
      ## cannot know whether a new bundle renders differently without running
      ## it, and running it is the thing being triggered.

  FlowPlayerVM* = ref object of ViewModel
    steps*: Signal[seq[FlowStep]]
    currentStep*: Signal[int]
    playState*: Signal[PlayState]
    totalSteps*: Memo[int]
    isFirstStep*: Memo[bool]
    isLastStep*: Memo[bool]
    currentAction*: Memo[string]

  EditorVM* = ref object of ViewModel
    activeView*: Signal[EditorView]
    previousView*: Signal[EditorView]
      ## M-EVP-8: snapshot of the view that was active immediately
      ## before the vector editor opened. Restored on ESC / back
      ## affordance so the user lands back on the page or component
      ## they were in.
    vectorEditorTarget*: Signal[Option[StoryRef]]
      ## M-EVP-8: the vector-symbol story currently loaded in the
      ## vector editor (none when the editor is not open).
    vectorEditorUsages*: Signal[seq[VectorSymbolUsage]]
      ## M-EVP-8: snapshot of every Page/Component story that
      ## references the currently-edited symbol. Drives the
      ## split-vs-carousel companion panel layout.
    vectorEditorUsageIndex*: Signal[int]
      ## M-EVP-8: 0-indexed position of the active usage when the
      ## carousel variant is rendered (>3 usages). Clamps at
      ## [0, usages.len - 1]; never wraps.
    selectedStory*: Signal[StoryRef]
    editMode*: Signal[EditMode]
    surfaceSig*: Signal[Surface]
      ## TBAR-M3: top-bar surface toggle. ``sPreview`` (the default)
      ## shows the live preview workspace + property inspector;
      ## ``sSpec`` shows the brief markdown viewer and hides the
      ## right-side property panel.
    panels*: Signal[PanelVisibility]
    editorTheme*: Signal[string]
      ## Active editor UI theme: `"gold"` (Gold Dark, default) or `"light"` (Warm Light Editorial).
      ## Persisted to localStorage under `isonim-editor-theme` and mirrored onto `data-theme`.
    leftSidebarWidth*: Signal[int]
      ## 2026-05-28: drag-resizable left sidebar width. Clamps to
      ## [180, 420] via ``clampLeftSidebarWidth``. The shell.nim
      ## resize-handle JS calls ``setLeftSidebarWidth`` with the
      ## current mouse delta; a reactive effect mirrors the value
      ## back onto the sidebar element's inline width.
    rightPanelWidth*: Signal[int]
    rightSidebarTab*: Signal[RightSidebarTab]
      ## DEPRECATED Phase A — replaced by aiDrawerOpen in Phase F.
      ## The right-sidebar Manual/Assistant tab pair was demolished
      ## on 2026-05-28; the sidebar is now a single-column scroll
      ## surface and the AI chat lives in a chrome-bar-driven
      ## slide-out drawer. This signal is kept as a no-op shim so
      ## the spec-comment chat-handoff site keeps compiling. Reads
      ## are no longer observed by any renderer.
    platform*: Signal[Platform]
    allowedPlatforms*: set[PreviewBackend]
      ## M1: per-project platform allow-list mirrored from
      ## ``EditorWorkspace.allowedPlatforms`` at ``applyWorkspace`` time.
      ## Empty set = ALL platforms (default). When non-empty, the
      ## left-edge backend strip only surfaces the listed backends.
    viewport*: Signal[PreviewViewport]
    previewZoom*: Signal[PreviewZoom]
      ## PSZ-M1: how the device frame is shown in the preview area (Fit or a
      ## fixed level). Read from and written to the story URL (``zoom``).
    previewArea*: Signal[PreviewArea]
      ## PSZ-M1: the preview area's measured client box. The view reports it;
      ## Fit is recomputed from it, so a resize refits the frame.
    previewCellWidth*: Signal[float]
      ## PSZ-M3: the column width of a cell viewport's grid, in CSS pixels at
      ## the preview font. The page sets it from the terminal font it measures
      ## (``ttyCellWidthPx``); it starts at the 0.6 em estimate, which only a
      ## headless test keeps. Every cell frame size reads this one value.
    previewFullScreen*: Signal[bool]
      ## PSZ-M2: the reviewer asked for full screen. Read from and written to
      ## the story URL (``fullscreen``). It takes effect only while the web page
      ## preview is shown: see ``previewFullScreenActive``.
    previewControlsRevealed*: Signal[bool]
      ## PSZ-M2: the pointer is in the reveal corner, or keyboard focus is in the
      ## floating controls. Only read in full screen.
    workspaceId*: string
    controlInstanceId*: string
    controlStoryRevealAdapter*: proc() {.closure.}
      ## Mounted-shell scrolling after explicit successful agent story navigation.
    controlFocusAdapter*: proc(target: string): bool {.closure.}
    controlHighlightAdapter*: proc(target: string): bool {.closure.}
    controlSelectionAdapter*: proc(target: string; focus, highlight: bool): bool {.closure.}
    hasAsyncSourceProject*: bool
    sourceProjectMappings*: Signal[JsonNode]
    sourceProjectMappingDispose*: proc() {.closure.}
      ## One model-owned mapping subscription, replaced during hot reload.
      ## Pending transactions retain their mappings and operation identity.
    sourceProjectBuildInFlight*: bool
    sourceProjectOperationSerial*: int
    sourceCatalogReadWithdraw*: proc() {.closure.}
      ## Withdraws the installed source project's first catalog read; its
      ## answer, should it still arrive, then writes nothing. Opening a
      ## workspace calls it (``applyWorkspace``).
    sourceCatalogMissed*: Signal[bool]
      ## No first catalog read is running that could still make the project
      ## ready: it failed, brought none, or was withdrawn. It is not repeated,
      ## so while ``sourceAdapterReady`` is false only a reload loads the
      ## project; while that is true this says nothing.
      ## Nil until a source project is attached.
    inspectorSourceCommit*: proc(element: ElementRef; property, value: string;
      scope: SourceScopeChoiceKind; done: proc(ok: bool; diagnostic: string) {.closure.}) {.closure.}
      ## Optional asynchronous native source transaction. Completion is delivered
      ## only after source validation, build and catalog publication or rollback.
    inspectorSourceRemovalRefusal*: proc(element: ElementRef; property: string;
      scope: SourceScopeChoiceKind): string {.closure.}
      ## The native source project's statement, for the declaration that owns
      ## ``property`` on ``element``, of why its writer cannot remove it ("" when
      ## it can). Installed with ``inspectorSourceCommit``. The native worker
      ## states removal per editable declaration and ships the statement with
      ## the editable-style metadata it refreshes after every write, so this
      ## reads no source file. Nil: the connection states nothing, and Reset
      ## and Fill Delete are refused with that reason.
    sourceBindingMetadataHash*, sourceBindingMetadataSaved*: string
    sourceBindingMetadataSaving*: bool
    sourceBindingMetadataSaveAgain*: bool
      ## A metadata save is waiting on ``sourceWriteLane`` for the write
      ## that runs. Written beside the lane, which does not say whether an
      ## action's run is waiting or running; read as a plain field by hosts
      ## and tests, like ``sourceBindingMetadataSaving``.
    sourceWriteLane*: Lane
      ## The source project's writes (metadata saves, inspector edits,
      ## builds) run on it one at a time, across the attaches of one model.
    sourceBindingMetadataDirty*: Signal[bool]
      ## Nil for hosts without the opt-in project sidecar consumer.
    sourceBindingMetadataSave*: proc(done: proc(ok: bool; diagnostic: string) {.closure.}) {.closure.}
    inspectorSourceDetach*: proc(key: PropertyBindingKey; value: string) {.closure.}
    inspectorSourceHistory*: proc(redo: bool): bool {.closure.}
    controlSourceFixtures*: seq[ComponentVariantDefinition]
    controlAsyncCommandAdapter*: proc(request: JsonNode; done: proc(ok: bool; data: JsonNode) {.closure.}) {.closure.}
    controlSourceTransport*: proc(request: JsonNode; done: proc(data: JsonNode) {.closure.}) {.closure.}
    controlCaptureAdapter*: proc(): JsonNode {.closure.}
    controlConnected*: bool
    requestControlApproval*: proc(id: string; approve: bool) {.closure.}
    controlRevision*: int
    controlFingerprint*: string
    agentControlApproval*: Signal[bool]
    controlActivity*: Signal[seq[JsonNode]]
    controlFocusTarget*: Signal[string]
    controlHighlightTarget*: Signal[string]
    controlOperations*: Table[string, JsonNode]
    responsiveBreakpoints*: Signal[seq[ResponsiveBreakpoint]]
      ## Supplied by the workspace; see `EditorWorkspace.responsiveBreakpoints`.
    previewShowsPendingEdits*: Signal[bool]
      ## Set when a commit has already put its value on screen, by setting the
      ## declaration on the rule the cascade uses (see `applyPreviewStyle`).
      ##
      ## Read by `applyWorkspaceEdits` to skip its post-write preview reload.
      ## That reload rebuilds the preview from project code that has not
      ## recompiled yet, so it would replace a frame showing the new value with
      ## one showing the old -- and the user would watch their edit flash away
      ## a second after making it.
    previewMissesPendingEdits*: Signal[bool]
      ## Set by any commit, undo or redo since the last write whose value the
      ## preview could not show (`applyPreviewStyle` returned false), and
      ## cleared only by that write: it forces the write's reload, which is
      ## what shows such an edit. (An undo or redo that leaves nothing to
      ## write reloads the preview at once instead, and clears it:
      ## `notePreviewValueApplied`; Revert and Discard, which leave nothing to
      ## write, clear it too.) A separate flag rather than
      ## `previewShowsPendingEdits` going false, because the next commit the
      ## preview does show must not take the reload back -- a padding edit the
      ## preview could not show and a margin edit it could, written together,
      ## would otherwise leave the padding unshown.
    previewHoldRelease*: Signal[int]
      ## Bumped when a write ends without reloading the preview (it failed, or
      ## the project only stages edits): the preview releases a canvas drag's
      ## held value (see `component_edit`), since no reload will replace it.
    previewSourceCaughtUp*: Signal[int]
      ## Bumped when the document the preview is rebuilt from is about to be
      ## recomputed from a source that carries every edit committed so far:
      ## a write that wrote the whole journal AND requests the preview's
      ## reload (`livePreviewReloadGeneration`, which recomputes
      ## `preview.current` from the written source), or a native project's
      ## compiled catalog with nothing pending. The preview then forgets the
      ## values it was keeping for a rebuilt frame
      ## (`property_commit.forgetPreviewDeclarations`).
      ##
      ## Those records are what an inspector commit, an undo or a redo shows,
      ## kept so that a rebuild of the frame from a document that predates
      ## them puts them back. Kept past such a reload, they are put back over
      ## a file that has moved on: an undo's 300px was replayed over the
      ## reload of a later canvas resize that wrote 270px, and the preview
      ## kept 300px while the file said 270px. Bumped before the reload is
      ## requested, so the reloaded frame finds none.
      ##
      ## Never on a write that requests no reload (the commits it carries
      ## already showed their values): `preview.current` still holds the
      ## document from before that write, and a rebuild of the frame that is
      ## not a reload (View, then Edit) needs the records to show it.
    previewRenderedWidth*: Signal[int]
      ## The width in CSS pixels the preview iframe is ACTUALLY laid out at,
      ## or 0 before anything has measured it.
      ##
      ## Not the same as `viewport.width`, and the difference is not a detail.
      ## `viewport` is the chip the user picked -- Desktop is 1440 -- while the
      ## iframe is however wide the centre column leaves it, measured at 840.
      ## Media queries are evaluated by the browser against the real width, so
      ## at "Desktop" this project renders inside its own
      ## `@media (max-width:1080px)` block. Any question of the form "which
      ## rule is deciding this property" has to be asked at the width the
      ## browser is using, or the answer describes a page nobody is looking at.
    activeBreakpoint*: Memo[ResponsiveBreakpoint]
      ## The breakpoint the current preview width falls into, or one with an
      ## empty `condition` meaning the base. Ambient state, read by the
      ## chrome bar: a person editing at 850px is editing inside a media
      ## query whether or not they remember it, and the editor saying so is
      ## the difference between a scoped change and a surprise.
    workspacePermissions*: Signal[EditorWorkspacePermissions]
    workspaceSettingSpecs*: Signal[seq[WorkspaceSettingSpec]]
      ## Project-defined workspace-wide setting pickers rendered in the central
      ## top bar and/or organized Settings Menu popover.
    workspaceSettingValues*: Signal[Table[string, string]]
      ## Active workspace-wide setting values keyed by `WorkspaceSettingSpec.key`.
    workspaceSettingChangedHook*: WorkspaceSettingChangedHook
      ## Optional project callback notified whenever a workspace setting changes.
    storySettingValues*: Signal[Table[string, Table[string, string]]]
      ## Active per-story setting values keyed by `storySettingsKey(story)` -> `settingKey`.
    storySettingChangedHook*: StorySettingChangedHook
      ## Optional project callback notified whenever a story-scoped setting changes.
    sourceAdapterReady*: Signal[bool]
    workspaceEditStage*: Signal[WorkspaceEditStage]
    locallyEditedTokens*: Signal[seq[string]]
      ## Token keys the user has changed in this session but whose new value
      ## is not yet reflected in what the project reports.
      ##
      ## `loadProjectData` re-seeds tokens from source. Without this it would
      ## re-seed ALL of them, so a rebuild landing while someone was midway
      ## through a palette would silently revert their work -- the same
      ## failure as a default that re-asserts itself, one layer down.
    autoSaveGeneration*: Signal[int]
      ## Bumped every time a commit stages an edit. The browser layer watches
      ## this and debounces the actual write; the VM does not own a timer, so
      ## the rule stays testable without one.
      ##
      ## There is no manual mode and no switch. Saving is what the editor
      ## does with an edit -- an editor that holds your change hostage to a
      ## second gesture has invented a state the user has to manage, and the
      ## indicator that state needed was taking up space in the chrome bar
      ## explaining itself. Failures surface in the status bar; success needs
      ## no announcement.
    workspaceEditDiagnostics*: Signal[seq[WorkspaceEditDiagnostic]]
    workspaceBridgeRecovered*: Signal[bool]
    workspaceEditPatches*: Signal[seq[WorkspaceFilePatch]]
    workspaceEditAffectedStories*: Signal[seq[StoryRef]]
    workspaceEditFullReload*: Signal[bool]
    workspaceEditGeneratedArtifacts*: Signal[seq[string]]
    workspaceEditRequiredTestCommands*: Signal[seq[string]]
    workspaceEditReviewDiagnostics*: Signal[seq[WorkspaceEditDiagnostic]]
    livePreviewReloadGeneration*: Signal[int]
    previewCaptureFault*: Signal[PreviewCaptureFault]
      ## The last read of the browser preview at rest that could not put the
      ## page back, or was refused because an earlier one could not
      ## (`reportPreviewCaptureFault`); empty when there is none to show. The
      ## status bar shows it, with a Reload preview action while the page is
      ## left changed.
    commandStates*: Signal[seq[EditorCommandState]]
    commandPaletteOpen*: Signal[bool]
    performanceBudgets*: Signal[seq[EditorPerformanceBudget]]
    telemetryEvents*: Signal[seq[EditorTelemetryEvent]]
    telemetryOverlayVisible*: Signal[bool]
    designSystemSchema*: Signal[DesignSystemSchema]
    workspaceEditAdapter*: WorkspaceEditAdapter
    sidebar*: SidebarVM
    storyboard*: StoryboardVM
    inspector*: InspectorVM
    vectorEditor*: VectorEditorVM
    foundations*: FoundationEditorVM
    variants*: ComponentVariantEditorVM
    chats*: Signal[seq[ChatSession]]
      ## Multi-chat support: every Assistant-tab session lives here.
      ## Initialised with a single ``"New chat"`` session in
      ## ``createEditorVM``. The active session id is tracked separately
      ## in ``activeChatId``; the read-only ``chat`` accessor below
      ## returns the matching ``AgentChatVM`` so existing call sites
      ## continue to work unchanged.
    nextChatNumber: int
    chatClosePending: bool
    configureChat*: proc(chat: AgentChatVM) {.closure.}
    configureWorkspaceChat*: proc(chat: AgentChatVM) {.closure.}
      ## Explicit project-owned adapter composition. Browser mounts preserve
      ## this choice; nil selects the normal daemon transport. Unlike the
      ## presentation bridge this callback survives UI unmount/remount.
    activeChatId*: Signal[string]
      ## Identifier of the currently active chat session. Used by the
      ## Assistant-tab strip in ``shell.nim`` to highlight the active
      ## tab and by the ``chat`` accessor to pick out the right
      ## ``AgentChatVM``.
    aiDrawerOpen*: Signal[bool]
      ## DEPRECATED Phase I/J (2026-05-28) — the AI assistant slide-
      ## out drawer was demolished. Chat sessions now live in the
      ## right-sidebar AI assistant panel (mounted by
      ## ``renderAiAssistantPanel`` in ``shell.nim`` when the active
      ## mode is NOT ``emEdit``). The signal is kept as a no-op shim
      ## so the chat-tabs VM tests and any downstream consumer that
      ## still references it keep compiling; no renderer observes it.
    review*: ReviewResultsVM
    preview*: ProjectPreviewVM
    previewMount*: PreviewMountHook
      ## Set from the workspace. Nil for a project that has not adopted
      ## mounting, whose preview then comes from `documentHtml` as before.
    flowPlayer*: FlowPlayerVM
    streamingPreview*: StreamingPreviewVM
      ## Optional handle to the M57 streaming-preview ViewModel. When
      ## nil the edge-strip backend switcher treats every backend as
      ## enabled and only drives `platform`; when present the strip
      ## drives `selectBackend` on the streaming-preview VM and mirrors
      ## `availableBackends` into the disabled state.
    hasSelection*: Memo[bool]

func `==`*(a, b: PreviewValueRequest): bool =
  ## Field by field, `andThen` included. Spelled out because the type holds
  ## values of its own type, for which the generic object comparison the
  ## request's signal uses cannot be instantiated.
  a.generation == b.generation and a.elementId == b.elementId and
    a.domPath == b.domPath and a.property == b.property and
    a.value == b.value and a.sourceScope == b.sourceScope and
    a.followers == b.followers and a.condition == b.condition and
    a.rule == b.rule and a.andThen == b.andThen

func hash*(key: PropertyBindingKey): Hash =
  ## Phase E.1: enables ``Table[PropertyBindingKey, VariableBinding]``.
  ## Combines the element id and property name so identical
  ## (elementId, propertyName) tuples hash to the same bucket
  ## regardless of declaration site.
  var h: Hash = 0
  h = h !& hash(key.elementId)
  h = h !& hash(key.propertyName)
  !$h

func `==`*(a, b: PropertyBindingKey): bool =
  a.elementId == b.elementId and a.propertyName == b.propertyName

func isEmptyStory(story: StoryRef): bool =
  story.group.len == 0 and story.name.len == 0

func defaultWorkspacePermissions*(): EditorWorkspacePermissions =
  EditorWorkspacePermissions(
    readSource: true,
    writeSource: false,
    createStory: false,
    createVariant: false,
    duplicate: false,
    delete: false)

func vectorDocumentFromSymbol*(symbol: VectorSymbol): VectorDocument
func validateVectorAccessibility*(doc: VectorDocument): seq[VectorDiagnostic]
proc ensureComponentPropertySchemaForSelectedStory*(editor: EditorVM): bool
proc setSectionExpanded*(inspector: InspectorVM; section: InspectorSection;
    expanded: bool)
proc recordEditorTiming*(editor: EditorVM; kind: EditorPerformanceBudgetKind;
    durationMs: int; detail: string)
proc detachStyleClass*(editor: EditorVM; property: string): StyleOperationResult {.discardable.}
proc promptInFlight*(chat: AgentChatVM): bool =
  ## The current turn is in flight (asked, and neither finished nor
  ## failed), or an adapter without a turn source says its prompt is.
  if chat.promptInFlightState == nil: chat.promptInFlightState = createSignal(false)
  chat.promptInFlightState.val or (chat.turn != nil and chat.turn.inFlight)

proc `promptInFlight=`*(chat: AgentChatVM; value: bool) =
  if chat.promptInFlightState == nil: chat.promptInFlightState = createSignal(false)
  chat.promptInFlightState.val = value

proc closingSession*(chat: AgentChatVM): bool =
  if chat.closingSessionState == nil: chat.closingSessionState = createSignal(false)
  chat.closingSessionState.val

proc `closingSession=`*(chat: AgentChatVM; value: bool) =
  if chat.closingSessionState == nil: chat.closingSessionState = createSignal(false)
  chat.closingSessionState.val = value

proc agentPromptReady*(chat: AgentChatVM): bool =
  ## Turn completion, not a ready-looking activity update, releases admission.
  not chat.promptInFlight and not chat.closingSession and
    chat.sessionStatus.val != asLoading

proc createAgentChatVM*(): AgentChatVM
proc adoptChat(vm: EditorVM; chat: AgentChatVM)

# ===========================================================================
# Multi-chat session helpers (Assistant tab)
# ===========================================================================
#
# ``EditorVM`` no longer carries a single ``chat`` field; it carries an
# observable list of ``ChatSession`` records in ``chats`` plus the
# ``activeChatId`` selector. The ``chat`` accessor below returns the
# ``AgentChatVM`` of the currently-active session so the long-standing
# ``vm.chat.*`` call pattern keeps working without per-call-site changes.

proc activeChat*(vm: EditorVM): AgentChatVM =
  ## Resolve the ``AgentChatVM`` for the active chat session. Falls back
  ## to the first session when ``activeChatId`` is missing, and to a
  ## freshly-created session when ``chats`` is empty (which should never
  ## happen in production — ``createEditorVM`` seeds one chat — but is
  ## safe under test fixtures that mint partially-constructed VMs).
  let id = vm.activeChatId.val
  for session in vm.chats.val:
    if session.id == id:
      return session.vm
  if vm.chats.val.len > 0:
    return vm.chats.val[0].vm
  result = createAgentChatVM()

proc chat*(vm: EditorVM): AgentChatVM {.inline.} =
  ## Backwards-compatible accessor: ``vm.chat`` returns the active
  ## chat's ``AgentChatVM``. Pre-existing call sites
  ## (``vm.chat.messages``, ``vm.chat.sessionStatus``, …) keep working
  ## verbatim through this alias.
  vm.activeChat()

const firstChatDefaultTitle* = "Edit with AI"
  ## Phase P (2026-05-29): the first chat session created by an
  ## ``EditorVM`` (whether seeded in ``createEditorVM`` or produced
  ## by an explicit ``createNewChat`` call when no chats exist yet)
  ## is labelled ``"Edit with AI"`` to read as a clear,
  ## inviting prompt rather than a button-like "New chat" header.
  ## Subsequent chats fall back to the legacy ``"New chat"`` /
  ## ``"New chat 2"`` / ``"New chat 3"`` … convention.

proc defaultChatTitleFor(index: int): string =
  ## ``index`` is the 0-based position of the new session within
  ## ``vm.chats`` at the moment of creation. Index 0 — the FIRST
  ## chat ever materialised in the editor — uses the
  ## ``"Edit with AI"`` invitation. Every later chat uses
  ## the ``"New chat" / "New chat 2" / "New chat 3" …`` naming so
  ## users can still tell sessions apart at a glance until the
  ## agent (or the user) renames them via ``setChatTitle``.
  if index <= 0: firstChatDefaultTitle
  elif index == 1: "New chat"
  else: "New chat " & $index

proc createChatSession*(id: string; title = ""): ChatSession =
  ## Build a ``ChatSession`` with a fresh ``AgentChatVM``. ``title``
  ## defaults to ``"New chat"`` when blank.
  let displayed =
    if title.len > 0: title
    else: "New chat"
  ChatSession(
    id: id,
    title: createSignal(displayed),
    vm: createAgentChatVM())

proc createNewChat*(vm: EditorVM): string {.discardable.} =
  ## Append a fresh chat session, activate it, and return its id.
  ## Session ids use a monotonically increasing number prefixed with
  ## ``"chat-"`` so removing a tab never reuses a surviving id. Titles follow the ``"New chat"`` /
  ## ``"New chat 2"`` / … convention so users can distinguish sessions
  ## at a glance until they rename them.
  let nextIndex = vm.chats.val.len
  vm.nextChatNumber = max(vm.nextChatNumber + 1, nextIndex + 1)
  let id = "chat-" & $vm.nextChatNumber
  let title = defaultChatTitleFor(nextIndex)
  let session = createChatSession(id, title)
  vm.adoptChat(session.vm)
  if vm.configureChat != nil:
    vm.configureChat(session.vm)
  elif vm.configureWorkspaceChat != nil:
    vm.configureWorkspaceChat(session.vm)
  vm.chats.update proc(prev: seq[ChatSession]): seq[ChatSession] =
    result = prev
    result.add session
  vm.activeChatId.val = id
  id

proc switchToChat*(vm: EditorVM; id: string): bool {.discardable.} =
  ## Activate ``id`` when it matches an existing chat session. Returns
  ## ``true`` on success, ``false`` when no session matches (in which
  ## case ``activeChatId`` is left untouched).
  for session in vm.chats.val:
    if session.id == id:
      vm.activeChatId.val = id
      return true
  false

proc setChatTitle*(vm: EditorVM; sessionId: string;
                   newTitle: string): bool {.discardable.} =
  ## Phase P (2026-05-29): updates the title of the given chat
  ## session. Returns ``true`` if a session with ``sessionId``
  ## exists (and the title write actually landed), ``false``
  ## otherwise. Reserved for agent-side tool calls — when the
  ## agent has determined a chat's topic (``"Summarize this chat
  ## and rename it to that summary"``) it invokes this proc with
  ## the resolved one-line title. The title is held in a
  ## ``Signal[string]`` on each ``ChatSession`` so the rename is
  ## reactive — the AI-assistant tab strip's per-tab label
  ## refreshes automatically without a manual repaint.
  for session in vm.chats.val:
    if session.id == sessionId:
      session.title.val = newTitle
      return true
  false

proc removeClosedChat(vm: EditorVM; id: string): bool {.discardable.} =
  ## Remove a chat session by id. The last remaining chat is never
  ## removed — we guarantee ``vm.chats.val.len >= 1`` at all times so
  ## ``vm.chat`` always resolves to something. When the active chat is
  ## closed the previous (or first) remaining chat becomes active.
  let sessions = vm.chats.val
  if sessions.len <= 1:
    return false
  var targetIdx = -1
  for i, session in sessions:
    if session.id == id:
      targetIdx = i
      break
  if targetIdx < 0:
    return false
  let wasActive = vm.activeChatId.val == id
  vm.chats.update proc(prev: seq[ChatSession]): seq[ChatSession] =
    result = @[]
    for i, session in prev:
      if i != targetIdx: result.add session
  if wasActive:
    let remaining = vm.chats.val
    let nextActive =
      if targetIdx > 0 and targetIdx - 1 < remaining.len:
        remaining[targetIdx - 1].id
      elif remaining.len > 0:
        remaining[0].id
      else:
        ""
    vm.activeChatId.val = nextActive
  true

proc closeChat*(vm: EditorVM; id: string): bool {.discardable.} =
  if vm.chatClosePending: return false
  for session in vm.chats.val:
    if session.id == id:
      if session.vm.closeAdapter != nil:
        vm.chatClosePending = true
        session.vm.closeAdapter(proc(ok: bool) =
          vm.chatClosePending = false
          if ok:
            if vm.chats.val.len == 1:
              discard vm.createNewChat()
            discard vm.removeClosedChat(id))
        return true
      return vm.removeClosedChat(id)
  false

proc activeChatSession*(vm: EditorVM): ChatSession =
  ## Return the active ``ChatSession`` (the wrapper with id + title),
  ## or ``nil`` when no chats exist. Used by ``shell.nim`` to bind the
  ## per-tab title display.
  let id = vm.activeChatId.val
  for session in vm.chats.val:
    if session.id == id:
      return session
  if vm.chats.val.len > 0:
    return vm.chats.val[0]
  nil

# ===========================================================================
# Phase F — AI assistant slide-out drawer
# ===========================================================================

proc openAiDrawer*(vm: EditorVM; sessionId: string = "") =
  ## Open the AI drawer.  When ``sessionId`` is non-empty AND matches an
  ## existing chat session, also switch the active chat to that
  ## session.  The clicked-robot click handler in ``shell.nim`` passes
  ## the per-robot id so the drawer always opens to the chat the user
  ## actually pointed at; ``vm.openAiDrawer()`` without an argument
  ## opens the drawer to whichever chat is already active (used by the
  ## spec-comment → chat handoff).
  if sessionId.len > 0:
    discard vm.switchToChat(sessionId)
  vm.aiDrawerOpen.val = true

proc closeAiDrawer*(vm: EditorVM) =
  ## Close the AI drawer.  The chat session itself stays warm in
  ## ``vm.chats`` so reopening picks up exactly where the user left
  ## off — closing is purely a visibility flip.
  vm.aiDrawerOpen.val = false

proc toggleAiDrawer*(vm: EditorVM; sessionId: string = "") =
  ## Robot-click semantics from the spec:
  ##   click R while drawer open AND R is the active chat → close
  ##   click R any other time                              → open + activate R
  ## ``sessionId`` is honoured on the OPEN transition only — a close
  ## transition never changes the active chat (so reopening returns
  ## to the same chat the user last looked at).
  if vm.aiDrawerOpen.val and
      (sessionId.len == 0 or vm.activeChatId.val == sessionId):
    vm.closeAiDrawer()
  else:
    vm.openAiDrawer(sessionId)

func commandLabel*(kind: EditorCommandKind): string =
  case kind
  of eckEdit: "Edit"
  of eckComment: "Comment"
  of eckInspect: "View"
  of eckApply: "Apply"
  of eckRevert: "Revert"
  of eckSave: "Save"
  of eckDiscard: "Discard"
  of eckDuplicate: "Duplicate"
  of eckDelete: "Delete"
  of eckCreateVariant: "Create variant"
  of eckCreateStory: "Create story"
  of eckBuildProject: "Build project"
  of eckCapturePreview: "Capture preview"
  of eckOpenSource: "Open source"
  of eckSelectPrevious: "Select previous element"
  of eckSelectNext: "Select next element"
  of eckSelectParent: "Select parent element"
  of eckSelectChild: "Select child element"
  of eckFocusInspector: "Focus inspector"
  of eckIncrementProperty: "Increment property"
  of eckDecrementProperty: "Decrement property"
  of eckUndo: "Undo"
  of eckRedo: "Redo"
  of eckToggleSidebar: "Toggle sidebar"
  of eckToggleInspector: "Toggle inspector"
  of eckOpenCommandPalette: "Open command palette"
  of eckNavigateLayersUp: "Navigate layers up"
  of eckNavigateLayersDown: "Navigate layers down"
  of eckOpenStory: "Open story"
  of eckSetViewport: "Choose viewport"
  of eckOpenPanel: "Open panel"
  of eckClosePanel: "Close panel"
  of eckSelectItem: "Select item"
  of eckFocusTarget: "Move focus"
  of eckHighlightItem: "Highlight item"

func allEditorCommandKinds*(): seq[EditorCommandKind] =
  @[
    eckEdit,
    eckComment,
    eckInspect,
    eckApply,
    eckRevert,
    eckSave,
    eckDiscard,
    eckDuplicate,
    eckDelete,
    eckCreateVariant,
    eckCreateStory,
    eckOpenSource,
    eckSelectPrevious,
    eckSelectNext,
    eckSelectParent,
    eckSelectChild,
    eckFocusInspector,
    eckIncrementProperty,
    eckDecrementProperty,
    eckUndo,
    eckRedo,
    eckToggleSidebar,
    eckToggleInspector,
    eckOpenCommandPalette,
    eckNavigateLayersUp,
    eckNavigateLayersDown
  ]

func commandShortcut*(kind: EditorCommandKind): string =
  case kind
  of eckEdit: "E"
  of eckComment: "C"
  of eckInspect: "V"
  of eckApply: "Mod+Enter"
  of eckRevert: "Shift+R"
  of eckSave: "Mod+S"
  of eckDiscard: "Shift+Escape"
  of eckDuplicate: "Mod+D"
  of eckDelete: "Backspace"
  of eckCreateVariant: "Shift+V"
  of eckCreateStory: "Shift+S"
  of eckOpenSource: "O"
  of eckSelectPrevious: "Alt+ArrowUp"
  of eckSelectNext: "Alt+ArrowDown"
  of eckSelectParent: "Alt+ArrowLeft"
  of eckSelectChild: "Alt+ArrowRight"
  of eckFocusInspector: "I"
  of eckIncrementProperty: "Shift+ArrowUp"
  of eckDecrementProperty: "Shift+ArrowDown"
  of eckUndo: "Mod+Z"
  of eckRedo: "Mod+Shift+Z"
  of eckToggleSidebar: "Mod+\\"
  of eckToggleInspector: "Mod+/"
  of eckOpenCommandPalette: "Mod+K"
  of eckNavigateLayersUp: "ArrowUp"
  of eckNavigateLayersDown: "ArrowDown"
  of eckOpenStory, eckSetViewport, eckOpenPanel, eckClosePanel, eckSelectItem, eckFocusTarget, eckHighlightItem, eckBuildProject, eckCapturePreview: ""

func commandScope*(kind: EditorCommandKind): string =
  case kind
  of eckNavigateLayersUp, eckNavigateLayersDown:
    "layers"
  of eckIncrementProperty, eckDecrementProperty:
    "inspector"
  of eckSelectPrevious, eckSelectNext, eckSelectParent, eckSelectChild:
    "selection"
  of eckToggleSidebar, eckToggleInspector, eckOpenCommandPalette,
      eckFocusInspector:
    "chrome"
  else:
    "editor"

func commandDescription*(kind: EditorCommandKind): string =
  case kind
  of eckEdit: "Switch the selected story into edit mode."
  of eckComment: "Switch the selected story into comment mode."
  of eckInspect: "Return the selected story to view mode."
  of eckApply: "Apply staged inspector edits to the live preview."
  of eckRevert: "Revert staged source edits."
  of eckSave: "Save staged source edits through the workspace adapter."
  of eckDiscard: "Discard staged source and agent edits."
  of eckDuplicate: "Duplicate the selected source-backed element."
  of eckDelete: "Delete the selected source-backed element."
  of eckCreateVariant: "Create a variant from the selected element."
  of eckCreateStory: "Create a story from the selected element."
  of eckOpenSource: "Open the source location for the current selection."
  of eckSelectPrevious: "Move selection to the previous visible element."
  of eckSelectNext: "Move selection to the next visible element."
  of eckSelectParent: "Move selection to the parent element."
  of eckSelectChild: "Move selection to the first child element."
  of eckFocusInspector: "Move focus to the inspector section search."
  of eckIncrementProperty: "Increase the first numeric selected property."
  of eckDecrementProperty: "Decrease the first numeric selected property."
  of eckUndo: "Undo the most recent edit."
  of eckRedo: "Redo the most recently undone edit."
  of eckToggleSidebar: "Show or hide the left sidebar."
  of eckToggleInspector: "Show or hide the right inspector or chat panel."
  of eckOpenCommandPalette: "Open the command palette."
  of eckNavigateLayersUp: "Move upward in the visible layer tree."
  of eckNavigateLayersDown: "Move downward in the visible layer tree."
  of eckOpenStory: "Open a named story in the workspace."
  of eckSetViewport: "Choose a supported preview viewport."
  of eckOpenPanel: "Open an editor panel."
  of eckClosePanel: "Close an editor panel."
  of eckSelectItem: "Select a named element without moving keyboard focus."
  of eckFocusTarget: "Move keyboard focus to a named editor control."
  of eckBuildProject: "Build the current project and refresh its story catalog."
  of eckCapturePreview: "Capture the mounted preview document."
  of eckHighlightItem: "Highlight a named element independently of selection."

func allEditorShortcutBindings*(): seq[EditorShortcutBinding] =
  for kind in allEditorCommandKinds():
    result.add EditorShortcutBinding(
      kind: kind,
      shortcut: commandShortcut(kind),
      scope: commandScope(kind),
      description: commandDescription(kind))

func duplicateEditorShortcuts*(bindings: seq[EditorShortcutBinding]): seq[string] =
  var seen: seq[string] = @[]
  for binding in bindings:
    let key = binding.scope & ":" & binding.shortcut
    if key in seen and key notin result:
      result.add key
    else:
      seen.add key

func performanceBudgetLabel*(kind: EditorPerformanceBudgetKind): string =
  case kind
  of epbkStorySelection: "story selection"
  of epbkElementSelection: "element selection"
  of epbkModeSwitch: "mode switch"
  of epbkPropertyEditPreview: "property edit preview"
  of epbkSaveReload: "save and reload"
  of epbkLargeSidebarSearch: "large sidebar search"

func defaultEditorPerformanceBudgets*(): seq[EditorPerformanceBudget] =
  @[
    EditorPerformanceBudget(kind: epbkStorySelection,
      label: performanceBudgetLabel(epbkStorySelection), maxMs: 120),
    EditorPerformanceBudget(kind: epbkElementSelection,
      label: performanceBudgetLabel(epbkElementSelection), maxMs: 100),
    EditorPerformanceBudget(kind: epbkModeSwitch,
      label: performanceBudgetLabel(epbkModeSwitch), maxMs: 120),
    EditorPerformanceBudget(kind: epbkPropertyEditPreview,
      label: performanceBudgetLabel(epbkPropertyEditPreview), maxMs: 120),
    EditorPerformanceBudget(kind: epbkSaveReload,
      label: performanceBudgetLabel(epbkSaveReload), maxMs: 1000),
    EditorPerformanceBudget(kind: epbkLargeSidebarSearch,
      label: performanceBudgetLabel(epbkLargeSidebarSearch), maxMs: 160)
  ]

func sameStory(a, b: StoryRef): bool =
  a.group == b.group and a.name == b.name and a.kind == b.kind

func isEmptyStoryRef(story: StoryRef): bool =
  story.group.len == 0 and story.name.len == 0

func workspaceDiagnostic(kind: WorkspaceEditDiagnosticKind; message: string;
    file = ""; schemaKey = ""; property = ""): WorkspaceEditDiagnostic =
  WorkspaceEditDiagnostic(
    kind: kind,
    message: message,
    file: file,
    schemaKey: schemaKey,
    property: property)

func writeBridgeStateFromSignals*(writeSource, adapterConfigured, stagingOnly,
    sourceReady, recovered: bool; stage: WorkspaceEditStage;
    diagnostics: seq[WorkspaceEditDiagnostic]): WriteBridgeClientState =
  ## Generic bridge lifecycle model owned by IsoNim. Consumer projects decide
  ## how their concrete bridge maps protocol status into these inputs.
  if not writeSource:
    return wbcsReadOnly
  if diagnostics.anyIt(it.kind in {wedSourceConflict, wedExternalChange}):
    return wbcsConflict
  if stage == wesFailed:
    return wbcsFailed
  if stage in {wesApplying, wesFormatting, wesRegenerating, wesCompiling,
      wesReloading, wesReviewing}:
    return wbcsSaving
  if recovered:
    return wbcsRecovered
  if not adapterConfigured:
    return wbcsOffline
  if stagingOnly:
    return wbcsStaged
  if diagnostics.anyIt(it.kind in {wedBridgeUnavailable, wedMissingOperation}):
    return wbcsDegraded
  if not sourceReady:
    return wbcsConnecting
  wbcsWritable

func writeBridgeStateLabel*(state: WriteBridgeClientState): string =
  case state
  of wbcsOffline: "offline"
  of wbcsConnecting: "connecting"
  of wbcsDegraded: "degraded"
  of wbcsReadOnly: "read-only"
  of wbcsStaged: "staged"
  of wbcsWritable: "writable"
  of wbcsSaving: "saving"
  of wbcsConflict: "conflict"
  of wbcsFailed: "failed"
  of wbcsRecovered: "recovered"

func requiredWriteBridgeCapabilities*(): seq[string] =
  @["status", "read", "dry-run", "apply", "save", "revert",
    "conflict-detection", "atomic-write", "rollback", "path-allowlist",
    "symlink-denial", "structured-logs"]

func missingWriteBridgeCapabilities*(capabilities,
    required: seq[string]): seq[string] =
  for capability in required:
    if capability notin capabilities:
      result.add capability

func negotiatedWriteBridgeContract*(version: string;
    capabilities: seq[string]; maxFileBytes = 0): WriteBridgeProtocolContract =
  let required = requiredWriteBridgeCapabilities()
  let missing = missingWriteBridgeCapabilities(capabilities, required)
  let protocolOk = version == "isonim.write-bridge.v1"
  WriteBridgeProtocolContract(
    version: version,
    capabilities: capabilities,
    requiredCapabilities: required,
    missingCapabilities: missing,
    maxFileBytes: maxFileBytes,
    canRead: protocolOk and missing.len == 0,
    canWrite: protocolOk and missing.len == 0,
    supportsStructuredDiagnostics:
      protocolOk and "structured-logs" in capabilities)

func writeBridgeContractDiagnostics*(
    contract: WriteBridgeProtocolContract): seq[WorkspaceEditDiagnostic] =
  if contract.version != "isonim.write-bridge.v1":
    result.add workspaceDiagnostic(wedBridgeUnavailable,
      "Unsupported write bridge protocol version '" & contract.version & "'.")
  if contract.missingCapabilities.len > 0:
    result.add workspaceDiagnostic(wedBridgeUnavailable,
      "Write bridge is missing required capabilities: " &
        contract.missingCapabilities.join(", ") & ".")

func viewForStory*(story: StoryRef): EditorView =
  ## Canonical mapping from sidebar ``StoryKind`` to the editor view that
  ## owns that kind. M-EVP-7 makes the sidebar the only navigation
  ## surface, so ``selectStory`` calls this to switch ``vm.activeView``
  ## whenever a story row is clicked. The spec table in
  ## ``isonim-specs/isonim-editor.md`` ("Sidebar
  ## drives view selection") is the source of truth.
  case story.kind
  of skFlow:
    evStoryboard
  of skPage:
    evPagePreview
  of skFoundation:
    evFoundationsPage
  of skComponent, skPattern, skGuideline, skVectorSymbol:
    ## M-EVP-8: clicking a vector-symbol row lands on the component
    ## detail view by default; the inline "Edit" affordance is the
    ## only path that opens the dedicated vector editor.
    evComponentDetail

func makeBuiltinViewport*(kind: PreviewViewportKind): PreviewViewport =
  ## Construct a `PreviewViewport` for one of the well-known presets.
  ## Centralises the spec's pinned/popup tables (slug, label, extent).
  case kind
  of pvkDesktop:
    PreviewViewport(kind: pvkDesktop, slug: "desktop", label: "Desktop",
      width: 1440, height: 900, isCells: false)
  of pvkLaptop:
    PreviewViewport(kind: pvkLaptop, slug: "laptop", label: "Laptop",
      width: 1280, height: 800, isCells: false)
  of pvkTablet:
    PreviewViewport(kind: pvkTablet, slug: "tablet", label: "Tablet",
      width: 1024, height: 768, isCells: false)
  of pvkPhone:
    PreviewViewport(kind: pvkPhone, slug: "phone", label: "Phone",
      width: 390, height: 844, isCells: false)
  of pvkTui80x24:
    PreviewViewport(kind: pvkTui80x24, slug: "tui-80x24",
      label: "TUI 80x24", width: 80, height: 24, isCells: true)
  of pvkTui120x40:
    PreviewViewport(kind: pvkTui120x40, slug: "tui-120x40",
      label: "TUI 120x40", width: 120, height: 40, isCells: true)
  of pvkWide:
    PreviewViewport(kind: pvkWide, slug: "wide", label: "Wide",
      width: 1920, height: 1080, isCells: false)
  of pvkUltrawide:
    PreviewViewport(kind: pvkUltrawide, slug: "ultrawide",
      label: "Ultrawide", width: 2560, height: 1080, isCells: false)
  of pvkPhoneSm:
    PreviewViewport(kind: pvkPhoneSm, slug: "phone-sm", label: "Phone SM",
      width: 360, height: 640, isCells: false)
  of pvkPhoneXl:
    PreviewViewport(kind: pvkPhoneXl, slug: "phone-xl", label: "Phone XL",
      width: 430, height: 932, isCells: false)
  of pvkCustom:
    PreviewViewport(kind: pvkCustom, slug: "custom", label: "Custom",
      width: 0, height: 0, isCells: false)

func makeCustomViewport*(width, height: int; isCells = false): PreviewViewport =
  ## User-typed custom viewport. The slug embeds the extent so route
  ## serialisation round-trips, and the label reads like a chip.
  let unit = if isCells: "c" else: "px"
  PreviewViewport(
    kind: pvkCustom,
    slug: "custom-" & $width & "x" & $height & unit,
    label: $width & " x " & $height &
      (if isCells: " cells" else: ""),
    width: width,
    height: height,
    isCells: isCells)

func allBuiltinViewports*(): seq[PreviewViewport] =
  ## Every built-in preset, in stable order for tests/snapshots.
  for k in [pvkDesktop, pvkLaptop, pvkTablet, pvkPhone,
            pvkTui80x24, pvkTui120x40,
            pvkWide, pvkUltrawide, pvkPhoneSm, pvkPhoneXl]:
    result.add makeBuiltinViewport(k)

func defaultViewport*(backend: PreviewBackend): PreviewViewport =
  ## Backend-aware default viewport. Spec § "Left edge — backend switcher
  ## + screen-size switcher" pins `desktop` for the graphical backends,
  ## `phone` for the Android + iOS backends, and `tui-80x24` for the
  ## TUI backend.
  case backend
  of pbTui: makeBuiltinViewport(pvkTui80x24)
  of pbAndroid, pbIos: makeBuiltinViewport(pvkPhone)
  of pbWeb, pbGpui, pbFreya, pbCocoa: makeBuiltinViewport(pvkDesktop)

func pinnedViewports*(backend: PreviewBackend): seq[PreviewViewport] =
  ## Spec table — pinned chips per backend in render order.
  case backend
  of pbWeb, pbGpui, pbFreya, pbCocoa:
    @[
      makeBuiltinViewport(pvkDesktop),
      makeBuiltinViewport(pvkLaptop),
      makeBuiltinViewport(pvkTablet),
      makeBuiltinViewport(pvkPhone),
    ]
  of pbAndroid, pbIos:
    @[
      makeBuiltinViewport(pvkPhone),
      makeBuiltinViewport(pvkTablet),
      makeBuiltinViewport(pvkPhoneSm),
      makeBuiltinViewport(pvkPhoneXl),
    ]
  of pbTui:
    @[
      makeBuiltinViewport(pvkTui80x24),
      makeBuiltinViewport(pvkTui120x40),
    ]

func popupViewports*(backend: PreviewBackend): seq[PreviewViewport] =
  ## Spec table — overflow popup contents per backend (excluding pinned
  ## entries). Custom-entry sentinel is appended last and signalled via
  ## `kind == pvkCustom`.
  case backend
  of pbWeb, pbGpui, pbFreya, pbCocoa:
    @[
      makeBuiltinViewport(pvkWide),
      makeBuiltinViewport(pvkUltrawide),
      makeBuiltinViewport(pvkPhoneSm),
      makeBuiltinViewport(pvkPhoneXl),
      makeBuiltinViewport(pvkCustom),
    ]
  of pbAndroid, pbIos:
    @[
      makeBuiltinViewport(pvkDesktop),
      makeBuiltinViewport(pvkLaptop),
      makeBuiltinViewport(pvkWide),
      makeBuiltinViewport(pvkUltrawide),
      makeBuiltinViewport(pvkCustom),
    ]
  of pbTui:
    @[
      makeBuiltinViewport(pvkCustom),
    ]

func builtinViewportFromSlug*(slug: string): PreviewViewport =
  ## Resolve a slug back to its built-in `PreviewViewport`. Returns the
  ## desktop default when the slug is unknown / empty.
  for vp in allBuiltinViewports():
    if vp.slug == slug:
      return vp
  result = makeBuiltinViewport(pvkDesktop)

func previewViewportLabel*(viewport: PreviewViewport): string =
  if viewport.label.len > 0: viewport.label
  else: makeBuiltinViewport(viewport.kind).label

func previewViewportWidth*(viewport: PreviewViewport): int =
  viewport.width

func previewViewportHeight*(viewport: PreviewViewport): int =
  viewport.height

func previewFrameSize*(viewport: PreviewViewport;
    cellWidthPx: float = tuiCellAdvanceEm * tuiCellFontSize):
    tuple[width, height: int] =
  ## The device frame's size in CSS pixels at 100% (PSZ-M3). A pixel viewport
  ## is its own size. A cell viewport is its cell grid at the preview font plus
  ## the frame border; ``cellWidthPx`` is the measured column width
  ## (``EditorVM.previewCellWidth``). The 0.6 em default is the headless
  ## estimate: an 80x24 frame is 674x396 there, 677x396 with the browser's font.
  if viewport.isCells:
    tuiCellFrameSize(viewport.width, viewport.height, cellWidthPx)
  else:
    (width: viewport.width, height: viewport.height)

func previewViewportSlug*(viewport: PreviewViewport): string =
  if viewport.slug.len > 0: viewport.slug
  else: makeBuiltinViewport(viewport.kind).slug

func viewportsEqual*(a, b: PreviewViewport): bool =
  ## Equality used by the edge strip active-state binding.
  a.kind == b.kind and
    (a.kind != pvkCustom or
      (a.width == b.width and a.height == b.height and
        a.isCells == b.isCells))

func isShared(prop: PropertyInfo): bool =
  prop.sharedCount > 0

func isViewModelSource(file: string): bool =
  "viewmodel" in file.toLowerAscii()

func isTokenDrift(prop: PropertyInfo; newValue: string): bool =
  prop.origin == poThemeToken and newValue.strip.startsWith("#")

func isEmptyA11yEdit(prop: PropertyInfo; newValue: string): bool =
  (prop.name == "aria-label" or prop.name == "alt") and newValue.strip.len == 0

func normalizedCssName(name: string): string =
  name.strip.toLowerAscii()

func cssPropertyCategory*(property: string): CSSPropertyCategory =
  let prop = property.normalizedCssName()
  if prop in ["display", "visibility"]:
    cpcLayout
  elif prop in ["flex", "flex" & "-direction", "flex" & "-wrap",
      "flex" & "-grow", "flex" & "-shrink",
      "flex" & "-basis", "order", "align" & "-self",
      "align-items", "align-content", "justify-content",
      "justify-items", "place-items", "place-content", "place-self",
      "gap", "row-gap", "column-gap", "grid-template-columns",
      "grid-template-rows", "grid-template-areas", "grid-auto-flow",
      "grid-auto-columns", "grid-auto-rows", "grid-column", "grid-row",
      "grid-column-start", "grid-column-end", "grid-row-start",
      "grid-row-end", "grid-area"]:
    cpcFlexGrid
  elif prop in ["width", "height", "min-width", "min-height", "max-width",
      "max-height", "aspect-ratio"]:
    cpcSize
  elif prop in ["margin", "margin-top", "margin-right", "margin-bottom",
      "margin-left", "padding", "padding-top", "padding-right",
      "padding-bottom", "padding-left"]:
    cpcSpacing
  elif prop in ["position", "inset", "top", "right", "bottom", "left",
      "z-index"]:
    cpcPosition
  elif prop in ["font", "font-family", "font-size", "font-weight",
      "line-height", "letter-spacing", "text" & "-align",
      "text" & "-decoration", "text" & "-transform", "white-space",
      "text" & "-overflow"]:
    cpcTypography
  elif prop in ["color", "background", "background-color", "background-image",
      "fill", "stroke"]:
    cpcColor
  elif prop in ["background-size"]:
    cpcSize
  elif prop in ["background-position"]:
    cpcPosition
  elif prop in ["border", "border-width", "border-color", "border-style",
      "border-radius", "border-top-left-radius", "border-top-right-radius",
      "border-bottom-right-radius", "border-bottom-left-radius", "border-top-width", "border-right-width",
      "border-bottom-width", "border-left-width", "border-top-color",
      "border-right-color", "border-bottom-color", "border-left-color",
      "border-top-style", "border-right-style", "border-bottom-style",
      "border-left-style", "outline", "outline-color", "outline-offset"]:
    cpcBorder
  elif prop in ["box-shadow", "text" & "-shadow", "filter", "backdrop-filter",
      "mix-blend-mode"]:
    cpcEffects
  elif prop.endsWith("filter") or prop in ["brightness", "contrast",
      "grayscale", "saturate", "sepia", "hue-rotate"]:
    cpcFilters
  elif prop in ["transition", "transition-property", "transition-duration",
      "transition-timing-function", "transition-delay", "animation"]:
    cpcTransitions
  elif prop in ["transform", "transform-origin", "translate", "scale",
      "rotate"]:
    cpcTransforms
  elif prop in ["overflow", "overflow-x", "overflow-y", "overscroll-behavior"]:
    cpcOverflow
  elif prop in ["cursor", "pointer-events", "user-select", "touch-action"]:
    cpcInteractionState
  else:
    cpcAccessibilityVisual

func allowedValueKinds*(category: CSSPropertyCategory): seq[CSSValueKind] =
  case category
  of cpcLayout, cpcFlexGrid:
    @[cvkKeyword, cvkLength, cvkPercentage, cvkLengthPercentage,
      cvkTokenReference]
  of cpcSize, cpcSpacing, cpcPosition:
    @[cvkKeyword, cvkLength, cvkPercentage, cvkLengthPercentage, cvkZIndex,
      cvkTokenReference]
  of cpcTypography:
    @[cvkKeyword, cvkLength, cvkPercentage, cvkFontStack, cvkTokenReference]
  of cpcColor:
    @[cvkKeyword, cvkColor, cvkGradient, cvkTokenReference]
  of cpcBorder:
    @[cvkKeyword, cvkLength, cvkColor, cvkTokenReference]
  of cpcEffects:
    @[cvkKeyword, cvkShadow, cvkFilter, cvkTransform, cvkTokenReference]
  of cpcFilters:
    @[cvkFilter, cvkPercentage, cvkTokenReference]
  of cpcTransitions:
    @[cvkTransition, cvkTimingFunction, cvkLength, cvkTokenReference]
  of cpcTransforms:
    @[cvkTransform, cvkLength, cvkPercentage, cvkTokenReference]
  of cpcOverflow:
    @[cvkOverflow, cvkKeyword]
  of cpcInteractionState:
    @[cvkKeyword, cvkTokenReference]
  of cpcAccessibilityVisual:
    @[cvkAccessibility, cvkKeyword, cvkColor, cvkTokenReference]

func cssSourcePlanKind*(prop: PropertyInfo; request: PropertyEditRequest;
    normalized: CSSPropertyValue): CSSSourcePlanKind =
  if request.newValue.strip.len == 0:
    return cspPropertyRemoval
  if prop.value.strip.len == 0:
    return cspPropertyAddition
  if prop.variantKey.len > 0 or prop.schemaKey.len > 0:
    if prop.origin == poThemeToken or normalized.kind == cvkTokenReference or
        prop.tokenName.len > 0:
      return cspTokenUpdate
    return cspStructuredSchemaUpdate
  if request.scope == pesShared or prop.origin == poThemeToken or
      normalized.kind == cvkTokenReference or prop.tokenName.len > 0:
    return cspTokenUpdate
  case prop.origin
  of poTailwindClass:
    cspTailwindClassReplacement
  of poSetStyle:
    cspInlineStyleUpdate
  of poThemeToken:
    cspTokenUpdate
  of poConstant:
    if prop.directStyleAllowed: cspInlineStyleUpdate else: cspStructuredSchemaUpdate
  of poInherited:
    cspPropertyAddition

func propertyEvidenceRow(family: string; properties: seq[string];
    status: LongTailPropertyEvidenceStatus; sourceWrite, headlessValidation,
    browserBehavior, visualEvidence, metacraftEvidence: bool;
    limitations: string; implementationReferences: seq[string]): LongTailPropertyEvidenceRow =
  LongTailPropertyEvidenceRow(
    family: family,
    representativeProperties: properties,
    status: status,
    sourceWrite: sourceWrite,
    headlessValidation: headlessValidation,
    browserBehavior: browserBehavior,
    visualEvidence: visualEvidence,
    metacraftEvidence: metacraftEvidence,
    limitations: limitations,
    implementationReferences: implementationReferences)

proc defaultLongTailPropertyEvidenceMatrix*(): seq[LongTailPropertyEvidenceRow] =
  ## Bounded M49 long-tail evidence. Rows marked validated have headless,
  ## browser-visible, and source-write coverage; rows below that bar stay honest.
  let genericRefs = @[
    "src/isonim/editor/types.nim",
    "src/isonim/editor/viewmodels.nim",
    "src/isonim/editor/views/component_edit.nim",
    "tests/test_editor_viewmodels.nim",
    "tests/browser/specs/editor-example.spec.ts"
  ]
  @[
    propertyEvidenceRow("typography",
      @["letter-spacing"],
      ltpesValidated, true, true, true, true, true,
      "Letter-spacing is validated through headless, browser, visual, and Metacraft consumer evidence; " &
        "text" & "-transform, white-space, text" & "-overflow, and OpenType feature editing remain below that bar.",
      genericRefs),
    propertyEvidenceRow("color_and_background",
      @["background-size"],
      ltpesValidated, true, true, true, true, true,
      "Background-size is validated through the full evidence chain; background-image browser behavior is example-only, and background-position, token/literal color, and asset pickers are not claimed here.",
      genericRefs),
    propertyEvidenceRow("border_shadow_and_effects",
      @["border-style"],
      ltpesConsumerUnvalidated, true, true, true, true, false,
      "Border-style has headless and example-browser evidence, but no Metacraft consumer source-save coverage in M49; outline-offset remains headless/UI-only because editor selection chrome owns the browser outline offset, and box-shadow and " &
        "text" & "-shadow stay outside this row.",
      genericRefs),
    propertyEvidenceRow("filters",
      @["filter"],
      ltpesValidated, true, true, true, true, true,
      "Filter function editing is validated through the full evidence chain; backdrop-filter and mix-blend-mode remain headless/UI capabilities only and are not claimed as validated.",
      genericRefs),
    propertyEvidenceRow("transforms_and_transitions",
      @["transform", "transition-duration"],
      ltpesValidated, true, true, true, true, true,
      "Transform and transition-duration are validated through the full evidence chain; transform-origin, transition-timing-function, transition-delay, and animation timelines remain below that bar.",
      genericRefs),
    propertyEvidenceRow("grid_and_flex",
      @["flex" & "-wrap"],
      ltpesConsumerUnvalidated, true, true, true, true, false,
      "Flex-wrap has headless and example-browser evidence, but no Metacraft consumer source-save coverage in M49; grid-auto-flow, grid-template-columns, gap, and named-area authoring are not claimed as validated here.",
      genericRefs),
    propertyEvidenceRow("overflow_position_and_sizing",
      @["aspect-ratio"],
      ltpesValidated, true, true, true, true, true,
      "Aspect-ratio is validated through the full evidence chain; overflow-x, overscroll-behavior, inset, min-width, and constraint solving remain below that bar.",
      genericRefs),
    propertyEvidenceRow("responsive_variants",
      @["sm:gap"],
      ltpesBrowserLimited, true, true, false, false, false,
      "The sm:gap source plan is covered headlessly, but M49 does not add objective responsive browser assertions or Metacraft consumer saves for responsive variants.",
      genericRefs),
    propertyEvidenceRow("pseudo_state_variants",
      @["hover:background-color", "focus:outline-offset",
        "active:transform"],
      ltpesReadOnly, false, false, false, false, false,
      "Pseudo-state variants are read-only future workflow metadata; M49 does not claim hover, focus, or active browser behavior, visual evidence, or source-plan exercise.",
      genericRefs),
    propertyEvidenceRow("container_queries",
      @["container-type", "container-name", "@container"],
      ltpesReadOnly, false, false, false, false, false,
      "Container-query metadata is represented in the matrix as read-only until source ownership and browser controls are implemented.",
      @["docs/contributors/editor-long-tail-property-evidence.md",
        "tests/test_editor_release_gate.nim"])
  ]

func hasUnsupportedNumericUnit(raw: string): bool =
  let text = raw.strip()
  if text.len == 0 or text.startsWith("calc("):
    return false

  var index = 0
  if text[index] in {'-', '+'}:
    inc index
  var sawDigit = false
  while index < text.len and (text[index].isDigit or text[index] == '.'):
    if text[index].isDigit:
      sawDigit = true
    inc index
  if not sawDigit or index >= text.len:
    return false

  let suffix = text[index .. ^1].toLowerAscii()
  if suffix in cssLengthUnits or suffix in ["%", "ms", "s"]:
    return false
  suffix.allIt(it.isAlphaAscii)

func tokenNameFromRaw(raw: string): string =
  ## The token a value references, or "": `dsl/style_provenance`'s reading,
  ## so the inspector and the DSL's provenance agree on every spelling
  ## (`var(--name[, fallback])` names the custom property only).
  tokenReferenceIn(raw)

func familyListParts(text: string): seq[string] =
  ## ``text`` cut at the commas that separate its families. A comma inside a
  ## quoted name, after a backslash or inside a comment belongs to that name
  ## or comment (CSS Fonts 4 §2.1: a quoted family name is a string, and its
  ## contents are the name; CSS Syntax 3 §4.3.7 escapes, §4.3.2 comments).
  var start = 0
  var i = 0
  var quote = '\0'
  while i < text.len:
    let c = text[i]
    if c == '\\':
      i += 2
      continue
    if quote != '\0':
      if c == quote: quote = '\0'
    elif c in {'"', '\''}:
      quote = c
    elif c == '/' and i + 1 < text.len and text[i + 1] == '*':
      let close = text.find("*/", i + 2)
      if close < 0: break
      i = close + 2
      continue
    elif c == ',':
      result.add text[start ..< i]
      start = i + 1
    inc i
  result.add text[start ..< text.len]

func holdsVarReference(text: string): bool =
  ## Whether ``text`` holds a real `var()` reference: one outside a string
  ## and outside a comment (CSS Syntax 3 §4.3.2: a comment is not part of
  ## the value, so `#FFF /* var(--x) */` holds none).
  hasVarReference(stripCssComments(text).text)

proc parseCssPropertyValue*(property, raw: string;
    variant = crvBase): CSSPropertyValue =
  let text = raw.strip()
  let prop = property.normalizedCssName()
  result = CSSPropertyValue(raw: raw, canonical: text, variant: variant)

  let token = tokenNameFromRaw(text)
  if token.len > 0:
    result.kind = cvkTokenReference
    result.tokenName = token
    # A `var()` reference is CSS and is written as typed: its fallback and
    # any other part stay, so every writer (CSS, the native source worker,
    # the example's stylesheet) receives a valid declaration (editor spec:
    # "Editing the token keeps the use-site `var()` binding intact";
    # "Planned interaction parity": a value is written as it is or refused).
    # The token identity is `tokenName`, not the written text. Only the
    # design-schema spellings (`token(key)`, `$key`) keep the `token(key)`
    # form their token workflows read.
    if not text.startsWith("var(--"):
      result.canonical = "token(" & token & ")"
    return

  if isLoneMathFunction(text):
    result.kind = cvkLengthPercentage
    return
  if text.contains("gradient("):
    result.kind = cvkGradient
    return
  if prop.contains("shadow"):
    result.kind = cvkShadow
    return
  if prop == "font-family":
    result.kind = cvkFontStack
    # A family list the editor already took (any holding a lower-case
    # `var(`, which `validFontFamilyList` admits) keeps its written form; a
    # `var()` spelled otherwise (`VAR(--f),serif`) is accepted only as valid
    # at parse time and is written exactly as typed (editor spec "Planned
    # interaction parity": a value is written as it is or refused).
    # Only the separating commas are spaced; a quoted name, an escaped
    # comma and a comment are written as typed (spec "Planned interaction
    # parity": a value is written or refused, never changed).
    if not holdsVarReference(text) or "var(" in text:
      result.canonical = familyListParts(text).mapIt(it.strip()).join(", ")
    return
  if prop == "z-index":
    result.kind = cvkZIndex
    discard tryParseFloatValue(text, result.numeric)
    return
  if prop == "opacity":
    result.kind = cvkOpacity
    if text.endsWith("%"):
      var parsed = 0.0
      if tryParseFloatValue(text[0 ..< text.len - 1], parsed):
        # The ratio at the percent's precision: `80.0126%` is `0.800126`,
        # not the binary64 quotient `0.8001260000000001`.
        result.numeric = percentToRatio(parsed)
        result.canonical = $result.numeric
    else:
      discard tryParseFloatValue(text, result.numeric)
    return
  if prop in ["transition-duration", "transition-delay", "animation-duration",
      "animation-delay"]:
    for unit in ["ms", "s"]:
      if text.endsWith(unit):
        result.kind = cvkLength
        result.unit = unit
        discard tryParseFloatValue(text[0 ..< text.len - unit.len],
          result.numeric)
        return
  if prop.contains("timing-function") or text.startsWith("cubic-bezier("):
    result.kind = cvkTimingFunction
    return
  if prop.startsWith("transition"):
    result.kind = cvkTransition
    return
  if prop in ["transform", "transform-origin", "translate", "scale", "rotate"]:
    result.kind = cvkTransform
    return
  if prop.contains("filter"):
    result.kind = cvkFilter
    return
  if prop.startsWith("overflow"):
    result.kind = cvkOverflow
    return
  if prop == "aspect-ratio" and text.contains("/"):
    result.kind = cvkLengthPercentage
    return
  if text.startsWith("#") or text.toLowerAscii().startsWith("rgb(") or
      text.toLowerAscii().startsWith("rgba(") or text.toLowerAscii().startsWith("hsl(") or
      text.toLowerAscii().startsWith("hsla("):
    result.kind = cvkColor
    # A colour is written in lower case, which CSS reads the same (function
    # names, hex digits, units and keywords are ASCII case-insensitive). A
    # custom property name is not (CSS Variables 1 §2; editor spec "Token
    # names are case-sensitive"): `rgb(var(--Ink) 0 0)` folded would name
    # `--ink`. A colour holding `var()` is therefore written as typed.
    result.canonical = if holdsVarReference(text): text else: text.toLowerAscii()
    return
  if text.endsWith("%"):
    result.kind = cvkPercentage
    result.unit = "%"
    discard tryParseFloatValue(text[0 ..< text.len - 1], result.numeric)
    return
  # A word is never a length, even one ending in a unit's letters
  # (`contents`, `stretch`, `list-item`, a custom `brand-ticks`).
  if not cssIdentifier(text):
    let (number, unit) = splitCssDimension(text)
    if number.len > 0 and (unit.toLowerAscii() in cssLengthUnits or
        unit in ["ms", "s"]):
      result.kind = cvkLength
      result.unit = unit
      discard tryParseFloatValue(number, result.numeric)
      return
    for unit in ["px", "rem", "em", "vw", "vh", "ch", "ms", "s"]:
      if text.endsWith(unit):
        result.kind = cvkLength
        result.unit = unit
        discard tryParseFloatValue(text[0 ..< text.len - unit.len], result.numeric)
        return
  if text in ["auto", "none", "inherit", "initial", "unset", "block", "flex",
      "grid", "inline", "inline-block", "visible", "hidden", "clip", "scroll",
      "auto", "relative", "absolute", "fixed", "sticky", "solid", "dashed",
      "dotted", "pointer", "default", "not-allowed", "cover", "contain",
      "center", "left", "right", "top", "bottom", "uppercase", "lowercase",
      "capitalize", "nowrap", "pre-wrap", "ellipsis", "contain", "multiply",
      "screen", "overlay"]:
    result.kind = cvkKeyword
    return
  result.kind = cvkKeyword

func validTransformValue(raw: string): bool =
  ## `transform: none | <transform-list>`: transform functions with their
  ## argument counts and types (CSS Transforms 1 §6, §11).
  let text = raw.strip().toLowerAscii()
  if text in cssWideKeywords or text == "none" or "var(" in text:
    return true
  isCompleteFunction(text) and validTransformList(text)

const ownGrammarProperties = ["rotate", "translate", "scale",
  "transform-origin", "font", "transition", "perspective", "text-indent",
  "flex"]
  ## Properties judged as a whole by their own grammar, not by the value
  ## kinds and units of the single-value rules.

func ownGrammarProblem(propName, raw: string): string =
  ## Why ``raw`` is not a value of ``propName`` (one of
  ## `ownGrammarProperties`), or "" when it is one.
  let text = raw.strip().toLowerAscii()
  if text in cssWideKeywords or "var(" in text: return ""
  case propName
  of "rotate":
    if validRotateProperty(text): ""
    else: "rotate takes none, an angle, or an axis (x, y, z or three numbers) and an angle."
  of "translate":
    if validTranslateProperty(text): ""
    else: "translate takes none, or one or two lengths or percentages and an optional z length."
  of "scale":
    if validScaleProperty(text): ""
    else: "scale takes none, or one to three numbers or percentages."
  of "transform-origin":
    if validTransformOrigin(text): ""
    else: "transform-origin takes position keywords or lengths and percentages for x and y, and an optional z length."
  of "font":
    if validFontShorthandValue(text): ""
    else: "font takes a system font, or optional style, variant, weight and width, then a size, an optional / line-height, and a family list."
  of "perspective":
    if validPerspectiveProperty(text): ""
    else: "perspective takes none or a non-negative length."
  of "text-indent":
    if validTextIndent(text): ""
    else: "text-indent takes a length or percentage, with optional hanging and each-line."
  of "flex":
    if validFlexShorthand(text): ""
    else: "flex takes none, or a grow factor, an optional shrink factor and a basis (non-negative factors; basis auto, content or a non-negative length or percentage)."
  of "transition":
    if validTransitionShorthand(text): ""
    else: "transition takes comma-separated transitions, each a property, a non-negative duration, an easing function and a delay, each at most once."
  else: ""

func cssValueKindWords(kind: CSSValueKind): string =
  ## A value kind as a refusal names it to the user (never the enum name).
  case kind
  of cvkKeyword: "this keyword"
  of cvkLength: "a length"
  of cvkPercentage: "a percentage"
  of cvkLengthPercentage: "a length or percentage"
  of cvkColor: "a colour"
  of cvkGradient: "a gradient"
  of cvkShadow: "a shadow"
  of cvkFontStack: "a font family list"
  of cvkZIndex: "a number"
  of cvkOpacity: "an opacity"
  of cvkTimingFunction: "a timing function"
  of cvkTokenReference: "a design token"
  of cvkTransform: "a transform"
  of cvkTransition: "a transition"
  of cvkFilter: "a filter"
  of cvkOverflow: "an overflow value"
  of cvkAccessibility: "an accessibility value"

const nonNegativeLengthProperties = ["width", "height", "min-width",
  "min-height", "max-width", "max-height", "block-size", "inline-size",
  "min-block-size", "min-inline-size", "max-block-size", "max-inline-size",
  "font-size", "line-height", "gap", "row-gap", "column-gap", "border-width",
  "border-top-width", "border-right-width", "border-bottom-width",
  "border-left-width", "column-width", "column-rule-width", "flex-basis"]
  ## Properties whose lengths and percentages have no negative values: CSS
  ## Sizing 3 §3.1-3.3 and CSS Logical 1 §4 (sizes), CSS Fonts 4 §2.5
  ## (font-size), CSS Inline 3 §4.2 (line-height), CSS Box Alignment 3 §8.1
  ## (gaps), CSS Backgrounds 3 §4.3 (`<line-width>`), CSS Multi-column 1
  ## §2.1 and §4.2, and CSS Flexbox 1 §7.3.3 (flex-basis takes `<'width'>`).
  ## perspective has its own grammar. Padding, radii and outline widths
  ## keep their own messages below.

func cssDiagnostic(kind: PropertyEditDiagnosticKind; prop: PropertyInfo;
    message: string): PropertyEditDiagnostic =
  PropertyEditDiagnostic(
    kind: kind,
    message: message,
    file: prop.sourceFile,
    line: prop.sourceLine,
    property: prop.name)

proc cssComponentAccepted(property, value: string): bool

func cssLengthTakingProperty(propName: string): bool =
  ## Whether ``propName`` takes a length in CSS where the editor's value
  ## categories do not list one (or not every form of one), so that a
  ## length it refuses there is one it cannot check, not one the property
  ## refuses: `border-spacing` (CSS Tables 3 §6.2), `border-image-width` and
  ## `border-image-outset` (Backgrounds 3 §6.5-6.6), a side's border
  ## shorthand (§4.4, its width), `background` (§3.10, its position and
  ## size), `column-width` and `column-rule-width` (Multi-column 1 §2.1,
  ## §4.2), `stroke-width` (SVG 2), `tab-size` (Text 3 §4.2),
  ## `text-decoration-thickness` and `text-underline-offset` (Text
  ## Decoration 4 §2.4, §2.7), `scroll-margin*` and `scroll-padding*`
  ## (Scroll Snap 1 §4.1-4.2), `word-spacing` and `outline-width`.
  propName in ["word-spacing", "outline-width", "border-spacing",
    "border-image-width", "border-image-outset", "border-top", "border-right",
    "border-bottom", "border-left", "background", "column-width",
    "column-rule-width", "stroke-width", "tab-size",
    "text-decoration-thickness", "text-underline-offset"] or
    propName.startsWith("scroll-margin") or propName.startsWith("scroll-padding")

func cssNumberTakingProperty(propName: string): bool =
  ## Of `cssLengthTakingProperty`'s properties, those that also take a plain
  ## number: `tab-size` (Text 3 §4.2), `border-image-width` and
  ## `border-image-outset` (Backgrounds 3 §6.5-6.6), `stroke-width` (SVG 2).
  propName in ["tab-size", "border-image-width", "border-image-outset",
    "stroke-width"]

func cssPercentTakingProperty(propName: string): bool =
  ## Of `cssLengthTakingProperty`'s properties, those that also take a
  ## percentage.
  propName in ["border-image-width", "background", "stroke-width",
    "text-decoration-thickness", "text-underline-offset"] or
    propName.startsWith("scroll-padding")

func borderPropertyTakesColour(propName: string): bool =
  ## Of the border category and the `border-*` properties, those whose own
  ## grammar takes a colour: the colour longhands, `border`, a side's or a
  ## logical side's shorthand (CSS Backgrounds 3 §4.1, §4.4; CSS Logical 1)
  ## and `outline` (CSS UI 4).
  propName.endsWith("-color") or propName in ["border", "border-top",
    "border-right", "border-bottom", "border-left", "border-block",
    "border-inline", "border-block-start", "border-block-end",
    "border-inline-start", "border-inline-end", "outline"]

const MathReasonTail = "() must hold a complete expression whose " &
  "operands have the types this property takes."
  ## What is wrong with a math function, after its name.

proc cssValueShapeDiagnostics(prop: PropertyInfo;
    normalized: CSSPropertyValue): seq[PropertyEditDiagnostic] =
  ## The single-value rules: the value's kind, unit, range and keyword.
  let category = cssPropertyCategory(prop.name)
  let allowed = allowedValueKinds(category)
  let propName = prop.name.normalizedCssName()
  let raw = normalized.raw.strip()
  if propName in ownGrammarProperties and normalized.kind != cvkTokenReference:
    let problem = ownGrammarProblem(propName, raw)
    if problem.len > 0:
      result.add cssDiagnostic(pedInvalidCssValue, prop, problem)
    return
  let isRadius = propName == "border-radius" or
    (propName.startsWith("border-") and propName.endsWith("-radius"))
  # Two properties the category table leaves without lengths take them:
  # `word-spacing` a length or percentage like `letter-spacing` (CSS Text 4
  # §8.1), `outline-width` a `<line-width>` length (CSS UI 4 §4.2).
  let spacingLength = (propName == "word-spacing" and
      normalized.kind in {cvkLength, cvkPercentage, cvkLengthPercentage}) or
    (propName == "outline-width" and
      normalized.kind in {cvkLength, cvkLengthPercentage})
  # A border width is a `<line-width>` (CSS Backgrounds 3 §4.3): the border
  # category's colours are the colour longhands' and the shorthand's, not
  # the widths'. `border-image-width` is not one (§6.5: lengths, percentages,
  # numbers or auto); it refuses a colour too, in the general words.
  let isBorderWidth = propName == "border-width" or
    (propName.startsWith("border-") and propName.endsWith("-width"))
  let isLineWidth = isBorderWidth and propName != "border-image-width"
  # The border category lists colours for its colour longhands and its
  # shorthands; a border property whose own grammar takes none refuses one:
  # a style is keywords (CSS Backgrounds 3 §4.2), border-spacing lengths and
  # border-collapse a keyword (CSS Tables 3), border-image* an image,
  # numbers or keywords (Backgrounds 3 §6), outline-offset a length (CSS UI 4).
  let colourNotTaken = normalized.kind == cvkColor and
    (propName.startsWith("border") or category == cpcBorder) and
    not borderPropertyTakesColour(propName)
  # Text that first reads as a length but is no list of lengths (`2 px`,
  # `opacity 1s`) in a property that takes lengths: a kind sentence would
  # call it a length the property refuses; the reason that says what is
  # wrong with it comes later and is the one shown.
  var unchecked = false
  let misreadLength = cssLengthTakingProperty(propName) and
    normalized.kind == cvkLength and not raw.splitWhitespace().allIt(
      splitCssDimension(it).number.len > 0 and
      splitCssDimension(it).unit.toLowerAscii() in cssLengthUnits)
  if not spacingLength and ((isRadius and normalized.kind notin {cvkKeyword, cvkLength,
      cvkPercentage, cvkLengthPercentage, cvkTokenReference}) or
      (isBorderWidth and normalized.kind == cvkColor) or colourNotTaken or
      (not isRadius and normalized.kind notin allowed and not (
      propName == "opacity" and normalized.kind == cvkOpacity))):
    # A math function reads as a length-or-percentage before its operands
    # are typed. In a property that takes lengths or percentages that kind
    # is no reason: the math function's own check below says what is wrong
    # (`calc(2)` in font-size is a number, `calc(1px + )` is incomplete), so
    # the kind sentence, which would say the property takes no lengths, is
    # left out when that check refuses, and is put in words that hold when
    # it does not (the value is still refused, as before).
    # Some properties take lengths in CSS although their category here does
    # not list them, or not every form of one (`cssLengthTakingProperty`).
    let lengthInCss = cssLengthTakingProperty(propName)
    let takesLengths = isRadius or isBorderWidth or lengthInCss or
      allowed.anyIt(it in {cvkLength, cvkPercentage, cvkLengthPercentage})
    # Such a length the editor's category refuses is one it cannot check,
    # not one the property refuses.
    # (Lengths only: `opacity 1s` or `2 px` is no list of lengths, whatever
    # kind it first reads as.)
    let lengthList = raw.splitWhitespace().allIt(
      splitCssDimension(it).number.len > 0 and
      splitCssDimension(it).unit.toLowerAscii() in cssLengthUnits)
    # A math value is unchecked only when it is well formed as a length (or
    # a length-percentage, where the property takes percentages): malformed
    # math (`calc(1px + )`, `calc(10px + 1s)`) is refused for that, with the
    # calc() reason below, whatever the property's lengths.
    # (A number too, where the property takes one: `tab-size: calc(2)`.)
    var mathTypes = if cssPercentTakingProperty(propName): cssLengthPercentTypes
                    else: cssLengthTypes
    if cssNumberTakingProperty(propName): mathTypes.incl cmtNumber
    let wellFormedMath = normalized.kind == cvkLengthPercentage and
      (not startsWithMathFunction(raw) or
       cssMathFunctionCall(raw, mathTypes))
    let uncheckedLength = lengthInCss and
      ((normalized.kind == cvkLength and lengthList) or
       wellFormedMath or
       (normalized.kind == cvkPercentage and cssPercentTakingProperty(propName)))
    # For these the calc() check below does not know their lengths either,
    # so its sentence would call a well-formed calc() malformed: the
    # unchecked-length reason comes first instead.
    let mathValue = normalized.kind == cvkLengthPercentage and takesLengths and
      not uncheckedLength
    let mathRefused = mathValue and startsWithMathFunction(raw) and
      not cssMathFunctionCall(raw, cssMathTypesFor(propName, cssComponentAccepted))
    unchecked = uncheckedLength and not (isLineWidth and normalized.kind == cvkColor)
    if not mathRefused:
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        if isLineWidth and normalized.kind == cvkColor:
          "`" & propName & "` takes a width (a length, thin, medium or thick), not a colour."
        elif uncheckedLength:
          "The editor cannot check " & raw & " for `" & propName &
            "` yet, so it is not written."
        else:
          "`" & propName & "` does not take " & cssValueKindWords(normalized.kind) &
            " (" & raw & ").")

  if hasUnsupportedNumericUnit(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Unsupported CSS unit in '" & raw & "'.")
  if normalized.kind == cvkLength and
      normalized.unit.toLowerAscii() notin cssLengthUnits and
      normalized.unit notin ["ms", "s"]:
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Unsupported CSS length unit '" & normalized.unit & "'.")
  if normalized.kind == cvkLength:
    var parsed = 0.0
    let amount = raw[0 ..< raw.len - normalized.unit.len]
    # The amount is one CSS number token (CSS Syntax 3 §4.3.12): `1.px` is
    # a number, a `.` and an identifier, not a dimension.
    if not tryParseFloatValue(amount, parsed) or
        splitCssDimension(amount).number != amount:
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        "CSS length values must use a numeric amount.")
    if normalized.unit in ["ms","s"] and propName notin
        ["transition-duration","transition-delay","animation-duration","animation-delay"]:
      result.add cssDiagnostic(pedInvalidCssValue,prop,"This property requires a spatial CSS length unit.")
  if normalized.kind == cvkPercentage:
    var parsed = 0.0
    if raw.len <= 1 or not tryParseFloatValue(raw[0 ..< raw.len - 1], parsed) or
        splitCssDimension(raw[0 ..< raw.len - 1]).number != raw[0 ..< raw.len - 1]:
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        "CSS percentage values must use a numeric amount.")
  if normalized.kind in {cvkLength, cvkPercentage} and
      propName notin ["z-index", "rotate"] and
      normalized.numeric < 0 and (propName.startsWith("padding") or
        (propName.startsWith("border-") and propName.endsWith("radius"))):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Padding and corner radius values cannot be negative.")
  if propName in nonNegativeLengthProperties and
      normalized.kind in {cvkLength, cvkPercentage} and normalized.numeric < 0:
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      propName & " cannot be negative.")
  if propName == "outline-width" and normalized.kind == cvkLength and
      normalized.numeric < 0:
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Outline widths cannot be negative.")
  if propName in ["transition-duration", "transition-delay", "animation-duration",
      "animation-delay"] and normalized.kind == cvkLength and
      normalized.numeric < 0:
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Motion timing values cannot be negative.")
  if normalized.kind == cvkOpacity and (normalized.numeric < 0 or
      normalized.numeric > 1):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Opacity must be between 0 and 1.")
  if normalized.kind == cvkOpacity:
    var parsed = 0.0
    let opacityText = if raw.endsWith("%"): raw[0 ..< raw.len - 1] else: raw
    if not tryParseFloatValue(opacityText, parsed):
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        "Opacity must be numeric.")
  if normalized.kind == cvkZIndex:
    # `auto | <integer>` (CSS 2.1 §9.9.1): a sign and digits only, so a
    # fraction or an exponent (`1.0`, `1e2`, `1e-2`) is refused, as `order`
    # refuses it (``cssIntegerText``, CSS Values 4 §5.2).
    # `auto` is z-index's keyword (CSS 2.1 §9.9.1, CSS Positioned Layout 3
    # §4.1), in any case.
    var parsed = 0.0
    if normalized.canonical.strip().toLowerAscii() != "auto" and
        (not cssIntegerText(normalized.canonical) or
        not tryParseFloatValue(normalized.canonical, parsed)):
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        "z-index must be an integer.")
  if normalized.kind == cvkColor and not validCssColorLiteral(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Color literals must contain complete finite color channels.")
  if normalized.kind == cvkColor and raw.startsWith("#"):
    let hex = raw[1 .. ^1]
    if hex.len notin [3, 4, 6, 8] or
        not hex.allIt(it.isDigit or it.toLowerAscii() in {'a'..'f'}):
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        "Hex colors must use 3, 4, 6, or 8 hexadecimal digits.")
  if normalized.kind == cvkGradient and not raw.endsWith(")"):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Gradient values must be complete function calls.")
  if normalized.kind == cvkTimingFunction and isCompleteFunction(raw) and
      not validTimingFunctionList(raw.toLowerAscii()):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Timing functions must use a known keyword or function.")
  if normalized.kind == cvkTimingFunction and not isCompleteFunction(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Timing function calls must be complete.")
  if normalized.kind == cvkLengthPercentage and
      startsWithMathFunction(raw) and
      not cssMathFunctionCall(raw, cssMathTypesFor(propName, cssComponentAccepted)):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      cssFunctionName(raw) & MathReasonTail)
  elif normalized.kind != cvkLengthPercentage:
    let misplaced = misplacedMathFunction(propName, raw)
    if misplaced.len > 0:
      result.add cssDiagnostic(pedInvalidCssValue, prop,
        misplaced & MathReasonTail)
  if normalized.kind == cvkOverflow and not validKeywordForProperty(propName, raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Unsupported keyword '" & raw & "' for " & propName & ".")
  if propName in ["filter", "backdrop-filter"] and not validFilterList(raw.toLowerAscii()):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Filter values must use supported CSS filter functions.")
  if propName == "transform" and not validTransformValue(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Transform values must use supported CSS transform functions.")
  if propName in ["transition-property", "transition-duration",
      "transition-delay"] and not validTransitionValue(propName, raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      if propName == "transition-property":
        "Transition property must be all, none, or CSS property names."
      else:
        "Transition times must be comma-separated durations in s or ms.")
  if propName in ["box-shadow", "text-shadow"] and not validShadowValue(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Shadow values must be none or complete shadow layers.")
  if propName == "aspect-ratio" and not validAspectRatio(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Aspect ratio must be auto or a positive width / height pair.")
  if (normalized.kind == cvkKeyword or (propName in keywordOnlyProperties and
      normalized.kind in {cvkLength, cvkPercentage})) and
      not validKeywordForProperty(propName, raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Unsupported keyword '" & raw & "' for " & propName & ".")
  if propName == "font-family" and not validFontFamilyList(raw):
    result.add cssDiagnostic(pedInvalidCssValue, prop,
      "Font families must be a comma-separated list of names or quoted strings.")
  # A property with a grammar of its own (a shadow, a transform, a filter, a
  # transition time list, an aspect ratio, a family list) says what is wrong
  # in its own words. Its reason is the true one for any value it refuses, a
  # lone math function included (`box-shadow: calc(10px + 5px)` is a length,
  # not a shadow layer, but box-shadow does take lengths, inside one), so it
  # comes first -- the reason a row shows -- and the generic kind and calc()
  # sentences, which would say the property takes no lengths or that a
  # well-formed calc() is malformed, are left out (the value is refused all
  # the same).
  const grammarReasons = [
    "Filter values must use supported CSS filter functions.",
    "Transform values must use supported CSS transform functions.",
    "Transition property must be all, none, or CSS property names.",
    "Transition times must be comma-separated durations in s or ms.",
    "Shadow values must be none or complete shadow layers.",
    "Aspect ratio must be auto or a positive width / height pair.",
    "Font families must be a comma-separated list of names or quoted strings."]
  # An unchecked length is refused for that alone: the calc() and amount
  # checks below read the property with the same incomplete grammar, so
  # their sentences would call a well-formed value malformed.
  if unchecked:
    result = result.filterIt(not it.message.endsWith(MathReasonTail) and
      it.message != "CSS length values must use a numeric amount.")
    # A reason the property's own range gives (`column-width` cannot be
    # negative) says more than that the editor cannot check it: it leads.
    if result.len > 1 and result[0].message.startsWith("The editor cannot check "):
      result.add result[0]
      result.delete(0)
  if misreadLength and result.len > 1 and
      result[0].message.startsWith("`" & propName & "` does not take "):
    result.delete(0)
  var own = -1
  for i, d in result:
    if d.message in grammarReasons:
      own = i
      break
  if own >= 0:
    let kindPrefix = "`" & propName & "` does not take "
    var ordered = @[result[own]]
    for i, d in result:
      if i == own or d.message.startsWith(kindPrefix) or
          d.message.endsWith(MathReasonTail):
        continue
      ordered.add d
    result = ordered

proc cssValueDiagnostics(prop: PropertyInfo;
    normalized: CSSPropertyValue): seq[PropertyEditDiagnostic] =
  ## A value a whole-value grammar shows valid (a CSS-wide keyword, a list,
  ## a multi-component value, checked function arguments) is accepted;
  ## anything else is judged by the single-value rules.
  let propName = prop.name.normalizedCssName()
  if (propName in gridLineProperties or propName in counterProperties) and
      normalized.kind != cvkTokenReference:
    # A whole-value grammar decides these on its own (CSS Grid 2 §8.3-8.4,
    # CSS Lists 3 §4), whatever single value the text first parses as:
    # `grid-row: 1 / -1 / 2` or `( 1 ) / ( 3 )` is not a placement however
    # its parts read.
    if validGridLineOrCounterValue(propName, normalized.raw):
      return @[]
    return @[cssDiagnostic(pedInvalidCssValue, prop,
      if propName in counterProperties:
        propName & " must be none or counter names, each optionally " &
          "followed by an integer."
      else:
        propName & " must be " & (case propName
          of "grid-row", "grid-column": "one or two grid lines separated by /"
          of "grid-area": "one to four grid lines separated by /"
          else: "one grid line") &
          ": auto, a line name, a non-zero integer with an optional name, " &
          "or span with a positive integer, a name, or both.")]
  if cssValueAcceptedByGrammar(propName, normalized.raw.strip(),
      cssComponentAccepted):
    return @[]
  result = cssValueShapeDiagnostics(prop, normalized)
  if result.len > 0 and multiComponentLimit(propName) > 0:
    # A list of the property's own values: name the first part it refuses.
    let parts = cssSpaceItems(normalized.raw.strip())
    if parts.len > 1:
      for part in parts:
        if part == "/": continue
        let partProblems = cssValueShapeDiagnostics(prop,
          parseCssPropertyValue(prop.name, part, normalized.variant))
        if partProblems.len > 0 and not cssValueAcceptedByGrammar(propName,
            part, cssComponentAccepted):
          # First, so the row shows the part it refuses.
          result.insert(cssDiagnostic(pedInvalidCssValue, prop,
            "In '" & part & "': " & partProblems[0].message), 0)
          break

proc cssComponentAccepted(property, value: string): bool =
  cssValueDiagnostics(PropertyInfo(name: property, directStyleAllowed: true),
    parseCssPropertyValue(property, value)).len == 0

func designTokenSpelling(raw: string): bool =
  ## Whether ``raw`` is in one of the design-schema token spellings
  ## (`token(key)`, `$key`), which are not CSS and are written in the
  ## `token(key)` form (`parseCssPropertyValue`). Such a value holding a
  ## `var()` -- `$a var(--b)` -- would be written changed, so the parse-time
  ## relaxation below does not admit it (editor spec "Planned interaction
  ## parity": a value is written as it is or refused, never changed). A
  ## value starting with `var(--` is written as typed and is not one.
  tokenNameFromRaw(raw).len > 0 and not raw.strip().startsWith("var(--")

proc validateCssValue(prop: PropertyInfo; request: PropertyEditRequest;
    normalized: CSSPropertyValue; varRelaxed: bool): seq[PropertyEditDiagnostic]

proc arithmeticReading(property, raw: string): tuple[count: int, value: string]

func spacedUnitText(raw: string): string =
  ## `2 px` -> `2px`: the text joined, when ``raw`` is one number, white
  ## space and a CSS unit or `%`; else "".
  let parts = raw.strip().splitWhitespace()
  if parts.len != 2: return ""
  let (number, unit) = splitCssDimension(parts[0])
  if number.len == 0 or number != parts[0] or unit.len > 0: return ""
  let u = parts[1].toLowerAscii()
  if u == "%" or u in cssLengthUnits or u in ["deg", "rad", "grad", "turn",
      "s", "ms", "hz", "khz", "dpi", "dpcm", "dppx", "x", "fr"]:
    parts[0] & parts[1]
  else: ""

const SharedDisplayContentsMessage = "Shared display: contents edits are " &
  "not allowed because descendants lose layout ownership."

func setsDisplayContents(property: string; value: CSSPropertyValue): bool =
  ## Whether ``value`` is `display: contents` as CSS reads it: comments are
  ## not part of a value, and a keyword is the name it spells in any case.
  ## A value whose keyword only the element can tell (`var()`, `inherit`) is
  ## not known here to be it.
  property.normalizedCssName() == "display" and
    keywordText(value.canonical.withoutCssComments()) == "contents"

proc validateCssPropertyValue*(prop: PropertyInfo; request: PropertyEditRequest;
    normalized: CSSPropertyValue): seq[PropertyEditDiagnostic] =
  result = validateCssValue(prop, request, normalized,
    not designTokenSpelling(normalized.raw))
  # A number and its unit separated by a space (`2 px`) are two values to
  # CSS (Syntax 3 §4.3.3: a dimension is a number immediately followed by
  # its unit). That is what is wrong with it, so it is the reason shown,
  # ahead of what the property's grammar makes of the two parts.
  # The joined text is offered only when the property takes it; otherwise
  # the property's own reason leads and the space is noted after it.
  if result.len > 0:
    let spaced = spacedUnitText(normalized.raw)
    if spaced.len > 0:
      result = result.filterIt(it.message notin [
        "CSS length values must use a numeric amount.",
        "CSS percentage values must use a numeric amount."])
      var joined = request
      joined.newValue = spaced
      let joinedReasons = validateCssValue(prop, joined,
        parseCssPropertyValue(prop.name, spaced, normalized.variant),
        not designTokenSpelling(spaced))
      if joinedReasons.len == 0:
        result.insert(cssDiagnostic(pedInvalidCssValue, prop, "`" &
          normalized.raw.strip() & "`: a unit must touch its number (write `" &
          spaced & "`)."), 0)
      else:
        # Nothing but the space was said about it: the property's reason is
        # the one the joined text meets (`font-size: -1.5 em` -> font-size
        # cannot be negative).
        if result.len == 0: result.add joinedReasons[0]
        result.add cssDiagnostic(pedInvalidCssValue, prop, "`" &
          normalized.raw.strip() & "`: a unit must touch its number.")
  # Text typed as arithmetic that CSS reads as several values (`100 -50px`),
  # refused although its arithmetic result would be accepted, is refused
  # with that reading named, not only the property's grammar.
  if result.len > 0:
    let reading = arithmeticReading(prop.name, normalized.raw)
    if reading.value.len > 0:
      var evaluated = request
      evaluated.newValue = reading.value
      if validateCssValue(prop, evaluated,
          parseCssPropertyValue(prop.name, reading.value, normalized.variant),
          true).len == 0:
        result[0].message = "`" & normalized.raw.strip() & "` was read as " &
          $reading.count & " values, not as one expression: a sign " &
          "attached to a number after a space starts a new value. For " &
          "arithmetic, put spaces on both sides of the operator " &
          "(`100 - 50px`). " & result[0].message

proc validateCssValue(prop: PropertyInfo; request: PropertyEditRequest;
    normalized: CSSPropertyValue; varRelaxed: bool): seq[PropertyEditDiagnostic] =
  if request.newValue.strip.len == 0:
    return @[]
  # One declaration value, with every var() well formed (CSS Variables 1 §3;
  # editor spec "Raw CSS toggle"). An open comment is reported by the
  # comment handling below.
  let structure = declarationValueProblem(normalized.raw)
  if structure.len > 0 and structure != "A comment in the value is not closed.":
    return @[cssDiagnostic(pedInvalidCssValue, prop, structure)]
  if "/*" in normalized.raw:
    # A comment is not part of the value (CSS Syntax 3 §4.3.2): the value
    # around it is what is checked. One left open swallows what follows.
    let (closed, stripped) = stripCssComments(normalized.raw)
    if not closed:
      return @[cssDiagnostic(pedInvalidCssValue, prop,
        "A comment in the value is not closed.")]
    if stripped.strip.len == 0:
      return @[cssDiagnostic(pedInvalidCssValue, prop,
        "A value cannot be only a comment.")]
    if stripped != normalized.raw:
      var bare = request
      bare.newValue = stripped
      return validateCssValue(prop, bare,
        parseCssPropertyValue(prop.name, stripped, normalized.variant),
        varRelaxed)
  # Checked once comments are gone: a comment ends the name before it.
  if hasVarReference(normalized.raw):
    let reference = varReferenceProblem(normalized.raw)
    if reference.len > 0:
      return @[cssDiagnostic(pedInvalidCssValue, prop, reference)]
  # A value holding a well-formed var() is valid at parse time (CSS
  # Variables 1 §3.1): whatever the text beside the reference, it is not
  # judged by the property's grammar, even beside a CSS-wide keyword. The
  # reference is matched as CSS reads it (CSS Syntax 3): the function name
  # in any case, with whitespace or comments inside the parentheses, which
  # `hasVarReference` and `varReferenceProblem` above already allow. A value
  # in a design-schema token spelling (`designTokenSpelling`), which would
  # be written changed, is judged as before, by the property's grammar,
  # except beside a CSS-wide keyword. This is the one place that
  # relaxation lives.
  let hasVar = hasVarReference(normalized.raw)
  let wideAmongParts = cssWideKeywordAmongParts(normalized.raw)
  if wideAmongParts and not hasVar:
    return @[cssDiagnostic(pedInvalidCssValue, prop,
      "A CSS-wide keyword (inherit, initial, unset, revert, revert-layer) must be the whole value.")]
  let parseTimeValid = hasVar and (varRelaxed or wideAmongParts)
  result = if parseTimeValid: @[] else: cssValueDiagnostics(prop, normalized)
  if normalized.kind == cvkTokenReference and normalized.tokenName.len == 0:
    result.add cssDiagnostic(pedInvalidTokenReference, prop,
      "Token references must name a token.")
  if prop.sharedCount > 0 and prop.name.setsDisplayContents(normalized):
    result.add cssDiagnostic(pedInvalidPropertyCombination, prop,
      SharedDisplayContentsMessage)
  if prop.origin == poSetStyle and not prop.directStyleAllowed:
    result.add cssDiagnostic(pedSchemaViolation, prop,
      "Direct style edits are blocked unless the project source map explicitly allows them.")

func capturedWithoutProvenance*(originDetail: string): bool =
  ## True when ``originDetail`` marks a value read off the rendered preview
  ## with nothing recording what authored it: the iframe DOM bridge's named
  ## capture (``iframe-dom:``) or its computed-style capture (``computed:``).
  ## Both routes overwrite this detail with the authored construct
  ## (``class:p-4``, a token reference) whenever the element's style
  ## provenance names one (`style_provenance_decode.withStyleProvenance`,
  ## `authoredOnlyProperties`), so the prefix survives only on a value nobody
  ## is known to have written.
  ##
  ## Such a value is not text in any file, so it cannot verify a write
  ## (`sourcePlan`'s expected old value), and it is not evidence that any
  ## shared owner sets it: the capture gives every property a schema key
  ## derived from the element (``<element key>.<property>``), which names
  ## the element, not an owner (`defaultScopeIndex`).
  originDetail.startsWith("iframe-dom:") or
    originDetail.startsWith("computed:")

func diagnostic(kind: PropertyEditDiagnosticKind; prop: PropertyInfo;
    message: string): PropertyEditDiagnostic =
  PropertyEditDiagnostic(
    kind: kind,
    message: message,
    file: prop.sourceFile,
    line: prop.sourceLine,
    property: prop.name)

func diagnostic(kind: PropertyEditDiagnosticKind; element: ElementRef;
    property, message: string): PropertyEditDiagnostic =
  PropertyEditDiagnostic(
    kind: kind,
    message: message,
    file: element.sourceFile,
    line: element.sourceLine,
    property: property)

func fallbackSourceScopeKind(prop: PropertyInfo;
    request: PropertyEditRequest): SourceScopeChoiceKind =
  if request.scope != pesShared: sskLocalInstance
  elif prop.tokenName.startsWith("primitive.") or
      prop.tokenName.startsWith("foundation."): sskGlobalPrimitiveToken
  elif prop.tokenName.len > 0 or prop.origin == poThemeToken: sskSemanticToken
  elif prop.schemaKey.startsWith("components.") or prop.variantKey.len > 0:
    sskComponentSchemaApi
  elif prop.schemaKey.startsWith("fixtures."): sskStoryFixture
  elif prop.schemaKey.startsWith("classes.") or prop.sharedCount > 0:
    sskSharedClass
  else: sskLocalInstance

func selectedSourceScopeKind(prop: PropertyInfo; request: PropertyEditRequest;
    choices: seq[SourceScopeChoice]): SourceScopeChoiceKind =
  if request.scope != pesShared:
    return sskLocalInstance
  for choice in choices:
    if choice.kind != sskLocalInstance and choice.editable and
        choice.schemaKey in [prop.schemaKey, prop.tokenName, prop.variantKey]:
      return choice.kind
  for choice in choices:
    if choice.kind != sskLocalInstance and choice.editable and
        (choice.schemaKey.len > 0 or choice.usageCount > 0):
      return choice.kind
  prop.fallbackSourceScopeKind(request)

proc editRecord(prop: PropertyInfo; request: PropertyEditRequest;
    sourceScopeChoices: seq[SourceScopeChoice] = @[]): EditRecord =
  let normalized = parseCssPropertyValue(prop.name, request.newValue)
  EditRecord(
    file: prop.sourceFile,
    line: prop.sourceLine,
    property: prop.name,
    oldValue: prop.value,
    newValue: request.newValue,
    origin: prop.origin,
    originDetail: prop.originDetail,
    scope: request.scope,
    sourceScope: prop.selectedSourceScopeKind(request, sourceScopeChoices),
    isShared: request.scope == pesShared,
    editOrigin: request.origin,
    sourcePlanKind: prop.cssSourcePlanKind(request, normalized))

proc sourcePlan(prop: PropertyInfo; request: PropertyEditRequest;
    sourceScopeChoices: seq[SourceScopeChoice] = @[]): SourceEditPlan =
  let normalized = parseCssPropertyValue(prop.name, request.newValue)
  let planKind = prop.cssSourcePlanKind(request, normalized)
  let before = prop.originDetail & " " & prop.name & ": " & prop.value
  let after = prop.originDetail & " " & prop.name & ": " & normalized.canonical
  let expectedOld =
    # A value nobody authored cannot be used to verify what was authored.
    #
    # `expectedOldValue` is checked by looking for it VERBATIM in the file,
    # which only works when the property's value is the text that is in the
    # file. For anything read off `getComputedStyle` it is not: the browser
    # reports `letter-spacing` as `-0.01px` while the stylesheet says
    # `var(--sys-tracking-display)`, so the check refused every such edit
    # with "Source changed before the pending edit could be applied" -- a
    # conflict against a change nobody made.
    #
    # `iframe-dom:` was already exempt for this reason. `computed:` is the
    # same capture by a different route and needs the same exemption; it was
    # added later and this was missed, which is exactly the kind of thing two
    # spellings of one idea cost.
    if prop.originDetail.capturedWithoutProvenance: ""
    else: prop.value
  let variantSuffix =
    if prop.variantKey.len > 0: ":" & prop.variantKey else: ""
  SourceEditPlan(
    file: prop.sourceFile,
    line: prop.sourceLine,
    property: prop.name,
    oldValue: prop.value,
    newValue: normalized.canonical,
    originDetail: prop.originDetail,
    scope: request.scope,
    sourceScope: prop.selectedSourceScopeKind(request, sourceScopeChoices),
    planKind: planKind,
    schemaKey: prop.schemaKey,
    tokenName: if normalized.tokenName.len > 0: normalized.tokenName else: prop.tokenName,
    variantKey: prop.variantKey,
    sourceScopeChoices: sourceScopeChoices,
    reversible: true,
    previewBefore: before,
    previewAfter: after,
    formatterHook: "format-css-source-plan",
    regeneratorHook:
      if planKind in {cspStructuredSchemaUpdate, cspTokenUpdate}:
        "regenerate-design-system"
      else:
        "",
    conflictKey: prop.sourceFile & ":" & $prop.sourceLine & ":" & prop.name &
      variantSuffix,
    expectedOldValue: expectedOld)

proc sourceScopeChoices*(schema: DesignSystemSchema; element: ElementRef;
    prop: PropertyInfo): seq[SourceScopeChoice]

proc sourceScopeImpacts*(schema: DesignSystemSchema; element: ElementRef;
    prop: PropertyInfo): seq[SourceScopeImpact]

func primitiveUnitFromText(raw: string): string =
  let text = raw.strip()
  if text.len == 0:
    return ""
  var i = text.len - 1
  while i >= 0 and (text[i].isAlphaAscii or text[i] == '%'):
    dec i
  if i < text.len - 1:
    text[i + 1 .. ^1]
  else:
    ""

func renderPrimitiveNumber(value: float): string =
  ## A unit-cycled number (``cyclePrimitiveUnit``). Typed arithmetic is
  ## written with ``arithmeticResultText``, not this.
  if abs(value - round(value)) < 0.000001:
    $int(round(value))
  else:
    var rendered = formatFloat(value, ffDecimal, 4)
    while rendered.endsWith("0"):
      rendered = rendered[0 ..< rendered.len - 1]
    if rendered.endsWith("."):
      rendered = rendered[0 ..< rendered.len - 1]
    rendered

func arithmeticResultText(value: float): string =
  ## The text of a typed expression's result, spelled as the numeric row
  ## spells its committed value (``formatExactNumber``, CSS number token
  ## text), so either path writes the same digits; never `-0`.
  numberTokenText(if value == 0.0: 0.0 else: value)

const slashSeparatedProperties = ["aspect-ratio", "border-radius",
  "border-image", "font", "grid", "grid-area", "grid-column", "grid-row",
  "grid-template", "background", "mask", "mask-border"]
  ## Properties whose grammar uses `/` between components (CSS Sizing 4
  ## §5.1, Backgrounds 3 §4.4 and §5.1, Fonts 4 §2.8, Grid 2 §7.4, §8.4,
  ## Masking 1 §7.6 and §8.7, Backgrounds 3 §3.10): there a `/` is a
  ## separator, never a division (`grid-row: 1 / -1`).

func componentCount(text: string): int =
  ## How many whitespace-separated values ``text`` reads as. A new value
  ## starts where an operand follows another operand with no operator
  ## between them (`1 -1`, `+1 +1 +1px`, `0 -16px`). A sign attached to a
  ## number starts a new component (CSS Syntax 3 §4.3.12), so `100 -50px` is
  ## two values, while `100 - 50px`, `100-50px`, `100 /4px` and `2 ^ 2px`
  ## are one expression: an operator standing alone, or ending a word, or a
  ## word starting with `*`, `/` or `^`, continues it. `^` is the numeric
  ## field's power operator (``numeric_expression``) and no CSS value uses
  ## it, so a spaced `^` continues the expression on every path (editor
  ## spec "Planned interaction parity").
  ##
  ## A parenthesised group is one operand however it is spaced
  ## (`( 1+2 )px`, `-( 2 + 3 )`): inside it, up to the word that closes it,
  ## nothing starts a new value. A group is a `(` that opens a word or
  ## follows an operator or another `(`, as the numeric field reads one. A
  ## function's parenthesis follows its name (`rgb(0 0 0)`,
  ## `repeat(2, 1fr)`) and keeps its arguments separate.
  const operators = {'+', '-', '*', '/', '^'}
  var previousIsOperand = false
  var previousEndsInOperator = false
  var depth = 0
    ## Open arithmetic groups.
  var functions: seq[bool]
    ## Every open parenthesis, outermost first: whether it is a group.
  for word in text.splitWhitespace():
    let inGroup = depth > 0
    let operatorOnly = word.allIt(it in operators)
    let continues = word[0] in {'*', '/', '^'}
    if result == 0 or (not inGroup and not operatorOnly and not continues and
        previousIsOperand and not previousEndsInOperator):
      inc result
    for i, c in word:
      if c == '(':
        let group = i == 0 or word[i - 1] in operators + {'('}
        functions.add group
        if group: inc depth
      elif c == ')' and functions.len > 0:
        if functions.pop(): dec depth
    previousIsOperand = not operatorOnly
    previousEndsInOperator = word[^1] in operators

func severalComponents(text: string): bool =
  componentCount(text) > 1

proc normalizePrimitiveInputValue*(property, raw: string): string =
  ## Normalize direct primitive input before it becomes a source plan.
  ##
  ## Typed arithmetic applies to a single numeric value (editor spec
  ## "Numeric Inputs"; "Planned interaction parity": a value is written or
  ## refused, never changed) and is evaluated by the numeric field's own
  ## evaluator (``numeric_expression``), so an expression gives the same
  ## result whichever path commits it. A number typed without arithmetic,
  ## sign included, is returned as typed. A value of several components (`flex: 1 -1`,
  ## `margin: 0 -16px`) or one whose `/` is a separator
  ## (`grid-row: 1 / -1`) is returned as typed, for the property's own
  ## validation to admit or refuse.
  let text = raw.strip()
  if text.len == 0:
    return ""
  let prop = property.normalizedCssName()
  # A custom property's value is arbitrary tokens (CSS Variables 1 §2): it is
  # written as typed, whatever it holds.
  if prop.startsWith("--"):
    return text
  if prop in slashSeparatedProperties and text.contains("/"):
    return text
  if severalComponents(text):
    return text
  if text.startsWith("token(") or text.startsWith("var(") or
      text.startsWith("rgb") or text.startsWith("hsl") or text.contains("gradient("):
    return text
  let unit = primitiveUnitFromText(text)
  let expr =
    if unit.len > 0: text[0 ..< text.len - unit.len].strip()
    else: text
  # A number typed without arithmetic, sign included (`+2`, `-0px`, `1e-2`),
  # is written exactly as typed ("Numeric Inputs").
  if not expr.hasArithmetic():
    return text
  let computed = evaluateNumericExpression(expr)
  if computed.isSome:
    return arithmeticResultText(computed.get) & unit
  text

proc arithmeticReading(property, raw: string): tuple[count: int, value: string] =
  ## When ``raw`` is read as several values (`100 -50px`) but would be one
  ## arithmetic expression if its spaces were ignored, how many values it
  ## reads as and what the expression evaluates to; else (0, "").
  let text = raw.strip()
  let prop = property.normalizedCssName()
  if prop.startsWith("--") or
      (prop in slashSeparatedProperties and text.contains("/")):
    return
  let count = componentCount(text)
  if count < 2:
    return
  let unit = primitiveUnitFromText(text)
  let expr = text[0 ..< text.len - unit.len].strip()
  if expr.hasArithmetic():
    let computed = evaluateNumericExpression(expr)
    if computed.isSome:
      result = (count, arithmeticResultText(computed.get) & unit)

proc cyclePrimitiveUnit*(property, raw: string): string =
  let text = normalizePrimitiveInputValue(property, raw)
  let parsed = parseCssPropertyValue(property, text)
  if parsed.kind notin {cvkLength, cvkPercentage}:
    return text
  let units = @["px", "rem", "em", "%", "vw", "vh"]
  var index = units.find(if parsed.unit.len > 0: parsed.unit else: "px")
  if index < 0:
    index = 0
  let nextUnit = units[(index + 1) mod units.len]
  renderPrimitiveNumber(parsed.numeric) & nextUnit

func primitiveFamilyFor(property: string; normalized: CSSPropertyValue): PrimitiveControlFamily =
  let prop = property.normalizedCssName()
  if normalized.kind == cvkGradient or prop in ["background-image", "background"]:
    pcfGradient
  elif normalized.kind == cvkColor or prop in ["color", "background-color",
      "border-color", "outline-color", "fill", "stroke"]:
    pcfColor
  elif prop.contains("shadow"):
    pcfShadow
  elif prop.startsWith("font") or prop in ["line-height", "letter-spacing",
      "text" & "-align", "text" & "-decoration", "text" & "-transform",
      "white-space", "text" & "-overflow"]:
    pcfTypography
  elif prop.startsWith("border") or prop.startsWith("outline"):
    pcfBorderRadiusStroke
  elif prop.startsWith("transition") or prop.startsWith("animation"):
    pcfMotion
  else:
    pcfNumeric

func primitiveCapabilities(family: PrimitiveControlFamily): seq[
    PrimitiveControlCapability] =
  result = @[pccReset, pccTokenBinding, pccUndoJournal, pccLivePreview,
    pccSourceCommit]
  case family
  of pcfNumeric:
    result.add @[pccSelectAllFocus, pccLabelScrub, pccPrecisionModifiers,
      pccArrowIncrement, pccUnitCycle, pccMathExpression, pccMinMaxValidation]
  of pcfColor:
    result.add @[pccSwatches, pccVariableMode, pccColorFormats, pccOpacity,
      pccEyedropper, pccCopyPaste, pccContrastPreview]
  of pcfGradient:
    result.add @[pccGradientStops, pccGradientAngle, pccGradientType,
      pccColorFormats]
  of pcfShadow:
    result.add @[pccShadowLayers, pccShadowCrosshair, pccLabelScrub,
      pccInsetShadow, pccElevationToken]
  of pcfTypography:
    result.add @[pccTypographyStyle, pccResponsiveText, pccTruncateWrap,
      pccArrowIncrement, pccUnitCycle]
  of pcfBorderRadiusStroke:
    result.add @[pccLinkedCorners, pccSideSpecificStroke, pccCanvasHandle,
      pccArrowIncrement, pccUnitCycle]
  of pcfMotion:
    result.add @[pccBezierCurve, pccMotionPreset, pccReducedMotionDiagnostic,
      pccArrowIncrement, pccUnitCycle, pccMinMaxValidation]

proc primitiveControlModel*(prop: PropertyInfo; raw = ""): PrimitiveControlModel =
  let proposed =
    if raw.len > 0: normalizePrimitiveInputValue(prop.name, raw)
    else: normalizePrimitiveInputValue(prop.name, prop.value)
  let normalized = parseCssPropertyValue(prop.name, proposed)
  let request = PropertyEditRequest(property: prop.name, newValue: proposed,
    kind: if cssPropertyCategory(prop.name) in {cpcLayout, cpcFlexGrid}: pekLayout else: pekCss,
    scope: if prop.sharedCount > 0: pesShared else: pesLocal,
    origin: peoInspector)
  let diagnostics = prop.validateCssPropertyValue(request, normalized)
  let family = primitiveFamilyFor(prop.name, normalized)
  result = PrimitiveControlModel(
    family: family,
    property: prop.name,
    raw: if raw.len > 0: raw else: prop.value,
    canonical: normalized.canonical,
    unit: normalized.unit,
    numeric: normalized.numeric,
    tokenName: if normalized.tokenName.len > 0: normalized.tokenName else: prop.tokenName,
    sourcePlanKind: prop.cssSourcePlanKind(request, normalized),
    sourceSerialized: normalized.canonical,
    livePreviewValue: normalized.canonical,
    minValue: -1000000000.0,
    maxValue: 1000000000.0,
    valid: diagnostics.len == 0,
    capabilities: primitiveCapabilities(family),
    diagnostics: diagnostics)
  let propName = prop.name.normalizedCssName()
  if propName == "opacity":
    result.minValue = 0
    result.maxValue = 1
  elif propName.startsWith("padding") or propName in ["transition-duration",
      "transition-delay", "animation-duration", "animation-delay"]:
    result.minValue = 0
  if family == pcfMotion and proposed.contains("prefers-reduced-motion: none"):
    result.reducedMotionDiagnostic =
      "Reduced-motion diagnostics expect a fallback for motion-sensitive users."

func withStatus(status: PropertyEditStatus;
    diagnostics: seq[PropertyEditDiagnostic] = @[]): PropertyEditResult =
  PropertyEditResult(status: status, diagnostics: diagnostics)

func emptyPreview(story: StoryRef): ProjectPreview =
  let status =
    if story.isEmptyStory: ppsMissingSelection else: ppsUnsupportedStory
  ProjectPreview(status: status, story: story)

proc defaultPreviewHook*(story: StoryRef;
                        platform: Platform): ProjectPreview =
  emptyPreview(story)

proc findCanvasItem(vm: EditorVM; story: StoryRef): int =
  result = -1
  let items = vm.storyboard.canvasItems.val
  for i, item in items:
    if sameStory(item.storyRef, story):
      return i

proc hasStory(vm: EditorVM; story: StoryRef): bool =
  if isEmptyStory(story):
    return false

  for group in vm.sidebar.groups.val:
    for item in group.items:
      if item.group == story.group and item.name == story.name and
          item.kind == story.kind:
        return true

proc syncFlowStep(vm: EditorVM; story: StoryRef) =
  let steps = vm.flowPlayer.steps.val
  for i, step in steps:
    if sameStory(step.screenRef, story):
      vm.flowPlayer.currentStep.val = i
      return

proc clearInspectorSelection*(editor: EditorVM)
  ## Declared here because ``setSelectedStory`` clears the selection on a story
  ## change; defined with the inspector helpers below.

proc setSelectedStory*(editor: EditorVM; story: StoryRef) =
  ## Writes ``selectedStory`` for a route other than ``selectStory``: a flow
  ## step, the vector editor, the browser test hook. An element belongs to the
  ## story whose tree it came from, so a different story drops the inspector
  ## selection, as ``selectStory`` does (PSZ-M3 notes 24 and 25). The same
  ## story keeps its selection.
  let changed = not sameStory(editor.selectedStory.val, story)
  batch proc() =
    if changed:
      editor.clearInspectorSelection()
    editor.selectedStory.val = story

proc selectFlowStep*(editor: EditorVM; index: int): bool {.discardable.} =
  ## Select a flow step and synchronize the story, canvas item, and action.
  let steps = editor.flowPlayer.steps.val
  if index < 0 or index >= steps.len:
    return false

  let story = steps[index].screenRef
  if not editor.hasStory(story):
    return false

  editor.flowPlayer.currentStep.val = index
  editor.setSelectedStory(story)
  editor.activeView.val = evStoryboard
  editor.storyboard.selectedItem.val = editor.findCanvasItem(story)
  true

# ===========================================================================
# EditorVM headless actions
# ===========================================================================

proc foundationCategoriesForStory(editor: EditorVM;
    story: StoryRef): set[FoundationTokenKind] =
  ## M2: look up the ``foundationCategories`` scope declared by the sidebar
  ## ``StoryItem`` matching ``story``. Returns the empty set when the story
  ## is unknown or declares no scope (legacy behaviour).
  for group in editor.sidebar.groups.val:
    if group.name != story.group:
      continue
    for item in group.items:
      if item.name == story.name and item.kind == story.kind:
        return item.foundationCategories
  {}

proc applyFoundationStoryScope(editor: EditorVM; story: StoryRef) =
  ## M2: when a ``skFoundation`` story is selected, mirror its declared
  ## category scope onto the foundation editor so the foundations view shows
  ## only that story's token categories. Non-foundation stories clear the
  ## scope so a later legacy foundation story renders with the full,
  ## category-button-driven token set (backward compatible).
  if story.kind != skFoundation:
    editor.foundations.storyCategories.val = {}
    return
  let scope = editor.foundationCategoriesForStory(story)
  editor.foundations.storyCategories.val = scope
  if scope.len == 0:
    return
  # Coherence: point ``selectedCategory`` at the first in-scope kind and the
  # selected token at the first in-scope token, so the detail/preview pane
  # never lags on a token that the scoped list no longer shows. Iterate the
  # enum in declaration order (== ``allFoundationTokenKinds`` order, which is
  # defined later in this module so cannot be called here).
  for kind in FoundationTokenKind:
    if kind in scope:
      editor.foundations.selectedCategory.val = kind
      break
  let current = editor.foundations.selectedTokenKey.val.toLowerAscii()
  var currentInScope = false
  for token in editor.foundations.tokens.val:
    if token.key.toLowerAscii() == current and token.kind in scope:
      currentInScope = true
      break
  if not currentInScope:
    editor.foundations.selectedTokenKey.val = ""
    for token in editor.foundations.tokens.val:
      if token.kind in scope:
        editor.foundations.selectedTokenKey.val = token.key
        break

proc selectStory*(editor: EditorVM; story: StoryRef): bool {.discardable.} =
  ## Select a story and move the shell to the view that owns that story kind.
  ##
  ## A different story drops the inspector selection. An element belongs to
  ## the story whose tree it came from: the workspace's initial element
  ## (the DestinationCard root) was still selected when the URL route moved
  ## to a page, so the status bar kept naming a component the page does not
  ## show (PSZ-M3 note 24). Selecting the same story again keeps it.
  if not editor.hasStory(story):
    return false

  # These fields describe one navigation. Publish a coherent state before
  # observers rebuild surfaces/controls, rather than rendering each partial
  # story, surface and schema update. Outermost batches flush synchronously;
  # enclosing callers retain their own batch boundary.
  let previous = editor.selectedStory.val
  let changed = previous.group != story.group or previous.name != story.name or
    previous.kind != story.kind
  batch proc() =
    let nextView = viewForStory(story)
    if changed:
      editor.clearInspectorSelection()
    # M-EVP-8: selecting a non-vector-symbol story while the vector editor
    # is open closes it before routing to the new view. Selecting the same
    # vector-symbol story keeps the editor open (no-op on the target /
    # usages).
    if editor.activeView.val == evVectorEditor and story.kind != skVectorSymbol:
      editor.vectorEditorTarget.val = none(StoryRef)
      editor.vectorEditorUsages.val = @[]
      editor.vectorEditorUsageIndex.val = 0
    # Track the prior view so the back affordance has a target. Skip the
    # snapshot when we're already in the vector editor — the snapshot
    # taken at ``openVectorEditor`` time is the one we want to restore.
    if editor.activeView.val != evVectorEditor and
        editor.activeView.val != nextView:
      editor.previousView.val = editor.activeView.val

    editor.selectedStory.val = story
    editor.activeView.val = nextView
    editor.applyFoundationStoryScope(story)
    discard editor.ensureComponentPropertySchemaForSelectedStory()
    editor.storyboard.selectedItem.val = editor.findCanvasItem(story)
    editor.syncFlowStep(story)
    editor.recordEditorTiming(epbkStorySelection, 1,
      "story-selection:" & story.group & "/" & story.name)
  # RS-M12: publish the ``select-story`` packet to the active bridge.
  # On the JS target, ``canvas_mount.attachIfNeeded``'s reactive
  # effect ALSO fires `sendCurrentStory` on its next tick — the
  # `lastSentStoryId` guard inside the bridge binding dedupes the
  # two send paths, so packets land exactly once. This explicit
  # call lets headless test harnesses (and any future native render
  # surfaces) trigger the send without driving the canvas mount
  # render effect.
  let storyId = storyIdFor(story)
  let kindWire = storyKindWire(story.kind)
  if editor.streamingPreview != nil:
    editor.streamingPreview.publishSelectStory(story.group, story.name,
                                                kindWire, storyId)
  true

proc computeVectorEditorUsages*(editor: EditorVM; symbolName: string):
    seq[VectorSymbolUsage] =
  ## M-EVP-8: walk every Page/Component story in the sidebar storyboard
  ## and collect those whose ``usesVectorSymbols`` list mentions
  ## ``symbolName``. Returned in storyboard order so the companion
  ## panel renders usages in the same order the user sees them in the
  ## sidebar.
  result = @[]
  if symbolName.len == 0:
    return
  for group in editor.sidebar.groups.val:
    var itemIdx = 0
    for item in group.items:
      if symbolName in item.usesVectorSymbols:
        result.add VectorSymbolUsage(
          story: StoryRef(group: item.group, name: item.name,
            kind: item.kind, index: itemIdx),
          anchor: "",
          thumbnail: "")
      inc itemIdx

func componentPathLeafName(path: string): string =
  ## Return the trailing identifier segment of a ``componentPath`` —
  ## everything after the final ``/`` and before any ``#<index>`` suffix.
  ## ``"task_app/views/TaskCheckIcon"`` → ``"TaskCheckIcon"``;
  ## ``"task_app/views/TaskRow#7"`` → ``"TaskRow"``.
  ## Used by ``findVectorSymbolStoryByComponentPath`` to map a canvas
  ## dblclick hit on a vector-symbol leaf back to a sidebar story.
  if path.len == 0:
    return ""
  var endIdx = path.len
  for i in 0 ..< path.len:
    if path[i] == '#':
      endIdx = i
      break
  var startIdx = 0
  for i in countdown(endIdx - 1, 0):
    if path[i] == '/':
      startIdx = i + 1
      break
  if endIdx <= startIdx:
    return ""
  path[startIdx ..< endIdx]

func storyNameMatchesPath(storyName, leafName: string): bool =
  ## Match a sidebar story name like ``"Task Check Icon"`` against a
  ## componentPath leaf name like ``"TaskCheckIcon"``. The catalog
  ## stores the human-readable form; the manifest carries the
  ## identifier form. The match is direction-insensitive (the leaf
  ## name may either equal the story name verbatim, or be the
  ## space-stripped version of it).
  if storyName.len == 0 or leafName.len == 0:
    return false
  if storyName == leafName:
    return true
  var stripped = ""
  for ch in storyName:
    if ch != ' ':
      stripped.add ch
  stripped == leafName

proc findVectorSymbolStoryByComponentPath*(editor: EditorVM;
    componentPath: string; story: var StoryRef): bool =
  ## M-EVP-11: walk ``editor.sidebar.groups`` for a ``skVectorSymbol``
  ## story whose name matches the trailing identifier of
  ## ``componentPath``. Returns true (and fills ``story``) on hit;
  ## false when the path does not map to any seeded symbol. Caller
  ## then feeds the resulting ``story`` to ``openVectorEditor``.
  let leaf = componentPathLeafName(componentPath)
  if leaf.len == 0:
    return false
  for group in editor.sidebar.groups.val:
    if group.kind != skVectorSymbol:
      continue
    for i, item in group.items:
      if item.kind != skVectorSymbol:
        continue
      if storyNameMatchesPath(item.name, leaf):
        story = StoryRef(group: item.group, name: item.name,
                         kind: item.kind, index: i)
        return true
  false

proc loadVectorSymbolDocument(editor: EditorVM; index: int)

proc openVectorEditor*(editor: EditorVM; story: StoryRef): bool {.discardable.} =
  ## M-EVP-8: open the vector editor on the supplied vector-symbol
  ## story. Snapshots the prior view into ``previousView`` so ESC /
  ## the back affordance can restore it, populates the usage list and
  ## resets the carousel index. Returns false when ``story`` is not a
  ## vector-symbol story so callers can guard.
  ##
  ## The vector document becomes the chosen symbol's (editor spec "Opening
  ## the vector editor"): an edit made on the canvas is committed against
  ## it, so its transaction -- and the undo or redo of it -- is that
  ## symbol's. When the document already is that symbol's it is kept: it
  ## is the symbol's current document (every commit and history step keeps
  ## it so). Otherwise it is imported from the symbol's content as the
  ## symbol list holds it, which every commit and history step keeps equal
  ## to what the symbol's file holds, so a symbol opened again shows its
  ## edits, undo and redo as they left its file.
  if story.kind != skVectorSymbol:
    return false
  if editor.activeView.val != evVectorEditor:
    editor.previousView.val = editor.activeView.val
  editor.vectorEditorTarget.val = some(story)
  let symbols = editor.vectorEditor.symbols.val
  for i, sym in symbols:
    if sym.name == story.name:
      if editor.vectorEditor.document.val.source.symbolKey == sym.name:
        editor.vectorEditor.selectedSymbol.val = i
      else:
        editor.loadVectorSymbolDocument(i)
      break
  editor.vectorEditorUsages.val =
    editor.computeVectorEditorUsages(story.name)
  editor.vectorEditorUsageIndex.val = 0
  editor.setSelectedStory(story)
  editor.activeView.val = evVectorEditor
  true

proc closeVectorEditor*(editor: EditorVM) =
  ## M-EVP-8: close the vector editor and restore ``previousView``.
  ## Idempotent — calling when the editor is already closed is a
  ## no-op that still resets the target / usages signals so they
  ## don't leak across sessions.
  let restore =
    if editor.previousView.val == evVectorEditor: evStoryboard
    else: editor.previousView.val
  editor.vectorEditorTarget.val = none(StoryRef)
  editor.vectorEditorUsages.val = @[]
  editor.vectorEditorUsageIndex.val = 0
  if editor.activeView.val == evVectorEditor:
    editor.activeView.val = restore

proc nextVectorUsage*(editor: EditorVM) =
  ## M-EVP-8: advance the usage carousel index. Clamps at the last
  ## valid index — does NOT wrap, per the spec.
  let total = editor.vectorEditorUsages.val.len
  if total <= 0:
    return
  let cur = editor.vectorEditorUsageIndex.val
  if cur + 1 < total:
    editor.vectorEditorUsageIndex.val = cur + 1

proc prevVectorUsage*(editor: EditorVM) =
  ## M-EVP-8: move the usage carousel index backward. Clamps at 0.
  let cur = editor.vectorEditorUsageIndex.val
  if cur > 0:
    editor.vectorEditorUsageIndex.val = cur - 1

proc selectCanvasItem*(editor: EditorVM; index: int): bool {.discardable.} =
  ## Select a storyboard canvas item by index. Invalid indices are no-ops.
  let items = editor.storyboard.canvasItems.val
  if index < 0 or index >= items.len:
    return false

  if not editor.hasStory(items[index].storyRef):
    return false

  editor.storyboard.selectedItem.val = index
  discard editor.selectStory(items[index].storyRef)
  editor.storyboard.selectedItem.val = index
  if items[index].storyRef.kind == skFlow:
    editor.activeView.val = evStoryboard
  true

proc nextFlowStep*(editor: EditorVM): bool {.discardable.} =
  ## Advance the flow through the editor so selection stays synchronized.
  let total = editor.flowPlayer.totalSteps.val
  if total == 0:
    return false
  let nextIndex =
    if editor.flowPlayer.currentStep.val + 1 >= total: 0
    else: editor.flowPlayer.currentStep.val + 1
  editor.selectFlowStep(nextIndex)

proc prevFlowStep*(editor: EditorVM): bool {.discardable.} =
  ## Move backward in the flow through the editor selection contract.
  let total = editor.flowPlayer.totalSteps.val
  if total == 0:
    return false
  let prevIndex =
    if editor.flowPlayer.currentStep.val <= 0: total - 1
    else: editor.flowPlayer.currentStep.val - 1
  editor.selectFlowStep(prevIndex)

proc stopFlow*(editor: EditorVM): bool {.discardable.} =
  editor.flowPlayer.playState.val = psStopped
  editor.selectFlowStep(0)

proc setActiveView*(editor: EditorVM; view: EditorView) =
  ## Direct setter for the active view. Tracks ``previousView`` so the
  ## M-EVP-8 back affordance / ESC handler can restore the prior view
  ## when the vector editor closes.
  if view != editor.activeView.val and editor.activeView.val != evVectorEditor:
    editor.previousView.val = editor.activeView.val
  editor.activeView.val = view

proc togglePanel*(editor: EditorVM; panel: EditorPanel) =
  let current = editor.panels.val
  case panel
  of epSidebar:
    editor.panels.val = PanelVisibility(sidebar: not current.sidebar,
                                        inspector: current.inspector)
  of epInspector:
    editor.panels.val = PanelVisibility(sidebar: current.sidebar,
                                        inspector: not current.inspector)

proc setRightSidebarTab*(editor: EditorVM; tab: RightSidebarTab) =
  ## DEPRECATED Phase A — replaced by ``openAiDrawer`` in Phase F.
  ## Originally toggled the right sidebar between the Manual
  ## (inspector) and Assistant (chat) tabs. The Manual/Assistant tab
  ## pair was demolished on 2026-05-28 (see
  ## ``isonim-specs/isonim-editor.md`` §"AI assistant
  ## placement"). This proc is kept as a no-op shim so existing call
  ## sites (notably the spec-comment chat handoff in ``shell.nim``)
  ## keep compiling until Phase F migrates them to
  ## ``vm.openAiDrawer(activeSessionId)``.
  discard editor
  discard tab

const
  rightPanelMinWidth* = 240
  rightPanelMaxWidth* = 420
  leftSidebarMinWidth* = 180
  leftSidebarMaxWidth* = 420
  sidebarResizeKeyStep* = 16
    ## Editor spec "Resizable sidebars": one Arrow key press on a focused
    ## resize handle moves it by this many pixels.
  sidebarWidthsStorageKey* = "isonim-editor-sidebar-widths"

func clampRightPanelWidth*(width: int): int =
  ## Editor spec "Resizable sidebars": the right sidebar is clamped to
  ## [240, 420]. M-EVP-14 CR-3 had lowered only this floor to 200, but both
  ## right-sidebar surfaces always rendered a 240 px CSS ``min-width``, so
  ## a 200..239 value was reported (``data-right-panel-width``) and never
  ## shown. The VM, the drag shims and the rendered bounds now agree.
  max(rightPanelMinWidth, min(rightPanelMaxWidth, width))

func clampLeftSidebarWidth*(width: int): int =
  ## 2026-05-28: matches the [180, 420] clamp the sidebar's inline
  ## ``min-width``/``max-width`` declared in shell.nim. The JS-side
  ## resize handle pre-clamps too (so the cursor doesn't run off the
  ## sidebar edge during a drag), but the VM also clamps so headless
  ## tests and programmatic callers can't push the signal out of range.
  max(leftSidebarMinWidth, min(leftSidebarMaxWidth, width))

proc persistSidebarWidths*(editor: EditorVM) =
  ## Editor spec "Resizable sidebars": both widths persist through the
  ## platform storage seam. The setters write when a width changed, except
  ## during a drag (``persist = false``): the drag writes once, on release.
  ## Storage is optional; a denied or failing store keeps the widths in
  ## memory. A no-op off the browser, like the other editor preferences.
  when defined(js):
    try:
      nondet.storageSet(sidebarWidthsStorageKey,
        $(%*{"left": editor.leftSidebarWidth.val,
             "right": editor.rightPanelWidth.val}))
    except: discard # Optional preference: storage denial keeps memory state.
  else:
    discard editor

proc setRightPanelWidth*(editor: EditorVM; width: int; persist = true) =
  let next = clampRightPanelWidth(width)
  if next == editor.rightPanelWidth.val:
    return
  editor.rightPanelWidth.val = next
  if persist:
    editor.persistSidebarWidths()

proc adjustRightPanelWidth*(editor: EditorVM; delta: int) =
  editor.setRightPanelWidth(editor.rightPanelWidth.val + delta)

proc setLeftSidebarWidth*(editor: EditorVM; width: int; persist = true) =
  let next = clampLeftSidebarWidth(width)
  if next == editor.leftSidebarWidth.val:
    return
  editor.leftSidebarWidth.val = next
  if persist:
    editor.persistSidebarWidths()

proc adjustLeftSidebarWidth*(editor: EditorVM; delta: int) =
  editor.setLeftSidebarWidth(editor.leftSidebarWidth.val + delta)

proc switchInspectorSection*(editor: EditorVM; section: InspectorSection) =
  editor.inspector.activeSection.val = section
  editor.inspector.setSectionExpanded(section, true)

# ---------------------------------------------------------------------------
# Selection-header action hooks (Phase B placeholders).
#
# The selection header above the inspector section list renders four
# quick-action icons — Code / Visibility / Duplicate / More. The
# spec's full wiring (open the source file at the selection's
# declaration; duplicate the selected element in source; show a
# context overflow menu) lands in later phases. Phase B introduces
# the affordances and binds them to these no-op hooks so the click
# wiring can be tested today without spilling later-phase behaviour
# into the shell view.
# ---------------------------------------------------------------------------

proc openSourceForSelection*(editor: EditorVM) =
  ## Reveal where the selection comes from: expand the Source section and
  ## put it in view.
  ##
  ## It was a no-op ("Phase B"), which made it a button that did nothing --
  ## and the panel already knows the answer, because `Source` reports the
  ## file, the line and the cascade that produced each value. Opening an
  ## external editor is a capability this build does not have; showing what
  ## it would open is one it does.
  editor.inspector.setSectionExpanded(isSource, true)
  # Mark it as a user decision so the per-kind defaults do not close it
  # again on the next selection -- the person asked for this section.
  var touched = editor.inspector.sectionsUserSet.val
  if isSource notin touched:
    touched.add isSource
    editor.inspector.sectionsUserSet.val = touched
  editor.inspector.revealSectionRequest.val =
    editor.inspector.revealSectionRequest.val + 1

proc toggleSelectionVisible*(editor: EditorVM) =
  ## Flip the selection-header visibility toggle. Owned here (not
  ## inlined into the view) so future iframe-overlay wiring can hook
  ## into a single mutation point.
  editor.inspector.selectionVisible.val =
    not editor.inspector.selectionVisible.val

proc duplicateSelection*(editor: EditorVM) =
  ## Still unimplemented -- cloning an element means writing new source,
  ## which is a different capability from editing a declaration.
  ##
  ## The BUTTON is now hidden unless `permissions.duplicate` is true, so
  ## nothing offers this until something can do it. Kept as a named seam so
  ## the day it lands there is one place to put it.
  discard

proc showSelectionMore*(editor: EditorVM) =
  ## Still unimplemented -- there is no overflow menu to open. The button is
  ## hidden; see `duplicateSelection` for why the proc stays.
  discard

func fallbackElementId(element: ElementRef): string =
  if element.id.len > 0:
    return element.id
  if element.sourceKey.len > 0:
    return element.sourceKey
  if element.schemaKey.len > 0:
    return element.schemaKey
  if element.domPath.len > 0:
    return element.sourceFile & ":" & $element.sourceLine & ":" & element.domPath
  if element.sourceFile.len > 0 and element.sourceLine > 0:
    return element.sourceFile & ":" & $element.sourceLine & ":" & element.tag
  element.tag

func rowFromElement(element: ElementRef): ElementLayerRow =
  let id = element.fallbackElementId()
  ElementLayerRow(
    id: id,
    label: if element.tag.len > 0: element.tag else: "element",
    tag: if element.tag.len > 0: element.tag else: "element",
    sourceKey: if element.sourceKey.len > 0: element.sourceKey else: id,
    schemaKey: element.schemaKey,
    domPath: element.domPath,
    sourceFile: element.sourceFile,
    sourceLine: element.sourceLine,
    depth: max(0, element.depth),
    childCount: element.children.len,
    expanded: true,
    selected: true)

func rowToElement(row: ElementLayerRow; previous: ElementRef): ElementRef =
  var props: seq[PropertyInfo] = @[]
  if previous.fallbackElementId() == row.id:
    props = previous.properties
  ElementRef(
    id: row.id,
    sourceKey: if row.sourceKey.len > 0: row.sourceKey else: row.id,
    domPath: row.domPath,
    schemaKey: row.schemaKey,
    tag: if row.tag.len > 0: row.tag else: row.label,
    sourceFile: row.sourceFile,
    sourceLine: row.sourceLine,
    sourceColumn: 1,
    properties: props,
    ancestors: @[row.label],
    ancestorIds: @[row.id],
    depth: row.depth)

func rowIndex(rows: seq[ElementLayerRow]; id: string): int =
  for i in 0 ..< rows.len:
    if rows[i].id == id:
      return i
  -1

func parentRow(rows: seq[ElementLayerRow]; row: ElementLayerRow): ElementLayerRow =
  for candidate in rows:
    if candidate.id == row.parentId:
      return candidate
  ElementLayerRow()

func rowAncestry(rows: seq[ElementLayerRow]; row: ElementLayerRow): tuple[
    labels: seq[string], ids: seq[string]] =
  var stack = @[row]
  var current = row
  while current.parentId.len > 0:
    let parent = rows.parentRow(current)
    if parent.id.len == 0:
      break
    stack.add parent
    current = parent
  for i in countdown(stack.high, 0):
    result.labels.add stack[i].label
    result.ids.add stack[i].id

proc elementFromRow(inspector: InspectorVM; row: ElementLayerRow): ElementRef =
  let previous = inspector.selectedElement.val
  result = row.rowToElement(previous)
  let ancestry = inspector.layers.val.rowAncestry(row)
  result.ancestors = ancestry.labels
  result.ancestorIds = ancestry.ids
  result.depth = max(0, ancestry.ids.len - 1)

proc parseLayerTreeRows(raw: string; selectedId, hoveredId: string;
    expandedIds: seq[string]): seq[ElementLayerRow] =
  if raw.strip.len == 0:
    return @[]
  # `parseJsonText` raises `JsonParsingError` on the JS backend too, where
  # `parseJson` lets `JSON.parse`'s JavaScript error escape; this runs in the
  # browser on text the preview iframe sends.
  let parsed =
    try:
      parseJsonText(raw)
    except JsonParsingError:
      return @[]
  if parsed.kind != JArray:
    return @[]
  var expandedSet = initHashSet[LayerIdKey](expandedIds.len)
  for eid in expandedIds:
    expandedSet.incl LayerIdKey(eid)
  for item in parsed.elems:
    if item.kind != JObject:
      continue
    let id = item{"id"}.getStr()
    if id.len == 0:
      continue
    let childCount = item{"childCount"}.getInt(0)
    result.add ElementLayerRow(
      id: id,
      parentId: item{"parentId"}.getStr(),
      label: item{"label"}.getStr(item{"tag"}.getStr("element")),
      tag: item{"tag"}.getStr("element"),
      sourceKey: item{"sourceKey"}.getStr(id),
      schemaKey: item{"schemaKey"}.getStr(),
      domPath: item{"domPath"}.getStr(),
      sourceFile: item{"sourceFile"}.getStr(),
      sourceLine: item{"sourceLine"}.getInt(0),
      depth: item{"depth"}.getInt(0),
      childCount: childCount,
      expanded: childCount > 0 and (LayerIdKey(id) in expandedSet or item{"expanded"}.getBool(true)),
      selected: id == selectedId,
      hovered: id == hoveredId,
      hidden: item{"hidden"}.getBool(false),
      locked: item{"locked"}.getBool(false))

when defined(js):
  proc previewDomLayerRowsJs*(raw: JsObject; selectedId, hoveredId: string;
      expandedIds: seq[string]): seq[ElementLayerRow] =
    ## Direct JS-array ingestion for the browser scene-graph reader, avoiding a
    ## multi-megabyte `JSON.stringify` + pure-Nim `parseJson` roundtrip.
    var n = 0
    {.emit: [n, " = Array.isArray(", raw, ") ? ", raw, ".length : 0;"].}
    if n <= 0:
      return @[]
    var expandedSet = initHashSet[LayerIdKey](expandedIds.len)
    for eid in expandedIds:
      expandedSet.incl LayerIdKey(eid)
    result = newSeqOfCap[ElementLayerRow](n)
    # Intern repeated JS strings (`parentId` matches a previously converted `id`,
    # and `tag`/`sourceFile`/`schemaKey` repeat across thousands of rows) so
    # `cstrToNimstr` does not allocate redundant byte arrays.
    var strCache: JsObject
    {.emit: [strCache, " = new Map();"].}
    proc internCstr(cache: JsObject; c: cstring): string =
      if c.len == 0: return ""
      var hit: bool
      var cached: string
      {.emit: [
        "var _v = ", cache, ".get(", c, ");",
        "if (_v !== undefined) { ", hit, " = true; ", cached, " = _v; } else { ", hit, " = false; }"
      ].}
      if hit: return cached
      result = $c
      {.emit: [cache, ".set(", c, ", ", result, ");"].}
    var i = 0
    while i < n:
      var idC, parentIdC, labelC, tagC, sourceKeyC, schemaKeyC, domPathC, sourceFileC: cstring
      var sourceLine, depth, childCount: int
      var expandedRaw, hiddenRaw, lockedRaw: bool
      {.emit: ["""
        var _it = """, raw, """[""", i, """];
        if (_it) {
          """, idC, """ = String(_it.id || '');
          """, parentIdC, """ = String(_it.parentId || '');
          """, tagC, """ = String(_it.tag || 'element');
          """, labelC, """ = String(_it.label || _it.tag || 'element');
          """, sourceKeyC, """ = String(_it.sourceKey || _it.id || '');
          """, schemaKeyC, """ = String(_it.schemaKey || '');
          """, domPathC, """ = String(_it.domPath || '');
          """, sourceFileC, """ = String(_it.sourceFile || '');
          """, sourceLine, """ = (_it.sourceLine | 0);
          """, depth, """ = (_it.depth | 0);
          """, childCount, """ = (_it.childCount | 0);
          """, expandedRaw, """ = (_it.expanded !== false);
          """, hiddenRaw, """ = Boolean(_it.hidden);
          """, lockedRaw, """ = Boolean(_it.locked);
        } else {
          """, idC, """ = '';
        }
      """].}
      if idC.len > 0:
        let id = internCstr(strCache, idC)
        result.add ElementLayerRow(
          id: id,
          parentId: internCstr(strCache, parentIdC),
          label: $labelC,
          tag: internCstr(strCache, tagC),
          sourceKey: internCstr(strCache, sourceKeyC),
          schemaKey: internCstr(strCache, schemaKeyC),
          domPath: $domPathC,
          sourceFile: internCstr(strCache, sourceFileC),
          sourceLine: sourceLine,
          depth: depth,
          childCount: childCount,
          expanded: childCount > 0 and (LayerIdKey(id) in expandedSet or expandedRaw),
          selected: id == selectedId,
          hovered: id == hoveredId,
          hidden: hiddenRaw,
          locked: lockedRaw)
      inc i

func withLayerSelection(rows: seq[ElementLayerRow]; selectedId,
    hoveredId: string; expandedIds: seq[string]): seq[ElementLayerRow] =
  var expandedSet = initHashSet[LayerIdKey](expandedIds.len)
  for eid in expandedIds:
    expandedSet.incl LayerIdKey(eid)
  result = newSeqOfCap[ElementLayerRow](rows.len)
  for row in rows:
    var copy = row
    copy.selected = copy.id == selectedId
    copy.hovered = copy.id == hoveredId
    if copy.childCount > 0:
      copy.expanded = LayerIdKey(copy.id) in expandedSet or row.expanded
    result.add copy

func breadcrumbTrailFrom(element: ElementRef): seq[BreadcrumbEntry] =
  ## The element path as the selection itself reports it: root first,
  ## selected element last.
  for i, label in element.ancestors:
    result.add BreadcrumbEntry(label: label,
      id: if i < element.ancestorIds.len: element.ancestorIds[i] else: "")
  if result.len == 0 and element.tag.len > 0:
    result.add BreadcrumbEntry(label: element.tag,
      id: element.fallbackElementId())

func trailIndex(trail: seq[BreadcrumbEntry]; id: string): int =
  if id.len == 0:
    return -1
  for i, entry in trail:
    if entry.id == id:
      return i
  -1

proc noteBreadcrumbSelection(inspector: InspectorVM; element: ElementRef;
    origin: SelectionOrigin) =
  ## Keep the status-bar trail in step with the one selection.
  ##
  ## Walking the trail (clicking one of its own segments) keeps every
  ## segment, including the ones below the new selection: the path you
  ## came down is how you get back down. A selection from anywhere else
  ## — a scene-graph row, a click in the preview — means the user left
  ## that path, so the trail is rebuilt from the new element's ancestry.
  ##
  ## The breadcrumb's own click also travels out to the preview bridge
  ## and comes back as a fresh selection event for the same element.
  ## ``breadcrumbWalkId`` is what lets that echo be recognised as the
  ## tail of the click we already handled instead of as an outside
  ## selection that would wipe the retained tail.
  let id = element.fallbackElementId()
  if id.len == 0 or element.tag.len == 0:
    inspector.breadcrumbTrail.val = @[]
    inspector.breadcrumbWalkId.val = ""
    return
  let walking = origin == soBreadcrumb or
    (inspector.breadcrumbWalkId.val.len > 0 and
     inspector.breadcrumbWalkId.val == id)
  if walking and inspector.breadcrumbTrail.val.trailIndex(id) >= 0:
    inspector.breadcrumbWalkId.val = id
    return
  inspector.breadcrumbTrail.val = element.breadcrumbTrailFrom()
  inspector.breadcrumbWalkId.val = if origin == soBreadcrumb: id else: ""

proc pruneBreadcrumbTrail(inspector: InspectorVM;
    rows: seq[ElementLayerRow]) =
  ## Drop a retained tail the preview no longer renders. A dimmed entry
  ## is an offer to re-select that element; once the element is gone the
  ## offer is a lie, so the trail is cut at the first missing segment.
  if rows.len == 0:
    return
  let selectedId = inspector.selectedElement.val.fallbackElementId()
  # Only a tree that contains the current selection is evidence about
  # the trail. A tree that does not describe the same render (a partial
  # or not-yet-settled publish) would otherwise read as "everything
  # below the selection is gone" and delete a tail that is still there.
  if rows.rowIndex(selectedId) < 0:
    return
  let trail = inspector.breadcrumbTrail.val
  let selectedIndex = trail.trailIndex(selectedId)
  if selectedIndex < 0 or selectedIndex == trail.high:
    return
  for i in (selectedIndex + 1) .. trail.high:
    if rows.rowIndex(trail[i].id) < 0:
      inspector.breadcrumbTrail.val = trail[0 ..< i]
      return

proc breadcrumbPath*(inspector: InspectorVM): tuple[
    entries: seq[BreadcrumbEntry], selectedIndex: int] =
  ## The element breadcrumb as the status bar should draw it.
  ##
  ## Normally this is the retained trail, with ``selectedIndex`` marking
  ## where the current selection sits on it: entries before it are the
  ## selection's ancestors, entries after it are the deeper elements the
  ## user walked up from and can walk back down to. When the selection
  ## is not on the trail at all (undo/redo and other paths that write
  ## ``selectedElement`` directly) the element's own ancestry is used and
  ## there is no retained tail.
  let element = inspector.selectedElement.val
  let id = element.fallbackElementId()
  if id.len == 0 or element.tag.len == 0:
    return (@[], -1)
  let trail = inspector.breadcrumbTrail.val
  let index = trail.trailIndex(id)
  if index >= 0:
    return (trail, index)
  let own = element.breadcrumbTrailFrom()
  (own, own.high)

proc setSelectionTree*(inspector: InspectorVM; rows: seq[ElementLayerRow];
    alreadyStyled = false) =
  inc inspector.layersRevision
  if alreadyStyled:
    inspector.layers.val = rows
  else:
    let selectedId = inspector.selectedElement.val.fallbackElementId()
    inspector.layers.val = rows.withLayerSelection(selectedId,
      inspector.hoveredElementId.val, inspector.expandedLayerIds.val)
  inspector.pruneBreadcrumbTrail(rows)

proc refreshLayerFlags(inspector: InspectorVM) =
  inc inspector.layersRevision
  inspector.layers.val = inspector.layers.val.withLayerSelection(
    inspector.selectedElement.val.fallbackElementId(),
    inspector.hoveredElementId.val,
    inspector.expandedLayerIds.val)

proc publishStyleProvenance(inspector: InspectorVM; next: var ElementRef) =
  ## Carry the selection's authored provenance across a re-selection, and
  ## publish its diagnostics.
  ##
  ## The same element gets selected more than once, by design. The preview
  ## bridge selects it from the DOM -- where `data-isonim-props` lives -- and
  ## then the selection ECHO re-selects it from a layer row, which is built
  ## from the scene-graph tree and carries no provenance at all. Assigning
  ## the echo's `ElementRef` verbatim would silently downgrade the selection
  ## a few milliseconds after it arrived: the chip would appear and vanish,
  ## and the unresolved-binding diagnostic with it. The breadcrumb already
  ## has to defend against this same echo; this is the property-level
  ## counterpart.
  ##
  ## Retention is conditional on the id matching, so selecting a DIFFERENT
  ## element correctly clears what the previous one carried.
  if next.styleBindings.len == 0:
    let current = inspector.selectedElement.val
    if current.styleBindings.len > 0 and
        current.fallbackElementId() == next.fallbackElementId():
      next.styleBindings = current.styleBindings
  inspector.editDiagnostics.val = styleBindingDiagnostics(
    next.styleBindings, next.sourceFile, next.sourceLine)

proc applyKindDefaultExpansion*(inspector: InspectorVM; element: ElementRef)
  ## Forward-declared: defined with the other section-expansion procs, but
  ## the call site is selection, which is here.

proc seedStyleProvenanceBindings(editor: EditorVM; element: ElementRef)
  ## Forward-declared: the body needs ``resolveVariableValue`` and
  ## ``sameTokenKey``, both defined further down this module, and the call
  ## site is selection, which is defined here.

proc withSourceAuthoredValues(editor: EditorVM; element: ElementRef): ElementRef
  ## Forward-declared: the body drafts the pending journal
  ## (`draftedDeclarationFile`), defined further down this module, and the
  ## call site is selection, which is defined here.

proc selectInspectorElement*(editor: EditorVM; element: ElementRef;
    origin = soExternal): bool {.discardable.} =
  ## Selecting an element also publishes its *authored* style provenance:
  ## ``editDiagnostics`` gains an entry per styling construct the DSL captured
  ## and could not resolve, and ``propertyBindings`` gains a chip for every
  ## property whose authored form was a token reference. Both are derived from
  ## ``element.styleBindings`` and both are empty for a selection that carries
  ## no payload, so a non-IsoNim preview behaves exactly as it did.
  if element.tag.len == 0:
    editor.inspector.selectedElement.val = ElementRef()
    editor.inspector.editDiagnostics.val = @[]
    editor.inspector.noteBreadcrumbSelection(ElementRef(), origin)
    editor.inspector.refreshLayerFlags()
    return false

  var next = element
  if next.id.len == 0:
    next.id = next.fallbackElementId()
  if next.sourceKey.len == 0:
    next.sourceKey = next.id
  if next.schemaKey.len == 0:
    next.schemaKey =
      if next.properties.len > 0: next.properties[0].schemaKey
      else: next.sourceKey
  if next.ancestorIds.len == 0:
    next.ancestorIds = @[next.id]
  # Requirement 8 ("never fail silently"): a class that is in no class index,
  # or a styling attribute computed at runtime, contributes NOTHING to the
  # rendered element and used to say so nowhere. It says so here, on the same
  # signal the inspector already renders edit diagnostics from, at the moment
  # the user looks at the element.
  # A value the capture read off the rendered preview is the computed one
  # (`1.5px` for an authored `1.50px`); where the project's writer reads the
  # declaration that decides it from source, its authored text is shown and
  # kept instead (`withSourceAuthoredValues`).
  next = editor.withSourceAuthoredValues(next)
  editor.inspector.publishStyleProvenance(next)
  editor.inspector.selectedElement.val = next
  editor.seedStyleProvenanceBindings(next)
  editor.inspector.applyKindDefaultExpansion(next)
  editor.inspector.noteBreadcrumbSelection(next, origin)
  if editor.inspector.layers.val.len == 0:
    inc editor.inspector.layersRevision
    editor.inspector.layers.val = @[next.rowFromElement()]
  else:
    editor.inspector.refreshLayerFlags()
  editor.recordEditorTiming(epbkElementSelection, 1,
    "element-selection:" & next.id)
  true

proc refreshInspectorSelection*(editor: EditorVM; element: ElementRef): bool =
  ## The preview read the selected element again: its values replace the ones
  ## shown. It is no new selection, so the breadcrumb, the open sections and
  ## the reasons shown for earlier edits stay. False when ``element`` is not
  ## the selection.
  let current = editor.inspector.selectedElement.val
  let id = element.fallbackElementId()
  if id.len == 0 or current.fallbackElementId() != id: return false
  var next = editor.withSourceAuthoredValues(element)
  next.id = current.id
  if next.styleBindings.len == 0: next.styleBindings = current.styleBindings
  editor.inspector.selectedElement.val = next
  true

proc previewReadAwaitsCommit*(editor: EditorVM): bool =
  ## Whether an edit is on its way to the source, so a read of the preview
  ## would come between it and its answer: a canvas drag, an edit the
  ## automatic write has not written yet, a write in progress. A refused
  ## write, and edits a project only stages, are not waited for. Reactive.
  if editor.inspector.boxCanvasDraft.val.property.len > 0: return true
  let stage = editor.workspaceEditStage.val
  if stage in {wesApplying, wesFormatting, wesRegenerating, wesCompiling,
      wesReloading, wesReviewing}: return true
  let adapter = editor.workspaceEditAdapter
  if stage != wesFailed and not adapter.isNil and not adapter.stagingOnly and
      editor.inspector.pendingSourceEdits.val.len > 0: return true
  editor.sourceWriteLane != nil and editor.sourceWriteLane.busy

proc previewDomElementRef*(metadata: StoryRenderMetadata; tag, testId,
    className, role, elementPath, ancestry, sourceFile: string;
    sourceLine: int; display, position, backgroundColor, color, padding,
    margin, width, height, borderRadius, borderWidth, borderStyle, borderColor,
    fontSize, fontWeight, lineHeight, boxShadow, opacity, rectWidth,
    rectHeight, textContent, elementId, sourceKey, schemaKey, ancestorIds,
    layerTreeJson: string; styleBindings = "";
    computedStyles = ""; sideRules = ""): ElementRef =
  ## Build the generic inspector selection produced by the browser iframe DOM
  ## bridge. Projects own the preview HTML/source metadata; the editor owns the
  ## normalized ElementRef and editable property model.
  ##
  ## ``styleBindings`` is the element's ``data-isonim-props`` payload -- the
  ## authored style provenance the ``ui`` DSL captured at macro time. Every
  ## other argument here is a *computed* style read out of the preview iframe,
  ## and a computed style cannot say whether ``12px`` was written ``p-3``,
  ## ``padding = "12px"`` or ``var(--space-3)``. That is why every property
  ## built below used to be stamped ``poInherited``: with only the computed
  ## value in hand, it was the one claim that was not a guess. The payload is
  ## the missing half, and ``withStyleProvenance`` restamps the list with it.
  ## When it is empty -- a non-IsoNim preview document, a hand-built fixture --
  ## the properties keep exactly the shape they had before.
  let file =
    if sourceFile.len > 0: sourceFile
    else: metadata.sourceFile
  let line =
    if sourceLine > 0: sourceLine
    elif metadata.sourceLine > 0: metadata.sourceLine
    else: 1
  let schemaPrefix =
    if schemaKey.len > 0: schemaKey
    elif testId.len > 0: "dom." & testId
    elif className.len > 0: "dom." & className.splitWhitespace().join(".")
    else: "dom." & tag
  let identity =
    if elementId.len > 0: elementId
    elif sourceKey.len > 0: sourceKey
    elif testId.len > 0: file & ":" & $line & ":testid:" & testId
    elif elementPath.len > 0: file & ":" & $line & ":" & elementPath
    else: file & ":" & $line & ":" & tag

  func domProp(name, value: string): PropertyInfo =
    PropertyInfo(
      name: name,
      value: value,
      origin: poInherited,
      originDetail: "iframe-dom:" & schemaPrefix & ":" & name,
      sourceFile: file,
      sourceLine: line,
      schemaKey: schemaPrefix & "." & name,
      directStyleAllowed: true)

  var props: seq[PropertyInfo] = @[]
  if display.len > 0:
    props.add domProp("display", display)
  if position.len > 0:
    props.add domProp("position", position)
  if backgroundColor.len > 0 and backgroundColor != "rgba(0, 0, 0, 0)" and
      backgroundColor != "transparent":
    props.add domProp("background-color", backgroundColor)
  if color.len > 0:
    props.add domProp("color", color)
  if padding.len > 0:
    props.add domProp("padding", padding)
  if margin.len > 0:
    props.add domProp("margin", margin)
  if width.len > 0:
    props.add domProp("width", width)
  if height.len > 0:
    props.add domProp("height", height)
  if borderRadius.len > 0:
    props.add domProp("border-radius", borderRadius)
  if borderWidth.len > 0:
    props.add domProp("border-width", borderWidth)
  if borderStyle.len > 0:
    props.add domProp("border-style", borderStyle)
  if borderColor.len > 0:
    props.add domProp("border-color", borderColor)
  if fontSize.len > 0:
    props.add domProp("font-size", fontSize)
  if fontWeight.len > 0:
    props.add domProp("font-weight", fontWeight)
  if lineHeight.len > 0:
    props.add domProp("line-height", lineHeight)
  if boxShadow.len > 0 and boxShadow != "none":
    props.add domProp("box-shadow", boxShadow)
  if opacity.len > 0:
    props.add domProp("opacity", opacity)
  if textContent.len > 0:
    props.add PropertyInfo(
      name: "text",
      value: textContent,
      origin: poConstant,
      originDetail: "iframe-dom:" & schemaPrefix & ":text",
      sourceFile: file,
      sourceLine: line,
      schemaKey: schemaPrefix & ".text",
      directStyleAllowed: true)

  let children = @[
    if testId.len > 0: "data-testid=" & testId else: "",
    if className.len > 0: "class=" & className else: "",
    if role.len > 0: "role=" & role else: "",
    if elementPath.len > 0: "path=" & elementPath else: "",
    if ancestry.len > 0: "ancestry=" & ancestry else: "",
    if rectWidth.len > 0 and rectHeight.len > 0:
      "box=" & rectWidth & "x" & rectHeight
    else:
      ""
  ].filterIt(it.len > 0)
  var ancestors =
    if ancestry.len > 0: ancestry.split(" > ")
    else: @[if tag.len > 0: tag else: "element"]
  var parsedAncestorIds =
    if ancestorIds.len > 0: ancestorIds.split(" > ").filterIt(it.len > 0)
    else: @[identity]
  # The bridge joins the ancestor ids with " > ", but a stable element
  # id *ends* in a DOM path that contains " > " itself, so splitting the
  # joined string shreds every id after the first: the breadcrumb ended
  # up offering fragments like "nav:nth-of-type(1)" that match no
  # element, and clicking them selected nothing. When the same selection
  # event carries the layer tree, walk its parent links instead —
  # structured data that cannot be ambiguous — and keep the split only
  # as the fallback for events that arrive without a tree.
  if layerTreeJson.len > 0:
    let rows = parseLayerTreeRows(layerTreeJson, "", "", @[])
    let index = rows.rowIndex(identity)
    if index >= 0:
      let treeAncestry = rows.rowAncestry(rows[index])
      if treeAncestry.ids.len > 0:
        ancestors = treeAncestry.labels
        parsedAncestorIds = treeAncestry.ids

  result = ElementRef(
    id: identity,
    sourceKey: if sourceKey.len > 0: sourceKey else: identity,
    domPath: elementPath,
    schemaKey: schemaPrefix,
    tag: (if tag.len > 0: tag else: "element"),
    sourceFile: file,
    sourceLine: line,
    sourceColumn: 1,
    depth: max(0, ancestors.len - 1),
    # The computed capture first, restamped with its provenance, then every
    # property the author set that the capture never asked for. Order matters
    # only in that the captured ones keep their computed values.
    # Three sources, best first. The named capture restamped with its
    # provenance; then what the author wrote that the capture never asked
    # for; then every remaining property the inspector has a row for, as a
    # bare computed value. Each later group only fills gaps the earlier ones
    # left, so a property never loses a better origin to a worse one.
    properties: block:
      let named = props.withStyleProvenance(styleBindings)
      let authored = props.authoredOnlyProperties(styleBindings,
        schemaPrefix)
      named & authored & (named & authored).computedStyleProperties(
        computedStyles, schemaPrefix),
    children: children,
    ancestors: ancestors,
    ancestorIds: parsedAncestorIds,
    styleBindings: styleBindings)
  # Which declaration block decides each shorthand side, as the preview
  # measured it: one `side<TAB>rule` line per side (`decidingRule`).
  # The `@matched` line lists every rule matching the element.
  for line in sideRules.splitLines():
    let tab = line.find('\t')
    if tab <= 0: continue
    let side = line[0 ..< tab]
    if side == "@matched":
      result.matchedRules = line[tab + 1 .. ^1].split('\x1f')
      continue
    # `@cascade<TAB>property<TAB>decider<TAB>conditions<TAB>homes<TAB>
    # deciders<TAB>via<TAB>undecided[<TAB>unsure[<TAB>homesAny<TAB>unsureAny
    # <TAB>decidersAny]]`: which declaration
    # decides the property at rest, by the preview runtime's resolver
    # (`cascadeDecider` and the fields after it); lists separated by U+001F.
    if side == "@cascade":
      let answer = line[tab + 1 .. ^1].split('\t')
      if answer.len < 4 or answer[0].len == 0: continue
      # A line of the earlier form (no deciders) states only a decider.
      let stated = answer.len >= 7
      if not stated and answer[1].len == 0: continue
      proc listed(field: string): seq[string] =
        for name in field.split('\x1f'):
          if name.len > 0: result.add name
      for prop in result.properties.mitems:
        if prop.name == answer[0]:
          prop.cascadeDecider = answer[1]
          prop.cascadeConditions = answer[2]
          prop.cascadeHomes = listed(answer[3])
          prop.cascadeStated = stated
          prop.cascadeDeciders =
            if stated: listed(answer[4])
            elif answer[1].len > 0: @[answer[1]]
            else: @[]
          prop.cascadeVia = if stated: answer[5] else: ""
          prop.cascadeUndecided = if stated: answer[6] else: ""
          prop.cascadeUnsure = if answer.len >= 8: listed(answer[7]) else: @[]
          prop.cascadeAnyStated = answer.len >= 11
          if prop.cascadeAnyStated:
            prop.cascadeHomesAny = listed(answer[8])
            prop.cascadeUnsureAny = listed(answer[9])
            prop.cascadeDecidersAny = listed(answer[10])
      continue
    # `@withheld<TAB>properties<TAB>reason`: what the capture did not read
    # at rest (a state rule a running animation depends on stayed in force),
    # the properties separated by U+001F. Each is shown empty and marked
    # (`unmeasured`), never as the value the page shows in that state
    # (editor spec "Visual box model": sizes and sides are read at rest).
    if side == "@withheld":
      let fields = line[tab + 1 .. ^1].split('\t')
      let reason =
        if fields.len > 1 and fields[1].strip().len > 0: fields[1].strip()
        else: "Not measured."
      for name in fields[0].split('\x1f'):
        if name.len == 0: continue
        var found = false
        for prop in result.properties.mitems:
          if prop.name == name:
            prop.value = ""
            prop.unmeasured = reason
            found = true
        if not found:
          result.properties.add PropertyInfo(name: name, value: "",
            unmeasured: reason, origin: poInherited,
            originDetail: "iframe-dom:" & result.schemaKey & ":" & name,
            sourceFile: result.sourceFile, sourceLine: result.sourceLine,
            schemaKey: result.schemaKey & "." & name, directStyleAllowed: true)
      continue
    # `@declared<TAB>property<TAB>rule<TAB>text`: what the deciding rule's
    # block holds for the property in the preview's stylesheet
    # (`previewDeclared`).
    if side == "@declared":
      let declared = line[tab + 1 .. ^1].split('\t')
      if declared.len < 3 or declared[0].len == 0 or declared[1].len == 0:
        continue
      for prop in result.properties.mitems:
        if prop.name == declared[0]:
          prop.previewDeclaredRule = declared[1]
          prop.previewDeclared = declared[2 .. ^1].join("\t")
      continue
    # `side<TAB>rule[<TAB>specified]`: the deciding block's own text for the
    # side when it is not a plain length becomes its authored value, so a
    # variable or function is shown and refused by a canvas drag as written
    # ("Visual box model": a side that is not a number cannot be dragged
    # without replacing it), not read as the length it resolves to.
    let columns = line[tab + 1 .. ^1].split('\t')
    for prop in result.properties.mitems:
      if prop.name == side:
        prop.decidingRule = columns[0]
        if columns.len > 1 and prop.authoredValue.len == 0:
          prop.authoredValue = columns[1]
          prop.authoredFromCapture = true

proc previewDomElementRef*(metadata: StoryRenderMetadata; tag, testId,
    className, sourceFile: string; sourceLine: int; backgroundColor, color,
    padding, width, height: string): ElementRef =
  previewDomElementRef(metadata, tag, testId, className, "", "", "",
    sourceFile, sourceLine, "", "", backgroundColor, color, padding, "",
    width, height, "", "", "", "", "", "", "", "", "", "", "", "", "", "",
    "", "", "")

proc previewDomLayerRows*(raw: string; selectedId = ""; hoveredId = "";
    expandedIds: seq[string] = @[]): seq[ElementLayerRow] =
  parseLayerTreeRows(raw, selectedId, hoveredId, expandedIds)

proc previewRefusesReads*(editor: EditorVM): bool
proc refusePreviewRead*(editor: EditorVM; action: PreviewCaptureAction;
    element: string)

proc selectInspectorElementById*(editor: EditorVM; id: string;
    origin = soExternal): bool {.discardable.} =
  for row in editor.inspector.layers.val:
    if row.id == id:
      # A preview left changed by a read that could not put it back reads
      # nothing more, so it cannot supply this element's values: the
      # selection stays where it is (and in the preview, which refuses the
      # same request), rather than showing a row with no values read.
      if editor.previewRefusesReads():
        editor.refusePreviewRead(pcaSelect,
          if row.label.len > 0: row.label else: row.tag)
        return false
      # ``elementFromRow`` walks the tree's parent links, so the
      # selection carries its whole ancestor path. ``rowToElement``
      # alone reports the row as its own only ancestor, which collapsed
      # the status-bar breadcrumb to a single segment whenever the
      # selection came from a row rather than from the preview.
      var fromRow = editor.inspector.elementFromRow(row)
      # A layer row has no `data-isonim-props`; `publishStyleProvenance`
      # carries it over when this is the SAME element the preview selected.
      editor.inspector.publishStyleProvenance(fromRow)
      editor.inspector.selectedElement.val = fromRow
      editor.seedStyleProvenanceBindings(fromRow)
      editor.inspector.applyKindDefaultExpansion(fromRow)
      # By-id actions from Layers, keyboard navigation or commands are
      # explicit selections, even when they target the breadcrumb's current
      # parent. Only the preview's returned ElementRef may be its own echo.
      if origin == soExternal:
        editor.inspector.breadcrumbWalkId.val = ""
      editor.inspector.noteBreadcrumbSelection(
        editor.inspector.selectedElement.val, origin)
      editor.inspector.refreshLayerFlags()
      return true
  false

proc selectParentInspectorElement*(editor: EditorVM): bool {.discardable.} =
  let id = editor.inspector.selectedElement.val.fallbackElementId()
  for row in editor.inspector.layers.val:
    if row.id == id and row.parentId.len > 0:
      return editor.selectInspectorElementById(row.parentId)
  false

proc selectChildInspectorElement*(editor: EditorVM): bool {.discardable.} =
  let id = editor.inspector.selectedElement.val.fallbackElementId()
  for row in editor.inspector.layers.val:
    if row.parentId == id:
      return editor.selectInspectorElementById(row.id)
  false

proc selectNextInspectorElement*(editor: EditorVM): bool {.discardable.} =
  let rows = editor.inspector.filteredLayers.val
  if rows.len == 0:
    return false
  var index = -1
  let id = editor.inspector.selectedElement.val.fallbackElementId()
  for i, row in rows:
    if row.id == id:
      index = i
      break
  if index < 0:
    return editor.selectInspectorElementById(rows[0].id)
  editor.selectInspectorElementById(rows[min(rows.high, index + 1)].id)

proc selectPreviousInspectorElement*(editor: EditorVM): bool {.discardable.} =
  let rows = editor.inspector.filteredLayers.val
  if rows.len == 0:
    return false
  var index = -1
  let id = editor.inspector.selectedElement.val.fallbackElementId()
  for i, row in rows:
    if row.id == id:
      index = i
      break
  if index < 0:
    return editor.selectInspectorElementById(rows[rows.high].id)
  editor.selectInspectorElementById(rows[max(0, index - 1)].id)

proc clearInspectorSelection*(editor: EditorVM) =
  editor.inspector.selectedElement.val = ElementRef()
  editor.inspector.editDiagnostics.val = @[]
  editor.inspector.noteBreadcrumbSelection(ElementRef(), soExternal)
  editor.inspector.refreshLayerFlags()

proc changePlatform*(editor: EditorVM; platform: Platform) =
  ## Backwards-compatible name retained from the legacy 3-value enum.
  ## In the unified world the "platform" axis is the preview backend, so
  ## the only follow-on effect is making sure the viewport stays sensible
  ## for the new backend (the existing chip is kept when it's still in
  ## the backend's pinned set, otherwise we drop to the backend default).
  editor.platform.val = platform
  let current = editor.viewport.val
  let pinned = pinnedViewports(platform)
  var keep = false
  for chip in pinned:
    if chip.kind == current.kind:
      keep = true
      break
  if not keep and current.kind != pvkCustom:
    editor.viewport.val = defaultViewport(platform)

proc changeViewport*(editor: EditorVM; viewport: PreviewViewport) =
  ## In the unified backend/viewport world the viewport selection no
  ## longer feeds back into the backend. Setting the viewport just
  ## updates the signal so the iframe / streaming bridge picks the new
  ## extent on its next render.
  editor.viewport.val = viewport

proc normalizeEditorTheme*(raw: string): string =
  ## Studio Dark is hidden (2026-12-08): a saved "dark" opens Gold Dark.
  case raw.strip().toLowerAscii()
  of "light", "warm-light": "light"
  else: "gold"

proc setEditorTheme*(editor: EditorVM; theme: string) =
  ## Switch between `"gold"` (Gold Dark) and `"light"` (Warm Light Editorial).
  let next = normalizeEditorTheme(theme)
  editor.editorTheme.val = next
  when defined(js):
    try:
      nondet.storageSet("isonim-editor-theme", next)
    except: discard
    let jsTheme = cstring(next)
    {.emit: ["if (typeof document !== 'undefined' && document.documentElement) { document.documentElement.setAttribute('data-theme', ", jsTheme, "); }"].}

proc setPreviewZoomFit*(editor: EditorVM) =
  ## PSZ-M1: show the device frame fitted to the preview area. The fixed level
  ## is kept, so leaving Fit returns to the level that was shown before.
  editor.previewZoom.val = PreviewZoom(mode: pzmFit,
    level: editor.previewZoom.val.level)

proc setPreviewZoomLevel*(editor: EditorVM; level: float) =
  ## PSZ-M1: show the device frame at a fixed level (clamped to the zoom range).
  editor.previewZoom.val = fixedPreviewZoom(level)

proc stepPreviewZoomBy*(editor: EditorVM; direction: int) =
  ## PSZ-M1: one zoom step in ``direction`` (> 0 in, < 0 out) from the scale now
  ## shown. The step list is ``previewZoomSteps`` in preview_zoom.nim.
  let (width, height) = previewFrameSize(editor.viewport.val,
    editor.previewCellWidth.val)
  editor.previewZoom.val = stepPreviewZoom(editor.previewZoom.val,
    width, height, editor.previewArea.val, direction)

proc previewFullScreenShown*(editor: EditorVM): bool =
  ## PSZ-M2/M3: full screen is offered where the zoom cluster is: the page
  ## preview on every backend (web and streamed, PSZ-M3), with the preview
  ## surface (not Spec) showing.
  editor.activeView.val == evPagePreview and editor.surfaceSig.val == sPreview

proc previewFullScreenActive*(editor: EditorVM): bool =
  ## PSZ-M2: the screen is full screen now. The flag alone is not enough: a
  ## flag left over from the page preview must not hide the sidebars of another
  ## view, so the shell clears the flag when the page preview stops being shown.
  editor.previewFullScreen.val and editor.previewFullScreenShown()

proc setPreviewFullScreen*(editor: EditorVM; on: bool) =
  ## PSZ-M2: enter (``on``) or leave full screen. Entering is refused where full
  ## screen is not offered, so the flag cannot start in a view that cannot show it.
  if on and not editor.previewFullScreenShown():
    return
  editor.previewFullScreen.val = on
  if not on:
    editor.previewControlsRevealed.val = false

proc togglePreviewFullScreen*(editor: EditorVM) =
  ## PSZ-M2: the one toggle behind the chrome-bar button and the key. Leaving is
  ## always allowed; entering needs the page preview to be shown.
  editor.setPreviewFullScreen(not editor.previewFullScreen.val)

proc setPreviewControlsRevealed*(editor: EditorVM; revealed: bool) =
  ## PSZ-M2: show or hide the floating controls. A value that did not change
  ## writes nothing, so pointer moves in the corner do not churn the signal.
  if editor.previewControlsRevealed.val != revealed:
    editor.previewControlsRevealed.val = revealed

proc revealPreviewControlsAt*(editor: EditorVM; x, y, areaWidth: int) =
  ## PSZ-M2: a pointer at ``(x, y)`` in the centre column's box moved. Only in
  ## full screen does it matter; the zone test is ``inRevealZone``.
  if editor.previewFullScreenActive():
    editor.setPreviewControlsRevealed(inRevealZone(x, y, areaWidth))

proc setPreviewArea*(editor: EditorVM; width, height: int) =
  ## PSZ-M1: record the preview area's measured client box. Called by the view
  ## when it resizes; a measurement that did not change writes nothing.
  let next = PreviewArea(width: max(0, width), height: max(0, height))
  let current = editor.previewArea.val
  if current.width != next.width or current.height != next.height:
    editor.previewArea.val = next

proc setSurface*(editor: EditorVM; surface: Surface) =
  ## TBAR-M3: flip the editor's top-bar surface. The shell's reactive
  ## effects observe ``surfaceSig`` and gate the property-inspector
  ## mount + the spec-pane placeholder mount.
  editor.surfaceSig.val = surface

proc isPreviewOnlyControlsVisible*(editor: EditorVM): bool =
  ## TBAR-M3 predicate: returns true when the right-side property
  ## inspector should be mounted. The inspector is only meaningful for
  ## the live preview, so it unmounts when the user is in the Spec
  ## surface. Public so the headless VM test can exercise the
  ## predicate against the same surface signal the shell observes.
  editor.surfaceSig.val == sPreview

func importVectorDocumentSvg*(symbol: VectorSymbol; svg: string): VectorDocument
func diagnoseUnsupportedVectorSvgFeatures*(svg: string;
    schemaKey = ""): seq[VectorDiagnostic]
func diagnoseUnkeptVectorSvgContent*(svg: string;
    schemaKey = ""): seq[VectorDiagnostic]
func diagnoseUnsupportedVectorPathEditing*(doc: VectorDocument): seq[VectorDiagnostic]
proc followVectorSymbolDocument(editor: EditorVM; doc: VectorDocument)

proc loadVectorSymbolDocument(editor: EditorVM; index: int) =
  ## Make the symbol at ``index`` (in range) the selected one, with the
  ## vector document imported from its content as the symbol list holds it,
  ## and the document's diagnostics. The history is left as it is.
  let symbols = editor.vectorEditor.symbols.val
  editor.vectorEditor.selectedSymbol.val = index
  let doc = importVectorDocumentSvg(symbols[index], symbols[index].svgContent)
  editor.vectorEditor.document.val = doc
  editor.vectorEditor.diagnostics.val =
    doc.validateVectorAccessibility() &
    symbols[index].svgContent.diagnoseUnsupportedVectorSvgFeatures(
      doc.source.schemaKey) &
    symbols[index].svgContent.diagnoseUnkeptVectorSvgContent(
      doc.source.schemaKey) &
    doc.diagnoseUnsupportedVectorPathEditing()

proc selectVectorSymbol*(editor: EditorVM; index: int): bool {.discardable.} =
  let symbols = editor.vectorEditor.symbols.val
  if index < 0 or index >= symbols.len:
    return false

  editor.loadVectorSymbolDocument(index)
  editor.vectorEditor.undoStack.val = @[]
  editor.vectorEditor.redoStack.val = @[]
  true

proc setAgentState*(editor: EditorVM; state: AsyncState) =
  editor.chat.sessionStatus.val = state

func hasSource(element: ElementRef): bool =
  element.sourceFile.len > 0 and element.sourceLine > 0

func hasSource(prop: PropertyInfo): bool =
  prop.sourceFile.len > 0 and prop.sourceLine > 0

proc selectedSourceContext(editor: EditorVM): tuple[file: string, line: int] =
  let element = editor.inspector.selectedElement.val
  if element.hasSource:
    return (element.sourceFile, element.sourceLine)
  for prop in element.properties:
    if prop.hasSource:
      return (prop.sourceFile, prop.sourceLine)
  let preview = editor.preview.current.val
  if preview.metadata.sourceFile.len > 0 and preview.metadata.sourceLine > 0:
    return (preview.metadata.sourceFile, preview.metadata.sourceLine)
  ("", 0)

func sourceChangingCommand(kind: EditorCommandKind): bool =
  kind in {eckApply, eckSave, eckDuplicate, eckDelete, eckCreateVariant,
    eckCreateStory}

func selectionCommand(kind: EditorCommandKind): bool =
  kind in {eckSelectPrevious, eckSelectNext, eckSelectParent, eckSelectChild,
    eckNavigateLayersUp, eckNavigateLayersDown}

func numericProperty(value: string): tuple[ok: bool, number: int, suffix: string] =
  var digits = ""
  var suffixStart = 0
  for i, ch in value:
    if (ch >= '0' and ch <= '9') or (i == 0 and ch == '-'):
      digits.add ch
      suffixStart = i + 1
    else:
      break
  if digits.len == 0 or digits == "-":
    return (false, 0, "")
  try:
    (true, parseInt(digits),
      if suffixStart < value.len: value[suffixStart .. ^1] else: "")
  except ValueError:
    (false, 0, "")

proc undoCssPropertyEdit*(inspector: InspectorVM): bool {.discardable.}
proc redoCssPropertyEdit*(inspector: InspectorVM): bool {.discardable.}
proc undoVectorEdit*(editor: EditorVM): bool {.discardable.}
proc redoVectorEdit*(editor: EditorVM): bool {.discardable.}
proc undoFoundationTokenEdit*(editor: EditorVM): bool {.discardable.}
proc foundationStepRefusal(editor: EditorVM; redo: bool): string
proc redoFoundationTokenEdit*(editor: EditorVM): bool {.discardable.}
proc undoComponentVariantEdit*(editor: EditorVM): bool {.discardable.}
proc redoComponentVariantEdit*(editor: EditorVM): bool {.discardable.}
proc clearSourceEditJournal*(inspector: InspectorVM)
proc noteCommitForAutoSave*(editor: EditorVM)

proc scheduleStagedWrite(editor: EditorVM) =
  ## Schedule the automatic write for a commit that staged a plan outside the
  ## inspector row path (component properties and states, foundation tokens,
  ## vector edits, canvas commands, and the undo/redo of those).
  ##
  ## The inspector row path schedules from `commitInspectorValue`; these paths
  ## stage into the same journal and used to schedule nothing, so the edit sat
  ## pending until somebody pressed a Save control the spec says does not
  ## exist (editor spec "Saving": every commit stages, the browser layer
  ## debounces and writes).
  ##
  ## Gated like the row path: an edit staged with no adapter ready is reported
  ## where it was made, and scheduling it would only send the status bar
  ## through a failure for something the user was already told about.
  if editor.sourceAdapterReady.val:
    editor.noteCommitForAutoSave()

func historyEntryOnDisk[T](entry: T): bool =
  entry.lastWrite.recorded and entry.lastWriteApplied

func undoStillPending[T](entry: T; pending: seq[SourceEditPlan]): bool =
  ## Whether ``entry`` was undone after its write and that undo is staged but
  ## not written: the journal holds the plan that restores exactly the lines
  ## its write replaced (`restorePlan`). A restoring plan is never replaced
  ## by a later edit (`replacesJournaledPlan`), so it stays pending until it
  ## is written, a redo withdraws it, or Revert drops it. A redo of the entry
  ## after its undo was written restores the undo's own write, a different
  ## receipt, so it is not taken for the undo.
  let id = entry.sourceEdit.historyId
  id > 0 and entry.historyEntryOnDisk and pending.anyIt(
    it.historyId == id and it.restoreWrite.recorded and
      it.restoreWrite.sequence == entry.lastWrite.sequence)

proc noteUnwrittenUndo[T](unwritten: var seq[T]; entry: T;
    pending: seq[SourceEditPlan]) =
  ## Remember ``entry``, just undone, while its undo is pending (see
  ## `InspectorVM.unwrittenUndos`), and forget the entries whose undo no
  ## longer is.
  var kept: seq[T] = @[]
  for remembered in unwritten:
    if remembered.sourceEdit.historyId != entry.sourceEdit.historyId and
        remembered.undoStillPending(pending):
      kept.add remembered
  if entry.undoStillPending(pending):
    kept.add entry
  unwritten = kept

func unwrittenUndosToPutBack[T](redo, unwritten: seq[T];
    pending: seq[SourceEditPlan]): seq[T] =
  ## The entries whose undo Revert/Discard drops unwritten, so that the file
  ## keeps their edit and the model must show it again, in the order the
  ## edits were made (most recently undone first: undo walks back from the
  ## latest edit), so that putting them back in this order redoes them as
  ## they were made.
  ##
  ## Those on top of the redo stack whose write is on disk, and those a later
  ## edit took off the redo stack (it ended redo) while their undo is still
  ## pending (``unwritten``, from `noteUnwrittenUndo`). ``pending`` is the
  ## journal before Revert empties it.
  var r = redo.high
  while r >= 0 and redo[r].historyEntryOnDisk:
    result.add redo[r]
    dec r
  var added = false
  for entry in unwritten:
    let id = entry.sourceEdit.historyId
    if result.anyIt(it.sourceEdit.historyId == id) or
        not entry.undoStillPending(pending):
      continue
    result.add entry
    added = true
  if added:
    result.sort(proc(a, b: T): int =
      cmp(a.sourceEdit.historyId, b.sourceEdit.historyId))

func splitUnsavedHistory[T](undo, redo: seq[T]; unwritten: seq[T] = @[];
    pending: seq[SourceEditPlan] = @[]): tuple[kept, unsaved,
    reapply: seq[T]] =
  ## What Revert/Discard throws away from a component-property, foundation or
  ## vector history now that it survives writes.
  ##
  ## ``unsaved``: undo-stack entries above the last one whose write is on
  ## disk, top first; their model changes are reverted. ``reapply``: the
  ## entries whose undo never reached disk (`unwrittenUndosToPutBack`), in
  ## the order they were made; the discarded undo is reversed so the model
  ## again matches the file. Everything else on the redo stack stops being
  ## redoable, which is what discarding it means. Same rule as
  ## `discardCssPropertyEdits`: written work is kept. Without ``unwritten``
  ## and ``pending`` (the `isDirty` memos) only the redo stack is read.
  var top = undo.len
  while top > 0 and not undo[top - 1].historyEntryOnDisk:
    dec top
  result.kept = undo[0 ..< top]
  for i in countdown(undo.high, top):
    result.unsaved.add undo[i]
  result.reapply = unwrittenUndosToPutBack(redo, unwritten, pending)

type
  EditorHistoryKind* = enum
    ## Which history the next undo/redo acts on. See `nextHistoryKind`.
    ehkNone, ehkInspector, ehkVector, ehkFoundation, ehkVariant

func topHistoryId[T](stack: seq[T]): int =
  if stack.len == 0: -1 else: stack[^1].sourceEdit.historyId

proc newestUndoId(editor: EditorVM): int =
  max([editor.inspector.undoStack.val.topHistoryId,
    editor.vectorEditor.undoStack.val.topHistoryId,
    editor.foundations.undoStack.val.topHistoryId,
    editor.variants.undoStack.val.topHistoryId])

func liveRedo[T](stack: seq[T]; newestUndo: int): seq[T] =
  ## A redo entry older than the newest undo entry was cut off by a later
  ## edit (in any history) and is no longer redoable.
  for entry in stack:
    let id = entry.sourceEdit.historyId
    if id <= 0 or id > newestUndo:
      result.add entry

proc nextHistoryKind*(editor: EditorVM; redo: bool): EditorHistoryKind =
  ## The four histories are one timeline (editor spec "Saving"): every entry's
  ## plan carries a ``historyId`` from one counter, so undo takes the newest
  ## top entry and redo the most recently undone, whichever history holds it.
  ##
  ## Ties (entries without an id) keep the old order: inspector, vector,
  ## foundation, component property.
  result = ehkNone
  if not redo:
    var best = -1
    for (kind, id) in [
        (ehkInspector, editor.inspector.undoStack.val.topHistoryId),
        (ehkVector, editor.vectorEditor.undoStack.val.topHistoryId),
        (ehkFoundation, editor.foundations.undoStack.val.topHistoryId),
        (ehkVariant, editor.variants.undoStack.val.topHistoryId)]:
      if id > best:
        best = id
        result = kind
    return
  let newest = editor.newestUndoId()
  var best = high(int)
  var found = false
  for (kind, id) in [
      (ehkInspector, editor.inspector.redoStack.val.liveRedo(newest).topHistoryId),
      (ehkVector, editor.vectorEditor.redoStack.val.liveRedo(newest).topHistoryId),
      (ehkFoundation, editor.foundations.redoStack.val.liveRedo(newest).topHistoryId),
      (ehkVariant, editor.variants.redoStack.val.liveRedo(newest).topHistoryId)]:
    if id < 0:
      continue
    let rank = if id == 0: high(int) - 1 else: id
    if not found or rank < best:
      best = rank
      result = kind
      found = true

proc pruneCutOffRedo(editor: EditorVM) =
  ## Drop redo entries a later edit cut off (see `liveRedo`). Each history's
  ## own edits already clear its redo stack; this is what makes an edit in
  ## one history end redo in the others.
  let newest = editor.newestUndoId()
  template prune(stack: untyped) =
    let live = stack.val.liveRedo(newest)
    if live.len != stack.val.len:
      stack.val = live
  prune(editor.inspector.redoStack)
  prune(editor.vectorEditor.redoStack)
  prune(editor.foundations.redoStack)
  prune(editor.variants.redoStack)
proc evaluateCommand*(editor: EditorVM;
    kind: EditorCommandKind): EditorCommandState

proc nudgeFirstNumericProperty(editor: EditorVM; delta: int): bool =
  var element = editor.inspector.selectedElement.val
  for i, prop in element.properties:
    let parsed = numericProperty(prop.value)
    if parsed.ok:
      element.properties[i].value = $(parsed.number + delta) & parsed.suffix
      editor.inspector.selectedElement.val = element
      return true
  false

proc toggleCommandPalette*(editor: EditorVM) =
  editor.commandPaletteOpen.val = not editor.commandPaletteOpen.val

proc closeCommandPalette*(editor: EditorVM) =
  editor.commandPaletteOpen.val = false

proc openCommandPalette*(editor: EditorVM) =
  editor.commandPaletteOpen.val = true

proc setTelemetryOverlayVisible*(editor: EditorVM; visible: bool) =
  editor.telemetryOverlayVisible.val = visible

func budgetFor(budgets: seq[EditorPerformanceBudget];
    kind: EditorPerformanceBudgetKind): EditorPerformanceBudget =
  for budget in budgets:
    if budget.kind == kind:
      return budget
  EditorPerformanceBudget(kind: kind, label: performanceBudgetLabel(kind),
    maxMs: 0)

proc recordEditorTiming*(editor: EditorVM; kind: EditorPerformanceBudgetKind;
    durationMs: int; detail: string) =
  let budget = editor.performanceBudgets.val.budgetFor(kind)
  let event = EditorTelemetryEvent(
    name: budget.label,
    durationMs: durationMs,
    budgetKind: kind,
    withinBudget: budget.maxMs == 0 or durationMs <= budget.maxMs,
    detail: detail)
  editor.telemetryEvents.update proc(prev: seq[EditorTelemetryEvent]): seq[
      EditorTelemetryEvent] =
    result = prev
    result.add event
    if result.len > 12:
      result = result[result.len - 12 .. ^1]

func performanceBudgetsPass*(events: seq[EditorTelemetryEvent]): bool =
  events.allIt(it.withinBudget)

proc commandPaletteEntries*(editor: EditorVM): seq[EditorCommandPaletteEntry] =
  for kind in allEditorCommandKinds():
    let state = editor.evaluateCommand(kind)
    result.add EditorCommandPaletteEntry(
      kind: kind,
      label: state.label,
      shortcut: commandShortcut(kind),
      section: commandScope(kind),
      status: state.status,
      diagnostic: state.diagnostic)

proc sourceNotReadyText*(editor: EditorVM): string =
  ## Why nothing can be written while `sourceAdapterReady` is false. A native
  ## inspector project becomes ready with its first catalog read, so there it
  ## is a passing state, unless that read ended without a catalog.
  if not editor.hasAsyncSourceProject:
    "The editor can't write to this project."
  elif editor.sourceCatalogMissed != nil and editor.sourceCatalogMissed.val:
    "The project is not loaded. Reload the page, then try again."
  else:
    "The project is still loading. Try again in a moment."

proc commandRequirementFailure(editor: EditorVM;
    kind: EditorCommandKind): string =
  let story = editor.selectedStory.val
  let element = editor.inspector.selectedElement.val
  let permissions = editor.workspacePermissions.val
  let source = editor.selectedSourceContext()

  if kind == eckSave and editor.sourceBindingMetadataDirty != nil and editor.sourceBindingMetadataDirty.val:
    if not permissions.writeSource: return "This project is view-only, so changes cannot be saved."
    if editor.sourceBindingMetadataSave == nil: return "The editor is not connected right now. Try again in a moment; if it fails again, reload the page."
    return ""

  if kind in {eckOpenStory, eckSetViewport, eckOpenPanel, eckClosePanel, eckSelectItem,
      eckFocusTarget, eckHighlightItem}:
    return "This command requires a typed target payload."

  if kind in {eckOpenCommandPalette, eckToggleSidebar, eckToggleInspector,
      eckFocusInspector}:
    return ""

  if kind.selectionCommand:
    if editor.inspector.filteredLayers.val.len == 0:
      return "No layer tree is available for keyboard selection."
    return ""

  if kind in {eckIncrementProperty, eckDecrementProperty}:
    if element.tag.len == 0:
      return "Select an element before nudging a property."
    if not element.properties.anyIt(numericProperty(it.value).ok):
      return "The selected element has no numeric property to nudge."
    return ""

  if kind == eckUndo:
    if editor.nextHistoryKind(redo = false) == ehkNone:
      return "There is no edit to undo."
    return ""

  if kind == eckRedo:
    if editor.nextHistoryKind(redo = true) == ehkNone:
      return "There is no edit to redo."
    return ""

  if kind in {eckApply, eckSave} and
      editor.inspector.pendingSourceEdits.val.len > 0:
    if not permissions.writeSource:
      return "This project is view-only, so changes cannot be saved."
    if not editor.sourceAdapterReady.val:
      return editor.sourceNotReadyText()
    return ""

  if kind in {eckRevert, eckDiscard} and
      (editor.inspector.pendingSourceEdits.val.len > 0 or
        editor.chat.accumulatedEdits.val.len > 0 or
        editor.foundations.undoStack.val.len > 0 or
        editor.variants.undoStack.val.len > 0):
    return ""

  if story.isEmptyStory:
    return "Select a story before using " & commandLabel(kind) & "."

  if kind.sourceChangingCommand:
    if element.tag.len == 0:
      return "Select an element before using " & commandLabel(kind) & "."
    if source.file.len == 0:
      return "No source metadata is available for the selected element."
    if not permissions.writeSource:
      return "This project is view-only, so changes cannot be saved."
    if not editor.sourceAdapterReady.val:
      return editor.sourceNotReadyText()

  case kind
  of eckEdit:
    ""
  of eckComment:
    ""
  of eckInspect:
    ""
  of eckOpenSource:
    if not permissions.readSource:
      "Opening the source is turned off in this project."
    elif source.file.len == 0:
      "No source metadata is available for the current selection."
    else:
      ""
  of eckApply, eckSave:
    if editor.inspector.pendingSourceEdits.val.len == 0:
      "There are no changes to save."
    else:
      ""
  of eckRevert, eckDiscard:
    if editor.inspector.pendingSourceEdits.val.len == 0 and
        editor.chat.accumulatedEdits.val.len == 0 and
        editor.foundations.undoStack.val.len == 0 and
        editor.variants.undoStack.val.len == 0:
      "There are no edits to discard."
    else:
      ""
  of eckDuplicate:
    if not permissions.duplicate:
      "Duplicating is turned off in this project."
    else:
      ""
  of eckDelete:
    if not permissions.delete:
      "Deleting is turned off in this project."
    else:
      ""
  of eckCreateVariant:
    if not permissions.createVariant:
      "Adding a variant is turned off in this project."
    else:
      ""
  of eckCreateStory:
    if not permissions.createStory:
      "Adding a story is turned off in this project."
    else:
      ""
  of eckSelectPrevious, eckSelectNext, eckSelectParent, eckSelectChild,
      eckFocusInspector, eckIncrementProperty, eckDecrementProperty, eckUndo,
      eckRedo, eckToggleSidebar, eckToggleInspector, eckOpenCommandPalette,
      eckNavigateLayersUp, eckNavigateLayersDown, eckOpenStory, eckSetViewport,
      eckOpenPanel, eckClosePanel, eckSelectItem, eckFocusTarget, eckHighlightItem, eckBuildProject, eckCapturePreview:
    ""

proc evaluateCommand*(editor: EditorVM;
    kind: EditorCommandKind): EditorCommandState =
  let failure = editor.commandRequirementFailure(kind)
  let source = editor.selectedSourceContext()
  EditorCommandState(
    kind: kind,
    label: commandLabel(kind),
    status: if failure.len == 0: ecsAvailable else: ecsDisabled,
    diagnostic: failure,
    sourceFile: source.file,
    sourceLine: source.line)

proc commandState*(editor: EditorVM;
    kind: EditorCommandKind): EditorCommandState =
  for state in editor.commandStates.val:
    if state.kind == kind:
      return state
  editor.evaluateCommand(kind)

proc commandAvailable*(editor: EditorVM; kind: EditorCommandKind): bool =
  editor.evaluateCommand(kind).status == ecsAvailable

proc setCommandState(editor: EditorVM; state: EditorCommandState) =
  editor.commandStates.update proc(prev: seq[EditorCommandState]): seq[
      EditorCommandState] =
    result = prev
    for i in 0 ..< result.len:
      if result[i].kind == state.kind:
        result[i] = state
        return
    result.add state

proc refreshCommandStates*(editor: EditorVM) =
  var states: seq[EditorCommandState] = @[]
  for kind in allEditorCommandKinds():
    states.add editor.evaluateCommand(kind)
  editor.commandStates.val = states

proc failCommand(editor: EditorVM; kind: EditorCommandKind;
    diagnostic: string): EditorCommandState =
  let source = editor.selectedSourceContext()
  result = EditorCommandState(
    kind: kind,
    label: commandLabel(kind),
    status: ecsFailed,
    diagnostic: diagnostic,
    sourceFile: source.file,
    sourceLine: source.line)
  editor.setCommandState(result)

proc applyWorkspaceFileEdits*(editor: EditorVM): WorkspaceEditResult {.discardable.}
proc inspectorHistoryRefusal(editor: EditorVM; redo: bool): PropertyEditDiagnostic

proc refuseHistoryCommand(editor: EditorVM; kind: EditorCommandKind;
    message: string; file = ""; property = ""): EditorCommandState =
  ## Report an undo/redo refused at the keystroke: the command fails with
  ## ``message``, which the status bar shows (editor spec "Saving": a
  ## refusal the editor can know at the act is made at the act, with the
  ## reason in the status bar). Nothing else changes: the history, the
  ## journal, the preview and the file stay exactly as they were.
  editor.workspaceEditStage.val = wesFailed
  editor.workspaceEditDiagnostics.val = @[workspaceDiagnostic(wedSourceConflict,
    message, file = file, property = property)]
  editor.failCommand(kind, message)

proc refuseInspectorHistory(editor: EditorVM; kind: EditorCommandKind;
    refusal: PropertyEditDiagnostic): EditorCommandState =
  ## A refused undo/redo changes nothing but what it reports: the history,
  ## the journal, the preview and the file stay exactly as they were.
  editor.inspector.editDiagnostics.val = @[refusal]
  editor.refuseHistoryCommand(kind, refusal.message, refusal.file,
    refusal.property)
proc sendAgentPrompt*(editor: EditorVM): bool {.discardable.}

proc setEditMode*(editor: EditorVM; mode: EditMode) =
  # Publish the mode, surface and owning view before dependent previews render.
  batch proc() =
    editor.editMode.val = mode
    # Phase I/J/L (2026-05-28): the mode strip now carries Spec as a
    # fourth option in front of View/Comment/Edit. Picking Spec couples
    # ``surfaceSig`` to ``sSpec`` so the existing centre-column mounting
    # logic flips to the spec pane; picking any of the other three modes
    # restores the preview surface. This keeps ``surfaceSig`` as the
    # authoritative signal driving the spec-pane mount + the display
    # gating while the visible control is unified into the mode strip.
    if mode == emSpec:
      if editor.surfaceSig.val != sSpec:
        editor.surfaceSig.val = sSpec
    else:
      if editor.surfaceSig.val != sPreview:
        editor.surfaceSig.val = sPreview
    # M-EVP-12 fix-cycle 2: when the canvas-preview path is active
    # (Pattern A: any non-Web preview backend), the chrome bar Edit
    # chip toggles the M-EVP-10 overlay handles *in place* on the
    # component_detail / page_preview canvas — it must NOT swap the
    # whole view to `evComponentEdit` (the source-edit screen), which
    # would unmount the canvas + handles. The auto-switch only applies
    # to the Web/iframe path where the canvas overlay is not painted.
    let canvasActive =
      editor.streamingPreview != nil and
      editor.streamingPreview.selectedBackend.val != pbWeb
    # Layout-invariance fix (preview layout identical across modes): a
    # PAGE story (``evPagePreview``) must NOT swap to the source-edit
    # canvas (``evComponentEdit``) when entering emComment/emEdit. That
    # surface lays the composed page out at the fluid centre-column width
    # (iframe ``width:100%`` inside a ``padding:24px`` scroll box) instead
    # of the viewport-sized white device frame ``page_preview.nim`` uses,
    # so the previewed page visibly re-wraps at a different width the
    # instant the operator toggles the mode chip — and because nothing
    # restored the surface on leaving Edit (emView left ``activeView`` on
    # ``evComponentEdit``), View-after-Edit no longer matched
    # View-before-Edit. Page stories now stay on ``evPagePreview`` across
    # View/Comment/Edit; ``page_preview.nim`` overlays the editable
    # selection bridge on the SAME device-frame render so element
    # selection + the property inspector (the M1-M7 variable binding)
    # still work. Keeping the surface constant also makes the round-trip
    # emView→emEdit→emView invariant hold for free. Component stories keep
    # their existing in-place-vs-source-edit split
    # (``evComponentDetail`` → ``evComponentEdit``).
    if mode in {emComment, emEdit} and
        editor.activeView.val == evComponentDetail and not canvasActive:
      editor.activeView.val = evComponentEdit

proc setVectorTool*(editor: EditorVM; tool: VectorTool) =
  editor.vectorEditor.activeTool.val = tool

proc setVectorZoom*(editor: EditorVM; zoom: float) =
  editor.vectorEditor.zoom.val = max(0.1, min(8.0, zoom))

proc panVectorCanvas*(editor: EditorVM; dx, dy: float) =
  editor.vectorEditor.panX.val = editor.vectorEditor.panX.val + dx
  editor.vectorEditor.panY.val = editor.vectorEditor.panY.val + dy

proc discardCssPropertyEdits*(inspector: InspectorVM)
  ## Forward-declared: `runEditorCommand`'s Revert arm delegates to it, and it
  ## is defined further down with the rest of the edit-history machinery.

proc settleHistoryCommand(editor: EditorVM; redo: bool;
    journalBefore: seq[SourceEditPlan]; modelBefore: ElementRef)

proc delegatedHistoryRefusal(editor: EditorVM; target: EditorHistoryKind;
    redo: bool): string =
  ## Undo (or redo) the top entry of the vector, foundation or component
  ## property history for the editor's Undo/Redo, and say why it was refused,
  ## or "" when it moved. The reason is the step's own, asked of the
  ## history before the step and the same every time the same refusal is
  ## repeated (`foundationStepRefusal`; the step still shows it in its
  ## panel); a step that refuses without saying why is still refused. The
  ## command must not report success for a step that did not move (editor
  ## spec "Saving": a refused undo or redo is refused at the keystroke, with
  ## the reason in the status bar).
  let refused = (if redo: "Redo" else: "Undo") & " refused. Nothing was changed."
  let reason =
    if target == ehkFoundation: editor.foundationStepRefusal(redo) else: ""
  let moved =
    case target
    of ehkVector:
      if redo: editor.redoVectorEdit() else: editor.undoVectorEdit()
    of ehkFoundation:
      if redo: editor.redoFoundationTokenEdit()
      else: editor.undoFoundationTokenEdit()
    of ehkVariant:
      if redo: editor.redoComponentVariantEdit()
      else: editor.undoComponentVariantEdit()
    of ehkInspector, ehkNone: true
  if moved: ""
  elif reason.len > 0: reason
  else: refused

proc runEditorCommand*(editor: EditorVM;
    kind: EditorCommandKind): EditorCommandState {.discardable.} =
  ## Dispatch a framework-owned editor command with deterministic state.
  if kind in {eckUndo, eckRedo}:
    editor.pruneCutOffRedo()
    editor.inspector.historyNotice.val = ""
  let available = editor.evaluateCommand(kind)
  if available.status == ecsDisabled:
    return editor.failCommand(kind, available.diagnostic)

  var running = available
  running.status = ecsRunning
  editor.setCommandState(running)

  case kind
  of eckEdit:
    editor.setEditMode(emEdit)
    editor.recordEditorTiming(epbkModeSwitch, 1, "command:edit")
  of eckComment:
    editor.setEditMode(emComment)
    editor.recordEditorTiming(epbkModeSwitch, 1, "command:comment")
  of eckInspect:
    editor.setEditMode(emView)
    editor.recordEditorTiming(epbkModeSwitch, 1, "command:view")
  of eckOpenStory, eckSetViewport, eckOpenPanel, eckClosePanel, eckSelectItem, eckFocusTarget, eckHighlightItem, eckBuildProject, eckCapturePreview:
    return editor.failCommand(kind, "This command requires a typed target payload.")
  of eckApply:
    discard
  of eckRevert, eckDiscard:
    # The inspector's half is `discardCssPropertyEdits`, not a second copy of
    # it. This block used to inline the same rule -- revert to
    # `stack[0].beforeElement`, then clear both stacks -- and the two drifted
    # apart the moment the history started surviving saves: the inlined copy
    # kept reverting to the start of the SESSION and throwing away edits that
    # were already on disk.
    #
    # The other three histories follow the same rule for the same reason:
    # they survive writes now, so "revert to the first entry" would throw
    # away values that are already on disk. See `splitUnsavedHistory`.
    #
    # The inspector's half also asks the preview to show what the file holds
    # again, as undoing each withdrawn edit would: its edits are the ones the
    # preview shows before they are written.
    #
    # An undo staged but not written is found from the journal as it was
    # before Revert, since a later edit may have taken its entry off the
    # redo stack (`unwrittenUndosToPutBack`).
    let pending = editor.inspector.pendingSourceEdits.val
    editor.inspector.discardCssPropertyEdits()
    let foundationSplit = splitUnsavedHistory(editor.foundations.undoStack.val,
      editor.foundations.redoStack.val, editor.foundations.unwrittenUndos,
      pending)
    if foundationSplit.unsaved.len > 0 or foundationSplit.reapply.len > 0:
      var updatedTokens = editor.foundations.tokens.val
      var selectedKey = ""
      for history in foundationSplit.unsaved:
        for i, token in updatedTokens:
          if token.key.toLowerAscii() == history.key.toLowerAscii():
            updatedTokens[i] = history.beforeToken
            break
        selectedKey = history.key
      for history in foundationSplit.reapply:
        for i, token in updatedTokens:
          if token.key.toLowerAscii() == history.key.toLowerAscii():
            updatedTokens[i] = history.afterToken
            break
        selectedKey = history.key
      editor.foundations.tokens.val = updatedTokens
      editor.foundations.selectedTokenKey.val = selectedKey
    let variantSplit = splitUnsavedHistory(editor.variants.undoStack.val,
      editor.variants.redoStack.val, editor.variants.unwrittenUndos, pending)
    if variantSplit.unsaved.len > 0 or variantSplit.reapply.len > 0:
      var updatedVariants = editor.variants.variants.val
      var selected = editor.variants.selectedVariant.val
      for history in variantSplit.unsaved:
        for i, variant in updatedVariants:
          if variant.component == history.beforeVariant.component and
              variant.variantKey == history.beforeVariant.variantKey:
            updatedVariants[i] = history.beforeVariant
            break
        selected = history.selectedBefore
      for history in variantSplit.reapply:
        for i, variant in updatedVariants:
          if variant.component == history.afterVariant.component and
              variant.variantKey == history.afterVariant.variantKey:
            updatedVariants[i] = history.afterVariant
            break
        selected = history.selectedAfter
      editor.variants.variants.val = updatedVariants
      editor.variants.selectedVariant.val = selected
    let vectorSplit = splitUnsavedHistory(editor.vectorEditor.undoStack.val,
      editor.vectorEditor.redoStack.val, editor.vectorEditor.unwrittenUndos,
      pending)
    # Each reverted or reapplied edit leaves its own symbol's document (the
    # last one per symbol wins, as for the tokens and variants above); the
    # open document follows only an edit of the open symbol.
    for history in vectorSplit.unsaved:
      editor.followVectorSymbolDocument(history.beforeDocument)
    for history in vectorSplit.reapply:
      editor.followVectorSymbolDocument(history.afterDocument)
    editor.foundations.undoStack.val = foundationSplit.kept & foundationSplit.reapply
    editor.foundations.redoStack.val = @[]
    editor.foundations.unwrittenUndos = @[]
    editor.foundations.impacts.val = @[]
    editor.foundations.diagnostics.val = @[]
    editor.variants.undoStack.val = variantSplit.kept & variantSplit.reapply
    editor.variants.redoStack.val = @[]
    editor.variants.unwrittenUndos = @[]
    editor.variants.diagnostics.val = @[]
    editor.variants.stateDiagnostics.val = @[]
    editor.vectorEditor.undoStack.val = vectorSplit.kept & vectorSplit.reapply
    editor.vectorEditor.redoStack.val = @[]
    editor.vectorEditor.unwrittenUndos = @[]
    editor.inspector.conflicts.val = @[]
    editor.inspector.editDiagnostics.val = @[]
    editor.chat.accumulatedEdits.val = @[]
    editor.workspaceEditStage.val = wesClean
    editor.workspaceEditDiagnostics.val = @[]
    editor.workspaceEditGeneratedArtifacts.val = @[]
    editor.workspaceEditRequiredTestCommands.val = @[]
    editor.workspaceEditReviewDiagnostics.val = @[]
    # Nothing is pending now, so neither flag has a write to describe
    # (`notePreviewValueApplied` clears them as well, once the preview view
    # has applied the inspector's request). Left set, the next write that
    # sets neither -- a foundation token edit's -- took its value to be on
    # screen already and skipped the reload that shows it.
    editor.previewShowsPendingEdits.val = false
    editor.previewMissesPendingEdits.val = false
  of eckSave:
    if editor.sourceBindingMetadataDirty != nil and editor.sourceBindingMetadataDirty.val:
      editor.sourceBindingMetadataSave(proc(ok: bool; diagnostic: string) =
        var completed = running
        var saved = ok
        var message = diagnostic
        if saved and editor.inspector.pendingSourceEdits.val.len > 0:
          let sourceResult = editor.applyWorkspaceFileEdits()
          saved = sourceResult.ok
          if not saved:
            message = if sourceResult.diagnostics.len > 0: sourceResult.diagnostics[0].message else: "Source edits remain unsaved."
        if saved and editor.workspaceEditStage.val == wesFailed and editor.workspaceEditDiagnostics.val.len > 0:
          saved = false
          message = editor.workspaceEditDiagnostics.val[0].message
        completed.status = if saved: ecsSucceeded else: ecsFailed
        completed.diagnostic = message
        editor.setCommandState(completed))
      return running
    let saveResult = editor.applyWorkspaceFileEdits()
    if not saveResult.ok:
      return editor.failCommand(kind,
        if saveResult.diagnostics.len > 0: saveResult.diagnostics[0].message
        else: "Workspace edit transaction failed.")
  of eckDuplicate, eckDelete, eckCreateVariant, eckCreateStory:
    discard
  of eckOpenSource:
    discard
  of eckSelectPrevious, eckNavigateLayersUp:
    discard editor.selectPreviousInspectorElement()
  of eckSelectNext, eckNavigateLayersDown:
    discard editor.selectNextInspectorElement()
  of eckSelectParent:
    discard editor.selectParentInspectorElement()
  of eckSelectChild:
    discard editor.selectChildInspectorElement()
  of eckFocusInspector:
    let current = editor.panels.val
    editor.panels.val = PanelVisibility(sidebar: current.sidebar,
      inspector: true)
    editor.inspector.focusedControlId.val = "section-search"
  of eckIncrementProperty:
    discard editor.nudgeFirstNumericProperty(1)
  of eckDecrementProperty:
    discard editor.nudgeFirstNumericProperty(-1)
  of eckUndo, eckRedo:
    # One timeline: act on the most recent edit (undo) or the most recently
    # undone one (redo), whichever history holds it. It used to try the
    # inspector first, then vector, foundation and component property, so
    # Ctrl+Z after a component edit undid an older inspector edit instead.
    let redo = kind == eckRedo
    let target = editor.nextHistoryKind(redo)
    if target == ehkInspector and editor.inspectorSourceHistory != nil and
        editor.inspectorSourceHistory(redo):
      discard
    else:
      let refusal = editor.inspectorHistoryRefusal(redo)
      if refusal.message.len > 0:
        return editor.refuseInspectorHistory(kind, refusal)
      case target
      of ehkInspector:
        let journalBefore = editor.inspector.pendingSourceEdits.val
        let modelBefore = editor.inspector.selectedElement.val
        let saidBefore = editor.inspector.editDiagnostics.val
        let moved =
          if redo: editor.inspector.redoCssPropertyEdit()
          else: editor.inspector.undoCssPropertyEdit()
        if moved:
          editor.settleHistoryCommand(redo, journalBefore, modelBefore)
        else:
          # Refused by the step itself (`refuseHistoryStep`), which says why
          # in the inspector's diagnostics: not a success either.
          let said = editor.inspector.editDiagnostics.val
          return editor.refuseHistoryCommand(kind,
            if said.len > 0 and said != saidBefore: said[0].message
            else: (if redo: "Redo" else: "Undo") & " refused. Nothing was changed.")
      of ehkVector, ehkFoundation, ehkVariant:
        let refusal = editor.delegatedHistoryRefusal(target, redo)
        if refusal.len > 0:
          return editor.refuseHistoryCommand(kind, refusal)
      of ehkNone:
        discard
  of eckToggleSidebar:
    editor.togglePanel(epSidebar)
  of eckToggleInspector:
    editor.togglePanel(epInspector)
  of eckOpenCommandPalette:
    editor.openCommandPalette()

  result = editor.evaluateCommand(kind)
  result.status = ecsSucceeded
  result.diagnostic = ""
  editor.setCommandState(result)

# ===========================================================================
# SidebarVM actions
# ===========================================================================

proc selectStory*(sidebar: SidebarVM; editor: EditorVM;
    story: StoryRef): bool {.discardable.} =
  editor.selectStory(story)

func defaultSidebarSections*(): SidebarSectionExpansion =
  SidebarSectionExpansion(
    userJourneys: true,
    pages: true,
    components: true,
    foundations: true,
    guidelines: false)

func isExpanded*(state: SidebarSectionExpansion;
    section: SidebarSection): bool =
  case section
  of ssUserJourneys:
    state.userJourneys
  of ssPages:
    state.pages
  of ssComponents:
    state.components
  of ssFoundations:
    state.foundations
  of ssGuidelines:
    state.guidelines

func withToggled(state: SidebarSectionExpansion;
    section: SidebarSection): SidebarSectionExpansion =
  result = state
  case section
  of ssUserJourneys:
    result.userJourneys = not result.userJourneys
  of ssPages:
    result.pages = not result.pages
  of ssComponents:
    result.components = not result.components
  of ssFoundations:
    result.foundations = not result.foundations
  of ssGuidelines:
    result.guidelines = not result.guidelines

func withExpanded(state: SidebarSectionExpansion; section: SidebarSection;
    expanded: bool): SidebarSectionExpansion =
  result = state
  case section
  of ssUserJourneys:
    result.userJourneys = expanded
  of ssPages:
    result.pages = expanded
  of ssComponents:
    result.components = expanded
  of ssFoundations:
    result.foundations = expanded
  of ssGuidelines:
    result.guidelines = expanded

proc toggleSection*(sidebar: SidebarVM; section: SidebarSection) =
  sidebar.sections.update proc(prev: SidebarSectionExpansion): SidebarSectionExpansion =
    prev.withToggled(section)

proc setSectionExpanded*(sidebar: SidebarVM; section: SidebarSection;
    expanded: bool) =
  sidebar.sections.update proc(prev: SidebarSectionExpansion): SidebarSectionExpansion =
    prev.withExpanded(section, expanded)

proc toggleGroup*(sidebar: SidebarVM; groupName: string) =
  sidebar.groups.update proc(prev: seq[StoryGroup]): seq[StoryGroup] =
    result = prev
    for i in 0 ..< result.len:
      if result[i].name == groupName:
        result[i].expanded = not result[i].expanded

proc toggleFolder*(sidebar: SidebarVM; folderKey: string) =
  sidebar.expandedFolders.update proc(prev: Table[string, bool]): Table[string, bool] =
    result = prev
    if result.getOrDefault(folderKey, false):
      result.del folderKey
    else:
      result[folderKey] = true

proc setFolderExpanded*(sidebar: SidebarVM; folderKey: string; expanded: bool) =
  sidebar.expandedFolders.update proc(prev: Table[string, bool]): Table[string, bool] =
    result = prev
    if expanded:
      result[folderKey] = true
    else:
      result.del folderKey

proc isFolderExpanded*(sidebar: SidebarVM; folderKey: string): bool =
  sidebar.expandedFolders.val.getOrDefault(folderKey, false)

proc setSearch*(sidebar: SidebarVM; query: string) =
  ## M-EVP-9: update the live search query. When the query transitions
  ## from empty -> non-empty, snapshot the current expansion state so
  ## we can restore it on clear; when the query becomes empty again
  ## restore the prior snapshot and expand every section so filter
  ## results are visible without manual disclosure.
  let prevQuery = sidebar.searchQuery.val
  if prevQuery.len == 0 and query.len > 0:
    sidebar.priorExpansion.val = some(sidebar.sections.val)
    # Expand every section so any matching group becomes visible
    # without the user having to manually disclose its section.
    sidebar.sections.val = SidebarSectionExpansion(
      userJourneys: true, pages: true, components: true,
      foundations: true, guidelines: true)
  elif prevQuery.len > 0 and query.len == 0:
    let prior = sidebar.priorExpansion.val
    if prior.isSome:
      sidebar.sections.val = prior.get
      sidebar.priorExpansion.val = none(SidebarSectionExpansion)
  sidebar.searchQuery.val = query

proc setActiveCategory*(sidebar: SidebarVM; kind: StoryKind;
    collapseSiblings = true) =
  ## M-EVP-9: focus a category by ``StoryKind``. Sets the
  ## ``activeCategory`` signal, opens the matching section, and (by
  ## default) collapses the four sibling sections so the focused
  ## category fills the visible sidebar.
  sidebar.activeCategory.val = some(kind)
  # M-EVP-8: ``skVectorSymbol`` folds into Foundations the same way
  # ``skPattern`` folds into Components, so the quick-nav strip
  # continues to expose exactly five icons.
  let section = case kind
    of skFlow: ssUserJourneys
    of skPage: ssPages
    of skComponent, skPattern: ssComponents
    of skFoundation, skVectorSymbol: ssFoundations
    of skGuideline: ssGuidelines
  if collapseSiblings:
    var next = SidebarSectionExpansion(
      userJourneys: false, pages: false, components: false,
      foundations: false, guidelines: false)
    case section
    of ssUserJourneys: next.userJourneys = true
    of ssPages: next.pages = true
    of ssComponents: next.components = true
    of ssFoundations: next.foundations = true
    of ssGuidelines: next.guidelines = true
    sidebar.sections.val = next
  else:
    sidebar.setSectionExpanded(section, true)

proc expandStoryFolders*(sidebar: SidebarVM; story: StoryRef) =
  ## Expand the ancestor taxonomy folders leading to `story`'s primary
  ## placement inside its `StoryGroup` so its row is visible in the sidebar.
  if story.group.len == 0 or story.name.len == 0:
    return
  var primaryPath = ""
  var hasRootPlacement = false
  for g in sidebar.groups.val:
    if g.name == story.group and g.kind == story.kind:
      for item in g.items:
        if item.name == story.name:
          if item.folderPaths.len == 0:
            hasRootPlacement = true
          else:
            for fp in item.folderPaths:
              if fp.strip().len == 0:
                hasRootPlacement = true
              elif primaryPath.len == 0:
                primaryPath = fp
          break
      break
  if hasRootPlacement or primaryPath.len == 0:
    return
  var parts: seq[string] = @[]
  for seg in primaryPath.split('/'):
    let clean = seg.strip()
    if clean.len > 0:
      parts.add clean
  if parts.len == 0:
    return
  sidebar.expandedFolders.update proc(prev: Table[string, bool]): Table[string, bool] =
    result = prev
    var accum = ""
    for seg in parts:
      accum = if accum.len == 0: seg else: accum & " / " & seg
      result[story.group & "/" & accum] = true

proc revealStoryInSidebar*(editor: EditorVM; story: StoryRef;
                           openSidebar = false) =
  ## Reveal `story` in the left sidebar by expanding its section, group, and
  ## taxonomy folders (clearing a mismatched search if needed), and scroll the
  ## active row into view when mounted in a browser shell.
  if story.group.len == 0 or story.name.len == 0 or not editor.hasStory(story):
    return
  let visible = editor.sidebar.filteredItems.val
  var destinationMatches = false
  for group in visible:
    if group.name == story.group and group.kind == story.kind:
      for item in group.items:
        if item.name == story.name: destinationMatches = true
  if not destinationMatches: editor.sidebar.setSearch("")
  editor.sidebar.setActiveCategory(story.kind, collapseSiblings = false)
  editor.sidebar.groups.update proc(previous: seq[StoryGroup]): seq[StoryGroup] =
    result = previous
    for i in 0 ..< result.len:
      if result[i].name == story.group and result[i].kind == story.kind:
        result[i].expanded = true
  editor.sidebar.expandStoryFolders(story)
  if openSidebar:
    let panels = editor.panels.val
    editor.panels.val = PanelVisibility(sidebar: true, inspector: panels.inspector)
  if editor.controlStoryRevealAdapter != nil: editor.controlStoryRevealAdapter()

proc revealControlStory*(editor: EditorVM; story: StoryRef) =
  ## Explicit navigation reveals its destination; ordinary selection and manual
  ## disclosure keep their existing behavior. Clear a filter before expanding:
  ## setSearch restores the user's saved disclosure state on clear.
  editor.revealStoryInSidebar(story, openSidebar = true)

proc categoryHasStories*(sidebar: SidebarVM; kind: StoryKind): bool =
  ## M-EVP-9: returns true if at least one workspace has a story of
  ## the given ``kind``. Used to mark the quick-nav icon for an empty
  ## category as ``aria-disabled``.
  for g in sidebar.groups.val:
    case kind
    of skComponent, skPattern:
      # Components section bundles both component and pattern groups.
      if g.kind in {skComponent, skPattern} and g.items.len > 0:
        return true
    of skFoundation, skVectorSymbol:
      # M-EVP-8: vector-symbol groups appear under the Foundations
      # quick-nav icon (no dedicated icon).
      if g.kind in {skFoundation, skVectorSymbol} and g.items.len > 0:
        return true
    else:
      if g.kind == kind and g.items.len > 0:
        return true
  false

# ===========================================================================
# InspectorVM actions
# ===========================================================================

proc selectElement*(inspector: InspectorVM; element: ElementRef;
    origin = soExternal) =
  var next = element
  if next.id.len == 0:
    next.id = next.fallbackElementId()
  if next.sourceKey.len == 0:
    next.sourceKey = next.id
  if next.ancestorIds.len == 0:
    next.ancestorIds = @[next.id]
  inspector.publishStyleProvenance(next)
  inspector.selectedElement.val = next
  inspector.noteBreadcrumbSelection(next, origin)
  inspector.refreshLayerFlags()

proc setSection*(inspector: InspectorVM; section: InspectorSection) =
  inspector.activeSection.val = section

proc setSectionSearch*(inspector: InspectorVM; query: string) =
  ## Editor spec "Section catalogue": the search filters sections and opens
  ## the ones whose rows match. Opening is done by the view, which knows the
  ## mounted rows; this records the open/closed state from before the
  ## search so that clearing the query restores it rather than leaving every
  ## section the search happened to open.
  let wasSearching = inspector.sectionSearch.val.strip().len > 0
  let searching = query.strip().len > 0
  if searching and not wasSearching:
    inspector.preSearchExpandedSections = inspector.expandedSections.val
  inspector.sectionSearch.val = query
  if wasSearching and not searching:
    inspector.expandedSections.val = inspector.preSearchExpandedSections

proc setSectionExpanded*(inspector: InspectorVM; section: InspectorSection;
    expanded: bool) =
  var next = inspector.expandedSections.val
  if expanded:
    if section notin next:
      next.add section
  else:
    next = next.filterIt(it != section)
  inspector.expandedSections.val = next

proc toggleSectionExpanded*(inspector: InspectorVM; section: InspectorSection) =
  ## The USER path -- a header click. Records the intent so the per-kind
  ## defaults stop deciding this section. `setSectionExpanded` stays the
  ## neutral setter, used by the defaults themselves and by restore-from-
  ## storage, neither of which is a statement of intent.
  var touched = inspector.sectionsUserSet.val
  if section notin touched:
    touched.add section
    inspector.sectionsUserSet.val = touched
  inspector.setSectionExpanded(section, section notin inspector.expandedSections.val)

proc sectionShowsRawCss*(inspector: InspectorVM;
    section: InspectorSection): bool =
  ## Whether ``section`` is switched to raw CSS text editing. Reactive.
  section in inspector.rawCssSections.val

proc toggleSectionRawCss*(inspector: InspectorVM; section: InspectorSection) =
  ## The section's Raw CSS toggle: switch between its rows and its
  ## declarations as CSS text.
  var next = inspector.rawCssSections.val
  let at = next.find(section)
  if at >= 0: next.delete(at)
  else: next.add section
  inspector.rawCssSections.val = next

proc toggleBoxModel*(inspector: InspectorVM) =
  ## The Layout section's `Show box model controls` disclosure.
  inspector.boxModelShown.val = not inspector.boxModelShown.val

proc toggleLayoutControls*(inspector: InspectorVM) =
  ## The Layout section's `Show layout auto grid constraint controls`
  ## disclosure.
  inspector.layoutControlsShown.val = not inspector.layoutControlsShown.val

proc toggleAdvancedControls*(inspector: InspectorVM; property: string) =
  ## A property's `Show advanced <property> controls` disclosure.
  var next = inspector.advancedControlsShown.val
  let at = next.find(property)
  if at >= 0: next.delete(at)
  else: next.add property
  inspector.advancedControlsShown.val = next

proc advancedControlsOpen*(inspector: InspectorVM; property: string): bool =
  ## Whether ``property``'s specialized editor is open. Reactive.
  property in inspector.advancedControlsShown.val

proc applyKindDefaultExpansion*(inspector: InspectorVM; element: ElementRef) =
  ## Re-seed the untouched sections for what is now selected.
  ##
  ## Called on every selection change. Sections the user has opened or closed
  ## themselves are left exactly as they are; everything else follows
  ## `defaultExpandedSections` for the element's kind.
  if element.tag.len == 0:
    return
  # Inlined rather than reaching for the widgets' `findPropertyValue`:
  # `views/widgets/section_position` sits ABOVE this module, and importing
  # upward to save three lines would invert the layering.
  var positionValue = "static"
  for prop in element.properties:
    if prop.name == "position":
      positionValue = prop.value
      break
  let positioned = positionValue notin ["", "static"]
  let wanted = defaultExpandedSections(element.tag, positioned)
  let touched = inspector.sectionsUserSet.val
  var next = inspector.expandedSections.val
  for section in InspectorSection:
    if section in touched:
      continue
    let shouldOpen = section in wanted
    if shouldOpen and section notin next:
      next.add section
    elif not shouldOpen and section in next:
      next = next.filterIt(it != section)
  inspector.expandedSections.val = next

func inspectorSectionToSlug*(section: InspectorSection): string =
  ## Phase C (2026-05-28): canonical slug for an ``InspectorSection``
  ## enum entry, matching the ``data-inspector-section-*`` attributes
  ## stamped by ``renderSectionFrame`` in ``shell.nim``. Used to
  ## (a) serialize the expanded set into ``localStorage`` and
  ## (b) resolve a header click back to its owning enum.
  case section
  of isLayout: "layout"
  of isSize: "size"
  of isSpacing: "spacing"
  of isPosition: "position"
  of isFill: "fill"
  of isStroke: "stroke"
  of isTypography: "typography"
  of isEffects: "effects"
  of isTransitions: "transitions"
  of isFilters: "filters"
  of isState: "state"
  of isSource: "source"
  of isAppearance: "appearance"
  of isSelectionColors: "selection-colors"
  of isComponentProps: "component-properties"
  of isExport: "export"

func inspectorSectionFromSlugOpt*(slug: string): Option[InspectorSection] =
  ## Phase C (2026-05-28): inverse of ``inspectorSectionToSlug``.
  ## Returns ``none`` for unknown slugs so the localStorage
  ## hydration drops forward-compat entries safely without erroring.
  case slug
  of "layout": some isLayout
  of "size": some isSize
  of "spacing": some isSpacing
  of "position": some isPosition
  of "fill": some isFill
  of "stroke": some isStroke
  of "typography": some isTypography
  of "effects": some isEffects
  of "transitions": some isTransitions
  of "filters": some isFilters
  of "state": some isState
  of "source": some isSource
  of "appearance": some isAppearance
  of "selection-colors": some isSelectionColors
  of "component-properties": some isComponentProps
  of "export": some isExport
  else: none(InspectorSection)

func serializeExpandedSections*(sections: seq[InspectorSection]): string =
  ## Phase C (2026-05-28): comma-separated slug list used as the
  ## ``localStorage["isonim:inspector:expanded"]`` payload.
  ## Example: ``"position,layout,appearance,fill"``.
  var parts: seq[string] = @[]
  for section in sections:
    parts.add inspectorSectionToSlug(section)
  parts.join(",")

func parseExpandedSections*(serialized: string): seq[InspectorSection] =
  ## Inverse of ``serializeExpandedSections``. Unknown slugs are
  ## dropped (forwards-compat: future enum entries written by a
  ## newer editor build don't poison the parse).
  result = @[]
  for raw in serialized.split(','):
    let slug = raw.strip()
    if slug.len == 0:
      continue
    let resolved = inspectorSectionFromSlugOpt(slug)
    if resolved.isSome and resolved.get notin result:
      result.add resolved.get

proc applyExpandedSectionsFromStorage*(inspector: InspectorVM;
    serialized: string) =
  ## Phase C (2026-05-28): replaces ``expandedSections`` with the
  ## parsed slug list when ``serialized`` is non-empty; leaves the
  ## default untouched otherwise (missing storage key means "use the
  ## default").
  if serialized.len == 0:
    return
  inspector.expandedSections.val = parseExpandedSections(serialized)

proc hydrateInspectorExpansionFromStorage*(vm: EditorVM) =
  ## Phase C (2026-05-28): JS-only shim that reads the previously
  ## persisted expanded-section set from ``localStorage`` and
  ## merges it into the inspector VM. Native targets keep the
  ## ``createInspectorVM`` default since they have no DOM storage.
  ##
  ## Storage key: ``isonim:inspector:expanded``.
  ## Payload: comma-separated slug list (eg. ``position,layout,fill``).
  when defined(js):
    var raw = ""
    try: raw = nondet.storageGet("isonim:inspector:expanded")
    except: discard # Preserve optional preferences even for native JS storage errors.
    applyExpandedSectionsFromStorage(vm.inspector, raw)
  else:
    discard

proc collapseAllSections*(inspector: InspectorVM) =
  inspector.expandedSections.val = @[]

proc expandRelevantSections*(inspector: InspectorVM) =
  var next: seq[InspectorSection] = @[]
  for section in inspector.visibleSections.val:
    next.add section
  if next.len == 0:
    next.add inspector.activeSection.val
  inspector.expandedSections.val = next

proc rememberInspectorFocus*(inspector: InspectorVM; id: string) =
  inspector.focusedControlId.val = id

proc requestInspectorFocusRestore*(inspector: InspectorVM; id: string) =
  ## Asks the mounted inspector to focus the control ``id`` names. An empty
  ## id only forgets the remembered control: there is nothing to restore.
  inspector.focusedControlId.val = id
  if id.len > 0:
    inspector.focusRestoreRequest.val = inspector.focusRestoreRequest.val + 1

proc clearSelection*(inspector: InspectorVM) =
  inspector.selectedElement.val = ElementRef()
  inspector.editDiagnostics.val = @[]
  inspector.noteBreadcrumbSelection(ElementRef(), soExternal)
  inspector.refreshLayerFlags()

func sameSourceJournalSlot(a, b: SourceEditPlan): bool =
  # A responsive override is its own declaration: the property's value under
  # one breakpoint, beside -- not instead of -- its value in the base rule
  # or under another breakpoint (`SourceEditPlan.breakpointCondition`).
  if a.breakpointCondition != b.breakpointCondition:
    return false
  if a.conflictKey.len > 0 and b.conflictKey.len > 0:
    return a.conflictKey == b.conflictKey
  if a.schemaKey.len > 0 and b.schemaKey.len > 0:
    return a.schemaKey == b.schemaKey
  a.file.len > 0 and a.file == b.file and a.property == b.property and
    a.sourceScope == b.sourceScope

func sameSourceJournalEntry(a, b: SourceEditPlan): bool =
  a.sameSourceJournalSlot(b) and a.oldValue == b.oldValue and
    a.newValue == b.newValue and a.previewBefore == b.previewBefore and
    a.previewAfter == b.previewAfter

func replacesJournaledPlan(plan, existing: SourceEditPlan): bool =
  ## A later edit to a slot replaces the earlier pending plan for it -- except
  ## a pending restoration of an already-written edit. That one removes text
  ## the file really contains; dropping it would leave the undone edit on
  ## disk while the model says it is gone.
  ##
  ## Nor does a plan replace one that belongs to a different history entry.
  ## Each history entry's plan is written in history order, against the file
  ## the plan before it left, exactly as if each edit had been written on its
  ## own: the same `patchFile` call on the same bytes, so the same patch and
  ## the same write receipt. Collapsing two entries into one write produces a
  ## file no sequence of separate writes produces (a removal and a later
  ## value become one in-place rewrite; a value is checked against one that
  ## was never written), and undoing either entry then has to restore
  ## against text that never existed.
  ##
  ## Replacing stays for plans of one entry (an entry that re-journals its own
  ## plan) and for plans no history entry owns.
  plan.sameSourceJournalSlot(existing) and not existing.restoreWrite.recorded and
    (plan.historyId == 0 or existing.historyId == 0 or
      plan.historyId == existing.historyId)

proc inheritUnwrittenExpectation(inspector: InspectorVM;
    plan: var SourceEditPlan)

func unwrittenExpectation(pending: seq[SourceEditPlan];
    plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` with the expectation of the still-unwritten plan it replaces.
  ## See `inheritUnwrittenExpectation`.
  result = plan
  if result.expectedOldValue.len == 0:
    return
  # The first such plan in journal (history) order: when a plan no history
  # entry owns replaces the pending plans of two entries, the later one
  # expects the earlier one's unwritten value, and only the earlier one's
  # expectation is what the file holds.
  for existing in pending:
    if result.replacesJournaledPlan(existing) and
        existing.expectedOldValue.len > 0:
      result.expectedOldValue = existing.expectedOldValue
      return

func journaledPlans(pending: seq[SourceEditPlan]; plan: SourceEditPlan;
    replaceExisting: bool): tuple[plans: seq[SourceEditPlan],
                                  displaced: seq[int]] =
  ## The journal after `journalSourceEdit(plan, replaceExisting)`, and the
  ## history ids of the plans it displaced. Pure, so the undo/redo pre-check
  ## (`inspectorHistoryRefusal`) computes the journal a command will leave
  ## with the very rule the command applies.
  var plan = plan
  if replaceExisting and not plan.restoreWrite.recorded:
    plan = pending.unwrittenExpectation(plan)
  for existing in pending:
    if replaceExisting and plan.replacesJournaledPlan(existing):
      if existing.historyId > 0 and existing.historyId != plan.historyId:
        result.displaced.add existing.historyId
      continue
    result.plans.add existing
  result.plans.add plan

func withoutHistoryPlans(pending: seq[SourceEditPlan];
    historyId: int): seq[SourceEditPlan] =
  pending.filterIt(it.historyId != historyId)

func withoutJournalEntry(pending: seq[SourceEditPlan];
    plan: SourceEditPlan): seq[SourceEditPlan] =
  pending.filterIt(not it.sameSourceJournalEntry(plan))

func withSlotFrom(element: ElementRef; plan: SourceEditPlan;
    source: ElementRef): ElementRef
func sameElementAs(a, b: ElementRef): bool
proc requestPreviewValue(inspector: InspectorVM; element: ElementRef;
                         property, value: string;
                         sourceScope = sskLocalInstance; condition = "";
                         followers: seq[(string, string)] = @[];
                         rule = "")

proc journalSourceEdit*(inspector: InspectorVM; plan: SourceEditPlan;
    replaceExisting = true) =
  ## Single source-edit journal used by manual controls and accepted AI plans.
  inspector.historyNotice.val = ""
  var plan = plan
  if replaceExisting and not plan.restoreWrite.recorded:
    plan = inspector.pendingSourceEdits.val.unwrittenExpectation(plan)
  let journaled = inspector.pendingSourceEdits.val.journaledPlans(plan,
    replaceExisting)
  let displaced = journaled.displaced
  inspector.pendingSourceEdits.val = journaled.plans
  var previews: seq[CSSSourcePreview] = @[]
  for existing in inspector.sourcePreviews.val:
    if replaceExisting and plan.replacesJournaledPlan(existing.plan):
      continue
    previews.add existing
  previews.add CSSSourcePreview(plan: plan, beforeText: plan.previewBefore,
    afterText: plan.previewAfter)
  inspector.sourcePreviews.val = previews
  if displaced.len > 0:
    # The replaced plan's edit will never be written on its own, so its
    # history entry must not be undone as if it had been. See `superseded`.
    var stack = inspector.undoStack.val
    var lowest = -1
    for i in 0 ..< stack.len:
      if stack[i].sourceEdit.historyId in displaced:
        stack[i].superseded = true
        if lowest < 0: lowest = i
    inspector.undoStack.val = stack
    # Until the change is written the inspector shows what the file holds
    # for the declaration: the state before the earliest edit it replaced.
    # The superseded value is neither on disk nor pending, and the change is
    # no history entry, so showing it would be a value nothing will write;
    # a failed write of the change is reported in the status bar. Once the
    # change is written, `followUnownedWrite` shows it.
    if plan.historyId == 0 and lowest >= 0:
      let beneath = stack[lowest]
      let selected = inspector.selectedElement.val
      if selected.sameElementAs(beneath.beforeElement):
        inspector.selectedElement.val =
          selected.withSlotFrom(plan, beneath.beforeElement)
        inspector.requestPreviewValue(beneath.beforeElement, plan.property,
          beneath.sourceEdit.oldValue, beneath.sourceEdit.sourceScope,
          beneath.sourceEdit.breakpointCondition,
          beneath.sideFollowersBefore, beneath.previewRule)
  inspector.conflicts.val = @[]
  inspector.editDiagnostics.val = @[]

func asNextHistoryEntry(inspector: InspectorVM;
    plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` with the identity `stampHistoryEntry` will give it, for the
  ## act-time checks that draft the journal a commit will leave before the
  ## commit is recorded. The identity decides which pending plans it
  ## replaces (`replacesJournaledPlan`), so drafting it unstamped would
  ## check a journal the commit does not leave.
  result = plan
  if result.historyId == 0:
    result.historyId = inspector.lastHistoryId + 1

proc stampHistoryEntry(inspector: InspectorVM; plan: var SourceEditPlan) =
  ## Give a new history entry's plan its identity. See `historyId`.
  if plan.historyId == 0:
    inc inspector.lastHistoryId
    plan.historyId = inspector.lastHistoryId

proc inheritUnwrittenExpectation(inspector: InspectorVM;
    plan: var SourceEditPlan) =
  ## A value-verified plan that will replace a still-unwritten plan for the
  ## same slot is checked against what the FILE says -- which is what the
  ## replaced plan expected -- not against the value the replaced plan would
  ## have written and never did. Applied by `journalSourceEdit` to every
  ## replacing plan; history-recording paths also call it, after stamping the
  ## entry, so the entry they keep carries the same expectation as the
  ## journal.
  ##
  ## Only a plan of the same history entry, or one no entry owns, replaces a
  ## pending plan (`replacesJournaledPlan`). Two choices made within the
  ## auto-save debounce (``tone=success`` then ``tone=warning``) are two
  ## entries: both plans are written, in order, so the second's expectation
  ## ``success`` is what the file says when it is written.
  plan = inspector.pendingSourceEdits.val.unwrittenExpectation(plan)

proc dropPendingHistoryPlans(inspector: InspectorVM; historyId: int) =
  inspector.pendingSourceEdits.val =
    inspector.pendingSourceEdits.val.withoutHistoryPlans(historyId)
  inspector.sourcePreviews.val =
    inspector.sourcePreviews.val.filterIt(it.plan.historyId != historyId)
  if inspector.pendingSourceEdits.val.len == 0:
    inspector.conflicts.val = @[]

proc removeJournaledSourceEdit*(inspector: InspectorVM; plan: SourceEditPlan) =
  inspector.pendingSourceEdits.val =
    inspector.pendingSourceEdits.val.withoutJournalEntry(plan)
  inspector.sourcePreviews.update proc(prev: seq[CSSSourcePreview]): seq[
      CSSSourcePreview] =
    result = @[]
    for preview in prev:
      if not preview.plan.sameSourceJournalEntry(plan):
        result.add preview
  if inspector.pendingSourceEdits.val.len == 0:
    inspector.conflicts.val = @[]

proc clearSourceEditJournal*(inspector: InspectorVM) =
  inspector.pendingSourceEdits.val = @[]
  inspector.sourcePreviews.val = @[]
  inspector.conflicts.val = @[]
  inspector.editDiagnostics.val = @[]

func sourceJournalOwnershipDiagnostics(plans: seq[SourceEditPlan]): seq[
    PropertyEditDiagnostic] =
  for plan in plans:
    if plan.scope == pesUnspecified:
      result.add PropertyEditDiagnostic(kind: pedSchemaViolation,
        message: "Pending source edit must use an explicit ownership scope.",
        file: plan.file, line: plan.line, property: plan.property)
    if plan.schemaKey.len == 0 and plan.conflictKey.len == 0 and
        plan.tokenName.len == 0 and plan.variantKey.len == 0:
      result.add PropertyEditDiagnostic(kind: pedSchemaViolation,
        message: "Pending source edit is missing a stable source owner key.",
        file: plan.file, line: plan.line, property: plan.property)

proc sourceJournalOwnershipDiagnostics*(inspector: InspectorVM): seq[
    PropertyEditDiagnostic] =
  sourceJournalOwnershipDiagnostics(inspector.pendingSourceEdits.val)

proc selectElementById*(inspector: InspectorVM; id: string;
    origin = soExternal): bool {.discardable.} =
  if id.len == 0:
    return false
  for row in inspector.layers.val:
    if row.id == id:
      inspector.selectedElement.val = inspector.elementFromRow(row)
      inspector.editDiagnostics.val = @[]
      inspector.noteBreadcrumbSelection(inspector.selectedElement.val, origin)
      inspector.refreshLayerFlags()
      return true
  false

proc setLayerSearch*(inspector: InspectorVM; query: string) =
  inspector.layerSearch.val = query

proc toggleLayerExpanded*(inspector: InspectorVM; id: string) =
  if id.len == 0:
    return
  var shouldExpand = true
  var rows = inspector.layers.val
  for i in 0 ..< rows.len:
    if rows[i].id == id:
      shouldExpand = not rows[i].expanded
      rows[i].expanded = shouldExpand
      break
  var next = inspector.expandedLayerIds.val
  if not shouldExpand:
    next = next.filterIt(it != id)
  elif id notin next:
    next.add id
  inspector.expandedLayerIds.val = next
  inspector.layers.val = rows.withLayerSelection(
    inspector.selectedElement.val.fallbackElementId(),
    inspector.hoveredElementId.val, inspector.expandedLayerIds.val)

proc setLayerHover*(inspector: InspectorVM; id: string) =
  inspector.hoveredElementId.val = id
  inspector.refreshLayerFlags()

proc selectParentElement*(inspector: InspectorVM): bool {.discardable.} =
  let id = inspector.selectedElement.val.fallbackElementId()
  let index = inspector.layers.val.rowIndex(id)
  if index < 0:
    return false
  let parent = inspector.layers.val.parentRow(inspector.layers.val[index])
  if parent.id.len == 0:
    return false
  inspector.selectElementById(parent.id)

proc selectFirstChildElement*(inspector: InspectorVM): bool {.discardable.} =
  let id = inspector.selectedElement.val.fallbackElementId()
  for row in inspector.layers.val:
    if row.parentId == id:
      return inspector.selectElementById(row.id)
  false

proc selectNextElement*(inspector: InspectorVM): bool {.discardable.} =
  let rows = inspector.filteredLayers.val
  if rows.len == 0:
    return false
  let id = inspector.selectedElement.val.fallbackElementId()
  let index = rows.rowIndex(id)
  if index < 0:
    return inspector.selectElementById(rows[0].id)
  inspector.selectElementById(rows[min(rows.high, index + 1)].id)

proc selectPreviousElement*(inspector: InspectorVM): bool {.discardable.} =
  let rows = inspector.filteredLayers.val
  if rows.len == 0:
    return false
  let id = inspector.selectedElement.val.fallbackElementId()
  let index = rows.rowIndex(id)
  if index < 0:
    return inspector.selectElementById(rows[rows.high].id)
  inspector.selectElementById(rows[max(0, index - 1)].id)

const shorthandSideProperties = [
  ("border-radius", ["border-top-left-radius", "border-top-right-radius",
    "border-bottom-right-radius", "border-bottom-left-radius"]),
  ("padding", ["padding-top", "padding-right", "padding-bottom",
    "padding-left"]),
  # The box model's `Margin, all sides` field commits the margin shorthand
  # (editor spec "Specialized Editors": "Visual box model"); its side fields
  # follow it as the padding sides follow `padding`.
  ("margin", ["margin-top", "margin-right", "margin-bottom", "margin-left"])]

func shorthandSideValues*(value: string): seq[string] =
  ## The four side values of a simple 1-4 value shorthand, in CSS clockwise
  ## order, or nothing when the value is not that simple (an elliptical
  ## radius with `/`, a function such as `var()` or `calc()`, a keyword list).
  let text = value.strip()
  if text.len == 0 or '/' in text or '(' in text:
    return
  let parts = text.splitWhitespace()
  case parts.len
  of 1: @[parts[0], parts[0], parts[0], parts[0]]
  of 2: @[parts[0], parts[1], parts[0], parts[1]]
  of 3: @[parts[0], parts[1], parts[2], parts[1]]
  of 4: parts
  else: @[]

func cssTopLevelTokens(text: string): seq[string] =
  ## ``text`` split at whitespace outside parentheses.
  var depth = 0
  var token = ""
  for c in text:
    if c == '(': inc depth
    elif c == ')' and depth > 0: dec depth
    if c in Whitespace and depth == 0:
      if token.len > 0: result.add token
      token = ""
    else:
      token.add c
  if token.len > 0: result.add token

const substitutionFunctions = ["var(", "env(", "attr(", "token("]

func shorthandSidesAsWritten*(value: string): seq[string] =
  ## The four side values of a shorthand, each as written, in CSS clockwise
  ## order, or nothing when which side gets what cannot be read from the
  ## text. Beyond `shorthandSideValues` it takes a single value of any form
  ## -- `var(--space)`, `calc(1rem + 2px)` -- as every side's, and a 2-4
  ## value list whose values are functions other than a substitution
  ## (`var()` and the like may stand for several values, so their
  ## positions are not known). An elliptical radius (`/`)
  ## is not read.
  let text = value.strip()
  if text.len == 0 or '/' in text:
    return
  let parts = cssTopLevelTokens(text)
  if parts.len > 1:
    for part in parts:
      for function in substitutionFunctions:
        if function in part.toLowerAscii(): return
  case parts.len
  of 1: @[parts[0], parts[0], parts[0], parts[0]]
  of 2: @[parts[0], parts[1], parts[0], parts[1]]
  of 3: @[parts[0], parts[1], parts[2], parts[1]]
  of 4: parts
  else: @[]

func withShorthandSides(element: ElementRef; property,
    value: string): ElementRef =
  ## ``element`` with the captured sides of a simple shorthand following an
  ## edit of that shorthand (editor spec "Native project source capabilities":
  ## simple padding and corner-radius shorthands expose their individual
  ## sides).
  ##
  ## The side rows read the element's side properties, captured off the
  ## rendered DOM; the shorthand row read the edit. After Corner radius 12 the
  ## row said 12 and the preview showed 12px on every corner, while TL/TR/BR/
  ## BL still said 0 -- before and after the write.
  ##
  ## A side follows unless it is its own source declaration, which this edit
  ## did not change: a native catalog states which declaration decides each
  ## side (`sourceOwner`); without that, an authored side is taken to be its
  ## own. A side whose owner is the shorthand follows, authored value
  ## included, so the box model does not show the previous part until the
  ## catalog is published again. A value that is a single variable or
  ## function applies to every side, as written (`shorthandSidesAsWritten`).
  result = element
  for (shorthand, sides) in shorthandSideProperties:
    if property != shorthand:
      continue
    let values = shorthandSidesAsWritten(value)
    if values.len != 4:
      return
    for i, side in sides:
      for prop in result.properties.mitems:
        if prop.name != side: continue
        # Without the catalog's statement, an authored side is its own
        # declaration -- but not one the capture merely read for display
        # (`authoredFromCapture`): "without either, every side follows".
        let follows =
          if prop.sourceOwner.len > 0: prop.sourceOwner == shorthand
          else: prop.authoredValue.len == 0 or prop.authoredFromCapture
        if follows:
          prop.value = values[i]
          if prop.authoredValue.len > 0: prop.authoredValue = values[i]
    return

func shorthandGroup(property: string): tuple[found: bool; shorthand: string;
    sides: seq[string]] =
  ## The simple shorthand ``property`` is, or is a side of, with its sides.
  for (shorthand, sides) in shorthandSideProperties:
    if property == shorthand or property in sides:
      return (true, shorthand, @sides)

func shorthandOverriddenReason*(shorthand: string; sides: seq[string];
    rule: string): string =
  ## Why an edit of ``shorthand`` would change nothing that renders: each of
  ## ``sides`` is decided by its own declaration in the same rule, declared
  ## after the shorthand or `!important` over it. ``rule`` names the rule
  ## when the writer does ("" otherwise).
  var named: seq[string] = @[]
  for side in sides: named.add "`" & side & "`"
  let listed =
    if named.len <= 1: named.join("")
    else: named[0 ..< named.len - 1].join(", ") & " and " & named[^1]
  let where = if rule.len > 0: " in `" & rule & "`" else: " in its rule"
  "The " & listed & " declarations" & where & " override `" & shorthand &
    "`, so this edit would not change it."

func nativeShorthandOverridden*(element: ElementRef;
    property: string): string =
  ## In a native source project, whose catalog states which declaration
  ## decides each side in its rule (`PropertyInfo.sourceOwner`): the reason
  ## an edit of the simple shorthand ``property`` would move no side -- every
  ## side is decided by its own declaration -- or "". A side the catalog
  ## says nothing about follows the shorthand ("Visual box model": without
  ## either, every side follows the shorthand).
  let group = shorthandGroup(property)
  if not group.found or property != group.shorthand: return ""
  # The shorthand must itself be a declaration of the rule: sides that are
  # their own owners because nothing else is declared would follow a
  # shorthand added after them.
  var declared = false
  for prop in element.properties:
    if prop.name == property and prop.sourceOwner == property: declared = true
  if not declared: return ""
  var own: seq[string] = @[]
  for side in group.sides:
    for prop in element.properties:
      if prop.name == side and prop.sourceOwner == side:
        own.add side
  if own.len == group.sides.len:
    return shorthandOverriddenReason(property, own, "")

const UnknownSide* = "?"

func ruleSideWinner*(declarations: seq[WorkspaceRuleDeclaration];
    shorthand, side: string): int =
  ## The index of the declaration that decides ``side`` within one rule (an
  ## `!important` declaration over a normal one, among equals the later
  ## one), or -1 when the rule declares neither the side nor its shorthand.
  result = -1
  for j, declaration in declarations:
    if declaration.property != side and declaration.property != shorthand:
      continue
    if result < 0 or declaration.important or
        not declarations[result].important:
      result = j

func renderedRuleSides*(declarations: seq[WorkspaceRuleDeclaration];
    shorthand: string; sides: openArray[string]): tuple[ok: bool;
      values: seq[string]] =
  ## What one rule renders for each side of ``shorthand``: the CSS cascade
  ## within one declaration block -- an `!important` declaration over a
  ## normal one, and among equals the later one
  ## (https://www.w3.org/TR/css-cascade-4/#cascade-sort) -- with the winning
  ## shorthand expanded to that side. A value carries ` !important` when its
  ## declaration did. "" for a side the rule declares nothing for, and
  ## `UnknownSide` for one a winning shorthand gives a value its text does not
  ## say (`shorthandSidesAsWritten`: a multi-value list with `var()`, an
  ## elliptical radius) -- per side, so the other sides are still read.
  result.ok = true
  result.values = newSeq[string](sides.len)
  for i, side in sides:
    let winner = ruleSideWinner(declarations, shorthand, side)
    if winner < 0:
      continue
    let declaration = declarations[winner]
    let priority = if declaration.important: " !important" else: ""
    if declaration.property == side:
      result.values[i] = declaration.value.strip() & priority
    else:
      let parts = shorthandSidesAsWritten(declaration.value)
      result.values[i] =
        if parts.len != 4: UnknownSide else: parts[i] & priority

func withoutPriority(value: string): string =
  splitCssPriority(value).value

func sameRenderedValue(captured, declared: string): bool =
  ## Whether a captured side value can be the value ``declared`` gives it,
  ## for a capture that does not say which rule decides the side
  ## (`decidingRule`). Equal text agrees, two different pixel lengths do not;
  ## anything else (another unit, a keyword) is taken to agree.
  let a = captured.strip().toLowerAscii()
  let b = declared.withoutPriority().toLowerAscii()
  if a == b: return true
  proc px(text: string): (bool, float) =
    var number = text
    if number.endsWith("px"): number = number[0 ..< number.len - 2]
    elif number != "0": return (false, 0.0)
    try: (true, parseFloat(number))
    except ValueError: (false, 0.0)
  let (aPx, aValue) = px(a)
  let (bPx, bValue) = px(b)
  not (aPx and bPx) or abs(aValue - bValue) < 1e-9

func slotPropertyIndex(element: ElementRef; plan: SourceEditPlan): int =
  ## The index of ``element``'s property that shows the declaration
  ## ``plan`` writes, or -1. A responsive override is never the
  ## element's property: the row shows the base declaration.
  result = -1
  if plan.property.len == 0 or plan.breakpointCondition.len > 0:
    return
  for i, prop in element.properties:
    if prop.name != plan.property:
      continue
    let variantSuffix =
      if prop.variantKey.len > 0: ":" & prop.variantKey else: ""
    let own = SourceEditPlan(file: prop.sourceFile, line: prop.sourceLine,
      property: prop.name, schemaKey: prop.schemaKey,
      sourceScope: plan.sourceScope,
      conflictKey: prop.sourceFile & ":" & $prop.sourceLine & ":" &
        prop.name & variantSuffix)
    if own.sameSourceJournalSlot(plan):
      return i
    # A shared scope's plan is keyed by the scope's declaration, not the
    # row's (`sharedScopePlan`); the row is that declaration's when it names
    # the same schema entry, or sits at the same source location.
    if plan.sourceScope != sskLocalInstance and
        ((plan.schemaKey.len > 0 and prop.schemaKey == plan.schemaKey) or
         (plan.file.len > 0 and prop.sourceFile == plan.file and
          plan.line > 0 and prop.sourceLine == plan.line)):
      return i

func slotValue(element: ElementRef; plan: SourceEditPlan): string =
  let index = element.slotPropertyIndex(plan)
  if index >= 0: element.properties[index].value else: plan.newValue

func slotValueOr(element: ElementRef; plan: SourceEditPlan;
    fallback: string): string =
  let index = element.slotPropertyIndex(plan)
  if index >= 0: element.properties[index].value else: fallback

func reboundOver(plan: SourceEditPlan; under: string): SourceEditPlan =
  ## A superseded edit's plan, applied again over ``under``: the value the
  ## file holds for its declaration at that moment.
  ##
  ## A superseded plan's expectation is not fixed when it is superseded.
  ## One change can supersede two pending edits of a declaration, and each
  ## is applied again later over whatever is then current: the change's
  ## value, or the lower edit's once that one is applied again. Each is
  ## checked against the value beneath it in history order, so the writes
  ## are those of separate writes in that order.
  result = plan
  result.oldValue = under
  if result.expectedOldValue.len > 0:
    result.expectedOldValue = under

func withSlotFrom(element: ElementRef; plan: SourceEditPlan;
    source: ElementRef): ElementRef =
  ## ``element`` with the declaration ``plan`` writes -- and, for a simple
  ## shorthand, each of its sides -- as ``source`` shows them. Two snapshots
  ## of one element differ there and nowhere else when they differ only by
  ## an edit of that declaration.
  result = element
  let index = element.slotPropertyIndex(plan)
  let theirsAt = source.slotPropertyIndex(plan)
  if index < 0 or theirsAt < 0:
    return
  result.properties[index] = source.properties[theirsAt]
  let group = shorthandGroup(plan.property)
  if not group.found:
    return
  for side in group.sides:
    for theirs in source.properties:
      if theirs.name != side: continue
      for mine in result.properties.mitems:
        if mine.name == side:
          mine = theirs

func sameElementAs(a, b: ElementRef): bool =
  a.fallbackElementId.len > 0 and a.fallbackElementId == b.fallbackElementId

func withSlotValue(element: ElementRef; plan: SourceEditPlan;
    value: string): ElementRef =
  ## ``element`` showing ``value`` for the declaration ``plan`` writes, its
  ## shorthand sides following as after an edit (`withShorthandSides`).
  result = element
  let index = element.slotPropertyIndex(plan)
  if index < 0:
    return
  result.properties[index].value = value
  result = result.withShorthandSides(plan.property, value)

type PreparedPropertyEdit* = object
  outcome*: PropertyEditResult
  transaction*: CSSPropertyEditTransaction

func designTokenUndefined(schema: DesignSystemSchema;
    foundationTokens: seq[FoundationTokenEntry]; key: string): bool =
  ## Whether the project defines design tokens -- token nodes of its design
  ## schema or foundation tokens -- and none of them is ``key`` (compared as
  ## `sameTokenKey` does, ignoring case). A project that defines no tokens
  ## says nothing about which keys exist, so no key is undefined in it.
  let wanted = key.toLowerAscii()
  var definesTokens = foundationTokens.len > 0
  for token in foundationTokens:
    if token.key.toLowerAscii() == wanted: return false
  for node in schema.nodes:
    if node.kind in {dsnFoundation, dsnSemanticToken, dsnComponentToken}:
      definesTokens = true
      if node.key.toLowerAscii() == wanted: return false
  definesTokens

func unknownDesignTokenDiagnostics(schema: DesignSystemSchema;
    foundationTokens: seq[FoundationTokenEntry]; prop: PropertyInfo;
    normalized: CSSPropertyValue): seq[PropertyEditDiagnostic] =
  ## A design-schema token spelling (`token(key)`, `$key`) names a token the
  ## project defines (`designTokenUndefined`); one it does not define is
  ## refused with the reason. A `var(--name)` is never refused for its name:
  ## a custom property needs no declaration (CSS Variables 1 §3; an
  ## undefined one is invalid at computed-value time, where its fallback
  ## applies).
  if normalized.kind != cvkTokenReference or
      not designTokenSpelling(normalized.raw):
    return
  if designTokenUndefined(schema, foundationTokens, normalized.tokenName):
    result.add cssDiagnostic(pedInvalidTokenReference, prop,
      "Unknown design token '" & normalized.tokenName & "'.")

proc preparePropertyEdit*(inspector: InspectorVM;
    request: PropertyEditRequest): PreparedPropertyEdit =
  ## Validate and plan without changing selection, journal or history. Native
  ## asynchronous writes use this same plan and publish it only after their ACK.
  var outcome: PropertyEditResult
  var normalizedRequest = request
  normalizedRequest.newValue = normalizePrimitiveInputValue(
    request.property, request.newValue)
  let element = inspector.selectedElement.val
  if element.tag.len == 0:
    outcome = withStatus(pesRejected, @[
      diagnostic(pedMissingSelection, element, normalizedRequest.property,
        "Select an element before editing inspector properties.")
    ])
    return PreparedPropertyEdit(outcome: outcome)

  var propIndex = -1
  var prop = PropertyInfo()
  for i, candidate in element.properties:
    if candidate.name == normalizedRequest.property:
      propIndex = i
      prop = candidate
      break

  if propIndex < 0:
    if normalizedRequest.newValue.strip.len == 0 or element.sourceFile.len == 0:
      outcome = withStatus(pesRejected, @[
        diagnostic(pedUnknownProperty, element, normalizedRequest.property,
          "Can't change this setting on this element.")
      ])
      return PreparedPropertyEdit(outcome: outcome)
    prop = PropertyInfo(
      name: normalizedRequest.property,
      value: "",
      origin: poInherited,
      originDetail: "property-addition",
      sourceFile: element.sourceFile,
      sourceLine: element.sourceLine,
      directStyleAllowed: true)

  var diagnostics: seq[PropertyEditDiagnostic] = @[]
  if prop.isShared and normalizedRequest.scope == pesUnspecified:
    diagnostics.add diagnostic(pedSharedScopeRequired, prop,
      "Shared properties require an explicit local or shared scope.")
    outcome = withStatus(pesNeedsScope, diagnostics)
    return PreparedPropertyEdit(outcome: outcome)

  if prop.origin == poSetStyle and not prop.directStyleAllowed:
    diagnostics.add diagnostic(pedUnsupportedDirectStyle, prop,
      "Direct setStyle origins are review-only; move the style into classes or tokens before editing.")

  if (request.kind == pekCss or request.kind == pekLayout) and
      prop.sourceFile.isViewModelSource:
    diagnostics.add diagnostic(pedViewModelBoundary, prop,
      "CSS and layout edits cannot be applied from ViewModel-owned source.")

  if prop.isTokenDrift(normalizedRequest.newValue) and not
      (prop.nativeSourceToken and normalizedRequest.scope == pesShared):
    diagnostics.add diagnostic(pedTokenDrift, prop,
      "Theme-token properties must stay on token values instead of literal colors.")

  if prop.isEmptyA11yEdit(normalizedRequest.newValue):
    diagnostics.add diagnostic(pedAccessibility, prop,
      "Accessibility text properties cannot be blank.")

  let normalized = parseCssPropertyValue(prop.name, normalizedRequest.newValue)
  diagnostics.add prop.validateCssPropertyValue(normalizedRequest, normalized)
  diagnostics.add unknownDesignTokenDiagnostics(inspector.designSystemSchema.val,
    inspector.availableVariables.val, prop, normalized)

  if diagnostics.len > 0:
    outcome = withStatus(pesRejected, diagnostics)
    return PreparedPropertyEdit(outcome: outcome)

  var updated = element
  if propIndex >= 0:
    updated.properties[propIndex].value = normalized.canonical
    # An authored value shown for the row is the edit's text now
    # (`withSourceAuthoredValues`), until the next capture reads it again.
    if updated.properties[propIndex].authoredValue.len > 0:
      updated.properties[propIndex].authoredValue = normalized.canonical
  else:
    var added = prop
    added.value = normalized.canonical
    updated.properties.add added
  updated = updated.withShorthandSides(prop.name, normalized.canonical)
  let sourceChoices = sourceScopeChoices(inspector.designSystemSchema.val,
    element, prop)
  let record = prop.editRecord(normalizedRequest, sourceChoices)
  let plan = prop.sourcePlan(normalizedRequest, sourceChoices)
  PreparedPropertyEdit(outcome: PropertyEditResult(status: pesAccepted,
    record: record, sourceEdit: plan), transaction: CSSPropertyEditTransaction(
      record: record, sourceEdit: plan, beforeElement: element, afterElement: updated))

proc acceptPreparedPropertyEdit*(inspector: InspectorVM; prepared: PreparedPropertyEdit;
    saved = false; applySelection = true) =
  if prepared.outcome.status != pesAccepted: return
  var transaction = prepared.transaction
  # Stamped first: the entry's identity decides which pending plan, if any,
  # its plan replaces and so inherits an expectation from (see
  # `replacesJournaledPlan`).
  inspector.stampHistoryEntry(transaction.sourceEdit)
  if not saved:
    inspector.inheritUnwrittenExpectation(transaction.sourceEdit)
  # A completed source write belongs to its captured element. Changing selection
  # while a build runs must not write the result into the new element's controls.
  if applySelection and inspector.selectedElement.val.fallbackElementId() == transaction.beforeElement.fallbackElementId():
    inspector.selectedElement.val = transaction.afterElement
  inspector.editDiagnostics.val = @[]
  if not saved: inspector.journalSourceEdit(transaction.sourceEdit)
  var confirmed = transaction
  confirmed.saved = saved
  inspector.undoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[CSSPropertyEditTransaction] =
    result = prev
    result.add confirmed
  inspector.redoStack.val = @[]

proc editProperty*(inspector: InspectorVM;
    request: PropertyEditRequest): PropertyEditResult {.discardable.} =
  let prepared = inspector.preparePropertyEdit(request)
  result = prepared.outcome
  if result.status == pesAccepted:
    inspector.acceptPreparedPropertyEdit(prepared)
  else:
    inspector.editDiagnostics.val = result.diagnostics

func workspacePlanKeys(plan: SourceEditPlan): seq[string] =
  if plan.schemaKey.len > 0:
    result.add plan.schemaKey
    result.add "schema:" & plan.schemaKey
  if plan.tokenName.len > 0:
    result.add plan.tokenName
    result.add "token:" & plan.tokenName
  if plan.variantKey.len > 0:
    result.add plan.variantKey
    result.add "variant:" & plan.variantKey
  if plan.conflictKey.len > 0:
    result.add plan.conflictKey
    result.add "source:" & plan.conflictKey
  if plan.originDetail.len > 0:
    result.add plan.originDetail

func resolveWorkspaceSchema(adapter: WorkspaceEditAdapter;
    plan: SourceEditPlan): tuple[ok: bool, entry: WorkspaceEditableSchemaEntry,
                                 entryOwnsFile: bool] =
  ## `entryOwnsFile` says the ENTRY's file is authoritative and the plan's is
  ## not to be checked against it -- which is true exactly when the match was
  ## made despite the plan naming a different file, or none.
  if adapter.isNil:
    return
  let keys = workspacePlanKeys(plan)
  for key in keys:
    for entry in adapter.schema:
      if entry.key == key:
        return (true, entry, false)
  # Exact file match first: a plan that names a file the schema owns is
  # unambiguous and keeps its old behaviour.
  for entry in adapter.schema:
    if entry.file == plan.file and
        (entry.property == plan.property or entry.property.len == 0):
      return (true, entry, false)

  # Then a plan that names NO file. Provenance records which class or token
  # set a value; which file that lives in is what the schema is here to
  # answer, and requiring the plan to already know made the schema useful
  # only for edits that did not need it.
  #
  # Then a plan whose file is the ELEMENT's rather than the value's. A
  # property captured off the rendered DOM carries the element's source
  # location because the capture has no other to offer -- `font-size` on a
  # `span.tagline-clause` is set by a CSS rule while the span is in
  # `home.nim`. Matching that path against the stylesheet's and refusing is
  # true of the path and false of the edit, and it answered a design system's
  # commonest edit with "No project schema or source map entry can safely
  # represent this edit".
  #
  # Both fall back only to an entry with an EMPTY property -- a project
  # saying "this file owns whatever you send me". A schema that names its
  # properties individually keeps refusing, which is the stricter contract
  # and still available.
  let capturedOnly = plan.originDetail.capturedWithoutProvenance
  if plan.file.len == 0 or capturedOnly:
    for entry in adapter.schema:
      if entry.property.len == 0:
        return (true, entry, true)

const UnrepresentableSourceEditMessage =
  "No project schema or source map entry can safely represent this edit."

proc sourcePlanAdmissionRefusal(editor: EditorVM;
    plan: SourceEditPlan): string =
  ## Why the project's writer can never write ``plan``, or "" when it can.
  ##
  ## The automatic write resolves every plan against the adapter's schema
  ## before reading a file (`applyWorkspaceFileEdits`). That answer depends on
  ## the plan and the schema only, so it is already known when the user
  ## commits. Asked only at the write, the edit was previewed, journaled and
  ## put in history first, and then refused by a status-bar alert while the
  ## preview kept showing it. Editor spec "Saving": an edit no rule owns is
  ## refused at the commit.
  ##
  ## No adapter means nothing to ask: such an edit is reported as staged but
  ## unwritable where it was made. The native asynchronous source project owns
  ## its own admission (`inspectorSourceCommit`).
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or editor.hasAsyncSourceProject:
    return ""
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if not resolved.ok:
    return UnrepresentableSourceEditMessage
  if not resolved.entryOwnsFile and resolved.entry.file.len > 0 and
      plan.file.len > 0 and resolved.entry.file != plan.file:
    return "The source plan file does not match the resolved project " &
      "schema file."
  # An empty value is planned as a removal (`cssSourcePlanKind`), and Reset
  # commits exactly that. Each schema entry states whether its writer can
  # remove the declaration it owns; one that cannot would otherwise be handed
  # a removal and leave an empty declaration behind.
  # A responsive override goes inside a breakpoint's `@media` block. Only a
  # writer that states it writes there is handed one; any other would write
  # it into the base rule, changing every width (editor spec "Saving": an
  # edit no rule owns is refused at the commit).
  if plan.breakpointCondition.len > 0 and not resolved.entry.breakpointOverrides:
    let file =
      if resolved.entry.file.len > 0: resolved.entry.file else: plan.file
    return "This project's source writer cannot write a " & plan.property &
      " override inside " & plan.breakpointCondition & " in " & file & "."
  if plan.planKind == cspPropertyRemoval and not resolved.entry.removable:
    let file =
      if resolved.entry.file.len > 0: resolved.entry.file else: plan.file
    # Named as what would be removed: a token entry's removal is the
    # removal of the token's definition, not of the declaration that uses it.
    if resolved.entry.kind == wskToken and resolved.entry.property.startsWith("--"):
      return "This project's source writer cannot remove the " &
        resolved.entry.property & " token from " & file & "."
    return "This project's source writer cannot remove the " & plan.property &
      " declaration from " & file & "."
  ""

proc removalWriteRefusal(editor: EditorVM; plan: SourceEditPlan): string
proc withRecordedPriority(editor: EditorVM;
    plan: SourceEditPlan): SourceEditPlan
proc withRuleOrderedSides(editor: EditorVM;
    transaction: var CSSPropertyEditTransaction): string
proc settleRuleSides(adapter: WorkspaceEditAdapter;
    beforeContent, afterContent: string;
    schema: WorkspaceEditableSchemaEntry;
    transaction: var CSSPropertyEditTransaction): string

func onDiskExpectation(pending: seq[SourceEditPlan];
    plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` expecting what the source holds before the pending edits of its
  ## entry are written. Each pending plan of an entry is written in journal
  ## order and expects the value the one before it writes; a new plan that
  ## expects the last one's value therefore expects, of the source as it is
  ## now, what the first one expects. Anything else is left as it is.
  ##
  ## A pending undo or redo of a written edit (`restoreWrite`) is part of the
  ## chain: it puts back the value it restores (its ``newValue``) over the
  ## value that write left, which is what the source holds now (its
  ## ``oldValue``; it verifies its lines, not a value, so it expects none).
  result = plan
  if plan.expectedOldValue.len == 0 or plan.schemaKey.len == 0: return
  var first = -1
  var last = -1
  for i, existing in pending:
    if existing.schemaKey == plan.schemaKey and
        existing.breakpointCondition == plan.breakpointCondition:
      if first < 0: first = i
      last = i
  if last >= 0 and pending[last].newValue.strip() == plan.expectedOldValue.strip():
    let head = pending[first]
    result.expectedOldValue =
      if head.restoreWrite.recorded and head.expectedOldValue.len == 0:
        head.oldValue
      else:
        head.expectedOldValue

proc writerEditRefusal(editor: EditorVM; plan: SourceEditPlan): string =
  ## The project writer's statement against changing ``plan``'s declaration
  ## for its entry alone (`WorkspaceEditAdapter.editRefusal`), or "". Part
  ## of the commit-time check only: callers that track signals use
  ## `sourcePlanAdmissionRefusal`.
  ##
  ## The writer answers from the source as it is now, so the plan it is asked
  ## about expects what the source holds now (`onDiskExpectation`), not the
  ## value an earlier, still unwritten edit of the same entry left in the
  ## model.
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.editRefusal.isNil or editor.hasAsyncSourceProject:
    return
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if not resolved.ok: return
  adapter.editRefusal(
    editor.inspector.pendingSourceEdits.val.onDiskExpectation(plan),
    resolved.entry)

func capitalizeFirst(text: string): string =
  result = text
  if result.len > 0: result[0] = result[0].toUpperAscii()

const cascadePlaceMark = " @in "
  ## Separates a rule's name from where it is in a decider the preview's
  ## cascade resolver names (`PropertyInfo.cascadeDecider`): a rule whose
  ## name another rule carries, or a shadow tree's rule.

func cascadeDeciderRule*(name: string): string =
  ## The rule name of a decider the resolver names, without its place.
  let at = name.rfind(cascadePlaceMark)
  if at < 0 or name.startsWith("@animation"): name else: name[0 ..< at]

func cascadeDeciderPhrase*(name: string): string =
  ## A declaration the preview's cascade resolver names as deciding a
  ## property (`PropertyInfo.cascadeDecider`), as a message names it: the
  ## inline style, an animation, or the rule in backticks, followed by
  ## where it is when the resolver says (`name @in place`).
  if name == "style": "the element's inline style"
  elif name == "@animation": "a script animation"
  elif name.startsWith("@animation "):
    "the CSS animation `" & name["@animation ".len .. ^1] & "`"
  else:
    let at = name.rfind(cascadePlaceMark)
    if at < 0: "`" & name & "`"
    else: "`" & name[0 ..< at] & "` (" & name[at + cascadePlaceMark.len .. ^1] & ")"

proc decidedElsewhereRefusal(editor: EditorVM; plan: SourceEditPlan): string =
  ## Why a value edit would change nothing the selected element renders, or
  ## "": the writer writes it into a rule (`WorkspaceEditAdapter.editRule`)
  ## that another declaration outranks for the selected element, before the
  ## edit and after it (editor spec "Saving": an edit changes the one
  ## declaration that owns the property for the selected element). Written,
  ## a shared class rule would change only the other elements that use it,
  ## and the user would see an accepted edit with no effect, so it is
  ## refused at the act, naming the deciding rule. Any scope whose plan the
  ## writer puts in a named rule is asked: the editor example's writer puts
  ## a local edit of a class-mapped property in the class rule too.
  ##
  ## Which declaration decides the property, and where a normal declaration
  ## would outrank it, is the preview's cascade, measured when the selection
  ## was captured by the resolver its edits use (`PropertyInfo.
  ## cascadeDecider`, `cascadeHomes`). The edit keeps the declaration's
  ## priority and inserts a missing one as a normal declaration
  ## (`css_patch.cssValueEdit`), so the written rule decides after the edit
  ## exactly when it decides now or is one of those homes. A rule the
  ## capture knows twice by that name (the same selector in two style
  ## sheets) is judged only on a stated answer, which tells the two apart:
  ## where an edit of one would decide and of the other would not
  ## (`cascadeUnsure`), the edit is refused because the preview cannot tell
  ## which one it writes. The rule of the name that declares the property is
  ## taken for the writer's only where the writer says its rule declares it
  ## (`editRuleDeclares`); otherwise every rule of the name counts
  ## (`cascadeHomesAny`), and, where the writer does not say, an answer
  ## either way that cannot tell refuses the edit. Nothing is refused when either side cannot say:
  ## no writer statement, a rule the capture does not know by that name, an
  ## unsound or unmeasured answer, or a deciding rule under a condition the
  ## written rule does not share (`@media (max-width: 640px)`) -- there the
  ## edit still changes what renders wherever that condition does not hold. A removal
  ## is not refused (a declaration nothing renders can be removed), nor a
  ## responsive override (its own `@media` rule), nor a native project's
  ## edit (its catalog offers only a rule that owns the property). Reads no
  ## file.
  if plan.planKind == cspPropertyRemoval or
      plan.breakpointCondition.len > 0 or editor.hasAsyncSourceProject:
    return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.editRule.isNil: return
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if not resolved.ok: return
  let rule = adapter.editRule(plan, resolved.entry)
  if rule.len == 0: return
  # More than one matching rule carries the writer's name (the same selector
  # in two style sheets): only a stated answer, which tells such rules
  # apart (`cascadeUnsure`), can say whether the edit changes what renders.
  let matched = editor.inspector.selectedElement.inPlace.matchedRules.count(rule)
  if matched == 0: return
  # A token-scope edit of a row writes the token, not ``rule``: ``rule`` is
  # the element's rule whose `var()` carries the token (`editRule`), and it
  # keeps its declaration as it is. So it decides after the edit exactly
  # when it decides now: there is no home to insert into, and a deciding
  # rule under another condition decides at the preview's conditions, which
  # is what the user sees the edit against.
  let tokenScope = plan.sourceScope in {sskComponentToken, sskSemanticToken,
    sskGlobalPrimitiveToken}
  for prop in editor.inspector.selectedElement.inPlace.properties:
    if prop.name != plan.property: continue
    if matched != 1 and not prop.cascadeStated: return
    let decider = prop.cascadeDecider
    let others =
      if tokenScope:
        "changing the token would not change what this element renders; " &
          "it would change only the token's other uses."
      else:
        "changing it in `" & rule & "` would not change what this element " &
          "renders; it would change only the other elements that use `" &
          rule & "`."
    if prop.cascadeStated:
      # Which of the resolver's answers holds for the writer's rule: where
      # the writer says its rule declares the property, the rule of its
      # name that declares it is the writer's (`cascadeHomes`,
      # `cascadeUnsure`, `cascadeDeciders`); where it says its rule does not,
      # every rule of the name counts (`cascadeHomesAny`, ...); where it does
      # not say, both: the edit is admitted only where an edit of every rule
      # of the name decides, and the preview cannot tell where either answer
      # cannot (review F6).
      let statement =
        if adapter.editRuleDeclares.isNil: wrdUnknown
        else: adapter.editRuleDeclares(plan, resolved.entry)
      let everyRule = prop.cascadeAnyStated and statement != wrdDeclares
      let homes = if everyRule: prop.cascadeHomesAny else: prop.cascadeHomes
      let deciders = if everyRule: prop.cascadeDecidersAny else: prop.cascadeDeciders
      var unsureNames = if everyRule: prop.cascadeUnsureAny else: prop.cascadeUnsure
      if everyRule and statement == wrdUnknown:
        for name in prop.cascadeUnsure:
          if name notin unsureNames: unsureNames.add name
      # The resolver's whole answer (`cascadeStated`): the rules whose edit
      # decides one of the property's longhands at rest (`cascadeHomes`),
      # or, for a token, the rules that decide one now (`cascadeDeciders`):
      # the token's `var()` in ``rule`` renders only where ``rule`` does.
      if prop.cascadeUndecided.len > 0:
        return "The preview cannot tell which declaration decides " &
          plan.property & " for this element (" & prop.cascadeUndecided &
          "), so " & others
      if (if tokenScope: rule in deciders
          else: rule in homes):
        return
      if deciders.len == 0: return
      if not tokenScope:
        # A deciding rule under a condition ``rule`` does not share: the
        # edit still changes what renders wherever it does not hold.
        for conditions in prop.cascadeConditions.split('\x1f'):
          if conditions.len > 0 and not rule.startsWith(conditions & " "):
            return
      # The writer names a rule the resolver cannot tell apart from another
      # that carries its name and declares the property too (or, none
      # declaring it, cannot judge): an edit of one would decide the property
      # and of another would not, or, for a token, one of them decides it
      # now. The resolver names a deciding rule with its place exactly when
      # another rule of its name declares the property (`cascadeDecider`).
      var phrases: seq[string] = @[]
      for name in deciders: phrases.add cascadeDeciderPhrase(name)
      let namedLikeRule = deciders.anyIt(
        it != rule and cascadeDeciderRule(it) == rule)
      let unsure =
        if tokenScope: namedLikeRule
        else: rule in unsureNames
      if unsure:
        return "The preview cannot tell whether changing " & plan.property &
          (if tokenScope: " through the token" else: " in `" & rule & "`") &
          " would change what this element renders: `" & rule & "` names " &
          "more than one rule that may style it and declares " &
          plan.property & ", or a rule the preview cannot judge, and it " &
          "cannot tell which one the edit writes (" &
          phrases.join(", ") & (if phrases.len == 1: " decides " else: " decide ") &
          plan.property & " for this element now)."
      if rule in deciders:
        # ``rule`` decides it, through a later declaration in it that an
        # edit of the property itself would not replace.
        let through = if prop.cascadeVia.len > 0: prop.cascadeVia
                      else: "flow-relative or `all`"
        return "`" & rule & "` decides " & plan.property & " for this " &
          "element through its later `" & through & "` declaration, so " &
          "changing " & plan.property & " in `" & rule & "` would not " &
          "change what this element renders."
      if namedLikeRule:
        # A rule of the writer's name decides it, and an edit of no rule of
        # that name would: never named as deciding "ahead of" itself.
        var listed: seq[string] = @[]
        for name in deciders:
          let at = name.rfind(cascadePlaceMark)
          listed.add(if name != rule and cascadeDeciderRule(name) == rule:
              "a rule named `" & rule & "` (" & name[at + cascadePlaceMark.len .. ^1] & ")"
            else: cascadeDeciderPhrase(name))
        return listed.join(", ").capitalizeFirst() &
          (if listed.len == 1: " decides " else: " decide ") & plan.property &
          " for this element" &
          (if prop.cascadeVia.len > 0 and phrases.len == 1:
            " through its `" & prop.cascadeVia & "` declaration" else: "") &
          ", but an edit of " & plan.property & " in no rule named `" & rule &
          "` would decide it, so changing it in `" & rule & "` would not " &
          "change what this element renders."
      var named: seq[string] = @[]
      for name in deciders: named.add cascadeDeciderPhrase(name)
      let deciding =
        if named.len == 1: named[0].capitalizeFirst() & " decides "
        else: named.join(", ").capitalizeFirst() & " decide "
      let through =
        if prop.cascadeVia.len > 0 and named.len == 1:
          " (through its `" & prop.cascadeVia & "` declaration)"
        else: ""
      return deciding & plan.property & " for this element" & through &
        " ahead of `" & rule & "`" &
        (if tokenScope: ", whose var() carries the token, so " else: ", so ") &
        others
    if decider.len == 0 or decider == rule:
      return
    if not tokenScope:
      if rule in prop.cascadeHomes:
        return
      if prop.cascadeConditions.len > 0 and
          not rule.startsWith(prop.cascadeConditions & " "):
        return
    let deciding = cascadeDeciderPhrase(decider).capitalizeFirst()
    if tokenScope:
      return deciding & " decides " & plan.property & " for this element " &
        "ahead of `" & rule & "`, whose var() carries the token, so " & others
    return deciding & " decides " & plan.property & " for this element " &
      "ahead of `" & rule & "`, so " & others

proc planWritesShared(editor: EditorVM; plan: SourceEditPlan): bool =
  ## Whether the declaration ``plan`` writes is a shared owner's: its scope
  ## or source scope says so, or the entry the writer resolves it to
  ## (`resolveWorkspaceSchema`, the entry the write hands it to) is a token,
  ## one the project's design schema states is a class or token definition,
  ## or one that states it itself (`WorkspaceEditableSchemaEntry.owner`). The
  ## entry, not the plan's own schema key: a key the schema does not know is
  ## resolved by file and property, and then the plan writes whatever that
  ## entry owns.
  ##
  ## An entry that states no owner is taken for shared where the project
  ## says its declaration is in a style rule -- it writes responsive
  ## overrides of that rule, or its writer names the rule (`editRule`) --
  ## since a rule styles whatever its selector matches. Otherwise nothing
  ## says it is shared, and the plan's own scope stands.
  if plan.scope == pesShared or plan.sourceScope in {sskSharedClass,
      sskComponentToken, sskSemanticToken, sskGlobalPrimitiveToken}:
    return true
  let adapter = editor.workspaceEditAdapter
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if not resolved.ok: return false
  let entry = resolved.entry
  if entry.kind == wskToken or entry.owner == weoShared: return true
  for node in editor.inspector.designSystemSchema.val.nodes:
    if node.key == entry.key and node.kind in {dsnClassDefinition,
        dsnFoundation, dsnSemanticToken, dsnComponentToken}:
      return true
  if entry.owner == weoElement: return false
  if entry.breakpointOverrides: return true
  if adapter.editRule.isNil: return false
  untrack(proc(): string = adapter.editRule(plan, entry)).len > 0

proc sharedOwnerRefusal(editor: EditorVM; plan: SourceEditPlan): string =
  ## Why ``plan``'s value is refused for the shared declaration it writes, or
  ## "". A row's own validation (`validateCssPropertyValue`) knows only what
  ## the row states of its value's origin (`sharedCount`), and a row read off
  ## the preview states nothing; where the edit is written is known once it
  ## is planned (`planWritesShared`). Asked of CSS declarations only, as a
  ## proposal's value is (`proposalValueRefusal`).
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or editor.hasAsyncSourceProject: return
  if not plan.property.setsDisplayContents(
      parseCssPropertyValue(plan.property, plan.newValue)): return
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if resolved.ok and resolved.entry.kind in {wskSourceMap, wskToken} and
      editor.planWritesShared(plan):
    return SharedDisplayContentsMessage

proc sourcePlanCommitRefusal(editor: EditorVM; plan: SourceEditPlan): string =
  ## Everything a commit of ``plan`` is refused for at the act: the schema
  ## admission, a value the shared declaration it writes cannot take
  ## (`sharedOwnerRefusal`), the writer's own statement, an edit of a rule
  ## another declaration overrides for the selected element
  ## (`decidedElsewhereRefusal`), and -- for a removal -- whether the write
  ## it joins can find the one declaration to remove (`removalWriteRefusal`).
  result = editor.sourcePlanAdmissionRefusal(plan)
  if result.len == 0:
    result = editor.sharedOwnerRefusal(plan)
  if result.len == 0:
    result = editor.writerEditRefusal(plan)
  if result.len == 0:
    result = editor.decidedElsewhereRefusal(plan)
  if result.len == 0:
    result = editor.removalWriteRefusal(plan)

proc editInspectorProperty*(editor: EditorVM;
    request: PropertyEditRequest): PropertyEditResult {.discardable.} =
  var prepared = editor.inspector.preparePropertyEdit(request)
  if prepared.outcome.status == pesAccepted:
    # Refused here, before the model, history or journal move, rather than
    # by the automatic write afterwards. See `sourcePlanAdmissionRefusal`.
    let plan = prepared.transaction.sourceEdit
    let refusal = editor.sourcePlanCommitRefusal(plan)
    if refusal.len > 0:
      prepared.outcome = PropertyEditResult(status: pesRejected,
        diagnostics: @[PropertyEditDiagnostic(kind: pedSchemaViolation,
          message: refusal & " Nothing was changed.", file: plan.file, line: plan.line,
          property: plan.property)])
    else:
      # Whether the declaration it expects carries an `!important` now, for
      # the write to tell a priority that appears or disappears later.
      prepared.transaction.sourceEdit =
        editor.withRecordedPriority(prepared.transaction.sourceEdit)
      prepared.outcome.sourceEdit = prepared.transaction.sourceEdit
      let overridden = editor.withRuleOrderedSides(prepared.transaction)
      if overridden.len > 0:
        prepared.outcome = PropertyEditResult(status: pesRejected,
          diagnostics: @[PropertyEditDiagnostic(kind: pedSchemaViolation,
            message: overridden & " Nothing was changed.", file: plan.file,
            line: plan.line, property: plan.property)])
      else:
        prepared.outcome.sideFollowers = prepared.transaction.sideFollowersAfter
        prepared.outcome.previewRule = prepared.transaction.previewRule
  result = prepared.outcome
  if result.status == pesAccepted:
    editor.inspector.acceptPreparedPropertyEdit(prepared)
  else:
    editor.inspector.editDiagnostics.val = result.diagnostics
  if result.status == pesAccepted:
    editor.workspaceEditStage.val = wesDirty
    editor.workspaceEditDiagnostics.val = @[]
    editor.recordEditorTiming(epbkPropertyEditPreview, 1,
      "source-plan:" & result.sourceEdit.property)
    # RS-M12: publish the accepted edit to the active launcher
    # bridge so the rendered surface reactively reflects the
    # mutation. The publisher is registered by the view layer's
    # ``BridgeBinding`` once a WebSocket attaches; ``publishApply-
    # Mutation`` is a no-op when no bridge is connected or when the
    # active backend is Web (Web renders via iframe srcdoc, not the
    # bridge). The componentPath identity comes from the canvas-
    # selected element — same string the launcher's element-tree
    # manifest emits, so the dispatch on the launcher side maps to
    # the same node.
    let element = editor.inspector.selectedElement.val
    let target = element.fallbackElementId()
    let valueLiteral = valueLiteralForString(request.newValue)
    let scopeKind =
      if request.scope == pesShared: msSharedScope
      else: msLocalScope
    if target.len > 0 and editor.streamingPreview != nil:
      editor.streamingPreview.publishApplyMutation(
        target, request.property, valueLiteral, scopeKind)
    let acceptedRecord = result.record
    editor.chat.accumulatedEdits.update proc(prev: seq[EditRecord]): seq[EditRecord] =
      result = prev
      result.add acceptedRecord
    let changedPlan = result.sourceEdit
    editor.chat.proposedEdits.update proc(prev: seq[AgentEditProposal]): seq[
        AgentEditProposal] =
      result = prev
      for proposal in result.mitems:
        if proposal.status == aepsProposed:
          for plan in proposal.sourceEdits:
            if (plan.conflictKey.len > 0 and plan.conflictKey ==
                changedPlan.conflictKey) or
                (plan.file.len > 0 and plan.file == changedPlan.file and
                plan.schemaKey == changedPlan.schemaKey):
              proposal.validity = aepvNeedsRebase
              proposal.validityDiagnostics.add AgentDiagnosticSnapshot(
                source: "manual-edit",
                severity: "warning",
                category: "proposal-rebase",
                message: "You changed something in the same place after this suggestion was made. Ask for a new one.",
                file: changedPlan.file,
                line: changedPlan.line,
                property: changedPlan.property)
              break
  elif result.diagnostics.len > 0:
    let editDiagnostics = result.diagnostics
    editor.review.violations.update proc(prev: seq[Violation]): seq[Violation] =
      result = prev
      for d in editDiagnostics:
        let category =
          case d.kind
          of pedUnsupportedDirectStyle: vcDirectStyle
          of pedViewModelBoundary: vcViewModelBoundary
          of pedTokenDrift: vcDryTokens
          of pedAccessibility: vcAccessibility
          of pedSharedScopeRequired, pedMissingSelection, pedUnknownProperty:
            vcMockCompleteness
          of pedInvalidCssValue, pedInvalidPropertyCombination,
              pedSchemaViolation, pedSourceConflict:
            vcDirectStyle
          of pedInvalidTokenReference, pedUnresolvedStyleBinding:
            vcDryTokens
        result.add Violation(
          severity: if d.kind in {pedSharedScopeRequired, pedMissingSelection,
              pedUnknownProperty}: vsWarning else: vsError,
          category: category,
          message: d.message,
          file: d.file,
          line: d.line,
          autoFixable: d.kind in {pedUnsupportedDirectStyle, pedTokenDrift,
              pedAccessibility})

proc editCssProperty*(editor: EditorVM; property, newValue: string;
    scope = pesUnspecified; origin = peoInspector): PropertyEditResult {.discardable.} =
  editor.editInspectorProperty(PropertyEditRequest(
    property: property, newValue: newValue, kind: pekCss, scope: scope,
    origin: origin))

proc canvasShorthandSides*(editor: EditorVM; shorthand, value: string):
    tuple[refusal: string; known: bool; sides: seq[string]] =
  ## For a canvas drag of the simple shorthand ``shorthand`` (the spacing
  ## handle's uniform padding) on the selection, asked when the drag starts:
  ## the sides an edit of it to ``value`` would move once written (``known``
  ## false when that cannot be told -- then every side follows), or why it
  ## would move none (editor spec "Visual box model": a shorthand edit moves
  ## the sides the shorthand decides; "Edit Mode": a release another
  ## declaration decides for the element is refused at the act). Changes
  ## nothing: the edit is planned and drafted in memory only, as a commit
  ## plans it (`editInspectorProperty`).
  let element = untrack(proc(): ElementRef = editor.inspector.selectedElement.val)
  let group = shorthandGroup(shorthand)
  if element.tag.len == 0 or not group.found or shorthand != group.shorthand:
    return
  if editor.hasAsyncSourceProject:
    # The writer's own statement first: its refusal of the shorthand (every
    # side declared after it) and the sides it decides.
    for prop in element.properties:
      if prop.name == shorthand:
        if prop.nativeEditRefusal.len > 0:
          return (prop.nativeEditRefusal, true, @[])
        if prop.nativeShorthandSidesStated:
          return ("", true, prop.nativeShorthandSides)
    let refusal = element.nativeShorthandOverridden(shorthand)
    if refusal.len > 0: return (refusal, true, @[])
    # The catalog states each side's owner; a side it says nothing about
    # follows.
    var stated = false
    for side in group.sides:
      for prop in element.properties:
        if prop.name == side:
          if prop.sourceOwner.len > 0: stated = true
          if prop.sourceOwner.len == 0 or prop.sourceOwner == shorthand:
            result.sides.add side
    result.known = stated
    if not stated: result.sides = @[]
    return
  var prepared = untrack(proc(): PreparedPropertyEdit =
    editor.inspector.preparePropertyEdit(PropertyEditRequest(
      property: shorthand, newValue: value, kind: pekCss, scope: pesLocal,
      origin: peoInspector)))
  if prepared.outcome.status != pesAccepted: return
  if untrack(proc(): string =
      editor.sourcePlanCommitRefusal(prepared.transaction.sourceEdit)).len > 0:
    return
  let overridden = untrack(proc(): string =
    editor.withRuleOrderedSides(prepared.transaction))
  if overridden.len > 0: return (overridden, true, @[])
  if prepared.transaction.shorthandSidesKnown:
    result.known = true
    result.sides = prepared.transaction.shorthandMovedSides

proc editLayoutProperty*(editor: EditorVM; property, newValue: string;
    scope = pesUnspecified; origin = peoInspector): PropertyEditResult {.discardable.} =
  editor.editInspectorProperty(PropertyEditRequest(
    property: property, newValue: newValue, kind: pekLayout, scope: scope,
    origin: origin))

proc editStateProperty*(editor: EditorVM; property, newValue: string;
    scope = pesUnspecified; origin = peoInspector): PropertyEditResult {.discardable.} =
  editor.editInspectorProperty(PropertyEditRequest(
    property: property, newValue: newValue, kind: pekState, scope: scope,
    origin: origin))

proc applyPendingSourceEdits*(inspector: InspectorVM;
    adapter: SourceEditAdapter): int =
  ## Apply pending plans through a project-owned adapter. No file IO is owned here.
  var remaining: seq[SourceEditPlan] = @[]
  for plan in inspector.pendingSourceEdits.val:
    if adapter(plan):
      inc result
    else:
      remaining.add plan
  inspector.pendingSourceEdits.val = remaining
  if remaining.len == 0:
    inspector.clearSourceEditJournal()

func invertPlan(plan: SourceEditPlan): SourceEditPlan =
  ## The edit that puts a VALUE-VERIFIED write back the way it was.
  ##
  ## Same target, values swapped. `expectedOldValue` becomes what the original
  ## edit wrote, because that is what is on disk now -- the conflict check has
  ## to be told the truth about the state it is overwriting, or an undo would
  ## be refused as a stale write.
  ##
  ## Only valid when the forward plan itself verified a value
  ## (`expectedOldValue` non-empty), i.e. when the writer rewrote text it
  ## found. A forward plan with no expectation is written by APPENDING a
  ## declaration; its new value is then not a locator for anything, and
  ## using it as one is how an undo rewrote a sibling edit that happened to
  ## share the value. Such edits are undone through their write receipt
  ## (`restoreWrite`) or not at all -- see `inspectorHistoryStep`.
  result = plan
  result.oldValue = plan.newValue
  result.newValue = plan.oldValue
  result.previewBefore = plan.previewAfter
  result.previewAfter = plan.previewBefore
  result.expectedOldValue = plan.newValue
  result.restoreWrite = SourceWriteReceipt()

func lineAlignedOccurrences(content, lines: string): seq[int] =
  if lines.len == 0:
    return
  var at = content.find(lines)
  while at >= 0:
    let startsLine = at == 0 or content[at - 1] == '\n'
    let endsLine = lines[^1] == '\n' or at + lines.len == content.len or
      content[at + lines.len] == '\n'
    if startsLine and endsLine:
      result.add at
    at = content.find(lines, at + 1)

func sourceWriteReceipt*(file, before, after: string): SourceWriteReceipt =
  ## Describe one write by the whole lines it replaced.
  ##
  ## The changed span is the part between the longest common prefix and the
  ## longest common suffix, widened to line boundaries. A whole line is what
  ## identifies a declaration or an appended marker; the value inside it does
  ## not (`6px` names every declaration that happens to be `6px`).
  result = SourceWriteReceipt(recorded: true, file: file, afterContent: after)
  let limit = min(before.len, after.len)
  var prefix = 0
  while prefix < limit and before[prefix] == after[prefix]:
    inc prefix
  var suffix = 0
  while suffix < limit - prefix and
      before[before.len - 1 - suffix] == after[after.len - 1 - suffix]:
    inc suffix
  var start = prefix
  while start > 0 and before[start - 1] != '\n':
    dec start
  var beforeEnd = before.len - suffix
  var afterEnd = after.len - suffix
  while suffix > 0 and
      ((afterEnd > start and after[afterEnd - 1] != '\n') or
       (beforeEnd > start and before[beforeEnd - 1] != '\n')):
    inc beforeEnd
    inc afterEnd
    dec suffix
  result.offset = start
  result.before = before[start ..< beforeEnd]
  result.after = after[start ..< afterEnd]
  result.uniqueWhenWritten = result.after.len > 0 and
    after.lineAlignedOccurrences(result.after).len == 1

func restoreSourceWrite*(content: string; receipt: SourceWriteReceipt;
    action = "Undo"): tuple[ok: bool; content, message: string] =
  ## Put back exactly the lines `receipt` replaced, where it wrote them.
  ##
  ## Safe only while the written lines can still be identified:
  ##
  ## - the file is byte-identical to how that write left it (the normal case:
  ##   history is a stack, so everything written after it has been undone), or
  ## - the written lines occurred exactly once when they were written AND
  ##   occur exactly once now, on line boundaries. Uniqueness now alone is not
  ##   enough: if identical lines already existed when the edit wrote its
  ##   copy, the one left after someone else deleted a copy may be the
  ##   pre-existing line, and restoring it would delete an edit nobody undid.
  ##
  ## Anything else is refused without a change. Guessing would restore over
  ## an edit the user did not undo, which is the specification's "unsafe
  ## restoration".
  if not receipt.recorded:
    return (false, content, action & " refused: no record of the source lines this edit wrote.")
  let fileName = if receipt.file.len > 0: receipt.file else: "the source file"
  if content == receipt.afterContent:
    return (true,
      content[0 ..< receipt.offset] & receipt.before &
        content[receipt.offset + receipt.after.len .. ^1], "")
  if receipt.after.len == 0:
    return (false, content, action & " refused: " & fileName &
      " changed after this edit was written, and the place it removed text " &
      "from can no longer be identified. No source was changed.")
  if not receipt.uniqueWhenWritten:
    return (false, content, action & " refused: " & fileName & " changed " &
      "after this edit was written, and the lines it wrote were not unique " &
      "when written, so the copy it wrote cannot be identified. No source " &
      "was changed.")
  let hits = content.lineAlignedOccurrences(receipt.after)
  if hits.len == 1:
    let at = hits[0]
    return (true,
      content[0 ..< at] & receipt.before & content[at + receipt.after.len .. ^1],
      "")
  if hits.len == 0:
    return (false, content, action & " refused: the source lines this edit " &
      "wrote are no longer in " & fileName & ", so restoring them could " &
      "overwrite other changes. No source was changed.")
  (false, content, action & " refused: the source lines this edit wrote " &
    "appear " & $hits.len & " times in " & fileName & " and the one it wrote " &
    "cannot be identified. No source was changed.")

type
  InspectorHistoryStepKind* = enum
    ihsNone          ## Nothing to undo/redo in the inspector history.
    ihsDropPending   ## The entry's last plan is still unwritten: drop it.
    ihsRestoreWrite  ## Invert the entry's last completed write exactly.
    ihsReplayPlan    ## Journal the entry's forward plan again.
    ihsInvertPlan    ## Journal a value-verified inverse (no receipt known).
    ihsRefuse        ## Unsafe: nothing identifies what to restore.

  InspectorHistoryStep* = object
    kind*: InspectorHistoryStepKind
    plan*: SourceEditPlan
    message*: string

func restorePlan[T](txn: T; redo: bool): SourceEditPlan =
  ## The plan that inverts ``txn.lastWrite`` exactly. Shared by every history
  ## entry type that carries a write receipt (inspector, component property,
  ## foundation token, vector).
  result = txn.sourceEdit
  if not redo:
    result.oldValue = txn.sourceEdit.newValue
    result.newValue = txn.sourceEdit.oldValue
    result.previewBefore = txn.sourceEdit.previewAfter
    result.previewAfter = txn.sourceEdit.previewBefore
  result.expectedOldValue = ""
  result.restoreWrite = txn.lastWrite

func staleRedoReceipt[T](undo: seq[T]; entry: T): tuple[stale: bool;
    diskValue: string] =
  ## Whether ``entry``'s redo receipt still describes the file.
  ##
  ## The receipt is the write that undid ``entry``. Undoing it also re-stages
  ## the previous edit to the same slot when that edit's plan had been
  ## replaced before it was written (two choices inside the debounce). Once
  ## that edit is written, the lines the receipt restored are gone, so
  ## restoring the receipt is refused even though nobody else touched the
  ## file. Then the slot holds the previous edit's value, which is exactly
  ## what a value-verified replay of ``entry`` expects to replace.
  for i in countdown(undo.high, 0):
    if undo[i].sourceEdit.sameSourceJournalSlot(entry.sourceEdit):
      if undo[i].historyEntryOnDisk and
          undo[i].lastWrite.sequence > entry.lastWrite.sequence:
        return (true, undo[i].sourceEdit.newValue)
      return

func replayOverDiskValue(plan: SourceEditPlan; diskValue: string): SourceEditPlan =
  ## ``plan`` again, verified against the value the file now holds.
  result = plan
  result.oldValue = diskValue
  result.expectedOldValue = diskValue
  result.restoreWrite = SourceWriteReceipt()

func valueBeneath(undo: seq[CSSPropertyEditTransaction];
    pending: seq[SourceEditPlan];
    txn: CSSPropertyEditTransaction): tuple[value: string; below: int] =
  ## What the declaration of superseded entry ``txn`` holds at its place in
  ## history, read from the history and never from the selection: the value
  ## of the nearest edit to the same declaration below it when that edit
  ## was applied again over the change that superseded ``txn`` (it is
  ## pending, or written after that change), else the change's own value
  ## (``txn.sourceEdit.oldValue``, set by `followUnownedWrite`). ``below``
  ## is that edit's index in ``undo``, or -1.
  for i in countdown(undo.high, 0):
    let entry = undo[i]
    if not entry.sourceEdit.sameSourceJournalSlot(txn.sourceEdit):
      continue
    let id = entry.sourceEdit.historyId
    let appliedAgain = (id > 0 and pending.anyIt(it.historyId == id)) or
      (not entry.superseded and entry.historyEntryOnDisk and
        entry.lastWrite.sequence > txn.supersededAt)
    if appliedAgain:
      return (entry.afterElement.slotValueOr(txn.sourceEdit,
        entry.sourceEdit.newValue), i)
    break
  (txn.sourceEdit.oldValue, -1)

proc inspectorHistoryStep*(inspector: InspectorVM;
    redo: bool): InspectorHistoryStep =
  ## Decide how the top inspector history entry is undone or redone, without
  ## changing anything. One decision shared by the command (which checks it
  ## against the file first) and by `undoCssPropertyEdit`/`redoCssPropertyEdit`.
  let stack = if redo: inspector.redoStack.val else: inspector.undoStack.val
  if stack.len == 0:
    return InspectorHistoryStep(kind: ihsNone)
  let txn = stack[^1]
  let id = txn.sourceEdit.historyId
  if id > 0 and inspector.pendingSourceEdits.val.anyIt(it.historyId == id):
    # Its last plan never reached disk; withdrawing it is the whole step.
    return InspectorHistoryStep(kind: ihsDropPending)
  if not redo:
    if not txn.saved or txn.superseded:
      # A superseded entry's value never reached disk (`superseded`): the
      # change no history entry owns that replaced it is what the file
      # holds, and undoing the entry withdraws nothing from it.
      return InspectorHistoryStep(kind: ihsDropPending)
    if txn.lastWrite.recorded and txn.lastWriteApplied:
      return InspectorHistoryStep(kind: ihsRestoreWrite,
        plan: txn.restorePlan(redo = false))
    if txn.sourceEdit.expectedOldValue.len > 0:
      return InspectorHistoryStep(kind: ihsInvertPlan,
        plan: txn.sourceEdit.invertPlan())
    return InspectorHistoryStep(kind: ihsRefuse,
      plan: txn.sourceEdit,
      message: "Undo refused: this " & txn.sourceEdit.property & " edit was " &
        "added to the source without a recorded location, so the line it " &
        "wrote cannot be identified and undoing it could overwrite other " &
        "edits. No source was changed.")
  # Redo of an edit a change superseded: its value never reached disk, so
  # it is applied again over what the declaration holds at that point in
  # history (`valueBeneath`, `reboundOver`).
  if txn.superseded:
    return InspectorHistoryStep(kind: ihsReplayPlan,
      plan: txn.sourceEdit.reboundOver(inspector.undoStack.val.valueBeneath(
        inspector.pendingSourceEdits.val, txn).value))
  # Redo. An appended declaration is position-independent: appending it again
  # restores it exactly and cannot touch anything else.
  if txn.sourceEdit.expectedOldValue.len == 0:
    return InspectorHistoryStep(kind: ihsReplayPlan, plan: txn.sourceEdit)
  if txn.lastWrite.recorded and not txn.lastWriteApplied:
    let stale = inspector.undoStack.val.staleRedoReceipt(txn)
    if stale.stale:
      return InspectorHistoryStep(kind: ihsReplayPlan,
        plan: txn.sourceEdit.replayOverDiskValue(stale.diskValue))
    return InspectorHistoryStep(kind: ihsRestoreWrite,
      plan: txn.restorePlan(redo = true))
  InspectorHistoryStep(kind: ihsReplayPlan, plan: txn.sourceEdit)

proc journalSupersededBelow(inspector: InspectorVM;
    undone: CSSPropertyEditTransaction): tuple[restaged: bool;
                                 entry: CSSPropertyEditTransaction] =
  ## After undoing an edit, the previous edit to the same slot is current
  ## again. If its plan was replaced in the journal before being written, its
  ## effect is not on disk, so journal it again -- and show it: the model
  ## takes the value that will be written, not the one the undone edit found
  ## (the change that superseded it).
  let plan = undone.sourceEdit
  var stack = inspector.undoStack.val
  for i in countdown(stack.high, 0):
    if stack[i].sourceEdit.sameSourceJournalSlot(plan):
      if stack[i].superseded:
        # Applied again over what the undone edit leaves (`reboundOver`).
        # The state beneath it is the one the undone edit leaves, shorthand
        # sides included; so is what its own undo later returns to.
        let under = undone.beforeElement.slotValueOr(plan, plan.oldValue)
        stack[i].sourceEdit = stack[i].sourceEdit.reboundOver(under)
        stack[i].beforeElement =
          if stack[i].beforeElement.sameElementAs(undone.beforeElement):
            stack[i].beforeElement.withSlotFrom(plan, undone.beforeElement)
          else: stack[i].beforeElement.withSlotValue(plan, under)
        stack[i].sideFollowersBefore = undone.sideFollowersBefore
        stack[i].superseded = false
        stack[i].saved = false
        inspector.undoStack.val = stack
        inspector.journalSourceEdit(stack[i].sourceEdit)
        let restaged = stack[i].sourceEdit
        let selected = inspector.selectedElement.val
        inspector.selectedElement.val =
          if selected.sameElementAs(stack[i].afterElement):
            selected.withSlotFrom(restaged, stack[i].afterElement)
          else:
            selected.withSlotValue(restaged,
              stack[i].afterElement.slotValue(restaged))
        return (true, stack[i])
      return

func previewValueFor(element: ElementRef; property, value: string;
                     sourceScope = sskLocalInstance; condition = "";
                     followers: seq[(string, string)] = @[];
                     rule = ""): PreviewValueRequest =
  ## The value `requestPreviewValue` asks the preview to show, without a
  ## `generation`; one with no `property` when the element names no id the
  ## preview can find it by.
  let elementId =
    if element.id.len > 0: element.id
    elif element.sourceKey.len > 0: element.sourceKey
    else: element.schemaKey
  if elementId.len == 0 or property.len == 0: return
  PreviewValueRequest(elementId: elementId, domPath: element.domPath,
    property: property, value: value, sourceScope: sourceScope,
    followers: followers, condition: condition, rule: rule)

proc requestPreviewValues(inspector: InspectorVM;
                          values: seq[PreviewValueRequest]) =
  ## Ask the preview view to show each of `values`, in order, as one request
  ## (`PreviewValueRequest.andThen`). A value with no `property` is left
  ## out, and with none left nothing is asked.
  var request = PreviewValueRequest()
  for value in values:
    if value.property.len == 0: continue
    if request.property.len == 0: request = value
    else: request.andThen.add value
  if request.property.len == 0: return
  request.generation = inspector.previewValueRequest.val.generation + 1
  inspector.previewValueRequest.val = request

proc requestPreviewValue(inspector: InspectorVM; element: ElementRef;
                         property, value: string;
                         sourceScope = sskLocalInstance; condition = "";
                         followers: seq[(string, string)] = @[];
                         rule = "") =
  ## Ask the preview view to show `value`. See `PreviewValueRequest`.
  inspector.requestPreviewValues(@[previewValueFor(element, property, value,
    sourceScope, condition, followers, rule)])

proc refuseHistoryStep(inspector: InspectorVM; step: InspectorHistoryStep) =
  inspector.editDiagnostics.val = @[PropertyEditDiagnostic(
    kind: pedSourceConflict, message: step.message, file: step.plan.file,
    line: step.plan.line, property: step.plan.property)]

proc undoCssPropertyEdit*(inspector: InspectorVM): bool {.discardable.} =
  ## Walk one edit back: in the model, in the preview, and in the file.
  ##
  ## All three, because undoing only the first two is what "Ctrl+Z did nothing"
  ## looked like from the outside. The previous implementation restored the
  ## element snapshot and dropped the edit from the journal, which is a correct
  ## undo ONLY while the edit is still pending -- and under auto-save it never
  ## is. The value stayed on disk and stayed on screen.
  ##
  ## An edit that has not been written yet is undone by dropping its plan --
  ## the file never changed. Once it HAS been written, the undo is a new plan
  ## that auto-save writes. That plan restores exactly the lines the edit's
  ## own write replaced (its receipt), never "whatever text equals the value",
  ## so a sibling edit that shares the value is untouched. When nothing
  ## identifies those lines the undo is refused and nothing changes.
  inspector.historyNotice.val = ""
  let step = inspector.inspectorHistoryStep(redo = false)
  case step.kind
  of ihsNone:
    return false
  of ihsRefuse:
    inspector.refuseHistoryStep(step)
    return false
  else:
    discard

  let stack = inspector.undoStack.val
  let txn = stack[^1]
  inspector.selectedElement.val = txn.beforeElement
  inspector.undoStack.val = stack[0 ..< stack.len - 1]
  inspector.redoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[
      CSSPropertyEditTransaction] =
    result = prev
    result.add txn
  case step.kind
  of ihsDropPending:
    if txn.sourceEdit.historyId > 0:
      inspector.dropPendingHistoryPlans(txn.sourceEdit.historyId)
    else:
      inspector.removeJournaledSourceEdit(txn.sourceEdit)
  of ihsRestoreWrite:
    inspector.journalSourceEdit(step.plan, replaceExisting = false)
  of ihsInvertPlan, ihsReplayPlan:
    inspector.journalSourceEdit(step.plan)
  of ihsNone, ihsRefuse:
    discard
  # Undoing a superseded entry withdraws nothing, so nothing below it is
  # current again (`inspectorHistoryStep`).
  let restaged =
    if txn.superseded: (restaged: false, entry: CSSPropertyEditTransaction())
    else: inspector.journalSupersededBelow(txn)
  inspector.editDiagnostics.val = @[]
  if restaged.restaged:
    let below = restaged.entry
    # The re-staged value is now what lies under the undone edit, so undoing
    # it again after a redo returns to that value.
    var redo = inspector.redoStack.val
    let under = below.afterElement.slotValue(below.sourceEdit)
    redo[^1].beforeElement =
      if redo[^1].beforeElement.sameElementAs(below.afterElement):
        redo[^1].beforeElement.withSlotFrom(below.sourceEdit, below.afterElement)
      else: redo[^1].beforeElement.withSlotValue(below.sourceEdit, under)
    redo[^1].sideFollowersBefore = below.sideFollowersAfter
    redo[^1].sourceEdit.oldValue = under
    inspector.redoStack.val = redo
    inspector.requestPreviewValue(inspector.selectedElement.val,
                                  below.sourceEdit.property,
                                  below.sourceEdit.newValue,
                                  below.sourceEdit.sourceScope,
                                  below.sourceEdit.breakpointCondition,
                                  below.sideFollowersAfter, below.previewRule)
  else:
    # For a superseded entry this is the state the change left, which
    # `followUnownedWrite` recorded as the entry's before state, shorthand
    # sides and their preview followers included.
    inspector.requestPreviewValue(txn.beforeElement, txn.sourceEdit.property,
                                  txn.sourceEdit.oldValue, txn.sourceEdit.sourceScope,
                                  txn.sourceEdit.breakpointCondition,
                                  txn.sideFollowersBefore, txn.previewRule)
  if txn.superseded:
    inspector.historyNotice.val = "Undone: this " & txn.sourceEdit.property &
      " edit had been replaced by an accepted agent proposal before it was " &
      "saved, so the file keeps the proposal."
  inspector.unwrittenUndos.noteUnwrittenUndo(inspector.redoStack.val[^1],
    inspector.pendingSourceEdits.val)
  true

proc redoCssPropertyEdit*(inspector: InspectorVM): bool {.discardable.} =
  ## The same, forwards. Symmetric with `undoCssPropertyEdit` on purpose: redo
  ## withdraws a still-unwritten undo, appends an appended declaration again,
  ## or exactly inverts the written undo, and shows the value it restores.
  inspector.historyNotice.val = ""
  let step = inspector.inspectorHistoryStep(redo = true)
  case step.kind
  of ihsNone:
    return false
  of ihsRefuse:
    inspector.refuseHistoryStep(step)
    return false
  else:
    discard

  let stack = inspector.redoStack.val
  var txn = stack[^1]
  if txn.superseded:
    # Undoing it again returns to the state it was applied over: the edit
    # beneath it, when that one was applied again, else the change that
    # superseded it (which ``beforeElement`` already shows).
    let beneath = inspector.undoStack.val.valueBeneath(
      inspector.pendingSourceEdits.val, txn)
    if beneath.below >= 0:
      let under = inspector.undoStack.val[beneath.below]
      if txn.beforeElement.sameElementAs(under.afterElement):
        txn.beforeElement = txn.beforeElement.withSlotFrom(step.plan,
          under.afterElement)
      else:
        txn.beforeElement = txn.beforeElement.withSlotValue(step.plan,
          beneath.value)
      txn.sideFollowersBefore = under.sideFollowersAfter
    txn.sourceEdit = step.plan
    # Staged again: from here it is an ordinary entry whose plan is pending.
    txn.superseded = false
  inspector.selectedElement.val = txn.afterElement
  inspector.redoStack.val = stack[0 ..< stack.len - 1]
  case step.kind
  of ihsDropPending:
    if txn.sourceEdit.historyId > 0:
      inspector.dropPendingHistoryPlans(txn.sourceEdit.historyId)
    else:
      inspector.removeJournaledSourceEdit(txn.sourceEdit)
  of ihsRestoreWrite:
    # The entries below keep any plan still pending: their writes come first
    # in the batch, and this receipt was written on top of what they write
    # (`replacesJournaledPlan`).
    inspector.journalSourceEdit(step.plan, replaceExisting = false)
  of ihsInvertPlan, ihsReplayPlan:
    inspector.journalSourceEdit(step.plan)
  of ihsNone, ihsRefuse:
    discard
  inspector.undoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[
      CSSPropertyEditTransaction] =
    result = prev
    result.add txn
  inspector.editDiagnostics.val = @[]
  inspector.requestPreviewValue(txn.afterElement, txn.sourceEdit.property,
                                txn.sourceEdit.newValue, txn.sourceEdit.sourceScope,
                                txn.sourceEdit.breakpointCondition,
                                txn.sideFollowersAfter, txn.previewRule)
  true

proc nextWriteReceipt(inspector: InspectorVM;
    patch: WorkspaceFilePatch): SourceWriteReceipt =
  result = sourceWriteReceipt(patch.file, patch.beforeContent,
    patch.afterContent)
  inc inspector.lastWriteSequence
  result.sequence = inspector.lastWriteSequence

proc creditInspectorWrite(inspector: InspectorVM; id: int;
    receipt: SourceWriteReceipt): bool =
  ## Credit one write to the inspector entry whose plan produced it. An entry
  ## on the undo stack was written forwards (an edit or a redo); one on the
  ## redo stack was written backwards (an undo).
  var undo = inspector.undoStack.val
  for i in countdown(undo.high, 0):
    if undo[i].sourceEdit.historyId == id:
      undo[i].lastWrite = receipt
      undo[i].lastWriteApplied = true
      undo[i].superseded = false
      inspector.undoStack.val = undo
      return true
  var redo = inspector.redoStack.val
  for i in countdown(redo.high, 0):
    if redo[i].sourceEdit.historyId == id:
      redo[i].lastWrite = receipt
      redo[i].lastWriteApplied = false
      inspector.redoStack.val = redo
      return true
  false

proc recordSourceWrites*(inspector: InspectorVM;
    patches: seq[WorkspaceFilePatch]) =
  ## Credit each completed write to the history entry whose plan produced it.
  ##
  ## Called by the workspace transaction once the bytes are on disk. The
  ## receipt is what the next undo/redo of that entry inverts. Inspector-only;
  ## the editor transaction uses `recordHistoryWrites`, which covers every
  ## history with the same receipt sequence.
  for patch in patches:
    let id = patch.plan.historyId
    if id <= 0:
      continue
    discard inspector.creditInspectorWrite(id, inspector.nextWriteReceipt(patch))

proc discardCssPropertyEdits*(inspector: InspectorVM) =
  ## Throw the work away: the element, the journal AND the history.
  ##
  ## Discard means "drop the work that is not on disk", so it reverts to where
  ## the first UNSAVED edit found the element -- not to where the session
  ## started. Those were the same thing only while saving cleared the history;
  ## now that it does not, reverting to `stack[0]` would silently throw away
  ## edits the user had already saved.
  ##
  ## The saved entries stay in the history, because they are still things the
  ## user did and still things Ctrl+Z should walk back through. What is
  ## discarded stops being redoable, which is what discarding it means.
  ##
  ## An undo that was staged but not written is discarded too. The file
  ## still holds the edit it undid, so that edit is put back -- on the undo
  ## stack and in the model -- the way `splitUnsavedHistory` puts back the
  ## other histories' edits. Without it the model kept the undone value while
  ## the file kept the edit, and the edit could no longer be redone.
  ##
  ## And the preview is made to show what the file holds. Each withdrawn edit
  ## was shown there when it was made, and the preview keeps that value for a
  ## frame rebuilt later (`property_commit.applyPreviewStyle`); nothing else
  ## takes it back, so the preview kept showing the edit and a rebuilt frame
  ## (View, then Edit) showed it again. So the preview is asked, in one
  ## request (`PreviewValueRequest.andThen`), to show the value each
  ## withdrawn edit leaves, the latest edit's first, as undoing them one by
  ## one would, and then each edit put back, as redoing it would. Showing a
  ## value replaces the one the preview keeps, so a rebuilt frame shows the
  ## file too. A value the preview cannot show that way -- an inline text
  ## edit's text -- is shown by reloading the preview from the file
  ## (`EditorVM.notePreviewValueApplied`).
  let stack = inspector.undoStack.val
  var firstUnsaved = -1
  for idx, txn in stack:
    if not txn.saved:
      firstUnsaved = idx
      break
  var kept = stack
  var changed = false
  var shown: seq[PreviewValueRequest] = @[]
  if firstUnsaved >= 0:
    for i in countdown(stack.high, firstUnsaved):
      let txn = stack[i]
      shown.add previewValueFor(txn.beforeElement, txn.sourceEdit.property,
        txn.sourceEdit.oldValue, txn.sourceEdit.sourceScope,
        txn.sourceEdit.breakpointCondition, txn.sideFollowersBefore,
        txn.previewRule)
    inspector.selectedElement.val = stack[firstUnsaved].beforeElement
    kept = stack[0 ..< firstUnsaved]
    changed = true
  # The undos never written, most recently undone first: undo walks back from
  # the latest edit, so that is the earliest of them, and putting them back
  # in this order redoes them in the order they were made. A later edit
  # ends redo without writing the undo, so the entries it took off the redo
  # stack are among them (`unwrittenUndosToPutBack`).
  for undone in unwrittenUndosToPutBack(inspector.redoStack.val,
      inspector.unwrittenUndos, inspector.pendingSourceEdits.val):
    var txn = undone
    # Its write is on disk: a later Revert keeps it.
    txn.saved = true
    shown.add previewValueFor(txn.afterElement, txn.sourceEdit.property,
      txn.sourceEdit.newValue, txn.sourceEdit.sourceScope,
      txn.sourceEdit.breakpointCondition, txn.sideFollowersAfter,
      txn.previewRule)
    inspector.selectedElement.val = txn.afterElement
    kept.add txn
    changed = true
  if changed:
    inspector.undoStack.val = kept
  inspector.clearSourceEditJournal()
  inspector.redoStack.val = @[]
  inspector.unwrittenUndos = @[]
  # Last, with nothing left pending, so the preview view's answer finds no
  # write to come (`EditorVM.notePreviewValueApplied`).
  inspector.requestPreviewValues(shown)

proc markCssPropertyEditsSaved*(inspector: InspectorVM) =
  ## The journal is what is UNSAVED, so a successful save empties it.
  ##
  ## The undo and redo stacks are not, and they used to be cleared here too.
  ## That was survivable while saving was something a person chose to do; it
  ## stopped being survivable the moment saving became automatic, because
  ## auto-save fires 900ms after every edit and a person reaching for Ctrl+Z
  ## always arrives too late. The command was refused with "There is no edit to
  ## undo" and nothing happened -- which is not what undo does in any editor
  ## anyone has used.
  ##
  ## Undo is independent of save. It walks back through what the user did; save
  ## is a separate concern about what is on disk, and undoing after a save is
  ## simply another edit that will itself be saved.
  inspector.clearSourceEditJournal()
  inspector.undoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[
      CSSPropertyEditTransaction] =
    result = prev
    for i in 0 ..< result.len:
      result[i].saved = true

# ---------------------------------------------------------------------------
# Component-property, foundation-token and vector history across writes
# ---------------------------------------------------------------------------
#
# These three histories used to be emptied by every successful write. That was
# survivable while saving was a gesture; once saving became automatic it meant
# Ctrl+Z after any edit arrived ~900ms too late and did nothing, while the
# file kept the value (editor spec "Universal Patterns": full operation
# history). They now follow the inspector's rule: an entry whose plan is still
# pending is undone by withdrawing the plan; an entry that was written is
# undone by a new plan that restores exactly the lines its write replaced
# (its receipt), which auto-save then writes like any other edit.

proc creditHistoryWrite[T](undo, redo: var seq[T]; id: int;
    receipt: SourceWriteReceipt): tuple[undoChanged, redoChanged: bool] =
  for i in countdown(undo.high, 0):
    if undo[i].sourceEdit.historyId == id:
      undo[i].lastWrite = receipt
      undo[i].lastWriteApplied = true
      return (true, false)
  for i in countdown(redo.high, 0):
    if redo[i].sourceEdit.historyId == id:
      redo[i].lastWrite = receipt
      redo[i].lastWriteApplied = false
      return (false, true)

proc followUnownedWrite(editor: EditorVM; patch: WorkspaceFilePatch) =
  ## A written change no history entry owns (an accepted or reverted agent
  ## proposal) is what the file now holds for its declaration, so the model,
  ## the preview and the history's snapshots take its value.
  ##
  ## Without it the inspector kept showing the pending edit the change had
  ## replaced, and undoing every edit returned the model to the value before
  ## them while the file kept the change.
  ##
  ## The change is settled exactly as a commit of it is: a simple
  ## shorthand's sides follow it only where its rule's declaration order
  ## lets it decide them (`settleRuleSides`, given the bytes this write
  ## actually replaced), and the preview is told those sides and the rule.
  ## After `padding: 20px; padding-top: 24px;` the top stays 24px.
  ##
  ## In every snapshot the history holds for the element, the properties
  ## the change moved take their new values, except an entry's own value
  ## for the declaration (its ``afterElement``): undoing such an entry
  ## leaves the change (it is no step of its own), and redoing it puts the
  ## entry's value back. A superseded entry's before state becomes the
  ## state the change left, with its preview followers, since undoing it
  ## withdraws nothing; its plan is checked against the change's value
  ## unless an edit is applied over the change first (`valueBeneath`).
  let plan = patch.plan
  if plan.historyId > 0 or plan.restoreWrite.recorded:
    return
  let inspector = editor.inspector
  let value = plan.newValue
  let selected = inspector.selectedElement.val
  let shown = selected.slotPropertyIndex(plan) >= 0
  # The element the declaration belongs to, as it stands now: the selection
  # when it shows the declaration, else that element's latest snapshot in
  # history (an entry's after state, or the before state of one whose own
  # value is not on disk). Settled the same way either way, so a proposal
  # accepted while another element is selected does not spread a shorthand
  # over sides its rule's declaration order decides otherwise.
  var subject = ElementRef()
  var hasSubject = shown
  if shown:
    subject = selected
  else:
    let stack = inspector.undoStack.val
    for i in countdown(stack.high, 0):
      if stack[i].afterElement.slotPropertyIndex(plan) >= 0:
        subject =
          if stack[i].superseded: stack[i].beforeElement
          else: stack[i].afterElement
        hasSubject = true
        break
  var change = CSSPropertyEditTransaction(sourceEdit: plan,
    beforeElement: subject, afterElement: subject.withSlotValue(plan, value))
  let adapter = editor.workspaceEditAdapter
  if hasSubject and not editor.hasAsyncSourceProject and
      plan.breakpointCondition.len == 0 and not adapter.isNil and
      not adapter.ruleDeclarations.isNil:
    if settleRuleSides(adapter, patch.beforeContent, patch.afterContent,
        patch.schema, change).len > 0:
      # A side a later or `!important` shorthand still overrides: the
      # write changed nothing that renders.
      change.afterElement = subject
  # What the change moved on this element, by property name.
  var moved: seq[(string, string)] = @[]
  if hasSubject:
    for prop in change.afterElement.properties:
      var was = ""
      var found = false
      for old in subject.properties:
        if old.name == prop.name:
          was = old.value
          found = true
      if not found or was != prop.value:
        moved.add (prop.name, prop.value)
  if shown:
    inspector.selectedElement.val = change.afterElement
    inspector.requestPreviewValue(selected, plan.property, value,
      plan.sourceScope, plan.breakpointCondition, change.sideFollowersAfter,
      change.previewRule)
  proc follow(element: ElementRef): ElementRef =
    if hasSubject and element.sameElementAs(subject):
      result = element
      for (name, movedValue) in moved:
        for prop in result.properties.mitems:
          if prop.name == name:
            prop.value = movedValue
    else:
      result = element.withSlotValue(plan, value)
  let sequence = inspector.lastWriteSequence
  proc rebase(stack: var seq[CSSPropertyEditTransaction]) =
    for entry in stack.mitems:
      let sameSlot = entry.sourceEdit.sameSourceJournalSlot(plan)
      if sameSlot and entry.superseded:
        entry.beforeElement =
          if hasSubject and entry.beforeElement.sameElementAs(subject):
            change.afterElement
          else: entry.beforeElement.withSlotValue(plan, value)
        entry.sideFollowersBefore = change.sideFollowersAfter
        if change.previewRule.len > 0:
          entry.previewRule = change.previewRule
        entry.sourceEdit.oldValue = value
        if entry.sourceEdit.expectedOldValue.len > 0:
          entry.sourceEdit.expectedOldValue = value
        entry.supersededAt = sequence
      else:
        entry.beforeElement = follow(entry.beforeElement)
        if not sameSlot:
          entry.afterElement = follow(entry.afterElement)
  var undo = inspector.undoStack.val
  var redo = inspector.redoStack.val
  undo.rebase()
  redo.rebase()
  inspector.undoStack.val = undo
  inspector.redoStack.val = redo

proc recordHistoryWrites(editor: EditorVM; patches: seq[WorkspaceFilePatch]) =
  ## Credit each completed write to the history entry, in whichever history,
  ## whose plan produced it. History ids are handed out by one counter, so an
  ## id names exactly one entry across all four histories.
  var vecUndo = editor.vectorEditor.undoStack.val
  var vecRedo = editor.vectorEditor.redoStack.val
  var fndUndo = editor.foundations.undoStack.val
  var fndRedo = editor.foundations.redoStack.val
  var varUndo = editor.variants.undoStack.val
  var varRedo = editor.variants.redoStack.val
  var vecChanged, fndChanged, varChanged = false
  for patch in patches:
    let id = patch.plan.historyId
    if id <= 0:
      editor.followUnownedWrite(patch)
      continue
    let receipt = editor.inspector.nextWriteReceipt(patch)
    if editor.inspector.creditInspectorWrite(id, receipt):
      continue
    var credited = creditHistoryWrite(varUndo, varRedo, id, receipt)
    if credited.undoChanged or credited.redoChanged:
      varChanged = true
      continue
    credited = creditHistoryWrite(fndUndo, fndRedo, id, receipt)
    if credited.undoChanged or credited.redoChanged:
      fndChanged = true
      continue
    credited = creditHistoryWrite(vecUndo, vecRedo, id, receipt)
    if credited.undoChanged or credited.redoChanged:
      vecChanged = true
  if varChanged:
    editor.variants.undoStack.val = varUndo
    editor.variants.redoStack.val = varRedo
  if fndChanged:
    editor.foundations.undoStack.val = fndUndo
    editor.foundations.redoStack.val = fndRedo
  if vecChanged:
    editor.vectorEditor.undoStack.val = vecUndo
    editor.vectorEditor.redoStack.val = vecRedo

proc pendingHistoryPlan(inspector: InspectorVM; id: int): bool =
  id > 0 and inspector.pendingSourceEdits.val.anyIt(it.historyId == id)

proc sourceHistoryStep[T](inspector: InspectorVM; undoStack, redoStack: seq[T];
    redo: bool): InspectorHistoryStep =
  ## How the top entry of a component-property, foundation or vector history
  ## is undone or redone. The same decision as `inspectorHistoryStep`, minus
  ## the inspector-only cases.
  let stack = if redo: redoStack else: undoStack
  if stack.len == 0:
    return InspectorHistoryStep(kind: ihsNone)
  let entry = stack[^1]
  if inspector.pendingHistoryPlan(entry.sourceEdit.historyId):
    # Its last plan never reached disk; withdrawing it is the whole step.
    return InspectorHistoryStep(kind: ihsDropPending, plan: entry.sourceEdit)
  if not redo:
    if entry.lastWrite.recorded and entry.lastWriteApplied:
      return InspectorHistoryStep(kind: ihsRestoreWrite,
        plan: entry.restorePlan(redo = false))
    # Neither pending nor written: a later edit to the same slot replaced its
    # plan before it was written, so nothing of it is on disk to restore.
    return InspectorHistoryStep(kind: ihsDropPending, plan: entry.sourceEdit)
  if entry.lastWrite.recorded and not entry.lastWriteApplied:
    let stale = undoStack.staleRedoReceipt(entry)
    if stale.stale and entry.sourceEdit.expectedOldValue.len > 0:
      return InspectorHistoryStep(kind: ihsReplayPlan,
        plan: entry.sourceEdit.replayOverDiskValue(stale.diskValue))
    return InspectorHistoryStep(kind: ihsRestoreWrite,
      plan: entry.restorePlan(redo = true))
  InspectorHistoryStep(kind: ihsReplayPlan, plan: entry.sourceEdit)

proc applySourceHistoryStep(editor: EditorVM; step: InspectorHistoryStep;
    entryPlan: SourceEditPlan; replaceExisting: bool) =
  case step.kind
  of ihsDropPending:
    if entryPlan.historyId > 0:
      editor.inspector.dropPendingHistoryPlans(entryPlan.historyId)
    else:
      editor.inspector.removeJournaledSourceEdit(entryPlan)
  of ihsRestoreWrite:
    editor.inspector.journalSourceEdit(step.plan, replaceExisting = false)
  of ihsInvertPlan, ihsReplayPlan:
    editor.inspector.journalSourceEdit(step.plan,
      replaceExisting = replaceExisting)
  of ihsNone, ihsRefuse:
    discard
  editor.workspaceEditStage.val =
    if editor.inspector.pendingSourceEdits.val.len == 0: wesClean else: wesDirty
  editor.scheduleStagedWrite()

proc journalSupersededHistoryBelow[T](editor: EditorVM; stack: seq[T];
    plan: SourceEditPlan) =
  ## After undoing an entry, the previous entry for the same slot is current
  ## again. If its plan was replaced in the journal before it was written, its
  ## value is not on disk, so stage it again.
  for i in countdown(stack.high, 0):
    if stack[i].sourceEdit.sameSourceJournalSlot(plan):
      let below = stack[i]
      let id = below.sourceEdit.historyId
      if id > 0 and not (below.lastWrite.recorded and below.lastWriteApplied) and
          not editor.inspector.pendingHistoryPlan(id):
        editor.inspector.journalSourceEdit(below.sourceEdit)
        editor.workspaceEditStage.val = wesDirty
        editor.scheduleStagedWrite()
      return

proc actualConflictMatchesPlan(actual: CSSSourceConflict;
    plan: SourceEditPlan): bool =
  if actual.file != plan.file:
    return false
  if actual.property == plan.property:
    return true
  actual.property.len > 0 and actual.property in [
    plan.schemaKey, plan.tokenName, plan.variantKey, plan.conflictKey]

func sourceScopeChoiceLabel*(kind: SourceScopeChoiceKind): string

func sourceScopeConflictPhrase*(kind: SourceScopeChoiceKind): string =
  ## A source scope in plain words, for a sentence: "the pending edit to the
  ## shared class". The scope chip's own label (`sourceScopeChoiceLabel`,
  ## "Shared class", "Local instance") in the middle of a sentence; never
  ## the enum's name, which `$` would give.
  let label = sourceScopeChoiceLabel(kind)
  "the " & label[0].toLowerAscii & label[1 .. ^1]

proc detectSourceJournalConflicts*(inspector: InspectorVM;
    actualValues: seq[CSSSourceConflict]): seq[CSSSourceConflict] =
  ## Accepts project-owned current source values and reports mismatches.
  ## The actualValue field carries the value read from disk for any scope.
  var conflicts: seq[CSSSourceConflict] = @[]
  for plan in inspector.pendingSourceEdits.val:
    for actual in actualValues:
      # Compared as the writers compare it (`cssValueMatches`): the value's
      # layout in the source (line breaks, indentation, comments between its
      # parts) is not a change to it, and nor is an `!important` the editor
      # shows the value without -- unless it appeared or disappeared since the
      # edit was made (`SourceEditPlan.expectedPriority`), which is.
      if actual.actualConflictMatchesPlan(plan) and
          (not actual.actualValue.cssValueMatches(plan.expectedOldValue) or
            (plan.expectedPriority != dpUnknown and
              actual.actualValue.cssPriorityChange(
                plan.expectedPriority == dpImportant).len > 0)):
        conflicts.add CSSSourceConflict(
          file: plan.file,
          property: plan.property,
          expectedOldValue: plan.expectedOldValue,
          actualValue: actual.actualValue,
          message: "Source changed before the pending edit to " &
            sourceScopeConflictPhrase(plan.sourceScope) &
            " could be saved; retry after reloading or rebasing the source.")
  inspector.conflicts.val = conflicts
  if conflicts.len > 0:
    inspector.editDiagnostics.val = conflicts.mapIt(PropertyEditDiagnostic(
      kind: pedSourceConflict,
      message: it.message,
      file: it.file,
      line: 0,
      property: it.property))
  conflicts

proc detectCssSourceConflicts*(inspector: InspectorVM;
    actualValues: seq[CSSSourceConflict]): seq[CSSSourceConflict] =
  inspector.detectSourceJournalConflicts(actualValues)

proc saveCssPropertyEdits*(inspector: InspectorVM;
    adapter: SourceEditAdapter): bool {.discardable.} =
  if inspector.conflicts.val.len > 0:
    return false
  let total = inspector.pendingSourceEdits.val.len
  if total == 0:
    return true
  result = inspector.applyPendingSourceEdits(adapter) == total
  if result:
    inspector.markCssPropertyEditsSaved()

# ===========================================================================
# Foundation and component variant editor actions
# ===========================================================================

func sameTokenKey(a, b: string): bool =
  a.toLowerAscii() == b.toLowerAscii()

proc addStoryOnce(stories: var seq[StoryRef]; story: StoryRef) =
  if story.isEmptyStoryRef:
    return
  for existing in stories:
    if sameStory(existing, story):
      return
  stories.add story

proc parseHexChannel(hex: string; start: int): int =
  try:
    parseHexInt(hex[start .. start + 1])
  except ValueError:
    0

proc hexColorChannels(raw: string): tuple[ok: bool, r, g, b: int] =
  let text = raw.strip()
  if not text.startsWith("#"):
    return
  let hex = text[1 .. ^1]
  if hex.len == 3 and hex.allIt(it.isDigit or it.toLowerAscii() in {'a'..'f'}):
    return (true,
      parseHexInt($hex[0] & $hex[0]),
      parseHexInt($hex[1] & $hex[1]),
      parseHexInt($hex[2] & $hex[2]))
  if hex.len == 6 and hex.allIt(it.isDigit or it.toLowerAscii() in {'a'..'f'}):
    return (true, hex.parseHexChannel(0), hex.parseHexChannel(2),
      hex.parseHexChannel(4))

proc linearChannel(channel: int): float =
  let c = channel.float / 255.0
  if c <= 0.03928:
    c / 12.92
  else:
    pow((c + 0.055) / 1.055, 2.4)

proc relativeLuminance(raw: string): tuple[ok: bool, value: float] =
  let rgb = hexColorChannels(raw)
  if not rgb.ok:
    return
  (true, 0.2126 * linearChannel(rgb.r) + 0.7152 * linearChannel(rgb.g) +
    0.0722 * linearChannel(rgb.b))

proc contrastRatio(foreground, background: string): float =
  let fg = relativeLuminance(foreground)
  let bg = relativeLuminance(background)
  if not fg.ok or not bg.ok:
    return 0.0
  let lighter = max(fg.value, bg.value)
  let darker = min(fg.value, bg.value)
  (lighter + 0.05) / (darker + 0.05)

func hasSource(span: SourceSpan): bool =
  span.file.len > 0 and span.line > 0

func designDiagnostic(kind: DesignSchemaDiagnosticKind; message: string;
    file = ""; line = 0; property = ""; schemaKey = ""): DesignSchemaDiagnostic =
  DesignSchemaDiagnostic(
    kind: kind,
    message: message,
    file: file,
    line: line,
    property: property,
    schemaKey: schemaKey)

func findDesignNode(schema: DesignSystemSchema;
    key: string): tuple[ok: bool, node: DesignSchemaNode] =
  for node in schema.nodes:
    if node.key == key:
      return (true, node)

func sourceOwnershipPlanKind(ownership: DesignSourceOwnership;
    node: DesignSchemaNode): CSSSourcePlanKind =
  if ownership.fallbackAllowed:
    return cspInlineStyleUpdate
  if ownership.tailwindUtilities.len > 0:
    return cspTailwindClassReplacement
  case node.kind
  of dsnFoundation, dsnSemanticToken, dsnComponentToken:
    cspTokenUpdate
  of dsnClassDefinition, dsnStyleDefinition, dsnStoryFixture,
      dsnComponentVariant, dsnComponentState, dsnDensityMode,
      dsnResponsiveMode:
    cspStructuredSchemaUpdate

func ownershipMatches(ownership: DesignSourceOwnership; element: ElementRef;
    prop: PropertyInfo): bool =
  if ownership.property != prop.name:
    return false
  if ownership.elementSourceKey.len > 0 and
      ownership.elementSourceKey notin [element.sourceKey, element.id]:
    return false
  if ownership.domPath.len > 0 and element.domPath.len > 0 and
      ownership.domPath != element.domPath:
    return false
  if ownership.schemaKey.len > 0 and ownership.schemaKey in [
      prop.schemaKey, prop.tokenName, prop.variantKey, element.schemaKey]:
    return true
  if ownership.nodeKey.len > 0 and ownership.nodeKey in [
      prop.schemaKey, prop.tokenName, prop.variantKey, element.schemaKey]:
    return true
  ownership.elementSourceKey.len > 0 or ownership.domPath.len > 0

func designSourceOwnershipIsAmbiguous*(schema: DesignSystemSchema;
    element: ElementRef; prop: PropertyInfo): bool =
  ## Presentation requires known selectors and agreement on the owner node
  ## and destination. Match using the writer's existing predicate;
  ## leave its first-match admission/resolution behavior unchanged.
  var seen = false
  var ownerKey: string
  var destination: DesignSourceOwnership
  for ownership in schema.sourceOwnership:
    if not ownership.ownershipMatches(element, prop): continue
    # The legacy matcher accepts an unspecified selected path. Presentation
    # cannot treat that as proof of this path-scoped owner, even when another
    # alias matches; retain the writer predicate's behavior unchanged.
    if ownership.domPath.len > 0 and element.domPath.len == 0: return true
    let key = if ownership.nodeKey.len > 0: ownership.nodeKey else: ownership.schemaKey
    let node = schema.findDesignNode(key)
    if not node.ok: return true
    for candidate in schema.nodes:
      if candidate.key == key and candidate != node.node: return true
    var target = ownership
    # These fields select the edge; they are not the authored destination.
    # Redundant aliases to the same node/destination retain its known owner.
    target.elementSourceKey = ""
    target.domPath = ""
    target.property = ""
    target.schemaKey = ""
    target.nodeKey = ""
    # Writer availability does not change the known owner destination.
    target.unstructuredViewCode = false
    if seen and (key != ownerKey or target != destination): return true
    seen = true
    ownerKey = key
    destination = target

func validateDesignSystemSchema*(schema: DesignSystemSchema): seq[
    DesignSchemaDiagnostic] =
  if schema.schemaVersion <= 0 or schema.schemaVersion > 1:
    result.add designDiagnostic(dsdUnsupportedSchemaVersion,
      "Design-system schema version must be 1 for this framework contract.")
  if schema.projectId.len == 0 or schema.ownerPackage.len == 0:
    result.add designDiagnostic(dsdMissingProjectOwner,
      "Design-system schema must identify the project-owned package.")

  for node in schema.nodes:
    if node.key.len == 0:
      result.add designDiagnostic(dsdMissingSourceOwnership,
        "Design-system schema nodes require stable keys.",
        node.sourceSpan.file, node.sourceSpan.line, node.property, node.key)
    if not node.sourceSpan.hasSource:
      result.add designDiagnostic(dsdMissingSourceSpan,
        "Design-system schema node needs a project-owned source span.",
        node.sourceSpan.file, node.sourceSpan.line, node.property, node.key)
    for mode in node.modeValues:
      if not mode.sourceSpan.hasSource:
        result.add designDiagnostic(dsdMissingModeSource,
          "Token mode '" & mode.name & "' needs a project-owned source span.",
          mode.sourceSpan.file, mode.sourceSpan.line, node.property, node.key)

  for ownership in schema.sourceOwnership:
    if ownership.property.len == 0 or
        (ownership.schemaKey.len == 0 and ownership.nodeKey.len == 0):
      result.add designDiagnostic(dsdMissingSourceOwnership,
        "Source ownership entries require a property and schema node.",
        ownership.sourceSpan.file, ownership.sourceSpan.line,
        ownership.property, ownership.schemaKey)
    if ownership.unstructuredViewCode:
      result.add designDiagnostic(dsdUnstructuredViewCode,
        "Property is buried in unstructured view code and needs migration before precise editing.",
        if ownership.generatedViewFile.len > 0: ownership.generatedViewFile
        else: ownership.sourceSpan.file,
        if ownership.generatedViewLine > 0: ownership.generatedViewLine
        else: ownership.sourceSpan.line,
        ownership.property,
        if ownership.nodeKey.len > 0: ownership.nodeKey else: ownership.schemaKey)

func resolveDesignSourceOwnership*(schema: DesignSystemSchema;
    element: ElementRef; property: string): DesignSourceOwnershipReport =
  result.property = property
  var prop = PropertyInfo()
  var foundProperty = false
  for candidate in element.properties:
    if candidate.name == property:
      prop = candidate
      foundProperty = true
      break

  if not foundProperty:
    result.diagnostics.add designDiagnostic(dsdMissingSourceOwnership,
      "Can't change " & propertyLabel(property) & " on this element.",
      element.sourceFile, element.sourceLine, property, element.schemaKey)
    return

  for ownership in schema.sourceOwnership:
    if not ownership.ownershipMatches(element, prop):
      continue
    let key = if ownership.nodeKey.len > 0: ownership.nodeKey
      else: ownership.schemaKey
    let found = schema.findDesignNode(key)
    if not found.ok:
      result.diagnostics.add designDiagnostic(dsdMissingSourceOwnership,
        "Source ownership points at an unknown design schema node.",
        ownership.sourceSpan.file, ownership.sourceSpan.line,
        ownership.property, key)
      return
    result.ok = not ownership.unstructuredViewCode
    result.nodeKey = found.node.key
    result.schemaNode = found.node
    result.ownership = ownership
    result.planKind = ownership.sourceOwnershipPlanKind(found.node)
    if ownership.unstructuredViewCode:
      result.diagnostics.add designDiagnostic(dsdUnstructuredViewCode,
        "Property is buried in unstructured view code and needs migration before precise editing.",
        if ownership.generatedViewFile.len > 0: ownership.generatedViewFile
        else: ownership.sourceSpan.file,
        if ownership.generatedViewLine > 0: ownership.generatedViewLine
        else: ownership.sourceSpan.line,
        property, found.node.key)
    return

  result.diagnostics.add designDiagnostic(dsdMissingSourceOwnership,
    "No source ownership edge maps property '" & property & "' to the project schema.",
    prop.sourceFile, prop.sourceLine, property, prop.schemaKey)

proc resolveDesignSourceOwnership*(editor: EditorVM;
    property: string): DesignSourceOwnershipReport =
  resolveDesignSourceOwnership(editor.designSystemSchema.val,
    editor.inspector.selectedElement.val, property)

func layoutControlCapabilities*(family: LayoutControlFamily): seq[
    LayoutControlCapability] =
  result = @[lccSourceRoutedPlan]
  case family
  of lcfFlexAutoLayout:
    result.add @[
      lccFlexDirection, lccFlexWrap, lccGap, lccPadding, lccAlign,
      lccJustify, lccDistribution, lccHugFillFixedSizing, lccChildOrder,
      lccPerChildAlignment]
  of lcfGrid:
    result.add @[
      lccGridTemplateTracks, lccGridGap, lccGridPlacement,
      lccGridAutoFlow, lccGridNamedAreas]
  of lcfConstraints:
    result.add @[
      lccConstraints, lccMinMax, lccIntrinsicContentSizing, lccAspectRatio,
      lccOverflowStrategy]
  of lcfResponsiveOverride:
    result.add @[lccBreakpointScopedOverride, lccProjectDefinedMode]
  of lcfCanvasGuide:
    result.add @[
      lccSpacingMeasurement, lccGapOverlay, lccAlignHandle, lccResizeHandle,
      lccSnapLine, lccLayoutDiagnostic]

func responsiveEditModes*(schema: DesignSystemSchema): seq[ResponsiveEditMode] =
  result = @[
    ResponsiveEditMode(key: "desktop", label: "Desktop", kind: rmkDesktop),
    ResponsiveEditMode(key: "tablet", label: "Tablet", kind: rmkTablet),
    ResponsiveEditMode(key: "mobile", label: "Mobile", kind: rmkMobile)
  ]
  for node in schema.nodes:
    if node.kind == dsnResponsiveMode:
      let key =
        if node.key.len > 0: node.key
        elif node.value.len > 0: node.value
        else: node.name
      if key.len > 0 and not result.anyIt(it.key == key):
        result.add ResponsiveEditMode(key: key, label: node.name,
          kind: rmkProjectDefined, sourceSpan: node.sourceSpan)

func layoutModeKey*(viewport: PreviewViewport): string =
  ## Slug used to index per-viewport design-system overrides. Picks the
  ## stable preset slug so existing schema files continue to resolve.
  case viewport.kind
  of pvkDesktop, pvkLaptop, pvkWide, pvkUltrawide: "desktop"
  of pvkTablet: "tablet"
  of pvkPhone, pvkPhoneSm, pvkPhoneXl: "mobile"
  of pvkTui80x24, pvkTui120x40: "tui"
  of pvkCustom:
    if viewport.slug.len > 0: viewport.slug else: "custom"

func layoutCommand*(family: LayoutControlFamily; property, value: string;
    scope = pesLocal; modeKey = ""; childSourceKey = "";
    sourceBackedOnly = true): LayoutControlCommand =
  LayoutControlCommand(
    family: family,
    property: property,
    value: value,
    scope: scope,
    modeKey: modeKey,
    childSourceKey: childSourceKey,
    sourceBackedOnly: sourceBackedOnly)

func propertyDiagnosticFromDesign(kind: PropertyEditDiagnosticKind;
    message: string; design: DesignSchemaDiagnostic): PropertyEditDiagnostic =
  PropertyEditDiagnostic(
    kind: kind,
    message: message,
    file: design.file,
    line: design.line,
    property: design.property)

proc planLayoutControlEdit*(schema: DesignSystemSchema; element: ElementRef;
    command: LayoutControlCommand;
    foundationTokens: seq[FoundationTokenEntry] = @[]): LayoutControlPlan =
  result.command = command
  result.capabilities = layoutControlCapabilities(command.family)
  if command.family == lcfResponsiveOverride:
    result.capabilities.add layoutControlCapabilities(lcfFlexAutoLayout)
  var ownership = resolveDesignSourceOwnership(schema, element,
    command.property)
  if command.modeKey.len > 0:
    for candidate in schema.sourceOwnership:
      if candidate.property != command.property:
        continue
      if candidate.elementSourceKey.len > 0 and
          candidate.elementSourceKey notin [element.sourceKey, element.id]:
        continue
      let key = if candidate.nodeKey.len > 0: candidate.nodeKey
        else: candidate.schemaKey
      if command.modeKey notin key:
        continue
      let found = schema.findDesignNode(key)
      if found.ok:
        ownership = DesignSourceOwnershipReport(ok: not candidate.unstructuredViewCode,
          property: command.property,
          nodeKey: found.node.key,
          schemaNode: found.node,
          ownership: candidate,
          planKind: candidate.sourceOwnershipPlanKind(found.node))
      break
  result.ownership = ownership
  if command.sourceBackedOnly and not ownership.ok:
    for d in ownership.diagnostics:
      result.diagnostics.add propertyDiagnosticFromDesign(
        pedSchemaViolation,
        if d.message.len > 0: d.message
        else: "Layout control requires a source-backed schema owner.",
        d)
    if result.diagnostics.len == 0:
      result.diagnostics.add PropertyEditDiagnostic(
        kind: pedSchemaViolation,
        message: "Layout control requires a source-backed schema owner.",
        file: element.sourceFile,
        line: element.sourceLine,
        property: command.property)
    return

  var prop = PropertyInfo()
  var foundProperty = false
  if command.modeKey.len > 0:
    for candidate in element.properties:
      if candidate.name == command.property and
          candidate.variantKey == command.modeKey:
        prop = candidate
        foundProperty = true
        break
    if not foundProperty:
      for candidate in element.properties:
        if candidate.name == command.property and candidate.variantKey.len == 0:
          prop = candidate
          foundProperty = true
          break
  else:
    for candidate in element.properties:
      if candidate.name == command.property:
        prop = candidate
        foundProperty = true
        break
  if not foundProperty:
    prop = PropertyInfo(
      name: command.property,
      value: "",
      origin: poInherited,
      originDetail: "layout-control-addition",
      sourceFile: element.sourceFile,
      sourceLine: element.sourceLine,
      schemaKey: if ownership.nodeKey.len > 0: ownership.nodeKey else: element.schemaKey,
      variantKey: command.modeKey,
      directStyleAllowed: not command.sourceBackedOnly)

  var routedProp = prop
  if ownership.ok:
    routedProp.sourceFile =
      if ownership.ownership.sourceSpan.file.len > 0:
        ownership.ownership.sourceSpan.file
      else:
        prop.sourceFile
    routedProp.sourceLine =
      if ownership.ownership.sourceSpan.line > 0:
        ownership.ownership.sourceSpan.line
      else:
        prop.sourceLine
    routedProp.schemaKey = ownership.nodeKey
    routedProp.originDetail =
      case ownership.schemaNode.kind
      of dsnFoundation, dsnSemanticToken, dsnComponentToken:
        "layout-token:" & ownership.nodeKey
      of dsnClassDefinition:
        "layout-class:" & ownership.ownership.cssModuleClass
      of dsnStyleDefinition:
        "layout-style:" & ownership.nodeKey
      of dsnStoryFixture:
        "layout-fixture:" & ownership.nodeKey
      of dsnResponsiveMode:
        "layout-responsive:" & ownership.nodeKey
      else:
        "layout-schema:" & ownership.nodeKey
    if command.modeKey.len > 0:
      routedProp.variantKey = command.modeKey

  let request = PropertyEditRequest(property: command.property,
    newValue: command.value, kind: pekLayout, scope: command.scope,
    origin: peoInspector)
  let normalized = parseCssPropertyValue(command.property, command.value)
  let diagnostics = routedProp.validateCssPropertyValue(request, normalized) &
    unknownDesignTokenDiagnostics(schema, foundationTokens, routedProp, normalized)
  if diagnostics.len > 0:
    result.diagnostics = diagnostics
    return

  var plan = routedProp.sourcePlan(request)
  if ownership.ok:
    plan.planKind = ownership.planKind
    plan.schemaKey = ownership.nodeKey
    plan.tokenName =
      if ownership.schemaNode.kind in {dsnFoundation, dsnSemanticToken,
          dsnComponentToken}: ownership.nodeKey
      else:
        routedProp.tokenName
    plan.file = routedProp.sourceFile
    plan.line = routedProp.sourceLine
    plan.originDetail = routedProp.originDetail
    plan.regeneratorHook =
      if plan.planKind in {cspStructuredSchemaUpdate, cspTokenUpdate}:
        "regenerate-layout-source"
      else:
        ""
  if command.modeKey.len > 0:
    plan.variantKey = command.modeKey
    plan.conflictKey = plan.file & ":" & $plan.line & ":" & plan.property &
      ":" & command.modeKey
  result.ok = true
  result.sourceEdit = plan

proc planLayoutControlEdit*(editor: EditorVM;
    command: LayoutControlCommand): LayoutControlPlan =
  planLayoutControlEdit(editor.designSystemSchema.val,
    editor.inspector.selectedElement.val, command,
    editor.foundations.tokens.val)

proc planResponsiveLayoutOverride*(editor: EditorVM; modeKey, property,
    value: string; family = lcfResponsiveOverride): LayoutControlPlan =
  editor.planLayoutControlEdit(layoutCommand(family, property, value,
    pesLocal, modeKey = modeKey, sourceBackedOnly = true))

proc applyResponsiveLayoutOverride*(editor: EditorVM; modeKey, property,
    value: string; family = lcfResponsiveOverride): LayoutControlPlan {.discardable.} =
  result = editor.planResponsiveLayoutOverride(modeKey, property, value, family)
  if not result.ok:
    editor.inspector.editDiagnostics.val = result.diagnostics
    return

  var element = editor.inspector.selectedElement.val
  var index = -1
  for i, prop in element.properties:
    if prop.name == property and prop.variantKey == modeKey:
      index = i
      break
  if index >= 0:
    element.properties[index].value = result.sourceEdit.newValue
  else:
    element.properties.add PropertyInfo(
      name: property,
      value: result.sourceEdit.newValue,
      origin: poConstant,
      originDetail: result.sourceEdit.originDetail,
      sourceFile: result.sourceEdit.file,
      sourceLine: result.sourceEdit.line,
      schemaKey: result.sourceEdit.schemaKey,
      variantKey: modeKey)
  editor.inspector.selectedElement.val = element
  let sourceEdit = result.sourceEdit
  editor.inspector.journalSourceEdit(sourceEdit)
  editor.workspaceEditStage.val = wesDirty
  editor.inspector.editDiagnostics.val = @[]

func directCanvasFamily(kind: DirectCanvasOperationKind;
    property: string): LayoutControlFamily =
  let prop = property.normalizedCssName()
  case kind
  of dcokResize:
    if prop in ["width", "height", "min-width", "min-height", "max-width",
        "max-height", "aspect-ratio", "flex" & "-basis"]:
      lcfConstraints
    else:
      lcfCanvasGuide
  of dcokSpacing, dcokReorder:
    lcfFlexAutoLayout
  of dcokInlineText, dcokContextCommand:
    lcfCanvasGuide

func directCanvasPropertyFor(command: DirectCanvasContextCommand): string =
  case command
  of dcccCopyStyles, dcccPasteStyles:
    "style"
  of dcccReset:
    "reset"
  of dcccDetach:
    "class"
  of dcccPromote:
    "style"
  of dcccCreateVariant:
    "variant"
  of dcccWrap:
    "wrapper"
  of dcccDuplicate:
    "duplicate"
  of dcccDelete:
    "delete"
  of dcccOpenSource:
    "source"
  of dcccAskAi:
    "ai-selection"

func firstProperty(element: ElementRef): PropertyInfo =
  if element.properties.len > 0:
    element.properties[0]
  else:
    PropertyInfo(name: "selection", value: "", origin: poInherited,
      originDetail: "direct-canvas-selection", sourceFile: element.sourceFile,
      sourceLine: element.sourceLine, schemaKey: element.schemaKey,
      directStyleAllowed: true)

func propertyOrDefault(element: ElementRef; property, fallback: string): PropertyInfo =
  for prop in element.properties:
    if prop.name == property:
      return prop
  PropertyInfo(name: property, value: fallback, origin: poInherited,
    originDetail: "direct-canvas:" & property, sourceFile: element.sourceFile,
    sourceLine: element.sourceLine, schemaKey: element.schemaKey & "." & property,
    directStyleAllowed: true)

const ReadOnlySourceRefusal = "This project is view-only, so changes cannot be saved."

proc stagedWriteRefusal(editor: EditorVM): string =
  ## Why an edit staged into the source journal (a canvas gesture, a
  ## component property or state, a foundation token, a vector edit) can
  ## never be written here, or "".
  ##
  ## A native-inspector composition (`hasAsyncSourceProject`) writes through
  ## its native worker, and only from the inspector's property fields
  ## (`inspectorSourceCommit`); it has no workspace edit adapter, and every
  ## write of the journal goes through one (`requireWorkspaceAdapter`). An
  ## edit staged there was previewed, put in history and left pending, and
  ## since nothing could write it nothing was scheduled: it stayed dirty with
  ## no report. Editor spec "Saving": a refusal the editor can know at the
  ## act is made at the act, so it is refused before the preview, the
  ## history or the journal move.
  ##
  ## A catalog-only composition (no native inspector, no adapter) is not
  ## refused: it keeps preview-only edits by design and claims no source
  ## persistence (spec "Native project source capabilities").
  if editor.hasAsyncSourceProject and editor.workspaceEditAdapter.isNil:
    return "This project's native source writer changes source only " &
      "through the inspector's property fields; this edit cannot be " &
      "written. Nothing was changed."
  ## The reason a row's commit gives in a workspace read-only for source
  ## changes (`property_commit.commitInspectorValue`); a canvas gesture gives
  ## the same one.

proc stageDirectCanvasPlan(editor: EditorVM; operation: DirectCanvasOperation;
    beforeElement, afterElement: ElementRef; prop: PropertyInfo;
    plan: SourceEditPlan): DirectCanvasOperationResult =
  # The questions a row's commit asks at the act (`sourcePlanCommitRefusal`:
  # the schema admission, the writer's own statement, a rule another
  # declaration overrides for the element), asked of the plan the gesture
  # stages, before anything is staged.
  let refusal = editor.sourcePlanCommitRefusal(plan)
  if refusal.len > 0:
    result = DirectCanvasOperationResult(ok: false, operation: operation,
      diagnostics: @[PropertyEditDiagnostic(kind: pedSchemaViolation,
        message: refusal & " Nothing was changed.", file: plan.file,
        line: plan.line, property: plan.property)])
    editor.inspector.editDiagnostics.val = result.diagnostics
    return
  let record = EditRecord(
    file: plan.file,
    line: plan.line,
    property: plan.property,
    oldValue: plan.oldValue,
    newValue: plan.newValue,
    origin: prop.origin,
    originDetail: plan.originDetail,
    scope: plan.scope,
    isShared: plan.scope == pesShared,
    editOrigin: peoInspector,
    sourcePlanKind: plan.planKind)
  var plan = plan
  editor.inspector.stampHistoryEntry(plan)
  editor.inspector.inheritUnwrittenExpectation(plan)
  plan = editor.withRecordedPriority(plan)
  editor.inspector.selectedElement.val = afterElement
  editor.inspector.journalSourceEdit(plan)
  editor.inspector.undoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[
      CSSPropertyEditTransaction] =
    result = prev
    result.add CSSPropertyEditTransaction(record: record,
      sourceEdit: plan, beforeElement: beforeElement,
      afterElement: afterElement)
  editor.inspector.redoStack.val = @[]
  editor.inspector.editDiagnostics.val = @[]
  editor.workspaceEditStage.val = wesDirty
  editor.workspaceEditDiagnostics.val = @[]
  editor.chat.accumulatedEdits.update proc(prev: seq[EditRecord]): seq[EditRecord] =
    result = prev
    result.add record
  DirectCanvasOperationResult(ok: true, operation: operation,
    sourceEdit: plan, measurement: operation.measurement)

proc planOwnedDirectSourceEdit(editor: EditorVM; operation: DirectCanvasOperation;
    prop: PropertyInfo): tuple[ok: bool, plan: SourceEditPlan,
      diagnostics: seq[PropertyEditDiagnostic]] =
  let ownership = editor.resolveDesignSourceOwnership(operation.property)
  if not ownership.ok:
    for d in ownership.diagnostics:
      result.diagnostics.add propertyDiagnosticFromDesign(pedSchemaViolation,
        if d.message.len > 0: d.message
        else: "Direct canvas operation requires source ownership.", d)
    return
  let file =
    if ownership.ownership.sourceSpan.file.len > 0:
      ownership.ownership.sourceSpan.file
    else:
      prop.sourceFile
  let line =
    if ownership.ownership.sourceSpan.line > 0:
      ownership.ownership.sourceSpan.line
    else:
      prop.sourceLine
  let oldValue =
    if operation.oldValue.len > 0: operation.oldValue
    elif prop.value.len > 0: prop.value
    else: ownership.schemaNode.value
  let prefix =
    case operation.kind
    of dcokInlineText:
      "direct-inline-text:"
    of dcokReorder:
      "direct-reorder:"
    of dcokContextCommand:
      "direct-context:"
    of dcokResize:
      "direct-resize:"
    of dcokSpacing:
      "direct-spacing:"
  let planKind =
    if ownership.schemaNode.kind in {dsnFoundation, dsnSemanticToken,
        dsnComponentToken}: cspTokenUpdate
    else:
      ownership.planKind
  result.plan = SourceEditPlan(
    file: file,
    line: line,
    property: operation.property,
    oldValue: oldValue,
    newValue: operation.value.strip(),
    originDetail: prefix & ownership.nodeKey,
    scope: pesShared,
    sourceScope: if planKind == cspTokenUpdate: sskComponentToken else: sskSharedClass,
    planKind: planKind,
    schemaKey: ownership.nodeKey,
    tokenName: if planKind == cspTokenUpdate: ownership.nodeKey else: prop.tokenName,
    variantKey: prop.variantKey,
    reversible: true,
    previewBefore: operation.property & ": " & oldValue,
    previewAfter: operation.property & ": " & operation.value.strip(),
    formatterHook: "format-direct-canvas-edit",
    regeneratorHook:
      if planKind in {cspStructuredSchemaUpdate, cspTokenUpdate}:
        "regenerate-direct-canvas-source"
      else:
        "",
    conflictKey: file & ":" & $line & ":" & operation.property & ":" &
      $operation.kind,
    expectedOldValue:
      if prop.originDetail.startsWith("iframe-dom:"): "" else: oldValue)
  result.ok = true

proc stageDirectCanvasOperation(editor: EditorVM;
    operation: DirectCanvasOperation): DirectCanvasOperationResult =
  ## Route iframe direct manipulation into the same source-backed journal used
  ## by inspector edits. Schema ownership wins; DOM-style fallback is used only
  ## for consumer previews that expose a generic source-map adapter.
  let beforeElement = editor.inspector.selectedElement.val
  if beforeElement.tag.len == 0:
    result = DirectCanvasOperationResult(ok: false, operation: operation,
      diagnostics: @[PropertyEditDiagnostic(kind: pedMissingSelection,
        message: "Select an element before using direct canvas editing.",
        file: beforeElement.sourceFile, line: beforeElement.sourceLine,
        property: operation.property)])
    editor.inspector.editDiagnostics.val = result.diagnostics
    return

  var op = operation
  if op.property.len == 0 and op.kind == dcokContextCommand:
    op.property = op.command.directCanvasPropertyFor()
  if op.property.len == 0:
    op.property = "style"

  # A gesture or command that stages a source edit is refused at the act in a
  # workspace that is read-only for source changes, as a row's commit is
  # (`property_commit.commitInspectorValue`), with the row's reason: staging
  # an edit that can never be written would put it in the preview, the
  # history and the journal first (editor spec "Saving"). Commands that stage
  # nothing themselves (Open source, Duplicate, Ask AI, Copy styles, ...)
  # are not.
  let stages = op.kind != dcokContextCommand or
    op.command in {dcccPasteStyles, dcccReset, dcccDetach, dcccPromote, dcccWrap}
  # And where nothing can write what it would stage (`stagedWriteRefusal`).
  let refusal =
    if not stages: ""
    elif not editor.workspacePermissions.val.writeSource: ReadOnlySourceRefusal
    else: editor.stagedWriteRefusal()
  if refusal.len > 0:
    result = DirectCanvasOperationResult(ok: false, operation: op,
      diagnostics: @[PropertyEditDiagnostic(kind: pedSchemaViolation,
        message: refusal, file: beforeElement.sourceFile,
        line: beforeElement.sourceLine, property: op.property)])
    editor.inspector.editDiagnostics.val = result.diagnostics
    return

  case op.kind
  of dcokResize, dcokSpacing, dcokReorder:
    let family = directCanvasFamily(op.kind, op.property)
    let planned = editor.planLayoutControlEdit(layoutCommand(family,
      op.property, op.value, pesLocal,
      childSourceKey = op.sourceKey, sourceBackedOnly = true))
    if planned.ok:
      var afterElement = beforeElement
      var index = -1
      for i, candidate in afterElement.properties:
        if candidate.name == op.property:
          index = i
          break
      var prop = beforeElement.propertyOrDefault(op.property,
        planned.sourceEdit.oldValue)
      prop.sourceFile = planned.sourceEdit.file
      prop.sourceLine = planned.sourceEdit.line
      prop.schemaKey = planned.sourceEdit.schemaKey
      prop.originDetail = planned.sourceEdit.originDetail
      prop.value = planned.sourceEdit.newValue
      if index >= 0:
        afterElement.properties[index] = prop
      else:
        afterElement.properties.add prop
      return editor.stageDirectCanvasPlan(op, beforeElement, afterElement, prop,
        planned.sourceEdit)

    if editor.designSystemSchema.val.sourceOwnership.len > 0:
      result = DirectCanvasOperationResult(ok: false, operation: op,
        diagnostics: planned.diagnostics)
      editor.inspector.editDiagnostics.val = planned.diagnostics
      return

    let fallback = editor.editInspectorProperty(PropertyEditRequest(
      property: op.property, newValue: op.value, kind: pekLayout,
      scope: pesLocal, origin: peoInspector))
    return DirectCanvasOperationResult(
      ok: fallback.status == pesAccepted,
      operation: op,
      sourceEdit: fallback.sourceEdit,
      diagnostics: fallback.diagnostics,
      measurement: op.measurement)

  of dcokInlineText:
    let prop = beforeElement.propertyOrDefault(op.property, op.oldValue)
    let owned = editor.planOwnedDirectSourceEdit(op, prop)
    if not owned.ok:
      let fallback = editor.editInspectorProperty(PropertyEditRequest(
        property: op.property, newValue: op.value, kind: pekState,
        scope: pesLocal, origin: peoInspector))
      return DirectCanvasOperationResult(
        ok: fallback.status == pesAccepted,
        operation: op,
        sourceEdit: fallback.sourceEdit,
        diagnostics: fallback.diagnostics,
        measurement: op.measurement)
    var afterElement = beforeElement
    var index = -1
    for i, candidate in afterElement.properties:
      if candidate.name == op.property:
        index = i
        break
    var routedProp = prop
    routedProp.value = owned.plan.newValue
    routedProp.sourceFile = owned.plan.file
    routedProp.sourceLine = owned.plan.line
    routedProp.schemaKey = owned.plan.schemaKey
    routedProp.originDetail = owned.plan.originDetail
    if index >= 0:
      afterElement.properties[index] = routedProp
    else:
      afterElement.properties.add routedProp
    result = editor.stageDirectCanvasPlan(op, beforeElement, afterElement, routedProp,
      owned.plan)

  of dcokContextCommand:
    case op.command
    of dcccOpenSource:
      let state = editor.runEditorCommand(eckOpenSource)
      result = DirectCanvasOperationResult(ok: state.status == ecsSucceeded,
        operation: op, commandState: state)
    of dcccCreateVariant:
      let state = editor.runEditorCommand(eckCreateVariant)
      result = DirectCanvasOperationResult(ok: state.status == ecsSucceeded,
        operation: op, commandState: state)
    of dcccDuplicate:
      let state = editor.runEditorCommand(eckDuplicate)
      result = DirectCanvasOperationResult(ok: state.status == ecsSucceeded,
        operation: op, commandState: state)
    of dcccDelete:
      let state = editor.runEditorCommand(eckDelete)
      result = DirectCanvasOperationResult(ok: state.status == ecsSucceeded,
        operation: op, commandState: state)
    of dcccAskAi:
      let target =
        if beforeElement.ancestors.len > 0: beforeElement.ancestors.join(" > ")
        else: beforeElement.tag
      editor.chat.inputText.val =
        (if editor.chat.inputText.val.strip.len > 0:
          editor.chat.inputText.val.strip & "\n"
        else:
          "") & "Ask AI about selection: " & target
      editor.editMode.val = emComment
      result = DirectCanvasOperationResult(ok: true, operation: op)
    of dcccCopyStyles:
      let prop = beforeElement.firstProperty()
      result = DirectCanvasOperationResult(ok: true, operation: DirectCanvasOperation(
        kind: dcokContextCommand, command: dcccCopyStyles,
        property: prop.name, value: prop.value,
        sourceKey: beforeElement.sourceKey))
    of dcccPasteStyles, dcccReset, dcccDetach, dcccPromote, dcccWrap:
      var property = op.property
      if property in ["", "style", "reset", "class", "wrapper"]:
        property = beforeElement.firstProperty().name
      var value = op.value
      if op.command == dcccReset and value.len == 0:
        value = op.oldValue
      if value.len == 0:
        value = beforeElement.firstProperty().value
      let prop = beforeElement.propertyOrDefault(property, op.oldValue)
      let owned = editor.planOwnedDirectSourceEdit(DirectCanvasOperation(
        kind: dcokContextCommand, command: op.command, property: property,
        value: value, oldValue: prop.value, sourceKey: op.sourceKey,
        measurement: op.measurement), prop)
      if owned.ok:
        var afterElement = beforeElement
        for i, candidate in afterElement.properties:
          if candidate.name == property:
            afterElement.properties[i].value = owned.plan.newValue
            afterElement.properties[i].originDetail = owned.plan.originDetail
            afterElement.properties[i].schemaKey = owned.plan.schemaKey
        return editor.stageDirectCanvasPlan(op, beforeElement, afterElement,
          prop, owned.plan)
      let fallback = editor.editInspectorProperty(PropertyEditRequest(
        property: property, newValue: value,
        kind: if cssPropertyCategory(property) in {cpcLayout, cpcFlexGrid}: pekLayout else: pekCss,
        scope: pesLocal, origin: peoInspector))
      result = DirectCanvasOperationResult(ok: fallback.status == pesAccepted,
        operation: op, sourceEdit: fallback.sourceEdit,
        diagnostics: fallback.diagnostics)

proc applyDirectCanvasOperation*(editor: EditorVM;
    operation: DirectCanvasOperation): DirectCanvasOperationResult {.discardable.} =
  ## A canvas gesture or context command is a commit like an inspector row:
  ## what it stages is written automatically. Context commands that run
  ## another editor command (Duplicate, Open source, ...) stage nothing
  ## themselves, and `noteCommitForAutoSave` schedules only when something is
  ## staged.
  result = editor.stageDirectCanvasOperation(operation)
  if result.ok:
    # A canvas gesture's value is on screen only as the frame's own hold (an
    # inline style, the edited text, the moved node): the preview keeps no
    # record of it, and a rebuild of the frame from `preview.current` loses
    # it. So its write must reload the preview from the written source, even
    # when the same write carries a commit or an undo that showed its value
    # (`previewMissesPendingEdits`). Without this, an undo and a resize
    # written together requested no reload, and View then Edit showed the
    # width from before the resize while the file held the new one.
    if result.sourceEdit.property.len > 0:
      editor.previewMissesPendingEdits.val = true
    editor.scheduleStagedWrite()

proc applyDirectCanvasResize*(editor: EditorVM; property,
    value: string): DirectCanvasOperationResult {.discardable.} =
  editor.applyDirectCanvasOperation(DirectCanvasOperation(kind: dcokResize,
    property: property, value: value))

proc applyDirectCanvasSpacing*(editor: EditorVM; property,
    value: string): DirectCanvasOperationResult {.discardable.} =
  editor.applyDirectCanvasOperation(DirectCanvasOperation(kind: dcokSpacing,
    property: property, value: value))

proc applyDirectCanvasInlineText*(editor: EditorVM;
    value: string): DirectCanvasOperationResult {.discardable.} =
  editor.applyDirectCanvasOperation(DirectCanvasOperation(kind: dcokInlineText,
    property: "text", value: value))

func designReviewRank(level: DesignSchemaReviewLevel): int =
  case level
  of dsrlNone: 0
  of dsrlLocal: 1
  of dsrlShared: 2
  of dsrlAccessibility: 3
  of dsrlDesignSystem: 4

func strongestReviewLevel(a, b: DesignSchemaReviewLevel): DesignSchemaReviewLevel =
  if b.designReviewRank > a.designReviewRank: b else: a

proc designSchemaImpact*(schema: DesignSystemSchema;
    schemaKey: string): DesignSchemaImpact =
  let found = schema.findDesignNode(schemaKey)
  result.schemaKey = schemaKey
  if not found.ok:
    result.diagnostics.add designDiagnostic(dsdMissingSourceOwnership,
      "Unknown design schema node '" & schemaKey & "'.", schemaKey = schemaKey)
    return

  let node = found.node
  result.affectedStories = node.stories
  result.affectedComponents = node.components
  result.affectedPages = node.pages
  result.modes = node.modeValues
  result.minContrast = node.minContrast
  result.accessibilityImpact = node.accessibilityImpact
  result.reviewLevel = node.reviewLevel

  for ownership in schema.sourceOwnership:
    if ownership.nodeKey == schemaKey or ownership.schemaKey == schemaKey:
      inc result.usageCount

  result.usageCount = max(result.usageCount, node.usageCount)

  if result.usageCount > 1:
    result.reviewLevel = result.reviewLevel.strongestReviewLevel(dsrlShared)

  if node.foreground.len > 0 and node.background.len > 0:
    result.contrastRatio = contrastRatio(node.foreground, node.background)
    if node.minContrast > 0 and result.contrastRatio > 0 and
        result.contrastRatio < node.minContrast:
      result.accessibilityImpact = dsaiContrast
      result.reviewLevel =
        result.reviewLevel.strongestReviewLevel(dsrlAccessibility)
      result.diagnostics.add designDiagnostic(dsdContrastImpact,
        "Shared edit may reduce contrast below the required threshold.",
        node.sourceSpan.file, node.sourceSpan.line, node.property, node.key)

  if result.modes.len > 0:
    result.reviewLevel =
      result.reviewLevel.strongestReviewLevel(dsrlDesignSystem)

proc designSchemaImpact*(editor: EditorVM;
    schemaKey: string): DesignSchemaImpact =
  designSchemaImpact(editor.designSystemSchema.val, schemaKey)

proc validateFoundationTokenEdit(editor: EditorVM; token: FoundationTokenEntry;
    newValue: string): seq[FoundationEditDiagnostic]

func sourceScopeChoiceLabel*(kind: SourceScopeChoiceKind): string =
  case kind
  of sskLocalInstance: "Local instance"
  of sskStoryFixture: "Story fixture"
  of sskComponentSchemaApi: "Component schema/API"
  of sskSharedClass: "Shared class"
  of sskComponentToken: "Component token"
  of sskSemanticToken: "Semantic token"
  of sskGlobalPrimitiveToken: "Global primitive token"

func sourceScopeKindForNode*(kind: DesignSchemaNodeKind): SourceScopeChoiceKind =
  case kind
  of dsnStoryFixture:
    sskStoryFixture
  of dsnComponentVariant, dsnComponentState, dsnDensityMode,
      dsnResponsiveMode, dsnStyleDefinition:
    sskComponentSchemaApi
  of dsnClassDefinition:
    sskSharedClass
  of dsnComponentToken:
    sskComponentToken
  of dsnSemanticToken:
    sskSemanticToken
  of dsnFoundation:
    sskGlobalPrimitiveToken

func sourceScopeRisk(impact: DesignSchemaImpact;
    fallbackUsageCount = 0): SourceScopeRiskLevel =
  let usageCount = max(fallbackUsageCount, impact.usageCount)
  if impact.reviewLevel in {dsrlAccessibility, dsrlDesignSystem}:
    ssrHigh
  elif impact.reviewLevel == dsrlShared or usageCount > 5:
    ssrMedium
  elif usageCount > 1:
    ssrLow
  else:
    ssrNone

func sourceScopeSummary(kind: SourceScopeChoiceKind; usageCount: int): string =
  if kind == sskLocalInstance:
    "Updates only the selected rendered element."
  elif usageCount > 1:
    "updates " & $usageCount & " mapped uses"
  elif usageCount == 1:
    "updates 1 mapped use"
  else:
    "updates the mapped project source"

type SourceScopeOwner = object
  ## The project schema node that owns ``prop`` on the selected element at
  ## one source scope, as `sourceScopeOwner` decides it.
  node: DesignSchemaNode
    ## Empty key: no node owns the property here.
  ambiguous: bool
    ## Source-ownership edges for this element and property name different
    ## nodes of this scope, so which one owns it is not known.
  authorsValue: bool
    ## The owner is known to set the value the element shows: the node is
    ## keyed by the property's own identity, or it is the element's (by key
    ## or ownership edge) and declares a value for the property. A node
    ## reached only through its component's design chain does not.

func identityOwnsProperty(node: DesignSchemaNode; element: ElementRef;
    prop: PropertyInfo): bool =
  ## The node's key is the property's or the element's own schema identity.
  node.property == prop.name and node.key in [prop.schemaKey, prop.tokenName,
    prop.variantKey, element.schemaKey]

func edgeOwner(schema: DesignSystemSchema; ownership: DesignSourceOwnership;
    element: ElementRef; prop: PropertyInfo): tuple[ok, unverified: bool,
    node: DesignSchemaNode] =
  ## The node a `DesignSourceOwnership` edge maps this element's property to,
  ## matched with the writer's own predicate (`ownershipMatches`).
  ##
  ## ``unverified`` (with ``ok`` false and ``node`` set): the edge is scoped
  ## to a DOM path and the element has none, so the writer's predicate
  ## accepts it without checking it. That is not evidence that the edge names
  ## this element (the presentation rule of `designSourceOwnershipIsAmbiguous`),
  ## so it never makes its node the owner.
  if not ownership.ownershipMatches(element, prop):
    return
  let key = if ownership.nodeKey.len > 0: ownership.nodeKey
    else: ownership.schemaKey
  let found = schema.findDesignNode(key)
  if found.ok and found.node.property == prop.name:
    if ownership.domPath.len > 0 and element.domPath.len == 0:
      result = (false, true, found.node)
    else:
      result = (true, false, found.node)

func ownerComponents(schema: DesignSystemSchema; element: ElementRef;
    prop: PropertyInfo): seq[string] =
  ## The components whose design chain the property belongs to: those named
  ## by the nodes that own it by identity or by an ownership edge, at any
  ## scope.
  func addComponents(into: var seq[string]; node: DesignSchemaNode) =
    for component in @[node.component] & node.components:
      if component.len > 0 and component notin into:
        into.add component
  for node in schema.nodes:
    if node.identityOwnsProperty(element, prop):
      result.addComponents(node)
  for ownership in schema.sourceOwnership:
    let owned = schema.edgeOwner(ownership, element, prop)
    if owned.ok:
      result.addComponents(owned.node)

func sourceScopeOwner(schema: DesignSystemSchema; element: ElementRef;
    prop: PropertyInfo; kind: SourceScopeChoiceKind): SourceScopeOwner =
  ## The node of scope ``kind`` that owns ``prop`` on ``element``, in order:
  ##
  ## 1. a node keyed by the property's or the element's own schema identity
  ##    (schema key, token, variant key);
  ## 2. the node a `DesignSourceOwnership` edge maps this element's property
  ##    to (`ownershipMatches`, the writer's resolution predicate) -- edges
  ##    that name different nodes of this scope, or a DOM-path edge the
  ##    element's path cannot confirm, make it ambiguous;
  ## 3. the one node of this scope for the same property that belongs to a
  ##    component the property's identified owners (1 and 2, any scope)
  ##    belong to: the rest of that component's design chain -- its token,
  ##    the semantic token and primitive behind it. The schema records chain
  ##    membership by component, not which member a rule uses, so when that
  ##    component has more than one such node here, which one is this
  ##    element's is not known and the scope is ambiguous rather than given
  ##    to whichever is listed first.
  ##
  ## Nothing else makes a node the owner. A node that only shares the
  ## property name styles some other element; offering it here offered a
  ## shared edit of an unrelated rule on every element with that property,
  ## and a property no identity, edge or component maps has no owner at this
  ## scope (editor spec "Inspector UI for Shared Properties": the shared path
  ## names the owner of this property).
  for node in schema.nodes:
    if node.kind.sourceScopeKindForNode() == kind and
        node.identityOwnsProperty(element, prop):
      result.node = node
      result.authorsValue = node.value.strip.len > 0 or
        node.key in [prop.schemaKey, prop.tokenName, prop.variantKey]
      return
  # Steps 2 and 3 collect the candidate in a local and set ``result`` once:
  # returning a fresh `SourceScopeOwner` from inside these loops leaked the
  # node copies under ORC (LeakSanitizer, 2026-10-22).
  var owner = DesignSchemaNode()
  var ambiguous = false
  for ownership in schema.sourceOwnership:
    let owned = schema.edgeOwner(ownership, element, prop)
    if owned.node.kind.sourceScopeKindForNode() != kind or
        not (owned.ok or owned.unverified):
      continue
    if owned.unverified or
        (owner.key.len > 0 and owner.key != owned.node.key):
      ambiguous = true
      break
    owner = owned.node
  if not ambiguous and owner.key.len > 0:
    result.node = owner
    result.authorsValue = owner.value.strip.len > 0
    return
  if not ambiguous:
    let components = schema.ownerComponents(element, prop)
    if components.len > 0:
      for node in schema.nodes:
        if node.property != prop.name or
            node.kind.sourceScopeKindForNode() != kind:
          continue
        if node.component in components or
            node.components.anyIt(it in components):
          if owner.key.len > 0 and owner.key != node.key:
            ambiguous = true
            break
          owner = node
  if ambiguous:
    result.ambiguous = true
  else:
    result.node = owner

proc sourceScopeChoices*(schema: DesignSystemSchema; element: ElementRef;
    prop: PropertyInfo): seq[SourceScopeChoice] =
  # The choice builder only needs the package name. Capturing ``schema``
  # here makes the JS backend deep-copy the complete project schema into
  # its closure for every property row and every capability refresh.
  let ownerPackage = schema.ownerPackage
  proc makeChoice(kind: SourceScopeChoiceKind; ownerLabel = "";
      file = ""; line = 0; schemaKey = ""; editable = false;
      usageCount = 0; affectedComponents: seq[string] = @[];
      affectedStories: seq[StoryRef] = @[]; reason = "";
      impact = DesignSchemaImpact(); authorsValue = false): SourceScopeChoice =
    let risk = if prop.nativeSourceToken and kind == sskSemanticToken: ssrHigh else: sourceScopeRisk(impact, usageCount)
    let label = kind.sourceScopeChoiceLabel()
    let owner =
      if ownerLabel.len > 0: ownerLabel
      elif ownerPackage.len > 0: ownerPackage
      else: "Project"
    let summary = if prop.nativeSourceToken and kind == sskSemanticToken:
      "Known direct matches: " & $usageCount & ". Inherited or unsupported references may also change."
      else: sourceScopeSummary(kind, max(usageCount, impact.usageCount))
    let scopeImpact = SourceScopeImpact(
      ownerLabel: owner,
      sourceFile: file,
      sourceLine: line,
      schemaKey: schemaKey,
      usageCount: max(usageCount, impact.usageCount),
      affectedComponents:
        if impact.affectedComponents.len > 0: impact.affectedComponents
        else: affectedComponents,
      affectedStories:
        if impact.affectedStories.len > 0: impact.affectedStories
        else: affectedStories,
      riskLevel: risk,
      summary: summary)
    SourceScopeChoice(kind: kind, label: label, ownerLabel: owner,
      sourceFile: file, sourceLine: line, schemaKey: schemaKey,
      editable: editable, usageCount: scopeImpact.usageCount,
      affectedComponents: scopeImpact.affectedComponents,
      affectedStories: scopeImpact.affectedStories, riskLevel: risk,
      impact: scopeImpact, reason: reason, authorsValue: authorsValue)

  result.add makeChoice(sskLocalInstance, "Selected instance",
    if prop.sourceFile.len > 0: prop.sourceFile else: element.sourceFile,
    if prop.sourceLine > 0: prop.sourceLine else: element.sourceLine,
    if prop.schemaKey.len > 0: prop.schemaKey else: element.schemaKey,
    (prop.hasSource or prop.directStyleAllowed or element.hasSource) and not prop.nativeSourceShared,
    1, reason = if prop.nativeSourceShared: "This declaration belongs to a shared stylesheet rule."
      else: "Edit this element without changing shared sources.")

  for kind in [sskStoryFixture, sskComponentSchemaApi, sskSharedClass,
      sskComponentToken, sskSemanticToken, sskGlobalPrimitiveToken]:
    let nativeKind = if prop.nativeSourceToken: sskSemanticToken else: sskSharedClass
    # A binding that offers the property with no declaration (re-offered
    # after Reset, including a shorthand's sides) owns it as well: the
    # worker inserts the typed value into the binding's rule.
    if prop.nativeSourceShared and kind == nativeKind and
        prop.sourceFile.len > 0 and (prop.authoredValue.len > 0 or prop.nativeSourceOffered) and
        ((prop.nativeSourceToken and prop.tokenName.len > 0 and prop.schemaKey.startsWith("tokens.native.")) or
          (not prop.nativeSourceToken and prop.schemaKey.startsWith("classes.native."))):
      # The native manifest owns an exact declaration, including derived sides
      # that have no independent legacy source-line entry. Its guarded writer
      # validates file/key/hash/value; do not invent a line or substitute an
      # unrelated design-schema owner for this capability.
      result.add makeChoice(kind, ownerLabel = prop.originDetail,
        file = prop.sourceFile, line = prop.sourceLine, schemaKey = prop.schemaKey,
        editable = true, usageCount = prop.sharedCount,
        reason = "This edit changes the shared source declaration.",
        authorsValue = true)
      continue
    let owner = schema.sourceScopeOwner(element, prop, kind)
    let best = owner.node
    if owner.ambiguous:
      result.add makeChoice(kind, reason = "Multiple " &
        kind.sourceScopeChoiceLabel() & " owners are mapped to this " &
        "property on the selected element; choose a source-backed schema " &
        "key first.")
    elif best.key.len == 0:
      let propSuggestsKind =
        (kind == sskStoryFixture and prop.schemaKey.startsWith("fixtures.")) or
        (kind == sskComponentSchemaApi and
          (prop.schemaKey.startsWith("components.") or prop.variantKey.len > 0)) or
        (kind == sskSharedClass and not prop.nativeSourceToken and
          (prop.schemaKey.startsWith("classes.") or prop.sharedCount > 0)) or
        (kind == sskComponentToken and
          (prop.tokenName.startsWith("component.") or
            prop.schemaKey.contains(".components."))) or
        (kind == sskSemanticToken and
          (prop.tokenName.len > 0 or prop.schemaKey.startsWith("semantic.") or
            prop.origin == poThemeToken)) or
        (kind == sskGlobalPrimitiveToken and
          (prop.tokenName.startsWith("primitive.") or
            prop.tokenName.startsWith("foundation.")))
      if propSuggestsKind:
        result.add makeChoice(kind,
          ownerLabel =
            if prop.tokenName.len > 0: "token " & prop.tokenName
            elif prop.schemaKey.len > 0: prop.schemaKey
            else: prop.originDetail,
          file = prop.sourceFile,
          line = prop.sourceLine,
          schemaKey = prop.schemaKey,
          editable = prop.hasSource or prop.directStyleAllowed,
          usageCount = prop.sharedCount,
          reason = "Property source map exposes this scope without a full schema node.",
          # Offered only because the property's own provenance names this
          # scope (its schema key, token or shared-use count).
          authorsValue = true)
      else:
        result.add makeChoice(kind, reason =
          "No project schema owner is currently mapped for this scope.")
    else:
      let impact = designSchemaImpact(schema, best.key)
      let ownerLabel =
        if schema.ownerPackage.len > 0: schema.ownerPackage & ":" & best.name
        elif best.name.len > 0: best.name
        else: best.key
      result.add makeChoice(kind,
        ownerLabel = ownerLabel,
        file = best.sourceSpan.file,
        line = best.sourceSpan.line,
        schemaKey = best.key,
        editable = best.sourceSpan.hasSource,
        usageCount = best.usageCount,
        affectedComponents = best.components,
        affectedStories = best.stories,
        reason = "Source-backed " & kind.sourceScopeChoiceLabel().toLowerAscii(),
        impact = impact,
        # A node that only could hold the property (a rule with no such
        # declaration, another member of the component's chain) does not
        # author what the element shows.
        authorsValue = owner.authorsValue)

func sharedScopePlan(prop: PropertyInfo; request: PropertyEditRequest;
    choices: seq[SourceScopeChoice]; choice: SourceScopeChoice): SourceEditPlan

proc sourceScopeChoices*(editor: EditorVM; prop: PropertyInfo): seq[
    SourceScopeChoice] =
  result = sourceScopeChoices(editor.designSystemSchema.inPlace,
    editor.inspector.selectedElement.inPlace, prop)
  # Native source editing owns CSS constants, not winning inline declarations.
  # Keep their disclosure metadata while projecting the adapter's refusal.
  if editor.hasAsyncSourceProject and prop.origin == poSetStyle:
    for choice in result.mitems:
      choice.editable = false
      choice.reason = "Read-only: native source editing does not own this inline declaration."
  # A shared scope whose edit the project's writer has no entry for is shown
  # disabled, with the reason, instead of being offered (and, when it is the
  # first writable-looking scope, pre-selected) and then refused by the
  # automatic write. The plan's identity -- file, schema key, token -- does
  # not depend on the value typed, so the current value stands in for it.
  # Local scope is checked when committed (`editInspectorProperty`).
  if not editor.workspaceEditAdapter.isNil and not editor.hasAsyncSourceProject:
    let request = PropertyEditRequest(property: prop.name, newValue: prop.value,
      kind: pekCss, scope: pesShared, origin: peoInspector)
    let offered = result
    let writer = editor.workspaceEditAdapter.editRefusal
    for choice in result.mitems:
      if choice.kind == sskLocalInstance or not choice.editable:
        continue
      # Admission reads plan identity, destination and removal capability,
      # not disclosure metadata. Actual edit plans retain the full choices;
      # copying that graph into each read-only probe only to discard it is
      # unnecessary (see sourcePlanAdmissionRefusal/workspacePlanKeys).
      var refusal = editor.sourcePlanAdmissionRefusal(
        prop.sharedScopePlan(request, @[], choice))
      # Then the writer's own statement (`WorkspaceEditAdapter.editRefusal`),
      # which the commit asks too (`writerEditRefusal`). It may need the
      # plan's choices -- the selected element is the local-instance
      # choice's identity -- so this probe carries the ones offered. It
      # reads no file (its contract), and is asked untracked so a writer that
      # happens to read a signal cannot subscribe the caller's render to it.
      # A scope the writer refuses is shown disabled with the writer's reason
      # and is never the default (editor spec "Saving").
      if refusal.len == 0 and not writer.isNil:
        let plan = prop.sharedScopePlan(request, offered, choice)
        refusal = untrack(proc(): string = editor.writerEditRefusal(plan))
      # And a rule another declaration overrides for this element, which the
      # commit refuses too (`decidedElsewhereRefusal`).
      if refusal.len == 0 and not editor.workspaceEditAdapter.editRule.isNil:
        let plan = prop.sharedScopePlan(request, offered, choice)
        refusal = untrack(proc(): string = editor.decidedElsewhereRefusal(plan))
      if refusal.len > 0:
        choice.editable = false
        choice.reason = refusal

func sourceScopeImpacts(choices: seq[SourceScopeChoice]): seq[SourceScopeImpact] =
  for choice in choices:
    if choice.kind != sskLocalInstance and
        (choice.schemaKey.len > 0 or choice.usageCount > 0):
      result.add choice.impact

proc sourceScopeImpacts*(schema: DesignSystemSchema; element: ElementRef;
    prop: PropertyInfo): seq[SourceScopeImpact] =
  sourceScopeImpacts(sourceScopeChoices(schema, element, prop))

proc sourceScopeImpacts*(editor: EditorVM; prop: PropertyInfo): seq[
    SourceScopeImpact] =
  sourceScopeImpacts(editor.designSystemSchema.inPlace,
    editor.inspector.selectedElement.inPlace, prop)

func sharedDesignCategory*(prop: PropertyInfo;
    sourceScope = sskLocalInstance): SharedDesignEditorCategory =
  let name = prop.name.normalizedCssName()
  if sourceScope == sskSharedClass and name in ["background-size",
      "border-style", "outline-offset", "filter", "transform", "flex-wrap",
      "overflow", "aspect-ratio",
      # The Layout section's auto layout, grid and constraint rows
      # (`section_layout_controls`; tests/test_editor_section_layout_controls).
      # `display` is not among them: the layout mode commits it at the local
      # instance until a shared writer for it is tested.
      "flex-direction", "align-items", "justify-content",
      "grid-template-columns", "grid-template-rows", "grid-auto-flow",
      "position", "top", "right", "bottom", "left", "min-width", "max-width",
      "min-height", "max-height",
      # Fill's advanced background-image controls (`gradient_editor`;
      # tests/test_editor_specialized_editors).
      "background-position", "background-repeat"]:
    # Compound declarations use the existing class writer and CSS validator.
    # Each admitted family is covered by source write + exact undo tests.
    sdecSharedClass
  elif cssPropertyCategory(name) == cpcColor or name in [
      "background", "background-color", "color", "border-color",
      "outline-color"]:
    sdecColor
  elif cssPropertyCategory(name) == cpcSpacing or name in [
      "gap", "row-gap", "column-gap", "padding", "padding-top",
      "padding-right", "padding-bottom", "padding-left", "margin",
      "margin-top", "margin-right", "margin-bottom", "margin-left"]:
    sdecSpacing
  elif name.contains("radius"):
    sdecRadii
  elif cssPropertyCategory(name) == cpcTypography or name.startsWith("font") or
      name.startsWith("text") or name in ["line-height", "letter-spacing"]:
    sdecTypography
  elif name.contains("shadow") or name == "elevation":
    sdecShadowElevation
  elif cssPropertyCategory(name) == cpcTransitions or
      name.startsWith("transition") or name.startsWith("animation"):
    sdecMotion
  else:
    sdecUnsupported

func sharedDesignCategoryLabel*(category: SharedDesignEditorCategory): string =
  case category
  of sdecColor: "Color"
  of sdecSpacing: "Spacing"
  of sdecRadii: "Radii"
  of sdecTypography: "Typography"
  of sdecShadowElevation: "Shadow/elevation"
  of sdecMotion: "Motion"
  of sdecComponentToken: "Component token"
  of sdecSemanticToken: "Semantic token"
  of sdecSharedClass: "Shared class"
  of sdecUnsupported: "Unsupported"

func sourcePlanKindForScope(kind: SourceScopeChoiceKind;
    fallback: CSSSourcePlanKind): CSSSourcePlanKind =
  case kind
  of sskLocalInstance:
    fallback
  of sskComponentToken, sskSemanticToken, sskGlobalPrimitiveToken:
    cspTokenUpdate
  of sskStoryFixture, sskComponentSchemaApi, sskSharedClass:
    cspStructuredSchemaUpdate

func sourceDiff(plan: SourceEditPlan): string =
  let file = if plan.file.len > 0: plan.file else: "<unknown source>"
  "--- " & file & "\n" &
    "- " & plan.previewBefore & "\n" &
    "+ " & plan.previewAfter

func storyIn(story: StoryRef; stories: seq[StoryRef]): bool =
  for candidate in stories:
    if sameStory(story, candidate):
      return true

func sourcePlanRequiresRegeneration(plan: SourceEditPlan): bool =
  plan.regeneratorHook.len > 0 or
    plan.planKind in {cspStructuredSchemaUpdate, cspTokenUpdate}

func sourcePlanRequiresFullReload(plan: SourceEditPlan;
    sourceScope: SourceScopeChoiceKind): bool =
  sourcePlanRequiresRegeneration(plan) or
    sourceScope in {sskSharedClass, sskComponentToken, sskSemanticToken,
      sskGlobalPrimitiveToken}

func previewStateLabel(livePreviewable, rebuildRequired,
    fullReloadRequired: bool): string =
  let live =
    if livePreviewable: "live preview: selected element"
    else: "live preview: unavailable"
  let commit =
    if fullReloadRequired: "commit: rebuild + full reload"
    elif rebuildRequired: "commit: rebuild"
    else: "commit: affected preview reload"
  live & " | " & commit

proc commitPreviewFor(editor: EditorVM; prop: PropertyInfo;
    plan: SourceEditPlan; choice: SourceScopeChoice;
    diagnostics: seq[PropertyEditDiagnostic] = @[]): SharedDesignCommitPreview =
  let stories =
    if choice.affectedStories.len > 0: choice.affectedStories
    else: choice.impact.affectedStories
  let components =
    if choice.affectedComponents.len > 0: choice.affectedComponents
    else: choice.impact.affectedComponents
  let currentStory = editor.selectedStory.val
  let hasLivePreview = stories.len > 0 and currentStory.storyIn(stories) and
    editor.preview.current.val.status == ppsRendered
  let rebuildRequired = sourcePlanRequiresRegeneration(plan)
  let fullReloadRequired = sourcePlanRequiresFullReload(plan, choice.kind)
  SharedDesignCommitPreview(
    property: prop.name,
    sourceScope: choice.kind,
    plan: plan,
    sourceDiff: plan.sourceDiff(),
    affectedComponents: components,
    affectedStories: stories,
    livePreviewable: hasLivePreview,
    dependentExamplesLivePreviewed: hasLivePreview,
    rebuildRequired: rebuildRequired,
    fullReloadRequired: fullReloadRequired,
    regenerationRequired: rebuildRequired,
    reloadRequired: stories.len > 0 or fullReloadRequired,
    previewStateLabel: previewStateLabel(hasLivePreview, rebuildRequired,
      fullReloadRequired),
    diagnostics: diagnostics)

func firstChoiceOfKind(choices: seq[SourceScopeChoice];
    kind: SourceScopeChoiceKind): SourceScopeChoice =
  for choice in choices:
    if choice.kind == kind:
      return choice

func sourceScopeDiagnosticsForChoice(schema: DesignSystemSchema;
    element: ElementRef; prop: PropertyInfo; choice: SourceScopeChoice;
    requestedKind: SourceScopeChoiceKind): seq[PropertyEditDiagnostic] =
  if choice.kind != requestedKind:
    result.add PropertyEditDiagnostic(kind: pedSchemaViolation,
      message: "No M50 source-scope choice exists for " &
        requestedKind.sourceScopeChoiceLabel() & ".",
      file: prop.sourceFile, line: prop.sourceLine, property: prop.name)
    return

  # Which node owns the property here, and whether that is ambiguous, was
  # decided when the choice was built (`sourceScopeOwner`); an ambiguous or
  # unowned scope is a non-editable choice carrying its reason.
  if not choice.editable:
    result.add PropertyEditDiagnostic(kind: pedSchemaViolation,
      message:
        if choice.reason.len > 0: choice.reason
        else: "This scope has no source-backed writer in the project schema.",
      file: if choice.sourceFile.len > 0: choice.sourceFile else: prop.sourceFile,
      line: if choice.sourceLine > 0: choice.sourceLine else: prop.sourceLine,
      property: prop.name)

func sharedScopePlan(prop: PropertyInfo; request: PropertyEditRequest;
    choices: seq[SourceScopeChoice]; choice: SourceScopeChoice): SourceEditPlan =
  result = prop.sourcePlan(request, choices)
  result.sourceScope = choice.kind
  result.planKind = choice.kind.sourcePlanKindForScope(result.planKind)
  # An empty value at any scope removes the declaration that scope owns
  # (Reset), as it does locally. A property with no value has nothing to
  # remove, and its empty plan keeps the scope's ordinary kind.
  if request.newValue.strip.len == 0 and prop.value.strip.len > 0:
    result.planKind = cspPropertyRemoval
  if choice.sourceFile.len > 0:
    result.file = choice.sourceFile
  if choice.sourceLine > 0:
    result.line = choice.sourceLine
  if choice.schemaKey.len > 0:
    result.schemaKey = choice.schemaKey
  if choice.kind in {sskComponentToken, sskSemanticToken,
      sskGlobalPrimitiveToken} and result.tokenName.len == 0:
    result.tokenName = result.schemaKey
  if choice.kind != sskLocalInstance:
    result.scope = pesShared
  result.originDetail = "shared-design:" & choice.kind.sourceScopeChoiceLabel() &
    ":" & result.schemaKey
  result.previewBefore = result.property & ": " & result.oldValue
  result.previewAfter = result.property & ": " & result.newValue
  result.conflictKey = result.file & ":" & $result.line & ":" &
    result.property & ":" & $choice.kind

proc sharedDesignEditorFor(editor: EditorVM; prop: PropertyInfo;
    choice: SourceScopeChoice; choices: seq[SourceScopeChoice];
    proposedValue = ""; removal = false): SharedDesignPropertyEditor =
  ## ``removal`` plans an empty value (Reset). Without it an empty proposal
  ## means "no proposal" and the current value stands in.
  let valueText =
    if removal: ""
    elif proposedValue.len > 0: proposedValue
    else: prop.value
  let request = PropertyEditRequest(property: prop.name, newValue: valueText,
    kind: if cssPropertyCategory(prop.name) in {cpcLayout, cpcFlexGrid}: pekLayout else: pekCss,
    scope: if choice.kind == sskLocalInstance: pesLocal else: pesShared,
    origin: peoInspector)
  let normalized = parseCssPropertyValue(prop.name,
    normalizePrimitiveInputValue(prop.name, valueText))
  var diagnostics = prop.validateCssPropertyValue(request, normalized) &
    unknownDesignTokenDiagnostics(editor.designSystemSchema.val,
      editor.foundations.tokens.val, prop, normalized)
  let category = prop.sharedDesignCategory(choice.kind)
  var status = sdesEditable
  var readOnlyReason = ""
  if category == sdecUnsupported:
    status = sdesUnsupported
    readOnlyReason = "This shared token/property family is read-only until source-write tests exist."
  elif not choice.editable:
    status = sdesReadOnly
    readOnlyReason =
      if choice.reason.len > 0: choice.reason
      else: "This scope has no source-backed writer in the project schema."
  if readOnlyReason.len > 0:
    diagnostics.add PropertyEditDiagnostic(kind: pedSchemaViolation,
      message: readOnlyReason,
      file: if choice.sourceFile.len > 0: choice.sourceFile else: prop.sourceFile,
      line: if choice.sourceLine > 0: choice.sourceLine else: prop.sourceLine,
      property: prop.name)

  let plan = prop.sharedScopePlan(request, choices, choice)
  result = SharedDesignPropertyEditor(
    property: prop.name,
    category: category,
    value: normalized,
    sourceScope: choice,
    status: status,
    readOnlyReason: readOnlyReason,
    commitPreview: editor.commitPreviewFor(prop, plan, choice, diagnostics),
    flowCapabilities:
      if status == sdesEditable:
        case choice.kind
        of sskLocalInstance:
          @[sdfEditValue, sdfPromote, sdfTokenize]
        of sskSharedClass:
          @[sdfEditValue, sdfDetach, sdfPromote, sdfTokenize]
        of sskComponentToken, sskSemanticToken, sskGlobalPrimitiveToken:
          @[sdfEditValue, sdfTokenize]
        of sskStoryFixture, sskComponentSchemaApi:
          @[sdfEditValue, sdfPromote, sdfTokenize]
      else:
        @[],
    diagnostics: diagnostics)

proc sharedDesignPropertyEditors*(editor: EditorVM; mappedOnly = false): seq[
    SharedDesignPropertyEditor] =
  ## Build from one fresh scope snapshot per property. The source summary only
  ## displays declared owners, so omit its hypothetical scopes before making
  ## their plans/previews rather than constructing and discarding them later.
  ## Ordinary callers retain all scopes, including unsupported diagnostics.
  var mappedKeys: seq[string]
  if mappedOnly:
    for node in editor.designSystemSchema.val.nodes:
      mappedKeys.add node.key
  for prop in editor.inspector.selectedElement.val.properties:
    let choices = editor.sourceScopeChoices(prop)
    for choice in choices:
      if choice.kind == sskLocalInstance or
          (mappedOnly and choice.schemaKey notin mappedKeys):
        continue
      let candidate = editor.sharedDesignEditorFor(prop, choice, choices)
      if candidate.status != sdesUnsupported or candidate.diagnostics.len > 0:
        result.add candidate

func coalescedSourcePreviewPlans(previews: seq[CSSSourcePreview]): seq[
    SourceEditPlan] =
  ## One plan per declaration (`sameSourceJournalSlot`), in the order each
  ## declaration was first edited: the latest edit's plan, diffed from the
  ## value before the first edit.
  ##
  ## The journal keeps one plan per history entry, because each entry is
  ## written as its own step (`replacesJournaledPlan`), so two edits of one
  ## declaration -- choosing a scope, which commits the row's current value
  ## there, then typing a new value -- leave two previews. A commit preview
  ## describes what a declaration becomes, so it shows their net change once
  ## rather than one row per step, the first of which may change nothing.
  for preview in previews:
    var slot = -1
    for i, earlier in result:
      if earlier.sameSourceJournalSlot(preview.plan):
        slot = i
        break
    if slot < 0:
      result.add preview.plan
    else:
      var combined = preview.plan
      combined.oldValue = result[slot].oldValue
      combined.previewBefore = result[slot].previewBefore
      result[slot] = combined

proc sharedDesignCommitPreviews*(editor: EditorVM): seq[
    SharedDesignCommitPreview] =
  for plan in editor.inspector.sourcePreviews.val.coalescedSourcePreviewPlans():
    var choice = SourceScopeChoice(kind: plan.sourceScope,
      label: plan.sourceScope.sourceScopeChoiceLabel())
    for candidate in plan.sourceScopeChoices:
      if candidate.kind == plan.sourceScope:
        choice = candidate
        break
    var prop = PropertyInfo(name: plan.property,
      value: plan.oldValue,
      sourceFile: plan.file,
      sourceLine: plan.line,
      schemaKey: plan.schemaKey,
      tokenName: plan.tokenName)
    for elementProp in editor.inspector.selectedElement.val.properties:
      if elementProp.name == plan.property:
        prop = elementProp
        break
    result.add editor.commitPreviewFor(prop, plan, choice)

proc planSharedDesignEdit*(editor: EditorVM; property, newValue: string;
    sourceScope: SourceScopeChoiceKind): SharedDesignEditResult =
  let element = editor.inspector.selectedElement.val
  if element.tag.len == 0:
    let diagnostic = PropertyEditDiagnostic(kind: pedMissingSelection,
      message: "Select an element before editing shared design-system sources.",
      file: element.sourceFile, line: element.sourceLine, property: property)
    return SharedDesignEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  var prop = PropertyInfo()
  var found = false
  for candidate in element.properties:
    if candidate.name == property:
      prop = candidate
      found = true
      break
  if not found:
    let diagnostic = PropertyEditDiagnostic(kind: pedUnknownProperty,
      message: "Can't change this shared setting on this element.",
      file: element.sourceFile, line: element.sourceLine, property: property)
    return SharedDesignEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let choices = editor.sourceScopeChoices(prop)
  let choice = choices.firstChoiceOfKind(sourceScope)
  let scopeDiagnostics = sourceScopeDiagnosticsForChoice(
    editor.designSystemSchema.val, element, prop, choice, sourceScope)
  if scopeDiagnostics.len > 0:
    return SharedDesignEditResult(status: pesRejected,
      diagnostics: scopeDiagnostics)

  let editorVm = editor.sharedDesignEditorFor(prop, choice, choices, newValue,
    removal = newValue.strip.len == 0 and prop.value.strip.len > 0)
  if editorVm.status != sdesEditable or editorVm.diagnostics.len > 0:
    return SharedDesignEditResult(status: pesRejected, editor: editorVm,
      diagnostics: editorVm.diagnostics)

  SharedDesignEditResult(status: pesAccepted, editor: editorVm,
    sourceEdit: editorVm.commitPreview.plan)

proc plannedInspectorCommit(editor: EditorVM; property, value: string;
    scope: SourceScopeChoiceKind; localFallback: string):
    tuple[plan: SourceEditPlan; refusal: string] =
  ## The source plan a row commit of ``value`` at ``scope`` would stage,
  ## planned WITHOUT staging it -- the same planning `commitInspectorValue`
  ## reaches through `editCssProperty` (local instance) or
  ## `editSharedDesignProperty` (any shared scope) -- or the refusal that
  ## planning gives. ``localFallback`` is the message for a local refusal
  ## that carries no diagnostic text. Shared by Reset's availability
  ## (`propertyResetRefusal`, an empty value) and the act-time check of a
  ## commit that is made of several edits (`propertyValueCommitRefusal`).
  if scope == sskLocalInstance:
    let prepared = editor.inspector.preparePropertyEdit(PropertyEditRequest(
      property: property, newValue: value, kind: pekCss, scope: pesLocal,
      origin: peoInspector))
    if prepared.outcome.status != pesAccepted:
      for d in prepared.outcome.diagnostics:
        if d.message.len > 0: return (SourceEditPlan(), d.message)
      return (SourceEditPlan(), localFallback)
    return (prepared.transaction.sourceEdit, "")
  let planned = editor.planSharedDesignEdit(property,
    normalizePrimitiveInputValue(property, value), scope)
  if planned.status != pesAccepted:
    for d in planned.diagnostics:
      if d.message.len > 0: return (SourceEditPlan(), d.message)
    return (SourceEditPlan(),
      "This scope has no source-backed writer in the project schema.")
  (planned.sourceEdit, "")

proc propertyResetRefusal*(editor: EditorVM; property: string;
    scope: SourceScopeChoiceKind; checkWrite = true): string =
  ## Why Reset cannot run for ``property`` at ``scope`` now, or "" when it can.
  ##
  ## Editor spec "Universal Patterns": Reset reverts a property to its token,
  ## class or inherited value, by removing the declaration that sets it.
  ## Reset commits an empty value through the row's normal commit, which
  ## plans it as a removal. This plans that very edit without staging it and
  ## asks the questions its commit will ask -- the project schema entry must
  ## state that its writer can remove the declaration, and the write the
  ## removal joins must find exactly one declaration to remove -- so Reset is
  ## enabled only where the write would succeed (editor spec "Saving": a
  ## refusal the editor can know at the act is made at the act).
  ##
  ## ``checkWrite = false`` skips the one question that reads source files
  ## (whether the write finds exactly one declaration). Every other answer
  ## is the same, the writer's `editRefusal` included. A control that re-evaluates reactively uses it, and asks
  ## the full question untracked when the user reaches for the control: in
  ## a bridge-backed project every file read is a request.
  let element = editor.inspector.selectedElement.val
  if element.tag.len == 0:
    return "Select an element before resetting " & property & "."
  var prop = PropertyInfo()
  var found = false
  for candidate in element.properties:
    if candidate.name == property:
      prop = candidate
      found = true
      break
  if not found:
    return "Can't change " & propertyLabel(property) & " on this element."
  if prop.value.strip.len == 0:
    return "There is no " & property & " declaration to reset."
  if not editor.workspacePermissions.val.writeSource:
    return "This project is view-only, so changes cannot be saved."
  # The row's commit goes to the native source writer whenever that boundary
  # is installed (`inspectorRowWiring.commitAsync`). Whether it can remove the
  # declaration is stated per editable declaration by the native project
  # (`inspectorSourceRemovalRefusal`), from metadata it already holds -- no
  # file is read here, whatever ``checkWrite`` says. The worker repeats the
  # check under the project lock at the act.
  if editor.hasAsyncSourceProject or editor.inspectorSourceCommit != nil:
    if editor.inspectorSourceRemovalRefusal == nil:
      return "This source connection does not state whether it can remove " &
        "the " & property & " declaration."
    let statement = editor.inspectorSourceRemovalRefusal(element, property,
      scope)
    if statement.len > 0: return statement
    let prepared = editor.inspector.preparePropertyEdit(PropertyEditRequest(
      property: property, newValue: "", kind: pekCss,
      scope: if scope == sskLocalInstance: pesLocal else: pesShared,
      origin: peoInspector))
    if prepared.outcome.status != pesAccepted:
      for d in prepared.outcome.diagnostics:
        if d.message.len > 0: return d.message
      return "This " & property & " declaration cannot be removed."
    return ""
  if editor.workspaceEditAdapter.isNil:
    return "The editor can't write to this project."
  let planned = editor.plannedInspectorCommit(property, "", scope,
    "This " & property & " declaration cannot be removed.")
  if planned.refusal.len > 0:
    # A shared scope the writer refuses a value edit for is shown disabled
    # with that reason (`sourceScopeChoices`). Reset is a removal, and a
    # removal the scope's entry cannot make at all says so first: that is
    # why Reset is refused, whatever a value edit there would meet.
    if scope != sskLocalInstance:
      let choices = editor.sourceScopeChoices(prop)
      let choice = choices.firstChoiceOfKind(scope)
      if choice.kind == scope and choice.schemaKey.len > 0:
        let removal = prop.sharedScopePlan(PropertyEditRequest(
          property: property, newValue: "", kind: pekCss, scope: pesShared,
          origin: peoInspector), choices, choice)
        if removal.planKind == cspPropertyRemoval:
          # Ask for a reason only when a schema entry matches; otherwise the
          # planned refusal stays.
          if editor.workspaceEditAdapter.resolveWorkspaceSchema(removal).ok:
            let stated = editor.sourcePlanAdmissionRefusal(removal)
            if stated.len > 0: return stated
    return planned.refusal
  let plan = planned.plan
  if checkWrite:
    return editor.sourcePlanCommitRefusal(plan)
  # Without the file read, still every question the commit asks that reads
  # no file -- the writer's own statement included (`writerEditRefusal`), so
  # a reactively shown Reset (a Fill entry's Delete) is not offered where the
  # writer would refuse the removal for this element.
  result = editor.sourcePlanAdmissionRefusal(plan)
  if result.len == 0:
    result = untrack(proc(): string = editor.writerEditRefusal(plan))

proc propertyValueCommitRefusal*(editor: EditorVM; property, value: string;
    scope: SourceScopeChoiceKind): string =
  ## Why a row commit of ``value`` for ``property`` at ``scope`` would be
  ## refused at the act, or "" when it would be admitted -- asked WITHOUT
  ## staging anything.
  ##
  ## Editor spec "Saving": a refusal the editor can know at the act is made
  ## at the act, so a refused change never reaches the preview, the history
  ## or the journal. One row commits one edit and is checked by making it.
  ## A commit made of several edits -- a section's raw CSS
  ## (`section_raw_css`) -- has to know that every one of them would be
  ## admitted before it makes the first, or a refusal of the third would
  ## leave the first two applied. This asks each the questions its own
  ## commit asks (`commitInspectorValue`, then `editInspectorProperty` or
  ## `editSharedDesignProperty`): the selection exposes the property, the
  ## workspace is writable, the value validates, a project schema or source
  ## map entry represents the plan, and the project's writer does not refuse
  ## it (`editRefusal`). It reads no file.
  ##
  ## A native source project (`inspectorSourceCommit`) admits its own
  ## writes; only the value's validation is asked here, and the worker
  ## decides the rest under the project lock.
  let element = editor.inspector.selectedElement.val
  if element.tag.len == 0:
    # Plain words: shown under the field it concerns, so no CSS name.
    return "Select an element first."
  var found = false
  for candidate in element.properties:
    if candidate.name == property:
      found = true
      break
  if not found:
    return "Can't change " & propertyLabel(property) & " on this element."
  if not editor.workspacePermissions.val.writeSource:
    return "This project is view-only, so changes cannot be saved."
  if editor.hasAsyncSourceProject or editor.inspectorSourceCommit != nil:
    let prepared = editor.inspector.preparePropertyEdit(PropertyEditRequest(
      property: property, newValue: value, kind: pekCss,
      scope: if scope == sskLocalInstance: pesLocal else: pesShared,
      origin: peoInspector))
    if prepared.outcome.status != pesAccepted:
      for d in prepared.outcome.diagnostics:
        if d.message.len > 0: return d.message
      return "This edit to " & property & " was rejected."
    return ""
  let planned = editor.plannedInspectorCommit(property, value, scope,
    "This edit to " & property & " was rejected.")
  if planned.refusal.len > 0: return planned.refusal
  editor.sourcePlanCommitRefusal(planned.plan)

# --------------------------------------------------------------------------- #
#  Responsive overrides (editor spec "Full CSS Property Inspector": the Layout
#  section exposes responsive overrides as source-backed CSS concepts).
# --------------------------------------------------------------------------- #

type
  ResponsiveOverrideTarget* = object
    ## A responsive mode a Layout override can be written for, and where.
    modeKey*: string
      ## The mode's `layoutModeKey`: "tablet" or "mobile".
    label*: string
      ## "Tablet" or "Mobile", as the viewport cluster names its presets.
    width*: int
      ## The width the mode is laid out at: the preview's own width while the
      ## preview shows that mode, the mode's preset width (Tablet 1024px,
      ## Phone 390px) otherwise.
    breakpoint*: ResponsiveBreakpoint
      ## The project breakpoint an override for the mode is written in: the
      ## narrowest one the stylesheet defines that applies at ``width``.
      ## Its condition is empty when none applies.
    refusal*: string
      ## Why no override can be written for the mode, or "".

  ResponsiveOverrideOutcome* = object
    ok*: bool
    message*: string
      ## The refusal, never empty when ``ok`` is false.
    plan*: SourceEditPlan

const ResponsiveOverrideModes = [
  (kind: pvkTablet, key: "tablet", label: "Tablet"),
  (kind: pvkPhone, key: "mobile", label: "Mobile")]
  ## The modes below Desktop the viewport cluster shows. Desktop is the base
  ## rule, which every Layout row already edits.

func breakpointApplies(bp: ResponsiveBreakpoint; width: int): bool =
  bp.condition.len > 0 and (bp.maxWidth < 0 or width <= bp.maxWidth) and
    (bp.minWidth < 0 or width >= bp.minWidth)

proc responsiveOverrideTargets*(editor: EditorVM): seq[ResponsiveOverrideTarget] =
  ## Where an override for each mode below Desktop would be written.
  ##
  ## The breakpoints are the project's own (`EditorWorkspace.
  ## responsiveBreakpoints`, read from its stylesheet): the editor never
  ## invents a media query. A mode with no breakpoint, or whose breakpoint
  ## also applies at Desktop -- writing there would change Desktop too, so it
  ## would not be an override -- is refused with that reason.
  let current = editor.viewport.val
  let desktopWidth = makeBuiltinViewport(pvkDesktop).width
  let breakpoints = editor.responsiveBreakpoints.val
  for mode in ResponsiveOverrideModes:
    var width = makeBuiltinViewport(mode.kind).width
    if layoutModeKey(current) == mode.key:
      width =
        if editor.previewRenderedWidth.val > 0: editor.previewRenderedWidth.val
        else: current.width
    var target = ResponsiveOverrideTarget(modeKey: mode.key, label: mode.label,
      width: width)
    for bp in breakpoints:
      if bp.breakpointApplies(width):
        target.breakpoint = bp
        break
    if breakpoints.len == 0:
      target.refusal = "The project's stylesheet defines no breakpoints, so " &
        "there is nowhere to write a " & mode.label & " override."
    elif target.breakpoint.condition.len == 0:
      target.refusal = "No breakpoint in the project's stylesheet applies to " &
        mode.label & " (" & $width & "px wide), so there is nowhere to " &
        "write its override."
    elif target.breakpoint.breakpointApplies(desktopWidth):
      target.refusal = "The breakpoint that applies to " & mode.label & " (" &
        target.breakpoint.condition & ") applies at Desktop (" &
        $desktopWidth & "px) too, so a declaration there would not override " &
        mode.label & " alone."
    result.add target

proc responsiveOverrideTarget*(editor: EditorVM;
    modeKey: string): ResponsiveOverrideTarget =
  ## `responsiveOverrideTargets`' entry for ``modeKey``; an unknown mode is
  ## refused.
  for target in editor.responsiveOverrideTargets():
    if target.modeKey == modeKey:
      return target
  ResponsiveOverrideTarget(modeKey: modeKey, label: modeKey,
    refusal: "There is no " & modeKey & " mode to write an override for.")

proc responsiveOverrideScope*(editor: EditorVM;
    property: string): tuple[choice: SourceScopeChoice, refusal: string] =
  ## The scope a responsive override of ``property`` is written at: the
  ## selection's class rule. An override is a declaration in a rule repeated
  ## inside a breakpoint's `@media` block; the local instance and the token,
  ## schema and fixture scopes have no rule to repeat.
  let element = editor.inspector.selectedElement.val
  if element.tag.len == 0:
    return (SourceScopeChoice(), "Select an element before setting a " &
      "responsive override.")
  var prop = PropertyInfo()
  var found = false
  for candidate in element.properties:
    if candidate.name == property:
      prop = candidate
      found = true
      break
  if not found:
    return (SourceScopeChoice(), "Can't change " & propertyLabel(property) &
      " on this element.")
  var unwritable = -1
  let choices = editor.sourceScopeChoices(prop)
  for i, choice in choices:
    if choice.kind != sskSharedClass: continue
    if choice.editable: return (choice, "")
    if unwritable < 0: unwritable = i
  if unwritable >= 0:
    let reason = choices[unwritable].reason
    return (choices[unwritable],
      if reason.len > 0: reason
      else: "The class rule that owns " & property & " has no source-backed " &
        "writer in the project schema.")
  (SourceScopeChoice(), "No class rule owns " & property & " for this " &
    "element. A responsive override is written into the element's class " &
    "rule repeated inside a breakpoint, and its other scopes have no rule " &
    "to repeat.")

proc responsiveOverridePlan(editor: EditorVM; property, value,
    previousValue: string; target: ResponsiveOverrideTarget): tuple[
    plan: SourceEditPlan; refusal: string] =
  ## The plan a responsive override of ``property`` to ``value`` for
  ## ``target`` would stage, planned without staging it, or the refusal its
  ## commit would give. ``previousValue`` is what the breakpoint's rule
  ## declares for the property now ("" for none), which the write verifies.
  if editor.inspector.selectedElement.val.tag.len == 0:
    return (SourceEditPlan(), "Select an element before setting a " &
      "responsive override.")
  if not editor.workspacePermissions.val.writeSource:
    return (SourceEditPlan(), "This project is view-only, so changes cannot be saved.")
  if editor.hasAsyncSourceProject or editor.inspectorSourceCommit != nil:
    return (SourceEditPlan(), "The native source connection does not write " &
      "responsive overrides.")
  if target.refusal.len > 0:
    return (SourceEditPlan(), target.refusal)
  let scope = editor.responsiveOverrideScope(property)
  if scope.refusal.len > 0:
    return (SourceEditPlan(), scope.refusal)
  let planned = editor.plannedInspectorCommit(property, value, sskSharedClass,
    "This " & property & " override was rejected.")
  if planned.refusal.len > 0:
    return (SourceEditPlan(), planned.refusal)
  var plan = planned.plan
  let condition = target.breakpoint.condition
  plan.breakpointCondition = condition
  plan.oldValue = previousValue.strip()
  plan.expectedOldValue = previousValue.strip()
  if value.strip().len == 0:
    plan.planKind = cspPropertyRemoval
    plan.newValue = ""
  let refusal = editor.sourcePlanCommitRefusal(plan)
  if refusal.len > 0:
    return (SourceEditPlan(), refusal)
  (plan, "")

proc responsiveOverrideRefusal*(editor: EditorVM; property, value,
    previousValue: string; target: ResponsiveOverrideTarget): string =
  ## Why a responsive override of ``property`` to ``value`` for ``target``
  ## would be refused at the act, or "" -- asked without staging anything
  ## (editor spec "Saving": a refusal the editor can know at the act is made
  ## at the act).
  editor.responsiveOverridePlan(property, value, previousValue, target).refusal

proc commitResponsiveOverride*(editor: EditorVM; property, value,
    previousValue: string;
    target: ResponsiveOverrideTarget): ResponsiveOverrideOutcome =
  ## Set ``property`` to ``value`` for ``target``'s mode only: the
  ## declaration is written in the selection's class rule repeated inside the
  ## mode's breakpoint, and an empty value removes that declaration. One
  ## edit on the undo timeline, journaled for the automatic write like any
  ## row commit; refused at the act, with nothing changed, for every reason
  ## `responsiveOverrideRefusal` gives.
  ##
  ## The selection's value changes only when the override applies at the
  ## width the preview is showing; elsewhere the inspector keeps showing the
  ## value that applies there.
  let planned = editor.responsiveOverridePlan(property, value, previousValue,
    target)
  if planned.refusal.len > 0:
    editor.inspector.editDiagnostics.val = @[PropertyEditDiagnostic(
      kind: pedSchemaViolation, message: planned.refusal, property: property)]
    return ResponsiveOverrideOutcome(ok: false, message: planned.refusal)
  var plan = planned.plan
  editor.inspector.stampHistoryEntry(plan)
  editor.inspector.inheritUnwrittenExpectation(plan)
  plan = editor.withRecordedPriority(plan)
  let beforeElement = editor.inspector.selectedElement.val
  var afterElement = beforeElement
  if editor.activeBreakpoint.val.condition == plan.breakpointCondition and
      plan.newValue.len > 0:
    for i, prop in afterElement.properties:
      if prop.name == property:
        afterElement.properties[i].value = plan.newValue
        if prop.authoredValue.len > 0:
          afterElement.properties[i].authoredValue = plan.newValue
        break
    afterElement = afterElement.withShorthandSides(property, plan.newValue)
  let record = EditRecord(file: plan.file, line: plan.line,
    property: plan.property, oldValue: plan.oldValue, newValue: plan.newValue,
    origin: poTailwindClass, originDetail: plan.originDetail, scope: plan.scope,
    sourceScope: plan.sourceScope, isShared: true, editOrigin: peoInspector,
    sourcePlanKind: plan.planKind)
  editor.inspector.selectedElement.val = afterElement
  editor.inspector.journalSourceEdit(plan)
  editor.inspector.undoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[
      CSSPropertyEditTransaction] =
    result = prev
    result.add CSSPropertyEditTransaction(record: record, sourceEdit: plan,
      beforeElement: beforeElement, afterElement: afterElement)
  editor.inspector.redoStack.val = @[]
  editor.inspector.editDiagnostics.val = @[]
  editor.workspaceEditStage.val = wesDirty
  editor.chat.accumulatedEdits.update proc(prev: seq[EditRecord]): seq[EditRecord] =
    result = prev
    result.add record
  ResponsiveOverrideOutcome(ok: true, plan: plan)

proc withTokenValueExpectation(editor: EditorVM;
    plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` expecting its token's value instead of a direct `var()`
  ## reference to that token, for a token-scope plan of a row whose value is
  ## that reference. The token is the foundation token the plan's schema key
  ## names; its value is the editor's (with an unwritten edit of it, the
  ## act-time question maps it back to the source, `onDiskExpectation`).
  result = plan
  if plan.sourceScope notin {sskComponentToken, sskSemanticToken,
      sskGlobalPrimitiveToken} or plan.planKind == cspPropertyRemoval:
    return
  # The row's priority (`!important`) and the comments around it are not
  # part of the reference.
  let reference = plan.expectedOldValue.cssValueWithoutPriority().strip()
  if not (reference.startsWith("var(") and reference.endsWith(")")):
    return
  # A comment inside the var() is whitespace, as CSS reads it.
  let inner = reference[4 .. ^2].withoutCssComments().strip()
  for token in editor.foundations.tokens.val:
    if token.schemaKey.len > 0 and token.schemaKey == plan.schemaKey and
        token.property.startsWith("--") and inner == token.property:
      result.expectedOldValue = token.value
      return

proc withCapturedTokenExpectation(editor: EditorVM;
    plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` expecting its token's value, for a token-scope plan that
  ## expects nothing: a row read from the preview without provenance
  ## (`computed:`, `iframe-dom:`, `capturedWithoutProvenance`). Applied only
  ## after the act-time check admitted the plan as it was -- the project's
  ## writer admits a row that expects nothing only where the element's own
  ## declaration is a direct `var()` of the token -- so the write can still
  ## tell the token changed underneath (editor spec "Saving": such a change
  ## is refused by the write itself). The token's value is the editor's;
  ## with an unwritten edit of it, that edit is written first.
  result = plan
  if plan.sourceScope notin {sskComponentToken, sskSemanticToken,
      sskGlobalPrimitiveToken} or plan.planKind == cspPropertyRemoval or
      plan.expectedOldValue.len > 0:
    return
  for token in editor.foundations.tokens.val:
    if token.schemaKey.len > 0 and token.schemaKey == plan.schemaKey and
        token.property.startsWith("--") and token.value.len > 0:
      result.expectedOldValue = token.value
      return

proc editSharedDesignProperty*(editor: EditorVM; property, newValue: string;
    sourceScope: SourceScopeChoiceKind): SharedDesignEditResult {.discardable.} =
  result = editor.planSharedDesignEdit(property, newValue, sourceScope)
  if result.status != pesAccepted:
    editor.inspector.editDiagnostics.val = result.diagnostics
    return

  # A row whose value is a direct `var(--token)` reference, edited at that
  # token's scope, expects the token's value -- the reference is its value
  # by definition and verifies nothing -- so the write can still tell the
  # token changed underneath (editor spec "Saving": such a change is refused
  # by the write itself).
  result.sourceEdit = editor.withTokenValueExpectation(result.sourceEdit)
  # The scope was admitted on the field's current value, but a plan's
  # identity can depend on the value committed (a token reference sets its
  # token, an empty value removes the declaration). Check the plan that will
  # actually be journaled.
  let admission = editor.sourcePlanCommitRefusal(result.sourceEdit)
  if admission.len > 0:
    let refused = PropertyEditDiagnostic(kind: pedSchemaViolation,
      message: admission & " Nothing was changed.",
      file: result.sourceEdit.file, line: result.sourceEdit.line,
      property: property)
    editor.inspector.editDiagnostics.val = @[refused]
    return SharedDesignEditResult(status: pesRejected, editor: result.editor,
      diagnostics: @[refused])
  # Admitted expecting nothing: a token-scope edit of a captured row now
  # expects the token's value, asked again so a model the source no longer
  # matches is refused here rather than by the write.
  let captured = editor.withCapturedTokenExpectation(result.sourceEdit)
  if captured.expectedOldValue != result.sourceEdit.expectedOldValue:
    let stale = editor.sourcePlanCommitRefusal(captured)
    if stale.len > 0:
      let refused = PropertyEditDiagnostic(kind: pedSchemaViolation,
        message: stale & " Nothing was changed.",
        file: captured.file, line: captured.line, property: property)
      editor.inspector.editDiagnostics.val = @[refused]
      return SharedDesignEditResult(status: pesRejected, editor: result.editor,
        diagnostics: @[refused])
    result.sourceEdit = captured
  var plan = result.sourceEdit
  editor.inspector.stampHistoryEntry(plan)
  editor.inspector.inheritUnwrittenExpectation(plan)
  plan = editor.withRecordedPriority(plan)
  let beforeElement = editor.inspector.selectedElement.val
  var afterElement = beforeElement
  for i, prop in afterElement.properties:
    if prop.name == property:
      afterElement.properties[i].value = plan.newValue
      if prop.authoredValue.len > 0:
        afterElement.properties[i].authoredValue = plan.newValue
      # A property keyed by its element (`<element key>.<property>`, the
      # preview capture's key) keeps its identity, location and origin --
      # its token too, which the schema resolution also keys on --
      # they are what its local-instance scope writes to, and they say how
      # its value was read. Moving them to the shared plan's file, key and
      # origin made every later "local" edit of the row -- and Detach,
      # which is one -- write into the shared rule, expecting the shared
      # value as text in the element's own file, instead of giving this
      # element its own override (editor spec "Edit Routing").
      let elementOwned = beforeElement.schemaKey.len > 0 and
        prop.schemaKey == beforeElement.schemaKey & "." & prop.name
      if not elementOwned:
        afterElement.properties[i].sourceFile = plan.file
        afterElement.properties[i].sourceLine = plan.line
        afterElement.properties[i].schemaKey = plan.schemaKey
        afterElement.properties[i].tokenName = plan.tokenName
        afterElement.properties[i].originDetail = plan.originDetail
      break
  afterElement = afterElement.withShorthandSides(property, plan.newValue)

  let record = EditRecord(file: plan.file, line: plan.line,
    property: plan.property, oldValue: plan.oldValue, newValue: plan.newValue,
    origin: poThemeToken, originDetail: plan.originDetail, scope: plan.scope,
    sourceScope: plan.sourceScope, isShared: plan.scope == pesShared,
    editOrigin: peoInspector, sourcePlanKind: plan.planKind)
  var transaction = CSSPropertyEditTransaction(record: record,
    sourceEdit: plan, beforeElement: beforeElement, afterElement: afterElement)
  let overridden = editor.withRuleOrderedSides(transaction)
  if overridden.len > 0:
    let refused = PropertyEditDiagnostic(kind: pedSchemaViolation,
      message: overridden & " Nothing was changed.", file: plan.file,
      line: plan.line, property: property)
    editor.inspector.editDiagnostics.val = @[refused]
    return SharedDesignEditResult(status: pesRejected, editor: result.editor,
      diagnostics: @[refused])
  result.sideFollowers = transaction.sideFollowersAfter
  result.previewRule = transaction.previewRule
  editor.inspector.selectedElement.val = transaction.afterElement
  editor.inspector.journalSourceEdit(plan)
  editor.inspector.undoStack.update proc(prev: seq[CSSPropertyEditTransaction]): seq[
      CSSPropertyEditTransaction] =
    result = prev
    result.add transaction
  editor.inspector.redoStack.val = @[]
  editor.inspector.editDiagnostics.val = @[]
  editor.workspaceEditStage.val = wesDirty
  editor.chat.accumulatedEdits.update proc(prev: seq[EditRecord]): seq[EditRecord] =
    result = prev
    result.add record

proc detachSharedDesignProperty*(editor: EditorVM;
    property: string): SharedDesignEditResult {.discardable.} =
  let element = editor.inspector.selectedElement.val
  var prop = PropertyInfo()
  var found = false
  for candidate in element.properties:
    if candidate.name == property:
      prop = candidate
      found = true
      break
  if not found:
    let diagnostic = PropertyEditDiagnostic(kind: pedUnknownProperty,
      message: "This element has no shared style to detach.",
      file: element.sourceFile, line: element.sourceLine, property: property)
    editor.inspector.editDiagnostics.val = @[diagnostic]
    return SharedDesignEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  result = editor.planSharedDesignEdit(property, prop.value, sskSharedClass)
  if result.status != pesAccepted:
    editor.inspector.editDiagnostics.val = result.diagnostics
    return
  discard editor.detachStyleClass(property)
  result.sourceEdit = editor.inspector.pendingSourceEdits.val[^1]

proc promoteSharedDesignProperty*(editor: EditorVM; property, newValue: string;
    targetScope: SourceScopeChoiceKind): SharedDesignEditResult {.discardable.} =
  editor.editSharedDesignProperty(property, newValue, targetScope)

proc tokenizeSharedDesignProperty*(editor: EditorVM; property,
    tokenKey: string): SharedDesignEditResult {.discardable.} =
  if tokenKey.strip().len == 0:
    let element = editor.inspector.selectedElement.val
    let diagnostic = PropertyEditDiagnostic(kind: pedInvalidTokenReference,
      message: "Choose a design token before tokenizing a shared property.",
      file: element.sourceFile, line: element.sourceLine, property: property)
    editor.inspector.editDiagnostics.val = @[diagnostic]
    return SharedDesignEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let matches = editor.designSystemSchema.val.nodes.filterIt(
    it.key.sameTokenKey(tokenKey) and
    it.kind in {dsnFoundation, dsnSemanticToken, dsnComponentToken})
  if matches.len != 1:
    let element = editor.inspector.selectedElement.val
    let diagnostic = PropertyEditDiagnostic(kind: pedInvalidTokenReference,
      message:
        if matches.len == 0:
          "No source-backed design token matches '" & tokenKey & "'."
        else:
          "Multiple design tokens match '" & tokenKey & "'; choose an unambiguous token key.",
      file: element.sourceFile, line: element.sourceLine, property: property)
    editor.inspector.editDiagnostics.val = @[diagnostic]
    return SharedDesignEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let target =
    case matches[0].kind
    of dsnComponentToken:
      sskComponentToken
    of dsnFoundation:
      sskGlobalPrimitiveToken
    else:
      sskSemanticToken
  editor.editSharedDesignProperty(property, "token(" & tokenKey & ")", target)

func styleScopeChoiceLabel*(kind: StyleScopeChoiceKind): string =
  case kind
  of sscLocalInstance: "Local instance"
  of sscStoryFixture: "Story fixture"
  of sscComponentSchema: "Component schema"
  of sscComponentToken: "Component token"
  of sscSharedClass: "Shared class"
  of sscSemanticToken: "Semantic token"
  of sscGlobalPrimitiveToken: "Global primitive token"

func styleCascadeLayerLabel*(kind: StyleCascadeLayerKind): string =
  case kind
  of sclFinalValue: "Final value"
  of sclLocalOverride: "Local override"
  of sclStoryFixture: "Story fixture"
  of sclComponentSchema: "Component schema"
  of sclComponentToken: "Component token"
  of sclSharedClass: "Shared class"
  of sclSemanticToken: "Semantic token"
  of sclGlobalPrimitiveToken: "Global primitive token"
  of sclInheritedValue: "Inherited value"
  of sclGeneratedFallback: "Generated fallback"

func tokenKindForNode(node: DesignSchemaNode): FoundationTokenKind =
  case node.kind
  of dsnFoundation:
    ftkColorPalette
  of dsnSemanticToken:
    if cssPropertyCategory(node.property) == cpcColor:
      ftkSemanticColor
    else:
      ftkSpacingScale
  of dsnComponentToken:
    if cssPropertyCategory(node.property) == cpcColor:
      ftkSemanticColor
    else:
      ftkSpacingScale
  else:
    ftkAccessibilityConstraint

func classNameFromOriginDetail(detail: string): string =
  let text = detail.strip()
  if text.startsWith("class:"):
    result = text[6 .. ^1].strip()
  elif text.startsWith("layout-class:"):
    result = text["layout-class:".len .. ^1].strip()
  if result.startsWith("."):
    result = result[1 .. ^1]
  if result.contains(" "):
    result = result.splitWhitespace()[0]

func classNameFromNode(node: DesignSchemaNode): string =
  if node.name.len > 0:
    result = node.name
  elif node.key.startsWith("classes."):
    result = node.key["classes.".len .. ^1]
  else:
    result = node.key
  result = result.strip()
  if result.startsWith("."):
    result = result[1 .. ^1]

func schemaScopeForNode(kind: DesignSchemaNodeKind): StyleScopeChoiceKind =
  case kind
  of dsnStoryFixture:
    sscStoryFixture
  of dsnComponentVariant, dsnComponentState, dsnDensityMode, dsnResponsiveMode,
      dsnStyleDefinition:
    sscComponentSchema
  of dsnComponentToken:
    sscComponentToken
  of dsnClassDefinition:
    sscSharedClass
  of dsnSemanticToken:
    sscSemanticToken
  of dsnFoundation:
    sscGlobalPrimitiveToken

func layerKindForProperty(prop: PropertyInfo;
    node: DesignSchemaNode = DesignSchemaNode()): StyleCascadeLayerKind =
  if node.key.len > 0:
    case node.kind
    of dsnStoryFixture:
      return sclStoryFixture
    of dsnComponentVariant, dsnComponentState, dsnDensityMode,
        dsnResponsiveMode, dsnStyleDefinition:
      return sclComponentSchema
    of dsnComponentToken:
      return sclComponentToken
    of dsnClassDefinition:
      return sclSharedClass
    of dsnSemanticToken:
      return sclSemanticToken
    of dsnFoundation:
      return sclGlobalPrimitiveToken
  case prop.origin
  of poTailwindClass:
    sclSharedClass
  of poSetStyle:
    sclLocalOverride
  of poThemeToken:
    sclSemanticToken
  of poConstant:
    if prop.sharedCount > 0: sclComponentSchema else: sclLocalOverride
  of poInherited:
    sclInheritedValue

func colorEquals(a, b: string): bool =
  a.strip().toLowerAscii() == b.strip().toLowerAscii()

func literalTokenCandidate(prop: PropertyInfo): bool =
  let value = prop.value.strip()
  if value.startsWith("token(") or value.startsWith("var("):
    return false
  let category = cssPropertyCategory(prop.name)
  if category == cpcColor:
    return value.startsWith("#") or value.startsWith("rgb(") or
      value.startsWith("hsl(")
  category in {cpcSpacing, cpcSize, cpcBorder, cpcTypography} and
    parseCssPropertyValue(prop.name, value).kind in {cvkLength, cvkPercentage}

func matchesTokenValue(prop: PropertyInfo; node: DesignSchemaNode): bool =
  node.value.len > 0 and prop.value.colorEquals(node.value) and
    cssPropertyCategory(prop.name) == cssPropertyCategory(node.property)

proc tokenChain*(editor: EditorVM; tokenOrValue: string): seq[string] =
  var current = tokenNameFromRaw(tokenOrValue)
  if current.len == 0:
    current = tokenOrValue
  if current.len == 0:
    return @[]
  var seen: seq[string] = @[]
  while current.len > 0 and current.toLowerAscii() notin seen:
    result.add current
    seen.add current.toLowerAscii()
    var next = ""
    for token in editor.foundations.tokens.val:
      if token.key.sameTokenKey(current):
        if token.aliasOf.len > 0:
          next = token.aliasOf
        else:
          next = tokenNameFromRaw(token.value)
        break
    if next.len == 0:
      for node in editor.designSystemSchema.val.nodes:
        if node.key.sameTokenKey(current):
          next = tokenNameFromRaw(node.value)
          break
    current = next

func classEntryFromNode(node: DesignSchemaNode): StyleClassEntry =
  StyleClassEntry(
    className: node.classNameFromNode(),
    properties: @[PropertyInfo(name: node.property, value: node.value,
      origin: poConstant, originDetail: "class:" & node.classNameFromNode(),
      sourceFile: node.sourceSpan.file, sourceLine: node.sourceSpan.line,
      sharedCount: node.usageCount, schemaKey: node.key)],
    sourceFile: node.sourceSpan.file,
    sourceLine: node.sourceSpan.line,
    schemaKey: node.key,
    sharedCount: node.usageCount,
    editable: node.sourceSpan.hasSource)

proc reusableStyleClasses*(editor: EditorVM; query = ""): seq[StyleClassEntry] =
  let needle = query.toLowerAscii().strip()
  for node in editor.designSystemSchema.val.nodes:
    if node.kind != dsnClassDefinition:
      continue
    let entry = node.classEntryFromNode()
    if needle.len == 0 or needle in entry.className.toLowerAscii() or
        needle in node.property.toLowerAscii() or needle in node.value.toLowerAscii():
      result.add entry

proc selectedStyleProperty(editor: EditorVM; property: string): PropertyInfo =
  let element = editor.inspector.selectedElement.val
  for prop in element.properties:
    if prop.name == property:
      return prop
  if property.len == 0 and element.properties.len > 0:
    return element.properties[0]
  PropertyInfo(name: property, value: "", origin: poInherited,
    originDetail: "generated-fallback", sourceFile: element.sourceFile,
    sourceLine: element.sourceLine, schemaKey: element.schemaKey,
    directStyleAllowed: true)

proc findSelectedStyleProperty(editor: EditorVM; property: string): tuple[
    ok: bool, prop: PropertyInfo] =
  let element = editor.inspector.selectedElement.val
  for candidate in element.properties:
    if candidate.name == property:
      return (true, candidate)
  (false, PropertyInfo(name: property, sourceFile: element.sourceFile,
    sourceLine: element.sourceLine, schemaKey: element.schemaKey))

proc styleScopeChoices*(editor: EditorVM; prop: PropertyInfo): seq[
    StyleScopeChoice] =
  let schema = editor.designSystemSchema.val
  proc makeChoice(kind: StyleScopeChoiceKind; file = ""; line = 0;
      schemaKey = ""; editable = false; reason = ""): StyleScopeChoice =
    StyleScopeChoice(kind: kind, label: kind.styleScopeChoiceLabel(),
      sourceFile: file, sourceLine: line, schemaKey: schemaKey,
      editable: editable, impact: editor.designSchemaImpact(schemaKey),
      reason: reason)

  let element = editor.inspector.selectedElement.val
  result.add makeChoice(sscLocalInstance, element.sourceFile,
    element.sourceLine, element.schemaKey,
    element.sourceFile.len > 0 or prop.directStyleAllowed,
    "Edits only the selected rendered element.")

  for kind in [sscStoryFixture, sscComponentSchema, sscComponentToken,
      sscSharedClass, sscSemanticToken, sscGlobalPrimitiveToken]:
    var best = DesignSchemaNode()
    for node in schema.nodes:
      if node.property != prop.name:
        continue
      if node.kind.schemaScopeForNode() == kind:
        best = node
        break
    if best.key.len > 0:
      result.add makeChoice(kind, best.sourceSpan.file, best.sourceSpan.line, best.key,
        best.sourceSpan.hasSource, "Source-backed " & kind.styleScopeChoiceLabel().toLowerAscii())
    else:
      result.add makeChoice(kind, "", 0, "", false,
        "No project schema owner is currently mapped for this scope.")

proc styleCascadeLayers*(editor: EditorVM; prop: PropertyInfo): seq[
    StyleCascadeLayer] =
  let element = editor.inspector.selectedElement.val
  let tokenChain =
    if prop.tokenName.len > 0: editor.tokenChain(prop.tokenName)
    else: editor.tokenChain(prop.value)
  let inherited =
    if prop.origin == poInherited: prop.value else: ""
  result.add StyleCascadeLayer(kind: sclFinalValue, property: prop.name,
    value: prop.value, finalValue: prop.value, inheritedValue: inherited,
    tokenChain: tokenChain, sourceFile: prop.sourceFile,
    sourceLine: prop.sourceLine, schemaKey: prop.schemaKey,
    editable: false, editScope: sscLocalInstance)

  let ownership = editor.resolveDesignSourceOwnership(prop.name)
  if ownership.ok:
    result.add StyleCascadeLayer(
      kind: prop.layerKindForProperty(ownership.schemaNode),
      property: prop.name,
      value: if ownership.schemaNode.value.len > 0: ownership.schemaNode.value else: prop.value,
      finalValue: prop.value,
      inheritedValue: inherited,
      overridden: ownership.schemaNode.value.len > 0 and
        ownership.schemaNode.value != prop.value,
      tokenChain: tokenChain,
      className: ownership.ownership.cssModuleClass,
      sourceFile: ownership.ownership.sourceSpan.file,
      sourceLine: ownership.ownership.sourceSpan.line,
      schemaKey: ownership.nodeKey,
      editable: ownership.ownership.sourceSpan.hasSource,
      editScope: ownership.schemaNode.kind.schemaScopeForNode())
  else:
    result.add StyleCascadeLayer(kind: prop.layerKindForProperty(),
      property: prop.name, value: prop.value, finalValue: prop.value,
      inheritedValue: inherited, tokenChain: tokenChain,
      className: prop.originDetail.classNameFromOriginDetail(),
      sourceFile: prop.sourceFile, sourceLine: prop.sourceLine,
      schemaKey: prop.schemaKey, editable: prop.hasSource or prop.directStyleAllowed,
      editScope: if prop.sharedCount > 0: sscSharedClass else: sscLocalInstance)

  for candidate in element.properties:
    if candidate.name == prop.name and candidate.origin == poInherited and
        candidate.value != prop.value:
      result.add StyleCascadeLayer(kind: sclInheritedValue,
        property: prop.name, value: candidate.value, finalValue: prop.value,
        inheritedValue: candidate.value, overridden: true,
        sourceFile: candidate.sourceFile, sourceLine: candidate.sourceLine,
        schemaKey: candidate.schemaKey, editable: false,
        editScope: sscLocalInstance)

  if result.len == 1:
    result.add StyleCascadeLayer(kind: sclGeneratedFallback,
      property: prop.name, value: prop.value, finalValue: prop.value,
      inheritedValue: inherited, overridden: false,
      sourceFile: prop.sourceFile, sourceLine: prop.sourceLine,
      schemaKey: prop.schemaKey, editable: prop.directStyleAllowed,
      editScope: sscLocalInstance)

proc tokenManagerItems*(editor: EditorVM; query = ""): seq[TokenManagerItem] =
  let needle = query.toLowerAscii().strip()
  for token in editor.foundations.tokens.val:
    if needle.len > 0 and needle notin token.key.toLowerAscii() and
        needle notin token.value.toLowerAscii():
      continue
    var schemaNode = DesignSchemaNode()
    for node in editor.designSystemSchema.val.nodes:
      if node.key.sameTokenKey(token.key):
        schemaNode = node
        break
    let schemaKey =
      if token.schemaKey.len > 0: token.schemaKey
      elif schemaNode.key.len > 0: schemaNode.key
      else: token.key
    let sourceFile =
      if token.sourceFile.len > 0: token.sourceFile else: schemaNode.sourceSpan.file
    let sourceLine =
      if token.sourceLine > 0: token.sourceLine else: schemaNode.sourceSpan.line
    var mergedToken = token
    if mergedToken.foreground.len == 0:
      mergedToken.foreground = schemaNode.foreground
    if mergedToken.background.len == 0:
      mergedToken.background = schemaNode.background
    if mergedToken.minContrast <= 0:
      mergedToken.minContrast = schemaNode.minContrast
    var item = TokenManagerItem(key: token.key, value: token.value,
      aliasOf: token.aliasOf, kind: token.kind, modes: schemaNode.modeValues,
      sourceFile: sourceFile, sourceLine: sourceLine, schemaKey: schemaKey,
      editable: sourceFile.len > 0 and schemaKey.len > 0,
      dependentStories: token.affectedStories,
      impact: editor.designSchemaImpact(schemaKey))
    for story in schemaNode.stories:
      item.dependentStories.addStoryOnce story
    item.contrastRatio = contrastRatio(
      if mergedToken.foreground.len > 0: mergedToken.foreground else: token.value,
      mergedToken.background)
    item.minContrast = mergedToken.minContrast
    for prop in editor.inspector.selectedElement.val.properties:
      if prop.tokenName.sameTokenKey(token.key) or
          prop.value.tokenNameFromRaw.sameTokenKey(token.key):
        item.usages.add prop
    item.diagnostics = editor.validateFoundationTokenEdit(mergedToken, token.value)
    result.add item

  for node in editor.designSystemSchema.val.nodes:
    if node.kind notin {dsnFoundation, dsnSemanticToken, dsnComponentToken}:
      continue
    if editor.foundations.tokens.val.anyIt(it.key.sameTokenKey(node.key)):
      continue
    if needle.len > 0 and needle notin node.key.toLowerAscii() and
        needle notin node.value.toLowerAscii():
      continue
    var item = TokenManagerItem(key: node.key, value: node.value,
      aliasOf: tokenNameFromRaw(node.value), kind: node.tokenKindForNode(),
      modes: node.modeValues, impact: editor.designSchemaImpact(node.key),
      contrastRatio: contrastRatio(node.foreground, node.background),
      minContrast: node.minContrast, dependentStories: node.stories,
      sourceFile: node.sourceSpan.file, sourceLine: node.sourceSpan.line,
      schemaKey: node.key, editable: node.sourceSpan.hasSource)
    if item.impact.diagnostics.anyIt(it.kind == dsdContrastImpact):
      item.diagnostics.add FoundationEditDiagnostic(
        kind: fedContrastViolation,
        message: "Token contrast ratio is below the required threshold.",
        key: node.key,
        file: node.sourceSpan.file,
        line: node.sourceSpan.line)
    result.add item

func stylePlan(operation: StyleClassOperationKind; file: string; line: int;
    property = ""; oldValue = ""; newValue = ""; originDetail = "";
    schemaKey = ""; tokenName = "";
    planKind = cspStructuredSchemaUpdate): SourceEditPlan =
  SourceEditPlan(
    file: file,
    line: line,
    property: property,
    oldValue: oldValue,
    newValue: newValue,
    originDetail: originDetail,
    scope: if operation in {scokPromoteLocalOverride, scokTokenizeValue}: pesShared else: pesLocal,
    sourceScope:
      if operation == scokTokenizeValue or planKind == cspTokenUpdate:
        sskComponentToken
      elif operation in {scokPromoteLocalOverride, scokDetachClass}:
        sskSharedClass
      else:
        sskLocalInstance,
    planKind: planKind,
    schemaKey: schemaKey,
    tokenName: tokenName,
    reversible: true,
    previewBefore: originDetail & " " & property & ": " & oldValue,
    previewAfter: originDetail & " " & property & ": " & newValue,
    formatterHook: "format-style-manager",
    regeneratorHook:
      if planKind in {cspStructuredSchemaUpdate, cspTokenUpdate}:
        "regenerate-design-system"
      else:
        "",
    conflictKey: file & ":" & $line & ":" & property & ":" & $operation,
    expectedOldValue: oldValue)

proc styleDiagnostics*(editor: EditorVM; prop: PropertyInfo): seq[
    StyleDiagnostic] =
  let schema = editor.designSystemSchema.val
  for node in schema.nodes:
    if node.kind in {dsnFoundation, dsnSemanticToken, dsnComponentToken} and
        prop.literalTokenCandidate() and prop.matchesTokenValue(node):
      let plan = stylePlan(scokTokenizeValue, prop.sourceFile, prop.sourceLine,
        prop.name, prop.value, "token(" & node.key & ")",
        "style-tokenize:" & node.key, node.key, node.key, cspTokenUpdate)
      result.add StyleDiagnostic(kind: sdkHardcodedColorMatchingToken,
        message: "Hardcoded value matches token " & node.key & ".",
        property: prop.name, value: prop.value, tokenKey: node.key,
        file: prop.sourceFile, line: prop.sourceLine, sourceBackedFix: plan)
      if prop.sharedCount == 0:
        result.add StyleDiagnostic(kind: sdkOneOffValueShouldBeToken,
          message: "One-off value should be promoted to a reusable token.",
          property: prop.name, value: prop.value, tokenKey: node.key,
          file: prop.sourceFile, line: prop.sourceLine, sourceBackedFix: plan)

  var classNames: seq[string] = @[]
  for node in schema.nodes:
    if node.kind == dsnClassDefinition:
      let className = node.classNameFromNode().toLowerAscii()
      if className in classNames:
        result.add StyleDiagnostic(kind: sdkDuplicateClass,
          message: "Duplicate class definition for " & node.classNameFromNode() & ".",
          property: node.property, value: node.value,
          className: node.classNameFromNode(), file: node.sourceSpan.file,
          line: node.sourceSpan.line,
          sourceBackedFix: stylePlan(scokRenameClass, node.sourceSpan.file,
            node.sourceSpan.line, "class", node.classNameFromNode(),
            node.classNameFromNode() & "-copy", "style-class:rename",
            node.key))
      else:
        classNames.add className

  if prop.sharedCount > 1 or prop.origin == poTailwindClass:
    result.add StyleDiagnostic(kind: sdkUnsafeDetachment,
      message: "Detaching this class affects shared style ownership; use a source-backed local override.",
      property: prop.name, value: prop.value,
      className: prop.originDetail.classNameFromOriginDetail(),
      file: prop.sourceFile, line: prop.sourceLine,
      sourceBackedFix: stylePlan(scokDetachClass, prop.sourceFile,
        prop.sourceLine, prop.name, prop.value, prop.value,
        "style-class:detach", prop.schemaKey, planKind = cspInlineStyleUpdate))

proc styleManagerSnapshot*(editor: EditorVM; property: string;
    search = ""): StyleManagerSnapshot =
  let prop = editor.selectedStyleProperty(property)
  result.property = prop.name
  result.finalValue = prop.value
  result.inheritedValue = if prop.origin == poInherited: prop.value else: ""
  result.reusableStyles = editor.reusableStyleClasses(search)
  result.cascadeLayers = editor.styleCascadeLayers(prop)
  result.scopeChoices = editor.styleScopeChoices(prop)
  result.tokenItems = editor.tokenManagerItems(search)
  result.diagnostics = editor.styleDiagnostics(prop)

  let currentClass = prop.originDetail.classNameFromOriginDetail()
  if currentClass.len > 0:
    result.currentClassStack.add StyleClassEntry(className: currentClass,
      properties: @[prop], sourceFile: prop.sourceFile,
      sourceLine: prop.sourceLine, schemaKey: prop.schemaKey,
      sharedCount: prop.sharedCount, editable: prop.hasSource)
  for layer in result.cascadeLayers:
    if layer.className.len > 0 and
        not result.currentClassStack.anyIt(it.className == layer.className):
      result.currentClassStack.add StyleClassEntry(className: layer.className,
        sourceFile: layer.sourceFile, sourceLine: layer.sourceLine,
        schemaKey: layer.schemaKey, sharedCount: prop.sharedCount,
        editable: layer.editable)

proc stageStyleOperation(editor: EditorVM; operation: StyleClassOperationKind;
    classEntry: StyleClassEntry; plan: SourceEditPlan): StyleOperationResult =
  editor.inspector.journalSourceEdit(plan, replaceExisting = false)
  editor.workspaceEditStage.val = wesDirty
  StyleOperationResult(status: pesAccepted, operation: operation,
    classEntry: classEntry, sourceEdit: plan)

func styleDiagnostic(kind: StyleDiagnosticKind; prop: PropertyInfo;
    message: string; tokenKey = ""; className = ""): StyleDiagnostic =
  StyleDiagnostic(kind: kind, message: message, property: prop.name,
    value: prop.value, tokenKey: tokenKey, className: className,
    file: prop.sourceFile, line: prop.sourceLine)

func rejectStyleOperation(operation: StyleClassOperationKind; prop: PropertyInfo;
    message: string; tokenKey = ""; className = ""): StyleOperationResult =
  let diagnostic = styleDiagnostic(
    if operation == scokTokenizeValue: sdkHardcodedColorMatchingToken
    else: sdkUnsafeDetachment,
    prop, message, tokenKey, className)
  StyleOperationResult(status: pesRejected, operation: operation,
    classEntry: StyleClassEntry(className: className, properties: @[prop],
      sourceFile: prop.sourceFile, sourceLine: prop.sourceLine,
      schemaKey: prop.schemaKey, editable: false),
    diagnostics: @[diagnostic])

proc styleScopeMatches(editor: EditorVM; prop: PropertyInfo;
    scope: StyleScopeChoiceKind; targetKey = ""): seq[DesignSchemaNode] =
  for node in editor.designSystemSchema.val.nodes:
    if node.kind.schemaScopeForNode() != scope:
      continue
    if targetKey.len > 0:
      if node.key.sameTokenKey(targetKey):
        result.add node
    elif node.property == prop.name:
      result.add node

proc resolveStyleScope(editor: EditorVM; prop: PropertyInfo;
    scope: StyleScopeChoiceKind; targetKey = ""): tuple[
      ok: bool, key: string, file: string, line: int, diagnostics: seq[
      StyleDiagnostic]] =
  if scope == sscLocalInstance:
    result.ok = prop.hasSource or prop.directStyleAllowed
    result.key = if targetKey.len > 0: targetKey else: prop.schemaKey
    result.file = prop.sourceFile
    result.line = prop.sourceLine
    if not result.ok:
      result.diagnostics.add styleDiagnostic(sdkUnsafeDetachment, prop,
        "Local style scope has no source-backed writer.")
    return

  let matches = editor.styleScopeMatches(prop, scope, targetKey)
  if matches.len == 0:
    result.diagnostics.add styleDiagnostic(sdkUnsafeDetachment, prop,
      "No source-backed " & scope.styleScopeChoiceLabel().toLowerAscii() &
        " owner is mapped for this property.")
    return
  if matches.len > 1:
    var exact = DesignSchemaNode()
    for node in matches:
      if node.key in [prop.schemaKey, prop.tokenName, prop.variantKey]:
        exact = node
        break
    if exact.key.len == 0:
      result.diagnostics.add styleDiagnostic(sdkUnsafeDetachment, prop,
        "Multiple " & scope.styleScopeChoiceLabel().toLowerAscii() &
          " owners match this property; choose an unambiguous schema key.")
      return
    result.key = exact.key
    result.file = exact.sourceSpan.file
    result.line = exact.sourceSpan.line
    result.ok = exact.sourceSpan.hasSource
  else:
    result.key = matches[0].key
    result.file = matches[0].sourceSpan.file
    result.line = matches[0].sourceSpan.line
    result.ok = matches[0].sourceSpan.hasSource
  if not result.ok:
    result.diagnostics.add styleDiagnostic(sdkUnsafeDetachment, prop,
      "The selected " & scope.styleScopeChoiceLabel().toLowerAscii() &
        " owner has no writable source span.")

proc createStyleClass*(editor: EditorVM; className, property,
    value: string): StyleOperationResult {.discardable.} =
  let element = editor.inspector.selectedElement.val
  let file = if element.sourceFile.len > 0: element.sourceFile else: "style-manager.css"
  let line = if element.sourceLine > 0: element.sourceLine else: 1
  let schemaKey = "classes." & className
  let entry = StyleClassEntry(className: className,
    properties: @[PropertyInfo(name: property, value: value,
      origin: poConstant, originDetail: "class:" & className,
      sourceFile: file, sourceLine: line, schemaKey: schemaKey)],
    sourceFile: file, sourceLine: line, schemaKey: schemaKey,
    sharedCount: 1, editable: true)
  let plan = stylePlan(scokCreateClass, file, line, property,
    "/* style-manager:" & className & " */",
    "." & className & " { " & property & ": " & value & "; }",
    "style-class:create:" & className, schemaKey)
  editor.stageStyleOperation(scokCreateClass, entry, plan)

proc renameStyleClass*(editor: EditorVM; oldClassName,
    newClassName: string): StyleOperationResult {.discardable.} =
  var entry = StyleClassEntry(className: oldClassName)
  for candidate in editor.reusableStyleClasses():
    if candidate.className == oldClassName:
      entry = candidate
      break
  if entry.sourceFile.len == 0:
    entry.sourceFile = editor.inspector.selectedElement.val.sourceFile
    entry.sourceLine = editor.inspector.selectedElement.val.sourceLine
    entry.schemaKey = "classes." & oldClassName
  let plan = stylePlan(scokRenameClass, entry.sourceFile, max(1, entry.sourceLine),
    "class", oldClassName, newClassName, "style-class:rename",
    entry.schemaKey)
  entry.className = newClassName
  editor.stageStyleOperation(scokRenameClass, entry, plan)

proc duplicateStyleClass*(editor: EditorVM; className,
    newClassName: string): StyleOperationResult {.discardable.} =
  var entry = StyleClassEntry(className: className)
  for candidate in editor.reusableStyleClasses():
    if candidate.className == className:
      entry = candidate
      break
  if entry.sourceFile.len == 0:
    entry.sourceFile = editor.inspector.selectedElement.val.sourceFile
    entry.sourceLine = editor.inspector.selectedElement.val.sourceLine
    entry.schemaKey = "classes." & className
  let oldText = "." & className
  let newText = "." & className & "\n." & newClassName
  let plan = stylePlan(scokDuplicateClass, entry.sourceFile,
    max(1, entry.sourceLine), "class", oldText, newText,
    "style-class:duplicate", "classes." & newClassName)
  entry.className = newClassName
  entry.schemaKey = "classes." & newClassName
  editor.stageStyleOperation(scokDuplicateClass, entry, plan)

proc detachStyleClass*(editor: EditorVM; property: string): StyleOperationResult {.discardable.} =
  let found = editor.findSelectedStyleProperty(property)
  if not found.ok:
    return rejectStyleOperation(scokDetachClass, found.prop,
      "This element has no style to detach.")
  let prop = found.prop
  let className = prop.originDetail.classNameFromOriginDetail()
  if className.len == 0:
    return rejectStyleOperation(scokDetachClass, prop,
      "Only class-backed properties can be detached.", className = className)
  if not (prop.hasSource or prop.directStyleAllowed):
    return rejectStyleOperation(scokDetachClass, prop,
      "Detaching this class requires a source-backed local style target.",
      className = className)
  let entry = StyleClassEntry(className: className, properties: @[prop],
    sourceFile: prop.sourceFile, sourceLine: prop.sourceLine,
    schemaKey: prop.schemaKey, sharedCount: prop.sharedCount,
    editable: prop.hasSource or prop.directStyleAllowed)
  let plan = stylePlan(scokDetachClass, prop.sourceFile, prop.sourceLine,
    prop.name, prop.value, prop.value, "style-class:detach:" & className,
    prop.schemaKey, planKind = cspInlineStyleUpdate)
  result = editor.stageStyleOperation(scokDetachClass, entry, plan)
  if prop.sharedCount > 1 or prop.origin == poTailwindClass:
    result.diagnostics.add styleDiagnostic(sdkUnsafeDetachment, prop,
      "Detaching this class affects shared style ownership; verify the generated local override.",
      className = className)

proc promoteLocalOverride*(editor: EditorVM; property: string;
    scope: StyleScopeChoiceKind; targetKey = ""): StyleOperationResult {.discardable.} =
  let found = editor.findSelectedStyleProperty(property)
  if not found.ok:
    return rejectStyleOperation(scokPromoteLocalOverride, found.prop,
      "This element has no style to promote.")
  let prop = found.prop
  if prop.origin != poSetStyle and prop.sharedCount > 0:
    return rejectStyleOperation(scokPromoteLocalOverride, prop,
      "Only local overrides can be promoted to shared source scopes.")
  let resolved = editor.resolveStyleScope(prop, scope, targetKey)
  if not resolved.ok:
    return StyleOperationResult(status: pesRejected,
      operation: scokPromoteLocalOverride,
      classEntry: StyleClassEntry(properties: @[prop], sourceFile: prop.sourceFile,
        sourceLine: prop.sourceLine, schemaKey: prop.schemaKey),
      diagnostics: resolved.diagnostics)
  let key =
    if targetKey.len > 0: targetKey
    elif resolved.key.len > 0: resolved.key
    elif prop.schemaKey.len > 0: prop.schemaKey
    else:
      case scope
      of sscSharedClass: "classes." & prop.name
      of sscSemanticToken: "semantic." & prop.name
      of sscGlobalPrimitiveToken: "primitive." & prop.name
      of sscComponentToken: "component." & prop.name
      of sscStoryFixture: "fixture." & prop.name
      of sscComponentSchema: "schema." & prop.name
      of sscLocalInstance: "local." & prop.name
  let planKind =
    if scope in {sscComponentToken, sscSemanticToken, sscGlobalPrimitiveToken}:
      cspTokenUpdate
    elif scope == sscSharedClass:
      cspStructuredSchemaUpdate
    else:
      cspStructuredSchemaUpdate
  let plan = stylePlan(scokPromoteLocalOverride,
    if resolved.file.len > 0: resolved.file else: prop.sourceFile,
    max(1, if resolved.line > 0: resolved.line else: prop.sourceLine),
    prop.name, prop.value, prop.value,
    "style-promote:" & scope.styleScopeChoiceLabel(), key,
    if planKind == cspTokenUpdate: key else: "", planKind)
  editor.stageStyleOperation(scokPromoteLocalOverride,
    StyleClassEntry(className: prop.originDetail.classNameFromOriginDetail(),
      properties: @[prop], sourceFile: plan.file,
      sourceLine: plan.line, schemaKey: key, editable: true),
    plan)

proc tokenizeStyleValue*(editor: EditorVM; property,
    tokenKey: string): StyleOperationResult {.discardable.} =
  let found = editor.findSelectedStyleProperty(property)
  if not found.ok:
    return rejectStyleOperation(scokTokenizeValue, found.prop,
      "This element has no style to turn into a token.",
      tokenKey = tokenKey)
  let prop = found.prop
  if tokenKey.strip().len == 0:
    return rejectStyleOperation(scokTokenizeValue, prop,
      "Choose a design token before tokenizing this value.", tokenKey = tokenKey)
  let scope =
    if tokenKey.startsWith("component."): sscComponentToken
    elif tokenKey.startsWith("primitive.") or tokenKey.startsWith("foundation."):
      sscGlobalPrimitiveToken
    else:
      sscSemanticToken
  let resolved = editor.resolveStyleScope(prop, scope, tokenKey)
  if not resolved.ok:
    return StyleOperationResult(status: pesRejected,
      operation: scokTokenizeValue,
      classEntry: StyleClassEntry(properties: @[prop], sourceFile: prop.sourceFile,
        sourceLine: prop.sourceLine, schemaKey: tokenKey),
      diagnostics: resolved.diagnostics)
  let newValue = "token(" & tokenKey & ")"
  let plan = stylePlan(scokTokenizeValue,
    if resolved.file.len > 0: resolved.file else: prop.sourceFile,
    max(1, if resolved.line > 0: resolved.line else: prop.sourceLine),
    prop.name, prop.value, newValue, "style-tokenize:" & tokenKey,
    tokenKey, tokenKey, cspTokenUpdate)
  editor.stageStyleOperation(scokTokenizeValue,
    StyleClassEntry(properties: @[prop], sourceFile: plan.file,
      sourceLine: plan.line, schemaKey: tokenKey, editable: true),
    plan)

proc foundationDiagnostic(kind: FoundationEditDiagnosticKind;
    token: FoundationTokenEntry; message: string): FoundationEditDiagnostic =
  FoundationEditDiagnostic(
    kind: kind,
    message: message,
    key: token.key,
    file: token.sourceFile,
    line: token.sourceLine)

func sourcePlan(token: FoundationTokenEntry; newValue: string): SourceEditPlan =
  SourceEditPlan(
    file: token.sourceFile,
    line: token.sourceLine,
    property: token.property,
    oldValue: token.value,
    newValue: newValue.strip(),
    originDetail: "schema:" & token.schemaKey,
    scope: pesShared,
    sourceScope: sskGlobalPrimitiveToken,
    planKind: cspTokenUpdate,
    schemaKey: token.schemaKey,
    tokenName: token.key,
    reversible: true,
    previewBefore: token.property & ": " & token.value,
    previewAfter: token.property & ": " & newValue.strip(),
    formatterHook: "format-foundation-token",
    regeneratorHook: "regenerate-design-system",
    conflictKey: token.sourceFile & ":" & $token.sourceLine & ":" & token.property,
    expectedOldValue: token.value)

func foundationTokenKindLabel*(kind: FoundationTokenKind): string =
  case kind
  of ftkColorPalette: "Color"
  of ftkSemanticColor: "Semantic aliases"
  of ftkTypographyScale: "Typography"
  of ftkSpacingScale: "Spacing"
  of ftkRadiusScale: "Radius"
  of ftkShadow: "Shadow"
  of ftkMotion: "Motion"
  of ftkBreakpoint: "Breakpoints"
  of ftkDensity: "Density"
  of ftkAccessibilityConstraint: "Accessibility"

func foundationTokenKindSlug*(kind: FoundationTokenKind): string =
  case kind
  of ftkColorPalette: "color"
  of ftkSemanticColor: "semantic"
  of ftkTypographyScale: "typography"
  of ftkSpacingScale: "spacing"
  of ftkRadiusScale: "radius"
  of ftkShadow: "shadow"
  of ftkMotion: "motion"
  of ftkBreakpoint: "breakpoint"
  of ftkDensity: "density"
  of ftkAccessibilityConstraint: "accessibility"

func allFoundationTokenKinds*(): seq[FoundationTokenKind] =
  @[
    ftkColorPalette,
    ftkSemanticColor,
    ftkTypographyScale,
    ftkSpacingScale,
    ftkRadiusScale,
    ftkShadow,
    ftkMotion,
    ftkBreakpoint,
    ftkDensity,
    ftkAccessibilityConstraint
  ]

func isTokenAliasValue(value: string): bool =
  value.startsWith("token(") or value.startsWith("$")

func validCssLength(value: string): bool =
  ## Whether ``value`` is a length a Foundations length token may hold. The
  ## amount must be a finite number, as the inspector's length check
  ## requires (`tryParseFloatValue`): `1e999px` overflows to infinity, and
  ## `infpx` or `nanpx` name no number at all, so each is refused rather
  ## than written into the token.
  let normalized = value.strip().toLowerAscii()
  if normalized == "0":
    return true
  for suffix in ["px", "rem", "em", "%", "vh", "vw"]:
    if normalized.endsWith(suffix):
      var amount = 0.0
      return tryParseFloatValue(normalized[0 ..< normalized.len - suffix.len],
        amount)
  false

func tokenMatchesSearch(token: FoundationTokenEntry; query: string): bool =
  if query.len == 0:
    return true
  let q = query.toLowerAscii()
  q in token.key.toLowerAscii() or q in token.value.toLowerAscii() or
    q in token.aliasOf.toLowerAscii() or q in token.property.toLowerAscii() or
    q in token.schemaKey.toLowerAscii()

proc aliasTarget(tokens: seq[FoundationTokenEntry]; key: string): string =
  for token in tokens:
    if token.key.sameTokenKey(key):
      if token.aliasOf.len > 0:
        return token.aliasOf
      return token.value
  ""

proc hasAliasCycle(tokens: seq[FoundationTokenEntry]; startKey,
    newAlias: string): bool =
  var seen: seq[string] = @[startKey.toLowerAscii()]
  var current = newAlias
  while current.len > 0:
    let lowered = current.toLowerAscii()
    if lowered in seen:
      return true
    seen.add lowered
    current = tokens.aliasTarget(current)

proc noteTokenEditedLocally*(editor: EditorVM; key: string) =
  ## Mark a token as carrying an unsaved local value.
  var edited = editor.locallyEditedTokens.val
  for existing in edited:
    if existing.sameTokenKey(key):
      return
  edited.add key
  editor.locallyEditedTokens.val = edited

proc clearLocalTokenEdits*(editor: EditorVM) =
  ## Called once a save has made source agree with the editor. After that a
  ## refresh SHOULD take the file's values -- they are the user's own, now
  ## written down.
  editor.locallyEditedTokens.val = @[]

func mergeTokensPreservingLocalEdits*(fromSource: seq[FoundationTokenEntry];
    current: seq[FoundationTokenEntry];
    locallyEdited: seq[string]): seq[FoundationTokenEntry] =
  ## What the token list becomes when the project reports new values.
  ##
  ## Source wins for every token the user has not touched -- that is the
  ## whole point of refreshing. The user wins for the ones they have, because
  ## the alternative is a rebuild quietly discarding work in progress, and
  ## because they can still see what the file says by saving or reverting.
  ##
  ## A token the user edited that has DISAPPEARED from source is dropped: it
  ## no longer exists, and keeping a local edit to a deleted token would show
  ## a row that nothing can write.
  result = fromSource
  if locallyEdited.len == 0:
    return
  for i, token in result:
    var isLocal = false
    for key in locallyEdited:
      if key.sameTokenKey(token.key):
        isLocal = true
        break
    if not isLocal:
      continue
    for existing in current:
      if existing.key.sameTokenKey(token.key):
        result[i] = existing
        break

proc foundationImpact*(editor: EditorVM; tokenKey: string): FoundationTokenImpact =
  result.tokenKey = tokenKey
  for prop in editor.inspector.selectedElement.val.properties:
    if prop.tokenName.sameTokenKey(tokenKey) or
        prop.value.tokenNameFromRaw.sameTokenKey(tokenKey):
      result.affectedProperties.add prop
  for token in editor.foundations.tokens.val:
    if token.key.sameTokenKey(tokenKey):
      for story in token.affectedStories:
        result.affectedStories.addStoryOnce story
  result.message = $result.affectedProperties.len & " properties and " &
    $result.affectedStories.len & " stories depend on " & tokenKey & "."

proc validateFoundationTokenEdit(editor: EditorVM; token: FoundationTokenEntry;
    newValue: string): seq[FoundationEditDiagnostic] =
  let value = newValue.strip()
  if token.schemaKey.len == 0 or token.sourceFile.len == 0:
    result.add foundationDiagnostic(fedMissingTokenSchema, token,
      "Foundation token edits require a project schema entry.")
  if value.len == 0:
    result.add foundationDiagnostic(fedInvalidTokenValue, token,
      "Foundation token values cannot be blank.")
  if token.kind in {ftkColorPalette, ftkSemanticColor}:
    let parsed = hexColorChannels(value)
    let aliasLike = value.isTokenAliasValue
    if not parsed.ok and not aliasLike:
      result.add foundationDiagnostic(fedInvalidTokenValue, token,
        "Color tokens must use a hex color or token alias.")
  # A token alias names one token the project defines, as a use site's
  # design-token spelling must (`unknownDesignTokenDiagnostics`), and does
  # not close a cycle -- whatever the edited token's kind: the chain is
  # read through every token's `aliasOf` (`hasAliasCycle`). An alias with
  # no key (`token()`, `$a b`), to an undefined key, or closing a cycle
  # would be written and break this token and every use of it.
  if value.isTokenAliasValue:
    let aliasKey = tokenNameFromRaw(value)
    if aliasKey.len == 0:
      result.add foundationDiagnostic(fedInvalidTokenValue, token,
        "Token references must name a token.")
    elif designTokenUndefined(editor.designSystemSchema.val,
        editor.foundations.tokens.val, aliasKey):
      result.add foundationDiagnostic(fedInvalidTokenValue, token,
        "Unknown design token '" & aliasKey & "'.")
    elif editor.foundations.tokens.val.hasAliasCycle(token.key, aliasKey):
      result.add foundationDiagnostic(fedAliasCycle, token,
        "Token aliases cannot form a cycle.")
  if token.kind in {ftkSpacingScale, ftkRadiusScale, ftkBreakpoint} and
      not value.validCssLength and not value.isTokenAliasValue:
    result.add foundationDiagnostic(fedInvalidTokenValue, token,
      foundationTokenKindLabel(token.kind) &
      " tokens must use a CSS length or token alias.")
  if token.kind == ftkTypographyScale and not value.validCssLength and
      not value.isTokenAliasValue and "font" notin token.property.toLowerAscii():
    result.add foundationDiagnostic(fedInvalidTokenValue, token,
      "Typography size tokens must use a CSS length or token alias.")
  if token.kind == ftkShadow and not value.isTokenAliasValue and
      (not value.contains(" ") or not value.contains("#")):
    result.add foundationDiagnostic(fedInvalidTokenValue, token,
      "Shadow tokens must include offsets and a color or use a token alias.")
  if token.kind == ftkMotion and not value.isTokenAliasValue:
    let lowered = value.toLowerAscii()
    if not (lowered.endsWith("ms") or lowered.endsWith("s") or
        "ease" in lowered or "cubic-bezier" in lowered):
      result.add foundationDiagnostic(fedInvalidTokenValue, token,
        "Motion tokens must use a duration or timing-function value.")
  if token.minContrast > 0:
    let foreground =
      if token.kind == ftkAccessibilityConstraint: value
      elif token.foreground.len > 0: token.foreground
      else: value
    let ratio = contrastRatio(foreground, token.background)
    if ratio > 0 and ratio < token.minContrast:
      result.add foundationDiagnostic(fedContrastViolation, token,
        "Token contrast ratio " & $ratio & " is below " & $token.minContrast & ".")

proc setFoundationCategory*(editor: EditorVM;
    kind: FoundationTokenKind): bool {.discardable.} =
  editor.foundations.selectedCategory.val = kind
  for token in editor.foundations.tokens.val:
    if token.kind == kind and token.tokenMatchesSearch(
        editor.foundations.searchFilter.val):
      editor.foundations.selectedTokenKey.val = token.key
      return true
  editor.foundations.selectedTokenKey.val = ""
  false

proc setFoundationSearch*(editor: EditorVM; query: string) =
  editor.foundations.searchFilter.val = query
  let current = editor.foundations.selectedTokenKey.val
  for token in editor.foundations.tokens.val:
    if token.kind == editor.foundations.selectedCategory.val and
        token.tokenMatchesSearch(query):
      if token.key.sameTokenKey(current):
        return
  discard editor.setFoundationCategory(editor.foundations.selectedCategory.val)

proc selectFoundationToken*(editor: EditorVM; key: string): bool {.discardable.} =
  for token in editor.foundations.tokens.val:
    if token.key.sameTokenKey(key):
      editor.foundations.selectedCategory.val = token.kind
      editor.foundations.selectedTokenKey.val = token.key
      return true
  false

type DependentTokenEdit = enum
  dteNone      ## no later edit of the token is in effect
  dteWritten   ## one is in effect and was written
  dtePending   ## one is in effect and not written yet

proc dependentTokenEdit(editor: EditorVM; mine: SourceEditPlan): DependentTokenEdit =
  ## Whether a later edit of the token ``mine`` edits is still in effect: an
  ## entry of any history, newer than ``mine`` and keyed by the same schema
  ## entry, that is on its undo stack (it was not undone), or a pending plan
  ## of such an edit. A row edit at the token's scope expects the value
  ## ``mine`` gives the token, and once written it is the value on disk; an
  ## undo of ``mine`` would either leave the pending one expecting a value
  ## nothing writes, or put back lines its write replaced.
  ##
  ## A pending plan counts only while its edit is in effect: its entry is on
  ## an undo stack. A plan whose entry is on a redo stack is that entry
  ## being taken back, which is what makes the undo of ``mine`` possible.
  ## So is a plan whose entry is on no stack at all: the restoration of an
  ## edit that was undone and whose redo entry a later edit then cut off.
  ## That edit is gone from the timeline, and the restoration puts back the
  ## value ``mine`` gives the token, which the undo of ``mine`` then expects.
  result = dteNone
  if mine.historyId <= 0 or mine.schemaKey.len == 0: return
  var inEffect: seq[int] = @[]
  template collectInEffect(stack: untyped) =
    for e in stack.val:
      if e.sourceEdit.historyId > 0: inEffect.add e.sourceEdit.historyId
  collectInEffect(editor.inspector.undoStack)
  collectInEffect(editor.vectorEditor.undoStack)
  collectInEffect(editor.foundations.undoStack)
  collectInEffect(editor.variants.undoStack)
  for plan in editor.inspector.pendingSourceEdits.val:
    if plan.schemaKey == mine.schemaKey and plan.historyId > mine.historyId and
        plan.historyId in inEffect:
      return dtePending
  template scanApplied(stack: untyped) =
    for e in stack.val:
      if e.sourceEdit.schemaKey == mine.schemaKey and
          e.sourceEdit.historyId > mine.historyId:
        result = dteWritten
  scanApplied(editor.inspector.undoStack)
  scanApplied(editor.vectorEditor.undoStack)
  scanApplied(editor.foundations.undoStack)
  scanApplied(editor.variants.undoStack)

proc foundationStepRefusal(editor: EditorVM; redo: bool): string =
  ## Why undoing (or redoing) the top Foundations entry is refused at the
  ## act, or "" -- asked without moving anything, by the step itself and by
  ## the editor's Undo/Redo, which reports this reason
  ## (`delegatedHistoryRefusal`). See `undoFoundationTokenEdit` and
  ## `redoFoundationTokenEdit` for the two rules.
  if not redo:
    let stack = editor.foundations.undoStack.val
    if stack.len == 0: return
    let entry = stack[^1]
    let dependent = editor.dependentTokenEdit(entry.sourceEdit)
    if dependent != dteNone:
      return "Undo refused: a later" &
        (if dependent == dtePending: ", unwritten" else: ", written") &
        " edit of the " & entry.key & " token depends on this one. Undo " &
        "that edit first. Nothing was changed."
  else:
    let stack = editor.foundations.redoStack.val
    if stack.len == 0: return
    let entry = stack[^1]
    # Cut off exactly as `liveRedo` reads it: older than the newest undo entry.
    if @[entry].liveRedo(editor.newestUndoId()).len == 0:
      return "Redo refused: a later edit was made after this edit of the " &
        entry.key & " token was undone, so it can no longer be redone. " &
        "Nothing was changed."

proc undoFoundationTokenEdit*(editor: EditorVM): bool {.discardable.} =
  ## Undo the latest foundation token edit. The editor's own Undo runs it
  ## through the one history timeline (`runEditorCommand(eckUndo)`), which
  ## reaches it only when it is the newest edit. Called directly, a later
  ## edit of the same token that is still in effect -- an inspector row's
  ## edit at the token's scope, which expects the value this edit gives the
  ## token -- may depend on it (`dependentTokenEdit`):
  ##
  ## - not written yet, it would be left expecting a value nothing writes;
  ## - written, the lines this edit wrote are no longer on disk, so the
  ##   write would refuse to put back what they replaced, and the undo would
  ##   stay pending.
  ##
  ## Either way the undo is refused at the act, with nothing changed and the
  ## reason in the Foundations diagnostics, until that later edit is undone
  ## (editor spec "Saving": a refusal the editor can know at the act is made
  ## at the act). A later edit that was undone does not count, written or
  ## not: its undo puts back the value this edit gave the token.
  let stack = editor.foundations.undoStack.val
  if stack.len == 0:
    return false
  let entry = stack[^1]
  let refusal = editor.foundationStepRefusal(redo = false)
  if refusal.len > 0:
    editor.foundations.diagnostics.val = @[FoundationEditDiagnostic(
      kind: fedMissingTokenSchema, message: refusal, key: entry.key)]
    return false
  var updated = editor.foundations.tokens.val
  for i, token in updated:
    if token.key.sameTokenKey(entry.key):
      updated[i] = entry.beforeToken
      break
  let step = editor.inspector.sourceHistoryStep(
    editor.foundations.undoStack.val, editor.foundations.redoStack.val, redo = false)
  editor.foundations.tokens.val = updated
  editor.foundations.selectedTokenKey.val = entry.key
  editor.foundations.undoStack.val = stack[0 ..< stack.len - 1]
  editor.foundations.redoStack.update proc(prev: seq[FoundationEditHistoryEntry]): seq[
      FoundationEditHistoryEntry] =
    result = prev
    result.add entry
  editor.applySourceHistoryStep(step, entry.sourceEdit, replaceExisting = true)
  editor.foundations.unwrittenUndos.noteUnwrittenUndo(entry,
    editor.inspector.pendingSourceEdits.val)
  editor.journalSupersededHistoryBelow(editor.foundations.undoStack.val,
    entry.sourceEdit)
  true

proc redoFoundationTokenEdit*(editor: EditorVM): bool {.discardable.} =
  ## Redo the most recently undone foundation token edit. The editor's own
  ## Redo runs it through the one history timeline, which first drops redo
  ## entries a later edit cut off (`pruneCutOffRedo`). Called directly, the
  ## top entry may be such an entry -- an inspector row edited the token at
  ## its scope after this edit was undone -- and redoing it would stage a
  ## plan that expects a value the later edit replaced, which the write then
  ## refuses and leaves pending. So it is refused at the act, with nothing
  ## changed and the reason in the Foundations diagnostics (editor spec
  ## "Saving": a refusal the editor can know at the act is made at the act).
  let stack = editor.foundations.redoStack.val
  if stack.len == 0:
    return false
  let entry = stack[^1]
  let refusal = editor.foundationStepRefusal(redo = true)
  if refusal.len > 0:
    editor.foundations.diagnostics.val = @[FoundationEditDiagnostic(
      kind: fedMissingTokenSchema, message: refusal, key: entry.key)]
    return false
  var updated = editor.foundations.tokens.val
  for i, token in updated:
    if token.key.sameTokenKey(entry.key):
      updated[i] = entry.afterToken
      break
  let step = editor.inspector.sourceHistoryStep(
    editor.foundations.undoStack.val, editor.foundations.redoStack.val, redo = true)
  editor.foundations.tokens.val = updated
  editor.foundations.selectedTokenKey.val = entry.key
  editor.foundations.redoStack.val = stack[0 ..< stack.len - 1]
  editor.foundations.undoStack.update proc(prev: seq[FoundationEditHistoryEntry]): seq[
      FoundationEditHistoryEntry] =
    result = prev
    result.add entry
  editor.applySourceHistoryStep(step, entry.sourceEdit, replaceExisting = true)
  true

proc editFoundationToken*(editor: EditorVM; key, newValue: string): FoundationEditResult {.discardable.} =
  var tokenIndex = -1
  var token = FoundationTokenEntry()
  for i, candidate in editor.foundations.tokens.val:
    if candidate.key.sameTokenKey(key):
      tokenIndex = i
      token = candidate
      break
  if tokenIndex < 0:
    let diagnostic = FoundationEditDiagnostic(
      kind: fedMissingTokenSchema,
      message: "Unknown foundation token '" & key & "'.",
      key: key)
    editor.foundations.diagnostics.val = @[diagnostic]
    return FoundationEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let diagnostics = editor.validateFoundationTokenEdit(token, newValue)
  if diagnostics.len > 0:
    editor.foundations.diagnostics.val = diagnostics
    return FoundationEditResult(status: pesRejected, diagnostics: diagnostics)
  # Refused at the act where nothing could write it (`stagedWriteRefusal`).
  let unwritable = editor.stagedWriteRefusal()
  if unwritable.len > 0:
    let diagnostic = FoundationEditDiagnostic(kind: fedMissingTokenSchema,
      message: unwritable, key: key, file: token.sourceFile,
      line: token.sourceLine)
    editor.foundations.diagnostics.val = @[diagnostic]
    return FoundationEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  var plan = token.sourcePlan(newValue)
  # And what the project's writer states against writing this token now
  # (`WorkspaceEditAdapter.editRefusal`: no declaration of it, or several),
  # which the write would otherwise refuse after the edit was previewed and
  # journaled, leaving it pending (editor spec "Saving": a refusal the editor
  # can know at the act is made at the act).
  let writerRefusal = editor.writerEditRefusal(plan)
  if writerRefusal.len > 0:
    let diagnostic = FoundationEditDiagnostic(kind: fedMissingTokenSchema,
      message: writerRefusal & " Nothing was changed.", key: key,
      file: token.sourceFile, line: token.sourceLine)
    editor.foundations.diagnostics.val = @[diagnostic]
    return FoundationEditResult(status: pesRejected,
      diagnostics: @[diagnostic])
  editor.inspector.stampHistoryEntry(plan)
  editor.inspector.inheritUnwrittenExpectation(plan)
  plan = editor.withRecordedPriority(plan)
  var updatedTokens = editor.foundations.tokens.val
  updatedTokens[tokenIndex].value = newValue.strip()
  if newValue.strip().isTokenAliasValue:
    updatedTokens[tokenIndex].aliasOf = tokenNameFromRaw(newValue)
  else:
    updatedTokens[tokenIndex].aliasOf = ""
  let afterToken = updatedTokens[tokenIndex]
  editor.foundations.tokens.val = updatedTokens
  # Remember that this one is the user's, so a refresh from source does not
  # take it back.
  editor.noteTokenEditedLocally(afterToken.key)

  let impact = editor.foundationImpact(key)
  editor.foundations.impacts.val = @[impact]
  editor.foundations.diagnostics.val = @[]
  editor.foundations.selectedCategory.val = afterToken.kind
  editor.foundations.selectedTokenKey.val = afterToken.key
  editor.foundations.undoStack.update proc(prev: seq[FoundationEditHistoryEntry]): seq[
      FoundationEditHistoryEntry] =
    result = prev
    result.add FoundationEditHistoryEntry(
      key: token.key,
      beforeToken: token,
      afterToken: afterToken,
      sourceEdit: plan)
  editor.foundations.redoStack.val = @[]
  editor.inspector.journalSourceEdit(plan)
  editor.workspaceEditStage.val = wesDirty
  editor.scheduleStagedWrite()
  FoundationEditResult(status: pesAccepted, sourceEdit: plan, impacts: @[impact])

proc variantDiagnostic(kind: ComponentVariantDiagnosticKind;
    variant: ComponentVariantDefinition; field: ComponentVariantField;
    message: string): ComponentVariantDiagnostic =
  ComponentVariantDiagnostic(
    kind: kind,
    message: message,
    component: variant.component,
    variantKey: variant.variantKey,
    field: field.name,
    file: field.sourceFile,
    line: field.sourceLine)

func componentPropertyKindLabel*(kind: ComponentPropertyKind): string =
  case kind
  of cpkEnum: "enum"
  of cpkBoolean: "boolean"
  of cpkText: "text"
  of cpkIcon: "icon"
  of cpkSlotContent: "slot/content"
  of cpkDataFixture: "data fixture"
  of cpkDensity: "density"
  of cpkPlatform: "platform"
  of cpkAccessibilityLabel: "accessibility label"

func componentPropertyOptionLabel*(kind: ComponentPropertyKind;
    option: string): string =
  ## The words the editor shows for a component property value or option.
  ## A platform is stored as its stable `PreviewBackend` identifier
  ## (`pbTui`), which source and stories keep, and shown by the backend's
  ## display name (`TUI`); the editor shows no internal identifiers. Every
  ## other kind, and a platform value that names no backend, shows as written.
  if kind == cpkPlatform:
    for backend in PreviewBackend:
      if option == $backend:
        return backendLabel(backend)
  option

func componentPropertyOptions*(prop: ComponentPropertyDefinition): seq[string] =
  ## The stored values the editor offers for a component property: its
  ## declared options. A platform declared without options offers every
  ## backend, stored by its stable identifier, while its value is empty or is
  ## one of those identifiers. Any other platform value is the project's own
  ## word: nothing is offered for it, and it stays editable as text.
  result = prop.options
  if prop.kind == cpkPlatform and result.len == 0:
    var backends: seq[string] = @[]
    for backend in PreviewBackend:
      backends.add $backend
    if prop.value.len == 0 or prop.value in backends:
      result = backends

func componentStateKindLabel*(kind: ComponentStateKind): string =
  case kind
  of cskSize: "size"
  of cskEmphasis: "emphasis"
  of cskTone: "tone"
  of cskSelected: "selected"
  of cskDisabled: "disabled"
  of cskHover: "hover"
  of cskFocus: "focus"
  of cskPressed: "pressed"
  of cskLoading: "loading"
  of cskEmpty: "empty"
  of cskError: "error"
  of cskSuccess: "success"
  of cskProjectSpecific: "project-specific"

func componentStateTargetKind(kind: ComponentStateKind): ComponentEditTargetKind =
  case kind
  of cskHover, cskFocus, cskPressed:
    cetPseudoState
  else:
    cetVariant

func componentFieldTargetKind(kind: ComponentVariantFieldKind): ComponentEditTargetKind =
  case kind
  of cvfkSampleData, cvfkStoryMetadata:
    cetFixture
  of cvfkResponsiveBehavior:
    cetResponsive
  of cvfkProp, cvfkState, cvfkUsageExample:
    cetVariant

func componentPropertyTargetKind(prop: ComponentPropertyDefinition): ComponentEditTargetKind =
  if prop.kind == cpkDataFixture or prop.fixtureKey.len > 0:
    cetFixture
  else:
    cetComponentProp

func componentTargetSourceScope(kind: ComponentEditTargetKind): SourceScopeChoiceKind =
  case kind
  of cetFixture:
    sskStoryFixture
  of cetSharedDesignSystem:
    sskSharedClass
  else:
    sskComponentSchemaApi

func componentBlastRadius(kind: ComponentEditTargetKind): ComponentEditBlastRadiusKind =
  case kind
  of cetFixture:
    cebrOneStory
  of cetSharedDesignSystem:
    cebrSharedDesignSystem
  of cetVariant, cetPseudoState, cetResponsive, cetComponentProp:
    cebrAllVariantsOfComponent

func componentImpactSummary(kind: ComponentEditTargetKind;
    blast: ComponentEditBlastRadiusKind; component: string; usageCount: int): string =
  case blast
  of cebrOneStory:
    "Updates one story fixture for " & component & "."
  of cebrAllVariantsOfComponent:
    "Updates all variants of " & component & "."
  of cebrSharedDesignSystem:
    "Updates every mapped component using this shared design-system property (" &
      $usageCount & " uses)."

proc addUniqueComponentStory(stories: var seq[StoryRef]; story: StoryRef) =
  if story.isEmptyStory:
    return
  for existing in stories:
    if sameStory(existing, story):
      return
  stories.add story

func componentVariantKeys(variants: seq[ComponentVariantDefinition];
    component: string): seq[string] =
  for variant in variants:
    if variant.component == component and variant.variantKey notin result:
      result.add variant.variantKey

proc componentStories(variants: seq[ComponentVariantDefinition];
    component: string): seq[StoryRef] =
  for variant in variants:
    if variant.component == component:
      result.addUniqueComponentStory(variant.story)
      for state in variant.stateControls:
        result.addUniqueComponentStory(state.story)

proc componentEditImpactFor(editor: EditorVM; variant: ComponentVariantDefinition;
    targetKind: ComponentEditTargetKind; sourceFile, schemaKey: string;
    sourceLine: int): ComponentEditImpact =
  let blast = targetKind.componentBlastRadius()
  let stories =
    if blast == cebrOneStory: @[variant.story]
    else: componentStories(editor.variants.variants.val, variant.component)
  let variantKeys =
    if blast == cebrOneStory: @[variant.variantKey]
    else: componentVariantKeys(editor.variants.variants.val, variant.component)
  ComponentEditImpact(
    targetKind: targetKind,
    blastRadius: blast,
    sourceScope: targetKind.componentTargetSourceScope(),
    ownerLabel: "Project component schema",
    schemaKey: schemaKey,
    sourceFile: sourceFile,
    sourceLine: sourceLine,
    affectedComponent: variant.component,
    affectedComponents: @[variant.component],
    affectedStories: stories,
    affectedVariantKeys: variantKeys,
    usageCount:
      if blast == cebrOneStory: 1
      else: max(1, variantKeys.len),
    summary: componentImpactSummary(targetKind, blast, variant.component,
      max(1, variantKeys.len)))

proc componentEditImpactFor(editor: EditorVM; component: string;
    choice: SourceScopeChoice): ComponentEditImpact =
  ComponentEditImpact(
    targetKind: cetSharedDesignSystem,
    blastRadius: cebrSharedDesignSystem,
    sourceScope: choice.kind,
    ownerLabel: choice.ownerLabel,
    schemaKey: choice.schemaKey,
    sourceFile: choice.sourceFile,
    sourceLine: choice.sourceLine,
    affectedComponent: component,
    affectedComponents: choice.affectedComponents,
    affectedStories: choice.affectedStories,
    affectedVariantKeys: componentVariantKeys(editor.variants.variants.val,
      component),
    usageCount: choice.usageCount,
    summary: componentImpactSummary(cetSharedDesignSystem,
      cebrSharedDesignSystem, component, choice.usageCount))

func componentScopeChoice(kind: SourceScopeChoiceKind; schemaKey, sourceFile: string;
    sourceLine: int; impact: ComponentEditImpact): SourceScopeChoice =
  let label = kind.sourceScopeChoiceLabel()
  let scopeImpact = SourceScopeImpact(
    ownerLabel: impact.ownerLabel,
    sourceFile: sourceFile,
    sourceLine: sourceLine,
    schemaKey: schemaKey,
    usageCount: impact.usageCount,
    affectedComponents: impact.affectedComponents,
    affectedStories: impact.affectedStories,
    riskLevel:
      if impact.blastRadius == cebrOneStory: ssrLow
      elif impact.blastRadius == cebrAllVariantsOfComponent: ssrMedium
      else: ssrHigh,
    summary: impact.summary)
  SourceScopeChoice(kind: kind, label: label, ownerLabel: impact.ownerLabel,
    sourceFile: sourceFile, sourceLine: sourceLine, schemaKey: schemaKey,
    editable: schemaKey.len > 0 and sourceFile.len > 0,
    usageCount: impact.usageCount,
    affectedComponents: impact.affectedComponents,
    affectedStories: impact.affectedStories,
    riskLevel: scopeImpact.riskLevel,
    impact: scopeImpact,
    reason: "Project-owned component schema file.")

func requiredComponentStateKinds*(): seq[ComponentStateKind] =
  @[
    cskSize,
    cskEmphasis,
    cskTone,
    cskSelected,
    cskDisabled,
    cskHover,
    cskFocus,
    cskPressed,
    cskLoading,
    cskEmpty,
    cskError,
    cskSuccess
  ]

func requiredComponentStateKeys*(): seq[string] =
  for kind in requiredComponentStateKinds():
    result.add componentStateKindLabel(kind)

proc componentVariantsForComponent*(editor: EditorVM;
    component: string): seq[ComponentVariantDefinition] =
  for variant in editor.variants.variants.val:
    if variant.component == component:
      result.add variant

func propertySourceKey(prop: ComponentPropertyDefinition): string =
  if prop.fixtureKey.len > 0 and prop.kind == cpkDataFixture: prop.fixtureKey
  else: prop.schemaKey

func stateCommand(component, variantKey, stateKey: string): string =
  "create-story:" & component & ":" & variantKey & ":" & stateKey

func stateCoverageDiagnostics*(variants: seq[ComponentVariantDefinition];
    component: string): seq[ComponentStateCoverageDiagnostic] =
  var coveredKeys: seq[string] = @[]
  var seen: seq[string] = @[]
  for variant in variants:
    if variant.component != component:
      continue
    for state in variant.stateControls:
      let identity = variant.variantKey & ":" & state.key
      if identity in seen:
        result.add ComponentStateCoverageDiagnostic(
          kind: cscdDuplicateState,
          message: "State '" & state.key & "' is declared more than once for " &
            variant.variantKey & ".",
          component: component,
          variantKey: variant.variantKey,
          stateKey: state.key,
          suggestion: "Keep one canonical state control and move examples into stories.",
          command: stateCommand(component, variant.variantKey, state.key),
          file: state.sourceFile,
          line: state.sourceLine)
      else:
        seen.add identity
      if state.key notin coveredKeys:
        coveredKeys.add state.key
      if state.value.strip.len == 0:
        result.add ComponentStateCoverageDiagnostic(
          kind: cscdInvalidStateValue,
          message: "State '" & state.key & "' has no value.",
          component: component,
          variantKey: variant.variantKey,
          stateKey: state.key,
          suggestion: "Set an explicit schema value before generating a preview.",
          command: stateCommand(component, variant.variantKey, state.key),
          file: state.sourceFile,
          line: state.sourceLine)
      if state.fixtureName.len == 0:
        result.add ComponentStateCoverageDiagnostic(
          kind: cscdMissingFixture,
          message: "State '" & state.key & "' is missing a story fixture.",
          component: component,
          variantKey: variant.variantKey,
          stateKey: state.key,
          suggestion: "Attach or generate a fixture for this state.",
          command: stateCommand(component, variant.variantKey, state.key),
          file: state.sourceFile,
          line: state.sourceLine)
      if state.story.isEmptyStory:
        result.add ComponentStateCoverageDiagnostic(
          kind: cscdMissingStory,
          message: "State '" & state.key & "' is missing a story.",
          component: component,
          variantKey: variant.variantKey,
          stateKey: state.key,
          suggestion: "Create a story fixture for the " & state.key & " state.",
          command: stateCommand(component, variant.variantKey, state.key),
          file: state.sourceFile,
          line: state.sourceLine)
  for key in requiredComponentStateKeys():
    if key notin coveredKeys:
      result.add ComponentStateCoverageDiagnostic(
        kind: cscdMissingStory,
        message: "Required component state '" & key & "' has no preview story.",
        component: component,
        variantKey: "default",
        stateKey: key,
        suggestion: "Add a state control and story fixture for '" & key & "'.",
        command: stateCommand(component, "default", key))

proc stateCoverageDiagnostics*(editor: EditorVM;
    component: string): seq[ComponentStateCoverageDiagnostic] =
  stateCoverageDiagnostics(editor.variants.variants.val, component)

func variantMatrixPreviews*(variants: seq[ComponentVariantDefinition];
    component: string): seq[ComponentVariantMatrixCell] =
  for variant in variants:
    if variant.component != component:
      continue
    for state in variant.stateControls:
      let covered = state.fixtureName.len > 0 and not state.story.isEmptyStory
      result.add ComponentVariantMatrixCell(
        component: component,
        variantKey: variant.variantKey,
        stateKey: state.key,
        label: variant.variantKey & " / " & state.label,
        story: state.story,
        fixtureName: state.fixtureName,
        covered: covered,
        missingStorySuggestion:
          if covered: ""
          else: "Create story for " & variant.variantKey & " " & state.key,
        createStoryCommand: stateCommand(component, variant.variantKey, state.key))

proc variantMatrixPreviews*(editor: EditorVM;
    component: string): seq[ComponentVariantMatrixCell] =
  variantMatrixPreviews(editor.variants.variants.val, component)

proc componentPropertySurfaces*(editor: EditorVM;
    component: string): seq[ComponentPropertySurface] =
  var apiKeys: seq[string] = @[]
  var apiNames: seq[string] = @[]
  for variant in editor.componentVariantsForComponent(component):
    for prop in variant.properties:
      let targetKind = prop.componentPropertyTargetKind()
      let impact = editor.componentEditImpactFor(variant, targetKind,
        prop.sourceFile, prop.propertySourceKey, prop.sourceLine)
      result.add ComponentPropertySurface(
        component: variant.component,
        variantKey: variant.variantKey,
        property: prop.name,
        value: prop.value,
        surfaceKind: cpskComponentApi,
        targetKind: targetKind,
        sourceScope: targetKind.componentTargetSourceScope(),
        schemaKey: prop.propertySourceKey,
        sourceFile: prop.sourceFile,
        sourceLine: prop.sourceLine,
        documentation: prop.documentation,
        usageGuidance: prop.usageGuidance,
        impact: impact)
      if prop.propertySourceKey.len > 0:
        apiKeys.add prop.propertySourceKey
      apiNames.add prop.name.normalizedCssName()
    for state in variant.stateControls:
      let targetKind = state.kind.componentStateTargetKind()
      let impact = editor.componentEditImpactFor(variant, targetKind,
        state.sourceFile, state.schemaKey, state.sourceLine)
      result.add ComponentPropertySurface(
        component: variant.component,
        variantKey: variant.variantKey,
        property: "state." & state.key,
        value: state.value,
        surfaceKind: cpskComponentApi,
        targetKind: targetKind,
        sourceScope: targetKind.componentTargetSourceScope(),
        schemaKey: state.schemaKey,
        sourceFile: state.sourceFile,
        sourceLine: state.sourceLine,
        documentation: state.label,
        usageGuidance: "State edits use the component schema instead of DOM-only state.",
        impact: impact)
      if state.schemaKey.len > 0:
        apiKeys.add state.schemaKey

  let element = editor.inspector.selectedElement.val
  for prop in element.properties:
    if prop.schemaKey in apiKeys or prop.name.normalizedCssName() in apiNames:
      continue
    let choices = editor.sourceScopeChoices(prop)
    var choice = SourceScopeChoice()
    for candidate in choices:
      if candidate.kind != sskLocalInstance and
          (candidate.schemaKey.len > 0 or candidate.usageCount > 1):
        choice = candidate
        break
    if choice.kind == sskLocalInstance and choices.len > 0:
      choice = choices[0]
    let impact =
      if choice.kind != sskLocalInstance:
        editor.componentEditImpactFor(component, choice)
      else:
        ComponentEditImpact(
          targetKind: cetFixture,
          blastRadius: cebrOneStory,
          sourceScope: sskLocalInstance,
          ownerLabel: "Selected instance",
          schemaKey: prop.schemaKey,
          sourceFile: prop.sourceFile,
          sourceLine: prop.sourceLine,
          affectedComponent: component,
          affectedComponents: @[component],
          affectedStories: @[editor.selectedStory.val],
          affectedVariantKeys: @[],
          usageCount: 1,
          summary: "Updates only the selected rendered element.")
    result.add ComponentPropertySurface(
      component: component,
      property: prop.name,
      value: prop.value,
      surfaceKind: cpskCssOnly,
      targetKind:
        if (choice.kind != sskLocalInstance and choice.usageCount > 1) or
            choice.kind in {sskSharedClass, sskComponentToken, sskSemanticToken,
              sskGlobalPrimitiveToken}:
          cetSharedDesignSystem
        else:
          cetFixture,
      sourceScope: choice.kind,
      schemaKey:
        if choice.schemaKey.len > 0: choice.schemaKey else: prop.schemaKey,
      sourceFile:
        if choice.sourceFile.len > 0: choice.sourceFile else: prop.sourceFile,
      sourceLine:
        if choice.sourceLine > 0: choice.sourceLine else: prop.sourceLine,
      cssOrigin: prop.origin,
      cssOriginDetail: prop.originDetail,
      impact: impact)

proc ensureComponentPropertySchemaForSelectedStory*(editor: EditorVM): bool {.
    discardable.} =
  ## Browser consumers may initially expose only real story metadata. Build a
  ## source-backed runtime schema for the selected story so property/state
  ## controls still route through structured source plans and the pending
  ## journal instead of mutating preview DOM.
  let story = editor.selectedStory.val
  if story.kind notin {skComponent, skPattern} or story.group.len == 0:
    return false
  for variant in editor.variants.variants.val:
    if variant.story.group == story.group and variant.story.name == story.name:
      return false
  let preview = editor.preview.current.val
  let metadata = preview.metadata
  if preview.documentHtml.len == 0 and metadata.sourceFile.len == 0:
    return false
  let file =
    if metadata.sourceFile.len > 0: metadata.sourceFile
    elif preview.metadata.sourceFile.len > 0: preview.metadata.sourceFile
    else: "components/" & story.group.toLowerAscii() & ".schema"
  let line =
    if metadata.sourceLine > 0: metadata.sourceLine else: 1
  let componentKey = story.group.toLowerAscii().replace(" ", "-")
  let variantKey = story.name.toLowerAscii().replace(" ", "-")
  proc prop(name: string; kind: ComponentPropertyKind; value: string;
      options: seq[string] = @[]; offset = 0): ComponentPropertyDefinition =
    ComponentPropertyDefinition(
      name: name,
      kind: kind,
      value: value,
      options: options,
      sourceFile: file,
      sourceLine: line + offset,
      schemaKey: "components." & componentKey & ".properties." & name,
      fixtureKey:
        if kind == cpkDataFixture:
          "fixtures." & componentKey & "." & name
        else:
          "",
      constructor:
        if kind == cpkDataFixture: "story-fixture-constructor"
        else: "component-source-constructor",
      documentation: componentPropertyKindLabel(kind) & " property for " &
        story.group & ".",
      usageGuidance: "Use schema-owned " & name &
        " changes so stories and constructors stay in sync.")
  proc state(key: string; kind: ComponentStateKind; value: string;
      options: seq[string] = @["false", "true"]; offset = 0): ComponentStateControl =
    ComponentStateControl(
      key: key,
      kind: kind,
      label: componentStateKindLabel(kind),
      value: value,
      options: options,
      story:
        if key in ["size", "tone", "success"]:
          story
        else:
          StoryRef(),
      fixtureName:
        if key in ["size", "tone", "success"]:
          metadata.fixtureName
        else:
          "",
      sourceFile: file,
      sourceLine: line + offset,
      schemaKey: "components." & componentKey & ".states." & key,
      projectSpecific: kind == cskProjectSpecific)
  var controls: seq[ComponentStateControl] = @[]
  controls.add state("size", cskSize, "md", @["sm", "md", "lg"], 20)
  controls.add state("emphasis", cskEmphasis, "regular",
    @["subtle", "regular", "strong"], 21)
  controls.add state("tone", cskTone, "neutral",
    @["neutral", "success", "warning", "error"], 22)
  controls.add state("selected", cskSelected, "false", @["false", "true"], 23)
  controls.add state("disabled", cskDisabled, "false", @["false", "true"], 24)
  controls.add state("hover", cskHover, "false", @["false", "true"], 25)
  controls.add state("focus", cskFocus, "false", @["false", "true"], 26)
  controls.add state("pressed", cskPressed, "false", @["false", "true"], 27)
  controls.add state("loading", cskLoading, "false", @["false", "true"], 28)
  controls.add state("empty", cskEmpty, "false", @["false", "true"], 29)
  controls.add state("error", cskError, "false", @["false", "true"], 30)
  controls.add state("success", cskSuccess, "false", @["false", "true"], 31)
  controls.add state("settlement-ready", cskProjectSpecific, "false",
    @["false", "true"], 32)
  # Stored as the stable backend identifiers; the view shows each by its
  # display name (`componentPropertyOptionLabel`).
  var platformOptions: seq[string] = @[]
  for backend in PreviewBackend:
    platformOptions.add $backend
  var all = editor.variants.variants.val
  all.add ComponentVariantDefinition(
    component: story.group,
    variantKey: variantKey,
    story: story,
    fixtureName: metadata.fixtureName,
    metadataName: story.name,
    fields: @[
      ComponentVariantField(name: "story", kind: cvfkStoryMetadata,
        value: story.name, sourceFile: file, sourceLine: line,
        schemaKey: "stories." & componentKey & "." & variantKey)
    ],
    properties: @[
      prop("size", cpkEnum, "md", @["sm", "md", "lg"], 1),
      prop("selected", cpkBoolean, "false", @["false", "true"], 2),
      prop("label", cpkText, story.name, @[], 3),
      prop("leadingIcon", cpkIcon, "none", @["none", "search", "status"], 4),
      prop("content", cpkSlotContent, story.name, @[], 5),
      prop("fixture", cpkDataFixture, metadata.fixtureName, @[], 6),
      prop("density", cpkDensity, "comfortable",
        @["compact", "comfortable"], 7),
      prop("platform", cpkPlatform, $editor.platform.val,
        platformOptions, 8),
      prop("ariaLabel", cpkAccessibilityLabel,
        story.group & " " & story.name, @[], 9)
    ],
    stateControls: controls,
    usageExamples: @[
      UsageExample(
        description: "Prefer schema properties and fixtures over detached DOM edits.",
        isDo: true)
    ])
  editor.variants.variants.val = all
  editor.variants.selectedVariant.val = all.high
  editor.variants.stateDiagnostics.val =
    stateCoverageDiagnostics(all, story.group)
  true

func sourcePlan(variant: ComponentVariantDefinition;
    prop: ComponentPropertyDefinition; newValue: string;
    mode: ComponentPropertyEditMode): SourceEditPlan =
  let key = prop.propertySourceKey
  let targetKind = prop.componentPropertyTargetKind()
  let modeLabel = if mode == cpemAi: "ai" else: "manual"
  let constructor =
    if prop.constructor.len > 0: prop.constructor
    elif prop.kind == cpkDataFixture: "story-fixture-constructor"
    else: "component-schema-constructor"
  SourceEditPlan(
    file: prop.sourceFile,
    line: prop.sourceLine,
    property: prop.name,
    oldValue: prop.value,
    newValue: newValue.strip(),
    originDetail: "component-property:" & modeLabel & ":" & constructor,
    scope: pesShared,
    sourceScope: targetKind.componentTargetSourceScope(),
    planKind: cspStructuredSchemaUpdate,
    schemaKey: key,
    variantKey: variant.variantKey,
    reversible: true,
    previewBefore: prop.name & ": " & prop.value,
    previewAfter: prop.name & ": " & newValue.strip(),
    formatterHook: "format-component-property",
    regeneratorHook: constructor,
    conflictKey: prop.sourceFile & ":" & $prop.sourceLine & ":" &
      variant.component & ":" & variant.variantKey & ":" & prop.name,
    expectedOldValue:
      if constructor in ["component-source-constructor",
          "story-fixture-constructor"]:
        ""
      else:
        prop.value)

func sourcePlan(variant: ComponentVariantDefinition;
    state: ComponentStateControl; newValue: string;
    mode: ComponentPropertyEditMode): SourceEditPlan =
  let modeLabel = if mode == cpemAi: "ai" else: "manual"
  let targetKind = state.kind.componentStateTargetKind()
  SourceEditPlan(
    file: state.sourceFile,
    line: state.sourceLine,
    property: "state." & state.key,
    oldValue: state.value,
    newValue: newValue.strip(),
    originDetail: "component-state:" & modeLabel & ":state-constructor",
    scope: pesShared,
    sourceScope: targetKind.componentTargetSourceScope(),
    planKind: cspStructuredSchemaUpdate,
    schemaKey: state.schemaKey,
    variantKey: variant.variantKey,
    reversible: true,
    previewBefore: state.key & ": " & state.value,
    previewAfter: state.key & ": " & newValue.strip(),
    formatterHook: "format-component-state",
    regeneratorHook: "component-state-constructor",
    conflictKey: state.sourceFile & ":" & $state.sourceLine & ":" &
      variant.component & ":" & variant.variantKey & ":" & state.key,
    expectedOldValue: state.value)

func validateComponentPropertyEdit(variant: ComponentVariantDefinition;
    prop: ComponentPropertyDefinition; newValue: string): seq[
        ComponentVariantDiagnostic] =
  let key = prop.propertySourceKey
  let field = ComponentVariantField(name: prop.name, kind: cvfkProp,
    value: prop.value, sourceFile: prop.sourceFile,
    sourceLine: prop.sourceLine, schemaKey: key)
  if key.len == 0 or prop.sourceFile.len == 0:
    result.add variantDiagnostic(cvdMissingVariantSchema, variant, field,
      "Component property edits require a project schema or fixture entry.")
  if newValue.strip.len == 0:
    result.add variantDiagnostic(cvdInvalidVariantValue, variant, field,
      "Component property values cannot be blank.")
  if prop.kind == cpkEnum and prop.options.len > 0 and
      newValue.strip notin prop.options:
    result.add variantDiagnostic(cvdInvalidVariantValue, variant, field,
      "Component enum property must use one of: " & prop.options.join(", ") & ".")
  if prop.kind == cpkBoolean and newValue.strip notin ["true", "false"]:
    result.add variantDiagnostic(cvdInvalidVariantValue, variant, field,
      "Component boolean properties must be true or false.")
  if prop.kind == cpkDataFixture and prop.fixtureKey.len == 0:
    result.add variantDiagnostic(cvdMissingVariantFixture, variant, field,
      "Data fixture properties require a fixture schema key.")

func validateComponentStateEdit(variant: ComponentVariantDefinition;
    state: ComponentStateControl; newValue: string): seq[
        ComponentVariantDiagnostic] =
  let field = ComponentVariantField(name: "state." & state.key, kind: cvfkState,
    value: state.value, sourceFile: state.sourceFile,
    sourceLine: state.sourceLine, schemaKey: state.schemaKey)
  if state.schemaKey.len == 0 or state.sourceFile.len == 0:
    result.add variantDiagnostic(cvdMissingVariantSchema, variant, field,
      "Component state edits require a project schema entry.")
  if newValue.strip.len == 0:
    result.add variantDiagnostic(cvdInvalidVariantValue, variant, field,
      "Component state values cannot be blank.")
  if state.options.len > 0 and newValue.strip notin state.options:
    result.add variantDiagnostic(cvdInvalidVariantValue, variant, field,
      "Component state must use one of: " & state.options.join(", ") & ".")

proc addPendingComponentPlan(editor: EditorVM; plan: SourceEditPlan) =
  editor.inspector.journalSourceEdit(plan)
  editor.workspaceEditStage.val = wesDirty
  editor.workspaceEditDiagnostics.val = @[]
  editor.scheduleStagedWrite()
  editor.chat.accumulatedEdits.update proc(prev: seq[EditRecord]): seq[
      EditRecord] =
    result = prev
    result.add EditRecord(
      file: plan.file,
      line: plan.line,
      property: plan.property,
      oldValue: plan.oldValue,
      newValue: plan.newValue,
      origin: poConstant,
      originDetail: plan.originDetail,
      scope: pesShared,
      sourceScope: plan.sourceScope,
      isShared: true,
      editOrigin:
        if plan.originDetail.contains(":ai:"): peoAgent else: peoInspector,
      sourcePlanKind: plan.planKind)

proc stageComponentVariantJournal(editor: EditorVM;
    beforeVariant, afterVariant: ComponentVariantDefinition;
    selectedBefore, selectedAfter: int; plan: var SourceEditPlan) =
  editor.inspector.stampHistoryEntry(plan)
  editor.inspector.inheritUnwrittenExpectation(plan)
  let staged = plan
  editor.addPendingComponentPlan(staged)
  editor.variants.undoStack.update proc(prev: seq[ComponentVariantEditHistoryEntry]): seq[
      ComponentVariantEditHistoryEntry] =
    result = prev
    result.add ComponentVariantEditHistoryEntry(
      beforeVariant: beforeVariant,
      afterVariant: afterVariant,
      selectedBefore: selectedBefore,
      selectedAfter: selectedAfter,
      sourceEdit: staged)
  editor.variants.redoStack.val = @[]

proc componentCommitRefusal(editor: EditorVM;
    variant: ComponentVariantDefinition;
    plan: SourceEditPlan): seq[ComponentVariantDiagnostic] =
  ## Why ``plan``, the plan of a component-variant commit (a field, property
  ## or state value, or a story created for a state), is refused at the act,
  ## as the diagnostic the commit is refused with, or none.
  ##
  ## It asks what the inspector's commit asks (`sourcePlanCommitRefusal`)
  ## that applies to a component plan: the schema admission
  ## (`sourcePlanAdmissionRefusal`), then the writer's own statement
  ## (`writerEditRefusal`). A component plan is never a removal and carries
  ## no selected element, so the removal and cascade questions do not apply.
  ##
  ## Asked when the edit is committed, before the variant, the journal or the
  ## history move, as the Foundations page and the inspector's rows ask it.
  ## A plan no schema entry represents, or a value the writer states it
  ## cannot write (a line break in a writer's single-line `key=value` entry,
  ## say), is then refused at the act with its reason, instead of being shown
  ## and staged and refused only by the write afterwards (editor spec
  ## "Saving": a refusal the editor can know at the act is made at the act).
  ## The admission comes first: the writer's statement is made only about a
  ## plan the schema resolves.
  var refusal = editor.sourcePlanAdmissionRefusal(plan)
  if refusal.len == 0:
    refusal = editor.writerEditRefusal(plan)
  if refusal.len > 0:
    result.add ComponentVariantDiagnostic(kind: cvdMissingVariantSchema,
      message: refusal & " Nothing was changed.",
      component: variant.component, variantKey: variant.variantKey,
      field: plan.property, file: plan.file, line: plan.line)

func sourcePlan(variant: ComponentVariantDefinition;
    field: ComponentVariantField; newValue: string): SourceEditPlan =
  let targetKind = field.kind.componentFieldTargetKind()
  SourceEditPlan(
    file: field.sourceFile,
    line: field.sourceLine,
    property: field.name,
    oldValue: field.value,
    newValue: newValue.strip(),
    originDetail: "schema:" & field.schemaKey,
    scope: pesShared,
    sourceScope: targetKind.componentTargetSourceScope(),
    planKind:
      if field.kind in {cvfkSampleData, cvfkStoryMetadata}: cspStructuredSchemaUpdate
      else: cspStructuredSchemaUpdate,
    schemaKey: field.schemaKey,
    variantKey: variant.variantKey,
    reversible: true,
    previewBefore: field.name & ": " & field.value,
    previewAfter: field.name & ": " & newValue.strip(),
    formatterHook: "format-component-variant",
    regeneratorHook: "regenerate-design-system",
    conflictKey: field.sourceFile & ":" & $field.sourceLine & ":" & field.name,
    expectedOldValue: field.value)

proc validateComponentVariantEdit(variant: ComponentVariantDefinition;
    field: ComponentVariantField; newValue: string): seq[ComponentVariantDiagnostic] =
  if field.schemaKey.len == 0 or field.sourceFile.len == 0:
    result.add variantDiagnostic(cvdMissingVariantSchema, variant, field,
      "Component variant edits require a project schema entry.")
  if newValue.strip.len == 0:
    result.add variantDiagnostic(cvdInvalidVariantValue, variant, field,
      "Component variant values cannot be blank.")
  if field.kind == cvfkSampleData and variant.fixtureName.len == 0:
    result.add variantDiagnostic(cvdMissingVariantFixture, variant, field,
      "Variant sample data edits require a fixture name.")
  if field.kind == cvfkStoryMetadata and variant.metadataName.len > 0 and
      variant.metadataName != variant.story.name:
    result.add variantDiagnostic(cvdInconsistentStoryMetadata, variant, field,
      "Variant story metadata must match the selected story.")

proc editComponentVariantField*(editor: EditorVM; component, variantKey, fieldName,
    newValue: string): ComponentVariantEditResult {.discardable.} =
  # Refused at the act where nothing could write it (`stagedWriteRefusal`).
  block:
    let unwritable = editor.stagedWriteRefusal()
    if unwritable.len > 0:
      let diagnostic = ComponentVariantDiagnostic(kind: cvdMissingVariantSchema,
        message: unwritable, component: component, variantKey: variantKey)
      editor.variants.diagnostics.val = @[diagnostic]
      return ComponentVariantEditResult(status: pesRejected,
        diagnostics: @[diagnostic])
  var variantIndex = -1
  var fieldIndex = -1
  var variant = ComponentVariantDefinition()
  var field = ComponentVariantField()
  for i, candidate in editor.variants.variants.val:
    if candidate.component == component and candidate.variantKey == variantKey:
      variantIndex = i
      variant = candidate
      for j, f in candidate.fields:
        if f.name == fieldName:
          fieldIndex = j
          field = f
          break
      break
  if variantIndex < 0 or fieldIndex < 0:
    let diagnostic = ComponentVariantDiagnostic(
      kind: cvdMissingVariantSchema,
      message: "Unknown component variant field.",
      component: component,
      variantKey: variantKey,
      field: fieldName)
    editor.variants.diagnostics.val = @[diagnostic]
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let diagnostics = validateComponentVariantEdit(variant, field, newValue)
  if diagnostics.len > 0:
    editor.variants.diagnostics.val = diagnostics
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: diagnostics, affectedStory: variant.story)

  let impact = editor.componentEditImpactFor(variant,
    field.kind.componentFieldTargetKind(), field.sourceFile, field.schemaKey,
    field.sourceLine)
  var plan = variant.sourcePlan(field, newValue)
  plan.sourceScopeChoices = @[componentScopeChoice(plan.sourceScope,
    plan.schemaKey, plan.file, plan.line, impact)]
  # Whether the schema represents it and what the project's writer states
  # against writing it (`componentCommitRefusal`), before anything moves.
  let refused = editor.componentCommitRefusal(variant, plan)
  if refused.len > 0:
    editor.variants.diagnostics.val = refused
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: refused, affectedStory: variant.story)
  let selectedBefore = editor.variants.selectedVariant.val
  var updated = editor.variants.variants.val
  updated[variantIndex].fields[fieldIndex].value = newValue.strip()
  editor.variants.variants.val = updated
  editor.variants.selectedVariant.val = variantIndex
  editor.variants.diagnostics.val = @[]
  editor.stageComponentVariantJournal(variant, updated[variantIndex],
    selectedBefore, variantIndex, plan)
  ComponentVariantEditResult(status: pesAccepted, sourceEdit: plan,
    affectedStory: variant.story, impact: impact)

proc editComponentProperty*(editor: EditorVM; component, variantKey,
    propertyName, newValue: string; mode = cpemManual): ComponentVariantEditResult {.
        discardable.} =
  # Refused at the act where nothing could write it (`stagedWriteRefusal`).
  block:
    let unwritable = editor.stagedWriteRefusal()
    if unwritable.len > 0:
      let diagnostic = ComponentVariantDiagnostic(kind: cvdMissingVariantSchema,
        message: unwritable, component: component, variantKey: variantKey)
      editor.variants.diagnostics.val = @[diagnostic]
      return ComponentVariantEditResult(status: pesRejected,
        diagnostics: @[diagnostic])
  var variantIndex = -1
  var propIndex = -1
  var variant = ComponentVariantDefinition()
  var prop = ComponentPropertyDefinition()
  for i, candidate in editor.variants.variants.val:
    if candidate.component == component and candidate.variantKey == variantKey:
      variantIndex = i
      variant = candidate
      for j, p in candidate.properties:
        if p.name == propertyName:
          propIndex = j
          prop = p
          break
      break
  if variantIndex < 0 or propIndex < 0:
    let diagnostic = ComponentVariantDiagnostic(
      kind: cvdMissingVariantSchema,
      message: "Unknown component property.",
      component: component,
      variantKey: variantKey,
      field: propertyName)
    editor.variants.diagnostics.val = @[diagnostic]
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let diagnostics = validateComponentPropertyEdit(variant, prop, newValue)
  if diagnostics.len > 0:
    editor.variants.diagnostics.val = diagnostics
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: diagnostics, affectedStory: variant.story)
  if newValue.strip() == prop.value:
    editor.variants.diagnostics.val = @[]
    return ComponentVariantEditResult(status: pesAccepted,
      affectedStory: variant.story)

  let impact = editor.componentEditImpactFor(variant,
    prop.componentPropertyTargetKind(), prop.sourceFile, prop.propertySourceKey,
    prop.sourceLine)
  var plan = variant.sourcePlan(prop, newValue, mode)
  plan.sourceScopeChoices = @[componentScopeChoice(plan.sourceScope,
    plan.schemaKey, plan.file, plan.line, impact)]
  # Whether the schema represents it and what the project's writer states
  # against writing it (`componentCommitRefusal`), before anything moves.
  let refused = editor.componentCommitRefusal(variant, plan)
  if refused.len > 0:
    editor.variants.diagnostics.val = refused
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: refused, affectedStory: variant.story)
  let selectedBefore = editor.variants.selectedVariant.val
  var updated = editor.variants.variants.val
  updated[variantIndex].properties[propIndex].value = newValue.strip()
  editor.variants.variants.val = updated
  editor.variants.selectedVariant.val = variantIndex
  editor.variants.diagnostics.val = @[]
  editor.stageComponentVariantJournal(variant, updated[variantIndex],
    selectedBefore, variantIndex, plan)
  ComponentVariantEditResult(status: pesAccepted, sourceEdit: plan,
    affectedStory: variant.story, impact: impact)

proc editComponentStateControl*(editor: EditorVM; component, variantKey,
    stateKey, newValue: string; mode = cpemManual): ComponentVariantEditResult {.
        discardable.} =
  # Refused at the act where nothing could write it (`stagedWriteRefusal`).
  block:
    let unwritable = editor.stagedWriteRefusal()
    if unwritable.len > 0:
      let diagnostic = ComponentVariantDiagnostic(kind: cvdMissingVariantSchema,
        message: unwritable, component: component, variantKey: variantKey)
      editor.variants.diagnostics.val = @[diagnostic]
      return ComponentVariantEditResult(status: pesRejected,
        diagnostics: @[diagnostic])
  var variantIndex = -1
  var stateIndex = -1
  var variant = ComponentVariantDefinition()
  var state = ComponentStateControl()
  for i, candidate in editor.variants.variants.val:
    if candidate.component == component and candidate.variantKey == variantKey:
      variantIndex = i
      variant = candidate
      for j, s in candidate.stateControls:
        if s.key == stateKey:
          stateIndex = j
          state = s
          break
      break
  if variantIndex < 0 or stateIndex < 0:
    let diagnostic = ComponentVariantDiagnostic(
      kind: cvdMissingVariantSchema,
      message: "Unknown component state control.",
      component: component,
      variantKey: variantKey,
      field: stateKey)
    editor.variants.diagnostics.val = @[diagnostic]
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: @[diagnostic])

  let diagnostics = validateComponentStateEdit(variant, state, newValue)
  if diagnostics.len > 0:
    editor.variants.diagnostics.val = diagnostics
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: diagnostics, affectedStory: variant.story)

  let impact = editor.componentEditImpactFor(variant,
    state.kind.componentStateTargetKind(), state.sourceFile, state.schemaKey,
    state.sourceLine)
  var plan = variant.sourcePlan(state, newValue, mode)
  plan.sourceScopeChoices = @[componentScopeChoice(plan.sourceScope,
    plan.schemaKey, plan.file, plan.line, impact)]
  # Whether the schema represents it and what the project's writer states
  # against writing it (`componentCommitRefusal`), before anything moves.
  let refused = editor.componentCommitRefusal(variant, plan)
  if refused.len > 0:
    editor.variants.diagnostics.val = refused
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: refused, affectedStory: variant.story)
  let selectedBefore = editor.variants.selectedVariant.val
  var updated = editor.variants.variants.val
  updated[variantIndex].stateControls[stateIndex].value = newValue.strip()
  editor.variants.variants.val = updated
  editor.variants.selectedVariant.val = variantIndex
  editor.variants.diagnostics.val = @[]
  editor.variants.stateDiagnostics.val =
    stateCoverageDiagnostics(updated, component)
  editor.stageComponentVariantJournal(variant, updated[variantIndex],
    selectedBefore, variantIndex, plan)
  ComponentVariantEditResult(status: pesAccepted, sourceEdit: plan,
    affectedStory: variant.story, impact: impact)

proc createStoryForComponentState*(editor: EditorVM; component, variantKey,
    stateKey: string): ComponentVariantEditResult {.discardable.} =
  # Refused at the act where nothing could write it (`stagedWriteRefusal`).
  block:
    let unwritable = editor.stagedWriteRefusal()
    if unwritable.len > 0:
      let diagnostic = ComponentVariantDiagnostic(kind: cvdMissingVariantSchema,
        message: unwritable, component: component, variantKey: variantKey)
      editor.variants.diagnostics.val = @[diagnostic]
      return ComponentVariantEditResult(status: pesRejected,
        diagnostics: @[diagnostic])
  var variantIndex = -1
  var stateIndex = -1
  var variant = ComponentVariantDefinition()
  var state = ComponentStateControl()
  for i, candidate in editor.variants.variants.val:
    if candidate.component == component and candidate.variantKey == variantKey:
      variantIndex = i
      variant = candidate
      for j, s in candidate.stateControls:
        if s.key == stateKey:
          stateIndex = j
          state = s
          break
      break
  if variantIndex < 0 or stateIndex < 0:
    let diagnostic = ComponentVariantDiagnostic(
      kind: cvdMissingVariantSchema,
      message: "This state was not found.",
      component: component,
      variantKey: variantKey,
      field: stateKey)
    editor.variants.diagnostics.val = @[diagnostic]
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: @[diagnostic])
  let story = StoryRef(
    group: component,
    name: variantKey & " " & stateKey,
    kind: skComponent,
    index: 0)
  let sourceFile =
    if state.sourceFile.len > 0: state.sourceFile
    elif variant.fields.len > 0: variant.fields[0].sourceFile
    else: ""
  let sourceLine =
    if state.sourceLine > 0: state.sourceLine
    elif variant.fields.len > 0: variant.fields[0].sourceLine
    else: 1
  let schemaKey =
    if state.schemaKey.len > 0: state.schemaKey & ".story"
    else: "stories." & component.toLowerAscii() & "." &
      variantKey.toLowerAscii() & "." & stateKey.toLowerAscii()
  let impact = editor.componentEditImpactFor(variant, cetFixture,
    sourceFile, schemaKey, sourceLine)
  var plan = SourceEditPlan(
    file: sourceFile,
    line: sourceLine,
    property: "story." & stateKey,
    oldValue: "",
    newValue: story.name,
    originDetail: "component-state:manual:create-story",
    scope: pesShared,
    sourceScope: sskStoryFixture,
    planKind: cspStructuredSchemaUpdate,
    schemaKey: schemaKey,
    variantKey: variantKey,
    reversible: true,
    previewBefore: "missing story for " & stateKey,
    previewAfter: "create story " & story.name,
    formatterHook: "format-component-story",
    regeneratorHook: "component-story-constructor",
    conflictKey: sourceFile & ":" & $sourceLine & ":" & component & ":" &
      variantKey & ":" & stateKey & ":story")
  plan.sourceScopeChoices = @[componentScopeChoice(plan.sourceScope,
    plan.schemaKey, plan.file, plan.line, impact)]
  # Creating the story stages a source edit, so it is a commit like the
  # value edits above: refused at the act, before the variant, the journal,
  # the history or the scheduled write move (`componentCommitRefusal`).
  let refused = editor.componentCommitRefusal(variant, plan)
  if refused.len > 0:
    editor.variants.diagnostics.val = refused
    return ComponentVariantEditResult(status: pesRejected,
      diagnostics: refused, affectedStory: variant.story)
  let selectedBefore = editor.variants.selectedVariant.val
  var updated = editor.variants.variants.val
  for i, control in updated[variantIndex].stateControls:
    if control.key == stateKey:
      updated[variantIndex].stateControls[i].story = story
      if updated[variantIndex].stateControls[i].fixtureName.len == 0:
        updated[variantIndex].stateControls[i].fixtureName =
          component.toLowerAscii() & "." & variantKey.toLowerAscii() & "." &
          stateKey.toLowerAscii()
  editor.variants.variants.val = updated
  editor.variants.selectedVariant.val = variantIndex
  editor.variants.diagnostics.val = @[]
  editor.variants.stateDiagnostics.val =
    stateCoverageDiagnostics(updated, component)
  editor.stageComponentVariantJournal(variant, updated[variantIndex],
    selectedBefore, variantIndex, plan)
  ComponentVariantEditResult(status: pesAccepted, sourceEdit: plan,
    affectedStory: story, impact: impact)

proc replaceVariant(variants: var seq[ComponentVariantDefinition];
    replacement: ComponentVariantDefinition): bool =
  for i, variant in variants:
    if variant.component == replacement.component and
        variant.variantKey == replacement.variantKey:
      variants[i] = replacement
      return true
  false

proc undoComponentVariantEdit*(editor: EditorVM): bool {.discardable.} =
  let stack = editor.variants.undoStack.val
  if stack.len == 0:
    return false
  let entry = stack[^1]
  var updated = editor.variants.variants.val
  discard updated.replaceVariant(entry.beforeVariant)
  let step = editor.inspector.sourceHistoryStep(
    editor.variants.undoStack.val, editor.variants.redoStack.val, redo = false)
  editor.variants.variants.val = updated
  editor.variants.selectedVariant.val = entry.selectedBefore
  editor.variants.undoStack.val = stack[0 ..< stack.len - 1]
  editor.variants.redoStack.update proc(prev: seq[ComponentVariantEditHistoryEntry]): seq[
      ComponentVariantEditHistoryEntry] =
    result = prev
    result.add entry
  editor.applySourceHistoryStep(step, entry.sourceEdit, replaceExisting = true)
  editor.variants.unwrittenUndos.noteUnwrittenUndo(entry,
    editor.inspector.pendingSourceEdits.val)
  editor.journalSupersededHistoryBelow(editor.variants.undoStack.val,
    entry.sourceEdit)
  true

proc redoComponentVariantEdit*(editor: EditorVM): bool {.discardable.} =
  let stack = editor.variants.redoStack.val
  if stack.len == 0:
    return false
  let entry = stack[^1]
  var updated = editor.variants.variants.val
  discard updated.replaceVariant(entry.afterVariant)
  let step = editor.inspector.sourceHistoryStep(
    editor.variants.undoStack.val, editor.variants.redoStack.val, redo = true)
  editor.variants.variants.val = updated
  editor.variants.selectedVariant.val = entry.selectedAfter
  editor.variants.redoStack.val = stack[0 ..< stack.len - 1]
  editor.variants.undoStack.update proc(prev: seq[ComponentVariantEditHistoryEntry]): seq[
      ComponentVariantEditHistoryEntry] =
    result = prev
    result.add entry
  editor.applySourceHistoryStep(step, entry.sourceEdit, replaceExisting = true)
  true

func workspaceOpFailed(op: WorkspaceOperationResult): bool =
  not op.ok

proc addUniqueFile(files: var seq[string]; file: string) =
  if file.len == 0:
    return
  if file notin files:
    files.add file

proc addUniqueStory(stories: var seq[StoryRef]; story: StoryRef) =
  if story.isEmptyStoryRef:
    return
  for existing in stories:
    if sameStory(existing, story):
      return
  stories.add story

type WorkspaceFileDraft = object
  file: string
  beforeContent: string
  currentContent: string

proc draftIndex(drafts: seq[WorkspaceFileDraft]; file: string): int =
  for i, draft in drafts:
    if draft.file == file:
      return i
  -1

proc patchForFile(patches: seq[WorkspaceFilePatch];
    file: string): WorkspaceFilePatch =
  for patch in patches:
    if patch.file == file:
      return patch

proc failWorkspaceEdit(editor: EditorVM; diagnostics: seq[WorkspaceEditDiagnostic];
    patches: seq[WorkspaceFilePatch] = @[];
    stage = wesFailed): WorkspaceEditResult =
  let detail =
    if diagnostics.len > 0: "bridge-error:" & diagnostics[0].message
    else: "bridge-error:workspace edit failed"
  editor.recordEditorTiming(epbkSaveReload, 1, detail)
  # No reload follows a failed write: a canvas drag's held value goes.
  editor.previewHoldRelease.val = editor.previewHoldRelease.val + 1
  editor.workspaceEditStage.val = stage
  editor.workspaceEditDiagnostics.val = diagnostics
  editor.workspaceBridgeRecovered.val = false
  WorkspaceEditResult(
    ok: false,
    stage: stage,
    diagnostics: diagnostics,
    patches: patches,
    generatedArtifacts: editor.workspaceEditGeneratedArtifacts.val,
    requiredTestCommands: editor.workspaceEditRequiredTestCommands.val,
    reviewDiagnostics: editor.workspaceEditReviewDiagnostics.val)

proc writeBridgeClientState*(editor: EditorVM): WriteBridgeClientState =
  let adapter = editor.workspaceEditAdapter
  writeBridgeStateFromSignals(
    editor.workspacePermissions.val.writeSource,
    adapter != nil,
    adapter != nil and adapter.stagingOnly,
    editor.sourceAdapterReady.val,
    editor.workspaceBridgeRecovered.val,
    editor.workspaceEditStage.val,
    editor.workspaceEditDiagnostics.val)

proc operationDiagnostics(kind: WorkspaceEditDiagnosticKind;
    op: WorkspaceOperationResult; fallback: string): seq[WorkspaceEditDiagnostic] =
  if op.diagnostics.len > 0:
    return op.diagnostics
  @[workspaceDiagnostic(kind, if op.message.len > 0: op.message else: fallback)]

proc rollbackWorkspaceWrites(editor: EditorVM; adapter: WorkspaceEditAdapter;
    originals: seq[WorkspaceFilePatch]): seq[WorkspaceEditDiagnostic] =
  if originals.len == 0:
    return @[]
  for patch in countdown(originals.high, 0):
    let current = originals[patch]
    let op = adapter.writeFile(current.file, current.beforeContent)
    if not op.ok:
      if op.diagnostics.len > 0:
        result.add op.diagnostics
      else:
        result.add workspaceDiagnostic(wedRollbackFailed,
          "Rollback failed while restoring " & current.file & ".",
          file = current.file,
          schemaKey = current.schema.key,
          property = current.plan.property)

proc requireWorkspaceAdapter(editor: EditorVM): tuple[ok: bool,
    adapter: WorkspaceEditAdapter, diagnostics: seq[WorkspaceEditDiagnostic]] =
  result.adapter = editor.workspaceEditAdapter
  if result.adapter.isNil:
    result.diagnostics = @[workspaceDiagnostic(wedMissingAdapter,
      "No workspace edit adapter is configured.")]
    return
  if result.adapter.readFile.isNil:
    result.diagnostics = @[workspaceDiagnostic(wedMissingOperation,
      "Workspace edit adapter is missing readFile.")]
    return
  if result.adapter.writeFile.isNil:
    result.diagnostics = @[workspaceDiagnostic(wedMissingOperation,
      "Workspace edit adapter is missing writeFile.")]
    return
  if result.adapter.patchFile.isNil:
    result.diagnostics = @[workspaceDiagnostic(wedMissingOperation,
      "Workspace edit adapter is missing patchFile.")]
    return
  result.ok = true

type DraftedWorkspacePlan = object
  ok: bool
  patch: WorkspaceFilePatch
  diagnostics: seq[WorkspaceEditDiagnostic]
  matchedPriority: DeclarationPriority
  staleValue: bool
    ## Refused by the coarse check: the value the plan expects is no longer
    ## in its file. Told apart by this and never by the message, whose words
    ## are for the reader.
  restoreRefused: bool
    ## Refused while putting back an earlier write. The message then already
    ## says that the undo or redo is refused.

proc stampedForWrite(editor: EditorVM; plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` as the write sends it: stamped with the width the preview is
  ## showing (see `applyWorkspaceFileEdits`).
  result = plan
  result.viewportWidth =
    if editor.previewRenderedWidth.val > 0: editor.previewRenderedWidth.val
    else: editor.viewport.val.width

const StaleSourcePlanMessage = "Source changed before the pending edit " &
  "could be applied; reload or rebase the stale source plan, then retry."
  ## The write's coarse check (`draftWorkspacePlan`): the value a pending
  ## edit expects is no longer anywhere in its file.

proc draftWorkspacePlan(adapter: WorkspaceEditAdapter;
    drafts: var seq[WorkspaceFileDraft]; plan: SourceEditPlan): DraftedWorkspacePlan =
  ## Resolve ``plan`` and apply it to the in-memory draft of its file,
  ## reading the file on first use. Nothing is written.
  ##
  ## The single per-plan step of the write transaction. `applyWorkspaceFileEdits`
  ## runs it for every pending plan before writing anything, and the undo/redo
  ## pre-check (`inspectorHistoryRefusal`) runs the same steps for the pending
  ## plans plus the one the command would stage, so a command the write would
  ## refuse is refused at the keystroke instead.
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if not resolved.ok:
    result.diagnostics.add workspaceDiagnostic(wedMissingSchema,
      UnrepresentableSourceEditMessage,
      file = plan.file,
      schemaKey = if plan.schemaKey.len > 0: plan.schemaKey else: plan.conflictKey,
      property = plan.property)
    return

  # Skipped when the entry owns the file: the resolution already knew the
  # plan named a different path and matched anyway, because the path it
  # named is the element's rather than the value's. Re-checking it here
  # would refuse the edit the fallback exists to allow.
  if not resolved.entryOwnsFile and
      resolved.entry.file.len > 0 and plan.file.len > 0 and
      resolved.entry.file != plan.file:
    result.diagnostics.add workspaceDiagnostic(wedUnsafeSourceMap,
      "The source plan file does not match the resolved project schema file.",
      file = plan.file,
      schemaKey = resolved.entry.key,
      property = plan.property)
    return

  let targetFile =
    if resolved.entryOwnsFile: resolved.entry.file
    elif plan.file.len > 0: plan.file
    else: resolved.entry.file
  var draftPos = drafts.draftIndex(targetFile)
  if draftPos < 0:
    let read = adapter.readFile(targetFile)
    if not read.ok:
      if read.diagnostics.len > 0:
        result.diagnostics.add read.diagnostics
      else:
        result.diagnostics.add workspaceDiagnostic(wedReadFailed,
          "Could not read " & targetFile & ".", file = targetFile,
          schemaKey = resolved.entry.key, property = plan.property)
      return
    drafts.add WorkspaceFileDraft(file: targetFile,
      beforeContent: read.content,
      currentContent: read.content)
    draftPos = drafts.high

  if plan.restoreWrite.recorded:
    # Undo/redo of a written edit: put back exactly the lines that write
    # replaced. Owned here rather than by the project's `patchFile`, whose
    # contract is "apply this value", because a value is not a location --
    # see `restoreSourceWrite`.
    if plan.restoreWrite.file.len > 0 and plan.restoreWrite.file != targetFile:
      result.diagnostics.add workspaceDiagnostic(wedUnsafeSourceMap,
        "Undo/redo refused: the edit was written to " &
          plan.restoreWrite.file & " but now resolves to " & targetFile &
          ". No source was changed.",
        file = targetFile, schemaKey = resolved.entry.key,
        property = plan.property)
      result.restoreRefused = true
      return
    let restored = restoreSourceWrite(drafts[draftPos].currentContent,
      plan.restoreWrite, "Undo/redo")
    if not restored.ok:
      result.diagnostics.add workspaceDiagnostic(wedSourceConflict,
        restored.message, file = targetFile,
        schemaKey = resolved.entry.key, property = plan.property)
      result.restoreRefused = true
      return
    result.patch = WorkspaceFilePatch(plan: plan, schema: resolved.entry,
      file: targetFile, beforeContent: drafts[draftPos].currentContent,
      afterContent: restored.content, affectedStory: resolved.entry.story)
    drafts[draftPos].currentContent = restored.content
    result.ok = true
    return

  # A coarse check before the writer's own: the value the editor shows must
  # still be in the file, as written or as the CSS tokenizer reads it
  # (`css_patch.cssTextHoldsValue`): a value a stylesheet spreads over lines,
  # indents with tabs or interleaves with spaced comments is the value shown
  # on one line, and its layout is not a source change; what its tokens say
  # -- strings and `url(...)` included -- still has to be there.
  if plan.expectedOldValue.len > 0 and
      not adapter.allowMissingExpectedOldValue and
      not drafts[draftPos].currentContent.cssTextHoldsValue(
        plan.expectedOldValue):
    result.diagnostics.add workspaceDiagnostic(wedSourceConflict,
      StaleSourcePlanMessage,
      file = targetFile,
      schemaKey = resolved.entry.key,
      property = plan.property)
    result.staleValue = true
    return

  let patchResult = adapter.patchFile(plan, drafts[draftPos].currentContent,
    resolved.entry)
  if not patchResult.ok:
    if patchResult.diagnostics.len > 0:
      result.diagnostics.add patchResult.diagnostics
    else:
      result.diagnostics.add workspaceDiagnostic(wedPatchFailed,
        "Could not create a patch for " & plan.property & ".",
        file = plan.file,
        schemaKey = resolved.entry.key,
        property = plan.property)
    return

  var patch = patchResult.patch
  if patch.file.len == 0:
    patch.file = targetFile
  patch.plan = plan
  patch.schema = resolved.entry
  patch.beforeContent = drafts[draftPos].currentContent
  if patch.affectedStory.isEmptyStoryRef:
    patch.affectedStory = resolved.entry.story
  if patch.afterContent.len == 0 and drafts[draftPos].currentContent.len > 0:
    result.diagnostics.add workspaceDiagnostic(wedPatchFailed,
      "Project adapter returned an empty patched source.",
      file = targetFile,
      schemaKey = resolved.entry.key,
      property = plan.property)
    return

  drafts[draftPos].currentContent = patch.afterContent
  result.patch = patch
  result.matchedPriority = patchResult.matchedPriority
  result.ok = true

proc nextHistoryStep(editor: EditorVM; redo: bool): InspectorHistoryStep =
  ## The step the next undo/redo command will take, in the history the
  ## timeline says it acts on (`nextHistoryKind`).
  case editor.nextHistoryKind(redo)
  of ehkNone:
    InspectorHistoryStep(kind: ihsNone)
  of ehkInspector:
    editor.inspector.inspectorHistoryStep(redo)
  of ehkVector:
    editor.inspector.sourceHistoryStep(editor.vectorEditor.undoStack.val,
      editor.vectorEditor.redoStack.val, redo)
  of ehkFoundation:
    editor.inspector.sourceHistoryStep(editor.foundations.undoStack.val,
      editor.foundations.redoStack.val, redo)
  of ehkVariant:
    editor.inspector.sourceHistoryStep(editor.variants.undoStack.val,
      editor.variants.redoStack.val, redo)

func stepJournal(pending: seq[SourceEditPlan]; step: InspectorHistoryStep;
    entryPlan: SourceEditPlan; replaceExisting: bool): seq[SourceEditPlan] =
  ## The journal after `applySourceHistoryStep` (and the identical arms of
  ## `undoCssPropertyEdit` / `redoCssPropertyEdit`).
  case step.kind
  of ihsDropPending:
    if entryPlan.historyId > 0: pending.withoutHistoryPlans(entryPlan.historyId)
    else: pending.withoutJournalEntry(entryPlan)
  of ihsRestoreWrite:
    pending.journaledPlans(step.plan, replaceExisting = false).plans
  of ihsInvertPlan, ihsReplayPlan:
    pending.journaledPlans(step.plan, replaceExisting).plans
  of ihsNone, ihsRefuse:
    pending

func restagedBelow[T](pending: seq[SourceEditPlan]; stackBelow: seq[T];
    plan: SourceEditPlan): seq[SourceEditPlan] =
  ## The journal after `journalSupersededHistoryBelow`: the nearest same-slot
  ## entry below, if its plan is neither on disk nor pending, is staged again.
  result = pending
  for i in countdown(stackBelow.high, 0):
    if stackBelow[i].sourceEdit.sameSourceJournalSlot(plan):
      let below = stackBelow[i]
      let id = below.sourceEdit.historyId
      if id > 0 and not below.historyEntryOnDisk and
          not pending.anyIt(it.historyId == id):
        result = pending.journaledPlans(below.sourceEdit,
          replaceExisting = true).plans
      return

func restagedSupersededBelow(pending: seq[SourceEditPlan];
    stackBelow: seq[CSSPropertyEditTransaction];
    undone: CSSPropertyEditTransaction): seq[SourceEditPlan] =
  ## The journal after the inspector's `journalSupersededBelow`, which an
  ## undo of a superseded entry does not run (`undoCssPropertyEdit`).
  result = pending
  if undone.superseded:
    return
  let plan = undone.sourceEdit
  for i in countdown(stackBelow.high, 0):
    if stackBelow[i].sourceEdit.sameSourceJournalSlot(plan):
      if stackBelow[i].superseded:
        let under = undone.beforeElement.slotValueOr(plan, plan.oldValue)
        result = pending.journaledPlans(
          stackBelow[i].sourceEdit.reboundOver(under),
          replaceExisting = true).plans
      return

func historyJournal[T](pending: seq[SourceEditPlan]; undoStack, redoStack: seq[T];
    step: InspectorHistoryStep; redo, replaceExisting,
    restagesBelow: bool): seq[SourceEditPlan] =
  ## The journal the component-property, foundation or vector undo/redo
  ## leaves: the same steps, in the same order, as `undoFoundationTokenEdit`,
  ## `redoFoundationTokenEdit`, the component-property pair and the vector
  ## pair (vector does not re-stage).
  if not redo:
    let entry = undoStack[^1]
    result = pending.stepJournal(step, entry.sourceEdit, replaceExisting)
    if restagesBelow:
      result = result.restagedBelow(undoStack[0 ..< undoStack.high],
        entry.sourceEdit)
  else:
    let entry = redoStack[^1]
    result = pending.stepJournal(step, entry.sourceEdit, replaceExisting)

proc journalAfterHistoryCommand(editor: EditorVM; redo: bool;
    step: InspectorHistoryStep): seq[SourceEditPlan] =
  ## The journal the next undo/redo command will leave, computed with the
  ## same journal rules (`journaledPlans`, `withoutHistoryPlans`, ...) in the
  ## same order as the command applies them -- including the earlier edit an
  ## undo stages again. Nothing changes.
  let pending = editor.inspector.pendingSourceEdits.val
  case editor.nextHistoryKind(redo)
  of ehkNone:
    pending
  of ehkInspector:
    let inspector = editor.inspector
    if not redo:
      let stack = inspector.undoStack.val
      let txn = stack[^1]
      pending.stepJournal(step, txn.sourceEdit, replaceExisting = true)
        .restagedSupersededBelow(stack[0 ..< stack.high], txn)
    else:
      let txn = inspector.redoStack.val[^1]
      pending.stepJournal(step, txn.sourceEdit, replaceExisting = true)
  of ehkVector:
    pending.historyJournal(editor.vectorEditor.undoStack.val,
      editor.vectorEditor.redoStack.val, step, redo,
      replaceExisting = false, restagesBelow = false)
  of ehkFoundation:
    pending.historyJournal(editor.foundations.undoStack.val,
      editor.foundations.redoStack.val, step, redo,
      replaceExisting = true, restagesBelow = true)
  of ehkVariant:
    pending.historyJournal(editor.variants.undoStack.val,
      editor.variants.redoStack.val, step, redo,
      replaceExisting = true, restagesBelow = true)

proc withRecordedPriority(editor: EditorVM;
    plan: SourceEditPlan): SourceEditPlan =
  ## ``plan`` with `expectedPriority` recorded: whether the declaration it
  ## expects carries an `!important` now, at the act, as its writer reports
  ## it (`WorkspacePatchResult.matchedPriority`). The inspector shows a value
  ## without its priority, so the expected value cannot say; the write then
  ## refuses a declaration whose priority appeared or disappeared since --
  ## a change someone else made after the edit was staged (editor spec
  ## "Saving"). Read exactly as `removalWriteRefusal` reads: the journal this
  ## commit leaves, drafted in memory in order with the write's own per-plan
  ## step (`draftWorkspacePlan`). Nothing is written, nothing is refused
  ## here, and a writer that does not say -- or a draft that fails, which the
  ## write will report -- leaves it unknown, checking nothing.
  ##
  ## Recorded also for a plan that expects no value (a shared-scope edit of
  ## a row read off the preview, whose authored value the editor does not
  ## know): the writer still matches one declaration and keeps its
  ## priority, so a priority someone else adds or removes before the write
  ## is still their change. A plan that adds a declaration matches none and
  ## stays unknown.
  result = plan
  if editor.hasAsyncSourceProject:
    return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.patchFile.isNil or adapter.readFile.isNil:
    return
  let mine = editor.inspector.asNextHistoryEntry(plan)
  let journal = editor.inspector.pendingSourceEdits.val.journaledPlans(mine,
    replaceExisting = true).plans
  var drafts: seq[WorkspaceFileDraft] = @[]
  for pending in journal:
    let drafted = adapter.draftWorkspacePlan(drafts,
      editor.stampedForWrite(pending))
    if not drafted.ok:
      return
    if pending.historyId == mine.historyId:
      result.expectedPriority = drafted.matchedPriority
      return

proc adoptChat(vm: EditorVM; chat: AgentChatVM) =
  ## Make ``chat`` this editor's: a proposal it receives is staged against
  ## this editor's source (`AgentChatVM.proposalStaging`). Each plan records
  ## the priority of the declaration it targets as the writer reads it now,
  ## exactly as an inspector commit records it (`withRecordedPriority`),
  ## unless the agent stated one. A plan the writer cannot read now -- no
  ## adapter yet, no schema entry, a native-inspector composition, a plan
  ## that is not a CSS declaration -- keeps `dpUnknown`, and its write checks
  ## no priority, as before.
  ##
  ## A priority the agent states is kept, and compared with what the writer
  ## reads now: when they disagree the agent proposed against another
  ## source, which is reported at once (the proposal needs a rebase, with
  ## this reason) rather than at acceptance as a change "since this edit was
  ## made" that nobody made.
  if chat.isNil: return
  let editor = vm
  chat.proposalStaging = proc(plan: var SourceEditPlan): string =
    var unstated = plan
    unstated.expectedPriority = dpUnknown
    let read = editor.withRecordedPriority(unstated).expectedPriority
    if plan.expectedPriority == dpUnknown:
      plan.expectedPriority = read
    elif read != dpUnknown and read != plan.expectedPriority:
      result = plan.file & " declares " & plan.property &
        (if read == dpImportant: " with an `!important` this proposal does not expect"
         else: " without the `!important` this proposal expects") &
        ", as it stood when the proposal arrived."

proc removalWriteRefusal(editor: EditorVM; plan: SourceEditPlan): string =
  ## Why the write a removal joins could not remove its declaration, or "".
  ##
  ## Which declaration owns a property is a fact of the file, but it is known
  ## at the act: the write is one transaction over the journal, so the check
  ## drafts the journal this commit leaves (`journaledPlans`: the plan
  ## replaces a pending one for the same slot), in order, with the write's
  ## own per-plan step (`draftWorkspacePlan`), exactly as the undo/redo
  ## pre-check does (`inspectorHistoryRefusal`). Nothing is written. A removal
  ## whose writer finds no declaration, or more than one, is refused at the
  ## commit instead of being previewed, journaled and refused by the write.
  ##
  ## Only removals: every other edit's file-dependent failure stays with the
  ## write (editor spec "Saving"). A pending edit that cannot be written is
  ## reported by the write, not blamed on the removal.
  if plan.planKind != cspPropertyRemoval or editor.hasAsyncSourceProject:
    return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.patchFile.isNil or adapter.readFile.isNil:
    return
  let journal = editor.inspector.pendingSourceEdits.val.journaledPlans(
    editor.inspector.asNextHistoryEntry(plan), replaceExisting = true).plans
  var drafts: seq[WorkspaceFileDraft] = @[]
  for i, pending in journal:
    let drafted = adapter.draftWorkspacePlan(drafts,
      editor.stampedForWrite(pending))
    if drafted.ok:
      continue
    if i < journal.high:
      return
    let reason =
      if drafted.diagnostics.len > 0: drafted.diagnostics[0].message
      else: "The " & plan.property & " declaration cannot be removed."
    return reason

proc withRuleOrderedSides(editor: EditorVM;
    transaction: var CSSPropertyEditTransaction): string =
  ## Settle the sides of a simple shorthand after an edit of the shorthand or
  ## of one of its sides, from the declaration order the writer produces.
  ##
  ## `withShorthandSides` makes every unauthored side follow an edited
  ## shorthand. That is the cascade only when nothing after the shorthand in
  ## its rule declares the side: after `padding: 20px; padding-top: 24px;`
  ## the top is 24px, after `padding-top: 24px; padding: 20px;` it is 20px,
  ## and a side edited in place before the shorthand still renders the
  ## shorthand's value. Which one it is is a fact of the file the write will
  ## produce, so it is read from that file:
  ## the journal this commit leaves is drafted in memory, exactly as the
  ## write will apply it (`draftWorkspacePlan`; nothing is written), and the
  ## writer reports the rule's declarations before and after
  ## (`ruleDeclarations`). Nothing is remembered on the selection, so a
  ## recaptured element is settled the same way.
  ##
  ## Only the sides this rule decides move. A side whose captured value is
  ## not what the rule gave it before is decided elsewhere (another rule, an
  ## `@media` override, an inline style), and this edit does not reach it.
  ## The values each decided side renders before and after are kept on the
  ## transaction for the preview (`sideFollowersBefore/After`).
  ##
  ## Left as `withShorthandSides` made it when the writer cannot say: no
  ## `ruleDeclarations`, a native source project (its catalog reports each
  ## side's owner), a responsive override, a shorthand that does not expand.
  ##
  ## Also records, for any shared class edit, the rule the writer writes
  ## (`CSSPropertyEditTransaction.previewRule`), so the preview shows the
  ## edit in that rule and renders what the written file will.
  let plan = transaction.sourceEdit
  let group = shorthandGroup(plan.property)
  if editor.hasAsyncSourceProject or plan.breakpointCondition.len > 0:
    return
  if not group.found and plan.sourceScope != sskSharedClass:
    return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.ruleDeclarations.isNil or
      adapter.patchFile.isNil or adapter.readFile.isNil:
    return
  let pending = editor.inspector.pendingSourceEdits.val
  var current: seq[WorkspaceFileDraft] = @[]
  for plan in pending:
    if not adapter.draftWorkspacePlan(current, editor.stampedForWrite(plan)).ok:
      return
  var drafts: seq[WorkspaceFileDraft] = @[]
  var drafted: DraftedWorkspacePlan
  for plan in pending.journaledPlans(editor.inspector.asNextHistoryEntry(plan),
      replaceExisting = true).plans:
    drafted = adapter.draftWorkspacePlan(drafts, editor.stampedForWrite(plan))
    if not drafted.ok:
      return
  let file = drafted.patch.file
  let afterContent = drafts[drafts.draftIndex(file)].currentContent
  var beforeContent: string
  let currentPos = current.draftIndex(file)
  if currentPos >= 0:
    beforeContent = current[currentPos].currentContent
  else:
    let read = adapter.readFile(file)
    if not read.ok:
      return
    beforeContent = read.content
  settleRuleSides(adapter, beforeContent, afterContent, drafted.patch.schema,
    transaction)

proc settleRuleSides(adapter: WorkspaceEditAdapter;
    beforeContent, afterContent: string;
    schema: WorkspaceEditableSchemaEntry;
    transaction: var CSSPropertyEditTransaction): string =
  ## The settling step of `withRuleOrderedSides`, given the file before and
  ## after the edit's own write. A commit drafts both in memory; a written
  ## change no history entry owns (`followUnownedWrite`) passes the bytes
  ## its write actually replaced, so its sides are settled by the very same
  ## rules.
  let plan = transaction.sourceEdit
  let group = shorthandGroup(plan.property)
  let afterRule = adapter.ruleDeclarations(plan, afterContent, schema)
  if afterRule.ok and plan.sourceScope == sskSharedClass:
    transaction.previewRule = afterRule.rule
  if not group.found:
    return
  let beforeRule = adapter.ruleDeclarations(plan, beforeContent, schema)
  if not beforeRule.ok or not afterRule.ok:
    return
  let before = renderedRuleSides(beforeRule.declarations, group.shorthand,
    group.sides)
  let after = renderedRuleSides(afterRule.declarations, group.shorthand,
    group.sides)
  let target = afterRule.rule
  # An edit of a side that a later or `!important` shorthand in the same rule
  # still overrides would change nothing that renders: refused at the act,
  # with that reason (editor spec "Native project source capabilities").
  # Only a value, not a removal: removing a declaration nothing renders
  # changes nothing either, and Reset keeps its own admission.
  if plan.property != group.shorthand and plan.newValue.strip().len > 0:
    let at = group.sides.find(plan.property)
    let winner = ruleSideWinner(afterRule.declarations, group.shorthand,
      plan.property)
    if at >= 0 and winner >= 0 and
        afterRule.declarations[winner].property == group.shorthand:
      let shorthandDeclaration = afterRule.declarations[winner]
      let ruleName = if target.len > 0: " in `" & target & "`" else: ""
      return (if shorthandDeclaration.important:
          "The `!important` `" & group.shorthand & "` declaration" & ruleName
        else:
          "A later `" & group.shorthand & "` declaration" & ruleName) &
        " overrides " & plan.property & ", so this edit would not change it."
  # The reverse: an edit of the shorthand whose every side the same rule
  # declares after it (or `!important` over it) moves no side, so it would
  # change nothing that renders either: refused at the act with that reason
  # (editor spec "Visual box model": a shorthand edit moves the sides the
  # shorthand decides; "Saving").
  if plan.property == group.shorthand and plan.newValue.strip().len > 0:
    var own: seq[string] = @[]
    for side in group.sides:
      let winner = ruleSideWinner(afterRule.declarations, group.shorthand, side)
      if winner >= 0 and afterRule.declarations[winner].property == side:
        own.add side
    if own.len == group.sides.len:
      return shorthandOverriddenReason(group.shorthand, own, target)
  var movedSides: seq[string] = @[]
  var followersBefore, followersAfter: seq[(string, string)] = @[]
  for i, side in group.sides:
    var captured, compared, capturedAuthored, deciding = ""
    var exposed = false
    for prop in transaction.beforeElement.properties:
      if prop.name == side:
        captured = prop.value
        capturedAuthored = prop.authoredValue
        compared = if prop.authoredValue.len > 0: prop.authoredValue else: prop.value
        deciding = prop.decidingRule
        exposed = true
    # Which declaration block decides the side now. The capture measured it
    # when it can say (`decidingRule`); then this rule decides it exactly
    # when the capture names it, and a side nothing declares is this rule's
    # once it declares one. Otherwise the side's value is compared with what
    # the rule gave it, which tells only two pixel lengths apart.
    # Trusted only when the capture knows the writer's rule by that name: a
    # rule it cannot see under the writer's name (another spelling of the
    # selector, a sheet it could not read) is compared by value instead.
    let measured = deciding.len > 0 and target.len > 0 and
      target in transaction.beforeElement.matchedRules
    let decidedBefore =
      if measured: deciding == target
      else: before.values[i].len > 0 and
        (not exposed or before.values[i] == UnknownSide or
          sameRenderedValue(compared, before.values[i]))
    let decidedAfter = after.values[i].len > 0 and
      (if measured: decidedBefore or deciding == "none"
       else: before.values[i].len == 0 or decidedBefore)
    # A side's own declaration overlaps only itself in the CSSOM; a
    # shorthand's overlaps every side. A side the shorthand gives a value it
    # does not spell out, or a substitution (`var()`), needs no follower:
    # setting the shorthand already gives it that value.
    let overlaps = plan.property == group.shorthand or side == plan.property
    proc settable(value: string): bool =
      if value.len == 0 or value == UnknownSide: return false
      for function in substitutionFunctions:
        if function in value.toLowerAscii(): return false
      true
    if decidedBefore and overlaps and settable(before.values[i]):
      followersBefore.add (side, before.values[i])
    if decidedAfter and overlaps and settable(after.values[i]):
      followersAfter.add (side, after.values[i])
    if plan.property == group.shorthand and decidedAfter:
      let winner = ruleSideWinner(afterRule.declarations, group.shorthand, side)
      if winner >= 0 and afterRule.declarations[winner].property == group.shorthand:
        movedSides.add side
    if not exposed:
      continue
    for prop in transaction.afterElement.properties.mitems:
      if prop.name == side:
        # Keep the measurement true to the edit: a side this rule now
        # decides is this rule's; one it stopped declaring is unmeasured
        # until the next capture.
        if measured:
          if decidedAfter: prop.decidingRule = target
          elif decidedBefore: prop.decidingRule = ""
        if decidedAfter and after.values[i] != UnknownSide:
          prop.value = after.values[i].withoutPriority()
          if prop.authoredValue.len > 0: prop.authoredValue = prop.value
        elif side != plan.property:
          prop.value = captured
          prop.authoredValue = capturedAuthored
  transaction.sideFollowersBefore = followersBefore
  transaction.sideFollowersAfter = followersAfter
  if plan.property == group.shorthand:
    transaction.shorthandMovedSides = movedSides
    transaction.shorthandSidesKnown = true

proc draftedDeclarationFile(editor: EditorVM; adapter: WorkspaceEditAdapter;
    journal: seq[SourceEditPlan]; plan: SourceEditPlan): tuple[ok: bool;
    content: string; schema: WorkspaceEditableSchemaEntry] =
  ## The file holding ``plan``'s declaration as ``journal`` leaves it once
  ## written: every plan drafted in memory, in order, by the write's own
  ## per-plan step (`draftWorkspacePlan`). Nothing is written.
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if not resolved.ok:
    return
  let target =
    if resolved.entryOwnsFile: resolved.entry.file
    elif plan.file.len > 0: plan.file
    else: resolved.entry.file
  var drafts: seq[WorkspaceFileDraft] = @[]
  for pending in journal:
    if not adapter.draftWorkspacePlan(drafts, editor.stampedForWrite(pending)).ok:
      return
  let at = drafts.draftIndex(target)
  if at >= 0:
    return (true, drafts[at].currentContent, resolved.entry)
  let read = adapter.readFile(target)
  if not read.ok:
    return
  (true, read.content, resolved.entry)

func sameDeclaredValue(property, source, declared: string): bool =
  ## Whether ``source``, a declaration's text in the project's source, is
  ## the value ``declared`` -- the preview stylesheet's serialisation of the
  ## same declaration -- holds: the same keywords and functions (case
  ## aside), and each number the same number with the same unit (`1.50em`
  ## and `1.5em`, `2PX` and `2px`, `1e-2px` and `0.01px`, `+2px` and `2px`,
  ## but not `0` and `0px`). A simple shorthand is compared side by side, as
  ## the stylesheet may shorten it (`1.50px 1.50px` reads back as `1.5px`).
  func number(token: string): tuple[ok: bool; value: float; unit: string] =
    var i = 0
    if i < token.len and token[i] in {'+', '-'}: inc i
    var digits = false
    while i < token.len and token[i] in Digits:
      inc i
      digits = true
    if i < token.len and token[i] == '.':
      inc i
      while i < token.len and token[i] in Digits:
        inc i
        digits = true
    if not digits: return
    if i + 1 < token.len and token[i] in {'e', 'E'} and
        (token[i + 1] in Digits or (i + 2 < token.len and
          token[i + 1] in {'+', '-'} and token[i + 2] in Digits)):
      inc i, 2
      while i < token.len and token[i] in Digits: inc i
    try: (true, parseFloat(token[0 ..< i]), token[i .. ^1].toLowerAscii())
    except ValueError: (false, 0.0, "")
  func same(a, b: string): bool =
    let x = a.strip()
    let y = b.strip()
    if x.toLowerAscii() == y.toLowerAscii(): return true
    let p = number(x)
    let q = number(y)
    p.ok and q.ok and p.unit == q.unit and
      abs(p.value - q.value) <= 1e-9 * max(1.0, abs(p.value))
  func tokens(text: string): seq[string] =
    ## Numbers (with their exponent and unit), identifiers and single
    ## punctuation characters, whitespace dropped: `calc(10% + 1.50px)` is
    ## `calc ( 10% + 1.50px )`.
    let t = text.strip()
    var i = 0
    while i < t.len:
      let c = t[i]
      if c in Whitespace:
        inc i
        continue
      let signed = c in {'+', '-'} and i + 1 < t.len and
        (t[i + 1] in Digits or (t[i + 1] == '.' and i + 2 < t.len and
          t[i + 2] in Digits)) and
        (result.len == 0 or i == 0 or t[i - 1] in Whitespace + {'(', ','})
      if c in Digits or signed or (c == '.' and i + 1 < t.len and
          t[i + 1] in Digits):
        var j = i + 1
        while j < t.len and t[j] in Digits + {'.'}: inc j
        if j + 1 < t.len and t[j] in {'e', 'E'} and (t[j + 1] in Digits or
            (j + 2 < t.len and t[j + 1] in {'+', '-'} and t[j + 2] in Digits)):
          inc j, 2
          while j < t.len and t[j] in Digits: inc j
        while j < t.len and (t[j] in Letters or t[j] == '%'): inc j
        result.add t[i ..< j]
        i = j
      elif c in Letters + {'-', '_'} or ord(c) >= 128:
        var j = i + 1
        while j < t.len and (t[j] in Letters + Digits + {'-', '_'} or
            ord(t[j]) >= 128):
          inc j
        result.add t[i ..< j]
        i = j
      else:
        result.add $c
        inc i
  func sameTokens(x, y: string): bool =
    let a = tokens(x)
    let b = tokens(y)
    if a.len == 0 or a.len != b.len: return false
    for i in 0 ..< a.len:
      if not same(a[i], b[i]): return false
    true
  if declared.strip().len == 0 or source.strip().len == 0: return false
  let group = shorthandGroup(property)
  if group.found and property == group.shorthand:
    let a = shorthandSidesAsWritten(source)
    let b = shorthandSidesAsWritten(declared)
    if a.len != 4 or b.len != 4: return false
    for i in 0 ..< 4:
      if not sameTokens(a[i], b[i]): return false
    return true
  sameTokens(source, declared)

proc withSourceAuthoredValues(editor: EditorVM; element: ElementRef): ElementRef =
  ## ``element`` with the authored text of each declaration the project's
  ## writer reads from source as its ``authoredValue`` (editor spec "Numeric
  ## Inputs": "A number typed without arithmetic is kept exactly as
  ## authored"; "Visual box model": "Typed and shown values keep their
  ## authored precision").
  ##
  ## The preview's capture reads computed values (`computed:`,
  ## `iframe-dom:`), and the CSSOM serialises a declaration the same way:
  ## `padding-top: 1.50px` reads back as `1.5px`, `+2px` as `2px`, `1e-2px`
  ## as `0.01px`, `2PX` as `2px`, and `width: 50%` as the used pixels. A row
  ## shown that value rewrites the author's spelling on its next edit (a unit
  ## chip click wrote `1.5em` over `1.50px`). A native project's catalog
  ## states each declaration's source text (`source_browser`); this is the
  ## same statement for a project whose writer reads its rules
  ## (`WorkspaceEditAdapter.ruleDeclarations`).
  ##
  ## Taken only where the source and the capture agree on which declaration
  ## it is, so a value is never shown from a declaration that does not
  ## render:
  ##
  ## - the property was captured without provenance (a DSL binding, a native
  ##   catalog or another source already says what was written, and is kept);
  ## - the preview measured which rule decides it (`cascadeDecider`, or for a
  ##   shorthand side `decidingRule`), that rule is the one matching rule of
  ##   that name, and it is the rule the writer reads for the property's own
  ##   schema entry (or, for a side of a simple shorthand, the shorthand's);
  ## - within that rule, the declaration is the cascade's within one block
  ##   (`ruleSideWinner`; a side through a simple shorthand as written,
  ##   `renderedRuleSides`), each name involved is declared once (a repeated
  ##   one may be an invalid declaration the browser dropped), no other
  ##   longhand or shorthand of it is declared there (`padding-block`,
  ##   `border` over `border-width`), and a pixel length agrees with the
  ##   captured one (`sameRenderedValue`: a preview that has not yet
  ##   rendered the source is not read as the source).
  ##
  ## - and the preview's stylesheet holds that same declaration in that rule
  ##   (`previewDeclared`, compared number for number and unit for unit by
  ##   `sameDeclaredValue`): a block changed in place by a script, a source
  ##   the preview has not rendered yet, an authored unitless `0` (held as
  ##   `0px`), or another rule setting the property through `all` or a
  ##   logical property (the capture then reads nothing) all keep the
  ##   rendered value.
  ##
  ## A value through a substitution function is left to the capture, which
  ## reads one only where it measures the side depends on that name.
  ##
  ## The pending journal is drafted first (`draftedDeclarationFile`), so a
  ## selection captured after an accepted, unwritten edit reads what the
  ## write will leave. Nothing is read in an async (native) source project,
  ## or without a writer that reads its rules.
  result = element
  if editor.hasAsyncSourceProject: return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.ruleDeclarations.isNil or
      adapter.readFile.isNil:
    return
  let journal = untrack(proc(): seq[SourceEditPlan] =
    editor.inspector.pendingSourceEdits.val)
  # One read of each entry's rule per selection.
  var read = initTable[string, WorkspaceRuleDeclarations]()
  for prop in result.properties.mitems:
    if prop.authoredValue.len > 0 and not prop.authoredFromCapture: continue
    if not prop.originDetail.capturedWithoutProvenance: continue
    if prop.variantKey.len > 0 or prop.schemaKey.len == 0: continue
    let group = shorthandGroup(prop.name)
    let side = group.found and prop.name != group.shorthand
    let decider =
      if prop.cascadeDecider.len > 0: prop.cascadeDecider
      elif side: prop.decidingRule
      else: ""
    if decider.len == 0 or decider in ["style", "none"] or
        element.matchedRules.count(decider) != 1:
      continue
    # The property's own entry, then (for a side) its shorthand's: the
    # writer reads the same rule for either.
    let suffix = "." & prop.name
    if not prop.schemaKey.endsWith(suffix): continue
    let stem = prop.schemaKey[0 ..< prop.schemaKey.len - suffix.len]
    var keys = @[prop.schemaKey]
    if side: keys.add stem & "." & group.shorthand
    var rule = WorkspaceRuleDeclarations()
    for key in keys:
      let plan = SourceEditPlan(file: prop.sourceFile, line: prop.sourceLine,
        property: key[stem.len + 1 .. ^1], schemaKey: key,
        sourceScope: sskSharedClass, scope: pesShared)
      let resolved = adapter.resolveWorkspaceSchema(plan)
      if not resolved.ok or resolved.entry.key != key: continue
      if key notin read:
        let drafted = editor.draftedDeclarationFile(adapter, journal, plan)
        read[key] =
          if drafted.ok: adapter.ruleDeclarations(plan, drafted.content,
            drafted.schema)
          else: WorkspaceRuleDeclarations()
      if read[key].ok:
        rule = read[key]
        break
    if not rule.ok or rule.rule != decider: continue
    var declarations = rule.declarations
    for declaration in declarations.mitems:
      declaration.property = declaration.property.strip().toLowerAscii()
    # The names that set this property in the rule, and the ones that may
    # set it in a way this reading does not follow.
    let names = if side: @[prop.name, group.shorthand]
                elif group.found: @[prop.name] & @(group.sides)
                else: @[prop.name]
    var clear = true
    for i, declaration in declarations:
      let name = declaration.property
      if name in names:
        for j in i + 1 ..< declarations.len:
          if declarations[j].property == name: clear = false
      elif group.found and name in group.sides:
        # Another side of the same shorthand sets only itself.
        discard
      elif declarationMaySet(name, prop.name) or
          (group.found and declarationMaySet(name, group.shorthand)):
        clear = false
    if not clear: continue
    var value = ""
    if side:
      let at = group.sides.find(prop.name)
      let rendered = renderedRuleSides(declarations, group.shorthand,
        group.sides)
      if at < 0 or rendered.values[at].len == 0 or
          rendered.values[at] == UnknownSide:
        continue
      value = rendered.values[at].withoutPriority().strip()
    else:
      let winner = ruleSideWinner(declarations, prop.name, prop.name)
      if winner < 0: continue
      # A simple shorthand is its own value only while no side declared
      # after it (or `!important` over it) overrides part of it.
      if group.found and group.sides.anyIt(
          ruleSideWinner(declarations, prop.name, it) != winner):
        continue
      value = declarations[winner].value.strip()
    if value.len == 0 or not sameRenderedValue(prop.value, value): continue
    # The preview's stylesheet must hold the same declaration in that rule:
    # otherwise the source is not what renders (a script changed the block
    # in place, the source changed and the preview has not rendered it, or
    # another rule sets the property through `all` or a logical property,
    # which the capture reports by reading nothing). An authored unitless
    # zero differs from the `0px` the stylesheet holds and is left to the
    # rendered value, which a row steps and cycles as pixels.
    if prop.previewDeclaredRule != decider or
        not sameDeclaredValue(prop.name, value, prop.previewDeclared):
      continue
    # A substitution (`var()`, `env()`, `attr()`) renders through a name the
    # preview's CSSOM may since have been given another way (a page script
    # changing the rule in place, an alias of the same value): the capture
    # reads one only where it measures that the side depends on that very
    # name (`sourceSpecified` in the preview runtime), and that reading is
    # kept, here and where it withholds one.
    if substitutionFunctions.anyIt(it in value.toLowerAscii()): continue
    prop.authoredValue = value
    # Shown and kept as written, like the capture's own reading of a
    # variable; whether a side is its own declaration for a shorthand edit
    # stays the writer's rule order to settle (`settleRuleSides`).
    prop.authoredFromCapture = true

proc settleHistoryCommand(editor: EditorVM; redo: bool;
    journalBefore: seq[SourceEditPlan]; modelBefore: ElementRef) =
  ## After an inspector undo or redo, show what the rule renders.
  ##
  ## A history entry's snapshots were taken when it was made. A change no
  ## history entry owns can have rewritten its shorthand since (an accepted
  ## agent proposal), so an undo that removes a side's declaration leaves
  ## that side to the shorthand the change wrote, not to the value the
  ## snapshot remembers: on `padding: 20px;` after undoing a written
  ## `padding-top: 24px`, the top renders 20px, not the 18px it was before
  ## either edit.
  ##
  ## So the sides are settled from the file the command leaves, by the same
  ## step a commit uses (`settleRuleSides`): the journal before and after
  ## the command drafted in memory, exactly as the write will apply it. The
  ## element is the history's (the command shows it whatever was selected).
  ## The inspector, the preview request and the moved entry's snapshot take
  ## the result, so the next undo or redo starts from what the file renders.
  ## Left as the command made it when the writer cannot say (no
  ## `ruleDeclarations`, a native source project, a responsive override, a
  ## property that is not part of a simple shorthand).
  let inspector = editor.inspector
  if editor.hasAsyncSourceProject:
    return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.ruleDeclarations.isNil or
      adapter.patchFile.isNil or adapter.readFile.isNil:
    return
  let stack = if redo: inspector.undoStack.val else: inspector.redoStack.val
  if stack.len == 0:
    return
  let moved = stack[^1]
  var plan = moved.sourceEdit
  if plan.breakpointCondition.len > 0 or not shorthandGroup(plan.property).found:
    return
  # Identifies the declaration only: its own value is what the drafts say.
  plan.restoreWrite = SourceWriteReceipt()
  plan.newValue = ""
  let before = editor.draftedDeclarationFile(adapter, journalBefore, plan)
  let after = editor.draftedDeclarationFile(adapter,
    inspector.pendingSourceEdits.val, plan)
  if not before.ok or not after.ok:
    return
  if not adapter.ruleDeclarations(plan, before.content, before.schema).ok:
    return
  let afterRule = adapter.ruleDeclarations(plan, after.content, after.schema)
  if not afterRule.ok:
    return
  let shown = inspector.selectedElement.val
  var settled = CSSPropertyEditTransaction(sourceEdit: plan,
    beforeElement:
      if modelBefore.sameElementAs(shown): modelBefore
      elif redo: moved.beforeElement
      else: moved.afterElement,
    afterElement: shown)
  if settleRuleSides(adapter, before.content, after.content, after.schema,
      settled).len > 0:
    return
  # Only a side this rule declares once the command is written takes the
  # settled value. A side it leaves to another rule keeps what the command
  # restored: the snapshot it returns to holds that other rule's value,
  # which the commit-time settle (whose fallback is the state before the
  # edit) cannot know here.
  let group = shorthandGroup(plan.property)
  let declared = renderedRuleSides(afterRule.declarations, group.shorthand,
    group.sides)
  var corrected = shown
  for i, side in group.sides:
    if declared.values[i].len == 0 or declared.values[i] == UnknownSide:
      continue
    for theirs in settled.afterElement.properties:
      if theirs.name != side: continue
      for mine in corrected.properties.mitems:
        if mine.name == side:
          mine.value = theirs.value
          mine.authoredValue = theirs.authoredValue
          mine.decidingRule = theirs.decidingRule
  if corrected == shown:
    return
  inspector.selectedElement.val = corrected
  let rule = if settled.previewRule.len > 0: settled.previewRule
             else: moved.previewRule
  inspector.requestPreviewValue(corrected, moved.sourceEdit.property,
    corrected.slotValueOr(moved.sourceEdit, ""),
    moved.sourceEdit.sourceScope, moved.sourceEdit.breakpointCondition,
    settled.sideFollowersAfter, rule)
  if redo:
    var undo = inspector.undoStack.val
    undo[^1].afterElement = corrected
    undo[^1].sideFollowersAfter = settled.sideFollowersAfter
    inspector.undoStack.val = undo
  else:
    var undone = inspector.redoStack.val
    undone[^1].beforeElement = corrected
    undone[^1].sideFollowersBefore = settled.sideFollowersAfter
    inspector.redoStack.val = undone

proc inspectorHistoryRefusal(editor: EditorVM; redo: bool): PropertyEditDiagnostic =
  ## Why the next undo/redo must be refused, or an empty message.
  ##
  ## Decided before anything moves, so a refusal leaves history, journal,
  ## preview and source untouched. The write that follows the command is one
  ## transaction over the journal the command leaves, so the check computes
  ## that journal (`journalAfterHistoryCommand`: the step's own plan, the
  ## earlier edit an undo stages again) and drafts
  ## it in memory, in order, with the write's own per-plan step
  ## (`draftWorkspacePlan`) after the write's journal-ownership check.
  ## Nothing is written.
  ##
  ## It used to simulate only pending restorations, and then only the step's
  ## own plan. The command succeeded and the write refused the transaction:
  ## history and preview had moved, the plans stayed pending.
  ##
  ## A command that only withdraws plans adds nothing the write could refuse,
  ## so it is never refused here, even while another pending edit cannot be
  ## written. Not simulated: a project's `review` hook (it runs after the
  ## patches are built); no current project's review refuses
  ## deterministically.
  let step = editor.nextHistoryStep(redo)
  let action = if redo: "Redo" else: "Undo"
  case step.kind
  of ihsRefuse:
    return PropertyEditDiagnostic(kind: pedSourceConflict,
      message: step.message,
      file: step.plan.file, line: step.plan.line, property: step.plan.property)
  of ihsNone:
    return
  of ihsRestoreWrite, ihsInvertPlan, ihsReplayPlan, ihsDropPending:
    discard
  if not editor.workspacePermissions.val.writeSource:
    return
  let adapterReq = editor.requireWorkspaceAdapter()
  if not adapterReq.ok:
    return
  let adapter = adapterReq.adapter
  let before = editor.inspector.pendingSourceEdits.val
  let after = editor.journalAfterHistoryCommand(redo, step)
  if not after.anyIt(it notin before):
    return
  var drafts: seq[WorkspaceFileDraft] = @[]
  for plan in after:
    # The write refuses the journal outright for a plan without an owner
    # (`sourceJournalOwnershipDiagnostics`), before drafting anything.
    var drafted = DraftedWorkspacePlan()
    let ownership = sourceJournalOwnershipDiagnostics(@[plan])
    if ownership.len > 0:
      drafted.diagnostics.add workspaceDiagnostic(wedUnsafeSourceMap,
        ownership[0].message, file = plan.file, property = plan.property)
    else:
      drafted = adapter.draftWorkspacePlan(drafts,
        editor.stampedForWrite(plan))
    if drafted.ok:
      continue
    let reason =
      if drafted.diagnostics.len > 0: drafted.diagnostics[0].message
      else: "it cannot be written"
    if plan in before:
      # Already pending before the command: the command would be written
      # together with an edit that cannot be.
      let what =
        if plan.property.len > 0: "the pending " & plan.property & " edit"
        else: "a pending edit"
      return PropertyEditDiagnostic(kind: pedSourceConflict,
        message: action & " refused: " & what &
          (if plan.file.len > 0: " to " & plan.file else: "") &
          " cannot be written (" & reason.strip(chars = {'.', ' '}) &
          "), and this " & action.toLowerAscii & " would be written with it. " &
          "No source was changed.",
        file: plan.file, line: plan.line, property: plan.property)
    var message = reason.replace("Undo/redo refused", action & " refused")
    if not drafted.restoreRefused:
      message = action & " refused: " & message.strip(chars = {' '}) &
        (if message.endsWith("."): "" else: ".") & " No source was changed."
    return PropertyEditDiagnostic(kind: pedSourceConflict,
      message: message, file: plan.file, line: plan.line,
      property: plan.property)

# --------------------------------------------------------------------------- #
#  A read of the browser preview that could not put the page back.
#
#  The preview bridge reads an element at rest by holding the page's state
#  rules and transitions for one read and putting them back (`holdAtRest` in
#  `component_edit`). When page code stops that, the bridge reports what it
#  could not put back (`isonim-preview-capture-fault`) and refuses every later
#  read of that document, since it no longer renders as the page does. The
#  editor shows the report in the status bar, in plain words, with the
#  action that puts the page back: reloading the preview. A scroll position
#  it could not put back changes no value it read, so that read still
#  selects, and the report only says so.
# --------------------------------------------------------------------------- #

func isEmpty*(fault: PreviewCaptureFault): bool =
  ## No report.
  fault == PreviewCaptureFault()

func changesPage*(fault: PreviewCaptureFault): bool =
  ## The preview is left rendering differently from the page (not only
  ## scrolled), so only reloading it puts it back.
  fault.refused or fault.rules.len > 0 or fault.others.len > 0

func spokenList(items: seq[string]): string =
  ## ``a``, ``a and b``, ``a, b and c``.
  case items.len
  of 0: ""
  of 1: items[0]
  else: items[0 ..< items.len - 1].join(", ") & " and " & items[^1]

func previewCaptureFaultMessage*(fault: PreviewCaptureFault): string =
  ## What the status bar says about ``fault``: what could not be put back,
  ## named as the person sees it, what the editor therefore did not do, and
  ## what to do next. "" for an empty report.
  if fault.isEmpty: return ""
  let element = if fault.element.len > 0: fault.element else: "the element"
  var left: seq[string] = @[]
  for rule in fault.rules: left.add "the rule " & rule
  left.add fault.others
  let notDone =
    case fault.action
    of pcaSelect: "Nothing was selected."
    of pcaDrag: "Nothing was dragged."
    of pcaCommand: "The command was not sent."
    of pcaEdit: "Nothing was changed."
  let again =
    case fault.action
    of pcaSelect: "select"
    of pcaDrag: "drag"
    of pcaCommand: "use a canvas command"
    of pcaEdit: "edit"
  let scrolled =
    if fault.scrolls.len > 0:
      "could not scroll " & fault.scrolls.spokenList & " back to where it was"
    else: ""
  if fault.refused:
    let earlier = if fault.earlier.len > 0: fault.earlier else: "an element"
    result = "The preview is still changed: reading " & earlier &
      " could not put back " &
      (if left.len > 0: left.spokenList else: "the page") & ". " & notDone &
      " Reload the preview to " & again & " again."
  elif left.len > 0:
    result = "The preview could not be put back after reading " & element &
      ": " & left.spokenList & (if left.len == 1: " is" else: " are") &
      " left changed, so the preview no longer shows the page as it was" &
      (if scrolled.len > 0: ", and it " & scrolled else: "") & ". " &
      notDone & " Reload the preview to " & again & " again."
  else:
    result = "The preview " & scrolled & " after reading " & element &
      ". The values it read are correct" &
      (case fault.action
       of pcaSelect: ", so the element is selected."
       of pcaDrag: ", so the drag starts from them."
       of pcaCommand: ", so the command uses them."
       of pcaEdit: ".")

proc reportPreviewCaptureFault*(editor: EditorVM; fault: PreviewCaptureFault) =
  ## Shows ``fault`` in the status bar, replacing any earlier report.
  editor.previewCaptureFault.val = fault

proc dismissPreviewCaptureFault*(editor: EditorVM) =
  ## Hides the report. The preview is still changed until it is replaced,
  ## so reads stay refused (`previewRefusesReads`) and the next one reports
  ## again.
  var fault = editor.previewCaptureFault.val
  if fault.isEmpty: return
  fault.dismissed = true
  editor.previewCaptureFault.val = fault

proc withdrawPreviewCaptureFault*(editor: EditorVM) =
  ## The preview's document was replaced (a reload, View mode, another
  ## story): what its read could not put back is gone with it.
  if not editor.previewCaptureFault.val.isEmpty:
    editor.previewCaptureFault.val = PreviewCaptureFault()

proc previewRefusesReads*(editor: EditorVM): bool =
  ## The preview's document is left changed by a read that could not put it
  ## back, so nothing may be read from it -- a selection from any surface
  ## (canvas, Layers, breadcrumb, keyboard), a drag, a command, an inspector
  ## edit -- until it is replaced.
  let fault = editor.previewCaptureFault.val
  not fault.isEmpty and fault.changesPage

proc refusePreviewRead*(editor: EditorVM; action: PreviewCaptureAction;
    element: string) =
  ## Reports a read of ``element`` for ``action`` refused because the
  ## preview is still changed (`previewRefusesReads`), with the reason the
  ## earlier read gave, and shows the report again if it was dismissed.
  let fault = editor.previewCaptureFault.val
  editor.previewCaptureFault.val = PreviewCaptureFault(action: action,
    element: element,
    earlier: (if fault.refused: fault.earlier else: fault.element),
    rules: fault.rules, others: fault.others, refused: true)

proc layerLabel*(editor: EditorVM; id: string): string =
  ## The element ``id`` as its Layers row names it, or "" when no row has it.
  for row in editor.inspector.layers.val:
    if row.id == id:
      return (if row.label.len > 0: row.label else: row.tag)

proc reloadPreviewAfterCaptureFault*(editor: EditorVM) =
  ## Reloads the preview, which is what puts back a page a read could not:
  ## its document is rebuilt (`livePreviewReloadGeneration`) with a fresh
  ## bridge, and the selection is restored on it as after any reload.
  editor.previewCaptureFault.val = PreviewCaptureFault()
  editor.livePreviewReloadGeneration.val = editor.livePreviewReloadGeneration.val + 1

proc saveIndicator*(editor: EditorVM): SaveIndicator =
  ## What the chrome bar's save control shows right now.
  ##
  ## Derived rather than stored, so it cannot disagree with the pipeline it
  ## describes. Every input is already a signal the pipeline maintains:
  ## `workspaceEditStage` for the transaction, `pendingSourceEdits` for what
  ## is staged, `workspaceEditDiagnostics` for why a save was refused.
  ##
  ## The label is never empty. Colour alone is unreadable to a colour-blind
  ## user and invisible in a screenshot review, so each state changes the
  ## text too.
  let pending = editor.inspector.pendingSourceEdits.val.len +
    (if editor.sourceBindingMetadataDirty != nil and editor.sourceBindingMetadataDirty.val: 1 else: 0)
  case editor.workspaceEditStage.val
  of wesApplying, wesFormatting, wesRegenerating, wesCompiling,
     wesReloading, wesReviewing:
    SaveIndicator(state: sisSaving, label: "Saving…", pending: pending)
  of wesFailed:
    let detail =
      if editor.workspaceEditDiagnostics.val.len > 0:
        editor.workspaceEditDiagnostics.val[0].message
      else:
        "The last save was refused."
    SaveIndicator(state: sisFailed, label: "Not saved", detail: detail,
                  pending: pending)
  of wesDirty:
    # A dirty stage with nothing staged is clean in every way the user can
    # see. The stage is set by several paths -- a foundation edit, a chat
    # proposal -- that may then be reverted, and reporting "Unsaved" with
    # nothing to save is the indicator lying in the safe direction, which is
    # still lying.
    if pending == 0:
      SaveIndicator(state: sisClean, label: "Saved")
    elif pending == 1:
      SaveIndicator(state: sisDirty, label: "1 unsaved change", pending: 1)
    else:
      SaveIndicator(state: sisDirty, label: $pending & " unsaved changes",
                    pending: pending)
  of wesClean:
    if pending > 0:
      # Staged edits with a clean stage: the commit path stages before the
      # stage signal moves. Trust the count -- it is the thing that would be
      # lost.
      SaveIndicator(state: sisDirty,
        label: (if pending == 1: "1 unsaved change"
                else: $pending & " unsaved changes"),
        pending: pending)
    else:
      SaveIndicator(state: sisClean, label: "Saved")

proc noteCommitForAutoSave*(editor: EditorVM) =
  ## Called after a commit stages a plan. Bumps a generation the browser
  ## layer debounces into an actual write.
  ##
  ## A generation rather than a direct call: the VM has no timer and should
  ## not grow one, and a commit that wrote immediately would write once per
  ## keystroke in a numeric field.
  ##
  ## A commit that was REFUSED stages nothing and so schedules nothing.
  ##
  ## Nor does a commit in a composition that has no workspace edit adapter
  ## to write with -- a catalog-only host that keeps preview-only edits
  ## (editor spec "Native project source capabilities"). Its catalog makes
  ## `sourceAdapterReady` true, so the edit is admitted, but every write
  ## the debounce could start is refused by `requireWorkspaceAdapter`: the
  ## stage would flip to `wesFailed` ~900ms after the edit and the status
  ## bar would report "Not saved" for edits that never claimed
  ## persistence -- a refusal the editor knew at the act, made by the
  ## write afterwards (spec "Saving"). An explicit `Mod+S` still runs and
  ## still reports.
  if editor.inspector.pendingSourceEdits.val.len > 0 and
      not editor.workspaceEditAdapter.isNil:
    editor.autoSaveGeneration.val = editor.autoSaveGeneration.val + 1

proc notePreviewValueApplied*(editor: EditorVM; shown: bool) =
  ## The preview view has applied `InspectorVM.previewValueRequest` -- the
  ## value an undo or a redo restores, or the values Revert and Discard
  ## leave -- and ``shown`` says whether the preview shows all of it now
  ## (`property_commit.applyPreviewStyle`). Records that for the write the
  ## command staged, and schedules the write, as a commit does.
  ##
  ## A value the preview could not show is shown by that write's reload
  ## (`previewMissesPendingEdits`), which rebuilds the preview from the
  ## written source: a declaration the preview cannot place soundly, or an
  ## inline text edit's `text`, which is not a declaration at all. When the
  ## command leaves nothing to write -- it withdrew the last pending edit, so
  ## the file already holds the value it restores -- no write comes to reload
  ## the preview, and the preview went on showing the withdrawn edit: an
  ## inline text edit undone before its write kept the typed text on screen
  ## while the file never changed. So the preview is reloaded now, as that
  ## write would have reloaded it; a project that only stages edits has its
  ## held values released instead, as its write would (`previewHoldRelease`).
  ##
  ## With nothing left to write, neither `previewShowsPendingEdits` nor
  ## `previewMissesPendingEdits` has a write to describe, and both are
  ## cleared, whether the value was shown or not. Left set by a value that
  ## was shown, the first told the next write that sets neither -- a
  ## foundation token edit's -- that the preview already showed its value,
  ## and that write skipped the reload that shows it.
  editor.noteCommitForAutoSave()
  if editor.inspector.pendingSourceEdits.val.len > 0:
    if shown: editor.previewShowsPendingEdits.val = true
    else: editor.previewMissesPendingEdits.val = true
    return
  # Nothing is pending, so the file holds every edit committed so far, and
  # the reloaded preview shows it. The values the preview keeps for a rebuilt
  # frame are kept (no `previewSourceCaughtUp`), as by every reload that is
  # not a write's (`reloadPreviewAfterCaptureFault`): they agree with the file.
  editor.previewShowsPendingEdits.val = false
  editor.previewMissesPendingEdits.val = false
  if shown:
    return
  let adapter = editor.workspaceEditAdapter
  if not adapter.isNil and adapter.stagingOnly:
    editor.previewHoldRelease.val = editor.previewHoldRelease.val + 1
  else:
    editor.livePreviewReloadGeneration.val =
      editor.livePreviewReloadGeneration.val + 1

proc applyWorkspaceFileEdits*(editor: EditorVM): WorkspaceEditResult {.discardable.} =
  ## Apply pending source plans through a project-owned adapter transaction.
  ## Files are read and patched before writes begin; failed post-write operations
  ## roll written files back to their original content.
  let pending = editor.inspector.pendingSourceEdits.val
  if pending.len == 0:
    editor.workspaceEditStage.val = wesClean
    editor.workspaceEditDiagnostics.val = @[]
    return WorkspaceEditResult(ok: true, stage: wesClean)

  # The permission gate belongs HERE, not only at command dispatch.
  #
  # `commandRequirementFailure` refuses eckApply/eckSave on a read-only
  # workspace, which greys out the Save chip and is what a user sees. But this
  # proc is the public transaction entry point, and three callers reach it
  # WITHOUT going through a command: `retryWorkspaceFileEdits`,
  # `acceptAgentProposedEdit` and `revertAgentProposedEdit`. On a workspace
  # declaring `writeSource: false` they each wrote to disk and reported
  # success.
  #
  # The agent path is the one that matters: an AI-proposed edit, accepted in a
  # workspace the project declared read-only, mutated source and told the user
  # it had worked. A permission that holds at one door and not the other three
  # is not a permission.
  #
  # Checked against the adapter's absence rather than instead of it: a
  # workspace can be writable and adapterless, and that is a different
  # diagnostic.
  if not editor.workspacePermissions.val.writeSource:
    return editor.failWorkspaceEdit(@[workspaceDiagnostic(wedMissingOperation,
      "This project is view-only, so changes cannot be saved.",
      file = "", schemaKey = "", property = "")])

  let ownershipDiagnostics = editor.inspector.sourceJournalOwnershipDiagnostics()
  if ownershipDiagnostics.len > 0:
    var diagnostics: seq[WorkspaceEditDiagnostic] = @[]
    for diagnostic in ownershipDiagnostics:
      diagnostics.add workspaceDiagnostic(wedUnsafeSourceMap,
        diagnostic.message, file = diagnostic.file,
        schemaKey = "", property = diagnostic.property)
    return editor.failWorkspaceEdit(diagnostics)

  let adapterReq = editor.requireWorkspaceAdapter()
  if not adapterReq.ok:
    return editor.failWorkspaceEdit(adapterReq.diagnostics)
  let adapter = adapterReq.adapter

  let hadRecoverableFailure =
    editor.workspaceEditStage.val == wesFailed or
    editor.workspaceEditDiagnostics.val.len > 0
  editor.workspaceEditStage.val = wesApplying
  editor.workspaceEditDiagnostics.val = @[]
  editor.workspaceEditPatches.val = @[]
  editor.workspaceEditAffectedStories.val = @[]
  editor.workspaceEditFullReload.val = false
  editor.workspaceEditGeneratedArtifacts.val = @[]
  editor.workspaceEditRequiredTestCommands.val = @[]
  editor.workspaceEditReviewDiagnostics.val = @[]

  var patches: seq[WorkspaceFilePatch] = @[]
  var diagnostics: seq[WorkspaceEditDiagnostic] = @[]
  var files: seq[string] = @[]
  var schemaKeys: seq[string] = @[]
  var affectedStories: seq[StoryRef] = @[]
  var generatedArtifacts: seq[string] = @[]
  var requiredTestCommands: seq[string] = @[]
  var reviewDiagnostics: seq[WorkspaceEditDiagnostic] = @[]
  var drafts: seq[WorkspaceFileDraft] = @[]
  var fullReload = false

  for basePlan in pending:
    # Stamp the width the preview is showing, so a responsive stylesheet can
    # be edited at all. Without it an adapter has only a selector and a
    # property, and a responsive stylesheet has no single answer to "which
    # rule owns this" -- it has one per width. Stamped here rather than when
    # the edit was journaled because this is the single funnel every plan
    # passes through; the cost is that switching viewport during the
    # auto-save debounce targets the NEW width, which is also the width whose
    # rendering the user is looking at when the write lands.
    let drafted = adapter.draftWorkspacePlan(drafts,
      editor.stampedForWrite(basePlan))
    if not drafted.ok:
      diagnostics.add drafted.diagnostics
      continue
    let patch = drafted.patch
    patches.add patch
    files.addUniqueFile patch.file
    if patch.schema.key.len > 0 and patch.schema.key notin schemaKeys:
      schemaKeys.add patch.schema.key
    affectedStories.addUniqueStory patch.affectedStory
    fullReload = fullReload or patch.fullReload

  if diagnostics.len > 0:
    return editor.failWorkspaceEdit(diagnostics, patches)

  if adapter.review != nil:
    editor.workspaceEditStage.val = wesReviewing
    let review = adapter.review(patches)
    editor.review.violations.val = review.violations
    reviewDiagnostics = review.diagnostics
    if not review.ok:
      diagnostics = review.diagnostics
      if diagnostics.len == 0:
        diagnostics.add workspaceDiagnostic(wedReviewFailed,
          "Workspace review rejected the pending edit transaction.")
      return editor.failWorkspaceEdit(diagnostics, patches)

  var writePatches: seq[WorkspaceFilePatch] = @[]
  for draft in drafts:
    var writePatch = patches.patchForFile(draft.file)
    writePatch.file = draft.file
    writePatch.beforeContent = draft.beforeContent
    writePatch.afterContent = draft.currentContent
    writePatches.add writePatch

  var written: seq[WorkspaceFilePatch] = @[]
  if adapter.writeFiles != nil and writePatches.len > 0:
    let write = adapter.writeFiles(writePatches)
    if write.workspaceOpFailed:
      diagnostics = operationDiagnostics(wedWriteFailed, write,
        "Could not write workspace files.")
      return editor.failWorkspaceEdit(diagnostics, patches)
    generatedArtifacts.add write.generatedArtifacts
    requiredTestCommands.add write.requiredTestCommands
    reviewDiagnostics.add write.reviewDiagnostics
    for story in write.affectedStories:
      affectedStories.addUniqueStory story
    fullReload = fullReload or write.fullReload
    written = writePatches
  else:
    for patch in writePatches:
      let write = adapter.writeFile(patch.file, patch.afterContent)
      if write.workspaceOpFailed:
        diagnostics = operationDiagnostics(wedWriteFailed, write,
          "Could not write " & patch.file & ".")
        diagnostics.add rollbackWorkspaceWrites(editor, adapter, written)
        return editor.failWorkspaceEdit(diagnostics, patches)
      generatedArtifacts.add write.generatedArtifacts
      requiredTestCommands.add write.requiredTestCommands
      reviewDiagnostics.add write.reviewDiagnostics
      for story in write.affectedStories:
        affectedStories.addUniqueStory story
      fullReload = fullReload or write.fullReload
      written.add patch

  # The fast path, published the moment the bytes are on disk.
  #
  # Deliberately before formatting, regeneration and compilation: those are the
  # slow half, and the point of this is that the user stops waiting for them to
  # see what they just did. A formatter that rewrites whitespace can make the
  # `before` text stop matching, in which case the swap simply does not apply
  # and the preview updates when the rebuild lands -- the old behaviour, which
  # is the right thing to degrade to.
  # Did the commit already put this on screen?
  #
  # `applyPreviewStyle` sets the declaration on the rule the cascade uses, at
  # commit time, in about 4ms -- long before this write. When it did, the
  # preview is current and reloading it is not merely redundant but harmful,
  # for the reason on `previewShowsPendingEdits`.
  # Read here, cleared only once the write has succeeded (below): a format,
  # regenerate, compile or reload stage that fails leaves the edits pending,
  # and an edit the preview could not show must still get the reload of the
  # write that finally succeeds.
  let previewIsUpToDate = editor.previewShowsPendingEdits.val and
    not editor.previewMissesPendingEdits.val

  if adapter.formatFiles != nil:
    editor.workspaceEditStage.val = wesFormatting
    let formatted = adapter.formatFiles(files)
    if formatted.workspaceOpFailed:
      diagnostics = operationDiagnostics(wedFormatFailed, formatted,
        "Workspace formatting failed.")
      diagnostics.add rollbackWorkspaceWrites(editor, adapter, written)
      return editor.failWorkspaceEdit(diagnostics, patches)
    generatedArtifacts.add formatted.generatedArtifacts
    requiredTestCommands.add formatted.requiredTestCommands
    reviewDiagnostics.add formatted.reviewDiagnostics

  if adapter.regenerate != nil:
    editor.workspaceEditStage.val = wesRegenerating
    let regenerated = adapter.regenerate(schemaKeys)
    if regenerated.workspaceOpFailed:
      diagnostics = operationDiagnostics(wedRegenerateFailed, regenerated,
        "Workspace regeneration failed.")
      diagnostics.add rollbackWorkspaceWrites(editor, adapter, written)
      return editor.failWorkspaceEdit(diagnostics, patches)
    generatedArtifacts.add regenerated.generatedArtifacts
    requiredTestCommands.add regenerated.requiredTestCommands
    reviewDiagnostics.add regenerated.reviewDiagnostics
    for story in regenerated.affectedStories:
      affectedStories.addUniqueStory story
    fullReload = fullReload or regenerated.fullReload

  if adapter.compile != nil:
    editor.workspaceEditStage.val = wesCompiling
    let compiled = adapter.compile(affectedStories)
    if compiled.workspaceOpFailed:
      diagnostics = operationDiagnostics(wedCompileFailed, compiled,
        "Workspace compilation failed.")
      diagnostics.add rollbackWorkspaceWrites(editor, adapter, written)
      return editor.failWorkspaceEdit(diagnostics, patches)
    generatedArtifacts.add compiled.generatedArtifacts
    requiredTestCommands.add compiled.requiredTestCommands
    reviewDiagnostics.add compiled.reviewDiagnostics

  if adapter.reloadPreview != nil:
    editor.workspaceEditStage.val = wesReloading
    let reloaded = adapter.reloadPreview(affectedStories, fullReload)
    if reloaded.workspaceOpFailed:
      diagnostics = operationDiagnostics(wedReloadFailed, reloaded,
        "Workspace preview reload failed.")
      diagnostics.add rollbackWorkspaceWrites(editor, adapter, written)
      return editor.failWorkspaceEdit(diagnostics, patches)
    generatedArtifacts.add reloaded.generatedArtifacts
    requiredTestCommands.add reloaded.requiredTestCommands
    reviewDiagnostics.add reloaded.reviewDiagnostics

  # History survives the write in every history, not only the inspector's:
  # the write is credited to the entries that produced it, so their undo
  # restores exactly what it replaced. See `recordHistoryWrites`.
  editor.recordHistoryWrites(patches)
  editor.inspector.markCssPropertyEditsSaved()
  editor.chat.accumulatedEdits.val = @[]
  editor.workspaceEditStage.val = wesClean
  editor.workspaceEditDiagnostics.val = @[]
  editor.workspaceBridgeRecovered.val = hadRecoverableFailure
  editor.workspaceEditPatches.val = patches
  editor.workspaceEditAffectedStories.val = affectedStories
  editor.workspaceEditFullReload.val = fullReload
  editor.workspaceEditGeneratedArtifacts.val = generatedArtifacts
  editor.workspaceEditRequiredTestCommands.val = requiredTestCommands
  editor.workspaceEditReviewDiagnostics.val = reviewDiagnostics
  # An adapter that returned preview style edits has asserted the preview is
  # already showing this change, so reloading it is not merely redundant -- it
  # is harmful. The reload rebuilds the preview from the project code COMPILED
  # INTO the current bundle, which is still the pre-edit code until the project
  # recompiles. Measured: it replaced a frame that had just been given the new
  # stylesheet with one carrying the old one, and the value the user had just
  # replaced flashed back for ~30ms before the swap was re-applied.
  editor.previewShowsPendingEdits.val = false
  editor.previewMissesPendingEdits.val = false
  if not adapter.stagingOnly and not previewIsUpToDate:
    # The reload rebuilds the preview's document from the written source, so
    # that document now carries every value the preview was keeping for a
    # rebuilt frame (`previewSourceCaughtUp`): forget them first, or the
    # reload puts an older edit back over this write. Only here: a write that
    # requests no reload leaves `preview.current` holding the document from
    # before it, and the records are what a later rebuild of the frame (View,
    # then Edit) needs to show the write.
    editor.previewSourceCaughtUp.val = editor.previewSourceCaughtUp.val + 1
    editor.livePreviewReloadGeneration.val = editor.livePreviewReloadGeneration.val + 1
  else:
    editor.previewHoldRelease.val = editor.previewHoldRelease.val + 1
  editor.recordEditorTiming(epbkSaveReload, 1,
    if fullReload: "preview-reload:full" else: "preview-reload:affected")
  WorkspaceEditResult(
    ok: true,
    stage: wesClean,
    patches: patches,
    affectedStories: affectedStories,
    fullReload: fullReload,
    generatedArtifacts: generatedArtifacts,
    requiredTestCommands: requiredTestCommands,
    reviewDiagnostics: reviewDiagnostics)

proc retryWorkspaceFileEdits*(editor: EditorVM): WorkspaceEditResult {.discardable.} =
  ## Retry the same journal after an adapter conflict or transient bridge error.
  editor.workspaceBridgeRecovered.val = false
  editor.workspaceEditDiagnostics.val = @[]
  editor.applyWorkspaceFileEdits()

# ===========================================================================
# AgentChatVM actions
# ===========================================================================

func agentProposalId(count: int): string =
  "agent-proposal-" & $(count + 1)

proc sourceMapEntries(editor: EditorVM; element: ElementRef;
    pending: seq[SourceEditPlan]): seq[AgentSourceMapEntry] =
  for prop in element.properties:
    result.add AgentSourceMapEntry(
      elementTag: element.tag,
      property: prop.name,
      file: prop.sourceFile,
      line: prop.sourceLine,
      originDetail: prop.originDetail,
      schemaKey: prop.schemaKey,
      tokenName: prop.tokenName,
      variantKey: prop.variantKey,
      sourceScopeChoices: editor.sourceScopeChoices(prop))
  for plan in pending:
    result.add AgentSourceMapEntry(
      elementTag: element.tag,
      property: plan.property,
      file: plan.file,
      line: plan.line,
      originDetail: plan.originDetail,
      schemaKey: plan.schemaKey,
      tokenName: plan.tokenName,
      variantKey: plan.variantKey,
      sourceScopeChoices: plan.sourceScopeChoices)

func schemaSnapshot(adapter: WorkspaceEditAdapter): seq[AgentDesignSystemSchemaEntry] =
  if adapter.isNil:
    return @[]
  for entry in adapter.schema:
    result.add AgentDesignSystemSchemaEntry(
      key: entry.key,
      kind: $entry.kind,
      file: entry.file,
      path: entry.path,
      property: entry.property)

func designSystemSchemaSnapshot(
    schema: DesignSystemSchema): seq[AgentDesignSystemSchemaEntry] =
  for node in schema.nodes:
    result.add AgentDesignSystemSchemaEntry(
      key: node.key,
      kind: $node.kind,
      file: node.sourceSpan.file,
      path: node.component & "." & node.property,
      property: node.property)

func componentVariantSchemaSnapshot(
    variants: seq[ComponentVariantDefinition]): seq[AgentDesignSystemSchemaEntry] =
  for variant in variants:
    for prop in variant.properties:
      let key = prop.propertySourceKey
      if key.len > 0:
        result.add AgentDesignSystemSchemaEntry(
          key: key,
          kind: $prop.kind,
          file: prop.sourceFile,
          path: variant.component & "." & variant.variantKey & "." & prop.name,
          property: prop.name)
    for state in variant.stateControls:
      if state.schemaKey.len > 0:
        result.add AgentDesignSystemSchemaEntry(
          key: state.schemaKey,
          kind: $state.kind,
          file: state.sourceFile,
          path: variant.component & "." & variant.variantKey & ".state." &
            state.key,
          property: "state." & state.key)

func propertyDiagnosticSnapshot(
    diagnostics: seq[PropertyEditDiagnostic]): seq[AgentDiagnosticSnapshot] =
  for diagnostic in diagnostics:
    result.add AgentDiagnosticSnapshot(
      source: "inspector",
      severity: "warning",
      category: $diagnostic.kind,
      message: diagnostic.message,
      file: diagnostic.file,
      line: diagnostic.line,
      property: diagnostic.property)

func workspaceDiagnosticSnapshot(
    diagnostics: seq[WorkspaceEditDiagnostic]): seq[AgentDiagnosticSnapshot] =
  for diagnostic in diagnostics:
    result.add AgentDiagnosticSnapshot(
      source: "workspace",
      severity: "error",
      category: $diagnostic.kind,
      message: diagnostic.message,
      file: diagnostic.file,
      property: diagnostic.property)

func reviewDiagnosticSnapshot(
    violations: seq[Violation]): seq[AgentDiagnosticSnapshot] =
  for violation in violations:
    result.add AgentDiagnosticSnapshot(
      source: "review",
      severity: $violation.severity,
      category: $violation.category,
      message: violation.message,
      file: violation.file,
      line: violation.line)

func vectorDiagnosticSnapshot(
    diagnostics: seq[VectorDiagnostic]): seq[AgentDiagnosticSnapshot] =
  for diagnostic in diagnostics:
    result.add AgentDiagnosticSnapshot(
      source: "vector",
      severity: "warning",
      category: $diagnostic.kind,
      message: diagnostic.message,
      file: diagnostic.schemaKey,
      property: diagnostic.objectId)

func foundationDiagnosticSnapshot(
    diagnostics: seq[FoundationEditDiagnostic]): seq[AgentDiagnosticSnapshot] =
  for diagnostic in diagnostics:
    result.add AgentDiagnosticSnapshot(
      source: "foundation",
      severity: "warning",
      category: $diagnostic.kind,
      message: diagnostic.message,
      file: diagnostic.file,
      line: diagnostic.line,
      property: diagnostic.key)

func variantDiagnosticSnapshot(
    diagnostics: seq[ComponentVariantDiagnostic]): seq[AgentDiagnosticSnapshot] =
  for diagnostic in diagnostics:
    result.add AgentDiagnosticSnapshot(
      source: "variant",
      severity: "warning",
      category: $diagnostic.kind,
      message: diagnostic.message,
      file: diagnostic.file,
      line: diagnostic.line,
      property: diagnostic.variantKey & "." & diagnostic.field)

func stateCoverageDiagnosticSnapshot(
    diagnostics: seq[ComponentStateCoverageDiagnostic]): seq[
        AgentDiagnosticSnapshot] =
  for diagnostic in diagnostics:
    result.add AgentDiagnosticSnapshot(
      source: "component-state",
      severity: "warning",
      category: $diagnostic.kind,
      message: diagnostic.message & " " & diagnostic.suggestion,
      file: diagnostic.file,
      line: diagnostic.line,
      property: diagnostic.variantKey & "." & diagnostic.stateKey)

func sourcePreviewDiffs(previews: seq[CSSSourcePreview]): seq[AgentFileDiff] =
  for preview in previews:
    result.add AgentFileDiff(
      file: preview.plan.file,
      beforeText: preview.beforeText,
      afterText: preview.afterText,
      summary: preview.plan.property & ": " & preview.plan.oldValue &
        " -> " & preview.plan.newValue)

func workspacePatchDiffs(patches: seq[WorkspaceFilePatch]): seq[AgentFileDiff] =
  for patch in patches:
    result.add AgentFileDiff(
      file: patch.file,
      beforeText: patch.beforeContent,
      afterText: patch.afterContent,
      summary: patch.plan.property & ": " & patch.plan.oldValue &
        " -> " & patch.plan.newValue)

func reviewAnnotationId(count: int): string =
  "review-annotation-" & $(count + 1)

func ownershipContext(schema: DesignSystemSchema;
    element: ElementRef): ReviewSourceOwnershipContext =
  result = ReviewSourceOwnershipContext(
    ownerPackage: schema.ownerPackage,
    sourceFile: element.sourceFile,
    sourceLine: element.sourceLine,
    schemaKey: if element.schemaKey.len > 0: element.schemaKey else: element.sourceKey)
  for owner in schema.sourceOwnership:
    let matchesElement =
      (element.sourceKey.len > 0 and owner.elementSourceKey == element.sourceKey) or
      (element.domPath.len > 0 and owner.domPath == element.domPath) or
      (element.schemaKey.len > 0 and owner.schemaKey == element.schemaKey)
    if matchesElement:
      result.sourceFile =
        if owner.sourceSpan.file.len > 0: owner.sourceSpan.file
        else: result.sourceFile
      result.sourceLine =
        if owner.sourceSpan.line > 0: owner.sourceSpan.line
        else: result.sourceLine
      result.schemaKey = owner.schemaKey
      result.nodeKey = owner.nodeKey
      result.generatedViewFile = owner.generatedViewFile
      result.generatedViewLine = owner.generatedViewLine
      result.cssModuleFile = owner.cssModuleFile
      result.cssModuleClass = owner.cssModuleClass
      result.tailwindUtilities = owner.tailwindUtilities
      result.fallbackAllowed = owner.fallbackAllowed
      result.unstructuredViewCode = owner.unstructuredViewCode
      return

func openPromptAnnotations(annotations: seq[ReviewAnnotation]): seq[ReviewAnnotation] =
  for annotation in annotations:
    if annotation.state == ransOpen and annotation.includedInPrompt:
      result.add annotation

func selectedSchemaSnapshot(context: AgentPromptContext): seq[
    AgentDesignSystemSchemaEntry] =
  let selected = context.selectedElement
  for entry in context.designSystemSchema:
    if entry.key.len == 0:
      continue
    if entry.key == selected.schemaKey or entry.key == selected.sourceKey:
      result.add entry
      continue
    for prop in selected.properties:
      if entry.key == prop.schemaKey or entry.key == prop.tokenName or
          entry.key == prop.variantKey:
        result.add entry
        break

func tokenContext(element: ElementRef;
    schema: seq[AgentDesignSystemSchemaEntry]): seq[string] =
  for prop in element.properties:
    if prop.tokenName.len > 0:
      let line = prop.name & "=" & prop.value & " token=" & prop.tokenName
      if line notin result:
        result.add line
  for entry in schema:
    if entry.kind.contains("Token") and entry.key.len > 0:
      let line = entry.key & " property=" & entry.property & " file=" & entry.file
      if line notin result:
        result.add line

func componentVariantContext(variants: seq[ComponentVariantDefinition];
    story: StoryRef; element: ElementRef): seq[string] =
  for variant in variants:
    if (story.group.len > 0 and variant.component.normalize ==
        story.group.normalize) or (element.schemaKey.len > 0 and
        variant.properties.anyIt(it.schemaKey == element.schemaKey)):
      result.add variant.component & "/" & variant.variantKey &
        " fixture=" & variant.fixtureName & " story=" & variant.story.name
      for prop in variant.properties:
        if prop.schemaKey.len > 0:
          result.add "property " & prop.name & "=" & prop.value &
            " schema=" & prop.schemaKey
      for state in variant.stateControls:
        if state.schemaKey.len > 0:
          result.add "state " & state.key & "=" & state.value &
            " schema=" & state.schemaKey

proc previewClassNames*(html: string): seq[string] =
  ## Current compiled preview classes share the native/JS HTML tokenizer.
  htmlClassNames(html)

const AgentContextNominalChars* = 3500

proc boundAgentPromptContext*(context: AgentPromptContext;
    maxChars = AgentContextNominalChars; preserveTailwind = 0): AgentPromptContext =
  ## Editor policy, independent of any provider's cumulative quota. Keep whole
  ## structured records and every field. User constraints, pending edits and
  ## diffs remain exact: an oversized required snapshot must be rejected by the
  ## backend without admission, rather than acknowledged after data loss.
  result = context
  # Rebinding uses the current inventory/relevance arguments, not stale policy
  # declarations from an earlier snapshot. Ordinary availability prose remains.
  result.contextAvailability = result.contextAvailability.filterIt(
    not it.startsWith("availableTailwindClasses: required minimum"))
  let classMinimum = compiledClassMinimum(context.availableTailwindClasses.len, preserveTailwind)
  if classMinimum > 128:
    let marker = compiledClassMinimumMarker(classMinimum)
    if marker notin result.contextAvailability: result.contextAvailability.add marker
  proc boundedText(text: string; limit: int): string =
    let count = runeLen(text)
    if count <= limit: return text
    result = runeSubStr(text, 0, limit div 2) &
      "\n[truncated " & $count & " Unicode characters by editor context budget]\n" &
      runeSubStr(text, count - limit div 2, limit div 2)
  # Retain the current edited/selected ownership records before generic schema
  # inventory, and one actionable diagnostic per source/category. Bounded
  # context must not hide the very edit or diagnostic the user is discussing.
  var schemaPriority, mapPriority, treePriority: int
  var schemaFirst, schemaRest: seq[AgentDesignSystemSchemaEntry]
  for entry in result.designSystemSchema:
    let relevant = result.pendingSourceEdits.anyIt(it.schemaKey.len > 0 and it.schemaKey == entry.key) or
      result.accumulatedEdits.anyIt(it.property == entry.property and (it.file.len == 0 or it.file == entry.file)) or
      result.selectedSchemaNodes.anyIt(it.key == entry.key)
    if relevant: schemaFirst.add entry
    else: schemaRest.add entry
  schemaPriority = schemaFirst.len
  result.designSystemSchema = schemaFirst & schemaRest
  var mapFirst, mapRest: seq[AgentSourceMapEntry]
  for entry in result.sourceMap:
    if result.accumulatedEdits.anyIt(it.property == entry.property) or
        result.pendingSourceEdits.anyIt(it.schemaKey.len > 0 and it.schemaKey == entry.schemaKey):
      mapFirst.add entry
    else: mapRest.add entry
  mapPriority = mapFirst.len
  result.sourceMap = mapFirst & mapRest
  # A lone root conveys no current hierarchy. Keep small published trees and
  # selected/edited descendants with their actual ancestor chain. Preserve
  # source order within each part; rows retain their real IDs/depth/properties.
  var treeIds: seq[string]
  for i, row in result.renderedComponentTree:
    let relevant = i < 8 or row.selected or
      (result.selectedElement.id.len > 0 and row.id == result.selectedElement.id) or
      row.id in result.selectedElement.ancestorIds or
      result.pendingSourceEdits.anyIt(it.schemaKey.len > 0 and it.schemaKey == row.schemaKey) or
      result.accumulatedEdits.anyIt(it.file.len > 0 and it.file == row.sourceFile and it.line == row.sourceLine)
    if relevant and row.id notin treeIds: treeIds.add row.id
  var addedAncestor = true
  while addedAncestor:
    addedAncestor = false
    for row in result.renderedComponentTree:
      if row.id in treeIds and row.parentId.len > 0 and row.parentId notin treeIds:
        treeIds.add row.parentId
        addedAncestor = true
  var treeFirst, treeRest: seq[ElementLayerRow]
  for row in result.renderedComponentTree:
    if row.id in treeIds: treeFirst.add row
    else: treeRest.add row
  treePriority = treeFirst.len
  result.renderedComponentTree = treeFirst & treeRest
  for id in treeIds:
    if not result.renderedComponentTree.anyIt(it.id == id):
      result.contextAvailability.add "renderedComponentTree: a required ancestor is unavailable in the published tree"
      break
  var diagnosticGroups: seq[string]
  var diagnosticFirst, diagnosticRest: seq[AgentDiagnosticSnapshot]
  for entry in result.diagnostics:
    let group = entry.source & ":" & entry.category
    if group notin diagnosticGroups:
      diagnosticGroups.add group
      diagnosticFirst.add entry
    else: diagnosticRest.add entry
  result.diagnostics = diagnosticFirst & diagnosticRest
  proc minimumRecords(field: string): int =
    case field
    of "designSystemSchema": max(1, schemaPriority)
    of "sourceMap": max(1, mapPriority)
    of "diagnostics": max(1, diagnosticGroups.len)
    of "selectedSchemaNodes": max(1, context.selectedSchemaNodes.len)
    of "renderedComponentTree": max(1, treePriority)
    of "availableTailwindClasses": classMinimum
    else: 1
  var diagnostics: seq[AgentDiagnosticSnapshot]
  for diagnostic in result.diagnostics:
    var entry = diagnostic
    entry.message = boundedText(entry.message, 512)
    if entry.message != diagnostic.message:
      let marker = "diagnostics.message: within-record Unicode text truncated; location/severity/category preserved"
      if marker notin result.contextAvailability: result.contextAvailability.add marker
    diagnostics.add entry
  result.diagnostics = diagnostics
  var snapshots: seq[string]
  for snapshot in result.domSnapshots:
    let bounded = boundedText(snapshot, 1024)
    if bounded != snapshot:
      let marker = "domSnapshots: within-record Unicode text truncated; partial HTML context, use capture-preview for full mounted document"
      if marker notin result.contextAvailability: result.contextAvailability.add marker
    snapshots.add bounded
  result.domSnapshots = snapshots
  template cap(field: untyped; budget: int) =
    block:
      let before = result.field.len
      while result.field.len > minimumRecords(astToStr(field)) and runeLen($(%result.field)) > budget:
        result.field = result.field[0 ..< result.field.len - 1]
      if result.field.len != before:
        result.contextAvailability.add astToStr(field) & ": truncated to " &
          $result.field.len & " of " & $before & " complete records (editor context budget)"
  cap(diagnostics, 1024)
  cap(designSystemSchema, 2048)
  cap(selectedSchemaNodes, 2048)
  cap(componentVariantContext, 1024)
  cap(renderedComponentTree, 2048)
  cap(themeTokens, 2048)
  cap(sourceMap, 1024)
  cap(reviewAnnotations, 2048)
  cap(domSnapshots, 2048)
  cap(screenshotRefs, 1024)
  cap(tokenContext, 1024)
  cap(availableTailwindClasses, 2048)
  # Reduce remaining optional arrays fairly while keeping at least one complete
  # record per populated field. Protected user/edit data is never consumed here.
  var changed = true
  while runeLen($(%result)) > maxChars and changed:
    changed = false
    template trim(field: untyped) =
      if runeLen($(%result)) > maxChars and result.field.len > minimumRecords(astToStr(field)):
        let before = result.field.len
        result.field = result.field[0 ..< before - 1]
        let marker = astToStr(field) & ": bounded further by total editor context budget"
        if marker notin result.contextAvailability: result.contextAvailability.add marker
        changed = true
    trim(diagnostics)
    trim(designSystemSchema)
    trim(componentVariantContext)
    trim(renderedComponentTree)
    trim(themeTokens)
    trim(sourceMap)
    trim(reviewAnnotations)
    trim(domSnapshots)
    trim(screenshotRefs)
    trim(tokenContext)
    trim(availableTailwindClasses)
    trim(selectedSchemaNodes)
  if runeLen($(%result)) > maxChars:
    let protected = %* {"selectedStory": result.selectedStory, "selectedElement": result.selectedElement,
      "accumulatedEdits": result.accumulatedEdits, "pendingSourceEdits": result.pendingSourceEdits,
      "designSystemConstraints": result.designSystemConstraints, "currentFileDiffs": result.currentFileDiffs}
    if runeLen($protected) > maxChars:
      result.contextAvailability.add "required context exceeds nominal editor budget; exact user constraints, edits and diffs retained for truthful backend admission"
    else:
      result.contextAvailability.add "optional context identities or complete records exceed nominal editor budget; preserved rather than corrupted, backend quota may reject this snapshot"

proc buildAgentPromptContext*(editor: EditorVM): AgentPromptContext =
  let schemaEntries = designSystemSchemaSnapshot(editor.designSystemSchema.val) &
    schemaSnapshot(editor.workspaceEditAdapter) &
    componentVariantSchemaSnapshot(editor.variants.variants.val)
  var annotations = editor.review.annotations.val.openPromptAnnotations()
  var screenshotRefs: seq[string] = @[]
  var domSnapshots: seq[string] = @[]
  for annotation in annotations:
    if editor.chat.promptIncludesScreenshots.val and annotation.screenshotRef.len > 0:
      screenshotRefs.add annotation.screenshotRef
    if editor.chat.promptIncludesDomSnapshots.val and annotation.domSnapshot.len > 0:
      domSnapshots.add annotation.domSnapshot
  result = AgentPromptContext(
    selectedStory: editor.selectedStory.val,
    selectedElement: editor.inspector.selectedElement.val,
    accumulatedEdits: editor.chat.accumulatedEdits.val,
    pendingSourceEdits: editor.inspector.pendingSourceEdits.val,
    sourceMap: sourceMapEntries(editor, editor.inspector.selectedElement.val,
      editor.inspector.pendingSourceEdits.val),
    designSystemSchema: schemaEntries,
    reviewAnnotations: annotations,
    screenshotRefs: screenshotRefs,
    domSnapshots: domSnapshots,
    designSystemConstraints: editor.chat.designSystemConstraints.val,
    diagnostics:
      propertyDiagnosticSnapshot(editor.inspector.editDiagnostics.val) &
      workspaceDiagnosticSnapshot(editor.workspaceEditDiagnostics.val) &
      reviewDiagnosticSnapshot(editor.review.violations.val) &
      vectorDiagnosticSnapshot(editor.vectorEditor.diagnostics.val) &
      foundationDiagnosticSnapshot(editor.foundations.diagnostics.val) &
      variantDiagnosticSnapshot(editor.variants.diagnostics.val) &
      stateCoverageDiagnosticSnapshot(editor.variants.stateDiagnostics.val),
    currentFileDiffs:
      sourcePreviewDiffs(editor.inspector.sourcePreviews.val) &
      workspacePatchDiffs(editor.workspaceEditPatches.val),
    platform: editor.platform.val,
    backend: editor.chat.backend.val)
  # The published inspector rows describe the current mounted document. Empty
  # data is reported honestly instead of substituting the selected schema.
  result.renderedComponentTree = editor.inspector.layers.val
  if result.renderedComponentTree.len == 0:
    result.contextAvailability.add "renderedComponentTree: unavailable (preview not published)"
  for name in tailwindStyles.keys:
    result.availableTailwindClasses.add name
  result.availableTailwindClasses.sort()
  result.tailwindClassTotal = result.availableTailwindClasses.len
  var usedClasses: seq[string]
  let previewHtml = editor.preview.current.val.documentHtml
  var relevantClasses = previewClassNames(previewHtml)
  for prop in editor.inspector.selectedElement.val.properties:
    let name = prop.originDetail.classNameFromOriginDetail()
    if name.len > 0: relevantClasses.add name
    if prop.name in ["class", "className"]: relevantClasses.add prop.value.splitWhitespace()
  for edit in editor.inspector.pendingSourceEdits.val:
    let name = edit.originDetail.classNameFromOriginDetail()
    if name.len > 0: relevantClasses.add name
    if edit.property in ["class", "className"]:
      relevantClasses.add edit.oldValue.splitWhitespace()
      relevantClasses.add edit.newValue.splitWhitespace()
  for name in relevantClasses:
    if name in result.availableTailwindClasses and name notin usedClasses: usedClasses.add name
  var remainingClasses: seq[string]
  for name in result.availableTailwindClasses:
    if name notin usedClasses: remainingClasses.add name
  result.availableTailwindClasses = usedClasses & remainingClasses
  if result.tailwindClassTotal == 0:
    result.contextAvailability.add "availableTailwindClasses: unavailable (no compiled tailwind-styles.json)"
  elif result.tailwindClassTotal > max(512, usedClasses.len):
    result.availableTailwindClasses.setLen(max(512, usedClasses.len))
    result.contextAvailability.add "availableTailwindClasses: truncated to " &
      $result.availableTailwindClasses.len & " current-preview/selected/edited-prioritized compiled classes"
  result.captureActiveThemeContext()
  result.themeTokens = editor.foundations.tokens.val
  if result.themeTokens.len == 0:
    result.contextAvailability.add "themeTokens: unavailable (project has published no foundation tokens)"
  elif result.themeTokens.len > 512:
    result.themeTokens.setLen(512)
    result.contextAvailability.add "themeTokens: truncated to 512 project tokens"
  result.selectedSchemaNodes = result.selectedSchemaSnapshot()
  result.tokenContext = tokenContext(result.selectedElement, schemaEntries)
  result.componentVariantContext = componentVariantContext(
    editor.variants.variants.val, result.selectedStory, result.selectedElement)
  result = boundAgentPromptContext(result, preserveTailwind = usedClasses.len)

proc addUserMessage*(chat: AgentChatVM; text: string) =
  chat.placeholdersDismissed.val = true
  chat.activity.update proc(previous: ActivityTimeline): ActivityTimeline =
    result = previous
    result.beginTurn(text)
  chat.messages.update proc(prev: seq[ChatMessage]): seq[ChatMessage] =
    result = prev
    result.add ChatMessage(kind: cmkUser, text: text, timestamp: 0.0)
  chat.inputText.val = ""

proc addAgentResponse*(chat: AgentChatVM; text: string; recordActivity = true) =
  if recordActivity:
    chat.activity.update proc(previous: ActivityTimeline): ActivityTimeline =
      result = previous
      result.appendAssistant(text)
  chat.messages.update proc(prev: seq[ChatMessage]): seq[ChatMessage] =
    result = prev
    result.add ChatMessage(kind: cmkAgent, text: text, timestamp: 0.0)

proc settleAgentReply*(chat: AgentChatVM;
    terminal = aekCompleted) =
  ## A synchronous adapter return or the transport's terminal frame ends
  ## prose streaming. Reuse the shared reducer, and avoid a second terminal
  ## entry when the provider already supplied the same completion.
  var streaming = false
  let timeline = chat.activity.val
  for entry in timeline.entries:
    if entry.turn == timeline.turn and entry.status == "streaming" and
        (entry.role == arAssistant or entry.kind == aekThoughtChunk):
      streaming = true
      break
  if streaming:
    chat.activity.update proc(previous: ActivityTimeline): ActivityTimeline =
      result = previous
      discard result.reduce(AgentEvent(kind: terminal))

proc recordEdit*(chat: AgentChatVM; edit: EditRecord) =
  chat.accumulatedEdits.update proc(prev: seq[EditRecord]): seq[EditRecord] =
    result = prev
    result.add edit

proc clearAccumulatedEdits*(chat: AgentChatVM) =
  chat.accumulatedEdits.val = @[]

proc configureAgentPromptContext*(chat: AgentChatVM; includeScreenshots = false;
    includeDomSnapshots = false; constraints: seq[string] = @[]) =
  chat.promptIncludesScreenshots.val = includeScreenshots
  chat.promptIncludesDomSnapshots.val = includeDomSnapshots
  if constraints.len > 0:
    chat.designSystemConstraints.val = constraints

proc configureAgentAdapters*(chat: AgentChatVM;
    promptAdapter: AgentPromptAdapter = nil;
    cancelAdapter: AgentCancelAdapter = nil;
    backend = absUnconfigured) =
  chat.promptAdapter = promptAdapter
  chat.cancelAdapter = cancelAdapter
  chat.backend.val = backend

proc addReviewAnnotation*(editor: EditorVM; text: string;
    selector = ""; ancestry = ""; domSnapshot = ""; screenshotRef = "";
    severity = rasInfo; suggestedScope = pesLocal; source = "user"): string {.
    discardable.} =
  let trimmed = text.strip()
  if trimmed.len == 0:
    return ""
  let element = editor.inspector.selectedElement.val
  var annotation = ReviewAnnotation(
    id: reviewAnnotationId(editor.review.annotations.val.len),
    text: trimmed,
    selectedElement: element,
    elementId: element.fallbackElementId(),
    elementSourceKey: element.sourceKey,
    domPath: element.domPath,
    selector: selector,
    ancestry: ancestry,
    screenshotRef: screenshotRef,
    domSnapshot: domSnapshot,
    viewport: ReviewViewportContext(
      platform: editor.platform.val,
      viewport: editor.viewport.val,
      width: previewViewportWidth(editor.viewport.val),
      height: previewViewportHeight(editor.viewport.val),
      zoom: 1.0),
    ownership: ownershipContext(editor.designSystemSchema.val, element),
    source: source,
    severity: severity,
    suggestedScope: suggestedScope,
    sourceScopeChoices:
      if element.properties.len > 0: editor.sourceScopeChoices(element.properties[0])
      else: @[],
    includedInPrompt: true,
    state: ransOpen)
  if annotation.elementId.len == 0:
    annotation.elementId = selector
  if annotation.elementSourceKey.len == 0:
    annotation.elementSourceKey = annotation.ownership.schemaKey
  editor.review.annotations.update proc(prev: seq[ReviewAnnotation]): seq[
      ReviewAnnotation] =
    result = prev
    result.add annotation
  annotation.id

proc setReviewAnnotationPromptIncluded*(review: ReviewResultsVM; id: string;
    included: bool): bool {.discardable.} =
  var found = false
  review.annotations.update proc(prev: seq[ReviewAnnotation]): seq[
      ReviewAnnotation] =
    result = prev
    for annotation in result.mitems:
      if annotation.id == id:
        annotation.includedInPrompt = included
        found = true
  found

proc setReviewAnnotationState*(review: ReviewResultsVM; id: string;
    state: ReviewAnnotationState): bool {.discardable.} =
  var found = false
  review.annotations.update proc(prev: seq[ReviewAnnotation]): seq[
      ReviewAnnotation] =
    result = prev
    for annotation in result.mitems:
      if annotation.id == id:
        annotation.state = state
        found = true
  found

proc resolveReviewAnnotation*(review: ReviewResultsVM; id: string): bool {.
    discardable.} =
  review.setReviewAnnotationState(id, ransResolved)

proc dismissReviewAnnotation*(review: ReviewResultsVM; id: string): bool {.
    discardable.} =
  review.setReviewAnnotationState(id, ransDismissed)

proc addReviewAnnotationAtAnchor*(editor: EditorVM; anchorX, anchorY: float;
    selector = ""; ancestry = ""; text = ""; source = "user"): string {.
    discardable.} =
  ## Phase K — Notion-style click-to-place anchor.  Drops a new
  ## ``ReviewAnnotation`` at the supplied preview-canvas-relative
  ## coordinates and returns the fresh annotation's id so the caller
  ## can immediately open the thread popover for it.  The annotation
  ## starts in ``ransOpen`` state with an empty ``text`` so the first
  ## reply submitted through :proc:`addCommentToAnnotation` becomes
  ## the canonical first comment of the thread.
  let element = editor.inspector.selectedElement.val
  var annotation = ReviewAnnotation(
    id: reviewAnnotationId(editor.review.annotations.val.len),
    text: text,
    selectedElement: element,
    elementId: element.fallbackElementId(),
    elementSourceKey: element.sourceKey,
    domPath: element.domPath,
    selector: selector,
    ancestry: ancestry,
    viewport: ReviewViewportContext(
      platform: editor.platform.val,
      viewport: editor.viewport.val,
      width: previewViewportWidth(editor.viewport.val),
      height: previewViewportHeight(editor.viewport.val),
      zoom: 1.0),
    ownership: ownershipContext(editor.designSystemSchema.val, element),
    source: source,
    severity: rasInfo,
    suggestedScope: pesLocal,
    sourceScopeChoices:
      if element.properties.len > 0: editor.sourceScopeChoices(element.properties[0])
      else: @[],
    includedInPrompt: true,
    state: ransOpen,
    anchorX: anchorX,
    anchorY: anchorY,
    comments: @[])
  if annotation.elementId.len == 0:
    annotation.elementId = selector
  if annotation.elementSourceKey.len == 0:
    annotation.elementSourceKey = annotation.ownership.schemaKey
  editor.review.annotations.update proc(prev: seq[ReviewAnnotation]): seq[
      ReviewAnnotation] =
    result = prev
    result.add annotation
  annotation.id

proc addCommentToAnnotation*(review: ReviewResultsVM; id, text: string;
    author = "user"; timestamp = 0.0): bool {.discardable.} =
  ## Phase K — append a reply to a comment-thread annotation.  When
  ## the annotation's primary ``text`` slot is empty (i.e. this is
  ## the first comment authored after :proc:`addReviewAnnotationAtAnchor`
  ## opened the thread) the new text becomes the canonical first
  ## comment; subsequent calls push into ``comments``.  Returns true
  ## when the annotation was found.
  let trimmed = text.strip()
  if trimmed.len == 0:
    return false
  var found = false
  review.annotations.update proc(prev: seq[ReviewAnnotation]): seq[
      ReviewAnnotation] =
    result = prev
    for annotation in result.mitems:
      if annotation.id == id:
        if annotation.text.len == 0:
          annotation.text = trimmed
        else:
          annotation.comments.add ReviewComment(
            author: author, text: trimmed, timestamp: timestamp)
        found = true
  found

proc addAgentEditProposal*(chat: AgentChatVM; proposal: AgentEditProposal): string =
  var next = proposal
  # Staged now: the editor records what the source holds for each plan as
  # the agent proposes it (`proposalStaging`), for the write to tell a
  # change someone else made before the proposal was accepted.
  # A plan that contradicts the source as it arrives was proposed against
  # another source: the proposal needs a rebase, and says why.
  if chat.proposalStaging != nil:
    for plan in next.sourceEdits.mitems:
      let contradiction = chat.proposalStaging(plan)
      if contradiction.len > 0:
        next.validity = aepvNeedsRebase
        next.validityDiagnostics.add AgentDiagnosticSnapshot(
          source: "proposal", severity: "warning",
          category: "stale-priority", message: contradiction,
          file: plan.file, line: plan.line, property: plan.property)
  if next.id.len == 0:
    next.id = agentProposalId(chat.proposedEdits.val.len)
  if next.status notin {aepsAccepted, aepsPartiallyAccepted, aepsRejected,
      aepsReverted, aepsFailed}:
    next.status = aepsProposed
  if next.validity notin {aepvNeedsRebase, aepvStale}:
    next.validity = aepvCurrent
  if next.basePendingEditCount == 0:
    next.basePendingEditCount = chat.accumulatedEdits.val.len
  if next.targetScopes.len == 0:
    for plan in next.sourceEdits:
      if plan.scope notin next.targetScopes:
        next.targetScopes.add plan.scope
  if next.affectedStories.len == 0 and next.impact.affectedStories.len > 0:
    next.affectedStories = next.impact.affectedStories
  if next.impact.summary.len == 0:
    next.impact.summary = next.summary
  if next.tests.len == 0:
    next.tests = @["source adapter review", "affected story compile/reload"]
  for plan in next.sourceEdits:
    if plan.scope == pesUnspecified:
      next.validity = aepvNeedsRebase
      next.validityDiagnostics.add AgentDiagnosticSnapshot(
        source: "proposal",
        severity: "warning",
        category: "missing-source-scope",
        message: "Agent proposal must target an explicit manual-edit source ownership scope.",
        file: plan.file,
        line: plan.line,
        property: plan.property)
  if next.selectedEditIndexes.len == 0:
    for i in 0 ..< next.sourceEdits.len:
      next.selectedEditIndexes.add i
  chat.proposedEdits.update proc(prev: seq[AgentEditProposal]): seq[
      AgentEditProposal] =
    result = prev
    result.add next
  next.id

proc addAgentPermissionRequest*(chat: AgentChatVM;
    request: AgentPermissionRequest): string =
  var next = request
  if next.id.len == 0:
    next.id = "agent-permission-" & $(chat.permissionRequests.val.len + 1)
  if next.status notin {apsGranted, apsDenied, apsCancelled}:
    next.status = apsPending
  chat.permissionRequests.update proc(prev: seq[AgentPermissionRequest]): seq[
      AgentPermissionRequest] =
    result = prev
    result.add next
  next.id

proc setAgentPermissionStatus*(chat: AgentChatVM; id: string;
    status: AgentPermissionStatus): bool {.discardable.} =
  var found = false
  chat.permissionRequests.update proc(prev: seq[AgentPermissionRequest]): seq[
      AgentPermissionRequest] =
    result = prev
    for request in result.mitems:
      if request.id == id:
        request.status = status
        found = true
  found

proc setAgentProposalStatus(chat: AgentChatVM; id: string;
    status: AgentEditProposalStatus; patches: seq[WorkspaceFilePatch] = @[]): bool =
  var found = false
  chat.proposedEdits.update proc(prev: seq[AgentEditProposal]): seq[
      AgentEditProposal] =
    result = prev
    for proposal in result.mitems:
      if proposal.id == id:
        proposal.status = status
        if patches.len > 0:
          proposal.appliedPatches = patches
        found = true
  found

func ownProposalPatches(patches: seq[WorkspaceFilePatch]): seq[WorkspaceFilePatch] =
  ## The patches of a write that a proposal's own plans made. The write also
  ## carries whatever the inspector had pending (plans owned by a history
  ## entry); those are undone through that history, not by the proposal's
  ## Revert.
  for patch in patches:
    if patch.plan.historyId <= 0: result.add patch

proc setAgentProposalRefusal(chat: AgentChatVM; id, refusal: string) =
  chat.proposedEdits.update proc(prev: seq[AgentEditProposal]): seq[
      AgentEditProposal] =
    result = prev
    for proposal in result.mitems:
      if proposal.id == id:
        proposal.refusal = refusal

proc proposalRevertRefusal(editor: EditorVM; plans: seq[SourceEditPlan]): string =
  ## Why reverting is refused at the act, or "": the workspace is writable,
  ## and each restoration can still find the lines the acceptance wrote
  ## (`restoreSourceWrite`, the check an undo of a written edit makes).
  if not editor.workspacePermissions.val.writeSource:
    return "This project is view-only, so changes cannot be saved."
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.readFile.isNil or editor.hasAsyncSourceProject:
    return
  for plan in plans:
    if not plan.restoreWrite.recorded: continue
    let read = adapter.readFile(plan.restoreWrite.file)
    if not read.ok: continue
    let restored = restoreSourceWrite(read.content, plan.restoreWrite, "Revert")
    if not restored.ok: return restored.message

proc rejectAgentProposedEdit*(editor: EditorVM; id: string): bool {.discardable.} =
  editor.chat.setAgentProposalStatus(id, aepsRejected)

func sameCssPropertyName(a, b: string): bool =
  ## Whether ``a`` and ``b`` name the same CSS property: ASCII
  ## case-insensitively, except custom properties (`--name`), which are
  ## case-sensitive (CSS Variables 1 §2).
  if a.startsWith("--") or b.startsWith("--"): a == b
  else: a.toLowerAscii() == b.toLowerAscii()

proc proposalRowInfo(editor: EditorVM; plan: SourceEditPlan): PropertyInfo =
  ## The property record a typed edit of what ``plan`` writes is judged
  ## with: the inspector's own row when the selected element shows the
  ## declaration the plan targets (same property, same schema key), so the
  ## row's origin, token, sharing and direct-style statements apply exactly
  ## as they do to a typed value. A proposal is accepted from the chat,
  ## whatever the inspector selects, so there may be no such row; then the
  ## record is built from what the plan itself states: its file and line,
  ## its token, and whether the declaration it writes is shared
  ## (`sharedCount`, which `display: contents` is refused for). That is a
  ## fact of where the plan writes, not of the scope it names
  ## (`planWritesShared`), so it is also added to a row that does not state
  ## it: a row read off the preview counts no other users of its value.
  ## What only a row knows -- that its value came from a theme token
  ## (token drift), or from a `setStyle` call the source map does not open --
  ## is then not stated; a plan into a source-map or token entry is a rule
  ## or token declaration, never a `setStyle` call.
  ##
  ## The row's property name is matched as CSS matches property names:
  ## ASCII case-insensitively (CSS 2.1 §4.1.3: all CSS syntax is
  ## case-insensitive within the ASCII range, and property names are
  ## identifiers), except a custom property (`--name`), whose name is
  ## case-sensitive (CSS Variables 1 §2). The schema key must match
  ## too: the same property of another owner is another declaration, with
  ## other statements.
  result = PropertyInfo(name: plan.property, directStyleAllowed: true,
    sourceFile: plan.file, sourceLine: plan.line, schemaKey: plan.schemaKey,
    tokenName: plan.tokenName)
  for prop in editor.inspector.selectedElement.val.properties:
    if prop.name.sameCssPropertyName(plan.property) and
        plan.schemaKey.len > 0 and prop.schemaKey == plan.schemaKey:
      result = prop
      break
  if result.sharedCount == 0 and editor.planWritesShared(plan):
    result.sharedCount = 1

const EmptyProposalValueReason = "A value cannot be empty: typed into its " &
  "row, an empty value is a Reset, which removes the declaration, and a " &
  "proposal states that as a removal."

proc proposalValueRefusal(editor: EditorVM; plan: SourceEditPlan): string =
  ## Why the value ``plan`` would write is refused, or "": the validation a
  ## typed edit of the same declaration passes (editor spec "Planned
  ## interaction parity": every exposed editable property uses the same
  ## validation; a value that is not valid for its property is rejected
  ## without changing source).
  ##
  ## A plan the project writes into a CSS declaration -- a source-map entry
  ## or a token's declaration -- is judged as its row judges a typed value
  ## (`preparePropertyEdit`): the ViewModel-source boundary, token drift, the
  ## property's grammar (`validateCssPropertyValue`) and, for a design token
  ## spelling (`token(key)`, `$key`), whether the project defines the token
  ## (`unknownDesignTokenDiagnostics`), with the row's own property record
  ## where there is one (`proposalRowInfo`). A Foundations token edit is
  ## judged as the Foundations page judges it, and only so
  ## (`validateFoundationTokenEdit`): what the page accepts, the proposal
  ## may write. The value is judged exactly as the proposal carries it,
  ## since it is written as it is: a typed edit's arithmetic is evaluated
  ## before it is planned, never after.
  ##
  ## An empty value is refused for a value write: typed into a row it is a
  ## Reset, which plans a removal (`cspPropertyRemoval`) rather than a
  ## declaration with nothing after its colon, and the Foundations page
  ## refuses a blank token value.
  ##
  ## A removal writes no value; a plan the schema does not represent is
  ## refused by admission (`sourcePlanAdmissionRefusal`); and a plan into
  ## anything but a CSS declaration (a vector symbol, a story fixture, a
  ## component property) has no CSS value to judge.
  if plan.planKind == cspPropertyRemoval or plan.restoreWrite.recorded:
    return
  let resolved = editor.workspaceEditAdapter.resolveWorkspaceSchema(plan)
  if not resolved.ok or resolved.entry.kind notin {wskSourceMap, wskToken}:
    return
  let value = plan.newValue
  var named = plan.property
  var reasons: seq[string] = @[]
  var judged = false
  if plan.planKind == cspTokenUpdate and plan.tokenName.len > 0:
    for token in editor.foundations.tokens.val:
      if token.key.sameTokenKey(plan.tokenName):
        judged = true
        named = "the " & token.key & " token"
        for diagnostic in editor.validateFoundationTokenEdit(token, value):
          reasons.add diagnostic.message
        break
  if not judged:
    if value.strip().len == 0:
      reasons.add EmptyProposalValueReason
    else:
      let prop = editor.proposalRowInfo(plan)
      let request = PropertyEditRequest(property: plan.property,
        newValue: value, kind: pekCss, scope: plan.scope, origin: peoAgent)
      if plan.file.isViewModelSource:
        reasons.add "CSS and layout edits cannot be applied from " &
          "ViewModel-owned source."
      if prop.isTokenDrift(value) and not
          (prop.nativeSourceToken and plan.scope == pesShared):
        reasons.add "Theme-token properties must stay on token values " &
          "instead of literal colors."
      let normalized = parseCssPropertyValue(prop.name, value)
      for diagnostic in prop.validateCssPropertyValue(request, normalized):
        reasons.add diagnostic.message
      for diagnostic in unknownDesignTokenDiagnostics(
          editor.inspector.designSystemSchema.val,
          editor.inspector.availableVariables.val, prop, normalized):
        reasons.add diagnostic.message
  # Refused on any reason, even one that says nothing: the first is shown.
  if reasons.len > 0:
    result = "The proposed value of " & named & ", `" & value.strip() &
      "`, is refused: " & reasons[0]

proc proposalConflictReason(editor: EditorVM; adapter: WorkspaceEditAdapter;
    drafts: seq[WorkspaceFileDraft]; plan: SourceEditPlan): string =
  ## Why a proposal's ``plan`` cannot be written once its expected value is
  ## gone from the file: the writer's own refusal, asked of the draft the
  ## acceptance would write into, or -- from a writer that would not refuse
  ## it -- what the editor found. Nothing is written.
  let resolved = adapter.resolveWorkspaceSchema(plan)
  if resolved.ok:
    let file =
      if resolved.entryOwnsFile or plan.file.len == 0: resolved.entry.file
      else: plan.file
    let at = drafts.draftIndex(file)
    if at >= 0:
      let asked = adapter.patchFile(plan, drafts[at].currentContent,
        resolved.entry)
      if not asked.ok and asked.diagnostics.len > 0 and
          asked.diagnostics[0].message.len > 0:
        return asked.diagnostics[0].message
  plan.file & " no longer holds the " & plan.property & " value `" &
    plan.expectedOldValue & "` this proposal was made against; re-run the " &
    "proposal against the source as it is now."

proc proposalWriteRefusal(editor: EditorVM; plans: seq[SourceEditPlan]): string =
  ## Why the write an acceptance of ``plans`` makes would refuse one of
  ## them, or "": the journal the acceptance leaves -- the pending edits,
  ## then each plan journaled as the acceptance journals it
  ## (`journalSourceEdit`: a plan replaces a pending one for the same slot)
  ## -- drafted in memory, in order, with the write's own per-plan step
  ## (`draftWorkspacePlan`), as a removal's commit drafts it
  ## (`removalWriteRefusal`). Nothing is written.
  ##
  ## Then the project's review of the drafted patches
  ## (`WorkspaceEditAdapter.review`), as the write asks it.
  ##
  ## The acceptance writes at once, so what the draft finds is already true
  ## at the act: a declaration whose value or `!important` changed after the
  ## proposal arrived (`SourceEditPlan.expectedPriority`), one the writer
  ## can no longer find. Editor spec "Saving": a refusal the editor can know
  ## at the act is made at the act, so the proposal's plans never reach the
  ## journal, where a refused plan would stay pending and fail every later
  ## write of the user's own edits. A pending edit that cannot be written is
  ## not the proposal's: it is reported by the write, as before.
  if plans.len == 0 or editor.hasAsyncSourceProject:
    return
  let adapter = editor.workspaceEditAdapter
  if adapter.isNil or adapter.patchFile.isNil or adapter.readFile.isNil:
    return
  let pending = editor.inspector.pendingSourceEdits.val
  var journal = pending
  for plan in plans:
    journal = journal.journaledPlans(plan, replaceExisting = true).plans
  # The pending edits that stay come first, in order; the proposal's after.
  var kept = 0
  for existing in pending:
    if not plans.anyIt(it.replacesJournaledPlan(existing)): inc kept
  var drafts: seq[WorkspaceFileDraft] = @[]
  var patches: seq[WorkspaceFilePatch] = @[]
  for i, step in journal:
    let drafted = adapter.draftWorkspacePlan(drafts,
      editor.stampedForWrite(step))
    if drafted.ok:
      patches.add drafted.patch
      continue
    if i < kept: return
    if drafted.diagnostics.len == 0:
      return "The " & step.property & " edit cannot be written."
    if not drafted.staleValue:
      return drafted.diagnostics[0].message
    # The write's coarse check, which speaks of a pending edit and of
    # reloading: nothing of the proposal is pending. The writer's own
    # reason says what the file holds instead ("declares X, not Y"), as a
    # priority refusal does.
    return editor.proposalConflictReason(adapter, drafts,
      editor.stampedForWrite(step))
  # And the project's review, which the write runs over these same drafted
  # patches before writing anything (`applyWorkspaceFileEdits`): a pure
  # question of the patches, so known at the act. A review that rejects the
  # pending edits without the proposal is not the proposal's to answer; the
  # write reports it, as before.
  if adapter.review == nil: return
  let review = adapter.review(patches)
  if review.ok: return
  var alone: seq[WorkspaceFilePatch] = @[]
  var pendingDrafts: seq[WorkspaceFileDraft] = @[]
  for step in pending:
    let drafted = adapter.draftWorkspacePlan(pendingDrafts,
      editor.stampedForWrite(step))
    if not drafted.ok: return
    alone.add drafted.patch
  if alone.len > 0 and not adapter.review(alone).ok: return
  for diagnostic in review.diagnostics:
    if diagnostic.message.len > 0: return diagnostic.message
  "The project's review rejected this proposal's edit."

proc proposalJournalRefusal(editor: EditorVM; plans: seq[SourceEditPlan]): string =
  ## Why the write would refuse the journal an acceptance of ``plans``
  ## leaves before drafting any of it, or "": the questions
  ## `applyWorkspaceFileEdits` asks of the whole journal, for the plans the
  ## acceptance adds. Each is a fact of a plan or of the composition, known
  ## at the act (editor spec "Saving": a refusal the editor can know at the
  ## act is made at the act, so a refused change never reaches the journal).
  ## Asked only at the write, the plans were journaled first, the write
  ## failed, and they stayed pending, failing every later write of the
  ## user's own edits until Revert.
  ##
  ## * each plan has an explicit ownership scope and a stable owner key
  ##   (`sourceJournalOwnershipDiagnostics`), in the journal's own words;
  ## * there is an edit adapter that can read, patch and write
  ##   (`requireWorkspaceAdapter`). A catalog-only composition keeps
  ##   preview-only edits by design; a proposal is a write, which it cannot
  ##   make. (Write permission is asked first by `proposalAcceptRefusal`.)
  for plan in plans:
    let ownership = sourceJournalOwnershipDiagnostics(@[plan])
    if ownership.len > 0: return ownership[0].message
  if not editor.hasAsyncSourceProject:
    let adapter = editor.requireWorkspaceAdapter()
    if not adapter.ok and adapter.diagnostics.len > 0:
      return adapter.diagnostics[0].message

proc proposalAcceptRefusal(editor: EditorVM; plans: seq[SourceEditPlan]): string =
  ## Why accepting ``plans`` is refused at the act, or "" -- the questions an
  ## inspector commit or Reset of the same edit asks before anything moves
  ## (`sourcePlanCommitRefusal`), so an accepted proposal is a commit like
  ## any other (editor spec "Saving": "a commit" means every path that stages
  ## a source edit, and a refusal the editor can know at the act is made at
  ## the act):
  ##
  ## * the workspace is writable;
  ## * the journal it leaves has an owner for each plan and an adapter to
  ##   write it (`proposalJournalRefusal`);
  ## * each value passes the validation a typed edit of it passes
  ##   (`proposalValueRefusal`). The selected edits are accepted together
  ##   or not at all, as one commit is: an invalid value refuses the
  ##   acceptance, naming the property, and nothing is written. Deselecting
  ##   that edit accepts the others (`selectedEditIndexes`);
  ## * the project schema represents the plan, a responsive override goes to
  ##   a writer that writes one, and a removal goes to an entry that states
  ##   its writer can remove the declaration (`sourcePlanAdmissionRefusal`);
  ## * the writer's own statement against the edit (`writerEditRefusal`);
  ## * a removal finds exactly the one declaration it removes
  ##   (`removalWriteRefusal`);
  ## * the write the acceptance makes at once would write every plan
  ##   (`proposalWriteRefusal`): a value or `!important` that changed after
  ##   the proposal arrived is refused here, and nothing is journaled.
  ##
  ## Not asked: whether another rule decides the property for the selected
  ## element (`decidedElsewhereRefusal`). That question is about what one
  ## element renders, and a proposal is an edit of the source with no
  ## element: it is accepted from the chat, whatever the inspector selects.
  if not editor.workspacePermissions.val.writeSource:
    return "This project is view-only, so changes cannot be saved."
  # A native-inspector composition writes only through its native worker,
  # from the inspector's property fields (`stagedWriteRefusal`): a
  # proposal's plans would be journaled and could never be written -- the
  # write failed visibly and left them pending. Its other questions are the
  # worker's, as for its inspector commits; this one is known at the act.
  if editor.stagedWriteRefusal().len > 0:
    return "This project's native source writer changes source only " &
      "through the inspector's property fields; this proposal cannot be " &
      "written."
  # What the write refuses the whole journal for, known from the plans and
  # the composition alone (`proposalJournalRefusal`).
  result = editor.proposalJournalRefusal(plans)
  if result.len > 0: return
  for plan in plans:
    # The value first, as a typed edit is validated before it is planned.
    result = editor.proposalValueRefusal(plan)
    if result.len == 0: result = editor.sourcePlanAdmissionRefusal(plan)
    if result.len == 0: result = editor.writerEditRefusal(plan)
    if result.len == 0: result = editor.removalWriteRefusal(plan)
    if result.len > 0: return
  # And what the write itself would find, drafted now (`proposalWriteRefusal`).
  result = editor.proposalWriteRefusal(plans)

proc acceptAgentProposedEdit*(editor: EditorVM; id: string;
    editIndexes: seq[int] = @[]): WorkspaceEditResult {.discardable.} =
  var proposal = AgentEditProposal()
  var found = false
  for candidate in editor.chat.proposedEdits.val:
    if candidate.id == id:
      proposal = candidate
      found = true
      break
  if not found:
    return WorkspaceEditResult(ok: false, stage: wesFailed,
      diagnostics: @[workspaceDiagnostic(wedMissingSchema,
        "Agent edit proposal was not found.")])
  if proposal.validity in {aepvNeedsRebase, aepvStale}:
    # With the reason it needs one, when the editor found it (`proposalStaging`),
    # also on the proposal's card.
    var reason = "Agent edit proposal must be rebased or re-run before acceptance."
    if proposal.validityDiagnostics.len > 0:
      reason.add " " & proposal.validityDiagnostics[0].message
      editor.chat.setAgentProposalRefusal(id, reason)
    return WorkspaceEditResult(ok: false, stage: wesFailed,
      diagnostics: @[workspaceDiagnostic(wedSourceConflict, reason)])

  var selected: seq[int] =
    if editIndexes.len > 0: editIndexes else: proposal.selectedEditIndexes
  if selected.len == 0:
    for i in 0 ..< proposal.sourceEdits.len:
      selected.add i
  var accepted: seq[SourceEditPlan] = @[]
  for index in selected:
    if index >= 0 and index < proposal.sourceEdits.len:
      accepted.add proposal.sourceEdits[index]
  if accepted.len == 0:
    return WorkspaceEditResult(ok: false, stage: wesFailed,
      diagnostics: @[workspaceDiagnostic(wedMissingSchema,
        "Agent edit proposal does not contain selected source edits.")])

  # Asked before anything is journaled: a refusal leaves the journal, the
  # histories, the preview and the files as they were, and says why on the
  # proposal (`AgentEditProposal.refusal`).
  let refusal =
    if proposal.status in {aepsAccepted, aepsPartiallyAccepted}:
      "This proposal is already accepted."
    else: editor.proposalAcceptRefusal(accepted)
  editor.chat.setAgentProposalRefusal(id, refusal)
  if refusal.len > 0:
    return WorkspaceEditResult(ok: false, stage: editor.workspaceEditStage.val,
      diagnostics: @[workspaceDiagnostic(wedPatchFailed,
        refusal & " Nothing was changed.")])
  for plan in accepted:
    editor.inspector.journalSourceEdit(plan)
  editor.workspaceEditStage.val = wesDirty
  # Nothing has shown a proposal's edits in the preview, so the write that
  # carries them must rebuild the preview from the file -- even when the
  # same write carries an inspector edit that showed its own value
  # (`previewMissesPendingEdits`). Without it, a proposal accepted while such
  # an edit was pending was written and never shown, also after View then
  # Edit (the preview's document still predated both).
  editor.previewMissesPendingEdits.val = true
  result = editor.applyWorkspaceFileEdits()
  if result.ok:
    let status =
      if accepted.len == proposal.sourceEdits.len: aepsAccepted
      else: aepsPartiallyAccepted
    discard editor.chat.setAgentProposalStatus(id, status,
      result.patches.ownProposalPatches)
  else:
    discard editor.chat.setAgentProposalStatus(id, aepsFailed)

proc revertAgentProposedEdit*(editor: EditorVM; id: string): WorkspaceEditResult {.
    discardable.} =
  var proposal = AgentEditProposal()
  var found = false
  for candidate in editor.chat.proposedEdits.val:
    if candidate.id == id:
      proposal = candidate
      found = true
      break
  if not found:
    return WorkspaceEditResult(ok: false, stage: wesFailed,
      diagnostics: @[workspaceDiagnostic(wedMissingSchema,
        "Agent edit proposal was not found.")])
  if proposal.status notin {aepsAccepted, aepsPartiallyAccepted}:
    let reason = "Only an accepted proposal can be reverted."
    editor.chat.setAgentProposalRefusal(id, reason)
    return WorkspaceEditResult(ok: false, stage: editor.workspaceEditStage.val,
      diagnostics: @[workspaceDiagnostic(wedPatchFailed,
        reason & " Nothing was changed.")])
  var reversals: seq[SourceEditPlan] = @[]
  for patch in proposal.appliedPatches.ownProposalPatches:
    # Revert puts back exactly the lines the acceptance's write replaced,
    # through that write's receipt, as an undo of a written edit does
    # (`restorePlan`). Swapping the plan's values was not enough: a removal
    # stayed a removal, so the writer was handed the removal of a
    # declaration that was no longer there, refused it, and the reversal
    # stayed journaled, failing every later write.
    var reverse = patch.plan
    swap(reverse.oldValue, reverse.newValue)
    reverse.expectedOldValue = ""
    reverse.previewBefore = patch.afterContent
    reverse.previewAfter = patch.beforeContent
    reverse.restoreWrite = sourceWriteReceipt(patch.file, patch.beforeContent,
      patch.afterContent)
    reversals.add reverse
  if reversals.len == 0:
    for plan in proposal.sourceEdits:
      if plan.reversible:
        var reverse = plan
        swap(reverse.oldValue, reverse.newValue)
        reverse.expectedOldValue = reverse.oldValue
        reverse.previewBefore = plan.previewAfter
        reverse.previewAfter = plan.previewBefore
        reversals.add reverse
  if reversals.len == 0:
    return WorkspaceEditResult(ok: false, stage: wesFailed,
      diagnostics: @[workspaceDiagnostic(wedPatchFailed,
        "Agent edit proposal has no reversible source edits.")])
  # Asked at the act, before anything is journaled: a revert the write
  # would refuse is refused here, with the reason on the proposal.
  let refusal = editor.proposalRevertRefusal(reversals)
  editor.chat.setAgentProposalRefusal(id, refusal)
  if refusal.len > 0:
    return WorkspaceEditResult(ok: false, stage: editor.workspaceEditStage.val,
      diagnostics: @[workspaceDiagnostic(wedPatchFailed,
        refusal & " Nothing was changed.")])
  for plan in reversals:
    editor.inspector.journalSourceEdit(plan)
  editor.workspaceEditStage.val = wesDirty
  # As for the acceptance: nothing has shown the revert in the preview.
  editor.previewMissesPendingEdits.val = true
  result = editor.applyWorkspaceFileEdits()
  if result.ok:
    discard editor.chat.setAgentProposalStatus(id, aepsReverted,
      result.patches.ownProposalPatches)
  else:
    discard editor.chat.setAgentProposalStatus(id, aepsFailed)

proc rerunAgentProposedEdit*(editor: EditorVM; id: string): bool {.discardable.} =
  for proposal in editor.chat.proposedEdits.val:
    if proposal.id == id:
      editor.chat.inputText.val = "Re-run proposed edit: " & proposal.summary
      return editor.sendAgentPrompt()
  false

proc rebaseAgentProposedEdit*(editor: EditorVM; id: string): bool {.discardable.} =
  for proposal in editor.chat.proposedEdits.val:
    if proposal.id == id:
      editor.chat.inputText.val = "Rebase proposed edit against current pending manual edits: " &
        proposal.summary
      return editor.sendAgentPrompt()
  false

proc admitAgentTurn*(chat: AgentChatVM; submitted: seq[EditRecord]) =
  ## The current turn reached the provider/durable input boundary: the edits
  ## it carried are consumed when they are still the queue's prefix.
  if not chat.promptInFlight or chat.closingSession or chat.promptAdmitted: return
  chat.promptAdmitted = true
  let current = chat.accumulatedEdits.val
  if submitted.len <= current.len and current[0 ..< submitted.len] == submitted:
    chat.accumulatedEdits.val = current[submitted.len ..< current.len]

proc acknowledgeAgentPrompt*(chat: AgentChatVM; generation: int;
    submitted: seq[EditRecord]) =
  ## `admitAgentTurn` for an adapter that tracks its own flight: the
  ## admission counts only for the prompt numbered `generation`.
  if chat.promptGeneration == generation: chat.admitAgentTurn(submitted)

proc configureAgentTurnSource*(chat: AgentChatVM; source: AgentTurnSource) =
  ## Turns asked with `askAgentTurn` are answered by `source`.
  chat.turnCall.source = source

proc askAgentTurn*(chat: AgentChatVM; prompt: string;
    context: AgentPromptContext) =
  ## Start a turn through the turn source; the one in flight is replaced.
  let previous = untrack(proc(): Option[AgentTurn] = chat.turnQuestion.val)
  let number = (if previous.isSome: previous.get.number else: 0) + 1
  chat.turnQuestion.val = some(AgentTurn(number: number, prompt: prompt,
    context: context))

proc endAgentTurn*(chat: AgentChatVM) =
  ## Stop waiting for the current turn: its stream is cancelled, and
  ## nothing it delivers later reaches the chat.
  chat.turnQuestion.val = none(AgentTurn)

proc sendAgentPrompt*(editor: EditorVM): bool {.discardable.} =
  if editor.chat.inputText.val.strip.len > 0:
    editor.chat.placeholdersDismissed.val = true
  if not editor.chat.agentPromptReady(): return false
  let prompt = editor.chat.inputText.val.strip()
  if prompt.len == 0:
    return false

  let originalDraft = editor.chat.inputText.val
  editor.chat.pendingPromptText = originalDraft
  editor.chat.promptAdmitted = false
  inc editor.chat.promptGeneration
  editor.chat.addUserMessage(prompt)
  editor.chat.sessionStatus.val = asLoading
  editor.chat.connectionState.val = "streaming"

  if editor.chat.promptAdapter == nil:
    editor.chat.inputText.val = originalDraft
    editor.chat.sessionStatus.val = asError
    editor.chat.connectionState.val = "adapter-missing"
    editor.chat.messages.update proc(prev: seq[ChatMessage]): seq[ChatMessage] =
      result = prev
      result.add ChatMessage(kind: cmkError,
        text: "No agent adapter configured.", timestamp: 0.0)
    return false

  let context = editor.buildAgentPromptContext()
  editor.chat.lastPromptContext.val = context
  if editor.chat.promptAdapter(prompt, context):
    if editor.chat.asyncAgentAdapter: return true
    editor.chat.settleAgentReply()
    if editor.chat.sessionStatus.val == asLoading:
      editor.chat.sessionStatus.val = asReady
    if editor.chat.connectionState.val == "streaming":
      editor.chat.connectionState.val = "ready"
    return true

  if editor.chat.inputText.val.len == 0: editor.chat.inputText.val = originalDraft
  editor.chat.sessionStatus.val = asError
  editor.chat.connectionState.val = "error"
  false

proc cancelAgentPrompt*(editor: EditorVM): bool {.discardable.} =
  if editor.chat.cancelAsyncAdapter != nil:
    editor.chat.cancelAsyncAdapter()
    return true
  if editor.chat.cancelAdapter == nil:
    return false
  result = editor.chat.cancelAdapter()
  if result:
    editor.chat.sessionStatus.val = asIdle
    editor.chat.connectionState.val = "cancelled"
    editor.chat.stopReason.val = "cancelled"

# ===========================================================================
# ReviewResultsVM actions
# ===========================================================================

func containsLiteralColor(line: string): bool =
  let stripped = line.strip()
  if stripped.startsWith("#") or stripped.startsWith("##"):
    return false
  for i in 0 ..< stripped.len:
    if stripped[i] == '#' and i + 3 < stripped.len:
      return true

func reviewViolation(severity: ViolationSeverity; category: ViolationCategory;
    message, file: string; line: int; autoFixable: bool): Violation =
  Violation(
    severity: severity,
    category: category,
    message: message,
    file: file,
    line: line,
    autoFixable: autoFixable)

proc reviewIsoNimSources*(review: ReviewResultsVM;
    snapshots: seq[SourceSnapshot]) =
  ## Run headless source diagnostics supplied by a project adapter.
  var found: seq[Violation] = @[]
  for snapshot in snapshots:
    let lowerFile = snapshot.file.toLowerAscii()
    let vmFile = lowerFile.contains("viewmodel")
    for index, line in pairs(snapshot.content.splitLines):
      let lineNo = index + 1
      let stripped = line.strip()
      if stripped.len == 0 or stripped.startsWith("#") or stripped.startsWith("##"):
        continue

      if stripped.contains("showIf(") or stripped.contains("forIn("):
        found.add reviewViolation(
          vsWarning,
          vcDeprecatedDsl,
          "Deprecated DSL forms should be replaced with natural Nim control flow.",
          snapshot.file,
          lineNo,
          true)

      if stripped.contains("buildHtml") or stripped.contains("writeBody(\"<") or
          stripped.contains("result.add \"<") or stripped.contains("result &= \"<"):
        found.add reviewViolation(
          vsWarning,
          vcHtmlBuilder,
          "Ad hoc HTML builders bypass the IsoNim DSL rendering contract.",
          snapshot.file,
          lineNo,
          false)

      if stripped.contains("setStyle(") or stripped.contains("setStyle ="):
        found.add reviewViolation(
          vsError,
          vcDirectStyle,
          "Direct setStyle edits are unsupported by the inspector edit engine.",
          snapshot.file,
          lineNo,
          true)

      let classAssignment = "class" & " ="
      if vmFile and (stripped.contains(classAssignment) or
          stripped.contains("setStyle(") or stripped.contains("setStyle =") or
          stripped.contains("background_color") or stripped.contains(
              "border_radius") or
          stripped.contains("font_size")):
        found.add reviewViolation(
          vsError,
          vcViewModelBoundary,
          "ViewModel source must not own CSS classes or style properties.",
          snapshot.file,
          lineNo,
          true)

      if stripped.containsLiteralColor:
        found.add reviewViolation(
          vsWarning,
          vcDryTokens,
          "Literal colors should stay behind theme tokens.",
          snapshot.file,
          lineNo,
          true)

      if (stripped.contains("<img") or stripped.contains("img(")) and
          not stripped.contains("alt"):
        found.add reviewViolation(
          vsWarning,
          vcAccessibility,
          "Images need accessible alt text.",
          snapshot.file,
          lineNo,
          true)

  review.violations.val = found

# ===========================================================================
# FlowPlayerVM actions
# ===========================================================================

proc nextStep*(player: FlowPlayerVM) =
  let total = player.totalSteps.val
  if total > 0:
    player.currentStep.update proc(prev: int): int =
      if prev + 1 >= total: 0 else: prev + 1

proc prevStep*(player: FlowPlayerVM) =
  let total = player.totalSteps.val
  if total > 0:
    player.currentStep.update proc(prev: int): int =
      if prev <= 0: total - 1 else: prev - 1

proc play*(player: FlowPlayerVM) =
  player.playState.val = psPlaying

proc pause*(player: FlowPlayerVM) =
  player.playState.val = psPaused

proc stop*(player: FlowPlayerVM) =
  player.playState.val = psStopped
  player.currentStep.val = 0

# ===========================================================================
# Phase E.1 — Design system variable binding (VM data model)
# ===========================================================================
#
# These helpers maintain the per-(element × property) variable
# bindings stored on ``InspectorVM.propertyBindings``. They are
# the foundation for Phase E.2 (linked chip), Phase E.3 (variable
# picker popover), and Phase E.4 (inline variable editing + source
# write-back). Phase E.1 keeps the bindings in memory only — the
# source file is still the source of truth for literal values; the
# write-back rule from the spec ("Variable binding is persisted to
# source") is implemented in Phase E.4.

func variableCategoryFor*(token: FoundationTokenEntry): VariablePickerCategory =
  ## Maps a ``FoundationTokenKind`` onto the coarse picker category.
  ## The picker (Phase E.3) groups token rows by these categories so
  ## a user looking for a spacing value does not have to scroll past
  ## the full colour palette.
  case token.kind
  of ftkColorPalette, ftkSemanticColor: vpcColour
  of ftkSpacingScale: vpcSpacing
  of ftkTypographyScale: vpcTypography
  of ftkRadiusScale: vpcRadius
  of ftkShadow, ftkMotion: vpcEffect
  of ftkBreakpoint, ftkDensity: vpcNumber
  of ftkAccessibilityConstraint: vpcString

func compatibleCategoriesFor*(propertyName: string):
    set[VariablePickerCategory] =
  ## Maps a canonical CSS property name onto the set of picker
  ## categories whose design-system variables are type-compatible with
  ## it, per the spec's "Compatibility — the picker shows only
  ## compatible variables" table (``isonim-editor.md`` §"Design-system
  ## variable binding (Edit mode)"). The variable picker (VBIND-M4)
  ## uses this to list only compatible variables when a property is
  ## being linked, so a colour property never offers a spacing token.
  ##
  ## An EMPTY set means "no compatible category is known for this
  ## property" — callers treat that as *no filter / show all* so an
  ## unmapped or ambiguous property is never over-restricted. This is
  ## also the backward-compatible default: a picker opened without a
  ## known property behaves exactly as before.
  let name = propertyName.toLowerAscii()
  if name.len == 0:
    return {}

  # Corner radius — must be tested before the generic ``border-*``
  # spacing rules so ``border-radius`` never falls through to spacing.
  if name == "border-radius" or
     (name.startsWith("border-") and name.endsWith("-radius")):
    return {vpcRadius}

  # Colour — exact names plus any ``*-color`` longhand (border-color,
  # outline-color, caret-color, text-decoration-color, …).
  if name in ["color", "fill", "stroke", "background-color"] or
     name.endsWith("-color"):
    return {vpcColour}

  # Typography — font metrics and family.
  if name in ["font-size", "line-height", "font-weight", "font-family",
              "letter-spacing"]:
    return {vpcTypography}

  # Effects — shadow / blur / motion rows.
  if name in ["box-shadow", "filter", "backdrop-filter", "transition",
              "transition-duration", "animation", "animation-duration"]:
    return {vpcEffect}

  # Unitless numerics.
  if name in ["opacity", "z-index", "flex-grow", "flex-shrink", "order"]:
    return {vpcNumber}

  # Free-text props.
  if name == "content":
    return {vpcString}

  # Spacing / size — gaps, the box model, offsets and border widths.
  if name in ["gap", "row-gap", "column-gap", "width", "height",
              "min-width", "max-width", "min-height", "max-height",
              "top", "right", "bottom", "left", "inset", "x", "y",
              "flex-basis", "border-width"] or
     name.startsWith("padding") or
     name.startsWith("margin") or
     (name.startsWith("border-") and name.endsWith("-width")):
    return {vpcSpacing}

  # Unknown / ambiguous property: empty set == no filter (show all).
  {}

proc resolveVariableValue*(vm: EditorVM; variableKey: string): string =
  ## Returns the resolved literal value of ``variableKey`` by walking
  ## ``vm.foundations.tokens``. Returns the empty string when the
  ## variable is missing (Phase E.2 surfaces that as
  ## ``vbsBoundMissing`` on the chip).
  if variableKey.len == 0:
    return ""
  for token in vm.foundations.tokens.val:
    if token.key.sameTokenKey(variableKey):
      if token.value.len > 0:
        return token.value
      if token.aliasOf.len > 0:
        return vm.resolveVariableValue(token.aliasOf)
      return ""
  ""

proc usageCountFor*(vm: EditorVM; variableKey: string): int =
  ## Returns how many places in the loaded stories use this
  ## variable. The current foundations model records the affected
  ## stories on each token; we surface the count here so the picker
  ## row (Phase E.3) can render "used 23 ×" without re-walking the
  ## entire schema.
  if variableKey.len == 0:
    return 0
  for token in vm.foundations.tokens.val:
    if token.key.sameTokenKey(variableKey):
      return token.affectedStories.len
  0

proc pushVariableBindingHistory*(vm: EditorVM; elementId, propertyName,
    variableKey: string) =
  ## VBIND-M5 RECORD helper: push ``variableKey`` to the FRONT of the
  ## previously-linked history for ``(elementId × propertyName)``,
  ## deduped (an existing occurrence is removed first so re-linking a
  ## prior variable floats it back to the top). Most-recent-first is the
  ## order the picker's "Previously linked" group (VBIND-M6) renders.
  ## No-op for empty keys.
  if elementId.len == 0 or propertyName.len == 0 or variableKey.len == 0:
    return
  vm.inspector.variableBindingHistory.update(proc(
      prev: seq[PropertyBindingHistoryEntry]):
      seq[PropertyBindingHistoryEntry] =
    result = prev
    var idx = -1
    for i in 0 ..< result.len:
      if result[i].elementId == elementId and
          result[i].propertyName == propertyName:
        idx = i
        break
    if idx < 0:
      result.add PropertyBindingHistoryEntry(
        elementId: elementId, propertyName: propertyName,
        variableKeys: @[variableKey])
    else:
      var keys: seq[string] = @[variableKey]
      for k in result[idx].variableKeys:
        if k != variableKey:
          keys.add k
      result[idx].variableKeys = keys)

proc ensureBindingRevision*(inspector: InspectorVM) =
  ## Hot replacement can retain an inspector built before this counter existed.
  when defined(js):
    {.emit: ["if (!Number.isInteger(", inspector, ".bindingRevision)) ", inspector, ".bindingRevision = 0;"].}

proc bindPropertyToVariable*(vm: EditorVM; key: PropertyBindingKey;
    variableKey: string) =
  ## Adds or replaces a binding under ``key``. Updates the live VM signal
  ## and (VBIND-M5) records the variable in the previously-linked history
  ## and fires the consumer's ``onBindingsChanged`` save hook so the
  ## sidecar can be persisted; linking does not change component CSS.
  if key.elementId.len == 0 or key.propertyName.len == 0 or
      variableKey.len == 0:
    return
  let resolved = vm.resolveVariableValue(variableKey)
  var binding = VariableBinding(
    state: if resolved.len > 0: vbsBound else: vbsBoundMissing,
    variableKey: variableKey,
    resolvedValue: resolved,
    sourceFileRef: "",
    sourceLineRef: 0)
  for token in vm.foundations.tokens.val:
    if token.key.sameTokenKey(variableKey):
      binding.sourceFileRef = token.sourceFile
      binding.sourceLineRef = token.sourceLine
      break
  vm.inspector.ensureBindingRevision()
  inc vm.inspector.bindingRevision
  vm.inspector.propertyBindings.update(proc(
      prev: Table[PropertyBindingKey, VariableBinding]):
      Table[PropertyBindingKey, VariableBinding] =
    result = prev
    result[key] = binding)
  # VBIND-M5: record the previously-linked history + fire the save seam.
  vm.pushVariableBindingHistory(key.elementId, key.propertyName, variableKey)
  if vm.inspector.onBindingsChanged != nil:
    vm.inspector.onBindingsChanged()

proc detachPropertyBinding*(vm: EditorVM; key: PropertyBindingKey;
    detachedValue: string; sourceConfirmed = false) =
  ## VBIND-M3: UNLINK → LOCAL LITERAL OVERRIDE.
  ##
  ## Native source hosts confirm the file/build first and retain the binding
  ## on refusal or an unresolved literal. ``sourceConfirmed`` is used only by
  ## that owning bridge after confirmation; it avoids a second draft/undo.
  ## Other hosts retain the staged adapter contract below, including explicit
  ## empty detach semantics.
  ## Removes the binding under ``key`` and converts the property into a
  ## LOCAL literal override for the selected element, seeded with
  ## ``detachedValue`` — typically the binding's previously-resolved
  ## value (the spec's "Detach with current value"), though the user may
  ## edit it before confirming.
  ##
  ## Unlike Phase E.1 (which discarded the detached value), the literal
  ## is now JOURNALED onto ``inspector.pendingSourceEdits`` via the exact
  ## same ``editCssProperty`` → ``SourceEditPlan`` channel that ordinary
  ## literal inspector edits already flow through, so the override
  ## actually reaches the ``WorkspaceEditAdapter`` and applies to this
  ## element only. The edit is staged with an explicit ``pesLocal`` scope
  ## so a shared/token property does not stall on a scope prompt.
  ##
  ## An EMPTY ``detachedValue`` is the spec's "Detach to empty"
  ## affordance: the binding is removed and NO literal override is
  ## staged (the row falls back to whatever literal the source already
  ## carries). The journal step is also skipped when ``key`` does not
  ## name the currently-selected element — ``editCssProperty`` edits the
  ## selection, so journaling a detach for an off-screen element would
  ## mis-target; such a detach only removes the in-memory binding.
  vm.inspector.ensureBindingRevision()
  # Opted-in native hosts confirm the actual file/build before removing the
  # chip. Other consumers retain the existing journal + save-adapter contract.
  if not sourceConfirmed and vm.inspectorSourceDetach != nil:
    vm.inspectorSourceDetach(key, detachedValue)
    return
  vm.inspector.ensureBindingRevision()
  inc vm.inspector.bindingRevision
  # VBIND-M5: capture the variable being unlinked BEFORE removal so it
  # floats to the front of the previously-linked history (so re-opening
  # the picker offers the just-unlinked variable at the top — VBIND-M6).
  var detachedKey = ""
  block:
    let bindings = vm.inspector.propertyBindings.val
    if bindings.hasKey(key):
      detachedKey = bindings[key].variableKey
  vm.inspector.propertyBindings.update(proc(
      prev: Table[PropertyBindingKey, VariableBinding]):
      Table[PropertyBindingKey, VariableBinding] =
    result = prev
    result.del(key))
  if detachedKey.len > 0:
    vm.pushVariableBindingHistory(key.elementId, key.propertyName, detachedKey)
  if vm.inspector.onBindingsChanged != nil:
    vm.inspector.onBindingsChanged()
  if sourceConfirmed or detachedValue.len == 0:
    return
  if key.propertyName.len == 0:
    return
  if key.elementId != vm.inspector.selectedElement.val.fallbackElementId():
    return
  discard vm.editCssProperty(key.propertyName, detachedValue,
    scope = pesLocal, origin = peoInspector)

proc propertyBindingFor*(vm: EditorVM;
    key: PropertyBindingKey): Option[VariableBinding] =
  ## Lookup helper. Returns ``none`` for unbound (element, property)
  ## pairs — the inspector treats that as "value is a literal".
  let bindings = vm.inspector.propertyBindings.val
  if bindings.hasKey(key):
    some(bindings[key])
  else:
    none(VariableBinding)

proc inspectorBindingFor*(vm: EditorVM;
    propertyName: string): Option[VariableBinding] =
  ## VBIND-M1 read-path helper for the inspector section widgets.
  ##
  ## Composes ``propertyBindingFor`` with the CURRENTLY-SELECTED
  ## element so a section row can ask "is my property bound?" without
  ## re-deriving the (element × property) key itself.
  ##
  ## ``propertyName`` is the CANONICAL CSS property name each section
  ## already reads/writes via ``findPropertyValue`` — e.g.
  ## ``background-color`` for a fill, ``border-color`` for the stroke
  ## colour, ``gap`` for the layout gap. This is deliberately the SAME
  ## string ``bindPropertyToVariable`` keys by (see the Phase E.1 VM
  ## tests, which bind ``background-color`` / ``gap``), so the read
  ## path and the future link/unlink write path (M2/M3) agree on one
  ## key namespace.
  ##
  ## The selected-element id is taken from ``fallbackElementId`` — the
  ## same id the VM uses everywhere else for selection identity — so a
  ## binding recorded against the selected element resolves here.
  ##
  ## Returns ``none`` when nothing is selected or the property is a
  ## literal. Because ``propertyBindings`` is empty for every workspace
  ## until M5 seeds it, this returns ``none`` for every row today, and
  ## the sections render exactly as before (the inert ``◇``).
  if propertyName.len == 0:
    return none(VariableBinding)
  let elementId = vm.inspector.selectedElement.inPlace.fallbackElementId()
  if elementId.len == 0:
    return none(VariableBinding)
  vm.propertyBindingFor(PropertyBindingKey(
    elementId: elementId, propertyName: propertyName))

proc inspectorBindingKeyFor*(vm: EditorVM;
    propertyName: string): PropertyBindingKey =
  ## VBIND-M2: build the canonical ``(element × property)`` key for the
  ## CURRENT selection + ``propertyName``. This is exactly the key that
  ## ``inspectorBindingFor`` reads and ``bindPropertyToVariable`` writes,
  ## so the link flow (picker → bind) and the read flow (chip) agree on
  ## one key namespace. ``elementId`` is empty when nothing is selected.
  PropertyBindingKey(
    elementId: vm.inspector.selectedElement.val.fallbackElementId(),
    propertyName: propertyName)

proc requestInspectorVariablePicker*(vm: EditorVM; propertyName: string;
    x, y, w, h: float) =
  ## VBIND-M2 link flow: open the variable picker for the selected
  ## element's ``propertyName``, anchored at the given document rect.
  ##
  ## Composes ``inspectorBindingKeyFor`` with the shell-wired
  ## ``inspector.requestVariablePicker`` hook. No-op when the property
  ## name is empty, nothing is selected, or the shell has not wired the
  ## hook (e.g. a headless section mount with no shell) — so a section
  ## whose bind affordance is never clicked, or one mounted without a
  ## picker, stays inert and byte-unchanged.
  if propertyName.len == 0:
    return
  let hook = vm.inspector.requestVariablePicker
  if hook == nil:
    return
  let key = vm.inspectorBindingKeyFor(propertyName)
  if key.elementId.len == 0:
    return
  hook(key, x, y, w, h)

proc inspectorBindingThunk*(vm: EditorVM;
    propertyName: string): proc(): Option[VariableBinding] =
  ## VBIND-M2: a reactive read closure for one ``propertyName``. Handed
  ## to ``mountPropertyRow`` as ``bindingReactive`` so the row re-reads
  ## its binding inside a render effect and hot-swaps between the linked
  ## chip and the literal control whenever ``propertyBindings`` or the
  ## selection changes. Captures the property name by value.
  let p = propertyName
  result = proc(): Option[VariableBinding] =
    vm.inspectorBindingFor(p)

proc inspectorBindRequestHandler*(vm: EditorVM;
    propertyName: string): proc(x, y, w, h: float) =
  ## VBIND-M2: the ``onBindRequest`` closure a property row fires when
  ## its bind affordance (the ``◇`` slot or the chip chevron) is
  ## clicked. Forwards the row's measured anchor rect to
  ## ``requestInspectorVariablePicker`` for the captured property name.
  let p = propertyName
  result = proc(x, y, w, h: float) =
    vm.requestInspectorVariablePicker(p, x, y, w, h)

proc inspectorDetachRequestHandler*(vm: EditorVM;
    propertyName: string): proc() =
  ## VBIND-M3: the ``onDetachRequest`` closure a property row fires when
  ## its chip's UNLINK / detach affordance is clicked. Detaches the
  ## CURRENT selection's binding for ``propertyName`` into a LOCAL literal
  ## override, seeding the literal from the binding's currently-resolved
  ## value (the spec's "Detach with current value").
  ##
  ## No-op when the property is unbound for the current selection, so a
  ## row whose detach affordance is never surfaced (the default, since a
  ## property is only detachable while it shows a chip) stays inert and
  ## byte-unchanged.
  let p = propertyName
  result = proc() =
    let key = vm.inspectorBindingKeyFor(p)
    if key.elementId.len == 0:
      return
    let binding = vm.propertyBindingFor(key)
    if binding.isNone:
      return
    vm.detachPropertyBinding(key, binding.get.resolvedValue)

proc rehydratePropertyBindings*(vm: EditorVM;
    persisted: seq[PersistedPropertyBinding];
    history: seq[PropertyBindingHistoryEntry] = @[]) =
  ## VBIND-M5 REHYDRATE: deterministically RESET the in-memory
  ## ``propertyBindings`` table to exactly the workspace's persisted set,
  ## resolving each ``variableKey`` through the current foundations
  ## (``vbsBound`` with the resolved literal, or ``vbsBoundMissing`` when
  ## the key no longer exists), and stash the previously-linked
  ## ``history`` for the picker (VBIND-M6).
  ##
  ## The reset is UNCONDITIONAL — even an empty ``persisted`` overwrites
  ## the table with an empty one — so re-applying a workspace never leaks
  ## bindings from a prior apply (fixing the latent gap where
  ## ``applyWorkspace`` never touched ``propertyBindings``). Because every
  ## pilot's workspace defaults to empty metadata, this seeds nothing and
  ## the inspector renders exactly as before.
  vm.inspector.ensureBindingRevision()
  inc vm.inspector.bindingRevision
  var tbl = initTable[PropertyBindingKey, VariableBinding]()
  for pb in persisted:
    if pb.elementId.len == 0 or pb.propertyName.len == 0 or
        pb.variableKey.len == 0:
      continue
    let resolved = vm.resolveVariableValue(pb.variableKey)
    var binding = VariableBinding(
      state: if resolved.len > 0: vbsBound else: vbsBoundMissing,
      variableKey: pb.variableKey,
      resolvedValue: resolved,
      sourceFileRef: "",
      sourceLineRef: 0)
    for token in vm.foundations.tokens.val:
      if token.key.sameTokenKey(pb.variableKey):
        binding.sourceFileRef = token.sourceFile
        binding.sourceLineRef = token.sourceLine
        break
    tbl[PropertyBindingKey(elementId: pb.elementId,
      propertyName: pb.propertyName)] = binding
  vm.inspector.propertyBindings.val = tbl
  vm.inspector.variableBindingHistory.val = history

proc seedStyleProvenanceBindings(editor: EditorVM; element: ElementRef) =
  ## Turn the element's authored token references into inspector bindings.
  ##
  ## This is what makes the linked chip real. ``inspectorBindingFor`` has been
  ## the read path since VBIND-M1 and its own doc comment says it "returns
  ## ``none`` for every row today" because nothing seeds the table outside a
  ## workspace sidecar. A token reference the author actually wrote --
  ## ``padding = "var(--space-3)"`` -- is exactly such a seed, and it is one
  ## the source can be trusted for: the DSL read it off the attribute, not off
  ## a computed value.
  ##
  ## Three deliberate restraints:
  ##
  ## * An EXISTING entry for a key is never overwritten. A binding the user
  ##   made, or one rehydrated from the workspace sidecar, outranks what the
  ##   source happened to say when the page was compiled.
  ## * ``onBindingsChanged`` is NOT fired. This table entry is derived from
  ##   source, not a user decision, and persisting it into the sidecar would
  ##   turn a fact the source already states into duplicated state that can
  ##   drift from it.
  ## * A token the foundations do not know becomes ``vbsBoundMissing`` rather
  ##   than being dropped -- the inspector already renders that as a broken
  ##   link, which is the whole point of requirement 8. A binding that cannot
  ##   be resolved must be visible, not absent.
  let elementId = element.fallbackElementId()
  if elementId.len == 0 or element.styleBindings.len == 0:
    return
  var additions: seq[(PropertyBindingKey, VariableBinding)] = @[]
  for prop in element.properties:
    if not prop.isTokenBound():
      continue
    let key = PropertyBindingKey(elementId: elementId, propertyName: prop.name)
    if editor.inspector.propertyBindings.val.hasKey(key):
      continue
    let resolved = editor.resolveVariableValue(prop.tokenName)
    var binding = VariableBinding(
      state: if resolved.len > 0: vbsBound else: vbsBoundMissing,
      variableKey: prop.tokenName,
      resolvedValue: if resolved.len > 0: resolved else: prop.value)
    for token in editor.foundations.tokens.val:
      if token.key.sameTokenKey(prop.tokenName):
        binding.sourceFileRef = token.sourceFile
        binding.sourceLineRef = token.sourceLine
        break
    additions.add (key, binding)
  if additions.len == 0:
    return
  editor.inspector.propertyBindings.update(proc(
      prev: Table[PropertyBindingKey, VariableBinding]):
      Table[PropertyBindingKey, VariableBinding] =
    result = prev
    for (key, binding) in additions:
      result[key] = binding)

proc unresolvedStyleBindingsForSelection*(editor: EditorVM): seq[StyleBinding] =
  ## Every authored styling construct on the current selection that resolved
  ## to nothing. The per-element view of requirement 8; the whole-page view is
  ## ``editor/scene_graph_hooks.sceneUnresolvedBindings``.
  unresolvedStyleBindings(editor.inspector.selectedElement.val.styleBindings)

proc collectWorkspaceBindingMetadata*(vm: EditorVM):
    tuple[bindings: seq[PersistedPropertyBinding],
          history: seq[PropertyBindingHistoryEntry]] =
  ## VBIND-M5: snapshot the live in-memory bindings + previously-linked
  ## history as PERSISTABLE workspace metadata. The consumer's
  ## ``onBindingsChanged`` save hook calls this, hands the result to
  ## ``bindingSidecarJson`` and writes the sidecar wherever that pilot
  ## stores it. Derives ``PersistedPropertyBinding`` from the live
  ## ``propertyBindings`` table so the table stays the single source of
  ## truth (order is unspecified — the sidecar is a set, not a list).
  for key, binding in vm.inspector.propertyBindings.val:
    result.bindings.add PersistedPropertyBinding(
      elementId: key.elementId,
      propertyName: key.propertyName,
      variableKey: binding.variableKey)
  result.history = vm.inspector.variableBindingHistory.val

proc previouslyLinkedVariables*(vm: EditorVM;
    key: PropertyBindingKey): seq[string] =
  ## VBIND-M6: the variables PREVIOUSLY linked to ``key``
  ## (``elementId × propertyName``), MOST-RECENT-FIRST, read from
  ## ``inspector.variableBindingHistory`` (rehydrated from the workspace
  ## sidecar in ``applyWorkspace`` and kept live within a session by
  ## ``pushVariableBindingHistory``). The picker (``variable_picker.nim``)
  ## renders these in a leading "Previously linked" group above the
  ## normal category groups so re-linking a property surfaces its prior
  ## variables first.
  ##
  ## DANGLING keys are dropped: a previously-linked variable that no
  ## longer exists in the current foundations (not in
  ## ``availableVariables``) is omitted so the picker never offers a
  ## variable it cannot bind. The result is deduped by construction (the
  ## history itself is deduped on record).
  ##
  ## Returns an EMPTY seq when nothing was ever linked to ``key`` — the
  ## default for every pilot with no history metadata, so the picker
  ## omits the group entirely and renders exactly as VBIND-M4.
  if key.elementId.len == 0 or key.propertyName.len == 0:
    return @[]
  var recorded: seq[string] = @[]
  for entry in vm.inspector.variableBindingHistory.val:
    if entry.elementId == key.elementId and
        entry.propertyName == key.propertyName:
      recorded = entry.variableKeys
      break
  if recorded.len == 0:
    return @[]
  let available = vm.inspector.availableVariables.val
  for variableKey in recorded:
    var exists = false
    for token in available:
      if token.key.sameTokenKey(variableKey):
        exists = true
        break
    if exists:
      result.add variableKey

# ===========================================================================
# Factory: create all ViewModels with proper reactive wiring
# ===========================================================================

proc createSidebarVM*(): SidebarVM =
  let groups = createSignal[seq[StoryGroup]](@[])
  let sections = createSignal(defaultSidebarSections())
  let searchQuery = createSignal("")
  let activeCategory = createSignal(none(StoryKind))
  let priorExpansion = createSignal(none(SidebarSectionExpansion))
  let expandedFolders = createSignal(initTable[string, bool]())

  let filteredItems = createMemo[seq[StoryGroup]](proc(): seq[StoryGroup] =
    let query = searchQuery.val.toLowerAscii()
    let allGroups = groups.val
    if query.len == 0:
      return allGroups
    result = @[]
    for g in allGroups:
      var filtered = StoryGroup(
        name: g.name,
        kind: g.kind,
        description: g.description,
        expanded: g.expanded)
      for item in g.items:
        var matched = query in item.name.toLowerAscii() or
            query in item.description.toLowerAscii() or
            query in g.name.toLowerAscii()
        if not matched:
          for fp in item.folderPaths:
            if query in fp.toLowerAscii():
              matched = true
              break
        if matched:
          filtered.items.add item
      if filtered.items.len > 0:
        result.add filtered
  )

  SidebarVM(
    groups: groups,
    sections: sections,
    searchQuery: searchQuery,
    activeCategory: activeCategory,
    priorExpansion: priorExpansion,
    expandedFolders: expandedFolders,
    filteredItems: filteredItems)

proc createStoryboardVM*(): StoryboardVM =
  let canvasItems = createSignal[seq[CanvasItem]](@[])
  let connections = createSignal[seq[FlowConnection]](@[])
  let zoom = createSignal(1.0)
  let panX = createSignal(0.0)
  let panY = createSignal(0.0)
  let selectedItem = createSignal(-1)
  let hoveredItem = createSignal(-1)
  let command = createSignal(StoryboardCommand())

  StoryboardVM(
    canvasItems: canvasItems,
    connections: connections,
    zoom: zoom,
    panX: panX,
    panY: panY,
    selectedItem: selectedItem,
    hoveredItem: hoveredItem,
    command: command)

proc requestStoryboard*(storyboard: StoryboardVM; kind: StoryboardCommandKind) =
  storyboard.command.val = StoryboardCommand(kind: kind,
    serial: storyboard.command.val.serial + 1)

proc createInspectorVM*(designSystemSchema: Signal[DesignSystemSchema] = nil;
    foundationTokens: Signal[seq[FoundationTokenEntry]] = nil): InspectorVM =
  ## Phase E.1 (2026-05-28): ``foundationTokens`` is wired through
  ## from ``createEditorVM`` so the variable picker (Phase E.3) can
  ## react to foundation edits without holding a back-reference to
  ## the parent ``EditorVM``. Passing nil yields an empty Memo
  ## (useful for the InspectorVM-only headless tests).
  let schemaSignal =
    if designSystemSchema.isNil: createSignal(DesignSystemSchema())
    else: designSystemSchema
  let tokensSignal =
    if foundationTokens.isNil: createSignal[seq[FoundationTokenEntry]](@[])
    else: foundationTokens
  let selectedElement = createSignal(ElementRef())
  let layers = createSignal[seq[ElementLayerRow]](@[])
  let layerSearch = createSignal("")
  let sectionSearch = createSignal("")
  # Phase C (2026-05-28): the spec's section catalogue calls for
  # Position / Layout / Appearance / Fill open by default with
  # Stroke / Effects / Export collapsed. The previous default set
  # (isLayout / isSpacing / isFill / isSource) was a placeholder
  # from the 12-sub-tab era; the section frame click handlers and
  # the localStorage hydration in
  # ``hydrateInspectorExpansionFromStorage`` write through this
  # signal so the first-open default lands on the spec-mandated four.
  let expandedSections = createSignal[seq[InspectorSection]](@[
    isPosition, isLayout, isAppearance, isFill
  ])
  let focusedControlId = createSignal("")
  let commandPaletteHooksReady = createSignal(true)
  let expandedLayerIds = createSignal[seq[string]](@[])
  let hoveredElementId = createSignal("")
  let activeSection = createSignal(isLayout)
  let editDiagnostics = createSignal[seq[PropertyEditDiagnostic]](@[])
  let pendingSourceEdits = createSignal[seq[SourceEditPlan]](@[])
  let sourcePreviews = createSignal[seq[CSSSourcePreview]](@[])
  let conflicts = createSignal[seq[CSSSourceConflict]](@[])
  let undoStack = createSignal[seq[CSSPropertyEditTransaction]](@[])
  let redoStack = createSignal[seq[CSSPropertyEditTransaction]](@[])

  let hasElement = createMemo[bool](proc(): bool =
    selectedElement.val.tag.len > 0
  )

  let properties = createMemo[seq[PropertyInfo]](proc(): seq[PropertyInfo] =
    selectedElement.val.properties
  )

  let filteredLayers = createMemo[seq[ElementLayerRow]](proc(): seq[
      ElementLayerRow] =
    let query = layerSearch.val.strip.toLowerAscii()
    let allRows = layers.val
    if allRows.len == 0:
      return @[]

    var indexById = initTable[LayerIdKey, int](allRows.len)
    for i in 0 ..< allRows.len:
      let key = LayerIdKey(allRows[i].id)
      if key notin indexById:
        indexById[key] = i

    if query.len == 0:
      # Fast path: if every non-leaf row is expanded, all rows are visible.
      var hasCollapsed = false
      for i in 0 ..< allRows.len:
        if not allRows[i].expanded and allRows[i].childCount > 0:
          hasCollapsed = true
          break
      if not hasCollapsed:
        # Still guard against synthetic test rows where a parent has childCount==0
        var anyCollapsedParent = false
        for i in 0 ..< allRows.len:
          if allRows[i].parentId.len > 0:
            let pIdx = indexById.getOrDefault(LayerIdKey(allRows[i].parentId), -1)
            if pIdx >= 0 and not allRows[pIdx].expanded:
              anyCollapsedParent = true
              break
        if not anyCollapsedParent:
          return allRows

      # Memoized O(N) ancestor expansion check (replaces O(N^2 * depth) linear scan).
      var parentExpState = newSeq[int8](allRows.len) # 0=unknown, 1=expanded, -1=collapsed
      result = newSeqOfCap[ElementLayerRow](allRows.len)
      for i in 0 ..< allRows.len:
        var cur = i
        var path: seq[int] = @[]
        var ok = true
        while true:
          if allRows[cur].parentId.len == 0:
            break
          let pIdx = indexById.getOrDefault(LayerIdKey(allRows[cur].parentId), -1)
          if pIdx < 0:
            break
          if not allRows[pIdx].expanded:
            ok = false
            break
          if parentExpState[pIdx] != 0:
            ok = parentExpState[pIdx] == 1
            break
          if pIdx == cur or pIdx in path:
            break
          path.add cur
          cur = pIdx
        let mark: int8 = if ok: 1 else: -1
        parentExpState[i] = mark
        for p in path:
          parentExpState[p] = mark
        if ok:
          result.add allRows[i]
      return

    func matches(row: ElementLayerRow): bool =
      row.label.toLowerAscii().contains(query) or
        row.tag.toLowerAscii().contains(query) or
        row.sourceFile.toLowerAscii().contains(query) or
        row.schemaKey.toLowerAscii().contains(query)

    var visibleIds = initHashSet[LayerIdKey]()
    var expandedParents = initHashSet[LayerIdKey]()
    for row in allRows:
      if not row.matches(): continue
      visibleIds.incl LayerIdKey(row.id)
      var parentId = row.parentId
      var visited = initHashSet[LayerIdKey]()
      while parentId.len > 0 and LayerIdKey(parentId) notin visited:
        let pk = LayerIdKey(parentId)
        visited.incl pk
        visibleIds.incl pk
        expandedParents.incl pk
        let index = indexById.getOrDefault(pk, -1)
        if index < 0: break
        parentId = allRows[index].parentId
    for row in allRows:
      let rk = LayerIdKey(row.id)
      if rk in visibleIds:
        var displayed = row
        if rk in expandedParents:
          displayed.expanded = true
        result.add displayed
  )

  let visibleSections = createMemo[seq[InspectorSection]](proc(): seq[
      InspectorSection] =
    let query = sectionSearch.val.strip.toLowerAscii()
    for section in [
      isLayout, isSize, isSpacing, isPosition, isFill, isStroke, isTypography,
      isEffects, isTransitions, isFilters, isState, isSource
    ]:
      let label = case section
        of isLayout: "layout display flex grid overflow"
        of isSize: "size width height min max flex"
        of isSpacing: "spacing space padding margin box model"
        of isPosition: "position top right bottom left z-index"
        of isFill: "fill background color gradient opacity"
        of isStroke: "stroke border radius outline"
        of isTypography: "typography type font line text"
        of isEffects: "effects shadow blur transform blend"
        of isTransitions: "transitions animation duration curve"
        of isFilters: "filters brightness contrast saturate blur"
        of isState: "state viewmodel signals"
        of isSource: "source ownership cascade scope impact"
        # Phase C section-catalogue additions — not reachable from
        # the 12-entry for-loop above but the case must cover the
        # full enum after the type extension.
        of isAppearance: "appearance opacity radius blend mode"
        of isSelectionColors: "selection colors auto computed"
        of isComponentProps: "component properties variant state slot"
        of isExport: "export size format suffix"
      if query.len == 0 or label.contains(query):
        result.add section
  )

  let propertyEditors = createMemo[seq[CSSPropertyEditorVM]](proc(): seq[
      CSSPropertyEditorVM] =
    result = @[]
    # Every row belongs to this memo's one selection/schema snapshot. Reuse
    # both it and its choices instead of copying/re-resolving them per row.
    let element = selectedElement.val
    let schema = schemaSignal.val
    for prop in element.properties:
      let value = parseCssPropertyValue(prop.name, prop.value)
      let category = cssPropertyCategory(prop.name)
      let choices = sourceScopeChoices(schema, element, prop)
      let impacts = sourceScopeImpacts(choices)
      result.add CSSPropertyEditorVM(
        property: prop.name,
        category: category,
        value: value,
        allowedValueKinds: allowedValueKinds(category),
        origin: prop.origin,
        sourcePlanKind: prop.cssSourcePlanKind(PropertyEditRequest(
          property: prop.name,
          newValue: prop.value,
          kind: if category in {cpcLayout, cpcFlexGrid}: pekLayout else: pekCss,
          scope: if prop.sharedCount > 0: pesShared else: pesLocal,
          origin: peoInspector), value),
        sharedCount: prop.sharedCount,
        supportsLocalScope: true,
        supportsSharedScope: prop.sharedCount > 0 or prop.tokenName.len > 0 or
          prop.variantKey.len > 0 or prop.origin == poThemeToken,
        sourceScopeChoices: choices,
        impactSummaries: impacts,
        diagnostics: prop.validateCssPropertyValue(PropertyEditRequest(
          property: prop.name,
          newValue: prop.value,
          kind: pekCss,
          scope: if prop.sharedCount > 0: pesShared else: pesLocal,
          origin: peoInspector), value))
  )

  let isDirty = createMemo[bool](proc(): bool =
    ## UNSAVED work, and nothing else.
    ##
    ## This used to be "unsaved or has history", which fused two different
    ## questions and is why saving had to clear the undo stack: with the stack
    ## counting towards dirtiness, a saved document that still remembered what
    ## you did would have claimed to be unsaved forever.
    ##
    ## They are not the same thing. The journal is what is not on disk; the
    ## undo stack is what you did this session. Saving empties the first and
    ## must not touch the second.
    pendingSourceEdits.val.len > 0
  )

  let denseRowContract = createMemo[InspectorDenseRowContract](
    proc(): InspectorDenseRowContract =
      InspectorDenseRowContract(
        maxHeightPx: 30,
        slots: @[
          icsLabel,
          icsScrubValue,
          icsUnitSelector,
          icsBindingIndicator,
          icsScopeIndicator,
          icsReset,
          icsMoreMenu
        ],
        rejectsDebugFormLayout: true)
  )

  let largeControlContracts = createMemo[seq[InspectorLargeControlContract]](
    proc(): seq[InspectorLargeControlContract] =
      for kind in [
        ilcColorPlane, ilcBoxModel, ilcShadow, ilcGradient,
        ilcTypographyDetail, ilcTransitionCurve, ilcRawCss, ilcSourceCascade
      ]:
        result.add InspectorLargeControlContract(
          kind: kind,
          container: if kind == ilcSourceCascade: "popover" else: "accordion",
          inlineInDenseRow: false)
  )

  let displayMode = createSignal(dmFlex)
  let flexDirection = createSignal(fdRow)
  let selectionVisible = createSignal(true)
  let propertyBindings =
    createSignal[Table[PropertyBindingKey, VariableBinding]](
      initTable[PropertyBindingKey, VariableBinding]())
  let availableVariables = createMemo[seq[FoundationTokenEntry]](
    proc(): seq[FoundationTokenEntry] = tokensSignal.val)
  let variableBindingHistory =
    createSignal[seq[PropertyBindingHistoryEntry]](@[])

  InspectorVM(
    designSystemSchema: schemaSignal,
    selectedElement: selectedElement,
    reread: newSelectionReread(),
    previewValueRequest: createSignal(PreviewValueRequest()),
    historyNotice: createSignal(""),
    breadcrumbTrail: createSignal[seq[BreadcrumbEntry]](@[]),
    breadcrumbWalkId: createSignal(""),
    layers: layers,
    layerSearch: layerSearch,
    sectionSearch: sectionSearch,
    propertyClipboard: createSignal(PropertyClipboardEntry()),
    expandedSections: expandedSections,
    rawCssSections: createSignal[seq[InspectorSection]](@[]),
    boxModelShown: createSignal(false),
    layoutControlsShown: createSignal(false),
    advancedControlsShown: createSignal[seq[string]](@[]),
    boxCanvasDraft: createSignal(BoxCanvasDraft()),
    sectionsUserSet: createSignal[seq[InspectorSection]](@[]),
    revealSectionRequest: createSignal(0),
    focusedControlId: focusedControlId,
    focusRestoreRequest: createSignal(0),
    commandPaletteHooksReady: commandPaletteHooksReady,
    expandedLayerIds: expandedLayerIds,
    hoveredElementId: hoveredElementId,
    activeSection: activeSection,
    editDiagnostics: editDiagnostics,
    pendingSourceEdits: pendingSourceEdits,
    sourcePreviews: sourcePreviews,
    conflicts: conflicts,
    undoStack: undoStack,
    redoStack: redoStack,
    hasElement: hasElement,
    properties: properties,
    filteredLayers: filteredLayers,
    visibleSections: visibleSections,
    propertyEditors: propertyEditors,
    denseRowContract: denseRowContract,
    largeControlContracts: largeControlContracts,
    isDirty: isDirty,
    displayMode: displayMode,
    flexDirection: flexDirection,
    selectionVisible: selectionVisible,
    propertyBindings: propertyBindings,
    availableVariables: availableVariables,
    variableBindingHistory: variableBindingHistory)

func hasCapability*(adapter: VectorAdapterContract;
    capability: VectorAdapterCapability): bool =
  capability in adapter.capabilities

func vectorLibrarySpike*(): seq[VectorLibraryCandidate] =
  ## Current M29 selection record. Browser editing uses Fabric for mature
  ## interaction primitives and SVGO for optimization in tooling/browser paths.
  @[
    VectorLibraryCandidate(
      name: "Fabric.js",
      version: "7.3.1",
      license: "MIT",
      backend: vbFabric,
      capabilities: @[
        vacSelection, vacHitTesting, vacTransformControls, vacDrawingTools,
        vacTextEditing, vacGrouping, vacLayerOrdering, vacSerialization,
        vacSvgImport, vacSvgExport
      ],
      runtimeNotes: "Canvas-backed browser object model with built-in selection, transforms, grouping, drawing tools, SVG import/export, and serialization.",
      interopNotes: "Loaded as a local UMD browser bundle and isolated behind isonim/editor/browser_vector_adapter.",
    selected: true,
    selectionReason: "Best coverage of interaction primitives without hand-rolled pointer geometry."),
    VectorLibraryCandidate(
      name: "Paper.js",
      version: "0.12.18",
      license: "MIT",
      backend: vbPaperJs,
      capabilities: @[vacPathEditing, vacPathBooleanOps, vacPathDataEditing,
        vacSerialization, vacSvgImport, vacSvgExport],
      runtimeNotes: "Supplemental path engine with official PathItem boolean operations and segment/pathData APIs.",
      interopNotes: "Loaded as a local browser bundle and used only through the supplemental path backend boundary; Fabric remains the canvas interaction backend.",
      selected: true,
      selectionReason: "Mature boolean/path-data operations without hand-rolled boolean algorithms or path geometry."),
    VectorLibraryCandidate(
      name: "SVGO",
      version: "4.0.1",
      license: "MIT",
      backend: vbFabric,
      capabilities: @[vacOptimization, vacSerialization],
      runtimeNotes: "Optimization library paired with Fabric export/import.",
      interopNotes: "Copied as a browser-capable bundle for future direct browser optimization; headless VM currently uses deterministic safe normalization.",
      selected: true,
      selectionReason: "Mature optimizer for SVG source cleanup."),
    VectorLibraryCandidate(
      name: "SVG.js plus plugins",
      version: "3.2.5",
      license: "MIT",
      backend: vbSvgJsPlugins,
      capabilities: @[vacSerialization, vacSvgImport, vacSvgExport],
      runtimeNotes: "DOM-native SVG manipulation is useful, but core package does not provide complete editor-grade selection, transform controls, drawing, grouping, and pointer geometry.",
      interopNotes: "Rejected as sole backend for M29; can remain a future supplemental DOM layer if needed.",
      selected: false,
      selectionReason: "Insufficient by itself for a mature full editor interaction stack."),
    VectorLibraryCandidate(
      name: "Method Draw / SVG-Edit family",
      version: "maintained forks vary",
      license: "MIT-compatible in common forks",
      backend: vbMethodDraw,
      capabilities: @[vacSelection, vacHitTesting, vacTransformControls,
        vacDrawingTools, vacPathEditing, vacTextEditing, vacGrouping,
        vacLayerOrdering, vacSvgImport, vacSvgExport],
      runtimeNotes: "Complete editor lineage, but harder to integrate as a small typed adapter and less aligned with the current Nim-generated shell.",
      interopNotes: "Credible future replacement if path-node editing becomes the dominant requirement.",
      selected: false,
      selectionReason: "Larger embedded app surface than needed for IsoNim's framework-owned VM contract.")
  ]

func selectedVectorAdapter*(): VectorAdapterContract =
  VectorAdapterContract(
    backend: vbFabric,
    libraryName: "Fabric.js",
    libraryVersion: "7.3.1",
    adapterModule: "isonim/editor/browser_vector_adapter",
    browserGlobal: "fabric",
    license: "MIT",
    capabilities: @[
      vacSelection, vacHitTesting, vacTransformControls, vacDrawingTools,
      vacTextEditing, vacGrouping, vacLayerOrdering, vacSerialization,
      vacSvgImport, vacSvgExport, vacAccessibilityMetadata, vacOptimization,
      vacPathEditing, vacPathDataEditing
    ],
    usesThirdPartyInteraction: true,
    unsupportedAdvancedOperations: @[
      "Arbitrary SVG clipping, masks, filters, and patterns are diagnosed before source commits until a mature adapter path preserves them.",
      "Boolean/path operations outside unite/subtract/intersect/exclude remain disabled until backed by Paper.js or another mature supplemental path library."
    ])

func selectedVectorPathBackend*(): VectorPathBackendContract =
  VectorPathBackendContract(
    backend: vbPaperJs,
    libraryName: "Paper.js",
    libraryVersion: "0.12.18",
    browserGlobal: "paper",
    license: "MIT",
    operations: @[vpboUnite, vpboSubtract, vpboIntersect, vpboExclude,
      vpboMoveSegment],
    adapterModule: "isonim/editor/browser_vector_adapter",
    sourceBacked: true)

func symbolSchemaKey(symbol: VectorSymbol): string =
  "symbols." & symbol.name.normalize & ".svg"

func sourceFor(symbol: VectorSymbol): VectorSourceOrigin =
  VectorSourceOrigin(
    symbolKey: symbol.name,
    schemaKey: symbol.symbolSchemaKey,
    sourceMapKey: symbol.symbolSchemaKey)

func defaultVectorA11y(symbol: VectorSymbol): VectorAccessibilityMeta =
  VectorAccessibilityMeta(
    title: symbol.name,
    desc: symbol.category & " vector symbol",
    ariaLabel: symbol.name,
    role: varSemantic,
    focusable: false)

func vectorAttr(source, name: string): string =
  let key = name & "=\""
  var cursor = 0
  while true:
    let start = source.find(key, cursor)
    if start < 0:
      return ""
    let boundaryOk = start == 0 or source[start - 1] in {' ', '<', '\t', '\n',
        '\r'}
    if boundaryOk:
      let valueStart = start + key.len
      let valueEnd = source.find("\"", valueStart)
      if valueEnd < 0:
        return ""
      return source[valueStart ..< valueEnd]
    cursor = start + key.len

func vectorFloatAttr(source, name: string; fallback: float): float =
  let raw = source.vectorAttr(name)
  if raw.len == 0:
    return fallback
  try:
    raw.parseFloat
  except ValueError:
    fallback

func strokeCapFromString(value: string): StrokeCapStyle =
  case value.toLowerAscii
  of "round": scRound
  of "square": scSquare
  else: scButt

func strokeJoinFromString(value: string): StrokeJoinStyle =
  case value.toLowerAscii
  of "round": sjRound
  of "bevel": sjBevel
  else: sjMiter

func rotationFromTransform(value: string): float =
  let lower = value.toLowerAscii.strip
  if not lower.startsWith("rotate("):
    return 0
  let start = lower.find("(")
  let stop = lower.find(")", start + 1)
  if start < 0 or stop < 0:
    return 0
  let parts = lower[start + 1 ..< stop].splitWhitespace
  if parts.len == 0:
    return 0
  try:
    parts[0].parseFloat
  except ValueError:
    0

func strokeCapName(value: StrokeCapStyle): string =
  case value
  of scRound: "round"
  of scSquare: "square"
  else: "butt"

func strokeJoinName(value: StrokeJoinStyle): string =
  case value
  of sjRound: "round"
  of sjBevel: "bevel"
  else: "miter"

func vectorObjectBase(id, name: string; kind: VectorShapeKind;
    source: VectorSourceOrigin; a11y: VectorAccessibilityMeta): VectorObject =
  VectorObject(id: id, name: name, kind: kind, layerId: "base",
    fill: "none", stroke: "currentColor", strokeWidth: 1, opacity: 1,
    strokeCap: scButt, strokeJoin: sjMiter, source: source, a11y: a11y)

func vectorNodeId(index: int): string =
  "node-" & $index

func defaultCheckPathNodes*(): seq[VectorPathNode] =
  @[
    VectorPathNode(id: "node-0", x: 4, y: 12, nodeType: ntCorner),
    VectorPathNode(id: "node-1", x: 9, y: 17, nodeType: ntCorner),
    VectorPathNode(id: "node-2", x: 20, y: 6, nodeType: ntCorner)
  ]

func pathTokens(pathData: string): seq[string] =
  var i = 0
  while i < pathData.len:
    let ch = pathData[i]
    if ch.isAlphaAscii:
      result.add $ch
      inc i
    elif ch in {' ', '\t', '\n', '\r', ','}:
      inc i
    elif ch in {'+', '-', '.', '0' .. '9'}:
      let start = i
      inc i
      while i < pathData.len:
        let next = pathData[i]
        if next in {'0' .. '9', '.'}:
          inc i
        elif next in {'e', 'E'}:
          inc i
          if i < pathData.len and pathData[i] in {'+', '-'}:
            inc i
        else:
          break
      result.add pathData[start ..< i]
    else:
      return @[]

func isPathCommand(token: string): bool =
  token.len == 1 and token[0].isAlphaAscii

func parsePathNumber(token: string; value: var float): bool =
  try:
    value = token.parseFloat
    true
  except ValueError:
    false

func pathNodesFromPathData*(pathData: string): seq[VectorPathNode] =
  ## Parse the subset the headless ViewModel can edit without losing fidelity.
  ## Unsupported SVG path syntax leaves pathNodes empty, preserving pathData.
  let tokens = pathData.pathTokens
  if tokens.len == 0:
    return @[]

  var pos = 0
  var command = '\0'
  var currentX = 0.0
  var currentY = 0.0
  var started = false
  var seenMove = false
  var nodes: seq[VectorPathNode] = @[]

  func atCommand(): bool =
    pos < tokens.len and tokens[pos].isPathCommand

  proc readNumber(value: var float): bool =
    if pos >= tokens.len or tokens[pos].isPathCommand:
      return false
    result = tokens[pos].parsePathNumber(value)
    inc pos

  proc addCorner(x, y: float) =
    nodes.add VectorPathNode(id: vectorNodeId(nodes.len), x: x, y: y,
      inX: x, inY: y, outX: x, outY: y, nodeType: ntCorner)
    currentX = x
    currentY = y
    started = true

  while pos < tokens.len:
    if tokens[pos].isPathCommand:
      command = tokens[pos][0]
      inc pos
    if command == '\0':
      return @[]

    case command
    of 'M', 'm':
      if seenMove:
        return @[]
      var x, y: float
      if not readNumber(x) or not readNumber(y):
        return @[]
      if command == 'm' and started:
        x += currentX
        y += currentY
      addCorner(x, y)
      seenMove = true
      command = if command == 'm': 'l' else: 'L'
    of 'L', 'l':
      while pos < tokens.len and not atCommand():
        var x, y: float
        if not readNumber(x) or not readNumber(y):
          return @[]
        if command == 'l':
          x += currentX
          y += currentY
        addCorner(x, y)
    of 'H', 'h':
      while pos < tokens.len and not atCommand():
        var x: float
        if not readNumber(x):
          return @[]
        if command == 'h':
          x += currentX
        addCorner(x, currentY)
    of 'V', 'v':
      while pos < tokens.len and not atCommand():
        var y: float
        if not readNumber(y):
          return @[]
        if command == 'v':
          y += currentY
        addCorner(currentX, y)
    of 'C', 'c':
      if not started or nodes.len == 0:
        return @[]
      while pos < tokens.len and not atCommand():
        var x1, y1, x2, y2, x, y: float
        if not readNumber(x1) or not readNumber(y1) or
            not readNumber(x2) or not readNumber(y2) or
            not readNumber(x) or not readNumber(y):
          return @[]
        if command == 'c':
          x1 += currentX
          y1 += currentY
          x2 += currentX
          y2 += currentY
          x += currentX
          y += currentY
        nodes[^1].outX = x1
        nodes[^1].outY = y1
        nodes[^1].nodeType = ntAsymmetric
        nodes.add VectorPathNode(id: vectorNodeId(nodes.len), x: x, y: y,
          inX: x2, inY: y2, outX: x, outY: y, nodeType: ntAsymmetric)
        currentX = x
        currentY = y
    else:
      return @[]

  if nodes.len < 2:
    return @[]
  nodes

func pathDataFromNodes*(nodes: seq[VectorPathNode]): string =
  if nodes.len == 0:
    return ""
  result = "M" & $nodes[0].x & " " & $nodes[0].y
  for i in 1 ..< nodes.len:
    let prev = nodes[i - 1]
    let node = nodes[i]
    if node.nodeType in {ntSmooth, ntAsymmetric} or
        prev.nodeType in {ntSmooth, ntAsymmetric}:
      result.add "C" & $prev.outX & " " & $prev.outY & " " &
        $node.inX & " " & $node.inY & " " & $node.x & " " & $node.y
    else:
      result.add "L" & $node.x & " " & $node.y

func pathDataForObject(obj: VectorObject): string =
  obj.pathData

func vectorDocumentFromSymbol*(symbol: VectorSymbol): VectorDocument =
  let source = sourceFor(symbol)
  let width = if symbol.width > 0: symbol.width else: 24.0
  let height = if symbol.height > 0: symbol.height else: 24.0
  VectorDocument(
    id: symbol.name.normalize,
    name: symbol.name,
    viewBox: "0 0 " & $width & " " & $height,
    width: width,
    height: height,
    layers: @[VectorLayer(id: "base", name: "Base", visible: true,
      locked: false, objectIds: @["path-1"])],
    objects: @[VectorObject(
      id: "path-1",
      name: symbol.name & " path",
      kind: vskPath,
      layerId: "base",
      x: 0,
      y: 0,
      width: width,
      height: height,
      pathData: "M4 12l5 5L20 6",
      pathNodes: defaultCheckPathNodes(),
      fill: "none",
      stroke: "currentColor",
      strokeWidth: 2,
      strokeCap: scRound,
      strokeJoin: sjRound,
      opacity: 1,
      source: source,
      a11y: defaultVectorA11y(symbol))],
    symbols: @[VectorSymbolDefinition(id: symbol.name.normalize,
      name: symbol.name,
      svgContent: symbol.svgContent,
      source: source,
      a11y: defaultVectorA11y(symbol))],
    selectedIds: @[],
    source: source,
    a11y: defaultVectorA11y(symbol))

func objectIndex(doc: VectorDocument; id: string): int =
  for i, item in doc.objects:
    if item.id == id:
      return i
  -1

func layerIndex(doc: VectorDocument; id: string): int =
  for i, layer in doc.layers:
    if layer.id == id:
      return i
  -1

func escapeSvg(value: string): string =
  value.replace("&", "&amp;").replace("\"", "&quot;").replace("<", "&lt;").
    replace(">", "&gt;")

type
  VectorTrailingRotation = object
    ## The last function of an SVG transform list when it is a
    ## ``rotate(<a> [<cx> <cy>])`` (SVG 1.1 "The transform attribute":
    ## https://www.w3.org/TR/SVG11/coords.html#TransformAttribute).
    found: bool
    prefix: string         ## the list before it, verbatim
    angle: float
    hasCenter: bool
    cx, cy: float

func vectorTrailingRotation(transform: string): VectorTrailingRotation =
  let list = transform.strip
  if not list.endsWith(")"):
    return
  let at = list.rfind("rotate(")
  if at < 0 or (at > 0 and list[at - 1] notin {' ', '\t', '\n', '\r', ',', ')'}):
    return
  let inner = list[at + "rotate(".len ..< list.len - 1]
  if '(' in inner or ')' in inner:
    return
  var numbers: seq[float] = @[]
  for part in inner.split({' ', '\t', '\n', '\r', ','}):
    if part.len == 0:
      continue
    try:
      numbers.add part.parseFloat
    except ValueError:
      return
  if numbers.len notin [1, 3]:
    return
  result.found = true
  result.prefix = list[0 ..< at].strip(leading = false,
    chars = {' ', '\t', '\n', '\r', ','})
  result.angle = numbers[0]
  if numbers.len == 3:
    result.hasCenter = true
    result.cx = numbers[1]
    result.cy = numbers[2]

func vectorKeptRotation(keptTransform: string): float =
  ## The rotation ``keptTransform`` ends with: the part of an object's
  ## ``rotation`` that the kept transform already applies.
  let trailing = keptTransform.vectorTrailingRotation
  if trailing.found: trailing.angle else: 0.0

func vectorObjectCenter(obj: VectorObject): tuple[x, y: float] =
  (obj.x + obj.width / 2, obj.y + obj.height / 2)

func vectorTransformAttribute(obj: VectorObject): string =
  ## The object's ``transform`` attribute: its kept transform, verbatim, and
  ## inside it the rest of its rotation, about the object's centre.
  let center = obj.vectorObjectCenter
  var list = obj.keptTransform
  let rotation = obj.rotation - list.vectorKeptRotation
  if rotation != 0:
    if list.len > 0:
      list.add " "
    list.add "rotate(" & $rotation & " " & $center.x & " " & $center.y & ")"
  if list.len == 0:
    return ""
  " transform=\"" & list & "\""

func vectorKeptAttribute(obj: VectorObject; name: string): string =
  for attribute in obj.keptAttributes:
    if attribute.name == name:
      return attribute.value

func vectorAttributeText(name, value: string): string =
  ## `` name="value"``: ``value`` as read (``vectorTagAttributes``) escaped
  ## so that reading the attribute again gives it back -- a tab or line
  ## break it holds is written as a character reference, since a literal
  ## one would be read as a space.
  " " & name & "=\"" & value.escapeSvg.replace("\t", "&#9;").
    replace("\n", "&#10;").replace("\r", "&#13;") & "\""

func vectorKeptAttributes(obj: VectorObject): string =
  ## The kept attributes but ``style`` (see ``vectorStyleAttribute``), in
  ## order, with the values they were read with.
  for attribute in obj.keptAttributes:
    if attribute.name != "style":
      result.add vectorAttributeText(attribute.name, attribute.value)

func vectorStyleAttribute(obj: VectorObject): string =
  ## The object's ``style``: the declarations kept from its content, then
  ## its blend mode.
  var style = obj.vectorKeptAttribute("style").strip(leading = false,
    chars = {' ', ';'})
  if obj.blendMode.len > 0:
    if style.len > 0:
      style.add ";"
    style.add "mix-blend-mode:" & obj.blendMode
  if style.len == 0:
    return ""
  vectorAttributeText("style", style)

func renderVectorObject(obj: VectorObject): string =
  let transform = obj.vectorTransformAttribute
  let commonPaint = " fill=\"" & obj.fill.escapeSvg & "\" stroke=\"" &
    obj.stroke.escapeSvg & "\" stroke-width=\"" & $obj.strokeWidth &
    "\" stroke-linecap=\"" & obj.strokeCap.strokeCapName &
    "\" stroke-linejoin=\"" & obj.strokeJoin.strokeJoinName &
    "\" opacity=\"" & $obj.opacity & "\""
  let dash =
    if obj.dashArray.len > 0: " stroke-dasharray=\"" &
        obj.dashArray.escapeSvg & "\""
    else: ""
  let blend = obj.vectorStyleAttribute
  let kept = obj.vectorKeptAttributes
  case obj.kind
  of vskRect:
    "<rect id=\"" & obj.id.escapeSvg & "\" x=\"" & $obj.x & "\" y=\"" & $obj.y &
      "\" width=\"" & $obj.width & "\" height=\"" & $obj.height &
      "\"" & commonPaint & dash & transform & blend & kept & " />"
  of vskEllipse:
    "<ellipse id=\"" & obj.id.escapeSvg & "\" cx=\"" & $(obj.x + obj.width / 2) &
      "\" cy=\"" & $(obj.y + obj.height / 2) & "\" rx=\"" & $(obj.width / 2) &
      "\" ry=\"" & $(obj.height / 2) & "\"" & commonPaint & dash & transform &
      blend & kept & " />"
  of vskLine:
    # A line encloses no area, so its fill draws nothing; its opacity does.
    let opacity =
      if obj.opacity != 1: " opacity=\"" & $obj.opacity & "\"" else: ""
    "<line id=\"" & obj.id.escapeSvg & "\" x1=\"" & $obj.x & "\" y1=\"" & $obj.y &
      "\" x2=\"" & $(obj.x + obj.width) & "\" y2=\"" & $(obj.y + obj.height) &
      "\" fill=\"none\" stroke=\"" & obj.stroke.escapeSvg &
      "\" stroke-width=\"" & $obj.strokeWidth & "\" stroke-linecap=\"" &
      obj.strokeCap.strokeCapName & "\" stroke-linejoin=\"" &
      obj.strokeJoin.strokeJoinName & "\"" & opacity & dash & transform & blend &
      kept & " />"
  of vskPolygon, vskStar:
    "<path id=\"" & obj.id.escapeSvg & "\" d=\"" & obj.pathDataForObject.escapeSvg &
      "\"" & commonPaint & dash & transform & blend & kept & " />"
  of vskText:
    "<text id=\"" & obj.id.escapeSvg & "\" x=\"" & $obj.x & "\" y=\"" & $obj.y &
      "\" fill=\"" & obj.fill.escapeSvg & "\"" & transform & kept & ">" &
      obj.text.escapeSvg & "</text>"
  of vskGroup:
    # The group draws nothing itself: its members stay objects of their
    # layer, and the group names them so that loading the content gives
    # the group back.
    let members =
      if obj.children.len > 0:
        " data-children=\"" & obj.children.mapIt(it.escapeSvg).join(" ") & "\""
      else: ""
    "<g id=\"" & obj.id.escapeSvg & "\"" & members & transform & kept & "></g>"
  of vskSymbolUse:
    # ``href`` (SVG 2), unless a kept ``xlink:href`` already names the
    # same symbol.
    let href =
      if obj.vectorKeptAttribute("xlink:href") == "#" & obj.symbolRef: ""
      else: " href=\"#" & obj.symbolRef.escapeSvg & "\""
    let size =
      if obj.width > 0 and obj.height > 0:
        " width=\"" & $obj.width & "\" height=\"" & $obj.height & "\""
      else: ""
    "<use id=\"" & obj.id.escapeSvg & "\"" & href & " x=\"" & $obj.x &
      "\" y=\"" & $obj.y & "\"" & size & transform & kept & " />"
  of vskPath:
    "<path id=\"" & obj.id.escapeSvg & "\" d=\"" & obj.pathDataForObject.escapeSvg &
      "\"" & commonPaint & dash & transform & blend & kept & " />"

func vectorElementStart(svg, name: string; start: int): int =
  ## Where the next ``<name`` element tag begins at or after ``start``
  ## (``<defs`` but not ``<defsx``), or -1.
  var cursor = start
  while true:
    let at = svg.find("<" & name, cursor)
    if at < 0:
      return -1
    let after = at + name.len + 1
    if after >= svg.len or svg[after] in {' ', '\t', '\n', '\r', '>', '/'}:
      return at
    cursor = after

func vectorElementEnd(svg, name: string; start: int): int =
  ## The index of the ``>`` that ends the ``<name`` element whose tag begins
  ## at ``start``: the end of its own tag when it closes itself, otherwise
  ## of its matching ``</name>``, counting nested ``<name`` elements. -1
  ## when the element is not closed.
  let openEnd = svg.find(">", start)
  if openEnd < 0:
    return -1
  if svg[openEnd - 1] == '/':
    return openEnd
  var depth = 1
  var cursor = openEnd + 1
  while true:
    let close = svg.find("</" & name, cursor)
    if close < 0:
      return -1
    let nested = svg.vectorElementStart(name, cursor)
    if nested >= 0 and nested < close:
      let nestedEnd = svg.find(">", nested)
      if nestedEnd < 0:
        return -1
      if svg[nestedEnd - 1] != '/':
        inc depth
      cursor = nestedEnd + 1
    else:
      let closeEnd = svg.find(">", close)
      if closeEnd < 0:
        return -1
      dec depth
      if depth == 0:
        return closeEnd
      cursor = closeEnd + 1

func vectorDefinitionSpans(svg: string): seq[tuple[start, stop: int]] =
  ## The outermost ``<defs>`` and ``<symbol>`` elements of ``svg``, in
  ## order. Their contents are definitions -- gradients, symbols and shapes
  ## drawn only where something refers to them -- not shapes of the symbol
  ## itself (SVG 2 "Structural elements":
  ## https://www.w3.org/TR/SVG2/struct.html#Head). An element that is not
  ## closed ends the list: what follows it is read as shapes, as before.
  var cursor = 0
  while cursor < svg.len:
    var start = -1
    var name = ""
    for candidate in ["defs", "symbol"]:
      let at = svg.vectorElementStart(candidate, cursor)
      if at >= 0 and (start < 0 or at < start):
        start = at
        name = candidate
    if start < 0:
      break
    let stop = svg.vectorElementEnd(name, start)
    if stop < 0:
      break
    result.add (start: start, stop: stop)
    cursor = stop + 1

func vectorDefinitions(svg: string; written: seq[string] = @[]): string =
  ## The definitions ``svg`` holds, verbatim and in order, except a
  ## ``<symbol>`` whose (escaped) id is in ``written``: the export writes
  ## that symbol from the document's own list, so keeping the copy the
  ## previous export left in the content would give its id twice, one more
  ## time with every edit, and would keep the old copy beside a changed one.
  for span in svg.vectorDefinitionSpans:
    let element = svg[span.start .. span.stop]
    if written.len > 0 and element.startsWith("<symbol"):
      let openEnd = element.find(">")
      if openEnd >= 0 and element[0 .. openEnd].vectorAttr("id") in written:
        continue
    result.add element

func renderVectorDefs(doc: VectorDocument; carried = "";
    defined: seq[string] = @[]): string =
  ## The gradients the objects paint with that the symbol's content does
  ## not define already: neither one of ``defined`` (the ids of the
  ## gradients the content defines, as read) nor an ``id="..."`` written
  ## in ``carried`` (the definitions kept from the content). The content's
  ## own definition is written back as it is, so writing one here too
  ## would give its id twice, and a linear gradient written under a radial
  ## gradient's id would change the paint.
  var defs = ""
  for obj in doc.objects:
    let idAttr = "id=\"" & obj.gradient.escapeSvg & "\""
    if obj.gradient.len > 0 and obj.gradient notin defined and
        defs.find(idAttr) < 0 and carried.find(idAttr) < 0:
      defs.add "<linearGradient id=\"" & obj.gradient.escapeSvg &
        "\" x1=\"0%\" y1=\"0%\" x2=\"100%\" y2=\"100%\">" &
        "<stop offset=\"0%\" stop-color=\"#60A5FA\" />" &
        "<stop offset=\"100%\" stop-color=\"#1D4ED8\" />" &
        "</linearGradient>"
  if defs.len == 0:
    return ""
  "<defs>" & defs & "</defs>"

func optimizeVectorSvg*(svg: string): string =
  ## ``svg`` with the whitespace that says nothing removed, so the content a
  ## vector commit writes does not depend on how its source was laid out.
  ##
  ## Only whitespace XML itself ignores is rewritten: a text between two
  ## pieces of markup that is nothing but whitespace is dropped, and inside
  ## a tag each run of whitespace between its name and attributes becomes
  ## one space. Inside an attribute value a tab or line break becomes a
  ## space (a CR LF pair one space), which is how XML reads it
  ## (https://www.w3.org/TR/xml/#AVNormalize and
  ## https://www.w3.org/TR/xml/#sec-line-ends); the line break may be the
  ## only separator between two numbers of path data, a point list or a
  ## transform list, so it is never deleted. Runs of spaces inside a value
  ## are kept. Every other text, comment, CDATA section and processing
  ## instruction is written as it is. Normalising the result again leaves it
  ## as it is.
  const whitespace = {' ', '\t', '\n', '\r'}
  var i = 0
  while i < svg.len:
    if svg[i] != '<':
      # A text, up to the next markup: kept as written unless it is only
      # whitespace, which lays out the elements around it.
      var stop = svg.find('<', i)
      if stop < 0:
        stop = svg.len
      for j in i ..< stop:
        if svg[j] notin whitespace:
          result.add svg[i ..< stop]
          break
      i = stop
    elif svg.continuesWith("<!--", i) or svg.continuesWith("<![CDATA[", i) or
        svg.continuesWith("<?", i):
      # A comment, a CDATA section or a processing instruction, verbatim:
      # what looks like markup or a quote inside it is neither, so an
      # apostrophe in an instruction does not open a value that would run
      # on into the content after it.
      let (opener, terminator) =
        if svg[i + 1] == '?': ("<?", "?>")
        elif svg[i + 2] == '-': ("<!--", "-->")
        else: ("<![CDATA[", "]]>")
      let stop = svg.find(terminator, i + opener.len)
      let next = if stop < 0: svg.len else: stop + terminator.len
      result.add svg[i ..< next]
      i = next
    else:
      # A tag, up to its ``>`` outside quoted attribute values.
      var quote = '\0'
      while i < svg.len:
        let c = svg[i]
        if quote != '\0':
          if c == quote:
            quote = '\0'
            result.add c
          elif c == '\r':
            result.add ' '
            if i + 1 < svg.len and svg[i + 1] == '\n':
              inc i
          elif c in {'\t', '\n'}:
            result.add ' '
          else:
            result.add c
          inc i
        elif c in whitespace:
          while i < svg.len and svg[i] in whitespace:
            inc i
          result.add ' '
        else:
          result.add c
          inc i
          if c in {'"', '\''}:
            quote = c
          elif c == '>':
            break

type
  VectorSvgAttributes = seq[tuple[name, value: string]]

  VectorReadFrameKind = enum
    vrfLayer      ## a layer the editor wrote (``<g data-layer>``)
    vrfWrapper    ## a ``<g>`` whose properties its members take over
    vrfObject     ## an element read as an object; its children are not
    vrfSkipped    ## definitions, or an element reported as not kept

  VectorReadFrame = object
    name: string
    kind: VectorReadFrameKind
    label: string                    ## the element, for a report
    inherited: VectorSvgAttributes   ## inheritable properties in effect
    pushed: VectorSvgAttributes      ## the part of them enclosing groups set
    transform: string                ## enclosing groups' transforms

  VectorSvgReading = object
    ## What a symbol's content holds, as the vector document reads it
    ## (``readVectorSvgContent``).
    rootAttributes: VectorSvgAttributes
    hasTitle, hasDesc: bool
    title, desc: string
    carried: seq[string]   ## comments and metadata, verbatim
    layers: seq[VectorLayer]
    objects: seq[VectorObject]
    unkept: seq[string]    ## what neither an object nor a kept part holds
    definitions: seq[string]
      ## The gradients outside ``<defs>``, verbatim: definitions too, since
      ## they are never drawn.
    gradientIds: seq[string]
      ## The ids of the ``linearGradient`` and ``radialGradient`` elements
      ## the content defines, wherever they are.

const
  vectorPaintProperties = ["fill", "stroke", "stroke-width",
    "stroke-linecap", "stroke-linejoin", "stroke-dasharray"]
    ## The inheritable properties an object models.
  vectorInheritableProperties = ["clip-rule", "color", "color-interpolation",
    "color-interpolation-filters", "color-rendering", "cursor", "direction",
    "fill", "fill-opacity", "fill-rule", "font", "font-family", "font-size",
    "font-size-adjust", "font-stretch", "font-style", "font-variant",
    "font-weight", "glyph-orientation-horizontal",
    "glyph-orientation-vertical", "image-rendering", "letter-spacing",
    "marker", "marker-end", "marker-mid", "marker-start", "paint-order",
    "pointer-events", "shape-rendering", "stroke", "stroke-dasharray",
    "stroke-dashoffset", "stroke-linecap", "stroke-linejoin",
    "stroke-miterlimit", "stroke-opacity", "stroke-width", "text-anchor",
    "text-rendering", "visibility", "word-spacing", "writing-mode"]
    ## The properties an element passes to its children (SVG 1.1 "Property
    ## Index", the "Inherited" column:
    ## https://www.w3.org/TR/SVG11/propidx.html).
  vectorRootAttributesWritten = ["xmlns", "viewBox", "width", "height",
    "role", "aria-label"]
    ## The root attributes the export writes from the document itself.

func vectorAttributeValue(attributes: VectorSvgAttributes;
    name: string): tuple[found: bool, value: string] =
  for attribute in attributes:
    if attribute.name == name:
      return (true, attribute.value)

func setVectorAttribute(attributes: var VectorSvgAttributes;
    name, value: string) =
  for attribute in attributes.mitems:
    if attribute.name == name:
      attribute.value = value
      return
  attributes.add (name: name, value: value)

func vectorTagEnd(svg: string; start: int): int =
  ## The ``>`` that ends the tag beginning at ``start``, outside quoted
  ## attribute values, or -1.
  var quote = '\0'
  for i in start + 1 ..< svg.len:
    let c = svg[i]
    if quote != '\0':
      if c == quote:
        quote = '\0'
    elif c in {'"', '\''}:
      quote = c
    elif c == '>':
      return i
  -1

func vectorTagName(tag: string): string =
  var i = 1
  while i < tag.len and tag[i] notin {' ', '\t', '\n', '\r', '/', '>'}:
    result.add tag[i]
    inc i

type
  VectorReference = object
    ## An XML reference in a text: ``&name;``, ``&#n;`` or ``&#xh;``.
    defined: bool      ## XML defines it without a document type declaration
    text: string       ## the reference as written
    character: string  ## the character it stands for, in UTF-8
    stop: int          ## the index after it

const vectorReferenceMaxLength = 12
  ## Longer than any reference XML defines (``&#x10FFFF;``, ``&#1114111;``),
  ## so the scan for a reference's ``;`` stays bounded.

func vectorReferenceAt(text: string; start: int): VectorReference =
  ## The reference that begins with the ``&`` at ``text[start]``. Without a
  ## document type declaration XML defines only its five predefined
  ## entities and character references to the characters it allows (XML
  ## 1.0 "Character and Entity References" and "Characters":
  ## https://www.w3.org/TR/xml/#sec-references,
  ## https://www.w3.org/TR/xml/#charsets).
  let limit = min(text.len, start + vectorReferenceMaxLength)
  var stop = -1
  for i in start + 1 ..< limit:
    if text[i] == ';':
      stop = i
      break
  if stop < 0:
    result.text = text[start ..< limit]
    result.stop = start + 1
    return
  result.text = text[start .. stop]
  result.stop = stop + 1
  let name = text[start + 1 ..< stop]
  case name
  of "amp": result.character = "&"
  of "lt": result.character = "<"
  of "gt": result.character = ">"
  of "quot": result.character = "\""
  of "apos": result.character = "'"
  else:
    if name.len > 1 and name[0] == '#':
      let hex = name[1] in {'x', 'X'}
      let digits = name[(if hex: 2 else: 1) .. ^1]
      if digits.len > 0 and
          digits.allIt(it in (if hex: HexDigits else: Digits)):
        var code = -1
        try:
          code = if hex: parseHexInt(digits) else: parseInt(digits)
        except ValueError:
          discard
        if code in [0x9, 0xA, 0xD] or code in 0x20 .. 0xD7FF or
            code in 0xE000 .. 0xFFFD or code in 0x10000 .. 0x10FFFF:
          result.character = Rune(code).toUTF8
  result.defined = result.character.len > 0

func unescapeVectorText(text: string): string =
  ## ``text`` with each reference replaced by the character it stands for.
  ## A reference XML does not define is left as written.
  var i = 0
  while i < text.len:
    if text[i] == '&':
      let reference = text.vectorReferenceAt(i)
      if reference.defined:
        result.add reference.character
        i = reference.stop
        continue
    result.add text[i]
    inc i

func vectorUndefinedReference(text: string): string =
  ## The first reference in ``text`` that XML does not define, as written,
  ## or "" when there is none. The content cannot be written back exactly
  ## with one: the character it stands for is unknown.
  var i = text.find('&')
  while i >= 0:
    let reference = text.vectorReferenceAt(i)
    if not reference.defined:
      return reference.text
    i = text.find('&', reference.stop)

func vectorTagAttributes(tag: string): VectorSvgAttributes =
  ## The attributes of the start tag ``tag``, in order, with their values
  ## as XML reads them: a literal tab or line break is a space and each
  ## reference is the character it stands for (XML 1.0 "Attribute-Value
  ## Normalization": https://www.w3.org/TR/xml/#AVNormalize). A reference
  ## XML does not define is left as written; ``vectorUndefinedReference``
  ## names it.
  var i = 1 + tag.vectorTagName.len
  while i < tag.len:
    while i < tag.len and tag[i] in {' ', '\t', '\n', '\r'}:
      inc i
    if i >= tag.len or tag[i] in {'/', '>'}:
      break
    var name = ""
    while i < tag.len and tag[i] notin {'=', ' ', '\t', '\n', '\r', '/', '>'}:
      name.add tag[i]
      inc i
    while i < tag.len and tag[i] in {' ', '\t', '\n', '\r'}:
      inc i
    var value = ""
    if i < tag.len and tag[i] == '=':
      inc i
      while i < tag.len and tag[i] in {' ', '\t', '\n', '\r'}:
        inc i
      if i < tag.len and tag[i] in {'"', '\''}:
        let quote = tag[i]
        inc i
        while i < tag.len and tag[i] != quote:
          value.add tag[i]
          inc i
        inc i
      else:
        while i < tag.len and tag[i] notin {' ', '\t', '\n', '\r', '>'}:
          value.add tag[i]
          inc i
    if name.len > 0:
      for c in value.mitems:
        if c in {'\t', '\n', '\r'}:
          c = ' '
      result.add (name: name, value: value.unescapeVectorText)
    else:
      inc i

func vectorStyleDeclarations(style: string): VectorSvgAttributes =
  ## The declarations of a ``style`` attribute, names lower-cased.
  for declaration in style.split(';'):
    let colon = declaration.find(':')
    if colon <= 0:
      continue
    result.add (name: declaration[0 ..< colon].strip.toLowerAscii,
      value: declaration[colon + 1 .. ^1].strip)

func vectorLength(value: string; number: var float): bool =
  ## ``value`` as a number in user units (a bare number, or one in ``px``).
  var text = value.strip
  if text.endsWith("px"):
    text = text[0 ..< text.len - 2]
  if text.len == 0:
    return false
  try:
    number = text.parseFloat
    true
  except ValueError:
    false

func vectorElementLabel(name: string; attributes: VectorSvgAttributes): string =
  let id = attributes.vectorAttributeValue("id")
  if id.found: "<" & name & " id=\"" & id.value & "\">" else: "<" & name & ">"

func vectorOwnProperties(attributes: VectorSvgAttributes): VectorSvgAttributes =
  ## The presentation properties an element sets itself: its attributes,
  ## overridden by the declarations of its ``style``.
  result = attributes.filterIt(it.name != "style")
  let style = attributes.vectorAttributeValue("style")
  if style.found:
    for declaration in style.value.vectorStyleDeclarations:
      result.setVectorAttribute(declaration.name, declaration.value)

func vectorInheritedFrom(parent: VectorSvgAttributes;
    own: VectorSvgAttributes): VectorSvgAttributes =
  ## The inheritable properties in effect inside an element with ``own``
  ## properties, whose parent has ``parent`` in effect.
  result = parent
  for property in own:
    if property.name in vectorInheritableProperties and
        property.value != "inherit":
      result.setVectorAttribute(property.name, property.value)

func vectorResolvedProperty(own, inherited: VectorSvgAttributes;
    name, initial: string; inherits: bool): string =
  ## A property's value: the element's own, else the inherited one when the
  ## property inherits, else its initial value.
  let mine = own.vectorAttributeValue(name)
  if mine.found and mine.value != "inherit":
    return mine.value
  if inherits:
    let fromParent = inherited.vectorAttributeValue(name)
    if fromParent.found:
      return fromParent.value
  initial

func vectorLengthAttribute(attributes: VectorSvgAttributes; name: string;
    initial: float; label: string; unkept: var seq[string]): float =
  ## A length attribute's value, ``initial`` when it is absent; a value
  ## that is not a number in user units is named in ``unkept``.
  let raw = attributes.vectorAttributeValue(name)
  result = initial
  if raw.found and not raw.value.vectorLength(result):
    unkept.add "the " & name & " value '" & raw.value & "' of " & label
    result = initial

func vectorObjectFromElement(name: string; attributes: VectorSvgAttributes;
    frame: VectorReadFrame; index: int;
    unkept: var seq[string]): VectorObject =
  ## The object an element is read as. Its paint is resolved -- its own,
  ## else inherited, else SVG's initial value -- since the export writes it
  ## explicitly; everything else of it is kept (``keptAttributes``,
  ## ``keptTransform``). What it cannot hold exactly is named in ``unkept``.
  let label = vectorElementLabel(name, attributes)
  let id = attributes.vectorAttributeValue("id")
  result = vectorObjectBase(if id.found: id.value else: "import-" & $index,
    if id.found: id.value else: "import-" & $index, vskPath,
    VectorSourceOrigin(), VectorAccessibilityMeta())
  let own = attributes.vectorOwnProperties
  template property(name, initial: string; inherits = true): string =
    vectorResolvedProperty(own, frame.inherited, name, initial, inherits)
  template length(attribute: string; initial: float): float =
    vectorLengthAttribute(attributes, attribute, initial, label, unkept)

  var modeled = @["id", "style", "transform"]
  case name
  of "rect":
    result.kind = vskRect
    result.x = length("x", 0)
    result.y = length("y", 0)
    result.width = length("width", 0)
    result.height = length("height", 0)
    modeled.add ["x", "y", "width", "height"]
  of "circle":
    let r = length("r", 0)
    result.kind = vskEllipse
    result.x = length("cx", 0) - r
    result.y = length("cy", 0) - r
    result.width = r * 2
    result.height = r * 2
    modeled.add ["cx", "cy", "r"]
  of "ellipse":
    let rx = length("rx", 0)
    let ry = length("ry", 0)
    result.kind = vskEllipse
    result.x = length("cx", 0) - rx
    result.y = length("cy", 0) - ry
    result.width = rx * 2
    result.height = ry * 2
    modeled.add ["cx", "cy", "rx", "ry"]
  of "line":
    let x1 = length("x1", 0)
    let y1 = length("y1", 0)
    result.kind = vskLine
    result.x = x1
    result.y = y1
    result.width = length("x2", 0) - x1
    result.height = length("y2", 0) - y1
    modeled.add ["x1", "y1", "x2", "y2"]
  of "polygon", "polyline":
    # The same outline as a path: a polygon closes it, a polyline does not,
    # and both are filled as if closed (SVG 1.1 "Basic Shapes":
    # https://www.w3.org/TR/SVG11/shapes.html#PolylineElement).
    var numbers: seq[string] = @[]
    for part in attributes.vectorAttributeValue("points").value.split(
        {' ', '\t', '\n', '\r', ','}):
      if part.len > 0:
        numbers.add part
    var data = ""
    var pointsOk = numbers.len >= 2 and numbers.len mod 2 == 0
    for i in countup(0, numbers.len - 2, 2):
      var x, y: float
      if not numbers[i].vectorLength(x) or not numbers[i + 1].vectorLength(y):
        pointsOk = false
        break
      data.add (if i == 0: "M" else: "L") & numbers[i] & " " & numbers[i + 1]
    if not pointsOk:
      unkept.add "the points of " & label
    if name == "polygon" and data.len > 0:
      data.add "Z"
    result.kind = vskPath
    result.pathData = data
    if data.len > 0:
      result.pathNodes = data.pathNodesFromPathData
    modeled.add "points"
  of "use":
    let href = attributes.vectorAttributeValue("href")
    let xlink = attributes.vectorAttributeValue("xlink:href")
    let reference = if href.found: href.value else: xlink.value
    result.kind = vskSymbolUse
    if reference.startsWith("#") and reference.len > 1:
      result.symbolRef = reference[1 .. ^1]
    else:
      unkept.add "the reference '" & reference & "' of " & label
    result.x = length("x", 0)
    result.y = length("y", 0)
    result.width = length("width", 0)
    result.height = length("height", 0)
    modeled.add ["href", "x", "y", "width", "height"]
  of "g":
    # An empty group: what the editor writes for a group object, whose
    # members stay objects of their layer.
    result.kind = vskGroup
    for member in attributes.vectorAttributeValue("data-children").value.split(' '):
      if member.len > 0:
        result.children.add member
    modeled.add "data-children"
  else:
    result.kind = vskPath
    result.pathData = attributes.vectorAttributeValue("d").value
    if result.pathData.len > 0:
      result.pathNodes = result.pathData.pathNodesFromPathData
    modeled.add "d"

  if result.kind in {vskRect, vskEllipse, vskLine, vskPath}:
    result.fill = property("fill", "black")
    result.stroke = property("stroke", "none")
    let strokeWidth = property("stroke-width", "1")
    if not strokeWidth.vectorLength(result.strokeWidth):
      unkept.add "the stroke-width value '" & strokeWidth & "' of " & label
      result.strokeWidth = 1
    let dash = property("stroke-dasharray", "none")
    result.dashArray = if dash == "none": "" else: dash
    let cap = property("stroke-linecap", "butt")
    if cap.toLowerAscii notin ["butt", "round", "square"]:
      unkept.add "the stroke-linecap value '" & cap & "' of " & label
    result.strokeCap = cap.strokeCapFromString
    let join = property("stroke-linejoin", "miter")
    if join.toLowerAscii notin ["miter", "round", "bevel"]:
      unkept.add "the stroke-linejoin value '" & join & "' of " & label
    result.strokeJoin = join.strokeJoinFromString
    let opacity = property("opacity", "1", inherits = false)
    try:
      result.opacity =
        if opacity.endsWith("%"): opacity[0 ..< opacity.len - 1].parseFloat / 100
        else: opacity.parseFloat
    except ValueError:
      unkept.add "the opacity value '" & opacity & "' of " & label
      result.opacity = 1
    result.blendMode = property("mix-blend-mode", "", inherits = false)
    if result.blendMode == "normal" and
        not own.vectorAttributeValue("mix-blend-mode").found:
      result.blendMode = ""
    modeled.add ["fill", "stroke", "stroke-width", "stroke-dasharray",
      "stroke-linecap", "stroke-linejoin", "opacity", "mix-blend-mode"]

  # The element's other attributes, and the declarations of its style the
  # object does not model, are kept as they are.
  for attribute in attributes:
    if attribute.name notin modeled:
      result.keptAttributes.add attribute
  let style = attributes.vectorAttributeValue("style")
  if style.found:
    var keptStyle: seq[string] = @[]
    for declaration in style.value.vectorStyleDeclarations:
      if declaration.name notin modeled:
        keptStyle.add declaration.name & ":" & declaration.value
    if keptStyle.len > 0:
      result.keptAttributes.add (name: "style", value: keptStyle.join(";"))
  # An inheritable property an enclosing group set and the object does not
  # model or set itself goes with it, since the group is not written.
  for property in frame.pushed:
    if (result.kind notin {vskRect, vskEllipse, vskLine, vskPath} or
        property.name notin vectorPaintProperties) and
        not own.vectorAttributeValue(property.name).found:
      result.keptAttributes.add property

  # The transform: a rotation about the object's centre (what the editor
  # writes) is its rotation; anything else is kept verbatim, inside the
  # enclosing groups' transforms.
  let ownTransform = attributes.vectorAttributeValue("transform").value.strip
  var kept = frame.transform
  var rotation = 0.0
  let trailing = ownTransform.vectorTrailingRotation
  let center = result.vectorObjectCenter
  let aboutCenter = trailing.found and
    (if trailing.hasCenter:
      abs(trailing.cx - center.x) < 1e-9 and abs(trailing.cy - center.y) < 1e-9
    else:
      abs(center.x) < 1e-9 and abs(center.y) < 1e-9)
  let ownKept = if aboutCenter: trailing.prefix else: ownTransform
  if ownKept.len > 0:
    kept = if kept.len > 0: kept & " " & ownKept else: ownKept
  rotation = kept.vectorKeptRotation
  if aboutCenter:
    rotation += trailing.angle
  result.keptTransform = kept
  result.rotation = rotation

const vectorGradientElements = ["linearGradient", "radialGradient"]
  ## The paint servers an object's gradient paint names (SVG 2 "Paint
  ## Servers": https://www.w3.org/TR/SVG2/pservers.html).

func vectorPaintReference(paint: string): string =
  ## The id a paint refers to, or "" when it refers to none. A paint that
  ## refers to a paint server is ``url(#id)``, the URL optionally quoted,
  ## optionally followed by a fallback (SVG 2 "Specifying paint":
  ## https://www.w3.org/TR/SVG2/painting.html#SpecifyingPaint; CSS "URLs":
  ## https://www.w3.org/TR/css-values-4/#urls).
  let text = paint.strip
  if not text.toLowerAscii.startsWith("url("):
    return ""
  let close = text.find(')')
  if close < 0:
    return ""
  var url = text[4 ..< close].strip
  if url.len >= 2 and url[0] in {'"', '\''} and url[^1] == url[0]:
    url = url[1 ..< url.len - 1]
  if url.len > 1 and url[0] == '#':
    url[1 .. ^1]
  else:
    ""

func readVectorSvgContent(svg: string): VectorSvgReading =
  ## Read a symbol's content -- one ``<svg>`` element -- as the vector
  ## document holds it: its root attributes, its title and description, its
  ## layers and their objects, in drawing order, and the comments and
  ## metadata it carries. A ``<g>`` the editor wrote for a layer is that
  ## layer; any other ``<g>`` with members passes its inheritable properties
  ## and its transform to them and is not itself kept, so an attribute of it
  ## that does not pass to its members is reported. Definitions (``<defs>``,
  ## ``<symbol>``) are skipped; the export keeps them verbatim. Everything
  ## that would not be written back is named in ``unkept``.
  let rootStart = svg.vectorElementStart("svg", 0)
  if rootStart < 0:
    result.unkept.add "content outside an <svg> element"
    return
  # Before the root: the XML declaration and a document type declaration
  # say nothing about the drawing unless they name an encoding other than
  # UTF-8 or declare entities; comments are carried.
  var cursor = 0
  while cursor < rootStart:
    if svg[cursor] in {' ', '\t', '\n', '\r'}:
      inc cursor
    elif svg.continuesWith("<!--", cursor):
      let stop = svg.find("-->", cursor + 4)
      if stop < 0 or stop > rootStart:
        result.unkept.add "content before the <svg> element"
        break
      result.carried.add svg[cursor .. stop + 2]
      cursor = stop + 3
    elif svg.continuesWith("<?xml", cursor):
      let stop = svg.find("?>", cursor)
      if stop < 0 or stop > rootStart:
        result.unkept.add "content before the <svg> element"
        break
      let encoding = svg[cursor .. stop + 1].vectorTagAttributes.
        vectorAttributeValue("encoding")
      if encoding.found and encoding.value.toLowerAscii notin ["utf-8", "utf8"]:
        result.unkept.add "the XML declaration's encoding '" &
          encoding.value & "'"
      cursor = stop + 2
    elif svg.continuesWith("<!DOCTYPE", cursor):
      let stop = svg.vectorTagEnd(cursor)
      if stop < 0 or stop > rootStart or '[' in svg[cursor .. stop]:
        result.unkept.add "the document type declaration"
        break
      cursor = stop + 1
    else:
      result.unkept.add "content before the <svg> element"
      break
  let rootEnd = svg.vectorTagEnd(rootStart)
  if rootEnd < 0:
    result.unkept.add "an <svg> element that is not closed"
    return
  let rootTag = svg[rootStart .. rootEnd]
  result.rootAttributes = rootTag.vectorTagAttributes
  template reportUndefinedReference(raw, place: string) =
    let undefinedReference = raw.vectorUndefinedReference
    if undefinedReference.len > 0:
      result.unkept.add "the reference '" & undefinedReference & "' in " & place
  reportUndefinedReference(rootTag, "the <svg> element")
  for name in ["width", "height"]:
    let size = result.rootAttributes.vectorAttributeValue(name)
    var number = 0.0
    if size.found and not size.value.vectorLength(number):
      result.unkept.add "the " & name & " value '" & size.value &
        "' of the <svg> element"
  let role = result.rootAttributes.vectorAttributeValue("role")
  if role.found and role.value notin ["img", "presentation", "none"]:
    result.unkept.add "the role '" & role.value & "' of the <svg> element"
  let rootInherited = newSeq[tuple[name, value: string]]().vectorInheritedFrom(
    result.rootAttributes.vectorOwnProperties)
  var frames: seq[VectorReadFrame] = @[]
  var index = 0
  var ids = initTable[string, bool]()
  var closed = rootTag.endsWith("/>")
  cursor = rootEnd + 1

  template current(): VectorReadFrame =
    if frames.len > 0: frames[^1]
    else: VectorReadFrame(name: "svg", kind: vrfWrapper,
      inherited: rootInherited)

  var layer = -1
  while not closed and cursor < svg.len:
    let lt = svg.find('<', cursor)
    if lt < 0:
      break
    cursor = lt
    if svg.continuesWith("<!--", cursor):
      let stop = svg.find("-->", cursor + 4)
      if stop < 0:
        result.unkept.add "a comment that is not closed"
        return
      if frames.len == 0 or frames[^1].kind != vrfSkipped:
        result.carried.add svg[cursor .. stop + 2]
      cursor = stop + 3
      continue
    if svg.continuesWith("<![CDATA[", cursor):
      let stop = svg.find("]]>", cursor)
      if stop < 0:
        result.unkept.add "a CDATA section that is not closed"
        return
      cursor = stop + 3
      continue
    if svg.continuesWith("<?", cursor) or svg.continuesWith("<!", cursor):
      let stop = svg.vectorTagEnd(cursor)
      if stop < 0:
        result.unkept.add "markup that is not closed"
        return
      if frames.len == 0 or frames[^1].kind != vrfSkipped:
        result.unkept.add "the markup '" & svg[cursor .. stop] & "'"
      cursor = stop + 1
      continue
    let stop = svg.vectorTagEnd(cursor)
    if stop < 0:
      result.unkept.add "a tag that is not closed"
      return
    let tag = svg[cursor .. stop]
    cursor = stop + 1
    if tag.startsWith("</"):
      let name = tag[2 ..< tag.len - 1].strip
      if frames.len == 0:
        if name == "svg":
          closed = true
        else:
          result.unkept.add "a stray </" & name & ">"
        continue
      if frames[^1].name != name:
        result.unkept.add "a </" & name & "> that closes <" &
          frames[^1].name & ">"
        return
      if frames[^1].kind == vrfLayer and frames.len == 1:
        layer = -1
      discard frames.pop
      continue
    let name = tag.vectorTagName
    let attributes = tag.vectorTagAttributes
    let selfClosing = tag.endsWith("/>")
    let parent = current()
    let label = vectorElementLabel(name, attributes)
    if name in vectorGradientElements:
      # A gradient defines its id wherever it is: in ``<defs>``, in a
      # ``<symbol>`` or outside them.
      let gradientId = attributes.vectorAttributeValue("id")
      if gradientId.found:
        result.gradientIds.add gradientId.value
    template enter(frameKind: VectorReadFrameKind) =
      if not selfClosing:
        frames.add VectorReadFrame(name: name, kind: frameKind, label: label,
          inherited: parent.inherited, pushed: parent.pushed,
          transform: parent.transform)
    if parent.kind == vrfSkipped:
      enter(vrfSkipped)
      continue
    if parent.kind == vrfObject:
      result.unkept.add "the <" & name & "> inside " & parent.label
      enter(vrfSkipped)
      continue
    # Definitions and metadata are written back as they are; anything else
    # is written from what was read of it.
    if name notin ["defs", "symbol", "metadata", "linearGradient",
        "radialGradient"]:
      reportUndefinedReference(tag, label)
    case name
    of "defs", "symbol":
      enter(vrfSkipped)
    of "linearGradient", "radialGradient":
      # A gradient outside ``<defs>`` is a definition too: it is never
      # drawn, so where it stands does not matter, and it is written back
      # as it is. Inside a group that sets inheritable properties its stops
      # could take them (a ``currentColor`` stop takes the group's
      # ``color``), and the group is not written.
      let ends = svg.vectorElementEnd(name, cursor - tag.len)
      if parent.pushed.len > 0:
        result.unkept.add "the " & label & " inside " & parent.label
        enter(vrfSkipped)
      elif ends < 0:
        result.unkept.add "a " & label & " that is not closed"
        return
      else:
        result.definitions.add svg[cursor - tag.len .. ends]
        cursor = ends + 1
    of "metadata":
      let ends = svg.vectorElementEnd(name, cursor - tag.len)
      if selfClosing:
        result.carried.add tag
      elif ends < 0:
        result.unkept.add "a <metadata> that is not closed"
        return
      else:
        result.carried.add svg[cursor - tag.len .. ends]
        cursor = ends + 1
    of "title", "desc":
      let isTitle = name == "title"
      let already = if isTitle: result.hasTitle else: result.hasDesc
      let close = svg.find("</" & name, cursor)
      if not selfClosing and close < 0:
        result.unkept.add "a " & label & " that is not closed"
        return
      let text = if selfClosing: "" else: svg[cursor ..< close]
      if frames.len > 0 or already or attributes.len > 0 or '<' in text:
        result.unkept.add (if frames.len > 0: "the " & label & " inside " &
          parent.label else: "the " & label & " of the <svg> element")
        enter(vrfSkipped)
        continue
      reportUndefinedReference(text, label)
      if isTitle:
        result.hasTitle = true
        result.title = text.unescapeVectorText
      else:
        result.hasDesc = true
        result.desc = text.unescapeVectorText
      if not selfClosing:
        let closeEnd = svg.find('>', close)
        cursor = if closeEnd < 0: svg.len else: closeEnd + 1
    of "rect", "circle", "ellipse", "line", "path", "polygon", "polyline",
        "use", "g":
      var isEmptyGroup = name == "g" and selfClosing
      if name == "g" and not selfClosing:
        var next = cursor
        while next < svg.len and svg[next] in {' ', '\t', '\n', '\r'}:
          inc next
        isEmptyGroup = svg.continuesWith("</g", next)
      let dataLayer = attributes.vectorAttributeValue("data-layer")
      let layerId = attributes.vectorAttributeValue("id").value
      let display = attributes.vectorAttributeValue("display")
      let hidden = display.found and display.value == "none"
      if name == "g" and frames.len == 0 and dataLayer.found and
          (hidden or not display.found) and
          attributes.allIt(it.name in ["id", "data-layer", "display"]) and
          (layerId notin result.layers.mapIt(it.id) or
            (result.layers.len > 0 and result.layers[^1].id == layerId and
              result.layers[^1].visible == not hidden)):
        # A layer the editor wrote: its members are the layer's objects. A
        # hidden one is written not displayed.
        if layerId notin result.layers.mapIt(it.id):
          result.layers.add VectorLayer(id: layerId,
            name: dataLayer.value, visible: not hidden,
            locked: false)
        layer = result.layers.len - 1
        enter(vrfLayer)
        continue
      if name == "g" and not isEmptyGroup:
        # A group with members, not kept as an element: its inheritable
        # properties and its transform go to its members.
        let own = attributes.vectorOwnProperties
        for property in own:
          if property.name notin vectorInheritableProperties and
              property.name != "transform":
            result.unkept.add "the " & property.name & " of " & label
        if not selfClosing:
          var frame = VectorReadFrame(name: name, kind: vrfWrapper,
            label: label, inherited: parent.inherited.vectorInheritedFrom(own),
            pushed: parent.pushed.vectorInheritedFrom(own),
            transform: parent.transform)
          let groupTransform = attributes.vectorAttributeValue("transform")
          if groupTransform.found and groupTransform.value.strip.len > 0:
            frame.transform =
              if frame.transform.len > 0:
                frame.transform & " " & groupTransform.value.strip
              else: groupTransform.value.strip
          frames.add frame
        continue
      inc index
      var obj = vectorObjectFromElement(name, attributes, parent, index,
        result.unkept)
      if ids.hasKeyOrPut(obj.id, true):
        result.unkept.add "a second element with the id '" & obj.id & "'"
      # An object directly in the root goes to the last layer, so the
      # drawing order stays; to an unnamed one when there is none yet.
      if layer < 0 and result.layers.len == 0:
        result.layers.add VectorLayer(id: "base", name: "Base", visible: true,
          locked: false)
      let target = if layer >= 0: layer else: result.layers.len - 1
      obj.layerId = result.layers[target].id
      result.layers[target].objectIds.add obj.id
      result.objects.add obj
      if isEmptyGroup and not selfClosing:
        let closeEnd = svg.find('>', svg.find("</g", cursor))
        cursor = if closeEnd < 0: svg.len else: closeEnd + 1
      else:
        enter(vrfObject)
    else:
      result.unkept.add "the " & label & " element"
      enter(vrfSkipped)
  # An object whose fill, else whose stroke, refers to a gradient the
  # content defines paints with that gradient -- what the gradient property
  # sets. The definition may come after the object, so this is resolved
  # once the content is read. A reference to an id the content does not
  # define names no gradient: the fill is kept as written, and no gradient
  # is made up for it.
  for obj in result.objects.mitems:
    for paint in [obj.fill, obj.stroke]:
      let reference = paint.vectorPaintReference
      if reference.len > 0 and reference in result.gradientIds:
        obj.gradient = reference
        break
  if not closed:
    result.unkept.add "an <svg> element that is not closed"
    return
  # After the root: only whitespace.
  if svg[cursor .. ^1].strip.len > 0:
    result.unkept.add "content after the <svg> element"

func wrappedVectorContent(svg: string; width, height: float): string =
  ## ``svg`` as one ``<svg>`` element: a symbol's content may be its shapes
  ## alone.
  if "<svg" in svg:
    svg
  else:
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 " &
      $width & " " & $height & "\">" & svg & "</svg>"

func importVectorDocumentSvg*(symbol: VectorSymbol; svg: string): VectorDocument =
  ## The vector document of ``symbol`` whose content is ``svg``: its view
  ## box and size, its title, description and label, and one object for
  ## each shape, group and symbol use, in drawing order, in its layers
  ## (``readVectorSvgContent``). What the objects do not hold of the
  ## content is kept in it (the definitions, the root's other attributes,
  ## comments) or named by ``diagnoseUnkeptVectorSvgContent``.
  let base = symbol.vectorDocumentFromSymbol
  if '<' notin svg:
    return base
  let sourceSvg = svg.wrappedVectorContent(base.width, base.height)
  var doc = base
  doc.objects = @[]
  doc.layers = @[]
  let reading = sourceSvg.readVectorSvgContent
  let root = reading.rootAttributes
  let importedViewBox = root.vectorAttributeValue("viewBox")
  if importedViewBox.found and importedViewBox.value.len > 0:
    doc.viewBox = importedViewBox.value
  var size = 0.0
  if root.vectorAttributeValue("width").value.vectorLength(size):
    doc.width = size
  if root.vectorAttributeValue("height").value.vectorLength(size):
    doc.height = size
  if reading.hasTitle:
    doc.a11y.title = reading.title
  if reading.hasDesc:
    doc.a11y.desc = reading.desc
  let label = root.vectorAttributeValue("aria-label")
  if label.found:
    doc.a11y.ariaLabel = label.value
  let role = root.vectorAttributeValue("role")
  if role.found:
    doc.a11y.role =
      if role.value in ["presentation", "none"]: varDecorative else: varSemantic
  doc.symbols = @[VectorSymbolDefinition(id: symbol.name.normalize,
    name: symbol.name, svgContent: svg, source: doc.source, a11y: doc.a11y)]
  for obj in reading.objects:
    var item = obj
    item.source = doc.source
    item.a11y = doc.a11y
    doc.objects.add item
  doc.layers = reading.layers
  if doc.objects.len == 0:
    doc.objects = base.objects
    doc.layers = base.layers
  doc.selectedIds = if doc.objects.len > 0: @[doc.objects[0].id] else: @[]
  doc

func diagnoseUnkeptVectorSvgContent*(svg: string;
    schemaKey = ""): seq[VectorDiagnostic] =
  ## What of a symbol's content ``svg`` a structured vector operation could
  ## not write back -- an element the document does not read, an attribute
  ## of a group that does not pass to its members, a value it cannot hold
  ## exactly -- one diagnostic each, naming it. An operation on such a
  ## symbol is refused rather than dropping it.
  if '<' notin svg:
    return
  for item in svg.wrappedVectorContent(24, 24).readVectorSvgContent.unkept:
    result.add VectorDiagnostic(kind: vdkUnsupportedOperation,
      message: "This change is not saved: it would drop " & item &
        " from the symbol's SVG, which the vector editor cannot keep.",
      schemaKey: schemaKey)

func exportVectorDocumentSvg*(doc: VectorDocument): string =
  ## The document as one SVG: what a structured operation writes as the
  ## symbol's content (editor spec "Symbols"). ``symbols[0]`` is the
  ## document's own symbol, whose content the objects were loaded from
  ## (``importVectorDocumentSvg``, ``vectorDocumentFromSymbol``). Its shapes
  ## are the objects, so of it only what the objects do not hold is written:
  ## the root's attributes the document does not set, its comments and
  ## metadata, and its definitions, before the objects. Embedding the whole
  ## content beside them would give every shape twice when the export is
  ## loaded again, and nest the previous content one level deeper with each
  ## further edit. Any further symbol is embedded whole, as a definition.
  let content =
    if doc.symbols.len > 0: doc.symbols[0].svgContent else: ""
  let reading =
    if '<' in content:
      content.wrappedVectorContent(doc.width, doc.height).readVectorSvgContent
    else: VectorSvgReading()
  var rootKept = ""
  for attribute in reading.rootAttributes:
    if attribute.name notin vectorRootAttributesWritten:
      rootKept.add vectorAttributeText(attribute.name, attribute.value)
  var body = ""
  if doc.a11y.title.len > 0:
    body.add "<title>" & doc.a11y.title.escapeSvg & "</title>"
  if doc.a11y.desc.len > 0:
    body.add "<desc>" & doc.a11y.desc.escapeSvg & "</desc>"
  for item in reading.carried:
    body.add item
  var further: seq[string] = @[]
  for i, symbol in doc.symbols:
    if i > 0 and symbol.svgContent.len > 0:
      further.add symbol.id.escapeSvg
  # The gradients written for the objects go in a ``<defs>`` before the
  # gradients kept from outside ``<defs>``: loaded again, that ``<defs>``
  # is one of the content's own, and the next export writes the
  # definitions in the same order.
  let kept = content.vectorDefinitions(further)
  let loose = reading.definitions.join
  body.add kept
  body.add doc.renderVectorDefs(kept & loose, reading.gradientIds)
  body.add loose
  for i, symbol in doc.symbols:
    if i > 0 and symbol.svgContent.len > 0:
      body.add "<symbol id=\"" & symbol.id.escapeSvg & "\">" &
        symbol.svgContent & "</symbol>"
  for layer in doc.layers:
    # A hidden layer is written, not displayed: its objects are content of
    # the symbol, and loading the content gives the layer back hidden.
    body.add "<g id=\"" & layer.id.escapeSvg & "\" data-layer=\"" &
      layer.name.escapeSvg & "\"" &
      (if layer.visible: "" else: " display=\"none\"") & ">"
    for objectId in layer.objectIds:
      let idx = doc.objectIndex(objectId)
      if idx >= 0:
        body.add renderVectorObject(doc.objects[idx])
    body.add "</g>"
  "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"" & doc.viewBox.escapeSvg &
    "\" width=\"" & $doc.width & "\" height=\"" & $doc.height &
    "\" role=\"" & (if doc.a11y.role == varDecorative: "presentation" else: "img") &
    "\" aria-label=\"" & doc.a11y.ariaLabel.escapeSvg & "\"" & rootKept & ">" &
    body & "</svg>"

func sourceFor(doc: VectorDocument): VectorSourceOrigin =
  if doc.source.schemaKey.len > 0 or doc.source.file.len > 0:
    return doc.source
  if doc.symbols.len > 0 and
      (doc.symbols[0].source.schemaKey.len > 0 or
        doc.symbols[0].source.file.len > 0):
    return doc.symbols[0].source
  for obj in doc.objects:
    if obj.source.schemaKey.len > 0 or obj.source.file.len > 0:
      return obj.source

func vectorSourcePlan(doc: VectorDocument; beforeSvg, afterSvg: string;
    expectedOldValue = beforeSvg): SourceEditPlan =
  let source = doc.sourceFor()
  SourceEditPlan(
    file: source.file,
    property: "svgContent",
    oldValue: beforeSvg,
    newValue: afterSvg,
    originDetail: "vector-symbol:" & doc.name,
    scope: pesShared,
    sourceScope: sskSharedClass,
    planKind: cspStructuredSchemaUpdate,
    schemaKey: source.schemaKey,
    reversible: true,
    previewBefore: beforeSvg,
    previewAfter: afterSvg,
    formatterHook: "svgo",
    regeneratorHook: "vector-symbol",
    conflictKey: source.schemaKey,
    expectedOldValue: expectedOldValue)

func validateVectorAccessibility*(doc: VectorDocument): seq[VectorDiagnostic] =
  if doc.a11y.role != varDecorative:
    if doc.a11y.title.len == 0:
      result.add VectorDiagnostic(kind: vdkMissingTitle,
        message: "Semantic SVG symbols need a title.",
        schemaKey: doc.source.schemaKey)
    if doc.a11y.desc.len == 0:
      result.add VectorDiagnostic(kind: vdkMissingDescription,
        message: "Semantic SVG symbols need a desc.",
        schemaKey: doc.source.schemaKey)
    if doc.a11y.ariaLabel.len == 0:
      result.add VectorDiagnostic(kind: vdkMissingAria,
        message: "Semantic SVG symbols need an ARIA label.",
        schemaKey: doc.source.schemaKey)
  if doc.a11y.role == varDecorative and doc.a11y.focusable:
    result.add VectorDiagnostic(kind: vdkInvalidFocusability,
      message: "Decorative SVG symbols must not be focusable.",
      schemaKey: doc.source.schemaKey)
  for obj in doc.objects:
    if obj.fill == obj.stroke and obj.fill.len > 0 and obj.fill != "none":
      result.add VectorDiagnostic(kind: vdkContrastViolation,
        message: "Vector fill and stroke are identical; verify contrast.",
        objectId: obj.id,
        schemaKey: obj.source.schemaKey)

func diagnoseUnsupportedVectorSvgFeatures*(svg: string;
    schemaKey = ""): seq[VectorDiagnostic] =
  let lower = svg.toLowerAscii
  for feature in ["<clippath", "<mask", "<filter", "<pattern", "<foreignobject"]:
    if feature in lower:
      let label = feature.replace("<", "").replace("path", "Path")
      result.add VectorDiagnostic(kind: vdkUnsupportedOperation,
        message: "Unsupported SVG feature '" & label &
          "' requires a preserving third-party vector adapter before saving.",
        schemaKey: schemaKey)
  if "clip-path=" in lower or "clip-path:" in lower:
    result.add VectorDiagnostic(kind: vdkUnsupportedOperation,
      message: "Unsupported SVG clip-path reference requires a preserving third-party vector adapter before saving.",
      schemaKey: schemaKey)
  if "mask=" in lower or "mask:" in lower:
    result.add VectorDiagnostic(kind: vdkUnsupportedOperation,
      message: "Unsupported SVG mask reference requires a preserving third-party vector adapter before saving.",
      schemaKey: schemaKey)
  if "filter=" in lower or "filter:" in lower:
    result.add VectorDiagnostic(kind: vdkUnsupportedOperation,
      message: "Unsupported SVG filter reference requires a preserving third-party vector adapter before saving.",
      schemaKey: schemaKey)

func sourceSvgForDiagnostics(doc: VectorDocument): string =
  ## The content of ``doc``'s symbol: what its file holds while ``doc`` is
  ## the symbol's document. Every commit sets it to what it writes, so it
  ## is the content the document was loaded from or the last edit wrote.
  if doc.symbols.len > 0 and doc.symbols[0].svgContent.len > 0:
    return doc.symbols[0].svgContent
  doc.exportVectorDocumentSvg.optimizeVectorSvg

func withVectorSymbolContent(doc: VectorDocument;
    content: string): VectorDocument =
  ## ``doc`` with ``content`` as its own symbol's content.
  result = doc
  if result.symbols.len == 0:
    result.symbols.add VectorSymbolDefinition(id: result.id,
      name: result.name, source: result.source, a11y: result.a11y)
  result.symbols[0].svgContent = content

func diagnoseUnsupportedVectorPathEditing*(doc: VectorDocument): seq[VectorDiagnostic] =
  for obj in doc.objects:
    if obj.kind == vskPath and obj.pathData.len > 0 and obj.pathNodes.len == 0:
      result.add VectorDiagnostic(kind: vdkUnsupportedOperation,
        message: "Path node editing is disabled for '" & obj.id &
          "' because its SVG path data uses syntax outside the supported " &
          "source-preserving path-node subset; original pathData is preserved.",
        objectId: obj.id,
        schemaKey: obj.source.schemaKey)

func vectorReadOnlyRefusal(operation: VectorOperationKind): VectorOperationResult =
  ## A vector edit in a workspace read-only for source changes: refused at the
  ## act with the reason a row's commit gives, before the document, its
  ## history or the journal move (editor spec "Saving").
  VectorOperationResult(ok: false, operation: operation,
    diagnostics: @[VectorDiagnostic(kind: vdkUnsupportedOperation,
      message: ReadOnlySourceRefusal)])

proc recordVectorSymbolContent(editor: EditorVM; doc: VectorDocument): int =
  ## Keep the symbol list's content of ``doc``'s symbol equal to what its
  ## file holds once ``doc`` is the symbol's document: after a commit of an
  ## edit, or an undo, redo or discard of one. The canvas loads a symbol from
  ## the list, and opening a symbol imports its document from it, so a list
  ## left behind would show a symbol opened again as it was first loaded
  ## (editor spec "Opening the vector editor"). The content is the one the
  ## canvas is loaded with after an undo or redo (``openVectorSymbolSource``):
  ## the document's symbol content. Returns the symbol's index, or -1 when no
  ## listed symbol is ``doc``'s.
  let name = doc.source.symbolKey
  var symbols = editor.vectorEditor.symbols.val
  for i, symbol in symbols:
    if symbol.name == name:
      let content = doc.sourceSvgForDiagnostics
      if content.len > 0 and content != symbol.svgContent:
        symbols[i].svgContent = content
        editor.vectorEditor.symbols.val = symbols
      return i
  -1

proc followVectorSymbolDocument(editor: EditorVM; doc: VectorDocument) =
  ## ``doc`` is its symbol's document as an undo, redo or discard of one of
  ## the symbol's edits left it. The symbol list takes its content; the
  ## vector document becomes ``doc`` only when it is the open symbol's (or
  ## no listed symbol is open or owns it, as with a document built without
  ## a symbol list). An edit of another symbol changes that symbol's file
  ## and content, and the open symbol's document stays as it is, so the
  ## next canvas edit is still committed against the open symbol.
  ##
  ## The document is set before the list, so the vector view, which follows
  ## the list, sees the open symbol's new content as the document's: content
  ## the canvas follows by itself (`vectorSymbolContentIsDocument`).
  let symbols = editor.vectorEditor.symbols.val
  let selected = editor.vectorEditor.selectedSymbol.val
  var owner = -1
  for i, symbol in symbols:
    if symbol.name == doc.source.symbolKey:
      owner = i
      break
  if owner < 0 or owner == selected or selected < 0 or selected >= symbols.len:
    editor.vectorEditor.document.val = doc
  discard editor.recordVectorSymbolContent(doc)

proc commitVectorDocument(editor: EditorVM; operation: VectorOperationKind;
    beforeDoc, edited: VectorDocument): VectorOperationResult =
  ## Commit a structured operation, which left ``beforeDoc``'s objects as
  ## ``edited`` holds them. The symbol's file is written with the edited
  ## document rendered (editor spec "Symbols"), and that text becomes the
  ## content of the committed document's symbol, so the symbol list records
  ## it (``recordVectorSymbolContent``), a symbol opened again is loaded
  ## from it, and the next operation expects it in the file. The text
  ## replaced is the content the file held: the one the document was
  ## loaded from or the previous edit wrote, which an undo writes back.
  if not editor.workspacePermissions.val.writeSource:
    result = vectorReadOnlyRefusal(operation)
    result.document = beforeDoc
    editor.vectorEditor.diagnostics.val = result.diagnostics
    return
  let unwritable = editor.stagedWriteRefusal()
  if unwritable.len > 0:
    result = vectorReadOnlyRefusal(operation)
    result.diagnostics[0].message = unwritable
    result.document = beforeDoc
    editor.vectorEditor.diagnostics.val = result.diagnostics
    return
  let unsupportedSource =
    beforeDoc.sourceSvgForDiagnostics & "\n" & edited.sourceSvgForDiagnostics
  # The content is written as the edited document renders it, so what of
  # the content the document does not hold refuses the edit rather than
  # being dropped from the symbol's file.
  let unsupported = unsupportedSource.diagnoseUnsupportedVectorSvgFeatures(
    edited.source.schemaKey) &
    beforeDoc.sourceSvgForDiagnostics.diagnoseUnkeptVectorSvgContent(
      edited.source.schemaKey)
  if unsupported.len > 0:
    editor.vectorEditor.diagnostics.val = unsupported
    return VectorOperationResult(ok: false, operation: operation,
      document: beforeDoc, diagnostics: unsupported)

  let beforeSvg = beforeDoc.sourceSvgForDiagnostics
  let afterSvg = edited.exportVectorDocumentSvg.optimizeVectorSvg
  let afterDoc = edited.withVectorSymbolContent(afterSvg)
  var plan = afterDoc.vectorSourcePlan(beforeSvg, afterSvg)
  editor.inspector.stampHistoryEntry(plan)
  editor.vectorEditor.document.val = afterDoc
  discard editor.recordVectorSymbolContent(afterDoc)
  editor.vectorEditor.diagnostics.val = afterDoc.validateVectorAccessibility()
  editor.vectorEditor.undoStack.update proc(prev: seq[VectorEditTransaction]): seq[
      VectorEditTransaction] =
    result = prev
    result.add VectorEditTransaction(operation: operation,
      beforeDocument: beforeDoc,
      afterDocument: afterDoc,
      sourceEdit: plan)
  editor.vectorEditor.redoStack.val = @[]
  editor.inspector.journalSourceEdit(plan, replaceExisting = false)
  editor.workspaceEditStage.val = wesDirty
  editor.scheduleStagedWrite()
  VectorOperationResult(ok: true, operation: operation, document: afterDoc,
    sourceEdit: plan, diagnostics: editor.vectorEditor.diagnostics.val)

proc commitVectorSourceSnapshot*(editor: EditorVM; operation: VectorOperationKind;
    exportedSvg: string; requireExpectedOldValue = true): VectorOperationResult {.discardable.} =
  ## Bridge a mature browser vector adapter export back into the headless
  ## source-edit journal. The browser owns interaction geometry; the ViewModel
  ## owns the persisted SVG snapshot and M27 save transaction.
  if not editor.workspacePermissions.val.writeSource:
    result = vectorReadOnlyRefusal(operation)
    result.document = editor.vectorEditor.document.val
    editor.vectorEditor.diagnostics.val = result.diagnostics
    return
  let unwritable = editor.stagedWriteRefusal()
  if unwritable.len > 0:
    result = vectorReadOnlyRefusal(operation)
    result.diagnostics[0].message = unwritable
    result.document = editor.vectorEditor.document.val
    editor.vectorEditor.diagnostics.val = result.diagnostics
    return
  let normalized = exportedSvg.optimizeVectorSvg
  if normalized.len == 0 or "<svg" notin normalized:
    return VectorOperationResult(ok: false, operation: operation,
      diagnostics: @[VectorDiagnostic(kind: vdkInvalidSvg,
        message: "Browser vector adapter did not provide an SVG export.")])

  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.source.schemaKey.len == 0:
    return VectorOperationResult(ok: false, operation: operation,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingDocument,
        message: "Select a source-backed vector symbol before editing.")])

  let unsupportedSource = beforeDoc.sourceSvgForDiagnostics & "\n" & normalized
  let unsupported = unsupportedSource.diagnoseUnsupportedVectorSvgFeatures(
    beforeDoc.source.schemaKey)
  if unsupported.len > 0:
    editor.vectorEditor.diagnostics.val = unsupported
    return VectorOperationResult(ok: false, operation: operation,
      document: beforeDoc, diagnostics: unsupported)

  # The text replaced is the content the symbol's file holds, as for a
  # structured operation (`commitVectorDocument`): an undo writes it back,
  # and the symbol list records the same content for the undone document.
  let beforeSvg = beforeDoc.sourceSvgForDiagnostics
  let afterDoc = beforeDoc.withVectorSymbolContent(normalized)
  let expected = if requireExpectedOldValue: beforeSvg else: ""
  var plan = afterDoc.vectorSourcePlan(beforeSvg, normalized, expected)
  editor.inspector.stampHistoryEntry(plan)

  editor.vectorEditor.document.val = afterDoc
  discard editor.recordVectorSymbolContent(afterDoc)
  editor.vectorEditor.diagnostics.val = afterDoc.validateVectorAccessibility()
  editor.vectorEditor.undoStack.update proc(prev: seq[VectorEditTransaction]): seq[
      VectorEditTransaction] =
    result = prev
    result.add VectorEditTransaction(operation: operation,
      beforeDocument: beforeDoc,
      afterDocument: afterDoc,
      sourceEdit: plan)
  editor.vectorEditor.redoStack.val = @[]
  editor.inspector.journalSourceEdit(plan, replaceExisting = false)
  editor.workspaceEditStage.val = wesDirty
  editor.scheduleStagedWrite()
  VectorOperationResult(ok: true, operation: operation, document: afterDoc,
    sourceEdit: plan, diagnostics: editor.vectorEditor.diagnostics.val)

proc commitBrowserVectorSvg*(editor: EditorVM;
    exportedSvg: string): VectorOperationResult {.discardable.} =
  ## Commit the vector canvas's SVG export of the open symbol.
  ##
  ## Every composition commits it as a vector source edit
  ## (`commitVectorSourceSnapshot`), a native-inspector one included: the
  ## edit is refused at the act when the writer cannot write it or the
  ## symbol's file cannot keep its content, and otherwise is one entry on
  ## the undo timeline (ending redo), journalled and written through the
  ## project's writer (editor spec "Saving").
  editor.commitVectorSourceSnapshot(vokExportSvg, exportedSvg,
    requireExpectedOldValue = false)

proc commitSupplementalVectorPathSvg*(editor: EditorVM; operationName,
    exportedSvg: string): VectorOperationResult {.discardable.} =
  let normalized = exportedSvg.optimizeVectorSvg
  if "<path" notin normalized:
    return VectorOperationResult(ok: false, operation: vokBooleanPath,
      diagnostics: @[VectorDiagnostic(kind: vdkInvalidSvg,
        message: "Supplemental path backend must return SVG path data for " &
          operationName & ".")])
  editor.commitVectorSourceSnapshot(vokBooleanPath, normalized,
    requireExpectedOldValue = false)

proc commitSupplementalPathSegmentMoveSvg*(editor: EditorVM;
    exportedSvg: string): VectorOperationResult {.discardable.} =
  let normalized = exportedSvg.optimizeVectorSvg
  if "<path" notin normalized:
    return VectorOperationResult(ok: false, operation: vokMovePathSegment,
      diagnostics: @[VectorDiagnostic(kind: vdkInvalidSvg,
        message: "Supplemental path backend must return SVG path data for segment moves.")])
  editor.commitVectorSourceSnapshot(vokMovePathSegment, normalized,
    requireExpectedOldValue = false)

proc unsupportedVectorOperation*(editor: EditorVM;
    operationName: string): VectorOperationResult {.discardable.} =
  let message = operationName &
    " is not exposed until Fabric or a mature supplemental path library " &
    "backs the operation."
  let diagnostics = @[VectorDiagnostic(kind: vdkUnsupportedOperation,
    message: message)]
  editor.vectorEditor.diagnostics.val = diagnostics
  VectorOperationResult(ok: false, operation: vokOptimizeSvg,
    document: editor.vectorEditor.document.val, diagnostics: diagnostics)

proc duplicateVectorSelection*(editor: EditorVM): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len == 0:
    return VectorOperationResult(ok: false, operation: vokDuplicate,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select a vector object before duplicating.")])
  var afterDoc = beforeDoc
  for id in beforeDoc.selectedIds:
    let idx = afterDoc.objectIndex(id)
    if idx < 0:
      continue
    var clone = afterDoc.objects[idx]
    clone.id = clone.id & "-copy"
    clone.name = clone.name & " copy"
    clone.x += 8
    clone.y += 8
    afterDoc.objects.add clone
    let layerPos = afterDoc.layerIndex(clone.layerId)
    if layerPos >= 0:
      afterDoc.layers[layerPos].objectIds.add clone.id
    afterDoc.selectedIds = @[clone.id]
  editor.commitVectorDocument(vokDuplicate, beforeDoc, afterDoc)

proc deleteVectorSelection*(editor: EditorVM): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len == 0:
    return VectorOperationResult(ok: false, operation: vokDelete,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select a vector object before deleting.")])
  var afterDoc = beforeDoc
  afterDoc.objects = afterDoc.objects.filterIt(it.id notin beforeDoc.selectedIds)
  for i in 0 ..< afterDoc.layers.len:
    afterDoc.layers[i].objectIds = afterDoc.layers[i].objectIds.filterIt(
      it notin beforeDoc.selectedIds)
  afterDoc.selectedIds = @[]
  editor.commitVectorDocument(vokDelete, beforeDoc, afterDoc)

proc groupVectorSelection*(editor: EditorVM): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len < 2:
    return VectorOperationResult(ok: false, operation: vokGroup,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select at least two vector objects before grouping.")])
  var afterDoc = beforeDoc
  let groupId = "group-" & $(afterDoc.objects.len + 1)
  let layerId =
    if afterDoc.objects.len > 0: afterDoc.objects[0].layerId else: "base"
  afterDoc.objects.add VectorObject(id: groupId, name: "Group",
    kind: vskGroup, layerId: layerId, children: beforeDoc.selectedIds,
    source: beforeDoc.source, a11y: beforeDoc.a11y)
  let layerPos = afterDoc.layerIndex(layerId)
  if layerPos >= 0:
    afterDoc.layers[layerPos].objectIds.add groupId
  afterDoc.selectedIds = @[groupId]
  editor.commitVectorDocument(vokGroup, beforeDoc, afterDoc)

proc reuseVectorSymbol*(editor: EditorVM; symbolId: string): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  var afterDoc = beforeDoc
  let useId = "use-" & symbolId.normalize & "-" & $(afterDoc.objects.len + 1)
  afterDoc.objects.add VectorObject(id: useId, name: "Use " & symbolId,
    kind: vskSymbolUse, layerId: "base", x: 4, y: 4, width: 16, height: 16,
    symbolRef: symbolId, source: beforeDoc.source, a11y: beforeDoc.a11y)
  let layerPos = afterDoc.layerIndex("base")
  if layerPos >= 0:
    afterDoc.layers[layerPos].objectIds.add useId
  afterDoc.selectedIds = @[useId]
  editor.commitVectorDocument(vokReuseSymbol, beforeDoc, afterDoc)

proc setVectorObjectProperty*(editor: EditorVM;
    request: VectorPropertyEditRequest): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  let idx = beforeDoc.objectIndex(request.objectId)
  if idx < 0:
    return VectorOperationResult(ok: false, operation: vokSetProperty,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown vector object '" & request.objectId & "'.",
        objectId: request.objectId)])
  var afterDoc = beforeDoc
  case request.kind
  of vpkFill:
    afterDoc.objects[idx].fill = request.value
  of vpkStroke:
    afterDoc.objects[idx].stroke = request.value
  of vpkGradient:
    afterDoc.objects[idx].gradient = request.value
    afterDoc.objects[idx].fill = "url(#" & request.value & ")"
  of vpkDashArray:
    afterDoc.objects[idx].dashArray = request.value
  of vpkStrokeCap:
    afterDoc.objects[idx].strokeCap = request.value.strokeCapFromString
  of vpkStrokeJoin:
    afterDoc.objects[idx].strokeJoin = request.value.strokeJoinFromString
  of vpkOpacity:
    try:
      afterDoc.objects[idx].opacity = max(0.0, min(1.0, request.value.parseFloat))
    except ValueError:
      return VectorOperationResult(ok: false, operation: vokSetProperty,
        diagnostics: @[VectorDiagnostic(kind: vdkInvalidSvg,
          message: "Opacity must be a number between 0 and 1.",
          objectId: request.objectId)])
  of vpkTransform:
    try:
      afterDoc.objects[idx].rotation = request.value.parseFloat
    except ValueError:
      return VectorOperationResult(ok: false, operation: vokSetProperty,
        diagnostics: @[VectorDiagnostic(kind: vdkInvalidSvg,
          message: "Transform rotation must be numeric.",
          objectId: request.objectId)])
  of vpkBlendMode:
    afterDoc.objects[idx].blendMode = request.value
  editor.commitVectorDocument(vokSetProperty, beforeDoc, afterDoc)

proc setVectorDocumentViewBox*(editor: EditorVM;
    viewBox: string): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if viewBox.splitWhitespace.len != 4:
    return VectorOperationResult(ok: false, operation: vokSetViewBox,
      diagnostics: @[VectorDiagnostic(kind: vdkInvalidSvg,
        message: "ViewBox must contain four numeric values.")])
  var afterDoc = beforeDoc
  afterDoc.viewBox = viewBox
  editor.commitVectorDocument(vokSetViewBox, beforeDoc, afterDoc)

func polygonPath(cx, cy, radius: float; sides: int): string =
  var points: seq[string] = @[]
  for i in 0 ..< sides:
    let angle = (2 * PI * float(i) / float(sides)) - PI / 2
    points.add $(cx + cos(angle) * radius) & " " & $(cy + sin(angle) * radius)
  if points.len == 0:
    return ""
  "M" & points.join("L") & "Z"

func starPath(cx, cy, outerRadius, innerRadius: float; pointsCount: int): string =
  var points: seq[string] = @[]
  for i in 0 ..< pointsCount * 2:
    let radius = if i mod 2 == 0: outerRadius else: innerRadius
    let angle = (PI * float(i) / float(pointsCount)) - PI / 2
    points.add $(cx + cos(angle) * radius) & " " & $(cy + sin(angle) * radius)
  if points.len == 0:
    return ""
  "M" & points.join("L") & "Z"

proc addVectorPolygon*(editor: EditorVM; sides: int = 6): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  var afterDoc = beforeDoc
  let id = "polygon-" & $(afterDoc.objects.len + 1)
  afterDoc.objects.add VectorObject(id: id, name: "Polygon",
    kind: vskPolygon, layerId: "base", x: 120, y: 80, width: 96, height: 96,
    pathData: polygonPath(168, 128, 48, max(3, sides)), fill: "none",
    stroke: "currentColor", strokeWidth: 2, opacity: 1, strokeCap: scButt,
    strokeJoin: sjRound, source: beforeDoc.source, a11y: beforeDoc.a11y)
  let layerPos = afterDoc.layerIndex("base")
  if layerPos >= 0:
    afterDoc.layers[layerPos].objectIds.add id
  afterDoc.selectedIds = @[id]
  editor.commitVectorDocument(vokAddShape, beforeDoc, afterDoc)

proc addVectorStar*(editor: EditorVM; pointsCount: int = 5): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  var afterDoc = beforeDoc
  let id = "star-" & $(afterDoc.objects.len + 1)
  afterDoc.objects.add VectorObject(id: id, name: "Star",
    kind: vskStar, layerId: "base", x: 240, y: 80, width: 104, height: 104,
    pathData: starPath(292, 132, 52, 22, max(3, pointsCount)), fill: "none",
    stroke: "currentColor", strokeWidth: 2, opacity: 1, strokeCap: scButt,
    strokeJoin: sjRound, source: beforeDoc.source, a11y: beforeDoc.a11y)
  let layerPos = afterDoc.layerIndex("base")
  if layerPos >= 0:
    afterDoc.layers[layerPos].objectIds.add id
  afterDoc.selectedIds = @[id]
  editor.commitVectorDocument(vokAddShape, beforeDoc, afterDoc)

proc selectVectorObjects*(editor: EditorVM; ids: seq[string]): bool {.discardable.} =
  var doc = editor.vectorEditor.document.val
  for id in ids:
    if doc.objectIndex(id) < 0:
      editor.vectorEditor.diagnostics.val = @[VectorDiagnostic(
        kind: vdkMissingObject,
        message: "Unknown vector object '" & id & "'.")]
      return false
  doc.selectedIds = ids
  editor.vectorEditor.document.val = doc
  editor.vectorEditor.diagnostics.val = @[]
  true

func selectedPathNodeIds(obj: VectorObject): seq[string] =
  for node in obj.pathNodes:
    if node.selected:
      result.add node.id

proc rejectUnsupportedPathNodeEdit(editor: EditorVM; operation: VectorOperationKind;
    objectId: string): VectorOperationResult =
  let diagnostics = @[VectorDiagnostic(kind: vdkUnsupportedOperation,
    message: "Path node editing requires parsed source-backed path nodes for '" &
      objectId & "'; original pathData is preserved.",
    objectId: objectId)]
  editor.vectorEditor.diagnostics.val = diagnostics
  VectorOperationResult(ok: false, operation: operation,
    document: editor.vectorEditor.document.val, diagnostics: diagnostics)

proc selectVectorPathNodes*(editor: EditorVM; objectId: string;
    nodeIds: seq[string]; append = false): VectorOperationResult {.discardable.} =
  var doc = editor.vectorEditor.document.val
  let idx = doc.objectIndex(objectId)
  if idx < 0:
    let diagnostics = @[VectorDiagnostic(kind: vdkMissingObject,
      message: "Unknown vector path object '" & objectId & "'.",
      objectId: objectId)]
    editor.vectorEditor.diagnostics.val = diagnostics
    return VectorOperationResult(ok: false, operation: vokSelectPathNode,
      diagnostics: diagnostics)
  if doc.objects[idx].pathNodes.len == 0:
    let diagnostics = @[VectorDiagnostic(kind: vdkUnsupportedOperation,
      message: "Path node selection requires parsed source-backed path nodes for '" &
        objectId & "'; original pathData is preserved.", objectId: objectId)]
    editor.vectorEditor.diagnostics.val = diagnostics
    return VectorOperationResult(ok: false, operation: vokSelectPathNode,
      diagnostics: diagnostics)
  for id in nodeIds:
    if not doc.objects[idx].pathNodes.anyIt(it.id == id):
      let diagnostics = @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown path node '" & id & "'.", objectId: objectId)]
      editor.vectorEditor.diagnostics.val = diagnostics
      return VectorOperationResult(ok: false, operation: vokSelectPathNode,
        diagnostics: diagnostics)
  if not append:
    for node in doc.objects[idx].pathNodes.mitems:
      node.selected = false
  for node in doc.objects[idx].pathNodes.mitems:
    if node.id in nodeIds:
      node.selected = true
  doc.selectedIds = @[objectId]
  editor.vectorEditor.document.val = doc
  editor.vectorEditor.diagnostics.val = @[]
  VectorOperationResult(ok: true, operation: vokSelectPathNode, document: doc)

proc moveVectorPathNodes*(editor: EditorVM; objectId: string;
    nodeIds: seq[string]; dx, dy: float): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  let idx = beforeDoc.objectIndex(objectId)
  if idx < 0:
    return VectorOperationResult(ok: false, operation: vokMovePathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown vector path object '" & objectId & "'.",
        objectId: objectId)])
  if beforeDoc.objects[idx].pathNodes.len == 0:
    return editor.rejectUnsupportedPathNodeEdit(vokMovePathNode, objectId)
  var afterDoc = beforeDoc
  let targets =
    if nodeIds.len > 0: nodeIds else: afterDoc.objects[idx].selectedPathNodeIds
  if targets.len == 0:
    return VectorOperationResult(ok: false, operation: vokMovePathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select at least one path node before moving.",
        objectId: objectId)])
  for node in afterDoc.objects[idx].pathNodes.mitems:
    if node.id in targets:
      node.x += dx
      node.y += dy
      node.inX += dx
      node.inY += dy
      node.outX += dx
      node.outY += dy
      node.selected = true
  afterDoc.objects[idx].pathData = afterDoc.objects[idx].pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokMovePathNode, beforeDoc, afterDoc)

proc insertVectorPathNode*(editor: EditorVM; objectId: string; afterNodeId: string;
    x, y: float; nodeType = ntCorner): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  let idx = beforeDoc.objectIndex(objectId)
  if idx < 0:
    return VectorOperationResult(ok: false, operation: vokInsertPathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown vector path object '" & objectId & "'.",
        objectId: objectId)])
  if beforeDoc.objects[idx].pathNodes.len == 0:
    return editor.rejectUnsupportedPathNodeEdit(vokInsertPathNode, objectId)
  var afterDoc = beforeDoc
  var insertAt = afterDoc.objects[idx].pathNodes.len
  for i, node in afterDoc.objects[idx].pathNodes:
    if node.id == afterNodeId:
      insertAt = i + 1
      break
  if afterNodeId.len > 0 and insertAt == afterDoc.objects[idx].pathNodes.len and
      not afterDoc.objects[idx].pathNodes.anyIt(it.id == afterNodeId):
    return VectorOperationResult(ok: false, operation: vokInsertPathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown insertion node '" & afterNodeId & "'.",
        objectId: objectId)])
  for node in afterDoc.objects[idx].pathNodes.mitems:
    node.selected = false
  let id = vectorNodeId(afterDoc.objects[idx].pathNodes.len)
  afterDoc.objects[idx].pathNodes.insert(VectorPathNode(id: id, x: x, y: y,
    inX: x, inY: y, outX: x, outY: y, nodeType: nodeType, selected: true),
    insertAt)
  afterDoc.objects[idx].pathData = afterDoc.objects[idx].pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokInsertPathNode, beforeDoc, afterDoc)

proc deleteVectorPathNodes*(editor: EditorVM; objectId: string;
    nodeIds: seq[string]): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  let idx = beforeDoc.objectIndex(objectId)
  if idx < 0:
    return VectorOperationResult(ok: false, operation: vokDeletePathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown vector path object '" & objectId & "'.",
        objectId: objectId)])
  if beforeDoc.objects[idx].pathNodes.len == 0:
    return editor.rejectUnsupportedPathNodeEdit(vokDeletePathNode, objectId)
  var afterDoc = beforeDoc
  let targets =
    if nodeIds.len > 0: nodeIds else: afterDoc.objects[idx].selectedPathNodeIds
  if targets.len == 0:
    return VectorOperationResult(ok: false, operation: vokDeletePathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select at least one path node before deleting.",
        objectId: objectId)])
  afterDoc.objects[idx].pathNodes =
    afterDoc.objects[idx].pathNodes.filterIt(it.id notin targets)
  if afterDoc.objects[idx].pathNodes.len < 2:
    return VectorOperationResult(ok: false, operation: vokDeletePathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkUnsupportedOperation,
        message: "A path must keep at least two nodes.", objectId: objectId)])
  afterDoc.objects[idx].pathData = afterDoc.objects[idx].pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokDeletePathNode, beforeDoc, afterDoc)

proc convertVectorPathNodes*(editor: EditorVM; objectId: string;
    nodeIds: seq[string]; nodeType: NodeType): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  let idx = beforeDoc.objectIndex(objectId)
  if idx < 0:
    return VectorOperationResult(ok: false, operation: vokConvertPathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown vector path object '" & objectId & "'.",
        objectId: objectId)])
  if beforeDoc.objects[idx].pathNodes.len == 0:
    return editor.rejectUnsupportedPathNodeEdit(vokConvertPathNode, objectId)
  var afterDoc = beforeDoc
  let targets =
    if nodeIds.len > 0: nodeIds else: afterDoc.objects[idx].selectedPathNodeIds
  if targets.len == 0:
    return VectorOperationResult(ok: false, operation: vokConvertPathNode,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select at least one path node before conversion.",
        objectId: objectId)])
  for node in afterDoc.objects[idx].pathNodes.mitems:
    if node.id in targets:
      node.nodeType = nodeType
      if nodeType == ntCorner:
        node.inX = node.x
        node.inY = node.y
        node.outX = node.x
        node.outY = node.y
      elif node.inX == 0 and node.inY == 0 and node.outX == 0 and node.outY == 0:
        node.inX = node.x - 8
        node.inY = node.y
        node.outX = node.x + 8
        node.outY = node.y
      node.selected = true
  afterDoc.objects[idx].pathData = afterDoc.objects[idx].pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokConvertPathNode, beforeDoc, afterDoc)

proc dragVectorPathHandle*(editor: EditorVM; objectId, nodeId: string;
    handle: VectorHandleKind; x, y: float): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  let idx = beforeDoc.objectIndex(objectId)
  if idx < 0:
    return VectorOperationResult(ok: false, operation: vokDragPathHandle,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown vector path object '" & objectId & "'.",
        objectId: objectId)])
  if beforeDoc.objects[idx].pathNodes.len == 0:
    return editor.rejectUnsupportedPathNodeEdit(vokDragPathHandle, objectId)
  var afterDoc = beforeDoc
  var found = false
  for node in afterDoc.objects[idx].pathNodes.mitems:
    if node.id == nodeId:
      found = true
      node.nodeType = if node.nodeType == ntCorner: ntAsymmetric else: node.nodeType
      if handle == vhkIn:
        node.inX = x
        node.inY = y
      else:
        node.outX = x
        node.outY = y
      node.selected = true
  if not found:
    return VectorOperationResult(ok: false, operation: vokDragPathHandle,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingObject,
        message: "Unknown path node '" & nodeId & "'.", objectId: objectId)])
  afterDoc.objects[idx].pathData = afterDoc.objects[idx].pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokDragPathHandle, beforeDoc, afterDoc)

proc ungroupVectorSelection*(editor: EditorVM): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len != 1:
    return VectorOperationResult(ok: false, operation: vokUngroup,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select one vector group before ungrouping.")])
  let idx = beforeDoc.objectIndex(beforeDoc.selectedIds[0])
  if idx < 0 or beforeDoc.objects[idx].kind != vskGroup:
    return VectorOperationResult(ok: false, operation: vokUngroup,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Selected vector object is not a group.")])
  var afterDoc = beforeDoc
  let group = beforeDoc.objects[idx]
  afterDoc.objects.delete(idx)
  for i in 0 ..< afterDoc.layers.len:
    afterDoc.layers[i].objectIds = afterDoc.layers[i].objectIds.filterIt(it != group.id)
  afterDoc.selectedIds = group.children
  editor.commitVectorDocument(vokUngroup, beforeDoc, afterDoc)

proc nudgeVectorSelection*(editor: EditorVM; dx, dy: float): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len == 0:
    return VectorOperationResult(ok: false, operation: vokNudgeSelection,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select vector objects before nudging.")])
  var afterDoc = beforeDoc
  for obj in afterDoc.objects.mitems:
    if obj.id in beforeDoc.selectedIds:
      obj.x += dx
      obj.y += dy
      for node in obj.pathNodes.mitems:
        node.x += dx
        node.y += dy
        node.inX += dx
        node.inY += dy
        node.outX += dx
        node.outY += dy
      if obj.pathNodes.len > 0:
        obj.pathData = obj.pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokNudgeSelection, beforeDoc, afterDoc)

proc snapVectorSelection*(editor: EditorVM; gridSize: float): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len == 0 or gridSize <= 0:
    return VectorOperationResult(ok: false, operation: vokSnapSelection,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select vector objects and provide a positive grid before snapping.")])
  var afterDoc = beforeDoc
  for obj in afterDoc.objects.mitems:
    if obj.id in beforeDoc.selectedIds:
      obj.x = round(obj.x / gridSize) * gridSize
      obj.y = round(obj.y / gridSize) * gridSize
      for node in obj.pathNodes.mitems:
        node.x = round(node.x / gridSize) * gridSize
        node.y = round(node.y / gridSize) * gridSize
        node.inX = round(node.inX / gridSize) * gridSize
        node.inY = round(node.inY / gridSize) * gridSize
        node.outX = round(node.outX / gridSize) * gridSize
        node.outY = round(node.outY / gridSize) * gridSize
      if obj.pathNodes.len > 0:
        obj.pathData = obj.pathNodes.pathDataFromNodes
  editor.commitVectorDocument(vokSnapSelection, beforeDoc, afterDoc)

proc alignVectorSelection*(editor: EditorVM;
    alignment: VectorAlignment): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len < 2:
    return VectorOperationResult(ok: false, operation: vokAlignSelection,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select at least two vector objects before aligning.")])
  let selected = beforeDoc.objects.filterIt(it.id in beforeDoc.selectedIds)
  let left = selected.mapIt(it.x).min
  let right = selected.mapIt(it.x + it.width).max
  let top = selected.mapIt(it.y).min
  let bottom = selected.mapIt(it.y + it.height).max
  var afterDoc = beforeDoc
  for obj in afterDoc.objects.mitems:
    if obj.id in beforeDoc.selectedIds:
      case alignment
      of vaLeft: obj.x = left
      of vaCenter: obj.x = (left + right - obj.width) / 2
      of vaRight: obj.x = right - obj.width
      of vaTop: obj.y = top
      of vaMiddle: obj.y = (top + bottom - obj.height) / 2
      of vaBottom: obj.y = bottom - obj.height
  editor.commitVectorDocument(vokAlignSelection, beforeDoc, afterDoc)

proc distributeVectorSelection*(editor: EditorVM;
    axis: VectorDistributeAxis): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len < 3:
    return VectorOperationResult(ok: false, operation: vokDistributeSelection,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select at least three vector objects before distributing.")])
  var selected = beforeDoc.objects.filterIt(it.id in beforeDoc.selectedIds)
  if axis == vdaHorizontal:
    selected.sort(proc(a, b: VectorObject): int = cmp(a.x, b.x))
  else:
    selected.sort(proc(a, b: VectorObject): int = cmp(a.y, b.y))
  let first = selected[0]
  let last = selected[^1]
  let span =
    if axis == vdaHorizontal: (last.x + last.width / 2) - (first.x + first.width / 2)
    else: (last.y + last.height / 2) - (first.y + first.height / 2)
  let step = span / float(selected.len - 1)
  var afterDoc = beforeDoc
  for i, item in selected:
    let idx = afterDoc.objectIndex(item.id)
    if idx < 0:
      continue
    if axis == vdaHorizontal:
      afterDoc.objects[idx].x = first.x + first.width / 2 + step * float(i) -
        afterDoc.objects[idx].width / 2
    else:
      afterDoc.objects[idx].y = first.y + first.height / 2 + step * float(i) -
        afterDoc.objects[idx].height / 2
  editor.commitVectorDocument(vokDistributeSelection, beforeDoc, afterDoc)

proc reorderVectorSelection*(editor: EditorVM;
    order: VectorZOrder): VectorOperationResult {.discardable.} =
  let beforeDoc = editor.vectorEditor.document.val
  if beforeDoc.selectedIds.len == 0:
    return VectorOperationResult(ok: false, operation: vokReorderSelection,
      diagnostics: @[VectorDiagnostic(kind: vdkMissingSelection,
        message: "Select vector objects before changing z-order.")])
  var afterDoc = beforeDoc
  for layer in afterDoc.layers.mitems:
    for id in beforeDoc.selectedIds:
      let pos = layer.objectIds.find(id)
      if pos < 0:
        continue
      case order
      of vzoBringForward:
        if pos < layer.objectIds.high:
          swap layer.objectIds[pos], layer.objectIds[pos + 1]
      of vzoSendBackward:
        if pos > 0:
          swap layer.objectIds[pos], layer.objectIds[pos - 1]
      of vzoBringToFront:
        layer.objectIds.delete(pos)
        layer.objectIds.add id
      of vzoSendToBack:
        layer.objectIds.delete(pos)
        layer.objectIds.insert(id, 0)
  editor.commitVectorDocument(vokReorderSelection, beforeDoc, afterDoc)

proc undoVectorEdit*(editor: EditorVM): bool {.discardable.} =
  let stack = editor.vectorEditor.undoStack.val
  if stack.len == 0:
    return false
  let tx = stack[^1]
  let step = editor.inspector.sourceHistoryStep(
    editor.vectorEditor.undoStack.val, editor.vectorEditor.redoStack.val, redo = false)
  editor.vectorEditor.undoStack.val = stack[0 ..< stack.len - 1]
  editor.vectorEditor.redoStack.update proc(prev: seq[VectorEditTransaction]): seq[
      VectorEditTransaction] =
    result = prev
    result.add tx
  # The step acts on the edited symbol's document: the open document follows
  # it only when that symbol is the open one.
  editor.followVectorSymbolDocument(tx.beforeDocument)
  editor.applySourceHistoryStep(step, tx.sourceEdit, replaceExisting = false)
  editor.vectorEditor.unwrittenUndos.noteUnwrittenUndo(tx,
    editor.inspector.pendingSourceEdits.val)
  editor.vectorEditor.historyStepSymbol = tx.beforeDocument.source.symbolKey
  editor.vectorEditor.historySteps.val = editor.vectorEditor.historySteps.val + 1
  true

proc redoVectorEdit*(editor: EditorVM): bool {.discardable.} =
  let stack = editor.vectorEditor.redoStack.val
  if stack.len == 0:
    return false
  let tx = stack[^1]
  let step = editor.inspector.sourceHistoryStep(
    editor.vectorEditor.undoStack.val, editor.vectorEditor.redoStack.val, redo = true)
  editor.vectorEditor.redoStack.val = stack[0 ..< stack.len - 1]
  editor.vectorEditor.undoStack.update proc(prev: seq[VectorEditTransaction]): seq[
      VectorEditTransaction] =
    result = prev
    result.add tx
  # The step acts on the edited symbol's document: the open document follows
  # it only when that symbol is the open one.
  editor.followVectorSymbolDocument(tx.afterDocument)
  editor.applySourceHistoryStep(step, tx.sourceEdit, replaceExisting = false)
  editor.vectorEditor.historyStepSymbol = tx.afterDocument.source.symbolKey
  editor.vectorEditor.historySteps.val = editor.vectorEditor.historySteps.val + 1
  true

proc vectorSymbolContentIsDocument*(editor: EditorVM; index: int): bool =
  ## Whether the listed content of the symbol at ``index`` is the open
  ## vector document's: the document is that symbol's and holds that
  ## content. Every commit, undo and redo of the open symbol's edits sets
  ## the document first and then the list to the same content, which the
  ## canvas has already shown (it made the edit, or followed the step); a
  ## list that differs from the document -- another symbol opened, or the
  ## project's sources refreshed -- is content the canvas has not shown.
  let symbols = editor.vectorEditor.symbols.val
  if index < 0 or index >= symbols.len:
    return false
  let doc = editor.vectorEditor.document.val
  doc.source.symbolKey == symbols[index].name and
    doc.sourceSvgForDiagnostics == symbols[index].svgContent

proc openVectorSymbolSource*(editor: EditorVM): tuple[owned: bool; svg: string] =
  ## After an undo or redo: whether the step changed the open vector
  ## symbol's file (`owned`: the step's edit was made on the open symbol),
  ## and then the open symbol's content as the step left its file. The step
  ## made the step's before or after document the open document, so this is
  ## that document's symbol content. When the step's edit is another
  ## symbol's (one opened earlier), `owned` is false: the open symbol's file
  ## is not what the step changed.
  let symbols = editor.vectorEditor.symbols.val
  let selected = editor.vectorEditor.selectedSymbol.val
  if selected < 0 or selected >= symbols.len or
      editor.vectorEditor.historyStepSymbol != symbols[selected].name:
    return
  let doc = editor.vectorEditor.document.val
  if doc.source.symbolKey != symbols[selected].name or doc.symbols.len == 0:
    return
  (true, doc.symbols[0].svgContent)

proc createVectorEditorVM*(): VectorEditorVM =
  let activeTool = createSignal(vtSelect)
  let symbols = createSignal[seq[VectorSymbol]](@[])
  let document = createSignal(VectorDocument())
  let adapter = createSignal(selectedVectorAdapter())
  let diagnostics = createSignal[seq[VectorDiagnostic]](@[])
  let undoStack = createSignal[seq[VectorEditTransaction]](@[])
  let redoStack = createSignal[seq[VectorEditTransaction]](@[])
  let historySteps = createSignal(0)
  let searchFilter = createSignal("")
  let selectedSymbol = createSignal(-1)
  let zoom = createSignal(1.0)
  let panX = createSignal(0.0)
  let panY = createSignal(0.0)
  let showGrid = createSignal(true)
  let snapToGrid = createSignal(true)
  let gridSize = createSignal(8.0)

  let isEditing = createMemo[bool](proc(): bool =
    selectedSymbol.val >= 0
  )
  let isDirty = createMemo[bool](proc(): bool =
    ## Unsaved work, not "has history": history survives writes now, so a
    ## written document that remembers what you did is clean. Same rule as
    ## the inspector's `isDirty`; see `splitUnsavedHistory`.
    let split = splitUnsavedHistory(undoStack.val, redoStack.val)
    split.unsaved.len > 0 or split.reapply.len > 0
  )

  let filteredSymbols = createMemo[seq[VectorSymbol]](proc(): seq[VectorSymbol] =
    let query = searchFilter.val.toLowerAscii()
    let all = symbols.val
    if query.len == 0:
      return all
    result = @[]
    for s in all:
      if query in s.name.toLowerAscii() or query in s.category.toLowerAscii():
        result.add s
      else:
        for tag in s.tags:
          if query in tag.toLowerAscii():
            result.add s
            break
  )

  VectorEditorVM(
    activeTool: activeTool,
    symbols: symbols,
    document: document,
    adapter: adapter,
    diagnostics: diagnostics,
    undoStack: undoStack,
    redoStack: redoStack,
    historySteps: historySteps,
    searchFilter: searchFilter,
    filteredSymbols: filteredSymbols,
    selectedSymbol: selectedSymbol,
    isEditing: isEditing,
    isDirty: isDirty,
    zoom: zoom,
    panX: panX,
    panY: panY,
    showGrid: showGrid,
    snapToGrid: snapToGrid,
    gridSize: gridSize)

proc createFoundationEditorVM*(): FoundationEditorVM =
  let tokens = createSignal[seq[FoundationTokenEntry]](@[])
  let selectedCategory = createSignal(ftkColorPalette)
  let storyCategories = createSignal[set[FoundationTokenKind]]({})
  let selectedTokenKey = createSignal("")
  let searchFilter = createSignal("")
  let impacts = createSignal[seq[FoundationTokenImpact]](@[])
  let diagnostics = createSignal[seq[FoundationEditDiagnostic]](@[])
  let undoStack = createSignal[seq[FoundationEditHistoryEntry]](@[])
  let redoStack = createSignal[seq[FoundationEditHistoryEntry]](@[])
  let availableCategories = createMemo[seq[FoundationTokenKind]](proc(): seq[
      FoundationTokenKind] =
    # M2: when a foundation story imposes a category scope, only the kinds
    # inside that scope are offered; otherwise every kind present in the
    # token set is available (legacy behaviour).
    let scope = storyCategories.val
    for kind in allFoundationTokenKinds():
      if scope.len > 0 and kind notin scope:
        continue
      if tokens.val.anyIt(it.kind == kind):
        result.add kind)
  let filteredTokens = createMemo[seq[FoundationTokenEntry]](proc(): seq[
      FoundationTokenEntry] =
    # M2: a non-empty story scope shows EVERY token whose kind is in the
    # scope (so "Spacing & Radii" surfaces spacing + radius + widths at
    # once). With no scope the view keeps the legacy single-category
    # filter driven by the in-page category buttons.
    let scope = storyCategories.val
    let kind = selectedCategory.val
    let query = searchFilter.val
    for token in tokens.val:
      let inCategory =
        if scope.len > 0: token.kind in scope
        else: token.kind == kind
      if inCategory and token.tokenMatchesSearch(query):
        result.add token)
  let selectedToken = createMemo[FoundationTokenEntry](proc(): FoundationTokenEntry =
    let key = selectedTokenKey.val
    for token in tokens.val:
      if token.key.sameTokenKey(key):
        return token
    let filtered = filteredTokens.val
    if filtered.len > 0:
      filtered[0]
    else:
      FoundationTokenEntry())
  let isDirty = createMemo[bool](proc(): bool =
    ## Unsaved work, not "has history"; see the vector editor's `isDirty`.
    let split = splitUnsavedHistory(undoStack.val, redoStack.val)
    split.unsaved.len > 0 or split.reapply.len > 0)
  let hasDiagnostics = createMemo[bool](proc(): bool = diagnostics.val.len > 0)
  FoundationEditorVM(
    tokens: tokens,
    selectedCategory: selectedCategory,
    storyCategories: storyCategories,
    selectedTokenKey: selectedTokenKey,
    searchFilter: searchFilter,
    impacts: impacts,
    diagnostics: diagnostics,
    undoStack: undoStack,
    redoStack: redoStack,
    availableCategories: availableCategories,
    filteredTokens: filteredTokens,
    selectedToken: selectedToken,
    isDirty: isDirty,
    hasDiagnostics: hasDiagnostics)

proc createComponentVariantEditorVM*(): ComponentVariantEditorVM =
  let variants = createSignal[seq[ComponentVariantDefinition]](@[])
  let diagnostics = createSignal[seq[ComponentVariantDiagnostic]](@[])
  let stateDiagnostics = createSignal[seq[ComponentStateCoverageDiagnostic]](@[])
  let selectedVariant = createSignal(-1)
  let undoStack = createSignal[seq[ComponentVariantEditHistoryEntry]](@[])
  let redoStack = createSignal[seq[ComponentVariantEditHistoryEntry]](@[])
  let variantMatrix = createMemo[seq[ComponentVariantMatrixCell]](proc(): seq[
      ComponentVariantMatrixCell] =
    var component = ""
    let idx = selectedVariant.val
    let all = variants.val
    if idx >= 0 and idx < all.len:
      component = all[idx].component
    elif all.len > 0:
      component = all[0].component
    if component.len == 0:
      @[]
    else:
      variantMatrixPreviews(all, component)
  )
  let hasDiagnostics = createMemo[bool](proc(): bool =
    diagnostics.val.len > 0 or stateDiagnostics.val.len > 0)
  ComponentVariantEditorVM(
    variants: variants,
    diagnostics: diagnostics,
    stateDiagnostics: stateDiagnostics,
    selectedVariant: selectedVariant,
    undoStack: undoStack,
    redoStack: redoStack,
    variantMatrix: variantMatrix,
    hasDiagnostics: hasDiagnostics)

proc createAgentChatVM*(): AgentChatVM =
  let messages = createSignal[seq[ChatMessage]](@[])
  let sessionStatus = createSignal(asIdle)
  let accumulatedEdits = createSignal[seq[EditRecord]](@[])
  let inputText = createSignal("")
  let connectionState = createSignal("disconnected")
  let planEntries = createSignal[seq[string]](@[])
  let toolCalls = createSignal[seq[string]](@[])
  let proposedEdits = createSignal[seq[AgentEditProposal]](@[])
  let permissionRequests = createSignal[seq[AgentPermissionRequest]](@[])
  let lastPromptContext = createSignal(AgentPromptContext())
  let promptIncludesScreenshots = createSignal(false)
  let promptIncludesDomSnapshots = createSignal(false)
  let designSystemConstraints = createSignal[seq[string]](@[
    "Respect project-owned source schema and source-map ownership.",
    "Do not bypass component, token, variant, or story fixture ownership scopes.",
    "Preserve accessibility diagnostics and design-token constraints."
  ])
  let backend = createSignal(absUnconfigured)
  let stopReason = createSignal("")

  let messageCount = createMemo[int](proc(): int = messages.val.len)
  let turnQuestion = createSignal(none(AgentTurn))
  let turnCall = AgentTurnCall()
  let turn = createAsyncStream(proc(): Option[AgentTurn] = turnQuestion.val,
    proc(question: Option[AgentTurn]): ServiceStream[string] =
      if turnCall.source == nil: return nil
      turnCall.source(question.get))

  AgentChatVM(
    promptInFlightState: createSignal(false),
    turnQuestion: turnQuestion,
    turnCall: turnCall,
    turn: turn,
    closingSessionState: createSignal(false),
    cancelSupported: createSignal(false),
    activity: createSignal(ActivityTimeline()),
    placeholdersDismissed: createSignal(false),
    followOutput: true,
    controlConversationId: createSignal(""),
    messages: messages,
    sessionStatus: sessionStatus,
    accumulatedEdits: accumulatedEdits,
    inputText: inputText,
    connectionState: connectionState,
    planEntries: planEntries,
    toolCalls: toolCalls,
    proposedEdits: proposedEdits,
    permissionRequests: permissionRequests,
    lastPromptContext: lastPromptContext,
    promptIncludesScreenshots: promptIncludesScreenshots,
    promptIncludesDomSnapshots: promptIncludesDomSnapshots,
    designSystemConstraints: designSystemConstraints,
    backend: backend,
    stopReason: stopReason,
    messageCount: messageCount)

proc createReviewResultsVM*(): ReviewResultsVM =
  let violations = createSignal[seq[Violation]](@[])
  let annotations = createSignal[seq[ReviewAnnotation]](@[])

  let errorCount = createMemo[int](proc(): int =
    var count = 0
    for v in violations.val:
      if v.severity == vsError: inc count
    count
  )

  let warningCount = createMemo[int](proc(): int =
    var count = 0
    for v in violations.val:
      if v.severity == vsWarning: inc count
    count
  )

  let hasIssues = createMemo[bool](proc(): bool =
    violations.val.len > 0 or annotations.val.anyIt(it.state == ransOpen))

  ReviewResultsVM(
    violations: violations,
    annotations: annotations,
    errorCount: errorCount,
    warningCount: warningCount,
    hasIssues: hasIssues)

proc createProjectPreviewVM*(selectedStory: Signal[StoryRef];
    platform: Signal[Platform]; reloadGeneration: Signal[int] = nil): ProjectPreviewVM =
  let preview = ProjectPreviewVM(hook: defaultPreviewHook, sourceGeneration: createSignal(0))
  preview.current = createMemo[ProjectPreview](proc(): ProjectPreview =
    if reloadGeneration != nil: discard reloadGeneration.val
    # Tracked but unused: this read is the whole reason the signal exists.
    # `hook` is a field, not a signal, so a hot swap that installs a new
    # closure leaves this memo valid and the preview showing output from
    # code that is no longer on disk.
    discard preview.sourceGeneration.val
    preview.hook(selectedStory.val, platform.val)
  )
  preview

proc createFlowPlayerVM*(): FlowPlayerVM =
  let steps = createSignal[seq[FlowStep]](@[])
  let currentStep = createSignal(0)
  let playState = createSignal(psStopped)

  let totalSteps = createMemo[int](proc(): int = steps.val.len)
  let isFirstStep = createMemo[bool](proc(): bool = currentStep.val == 0)
  let isLastStep = createMemo[bool](proc(): bool =
    let total = steps.val.len
    total == 0 or currentStep.val >= total - 1
  )
  let currentAction = createMemo[string](proc(): string =
    let idx = currentStep.val
    let all = steps.val
    if idx >= 0 and idx < all.len: all[idx].action else: ""
  )

  FlowPlayerVM(
    steps: steps,
    currentStep: currentStep,
    playState: playState,
    totalSteps: totalSteps,
    isFirstStep: isFirstStep,
    isLastStep: isLastStep,
    currentAction: currentAction)

proc createEditorVM*(): EditorVM =
  ## Create the top-level editor ViewModel with all sub-VMs wired up.
  let activeView = createSignal(evStoryboard)
  let previousView = createSignal(evStoryboard)
  let vectorEditorTarget = createSignal(none(StoryRef))
  let vectorEditorUsages = createSignal[seq[VectorSymbolUsage]](@[])
  let vectorEditorUsageIndex = createSignal(0)
  let selectedStory = createSignal(StoryRef())
  let editMode = createSignal(emView)
  # TBAR-M3: surface defaults to ``sPreview``. The top-bar segmented
  # widget in shell.nim is wired to flip this signal between
  # ``sPreview`` and ``sSpec``.
  let surfaceSig = createSignal(sPreview)
  let panels = createSignal(PanelVisibility(sidebar: true, inspector: true))
  let editorTheme = createSignal("gold")
  when defined(js):
    try:
      # Gold Dark arrived as the new default (2026-12-07): a choice saved
      # before it existed is set aside once, so the editor opens in Gold
      # Dark; a later choice in Editor Settings sticks.
      if nondet.storageGet("isonim-editor-theme-gold-default").strip().len == 0:
        nondet.storageSet("isonim-editor-theme-gold-default", "1")
        nondet.storageSet("isonim-editor-theme", "gold")
      let savedTheme = nondet.storageGet("isonim-editor-theme").strip()
      if savedTheme.len > 0:
        editorTheme.val = normalizeEditorTheme(savedTheme)
    except: discard
    let initTheme = cstring(editorTheme.val)
    {.emit: ["if (typeof document !== 'undefined' && document.documentElement) { document.documentElement.setAttribute('data-theme', ", initTheme, "); }"].}
  # 2026-05-28: left sidebar starts at the historical 260 px (same
  # value the shell.nim DSL declared as the static ``width`` literal
  # before the resize affordance landed). Drag-resize updates this
  # signal; a reactive effect writes the value back to the sidebar's
  # inline width.
  let leftSidebarWidth = createSignal(260)
  # 2026-05-28: default right-panel width bumped 220 → 320. The right
  # sidebar hosts the AI Assistant chat by default (the chat panel is
  # the primary surface a user expects to land on), and the prior
  # 220 px width made chat bubbles cramped to the point of unusability.
  # Users can still narrow via the resize affordance back down to the
  # 240 px floor or widen to the 420 px ceiling.
  let rightPanelWidth = createSignal(320)
  # Editor spec "Resizable sidebars": widths persisted by an earlier session
  # are restored, clamped, before the first render. Missing, corrupt or
  # unavailable storage keeps the defaults.
  when defined(js):
    try:
      let stored = parseJson(nondet.storageGet(sidebarWidthsStorageKey))
      if stored.kind == JObject:
        if stored{"left"}.kind == JInt:
          leftSidebarWidth.val = clampLeftSidebarWidth(stored["left"].getInt)
        if stored{"right"}.kind == JInt:
          rightPanelWidth.val = clampRightPanelWidth(stored["right"].getInt)
    except: discard # Optional preference: defaults stand.
  # Right-sidebar top-level tab — Manual (inspector) vs Assistant
  # (chat). Defaults to Manual; the user toggles between them at
  # the top of the sidebar. Both tabs are always available.
  let rightSidebarTab = createSignal(rstManual)
  let platform = createSignal(pbWeb)
  let viewport = createSignal(defaultViewport(pbWeb))
  let previewZoom = createSignal(defaultPreviewZoom())
  let previewArea = createSignal(PreviewArea())
  let previewCellWidth = createSignal(tuiCellAdvanceEm * tuiCellFontSize)
  let previewFullScreen = createSignal(false)
  let previewControlsRevealed = createSignal(false)
  let responsiveBreakpoints = createSignal[seq[ResponsiveBreakpoint]](@[])
  let previewShowsPendingEdits = createSignal(false)
  let previewMissesPendingEdits = createSignal(false)
  let previewHoldRelease = createSignal(0)
  let previewSourceCaughtUp = createSignal(0)
  let previewRenderedWidth = createSignal(0)
  # The width every breakpoint question is asked at: what the preview is
  # really laid out at when that is known, and the chip's nominal width until
  # it is.
  let effectiveWidth = createMemo[int](proc(): int =
    let measured = previewRenderedWidth.val
    if measured > 0: measured else: viewport.val.width)
  # Narrowest-first order is the workspace's contract, so "the first one that
  # matches" is also "the tightest one that matches" -- which is what the
  # cascade does when overlapping `max-width` blocks all apply.
  let activeBreakpoint = createMemo[ResponsiveBreakpoint](
    proc(): ResponsiveBreakpoint =
      let width = effectiveWidth.val
      for bp in responsiveBreakpoints.val:
        let underMax = bp.maxWidth < 0 or width <= bp.maxWidth
        let overMin = bp.minWidth < 0 or width >= bp.minWidth
        if underMax and overMin:
          return bp
      ResponsiveBreakpoint(label: "", condition: "", minWidth: -1,
                           maxWidth: -1))
  let workspacePermissions = createSignal(defaultWorkspacePermissions())
  let workspaceSettingSpecs = createSignal[seq[WorkspaceSettingSpec]](@[])
  let workspaceSettingValues = createSignal[Table[string, string]](initTable[string, string]())
  let storySettingValues = createSignal[Table[string, Table[string, string]]](
    initTable[string, Table[string, string]]())
  let sourceAdapterReady = createSignal(false)
  let workspaceEditStage = createSignal(wesClean)
  let workspaceEditDiagnostics = createSignal[seq[WorkspaceEditDiagnostic]](@[])
  let workspaceBridgeRecovered = createSignal(false)
  let workspaceEditPatches = createSignal[seq[WorkspaceFilePatch]](@[])
  let workspaceEditAffectedStories = createSignal[seq[StoryRef]](@[])
  let workspaceEditFullReload = createSignal(false)
  let workspaceEditGeneratedArtifacts = createSignal[seq[string]](@[])
  let workspaceEditRequiredTestCommands = createSignal[seq[string]](@[])
  let workspaceEditReviewDiagnostics = createSignal[seq[WorkspaceEditDiagnostic]](@[])
  let livePreviewReloadGeneration = createSignal(0)
  let previewCaptureFault = createSignal(PreviewCaptureFault())
  let commandStates = createSignal[seq[EditorCommandState]](@[])
  let commandPaletteOpen = createSignal(false)
  let performanceBudgets = createSignal(defaultEditorPerformanceBudgets())
  let telemetryEvents = createSignal[seq[EditorTelemetryEvent]](@[])
  let telemetryOverlayVisible = createSignal(false)
  let designSystemSchema = createSignal(DesignSystemSchema())

  let sidebar = createSidebarVM()
  let storyboard = createStoryboardVM()
  let vectorEditor = createVectorEditorVM()
  # Phase E.1 (2026-05-28): the inspector's ``availableVariables``
  # Memo and ``propertyBindings`` signal require access to the
  # foundations token signal so the variable picker (Phase E.3)
  # stays reactive across foundation edits. Construct foundations
  # first so we can pass its ``tokens`` signal into the inspector.
  let foundations = createFoundationEditorVM()
  let inspector = createInspectorVM(designSystemSchema, foundations.tokens)
  let variants = createComponentVariantEditorVM()
  # Multi-chat seed: every EditorVM starts with exactly one chat
  # session so the ``vm.chat`` accessor always resolves. Phase P
  # (2026-05-29): the seed title reads ``"Edit with AI"``
  # (``firstChatDefaultTitle``) — a clear invitation rather than a
  # button-y ``"New chat"`` header. Additional chats spawned via
  # the Assistant-tab ``+`` button fall back to ``"New chat"`` /
  # ``"New chat 2"`` / … per ``defaultChatTitleFor``.
  let firstChat = createChatSession("chat-1", firstChatDefaultTitle)
  let chats = createSignal[seq[ChatSession]](@[firstChat])
  let activeChatId = createSignal("chat-1")
  # Phase F: AI drawer starts CLOSED.  When running in the browser the
  # ``when defined(js)`` shim below reads any previously persisted
  # state from ``localStorage`` and seeds the open flag + active id
  # accordingly so reloads restore the drawer the user left visible.
  let aiDrawerOpen = createSignal(false)
  when defined(js):
    var storedOpen = 0
    var storedActive = cstring""
    var storedDrawer = cstring""
    try: storedDrawer = nondet.storageGet("isonim-editor-ai-drawer").cstring
    except: discard # Native browser errors must retain the old optional fallback.
    {.emit: ["""
      try {
        const raw = """, storedDrawer, """;
        if (raw) {
          const parsed = JSON.parse(raw);
          if (parsed && parsed.open) { """, storedOpen, """ = 1; }
          if (parsed && typeof parsed.activeChatId === 'string') {
            """, storedActive, """ = parsed.activeChatId;
          }
        }
      } catch (e) { /* localStorage unavailable / corrupt — ignore */ }
    """].}
    let storedActiveStr = $storedActive
    if storedActiveStr.len > 0:
      # Honour the persisted active chat id only when it still resolves
      # to a real session (the seed chat is ``chat-1`` so this is true
      # by default).  Mismatched ids fall through to the default seed.
      for session in chats.val:
        if session.id == storedActiveStr:
          activeChatId.val = storedActiveStr
          break
    if storedOpen != 0:
      aiDrawerOpen.val = true
  let review = createReviewResultsVM()
  let preview = createProjectPreviewVM(selectedStory, platform, livePreviewReloadGeneration)
  let flowPlayer = createFlowPlayerVM()
  # M57 contract: ``streamingPreview`` is documented as an optional
  # handle (see the type doc on ``EditorVM.streamingPreview``). The
  # default constructor leaves it nil so headless tests observe the
  # documented "no streaming-preview attached" baseline. Consumers
  # that need the streaming-preview VM (the JS bundle's canvas mount,
  # the chrome-layout tests, the RS-M11 Pattern A bridge client, etc.)
  # assign ``vm.streamingPreview = newStreamingPreviewVM(...)`` after
  # ``createEditorVM`` returns.

  let hasSelection = createMemo[bool](proc(): bool =
    selectedStory.val.name.len > 0
  )

  result = EditorVM(
    activeView: activeView,
    previousView: previousView,
    vectorEditorTarget: vectorEditorTarget,
    vectorEditorUsages: vectorEditorUsages,
    vectorEditorUsageIndex: vectorEditorUsageIndex,
    selectedStory: selectedStory,
    editMode: editMode,
    surfaceSig: surfaceSig,
    panels: panels,
    editorTheme: editorTheme,
    leftSidebarWidth: leftSidebarWidth,
    rightPanelWidth: rightPanelWidth,
    rightSidebarTab: rightSidebarTab,
    platform: platform,
    viewport: viewport,
    previewZoom: previewZoom,
    previewArea: previewArea,
    previewCellWidth: previewCellWidth,
    previewFullScreen: previewFullScreen,
    previewControlsRevealed: previewControlsRevealed,
    controlConnected: true,
    agentControlApproval: createSignal(false),
    controlActivity: createSignal(newSeq[JsonNode]()),
    controlFocusTarget: createSignal(""),
    controlHighlightTarget: createSignal(""),
    controlOperations: initTable[string, JsonNode](),
    responsiveBreakpoints: responsiveBreakpoints,
    previewShowsPendingEdits: previewShowsPendingEdits,
    previewMissesPendingEdits: previewMissesPendingEdits,
    previewHoldRelease: previewHoldRelease,
    previewSourceCaughtUp: previewSourceCaughtUp,
    previewRenderedWidth: previewRenderedWidth,
    activeBreakpoint: activeBreakpoint,
    workspacePermissions: workspacePermissions,
    workspaceSettingSpecs: workspaceSettingSpecs,
    workspaceSettingValues: workspaceSettingValues,
    workspaceSettingChangedHook: nil,
    storySettingValues: storySettingValues,
    storySettingChangedHook: nil,
    sourceAdapterReady: sourceAdapterReady,
    workspaceEditStage: workspaceEditStage,
    locallyEditedTokens: createSignal[seq[string]](@[]),
    autoSaveGeneration: createSignal(0),
    workspaceEditDiagnostics: workspaceEditDiagnostics,
    workspaceBridgeRecovered: workspaceBridgeRecovered,
    workspaceEditPatches: workspaceEditPatches,
    workspaceEditAffectedStories: workspaceEditAffectedStories,
    workspaceEditFullReload: workspaceEditFullReload,
    workspaceEditGeneratedArtifacts: workspaceEditGeneratedArtifacts,
    workspaceEditRequiredTestCommands: workspaceEditRequiredTestCommands,
    workspaceEditReviewDiagnostics: workspaceEditReviewDiagnostics,
    livePreviewReloadGeneration: livePreviewReloadGeneration,
    previewCaptureFault: previewCaptureFault,
    commandStates: commandStates,
    commandPaletteOpen: commandPaletteOpen,
    performanceBudgets: performanceBudgets,
    telemetryEvents: telemetryEvents,
    telemetryOverlayVisible: telemetryOverlayVisible,
    designSystemSchema: designSystemSchema,
    sidebar: sidebar,
    storyboard: storyboard,
    inspector: inspector,
    vectorEditor: vectorEditor,
    foundations: foundations,
    variants: variants,
    chats: chats,
    activeChatId: activeChatId,
    aiDrawerOpen: aiDrawerOpen,
    review: review,
    preview: preview,
    flowPlayer: flowPlayer,
    streamingPreview: nil,
    hasSelection: hasSelection)
  result.adoptChat(firstChat.vm)

  # Phase F: persist drawer open + active chat id back to localStorage
  # whenever either signal flips.  The shim quietly no-ops when the
  # browser blocks storage (private mode / disabled cookies).
  when defined(js):
    let persistOpen = aiDrawerOpen
    let persistActive = activeChatId
    createRenderEffect proc() =
      let open = persistOpen.val
      let active = persistActive.val
      try:
        nondet.storageSet("isonim-editor-ai-drawer",
          $(%*{"open": open, "activeChatId": active}))
      except: discard # Preserve optional preferences even for native JS storage errors.

proc workspaceSettingsStorageKey*(workspaceId: string): string =
  "isonim-editor-workspace-settings:" & (if workspaceId.len > 0: workspaceId else: "default")

proc workspaceSetting*(vm: EditorVM; key: string; fallback = ""): string =
  ## Read the active value of workspace-wide setting `key` reactively.
  let vals = vm.workspaceSettingValues.val
  if vals.hasKey(key): vals[key] else: fallback

proc persistWorkspaceSettings(vm: EditorVM; vals: Table[string, string]) =
  when defined(js):
    try:
      var obj = newJObject()
      for k, v in vals:
        obj[k] = %v
      nondet.storageSet(workspaceSettingsStorageKey(vm.workspaceId), $obj)
    except: discard
  else:
    discard vm
    discard vals

proc initWorkspaceSettings*(vm: EditorVM;
                            specs: seq[WorkspaceSettingSpec];
                            onChanged: WorkspaceSettingChangedHook = nil;
                            forceDefaults: seq[string] = @[]) =
  ## Install project-defined workspace settings onto `vm`, restoring persisted
  ## values from storage when they still match a declared option (unless listed
  ## in `forceDefaults`, e.g., an explicit URL query override).
  vm.workspaceSettingSpecs.val = specs
  vm.workspaceSettingChangedHook = onChanged
  var merged = initTable[string, string]()
  let existing = vm.workspaceSettingValues.value
  var stored = initTable[string, string]()
  when defined(js):
    try:
      let raw = nondet.storageGet(workspaceSettingsStorageKey(vm.workspaceId))
      if raw.len > 0:
        let node = parseJson(raw)
        if node.kind == JObject:
          for k, v in node:
            if v.kind == JString:
              stored[k] = v.getStr
    except: discard

  for spec in specs:
    var chosen = spec.defaultValue
    if spec.key notin forceDefaults:
      var candidate = ""
      if existing.hasKey(spec.key):
        candidate = existing[spec.key]
      elif stored.hasKey(spec.key):
        candidate = stored[spec.key]
      if candidate.len > 0:
        for opt in spec.options:
          if opt.value == candidate:
            chosen = candidate
            break
    if chosen.len == 0 and spec.options.len > 0:
      chosen = spec.options[0].value
    merged[spec.key] = chosen
  vm.workspaceSettingValues.val = merged
  if onChanged != nil:
    for spec in specs:
      onChanged(spec.key, merged.getOrDefault(spec.key, spec.defaultValue))

proc setWorkspaceSetting*(vm: EditorVM; key, value: string) =
  ## Update a workspace-wide setting, persist it, notify the project hook,
  ## and reload previews when the setting declares `reloadsPreview`.
  var specFound = false
  var reloads = true
  for spec in vm.workspaceSettingSpecs.value:
    if spec.key == key:
      specFound = true
      reloads = spec.reloadsPreview
      var valid = false
      for opt in spec.options:
        if opt.value == value:
          valid = true
          break
      if not valid and spec.options.len > 0:
        return
      break
  var next = vm.workspaceSettingValues.value
  if next.getOrDefault(key, "") == value and specFound:
    return
  next[key] = value
  vm.workspaceSettingValues.val = next
  vm.persistWorkspaceSettings(next)
  if vm.workspaceSettingChangedHook != nil:
    vm.workspaceSettingChangedHook(key, value)
  if reloads:
    vm.preview.sourceGeneration.val = vm.preview.sourceGeneration.value + 1

proc resetWorkspaceSettings*(vm: EditorVM; keys: seq[string] = @[]) =
  ## Reset all workspace-wide settings (or only those listed in `keys`) back to
  ## their declared `defaultValue`. Fires `workspaceSettingChangedHook` for
  ## each changed key and bumps `sourceGeneration` once if any changed key
  ## declares `reloadsPreview`.
  var next = vm.workspaceSettingValues.value
  var changedKeys: seq[tuple[k, v: string]] = @[]
  var needsReload = false
  for spec in vm.workspaceSettingSpecs.value:
    if keys.len > 0 and spec.key notin keys:
      continue
    var defVal = spec.defaultValue
    if defVal.len == 0 and spec.options.len > 0:
      defVal = spec.options[0].value
    if next.getOrDefault(spec.key, "") != defVal:
      next[spec.key] = defVal
      changedKeys.add((spec.key, defVal))
      if spec.reloadsPreview:
        needsReload = true
  if changedKeys.len == 0:
    return
  vm.workspaceSettingValues.val = next
  vm.persistWorkspaceSettings(next)
  if vm.workspaceSettingChangedHook != nil:
    for entry in changedKeys:
      vm.workspaceSettingChangedHook(entry.k, entry.v)
  if needsReload:
    vm.preview.sourceGeneration.val = vm.preview.sourceGeneration.value + 1

proc storySettingsKey*(story: StoryRef): string =
  story.group & "/" & story.name

proc storySettingSpecsFor*(vm: EditorVM; story: StoryRef): seq[WorkspaceSettingSpec] =
  ## Look up the declared per-story settings for `story` from the sidebar groups.
  for group in vm.sidebar.groups.val:
    if group.name != story.group:
      continue
    for item in group.items:
      if item.name == story.name:
        return item.settings
  @[]

proc activeStorySettingSpecs*(vm: EditorVM): seq[WorkspaceSettingSpec] =
  ## Declared per-story settings for the currently selected story (empty if none).
  vm.storySettingSpecsFor(vm.selectedStory.val)

proc initStorySettings*(vm: EditorVM; onChanged: StorySettingChangedHook = nil) =
  ## Seed default per-story setting values for every story that declares
  ## `StoryItem.settings`, preserving any existing session values for matching
  ## valid options.
  vm.storySettingChangedHook = onChanged
  let existing = vm.storySettingValues.value
  var merged = initTable[string, Table[string, string]]()
  for group in vm.sidebar.groups.value:
    for item in group.items:
      if item.settings.len == 0:
        continue
      let skey = group.name & "/" & item.name
      var storyVals = initTable[string, string]()
      let prevStory = existing.getOrDefault(skey, initTable[string, string]())
      for spec in item.settings:
        var chosen = spec.defaultValue
        if prevStory.hasKey(spec.key):
          let cand = prevStory[spec.key]
          if spec.options.len == 0:
            chosen = cand
          else:
            for opt in spec.options:
              if opt.value == cand:
                chosen = cand
                break
        if chosen.len == 0 and spec.options.len > 0:
          chosen = spec.options[0].value
        storyVals[spec.key] = chosen
      merged[skey] = storyVals
  vm.storySettingValues.val = merged

proc storySetting*(vm: EditorVM; story: StoryRef; key: string; fallback = ""): string =
  ## Reactively read the active value of per-story setting `key` for `story`.
  let allVals = vm.storySettingValues.val
  let skey = storySettingsKey(story)
  if allVals.hasKey(skey) and allVals[skey].hasKey(key):
    return allVals[skey][key]
  for spec in vm.storySettingSpecsFor(story):
    if spec.key == key:
      if spec.defaultValue.len > 0: return spec.defaultValue
      if spec.options.len > 0: return spec.options[0].value
  fallback

proc setStorySetting*(vm: EditorVM; story: StoryRef; key, value: string) =
  ## Update a story-scoped setting for `story`, notify `storySettingChangedHook`,
  ## and bump `sourceGeneration` when the setting declares `reloadsPreview`.
  let specs = vm.storySettingSpecsFor(story)
  var specFound = false
  var reloads = false
  for spec in specs:
    if spec.key == key:
      specFound = true
      reloads = spec.reloadsPreview
      var valid = false
      for opt in spec.options:
        if opt.value == value:
          valid = true
          break
      if not valid and spec.options.len > 0:
        return
      break
  let skey = storySettingsKey(story)
  var allVals = vm.storySettingValues.value
  var storyVals = allVals.getOrDefault(skey, initTable[string, string]())
  if storyVals.getOrDefault(key, "") == value and specFound:
    return
  storyVals[key] = value
  allVals[skey] = storyVals
  vm.storySettingValues.val = allVals
  if vm.storySettingChangedHook != nil:
    vm.storySettingChangedHook(story, key, value)
  if reloads:
    vm.preview.sourceGeneration.val = vm.preview.sourceGeneration.value + 1

proc resetStorySettings*(vm: EditorVM; story: StoryRef; keys: seq[string] = @[]) =
  ## Reset story-scoped settings for `story` back to their declared defaults.
  let specs = vm.storySettingSpecsFor(story)
  if specs.len == 0: return
  let skey = storySettingsKey(story)
  var allVals = vm.storySettingValues.value
  var storyVals = allVals.getOrDefault(skey, initTable[string, string]())
  var changedKeys: seq[tuple[k, v: string]] = @[]
  var needsReload = false
  for spec in specs:
    if keys.len > 0 and spec.key notin keys:
      continue
    var defVal = spec.defaultValue
    if defVal.len == 0 and spec.options.len > 0:
      defVal = spec.options[0].value
    if storyVals.getOrDefault(spec.key, "") != defVal:
      storyVals[spec.key] = defVal
      changedKeys.add((spec.key, defVal))
      if spec.reloadsPreview:
        needsReload = true
  if changedKeys.len == 0:
    return
  allVals[skey] = storyVals
  vm.storySettingValues.val = allVals
  if vm.storySettingChangedHook != nil:
    for entry in changedKeys:
      vm.storySettingChangedHook(story, entry.k, entry.v)
  if needsReload:
    vm.preview.sourceGeneration.val = vm.preview.sourceGeneration.value + 1
