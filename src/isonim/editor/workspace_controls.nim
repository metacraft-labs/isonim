## Standard reusable workspace-wide and story-scoped setting controls for
## IsoNim Editor instances.
##
## Consuming projects can instantiate these ready-made specs by filling in the
## blanks, compose arbitrarily complex hierarchical global settings menus via
## `workspaceSettingsMenuGroup(...)` (so projects never fight for top-bar
## real estate), attach story-specific knobs via `StoryItem.settings`, OR pass
## `customWorkspaceSetting(...)` (`wskCustom`) when a project needs a bespoke
## control.

import std/[strutils, tables]
import ./types

type
  WorkspaceSettingMenuSection* = object
    ## Flattened hierarchical section inside the organized Settings Menu,
    ## preserving declaration order and nesting depth (`"Editor / Diff"` -> depth 1).
    groupPath*: string
    parentPath*: string
    displayTitle*: string
    depth*: int
    items*: seq[WorkspaceSettingSpec]

proc lightDarkThemeSetting*(
    defaultTheme = "dark";
    darkValue = "dark";
    lightValue = "light";
    darkLabel = "Dark";
    lightLabel = "Light";
    key = "theme";
    label = "Theme";
    reloadsPreview = true;
    placement = wspTopBar;
    group = "";
    description = ""): WorkspaceSettingSpec =
  ## Standard 2-mode Dark/Light theme toggle rendered with canonical Moon & Sun
  ## icons (defaults to `wspTopBar` since theme switching is universal).
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: if defaultTheme.len > 0: defaultTheme else: darkValue,
    options: @[
      WorkspaceSettingOption(value: darkValue, label: darkLabel, icon: "moon"),
      WorkspaceSettingOption(value: lightValue, label: lightLabel, icon: "sun"),
    ],
    controlKind: wskIconToggle,
    placement: placement,
    group: group,
    description: description,
    reloadsPreview: reloadsPreview)

proc multiThemeSetting*(
    themes: openArray[WorkspaceSettingOption];
    defaultTheme = "";
    key = "theme";
    label = "Theme";
    reloadsPreview = true;
    placement = wspAuto;
    group = "";
    description = ""): WorkspaceSettingSpec =
  ## Standard multi-theme picker (3+ themes) rendered as a labeled searchable
  ## dropdown with the canonical palette icon.
  var opts = newSeq[WorkspaceSettingOption](themes.len)
  for i, t in themes:
    opts[i] = t
  let defVal =
    if defaultTheme.len > 0: defaultTheme
    elif opts.len > 0: opts[0].value
    else: ""
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: defVal,
    options: opts,
    controlKind: wskDropdown,
    placement: placement,
    group: group,
    description: description,
    icon: "palette",
    searchable: true,
    reloadsPreview: reloadsPreview)

proc languagePickerSetting*(
    languages: openArray[WorkspaceSettingOption];
    defaultLanguage = "";
    key = "language";
    label = "Language";
    reloadsPreview = true;
    placement = wspAuto;
    group = "";
    description = ""): WorkspaceSettingSpec =
  ## Standard language/locale picker rendered as a labeled searchable dropdown
  ## with the canonical globe icon.
  var opts = newSeq[WorkspaceSettingOption](languages.len)
  for i, l in languages:
    opts[i] = l
  let defVal =
    if defaultLanguage.len > 0: defaultLanguage
    elif opts.len > 0: opts[0].value
    else: ""
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: defVal,
    options: opts,
    controlKind: wskDropdown,
    placement: placement,
    group: group,
    description: description,
    icon: "globe",
    searchable: true,
    reloadsPreview: reloadsPreview)

proc segmentedToggleSetting*(
    key, label: string;
    options: openArray[WorkspaceSettingOption];
    defaultValue = "";
    reloadsPreview = false;
    visibleWhenKey = "";
    visibleWhenValue = "";
    placement = wspAuto;
    group = "";
    description = ""): WorkspaceSettingSpec =
  ## Standard compact labeled segmented toggle (ideal for 2-choice visual or
  ## layout modes).
  var opts = newSeq[WorkspaceSettingOption](options.len)
  for i, o in options:
    opts[i] = o
  let defVal =
    if defaultValue.len > 0: defaultValue
    elif opts.len > 0: opts[0].value
    else: ""
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: defVal,
    options: opts,
    controlKind: wskSegmented,
    placement: placement,
    group: group,
    description: description,
    reloadsPreview: reloadsPreview,
    visibleWhenKey: visibleWhenKey,
    visibleWhenValue: visibleWhenValue)

