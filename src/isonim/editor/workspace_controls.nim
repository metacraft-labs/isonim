## Standard reusable workspace-wide top-bar controls for IsoNim Editor instances.
##
## Consuming projects can instantiate these ready-made specs by filling in the
## blanks, OR pass `customWorkspaceSetting(...)` (`wskCustom`) when a project
## needs a completely bespoke picker in the central top bar.

import ./types

proc lightDarkThemeSetting*(
    defaultTheme = "dark";
    darkValue = "dark";
    lightValue = "light";
    darkLabel = "Dark";
    lightLabel = "Light";
    key = "theme";
    label = "Theme";
    reloadsPreview = true): WorkspaceSettingSpec =
  ## Standard 2-mode Dark/Light theme toggle rendered with canonical Moon & Sun
  ## icons in the central top bar.
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: if defaultTheme.len > 0: defaultTheme else: darkValue,
    options: @[
      WorkspaceSettingOption(value: darkValue, label: darkLabel, icon: "moon"),
      WorkspaceSettingOption(value: lightValue, label: lightLabel, icon: "sun"),
    ],
    controlKind: wskIconToggle,
    reloadsPreview: reloadsPreview)

proc multiThemeSetting*(
    themes: openArray[WorkspaceSettingOption];
    defaultTheme = "";
    key = "theme";
    label = "Theme";
    reloadsPreview = true): WorkspaceSettingSpec =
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
    icon: "palette",
    searchable: true,
    reloadsPreview: reloadsPreview)

proc languagePickerSetting*(
    languages: openArray[WorkspaceSettingOption];
    defaultLanguage = "";
    key = "language";
    label = "Language";
    reloadsPreview = true): WorkspaceSettingSpec =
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
    icon: "globe",
    searchable: true,
    reloadsPreview: reloadsPreview)

proc segmentedToggleSetting*(
    key, label: string;
    options: openArray[WorkspaceSettingOption];
    defaultValue = "";
    reloadsPreview = false;
    visibleWhenKey = "";
    visibleWhenValue = ""): WorkspaceSettingSpec =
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
    visibleWhenValue = ""): WorkspaceSettingSpec =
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
    visibleWhenValue = ""): WorkspaceSettingSpec =
  ## Escape hatch for project-specific custom pickers in the central top bar.
  WorkspaceSettingSpec(
    key: key,
    label: label,
    defaultValue: defaultValue,
    controlKind: wskCustom,
    reloadsPreview: reloadsPreview,
    visibleWhenKey: visibleWhenKey,
    visibleWhenValue: visibleWhenValue,
    customControlMount: mount)
