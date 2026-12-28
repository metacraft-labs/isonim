## The CSS tokenizer against CSS Syntax 3 §4: every token kind, the escapes,
## what a text that ends early gives, and that the tokens cover the text.
##
## The cases are written from the specification. No mocks: the module is a
## pure function from a text to tokens.

import std/[strutils, unittest]
import isonim/css/values/tokenizer

func hex(text: string): string =
  for ch in text:
    if ch in {' '..'~'}: result.add ch
    else: result.add "<" & toHex(ord(ch), 2) & ">"

func show(token: CssToken): string =
  ## A token as the cases below write it.
  let open = if token.closed: "" else: "..."
  case token.kind
  of ctkIdent: "ident:" & hex(token.value)
  of ctkFunction: "function:" & hex(token.value)
  of ctkAtKeyword: "at:" & hex(token.value)
  of ctkHash: (if token.idHash: "id:" else: "hash:") & hex(token.value)
  of ctkString: "string:" & hex(token.value) & open
  of ctkBadString: "bad-string"
  of ctkUrl: "url:" & hex(token.value) & open
  of ctkBadUrl: "bad-url" & open
  of ctkDelim: "delim:" & hex(token.value)
  of ctkNumber: (if token.integer: "integer:" else: "number:") & token.number
  of ctkPercentage: "percent:" & token.number
  of ctkDimension:
    (if token.integer: "dim:" else: "dimn:") & token.number & ":" &
      hex(token.unit)
  of ctkWhitespace: "ws"
  of ctkComment: "comment" & open
  of ctkCdo: "<!--"
  of ctkCdc: "-->"
  of ctkColon: ":"
  of ctkSemicolon: ";"
  of ctkComma: ","
  of ctkOpenSquare: "["
  of ctkCloseSquare: "]"
  of ctkOpenParen: "("
  of ctkCloseParen: ")"
  of ctkOpenBrace: "{"
  of ctkCloseBrace: "}"

