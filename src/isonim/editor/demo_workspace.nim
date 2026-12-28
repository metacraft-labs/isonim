## The editor example's project workspace adapter (`src/isonim/editor/main.nim`).
##
## Moved out of `main.nim`, which only compiles with `nim js`, so that the
## example's real source writer can be exercised natively and under strict
## Node JS against the example's real foundation source
## (`tests/test_editor_reset_removal.nim`).

import ../core/large_text
import std/[strutils, tables]

import isonim/editor/types
import isonim/editor/css_patch

const DemoFoundationSource* = "examples/wanderlust/design-system/foundations.css"

proc exposeDemoSource*(file, content: string) =
  when defined(js):
    # Guarded: outside a browser (strict Node tests) there is no window.
    {.emit: ["""
      if (typeof window !== 'undefined') {
        window.__isonimDemoSources = window.__isonimDemoSources || {};
        window.__isonimDemoSources[toJSStr(""", file, """)] = toJSStr(""", content, """);
      }
    """].}

const DemoLongTailValues* = [
  ("letter-spacing", "0px"), ("text-transform", "none"),
  ("background-image", "none"), ("background-size", "auto"),
  ("border-style", "solid"), ("outline-offset", "0px"),
  ("filter", "none"), ("transform", "none"),
  ("transition-duration", "0s"), ("flex-wrap", "nowrap"),
  ("overflow", "visible"), ("aspect-ratio", "auto")]

const DemoLayoutValues* = [
  ("display", "block"), ("flex-direction", "row"), ("gap", "normal"),
  ("align-items", "normal"), ("justify-content", "normal"),
  ("grid-template-columns", "none"), ("grid-template-rows", "none"),
  ("grid-auto-flow", "row"), ("position", "static"), ("min-width", "auto")]
  ## The card's layout declarations the Layout section's auto layout, grid
  ## and constraint controls edit (editor spec "Full CSS Property Inspector":
  ## the Layout section exposes `display`, flex, grid, positioning, sizing and
  ## constraints as source-backed CSS concepts). Each is the value the card
  ## already computes to, so declaring it changes nothing on screen; it gives
  ## those controls a declaration in the example's source to write. The
  ## hand-built initial element (`demoInspectorElement`) does not list them:
  ## the preview capture reports them once the card is selected, and every
  ## property on the initial element is paid for on each story selection.

const DemoEffectValues* = [
  ("box-shadow", "0 8px 24px rgba(15, 23, 42, 0.12)"),
  ("transition-timing-function", "ease"),
  ("background-position", "0% 0%"), ("background-repeat", "repeat")]
  ## The card's declarations the specialized editors edit (editor spec
  ## "Specialized Editors": the shadow and Bezier curve editors, and Fill's
  ## advanced background-image controls). The shadow is the one the card's
  ## page drew inline before; the others are the values the card already
  ## computes to, so declaring them changes nothing on screen. Like the
  ## layout declarations they are not on the hand-built initial element: the
  ## preview capture reports them once the card is selected.

func demoLongTailRule(): string =
  result = ".long-tail-card {"
  for (property, value) in DemoLongTailValues:
    result.add " " & property & ": " & value & ";"
  for (property, value) in DemoLayoutValues:
    result.add " " & property & ": " & value & ";"
  for (property, value) in DemoEffectValues:
    result.add " " & property & ": " & value & ";"
  result.add " }\n"

const DemoClassValues* = @DemoLongTailValues & @DemoLayoutValues &
  @DemoEffectValues
  ## Every declaration of the example's `.long-tail-card` rule, each mapped
  ## to a class-rule schema entry.

const DemoCompactCondition* = "@media (max-width: 640px)"
  ## The example's one breakpoint: the compact width its
  ## `--wl-breakpoint-compact` token names, where the card's text is set
  ## smaller.

const DemoFoundationInitialSource* =
  "--wl-color-blue-600: #2563EB;\n" &
  "--wl-action-primary: token(color.blue.600);\n" &
  "--wl-type-body-size: 16px;\n" &
  "--wl-space-card: 16px;\n" &
  "--wl-radius-card: 14px;\n" &
  "--wl-shadow-card: 0 12px 28px #0F172A;\n" &
  "--wl-motion-fast: 120ms;\n" &
  "--wl-breakpoint-compact: 640px;\n" &
  ".destination-card { padding: 18px; }\n" & demoLongTailRule() &
  DemoCompactCondition & " {\n  .destination-card { font-size: 13px; }\n}\n"

func demoResponsiveBreakpoints*(source: string): seq[ResponsiveBreakpoint] =
  ## The width-based `@media` blocks the example's stylesheet defines,
  ## narrowest first, read from the stylesheet itself (the workspace contract
  ## of `EditorWorkspace.responsiveBreakpoints`).
  for bp in source.responsiveBreakpoints():
    let label =
      if bp.maxWidth >= 0 and bp.minWidth >= 0:
        $bp.minWidth & "-" & $bp.maxWidth & "px"
      elif bp.maxWidth >= 0: "\u2264 " & $bp.maxWidth & "px"
      else: "\u2265 " & $bp.minWidth & "px"
    result.add ResponsiveBreakpoint(label: label, condition: bp.condition,
      minWidth: bp.minWidth, maxWidth: bp.maxWidth)

proc demoInspectorElement*(): ElementRef =
  result = ElementRef(
    id: "destination-card-root",
    sourceKey: "destination-card.root",
    tag: "DestinationCard",
    sourceFile: DemoFoundationSource,
    sourceLine: 9,
    properties: @[
      PropertyInfo(
        name: "padding",
        value: "18px",
        origin: poTailwindClass,
        originDetail: "class:destination-card",
        sourceFile: DemoFoundationSource,
        sourceLine: 9,
        schemaKey: "classes.destination-card.padding",
        sharedCount: 4,
        directStyleAllowed: true),
      PropertyInfo(
        name: "border-radius",
        value: "14px",
        origin: poThemeToken,
        originDetail: "token:wanderlust.foundation.radius.card",
        sourceFile: DemoFoundationSource,
        sourceLine: 5,
        schemaKey: "wanderlust.foundation.radius.card",
        tokenName: "wanderlust.foundation.radius.card",
        sharedCount: 5,
        directStyleAllowed: true)
    ])
  for (property, value) in DemoLongTailValues:
    result.properties.add PropertyInfo(name: property, value: value,
      origin: poTailwindClass, originDetail: "class:long-tail-card",
      sourceFile: DemoFoundationSource, sourceLine: 10,
      schemaKey: "classes.destination-card." & property,
      sharedCount: 4, directStyleAllowed: true)

