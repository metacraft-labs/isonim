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
