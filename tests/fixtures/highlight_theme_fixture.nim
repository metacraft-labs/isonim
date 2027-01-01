## Shared fixture data for the unit suite and the real-browser CSS gate.
import std/strutils
import isonim/content/[markdown, prose, highlight_theme]
import isonim/theming/dtcg

proc fixtureTokens*(): TokenSet =
  const source = staticRead("highlight/theme.tokens.json")
  loadTokensFromStrings([source])

proc fixturePalette*(scheme: string): CodePalette =
  for style in CodeStyle: result[style] = scheme & "." & $style

proc fixtureCss*(): string =
  emitCodeThemeCss(fixtureTokens(), fixturePalette("light"), fixturePalette("dark"))

const geometrySource* = "+let n = 42;\n\n-/* comment */\nconst s = \"<&>\";\n"

proc fixtureHtml*(): string =
  let attrs = FenceAttributes(highlightLines: @[1, 2], diff: true,
    diffLines: @[DiffLine(line: 1, kind: dlAdded), DiffLine(line: 3, kind: dlRemoved)])
  result = "<!doctype html><html><head><meta charset=\"utf-8\"><style>" &
    "pre{font:16px/24px monospace;width:600px;margin:0;white-space:pre}" &
    fixtureCss() & "</style></head><body>"
  result.add "<pre id=\"decorated\"><code>" & codeContentHtml("rust", geometrySource, attrs) & "</code></pre>"
  result.add "<pre id=\"plain\"><code>" & codeContentHtml("missing", geometrySource) & "</code></pre>"
  for (suffix, separator) in [("crlf", "\r\n"), ("cr", "\r")]:
    let source = geometrySource.replace("\n", separator)
    result.add "<pre id=\"decorated-" & suffix & "\"><code>" & codeContentHtml("rust", source, attrs) & "</code></pre>"
    result.add "<pre id=\"plain-" & suffix & "\"><code>" & codeContentHtml("missing", source) & "</code></pre>"
  # Ordinary highlighted code has no code-line wrapper. Exercise its actual
  # HTML preprocessing, including the unchanged simple lexer's split CRLF.
  for (lang, sample) in [("diff", "+one\n\n-two\n"),
      ("rust", "// one\n\nlet x = 1;\n"),
      ("typescript", "// one\n\nlet x = 1;\n")]:
    for (suffix, separator) in [("lf", "\n"), ("crlf", "\r\n"), ("cr", "\r")]:
      let source = sample.replace("\n", separator)
      let id = "ordinary-" & lang & "-" & suffix
      result.add "<pre id=\"" & id & "\"><code>" & codeContentHtml(lang, source) & "</code></pre>"
      result.add "<pre id=\"" & id & "-plain\"><code>" & codeContentHtml("missing", source) & "</code></pre>"
  result.add "<pre id=\"diff\"><code>" & codeContentHtml("diff", "@@ -1 +1 @@\n-old\n+new\n") & "</code></pre>"
  result.add "</body></html>"
