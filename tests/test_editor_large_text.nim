## The editor keeps documents, drawings and values of any length.
##
## The editor runs under JS, where one string append may not be longer than an
## engine's argument limit (see isonim/core/large_text); C must agree.

import std/[strutils, unittest]
import isonim/editor/[streaming_preview, viewmodels]
import isonim/editor/views/component_edit

const Size = 400_000

proc drawing(content: string): VectorDocument =
  result.width = 24
  result.height = 24
  result.viewBox = "0 0 24 24"
  result.symbols = @[VectorSymbolDefinition(id: "a", svgContent: content)]

suite "the editor, with text of any length":
  # Its ends differ from its middle: searching for a run of one letter is slow.
  let long = "[" & repeat("x", Size) & "]"

  test "a drawing's title, through the export and its optimiser":
    var titled = drawing("")
    titled.a11y.title = long
    check titled.exportVectorDocumentSvg().optimizeVectorSvg().count(long) == 1

  test "a drawing's comment, embedded image and root attribute":
    check optimizeVectorSvg("<!--" & long & "-->").count(long) == 1
    check drawing("<defs><pattern id=\"p\"><image href=\"data:image/png;base64," &
      long & "\"/></pattern></defs><path d=\"M0 0\"/>")
      .exportVectorDocumentSvg().count(long) >= 1
    check drawing("<svg xmlns=\"http://www.w3.org/2000/svg\" " &
      "viewBox=\"0 0 24 24\" data-x=\"" & long & "\"><path d=\"M0 0\"/></svg>")
      .exportVectorDocumentSvg().count(long) == 1

  test "a changed value sent to the preview":
    check encodeApplyMutationBody("a", "b", valueLiteralForString(long),
      default(MutationScopeKind)).count(long) == 1

  test "the preview bridge in a project's document":
    let page = editablePreviewDocument("<html><head></head><body>" & long &
      "</body></html>", StoryRenderMetadata(sourceFile: "a\"b.nim"), emEdit)
    check page.count(long) == 1
    check "a\\\"b.nim" in page
    check "__ISONIM_SOURCE__" notin page

  test "an image pasted into a property's value":
    let value = "url(data:image/png;base64," & long & ")"
    check validateCssPropertyValue(
      PropertyInfo(name: "background-image", directStyleAllowed: true),
      PropertyEditRequest(property: "background-image", newValue: value,
        kind: pekCss),
      parseCssPropertyValue("background-image", value)).len == 0