func demoComponentDocument*(source, title, body: string): string =
  ## The demonstration renders the exact source its authored writer changes.
  ## Its class-backed long-tail declarations are not synthetic browser values.
  func html(value: string): string =
    value.replaceLarge("&", "&amp;").replaceLarge("<", "&lt;")
      .replaceLarge(">", "&gt;").replaceLarge("\"", "&quot;")
  let classStart = source.find(".destination-card")
  let css = if classStart >= 0:
    ":root {" & source[0 ..< classStart] & "}\n" & source[classStart .. ^1]
    else: source
  "<!doctype html><html><head><style>" & css & "</style></head>" &
    "<body style=\"margin:0;padding:24px;background:#F8FAFC;color:#111827;font:14px/1.5 system-ui,sans-serif\">" &
    "<article class=\"destination-card long-tail-card\" data-testid=\"component-edit-preview\" " &
    "data-isonim-src=\"" & DemoFoundationSource & ":9\" " &
    "data-isonim-schema-key=\"classes.destination-card\" " &
    "style=\"max-width:420px;border-width:1px;border-color:#CBD5E1;border-radius:8px;background-color:white\">" &
    "<h1 style=\"margin:0 0 8px;font-size:20px;line-height:1.2\">" & html(title) & "</h1>" &
    "<p style=\"margin:0;color:#475569\">" & html(body) & "</p></article></body></html>"

func demoSourceSpan(line: int): SourceSpan =
  SourceSpan(file: DemoFoundationSource, line: line, column: 1,
    endLine: line, endColumn: 80)

proc demoDesignSystemSchema*(): DesignSystemSchema =
  let componentStory = StoryRef(group: "DestinationCard", name: "Default",
    kind: skComponent, index: 0)
  result = DesignSystemSchema(
    schemaVersion: 1,
    projectId: "wanderlust-demo",
    ownerPackage: "isonim-example",
    frameworkContract: "isonim-editor-design-schema-v1",
    nodes: @[
      DesignSchemaNode(key: "classes.destination-card.padding",
        kind: dsnClassDefinition, name: "destination-card",
        component: "DestinationCard", property: "padding", value: "18px",
        sourceSpan: demoSourceSpan(9), stories: @[componentStory],
        components: @["DestinationCard"], usageCount: 4),
      DesignSchemaNode(key: "wanderlust.foundation.radius.card",
        kind: dsnComponentToken, name: "Destination card radius",
        component: "DestinationCard", property: "border-radius",
        value: "14px", sourceSpan: demoSourceSpan(5),
        stories: @[componentStory], components: @["DestinationCard"],
        usageCount: 5),
      DesignSchemaNode(key: "wanderlust.foundation.space.card",
        kind: dsnComponentToken, name: "Destination card spacing",
        component: "DestinationCard", property: "padding",
        value: "16px", sourceSpan: demoSourceSpan(4),
        stories: @[componentStory], components: @["DestinationCard"],
        usageCount: 3)
    ])
  for (property, value) in DemoClassValues:
    result.nodes.add DesignSchemaNode(
      key: "classes.destination-card." & property,
      kind: dsnClassDefinition, name: "long-tail-card",
      component: "DestinationCard", property: property, value: value,
      sourceSpan: demoSourceSpan(10), stories: @[componentStory],
      components: @["DestinationCard"], usageCount: 4)

proc demoFoundationTokens*(): seq[FoundationTokenEntry] =
  let foundationStory = StoryRef(group: "Foundations", name: "Colors",
    kind: skFoundation, index: 0)
  @[
    FoundationTokenEntry(key: "color.blue.600", kind: ftkColorPalette,
      value: "#2563EB", sourceFile: DemoFoundationSource, sourceLine: 1,
      schemaKey: "wanderlust.foundation.color.blue.600",
      property: "--wl-color-blue-600", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "semantic.action.primary", kind: ftkSemanticColor,
      value: "token(color.blue.600)", aliasOf: "color.blue.600",
      foreground: "#FFFFFF", background: "#2563EB", minContrast: 4.5,
      sourceFile: DemoFoundationSource, sourceLine: 2,
      schemaKey: "wanderlust.foundation.semantic.action.primary",
      property: "--wl-action-primary", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "type.body.size", kind: ftkTypographyScale,
      value: "16px", sourceFile: DemoFoundationSource, sourceLine: 3,
      schemaKey: "wanderlust.foundation.type.body.size",
      property: "--wl-type-body-size", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "space.card", kind: ftkSpacingScale,
      value: "16px", sourceFile: DemoFoundationSource, sourceLine: 4,
      schemaKey: "wanderlust.foundation.space.card",
      property: "--wl-space-card", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "radius.card", kind: ftkRadiusScale,
      value: "14px", sourceFile: DemoFoundationSource, sourceLine: 5,
      schemaKey: "wanderlust.foundation.radius.card",
      property: "--wl-radius-card", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "shadow.card", kind: ftkShadow,
      value: "0 12px 28px #0F172A", sourceFile: DemoFoundationSource,
      sourceLine: 6, schemaKey: "wanderlust.foundation.shadow.card",
      property: "--wl-shadow-card", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "motion.fast", kind: ftkMotion,
      value: "120ms", sourceFile: DemoFoundationSource, sourceLine: 7,
      schemaKey: "wanderlust.foundation.motion.fast",
      property: "--wl-motion-fast", affectedStories: @[foundationStory]),
    FoundationTokenEntry(key: "breakpoint.compact", kind: ftkBreakpoint,
      value: "640px", sourceFile: DemoFoundationSource, sourceLine: 8,
      schemaKey: "wanderlust.foundation.breakpoint.compact",
      property: "--wl-breakpoint-compact", affectedStories: @[foundationStory])
  ]

func demoDeclarations(content, property: string;
    multiLine = false): seq[tuple[start, stop: int; value: string]] =
  ## Every `property: value;` declaration of ``property`` in ``content``:
  ## where it starts, one past its `;`, and its value. A name is matched
  ## whole (`padding` is not inside `--wl-padding` or `padding-top`), and
  ## text inside a comment, string or unquoted `url(...)` is never a name or
  ## a `;` (`css_patch.skipCssOpaque`, CSS Syntax's reading).
  ##
  ## ``multiLine`` reads a declaration as CSS does, across line breaks: the
  ## name, its `:` and its value may be on different lines, and the value
  ## ends at its `;` (a `{` or `}` before it means it is not a declaration).
  ## Without it a declaration is read on one line. The example's writers --
  ## token, class rule and Reset -- all read with it.
  const nameChars = {'A'..'Z', 'a'..'z', '0'..'9', '-', '_'}
  let gap = if multiLine: Whitespace else: {' ', '\t'}
  let stops = if multiLine: {';', '{', '}'} else: {';', '\n', '}'}
  if property.len == 0: return
  var at = 0
  while at < content.len:
    let past = content.skipCssOpaque(at)
    if past > at:
      at = past
      continue
    if content[at] == property[0] and
        content.continuesWith(property, at) and
        (at == 0 or content[at - 1] notin nameChars):
      var colon = at + property.len
      while colon < content.len and content[colon] in gap: inc colon
      if colon < content.len and content[colon] == ':':
        var semicolon = colon + 1
        while semicolon < content.len and content[semicolon] notin stops:
          let skipped = content.skipCssOpaque(semicolon)
          semicolon = if skipped > semicolon: skipped else: semicolon + 1
        if semicolon < content.len and content[semicolon] == ';':
          result.add (start: at, stop: semicolon + 1,
            value: content[colon + 1 ..< semicolon].strip())
          at = semicolon + 1
          continue
    inc at

