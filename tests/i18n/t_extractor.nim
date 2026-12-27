## t_extractor: the compiler-driven extractor writes templates/literals.pot
## for a fixture program, including a literal a template produces, and merges
## its German catalog with msgmerge's rules. Runs on the C backend; it drives
## the compiler.

import std/[unittest, os, strutils, algorithm, json]
when defined(posix):
  import std/posix
import isonim/i18n/[extract, po, cli, msg, msgkey]
import ./fixtures/entry_keys/app as entryKeys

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
      # Five comments whose alphabetical order is not their site order, so an
      # order that depends on anything but the sites shows.
      for c in ["Throws the draft away.", "Zeta.", "Alpha.", "Mu.", "Beta."]:
        f.write "discard T(\"Discard\", comment = \"" & c & "\")\n"
      f.close()
      run(d4)
      pots.add readFile(d4 / "locales" / "templates" / "literals.pot")
      removeDir(d4)
    check pots[0] == pots[1]
    check ("#. A toolbar button.\n#. Throws the draft away.\n#. Zeta.\n#. Alpha.\n" &
           "#. Mu.\n#. Beta.\n#: app.nim:12 app.nim:20 app.nim:21 app.nim:22 " &
           "app.nim:23 app.nim:24") in pots[0]

  test "the key read back from each PO entry is the key its literal registered":
    let d8 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-keys")
    removeDir(d8)
    copyDir(here / "fixtures" / "entry_keys", d8)
    run(d8)
    let c = parsePo(readFile(d8 / "locales" / "templates" / "literals.pot"))
    var registered, readBack: seq[uint64]
    for m in entryKeys.messages(): registered.add uint64(m.id)
    var typed, plural, literal = 0
    for e in c.entries:
      if e.isHeader: continue
      readBack.add uint64(toMsgId(e.entryKey))
      if e.typedId.len > 0: inc typed
      elif e.entryKey == literalKeyBytes(e.ctx, e.msgid): inc literal
      else: inc plural
    registered.sort()
    readBack.sort()
    check readBack == registered
    # Vacuity guard: every domain is in the template.
    check (typed, plural, literal) == (2, 3, 5)
    removeDir(d8)

  test "two keys with one PO identity stop the extraction":
    let d9 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-identity")
    removeDir(d9)
    createDir(d9)
    proc record(name, key, site: string) =
      writeFile(d9 / name, $(%*{"key": key, "form": "mfLiteral", "hasCtx": true,
        "ctx": "verb", "msgid": "Open", "comment": "", "site": site, "params": []}))
    record("a.json", "00000000000000aa", "a.nim:1")
    record("b.json", "00000000000000aa", "b.nim:2")
    check readRecords(d9, "").len == 1       # one message at two sites
    record("c.json", "00000000000000bb", "c.nim:3")
    var error = ""
    try: discard readRecords(d9, "")
    except ExtractError as e: error = e.msg
    check "a.nim:1" in error and "c.nim:3" in error
    removeDir(d9)

  test "the records directory is private and freshly named":
    let d = privateTempDir()
    check getFileInfo(d, followSymlink = false).kind == pcDir
    check getFilePermissions(d) == {fpUserRead, fpUserWrite, fpUserExec}
    when defined(posix):
      var st: Stat
      check lstat(d.cstring, st) == 0 and st.st_uid == getuid()
    check privateTempDir() != d
    removeDir(d)

  test "a link planted where a predictable records directory would go is left alone":
    let tmp = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-tmp")
    let victim = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-victim")
    removeDir(tmp); removeDir(victim)
    createDir(tmp); createDir(victim)
    writeFile(victim / "keep.txt", "keep")
    createSymlink(victim, tmp / ("isonim-i18n-extract-" & $getCurrentProcessId()))
    let d5 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-link")
    removeDir(d5)
    copyDir(fixture, d5)
    let saved = getEnv("TMPDIR")
    putEnv("TMPDIR", tmp)
    try: run(d5)
    finally: putEnv("TMPDIR", saved)
    check fileExists(victim / "keep.txt")
    removeDir(d5); removeDir(tmp); removeDir(victim)

  test "a catalog is replaced by a rename, never rewritten in place":
    let d6 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-rename")
    removeDir(d6)
    copyDir(fixture, d6)
    let po = d6 / "locales" / "de" / "literals.po"
    let before = readFile(po)
    createHardlink(po, d6 / "old-literals.po")
    run(d6)
    # The hard link still names the old file: the new one was renamed in.
    check readFile(d6 / "old-literals.po") == before
    check readFile(po) != before
    removeDir(d6)

  test "a file-system error is reported, not raised":
    let d7 = getTempDir() / ("t_extractor-" & $getCurrentProcessId() & "-ro")
    removeDir(d7)
    copyDir(fixture, d7)
    let de = d7 / "locales" / "de"
    setFilePermissions(de, {fpUserRead, fpUserExec})   # the rename cannot land
    var code = -1
    try:
      code = cmdI18n(@["extract", d7 / "app.nim", "--", "--path:" & srcDir])
    finally:
      setFilePermissions(de, {fpUserRead, fpUserWrite, fpUserExec})
    check code == 1
    removeDir(d7)

  test "a second extraction drops the obsolete entry":
    run(dir)
    let again = readFile(dir / "locales" / "de" / "literals.po")
    check "Removed feature" notin again
    check "Entwurf speichern" in again
    removeDir(dir)
