## t_literals: T and Tn produce a Msg keyed as the shared key derivation says,
## with its arguments bound by name or captured from the call site. C and JS.

import std/[unittest, times, strutils]
import isonim/i18n/[msg, msgkey]
import ./literal_helper

proc keyOf(m: Msg): MsgId = m.id

suite "T and Tn":
  test "keys: literal, context, explicit id, plural":
    check keyOf(T"Save draft") == literalKey("", "Save draft")
    check keyOf(T("Open", ctx = "verb")) == literalKey("verb", "Open")
    check keyOf(T("Open", ctx = "verb")) != keyOf(T("Open", ctx = "state"))
    check keyOf(T("Save", id = "composer-save")) == idKey("composer-save")
    let count = 3
    check keyOf(Tn("{$count} reply", "{$count} replies", count = count)) ==
      pluralKey("", "count", "{$count} reply", "{$count} replies")
    # The shared vectors' reference Tn key.
    check uint64(keyOf(Tn("{$count} reply", "{$count} replies", count = count))) ==
      0x46d3bd24bec03733'u64

  test "a raw literal keeps its backslashes; T(...) processes escapes":
    check T"a\\b".source == "a\\\\b"
    check T("line\x41").source == "lineA"

  test "arguments: named, captured, and their kinds":
    let user = "Ana"
    let m = T("{$user} replied")
    check m.args.len == 1 and m.args[0].name == "user" and m.args[0].text == "Ana"
    let n = T("{$n :number} files", n = 2.5)
    check n.args[0].kind == makNumber and $n.args[0].number == "2.5"
    let d = T("Seen {$when :datetime}", `when` = dateTime(2026, mDec, 11, zone = utc()))
    check d.args[0].kind == makDateTime
    let mixed = T("{$who} has {$k :integer} posts", who = 42, k = 7)
    check mixed.args[0].kind == makNumber    # an I18nArg also takes a number

  test "vars declares a variable the source does not render":
    let gender = "feminine"
    let user = "Ana"
    let m = T("{$user} is online", vars = {"gender": String})
    check m.source == ".input {$gender :string}\n{{{$user} is online}}"
    check m.args.len == 2
    check keyOf(m) == literalKey("", m.source)

  test "Tn generates exactly the specified message":
    let n = 1
    check Tn("{$n} file", "{$n} files", n = n).source ==
      ".input {$n :number}\n.match $n\none {{{$n} file}}\n* {{{$n} files}}"

  test "Tn's counting argument: the one variable both forms use, or countArg":
    let n = 2
    let dir = "/tmp"
    # The first named argument is not the counting one: `user` comes first
    # but only the plural form uses it, so `n` (used by both) counts.
    let user = "Ana"
    let byUse = Tn("{$n} file", "{$n} files of {$user}", user = user, n = n)
    check keyOf(byUse) == pluralKey("", "n", "{$n} file", "{$n} files of {$user}")
    check byUse.source.startsWith(".input {$n :number}\n.match $n\n")
    let m = Tn("{$n} file in {$dir}", "{$n} files in {$dir}", countArg = "n",
               dir = dir, n = n)
    check keyOf(m) == pluralKey("", "n", "{$n} file in {$dir}", "{$n} files in {$dir}")
    check m.source.startsWith(".input {$n :number}\n.match $n\n")

  test "the same literal in two modules is one message":
    check keyOf(helperClose()) == keyOf(T("Close", ctx = "dialog"))

  test "one explicit id spelled in NFC and decomposed is one message":
    check keyOf(T("Café", id = "cafe-label")) == keyOf(T("Cafe\u0301", id = "cafe-label"))

  test "the same literal at two sites is one message":
    proc a(): Msg = T("Close", ctx = "dialog")
    proc b(): Msg = T("Close", ctx = "dialog")
    check keyOf(a()) == keyOf(b())

  test "verbatim":
    let v = verbatim("/tmp/x")
    check v.form == mfVerbatim and v.source == "/tmp/x"