func demoRuleSelector(schema: WorkspaceEditableSchemaEntry): string =
  ## The class rule a `classes.<name>.<property>` entry owns, as `.<name>`,
  ## or "" for an entry that is not a class rule's declaration.
  const prefix = "classes."
  if schema.kind != wskSourceMap or not schema.path.startsWith(prefix): return
  let rest = schema.path[prefix.len .. ^1]
  let suffix = "." & schema.property
  if schema.property.len == 0 or not rest.endsWith(suffix): return
  "." & rest[0 ..< rest.len - suffix.len]

type DemoRule = tuple[selector: string; bodyStart, bodyEnd: int]

func demoRules(content, selector: string): seq[DemoRule] =
  ## Every top-level `{ ... }` rule whose selector list names ``selector``.
  ## The foundation file mixes top-level custom properties with rules, so a
  ## rule's selector is the text since the previous `;` or `}`. A rule inside
  ## an at-rule block (`@media … { .destination-card { … } }`, a responsive
  ## override) is not the class's base rule and is skipped with its block.
  var segment = 0
  var at = 0
  var depth = 0
  var blockSelector = ""
  var bodyStart = -1
  while at < content.len:
    # A brace or `;` inside a comment, string or unquoted `url(...)` is
    # text (`css_patch.skipCssOpaque`).
    let past = content.skipCssOpaque(at)
    if past > at:
      at = past
      continue
    case content[at]
    of ';':
      if depth == 0: segment = at + 1
    of '{':
      if depth == 0:
        blockSelector = content[segment ..< at].strip()
        bodyStart = at + 1
      inc depth
    of '}':
      if depth > 0: dec depth
      if depth == 0:
        if bodyStart >= 0 and not blockSelector.startsWith("@"):
          for member in blockSelector.split(','):
            if member.strip() == selector:
              result.add (selector: blockSelector, bodyStart: bodyStart,
                bodyEnd: at)
              break
        bodyStart = -1
        segment = at + 1
    else: discard
    inc at

func demoOwnBody(content: string; rule: DemoRule): string =
  ## ``rule``'s body with the inside of every nested block (`& .x { … }`,
  ## `&:hover { … }`, `@media … { … }`, CSS Nesting 1) blanked out, so that
  ## only the rule's own top-level declarations are read in it
  ## (`demoDeclarations`), at the positions they have in the body. A nested
  ## block's declarations style other elements, or the rule's elements in
  ## another state or under a condition: they are not the declaration an
  ## edit of the rule owns. The block's own braces are kept, so its prelude
  ## (`@media (width: 600px)`) still ends at its `{` and is never read as a
  ## declaration. A brace inside a comment, string or unquoted `url(...)` is
  ## text (`css_patch.skipCssOpaque`), as `demoRuleDeclarations` reads it.
  result = content[rule.bodyStart ..< rule.bodyEnd]
  var at = rule.bodyStart
  var depth = 0
  while at < rule.bodyEnd:
    let past = content.skipCssOpaque(at, rule.bodyEnd)
    if past > at:
      if depth > 0:
        for k in at ..< past: result[k - rule.bodyStart] = ' '
      at = past
      continue
    let ch = content[at]
    if ch == '}' and depth > 0: dec depth
    if depth > 0: result[at - rule.bodyStart] = ' '
    if ch == '{': inc depth
    inc at

func demoPriority(declared: string): DeclarationPriority =
  ## What a writer reports it matched (`WorkspacePatchResult.matchedPriority`).
  declared.cssDeclaredPriority()

func demoPriorityRefusal(plan: SourceEditPlan; file, name,
    declared: string): string =
  ## Why the declaration whose text is ``declared`` is no longer the one the
  ## edit was made against, priority-wise, or "" (`css_patch.cssPriorityRefusal`,
  ## the reason every writer that checks gives).
  plan.expectedPriority.cssPriorityRefusal(file, name, declared)

func setDemoOverride(plan: SourceEditPlan; content: string;
    schema: WorkspaceEditableSchemaEntry; selector: string): WorkspacePatchResult =
  ## A responsive override (`SourceEditPlan.breakpointCondition`): the class
  ## rule's property set, replaced or -- for an empty value -- removed inside
  ## that `@media` block, through `css_patch.patchCssDeclarationUnder`. The
  ## base rule is not touched. A plan that expects an override value is
  ## refused when the block says something else.
  let file = if schema.file.len > 0: schema.file else: plan.file
  proc refuse(kind: WorkspaceEditDiagnosticKind; why: string): WorkspacePatchResult =
    WorkspacePatchResult(ok: false, diagnostics: @[WorkspaceEditDiagnostic(
      kind: kind, message: "Refused to set the " & plan.property &
        " override in " & plan.breakpointCondition & ": " & why &
        " No source was changed.", file: file, schemaKey: plan.schemaKey,
      property: plan.property)])
  let value =
    if plan.planKind == cspPropertyRemoval: "" else: plan.newValue
  let patched = content.patchCssDeclarationUnder(plan.breakpointCondition,
    selector, plan.property, value)
  if not patched.ok:
    return refuse(wedPatchFailed, patched.message)
  if plan.expectedOldValue.len > 0 and
      not patched.oldValue.cssValueMatches(plan.expectedOldValue):
    return refuse(wedSourceConflict, file & " declares " & plan.property &
      ": " & (if patched.oldValue.len > 0: patched.oldValue else: "nothing") &
      " there, not " & plan.expectedOldValue & ".")
  if patched.oldValue.len > 0:
    let priority = plan.demoPriorityRefusal(file, plan.property, patched.oldValue)
    if priority.len > 0: return refuse(wedSourceConflict, priority)
  WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(
    file: file,
    beforeContent: content,
    afterContent: patched.content,
    affectedStory: schema.story,
    fullReload: true),
    matchedPriority: (if patched.oldValue.len > 0: patched.oldValue.demoPriority
      else: dpUnknown))

func demoRuleRefusal(rules: seq[DemoRule]; file, selector,
    property: string): string =
  ## Why ``property`` cannot be written in the one rule ``selector`` owns, or
  ## "" when it can. A rule whose selector is a list also styles every other
  ## selector in the list, so an edit there would not be this class's alone
  ## (editor spec "Saving": an edit changes exactly the one owning
  ## declaration).
  if rules.len == 0:
    return file & " has no " & selector & " rule to hold " & property & "."
  if rules.len > 1:
    return file & " has " & $rules.len & " " & selector & " rules, so the " &
      "one that owns " & property & " cannot be identified."
  if ',' in rules[0].selector:
    return "The " & selector & " rule is shared by the selector list `" &
      rules[0].selector & "`; changing " & property & " there would change " &
      "every selector in the list. Edit the stylesheet directly."

