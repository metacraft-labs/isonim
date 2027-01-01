## Real source fixtures and exact ordered classified spans, on C and JS.
## Reconstruction checks every byte, including plain runs and delimiters.
## No doubles: the public registry and tokenizer are exercised directly.
import std/[unittest, strutils, json]
import isonim/content/highlight

proc classified(tokens: seq[Token]): seq[Token] =
  for token in tokens:
    if token.kind != tkPlain: result.add token

proc t(kind: TokenKind; text: string): Token = Token(kind: kind, text: text)

template checkTokens(lang, source: string; expected: seq[Token]) =
  let tokens = tokenize(lang, source)
  check classified(tokens) == expected
  var rebuilt = ""
  for token in tokens:
    check token.text.len > 0
    rebuilt.add token.text
  check rebuilt == source

template fixture(name, lang: static string; expected: untyped) =
  test lang & " real fixture has exact classified spans and lossless text":
    const source = staticRead("fixtures/highlight/example." & name)
    let tokens = tokenize(lang, source)
    check classified(tokens) == expected
    var rebuilt = ""
    for token in tokens: rebuilt.add token.text
    check rebuilt == source

const yamlBoundaryFixtures = staticRead("fixtures/highlight/yaml-boundaries.json")

suite "YAML scalar and physical line boundaries":
  # Exact source bytes and classified spans. The same positive data has a
  # parsed-value oracle for external syntax validation; tests need no parser.
  # https://yaml.org/spec/1.2.2/#733-plain-style
  # https://yaml.org/spec/1.2.2/#8111-block-indentation-indicator
  for item in parseJson(yamlBoundaryFixtures):
    test "YAML " & item["name"].getStr:
      var expected: seq[Token]
      for entry in item["expected"]:
        expected.add t(parseEnum[TokenKind](entry[0].getStr), entry[1].getStr)
      checkTokens("yaml", item["source"].getStr, expected)

suite "technical language fixtures":
  fixture "c", "c", @[
    t(tkKeyword, "int"), t(tkKeyword, "void"), t(tkComment, "/* count */"),
    t(tkKeyword, "return"), t(tkNumber, "0x2AUL"), t(tkKeyword, "const"),
    t(tkKeyword, "char"), t(tkString, "\"// literal\"")]
  fixture "cpp", "cpp", @[
    t(tkKeyword, "template"), t(tkKeyword, "class"), t(tkKeyword, "auto"),
    t(tkNumber, "1'000"), t(tkKeyword, "auto"),
    t(tkString, "R\"tag(\" /* literal */)tag\""), t(tkComment, "// end")]
  fixture "rs", "rust", @[
    t(tkKeyword, "fn"), t(tkKeyword, "let"), t(tkNumber, "0xff_u8"),
    t(tkComment, "/* outer /* inner */ end */"), t(tkKeyword, "let"),
    t(tkString, "br##\"a \"# /* literal */\"##"), t(tkKeyword, "let"),
    t(tkString, "'x'"), t(tkKeyword, "let")]
  fixture "py", "python", @[
    t(tkKeyword, "def"), t(tkNumber, "1_000.5e-2"), t(tkComment, "# units"),
    t(tkKeyword, "return"), t(tkString, "r'''a \"quote\"\n# literal'''")]
  fixture "nix", "nix", @[
    t(tkKeyword, "let"), t(tkNumber, "42"), t(tkKeyword, "in"),
    t(tkString, "''first\n    # literal\n  ''"), t(tkComment, "# comment"),
    t(tkString, "./src/file.nix"), t(tkKeyword, "true")]
  fixture "toml", "toml", @[
    t(tkString, "'C:\\tools\\'"), t(tkComment, "# literal backslash"),
    t(tkKeyword, "true"), t(tkNumber, "1_000"),
    t(tkString, "\"\"\"a \"quote\"\n# literal\"\"\"")]
  fixture "yaml", "yaml", @[
    t(tkKeyword, "true"), t(tkNumber, "42"), t(tkComment, "# units"),
    t(tkString, "'it''s # literal'"), t(tkString, "|\n  # literal\n  false 12\n"),
    t(tkKeyword, "null")]
  fixture "go", "go", @[
    t(tkKeyword, "package"), t(tkKeyword, "func"), t(tkNumber, "0x1.fp+2"),
    t(tkString, "`a\\`"), t(tkComment, "/* comment */")]
  fixture "diff", "diff", @[
    t(tkMeta, "diff --git a/a.txt b/a.txt"), t(tkMeta, "--- a/a.txt"),
    t(tkMeta, "+++ b/a.txt"), t(tkMeta, "@@ -1 +1 @@"),
    t(tkRemoved, "-old"), t(tkAdded, "+new"),
    t(tkMeta, "\\ No newline at end of file")]
  fixture "console", "console", @[
    t(tkMeta, "$ "), t(tkString, "\"hi\""), t(tkComment, "# command"),
    t(tkMeta, "# "), t(tkNumber, "42"), t(tkMeta, "$ "), t(tkKeyword, "false")]
  fixture "lean", "lean", @[
    t(tkKeyword, "theorem"), t(tkKeyword, "by"),
    t(tkComment, "/- outer /- inner -/ end -/"), t(tkKeyword, "exact"),
    t(tkKeyword, "rfl"), t(tkKeyword, "def"), t(tkString, "\"-- literal\""),
    t(tkKeyword, "def"), t(tkNumber, "42"), t(tkKeyword, "def")]
  fixture "sol", "solidity", @[
    t(tkKeyword, "pragma"), t(tkNumber, "0.8"), t(tkNumber, ".0"),
    t(tkKeyword, "contract"), t(tkKeyword, "uint256"), t(tkKeyword, "constant"),
    t(tkNumber, "1_000"), t(tkComment, "// units"), t(tkKeyword, "string"),
    t(tkString, "unicode\"a < b\""), t(tkKeyword, "bytes"), t(tkString, "hex\"cafe\"")]

