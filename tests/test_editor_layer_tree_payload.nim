## The preview bridge's layer-tree payload decoder, ``previewDomLayerRows``,
## on every backend. The payload arrives from the preview iframe as text, so
## a malformed one must yield no rows rather than raise: on the JS backend
## the parse is ``JSON.parse``, whose failure is a JavaScript error that a
## plain ``except JsonParsingError`` would not catch. No mocks: the decoder
## is a pure function of its input text.
import std/unittest
import isonim/editor/viewmodels

suite "Editor layer-tree payload":
  test "a malformed layer-tree payload yields no rows on every backend":
    for malformed in ["not json", "[{\"id\":", "{"]:
      check previewDomLayerRows(malformed).len == 0

  test "a well-formed layer-tree payload still decodes after a malformed one":
    discard previewDomLayerRows("not json")
    let rows = previewDomLayerRows(
      """[{"id":"root","tag":"main","childCount":1},""" &
      """{"id":"child","parentId":"root","tag":"p"}]""", selectedId = "child")
    check rows.len == 2
    check rows[0].id == "root"
    check rows[1].parentId == "root"
    check rows[1].selected
