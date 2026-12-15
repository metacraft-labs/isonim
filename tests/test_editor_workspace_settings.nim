import std/[tables, unittest]
import isonim/core/[owner, signals]
import isonim/editor

suite "IsoNim Editor workspace-wide settings & standard top-bar controls":
  test "standard constructors fill canonical icons, control kinds, and defaults":
    let th = lightDarkThemeSetting(defaultTheme = "light")
    check th.key == "theme"
    check th.controlKind == wskIconToggle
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

    let seg = segmentedToggleSetting("ifCondStyle", "If", [
      WorkspaceSettingOption(value: "background", label: "Background"),
      WorkspaceSettingOption(value: "underline", label: "Underline"),
    ], defaultValue = "background", reloadsPreview = false)
    check seg.controlKind == wskSegmented
    check not seg.reloadsPreview

    let custom = customWorkspaceSetting("custom", "Custom", "x",
      proc(h: WorkspaceCustomControlHost; g: proc(): string; s: proc(v: string)) = discard)
    check custom.controlKind == wskCustom
    check custom.customControlMount != nil

  test "setWorkspaceSetting updates state, notifies hook, and respects reloadsPreview":
    createRoot proc(dispose: proc()) =
      defer: dispose()
      var observed: seq[tuple[k, v: string]] = @[]
      let ws = newEditorWorkspace(
        title = "Test Project",
        storyGroups = @[],
        id = "ws-settings-test",
        workspaceSettings = @[
          lightDarkThemeSetting(defaultTheme = "dark"),
          segmentedToggleSetting("ifCondStyle", "If", [
            WorkspaceSettingOption(value: "background", label: "Background"),
            WorkspaceSettingOption(value: "underline", label: "Underline"),
          ], defaultValue = "background", reloadsPreview = false),
        ],
        onWorkspaceSettingChanged = proc(k, v: string) =
          observed.add((k, v)))
      let vm = createEditorVM(ws)
      check vm.workspaceSetting("theme") == "dark"
      check vm.workspaceSetting("ifCondStyle") == "background"
      let gen0 = vm.preview.sourceGeneration.value

      # CSS-only setting does NOT bump sourceGeneration
      vm.setWorkspaceSetting("ifCondStyle", "underline")
      check vm.workspaceSetting("ifCondStyle") == "underline"
      check vm.preview.sourceGeneration.value == gen0
      check observed[^1] == ("ifCondStyle", "underline")

      # Theme setting DOES bump sourceGeneration so every story reloads
      vm.setWorkspaceSetting("theme", "light")
      check vm.workspaceSetting("theme") == "light"
      check vm.preview.sourceGeneration.value == gen0 + 1
      check observed[^1] == ("theme", "light")
