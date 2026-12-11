## NH-M3 — the shared reconciliation engine, exercised over
## ``isonim/renderers/native``'s real ``NativeWidget`` tree.
##
## MOCK POLICY (workspace rule: every mock justified in the header).
## **No mocks.** The subject is ``isonim/native/reconciler`` and the
## object under it is ``isonim/renderers/native`` — the same
## ``NativeRenderer`` / ``NativeWidget`` backend that
## ``tests/test_native_renderer.nim`` and NH-M2's gates run against.
## Nothing is stubbed between the reconciler and the widget tree.
##
## NO SKIP ARMS. Every path here is in-process Nim.
##
## ## What this file is for, given that the three SHIPPING instances live
## ## in three other repositories
##
## TUI, GPUI and Freya each get their own gate in their own repo, over
## their own node type. This one tests the ENGINE. Without it a defect in
## the shared diff would be discovered three times, in three repos, as
## three renderer bugs — and the natural repair for a renderer bug is a
## renderer-side workaround, which is how one defect becomes three
## divergent ones.
##
## ## What each block proves, and how it discriminates
##
## The claim NH-M3 makes is not "a reconcile proc exists". It is that an
## unchanged subtree is NOT TOUCHED — so every assertion here is on the
## node REFERENCE plus the renderer-call census (``ReconcileStats``),
## and never on rendered text. A subtree that was destroyed and rebuilt
## identically renders identically; text cannot see the difference, and
## seeing that difference is the entire point of a reconciler.
##
## ### The control arm
##
## ``newAlwaysReplaceReconciler`` is the plausible non-reconciler: it
## reports a fresh identity for every node, so nothing ever matches and
## every child is placed anew. It is run through the SAME predicate
## (``identityPreservedUnder``) as the real reconciler, on the same
## trees — one predicate, two subjects, which is what keeps the control
## from agreeing with itself (`Verification-Harness-Traps` §30). Each
## "preserves X" case is paired with a measured case asserting the
## control does NOT preserve X; a negative control that is never
## falsified is a self-comparison wearing a negation (§7b).

import std/[tables, strutils]
import unittest

import isonim/renderers/native
import isonim/native/reconciler
import isonim/native/reconciler_native

# ---------------------------------------------------------------------------
# Fixture builders. Real widgets, built through the real backend.
# ---------------------------------------------------------------------------

proc w(tag, key: string; text: string = ""; attrs: seq[(string, string)] = @[]):
    NativeWidget =
  let r = NativeRenderer()
  result = r.createElement(tag)
  r.setAttribute(result, IsonimKeyAttr, key)
  for (k, v) in attrs:
    r.setAttribute(result, k, v)
  if text.len > 0:
    r.setTextContent(result, text)

proc kid(parent: NativeWidget; children: varargs[NativeWidget]): NativeWidget =
  let r = NativeRenderer()
  for c in children:
    r.appendChild(parent, c)
  parent

proc buildApp(headerText, rowBText: string): NativeWidget =
  ## Three rows under a panel; the second one is the one an edit moves.
  ## Shaped so "the block that changed" and "the blocks that did not"
  ## are both present in one tree — a tree with a single child cannot
  ## distinguish "preserved the unchanged part" from "rebuilt
  ## everything", because there is no unchanged part.
  kid(w("div", "root"),
      w("h1", "header", headerText),
      kid(w("div", "rows"),
          w("div", "rowA", "alpha"),
          w("div", "rowB", rowBText),
          w("div", "rowC", "gamma")))

proc childByKey(n: NativeWidget; key: string): NativeWidget =
  for c in n.children:
    if c.attributes.getOrDefault(IsonimKeyAttr) == key: return c
  nil

proc deepChild(n: NativeWidget; path: varargs[string]): NativeWidget =
  result = n
  for key in path:
    if result == nil: return nil
    result = result.childByKey(key)

# ---------------------------------------------------------------------------
# The control arm: a reconciler that never matches anything.
# ---------------------------------------------------------------------------

var alwaysReplaceCounter = 0

proc newAlwaysReplaceReconciler(): RendererReconciler[NativeWidget] =
  ## Identical to the real instance except that `identityKey` is unique
  ## per call, so no old node is ever recognised. This is what "no
  ## reconciler" looks like from the outside: the tree is rebuilt and
  ## every assertion about surviving references must fail.
  result = newNativeWidgetReconciler()
  result.nodes.identityKey = proc(n: NativeWidget): NodeIdentity =
    inc alwaysReplaceCounter
    "unmatchable-" & $alwaysReplaceCounter

