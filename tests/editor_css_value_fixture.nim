## The example's card with further CSS properties exposed, over an in-memory
## source file: a value typed into a row goes through the real validation,
## patch and save code, and `source` is the file it lands in.

import std/[options, sequtils]
import isonim/core/signals
import isonim/editor
import isonim/editor/demo_workspace
import isonim/editor/css_patch
import isonim/editor/views/widgets/property_commit

export options, signals, editor, demo_workspace, property_commit

proc cssValueVm*(properties: openArray[(string, string)]; designTokens = true):
    tuple[vm: EditorVM; source: ref string] =
  result.source = new(string)
  result.source[] = DemoFoundationInitialSource
  let vector = new(string)
  vector[] = "<svg/>"
  let story = StoryRef(group: "DestinationCard", name: "Default",
    kind: skComponent, index: 0)
  var schema = demoDesignSystemSchema()
  var adapter = demoVectorEditAdapter(vector, result.source)
  if not designTokens:
    schema.nodes.keepItIf(it.kind notin {dsnFoundation, dsnSemanticToken, dsnComponentToken})
  var element = demoInspectorElement()
  for (property, value) in properties:
    if element.properties.anyIt(it.name == property): continue
      # The example has it already, with its own value.
    let key = "classes.destination-card." & property
    schema.nodes.add DesignSchemaNode(key: key, kind: dsnClassDefinition,
      name: "destination-card", component: "DestinationCard", property: property,
      sourceSpan: SourceSpan(file: DemoFoundationSource, line: 9, column: 1,
        endLine: 9, endColumn: 80),
      stories: @[story], components: @["DestinationCard"], usageCount: 4)
    adapter.schema.add WorkspaceEditableSchemaEntry(key: key, kind: wskSourceMap,
      file: DemoFoundationSource, path: key, story: story, property: property,
      removable: true)
    element.properties.add PropertyInfo(name: property, value: value,
      origin: poInherited, originDetail: "iframe-dom:classes.destination-card:" & property,
      sourceFile: DemoFoundationSource, sourceLine: 9, schemaKey: key,
      directStyleAllowed: true)
  result.vm = createEditorVM(newEditorWorkspace(title = "CSS values",
    storyGroups = @[StoryGroup(name: "DestinationCard", kind: skComponent,
      expanded: true, items: @[StoryItem(name: "Default", kind: skComponent,
        group: "DestinationCard")])],
    initialStory = some(story), foundationTokens = (if designTokens: demoFoundationTokens() else: @[]),
    designSystemSchema = schema,
    permissions = EditorWorkspacePermissions(readSource: true, writeSource: true),
    editAdapter = adapter))
  doAssert result.vm.selectInspectorElement(element)
