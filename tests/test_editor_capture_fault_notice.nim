## A read of the browser preview that could not put the page back is told to
## the person in the editor's status bar, in plain words, with the action that
## puts it back; and no message names an internal enum.
##
## spec:isonim issues
## 2026-11-28-a-capture-that-cannot-restore-the-page-reports-it-only-on-the-
## preview-console (with its 2026-11-29 related case) and
## 2026-11-25-a-source-conflict-message-names-the-internal-scope-enum. Editor
## spec "Planned interaction parity" (:363-366): a refused edit "explains the
## refusal"; "Saving": a refusal is an alert in the status bar carrying the
## full text in `title`; "Layers": elements are named as the Layers panel
## names its rows (the bridge supplies those names; see
## `tests/test_editor_capture_fault_gui.mjs` for the browser half, which
## checks them against the panel).
##
## Mocks, and why each is here:
## - ``ElementLayerRow`` / ``ElementRef`` literals stand in for the Layers
##   rows and the selection the preview would have published, since no
##   browser runs here; the selection and commit code under test is the
##   production code. The browser half drives the same paths from the real
##   Layers panel and inspector.
## - ``MockRenderer`` / ``MockNode`` (isonim/testing/mock_dom) stand in for
##   the DOM only, so the real shell view renders the status bar natively and
##   under the strict Node JS backend; the test reads the notice's text,
##   title and actions and clicks them. Nothing else is faked: the reports
##   are the values the preview bridge sends, and the viewmodel, the reload
##   generation and the source journal are the production code.

import std/[strutils, tables, unittest]

import isonim/core/[computation, owner, signals]
import isonim/testing/mock_dom
import isonim/editor/[types, viewmodels]
import isonim/editor/views/shell
import isonim/editor/views/widgets/property_commit

proc findAttr(node: MockNode; name: string): MockNode =
  if node.kind == mnkElement and node.attributes.hasKey(name): return node
  for child in node.children:
    let found = findAttr(child, name)
    if found != nil: return found

const
  title = "span.card-title  “Lisbon”"
  card = "div[data-testid=component-edit-preview]"

suite "a preview read that could not put the page back":
  test "the message names what was left changed and what was not done":
    let first = PreviewCaptureFault(action: pcaSelect, element: title,
      rules: @[".destination-card:hover"])
    check previewCaptureFaultMessage(first) ==
      "The preview could not be put back after reading " & title &
      ": the rule .destination-card:hover is left changed, so the preview " &
      "no longer shows the page as it was. Nothing was selected. Reload " &
      "the preview to select again."
    check first.changesPage
    let both = PreviewCaptureFault(action: pcaCommand, element: card,
      rules: @[".a:focus", ".b:target"],
      others: @["the time of a running padding-top transition on " & card],
      scrolls: @["the page"])
    check previewCaptureFaultMessage(both) ==
      "The preview could not be put back after reading " & card &
      ": the rule .a:focus, the rule .b:target and the time of a running " &
      "padding-top transition on " & card & " are left changed, so the " &
      "preview no longer shows the page as it was, and it could not scroll " &
      "the page back to where it was. The command was not sent. Reload the " &
      "preview to use a canvas command again."

  test "a later read is refused with the earlier reason":
    let refused = PreviewCaptureFault(action: pcaDrag, element: card,
      earlier: title, rules: @[".destination-card:hover"], refused: true)
    check refused.changesPage
    # Refused on its own says the page is changed, whatever it carries.
    check PreviewCaptureFault(action: pcaSelect, element: card,
      refused: true).changesPage
    check previewCaptureFaultMessage(refused) ==
      "The preview is still changed: reading " & title & " could not put " &
      "back the rule .destination-card:hover. Nothing was dragged. Reload " &
      "the preview to drag again."

  test "a scroll position alone keeps the selection and offers no reload":
    let scrolled = PreviewCaptureFault(action: pcaSelect, element: card,
      scrolls: @["div.fault-scroller", "a scroll area inside div.fault-host"])
    check not scrolled.changesPage
    check previewCaptureFaultMessage(scrolled) ==
      "The preview could not scroll div.fault-scroller and a scroll area " &
      "inside div.fault-host back to where it was after reading " & card &
      ". The values it read are correct, so the element is selected."

  test "no message carries a position selector or an internal name":
    for action in PreviewCaptureAction:
      for refused in [false, true]:
        let message = previewCaptureFaultMessage(PreviewCaptureFault(
          action: action, element: card, earlier: title,
          rules: @[".x:hover"], scrolls: @["the page"], refused: refused))
        check message.len > 0
        check not message.contains("nth-child")
        check not message.contains(":root")
        check not message.contains("pca")
    check previewCaptureFaultMessage(PreviewCaptureFault()) == ""

  test "the status bar shows the report as an alert with Reload preview":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      let notice = findAttr(shell, "data-preview-capture-fault")
      let text = findAttr(shell, "data-preview-capture-fault-message")
      let reload = findAttr(shell, "data-preview-capture-fault-reload")
      let dismiss = findAttr(shell, "data-preview-capture-fault-dismiss")
      check notice != nil and text != nil and reload != nil and dismiss != nil
      check notice.attributes["role"] == "alert"
      check notice.styles["display"] == "none"

      let fault = PreviewCaptureFault(action: pcaSelect, element: title,
        rules: @[".destination-card:hover"])
      vm.reportPreviewCaptureFault(fault)
      check notice.styles["display"] == "flex"
      check text.textContent == previewCaptureFaultMessage(fault)
      check notice.attributes["title"] == previewCaptureFaultMessage(fault)
      check reload.styles["display"] == "inline-block"
      check reload.textContent == "Reload preview"
      # Not a failed save.
      check findAttr(shell, "data-save-error").styles["display"] == "none"

      let generation = vm.livePreviewReloadGeneration.val
      reload.fireEvent("click")
      check vm.livePreviewReloadGeneration.val == generation + 1
      check vm.previewCaptureFault.val.isEmpty
      check notice.styles["display"] == "none"

      vm.reportPreviewCaptureFault(PreviewCaptureFault(action: pcaSelect,
        element: title, scrolls: @["the page"]))
      check notice.styles["display"] == "flex"
      check reload.styles["display"] == "none"
      dismiss.fireEvent("click")
      check notice.styles["display"] == "none"
      check vm.livePreviewReloadGeneration.val == generation + 1
      dispose()

  test "dismissed, a changed preview still refuses reads; replaced, it does not":
    createRoot do (dispose: proc()):
      let r = MockRenderer()
      let vm = createEditorVM()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      let notice = findAttr(shell, "data-preview-capture-fault")
      vm.reportPreviewCaptureFault(PreviewCaptureFault(action: pcaSelect,
        element: title, rules: @[".destination-card:hover"]))
      check vm.previewRefusesReads()
      findAttr(shell, "data-preview-capture-fault-dismiss").fireEvent("click")
      check notice.styles["display"] == "none"
      check vm.previewRefusesReads()
      # The next read reports again, shown.
      vm.refusePreviewRead(pcaDrag, card)
      check notice.styles["display"] == "flex"
      check findAttr(shell, "data-preview-capture-fault-message").textContent ==
        "The preview is still changed: reading " & title & " could not put " &
        "back the rule .destination-card:hover. Nothing was dragged. Reload " &
        "the preview to drag again."
      vm.withdrawPreviewCaptureFault()
      check not vm.previewRefusesReads()
      check notice.styles["display"] == "none"
      # A scroll position alone refuses nothing.
      vm.reportPreviewCaptureFault(PreviewCaptureFault(action: pcaSelect,
        element: card, scrolls: @["the page"]))
      check not vm.previewRefusesReads()
      dispose()

