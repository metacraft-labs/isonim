## NH-M2 — the native hot-component proxy, the signal registry, and the
## reload lifecycle driven by a stand-in Reprobuild agent.
##
## MOCK POLICY (workspace rule: every mock justified in the test file's
## header). Two doubles are used, both standing in for the HCR agent.
##
## ``tests/helpers/hcr_stub.nim`` is the main one, and its justification
## is written out at length in that file: the shipped
## ``librepro_hcr_agent`` exports the ten ``rb_hcr_*`` symbols with
## baseline bodies that never fire a callback, and live dispatch is
## Reprobuild milestone HLX-M8, which is ``planned``. Linking the real
## library would exercise IsoNim's reload lifecycle zero times.
##
## ``CapturingAgent``, in the last suite, keeps the callbacks it is handed
## and fires nothing by itself. It exists for the two transactions a
## conforming agent, and therefore the stub, never produces: an
## after-reload with no before-reload, and a stop between the two.
## Without it the root's guards for those cases would go untested.
##
## Everything else here is real and is the production object:
## ``isonim/native/hmr``'s registry, ``isonim/renderers/native``'s
## ``NativeRenderer`` / ``NativeWidget`` (the same backend
## ``tests/test_native_renderer.nim`` exercises), NH-M1's ``renderNative``
## seam, and the real reactive core. Nothing is stubbed, faked or
## intercepted between ``mountUiHot`` and the widget tree.
##
## NO SKIP ARMS. There is no prerequisite to probe for: the whole path is
## in-process Nim. A missing flag is a COMPILE error (below), not a
## skipped test.
##
## ## What each gate proves, and how it discriminates
##
## The claim NH-M2 makes is not "a proc named mountUiHot exists". It is
## five separable behaviours, each paired here with a control that must
## stay green when the behaviour is present and would have to go red if
## the control were itself accidentally reactive:
##
## - **Dispatch observes POST-SWAP code.** Added 2026-09-17, and it is
##   the gate the other four could not be: they were all green under
##   either candidate phase ordering, because the fixture mutated its own
##   "source" before the lifecycle started, so the new body was reachable
##   at every phase. Here the AGENT owns the swap and performs it at
##   Phase G, so "which code did the registration pass see?" has a
##   different answer under each ordering. Measured both ways — see the
##   milestone's verification log.
##
## - **Signal preservation.** The new body re-claims the same
##   ``SignalState`` instead of creating a fresh one. Asserted on the
##   Signal's REFERENCE, not only on its value — a fresh signal that
##   happened to hold the same number would pass a value-only check.
## - **Re-render on hash change.** Control: a reload in which no hash
##   changes must leave ``renders`` unmoved.
## - **Node identity when the hash matches.** Asserted on the NODE
##   REFERENCE and its renderer-assigned id, never on rendered text —
##   a rebuilt-but-identical-looking subtree is exactly the failure this
##   gate exists to catch, and text cannot see it.
## - **Failure preserves the tree.** Asserted on the observed tree (text
##   AND node identity AND generation counter), never on a returned
##   status.

when not defined(isonimHmr):
  {.error: "test_native_hmr must be compiled with -d:isonimHmr. " &
      "Without the flag isonim/native/hmr has no registry, no slots and " &
      "no agent callbacks, so every assertion below would be about the " &
      "build-once fallback and would pass while proving nothing. " &
      "Run: nim c -r -d:isonimHmr tests/test_native_hmr.nim".}

import std/[strutils, tables]
import unittest

import isonim/renderers/native
import isonim/native/hmr
import isonim/core/signals
import isonim/core/[computation, owner]

import ./helpers/hcr_stub

# ---------------------------------------------------------------------------
# The fixture: a two-slot "app".
#
# Slot locations and body hashes are written as explicit literals rather
# than derived from `instantiationInfo` / `symBodyHash`. That is the
# HIGHER-fidelity choice, not a shortcut: a real Reprobuild patch replaces
# a function BODY in place, so the ui block keeps its file:line:col and
# gets a new `symBodyHash`. Two literal versions of a body registered at
# one fixed loc with two different hash strings is exactly that, whereas
# two Nim procs at two source lines would reproduce neither.
# ---------------------------------------------------------------------------

const
  slotA = "demo_app.nim:12:2"
  slotB = "demo_app.nim:31:2"
  counterId = "demo_app.nim:14:10"

var r: NativeRenderer

var versionA = 1
var versionB = 1
var entryRaises = false
var entryRuns = 0

var lastSignalA: Signal[int] = nil
var bodyARuns = 0
var bodyBRuns = 0

proc makeBodyA(version: int): UiSlotFactory =
  ## Version N of slot A's body. Declares component state through
  ## `hmrSignalImpl`, whose id is the (fixed) call site.
  uiSlotFactory(proc(): NativeWidget =
    inc bodyARuns
    let count = hmrSignalImpl[int](counterId, 0)
    lastSignalA = count
    let n = r.createElement("div")
    r.setAttribute(n, "class", "slot-a")
    r.appendChild(n, r.createTextNode("A" & $version & " count=" & $count.val))
    n)

proc makeBodyB(version: int): UiSlotFactory =
  uiSlotFactory(proc(): NativeWidget =
    inc bodyBRuns
    let n = r.createElement("div")
    r.setAttribute(n, "class", "slot-b")
    r.appendChild(n, r.createTextNode("B" & $version))
    n)

proc appEntry() =
  ## The ui-block registration pass. Re-run by `rb_hcr_AFTER_reload` —
  ## Phase H, the first point at which the trampolines are in and the
  ## patched bodies are what a call reaches. After a real patch it is the
  ## patched bodies registering their new hashes, which is what
  ## `versionA` / `versionB` stand for here; the stub flips them at its
  ## Phase G step, so a body version read here is genuinely "whatever is
  ## live at the moment the entry runs".
  inc entryRuns
  hmrRegisterFactory(slotA, "hashA" & $versionA, makeBodyA(versionA))
  if entryRaises:
    # Raise AFTER one registration has been staged. A failure that raised
    # before staging anything would be indistinguishable from a reload
    # that did nothing, and this gate is specifically about a PARTIAL
    # registration pass not reaching the surface.
    raise newException(ValueError, "simulated broken ui block in slot B")
  hmrRegisterFactory(slotB, "hashB" & $versionB, makeBodyB(versionB))

var includeSlotB = true

proc appFactory(): NativeWidget =
  ## The mount factory. Every reactive read on this path is a slot memo
  ## read, which is what makes the mount seam's dependency set "the slots
  ## this mount reaches" and nothing else.
  let root = r.createElement("div")
  r.setAttribute(root, "class", "app")
  r.appendChild(root, hmrInvokeSlot[NativeWidget](slotA))
  if includeSlotB:
    r.appendChild(root, hmrInvokeSlot[NativeWidget](slotB))
  root

