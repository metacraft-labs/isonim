## t_po: the MessageFormat 2 PO container: an exact round trip of what was
## read, the fields of each entry, a changed entry rewritten alone, gettext
## plural forms refused and the header rules. C and JS backends and the VM.

import std/[unittest, strutils]
import isonim/i18n/[po, msgkey]

const sample = """# French translations.
msgid ""
msgstr ""
"Language: fr\n"
"Content-Type: text/plain; charset=UTF-8\n"
"X-L10N-Format: messageformat-2\n"

msgctxt "id:topic-replies"
msgid ""
".input {$count :number}\n"
".match $count\n"
"one {{{$count} reply}}\n"
"* {{{$count} replies}}"
msgstr ""
".input {$count :number}\n"
".match $count\n"
"one {{{$count} réponse}}\n"
"many {{{$count} de réponses}}\n"
"* {{{$count} réponses}}"

#. Opens the selected file.
#: src/composer/toolbar.nim:42 src/menu.nim:7
msgctxt "verb"
msgid "Open"
msgstr "Ouvrir"

#, fuzzy
#| msgid "Save the draft"
msgid "Save draft"
msgstr "Enregistrer le brouillon"

msgid "Odd "
"wrapping, kept as read"
msgstr "Retour \"cité\" et \\ barre"

#~ msgid "Gone"
#~ msgstr "Parti"
"""

const pluralText = ".input {$n :number}\n.match $n\none {{{$n}}}\n* {{{$n} files}}"

const vmRoundTrip = $parsePo(sample) == sample
const vmEntryKey = entryKey(PoEntry(msgid: pluralText)) ==
  pluralKeyBytes("", "n", "{$n}", "{$n} files")

suite "PO container":
  test "writes back exactly what it read":
    check $parsePo(sample) == sample
    check $parsePo("") == ""
    check $parsePo("msgid \"a\"\nmsgstr \"b\"") == "msgid \"a\"\nmsgstr \"b\""

  test "the fields of each entry":
    let c = parsePo(sample)
    check c.entries.len == 6
    check c.entries[0].isHeader
    check c.entries[1].typedId == "topic-replies"
    check c.entries[1].msgid == ".input {$count :number}\n.match $count\none {{{$count} reply}}\n* {{{$count} replies}}"
    check "many {{{$count} de réponses}}" in c.entries[1].msgstr
    check c.entries[2].hasCtx and c.entries[2].ctx == "verb" and c.entries[2].typedId == ""
    check c.entries[2].extractedComments == @["Opens the selected file."]
    check c.entries[2].references == @["src/composer/toolbar.nim:42", "src/menu.nim:7"]
    check c.entries[3].isFuzzy and c.entries[3].hasPrevId and c.entries[3].prevId == "Save the draft"
    check c.entries[4].msgid == "Odd wrapping, kept as read"
    check c.entries[4].msgstr == "Retour \"cité\" et \\ barre"
    check c.entries[5].obsolete and c.entries[5].msgid == "Gone"
    check c.containerErrors.len == 0

  test "a changed entry is rewritten, the others stay as read":
    var c = parsePo(sample)
    c.entries[4].msgstr = "Nouveau"
    let s = $c
    check "msgid \"Odd wrapping, kept as read\"\nmsgstr \"Nouveau\"" in s
    check s.replace("msgid \"Odd wrapping, kept as read\"\nmsgstr \"Nouveau\"",
                    "msgid \"Odd \"\n\"wrapping, kept as read\"\nmsgstr \"Retour \\\"cité\\\" et \\\\ barre\"") == sample
    var d = parsePo(sample)
    d.entries.add PoEntry(msgid: "New", msgstr: "")
    check ($d).endsWith("\nmsgid \"New\"\nmsgstr \"\"\n")

  test "gettext plural forms and malformed text are refused":
    for bad in ["msgid \"a\"\nmsgid_plural \"b\"\nmsgstr[0] \"c\"",
                "msgid \"a\"\nmsgstr[0] \"c\"",
                "msgid \"a\\q\"\nmsgstr \"\"",
                "msgid a\nmsgstr \"\"",
                "msgstr \"x\""]:
      var refused = false
      try: discard parsePo(bad)
      except PoError: refused = true
      check refused

  test "an empty msgctxt is refused with its line; a wrapped one is not":
    for (bad, line) in [("msgctxt \"\"\nmsgid \"Open\"\nmsgstr \"\"", 1),
                        ("msgid \"a\"\nmsgstr \"b\"\n\nmsgctxt \"\"\n\"\"\nmsgid \"Open\"\nmsgstr \"\"", 4)]:
      var refusedAt = 0
      try: discard parsePo(bad)
      except PoError as e: refusedAt = e.line
      check refusedAt == line
    check parsePo("msgctxt \"\"\n\"verb\"\nmsgid \"Open\"\nmsgstr \"\"").entries[0].ctx == "verb"

  test "the key of an entry comes from the entry alone":
    check entryKey(PoEntry(msgid: "Open")) == literalKeyBytes("", "Open")
    check entryKey(PoEntry(hasCtx: true, ctx: "verb", msgid: "Open")) == literalKeyBytes("verb", "Open")
    check entryKey(PoEntry(hasCtx: true, ctx: "id:x", msgid: pluralText)) == idKeyBytes("x")
    check entryKey(PoEntry(msgid: pluralText)) == pluralKeyBytes("", "n", "{$n}", "{$n} files")
    check entryKey(PoEntry(msgid: ".input {$g :string}\n" & pluralText)) ==
      pluralKeyBytes("", "n", "{$n}", "{$n} files")
    # One more variant, or a selector that is not :number, is not Tn's shape.
    for other in [pluralText.replace("\n*", "\nfew {{x}}\n*"),
                  pluralText.replace(":number", ":string"),
                  pluralText & "\n"]:
      check other != pluralText
      check entryKey(PoEntry(msgid: other)) == literalKeyBytes("", other)

  test "the header rules":
    check parsePo("msgid \"\"\nmsgstr \"Language: de\\nContent-Type: text/plain; charset=UTF-8\\nPlural-Forms: nplurals=2;\\nX-L10N-Format: messageformat-2\\n\"\n").containerErrors ==
      @["the header has Plural-Forms; plurals live in the pattern"]
    check parsePo("msgid \"a\"\nmsgstr \"b\"\n").containerErrors == @["the catalog has no header"]
    var c = PoCatalog()
    c.entries.add newHeader("bg")
    check parsePo($c).containerErrors.len == 0

  test "in the Nim VM":
    check vmRoundTrip
    check vmEntryKey
