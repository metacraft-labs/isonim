## Real DTCG resolution and full class/variable contract on C and JS. No doubles.
import std/[unittest, strutils]
import isonim/content/[highlight, highlight_theme]
import isonim/theming/dtcg
import ./fixtures/highlight_theme_fixture

suite "code theme tokens":
  test "every token and line class uses a resolved color in both schemes":
    let css = fixtureCss()
    for kind in tkKeyword .. tkMeta:
      check css.contains("." & tokenClass(kind) & " { color: var(--code-")
    for style in CodeStyle:
      check css.contains("--code-" & $style & ": " & fixtureTokens().resolve("light." & $style) & ";")
      check css.count("--code-" & $style & ": " & fixtureTokens().resolve("dark." & $style) & ";") == 2
    check css.contains(".code-line-highlight { background-color: var(--code-line-highlight); }")
    check css.contains(".code-line-added { background-color: var(--code-line-added); }")
    check css.contains(".code-line-removed { background-color: var(--code-line-removed); }")
    check css.contains("[data-theme=\"dark\"] {")
    check css.contains(":root:not([data-theme=\"light\"]) {")
    check not fixtureHtml().contains("<script")
    check not fixtureHtml().contains(" style=")
    check css == fixtureCss()

  test "missing or wrong-category palette tokens are build errors":
    var palette = fixturePalette("light")
    palette[csKeyword] = "missing"
    expect TokenError:
      discard emitCodeThemeCss(fixtureTokens(), palette, fixturePalette("dark"))
    let tokens = loadTokensFromStrings(["{\"wrong\":{\"$type\":\"number\",\"$value\":42}}"])
    palette[csKeyword] = "wrong"
    expect TokenError:
      discard emitCodeThemeCss(tokens, palette, palette)