type Fixture = object
  stub: HcrStubAgent
  root: HmrRoot
  host: NativeWidget
  mount: HmrMount[NativeWidget]
  errors: seq[string]

proc newFixture(): Fixture =
  versionA = 1
  versionB = 1
  entryRaises = false
  entryRuns = 0
  includeSlotB = true
  bodyARuns = 0
  bodyBRuns = 0
  lastSignalA = nil
  r = NativeRenderer()
  result.errors = @[]
  let errs = addr result.errors
  result.stub = installHcrStub()
  result.root = newHmrRoot(appEntry, proc(loc: string; err: ref Exception) =
    errs[].add(loc & ": " & err.msg))
  result.root.start()
  result.host = r.createElement("host")
  result.mount = mountUiHot(r, result.host,
                            proc(): NativeWidget = appFactory())

proc teardown(f: var Fixture) =
  f.mount.dispose()
  f.root.stop()
  f.stub.uninstall()

proc slotNode(host: NativeWidget; cls: string): NativeWidget =
  ## The node the named slot currently contributes, found through the
  ## renderer's own tree rather than through a side-copy the test kept.
  for child in host.children:
    for grand in child.children:
      if grand.attributes.getOrDefault("class") == cls:
        return grand
  nil

proc queueSimple(stub: HcrStubAgent; files: seq[string] = @["demo_app.nim"];
                 swap: proc() = nil) =
  stub.queuePatch(HcrStubPatch(changedFiles: files, changedTypes: @[],
                               applyCodeSwap: swap))

proc queueVersionA(stub: HcrStubAgent; v: int) =
  ## The common case: a patch whose **Phase G** replaces slot A's body
  ## with version `v`.
  ##
  ## Written as a swap the AGENT performs, never as a mutation the test
  ## performs before `applyReload`, and the difference is the whole
  ## subject of `test_dispatch_observes_post_swap_code_not_pre_swap_code`.
  ## Mutating `versionA` up front would mean the "new body" was already
  ## reachable at Phase E, which is the inverted order NH-M2 shipped
  ## against and which `Patch-Loading-Lifecycle.md` § 3.1 forbids.
  stub.queueSimple(swap = proc() = versionA = v)