# ---------------------------------------------------------------------------
# ONE predicate, used by the rule AND by its control.
# ---------------------------------------------------------------------------

type PreservationReport = object
  rootIsSame: bool
  unchangedRowIsSame: bool
  changedRowIsSame: bool
  stats: ReconcileStats

proc identityPreservedUnder(rec: RendererReconciler[NativeWidget];
                            oldRoot, newRoot: NativeWidget): PreservationReport =
  ## Reconcile `oldRoot` against `newRoot` and report which references
  ## survived. Both the real reconciler and the always-replace control
  ## go through this, so neither can be graded on its own yardstick.
  let oldUnchanged = oldRoot.deepChild("rows", "rowA")
  let oldChanged = oldRoot.deepChild("rows", "rowB")
  doAssert oldUnchanged != nil and oldChanged != nil,
    "fixture: the pre-reload tree does not have the shape the test assumes"
  var stats = ReconcileStats()
  let survivingRoot = rec.reconcile(oldRoot, newRoot, stats)
  PreservationReport(
    rootIsSame: survivingRoot == oldRoot,
    unchangedRowIsSame:
      survivingRoot != nil and
      survivingRoot.deepChild("rows", "rowA") == oldUnchanged,
    changedRowIsSame:
      survivingRoot != nil and
      survivingRoot.deepChild("rows", "rowB") == oldChanged,
    stats: stats)

