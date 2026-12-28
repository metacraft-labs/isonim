## Editor-owned mapping from IsoNim context into ACP prompt content blocks.

import isonim/core/large_text
import std/strutils
import nim_acp
import isonim/editor/types
import isonim/theming/theme

proc storyToAcpContentBlocks*(story: StoryRef): seq[ContentBlock] =
  if story.group.len == 0 and story.name.len == 0:
    return @[]
  @[
    textBlock("story: " & story.group & "/" & story.name),
    textBlock("storyKind: " & $story.kind),
    textBlock("storyIndex: " & $story.index)
  ]

proc elementToAcpContentBlocks*(element: ElementRef): seq[ContentBlock] =
  if element.tag.len == 0:
    return @[]
  result.add textBlock("selectedElement: " & element.tag)
  if element.sourceFile.len > 0:
    result.add resourceBlock("file://" & element.sourceFile & "#L" & $element.sourceLine, "text/x-nim")
  for prop in element.properties:
    result.add textBlock("property: " & prop.name & "=" & prop.value & " origin=" & prop.originDetail)

proc editJournalToAcpContentBlocks*(edits: seq[EditRecord]): seq[ContentBlock] =
  if edits.len == 0:
    return @[]
  var lines: seq[string] = @["editJournal:"]
  for edit in edits:
    lines.add "- " & edit.file & ":" & $edit.line & " " & edit.property &
      " " & edit.oldValue & " -> " & edit.newValue
  @[textBlock(lines.joinLarge("\n"))]

func sourceScopeImpactLine(prefix: string; impact: SourceScopeImpact): string =
  prefix & "impact schema=" & impact.schemaKey & " owner=" &
    impact.ownerLabel & " usage=" & $impact.usageCount & " risk=" &
    $impact.riskLevel & " summary=" & impact.summary

func sourceScopeChoiceLine(prefix: string; choice: SourceScopeChoice): string =
  prefix & "choice kind=" & $choice.kind & " label=" & choice.label &
    " owner=" & choice.ownerLabel & " file=" & choice.sourceFile & ":" &
    $choice.sourceLine & " schema=" & choice.schemaKey & " editable=" &
    $choice.editable & " usage=" & $choice.usageCount & " risk=" &
    $choice.riskLevel & " reason=" & choice.reason &
    (if choice.detail.len > 0: " detail=" & choice.detail else: "")

proc addSourceScopeChoiceLines(lines: var seq[string];
    choices: seq[SourceScopeChoice]; prefix = "  ") =
  if choices.len == 0:
    return
  lines.add prefix & "sourceScopeChoices:"
  for choice in choices:
    lines.add sourceScopeChoiceLine(prefix & "- ", choice)
    if choice.impact.summary.len > 0 or choice.impact.schemaKey.len > 0 or
        choice.impact.usageCount > 0:
      lines.add sourceScopeImpactLine(prefix & "  ", choice.impact)

proc sourceMapToAcpContentBlocks*(entries: seq[AgentSourceMapEntry]): seq[
    ContentBlock] =
  if entries.len == 0:
    return @[]
  var lines: seq[string] = @["sourceMap:"]
  for entry in entries:
    lines.add "- " & entry.elementTag & "." & entry.property & " -> " &
      entry.file & ":" & $entry.line & " origin=" & entry.originDetail &
      " schema=" & entry.schemaKey
    lines.addSourceScopeChoiceLines(entry.sourceScopeChoices)
  @[textBlock(lines.joinLarge("\n"))]

proc designSystemSchemaToAcpContentBlocks*(entries: seq[
    AgentDesignSystemSchemaEntry]; label = "designSystemSchema"): seq[ContentBlock] =
  if entries.len == 0:
    return @[]
  var lines: seq[string] = @[label & ":"]
  for entry in entries:
    lines.add "- " & entry.key & " kind=" & entry.kind & " file=" &
      entry.file & " path=" & entry.path & " property=" & entry.property
  @[textBlock(lines.joinLarge("\n"))]

proc diagnosticsToAcpContentBlocks*(
    diagnostics: seq[AgentDiagnosticSnapshot]): seq[ContentBlock] =
  if diagnostics.len == 0:
    return @[]
  var lines: seq[string] = @["diagnostics:"]
  for diagnostic in diagnostics:
    lines.add "- " & diagnostic.source & " " & diagnostic.severity & " " &
      diagnostic.category & " " & diagnostic.file & ":" & $diagnostic.line &
      " " & diagnostic.property & " " & diagnostic.message &
      (if diagnostic.detail.len > 0: " (" & diagnostic.detail & ")" else: "")
  @[textBlock(lines.joinLarge("\n"))]

proc fileDiffsToAcpContentBlocks*(diffs: seq[AgentFileDiff]): seq[ContentBlock] =
  if diffs.len == 0:
    return @[]
  var lines: seq[string] = @["currentFileDiffs:"]
  for diff in diffs:
    lines.add "- " & diff.file & " " & diff.summary
  result.add textBlock(lines.joinLarge("\n"))
  for diff in diffs:
    if diff.file.len > 0:
      result.add resourceBlock("file://" & diff.file & "#pending-diff",
        "text/plain")