proc searchableDropdownSetting*(
    key, label: string;
    options: openArray[WorkspaceSettingOption];
    defaultValue = "";
    icon = "";
    reloadsPreview = false;
    visibleWhenKey = "";
    visibleWhenValue = "";
    placement = wspAuto;
    group = "";
    description = ""): WorkspaceSettingSpec =
  ## Standard labeled dropdown picker with live search filter (canonical choice
  ## whenever there are more than 2 options).
  var opts = newSeq[WorkspaceSettingOption](options.len)
  for i, o in options:
    opts[i] = o
  let defVal =
    if defaultValue.len > 0: defaultValue
    elif opts.len > 0: opts[0].value
    else: ""
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: defVal,
    options: opts,
    controlKind: wskDropdown,
    placement: placement,
    group: group,
    description: description,
    icon: icon,
    searchable: true,
    reloadsPreview: reloadsPreview,
    visibleWhenKey: visibleWhenKey,
    visibleWhenValue: visibleWhenValue)

proc customWorkspaceSetting*(
    key, label: string;
    defaultValue: string;
    mount: WorkspaceCustomControlMount;
    reloadsPreview = false;
    visibleWhenKey = "";
    visibleWhenValue = "";
    placement = wspAuto;
    group = "";
    description = ""): WorkspaceSettingSpec =
  ## Escape hatch for project-specific custom controls (works both in the
  ## central top bar and inside the organized Settings Menu or story bar).
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: defaultValue,
    controlKind: wskCustom,
    placement: placement,
    group: group,
    description: description,
    reloadsPreview: reloadsPreview,
    visibleWhenKey: visibleWhenKey,
    visibleWhenValue: visibleWhenValue,
    customControlMount: mount)

proc workspaceSettingsMenuGroup*(
    group: string;
    items: openArray[WorkspaceSettingSpec]): seq[WorkspaceSettingSpec] =
  ## Declarative builder for organizing global settings into hierarchical menu
  ## sections without crowding the top bar. Nestable: wrapping a subgroup
  ## (`"Diff"`) inside a parent group (`"Editor"`) produces `"Editor / Diff"`
  ## and automatically routes every child setting into the Settings Menu
  ## (`placement = wspMenu`).
  let prefix = group.strip()
  result = newSeqOfCap[WorkspaceSettingSpec](items.len)
  for raw in items:
    var item = raw
    item.placement = wspMenu
    let existing = item.group.strip()
    if prefix.len > 0:
      item.group =
        if existing.len > 0: prefix & " / " & existing
        else: prefix
    result.add item

proc partitionWorkspaceSettings*(
    specs: seq[WorkspaceSettingSpec];
    maxAutoTopBar = 2): tuple[topBar, menu: seq[WorkspaceSettingSpec]] =
  ## Split workspace settings into compact top-bar controls vs the organized
  ## Settings Menu popover:
  ##   - `wspTopBar`: always in top bar
  ##   - `wspMenu`: always in Settings Menu
  ##   - `wspAuto`: placed in top bar ONLY when ungrouped (`group.len == 0`)
  ##     and fewer than `maxAutoTopBar` top-bar controls have been placed;
  ##     grouped or overflow settings automatically route into the Settings Menu.
  var autoPlaced = 0
  for sp in specs:
    case sp.placement
    of wspTopBar:
      result.topBar.add sp
    of wspMenu:
      result.menu.add sp
    of wspAuto:
      if sp.group.strip().len == 0 and autoPlaced < maxAutoTopBar:
        result.topBar.add sp
        inc autoPlaced
      else:
        result.menu.add sp

