## t_mf2_scan: the compile-time MessageFormat 2 scanner finds every argument of
## a source message with its kind, and refuses text that is not
## MessageFormat 2. C and JS backends, and the same cases in the Nim VM.

import std/[unittest, strutils]
import isonim/i18n/mf2/scan

proc params(src: string): seq[(string, ArgKind)] = parameters(scanMf2(src))
proc refused(src: string): bool =
  try:
    discard scanMf2(src)
    false
  except Mf2ScanError: true

const tnText = ".input {$count :number}\n.match $count\none {{{$count} reply}}\n* {{{$count} replies}}"

const vmParams = params(tnText)
const vmRefused = refused("Hello {$name")

suite "MessageFormat 2 scanner":
  test "simple messages":
    check params("Save draft").len == 0
    check params("{$user} replied") == @[("user", akText)]
    check params("{$n :number} of {$total :integer}") == @[("n", akNumber), ("total", akNumber)]
    check params("Seen {$when :datetime dateStyle=medium}") == @[("when", akDateTime)]
    check params("Escaped \\{ not a placeholder \\}").len == 0
    check params("{|literal|} and {42 :number}").len == 0

  test "complex messages: .input, .local, .match, variants":
    check params(tnText) == @[("count", akNumber)]
    check params(".input {$gender :string}\n{{{$user} is online}}") ==
      @[("gender", akText), ("user", akText)]
    check params(".local $n = {$count :number}\n.match $n\n0 {{none}}\n* {{some}}") ==
      @[("count", akNumber)]
    check params(".input {$a :string}\n.input {$b :string}\n.match $a $b\none one {{x}}\n* * {{y}}") ==
      @[("a", akText), ("b", akText)]

  test "option values and markup":
    check params("{$x :number minimumFractionDigits=$digits}") ==
      @[("x", akNumber), ("digits", akText)]
    check params("Read the {#link href=$url}terms{/link}") == @[("url", akText)]

  test "a variable annotated as a number anywhere is a number":
    check params("{$count} and {$count :number}") == @[("count", akNumber)]

  test "refuses what is not MessageFormat 2":
    check refused("Hello {$name")
    check refused("Unescaped } brace")
    check refused("Bad escape \\n")
    check refused(".match $x")                 # no variant
    check refused(".input {42}\n{{x}}")         # .input needs a variable
    check refused("{{unterminated")
    check refused(".local $x = {$y}\n{{a}} trailing")
    # Controls: the corrected twins scan.
    check not refused("Hello {$name}")
    check not refused(".input {$x :number}\n{{a}}")

  test "data model errors are refused, each beside a valid twin":
    let cases = [
      ("Unknown Function", "{$n :nubmer} files", "{$n :number} files"),
      ("Missing Selector Annotation", ".match $x\none {{a}}\n* {{b}}",
       ".input {$x :number}\n.match $x\none {{a}}\n* {{b}}"),
      ("Variant Key Mismatch", ".input {$x :number}\n.match $x\none two {{a}}\n* {{b}}",
       ".input {$x :number}\n.match $x\none {{a}}\n* {{b}}"),
      ("Missing Fallback Variant", ".input {$x :number}\n.match $x\none {{a}}\nother {{b}}",
       ".input {$x :number}\n.match $x\none {{a}}\n* {{b}}"),
      ("Duplicate Declaration", ".input {$x :number}\n.input {$x :string}\n{{a}}",
       ".input {$x :number}\n.input {$y :string}\n{{a}}"),
      ("Duplicate Declaration", ".local $y = {$x}\n.input {$x :number}\n{{a}}",
       ".input {$x :number}\n.local $y = {$x}\n{{a}}"),
      ("Duplicate Option Name", "{$n :number minimumFractionDigits=1 minimumFractionDigits=2}",
       "{$n :number minimumFractionDigits=1 maximumFractionDigits=2}"),
      ("Duplicate Variant", ".input {$x :number}\n.match $x\n|1| {{a}}\n1 {{b}}\n* {{c}}",
       ".input {$x :number}\n.match $x\n|1| {{a}}\n2 {{b}}\n* {{c}}")]
    for (error, bad, good) in cases:
      var msg = ""
      try: discard scanMf2(bad)
      except Mf2ScanError as e: msg = e.msg
      check msg.startsWith(error)
      check not refused(good)

  test "a selector annotated through a chain of .local declarations":
    check not refused(".input {$x :number}\n.local $y = {$x}\n.match $y\none {{a}}\n* {{b}}")

  test "the same results in the Nim VM":
    check vmParams == @[("count", akNumber)]
    check vmRefused
