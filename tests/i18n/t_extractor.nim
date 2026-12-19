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

  test "a second extraction drops the obsolete entry":
    run(dir)
    let again = readFile(dir / "locales" / "de" / "literals.po")
    check "Removed feature" notin again
    check "Entwurf speichern" in again
    removeDir(dir)
