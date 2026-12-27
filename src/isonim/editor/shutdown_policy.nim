## One shutdown budget shared with tools/editor_server.py. Native creation or
## delivery followed by stop consumes at most two HTTP request deadlines;
## concurrent closes prevent session count from multiplying that allowance.
##
## Every process the editor tools start runs under an owned-child supervisor
## (tools/owned_child.py) with one of the policy's budgets: `stop` seconds
## from SIGTERM to SIGKILL of the child's group, and `sweep` seconds for
## the leftovers (reparented orphans on Linux, the member list on macOS). The rules below are the ones `policy_errors` in
## tools/owned_child.py checks; here they fail the build.
import std/[json, os]
const policyText = staticRead(currentSourcePath().parentDir.parentDir.parentDir.parentDir / "tools" / "editor_shutdown.json")
template policy: JsonNode = parseJson(policyText)
const AgentHttpTimeoutMs* = policy["http_request_seconds"].getInt * 1000
const HarborTeardownTimeoutMs* = policy["harbor_teardown_seconds"].getInt * 1000
  ## The daemon's wait for its Harbor runtime: the bound of the preparation
  ## helper's supervisor, which is what the daemon stops.

type SupervisorBudget* = object
  stopSeconds*, sweepSeconds*: int

proc supervisorBudget(name: string): SupervisorBudget =
  let budget = policy["supervisors"][name]
  SupervisorBudget(stopSeconds: budget["stop_seconds"].getInt,
                   sweepSeconds: budget["sweep_seconds"].getInt)

func boundSeconds*(budget: SupervisorBudget): int =
  ## How long an owner waits for the supervisor before it reports the
  ## closure unconfirmed (it never kills a supervisor).
  budget.stopSeconds + budget.sweepSeconds

const
  HarborSupervisor* = supervisorBudget("harbor")
    ## The Harbor level: the preparation helper's `repro build` and
    ## `repro exec ah`, and the daemon's workspace role query.
  PreparationSupervisor* = supervisorBudget("preparation")
    ## The daemon's preparation helper.

static:
  let nestingMargin = policy["nesting_margin_seconds"].getInt
  doAssert nestingMargin >= 1, "tools/editor_shutdown.json: nesting_margin_seconds must be positive"
  for pair in policy["nesting"]:
    let outer = supervisorBudget(pair[0].getStr)
    let inner = supervisorBudget(pair[1].getStr)
    doAssert outer.sweepSeconds >= inner.boundSeconds + nestingMargin,
      "tools/editor_shutdown.json: " & pair[0].getStr & ".sweep_seconds is less than " &
      pair[1].getStr & "'s bound plus the nesting margin"
  doAssert supervisorBudget("launcher").stopSeconds ==
    2 * policy["http_request_seconds"].getInt + policy["harbor_teardown_seconds"].getInt +
    policy["supervisor_margin_seconds"].getInt,
    "tools/editor_shutdown.json: launcher.stop_seconds must be the daemon's shutdown budget"
  doAssert PreparationSupervisor.boundSeconds * 1000 == HarborTeardownTimeoutMs,
    "tools/editor_shutdown.json: preparation's bound must be harbor_teardown_seconds"
