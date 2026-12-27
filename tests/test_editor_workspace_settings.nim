import std/[sequtils, tables, unittest]
import isonim/core/[owner, signals]
import isonim/testing/mock_dom
import isonim/editor
import isonim/editor/views/[shell, settings_controls, component_detail, page_preview]

proc findAttr(node: MockNode; attr, val: string): MockNode =
  if node.isNil: return nil
  if node.attributes.getOrDefault(attr, "") == val:
    return node
  for ch in node.children:
    let found = findAttr(ch, attr, val)
    if not found.isNil: return found
  nil

suite "IsoNim Editor workspace-wide & story-scoped settings":
  test "standard constructors fill canonical icons, control kinds, placement, and defaults":
    let th = lightDarkThemeSetting(defaultTheme = "light")
    check th.key == "theme"
    check th.controlKind == wskIconToggle
    check th.placement == wspTopBar
    check th.defaultValue == "light"
    check th.reloadsPreview
    check th.options.len == 2
    check th.options[0].icon == "moon"
    check th.options[1].icon == "sun"

    let multi = multiThemeSetting([
      WorkspaceSettingOption(value: "dark", label: "Dark"),
      WorkspaceSettingOption(value: "light", label: "Light"),
      WorkspaceSettingOption(value: "nord", label: "Nord"),
    ])
    check multi.controlKind == wskDropdown
    check multi.icon == "palette"
    check multi.searchable

    let lang = languagePickerSetting([
      WorkspaceSettingOption(value: "en", label: "English"),
      WorkspaceSettingOption(value: "bg", label: "Bulgarian"),
    ], defaultLanguage = "bg")
    check lang.controlKind == wskDropdown
    check lang.icon == "globe"
    check lang.searchable
    check lang.defaultValue == "bg"

    let seg = segmentedToggleSetting("density", "Density", [
      WorkspaceSettingOption(value: "compact", label: "Compact"),
      WorkspaceSettingOption(value: "comfortable", label: "Comfortable"),
    ], defaultValue = "compact", reloadsPreview = false)
    check seg.controlKind == wskSegmented
    check not seg.reloadsPreview

    let custom = customWorkspaceSetting("custom", "Custom", "x",
      proc(h: WorkspaceCustomControlHost; g: proc(): string; s: proc(v: string)) = discard)
    check custom.controlKind == wskCustom
    check custom.customControlMount != nil

  test "workspaceSettingsMenuGroup composes nested hierarchical menus and partitionWorkspaceSettings prevents top-bar crowding":
    let specs = concat(
      @[
        lightDarkThemeSetting(defaultTheme = "dark"),
        languagePickerSetting([
          WorkspaceSettingOption(value: "en", label: "English"),
          WorkspaceSettingOption(value: "bg", label: "Bulgarian"),
        ], defaultLanguage = "en"),
        # 3rd ungrouped auto setting overflows cleanly into the Settings Menu
        segmentedToggleSetting("rtl", "Direction", [
          WorkspaceSettingOption(value: "ltr", label: "LTR"),
          WorkspaceSettingOption(value: "rtl", label: "RTL"),
        ], defaultValue = "ltr"),
        segmentedToggleSetting("motion", "Motion", [
          WorkspaceSettingOption(value: "full", label: "Full"),
          WorkspaceSettingOption(value: "reduced", label: "Reduced"),
        ], defaultValue = "full"),
      ],
      workspaceSettingsMenuGroup("Appearance", [
        segmentedToggleSetting("density", "Density", [
          WorkspaceSettingOption(value: "compact", label: "Compact"),
          WorkspaceSettingOption(value: "cozy", label: "Cozy"),
        ], defaultValue = "compact", description = "Vertical rhythm across panels"),
      ]),
      workspaceSettingsMenuGroup("Editor", concat(
        workspaceSettingsMenuGroup("Diff", [
          segmentedToggleSetting("diffWrap", "Wrap Lines", [
            WorkspaceSettingOption(value: "off", label: "Off"),
            WorkspaceSettingOption(value: "on", label: "On"),
          ], defaultValue = "off"),
        ]),
        workspaceSettingsMenuGroup("Formatting", [
          searchableDropdownSetting("tabSize", "Tab Size", [
            WorkspaceSettingOption(value: "2", label: "2 spaces"),
            WorkspaceSettingOption(value: "4", label: "4 spaces"),
            WorkspaceSettingOption(value: "8", label: "8 spaces"),
          ], defaultValue = "2"),
        ]),
      )),
    )

    let parts = partitionWorkspaceSettings(specs, maxAutoTopBar = 2)
    # Theme (`wspTopBar`) + Language (auto #1) + Direction (auto #2) stay in top bar;
    # Motion (auto #3 overflow) + Appearance + Editor/Diff + Editor/Formatting route to menu.
    check parts.topBar.len == 3
    check parts.topBar[0].key == "theme"
    check parts.topBar[1].key == "language"
    check parts.topBar[2].key == "rtl"
    check parts.menu.len == 4

    let sections = groupMenuSettings(parts.menu)
    # General (motion), Appearance (density), Editor (ancestor header),
    # Editor / Diff (diffWrap), Editor / Formatting (tabSize)
    check sections.len == 5
    check sections[0].groupPath == "General" and sections[0].depth == 0
    check sections[0].items.len == 1 and sections[0].items[0].key == "motion"
    check sections[1].groupPath == "Appearance" and sections[1].depth == 0
    check sections[1].items.len == 1 and sections[1].items[0].key == "density"
    check sections[2].groupPath == "Editor" and sections[2].depth == 0
    check sections[2].items.len == 0
    check sections[3].groupPath == "Editor / Diff" and sections[3].depth == 1
    check sections[3].displayTitle == "Diff"
    check sections[3].items.len == 1 and sections[3].items[0].key == "diffWrap"
    check sections[4].groupPath == "Editor / Formatting" and sections[4].depth == 1
    check sections[4].displayTitle == "Formatting"
    check sections[4].items.len == 1 and sections[4].items[0].key == "tabSize"

  test "setWorkspaceSetting & resetWorkspaceSettings update state, notify hook, and respect reloadsPreview":
    createRoot proc(dispose: proc()) =
      defer: dispose()
      var observed: seq[tuple[k, v: string]] = @[]
      let ws = newEditorWorkspace(
        title = "Test Project",
        storyGroups = @[],
        id = "ws-settings-test",
        workspaceSettings = concat(
          @[lightDarkThemeSetting(defaultTheme = "dark")],
          workspaceSettingsMenuGroup("Appearance", [
            segmentedToggleSetting("density", "Density", [
              WorkspaceSettingOption(value: "compact", label: "Compact"),
              WorkspaceSettingOption(value: "cozy", label: "Cozy"),
            ], defaultValue = "compact", reloadsPreview = false),
          ])),
        onWorkspaceSettingChanged = proc(k, v: string) =
          observed.add((k, v)))
      let vm = createEditorVM(ws)
      check vm.workspaceSetting("theme") == "dark"
      check vm.workspaceSetting("density") == "compact"
      let gen0 = vm.preview.sourceGeneration.value

      # CSS-only menu setting does NOT bump sourceGeneration
      vm.setWorkspaceSetting("density", "cozy")
      check vm.workspaceSetting("density") == "cozy"
      check vm.preview.sourceGeneration.value == gen0
      check observed[^1] == ("density", "cozy")

      # Resetting only menu keys restores density without touching theme
      vm.setWorkspaceSetting("theme", "light")
      check vm.preview.sourceGeneration.value == gen0 + 1
      vm.resetWorkspaceSettings(@["density"])
      check vm.workspaceSetting("density") == "compact"
      check vm.workspaceSetting("theme") == "light"
      check vm.preview.sourceGeneration.value == gen0 + 1

  test "story-scoped settings live only on relevant stories and isolate per story":
    createRoot proc(dispose: proc()) =
      defer: dispose()
      var storyEvents: seq[tuple[storyName, key, val: string]] = @[]
      let ifSettings = @[
        segmentedToggleSetting("ifCondStyle", "If Highlight", [
          WorkspaceSettingOption(value: "background", label: "Background"),
          WorkspaceSettingOption(value: "underline", label: "Underline"),
        ], defaultValue = "background", reloadsPreview = false),
        searchableDropdownSetting("ifCondThickness", "Border", [
          WorkspaceSettingOption(value: "1", label: "1px"),
          WorkspaceSettingOption(value: "2", label: "2px"),
          WorkspaceSettingOption(value: "3", label: "3px"),
        ], defaultValue = "2", reloadsPreview = false,
           visibleWhenKey = "ifCondStyle", visibleWhenValue = "underline"),
      ]
      let groups = @[
        StoryGroup(
          name: "Panels",
          kind: skComponent,
          items: @[
            StoryItem(name: "Build Panel", kind: skComponent, group: "Panels"),
            StoryItem(name: "Omniscience: If Expressions (Monaco)", kind: skComponent,
                      group: "Panels", settings: ifSettings),
            StoryItem(name: "Omniscience: If Expressions (SharedEditor)", kind: skComponent,
                      group: "Panels", settings: ifSettings),
          ])
      ]
      let ws = newEditorWorkspace(
        title = "Story Settings Test",
        storyGroups = groups,
        id = "story-settings-test",
        workspaceSettings = @[lightDarkThemeSetting(defaultTheme = "dark")],
        onStorySettingChanged = proc(story: StoryRef; key, val: string) =
          storyEvents.add((story.name, key, val)))
      let vm = createEditorVM(ws)

      let buildStory = StoryRef(group: "Panels", name: "Build Panel", kind: skComponent, index: 0)
      let monacoIf = StoryRef(group: "Panels", name: "Omniscience: If Expressions (Monaco)", kind: skComponent, index: 1)
      let sharedIf = StoryRef(group: "Panels", name: "Omniscience: If Expressions (SharedEditor)", kind: skComponent, index: 2)

      # Unrelated story has NO story settings
      discard vm.selectStory(buildStory)
      check vm.activeStorySettingSpecs().len == 0

      # Relevant story exposes its settings with declared defaults
      discard vm.selectStory(monacoIf)
      check vm.activeStorySettingSpecs().len == 2
      check vm.storySetting(monacoIf, "ifCondStyle") == "background"
      check vm.storySetting(monacoIf, "ifCondThickness") == "2"

      # Changing setting on Monaco If story does NOT leak to SharedEditor If story
      vm.setStorySetting(monacoIf, "ifCondStyle", "underline")
      vm.setStorySetting(monacoIf, "ifCondThickness", "3")
      check vm.storySetting(monacoIf, "ifCondStyle") == "underline"
      check vm.storySetting(monacoIf, "ifCondThickness") == "3"
      check vm.storySetting(sharedIf, "ifCondStyle") == "background"
      check vm.storySetting(sharedIf, "ifCondThickness") == "2"
      check storyEvents.len == 2
      check storyEvents[0] == ("Omniscience: If Expressions (Monaco)", "ifCondStyle", "underline")

      # Resetting story settings restores defaults cleanly
      vm.resetStorySettings(monacoIf)
      check vm.storySetting(monacoIf, "ifCondStyle") == "background"
      check vm.storySetting(monacoIf, "ifCondThickness") == "2"

  test "headless MockRenderer renders organized Settings Menu and conditional Story Settings bar":
    createRoot proc(dispose: proc()) =
      defer: dispose()
      let ifSettings = @[
        segmentedToggleSetting("ifCondStyle", "If Highlight", [
          WorkspaceSettingOption(value: "background", label: "Background"),
          WorkspaceSettingOption(value: "underline", label: "Underline"),
        ], defaultValue = "background", reloadsPreview = false),
      ]
      let groups = @[
        StoryGroup(
          name: "Panels",
          kind: skComponent,
          items: @[
            StoryItem(name: "Build Panel", kind: skComponent, group: "Panels"),
            StoryItem(name: "If Expressions", kind: skComponent,
                      group: "Panels", settings: ifSettings),
          ])
      ]
      let ws = newEditorWorkspace(
        title = "Menu + Story DOM Test",
        storyGroups = groups,
        id = "menu-story-dom-test",
        workspaceSettings = concat(
          @[lightDarkThemeSetting(defaultTheme = "dark")],
          workspaceSettingsMenuGroup("Editor",
            workspaceSettingsMenuGroup("Diff", [
              segmentedToggleSetting("diffWrap", "Wrap", [
                WorkspaceSettingOption(value: "off", label: "Off"),
                WorkspaceSettingOption(value: "on", label: "On"),
              ], defaultValue = "off"),
            ]))))
      let vm = createEditorVM(ws)
      let r = MockRenderer()
      let chrome = renderPreviewChromeBar[MockRenderer, MockNode](r, vm)
      check not findAttr(chrome, "data-workspace-setting", "theme").isNil
      check not findAttr(chrome, "data-workspace-settings-menu-trigger", "true").isNil
      check not findAttr(chrome, "data-settings-menu-group", "Editor / Diff").isNil

      let storyBar = renderStorySettingsBar[MockRenderer, MockNode](r, vm)
      discard vm.selectStory(StoryRef(group: "Panels", name: "Build Panel", kind: skComponent, index: 0))
      check storyBar.styles.getOrDefault("display", "") == "none"

      discard vm.selectStory(StoryRef(group: "Panels", name: "If Expressions", kind: skComponent, index: 1))
      check storyBar.styles.getOrDefault("display", "") == "flex"
      check not findAttr(storyBar, "data-story-setting", "ifCondStyle").isNil

      # Also verify component_detail and page_preview compile and mount cleanly
      discard renderComponentDetail[MockRenderer, MockNode](r, vm)
      discard renderPagePreview[MockRenderer, MockNode](r, vm)

  test "sidebar search auto-expands collapsed groups & nested taxonomy folders with multi-placement":
    createRoot proc(dispose: proc()) =
      defer: dispose()
      let omniMonaco = StoryItem(
        name: "Omniscience: If Expressions (Monaco)",
        kind: skComponent,
        group: "Panels"
      ).withFolderPaths([
        "Omniscience / If Expressions",
        "By Editor Backend / Monaco",
      ])
      let buildPanel = StoryItem(
        name: "Build Panel",
        kind: skComponent,
        group: "Panels")
      let groups = @[
        StoryGroup(
          name: "Panels",
          kind: skComponent,
          expanded: false, # Starts collapsed!
          items: @[buildPanel, omniMonaco])
      ]
      let tree = buildStoryFolderTree(groups[0])
      check tree.rootItems.len == 1
      check tree.rootItems[0].item.name == "Build Panel"
      check tree.folders.len == 2
      check tree.folders[0].name == "Omniscience"
      check tree.folders[0].children.len == 1
      check tree.folders[0].children[0].path == "Omniscience / If Expressions"
      check tree.folders[1].name == "By Editor Backend"
      check tree.folders[1].children[0].path == "By Editor Backend / Monaco"

      let ws = newEditorWorkspace(
        title = "Taxonomy Search Test",
        storyGroups = groups,
        id = "taxonomy-search-test")
      let vm = createEditorVM(ws)
      let r = MockRenderer()
      let sb = renderSidebar[MockRenderer, MockNode](r, vm)

      let omniFolder = findAttr(sb, "data-sidebar-folder", "Panels/Omniscience / If Expressions")
      let monacoFolder = findAttr(sb, "data-sidebar-folder", "Panels/By Editor Backend / Monaco")
      check not omniFolder.isNil
      check not monacoFolder.isNil
      # Initially collapsed (body child is display: none)
      check omniFolder.children[1].styles.getOrDefault("display", "") == "none"

      # Searching expands BOTH collapsed group AND matching nested folders!
      vm.sidebar.setSearch("If Expressions")
      check omniFolder.styles.getOrDefault("display", "") == "flex"
      check omniFolder.children[1].styles.getOrDefault("display", "") == "flex"
      check monacoFolder.children[1].styles.getOrDefault("display", "") == "flex"

      # Clearing search restores collapsed manual state cleanly
      vm.sidebar.setSearch("")
      check omniFolder.children[1].styles.getOrDefault("display", "") == "none"
