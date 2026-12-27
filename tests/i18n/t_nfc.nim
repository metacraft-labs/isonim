## t_nfc: Unicode 16.0.0 NormalizationTest.txt, the NFC columns: for every
## line c1;c2;c3;c4;c5, NFC(c1) = NFC(c2) = NFC(c3) = c2 and
## NFC(c4) = NFC(c5) = c4. C and JS backends, and a sample in the Nim VM.
##
## The file is the pinned UCD input (tools/unicode/fetch-ucd.sh); compile with
## -d:ucdDir=<dir>. A missing file is a compile error, never a skip.

import std/[unittest, strutils]
import isonim/i18n/unicode/nfc

const
  ucdDir {.strdefine.} = "../../.cache/ucd-16.0.0"
  normalizationTest = staticRead(ucdDir & "/NormalizationTest.txt")
  expectedLines = 19965   # data lines of NormalizationTest-16.0.0.txt

proc cps(field: string): seq[int] =
  for x in field.splitWhitespace: result.add parseHexInt(x)

# In the VM: the same function at compile time, on the first lines of Part 1.
const vmFailures = block:
  var bad = 0
  var n = 0
  for line in normalizationTest.splitLines:
    if line.len == 0 or line[0] notin HexDigits: continue
    let f = line.split(';')
    if nfcCodePoints(cps(f[0])) != cps(f[1]): inc bad
    inc n
    if n >= 300: break
  bad

suite "NFC conformance (UAX #15, Unicode 16.0.0)":
  test "the header names the pinned version":
    check normalizationTest.startsWith("# NormalizationTest-" & nfcUnicodeVersion & ".txt")

  test "every line, NFC columns":
    var lines, failures = 0
    # One run-time copy: the JS backend rebuilds a const string literal at
    # every use, which inside the loop would be once per character.
    let text = normalizationTest
    for line in text.splitLines:
      if line.len == 0 or line[0] notin HexDigits: continue
      let f = line.split(';')
      let c = [cps(f[0]), cps(f[1]), cps(f[2]), cps(f[3]), cps(f[4])]
      inc lines
      var ok = true
      for k in 0..2:
        if nfcCodePoints(c[k]) != c[1]: ok = false
      for k in 3..4:
        if nfcCodePoints(c[k]) != c[3]: ok = false
      if not ok:
        inc failures
        if failures <= 10: echo "  ", line
    check failures == 0
    # Vacuity guard: the whole pinned file was compared.
    check lines == expectedLines

  test "in the Nim VM":
    check vmFailures == 0

  test "UTF-8 text":
    check toNfc("Café") == "Café"
    check toNfc("각") == "각"
    check toNfc("Å") == "Å"   # U+212B ANGSTROM SIGN is a singleton to U+00C5
