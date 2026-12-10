## Tests for the cross-platform theming system.

import unittest
import isonim/theming/theme

# Runs first, before any suite below calls `setTheme` or `setDarkMode`.
suite "Theme - Initial state":
  test "a program starts in native mode, light":
    # The module defaults to platform-native styling (no theme override)
    # and light mode until the app picks a theme.
    check activeTheme.mode == tmNative
    check activeTheme.name == "native"
    check not isDarkMode
    check themeColor("primary") == ""
    check themeSpacing("md") == -1
    check themeRadius("md") == -1

suite "Theme - Native mode":
  setup:
    setTheme(nativeTheme())
    setDarkMode(false)

  test "nativeTheme returns tmNative mode":
    check activeTheme.mode == tmNative

  test "themeColor returns empty string in native mode":
    check themeColor("primary") == ""
    check themeColor("background") == ""

  test "themeSpacing returns -1 in native mode":
    check themeSpacing("md") == -1

  test "themeRadius returns -1 in native mode":
    check themeRadius("lg") == -1

suite "Theme - Branded mode (isoTheme)":
  setup:
    setTheme(isoTheme())
    setDarkMode(false)

  test "themeColor primary returns light color":
    check themeColor("primary") == "#6366F1"

  test "themeColor secondary returns light color":
    check themeColor("secondary") == "#8B5CF6"

  test "themeColor background returns light color":
    check themeColor("background") == "#F8FAFC"

  test "themeColor unknown returns empty string":
    check themeColor("nonexistent") == ""

  test "spacing lookup md":
    check themeSpacing("md") == 16

  test "spacing lookup xs":
    check themeSpacing("xs") == 4

  test "spacing lookup xxl":
    check themeSpacing("xxl") == 48

  test "spacing unknown returns -1":
    check themeSpacing("nonexistent") == -1

  test "radius lookup lg":
    check themeRadius("lg") == 12

  test "radius lookup full":
    check themeRadius("full") == 9999

  test "radius unknown returns -1":
    check themeRadius("nonexistent") == -1

  test "typography body":
    let body = themeTypography("body")
    check body.size == 17
    check body.weight == "normal"

  test "typography headline":
    let hl = themeTypography("headline")
    check hl.size == 22
    check hl.weight == "semibold"

  test "typography large-title alias":
    let lt = themeTypography("large-title")
    check lt.size == 34

suite "Theme - Dark mode":
  setup:
    setTheme(isoTheme())
    setDarkMode(true)

  teardown:
    setDarkMode(false)

  test "dark mode primary returns dark color":
    check themeColor("primary") == "#818CF8"

  test "dark mode background returns dark color":
    check themeColor("background") == "#0F172A"

  test "dark mode on-primary":
    check themeColor("on-primary") == "#FFFFFF"

  test "resolveColor picks dark":
    let token = color("#AAAAAA", "#BBBBBB")
    check resolveColor(token) == "#BBBBBB"

suite "Theme - Warm theme":
  setup:
    setTheme(warmTheme())
    setDarkMode(false)

  test "warmTheme has different primary than isoTheme":
    check themeColor("primary") == "#F59E0B"
    check themeColor("primary") != "#6366F1"

  test "warmTheme accent":
    check themeColor("accent") == "#10B981"

suite "Theme - Reset to native":
  test "reset to native clears overrides":
    setTheme(isoTheme())
    setDarkMode(false)
    check themeColor("primary") == "#6366F1"
    setTheme(nativeTheme())
    check themeColor("primary") == ""
    check themeSpacing("md") == -1
    check themeRadius("lg") == -1

suite "Theme - Color token helper":
  test "color with single hex uses same for light and dark":
    let c = color("#FF0000")
    check c.light == "#FF0000"
    check c.dark == "#FF0000"

  test "color with two hex values":
    let c = color("#AAAAAA", "#BBBBBB")
    check c.light == "#AAAAAA"
    check c.dark == "#BBBBBB"

# ---------------------------------------------------------------------------
# Every lookup name, against a theme whose tokens are all distinct, so a
# lookup that reads the wrong token (or none) shows.
# ---------------------------------------------------------------------------