suite "NH-M2: native hot-component proxy + signal registry":

  test "test_hmr_root_start_registers_managed_types_and_callbacks":
    # Deliverable: `rb_hcr_register_managed_type` called during
    # `HmrRoot.start()`, and the two reload callbacks installed.
    var f = newFixture()
    check f.stub.isManaged("isonim.SignalState")
    check f.stub.isManaged("isonim.SignalStorage")
    check f.stub.isManaged("isonim.UiSlot")
    check f.stub.isManaged("isonim.UiSlotFactory")
    check f.stub.beforeCallbackCount == 1
    check f.stub.afterCallbackCount == 1
    # `start` is idempotent and must not double-register: the real
    # agent de-duplicates on (callback, user_data), so a second start
    # that did register again would be invisible there and visible here.
    f.root.start()
    check f.stub.beforeCallbackCount == 1
    check f.stub.afterCallbackCount == 1
    teardown(f)
    check f.stub.beforeCallbackCount == 0
    check f.stub.afterCallbackCount == 0

  test "test_native_hot_signal_preserved_across_simulated_reload":
    # GATE 1. `hmrSignal` state survives a reload that replaces the body
    # that declared it.
    var f = newFixture()
    check textContent(f.host).contains("A1 count=0")
    check lastSignalA != nil
    let signalBefore = lastSignalA

    lastSignalA.val = 5
    check lastSignalA.val == 5
    # The body reads the signal UNTRACKED (the dynamic-accessor rule), so
    # a bare write does not repaint — the surface still shows the value
    # the last body run captured.
    check textContent(f.host).contains("count=0")
    check f.mount.handle.renders == 1

    f.stub.queueVersionA(2)
    check rbHcrWantsReload()
    rbHcrApplyReload()

    check f.root.beforeReloads == 1
    check f.root.afterReloads == 1
    check f.root.appliedReloads == 1
    check f.root.failedReloads == 0
    # Value AND reference: a fresh Signal holding 5 would satisfy a
    # value-only check and would mean the registry did nothing.
    check lastSignalA.val == 5
    check lastSignalA == signalBefore
    check f.root.signalCount == 1
    # And it is visible: the new body rendered the preserved value.
    check textContent(f.host).contains("A2 count=5")
    teardown(f)

  test "test_native_ui_slot_re_renders_when_hash_changes":
    # GATE 2.
    var f = newFixture()
    check textContent(f.host).contains("A1")
    check textContent(f.host).contains("B1")
    let rendersBefore = f.mount.handle.renders
    let mountsBefore = uiHotMounts

    f.stub.queueVersionA(2)
    rbHcrApplyReload()

    check textContent(f.host).contains("A2")
    check not textContent(f.host).contains("A1 ")
    check f.mount.handle.renders > rendersBefore
    # The reload reached the surface WITHOUT re-running the mount: the
    # reactive root was opened once and was never re-opened or disposed.
    check uiHotMounts == mountsBefore
    check not f.mount.isDisposed()
    check f.root.slotHash(slotA) == "hashA2"
    teardown(f)

  test "test_control_reload_with_unchanged_hashes_does_not_re_render":
    # DISCRIMINATION CONTROL for gate 2. The reload machinery runs end to
    # end — callbacks fire, the entry re-runs, factories are re-registered
    # — but no hash changes. If `renders` moved here, gate 2 would be
    # measuring "a reload happened", not "a hash change dispatched".
    var f = newFixture()
    let rendersBefore = f.mount.handle.renders
    let bodyARunsBefore = bodyARuns

    f.stub.queueSimple()
    rbHcrApplyReload()

    check f.root.beforeReloads == 1
    check f.root.afterReloads == 1
    check entryRuns == 2          # the entry really did re-run
    check f.mount.handle.renders == rendersBefore
    check bodyARuns == bodyARunsBefore
    check textContent(f.host).contains("A1")
    teardown(f)

  test "test_native_ui_slot_dom_untouched_when_hash_matches":
    # GATE 3 — the subtle one. Asserted on NODE IDENTITY, because a
    # rebuilt subtree renders identical text and a text assertion would
    # be green either way.
    var f = newFixture()
    let nodeABefore = slotNode(f.host, "slot-a")
    let nodeBBefore = slotNode(f.host, "slot-b")
    check nodeABefore != nil
    check nodeBBefore != nil
    let idABefore = nodeABefore.id
    let idBBefore = nodeBBefore.id
    let bodyBRunsBefore = bodyBRuns

    f.stub.queueVersionA(2)       # only A changes
    rbHcrApplyReload()

    let nodeAAfter = slotNode(f.host, "slot-a")
    let nodeBAfter = slotNode(f.host, "slot-b")
    check nodeAAfter != nil
    check nodeBAfter != nil

    # B's hash matched: the SAME object is still in the tree.
    check nodeBAfter == nodeBBefore
    check nodeBAfter.id == idBBefore
    check bodyBRuns == bodyBRunsBefore   # its body never re-ran
    # A's hash changed: a different object, so the check above is not
    # passing because nothing moved at all.
    check nodeAAfter != nodeABefore
    check nodeAAfter.id != idABefore
    teardown(f)

  test "test_native_reload_failure_preserves_tree":
    # GATE 4 — never blank the surface. Asserted on the observed tree,
    # not on a returned status.
    var f = newFixture()
    let nodeABefore = slotNode(f.host, "slot-a")
    let nodeBBefore = slotNode(f.host, "slot-b")
    let textBefore = textContent(f.host)
    let genBefore = f.root.currentGeneration
    let rendersBefore = f.mount.handle.renders
    let slotsBefore = f.root.slotCount

    entryRaises = true    # … and then throws before finishing.
    f.stub.queueVersionA(2)   # the entry stages a real change …
    rbHcrApplyReload()

    # The callbacks did run — this is a failure INSIDE the reload, not a
    # reload that never happened.
    check f.root.beforeReloads == 1
    check f.root.afterReloads == 1
    check f.root.failedReloads == 1
    check f.root.appliedReloads == 0

    # The tree is untouched: same text, same node objects, same render
    # count, same slot population.
    check textContent(f.host) == textBefore
    check slotNode(f.host, "slot-a") == nodeABefore
    check slotNode(f.host, "slot-b") == nodeBBefore
    check f.mount.handle.renders == rendersBefore
    check f.root.slotCount == slotsBefore
    check f.root.slotHash(slotA) == "hashA1"   # the staged change was dropped
    # Generation rolled back (design doc, "Failure mode").
    check f.root.currentGeneration == genBefore
    # The error handler was invoked, with the raised message.
    check f.errors.len == 1
    check f.errors[0].contains("simulated broken ui block")

    # And the root is still usable: a subsequent good reload applies.
    entryRaises = false
    f.stub.queueSimple()
    rbHcrApplyReload()
    check f.root.appliedReloads == 1
    check textContent(f.host).contains("A2")
    teardown(f)

  test "test_incompatible_layout_change_is_rejected_and_fires_no_callback":
    # HCR-Overview § 7.4 through the stub, and HLX-M8's
    # "a rejected patch leaves the process untouched".
    var f = newFixture()
    let textBefore = textContent(f.host)

    f.stub.queuePatch(HcrStubPatch(
      changedFiles: @["demo_app.nim"],
      changedTypes: @[HcrStubTypeChange(typeName: "app.NotRegistered",
                                        oldSize: 16, newSize: 24)],
      applyCodeSwap: proc() = versionA = 2))
    rbHcrApplyReload()

    check f.stub.lastOutcome.rejection == hsrIncompatibleChange
    check f.stub.lastOutcome.unmanagedTypes == @["app.NotRegistered"]
    # Neither callback fired, so IsoNim never even learned about it …
    check f.root.beforeReloads == 0
    check f.root.afterReloads == 0
    # … and the surface is exactly as it was.
    check textContent(f.host) == textBefore
    # A managed type in the same position is accepted, which is what
    # makes the rejection above about MANAGEDNESS and not about layout
    # changes being refused outright.
    f.stub.queuePatch(HcrStubPatch(
      changedFiles: @["demo_app.nim"],
      changedTypes: @[HcrStubTypeChange(typeName: "isonim.UiSlot",
                                        oldSize: 16, newSize: 24)],
      applyCodeSwap: proc() = versionA = 2))
    rbHcrApplyReload()
    check f.stub.lastOutcome.applied
    check f.root.beforeReloads == 1
    check textContent(f.host).contains("A2")
    teardown(f)

  test "test_file_changed_answers_about_the_applied_reload_not_the_requested_one":
    # HLX-M8 deliverable 6. Conflating requested with applied tells a
    # program to migrate state it does not have.
    var f = newFixture()
    check not rbHcrFileChanged("views.nim")

    f.stub.queuePatch(HcrStubPatch(changedFiles: @["views.nim"],
                                   changedTypes: @[]))
    rbHcrApplyReload()
    check rbHcrFileChanged("views.nim")
    check not rbHcrFileChanged("other.nim")

    # Now request a patch that is refused during prepare. It must not
    # move the answer.
    f.stub.queuePatch(HcrStubPatch(changedFiles: @["other.nim"],
                                   changedTypes: @[],
                                   prepareFails: true,
                                   prepareDiagnostic: "island-unplaceable"))
    rbHcrApplyReload()
    check f.stub.lastOutcome.rejection == hsrPrepareFailed
    check not rbHcrFileChanged("other.nim")
    check rbHcrFileChanged("views.nim")
    teardown(f)

  test "test_reload_lifecycle_runs_in_the_specified_order":
    # `Patch-Loading-Lifecycle.md` § 3.1's phase order: Phase E
    # before-reload (12-15) → Phase F load (16-20) → Phase G trampolines
    # (21-27) → Phase H after-reload (28-29). And § 13.3's "they execute
    # in registration order".
    var f = newFixture()
    f.stub.queueSimple()
    rbHcrApplyReload()
    check f.stub.lifecycle ==
      @["prepare", "latch", "before", "load", "trampolines", "after"]
    # The two facts the whole native HMR design rests on, spelled as
    # index comparisons so they cannot be read past:
    let iBefore = f.stub.lifecycle.find("before")
    let iTramp = f.stub.lifecycle.find("trampolines")
    let iAfter = f.stub.lifecycle.find("after")
    check iBefore < iTramp     # before_reload runs over OLD code
    check iTramp < iAfter      # after_reload runs over NEW code
    teardown(f)

  test "test_dispatch_observes_post_swap_code_not_pre_swap_code":
    # GATE 5 — the one that discriminates between the two candidate
    # orderings, which is why it exists. The four gates above are green
    # under BOTH orderings, because each of them lets the test mutate its
    # own "source" before the lifecycle starts, so the new body is
    # reachable at every phase. That is the defect: it made NH-M2 green
    # against a shape `Patch-Loading-Lifecycle.md` § 3.1 says no
    # conforming agent presents.
    #
    # Here the AGENT owns the swap and performs it at Phase G, between
    # the two callback sets — exactly where a real trampoline goes in. So
    # the question "which code did the registration pass observe?" has a
    # different answer under each ordering:
    #
    #   entry in after_reload (normative)  → sees version 2 → A2 painted
    #   entry in before_reload (inverted)  → sees version 1 → A1 painted,
    #                                        hash unchanged, no dispatch
    #
    # …and the second answer is a SILENT no-op: the agent reports the
    # patch applied and the application reports the reload applied.
    var f = newFixture()
    check textContent(f.host).contains("A1")
    check f.root.slotHash(slotA) == "hashA1"
    let rendersBefore = f.mount.handle.renders

    # The body version the entry call will read is still 1 at this point
    # and STAYS 1 until the stub's Phase G step runs. Asserted, so the
    # premise of the gate is not itself an assumption.
    check versionA == 1
    var versionAtBeforeReload = -1
    f.root.onBeforeReload = proc(info: HmrReloadInfo) =
      versionAtBeforeReload = versionA
    var versionAtAfterReload = -1
    f.root.onAfterReload = proc(info: HmrReloadInfo) =
      versionAtAfterReload = versionA

    f.stub.queueVersionA(2)
    rbHcrApplyReload()

    # What the agent did: the swap happened, and it happened between the
    # callbacks.
    check f.stub.lastOutcome.applied
    check f.stub.lastOutcome.codeSwapped
    check versionAtBeforeReload == 1   # Phase E saw the OLD body
    check versionAtAfterReload == 2    # Phase H saw the NEW body

    # What the application did with it — asserted on the observed tree,
    # not on a counter. Under the inverted order every line below fails:
    # the hash would still be hashA1, `renders` would not move, and the
    # painted text would still say A1.
    check f.root.slotHash(slotA) == "hashA2"
    check textContent(f.host).contains("A2")
    check not textContent(f.host).contains("A1 ")
    check f.mount.handle.renders > rendersBefore
    check f.root.appliedReloads == 1
    teardown(f)

  test "test_late_load_failure_still_reaches_after_reload_and_changes_nothing":
    # `Patch-Loading-Lifecycle.md` § 3.3 step 38: if the load fails in
    # Phase F, before-reload has ALREADY fired, so the agent must still
    # invoke after-reload — with zero `changed_types` — so the
    # application can restore. The stub could not produce this state at
    # all before today; NH-M2's review recorded that as a gap.
    #
    # The IsoNim requirement is the never-blank-the-surface guarantee in
    # its hardest form: after-reload arrives, the entry call runs, and it
    # runs against UNPATCHED bodies. Nothing may move.
    var f = newFixture()
    let nodeABefore = slotNode(f.host, "slot-a")
    let nodeBBefore = slotNode(f.host, "slot-b")
    let textBefore = textContent(f.host)
    let rendersBefore = f.mount.handle.renders
    let slotsBefore = f.root.slotCount
    let signalsBefore = f.root.signalCount

    var afterSawTypes = -1
    var afterSawCodeSwapped = true   # seeded WRONG so an unset field fails
    f.root.onAfterReload = proc(info: HmrReloadInfo) =
      afterSawTypes = info.changedTypes.len
      afterSawCodeSwapped = info.codeSwapped

    f.stub.queuePatch(HcrStubPatch(
      changedFiles: @["demo_app.nim"],
      changedTypes: @[HcrStubTypeChange(typeName: "isonim.UiSlot",
                                        oldSize: 16, newSize: 24)],
      applyCodeSwap: proc() = versionA = 2,
      loadFails: true,
      loadDiagnostic: "undefined symbol: nimUiBlockA__demo_app_12"))
    rbHcrApplyReload()

    # The agent's half of step 38.
    check f.stub.lastOutcome.rejection == hsrLoadFailed
    check not f.stub.lastOutcome.applied
    check not f.stub.lastOutcome.codeSwapped
    check f.stub.lifecycle ==
      @["prepare", "latch", "before", "load", "load-failed", "after"]
    check f.root.beforeReloads == 1
    check f.root.afterReloads == 1
    check afterSawTypes == 0        # "zero changed_types", per step 38
    # OPEN-5, decided 2026-09-20: `changedTypes.len == 0` alone CANNOT tell
    # this apart from an ordinary no-layout-change patch — that ambiguity is
    # the whole reason the field was added. Here the load failed, so no swap
    # happened and the application may restore what it saved.
    check afterSawCodeSwapped == false
    # Not applied, so the introspection window must not have moved.
    check not rbHcrFileChanged("demo_app.nim")

    # IsoNim's half: nothing moved. Same nodes, same text, same render
    # count, same populations, and the slot hash is still the old one
    # because the entry ran against the code that was never replaced.
    check textContent(f.host) == textBefore
    check slotNode(f.host, "slot-a") == nodeABefore
    check slotNode(f.host, "slot-b") == nodeBBefore
    check f.mount.handle.renders == rendersBefore
    check f.root.slotCount == slotsBefore
    check f.root.signalCount == signalsBefore
    check f.root.slotHash(slotA) == "hashA1"
    check f.errors.len == 0        # a failed LOAD is not an app error

    # And the root is not wedged: the next patch, which does load,
    # applies normally.
    f.stub.queueVersionA(3)
    rbHcrApplyReload()
    check textContent(f.host).contains("A3")
    check f.root.slotHash(slotA) == "hashA3"
    teardown(f)

  test "test_deleted_ui_block_is_pruned_after_reload":
    # Deliverable: the after-reload callback prunes stale-generation
    # entries. A slot the entry stops registering is a ui block the
    # developer deleted.
    var f = newFixture()
    check f.root.slotCount == 2

    # The developer deleted slot B: its registration is gone from the
    # entry pass AND its call site is gone from the parent's body. Both
    # halves matter — a slot the parent still invokes is still live, and
    # pruning it out from under a live mount would be the wrong fix.
    f.root.entry = proc() =
      inc entryRuns
      hmrRegisterFactory(slotA, "hashA9", makeBodyA(9))
    includeSlotB = false
    f.stub.queueSimple()
    rbHcrApplyReload()

    check f.root.slotCount == 1
    check f.root.slotHash(slotB) == ""
    # The signal that lived in the surviving slot is still there.
    check f.root.signalCount == 1
    teardown(f)

  test "test_code_swapped_separates_a_failed_load_from_a_no_layout_change_patch":
    ## OPEN-5, decided 2026-09-20. This is the PAIR that makes the field mean
    ## something. The step-38 test above asserts one half; on its own that half
    ## is satisfied by a field hardwired to `false`. Here the SAME observable
    ## the application would otherwise key on — `changedTypes.len == 0` — is
    ## produced by a patch that DID commit, and `codeSwapped` is the only thing
    ## that differs between the two runs.
    ##
    ## An application that saved state in before-reload has to tell them apart:
    ## after a failed load it must RESTORE what it saved, after a committed
    ## no-layout-change patch it must not.
    var f = newFixture()
    var sawTypes = -1
    var sawCodeSwapped = false     # seeded WRONG in the opposite direction
                                   # to the step-38 arm, so a constant field
                                   # cannot satisfy both tests.
    f.root.onAfterReload = proc(info: HmrReloadInfo) =
      sawTypes = info.changedTypes.len
      sawCodeSwapped = info.codeSwapped

    # A real patch, a real swap, and NO layout change — so it delivers the
    # same zero `changedTypes` a late load failure delivers.
    f.stub.queuePatch(HcrStubPatch(
      changedFiles: @["demo_app.nim"],
      changedTypes: @[],
      applyCodeSwap: proc() = versionA = 2))
    rbHcrApplyReload()

    check f.stub.lastOutcome.applied
    check f.stub.lastOutcome.codeSwapped
    check f.stub.lifecycle ==
      @["prepare", "latch", "before", "load", "trampolines", "after"]
    check sawTypes == 0                 # indistinguishable from step 38 …
    check sawCodeSwapped == true        # … except for this.
    # And the swap really happened, so "true" is not merely asserted.
    check textContent(f.host).contains("A2")
    check f.root.slotHash(slotA) == "hashA2"
    check rbHcrFileChanged("demo_app.nim")
    teardown(f)

  test "test_mount_survives_and_is_never_re_entered_across_many_reloads":
    # The operative form of "without re-running the mount", measured over
    # a sequence rather than a single event.
    var f = newFixture()
    let mountsAtStart = uiHotMounts
    let handleAtStart = f.mount.handle
    for v in 2 .. 6:
      f.stub.queueVersionA(v)
      rbHcrApplyReload()
      check textContent(f.host).contains("A" & $v)
    check uiHotMounts == mountsAtStart
    check f.mount.handle == handleAtStart
    check not f.mount.isDisposed()
    check f.root.appliedReloads == 5
    teardown(f)

  test "test_control_mount_without_slots_is_inert_under_reload":
    # DISCRIMINATION CONTROL for the whole file. A mount whose factory
    # reaches no slot must not move when a reload dispatches slot
    # factories — otherwise "the tree changed" would be evidence for
    # nothing in particular.
    var f = newFixture()
    let inertHost = r.createElement("inert-host")
    var inertBuilds = 0
    let inertMount = mountUiHot(r, inertHost, proc(): NativeWidget =
      inc inertBuilds
      let n = r.createElement("div")
      r.appendChild(n, r.createTextNode("static"))
      n)
    check inertBuilds == 1

    f.stub.queueVersionA(2)
    rbHcrApplyReload()

    check inertBuilds == 1
    check textContent(inertHost) == "static"
    check inertMount.handle.renders == 1
    # …while the slot-bearing mount in the same process did move.
    check textContent(f.host).contains("A2")
    inertMount.dispose()
    teardown(f)

  test "test_hmr_signal_outside_a_root_degrades_to_a_plain_signal":
    # Loud-by-construction prerequisite: a component written for HMR must
    # still work when mounted outside an `HmrRoot`, and must NOT silently
    # share state through a stale global registry.
    activeUiRegistry = nil
    let s1 = hmrSignalImpl[int]("free:1", 7)
    let s2 = hmrSignalImpl[int]("free:1", 9)
    check s1.val == 7
    check s2.val == 9
    check s1 != s2

  test "test_missing_slot_registration_raises_rather_than_rendering_nothing":
    # A slot invoked but never registered is a programming error, and it
    # must be loud. Returning an empty node here would make every later
    # assertion in a consumer's suite vacuously true.
    var f = newFixture()
    expect Defect:
      discard hmrInvokeSlot[NativeWidget]("demo_app.nim:999:0")
    teardown(f)