func setDemoDeclaration(plan: SourceEditPlan; content: string;
    schema: WorkspaceEditableSchemaEntry; selector: string): WorkspacePatchResult =
  ## A value for a class rule's property, written inside that rule: the one
  ## declaration's value is replaced, or -- when the rule has none, as after
  ## Reset removed it -- `property: value;` is inserted before the rule's
  ## closing brace. Nothing outside the rule is touched; anything else is
  ## refused with nothing changed.
  let file = if schema.file.len > 0: schema.file else: plan.file
  proc refuse(kind: WorkspaceEditDiagnosticKind; why: string): WorkspacePatchResult =
    WorkspacePatchResult(ok: false, diagnostics: @[WorkspaceEditDiagnostic(
      kind: kind, message: "Refused to set " & plan.property & ": " & why &
        " No source was changed.", file: file, schemaKey: plan.schemaKey,
      property: plan.property)])
  let rules = content.demoRules(selector)
  let refusal = demoRuleRefusal(rules, file, selector, plan.property)
  if refusal.len > 0: return refuse(wedPatchFailed, refusal)
  let rule = rules[0]
  let body = content[rule.bodyStart ..< rule.bodyEnd]
  # Read as CSS reads a declaration, across line breaks (`demoRowOwner`
  # reads the element's own declaration the same way): a rule that spreads
  # a declaration over lines still declares the property once, and is not
  # given a second one. Only the rule's own top-level declarations are read
  # (`demoOwnBody`): a nested block's is another rule's.
  let found = content.demoOwnBody(rule).demoDeclarations(plan.property,
    multiLine = true)
  if found.len > 1:
    return refuse(wedPatchFailed, "the " & selector & " rule has " &
      $found.len & " " & plan.property & " declarations, so the one this " &
      "edit owns cannot be identified.")
  let value = plan.newValue.strip()
  var next: string
  var matched = dpUnknown
  if found.len == 1:
    let declaration = found[0]
    if plan.expectedOldValue.len > 0 and
        not declaration.value.cssValueMatches(plan.expectedOldValue):
      return refuse(wedSourceConflict, file & " declares " & plan.property &
        ": " & declaration.value & ", not " & plan.expectedOldValue & ".")
    let priority = plan.demoPriorityRefusal(file, plan.property,
      declaration.value)
    if priority.len > 0: return refuse(wedSourceConflict, priority)
    matched = declaration.value.demoPriority
    # The value changes; the declaration keeps its `!important`, as the
    # preview keeps it, and gains none (`css_patch.cssValueEdit`).
    let edit = declaration.value.cssValueEdit(value)
    if edit.refusal.len > 0: return refuse(wedPatchFailed, edit.refusal)
    # One space after the `:` and none before the `;`, as the rule is
    # written on one line -- unless the declaration puts its value on lines
    # of its own, whose breaks and indentation are kept, as the token writer
    # keeps them (`setDemoToken`).
    let colon = rule.bodyStart + body.find(':', declaration.start)
    let semicolon = rule.bodyStart + declaration.stop - 1
    var first = colon + 1
    while first < semicolon and content[first] in Whitespace: inc first
    var last = semicolon
    while last > first and content[last - 1] in Whitespace: dec last
    let lead = content[colon + 1 ..< first]
    let trail = content[last ..< semicolon]
    next = content[0 .. colon] &
      (if '\n' in lead: lead else: " ") & edit.text &
      (if '\n' in trail: trail else: "") & content[semicolon .. ^1]
  else:
    if plan.expectedOldValue.len > 0:
      return refuse(wedSourceConflict, "the " & selector & " rule declares " &
        "no " & plan.property & ", not " & plan.expectedOldValue & ".")
    # Before the closing brace, after the rule's last declaration (or a
    # nested block): one space on either side, as the rule is written on one
    # line.
    var stop = rule.bodyEnd
    while stop > rule.bodyStart and content[stop - 1] in Whitespace: dec stop
    let separator =
      if stop > rule.bodyStart and content[stop - 1] notin {';', '}'}: "; "
      else: " "
    next = content[0 ..< stop] & separator & plan.property & ": " & value &
      "; " & content[rule.bodyEnd .. ^1]
  WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(
    file: file,
    beforeContent: content,
    afterContent: next,
    affectedStory: schema.story,
    fullReload: true), matchedPriority: matched)

func removeDemoDeclaration(plan: SourceEditPlan; content: string;
    schema: WorkspaceEditableSchemaEntry): WorkspacePatchResult =
  ## Reset: remove exactly the one declaration that owns ``plan.property``,
  ## with the single space that separated it from the rest of its line, or
  ## the whole line when the declaration is all it holds. Refused, with
  ## nothing changed, when no declaration or more than one owns the property
  ## (as a value replacement is refused when its value is not one whole
  ## occurrence), or when the declaration no longer says what the editor
  ## showed.
  let file = if schema.file.len > 0: schema.file else: plan.file
  # A token definition's removal (only where its entry states it can be
  # removed: none of the example's does) removes the variable's own
  # declaration, the entry's property, not the property that uses it --
  # which is where the preview removes it too. The value the editor showed
  # is the using property's, so it is not compared against the variable's.
  let token = schema.kind == wskToken and schema.property.startsWith("--")
  let removing = if token: schema.property else: plan.property
  # The refusal names what was to be removed: a property's declaration
  # (Reset), or a token's definition.
  let what = if token: "remove the " & removing & " token" else: "reset " & plan.property
  proc refuse(kind: WorkspaceEditDiagnosticKind; why: string): WorkspacePatchResult =
    WorkspacePatchResult(ok: false, diagnostics: @[WorkspaceEditDiagnostic(
      kind: kind, message: "Refused to " & what & ": " & why &
        " No source was changed.", file: file, schemaKey: plan.schemaKey,
      property: plan.property)])
  # The entry states whether this writer can remove its declaration; the
  # editor asks that at the act, and the writer holds to it here too, for a
  # caller that did not ask.
  if not schema.removable:
    return refuse(wedPatchFailed, "the " & schema.key & " entry does not " &
      "state that its declaration can be removed.")
  # Read across line breaks, as CSS reads a declaration and as the value
  # writers read it: a declaration spread over lines is removed whole (its
  # first line to its last), not reported missing.
  #
  # A class rule's declaration is removed only from that rule: the one
  # top-level rule for its selector, not one its selector shares with others
  # (`demoRuleRefusal`, the reason the act and a value write give too), and
  # among that rule's own top-level declarations (`demoOwnBody`), as a value
  # write finds the one it changes. A declaration of another rule, or of a
  # block nested in this one, is not this entry's to remove. A token's
  # definition is found in the whole file, as the token writer finds it.
  let selector = demoRuleSelector(schema)
  var found: seq[tuple[start, stop: int; value: string]]
  if selector.len > 0:
    let rules = content.demoRules(selector)
    let refusal = demoRuleRefusal(rules, file, selector, plan.property)
    if refusal.len > 0: return refuse(wedPatchFailed, refusal)
    let rule = rules[0]
    for own in content.demoOwnBody(rule).demoDeclarations(removing,
        multiLine = true):
      found.add (start: rule.bodyStart + own.start,
        stop: rule.bodyStart + own.stop, value: own.value)
    if found.len == 0:
      var inRule, anywhere = false
      for elsewhere in content.demoDeclarations(removing, multiLine = true):
        anywhere = true
        if elsewhere.start >= rule.bodyStart and elsewhere.stop <= rule.bodyEnd:
          inRule = true
      if inRule:
        return refuse(wedPatchFailed, "its " & plan.property & " declaration " &
          "is in a block nested in the " & selector & " rule, not the rule's own.")
      if anywhere:
        return refuse(wedPatchFailed, "its " & plan.property & " declaration " &
          "is not in the " & selector & " rule.")
      return refuse(wedPatchFailed, file & " has no " & removing &
        " declaration to remove.")
    if found.len > 1:
      return refuse(wedPatchFailed, "the " & selector & " rule has " &
        $found.len & " " & removing & " declarations, so the one this edit " &
        "owns cannot be identified.")
  else:
    found = content.demoDeclarations(removing, multiLine = true)
    if found.len == 0:
      return refuse(wedPatchFailed, file & " has no " & removing &
        " declaration to remove.")
    if found.len > 1:
      return refuse(wedPatchFailed, file & " has " & $found.len & " " &
        removing & " declarations, so the one this edit owns cannot be " &
        "identified.")
  let declaration = found[0]
  # Compared exactly as a value write compares it (`css_patch.cssValueMatches`):
  # the value's layout (tabs, runs of spaces, comments between its parts) is
  # not a difference, and nor is an `!important` the editor showed without,
  # as the inspector shows every value. Reset removes the declaration the
  # editor showed, priority and all.
  if not token and plan.expectedOldValue.len > 0 and
      not declaration.value.cssValueMatches(plan.expectedOldValue):
    return refuse(wedSourceConflict, file & " declares " & plan.property &
      ": " & declaration.value & ", not " & plan.expectedOldValue & ".")
  # Removing the declaration removes its priority too, so one that appeared
  # since the Reset was made is another author's change it would delete.
  if not token:
    let priority = plan.demoPriorityRefusal(file, plan.property,
      declaration.value)
    if priority.len > 0: return refuse(wedSourceConflict, priority)
  var first = declaration.start
  var last = declaration.stop
  var lineStart = first
  while lineStart > 0 and content[lineStart - 1] != '\n': dec lineStart
  var lineEnd = last
  while lineEnd < content.len and content[lineEnd] != '\n': inc lineEnd
  if content[lineStart ..< first].strip().len == 0 and
      content[last ..< lineEnd].strip().len == 0:
    first = lineStart
    last = if lineEnd < content.len: lineEnd + 1 else: lineEnd
  elif last < content.len and content[last] == ' ':
    inc last
  elif first > 0 and content[first - 1] == ' ':
    dec first
  WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(
    file: file,
    beforeContent: content,
    afterContent: content[0 ..< first] & content[last .. ^1],
    affectedStory: schema.story,
    fullReload: true),
    matchedPriority: (if token: dpUnknown else: declaration.value.demoPriority))