const colorNames = [
  # (lookup name, light, dark); every value is distinct.
  ("primary", "#000001", "#100001"),
  ("secondary", "#000002", "#100002"),
  ("accent", "#000003", "#100003"),
  ("background", "#000004", "#100004"),
  ("surface", "#000005", "#100005"),
  ("error", "#000006", "#100006"),
  ("on-primary", "#000007", "#100007"),
  ("on-secondary", "#000008", "#100008"),
  ("on-background", "#000009", "#100009"),
  ("on-surface", "#00000A", "#10000A"),
  ("on-error", "#00000B", "#10000B"),
  ("border", "#00000C", "#10000C"),
  ("text-primary", "#00000D", "#10000D"),
  ("text-secondary", "#00000E", "#10000E"),
  ("text-disabled", "#00000F", "#10000F"),
]

proc distinctTheme(mode: ThemeMode): Theme =
  proc c(i: int): ColorToken = color(colorNames[i][1], colorNames[i][2])
  Theme(
    name: "distinct", mode: mode,
    primary: c(0), secondary: c(1), accent: c(2), background: c(3),
    surface: c(4), error: c(5), onPrimary: c(6), onSecondary: c(7),
    onBackground: c(8), onSurface: c(9), onError: c(10), border: c(11),
    textPrimary: c(12), textSecondary: c(13), textDisabled: c(14),
    spacing: SpacingScale(xs: 1, sm: 2, md: 3, lg: 5, xl: 7, xxl: 11),
    radii: BorderRadii(none: 0.5, sm: 1.5, md: 2.5, lg: 3.5, xl: 4.5,
                       full: 5.5),
    typography: Typography(
      largeTitle: TypographyStyle(size: 41, weight: "w-largeTitle"),
      title: TypographyStyle(size: 42, weight: "w-title"),
      headline: TypographyStyle(size: 43, weight: "w-headline"),
      body: TypographyStyle(size: 44, weight: "w-body"),
      callout: TypographyStyle(size: 45, weight: "w-callout"),
      caption: TypographyStyle(size: 46, weight: "w-caption"),
      footnote: TypographyStyle(size: 47, weight: "w-footnote"),
    ),
  )

const spacingNames = [("xs", 1.0), ("sm", 2.0), ("md", 3.0), ("lg", 5.0),
                      ("xl", 7.0), ("xxl", 11.0)]
const radiusNames = [("none", 0.5), ("sm", 1.5), ("md", 2.5), ("lg", 3.5),
                     ("xl", 4.5), ("full", 5.5)]

# Branded and adaptive themes both carry tokens; only native mode defers to
# the platform (and so answers "" / -1).
for mode in [tmBranded, tmAdaptive]:
  suite "Theme - every lookup name (" & $mode & ")":
    setup:
      setTheme(distinctTheme(mode))
      setDarkMode(false)

    teardown:
      setDarkMode(false)

    test "every semantic color name reads its own token, light and dark":
      for (name, light, dark) in colorNames:
        setDarkMode(false)
        check themeColor(name) == light
        setDarkMode(true)
        check themeColor(name) == dark

    test "every spacing name reads its own step":
      for (name, value) in spacingNames:
        check themeSpacing(name) == value

    test "every radius name reads its own step":
      for (name, value) in radiusNames:
        check themeRadius(name) == value

    test "every typography name reads its own style":
      check themeTypography("large-title").weight == "w-largeTitle"
      check themeTypography("largeTitle").weight == "w-largeTitle"
      check themeTypography("title").weight == "w-title"
      check themeTypography("headline").weight == "w-headline"
      check themeTypography("body").weight == "w-body"
      check themeTypography("callout").weight == "w-callout"
      check themeTypography("caption").weight == "w-caption"
      check themeTypography("footnote").weight == "w-footnote"
      check themeTypography("footnote").size == 47

    test "an unknown typography name falls back to body":
      check themeTypography("nonexistent").weight == "w-body"