# ---------------------------------------------------------------------------
# The rest of the public surface.
#
# The gates above drive the reload path end to end through the stub. These
# cases cover what they leave out: a partly filled agent hook record, the
# reload information the application's hooks receive, the application's own
# hooks failing, an agent that does NOT pair the two callbacks, state that
# lives outside any slot, a slot body or a composition root that raises,
# slots reached without being re-registered, and the refusal at each entry
# point. Each case asserts on the tree the renderer holds, the registry's
# population or what the agent was told, not on a staged list.
# ---------------------------------------------------------------------------

type
  OtherRendererNode = ref object
    ## A node type no slot in this file builds: invoking a slot as this
    ## type is the "one slot location, two renderers" mistake.

  CapturingAgent = ref object
    ## An agent that does NOT conform: it keeps the callbacks it is handed
    ## and fires nothing by itself, so a test can deliver one half of a
    ## reload without the other. The stub always pairs them.
    before, after: RbHcrReloadCallback
    beforeData, afterData: pointer

proc installCapturingAgent(): CapturingAgent =
  let agent = CapturingAgent()
  hcrAgentHooks = HcrAgentHooks(
    beforeReload: proc(cb: RbHcrReloadCallback; ud: pointer) =
      agent.before = cb
      agent.beforeData = ud,
    afterReload: proc(cb: RbHcrReloadCallback; ud: pointer) =
      agent.after = cb
      agent.afterData = ud,
    removeBeforeReload: proc(cb: RbHcrReloadCallback; ud: pointer) =
      agent.before = nil,
    removeAfterReload: proc(cb: RbHcrReloadCallback; ud: pointer) =
      agent.after = nil)
  agent