func demoDirectReference(text, name: string): bool =
  ## Whether ``text`` is a direct `var(--name)` reference to the custom
  ## property ``name`` -- no fallback, no other token (editor spec "Native
  ## project source capabilities": a direct `var(--name)` reference may
  ## expose its token owner). A declaration's priority (`!important`) and
  ## the comments around the value are set aside
  ## (`css_patch.cssValueWithoutPriority`): the priority says how the
  ## declaration competes in the cascade, not what it references.
  ## A comment inside the `var()` is whitespace, as CSS reads it
  ## (`var(/* c */--name)`).
  let reference = text.cssValueWithoutPriority().strip()
  reference.startsWith("var(") and reference.endsWith(")") and
    reference[4 .. ^2].withoutCssComments().strip() == name

func demoTokenHolds(declared, expected, name: string): bool =
  ## Whether the token declaration whose value is ``declared`` holds the
  ## value an edit expects: the same value (`css_patch.cssValueMatches`), or
  ## -- for an inspector row whose declaration is a direct `var(--name)` of
  ## this very token -- the reference itself, which is the token's value by
  ## definition and says nothing more about it.
  declared.cssValueMatches(expected) or expected.demoDirectReference(name)

type DemoRowOwner = object
  ## The declaration that sets a row's property for the selected element,
  ## as this writer reads it: the class rule a shared-class or local scope
  ## of the row names, and that rule's one declaration of the property.
  named: bool
    ## A scope of the row names a class-rule entry of this writer for the
    ## property: the element's owner is that rule's declaration.
  found: bool
    ## ...and the source holds exactly one such rule (top level) with
    ## exactly one declaration of the property.
  selector: string
    ## The class the entry names (`.destination-card`).
  rule: string
    ## The rule as the editor names rules (`WorkspaceRuleDeclarations.rule`).
  value: string
    ## The declaration's value.
  why: string
    ## Named but not found: what the source holds instead.

func demoRowOwner(content: string; plan: SourceEditPlan;
    entries: seq[WorkspaceEditableSchemaEntry]): DemoRowOwner =
  ## The selected element's own declaration of ``plan.property``: the plan
  ## carries the row's scope choices, whose class-rule scope names the
  ## schema entry -- and so the rule -- that sets the property for this
  ## element (`demoRuleSelector`). ``named`` but not ``found`` when the
  ## source has no such top-level rule (removed, renamed, moved into an
  ## at-rule) or several, or the rule declares the property other than once:
  ## the owner cannot be identified, and nothing is guessed.
  for choice in plan.sourceScopeChoices:
    if choice.kind notin {sskSharedClass, sskLocalInstance} or
        choice.schemaKey.len == 0:
      continue
    for entry in entries:
      if entry.key != choice.schemaKey or entry.property != plan.property:
        continue
      let selector = demoRuleSelector(entry)
      if selector.len == 0: continue
      result.named = true
      result.selector = selector
      let rules = content.demoRules(selector)
      if rules.len == 0:
        result.why = "the source has no top-level " & selector & " rule"
        continue
      if rules.len > 1:
        result.why = "the source has " & $rules.len & " " & selector & " rules"
        continue
      let declared = content.demoOwnBody(rules[0]).demoDeclarations(
        plan.property, multiLine = true)
      if declared.len != 1:
        result.why = "the " & selector & " rule declares " & plan.property &
          (if declared.len == 0: " nowhere" else: " " & $declared.len & " times")
        continue
      return DemoRowOwner(named: true, found: true, selector: selector,
        rule: rules[0].selector.splitWhitespace().join(" "),
        value: declared[0].value)

