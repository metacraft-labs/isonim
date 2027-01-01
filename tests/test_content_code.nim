## Real Markdown, tokenizer, HTML/tree renderers and DTCG loader. MockRenderer
## is the framework's structural backend, used to test real view logic without
## a browser; a separate Chromium gate verifies computed styles and geometry.
import std/[unittest, strutils]
import isonim/content/[markdown, prose, highlight]
import isonim/testing/mock_dom

proc textOf(node: MockNode): string =
  if node.kind == mnkText: return node.text
  for child in node.children: result.add textOf(child)

suite "shared code rendering":
  test "ordinary highlighted CRLF stays outside token spans in HTML and trees":
    let r = MockRenderer()
    for (lang, source, expected) in [
        ("diff", "+one\r\n-two\r\n", "<span class=\"tok-added\">+one</span>\r\n<span class=\"tok-removed\">-two</span>\r\n"),
        ("rust", "// one\r\nlet", "<span class=\"tok-comment\">// one</span>\r\n<span class=\"tok-keyword\">let</span>"),
        # The unchanged simple scanner splits CR/LF across tokens. The renderer
        # must be safe independently of individual lexer newline conventions.
        ("typescript", "// one\r\nlet", "<span class=\"tok-comment\">// one</span>\r\n<span class=\"tok-keyword\">let</span>"),
        ("rust", "/* one\r\n\r\ntwo */\r", "<span class=\"tok-comment\">/* one</span>\r\n\r\n<span class=\"tok-comment\">two */</span>\r")]:
      check codeContentHtml(lang, source) == expected
      let code = r.createElement("code")
      appendCodeContent[MockRenderer, MockNode](r, code, lang, source)
      check textOf(code) == source
      for child in code.children:
        if child.kind != mnkText: check not textOf(child).contains({'\r', '\n'})
        elif child.text.contains('\r'):
          check child.text in ["\r", "\r\n"]
    let tokens = tokenize("typescript", "// one\r\nlet")
    check tokens[0].text == "// one\r"
    check tokens[1].text == "\n"

  test "ordinary code preserves blank trailing and mixed newline bytes":
    let r = MockRenderer()
    for source in ["", "\n", "\r", "\r\n", "\r\n\r\n", "\r\n\n\r", "<x>\r\n\n\r"]:
      check codeContentHtml("missing", source) == source.replace("<", "&lt;").replace(">", "&gt;")
      for lang in ["diff", "rust", "typescript", "missing"]:
        let code = r.createElement("code")
        appendCodeContent[MockRenderer, MockNode](r, code, lang, source)
        check textOf(code) == source
    check codeContentHtml("rust", "/* one\n\ntwo */\n") ==
      "<span class=\"tok-comment\">/* one\n\ntwo */</span>\n"

  test "ordinary fences highlight and escape without script or inline style":
    check renderProseHtml(parseMarkdownDoc("```rust\nlet x = \"<&>\"; // &\n```")) ==
      "<pre tabindex=\"0\"><code class=\"language-rust\"><span class=\"tok-keyword\">let</span> x = <span class=\"tok-string\">\"&lt;&amp;&gt;\"</span>; <span class=\"tok-comment\">// &amp;</span></code></pre>"
    let unknown = Block(kind: bkCodeFence, lang: "x\" onload=\"bad", code: "<script>&")
    check renderProseHtml(@[unknown]) ==
      "<pre tabindex=\"0\"><code class=\"language-x&quot; onload=&quot;bad\">&lt;script&gt;&amp;</code></pre>"

  test "metadata composes line highlights diff marks and escaped title":
    let source = "```rust {1,2} diff title=\"A < B & C\"\n+let x = 1;\n-let y = 2;\n keep\n```"
    let blk = parseMarkdownDoc(source).blocks[0]
    check renderProseHtml(@[blk]) == "<div class=\"code-block\"><div class=\"code-title\">A &lt; B &amp; C</div><pre tabindex=\"0\"><code class=\"language-rust\"><span class=\"code-line code-line-highlight code-line-added\">+<span class=\"tok-keyword\">let</span> x = <span class=\"tok-number\">1</span>;</span>\n<span class=\"code-line code-line-highlight code-line-removed\">-<span class=\"tok-keyword\">let</span> y = <span class=\"tok-number\">2</span>;</span>\n<span class=\"code-line\"> keep</span></code></pre></div>"
    check codeTitleHtml("\"<x>&'") == "<div class=\"code-title\">\"&lt;x&gt;&amp;'</div>"

  test "multiline tokens retain kind on decorated blank and final lines":
    let source = "/* a\n\nend */\n"
    let attrs = FenceAttributes(highlightLines: @[2, 99])
    check codeContentHtml("rust", source, attrs) ==
      "<span class=\"code-line\"><span class=\"tok-comment\">/* a</span></span>\n<span class=\"code-line code-line-highlight\"></span>\n<span class=\"code-line\"><span class=\"tok-comment\">end */</span></span>\n"
    let lines = codeLines("rust", source)
    check lines.len == 3
    check lines[2].tokens == @[Token(kind: tkComment, text: "end */")]
    check lines[2].newline == "\n"

  test "tree output preserves exact text including CRLF blank lines and diff prefixes":
    let r = MockRenderer()
    for source in ["", "\n", "\n\n", "\r", "\r\n", "a\rb\r", "a\r\n\n+let x = \"<&>\";\n", "-old\n+new"]:
      let code = r.createElement("code")
      let attrs = FenceAttributes(highlightLines: @[1, 2], diff: true,
        diffLines: @[DiffLine(line: 3, kind: dlAdded)])
      appendCodeContent[MockRenderer, MockNode](r, code, "rust", source, attrs)
      check textOf(code) == source
      var reconstructed = ""
      for line in codeLines("rust", source):
        for token in line.tokens: reconstructed.add token.text
        reconstructed.add line.newline
      check reconstructed == source

  test "CRLF stays together outside spans even across Diff token boundaries":
    check codeContentHtml("diff", "+one\r\n-two\r", FenceAttributes(highlightLines: @[1])) ==
      "<span class=\"code-line code-line-highlight\"><span class=\"tok-added\">+one</span></span>\r\n<span class=\"code-line\"><span class=\"tok-removed\">-two</span></span>\r"

  test "unknown language stays plain inside requested decorations only":
    check codeContentHtml("missing", "+<&>\n", FenceAttributes(diff: true,
      diffLines: @[DiffLine(line: 1, kind: dlAdded)])) ==
      "<span class=\"code-line code-line-added\">+&lt;&amp;&gt;</span>\n"
    check codeContentHtml("missing", "<x>") == "&lt;x&gt;"

  test "existing language HTML and aliases retain exact token class contract":
    for pair in [("nim", "let"), ("bash", "if"), ("json", "true"), ("typescript", "const"), ("js", "const")]:
      check codeContentHtml(pair[0], pair[1] & " \"s\" 42") ==
        "<span class=\"tok-keyword\">" & pair[1] & "</span> <span class=\"tok-string\">\"s\"</span> <span class=\"tok-number\">42</span>"