const cases = [
  # Identifiers (§4.3.4, §4.3.9, §4.3.12).
  ("red", "ident:red"), ("-a", "ident:-a"), ("--a", "ident:--a"),
  ("--", "ident:--"), ("_a1-b", "ident:_a1-b"), ("RED", "ident:RED"),
  ("-", "delim:-"), ("-1a", "dim:-1:a"),
  ("\xC3\xA9t\xC3\xA9", "ident:<C3><A9>t<C3><A9>"),
  # U+00D7 and U+2014 are above ASCII but not in an identifier (§4.2).
  ("a\xC3\x97b", "ident:a delim:<C3><97> ident:b"),
  ("\xE2\x80\x94", "delim:<E2><80><94>"),
  ("\xF0\x9F\x98\x80", "ident:<F0><9F><98><80>"),
  # A byte that is no UTF-8 reads as U+FFFD; so does a NUL (§3.3).
  ("a\xFFb", "ident:a<EF><BF><BD>b"), ("a\x00", "ident:a<EF><BF><BD>"),
  # Escapes (§4.3.7, §4.3.8).
  ("\\31 a", "ident:1a"), ("\\000031a", "ident:1a"), ("\\31\r\na", "ident:1a"),
  ("\\31  a", "ident:1 ws ident:a"), ("a\\;b", "ident:a;b"),
  ("\\0 x", "ident:<EF><BF><BD>x"), ("\\D800 x", "ident:<EF><BF><BD>x"),
  ("\\110000 x", "ident:<EF><BF><BD>x"), ("a\\", "ident:a<EF><BF><BD>"),
  ("a\\\nb", "ident:a delim:\\ ws ident:b"), ("\\\xC3\x97", "ident:<C3><97>"),
  # Functions and URLs (§4.3.4, §4.3.6, §4.3.15).
  ("calc(", "function:calc"), ("a (", "ident:a ws ("),
  ("-x(1)", "function:-x integer:1 )"),
  ("url(a.png)", "url:a.png"), ("URL( a )", "url:a"), ("url()", "url:"),
  ("u\\72l(a)", "url:a"), ("url(a\\)b)", "url:a)b"),
  ("url('a')", "function:url string:a )"),
  ("url(  \"a\" )", "function:url ws string:a ws )"),
  ("url(a b) c", "bad-url ws ident:c"), ("url(a'b)", "bad-url"),
  ("url(a(b) c)", "bad-url ws ident:c )"), ("url(a\x01)", "bad-url"),
  ("url(a b\\)c)", "bad-url"), ("url(/* a */)", "bad-url"),
  ("url(/*a*/)", "url:/*a*/"), ("url(a", "url:a..."), ("url(a b", "bad-url..."),
  # Strings (§4.3.5).
  ("'a\"b'", "string:a\"b"), ("\"a\\\"b\"", "string:a\"b"),
  ("'a\\\nb'", "string:ab"), ("'a\\\r\nb'", "string:ab"),
  ("'a\nb'", "bad-string ws ident:b string:..."), ("'a", "string:a..."),
  ("'a\\", "string:a..."), ("'\\26 b'", "string:&b"), ("''", "string:"),
  # Numbers (§4.3.3, §4.3.10, §4.3.13).
  ("12", "integer:12"), ("+1", "integer:+1"), ("-0", "integer:-0"),
  (".5", "number:.5"), ("-.5", "number:-.5"), ("1.0", "number:1.0"),
  ("1.", "integer:1 delim:."), ("1..2", "integer:1 delim:. number:.2"),
  ("1e2", "number:1e2"), ("1E-2", "number:1E-2"), ("1e+2", "number:1e+2"),
  ("1e999", "number:1e999"), ("+", "delim:+"), ("+a", "delim:+ ident:a"),
  ("+-1", "delim:+ integer:-1"), (".a", "delim:. ident:a"),
  ("50%", "percent:50"), ("1.5%", "percent:1.5"), ("5 %", "integer:5 ws delim:%"),
  # A unit that begins with e, and an exponent before a unit.
  ("1em", "dim:1:em"), ("1e3px", "dimn:1e3:px"), ("1e", "dim:1:e"),
  ("1e-x", "dim:1:e-x"), ("1ex", "dim:1:ex"), ("1PX", "dim:1:PX"),
  ("2 px", "integer:2 ws ident:px"), ("1\\70 x", "dim:1:px"),
  ("1-2", "integer:1 integer:-2"), ("1--a", "dim:1:--a"),
  ("1px-2px", "dim:1:px-2px"),
  # Hashes and at-keywords.
  ("#fff", "id:fff"), ("#123", "hash:123"), ("#-1", "hash:-1"),
  ("#", "delim:#"), ("# a", "delim:# ws ident:a"), ("#\\31 ", "id:1"),
  ("@media", "at:media"), ("@1", "delim:@ integer:1"),
  # Comments (§4.3.2), and what looks like one.
  ("/* a */b", "comment ident:b"), ("a/**/b", "ident:a comment ident:b"),
  ("/* a", "comment..."), ("/*/", "comment..."), ("a / b", "ident:a ws delim:/ ws ident:b"),
  ("'/*a*/'", "string:/*a*/"),
  # The rest of §4.3.1.
  ("<!--", "<!--"), ("<!-", "delim:< delim:! delim:-"), ("-->", "-->"),
  ("a-->", "ident:a-- delim:>"), ("[a]{b}(c)", "[ ident:a ] { ident:b } ( ident:c )"),
  (":;,", ": ; ,"), (" \t\n\r\n\f", "ws"), ("!important", "delim:! ident:important"),
  ("*", "delim:*"), ("\\\n", "delim:\\ ws"), ("", "")]

suite "CSS tokenizer":
  test "every case gives the tokens CSS Syntax 3 gives":
    for (text, want) in cases:
      var got: seq[string]
      for token in cssTokens(text): got.add show(token)
      checkpoint hex(text)
      check got.join(" ") == want

  test "every token kind is among the cases":
    var seen: set[CssTokenKind]
    for (text, _) in cases:
      for token in cssTokens(text): seen.incl token.kind
    for kind in CssTokenKind:
      checkpoint $kind
      check kind in seen

  test "the tokens joined together are the text":
    # Also for every cut-off beginning of every case, so for a text that ends
    # inside an escape, a string, a comment or a code point.
    var texts = 0
    for (text, _) in cases:
      for size in 0 .. text.len:
        let part = text[0 ..< size]
        var joined = ""
        var at = 0
        for token in cssTokens(part):
          check token.first == at
          check token.after > token.first
          at = token.after
          joined.add token.source(part)
        checkpoint hex(part)
        check joined == part
        inc texts
    check texts > 400

  test "a comment is left out where only the meaning counts":
    let tokens = significant(cssTokens("1px/* a */ + /**/2px"))
    var kinds: seq[string]
    for token in tokens: kinds.add show(token)
    check kinds.join(" ") == "dim:1:px ws delim:+ ws dim:2:px"
