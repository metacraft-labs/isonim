## t_backend_parity: the same plurals, numbers, dates, pseudo-locale text and
## fallback chains, rendered on the C and the JS backend
## (tests/i18n/parity_render.nim), are byte-identical. Run on the C backend;
## it builds the renderer for both backends itself.

import std/[unittest, osproc, os, strutils, sequtils]

const
  here = currentSourcePath().parentDir
  # 11 locales × (13 numbers × 3 + 8 floats + 3 values × 4 styles + 2).
  expectedLines = 11 * (13 * 3 + 8 + 3 * 4 + 2)

proc render(backend: string): string =
  let outDir = here / ".." / ".." / "build" / "i18n" / ("parity_" & backend)
  let extra = if backend == "js": "-d:nodejs " else: ""
  let cmd = "nim " & backend & " -r --hints:off " & extra & "--outdir:" &
            quoteShell(outDir) & " " & quoteShell(here / "parity_render.nim")
  let (output, code) = execCmdEx(cmd, options = {poUsePath, poStdErrToStdOut})
  doAssert code == 0, backend & " renderer failed:\n" & output
  output

suite "C and JS backends render byte-identical text":
  test "plurals, numbers, dates, pseudo-locales and fallback chains":
    let c = render("c").splitLines.filterIt(it.contains('\t'))
    let js = render("js").splitLines.filterIt(it.contains('\t'))
    # Vacuity guard: the pinned number of strings, with plurals, numbers and
    # dates in every locale, was compared.
    check c.len == expectedLines
    check js.len == expectedLines
    for kind in ["\tplural\t", "\tdecimal\t", "\tdate\t"]:
      check c.countIt(kind in it) >= 11
    var diffs = 0
    for k in 0 ..< min(c.len, js.len):
      if c[k] != js[k]:
        inc diffs
        if diffs <= 10: echo "  C:  ", c[k].escape, "\n  JS: ", js[k].escape
    check diffs == 0
