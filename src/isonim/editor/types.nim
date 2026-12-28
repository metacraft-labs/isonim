## IsoNim Editor — shared types used across all ViewModels.
## Pure data types with no rendering or presentation logic.

type
  # --- Story types ---
  StoryKind* = enum
    skFoundation   ## Design token display (colors, typography, spacing)
    skComponent    ## Individual component in a specific state
    skPattern      ## Composition pattern (forms, tables, navigation)
    skPage         ## Full page composition with realistic data
    skFlow         ## Multi-step user navigation sequence
    skGuideline    ## Usage guideline (do/don't, content, motion, a11y)
    skVectorSymbol ## M-EVP-8: Reusable SVG symbol (icon/illustration).
                   ## Carries a sidebar "edit" affordance that opens the
                   ## vector editor (see ``openVectorEditor``).

  SidebarSection* = enum
    ssUserJourneys
    ssPages
    ssComponents
    ssFoundations
    ssGuidelines

  SidebarSectionExpansion* = object
    userJourneys*: bool
    pages*: bool
    components*: bool
    foundations*: bool
    guidelines*: bool

  StoryRef* = object
    ## Reference to a specific story in the storyboard.
    group*: string ## e.g. "TaskRow", "TaskApp", "First Task"
    name*: string  ## e.g. "Active task", "Empty State", step name
    kind*: StoryKind
    index*: int    ## Position within its group

  StoryGroup* = object
    ## A group of related stories (one component, page, or flow).
    name*: string
    kind*: StoryKind
    description*: string
    items*: seq[StoryItem]
    expanded*: bool

  StoryItem* = object
    ## A single story entry in the sidebar.
    name*: string
    description*: string
    kind*: StoryKind
    group*: string ## Parent group name
    route*: string ## Optional app route path (e.g. "/", "/admin") for screen-link navigation
    usesVectorSymbols*: seq[string]
      ## M-EVP-8: names of vector symbols this story references. The
      ## vector editor's usage-context companion reads this to surface
      ## every Page/Component that uses the symbol being edited.
    foundationCategories*: set[FoundationTokenKind]
      ## M2: optional per-foundation-story token-category scope. When a
      ## `skFoundation` story declares a non-empty set, selecting it
      ## restricts the foundations view to tokens whose `kind` is in this
      ## set (e.g. a "Typography" story shows only ``ftkTypographyScale``;
      ## a "Spacing & Radii" story shows ``ftkSpacingScale`` +
      ## ``ftkRadiusScale`` + ``ftkBreakpoint`` together). Empty (the
      ## default) preserves the legacy behaviour — the story shows the
      ## whole token set filtered by the in-page category buttons — so
      ## single-story pilots are byte-unchanged. This is a general
      ## framework capability; no project-specific category names are
      ## hard-coded in the editor.
    settings*: seq[WorkspaceSettingSpec]
      ## Optional story-scoped settings surfaced ONLY when this story is
      ## active (in the story's own settings bar/menu — never crowding the
      ## global workspace top bar). Reuses `WorkspaceSettingSpec` and the
      ## standard constructors in `workspace_controls.nim`.
    folderPaths*: seq[string]
      ## Optional hierarchical folder / taxonomy paths within this story's
      ## group (separated by `" / "`, e.g., `@["Omniscience / Display Modes",
      ## "By Editor Backend / Monaco"]`). Empty places the story directly under
      ## its group (legacy flat behavior). Listing multiple paths places the
      ## exact same story in multiple branches of the sidebar hierarchy to
      ## support multi-criteria taxonomies.

  StoryRenderMetadata* = object
    ## Project-owned render metadata for a story, separate from sidebar copy.
    story*: StoryRef
    title*: string
    sourceFile*: string
    sourceLine*: int
    fixtureName*: string
    renderKind*: string

  # --- Edit mode ---
  EditMode* = enum
    emSpec ## Spec mode (Phase I/J/L, 2026-05-28). Centre column shows
           ## the spec editor (TipTap, editable); right sidebar shows
           ## the AI assistant. ``setEditMode`` couples ``surfaceSig``
           ## to ``sSpec`` when ``emSpec`` is selected.
    emView ## Normal view — component interactions work
    emComment ## Click-to-select — comments are gathered for the AI assistant
    emEdit ## Click-to-select — inspector populates on click

  # --- Editor surface (TBAR-M3) ---
  Surface* = enum
    ## Top-bar surface toggle introduced in TBAR-M3. The editor switches
    ## between the live preview workspace and the per-brief markdown
    ## spec pane via the segmented control in the top toolbar.
    ##
    ##   * ``sPreview`` — the default surface. Shows the preview canvas
    ##     plus the right-side property/AI-assistant panel.
    ##   * ``sSpec`` — read-only brief markdown view in this milestone
    ##     (TBAR-M4 replaces the placeholder with a TipTap-backed
    ##     renderer). The right-side property panel is hidden while
    ##     this surface is active so brief reading stays distraction
    ##     free.
    sPreview
    sSpec

  EditorCommandKind* = enum
    eckEdit
    eckComment
    eckInspect
    eckApply
    eckRevert
    eckSave
    eckDiscard
    eckDuplicate
    eckDelete
    eckCreateVariant
    eckCreateStory
    eckOpenSource
    eckSelectPrevious
    eckSelectNext
    eckSelectParent
    eckSelectChild
    eckFocusInspector
    eckIncrementProperty
    eckDecrementProperty
    eckUndo
    eckRedo
    eckToggleSidebar
    eckToggleInspector
    eckOpenCommandPalette
    eckNavigateLayersUp
    eckNavigateLayersDown
    eckOpenStory
    eckSetViewport
    eckOpenPanel
    eckClosePanel
    eckSelectItem
    eckFocusTarget
    eckHighlightItem
    eckBuildProject
    eckCapturePreview

  EditorCommandRequest* = object
    kind*: EditorCommandKind
    storyId*, target*, viewportSlug*: string
    component*, variantKey*, stateKey*: string
    select*, focus*, highlight*: bool

  EditorCommandStatus* = enum
    ecsAvailable
    ecsDisabled
    ecsRunning
    ecsSucceeded
    ecsFailed

  EditorCommandPermission* = enum
    ecpReadSource
    ecpWriteSource
    ecpCreateStory
    ecpCreateVariant
    ecpDuplicate
    ecpDelete

  EditorWorkspacePermissions* = object
    readSource*: bool
    writeSource*: bool
    createStory*: bool
    createVariant*: bool
    duplicate*: bool
    delete*: bool

  WorkspaceSettingControlKind* = enum
    ## Presentation style for a project-defined workspace or story setting.
    ## `wskAuto` applies the IsoNim control guidelines automatically:
    ##   - 2 choices with icons  -> compact icon toggle (e.g. Moon / Sun theme toggle)
    ##   - 2 choices without icons -> compact segmented pills
    ##   - >2 choices            -> labeled dropdown picker with search
    ## `wskCustom` lets a workspace mount its own bespoke control via
    ## `customControlMount`.
    wskAuto
    wskSegmented
    wskIconToggle
    wskDropdown
    wskCustom

  WorkspaceSettingPlacement* = enum
    ## Where a workspace-wide setting is placed so projects with complex global
    ## settings never fight for top-bar space:
    ##   - `wspAuto` (default): placed directly in the central top bar only when
    ##     ungrouped (`group.len == 0`) and within the compact top-bar budget;
    ##     grouped or overflow settings automatically live inside the organized
    ##     Workspace Settings Menu popover.
    ##   - `wspTopBar`: pinned directly in the central top bar (reserve for 1-2
    ##     truly universal quick-toggles such as Dark/Light Theme or Language).
    ##   - `wspMenu`: placed inside the organized Workspace Settings Menu popover
    ##     (grouped by `group`, supporting arbitrary nesting via `" / "`).
    wspAuto
    wspTopBar
    wspMenu

  WorkspaceCustomControlHost* = RootRef
    ## Opaque host element handed to a `wskCustom` control mount (the DOM
    ## container element on JS, nil on native).

  WorkspaceCustomControlMount* = proc(
      host: WorkspaceCustomControlHost;
      getValue: proc(): string;
      setValue: proc(v: string)) {.closure.}
    ## Escape hatch allowing a project to mount any bespoke picker when
    ## the standard controls (`wskIconToggle`, `wskSegmented`, `wskDropdown`)
    ## do not fit the project's needs.

  WorkspaceSettingOption* = object
    ## One selectable option for a project-defined workspace or story setting
    ## (e.g., `"dark"` -> `"Dark"`).
    value*: string
    label*: string
    icon*: string
      ## Optional canonical icon key (`"moon"`, `"sun"`, `"globe"`, `"palette"`,
      ## `"sliders"`).

  WorkspaceSettingSpec* = object
    ## Project-defined setting spec reused for both workspace-wide settings
    ## (top bar + organized Settings Menu) and story-scoped settings (`StoryItem.settings`).
    key*: string
    label*: string
    defaultValue*: string
    options*: seq[WorkspaceSettingOption]
    controlKind*: WorkspaceSettingControlKind
    placement*: WorkspaceSettingPlacement
      ## Top-bar vs organized Settings Menu placement (`wspAuto` by default).
    group*: string
      ## Optional hierarchical menu section path separated by `" / "`
      ## (e.g., `"Appearance"`, `"Editor / Diff"`, `"Debugging / Omniscience"`).
      ## Any non-empty `group` automatically organizes the setting inside the
      ## Settings Menu (unless explicitly overridden with `wspTopBar`).
    description*: string
      ## Optional concise helper caption shown inside the Settings Menu row.
    icon*: string
      ## Optional leading icon key for the picker trigger (e.g. `"globe"` for a
      ## language picker, `"palette"` for a multi-theme picker).
    searchable*: bool
      ## Force search input in dropdowns (also enabled automatically for
      ## `wskDropdown` and `wskAuto` with >2 options).
    visibleWhenKey*: string
      ## Optional conditional visibility: show this setting only when the
      ## setting named `visibleWhenKey` currently equals `visibleWhenValue`.
    visibleWhenValue*: string
    reloadsPreview*: bool
      ## When true (default), changing this setting bumps
      ## `vm.preview.sourceGeneration` so every preview frame re-renders from
      ## `previewHook`. When false, `onWorkspaceSettingChanged` /
      ## `onStorySettingChanged` applies the change live in place (e.g., DOM
      ## attributes on live preview iframes) while future story switches still
      ## read the updated value.
    customControlMount*: WorkspaceCustomControlMount
      ## Optional custom mount invoked when `controlKind == wskCustom`.

  WorkspaceSettingChangedHook* = proc(key, value: string) {.closure.}
  StorySettingChangedHook* = proc(story: StoryRef; key, value: string) {.closure.}

  EditorCommandState* = object
    kind*: EditorCommandKind
    label*: string
    status*: EditorCommandStatus
    diagnostic*: string
    sourceFile*: string
    sourceLine*: int

  EditorShortcutBinding* = object
    kind*: EditorCommandKind
    shortcut*: string
    scope*: string
    description*: string

  EditorCommandPaletteEntry* = object
    kind*: EditorCommandKind
    label*: string
    shortcut*: string
    section*: string
    status*: EditorCommandStatus
    diagnostic*: string

  EditorPerformanceBudgetKind* = enum
    epbkStorySelection
    epbkElementSelection
    epbkModeSwitch
    epbkPropertyEditPreview
    epbkSaveReload
    epbkLargeSidebarSearch

  EditorPerformanceBudget* = object
    kind*: EditorPerformanceBudgetKind
    label*: string
    maxMs*: int

  EditorTelemetryEvent* = object
    name*: string
    durationMs*: int
    budgetKind*: EditorPerformanceBudgetKind
    withinBudget*: bool
    detail*: string

  # --- Editor default view ---
  EditorView* = enum
    evStoryboard      ## Default: canvas showing user flow diagrams
    evComponentDetail ## Component page: hero, variants, props, guidelines
    evComponentEdit   ## Editable state: CSS inspector + live preview
    evPagePreview     ## Full page preview (Home, Destination Detail, etc.)
    evFoundationsPage ## Dedicated design-token foundations editing workflow
    evVectorEditor    ## SVG vector editor for design system symbols

  # --- Storyboard canvas ---
  CanvasItem* = object
    ## A screen/page thumbnail on the storyboard canvas.
    storyRef*: StoryRef
    x*, y*: float          ## Position on canvas
    width*, height*: float ## Thumbnail dimensions
    label*: string

  FlowConnection* = object
    ## Arrow connecting two screens on the storyboard.
    fromItem*: int   ## Index into canvasItems
    toItem*: int
    trigger*: string ## e.g. "Taps + button", "Swipes left"
    label*: string   ## Optional annotation

  # --- Inspector ---
  InspectorSection* = enum
    isLayout          ## Display, flex/grid, alignment, gap, overflow
    isSize            ## Width, height, min/max, flex grow/shrink
    isSpacing         ## Visual box model: margin + padding
    isPosition        ## Position mode, top/right/bottom/left, z-index
    isFill            ## Background color, gradients, opacity
    isStroke          ## Border width, color, style, radius
    isTypography      ## Font, weight, size, line-height, alignment, decoration
    isEffects         ## Shadows, blur, backdrop-blur, blend, transforms
    isTransitions     ## CSS transitions and animations
    isFilters         ## CSS filter functions (brightness, contrast, etc.)
    isState           ## ViewModel signal editor
    isSource          ## Source ownership, cascade, and impact controls
    # Phase C (2026-05-28): the section catalogue in the spec
    # (`isonim-specs/isonim-editor.md` §"Section catalogue")
    # introduces four sections that did not exist in the M19
    # twelve-section enum: Appearance, Selection colors,
    # Component properties, Export. The slugs `appearance`,
    # `selection-colors`, `component-properties`, and `export` in
    # ``inspectorPlaceholderSections`` map to these.
    isAppearance      ## Opacity, corner radius, blend mode, individual corners
    isSelectionColors ## Auto-computed colours present in the selection
    isComponentProps  ## Component instance variant / state / slot properties
    isExport          ## Export settings (size, format, suffix) per entry

  # --- Component detail page ---
  UsageExample* = object
    ## A Do/Don't example pair.
    description*: string
    isDo*: bool ## true = Do, false = Don't

  ComponentProp* = object
    ## A configurable property on a component.
    name*: string
    propType*: string ## e.g. "string", "bool", "FilterMode"
    defaultVal*: string
    description*: string

  AccessibilityNote* = object
    ## Keyboard/ARIA/screen reader guidance.
    topic*: string ## e.g. "Keyboard", "ARIA", "Screen Reader"
    description*: string

  # --- CSS value input ---
  CSSUnit* = enum
    cuPx, cuEm, cuRem, cuPercent, cuVw, cuVh, cuAuto, cuNone

  CSSValueInput* = object
    ## A numeric CSS value with unit, for scrub-able inputs.
    value*: float
    unit*: CSSUnit
    property*: string ## CSS property name

  # --- Layout helpers ---
  DisplayMode* = enum
    dmBlock, dmFlex, dmGrid, dmInline, dmInlineBlock, dmInlineFlex, dmNone

  FlexDirection* = enum
    fdRow, fdRowReverse, fdColumn, fdColumnReverse

  AlignValue* = enum
    avStart, avCenter, avEnd, avStretch, avBaseline, avSpaceBetween,
      avSpaceAround, avSpaceEvenly

  # --- Vector editor ---
  VectorTool* = enum
    vtSelect    ## Select / move / resize
    vtPen       ## Pen tool: click corners, drag curves
    vtPencil    ## Freehand drawing
    vtRectangle ## Rectangle / rounded rect
    vtEllipse   ## Circle / ellipse
    vtPolygon   ## Regular polygon (n-gon)
    vtStar      ## Star shape
    vtLine      ## Straight line / arrow
    vtText      ## Text on canvas
    vtPathEdit  ## Direct node/handle editing

  BooleanOp* = enum
    boUnion, boSubtract, boIntersect, boExclude, boFlatten

  NodeType* = enum
    ntSmooth     ## Symmetric handles (curve through)
    ntCorner     ## Sharp corner (no handles)
    ntAsymmetric ## Independent handle lengths

  VectorHandleKind* = enum
    vhkIn
    vhkOut

  VectorPathNode* = object
    id*: string
    x*, y*: float
    inX*, inY*: float
    outX*, outY*: float
    nodeType*: NodeType
    selected*: bool

  VectorAlignment* = enum
    vaLeft
    vaCenter
    vaRight
    vaTop
    vaMiddle
    vaBottom

  VectorDistributeAxis* = enum
    vdaHorizontal
    vdaVertical

  VectorZOrder* = enum
    vzoBringForward
    vzoSendBackward
    vzoBringToFront
    vzoSendToBack

  FillType* = enum
    ftSolid, ftLinearGradient, ftRadialGradient, ftPattern, ftNone

  StrokeCapStyle* = enum
    scButt, scRound, scSquare

  StrokeJoinStyle* = enum
    sjMiter, sjRound, sjBevel

  VectorBackendKind* = enum
    vbFabric
    vbPaperJs
    vbSvgJsPlugins
    vbMethodDraw
    vbCustom

  VectorAdapterCapability* = enum
    vacSelection
    vacHitTesting
    vacTransformControls
    vacDrawingTools
    vacPathEditing
    vacTextEditing
    vacGrouping
    vacLayerOrdering
    vacSerialization
    vacSvgImport
    vacSvgExport
    vacAccessibilityMetadata
    vacOptimization
    vacPathBooleanOps
    vacPathDataEditing

  VectorPathBackendOperation* = enum
    vpboUnite
    vpboSubtract
    vpboIntersect
    vpboExclude
    vpboMoveSegment

  VectorPathBackendContract* = object
    backend*: VectorBackendKind
    libraryName*: string
    libraryVersion*: string
    browserGlobal*: string
    license*: string
    operations*: seq[VectorPathBackendOperation]
    adapterModule*: string
    sourceBacked*: bool

  VectorLibraryCandidate* = object
    name*: string
    version*: string
    license*: string
    backend*: VectorBackendKind
    capabilities*: seq[VectorAdapterCapability]
    runtimeNotes*: string
    interopNotes*: string
    selected*: bool
    selectionReason*: string

  VectorAdapterContract* = object
    backend*: VectorBackendKind
    libraryName*: string
    libraryVersion*: string
    adapterModule*: string
    browserGlobal*: string
    license*: string
    capabilities*: seq[VectorAdapterCapability]
    usesThirdPartyInteraction*: bool
    unsupportedAdvancedOperations*: seq[string]

  VectorShapeKind* = enum
    vskRect
    vskEllipse
    vskLine
    vskPath
    vskPolygon
    vskStar
    vskText
    vskGroup
    vskSymbolUse

  VectorAccessibilityRole* = enum
    varDecorative
    varSemantic
    varInteractive

  VectorAccessibilityMeta* = object
    title*: string
    desc*: string
    ariaLabel*: string
    role*: VectorAccessibilityRole
    focusable*: bool

  VectorSourceOrigin* = object
    symbolKey*: string
    file*: string
    schemaKey*: string
    sourceMapKey*: string

  VectorObject* = object
    id*: string
    name*: string
    kind*: VectorShapeKind
    layerId*: string
    x*, y*, width*, height*: float
    rotation*: float
    pathData*: string
    pathNodes*: seq[VectorPathNode]
    text*: string
    fill*: string
    stroke*: string
    strokeWidth*: float
    dashArray*: string
    strokeCap*: StrokeCapStyle
    strokeJoin*: StrokeJoinStyle
    opacity*: float
    gradient*: string
    blendMode*: string
    children*: seq[string]
    symbolRef*: string
    keptTransform*: string
      ## The transform list the object's content applied to it that
      ## ``rotation`` does not express -- an enclosing group's, or the
      ## object's own when it is not a rotation about the object's centre --
      ## written verbatim, outermost first. ``rotation`` is applied inside it:
      ## the angle of its last ``rotate()`` plus any further rotation about
      ## the object's centre.
    keptAttributes*: seq[tuple[name, value: string]]
      ## Attributes of the object's element that the editor does not model
      ## (``class``, ``rx``, ``fill-rule``, ``data-*``, ...), under
      ## ``style`` the declarations of its style it does not model, and the
      ## inheritable properties an enclosing group gave it. Written back
      ## verbatim, in order, so an edit of the object keeps them.
    source*: VectorSourceOrigin
    a11y*: VectorAccessibilityMeta

  VectorLayer* = object
    id*: string
    name*: string
    visible*: bool
    locked*: bool
    objectIds*: seq[string]

  VectorSymbolDefinition* = object
    id*: string
    name*: string
    svgContent*: string
    source*: VectorSourceOrigin
    a11y*: VectorAccessibilityMeta

  VectorDocument* = object
    id*: string
    name*: string
    viewBox*: string
    width*, height*: float
    layers*: seq[VectorLayer]
    objects*: seq[VectorObject]
    symbols*: seq[VectorSymbolDefinition]
    selectedIds*: seq[string]
    source*: VectorSourceOrigin
    a11y*: VectorAccessibilityMeta

  VectorOperationKind* = enum
    vokImportSvg
    vokOptimizeSvg
    vokExportSvg
    vokSelect
    vokDuplicate
    vokDelete
    vokGroup
    vokUngroup
    vokReorderLayer
    vokSetProperty
    vokSetViewBox
    vokAddShape
    vokReuseSymbol
    vokBooleanPath
    vokMovePathSegment
    vokSelectPathNode
    vokMovePathNode
    vokInsertPathNode
    vokDeletePathNode
    vokConvertPathNode
    vokDragPathHandle
    vokAlignSelection
    vokDistributeSelection
    vokReorderSelection
    vokNudgeSelection
    vokSnapSelection

  VectorPropertyKind* = enum
    vpkFill
    vpkStroke
    vpkGradient
    vpkDashArray
    vpkStrokeCap
    vpkStrokeJoin
    vpkOpacity
    vpkTransform
    vpkBlendMode

  VectorPropertyEditRequest* = object
    objectId*: string
    kind*: VectorPropertyKind
    value*: string

  VectorDiagnosticKind* = enum
    vdkMissingLibrary
    vdkUnsupportedOperation
    vdkMissingDocument
    vdkMissingSelection
    vdkMissingObject
    vdkInvalidSvg
    vdkMissingTitle
    vdkMissingDescription
    vdkMissingAria
    vdkContrastViolation
    vdkInvalidFocusability

  VectorDiagnostic* = object
    kind*: VectorDiagnosticKind
    message*: string
    objectId*: string
    schemaKey*: string

  VectorOperationResult* = object
    ok*: bool
    operation*: VectorOperationKind
    document*: VectorDocument
    sourceEdit*: SourceEditPlan
    diagnostics*: seq[VectorDiagnostic]

  VectorEditTransaction* = object
    operation*: VectorOperationKind
    beforeDocument*: VectorDocument
    afterDocument*: VectorDocument
    sourceEdit*: SourceEditPlan
    lastWrite*: SourceWriteReceipt
      ## The most recent completed write of this entry's plan, or of the plan
      ## that undid it; see ``CSSPropertyEditTransaction.lastWrite``. Kept so
      ## that undo after an automatic save restores exactly the lines the
      ## write replaced instead of being lost with the save.
    lastWriteApplied*: bool
      ## ``lastWrite`` applied this entry's edit rather than undoing it.

  VectorSymbol* = object
    ## A reusable vector symbol in the design system.
    name*: string
    category*: string   ## e.g. "Icons", "Illustrations", "Logos"
    svgContent*: string ## Raw SVG source
    tags*: seq[string]  ## Searchable tags
    width*, height*: float

  VectorSymbolUsage* = object
    ## M-EVP-8: a single Page/Component story that references the vector
    ## symbol currently loaded in the vector editor. Drives the
    ## usage-context companion panel (split for <=3 usages, carousel for
    ## >3 usages).
    story*: StoryRef
    anchor*: string    ## Optional element path / fragment selector
    thumbnail*: string ## Optional thumbnail URI / inline SVG

  PropertyOrigin* = enum
    poTailwindClass ## From a Tailwind utility in class="..."
    poSetStyle      ## From a direct setStyle call
    poThemeToken    ## From themeColor/themeSpacing
    poConstant      ## From a Nim const/let
    poInherited     ## Inherited from parent/theme

  PropertyInfo* = object
    ## A single CSS property with its value and source origin.
    name*: string         ## CSS property name (e.g. "padding")
    value*: string        ## Resolved/computed value (e.g. "16px")
    authoredValue*: string ## Optional exact declared value, kept distinct from geometry.
    authoredFromCapture*: bool
      ## ``authoredValue`` is what the preview's capture read off the deciding
      ## block (a variable or function a computed value would hide), or what
      ## the project's writer reads for that block's declaration from source
      ## (`viewmodels.withSourceAuthoredValues`: `1.50px` where the capture
      ## reads `1.5px`), shown and used to refuse a canvas drag, but no
      ## statement that the side is its own declaration: a shorthand edit
      ## still moves the side where nothing else says which declaration
      ## decides it.
    unmeasured*: string
      ## Why the preview's capture did not read this value at rest, in plain
      ## words (its `@withheld` line: a state rule a running transition or
      ## animation depends on stayed in force while the capture read the
      ## page, and it may change this value), or "".
      ## ``value`` is then empty: what the page shows is not the value at
      ## rest, and an edit that starts from it is refused with this reason.
    decidingRule*: string
      ## For a side of a simple shorthand (`padding-top`, a corner radius):
      ## which declaration block decides the rendered value, as the preview's
      ## capture measured it -- its at-rule conditions and selector
      ## (`@media (max-width: 640px) .card`), `style` for the element's inline
      ## style, `none` when nothing declares it, "" when not measured. A
      ## writer's `ruleDeclarations` names its rule the same way, so an edit
      ## of that rule moves only the sides it decides.
    cascadeDecider*: string
      ## Which declaration decides this property for the element at rest, as
      ## the preview runtime's cascade resolver measured it when the
      ## selection was captured, longhand by longhand (importance, layers,
      ## specificity, order, the `@media` and `@supports` conditions that
      ## hold; flow-relative properties mapped by the element's writing mode
      ## and direction, `all`, and animations, which override every normal
      ## declaration): the rule, named as `decidingRule` names one, `style`
      ## for the inline style, or `@animation <name>` for a CSS animation
      ## (`@animation` for a script one). A rule whose name another rule
      ## that may style the element and declares this property also carries
      ## (the same selector in another style sheet, or in a sheet imported
      ## into a layer) is named also by where it is, and a rule of a shadow
      ## tree (a `:host` or `::slotted()` rule) always by its tree:
      ## `name @in place`
      ## (`cascadeDeciderPhrase`), which is never a writer's rule name. ""
      ## when nothing declares it, when different declarations decide its
      ## longhands (`cascadeDeciders` lists them), when the resolver cannot
      ## tell (`cascadeUndecided`), or when the answer could not be told
      ## soundly (a sheet the preview cannot read, a declaring rule under a
      ## condition it cannot evaluate, an element inside a shadow tree).
    cascadeConditions*: string
      ## The at-rule conditions ``cascadeDecider`` applies under (`@media
      ## (max-width: 640px)`), "" for a rule that applies wherever its
      ## selector matches. Where several rules decide its longhands, each
      ## one's conditions, separated by U+001F.
    cascadeStated*: bool
      ## The resolver answered for this property when the selection was
      ## captured: ``cascadeDeciders`` and ``cascadeHomes`` are then its
      ## complete answer (or ``cascadeUndecided`` says why it has none), and
      ## an edit of a rule in neither changes nothing the element renders.
    cascadeDeciders*: seq[string]
      ## The declarations that decide one of this property's longhands at
      ## rest, named as ``cascadeDecider`` names one.
    cascadeVia*: string
      ## The flow-relative declaration or `all` through which
      ## ``cascadeDecider`` decides it (`padding-block-start`), "" when it
      ## decides it through the property itself, a shorthand or a longhand.
    cascadeUndecided*: string
      ## Why the resolver cannot tell which declaration decides this
      ## property at rest (a flow-relative property under a writing mode the
      ## editor does not map, an animation whose effect at rest cannot be
      ## read), "" when it can. An edit of any rule is then refused: it
      ## might change nothing the element renders.
    previewDeclared*: string
      ## What the block of ``previewDeclaredRule`` holds for this property in
      ## the preview's stylesheet, as the CSSOM serialises it (`1.5px` for a
      ## source `1.50px`), "" when the capture did not read one (no rule
      ## decides it, the name is ambiguous, or another matching rule declares
      ## `all` or a logical property that can set it). The editor shows a
      ## source declaration as authored only where it is this same value
      ## (`viewmodels.withSourceAuthoredValues`).
    previewDeclaredRule*: string
      ## The rule ``previewDeclared`` was read from, named as
      ## ``cascadeDecider`` names one.
    cascadeHomes*: seq[string]
      ## The matching rules where a normal declaration of this property
      ## would outrank ``cascadeDecider``, by name. An edit that inserts the
      ## property into one of them decides it. When ``cascadeStated``: every
      ## matching rule where an edit of the property, made as the project's
      ## writer makes it (its declaration changed in place keeping its
      ## priority, or a missing one added after the rule's last declaration),
      ## would decide one of its longhands -- the deciding rule among them
      ## unless a later flow-relative or `all` declaration in it still wins.
      ## A name is listed only when an edit of every matching rule carrying
      ## it that declares the property (of every one, where none does) would
      ## (``cascadeUnsure`` otherwise): of several rules of one name, the
      ## writer's is taken to be one that declares the property.
    cascadeUnsure*: seq[string]
      ## When ``cascadeStated``: the names of matching rules for which the
      ## resolver cannot tell whether an edit of the rule a writer means by
      ## that name changes what renders -- several rules carrying the name
      ## declare the property and an edit of one would decide it while an
      ## edit of another would not, or, none declaring it, a rule carrying it
      ## sits where the resolver cannot judge it (a condition it cannot
      ## evaluate, a nested rule). An edit of a rule so named is refused
      ## with that reason.
    cascadeAnyStated*: bool
      ## The capture stated ``cascadeHomesAny``, ``cascadeUnsureAny`` and
      ## ``cascadeDecidersAny``; without them they are read as
      ## ``cascadeHomes``, ``cascadeUnsure`` and ``cascadeDeciders``.
    cascadeHomesAny*: seq[string]
    cascadeUnsureAny*: seq[string]
    cascadeDecidersAny*: seq[string]
      ## ``cascadeHomes``, ``cascadeUnsure`` and ``cascadeDeciders`` taken
      ## over every matching rule carrying a name, whether it declares the
      ## property or not, a deciding rule named with its place wherever
      ## another rule carries its name. The answer the editor uses when the
      ## writer says its rule does not declare the property, or does not say
      ## (`WorkspaceEditAdapter.editRuleDeclares`): the rule of its name
      ## that declares the property is then not taken for the writer's.
    sourceOwner*: string
      ## For a side of a simple shorthand in a native source project: the
      ## property whose declaration decides it in its rule, as the catalog
      ## reports it (`sourceDeclarations`) -- the side itself, or its
      ## shorthand when the shorthand comes later. "" when not reported.
    nativeShorthandSides*: seq[string]
    nativeShorthandSidesStated*: bool
      ## For a simple shorthand in a native source project whose writer
      ## states it (`decides`): the sides the shorthand decides in the rule
      ## its edit writes, so a canvas drag previews only those.
    nativeSourceShared*: bool ## Compiler binding owns a shared CSS rule, never a local override.
    nativeSourceToken*: bool ## Verified direct reference edits its declared literal token owner.
    nativeSourceOffered*: bool
      ## An explicit native binding offers this property for editing, also
      ## when no declaration sets it (e.g. after Reset removed it): a value
      ## typed into it is inserted into the binding's rule.
    nativeRemovalStated*: bool
      ## The native source project stated whether its writer can remove the
      ## declaration that owns this property (``nativeRemovalRefusal``).
    nativeRemovalRefusal*: string
      ## Why the native writer cannot remove that declaration, "" when it can.
    nativeEditRefusal*: string
      ## Why the native writer cannot change this property for the selected
      ## element alone (its declaration is in a rule shared by a selector
      ## list), "" when it can. The row is read-only with this reason.
    origin*: PropertyOrigin
    originDetail*: string ## e.g. "class:p-4" or "themeColor(\"primary\")"
    sourceLine*: int      ## Line in source file
    sourceFile*: string   ## Source file path
    sharedCount*: int     ## How many elements share this origin (0 = local only)
    schemaKey*: string    ## Project schema key when this is schema-owned
    tokenName*: string    ## Token name when token-backed
    variantKey*: string   ## Responsive/state variant key when variant-backed
    directStyleAllowed*: bool ## True only when the source map permits direct edits

  CSSPropertyCategory* = enum
    cpcLayout
    cpcFlexGrid
    cpcSize
    cpcSpacing
    cpcPosition
    cpcTypography
    cpcColor
    cpcBorder
    cpcEffects
    cpcFilters
    cpcTransitions
    cpcTransforms
    cpcOverflow
    cpcInteractionState
    cpcAccessibilityVisual

  CSSValueKind* = enum
    cvkKeyword
    cvkLength
    cvkPercentage
    cvkLengthPercentage
    cvkColor
    cvkGradient
    cvkShadow
    cvkFontStack
    cvkZIndex
    cvkOpacity
    cvkTimingFunction
    cvkTokenReference
    cvkTransform
    cvkTransition
    cvkFilter
    cvkOverflow
    cvkAccessibility

  CSSSourcePlanKind* = enum
    cspStructuredSchemaUpdate
    cspTokenUpdate
    cspTailwindClassReplacement
    cspInlineStyleUpdate
    cspPropertyAddition
    cspPropertyRemoval

  CSSResponsiveVariant* = enum
    crvBase
    crvHover
    crvFocus
    crvActive
    crvDisabled
    crvSm
    crvMd
    crvLg
    crvXl

  CSSPropertyValue* = object
    ## Parsed and normalized CSS value used by the source-backed edit engine.
    kind*: CSSValueKind
    raw*: string
    canonical*: string
    unit*: string
    numeric*: float
    tokenName*: string
    variant*: CSSResponsiveVariant

  SourceScopeChoiceKind* = enum
    sskLocalInstance
    sskStoryFixture
    sskComponentSchemaApi
    sskSharedClass
    sskComponentToken
    sskSemanticToken
    sskGlobalPrimitiveToken

  PreviewCaptureAction* = enum
    ## What a read of the browser preview at rest was for.
    pcaSelect   ## capturing a selection
    pcaDrag     ## starting a canvas handle drag
    pcaCommand  ## a canvas context-menu command
    pcaEdit     ## an inspector edit, which the preview shows by reading its rules

  PreviewCaptureFault* = object
    ## A read of the browser preview at rest that could not put the page
    ## back as it was, or that was refused because an earlier one could
    ## not. Every name is the one a person sees: elements as the Layers
    ## panel names them, rules by their selector as written.
    action*: PreviewCaptureAction
    element*: string     ## the element the read was for
    earlier*: string     ## for a refused read: the element whose read left the page changed
    rules*: seq[string]  ## style rules left changed
    others*: seq[string] ## anything else left changed (a transition's time)
    scrolls*: seq[string] ## what was left scrolled to another position
    refused*: bool       ## refused: the page is still changed by an earlier read
    dismissed*: bool     ## hidden by the person; the page may still be changed

  SourceScopeRiskLevel* = enum
    ssrNone
    ssrLow
    ssrMedium
    ssrHigh

  SourceScopeImpact* = object
    ownerLabel*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    usageCount*: int
    affectedComponents*: seq[string]
    affectedStories*: seq[StoryRef]
    riskLevel*: SourceScopeRiskLevel
    summary*: string

  SourceScopeChoice* = object
    kind*: SourceScopeChoiceKind
    label*: string
    ownerLabel*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    editable*: bool
    usageCount*: int
    affectedComponents*: seq[string]
    affectedStories*: seq[StoryRef]
    riskLevel*: SourceScopeRiskLevel
    impact*: SourceScopeImpact
    reason*: string
    detail*: string
      ## What a programmer needs to know about it; not shown on screen
      ## (`refusal_log`).
    authorsValue*: bool
      ## This scope's owner is known to set the property's current value:
      ## its schema node is keyed by the property's own identity (schema
      ## key, token, variant key), or is the element's own (by its schema
      ## key or a source-ownership edge) and declares a value for the
      ## property, or the property's provenance names this scope (a class,
      ## token or compiled declaration). False for the local instance, for
      ## an owner that could hold the property but declares none, and for a
      ## node offered only as part of the owner component's design chain.
      ## The row's default scope is the one that authors the value
      ## (`property_commit.defaultScopeIndex`).

  SharedDesignEditorCategory* = enum
    sdecColor
    sdecSpacing
    sdecRadii
    sdecTypography
    sdecShadowElevation
    sdecMotion
    sdecComponentToken
    sdecSemanticToken
    sdecSharedClass
    sdecUnsupported

  SharedDesignEditorStatus* = enum
    sdesEditable
    sdesReadOnly
    sdesUnsupported

  SharedDesignFlowKind* = enum
    sdfEditValue
    sdfDetach
    sdfPromote
    sdfTokenize

  SharedDesignCommitPreview* = object
    property*: string
    sourceScope*: SourceScopeChoiceKind
    plan*: SourceEditPlan
    sourceDiff*: string
    affectedComponents*: seq[string]
    affectedStories*: seq[StoryRef]
    livePreviewable*: bool
    dependentExamplesLivePreviewed*: bool
    rebuildRequired*: bool
    fullReloadRequired*: bool
    regenerationRequired*: bool
    reloadRequired*: bool
    previewStateLabel*: string
    diagnostics*: seq[PropertyEditDiagnostic]

  SharedDesignPropertyEditor* = object
    property*: string
    category*: SharedDesignEditorCategory
    value*: CSSPropertyValue
    sourceScope*: SourceScopeChoice
    status*: SharedDesignEditorStatus
    readOnlyReason*: string
    commitPreview*: SharedDesignCommitPreview
    flowCapabilities*: seq[SharedDesignFlowKind]
    diagnostics*: seq[PropertyEditDiagnostic]

  SharedDesignEditResult* = object
    status*: PropertyEditStatus
    editor*: SharedDesignPropertyEditor
    sourceEdit*: SourceEditPlan
    diagnostics*: seq[PropertyEditDiagnostic]
    sideFollowers*: seq[(string, string)]
      ## The shorthand sides the accepted edit's rule decides, as the source
      ## renders them (`CSSPropertyEditTransaction.sideFollowersAfter`), for
      ## the preview to set after the edited declaration.
    previewRule*: string
      ## The rule the project's writer writes for the accepted edit
      ## (`CSSPropertyEditTransaction.previewRule`), or "".

  CSSPropertyEditorVM* = object
    ## Headless property editor contract. Views may render controls from this.
    property*: string
    category*: CSSPropertyCategory
    value*: CSSPropertyValue
    allowedValueKinds*: seq[CSSValueKind]
    origin*: PropertyOrigin
    sourcePlanKind*: CSSSourcePlanKind
    sharedCount*: int
    supportsLocalScope*: bool
    supportsSharedScope*: bool
    sourceScopeChoices*: seq[SourceScopeChoice]
    impactSummaries*: seq[SourceScopeImpact]
    diagnostics*: seq[PropertyEditDiagnostic]

  LongTailPropertyEvidenceStatus* = enum
    ltpesValidated
    ltpesReadOnly
    ltpesBrowserLimited
    ltpesConsumerUnvalidated
    ltpesUnsupported

  LongTailPropertyEvidenceRow* = object
    ## M49 evidence ledger for non-core CSS/property editor families.
    family*: string
    representativeProperties*: seq[string]
    status*: LongTailPropertyEvidenceStatus
    sourceWrite*: bool
    headlessValidation*: bool
    browserBehavior*: bool
    visualEvidence*: bool
    metacraftEvidence*: bool
    limitations*: string
    implementationReferences*: seq[string]

  PrimitiveControlFamily* = enum
    pcfNumeric
    pcfColor
    pcfGradient
    pcfShadow
    pcfTypography
    pcfBorderRadiusStroke
    pcfMotion

  SourceSpan* = object
    file*: string
    line*: int
    column*: int
    endLine*: int
    endColumn*: int

  LayoutControlFamily* = enum
    lcfFlexAutoLayout
    lcfGrid
    lcfConstraints
    lcfResponsiveOverride
    lcfCanvasGuide

  LayoutControlCapability* = enum
    lccFlexDirection
    lccFlexWrap
    lccGap
    lccPadding
    lccAlign
    lccJustify
    lccDistribution
    lccHugFillFixedSizing
    lccChildOrder
    lccPerChildAlignment
    lccGridTemplateTracks
    lccGridGap
    lccGridPlacement
    lccGridAutoFlow
    lccGridNamedAreas
    lccConstraints
    lccMinMax
    lccIntrinsicContentSizing
    lccAspectRatio
    lccOverflowStrategy
    lccBreakpointScopedOverride
    lccProjectDefinedMode
    lccSpacingMeasurement
    lccGapOverlay
    lccAlignHandle
    lccResizeHandle
    lccSnapLine
    lccLayoutDiagnostic
    lccSourceRoutedPlan

  ResponsiveModeKind* = enum
    rmkDesktop
    rmkTablet
    rmkMobile
    rmkProjectDefined

  ResponsiveEditMode* = object
    key*: string
    label*: string
    kind*: ResponsiveModeKind
    sourceSpan*: SourceSpan

  PrimitiveControlCapability* = enum
    pccSelectAllFocus
    pccLabelScrub
    pccPrecisionModifiers
    pccArrowIncrement
    pccUnitCycle
    pccMathExpression
    pccMinMaxValidation
    pccReset
    pccTokenBinding
    pccUndoJournal
    pccSwatches
    pccVariableMode
    pccColorFormats
    pccOpacity
    pccEyedropper
    pccCopyPaste
    pccContrastPreview
    pccGradientStops
    pccGradientAngle
    pccGradientType
    pccShadowLayers
    pccShadowCrosshair
    pccInsetShadow
    pccElevationToken
    pccTypographyStyle
    pccResponsiveText
    pccTruncateWrap
    pccLinkedCorners
    pccSideSpecificStroke
    pccCanvasHandle
    pccBezierCurve
    pccMotionPreset
    pccReducedMotionDiagnostic
    pccLivePreview
    pccSourceCommit

  PrimitiveControlModel* = object
    ## Normalized, source-aware model for a primitive property control.
    family*: PrimitiveControlFamily
    property*: string
    raw*: string
    canonical*: string
    unit*: string
    numeric*: float
    tokenName*: string
    sourcePlanKind*: CSSSourcePlanKind
    sourceSerialized*: string
    livePreviewValue*: string
    minValue*: float
    maxValue*: float
    valid*: bool
    reducedMotionDiagnostic*: string
    capabilities*: seq[PrimitiveControlCapability]
    diagnostics*: seq[PropertyEditDiagnostic]

  CSSSourcePreview* = object
    plan*: SourceEditPlan
    beforeText*: string
    afterText*: string

  CSSSourceConflict* = object
    file*: string
    property*: string
    expectedOldValue*: string
    actualValue*: string
    message*: string

  PropertyEditKind* = enum
    pekCss
    pekLayout
    pekState

  PropertyEditScope* = enum
    pesUnspecified
    pesLocal
    pesShared

  PropertyEditOrigin* = enum
    peoInspector
    peoReviewFix
    peoAgent

  PropertyEditStatus* = enum
    pesAccepted
    pesRejected
    pesNeedsScope

  PropertyEditDiagnosticKind* = enum
    pedUnsupportedDirectStyle
    pedViewModelBoundary
    pedTokenDrift
    pedAccessibility
    pedSharedScopeRequired
    pedMissingSelection
    pedUnknownProperty
    pedInvalidCssValue
    pedInvalidTokenReference
    pedInvalidPropertyCombination
    pedSchemaViolation
    pedSourceConflict
    pedUnresolvedStyleBinding
      ## A styling construct the DSL captured but could not resolve to any
      ## CSS property -- a class that is in no class index, or an attribute
      ## whose value is computed at runtime. Carried so the inspector can say
      ## so: a construct that silently does nothing is the defect
      ## ``Styling-Substrate-Evaluation.md`` ranks worst, not a non-event.

  PropertyEditDiagnostic* = object
    kind*: PropertyEditDiagnosticKind
    message*: string
    detail*: string
      ## What a programmer needs to know about it; not shown on screen
      ## (`refusal_log`).
    file*: string
    line*: int
    property*: string

  PropertyEditRequest* = object
    property*: string
    newValue*: string
    kind*: PropertyEditKind
    scope*: PropertyEditScope
    origin*: PropertyEditOrigin

  ResponsiveBreakpoint* = object
    ## One width-based `@media` block the PROJECT's stylesheet defines.
    ##
    ## Supplied by the workspace rather than configured in the editor, because
    ## the stylesheet is the only place this is actually true. A configured
    ## list is a second home for the same fact and the two drift the first
    ## time somebody adds a query -- and the editor shows these to tell the
    ## user which breakpoint an edit will land in, so a stale list is a wrong
    ## promise rather than a cosmetic bug.
    label*: string       ## For the UI: "≤ 1080px".
    condition*: string   ## Verbatim prelude: "@media (max-width:1080px)".
    minWidth*: int       ## -1 when unbounded below.
    maxWidth*: int       ## -1 when unbounded above.

  DeclarationPriority* = enum
    ## Whether a declaration carries an `!important`, as a writer read it.
    dpUnknown    ## not stated: nothing is checked
    dpNormal     ## no priority
    dpImportant  ## `!important`

  SourceEditPlan* = object
    ## Source patch description produced by headless editing.
    file*: string
    line*: int
    property*: string
    oldValue*: string
    newValue*: string
    originDetail*: string
    scope*: PropertyEditScope
    sourceScope*: SourceScopeChoiceKind
    planKind*: CSSSourcePlanKind
    schemaKey*: string
    tokenName*: string
    variantKey*: string
    sourceScopeChoices*: seq[SourceScopeChoice]
    reversible*: bool
    previewBefore*: string
    previewAfter*: string
    formatterHook*: string
    regeneratorHook*: string
    conflictKey*: string
    expectedOldValue*: string
    expectedPriority*: DeclarationPriority
      ## Whether the declaration ``expectedOldValue`` was read from carried
      ## an `!important` when the edit was made, as its writer reported it
      ## then (`WorkspacePatchResult.matchedPriority`). The inspector shows a
      ## value without its priority, so the value alone cannot say; a write
      ## that finds the priority appeared or disappeared since is refused,
      ## as a change someone else made after the edit was staged (editor
      ## spec "Saving"). `dpUnknown` (the default) checks nothing.
    viewportWidth*: int
      ## The preview width, in CSS pixels, the edit was made at.
      ##
      ## Carried on the plan because a responsive stylesheet has no single
      ## answer to "which rule owns this property" -- it has one answer per
      ## width. `.tagline` takes its size from the base rule above 1080px and
      ## from a `@media` block below it, so an adapter handed only the
      ## selector and the property has to guess, and guessing wrong writes a
      ## declaration the cascade discards. Zero means "not supplied", which
      ## adapters read as the unconditional base-rule behaviour.
    breakpointCondition*: string
      ## A responsive override (editor spec "Full CSS Property Inspector":
      ## the Layout section exposes responsive overrides as source-backed CSS
      ## concepts): the verbatim `@media` prelude, one of the project's
      ## `ResponsiveBreakpoint.condition`s, that the declaration is written
      ## inside -- in the rule the plan's entry owns, repeated under that
      ## condition -- rather than in the rule that decides at the preview
      ## width. Empty for every other edit. Only an entry whose writer states
      ## `WorkspaceEditableSchemaEntry.breakpointOverrides` is handed such a
      ## plan; the editor refuses it at the act everywhere else.
    nativeSourceBefore*, nativeSourceAfter*: string ## Guarded owned declaration receipts for exact undo.
    nativeSchemaKey*: string
      ## The native source project's editable-declaration key a removal was
      ## written through. Its undo restores the removed line through
      ## ``restoreWrite``-style receipt (the transaction's ``lastWrite``) and
      ## must name the entry, which may no longer be offered once its only
      ## declaration is gone.
    historyId*: int
      ## The inspector history transaction this plan belongs to; 0 for plans
      ## that no history entry owns. Lets a completed write be credited to
      ## the exact entry whose plan produced it, rather than to whichever
      ## entry happens to share its property slot.
    restoreWrite*: SourceWriteReceipt
      ## Set (``restoreWrite.recorded``) on the plan that undoes or redoes an
      ## already-written edit. The framework puts back exactly the text that
      ## write replaced, at the place it wrote it, and refuses when that text
      ## is no longer identifiable. It never calls the project's ``patchFile``
      ## for such a plan: a value string cannot say WHICH declaration to
      ## restore, and asking a writer to find one is how an undo rewrote an
      ## unrelated sibling edit that happened to share its value.

  SourceWriteReceipt* = object
    ## The exact text one applied source plan replaced in one file.
    ##
    ## Line-granular: ``before`` and ``after`` are whole lines, so the block a
    ## write appended (a marker line) or rewrote (a declaration) is identified
    ## by its full text rather than by the value inside it.
    recorded*: bool
    file*: string
    offset*: int          ## Where the block starts in ``afterContent``.
    before*: string       ## The lines the write replaced (may be empty).
    after*: string        ## The lines the write put there (may be empty).
    afterContent*: string ## The whole file immediately after the write.
    sequence*: int
      ## Order of this write among all writes in the session (1-based, one
      ## counter for every history). Lets a redo tell that an earlier edit to
      ## the same slot was written AFTER this receipt, which makes the receipt
      ## stale even though nothing outside the editor touched the file.
    uniqueWhenWritten*: bool
      ## ``after`` occurred exactly once, on line boundaries, in
      ## ``afterContent``. Only then can a later single occurrence be known
      ## to be the one this write produced rather than an identical,
      ## pre-existing line.
    afterHash*: string
      ## SHA-1 of ``afterContent``, carried INSTEAD of it by a native source
      ## project's receipt: its browser never holds the file, and the worker
      ## that restores the receipt reads the file itself and compares.

  SourceEditAdapter* = proc(plan: SourceEditPlan): bool {.closure.}

  PropertyEditResult* = object
    status*: PropertyEditStatus
    record*: EditRecord
    sourceEdit*: SourceEditPlan
    diagnostics*: seq[PropertyEditDiagnostic]
    sideFollowers*: seq[(string, string)]
      ## The shorthand sides the accepted edit's rule decides, as the source
      ## renders them (`CSSPropertyEditTransaction.sideFollowersAfter`), for
      ## the preview to set after the edited declaration.
    previewRule*: string
      ## The rule the project's writer writes for the accepted edit
      ## (`CSSPropertyEditTransaction.previewRule`), or "".

  SelectionOrigin* = enum
    ## Where a selection came from. The editor has exactly one selection
    ## (``vm.inspector.selectedElement``); the origin is not part of it,
    ## it only tells the status-bar breadcrumb whether the user is
    ## walking the trail the breadcrumb already shows, or has jumped
    ## somewhere else entirely.
    soExternal   ## Scene graph, preview click, keyboard nav, commands
    soBreadcrumb ## The status-bar breadcrumb walking its own trail

  BreadcrumbEntry* = object
    ## One clickable segment of the status-bar element trail.
    label*: string
    id*: string

  ElementRef* = object
    ## Reference to a selected element in the preview.
    id*: string            ## Stable source-backed element identity
    sourceKey*: string     ## Source/schema key shared by DOM, tree rows, breadcrumbs
    domPath*: string       ## DOM path used as a fallback browser selector
    matchedRules*: seq[string]
      ## Every style rule matching the element in the preview when it was
      ## captured, named as `PropertyInfo.decidingRule` names a rule. A
      ## writer's rule whose name is not among them is one the capture's
      ## measurements cannot speak for. Empty when not measured.
    schemaKey*: string     ## Primary editable source schema entry
    tag*: string           ## e.g. "div", "span", "button"
    sourceFile*: string
    sourceLine*: int
    sourceColumn*: int
    properties*: seq[PropertyInfo]
    children*: seq[string] ## Child element summaries for tree view
    ancestors*: seq[string] ## Breadcrumb labels from root to selected element
    ancestorIds*: seq[string] ## Breadcrumb identities from root to selected element
    depth*: int            ## Nesting depth
    styleBindings*: string
      ## Encoded authored style provenance for this element, exactly as the
      ## DSL stamped it (``data-isonim-props`` in SSR, ``noteProperties`` in
      ## client mode). Decoded by ``editor/style_provenance_decode``; see
      ## ``dsl/style_provenance`` for the format. Empty for any selection that
      ## did not come from an IsoNim-rendered element, and every consumer
      ## treats empty as "no provenance available" rather than "no bindings".

  ElementLayerRow* = object
    ## Source-backed row in the editor-owned element/layers tree.
    id*: string
    parentId*: string
    label*: string
    tag*: string
    sourceKey*: string
    schemaKey*: string
    domPath*: string
    sourceFile*: string
    sourceLine*: int
    depth*: int
    childCount*: int
    expanded*: bool
    selected*: bool
    hovered*: bool
    hidden*: bool
    locked*: bool

  # --- Agent chat ---
  ChatMessageKind* = enum
    cmkUser    ## User's prompt
    cmkAgent   ## Agent's response
    cmkContext ## Editor-injected context (accumulated edits)
    cmkError   ## Error message

  ChatMessage* = object
    activityRepresented*: bool
    kind*: ChatMessageKind
    text*: string
    timestamp*: float

  AgentBackendSelection* = enum
    absUnconfigured
    absAcp
    absAgentHarbor

  AgentSourceMapEntry* = object
    elementTag*: string
    property*: string
    file*: string
    line*: int
    originDetail*: string
    schemaKey*: string
    tokenName*: string
    variantKey*: string
    sourceScopeChoices*: seq[SourceScopeChoice]

  AgentDesignSystemSchemaEntry* = object
    key*: string
    kind*: string
    file*: string
    path*: string
    property*: string

  AgentFileDiff* = object
    file*: string
    beforeText*: string
    afterText*: string
    summary*: string

  ReviewAnnotationSeverity* = enum
    rasInfo
    rasWarning
    rasError

  ReviewAnnotationState* = enum
    ransOpen
    ransResolved
    ransDismissed

  ReviewComment* = object
    ## Phase K — a single reply attached to a comment-thread
    ## ``ReviewAnnotation``. The annotation's primary ``text`` field
    ## holds the first comment (so back-compat is preserved); replies
    ## land in ``comments``.
    author*: string
    text*: string
    timestamp*: float

  ReviewViewportContext* = object
    platform*: Platform
    viewport*: PreviewViewport
    width*: int
    height*: int
    zoom*: float

  ReviewSourceOwnershipContext* = object
    ownerPackage*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    nodeKey*: string
    generatedViewFile*: string
    generatedViewLine*: int
    cssModuleFile*: string
    cssModuleClass*: string
    tailwindUtilities*: seq[string]
    fallbackAllowed*: bool
    unstructuredViewCode*: bool

  ReviewAnnotation* = object
    id*: string
    text*: string
    selectedElement*: ElementRef
    elementId*: string
    elementSourceKey*: string
    domPath*: string
    selector*: string
    ancestry*: string
    screenshotRef*: string
    domSnapshot*: string
    viewport*: ReviewViewportContext
    ownership*: ReviewSourceOwnershipContext
    source*: string
    severity*: ReviewAnnotationSeverity
    suggestedScope*: PropertyEditScope
    sourceScopeChoices*: seq[SourceScopeChoice]
    includedInPrompt*: bool
    state*: ReviewAnnotationState
    anchorX*: float
      ## Phase K — Notion-style inline overlay coordinates relative to
      ## the preview canvas (pixels). Zero is a sentinel meaning "no
      ## anchor placement" so legacy annotations created without an
      ## anchor click still round-trip cleanly.
    anchorY*: float
    comments*: seq[ReviewComment]
      ## Phase K — replies on the thread popover. The annotation's
      ## ``text`` field carries the first comment; subsequent replies
      ## append here.

  AgentDiagnosticSnapshot* = object
    source*: string
    severity*: string
    category*: string
    message*: string
    detail*: string
      ## What a programmer needs to know about it; not shown on screen
      ## (`refusal_log`).
    file*: string
    line*: int
    property*: string

  AgentPromptContext* = object
    renderedComponentTree*: seq[ElementLayerRow]
    availableTailwindClasses*: seq[string]
    tailwindClassTotal*: int
    themeTokens*: seq[FoundationTokenEntry]
    activeThemeContext*: seq[string]
    contextAvailability*: seq[string]
    selectedStory*: StoryRef
    selectedElement*: ElementRef
    accumulatedEdits*: seq[EditRecord]
    pendingSourceEdits*: seq[SourceEditPlan]
    sourceMap*: seq[AgentSourceMapEntry]
    designSystemSchema*: seq[AgentDesignSystemSchemaEntry]
    selectedSchemaNodes*: seq[AgentDesignSystemSchemaEntry]
    tokenContext*: seq[string]
    componentVariantContext*: seq[string]
    reviewAnnotations*: seq[ReviewAnnotation]
    screenshotRefs*: seq[string]
    domSnapshots*: seq[string]
    designSystemConstraints*: seq[string]
    diagnostics*: seq[AgentDiagnosticSnapshot]
    currentFileDiffs*: seq[AgentFileDiff]
    platform*: Platform
    backend*: AgentBackendSelection

  AgentPromptAdapter* = proc(prompt: string;
                              context: AgentPromptContext): bool {.closure.}
  AgentCancelAdapter* = proc(): bool {.closure.}

  EditRecord* = object
    ## Record of a user edit made via the inspector.
    file*: string
    line*: int
    property*: string
    oldValue*: string
    newValue*: string
    origin*: PropertyOrigin
    originDetail*: string
    scope*: PropertyEditScope
    sourceScope*: SourceScopeChoiceKind
    isShared*: bool
    editOrigin*: PropertyEditOrigin
    sourcePlanKind*: CSSSourcePlanKind

  CSSPropertyEditTransaction* = object
    record*: EditRecord
    sourceEdit*: SourceEditPlan
    beforeElement*: ElementRef
    afterElement*: ElementRef
    saved*: bool
      ## Has this edit reached disk?
      ##
      ## Recorded per transaction rather than inferred from the journal,
      ## because the journal is keyed by edit SLOT: a saved `padding` edit and
      ## a later pending `padding` edit occupy the same slot, so asking "is
      ## there a pending plan matching this one" said yes for both and
      ## Revert threw away work the user had already saved.
    lastWrite*: SourceWriteReceipt
      ## The most recent completed write of this entry's plan, or of the plan
      ## that undid it. On the undo stack it describes the edit as it is on
      ## disk; on the redo stack it describes the undo as it is on disk.
      ## Restoring always inverts this receipt, so undo and redo put back
      ## exactly the lines that were replaced and touch nothing else.
    lastWriteApplied*: bool
      ## ``lastWrite`` applied this entry's edit (written while on the undo
      ## stack) rather than undoing it (written while on the redo stack).
    sideFollowersBefore*, sideFollowersAfter*: seq[(string, string)]
      ## For an edit of a simple shorthand or one of its sides whose writer
      ## reports the rule's declarations (`ruleDeclarations`): each side that
      ## rule decides and the value it renders, before and after the edit.
      ## The preview sets them, in order, after the edited declaration, so a
      ## CSSOM shorthand -- which resets every longhand in its block -- shows
      ## what the source renders. Empty for every other edit.
    shorthandMovedSides*: seq[string]
    shorthandSidesKnown*: bool
      ## For an edit of a simple shorthand whose writer reports the rule's
      ## declarations: the sides the edited shorthand decides once written
      ## (``shorthandSidesKnown`` true), so a canvas drag previews only those
      ## (editor spec "Visual box model": a shorthand edit moves the sides
      ## the shorthand decides).
    previewRule*: string
      ## For a shared class edit whose writer reports the rule it writes
      ## (`WorkspaceRuleDeclarations.rule`): that rule's name, as the
      ## preview's capture names a rule. The preview shows the edit, its undo
      ## and its redo in that rule, so it renders what the written file will
      ## even where another rule decides the property (`applyPreviewStyle`).
      ## "" when the writer cannot say.
    superseded*: bool
      ## A later edit to the same source slot replaced this entry's plan in
      ## the journal before it was written. Its effect is therefore not on
      ## disk; undoing the later edit journals this plan again.
    supersededAt*: int
      ## For a superseded entry: the inspector's write sequence when the
      ## change that superseded it was written. An edit to the same slot
      ## written after it was applied over that change, so a redo of this
      ## entry lands on that edit's value instead (`valueBeneath`).

  AgentEditProposalStatus* = enum
    aepsProposed
    aepsAccepted
    aepsPartiallyAccepted
    aepsRejected
    aepsReverted
    aepsFailed

  AgentEditProposalValidity* = enum
    aepvCurrent
    aepvNeedsRebase
    aepvStale

  AgentProposalImpact* = object
    summary*: string
    affectedStories*: seq[StoryRef]
    affectedComponents*: seq[string]
    affectedPages*: seq[string]
    diagnostics*: seq[AgentDiagnosticSnapshot]

  AgentPermissionStatus* = enum
    apsPending
    apsGranted
    apsDenied
    apsCancelled

  AgentPermissionRequest* = object
    id*: string
    title*: string
    detail*: string
    options*: seq[string]
    status*: AgentPermissionStatus

  AgentEditProposal* = object
    id*: string
    title*: string
    summary*: string
    sourceEdits*: seq[SourceEditPlan]
    diffs*: seq[AgentFileDiff]
    reviewDiagnostics*: seq[AgentDiagnosticSnapshot]
    status*: AgentEditProposalStatus
    selectedEditIndexes*: seq[int]
    appliedPatches*: seq[WorkspaceFilePatch]
    targetScopes*: seq[PropertyEditScope]
    impact*: AgentProposalImpact
    affectedStories*: seq[StoryRef]
    tests*: seq[string]
    validity*: AgentEditProposalValidity
    validityDiagnostics*: seq[AgentDiagnosticSnapshot]
    basePendingEditCount*: int
    refusal*: string
      ## Why the last acceptance was refused at the act, or "": the same
      ## question an inspector commit or Reset of that edit asks
      ## (`acceptAgentProposedEdit`). Nothing was staged or written.

  # --- Review ---
  ViolationSeverity* = enum
    vsError
    vsWarning

  ViolationCategory* = enum
    vcViewModelBoundary
    vcDryTokens
    vcTailwindPreference
    vcStoryCoverage
    vcMockCompleteness
    vcAccessibility
    vcDirectStyle
    vcDeprecatedDsl
    vcHtmlBuilder

  Violation* = object
    severity*: ViolationSeverity
    category*: ViolationCategory
    message*: string
    file*: string
    line*: int
    autoFixable*: bool

  SourceSnapshot* = object
    ## Project-owned source text supplied to headless review.
    file*: string
    content*: string

  # --- Workspace source edits ---
  WorkspaceSchemaKind* = enum
    wskToken
    wskComponentVariant
    wskStoryFixture
    wskSvgSymbol
    wskPageMetadata
    wskJourneyMetadata
    wskSourceMap

  WorkspaceEditStage* = enum
    wesClean
    wesDirty
    wesApplying
    wesFormatting
    wesRegenerating
    wesCompiling
    wesReloading
    wesReviewing
    wesFailed

  SaveIndicatorState* = enum
    ## What the chrome bar's save control shows. Four states, because a save
    ## can be refused and "refused" is not "clean" -- before this existed, an
    ## edit that committed and an edit that was refused looked identical.
    sisClean   ## Nothing staged; everything the user did is on disk.
    sisDirty   ## Staged edits waiting for a write.
    sisSaving  ## A write transaction is in flight.
    sisFailed  ## The last save was refused; `detail` says why.

  SaveIndicator* = object
    ## The whole control in one value, so the widget renders and the tests
    ## assert against the same thing.
    state*: SaveIndicatorState
    label*: string   ## Never empty. Colour never carries the state alone.
    detail*: string  ## The refusal, when there is one.
    pending*: int    ## How many source edits are staged.

  WriteBridgeClientState* = enum
    wbcsOffline
    wbcsConnecting
    wbcsDegraded
    wbcsReadOnly
    wbcsStaged
    wbcsWritable
    wbcsSaving
    wbcsConflict
    wbcsFailed
    wbcsRecovered

  WriteBridgeProtocolContract* = object
    version*: string
    capabilities*: seq[string]
    requiredCapabilities*: seq[string]
    missingCapabilities*: seq[string]
    maxFileBytes*: int
    canRead*: bool
    canWrite*: bool
    supportsStructuredDiagnostics*: bool

  WorkspaceEditDiagnosticKind* = enum
    wedMissingAdapter
    wedMissingOperation
    wedMissingSchema
    wedUnsafeSourceMap
    wedSourceConflict
    wedReadFailed
    wedPatchFailed
    wedWriteFailed
    wedFormatFailed
    wedRegenerateFailed
    wedCompileFailed
    wedRebuildFailed
      ## The rebuild after a source change failed, or its bundle could not be
      ## loaded; not a save. The next build that succeeds clears it
      ## (`recoverProjectBuild`).
    wedReloadFailed
    wedReviewFailed
    wedRollbackFailed
    wedBridgeUnavailable
    wedExternalChange
    wedWorkspaceMismatch

  WorkspaceEntryOwner* = enum
    ## Whose declaration a schema entry's writer changes
    ## (`WorkspaceEditableSchemaEntry.owner`).
    weoUnstated   ## The project does not say.
    weoShared     ## One that styles every element its owner styles: a class
                  ## or other style rule, a token.
    weoElement    ## The one element's own: an inline style, a component's
                  ## own declaration, a rule only that element can match.

  WorkspaceEditableSchemaEntry* = object
    ## Project-owned schema/source map entry used to resolve stable edit keys.
    key*: string
    kind*: WorkspaceSchemaKind
    file*: string
    path*: string
    generatedModule*: string
    story*: StoryRef
    property*: string
    removable*: bool
      ## The project's writer can remove the declaration this entry owns:
      ## handed a ``cspPropertyRemoval`` plan (an empty value, which is what
      ## Reset commits), ``patchFile`` deletes exactly the one declaration
      ## that owns the property and refuses when none or more than one does.
      ## False (the default) states that it cannot, and the editor refuses
      ## such an edit when it is committed and shows Reset disabled with that
      ## reason, instead of handing the writer a plan it would turn into an
      ## empty declaration.
    breakpointOverrides*: bool
      ## The project's writer writes a plan's `SourceEditPlan.breakpointCondition`:
      ## handed one, ``patchFile`` sets the declaration in this entry's rule
      ## repeated inside that `@media` block -- replacing it there, adding it
      ## (and the block or the rule when the stylesheet has none yet), or,
      ## for an empty value, removing exactly that declaration -- and never
      ## touches the rule outside the block. False (the default) states that
      ## it cannot, and the editor refuses a responsive override for the
      ## entry when it is committed, with that reason, instead of handing the
      ## writer a plan it would write into the base rule.
    owner*: WorkspaceEntryOwner
      ## Whose declaration this entry's writer changes. ``weoShared`` has
      ## every edit written through the entry judged as an edit of a shared
      ## declaration, whatever scope the edit names (`display: contents` is
      ## refused there). A project's design schema says the same of the
      ## entries it describes; this says it of any entry.
      ##
      ## ``weoUnstated`` (the default) is not a statement that the entry is
      ## one element's. The editor then goes by what else the project says:
      ## the design schema, the edit's own scope, ``breakpointOverrides``
      ## (its declaration is in a rule) and `WorkspaceEditAdapter.editRule`
      ## (it names the rule). Where none of them says shared, the edit is
      ## judged by its own scope. An entry that stands for many owners (an
      ## empty ``property``, a writer that decides per plan) stays unstated.
      ##
      ## ``weoElement`` answers for a rule only one element can match, which
      ## the last two would take for a shared one. It does not overrule a
      ## token entry, the design schema or an edit that names a shared scope.
      ##
      ## Read from the adapter's schema each time an edit is asked about, so
      ## a project that changes what an entry writes replaces the entry.

  WorkspaceEditDiagnostic* = object
    kind*: WorkspaceEditDiagnosticKind
    message*: string
    detail*: string
      ## What a programmer needs to know about it; not shown on screen
      ## (`refusal_log`).
    file*: string
    schemaKey*: string
    property*: string

  WorkspaceReadResult* = object
    ok*: bool
    content*: string
    diagnostics*: seq[WorkspaceEditDiagnostic]

  WorkspaceOperationResult* = object
    ok*: bool
    message*: string
    diagnostics*: seq[WorkspaceEditDiagnostic]
    affectedStories*: seq[StoryRef]
    fullReload*: bool
    generatedArtifacts*: seq[string]
    requiredTestCommands*: seq[string]
    reviewDiagnostics*: seq[WorkspaceEditDiagnostic]

  WorkspaceFilePatch* = object
    plan*: SourceEditPlan
    schema*: WorkspaceEditableSchemaEntry
    file*: string
    beforeContent*: string
    afterContent*: string
    affectedStory*: StoryRef
    fullReload*: bool

  WorkspacePatchResult* = object
    ok*: bool
    patch*: WorkspaceFilePatch
    diagnostics*: seq[WorkspaceEditDiagnostic]
    matchedPriority*: DeclarationPriority
      ## Optional: whether the one declaration the writer matched for the
      ## plan carries an `!important`. Asked at the act, when the editor
      ## records it on the plan (`SourceEditPlan.expectedPriority`); a
      ## writer that does not say leaves `dpUnknown`, and nothing is checked.

  WorkspaceReviewResult* = object
    ok*: bool
    violations*: seq[Violation]
    diagnostics*: seq[WorkspaceEditDiagnostic]

  WorkspaceEditResult* = object
    ok*: bool
    stage*: WorkspaceEditStage
    diagnostics*: seq[WorkspaceEditDiagnostic]
    patches*: seq[WorkspaceFilePatch]
    affectedStories*: seq[StoryRef]
    fullReload*: bool
    generatedArtifacts*: seq[string]
    requiredTestCommands*: seq[string]
    reviewDiagnostics*: seq[WorkspaceEditDiagnostic]

  WorkspaceEditAdapter* = ref object
    ## Project-owned implementation for source reads, writes, codegen, and review.
    ## The framework owns transaction ordering and rollback around these callbacks.
    stagingOnly*: bool
    durableSourceControl*: bool
      ## Explicit opt-in for typed create/build commands. The adapter must persist
      ## source, compile and publish the requested catalog before success.
      ## Legacy interactive editing callbacks do not grant this capability.
    bridgeLabel*: string
    allowMissingExpectedOldValue*: bool
    schema*: seq[WorkspaceEditableSchemaEntry]
    readFile*: proc(file: string): WorkspaceReadResult {.closure.}
    writeFile*: proc(file, content: string): WorkspaceOperationResult {.closure.}
    writeFiles*: proc(patches: seq[WorkspaceFilePatch]): WorkspaceOperationResult {.closure.}
      ## Optional transactional batch write. Adapters that set this callback must
      ## either write every patch or leave the workspace unchanged.
    patchFile*: proc(plan: SourceEditPlan; content: string;
      schema: WorkspaceEditableSchemaEntry): WorkspacePatchResult {.closure.}
    formatFiles*: proc(files: seq[string]): WorkspaceOperationResult {.closure.}
    regenerate*: proc(schemaKeys: seq[string]): WorkspaceOperationResult {.closure.}
    compile*: proc(stories: seq[StoryRef]): WorkspaceOperationResult {.closure.}
    reloadPreview*: proc(stories: seq[StoryRef];
      fullReload: bool): WorkspaceOperationResult {.closure.}
    review*: proc(patches: seq[WorkspaceFilePatch]): WorkspaceReviewResult {.closure.}
    editRefusal*: proc(plan: SourceEditPlan;
      schema: WorkspaceEditableSchemaEntry): string {.closure.}
      ## Optional: the writer's own statement, without a write, of why it
      ## cannot change ``plan``'s declaration for this entry alone (a rule
      ## shared by a selector list, a rule that does not style the selected
      ## element), or "". Asked when an edit is committed, when Reset's menu
      ## opens or Reset's availability is shown, and -- untracked, so it
      ## never subscribes a render effect -- for each shared source scope the
      ## inspector offers, so a scope the writer refuses is shown disabled
      ## with this reason instead of being offered and refused at the commit
      ## (editor spec "Saving"). It must therefore read no file and be cheap:
      ## a statement from what the adapter already holds.
    ruleDeclarations*: proc(plan: SourceEditPlan; content: string;
      schema: WorkspaceEditableSchemaEntry): WorkspaceRuleDeclarations {.closure.}
      ## Optional: the declarations of the rule ``plan`` writes, as they stand
      ## in ``content``, in source order. Asked at the act with the in-memory
      ## draft of the write the edit joins (before it, and after it), never
      ## with a written file. The editor reads which declaration decides each
      ## side of a simple shorthand from it -- the CSS cascade within one
      ## rule: an `!important` declaration over a normal one, otherwise the
      ## later one (editor spec "Native project source capabilities": sides
      ## "respect declaration order") -- and shows and previews that. A writer
      ## that does not set it keeps the editor's earlier behaviour (an edited
      ## shorthand's sides follow it).
    editRule*: proc(plan: SourceEditPlan;
      schema: WorkspaceEditableSchemaEntry): string {.closure.}
      ## Optional: the rule ``plan`` is written into for this entry, named as
      ## `WorkspaceRuleDeclarations.rule` names it, or "" when the writer
      ## cannot say. Like `editRefusal` it reads no file: a statement from
      ## what the adapter already holds, asked at the commit and, untracked,
      ## for each shared scope a row offers. The editor compares it with the
      ## declaration the preview's cascade measures as deciding the property
      ## (`PropertyInfo.cascadeDecider`), and refuses an edit that would
      ## change nothing the selected element renders (editor spec
      ## "Saving": an edit changes the one declaration that owns the property
      ## for the selected element).
    editRuleDeclares*: proc(plan: SourceEditPlan;
      schema: WorkspaceEditableSchemaEntry): WorkspaceRuleDeclares {.closure.}
      ## Optional, with `editRule`: whether the rule ``plan`` is written into
      ## declares the property already -- the property itself, a shorthand of
      ## it or one of its longhands, or `all` -- read, like `editRule`, from
      ## what the adapter holds (no file read). Where several matching rules
      ## carry the rule's name, the editor takes the writer's to be one that
      ## declares the property only when the writer says so; when it says
      ## its rule does not, or does not say (nil, `wrdUnknown`), a rule of
      ## that name that declares it is not taken for the writer's
      ## (`decidedElsewhereRefusal`).

  WorkspaceRuleDeclares* = enum
    ## Whether the rule a writer writes an edit into (`editRule`) declares
    ## the edited property, as the writer can tell from what it holds.
    wrdUnknown       ## The writer does not say.
    wrdDeclares      ## It declares the property, or one of its longhands.
    wrdDeclaresNot   ## It declares none of it.

  WorkspaceRuleDeclaration* = object
    property*: string
    value*: string     ## Without the priority.
    important*: bool

  WorkspaceRuleDeclarations* = object
    ok*: bool          ## False: the writer cannot say (no such rule, …).
    rule*: string
      ## The rule as the preview's capture names it (`PropertyInfo.
      ## decidingRule`): its at-rule conditions and selector, whitespace
      ## collapsed. "" when the writer cannot say.
    declarations*: seq[WorkspaceRuleDeclaration]
      ## The rule's own top-level declarations: none from a comment or a
      ## string, nor from a block nested in the rule.
    nested*: bool
      ## The rule holds a nested block (a nested rule, `&:hover { … }`,
      ## `@media { … }`), whose declarations are not in ``declarations``
      ## and may set the rule's properties for the element too.

  # --- Design-system schema and source ownership ---
  DesignSchemaNodeKind* = enum
    dsnFoundation
    dsnSemanticToken
    dsnComponentToken
    dsnComponentVariant
    dsnComponentState
    dsnDensityMode
    dsnResponsiveMode
    dsnClassDefinition
    dsnStyleDefinition
    dsnStoryFixture

  DesignTokenModeKind* = enum
    dtmkLight
    dtmkDark
    dtmkDensity
    dtmkPlatform
    dtmkBrand
    dtmkBreakpoint

  DesignSchemaReviewLevel* = enum
    dsrlNone
    dsrlLocal
    dsrlShared
    dsrlAccessibility
    dsrlDesignSystem

  DesignSchemaAccessibilityImpactKind* = enum
    dsaiNone
    dsaiContrast
    dsaiTouchTarget
    dsaiMotion
    dsaiKeyboardFocus

  DesignTokenModeValue* = object
    kind*: DesignTokenModeKind
    name*: string
    value*: string
    sourceSpan*: SourceSpan
    schemaKey*: string

  DesignSchemaNode* = object
    ## Project-owned schema node. IsoNim treats this as data, not as a
    ## framework-owned token file format.
    key*: string
    kind*: DesignSchemaNodeKind
    name*: string
    component*: string
    property*: string
    value*: string
    sourceSpan*: SourceSpan
    modeValues*: seq[DesignTokenModeValue]
    stories*: seq[StoryRef]
    components*: seq[string]
    pages*: seq[string]
    usageCount*: int
    foreground*: string
    background*: string
    minContrast*: float
    accessibilityImpact*: DesignSchemaAccessibilityImpactKind
    reviewLevel*: DesignSchemaReviewLevel

  DesignSourceOwnership* = object
    ## Graph edge from a selected DOM property to project-owned source.
    elementSourceKey*: string
    domPath*: string
    property*: string
    schemaKey*: string
    nodeKey*: string
    sourceSpan*: SourceSpan
    generatedViewFile*: string
    generatedViewLine*: int
    cssModuleFile*: string
    cssModuleClass*: string
    tailwindUtilities*: seq[string]
    fallbackInlineFile*: string
    fallbackInlineLine*: int
    fallbackAllowed*: bool
    unstructuredViewCode*: bool

  DesignSchemaDiagnosticKind* = enum
    dsdUnsupportedSchemaVersion
    dsdMissingProjectOwner
    dsdMissingSourceOwnership
    dsdMissingSourceSpan
    dsdMissingModeSource
    dsdUnstructuredViewCode
    dsdContrastImpact

  DesignSchemaDiagnostic* = object
    kind*: DesignSchemaDiagnosticKind
    message*: string
    file*: string
    line*: int
    property*: string
    schemaKey*: string

  DesignSystemSchema* = object
    ## Versioned framework contract. Concrete schema files remain consumer-owned.
    schemaVersion*: int
    projectId*: string
    ownerPackage*: string
    frameworkContract*: string
    nodes*: seq[DesignSchemaNode]
    sourceOwnership*: seq[DesignSourceOwnership]

  DesignSourceOwnershipReport* = object
    ok*: bool
    property*: string
    nodeKey*: string
    schemaNode*: DesignSchemaNode
    ownership*: DesignSourceOwnership
    planKind*: CSSSourcePlanKind
    diagnostics*: seq[DesignSchemaDiagnostic]

  LayoutControlCommand* = object
    family*: LayoutControlFamily
    property*: string
    value*: string
    scope*: PropertyEditScope
    modeKey*: string
    childSourceKey*: string
    sourceBackedOnly*: bool

  LayoutControlPlan* = object
    ok*: bool
    command*: LayoutControlCommand
    sourceEdit*: SourceEditPlan
    ownership*: DesignSourceOwnershipReport
    capabilities*: seq[LayoutControlCapability]
    diagnostics*: seq[PropertyEditDiagnostic]

  DirectCanvasOperationKind* = enum
    dcokResize
    dcokSpacing
    dcokReorder
    dcokInlineText
    dcokContextCommand

  DirectCanvasContextCommand* = enum
    dcccCopyStyles
    dcccPasteStyles
    dcccReset
    dcccDetach
    dcccPromote
    dcccCreateVariant
    dcccWrap
    dcccDuplicate
    dcccDelete
    dcccOpenSource
    dcccAskAi

  DirectCanvasOperation* = object
    kind*: DirectCanvasOperationKind
    property*: string
    value*: string
    oldValue*: string
    handle*: string
    fromIndex*: int
    toIndex*: int
    command*: DirectCanvasContextCommand
    sourceKey*: string
    measurement*: string

  DirectCanvasOperationResult* = object
    ok*: bool
    operation*: DirectCanvasOperation
    sourceEdit*: SourceEditPlan
    diagnostics*: seq[PropertyEditDiagnostic]
    commandState*: EditorCommandState
    measurement*: string

  DesignSchemaImpact* = object
    schemaKey*: string
    usageCount*: int
    affectedStories*: seq[StoryRef]
    affectedComponents*: seq[string]
    affectedPages*: seq[string]
    modes*: seq[DesignTokenModeValue]
    contrastRatio*: float
    minContrast*: float
    accessibilityImpact*: DesignSchemaAccessibilityImpactKind
    reviewLevel*: DesignSchemaReviewLevel
    diagnostics*: seq[DesignSchemaDiagnostic]

  # --- Style, class, cascade, and token manager ---
  StyleScopeChoiceKind* = enum
    sscLocalInstance
    sscStoryFixture
    sscComponentSchema
    sscComponentToken
    sscSharedClass
    sscSemanticToken
    sscGlobalPrimitiveToken

  StyleCascadeLayerKind* = enum
    sclFinalValue
    sclLocalOverride
    sclStoryFixture
    sclComponentSchema
    sclComponentToken
    sclSharedClass
    sclSemanticToken
    sclGlobalPrimitiveToken
    sclInheritedValue
    sclGeneratedFallback

  StyleClassOperationKind* = enum
    scokCreateClass
    scokRenameClass
    scokDuplicateClass
    scokDetachClass
    scokPromoteLocalOverride
    scokTokenizeValue

  StyleDiagnosticKind* = enum
    sdkOneOffValueShouldBeToken
    sdkDuplicateClass
    sdkHardcodedColorMatchingToken
    sdkUnsafeDetachment

  StyleScopeChoice* = object
    kind*: StyleScopeChoiceKind
    label*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    editable*: bool
    impact*: DesignSchemaImpact
    reason*: string

  StyleClassEntry* = object
    className*: string
    properties*: seq[PropertyInfo]
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    sharedCount*: int
    editable*: bool

  StyleCascadeLayer* = object
    kind*: StyleCascadeLayerKind
    property*: string
    value*: string
    finalValue*: string
    inheritedValue*: string
    overridden*: bool
    tokenChain*: seq[string]
    className*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    editable*: bool
    editScope*: StyleScopeChoiceKind

  TokenManagerItem* = object
    key*: string
    value*: string
    aliasOf*: string
    kind*: FoundationTokenKind
    modes*: seq[DesignTokenModeValue]
    usages*: seq[PropertyInfo]
    impact*: DesignSchemaImpact
    contrastRatio*: float
    minContrast*: float
    diagnostics*: seq[FoundationEditDiagnostic]
    dependentStories*: seq[StoryRef]
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    editable*: bool

  StyleDiagnostic* = object
    kind*: StyleDiagnosticKind
    message*: string
    property*: string
    value*: string
    tokenKey*: string
    className*: string
    file*: string
    line*: int
    sourceBackedFix*: SourceEditPlan

  StyleManagerSnapshot* = object
    property*: string
    finalValue*: string
    inheritedValue*: string
    currentClassStack*: seq[StyleClassEntry]
    reusableStyles*: seq[StyleClassEntry]
    cascadeLayers*: seq[StyleCascadeLayer]
    scopeChoices*: seq[StyleScopeChoice]
    tokenItems*: seq[TokenManagerItem]
    diagnostics*: seq[StyleDiagnostic]

  StyleOperationResult* = object
    status*: PropertyEditStatus
    operation*: StyleClassOperationKind
    classEntry*: StyleClassEntry
    sourceEdit*: SourceEditPlan
    diagnostics*: seq[StyleDiagnostic]

  # --- Foundations and component variant editors ---
  FoundationTokenKind* = enum
    ftkColorPalette
    ftkSemanticColor
    ftkTypographyScale
    ftkSpacingScale
    ftkRadiusScale
    ftkShadow
    ftkMotion
    ftkBreakpoint
    ftkDensity
    ftkAccessibilityConstraint

  FoundationEditDiagnosticKind* = enum
    fedInvalidTokenValue
    fedContrastViolation
    fedAliasCycle
    fedMissingTokenSchema

  FoundationTokenEntry* = object
    key*: string
    kind*: FoundationTokenKind
    value*: string
    aliasOf*: string
    foreground*: string
    background*: string
    minContrast*: float
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    property*: string
    affectedStories*: seq[StoryRef]

  FoundationTokenImpact* = object
    tokenKey*: string
    affectedProperties*: seq[PropertyInfo]
    affectedStories*: seq[StoryRef]
    message*: string

  FoundationEditHistoryEntry* = object
    key*: string
    beforeToken*: FoundationTokenEntry
    afterToken*: FoundationTokenEntry
    sourceEdit*: SourceEditPlan
    lastWrite*: SourceWriteReceipt
      ## The most recent completed write of this entry's plan, or of the plan
      ## that undid it; see ``CSSPropertyEditTransaction.lastWrite``. Kept so
      ## that undo after an automatic save restores exactly the lines the
      ## write replaced instead of being lost with the save.
    lastWriteApplied*: bool
      ## ``lastWrite`` applied this entry's edit rather than undoing it.

  ComponentVariantEditHistoryEntry* = object
    beforeVariant*: ComponentVariantDefinition
    afterVariant*: ComponentVariantDefinition
    selectedBefore*: int
    selectedAfter*: int
    sourceEdit*: SourceEditPlan
    lastWrite*: SourceWriteReceipt
      ## The most recent completed write of this entry's plan, or of the plan
      ## that undid it; see ``CSSPropertyEditTransaction.lastWrite``. Kept so
      ## that undo after an automatic save restores exactly the lines the
      ## write replaced instead of being lost with the save.
    lastWriteApplied*: bool
      ## ``lastWrite`` applied this entry's edit rather than undoing it.

  FoundationEditDiagnostic* = object
    kind*: FoundationEditDiagnosticKind
    message*: string
    key*: string
    file*: string
    line*: int

  FoundationEditResult* = object
    status*: PropertyEditStatus
    sourceEdit*: SourceEditPlan
    impacts*: seq[FoundationTokenImpact]
    diagnostics*: seq[FoundationEditDiagnostic]

  ComponentVariantFieldKind* = enum
    cvfkProp
    cvfkState
    cvfkSampleData
    cvfkResponsiveBehavior
    cvfkUsageExample
    cvfkStoryMetadata

  ComponentPropertyKind* = enum
    cpkEnum
    cpkBoolean
    cpkText
    cpkIcon
    cpkSlotContent
    cpkDataFixture
    cpkDensity
    cpkPlatform
    cpkAccessibilityLabel

  ComponentStateKind* = enum
    cskSize
    cskEmphasis
    cskTone
    cskSelected
    cskDisabled
    cskHover
    cskFocus
    cskPressed
    cskLoading
    cskEmpty
    cskError
    cskSuccess
    cskProjectSpecific

  ComponentPropertyEditMode* = enum
    cpemManual
    cpemAi

  ComponentPropertySurfaceKind* = enum
    cpskComponentApi
    cpskCssOnly

  ComponentEditTargetKind* = enum
    cetFixture
    cetVariant
    cetPseudoState
    cetResponsive
    cetComponentProp
    cetSharedDesignSystem

  ComponentEditBlastRadiusKind* = enum
    cebrOneStory
    cebrAllVariantsOfComponent
    cebrSharedDesignSystem

  ComponentStateCoverageDiagnosticKind* = enum
    cscdMissingStory
    cscdMissingFixture
    cscdDuplicateState
    cscdInvalidStateValue

  ComponentVariantDiagnosticKind* = enum
    cvdMissingVariantFixture
    cvdInconsistentStoryMetadata
    cvdMissingVariantSchema
    cvdInvalidVariantValue

  ComponentVariantField* = object
    name*: string
    kind*: ComponentVariantFieldKind
    value*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string

  ComponentPropertyDefinition* = object
    name*: string
    kind*: ComponentPropertyKind
    value*: string
    options*: seq[string]
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    fixtureKey*: string
    constructor*: string
    documentation*: string
    usageGuidance*: string

  ComponentStateControl* = object
    key*: string
    kind*: ComponentStateKind
    label*: string
    value*: string
    options*: seq[string]
    story*: StoryRef
    fixtureName*: string
    sourceFile*: string
    sourceLine*: int
    schemaKey*: string
    projectSpecific*: bool

  ComponentEditImpact* = object
    targetKind*: ComponentEditTargetKind
    blastRadius*: ComponentEditBlastRadiusKind
    sourceScope*: SourceScopeChoiceKind
    ownerLabel*: string
    schemaKey*: string
    sourceFile*: string
    sourceLine*: int
    affectedComponent*: string
    affectedComponents*: seq[string]
    affectedStories*: seq[StoryRef]
    affectedVariantKeys*: seq[string]
    usageCount*: int
    summary*: string

  ComponentPropertySurface* = object
    component*: string
    variantKey*: string
    property*: string
    value*: string
    surfaceKind*: ComponentPropertySurfaceKind
    targetKind*: ComponentEditTargetKind
    sourceScope*: SourceScopeChoiceKind
    schemaKey*: string
    sourceFile*: string
    sourceLine*: int
    documentation*: string
    usageGuidance*: string
    cssOrigin*: PropertyOrigin
    cssOriginDetail*: string
    impact*: ComponentEditImpact

  ComponentVariantMatrixCell* = object
    component*: string
    variantKey*: string
    stateKey*: string
    label*: string
    story*: StoryRef
    fixtureName*: string
    covered*: bool
    missingStorySuggestion*: string
    createStoryCommand*: string

  ComponentStateCoverageDiagnostic* = object
    kind*: ComponentStateCoverageDiagnosticKind
    message*: string
    component*: string
    variantKey*: string
    stateKey*: string
    suggestion*: string
    command*: string
    file*: string
    line*: int

  ComponentVariantDefinition* = object
    component*: string
    variantKey*: string
    story*: StoryRef
    fixtureName*: string
    metadataName*: string
    fields*: seq[ComponentVariantField]
    properties*: seq[ComponentPropertyDefinition]
    stateControls*: seq[ComponentStateControl]
    usageExamples*: seq[UsageExample]

  ComponentVariantDiagnostic* = object
    kind*: ComponentVariantDiagnosticKind
    message*: string
    detail*: string
      ## What a programmer needs to know about it; not shown on screen
      ## (`refusal_log`).
    component*: string
    variantKey*: string
    field*: string
    file*: string
    line*: int

  ComponentVariantEditResult* = object
    status*: PropertyEditStatus
    sourceEdit*: SourceEditPlan
    diagnostics*: seq[ComponentVariantDiagnostic]
    affectedStory*: StoryRef
    impact*: ComponentEditImpact

  # --- Preview ---
  PreviewBackend* = enum
    ## Canonical preview backend identifier. Surfaces the seven renderer
    ## targets we support (Web / TUI / GPUI / Freya / Cocoa / Android /
    ## iOS). Replaces the legacy 3-value `Platform` enum (`pfWeb`/
    ## `pfIOS`/`pfAndroid`) per M57. Cocoa is Mac AppKit in-process;
    ## iOS UIKit-on-device is now a first-class separate backend
    ## (`pbIos`) that streams real device frames over a Wi-Fi TCP
    ## socket, distinct from the historical "Cocoa renderer + phone
    ## viewport" shorthand.
    pbWeb     ## Default — iframe HTML preview.
    pbTui     ## `isonim-tui-serve` (M26); D/M/P wire protocol.
    pbGpui    ## `isonim-render-serve` + GPUI adapter (RS-M2).
    pbFreya   ## `isonim-render-serve` + Freya adapter (RS-M4).
    pbCocoa   ## `isonim-render-serve` + Cocoa adapter (RS-M5).
    pbAndroid ## `isonim-render-serve` + Android adapter (RS-M6).
    pbIos     ## `isonim-render-serve` + iOS UIKit on a real device,
              ## streamed over a Wi-Fi TCP socket (host launcher binds
              ## bridge port 8107).

  Platform* = PreviewBackend
    ## Backward-compatible alias retained for downstream code that still
    ## reads the broader "platform" concept. Treat `PreviewBackend` as
    ## the canonical name in new code; the alias keeps API symmetry with
    ## existing fields named `platform` (e.g. `ReviewViewportContext`,
    ## `AgentPromptContext`, `EditorWorkspace.platform`).

  PreviewViewportKind* = enum
    ## Catalogue of well-known preview viewport presets. The accompanying
    ## `PreviewViewport` object carries the resolved label / extent / unit
    ## metadata so renderers don't need to switch on the kind directly.
    pvkDesktop
    pvkLaptop
    pvkTablet
    pvkPhone
    pvkTui80x24
    pvkTui120x40
    pvkWide
    pvkUltrawide
    pvkPhoneSm
    pvkPhoneXl
    pvkCustom

  PreviewViewport* = object
    ## Descriptor for the active preview viewport. Replaces the legacy
    ## 3-value enum (`pvDesktop`/`pvTablet`/`pvMobile`) with a richer
    ## object that captures the per-backend pinned/popup classification
    ## from the editor spec § "Preview-pane chrome layout".
    kind*: PreviewViewportKind
    slug*: string  ## Stable identifier used in URLs and serialisation.
    label*: string ## Human-facing label rendered in the edge strip.
    width*: int
      ## Pixels for graphical backends, character cells for TUI viewports.
    height*: int
    isCells*: bool
      ## True iff the extent is measured in cell grid units (TUI-style);
      ## false for pixel viewports.

  ProjectPreviewStatus* = enum
    ppsMissingSelection
    ppsUnsupportedStory
    ppsRendered

  PreviewVariantMutationKind* = enum
    pvmkClassToken
    pvmkAttribute
    pvmkTextContent

  PreviewVariantValueMap* = object
    ## Consumer-owned mapping from schema values to rendered preview values.
    sourceValue*: string
    previewValue*: string

  PreviewVariantMutation* = object
    ## Generic DOM mutation that lets consumer previews reflect unsaved
    ## component API changes without editor-owned project assumptions.
    component*: string
    variantKey*: string
    property*: string
    selector*: string
    kind*: PreviewVariantMutationKind
    classPrefix*: string
    attributeName*: string
    values*: seq[PreviewVariantValueMap]

  ProjectPreview* = object
    ## Headless preview payload produced by a project-owned preview hook.
    status*: ProjectPreviewStatus
    story*: StoryRef
    title*: string
    bodyText*: string
    documentHtml*: string
      ## Web-only after CHRM-M5. The Web composition root has no
      ## streaming launcher — the editor itself is HTML, so the
      ## per-backend ``documentHtml`` from the project's preview
      ## hook is mounted in-iframe via srcdoc. Every non-Web
      ## backend (TUI / GPUI / Freya / Cocoa / Android) hits the
      ## canvas path instead, which streams real demo frames from
      ## the launcher process. Producers may still emit
      ## ``documentHtml`` for non-Web backends (the value is
      ## carried through to flow-card thumbnails in
      ## ``views/storyboard.nim``) but the main preview pane
      ## consumers (``page_preview``, ``foundations_page``,
      ## ``component_detail``) ignore it for non-Web.
    metadata*: StoryRenderMetadata
    variantMutations*: seq[PreviewVariantMutation]
    reuseDocumentShell*: bool
      ## Opt-in for `previewMount`-based projects whose `documentHtml` is a
      ## reusable shell (styles + runtime scripts): keeps the loaded iframe
      ## document alive across story switches when the shell itself is
      ## unchanged, swapping only the mounted DOM via `previewMount` and
      ## updating rendered-story identity metadata in place.

  ProjectPreviewHook* = proc(story: StoryRef;
                            platform: Platform): ProjectPreview {.closure.}

  # --- Flow player ---
  PlayState* = enum
    psStopped
    psPlaying
    psPaused

  FlowStep* = object
    ## A single step in a user flow.
    screenRef*: StoryRef ## Which story/page to show
    action*: string      ## What the user does (e.g. "Taps + button")
    description*: string ## Narrative context

  # --- Panel visibility ---
  EditorPanel* = enum
    epSidebar
    epInspector

  PanelVisibility* = object
    sidebar*: bool
    inspector*: bool

  # --- Right sidebar tab selection ---
  # DEPRECATED Phase A — replaced by aiDrawerOpen in Phase F.
  # The right sidebar's Manual/Assistant tab pair was demolished on
  # 2026-05-28 (see ``isonim-specs/isonim-editor.md`` §"AI
  # assistant placement"). The sidebar is now a single-column scroll
  # surface; the AI chat moved to a chrome-bar-driven slide-out
  # drawer. This enum is retained as a deprecation shim so the
  # spec-comment chat-handoff site in ``shell.nim`` keeps compiling
  # until Phase F replaces it with ``vm.openAiDrawer``.
  RightSidebarTab* = enum
    rstManual          ## DEPRECATED Phase A — no longer wired.
    rstAssistant       ## DEPRECATED Phase A — no longer wired.

  InspectorControlSlot* = enum
    icsLabel
    icsScrubValue
    icsUnitSelector
    icsBindingIndicator
    icsScopeIndicator
    icsReset
    icsMoreMenu

  InspectorDenseRowContract* = object
    maxHeightPx*: int
    slots*: seq[InspectorControlSlot]
    rejectsDebugFormLayout*: bool

  InspectorLargeControlKind* = enum
    ilcColorPlane
    ilcBoxModel
    ilcShadow
    ilcGradient
    ilcTypographyDetail
    ilcTransitionCurve
    ilcRawCss
    ilcSourceCascade

  InspectorLargeControlContract* = object
    kind*: InspectorLargeControlKind
    container*: string
    inlineInDenseRow*: bool

  # --- Design system variable binding (Phase E.1) ---
  # Data model for the Property Inspector's "linked chip" affordance.
  # When a property value resolves through a design system variable
  # (rather than a literal), a ``VariableBinding`` records the link.
  # Phase E.1 only persists bindings in VM memory; Phase E.4 will
  # write the binding back to the source file.
  VariableBindingState* = enum
    vbsUnbound        ## Value is a literal — no binding exists.
    vbsBound          ## Value resolves through a known design-system
                      ## variable; ``resolvedValue`` mirrors the
                      ## current foundations token value.
    vbsBoundMissing   ## Binding refers to a variable that has been
                      ## deleted or renamed in foundations. The
                      ## inspector surfaces this as a broken-link
                      ## diagnostic; the user can re-bind or detach.

  VariableBinding* = object
    state*: VariableBindingState
    variableKey*: string       ## e.g., "color/surface", "spacing/4".
    resolvedValue*: string     ## Literal the variable currently
                               ## resolves to. Mirrors the foundations
                               ## token value so the inspector can
                               ## render the value preview without a
                               ## second lookup.
    sourceFileRef*: string     ## Foundations file that owns the
                               ## variable definition (informational —
                               ## the picker's source-scope footer
                               ## reads this).
    sourceLineRef*: int

  PropertyBindingKey* = object
    ## Compound key identifying the (element × property) pair a
    ## binding belongs to. The inspector tracks bindings per
    ## selected element so switching selection does not lose the
    ## bindings on other elements.
    elementId*: string         ## Selection identifier (matches
                               ## ``ElementRef.id`` / fallback id).
    propertyName*: string      ## CSS property name, e.g.,
                               ## ``background-color`` or ``gap``.

  PropertyClipboardEntry* = object
    ## What the inspector's "Copy property" captured (editor spec
    ## "Universal Patterns": "Copy/Paste properties"): the CSS property
    ## it came from and its value as CSS text. An empty ``value`` means
    ## nothing has been copied yet.
    property*: string
    value*: string

  VariablePickerCategory* = enum
    ## Coarse grouping used by the variable picker popover. The
    ## picker collapses each category like an inspector section.
    vpcColour
    vpcSpacing
    vpcTypography
    vpcRadius
    vpcEffect
    vpcNumber
    vpcString

  # --- VBIND-M5: workspace-file persistence of variable bindings ---
  # The in-memory ``InspectorVM.propertyBindings`` table (Phase E.1)
  # never survives a reload. VBIND-M5 persists it — and the
  # previously-linked history — as ADDITIVE editor-WORKSPACE metadata
  # written to a JSON sidecar (``<workspace-dir>/.isonim/bindings.json``),
  # NEVER the shipped framework code and NEVER the DTCG design-token
  # source owned by a consuming application. Both records are plain
  # value objects so the sidecar (de)serializer in ``workspace.nim`` can
  # round-trip them with no VM/DOM dependency.
  PersistedPropertyBinding* = object
    ## One persisted (element × property) → design-system variable link.
    ## ``elementId`` is the SAME selection identity the VM keys bindings
    ## by everywhere else (``fallbackElementId`` — element id, else the
    ## source anchor), so a rehydrated binding resolves against the same
    ## selection after reload.
    elementId*: string
    propertyName*: string       ## Canonical CSS property name, e.g.
                                ## ``background-color`` or ``gap`` — the
                                ## same namespace M1's ``inspectorBindingFor``
                                ## reads (propertyName canonicalization is
                                ## already handled upstream in M1).
    variableKey*: string        ## e.g. ``color/surface``, ``spacing/4``.

  PropertyBindingHistoryEntry* = object
    ## Previously-linked variable history for one (element × property)
    ## pair, ``variableKeys`` ordered MOST-RECENT-FIRST and deduped.
    ## Feeds the picker's "Previously linked" group (VBIND-M6).
    elementId*: string
    propertyName*: string
    variableKeys*: seq[string]