proc groupMenuSettings*(
    menuSpecs: seq[WorkspaceSettingSpec]): seq[WorkspaceSettingMenuSection] =
  ## Organize menu-routed settings into ordered hierarchical sections based on
  ## `" / "`-delimited `group` paths (empty `group` maps to `"General"`).
  var idxByPath = initTable[string, int]()
  for sp in menuSpecs:
    let rawPath = sp.group.strip()
    var parts: seq[string] = @[]
    if rawPath.len == 0:
      parts.add "General"
    else:
      for seg in rawPath.split('/'):
        let clean = seg.strip()
        if clean.len > 0:
          parts.add clean
      if parts.len == 0:
        parts.add "General"

    # Ensure every ancestor section exists in declaration order before adding
    # leaf items so deeply nested menus (`"Editor / Diff / Inline"`) render
    # with clean parent headers even if the parent has no direct items.
    var accum = ""
    for depthIdx, seg in parts:
      let parent = accum
      accum = if accum.len == 0: seg else: accum & " / " & seg
      if accum notin idxByPath:
        idxByPath[accum] = result.len
        result.add WorkspaceSettingMenuSection(
          groupPath: accum,
          parentPath: parent,
          displayTitle: seg,
          depth: depthIdx,
          items: @[])
    let leafIdx = idxByPath[accum]
    result[leafIdx].items.add sp

# ---------------------------------------------------------------------------
# Hierarchical story folders & multi-placement taxonomies
# ---------------------------------------------------------------------------

type
  StoryFolderPlacement* = tuple[item: StoryItem, itemIndex: int]

  StoryFolderNode* = ref object
    ## One collapsible folder node inside a sidebar `StoryGroup`.
    ## Supports arbitrary nesting depth (`"By Feature / Omniscience / Modes"`)
    ## and placing the same canonical `StoryItem` under multiple taxonomy paths.
    name*: string
    path*: string
    depth*: int
    children*: seq[StoryFolderNode]
    items*: seq[StoryFolderPlacement]

proc withFolderPaths*(item: StoryItem; paths: openArray[string]): StoryItem =
  ## Return a copy of `item` placed in every listed folder/taxonomy path.
  result = item
  for p in paths:
    let clean = p.strip()
    if clean notin result.folderPaths:
      result.folderPaths.add clean

proc addFolderPath*(item: var StoryItem; path: string) =
  ## Append one folder/taxonomy path to `item` (deduplicated).
  let clean = path.strip()
  if clean notin item.folderPaths:
    item.folderPaths.add clean

proc findOrAddChildFolder(list: var seq[StoryFolderNode];
                          seg, fullPath: string;
                          depth: int): StoryFolderNode =
  for existing in list:
    if existing.name == seg:
      return existing
  let node = StoryFolderNode(
    name: seg,
    path: fullPath,
    depth: depth,
    children: @[],
    items: @[])
  list.add node
  node

proc buildStoryFolderTree*(
    group: StoryGroup): tuple[rootItems: seq[StoryFolderPlacement],
                              folders: seq[StoryFolderNode]] =
  ## Build the sidebar folder hierarchy for `group`:
  ##   - Items with empty `folderPaths` go directly into `rootItems` (flat).
  ##   - Items with one or more `folderPaths` are placed at EVERY declared path
  ##     (supporting multi-axis taxonomies such as Feature + Editor Backend);
  ##     an empty string `""` in `folderPaths` also keeps a placement at root.
  for idx, item in group.items:
    if item.folderPaths.len == 0:
      result.rootItems.add((item, idx))
      continue
    for rawPath in item.folderPaths:
      var parts: seq[string] = @[]
      for seg in rawPath.split('/'):
        let clean = seg.strip()
        if clean.len > 0:
          parts.add clean
      if parts.len == 0:
        result.rootItems.add((item, idx))
        continue
      var curNode: StoryFolderNode = nil
      var accum = ""
      for d, seg in parts:
        accum = if accum.len == 0: seg else: accum & " / " & seg
        if curNode.isNil:
          curNode = findOrAddChildFolder(result.folders, seg, accum, d)
        else:
          curNode = findOrAddChildFolder(curNode.children, seg, accum, d)
      curNode.items.add((item, idx))

proc folderMatchesSearch*(folder: StoryFolderNode;
                          groupName, query: string): bool =
  ## True when `folder` (or any descendant folder/story inside it) matches
  ## `query`. Used both to filter visible folders and to auto-expand matching
  ## folders while searching.
  let q = query.strip().toLowerAscii()
  if q.len == 0:
    return true
  if q in groupName.toLowerAscii() or q in folder.path.toLowerAscii():
    return true
  for entry in folder.items:
    if q in entry.item.name.toLowerAscii():
      return true
    for fp in entry.item.folderPaths:
      if q in fp.toLowerAscii():
        return true
  for child in folder.children:
    if folderMatchesSearch(child, groupName, q):
      return true
  false

proc folderStoryCount*(folder: StoryFolderNode): int =
  result = folder.items.len
  for child in folder.children:
    result += folderStoryCount(child)