func demoRowRefusal(plan: SourceEditPlan; name, declared: string;
    owner: DemoRowOwner): string =
  ## Why an inspector row's edit at the ``name`` token's scope does not
  ## change what the token sets for this element, or "". The token's
  ## declaration holds ``declared``.
  ##
  ## Where the element's own declaration of the property is known
  ## (`demoRowOwner`), it must be a direct `var(<name>)`: otherwise the
  ## token does not set this element's value, and writing it would change
  ## every other user of the token while this element stays as it is
  ## (editor spec "Saving": an edit changes the one declaration that owns the
  ## property for the selected element). Where it is not known, the row's
  ## value must be the token's -- and a row read without provenance (a
  ## preview capture, whose plan expects nothing) cannot show that.
  if owner.named and not owner.found:
    return "This element's own " & plan.property & " declaration cannot " &
      "be identified (" & owner.why & "), so whether the " & name &
      " token sets it cannot be told."
  if owner.found:
    if not owner.value.demoDirectReference(name):
      # Said as the values that differ where they do; where the element's
      # declaration happens to hold the token's value, as the reference it
      # lacks.
      if not owner.value.cssValueMatches(declared):
        return "The " & name & " token holds " & declared & ", not " &
          owner.value & ", so it does not set this element's " &
          plan.property & "."
      return "This element's " & plan.property & " is declared " &
        owner.value & " in the " & owner.selector & " rule, not as var(" &
        name & "), so the " & name & " token does not set it."
  elif plan.expectedOldValue.len == 0:
    return "This element's own " & plan.property & " declaration cannot " &
      "be identified, so whether the " & name & " token sets it cannot be " &
      "told."
  if plan.expectedOldValue.len > 0 and
      not declared.demoTokenHolds(plan.expectedOldValue, name):
    # The element's own declaration is the token's var(): the token does set
    # it, so a value other than the one expected means the source changed
    # under the editor (the editor still shows the token's earlier value).
    if owner.found:
      return "The " & name & " declaration now holds " & declared &
        " in the source, not the " & plan.expectedOldValue & " the editor " &
        "shows: the source changed under the editor. Reload it, then retry."
    return "The " & name & " token holds " & declared & ", not " &
      plan.expectedOldValue & ", so it does not set this element's " &
      plan.property & "."

func demoTokenRefusal(content: string; plan: SourceEditPlan;
    schema: WorkspaceEditableSchemaEntry; owner: DemoRowOwner): string =
  ## Why the token writer (`setDemoToken`) would refuse ``plan`` against
  ## ``content`` for a reason already true when the edit is made, or "".
  ## Asked at the act (`editRefusal`), so such an edit is refused before it
  ## is previewed, journaled or written (editor spec "Saving").
  ##
  ## - The file has no declaration of the token, or several: the writer
  ##   cannot identify the one the edit owns.
  ## - An inspector row's edit at the token's scope (its property is the
  ##   row's, not the token's) that the token does not set for this element
  ##   (`demoRowRefusal`). A Foundations-page edit names the token itself;
  ##   its expectation is checked by the write.
  let name = schema.property
  if not name.startsWith("--"): return
  let found = content.demoDeclarations(name, multiLine = true)
  if found.len == 0:
    return schema.file & " has no " & name & " declaration to hold the value."
  if found.len > 1:
    return schema.file & " has " & $found.len & " " & name &
      " declarations, so the one this edit owns cannot be identified."
  if plan.property != name:
    return demoRowRefusal(plan, name, found[0].value, owner)

func setDemoToken(plan: SourceEditPlan; content: string;
    schema: WorkspaceEditableSchemaEntry; owner: DemoRowOwner): WorkspacePatchResult =
  ## A foundation token's value, written in the token's own declaration: the
  ## one `--name: value;` of the custom property the entry owns
  ## (`schema.property`). Only that declaration's value changes; every other
  ## declaration -- another token holding the same value, a `var()` use site
  ## -- is left as it is (editor spec "Native project source capabilities":
  ## editing the token changes its owner declaration and keeps the use-site
  ## `var()` binding; "Saving": an edit changes exactly the one owning
  ## declaration).
  ## The value is written where the old one stood, so a declaration spread
  ## over several lines keeps its layout.
  ##
  ## Refused with nothing changed when the file has no such declaration or
  ## several (a duplicate owner is ambiguous), when the declaration no
  ## longer holds the value the editor showed (a change made underneath),
  ## or -- for an inspector row's edit -- when the element's own declaration
  ## of the property (``owner``, `demoRowOwner`) is known and no longer
  ## references the token (its use site changed underneath).
  let file = if schema.file.len > 0: schema.file else: plan.file
  let name = schema.property
  proc refuse(kind: WorkspaceEditDiagnosticKind; why: string): WorkspacePatchResult =
    WorkspacePatchResult(ok: false, diagnostics: @[WorkspaceEditDiagnostic(
      kind: kind, message: "Refused to set the " & name & " token: " & why &
        " No source was changed.", file: file, schemaKey: plan.schemaKey,
      property: plan.property)])
  if not name.startsWith("--"):
    return refuse(wedPatchFailed, "the " & schema.key & " entry names no " &
      "custom property to hold the value.")
  let found = content.demoDeclarations(name, multiLine = true)
  if found.len == 0:
    return refuse(
      if plan.expectedOldValue.len > 0: wedSourceConflict else: wedPatchFailed,
      file & " has no " & name & " declaration to hold the value.")
  if found.len > 1:
    return refuse(wedPatchFailed, file & " has " & $found.len & " " & name &
      " declarations, so the one this edit owns cannot be identified.")
  let declaration = found[0]
  if plan.property != name and owner.named and not owner.found:
    return refuse(wedSourceConflict, "this element's own " & plan.property &
      " declaration can no longer be identified (" & owner.why & ").")
  if plan.property != name and owner.found and
      not owner.value.demoDirectReference(name):
    return refuse(wedSourceConflict, "this element's " & plan.property &
      " is declared " & owner.value & " in the " & owner.selector &
      " rule, not as var(" & name & ").")
  if plan.expectedOldValue.len > 0 and
      not declaration.value.demoTokenHolds(plan.expectedOldValue, name):
    return refuse(wedSourceConflict, file & " declares " & name & ": " &
      declaration.value & ", not " & plan.expectedOldValue & ".")
  let priority = plan.demoPriorityRefusal(file, name, declaration.value)
  if priority.len > 0: return refuse(wedSourceConflict, priority)
  # The value changes; the declaration keeps its `!important`, as a class
  # rule's does (`css_patch.cssValueEdit`).
  let edit = declaration.value.cssValueEdit(plan.newValue.strip())
  if edit.refusal.len > 0: return refuse(wedPatchFailed, edit.refusal)
  # The value's own text: from the first character after the `:` and the
  # whitespace following it, to the last before the `;`.
  var first = content.find(':', declaration.start) + 1
  while first < declaration.stop - 1 and content[first] in Whitespace: inc first
  var last = declaration.stop - 1
  while last > first and content[last - 1] in Whitespace: dec last
  WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(
    file: file,
    beforeContent: content,
    afterContent: content[0 ..< first] & edit.text & content[last .. ^1],
    affectedStory: schema.story,
    fullReload: true), matchedPriority: declaration.value.demoPriority)

