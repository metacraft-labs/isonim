## `isonim i18n …`: the localisation commands.
##
##   isonim i18n extract <main.nim> [--dir=locales] [--root=<dir>] [-- <nim args>]
##
## `extract` compiles the program (without linking) so that every `T` and
## `Tn` records itself, writes `<dir>/templates/literals.pot` and merges every
## `<dir>/<locale>/literals.po` against it. `--root` (default: the directory
## of `<main.nim>`) is what the `#:` locations are relative to.

import std/[os, strutils]
import ./extract

const i18nUsage* = """isonim i18n extract <main.nim> [--dir=locales] [--root=<dir>] [-- <nim args>]
  Writes <dir>/templates/literals.pot from the program's T and Tn literals and
  merges every <dir>/<locale>/literals.po against it (gettext msgmerge rules).
"""

proc cmdI18n*(args: seq[string]): int =
  if args.len == 0 or args[0] in ["-h", "--help"]:
    stdout.write i18nUsage
    return (if args.len == 0: 2 else: 0)
  if args[0] != "extract":
    stderr.write "isonim i18n: unknown subcommand '" & args[0] & "'\n" & i18nUsage
    return 2
  var main, dir, root = ""
  var nimArgs: seq[string]
  var i = 1
  while i < args.len:
    let a = args[i]
    if a == "--":
      nimArgs = args[i + 1 .. ^1]
      break
    elif a.startsWith("--dir="): dir = a["--dir=".len .. ^1]
    elif a.startsWith("--root="): root = a["--root=".len .. ^1]
    elif a.startsWith("-"):
      stderr.write "isonim i18n extract: unknown option " & a & "\n" & i18nUsage
      return 2
    elif main.len == 0: main = a
    else:
      stderr.write "isonim i18n extract: one program at a time\n"
      return 2
    inc i
  if main.len == 0 or not fileExists(main):
    stderr.write "isonim i18n extract: no program '" & main & "'\n" & i18nUsage
    return 2
  let mainAbs = absolutePath(main)
  if root.len == 0: root = mainAbs.parentDir
  if dir.len == 0: dir = root / "locales"
  try:
    for f in extractLiterals(mainAbs, absolutePath(dir), absolutePath(root),
                             "nim", nimArgs):
      echo "wrote ", f
    0
  except ExtractError as e:
    stderr.write "isonim i18n extract: " & e.msg & "\n"
    1
  except OSError, IOError:
    # A file-system error (a catalog directory not writable, a vanished
    # file) is reported, not printed as a traceback.
    stderr.write "isonim i18n extract: " & getCurrentExceptionMsg() & "\n"
    1
