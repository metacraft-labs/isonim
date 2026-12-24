## The page `tests/test_editor_settings_controls_gui.mjs` loads into a real
## browser: the workspace settings cluster alone, mounted with the editor's
## own DOM renderer over a real editor model. The project declares one dropdown in
## the top bar and a settings menu long enough to show its filter field.
##
## `window.__settingsPage` reads a setting's value and disposes the view. No
## part of the controls, the renderer or the browser is replaced.

import std/[dom, sequtils]
import isonim/core/[owner, signals]
import isonim/editor
import isonim/editor/views/settings_controls
import isonim/editor/dom_renderer

proc languageOptions(): seq[WorkspaceSettingOption] =
  @[WorkspaceSettingOption(value: "en", label: "English"),
    WorkspaceSettingOption(value: "bg", label: "Bulgarian"),
    WorkspaceSettingOption(value: "de", label: "German")]

let vm = createEditorVM(newEditorWorkspace(
  title = "Settings controls",
  storyGroups = @[],
  id = "settings-controls-page",
  workspaceSettings = concat(
    @[searchableDropdownSetting("language", "Language", languageOptions(),
      defaultValue = "en", placement = wspTopBar)],
    workspaceSettingsMenuGroup("Appearance", [
      searchableDropdownSetting("menuLanguage", "Menu language",
        languageOptions(), defaultValue = "en"),
      searchableDropdownSetting("second", "Second", languageOptions(),
        defaultValue = "en"),
      searchableDropdownSetting("third", "Third", languageOptions(),
        defaultValue = "en"),
      searchableDropdownSetting("fourth", "Fourth", languageOptions(),
        defaultValue = "en")]))))

var disposeView: proc()
createRoot proc(dispose: proc()) =
  disposeView = dispose
  let renderer = DomRenderer()
  let cluster = renderWorkspaceSettingsCluster[DomRenderer, Element](renderer, vm)
  document.getElementById("app").appendChild(cluster)

proc settingValue(key: cstring): cstring = vm.workspaceSetting($key).cstring
proc disposeControls() = disposeView()
{.emit: ["window.__settingsPage = {value: ", settingValue, ", dispose: ",
  disposeControls, "};"].}