suite "a changed preview keeps the editor's own selection and refuses edits":
  proc layered(vm: EditorVM) =
    vm.inspector.layers.val = @[
      ElementLayerRow(id: "card", label: card, tag: "article"),
      ElementLayerRow(id: "title", parentId: "card", label: title, tag: "h1")]
    discard vm.selectInspectorElement(ElementRef(id: "card", tag: "article",
      properties: @[PropertyInfo(name: "padding-top", value: "16px")]))

  test "a Layers, breadcrumb or keyboard selection by id is refused":
    createRoot do (dispose: proc()):
      let vm = createEditorVM()
      vm.layered()
      check vm.inspector.selectedElement.val.id == "card"
      vm.reportPreviewCaptureFault(PreviewCaptureFault(action: pcaSelect,
        element: card, rules: @[".destination-card:hover"]))
      for origin in [soExternal, soBreadcrumb]:
        check not vm.selectInspectorElementById("title", origin)
        check vm.inspector.selectedElement.val.id == "card"
        check vm.inspector.selectedElement.val.properties.len == 1
      check previewCaptureFaultMessage(vm.previewCaptureFault.val) ==
        "The preview is still changed: reading " & card & " could not put " &
        "back the rule .destination-card:hover. Nothing was selected. " &
        "Reload the preview to select again."
      # Replaced, the same request selects.
      vm.withdrawPreviewCaptureFault()
      check vm.selectInspectorElementById("title")
      check vm.inspector.selectedElement.val.id == "title"
      dispose()

  test "an inspector edit is refused with the read's reason":
    createRoot do (dispose: proc()):
      let vm = createEditorVM()
      vm.layered()
      vm.reportPreviewCaptureFault(PreviewCaptureFault(action: pcaSelect,
        element: title, rules: @[".destination-card:hover"]))
      let outcome = vm.commitInspectorValue("padding-top", "20px", sskLocalInstance)
      check not outcome.ok
      check outcome.message == "The preview is still changed: reading " &
        title & " could not put back the rule .destination-card:hover. " &
        "Nothing was changed. Reload the preview to edit again."
      check vm.previewCaptureFault.val.action == pcaEdit
      check vm.inspector.pendingSourceEdits.val.len == 0
      check vm.inspector.selectedElement.val.properties[0].value == "16px"
      dispose()

suite "no message names an internal enum":
  test "a source conflict names the scope in plain words":
    for (scope, phrase) in [(sskLocalInstance, "the local instance"),
        (sskSharedClass, "the shared class"),
        (sskStoryFixture, "the story fixture"),
        (sskComponentSchemaApi, "the component schema/API"),
        (sskComponentToken, "the component token"),
        (sskSemanticToken, "the semantic token"),
        (sskGlobalPrimitiveToken, "the global primitive token")]:
      createRoot do (dispose: proc()):
        let vm = createEditorVM()
        vm.inspector.pendingSourceEdits.val = @[SourceEditPlan(
          file: "foundations.css", property: "gap", expectedOldValue: "16px",
          sourceScope: scope)]
        let conflicts = vm.inspector.detectCssSourceConflicts(@[
          CSSSourceConflict(file: "foundations.css", property: "gap",
            expectedOldValue: "16px", actualValue: "20px")])
        check conflicts.len == 1
        check conflicts[0].message == "Source changed before the pending " &
          "edit to " & phrase & " could be saved; retry after reloading or " &
          "rebasing the source."
        check not conflicts[0].message.contains("ssk")
        check vm.inspector.editDiagnostics.val[0].message == conflicts[0].message
        dispose()