suite "Theme - Default scales":
  test "defaultSpacing is the 4/8/16/24/32/48 scale":
    let s = defaultSpacing()
    check s.xs == 4
    check s.sm == 8
    check s.md == 16
    check s.lg == 24
    check s.xl == 32
    check s.xxl == 48

  test "defaultRadii is the 0/4/8/12/16/pill scale":
    let r = defaultRadii()
    check r.none == 0
    check r.sm == 4
    check r.md == 8
    check r.lg == 12
    check r.xl == 16
    check r.full == 9999

  test "defaultTypography sizes and weights":
    let t = defaultTypography()
    check (t.largeTitle.size, t.largeTitle.weight) == (34.0, "bold")
    check (t.title.size, t.title.weight) == (28.0, "bold")
    check (t.headline.size, t.headline.weight) == (22.0, "semibold")
    check (t.body.size, t.body.weight) == (17.0, "normal")
    check (t.callout.size, t.callout.weight) == (16.0, "normal")
    check (t.caption.size, t.caption.weight) == (12.0, "normal")
    check (t.footnote.size, t.footnote.weight) == (13.0, "normal")

  test "the built-in themes use the default scales":
    for th in [isoTheme(), warmTheme()]:
      check th.spacing == defaultSpacing()
      check th.radii == defaultRadii()
      check th.typography == defaultTypography()

proc palette(th: Theme): seq[(string, string, string)] =
  ## (name, light, dark) for every semantic color, read through
  ## `themeColor` in both modes.
  setTheme(th)
  for (name, _, _) in colorNames:
    setDarkMode(false)
    let light = themeColor(name)
    setDarkMode(true)
    result.add((name, light, themeColor(name)))
  setDarkMode(false)

suite "Theme - Built-in themes":
  test "isoTheme is the branded 'iso' theme":
    check isoTheme().name == "iso"
    check isoTheme().mode == tmBranded

  test "warmTheme is the branded 'warm' theme":
    check warmTheme().name == "warm"
    check warmTheme().mode == tmBranded

  test "isoTheme palette, light and dark":
    check palette(isoTheme()) == @[
      ("primary", "#6366F1", "#818CF8"),
      ("secondary", "#8B5CF6", "#A78BFA"),
      ("accent", "#06B6D4", "#22D3EE"),
      ("background", "#F8FAFC", "#0F172A"),
      ("surface", "#FFFFFF", "#1E293B"),
      ("error", "#EF4444", "#F87171"),
      ("on-primary", "#FFFFFF", "#FFFFFF"),
      ("on-secondary", "#FFFFFF", "#FFFFFF"),
      ("on-background", "#0F172A", "#F8FAFC"),
      ("on-surface", "#1E293B", "#F1F5F9"),
      ("on-error", "#FFFFFF", "#FFFFFF"),
      ("border", "#E2E8F0", "#334155"),
      ("text-primary", "#0F172A", "#F8FAFC"),
      ("text-secondary", "#64748B", "#94A3B8"),
      ("text-disabled", "#CBD5E1", "#475569"),
    ]

  test "warmTheme palette, light and dark":
    check palette(warmTheme()) == @[
      ("primary", "#F59E0B", "#FBBF24"),
      ("secondary", "#EF4444", "#F87171"),
      ("accent", "#10B981", "#34D399"),
      ("background", "#FFFBEB", "#1C1917"),
      ("surface", "#FFFFFF", "#292524"),
      ("error", "#DC2626", "#F87171"),
      ("on-primary", "#FFFFFF", "#000000"),
      ("on-secondary", "#FFFFFF", "#FFFFFF"),
      ("on-background", "#1C1917", "#FAFAF9"),
      ("on-surface", "#292524", "#F5F5F4"),
      ("on-error", "#FFFFFF", "#FFFFFF"),
      ("border", "#FDE68A", "#44403C"),
      ("text-primary", "#1C1917", "#FAFAF9"),
      ("text-secondary", "#78716C", "#A8A29E"),
      ("text-disabled", "#D6D3D1", "#57534E"),
    ]
