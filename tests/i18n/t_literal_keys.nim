## t_literal_keys: every vector of fixtures/key-vectors.toml (the shared
## message-key vectors, written by an independent reference implementation
## that uses only Python's hashlib and unicodedata) on the C and JS backends,
## and a sample in the Nim VM, where keys are derived.

import std/[unittest, strutils, json, tables]
import isonim/i18n/msgkey

const
  vectorsText = staticRead("fixtures/key-vectors.toml")
  expectedCounts = {"literal": 16, "id": 4, "plural": 5, "spelling": 6}

type Entry = tuple[kind: string, fields: Table[string, string]]

proc readVectors(text: string): seq[Entry] =
  for line in text.splitLines:
    let l = line.strip
    if l.len == 0 or l.startsWith("#"): continue
    if l.startsWith("[["):
      result.add (l[2 ..< l.len - 2], initTable[string, string]())
    else:
      let eq = l.find(" = ")
      result[^1].fields[l[0 ..< eq]] = parseJson(l[eq + 3 .. ^1]).getStr

proc computed(e: Entry): KeyBytes =
  let f = e.fields
  case e.kind
  of "literal": literalKeyBytes(f["ctx"], f["text"])
  of "id": idKeyBytes(f["id"])
  of "plural": pluralKeyBytes(f["ctx"], f["count"], f["singular"], f["plural"])
  else: parseKeyHex(f["key"])

# In the VM: the literal and plural keys, derived at compile time.
const vmKeys = block:
  var r: seq[string]
  r.add keyHex(literalKeyBytes("", "Save draft"))
  r.add keyHex(literalKeyBytes("", "Café"))
  r.add keyHex(pluralKeyBytes("", "count", "{$count} reply", "{$count} replies"))
  r.add spelling(idKeyBytes("topic-replies"))
  r

suite "shared message-key vectors":
  test "every vector: key and spelling":
    let entries = readVectors(vectorsText)
    var counts = initCountTable[string]()
    var failures = 0
    for e in entries:
      counts.inc e.kind
      let k = computed(e)
      if keyHex(k) != e.fields["key"] or spelling(k) != e.fields["spelling"]:
        inc failures
        echo "  ", e.kind, " ", e.fields, "\n    got ", keyHex(k), " ", spelling(k)
    check failures == 0
    # Vacuity guard: the pinned number of vectors of each kind was compared.
    for (kind, n) in expectedCounts: check counts[kind] == n

  test "the same keys in the Nim VM":
    let entries = readVectors(vectorsText)
    proc find(kind, field, value: string): Entry =
      for e in entries:
        if e.kind == kind and e.fields.getOrDefault(field) == value and
           e.fields.getOrDefault("ctx") == "": return e
    check vmKeys[0] == find("literal", "text", "Save draft").fields["key"]
    check vmKeys[1] == find("literal", "text", "Café").fields["key"]
    check vmKeys[2] == find("plural", "singular", "{$count} reply").fields["key"]
    check vmKeys[3] == find("id", "id", "topic-replies").fields["spelling"]

  test "domains, context, normalization":
    check literalKey("", "topic-replies") != idKey("topic-replies")
    check literalKey("verb", "Open") != literalKey("state", "Open")
    check literalKey("", "Café") == literalKey("", "Café")
    check literalKey("", "a\r\nb") == literalKey("", "a\nb")
    check literalKey("", "Save ") != literalKey("", "Save")
    # The first digit of a spelling is 0 to f.
    check spelling(parseKeyHex("ffffffffffffffff")) == "t-fzzzzzzzzzzzz"