suite "registry and lexical boundaries":
  test "Nix interpolation tracks nested strings comments braces and indented escapes":
    # https://nix.dev/manual/nix/2.28/language/string-interpolation.html
    for literal in [
        "\"${\"# literal\"}\"",
        "\"${let a = { x = \"${\"inner\"}\"; }; in a.x}\"",
        "\"${ /* } \" */ \"ok\" # } \"\n}\"",
        "''before ${''nested ${\"# literal\"}''} after''",
        "\"\\${literal} $${literal} ${\"real\"}\"",
        "''escaped ''${x} $${x} ''' ''\\n ${\"real\"}''",
        "\"${let x' = \"inner\"; in x'}\""]:
      checkTokens("nix", "let x = " & literal & "; in false # outside",
        @[t(tkKeyword, "let"), t(tkString, literal), t(tkKeyword, "in"),
          t(tkKeyword, "false"), t(tkComment, "# outside")])
    for literal in ["\"${\"unterminated", "''${ { x = \"end\"; }", "\"${# }\""]:
      checkTokens("nix", literal, @[t(tkString, literal)])

  test "Python f strings track same quotes nested fields comments and format text":
    # Python 3.12 permits the outer quote inside replacement fields.
    # https://docs.python.org/3.12/reference/lexical_analysis.html#f-strings
    for literal in [
        "f\"{\"# literal\"}\"", "f'{\'# literal\'}'",
        "f\"{f\"{\"nested\"}\"}\"",
        "f\"{ {\"key\": [\"# }\"]}[\"key\"][0]}\"",
        "f\"{1 # } \"\r+ 2}\"",
        "f\"{{# literal}} {\"value\"}\"",
        "rf\"\\{\"value\"} {{literal}}\"",
        "f\"\\N{LEFT CURLY BRACKET}{\"value\"}\"",
        "fr\"\"\"line\n{r\"# literal\"}\n\"\"\"",
        "f\"{42:#{\"width\"}}\"",
        "f'{42:\">10}'", "f\"\"\"{42:\">10}\"\"\"",
        "f\"{(lambda x: x)(\"value\")}\""]:
      checkTokens("python", literal & "\nFalse # outside",
        @[t(tkString, literal), t(tkKeyword, "False"), t(tkComment, "# outside")])
    for literal in ["f\"{\"unterminated", "f\"{1 # }\"", "f\"{42:{width}"]:
      checkTokens("python", literal, @[t(tkString, literal)])
    checkTokens("python", "\"{plain}\" r\"# literal\" False",
      @[t(tkString, "\"{plain}\""), t(tkString, "r\"# literal\""), t(tkKeyword, "False")])
    # A same-quote format fill in a short f-string is malformed (the Python
    # parser rejects it). Classification of invalid syntax is unspecified;
    # lossless output is still required, as for truncated input above.
    let malformed = "f\"{42:\">10}\""
    var rebuilt = ""
    for token in tokenize("python", malformed): rebuilt.add token.text
    check rebuilt == malformed

  test "TOML multiline closing runs include one or two content quotes":
    # https://toml.io/en/v1.0.0#string (basic and literal multiline strings).
    for quote in ['\"', '\'']:
      for closingWidth in [3, 4, 5]:
        for body in ["abc", $quote & "abc" & repeat(quote, 2) & "def"]:
          let literal = repeat(quote, 3) & body & repeat(quote, closingWidth)
          checkTokens("toml", "x = " & literal & "\nvalid = true # comment",
            @[t(tkString, literal), t(tkKeyword, "true"), t(tkComment, "# comment")])
    let escaped = "\"\"\"abc\\\"\"\"\""
    checkTokens("toml", escaped & "\nfalse # end",
      @[t(tkString, escaped), t(tkKeyword, "false"), t(tkComment, "# end")])

  test "physical line endings terminate Python comments and line oriented records":
    for ending in ["\n", "\r", "\r\n"]:
      checkTokens("python", "# comment" & ending & "False" & ending,
        @[t(tkComment, "# comment"), t(tkKeyword, "False")])
      checkTokens("diff", "+one" & ending & "-two" & ending,
        @[t(tkAdded, "+one"), t(tkRemoved, "-two")])
      checkTokens("console", "$ false" & ending & "output" & ending & "# true" & ending,
        @[t(tkMeta, "$ "), t(tkKeyword, "false"), t(tkMeta, "# "), t(tkKeyword, "true")])
    # Go and the original simple grammar do not make a lone CR a newline.
    checkTokens("go", "// comment\rfalse", @[t(tkComment, "// comment\rfalse")])
    checkTokens("bash", "# comment\rfalse", @[t(tkComment, "# comment\rfalse")])

  test "Diff hunk counts distinguish changed header text from file metadata":
    # This is diff -u output for source lines "-- value" and "++ value".
    let generated = "--- a/file\n+++ b/file\n@@ -1 +1 @@\n--- value\n+++ value\n"
    checkTokens("diff", generated, @[
      t(tkMeta, "--- a/file"), t(tkMeta, "+++ b/file"), t(tkMeta, "@@ -1 +1 @@"),
      t(tkRemoved, "--- value"), t(tkAdded, "+++ value")])
    let repeated = "@@ -1,2 +1,2 @@ function\n context\n--- old\n\\ No newline at end of file\n+++ new\n\\ No newline at end of file\n" &
      "@@ -5 +5 @@\n-old\n+new\n--- a/second\n+++ b/second\n@@ -0,0 +1,2 @@\n+++ first\n+second\n" &
      "--- a/third\n+++ b/third\n@@ -1,1 +0,0 @@\n--- gone\n"
    checkTokens("diff", repeated, @[
      t(tkMeta, "@@ -1,2 +1,2 @@ function"), t(tkRemoved, "--- old"),
      t(tkMeta, "\\ No newline at end of file"), t(tkAdded, "+++ new"),
      t(tkMeta, "\\ No newline at end of file"), t(tkMeta, "@@ -5 +5 @@"),
      t(tkRemoved, "-old"), t(tkAdded, "+new"), t(tkMeta, "--- a/second"),
      t(tkMeta, "+++ b/second"), t(tkMeta, "@@ -0,0 +1,2 @@"),
      t(tkAdded, "+++ first"), t(tkAdded, "+second"), t(tkMeta, "--- a/third"),
      t(tkMeta, "+++ b/third"), t(tkMeta, "@@ -1,1 +0,0 @@"), t(tkRemoved, "--- gone")])
    for header in ["@@", "@@ -1, +2 @@", "@@ -999999999999999999999999x +1 @@"]:
      checkTokens("diff", header & "\n--- a/file\n+++ b/file\n+new\n-old", @[
        t(tkMeta, header), t(tkMeta, "--- a/file"), t(tkMeta, "+++ b/file"),
        t(tkAdded, "+new"), t(tkRemoved, "-old")])
    checkTokens("diff", "@@ -1,2 +1,2 @@\n-old\ndiff --git a/b b/b\n--- a/b\n+++ b/b", @[
      t(tkMeta, "@@ -1,2 +1,2 @@"), t(tkRemoved, "-old"),
      t(tkMeta, "diff --git a/b b/b"), t(tkMeta, "--- a/b"), t(tkMeta, "+++ b/b")])

  test "Diff hunk numbers have identical bounded behavior on C and JS":
    # Start positions need no arithmetic. Counts beyond the source length can
    # never be exhausted by this block. Neither should depend on host int width.
    for number in ["2147483647", "2147483648", "9007199254740991",
        "9007199254740993", "9223372036854775807", "9223372036854775808"]:
      for position in [true, false]:
        let rangeText = if position: number & ",1" else: "1," & number
        let header = "@@ -" & rangeText & " +" & rangeText & " @@"
        checkTokens("diff", header & "\n--- value\n+++ value\n", @[
          t(tkMeta, header), t(tkRemoved, "--- value"), t(tkAdded, "+++ value")])
        if position:
          checkTokens("diff", header & "\n--- value\n+++ value\n--- a/next\n+++ b/next", @[
            t(tkMeta, header), t(tkRemoved, "--- value"), t(tkAdded, "+++ value"),
            t(tkMeta, "--- a/next"), t(tkMeta, "+++ b/next")])

  test "aliases preserve canonical tokens and original enum ordinals":
    check ord(tkPlain) == 0
    check ord(tkKeyword) == 1
    check ord(tkString) == 2
    check ord(tkComment) == 3
    check ord(tkNumber) == 4
    for pair in [("h", "c"), ("c++", "cpp"), ("cxx", "cpp"), ("hpp", "cpp"),
                 ("rs", "rust"), ("py", "python"), ("yml", "yaml"), ("golang", "go"),
                 ("patch", "diff"), ("shell-session", "console"), ("shellsession", "console"),
                 ("lean4", "lean"), ("sol", "solidity"), ("sh", "bash"), ("shell", "bash"),
                 ("ts", "typescript"), ("tsx", "typescript"), ("js", "typescript"),
                 ("jsx", "typescript"), ("javascript", "typescript")]:
      check builtinLanguages().findLangSpec(pair[0])[0]
      let source = "if true 42 \"s\" # c\n+new\n$ false"
      check tokenize(pair[0].toUpperAscii, source) == tokenize(pair[1], source)

  test "unknown languages produce one plain token even for known syntax":
    let source = "fn let true 42 \"<x>\" /* c */\n+new\n$ echo"
    check tokenize("unknown", source) == @[t(tkPlain, source)]
    check tokenize("", source) == @[t(tkPlain, source)]
    check tokenize("unknown", "").len == 0

  test "raw delimiters prefixes and lifetimes do not leak tokens":
    check classified(tokenize("rust", "&'a str r#type 'x' b'\\n' r###\"x\"##y\"###")) ==
      @[t(tkString, "'x'"), t(tkString, "b'\\n'"), t(tkString, "r###\"x\"##y\"###")]
    check classified(tokenize("cpp", "u8R\"d(a\"b)d\" L'\\n' u\"x\"")) ==
      @[t(tkString, "u8R\"d(a\"b)d\""), t(tkString, "L'\\n'"), t(tkString, "u\"x\"")]
    check classified(tokenize("python", "fr\"\"\"# x \\\" y\"\"\" True")) ==
      @[t(tkString, "fr\"\"\"# x \\\" y\"\"\""), t(tkKeyword, "True")]
    check classified(tokenize("nix", "''a ''' b ''${x} c'' false")) ==
      @[t(tkString, "''a ''' b ''${x} c''"), t(tkKeyword, "false")]
    check classified(tokenize("lean", "«if» x' '\\n' -- end")) ==
      @[t(tkString, "'\\n'"), t(tkComment, "-- end")]

  test "numbers stop before operators and identifiers stay whole":
    check classified(tokenize("rust", "item42 1..2 0xff + 0b1010_u8 3.5e-2f64")) ==
      @[t(tkNumber, "1"), t(tkNumber, "2"), t(tkNumber, "0xff"),
        t(tkNumber, "0b1010_u8"), t(tkNumber, "3.5e-2f64")]
    check classified(tokenize("python", "gift Falsehood .5 0o755 1j 1+2")) ==
      @[t(tkNumber, ".5"), t(tkNumber, "0o755"), t(tkNumber, "1j"), t(tkNumber, "1"), t(tkNumber, "2")]
    check classified(tokenize("go", "1_000 0b10 2.5i")) ==
      @[t(tkNumber, "1_000"), t(tkNumber, "0b10"), t(tkNumber, "2.5i")]

  test "YAML decimal endpoint rule leaves other lexical modes unchanged":
    for lang in ["nim", "bash", "json", "typescript", "c", "cpp", "rust",
        "python", "nix", "toml", "go", "lean", "solidity"]:
      check tokenize(lang, "1.") == @[t(tkNumber, "1"), t(tkPlain, ".")]

  test "YAML plain scalars quotes comments and boolean keys have boundaries":
    check classified(tokenize("yaml", "true: false\nname: don't # yes\nurl: https://a/#b\nword: falsehood\n")) ==
      @[t(tkKeyword, "false"), t(tkComment, "# yes")]

  test "unterminated literals and nested comments consume safely and losslessly":
    for lang in builtinLanguages().languages:
      for source in ["", "\"unterminated <&", "/* outer /* inner */", "'''x", "\r\n\t", "α😀\x00z"]:
        var rebuilt = ""
        for token in tokenize(lang, source):
          check token.text.len > 0
          rebuilt.add token.text
        check rebuilt == source
    check classified(tokenize("rust", "/* outer /* inner */ still")) ==
      @[t(tkComment, "/* outer /* inner */ still")]