suite "NH-M3: shared native reconciler":

  test "an IDENTICAL rebuild touches the renderer zero times":
    # The load-bearing case. A reload whose ui blocks all hash the same
    # still re-runs the entry; the reconciler is what turns that into a
    # no-op at the renderer.
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = buildApp("Tasks", "beta")
    let report = rec.identityPreservedUnder(before, after)
    check report.rootIsSame
    check report.unchangedRowIsSame
    check report.changedRowIsSame
    check report.stats.touched == 0
    check report.stats.placed == 0
    check report.stats.removed == 0
    check report.stats.propUpdates == 0
    # Non-vacuity: the pass must actually have walked the tree. A
    # reconcile that returned early would also report `touched == 0`.
    # 10 = six elements (root, header, rows, rowA, rowB, rowC) plus the
    # four text nodes `setTextContent` creates under them.
    check report.stats.matched == 10

  test "CONTROL: without identity matching, the same pair rebuilds everything":
    # Measured negation of the case above, through the same predicate.
    let rec = newAlwaysReplaceReconciler()
    let before = buildApp("Tasks", "beta")
    let after = buildApp("Tasks", "beta")
    let report = rec.identityPreservedUnder(before, after)
    check not report.rootIsSame
    check not report.unchangedRowIsSame
    check not report.changedRowIsSame
    # ZERO nodes survived, against 10 in the case above — the two
    # numbers come from the same predicate over the same trees, so the
    # only difference between them is whether identity matching happened.
    check report.stats.matched == 0
    check report.stats.replaced == 1

  test "one changed leaf updates that leaf and leaves its siblings alone":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = buildApp("Tasks", "BETA!")
    let oldRowC = before.deepChild("rows", "rowC")
    let report = rec.identityPreservedUnder(before, after)

    # Identity is preserved for BOTH the changed and the unchanged row:
    # a changed body does not mean a new widget, it means the same
    # widget with new props. That is the distinction the whole milestone
    # is about.
    check report.rootIsSame
    check report.unchangedRowIsSame
    check report.changedRowIsSame
    check before.deepChild("rows", "rowC") == oldRowC

    # Exactly one prop update, and nothing structural.
    check report.stats.propUpdates == 1
    check report.stats.placed == 0
    check report.stats.removed == 0
    check report.stats.moved == 0

    # And the update actually landed on the surviving node.
    check before.deepChild("rows", "rowB").textContent.contains("BETA!")

  test "an added sibling is placed without disturbing the existing ones":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = buildApp("Tasks", "beta")
    let r = NativeRenderer()
    r.appendChild(after.childByKey("rows"), w("div", "rowD", "delta"))

    let oldRowA = before.deepChild("rows", "rowA")
    let oldRowC = before.deepChild("rows", "rowC")
    var stats = ReconcileStats()
    let surviving = rec.reconcile(before, after, stats)

    check surviving == before
    check surviving.deepChild("rows", "rowA") == oldRowA
    check surviving.deepChild("rows", "rowC") == oldRowC
    check surviving.deepChild("rows", "rowD") != nil
    check stats.placed == 1
    check stats.removed == 0
    check stats.moved == 0
    check stats.propUpdates == 0

  test "a removed sibling is removed and the rest keep their identity":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("div", "root"),
                    w("h1", "header", "Tasks"),
                    kid(w("div", "rows"),
                        w("div", "rowA", "alpha"),
                        w("div", "rowC", "gamma")))
    let oldRowA = before.deepChild("rows", "rowA")
    let oldRowC = before.deepChild("rows", "rowC")
    var stats = ReconcileStats()
    let surviving = rec.reconcile(before, after, stats)

    check surviving == before
    check surviving.deepChild("rows", "rowA") == oldRowA
    check surviving.deepChild("rows", "rowC") == oldRowC
    check surviving.deepChild("rows", "rowB") == nil
    check stats.removed == 1
    check stats.placed == 0

  test "a reordered sibling MOVES rather than being rebuilt":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("div", "root"),
                    w("h1", "header", "Tasks"),
                    kid(w("div", "rows"),
                        w("div", "rowC", "gamma"),
                        w("div", "rowA", "alpha"),
                        w("div", "rowB", "beta")))
    let oldRowC = before.deepChild("rows", "rowC")
    var stats = ReconcileStats()
    let surviving = rec.reconcile(before, after, stats)

    check surviving == before
    # The moved node is the SAME widget — which is what preserves its
    # focus/scroll state. A rebuilt-in-the-new-position node would pass
    # any assertion made on order or on text.
    check surviving.deepChild("rows", "rowC") == oldRowC
    check stats.moved >= 1
    check stats.placed == 0
    check stats.removed == 0

  test "a key reused across a KIND change is replaced, not updated":
    # `rowB` keeps its key but becomes a button. Updating in place would
    # ask the renderer to mutate a div into a button; the reconciler
    # must refuse the match.
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("div", "root"),
                    w("h1", "header", "Tasks"),
                    kid(w("div", "rows"),
                        w("div", "rowA", "alpha"),
                        w("button", "rowB", "beta"),
                        w("div", "rowC", "gamma")))
    let oldRowB = before.deepChild("rows", "rowB")
    var stats = ReconcileStats()
    let surviving = rec.reconcile(before, after, stats)

    check surviving == before
    check stats.replaced >= 1
    check surviving.deepChild("rows", "rowB") != oldRowB
    check surviving.deepChild("rows", "rowB").kind == nwkButton
    # …and its siblings still survived. A "replace" that took the whole
    # parent with it would be a rebuild wearing a narrower name.
    check surviving.deepChild("rows", "rowA") != nil
    check stats.placed == 1

  test "a root whose identity changed is swapped wholesale":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("section", "other-root"), w("h1", "header", "Settings"))
    var stats = ReconcileStats()
    let surviving = rec.reconcile(before, after, stats)
    check surviving == after
    check stats.replaced == 1

  test "an incomplete reconciler REFUSES at the seam instead of segfaulting":
    # A nil operation would otherwise surface several frames into the
    # diff, as a crash that names neither the renderer nor the operation.
    let rec = newNativeWidgetReconciler()
    rec.move = nil
    var stats = ReconcileStats()
    var raised = false
    try:
      discard rec.reconcile(buildApp("a", "b"), buildApp("a", "b"), stats)
    except ValueError as err:
      raised = true
      check err.msg.contains("move")
      check err.msg.contains("incomplete RendererReconciler")
    check raised

  test "the positional fallback keys unkeyed nodes by tag and index":
    # Documented behaviour, asserted so the cost recorded in
    # `defaultIdentityKey`'s doc comment stays true.
    check defaultIdentityKey("div", 2) == "div@2"
    let rec = newNativeWidgetReconciler()
    let r = NativeRenderer()
    let unkeyedBefore = kid(w("div", "root"), r.createElement("span"))
    let unkeyedAfter = kid(w("div", "root"), r.createElement("span"))
    let oldSpan = unkeyedBefore.children[0]
    var stats = ReconcileStats()
    let surviving = rec.reconcile(unkeyedBefore, unkeyedAfter, stats)
    check surviving == unkeyedBefore
    check surviving.children[0] == oldSpan
    check stats.touched == 0