func demoRuleDeclarations*(content: string;
    schema: WorkspaceEditableSchemaEntry): WorkspaceRuleDeclarations =
  ## The declarations of the class rule ``schema`` owns in ``content``, in
  ## source order, as this writer reads and writes them (`demoRules`: the one
  ## top-level rule for the selector; a rule inside `@media` is another rule).
  ## Not ``ok`` for an entry that is not a class rule's, or a selector with
  ## no rule or several.
  let selector = demoRuleSelector(schema)
  if selector.len == 0: return
  let rules = content.demoRules(selector)
  if rules.len != 1: return
  result.ok = true
  # A top-level rule: no at-rule conditions, so the selector names it.
  result.rule = rules[0].selector.splitWhitespace().join(" ")
  # Read as CSS Syntax reads a block: a `;`, `:`, `{` or `}` inside a
  # comment, string or unquoted `url(...)` is text (`css_patch.
  # skipCssOpaque`), and only the declarations at the rule's own top level
  # are its own; a nested block (`& .x { … }`, `@media … { … }`) is skipped
  # whole and recorded (`nested`).
  let bodyStart = rules[0].bodyStart
  let bodyEnd = rules[0].bodyEnd
  var spans: seq[tuple[start, stop: int]] = @[]
  var at = bodyStart
  var start = bodyStart
  var depth = 0
  while at < bodyEnd:
    let past = content.skipCssOpaque(at, bodyEnd)
    if past > at:
      at = past
      continue
    case content[at]
    of '{':
      if depth == 0: result.nested = true
      inc depth
    of '}':
      if depth > 0:
        dec depth
        if depth == 0: start = at + 1
    of ';':
      if depth == 0:
        spans.add (start, at)
        start = at + 1
    else: discard
    inc at
  if depth == 0 and start < bodyEnd: spans.add (start, bodyEnd)
  for span in spans:
    # One top-level declaration: its name is the text before its first
    # top-level `:`, comments around it set aside.
    var i = span.start
    var colon = -1
    var name = ""
    while i < span.stop:
      let past = content.skipCssOpaque(i, span.stop)
      if past > i:
        if content[i] != '/': name.add content[i ..< past]
        i = past
        continue
      if content[i] == ':':
        colon = i
        break
      name.add content[i]
      inc i
    if colon < 0: continue
    let property = name.strip()
    if property.len == 0: continue
    let (value, important) = splitCssPriority(content[colon + 1 ..< span.stop])
    result.declarations.add WorkspaceRuleDeclaration(property: property,
      value: value, important: important)

