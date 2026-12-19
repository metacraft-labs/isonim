## t_extractor: the compiler-driven extractor writes templates/literals.pot
## for a fixture program, including a literal a template produces, and merges
## its German catalog with msgmerge's rules. Runs on the C backend; it drives
## the compiler.

import std/[unittest, os, strutils]
import isonim/i18n/[extract, po]

const
  here = currentSourcePath().parentDir
  fixture = here / "fixtures" / "extract_app"
  srcDir = here / ".." / ".." / "src"

proc freshCopy(): string =
  result = getTempDir() / ("t_extractor-" & $getCurrentProcessId())
  removeDir(result)
  copyDir(fixture, result)

proc run(dir: string) =
  discard extractLiterals(dir / "app.nim", dir / "locales", dir,
                          getCurrentCompilerExe(), @["--path:" & srcDir])

suite "extractor":
  let dir = freshCopy()
  run(dir)
  let pot = readFile(dir / "locales" / "templates" / "literals.pot")
  let de = readFile(dir / "locales" / "de" / "literals.po")

  test "the template equals the golden":
    check pot == readFile(fixture / "literals.pot.golden")
    check parsePo(pot).containerErrors.len == 0

  test "a literal produced by a template is listed, which a text scan misses":
    # Vacuity guard: app.nim never spells T"Discard"; only the compiler sees it.
    check "T\"Discard\"" notin readFile(fixture / "app.nim")
    check "#. A toolbar button.\n#: app.nim:12\nmsgid \"Discard\"" in pot

  test "the German catalog merges as msgmerge does":
    check de == readFile(fixture / "de-literals.po.golden")
    let c = parsePo(de)
    var kept, carried, obsolete = false
    for e in c.entries:
      if e.ctx == "verb" and e.msgid == "Open": kept = e.msgstr == "Öffnen" and not e.isFuzzy
      if e.msgid == "Save the draft now":
        carried = e.isFuzzy and e.prevId == "Save the draft" and e.msgstr == "Entwurf speichern"
      if e.msgid == "Removed feature": obsolete = e.obsolete
      check e.msgid != "Ancient"         # already obsolete: dropped
    check kept and carried and obsolete

  test "an obsolete translation comes back when its literal returns":
    let d2 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-revive")
    removeDir(d2)
    copyDir(fixture, d2)
    run(d2)          # "Removed feature" becomes obsolete
    check "#~ msgid \"Removed feature\"" in readFile(d2 / "locales" / "de" / "literals.po")
    let f = open(d2 / "app.nim", fmAppend)
    f.write "discard T\"Removed feature\"\n"
    f.close()
    run(d2)
    let c = parsePo(readFile(d2 / "locales" / "de" / "literals.po"))
    var revived = false
    for e in c.entries:
      if e.msgid == "Removed feature":
        revived = not e.obsolete and e.msgstr == "Entfernte Funktion"
    check revived
    removeDir(d2)

  test "a catalog that does not parse leaves every file unchanged":
    let d3 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-broken")
    removeDir(d3)
    copyDir(fixture, d3)
    createDir(d3 / "locales" / "fr")
    writeFile(d3 / "locales" / "fr" / "literals.po", "msgid \"a\"\nmsgid_plural \"b\"\n")
    let deBefore = readFile(d3 / "locales" / "de" / "literals.po")
    var failed = false
    try: run(d3)
    except ExtractError: failed = true
    check failed
    check readFile(d3 / "locales" / "de" / "literals.po") == deBefore
    check not fileExists(d3 / "locales" / "templates" / "literals.pot")
    for f in walkDirRec(d3 / "locales"):
      check ".tmp-" notin f
    removeDir(d3)

  test "comment order does not depend on where the checkout is":
    var pots: seq[string]
    for name in ["a-short", "zz-a-much-longer-checkout-path"]:
      let d4 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-" & name)
      removeDir(d4)
      copyDir(fixture, d4)
      let f = open(d4 / "app.nim", fmAppend)
      f.write "discard T(\"Discard\", comment = \"Throws the draft away.\")\n"
      f.close()
      run(d4)
      pots.add readFile(d4 / "locales" / "templates" / "literals.pot")
      removeDir(d4)
    check pots[0] == pots[1]
    check "#. A toolbar button.\n#. Throws the draft away.\n#: app.nim:12 app.nim:20" in pots[0]

  test "a second extraction drops the obsolete entry":
    run(dir)
    let again = readFile(dir / "locales" / "de" / "literals.po")
    check "Removed feature" notin again
    check "Entwurf speichern" in again
    removeDir(dir)