# ---------------------------------------------------------------------------
# Edits the gates above do not make.
#
# Every case above changes ONE thing, so a pass that issued the right census
# while leaving the renderer's tree in the wrong order, or a renderer
# instance that applied a style as an attribute, stayed green. The cases
# below assert on the tree the renderer holds afterwards — order, parent
# links, attributes, styles, text — and on the census, in edits that move
# several counters at once.
# ---------------------------------------------------------------------------

proc keysOf(n: NativeWidget): seq[string] =
  ## The children's identity keys, in the order the renderer holds them.
  for c in n.children:
    result.add(c.attributes.getOrDefault(IsonimKeyAttr))

proc unkeyedRow(labels: varargs[string]): NativeWidget =
  ## A keyed root over UNKEYED spans, so the children fall back to the
  ## positional `tag@index` key.
  let r = NativeRenderer()
  result = w("div", "root")
  for label in labels:
    let s = r.createElement("span")
    r.setTextContent(s, label)
    r.appendChild(result, s)

proc literallyKeyed(key, label: string): NativeWidget =
  ## Keyed the way an app author keys a node: by the attribute's NAME,
  ## written out, rather than through `IsonimKeyAttr`.
  let r = NativeRenderer()
  result = r.createElement("li")
  r.setAttribute(result, "data-isonim-key", key)
  r.setTextContent(result, label)