proc demoVectorEditAdapter*(vectorSource, foundationSource: ref string): WorkspaceEditAdapter =
  let vectorStory = StoryRef(group: "Foundations", name: "Vector Symbols",
    kind: skFoundation, index: 0)
  let foundationStory = StoryRef(group: "Foundations", name: "Colors",
    kind: skFoundation, index: 0)
  var schema = @[
    WorkspaceEditableSchemaEntry(
      key: "symbols.compass.svg",
      kind: wskSvgSymbol,
      file: "examples/wanderlust/design-system/vector-symbols.svg",
      path: "symbols.compass.svg",
      story: vectorStory,
      property: "svgContent")]
  # Removal (Reset) is stated per entry. A token definition is not
  # removable: every `var()` that names it would lose its value rather than
  # fall back to a class or inherited one. The SVG symbol is a whole file.
  for token in demoFoundationTokens():
    schema.add WorkspaceEditableSchemaEntry(
      key: token.schemaKey,
      kind: wskToken,
      file: DemoFoundationSource,
      path: token.key,
      story: foundationStory,
      property: token.property,
      removable: false)
  # The class rule's declaration is: removing it leaves the card's padding to
  # the cascade, which is what Reset means. The class rules' writer also
  # writes responsive overrides, into the rule repeated inside a breakpoint's
  # `@media` block (`setDemoOverride`). Each states that it is shared: the
  # rule styles every element with the class.
  schema.add WorkspaceEditableSchemaEntry(
    key: "classes.destination-card.padding",
    kind: wskSourceMap,
    file: DemoFoundationSource,
    path: "classes.destination-card.padding",
    story: StoryRef(group: "DestinationCard", name: "Default",
      kind: skComponent, index: 0),
    property: "padding",
    removable: true,
    breakpointOverrides: true,
    owner: weoShared)
  result = WorkspaceEditAdapter(schema: schema)
  # The adapter itself, for the writer's reads of its schema as it stands
  # when asked (a host may add entries after this returns).
  let adapter = result
  for (property, value) in DemoClassValues:
    result.schema.add WorkspaceEditableSchemaEntry(
      key: "classes.destination-card." & property, kind: wskSourceMap,
      file: DemoFoundationSource, path: "classes.long-tail-card." & property,
      story: StoryRef(group: "DestinationCard", name: "Default", kind: skComponent, index: 0),
      property: property, removable: true, breakpointOverrides: true,
      owner: weoShared)
  # The foundation file's class rules, read once per selector for the text
  # the adapter holds, and again once that text is another. The editor asks
  # the writer (`editRefusal`, `editRule`, `editRuleDeclares`) about every
  # scope of every inspector row each time the selected element changes, and
  # each answer read the whole file again: about a thousand reads per commit
  # or undo on the example's card.
  var parsedSource = ""
  var parsedRules = initTable[string, seq[DemoRule]]()
  var parsedDeclarations = initTable[string, WorkspaceRuleDeclarations]()
  proc readSource() =
    if parsedSource != foundationSource[]:
      parsedSource = foundationSource[]
      parsedRules.clear()
      parsedDeclarations.clear()
  proc foundationRules(selector: string): seq[DemoRule] =
    readSource()
    if selector notin parsedRules:
      parsedRules[selector] = parsedSource.demoRules(selector)
    parsedRules[selector]
  proc foundationRuleDeclarations(
      schema: WorkspaceEditableSchemaEntry): WorkspaceRuleDeclarations =
    let selector = demoRuleSelector(schema)
    if selector.len == 0: return
    readSource()
    if selector notin parsedDeclarations:
      parsedDeclarations[selector] = demoRuleDeclarations(parsedSource, schema)
    parsedDeclarations[selector]
  result.readFile = proc(file: string): WorkspaceReadResult =
    if file == DemoFoundationSource:
      exposeDemoSource(file, foundationSource[])
      WorkspaceReadResult(ok: true, content: foundationSource[])
    else:
      exposeDemoSource(file, vectorSource[])
      WorkspaceReadResult(ok: true, content: vectorSource[])
  result.patchFile = proc(plan: SourceEditPlan; content: string;
      schema: WorkspaceEditableSchemaEntry): WorkspacePatchResult =
    if plan.breakpointCondition.len > 0:
      # Only a class rule's entry states `breakpointOverrides`, so the editor
      # hands an override to no other entry; refuse one anyway rather than
      # write it into the base rule.
      let overrideSelector = demoRuleSelector(schema)
      if overrideSelector.len == 0 or not schema.breakpointOverrides:
        return WorkspacePatchResult(ok: false, diagnostics: @[
          WorkspaceEditDiagnostic(kind: wedPatchFailed,
            message: "Refused to set the " & plan.property & " override: " &
              schema.key & " is not a class rule's declaration. No source " &
              "was changed.", file: schema.file, schemaKey: plan.schemaKey,
            property: plan.property)])
      return setDemoOverride(plan, content, schema, overrideSelector)
    if plan.planKind == cspPropertyRemoval:
      return removeDemoDeclaration(plan, content, schema)
    let selector = demoRuleSelector(schema)
    if selector.len > 0:
      return setDemoDeclaration(plan, content, schema, selector)
    # A token's value is written in the token's own declaration, whichever
    # property the edit came from (the Foundations page edits the token; an
    # inspector row bound to it edits it at a token scope).
    if schema.kind == wskToken:
      return setDemoToken(plan, content, schema,
        content.demoRowOwner(plan, adapter.schema))
    # The vector symbol is the whole file: its expected markup is replaced
    # where it stands, once. Nothing else is written by a text replacement,
    # which would change every other place the same text appears.
    if plan.property != "svgContent":
      return WorkspacePatchResult(ok: false, diagnostics: @[
        WorkspaceEditDiagnostic(kind: wedPatchFailed,
          message: "Refused to set " & plan.property & ": the " & schema.key &
            " entry is neither a class rule's declaration nor a token's, so " &
            "the declaration it owns cannot be identified. No source was " &
            "changed.", file: schema.file, schemaKey: plan.schemaKey,
          property: plan.property)])
    let hits = if plan.expectedOldValue.len > 0:
      content.count(plan.expectedOldValue) else: 0
    if hits > 1:
      return WorkspacePatchResult(ok: false, diagnostics: @[
        WorkspaceEditDiagnostic(kind: wedPatchFailed,
          message: "Refused to set " & plan.property & ": " & schema.file &
            " holds the symbol's markup " & $hits & " times, so the one " &
            "this edit owns cannot be identified. No source was changed.",
          file: schema.file, schemaKey: plan.schemaKey,
          property: plan.property)])
    let next =
      if hits == 1:
        let at = content.find(plan.expectedOldValue)
        content[0 ..< at] & plan.newValue &
          content[at + plan.expectedOldValue.len .. ^1]
      else:
        plan.newValue
    WorkspacePatchResult(ok: true, patch: WorkspaceFilePatch(
      file: schema.file,
      beforeContent: content,
      afterContent: next,
      affectedStory: schema.story,
      fullReload: true))
  # The writer's statement at the act, from the source this adapter holds
  # (no file read), before anything is previewed, journaled or written: a
  # class rule shared by a selector list is refused when the edit is
  # committed.
  # A token's value edit is refused for what the token writer would refuse
  # it for that is already known (`demoTokenRefusal`). A removal keeps the
  # removal's own reasons: whether the entry states it can be removed is
  # asked before the writer (`sourcePlanAdmissionRefusal`), and the removal's
  # write is asked by the commit (`removalWriteRefusal`).
  result.editRefusal = proc(plan: SourceEditPlan;
      schema: WorkspaceEditableSchemaEntry): string =
    if schema.kind == wskToken:
      if schema.file != DemoFoundationSource or
          plan.planKind == cspPropertyRemoval:
        return
      return foundationSource[].demoTokenRefusal(plan, schema,
        foundationSource[].demoRowOwner(plan, adapter.schema))
    let selector = demoRuleSelector(schema)
    if selector.len == 0 or schema.file != DemoFoundationSource: return
    let rules = foundationRules(selector)
    if rules.len == 1 and ',' in rules[0].selector:
      return demoRuleRefusal(rules, schema.file, selector, plan.property)
    # A value written into the class rule, or a Reset of its declaration,
    # needs the one top-level rule for the selector: with none, or two (the
    # same selector written twice in the file), the write would refuse it
    # (`setDemoDeclaration`, `removeDemoDeclaration`). That is known now,
    # from the source as staged, so it is said at the act and the edit never
    # reaches the preview, the history or the journal (editor spec
    # "Saving"). A responsive override is written into its own `@media`
    # rule (`setDemoOverride`) and needs no single base rule.
    if rules.len != 1 and plan.breakpointCondition.len == 0:
      return demoRuleRefusal(rules, schema.file, selector, plan.property)
  # The rule a class entry's value is written into (`setDemoDeclaration`:
  # the one top-level rule for its selector), from the source this adapter
  # holds, so the editor can tell a rule another declaration overrides for
  # the selected element (`editRule`). A responsive override is written into
  # another rule and is not named.
  #
  # For an inspector row's edit at a token's scope, the rule named is the
  # element's own rule whose `var()` carries the token to it (`demoRowOwner`):
  # the token edit changes what the element renders exactly when that rule
  # decides the property for it, which the editor reads from the preview's
  # cascade (`decidedElsewhereRefusal`).
  result.editRule = proc(plan: SourceEditPlan;
      schema: WorkspaceEditableSchemaEntry): string =
    if plan.breakpointCondition.len > 0 or schema.file != DemoFoundationSource:
      return
    if schema.kind == wskToken:
      if plan.property == schema.property or
          plan.planKind == cspPropertyRemoval:
        return
      let owner = foundationSource[].demoRowOwner(plan, adapter.schema)
      return if owner.found: owner.rule else: ""
    foundationRuleDeclarations(schema).rule
  # Whether that rule declares the edited property already (`editRuleDeclares`),
  # from the same source the adapter holds: a token's row owner carries the
  # property in its `var()`; a class rule says from its declarations.
  result.editRuleDeclares = proc(plan: SourceEditPlan;
      schema: WorkspaceEditableSchemaEntry): WorkspaceRuleDeclares =
    if plan.breakpointCondition.len > 0 or schema.file != DemoFoundationSource:
      return wrdUnknown
    if schema.kind == wskToken:
      if plan.property == schema.property or
          plan.planKind == cspPropertyRemoval:
        return wrdUnknown
      let owner = foundationSource[].demoRowOwner(plan, adapter.schema)
      return if owner.found: wrdDeclares else: wrdUnknown
    let rule = foundationRuleDeclarations(schema)
    # A nested block may set the property for the element too: whether the
    # rule "declares" it cannot be said from its own declarations.
    if not rule.ok or rule.rule.len == 0 or rule.nested: return wrdUnknown
    var names: seq[string] = @[]
    for declaration in rule.declarations: names.add declaration.property
    ruleDeclaresStatement(names, plan.property)
  # The rule's declarations in source order, so the editor can tell which
  # declaration decides each side of a shorthand (`ruleDeclarations`).
  # Responsive overrides live in another rule and are not reported.
  result.ruleDeclarations = proc(plan: SourceEditPlan; content: string;
      schema: WorkspaceEditableSchemaEntry): WorkspaceRuleDeclarations =
    if plan.breakpointCondition.len > 0 or schema.file != DemoFoundationSource:
      return
    demoRuleDeclarations(content, schema)
  result.writeFile = proc(file, content: string): WorkspaceOperationResult =
    if file == DemoFoundationSource:
      foundationSource[] = content
    else:
      vectorSource[] = content
    exposeDemoSource(file, content)
    WorkspaceOperationResult(ok: true)
  result.formatFiles = proc(files: seq[string]): WorkspaceOperationResult =
    WorkspaceOperationResult(ok: true)
  result.regenerate = proc(keys: seq[string]): WorkspaceOperationResult =
    WorkspaceOperationResult(ok: true, affectedStories: @[vectorStory],
      fullReload: true)
  result.reloadPreview = proc(stories: seq[StoryRef];
      fullReload: bool): WorkspaceOperationResult =
    WorkspaceOperationResult(ok: true, affectedStories: stories,
      fullReload: fullReload)
  result.review = proc(patches: seq[WorkspaceFilePatch]): WorkspaceReviewResult =
    WorkspaceReviewResult(ok: true, violations: @[
      Violation(severity: vsWarning, category: vcAccessibility,
        message: "Review passed with accessible vector metadata intact.",
        file: "examples/wanderlust/design-system/vector-symbols.svg",
        line: 1,
        autoFixable: false)
    ])