proc resetApp() =
  ## The module-level "source" back to version 1, for the cases that build
  ## their own root instead of using `newFixture`.
  versionA = 1
  versionB = 1
  entryRaises = false
  entryRuns = 0
  includeSlotB = true
  bodyARuns = 0
  bodyBRuns = 0
  lastSignalA = nil
  r = NativeRenderer()

proc makeStatefulBodyB(): UiSlotFactory =
  ## Slot B with state of its own, declared while B's body runs.
  uiSlotFactory(proc(): NativeWidget =
    inc bodyBRuns
    let draft = hmrSignalImpl[string]("demo_app.nim:33:8", "draft")
    let n = r.createElement("div")
    r.setAttribute(n, "class", "slot-b")
    r.appendChild(n, r.createTextNode("B draft=" & draft.val))
    n)

proc entryWithoutSlotB() =
  ## The registration pass after slot B's registration was removed.
  inc entryRuns
  hmrRegisterFactory(slotA, "hashA" & $versionA, makeBodyA(versionA))

suite "native HMR: the agent seam, the hooks and the refusals":

  test "stop withdraws every managed type the root registered":
    var f = newFixture()
    f.root.registerManagedType("app.Model")
    check f.stub.isManaged("app.Model")
    check f.stub.managedTypes.len == defaultManagedTypes.len + 1
    teardown(f)
    check f.stub.managedTypes.len == 0

  test "a managed type is registered once; an instantiation by its bracketed name":
    var f = newFixture()
    let before = f.root.managedTypes.len
    f.root.registerManagedType("app.Model")
    f.root.registerManagedType("app.Model")
    check f.root.managedTypes.len == before + 1
    registerManagedInstantiation[int](f.root, "isonim.SignalState")
    check f.root.managedTypes.len == before + 2
    let name = f.root.managedTypes[^1]
    check name.startsWith("isonim.SignalState[")
    check name.endsWith("]")
    check "int" in name
    check f.stub.isManaged(name)
    teardown(f)

  test "rbHcrTypeChanged answers about the layout changes of the applied reload":
    var f = newFixture()
    check not rbHcrTypeChanged("isonim.UiSlot")
    f.stub.queuePatch(HcrStubPatch(
      changedFiles: @["demo_app.nim"],
      changedTypes: @[HcrStubTypeChange(typeName: "isonim.UiSlot",
                                        oldSize: 16, newSize: 24)],
      applyCodeSwap: proc() = versionA = 2))
    rbHcrApplyReload()
    check f.stub.lastOutcome.applied
    check rbHcrTypeChanged("isonim.UiSlot")
    check not rbHcrTypeChanged("isonim.SignalState")
    # A changed file and a changed type are two different questions.
    check rbHcrFileChanged("demo_app.nim")
    check not rbHcrTypeChanged("demo_app.nim")
    check not rbHcrFileChanged("isonim.UiSlot")
    teardown(f)

  test "a hook record with nil fields leaves those calls to the shim":
    # `HcrAgentHooks`: every field is optional, and a nil field means "let
    # the shim handle it". The shim answers false and applies nothing.
    let saved = hcrAgentHooks
    try:
      var asked = 0
      hcrAgentHooks = HcrAgentHooks(wantsReload: proc(): bool =
        inc asked
        true)
      check rbHcrWantsReload()
      check asked == 1
      check not rbHcrFileChanged("demo_app.nim")
      check not rbHcrTypeChanged("isonim.UiSlot")
      rbHcrApplyReload()

      hcrAgentHooks = HcrAgentHooks(
        fileChanged: proc(path: cstring): bool = true,
        typeChanged: proc(name: cstring): bool = true)
      check not rbHcrWantsReload()
      check rbHcrFileChanged("demo_app.nim")
      check rbHcrTypeChanged("isonim.UiSlot")
    finally:
      hcrAgentHooks = saved

  test "the hooks and lastReloadInfo carry the patch's files and layout changes":
    var f = newFixture()
    var seenBefore, seenAfter: HmrReloadInfo
    f.root.onBeforeReload = proc(info: HmrReloadInfo) = seenBefore = info
    f.root.onAfterReload = proc(info: HmrReloadInfo) = seenAfter = info
    f.stub.queuePatch(HcrStubPatch(
      changedFiles: @["views.nim", "model.nim"],
      changedTypes: @[HcrStubTypeChange(typeName: "isonim.UiSlot",
                                        oldSize: 16, newSize: 24)],
      applyCodeSwap: proc() = versionA = 2))
    rbHcrApplyReload()
    for info in [seenBefore, seenAfter, f.root.lastReloadInfo]:
      check info.changedFiles == @["views.nim", "model.nim"]
      check info.changedTypes.len == 1
      if info.changedTypes.len == 1:
        check info.changedTypes[0].typeName == "isonim.UiSlot"
        check info.changedTypes[0].oldSize == 16'u32
        check info.changedTypes[0].newSize == 24'u32
    check not seenBefore.codeSwapped
    check seenAfter.codeSwapped
    teardown(f)

  test "an onBeforeReload hook that raises refuses the reload and is reported":
    # Restoring into a half-saved state is how a reload blanks a surface,
    # so a failed save refuses the reload instead of committing it.
    var f = newFixture()
    let nodeABefore = slotNode(f.host, "slot-a")
    f.root.onBeforeReload = proc(info: HmrReloadInfo) =
      raise newException(IOError, "could not save state")
    f.stub.queueVersionA(2)
    rbHcrApplyReload()
    check f.root.failedReloads == 1
    check f.root.appliedReloads == 0
    check f.root.currentGeneration == 0
    check f.root.slotHash(slotA) == "hashA1"
    check slotNode(f.host, "slot-a") == nodeABefore
    check textContent(f.host).contains("A1")
    check f.errors == @["<hmr-before-hook>: could not save state"]
    check f.root.lastError != nil
    if f.root.lastError != nil:
      check f.root.lastError.msg == "could not save state"

    # Once the hook saves, the next reload applies.
    f.root.onBeforeReload = nil
    f.stub.queueSimple()
    rbHcrApplyReload()
    check f.root.appliedReloads == 1
    check textContent(f.host).contains("A2")
    teardown(f)

  test "an onAfterReload hook that raises is reported, and the reload stays applied":
    var f = newFixture()
    f.root.onAfterReload = proc(info: HmrReloadInfo) =
      raise newException(IOError, "could not restore state")
    f.stub.queueVersionA(2)
    rbHcrApplyReload()
    check f.root.appliedReloads == 1
    check f.root.failedReloads == 0
    check textContent(f.host).contains("A2")
    check f.errors == @["<hmr-after-hook>: could not restore state"]
    check f.root.lastError != nil
    if f.root.lastError != nil:
      check f.root.lastError.msg == "could not restore state"
    teardown(f)

  test "a refused registration pass is kept in lastError as well as reported":
    var f = newFixture()
    entryRaises = true
    f.stub.queueVersionA(2)
    rbHcrApplyReload()
    check f.root.failedReloads == 1
    check f.root.lastError != nil
    if f.root.lastError != nil:
      check "simulated broken ui block" in f.root.lastError.msg
    teardown(f)

  test "a refused reload rolls the generation back to where that reload started":
    var f = newFixture()
    check f.root.currentGeneration == 0
    f.stub.queueVersionA(2)
    rbHcrApplyReload()
    check f.root.currentGeneration == 1
    entryRaises = true
    f.stub.queueVersionA(3)
    rbHcrApplyReload()
    check f.root.failedReloads == 1
    check f.root.currentGeneration == 1
    check f.root.slotHash(slotA) == "hashA2"
    check textContent(f.host).contains("A2")
    teardown(f)

  test "registrations staged by a refused reload never reach a later one":
    # The refused pass staged A2 before it raised. The developer then
    # reverts the edit and the next patch puts version 1 back: slot A's
    # hash is what it was, so its node must not move.
    var f = newFixture()
    let nodeABefore = slotNode(f.host, "slot-a")
    let rendersBefore = f.mount.handle.renders
    let bodyARunsBefore = bodyARuns
    entryRaises = true
    f.stub.queueVersionA(2)
    rbHcrApplyReload()
    check f.root.failedReloads == 1
    entryRaises = false
    f.stub.queueVersionA(1)
    rbHcrApplyReload()
    check f.root.appliedReloads == 1
    check f.root.slotHash(slotA) == "hashA1"
    check slotNode(f.host, "slot-a") == nodeABefore
    check bodyARuns == bodyARunsBefore
    check f.mount.handle.renders == rendersBefore
    teardown(f)

  test "after a reload the root is at rest: the poll, a direct registration, stop":
    var f = newFixture()
    check not f.root.pumpReload()          # nothing pending
    check f.root.beforeReloads == 0
    f.stub.queueVersionA(2)
    check f.root.pumpReload()
    check f.root.appliedReloads == 1
    check textContent(f.host).contains("A2")
    check not f.root.pumpReload()
    check not f.root.reloadInFlight
    # Outside a reload a registration applies at once.
    let slotC = "demo_app.nim:50:2"
    hmrRegisterFactory(slotC, "hashC1", makeBodyB(7))
    check f.root.slotCount == 3
    check f.root.slotHash(slotC) == "hashC1"
    # The committed reload's generation survives stop: there is no open
    # reload for stop to roll back.
    check f.root.currentGeneration == 1
    teardown(f)
    check f.root.currentGeneration == 1

  test "a new hash dispatches even when the factory closure is the same one":
    # The hash decides whether a body changed, not closure equality.
    var f = newFixture()
    let body = makeBodyA(7)
    f.root.swap(slotA, "hashA-x", body)
    check textContent(f.host).contains("A7")
    let nodeBefore = slotNode(f.host, "slot-a")
    let runsBefore = bodyARuns
    let rendersBefore = f.mount.handle.renders
    f.root.swap(slotA, "hashA-y", body)
    check f.root.slotHash(slotA) == "hashA-y"
    check bodyARuns == runsBefore + 1
    check f.mount.handle.renders > rendersBefore
    check slotNode(f.host, "slot-a") != nodeBefore
    teardown(f)

  test "swap reaches its own root's mount while another root is the active one":
    var f = newFixture()
    let other = newHmrRoot(proc() = discard)
    other.start()                      # `other` is now the active root
    f.root.swap(slotA, "hashA-x", makeBodyA(8))
    check textContent(f.host).contains("A8")
    check f.mount.errors == 0
    other.stop()
    teardown(f)

  test "swap refuses a nil root and a root with no registry":
    expect ValueError:
      HmrRoot(nil).swap(slotA, "hashA-x", makeBodyA(1))
    expect ValueError:
      HmrRoot().swap(slotA, "hashA-x", makeBodyA(1))

  test "a slot's own state dies with the slot; state outside any slot survives":
    var f = newFixture()
    f.root.swap(slotB, "hashB-stateful", makeStatefulBodyB())
    check textContent(f.host).contains("B draft=draft")
    # Declared by the application itself, outside every ui block.
    let free = hmrSignalImpl[int]("demo_app.nim:5:3", 41)
    free.val = 42
    check f.root.signalCount == 3     # A's counter, B's draft, the free one

    # The developer deletes slot B: its registration and its call site.
    f.root.entry = entryWithoutSlotB
    includeSlotB = false
    f.stub.queueVersionA(9)
    rbHcrApplyReload()

    check f.root.slotCount == 1
    check f.root.signalCount == 2
    check hmrSignalImpl[int]("demo_app.nim:5:3", 0) == free
    check free.val == 42
    # B's state went with B: the same id now starts from its initial value.
    check hmrSignalImpl[string]("demo_app.nim:33:8", "fresh").val == "fresh"
    teardown(f)

  test "a slot the mount invokes during a reload outlives it, registered or not":
    # Pruning is for ui blocks deleted from the source. A slot the mount
    # invokes while the reload commits is live whether or not the entry
    # registered it; pruning it would break the mount's next render.
    var f = newFixture()
    f.root.entry = entryWithoutSlotB
    f.stub.queueVersionA(2)      # A changes, so the mount renders again
    rbHcrApplyReload()
    check f.root.appliedReloads == 1
    check f.root.slotCount == 2
    check f.root.slotHash(slotB) == "hashB1"
    f.stub.queueVersionA(3)
    rbHcrApplyReload()
    check textContent(f.host).contains("A3")
    check textContent(f.host).contains("B1")
    check f.mount.errors == 0
    teardown(f)

  test "a slot reached through hmrTouchSlot during a reload is live too":
    var f = newFixture()
    let slotC = "demo_app.nim:50:2"
    hmrRegisterFactory(slotC, "hashC1", makeBodyB(7))   # not in the entry
    let touchHost = r.createElement("touch-host")
    let touching = mountUiHot(r, touchHost, proc(): NativeWidget =
      discard hmrInvokeSlot[NativeWidget](slotA)
      hmrTouchSlot(slotC)
      r.createElement("div"))
    f.stub.queueVersionA(2)
    rbHcrApplyReload()
    check f.root.slotCount == 3
    check f.root.slotHash(slotC) == "hashC1"
    f.stub.queueVersionA(3)
    rbHcrApplyReload()
    check touching.errors == 0
    check touching.handle.renders == 3
    touching.dispose()
    teardown(f)

  test "a ui block that raises is contained at its slot and reported":
    var f = newFixture()
    f.root.swap(slotA, "hashA-good", makeBodyA(5))
    check textContent(f.host).contains("A5")
    let nodeABefore = slotNode(f.host, "slot-a")
    let rendersBefore = f.mount.handle.renders
    f.errors.setLen(0)
    f.root.swap(slotA, "hashA-broken", uiSlotFactory(proc(): NativeWidget =
      raise newException(ValueError, "broken body in slot A")))
    # The surface still shows the last good body, and the mount never saw
    # a failure: it stopped at the slot.
    check slotNode(f.host, "slot-a") == nodeABefore
    check textContent(f.host).contains("A5")
    check f.mount.handle.renders == rendersBefore
    check f.mount.errors == 0
    check f.errors == @[slotA & ": broken body in slot A"]
    check f.root.lastError != nil
    if f.root.lastError != nil:
      check f.root.lastError.msg == "broken body in slot A"
    # And the slot is not wedged: a fixed body renders.
    f.root.swap(slotA, "hashA-fixed", makeBodyA(6))
    check textContent(f.host).contains("A6")
    teardown(f)

  test "a composition root that raises keeps its last good root and is reported":
    var f = newFixture()
    var mountRaises = false
    var mountErrors: seq[string] = @[]
    let host = r.createElement("guarded-host")
    let guarded = proc(): NativeWidget =
      discard hmrInvokeSlot[NativeWidget](slotA)    # renders when A changes
      if mountRaises:
        raise newException(ValueError, "composition root failed")
      let n = r.createElement("div")
      r.setAttribute(n, "class", "guarded")
      n
    let report = proc(loc: string; err: ref Exception) =
      mountErrors.add(loc & ": " & err.msg)
    let m = mountUiHot(r, host, guarded, report)
    let marker = r.createElement("marker")
    r.appendChild(host, marker)
    let rootBefore = host.children[0]

    mountRaises = true
    f.stub.queueVersionA(2)
    rbHcrApplyReload()

    check m.errors == 1
    check mountErrors == @["<hmr-mount>: composition root failed"]
    # The surface keeps the root it had, where it had it.
    check m.handle.current == rootBefore
    check host.children == @[rootBefore, marker]
    check textContent(f.host).contains("A2")     # the healthy mount moved
    m.dispose()
    teardown(f)

  test "each hot mount is counted once, and nil arguments are refused":
    var f = newFixture()
    let mountsBefore = uiHotMounts
    let extraHost = r.createElement("extra-host")
    let extra = mountUiHot(r, extraHost, proc(): NativeWidget =
      r.createElement("div"))
    check uiHotMounts == mountsBefore + 1
    let nilFactory: proc(): NativeWidget = nil
    expect ValueError:
      discard mountUiHot(r, extraHost, nilFactory)
    expect ValueError:
      discard mountUiHot(proc(): NativeWidget = r.createElement("div"),
                         NativeRootMount[NativeWidget](nil))
    extra.dispose()
    teardown(f)

  test "registration refuses a nil factory, a nil body and a missing registry":
    var f = newFixture()
    expect ValueError:
      hmrRegisterFactory(slotA, "hashA-nil", nil)
    expect ValueError:
      discard uiSlotFactory[NativeWidget](nil)
    check f.root.slotHash(slotA) == "hashA1"
    teardown(f)
    # Stopped: there is no active registry left to act on.
    expect Defect:
      hmrRegisterFactory("demo_app.nim:60:2", "hashX", makeBodyB(1))
    expect Defect:
      discard hmrInvokeSlot[NativeWidget](slotA)
    expect Defect:
      hmrTouchSlot(slotA)
    expect ValueError:
      discard newHmrRoot(nil)

  test "a stopped root no longer serves hmrSignal state":
    var f = newFixture()
    lastSignalA.val = 5
    let counter = lastSignalA
    teardown(f)
    let after = hmrSignalImpl[int](counterId, 0)
    check after != counter
    check after.val == 0

  test "start runs the registration pass once; a failing first pass raises and registers nothing":
    var f = newFixture()
    check entryRuns == 1
    f.root.start()
    check entryRuns == 1
    teardown(f)

    resetApp()
    let stub = installHcrStub()
    entryRaises = true          # raises after staging slot A
    let root = newHmrRoot(appEntry)
    expect ValueError:
      root.start()
    check root.slotCount == 0
    check root.slotHash(slotA) == ""
    root.stop()
    stub.uninstall()

  test "a second stop is a no-op, even after another root took over":
    var f = newFixture()
    f.root.stop()
    let second = newHmrRoot(proc() = discard)
    second.start()
    check f.stub.isManaged("isonim.SignalState")
    f.root.stop()            # must not withdraw what `second` registered
    check f.stub.isManaged("isonim.SignalState")
    check f.stub.beforeCallbackCount == 1
    check f.stub.afterCallbackCount == 1
    second.stop()
    f.mount.dispose()
    f.stub.uninstall()

  test "hmrTouchSlot re-runs its caller when the slot's body changes, without building it":
    var f = newFixture()
    let slotC = "demo_app.nim:50:2"
    var bodyCRuns = 0
    hmrRegisterFactory(slotC, "hashC1", uiSlotFactory(proc(): NativeWidget =
      inc bodyCRuns
      r.createElement("div")))
    var touches = 0
    var disposeTouch: proc()
    createRoot proc(dispose: proc()) =
      disposeTouch = dispose
      createEffect proc() =
        hmrTouchSlot(slotC)
        inc touches
    check touches == 1
    f.root.swap(slotC, "hashC2", uiSlotFactory(proc(): NativeWidget =
      inc bodyCRuns
      r.createElement("div")))
    check touches == 2
    check bodyCRuns == 0
    expect Defect:
      hmrTouchSlot("demo_app.nim:999:0")
    disposeTouch()
    teardown(f)

  test "a re-declared slot keeps ONE declaration, and the registration pass runs the latest":
    let saved = declaredUiSlots
    try:
      declaredUiSlots = @[]
      var calls: seq[string] = @[]
      hmrDeclareSlot("demo_decl.nim:3:1", proc() = calls.add("v1"))
      check declaredUiSlotCount() == 1
      hmrDeclareSlot("demo_decl.nim:3:1", proc() = calls.add("v2"))
      check declaredUiSlotCount() == 1
      hmrRegisterDeclaredSlots()
      check calls == @["v2"]
      expect ValueError:
        hmrDeclareSlot("demo_decl.nim:9:1", nil)
      check declaredUiSlotCount() == 1
    finally:
      declaredUiSlots = saved

  test "a slot reached as the wrong node type, or yielding nil, raises a Defect that says so":
    var f = newFixture()
    var message = ""
    try:
      discard hmrInvokeSlot[OtherRendererNode](slotA)
    except Defect as err:
      message = err.msg
    check "different renderer type" in message
    let nilSlot = "demo_app.nim:70:2"
    hmrRegisterFactory(nilSlot, "hashNil", proc(): UiNodeRef = nil)
    message = ""
    try:
      discard hmrInvokeSlot[NativeWidget](nilSlot)
    except Defect as err:
      message = err.msg
    check "nil node" in message
    teardown(f)

  test "two hmrSignals on one source line are two pieces of state":
    var f = newFixture()
    let first = hmrSignal(1); let second = hmrSignal(2)
    check first != second
    check first.val == 1
    check second.val == 2
    teardown(f)

  test "an after-reload with no before-reload runs no registration pass and prunes nothing":
    resetApp()
    let agent = installCapturingAgent()
    try:
      let root = newHmrRoot(appEntry)
      root.start()
      check root.slotCount == 2
      var hookRuns = 0
      root.onAfterReload = proc(info: HmrReloadInfo) = inc hookRuns
      # This pass would re-register A at a new hash and drop B.
      root.entry = proc() =
        inc entryRuns
        hmrRegisterFactory(slotA, "hashA9", makeBodyA(9))
      let entryRunsBefore = entryRuns
      agent.after(nil, agent.afterData)
      check root.afterReloads == 1
      check hookRuns == 1                    # the application still hears it
      check entryRuns == entryRunsBefore     # but nothing is re-registered
      check root.slotHash(slotA) == "hashA1"
      check root.slotCount == 2
      check root.appliedReloads == 0
      check root.currentGeneration == 0
      root.stop()
    finally:
      hcrAgentHooks = nil

  test "stop between before-reload and after-reload closes the open reload":
    resetApp()
    let agent = installCapturingAgent()
    try:
      let root = newHmrRoot(appEntry)
      root.start()
      agent.before(nil, agent.beforeData)
      check root.reloadInFlight
      check root.currentGeneration == 1
      root.stop()
      check agent.after == nil                # the after half will never come
      check not root.reloadInFlight
      check root.currentGeneration == 0
    finally:
      hcrAgentHooks = nil
