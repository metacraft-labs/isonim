## A value an agent proposes is judged by what the project would write with it:
## a wrong one is refused with the reason and writes nothing, also when the
## proposal calls itself a design token's and carries the key of a class rule.
##
## No mocks: the workspace is the example's, with its source held in memory
## behind the adapter every project implements.
##
## Run native:  nim c -r tests/test_css_values_proposal_acceptance.nim
## Run JS:      nim js -d:nodejs -o:build/test_css_values_proposal_acceptance.js tests/test_css_values_proposal_acceptance.nim
##              && python3 tools/run_nim_js_test.py build/test_css_values_proposal_acceptance.js

import std/[strutils, unittest]
import ./editor_css_value_fixture

const exposed = [("margin-top", "0")]

proc planned(value: string): SourceEditPlan =
  ## The plan the inspector makes for the card's margin, as a proposal
  ## carries it.
  let (vm, _) = cssValueVm(exposed)
  doAssert vm.commitInspectorValue("margin-top", value, sskSharedClass).ok
  result = vm.inspector.pendingSourceEdits.val[^1]
  result.historyId = 0

proc propose(vm: EditorVM; plan: SourceEditPlan): string =
  vm.chat.addAgentEditProposal(AgentEditProposal(title: "Edit", summary: "Edit",
    sourceEdits: @[plan], selectedEditIndexes: @[0], validity: aepvCurrent))

proc refusal(vm: EditorVM; id: string): string =
  for proposal in vm.chat.proposedEdits.val:
    if proposal.id == id: return proposal.refusal

suite "CSS values an agent proposes":
  test "a wrong value is refused with its reason and writes nothing":
    for asToken in [false, true]:
      for value in ["sideways", "1px 2px", "12", "calc(1px+2px)", "var(a)",
          "1px; color: red"]:
        checkpoint value & (if asToken: " as a token" else: "")
        let (vm, source) = cssValueVm(exposed)
        var plan = planned("4px")
        plan.newValue = value
        if asToken:
          # The name of a token whose own values are not checked for this.
          plan.planKind = cspTokenUpdate
          plan.tokenName = "motion.fast"
        let id = vm.propose(plan)
        check not vm.acceptAgentProposedEdit(id).ok
        check "The proposed value of margin-top, `" & value & "`, is refused: " in
          vm.refusal(id)
        check vm.inspector.pendingSourceEdits.val.len == 0
        discard vm.applyWorkspaceFileEdits()
        check source[] == DemoFoundationInitialSource

  test "a token's own rules hold however the project names where it is kept":
    # The plan the Foundations page makes, and the entry a project may have
    # for it: the token's, one by the token's name, one for the whole file.
    proc entries(token: FoundationTokenEntry): seq[WorkspaceEditableSchemaEntry] =
      for kind in [wskSourceMap, wskToken]:
        for (key, property) in [(token.schemaKey, token.property), (token.key, ""),
            ("token:" & token.key, ""), ("design-system", ""),
            ("design-system", token.property)]:
          result.add WorkspaceEditableSchemaEntry(key: key, kind: kind,
            file: DemoFoundationSource, property: property)
    for (name, wrong, right) in [("color.blue.600", "banana", "#123456"),
        ("space.card", "red", "20px"),
        ("semantic.action.primary", "token(semantic.action.primary)", "token(color.blue.600)")]:
      for token in demoFoundationTokens():
        if token.key != name: continue
        for entry in token.entries:
          for (value, fits) in [(wrong, false), (right, true)]:
            checkpoint name & ": " & value & " through " & $entry.kind & " " &
              entry.key & " " & entry.property
            let (vm, _) = cssValueVm(exposed)
            vm.workspaceEditAdapter.schema = @[entry]
            let id = vm.propose(SourceEditPlan(file: token.sourceFile,
              property: token.property, oldValue: token.value, newValue: value,
              scope: pesShared, sourceScope: sskGlobalPrimitiveToken,
              planKind: cspTokenUpdate, schemaKey: token.schemaKey,
              tokenName: token.key, reversible: true, expectedOldValue: token.value))
            discard vm.acceptAgentProposedEdit(id)
            check (("The proposed value of the " & name & " token, `" & value &
              "`, is refused: ") in vm.refusal(id)) == not fits
            if not fits: check vm.inspector.pendingSourceEdits.val.len == 0

  test "an entry that is the token's own decides, whatever property is named":
    for (entryKey, entryProperty, planKey, planProperty) in [
        # The entry calls what it holds by another name.
        ("foundation.space.card", "value", "foundation.space.card", "--wl-space-card"),
        # A row's edit made at the scope of its token.
        ("token:space.card", "", "classes.destination-card.padding", "padding")]:
      checkpoint entryKey
      let (vm, _) = cssValueVm(exposed)
      var tokens = vm.foundations.tokens.val
      for token in tokens.mitems:
        if token.key == "space.card": token.schemaKey = "foundation.space.card"
      vm.foundations.tokens.val = tokens
      vm.workspaceEditAdapter.schema = @[WorkspaceEditableSchemaEntry(key: entryKey,
        kind: wskSourceMap, file: DemoFoundationSource, property: entryProperty)]
      let id = vm.propose(SourceEditPlan(file: DemoFoundationSource,
        property: planProperty, newValue: "red", scope: pesShared,
        sourceScope: sskGlobalPrimitiveToken, planKind: cspTokenUpdate,
        schemaKey: planKey, tokenName: "space.card", reversible: true))
      check not vm.acceptAgentProposedEdit(id).ok
      check "The proposed value of the space.card token, `red`, is refused: " in
        vm.refusal(id)

  test "a rule's value is judged as the rule's in a file kept as a whole":
    for kind in [wskSourceMap, wskToken]:
      checkpoint $kind
      let (vm, source) = cssValueVm(exposed)
      vm.workspaceEditAdapter.schema = @[WorkspaceEditableSchemaEntry(
        key: "design-system", kind: kind, file: DemoFoundationSource)]
      var plan = planned("4px")
      plan.newValue = "sideways"
      plan.planKind = cspTokenUpdate
      plan.tokenName = "motion.fast"
      let id = vm.propose(plan)
      check not vm.acceptAgentProposedEdit(id).ok
      check "The proposed value of margin-top, `sideways`, is refused: " in vm.refusal(id)
      check source[] == DemoFoundationInitialSource

  test "a value the property takes is written, whatever the proposal calls itself":
    for asToken in [false, true]:
      for value in ["round(10px, 3px)", "env(safe-area-inset-top)", "-1em"]:
        checkpoint value & (if asToken: " as a token" else: "")
        let (vm, source) = cssValueVm(exposed)
        var plan = planned("4px")
        plan.newValue = value
        if asToken:
          plan.planKind = cspTokenUpdate
          plan.tokenName = "motion.fast"
        let id = vm.propose(plan)
        check vm.acceptAgentProposedEdit(id).ok
        checkpoint vm.refusal(id)
        discard vm.applyWorkspaceFileEdits()
        check ("margin-top: " & value & ";") in source[]