proc pendingSourceEditsToAcpContentBlocks*(
    edits: seq[SourceEditPlan]): seq[ContentBlock] =
  if edits.len == 0:
    return @[]
  var lines: seq[string] = @["pendingSourceEdits:"]
  for edit in edits:
    lines.add "- " & edit.file & ":" & $edit.line & " " & edit.property &
      " " & edit.oldValue & " -> " & edit.newValue & " scope=" &
      $edit.scope & " sourceScope=" & $edit.sourceScope & " schema=" &
      edit.schemaKey & " token=" & edit.tokenName & " variant=" &
      edit.variantKey
    lines.addSourceScopeChoiceLines(edit.sourceScopeChoices)
  @[textBlock(lines.joinLarge("\n"))]

proc reviewAnnotationsToAcpContentBlocks*(
    annotations: seq[ReviewAnnotation]): seq[ContentBlock] =
  if annotations.len == 0:
    return @[]
  var lines: seq[string] = @["reviewAnnotations:"]
  for annotation in annotations:
    lines.add "- " & annotation.id & " " & $annotation.severity &
      " scope=" & $annotation.suggestedScope & " element=" &
      annotation.elementId & " schema=" & annotation.ownership.schemaKey &
      " viewport=" & $annotation.viewport.viewport & " " & annotation.text
    lines.addSourceScopeChoiceLines(annotation.sourceScopeChoices)
  @[textBlock(lines.joinLarge("\n"))]

proc stringListToAcpContentBlock(label: string; values: seq[string]): seq[
    ContentBlock] =
  if values.len == 0:
    return @[]
  var lines = @[label & ":"]
  for value in values:
    lines.add "- " & value
  @[textBlock(lines.joinLarge("\n"))]

proc editorPromptContextToAcpContentBlocks*(context: AgentPromptContext;
    userPrompt: string): seq[ContentBlock] =
  if userPrompt.strip.len > 0:
    result.add textBlock(userPrompt.strip)
  result.add storyToAcpContentBlocks(context.selectedStory)
  result.add elementToAcpContentBlocks(context.selectedElement)
  result.add sourceMapToAcpContentBlocks(context.sourceMap)
  result.add editJournalToAcpContentBlocks(context.accumulatedEdits)
  result.add pendingSourceEditsToAcpContentBlocks(context.pendingSourceEdits)
  result.add designSystemSchemaToAcpContentBlocks(context.designSystemSchema)
  result.add designSystemSchemaToAcpContentBlocks(context.selectedSchemaNodes,
    "selectedSchemaNodes")
  result.add stringListToAcpContentBlock("tokenContext", context.tokenContext)
  result.add stringListToAcpContentBlock("componentVariantContext",
    context.componentVariantContext)
  result.add reviewAnnotationsToAcpContentBlocks(context.reviewAnnotations)
  result.add stringListToAcpContentBlock("designSystemConstraints",
    context.designSystemConstraints)
  result.add stringListToAcpContentBlock("screenshotRefs", context.screenshotRefs)
  result.add stringListToAcpContentBlock("domSnapshots", context.domSnapshots)
  result.add diagnosticsToAcpContentBlocks(context.diagnostics)
  result.add fileDiffsToAcpContentBlocks(context.currentFileDiffs)

proc editorContextToAcpContentBlocks*(story: StoryRef; element: ElementRef;
    edits: seq[EditRecord]; userPrompt: string): seq[ContentBlock] =
  var sourceMap: seq[AgentSourceMapEntry] = @[]
  for prop in element.properties:
    sourceMap.add AgentSourceMapEntry(
      elementTag: element.tag,
      property: prop.name,
      file: prop.sourceFile,
      line: prop.sourceLine,
      originDetail: prop.originDetail,
      schemaKey: prop.schemaKey,
      tokenName: prop.tokenName,
      variantKey: prop.variantKey)
  editorPromptContextToAcpContentBlocks(AgentPromptContext(
    selectedStory: story,
    selectedElement: element,
    accumulatedEdits: edits,
    sourceMap: sourceMap,
    platform: pbWeb), userPrompt)

proc captureActiveThemeContext*(context: var AgentPromptContext) =
  # This is the renderer framework's actual selected theme, separately labelled
  # from source-backed project foundation tokens. Native mode has no color /
  # spacing override; do not invent branded project values in that mode.
  context.activeThemeContext.add "name=" & activeTheme.name
  context.activeThemeContext.add "mode=" & $activeTheme.mode
  context.activeThemeContext.add "dark=" & $isDarkMode
  if activeTheme.mode != tmNative:
    for name in ["primary", "secondary", "accent", "background", "surface",
        "error", "on-primary", "on-secondary", "on-background", "on-surface",
        "on-error", "border", "text-primary", "text-secondary", "text-disabled"]:
      context.activeThemeContext.add "color." & name & "=" & themeColor(name)
    for name in ["xs", "sm", "md", "lg", "xl", "xxl"]:
      context.activeThemeContext.add "spacing." & name & "=" & $themeSpacing(name)
    for name in ["none", "sm", "md", "lg", "xl", "full"]:
      context.activeThemeContext.add "radius." & name & "=" & $themeRadius(name)
  else:
    context.contextAvailability.add "activeThemeContext: native platform defaults (no color/spacing override)"
  for name in ["large-title", "title", "headline", "body", "callout", "caption", "footnote"]:
    let style = themeTypography(name)
    if style.size > 0 or style.weight.len > 0:
      context.activeThemeContext.add "typography." & name & ".size=" & $style.size
      context.activeThemeContext.add "typography." & name & ".weight=" & style.weight
      context.activeThemeContext.add "typography." & name & ".letterSpacing=" & $style.letterSpacing
    else:
      context.contextAvailability.add "activeThemeContext.typography." & name & ": native platform default (no override)"
