## Build-time CSS for the shared code token/line classes. Palette data belongs
## to the caller's theme; values resolve through the common DTCG token loader.
import ../theming/dtcg

type
  CodeStyle* = enum
    csKeyword = "keyword", csString = "string", csComment = "comment",
    csNumber = "number", csAdded = "added", csRemoved = "removed", csMeta = "meta",
    csLineHighlight = "line-highlight", csLineAdded = "line-added", csLineRemoved = "line-removed"
  CodePalette* = array[CodeStyle, string] ## Dotted DTCG color-token keys.

const codeHighlightRules* = """
.tok-keyword { color: var(--code-keyword); }
.tok-string { color: var(--code-string); }
.tok-comment { color: var(--code-comment); font-style: italic; }
.tok-number { color: var(--code-number); }
.tok-added { color: var(--code-added); }
.tok-removed { color: var(--code-removed); }
.tok-meta { color: var(--code-meta); }
.code-line { display: inline-block; min-width: 100%; min-height: 1lh; vertical-align: top; }
.code-line-highlight { background-color: var(--code-line-highlight); }
.code-line-added { background-color: var(--code-line-added); }
.code-line-removed { background-color: var(--code-line-removed); }
.code-line-highlight.code-line-added, .code-line-highlight.code-line-removed {
  box-shadow: inset 3px 0 var(--code-line-highlight);
}
"""

proc paletteCss(tokens: TokenSet; palette: CodePalette; indent: string): string =
  for style in CodeStyle:
    let key = palette[style]
    if tokens.categoryOf(key) != tcColor:
      raise newException(TokenError, "Code palette requires a color token: " & key)
    result.add indent & "--code-" & $style & ": " & tokens.resolve(key) & ";\n"

proc emitCodeThemeCss*(tokens: TokenSet; light, dark: CodePalette): string =
  ## Explicit light wins over system dark. An explicit dark choice works
  ## independently of the system preference. Missing/wrong tokens fail closed.
  let lightCss = paletteCss(tokens, light, "  ")
  let darkCss = paletteCss(tokens, dark, "  ")
  result = ":root {\n" & lightCss & "}\n" &
    "[data-theme=\"dark\"] {\n" & darkCss & "}\n" &
    "@media (prefers-color-scheme: dark) {\n  :root:not([data-theme=\"light\"]) {\n" &
    paletteCss(tokens, dark, "    ") & "  }\n}\n" & codeHighlightRules