suite "shared native reconciler: the tree it leaves behind":

  test "a mixed edit leaves the children in the NEW order and counts every mutation":
    # rowB removed, rowC moved to the front, rowA's text changed, rowD
    # added: one pass that moves all four counters.
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("div", "root"),
                    w("h1", "header", "Tasks"),
                    kid(w("div", "rows"),
                        w("div", "rowC", "gamma"),
                        w("div", "rowA", "ALPHA"),
                        w("div", "rowD", "delta")))
    let oldRows = before.deepChild("rows")
    let oldRowA = oldRows.childByKey("rowA")
    let oldRowB = oldRows.childByKey("rowB")
    let oldRowC = oldRows.childByKey("rowC")
    var stats = ReconcileStats()
    check rec.reconcile(before, after, stats) == before

    # The renderer's tree is in the new order, each key once, with the
    # surviving widgets in it and their parent links intact.
    check keysOf(oldRows) == @["rowC", "rowA", "rowD"]
    check oldRows.children[0] == oldRowC
    check oldRows.children[1] == oldRowA
    check textContent(oldRows) == "gammaALPHAdelta"
    for c in oldRows.children:
      check c.parent == oldRows
    check oldRowB.parent == nil

    check stats.moved == 2        # rowC 2 -> 0, rowA 0 -> 1
    check stats.placed == 1       # rowD
    check stats.removed == 1      # rowB
    check stats.propUpdates == 1  # rowA's text node
    check stats.touched == 5

  test "a node added at the FRONT is placed ahead of the survivors":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("div", "root"),
                    w("h1", "header", "Tasks"),
                    kid(w("div", "rows"),
                        w("div", "row0", "zero"),
                        w("div", "rowA", "alpha"),
                        w("div", "rowB", "beta"),
                        w("div", "rowC", "gamma")))
    let oldRows = before.deepChild("rows")
    let survivors = oldRows.children
    var stats = ReconcileStats()
    discard rec.reconcile(before, after, stats)
    check keysOf(oldRows) == @["row0", "rowA", "rowB", "rowC"]
    check oldRows.children[1 .. 3] == survivors
    check stats.placed == 1
    check stats.removed == 0
    check stats.propUpdates == 0

  test "the census prints every counter under its own name":
    let s = ReconcileStats(matched: 1, placed: 2, moved: 3, removed: 4,
                           propUpdates: 5, replaced: 6)
    let printed = $s
    for (name, value) in [("matched", 1), ("placed", 2), ("moved", 3),
                          ("removed", 4), ("propUpdates", 5), ("replaced", 6)]:
      check (name & ": " & $value) in printed
    # `touched` is the renderer mutations only: `matched` and `replaced`
    # are outcomes, not calls.
    check s.touched == 2 + 3 + 4 + 5

  test "validate names EACH missing operation, and refuses a nil reconciler or record":
    for op in ["nodes.identityKey", "nodes.kind", "nodes.children",
               "nodes.properties", "placeAt", "move", "remove", "updateProps"]:
      let rec = newNativeWidgetReconciler()
      case op
      of "nodes.identityKey": rec.nodes.identityKey = nil
      of "nodes.kind": rec.nodes.kind = nil
      of "nodes.children": rec.nodes.children = nil
      of "nodes.properties": rec.nodes.properties = nil
      of "placeAt": rec.placeAt = nil
      of "move": rec.move = nil
      of "remove": rec.remove = nil
      of "updateProps": rec.updateProps = nil
      else: doAssert false, "unknown operation " & op
      var message = ""
      try:
        rec.validate()
      except ValueError as err:
        message = err.msg
      check ("missing " & op & ".") in message

    var nilMessage = ""
    try:
      validate(RendererReconciler[NativeWidget](nil))
    except ValueError as err:
      nilMessage = err.msg
    check "nil RendererReconciler" in nilMessage

    let noRecord = newNativeWidgetReconciler()
    noRecord.nodes = nil
    var recordMessage = ""
    try:
      noRecord.validate()
    except ValueError as err:
      recordMessage = err.msg
    check "nodes is nil" in recordMessage

  test "a prop that was ADDED, RENAMED or DROPPED reaches the surviving node":
    let rec = newNativeWidgetReconciler()
    let before = kid(w("div", "root"),
                     w("div", "added"),
                     w("div", "renamed", attrs = @[("title", "x")]),
                     w("div", "dropped", attrs = @[("class", "hot")]))
    let after = kid(w("div", "root"),
                    w("div", "added", attrs = @[("class", "hot")]),
                    w("div", "renamed", attrs = @[("role", "x")]),
                    w("div", "dropped"))
    let added = before.childByKey("added")
    let renamed = before.childByKey("renamed")
    let dropped = before.childByKey("dropped")
    var stats = ReconcileStats()
    check rec.reconcile(before, after, stats) == before
    check keysOf(before) == @["added", "renamed", "dropped"]
    check before.childByKey("added") == added
    check added.attributes.getOrDefault("class") == "hot"
    check renamed.attributes.getOrDefault("role") == "x"
    check not renamed.attributes.hasKey("title")
    check not dropped.attributes.hasKey("class")
    check stats.propUpdates == 3
    check stats.placed == 0
    check stats.removed == 0

  test "of two old siblings sharing a key, the FIRST is the match":
    # Duplicate keys are an author error; the documented tie-break keeps
    # the pass deterministic.
    let rec = newNativeWidgetReconciler()
    let before = kid(w("div", "root"), w("div", "dup", "one"), w("div", "dup", "two"))
    let after = kid(w("div", "root"), w("div", "dup", "one"))
    let first = before.children[0]
    let second = before.children[1]
    var stats = ReconcileStats()
    discard rec.reconcile(before, after, stats)
    check before.children == @[first]
    check textContent(before) == "one"
    check second.parent == nil
    check stats.removed == 1
    check stats.moved == 0
    check stats.propUpdates == 0

  test "reconcileChildren returns the survivors and the placed nodes, in the new order":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let oldRows = before.deepChild("rows")
    let oldKids = oldRows.children
    let oldRowA = oldRows.childByKey("rowA")
    let oldRowC = oldRows.childByKey("rowC")
    let newRows = kid(w("div", "rows"),
                      w("div", "rowC", "gamma"),
                      w("div", "rowD", "delta"),
                      w("div", "rowA", "alpha"))
    let newKids = newRows.children
    let newRowD = newRows.childByKey("rowD")
    var stats = ReconcileStats()
    let list = rec.reconcileChildren(oldRows, oldKids, newKids, stats)
    check list == @[oldRowC, newRowD, oldRowA]
    check oldRows.children == list

  test "a ROOT that keeps its key but changes kind is replaced, not updated":
    # `div` and `section` are both panels; the tag is what changed.
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let after = kid(w("section", "root"), w("h1", "header", "Tasks"))
    var stats = ReconcileStats()
    check rec.reconcile(before, after, stats) == after
    check stats.replaced == 1
    check stats.matched == 0
    check stats.touched == 0
    check before.children.len == 2   # the old tree was not rewritten

  test "the stats-free reconcile returns the same survivor as the counted one":
    let rec = newNativeWidgetReconciler()
    let before = buildApp("Tasks", "beta")
    let oldRowB = before.deepChild("rows", "rowB")
    check rec.reconcile(before, buildApp("Tasks", "BETA!")) == before
    check before.deepChild("rows", "rowB") == oldRowB
    check textContent(oldRowB) == "BETA!"
    let other = kid(w("section", "other-root"))
    check rec.reconcile(before, other) == other

  test "unkeyed siblings of one tag are told apart by their position":
    let rec = newNativeWidgetReconciler()
    let before = unkeyedRow("a", "b", "c")
    let after = unkeyedRow("a", "b", "c")
    let spans = before.children
    var stats = ReconcileStats()
    check rec.reconcile(before, after, stats) == before
    check before.children == spans
    check textContent(before) == "abc"
    check stats.touched == 0
    check stats.matched == 7   # the root, three spans and their text nodes

  test "the identity key is read from the attribute an author writes":
    let rec = newNativeWidgetReconciler()
    let before = kid(w("ul", "list"), literallyKeyed("x", "ex"),
                     literallyKeyed("y", "why"))
    let after = kid(w("ul", "list"), literallyKeyed("y", "why"),
                    literallyKeyed("x", "ex"))
    let oldX = before.children[0]
    let oldY = before.children[1]
    var stats = ReconcileStats()
    discard rec.reconcile(before, after, stats)
    check before.children == @[oldY, oldX]
    check textContent(before) == "whyex"
    check stats.propUpdates == 0
    check stats.placed == 0

  test "the identity key is never treated as a property of the node":
    # Observable only where an explicit key spells the other side's
    # positional key: the nodes match, and the key is not a prop to sync.
    let rec = newNativeWidgetReconciler()
    let r = NativeRenderer()
    let before = kid(w("div", "root"), r.createElement("span"))
    let after = kid(w("div", "root"), w("span", defaultIdentityKey("span", 0)))
    let span = before.children[0]
    var stats = ReconcileStats()
    discard rec.reconcile(before, after, stats)
    check before.children == @[span]
    check stats.touched == 0

  test "a STYLE change is applied as a style, under its own name":
    let rec = newNativeWidgetReconciler()
    let r = NativeRenderer()
    let before = w("div", "root")
    r.setStyle(before, "color", "red")
    let after = w("div", "root")
    r.setStyle(after, "color", "blue")
    var stats = ReconcileStats()
    check rec.reconcile(before, after, stats) == before
    check stats.propUpdates == 1
    check before.styles.getOrDefault("color") == "blue"
    check before.styles.len == 1
    check before.attributes.len == 1   # the identity key, and nothing else

  test "a text node whose text was emptied is cleared, not left stale":
    let rec = newNativeWidgetReconciler()
    let r = NativeRenderer()
    let before = kid(w("div", "root"), r.createTextNode("stale"))
    let after = kid(w("div", "root"), r.createTextNode(""))
    let oldText = before.children[0]
    var stats = ReconcileStats()
    discard rec.reconcile(before, after, stats)
    check before.children == @[oldText]
    check oldText.text == ""
    check stats.propUpdates == 1

  test "a prop update leaves an unchanged input value alone":
    # An input carries its value as text. Re-setting text on a non-text
    # widget replaces its children with a text node, so the value must be
    # written only when it changed.
    let rec = newNativeWidgetReconciler()
    let before = kid(w("div", "root"),
                     w("input", "field", attrs = @[("value", "draft"), ("class", "a")]))
    let after = kid(w("div", "root"),
                    w("input", "field", attrs = @[("value", "draft"), ("class", "b")]))
    let input = before.children[0]
    var stats = ReconcileStats()
    discard rec.reconcile(before, after, stats)
    check before.children == @[input]
    check input.attributes.getOrDefault("class") == "b"
    check input.text == "draft"
    check input.children.len == 0
    # One renderer call, for the class. Rewriting the unchanged value would
    # give the input a text child that the child pass then has to remove.
    check stats.propUpdates == 1
    check stats.removed == 0
    check stats.touched == 1
