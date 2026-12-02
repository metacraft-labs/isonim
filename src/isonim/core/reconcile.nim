## isonim/core/reconcile.nim
##
## Generic array reconciliation algorithm for efficient list diffing.
## Minimizes DOM mutations when reactive arrays change.
## Works with any renderer/node type that implements the RendererBackend concept.
##
## Port of dom-expressions reconcileArrays algorithm.

import platform

proc holdsExactly[R, N](renderer: R; parent: N;
                        nodes: NativeSeq[N]): bool =
  ## Whether `nodes` are all of `parent`'s children, in this order, read
  ## through the renderer (`firstChild`, then `nextSibling` from each node).
  ## Reads only. It stops at the first difference, so a parent that holds
  ## anything else, or a renderer that cannot read its tree back (it answers
  ## no node), costs one or a few reads.
  mixin `==`
  if not (renderer.firstChild(parent) == nodes[0]):
    return false
  for i in 0 ..< nodes.len - 1:
    if not (renderer.nextSibling(nodes[i]) == nodes[i + 1]):
      return false
  let after = renderer.nextSibling(nodes[nodes.len - 1])
  after == default(typeof(after))

proc reconcileArrays*[R, N](
    renderer: R;
    parent: N;
    currentNodes: var NativeSeq[N];
    newNodes: NativeSeq[N]) =
  ## Efficiently reconcile the current list of child nodes with a new list.
  ## Uses a bidirectional scan with map fallback for efficient node reordering.
  ## Modifies currentNodes in-place to match newNodes.
  ##
  ## Emptying a list: when `newNodes` is empty, the renderer has
  ## `clearChildren(parent)`, and the current nodes are exactly the parent's
  ## children in order, the parent is emptied with that one call instead of
  ## one `removeChild` per node; in a browser, one mutation instead of one per
  ## row of a long list. Whether they are is read from the tree first
  ## (`firstChild`, then `nextSibling` from each node; reads only). A parent
  ## that holds anything else, and a renderer without `clearChildren`, get
  ## one `removeChild` per node, as before, and nothing else is removed.
  ## A renderer that cannot read its tree back declares it with a
  ## `treeIsWriteOnly(renderer)` template (the frame renderer does): it is
  ## never asked, and its lists are emptied node by node with no read.

  # `mixin` so `==` / `hash` resolve at instantiation time. Required
  # for distinct-pointer node types (e.g. `CocoaElement = Id = distinct
  # pointer`) where the user-supplied `==` (borrowed from `pointer`)
  # and `hash` live in a module reachable only from the leaves, not
  # from this generic core.
  mixin `==`, hash

  let cLen = currentNodes.len
  let nLen = newNodes.len

  # Fast path: nothing to do
  if cLen == 0 and nLen == 0:
    return

  # Fast path: all new
  if cLen == 0:
    # By index: an `items` over a JS-array NativeSeq is not found when this
    # generic is instantiated from another one (`forEachKeyed`) whose caller
    # does not import nim_everywhere's collections.
    for i in 0 ..< nLen:
      renderer.appendChild(parent, newNodes[i])
    currentNodes = newNodes
    return

  # Fast path: clear all. One renderer call when the list's nodes are the
  # whole of the parent (see the doc comment); otherwise one per node.
  if nLen == 0:
    # Decided at compile time: the renderer must have the one call and the
    # two reads the check uses, and must not declare its tree write-only.
    when compiles(renderer.clearChildren(parent)) and
        compiles(renderer.firstChild(parent)) and
        compiles(renderer.nextSibling(parent)) and
        not compiles(renderer.treeIsWriteOnly):
      if holdsExactly(renderer, parent, currentNodes):
        renderer.clearChildren(parent)
        currentNodes = newNativeSeq[N]()
        return
    for i in countdown(cLen - 1, 0):
      renderer.removeChild(parent, currentNodes[i])
    currentNodes = newNativeSeq[N]()
    return

  # General case: bidirectional scan
  var
    cStart = 0
    cEnd = cLen - 1
    nStart = 0
    nEnd = nLen - 1

  # Prefix match
  while cStart <= cEnd and nStart <= nEnd and currentNodes[cStart] == newNodes[nStart]:
    inc cStart
    inc nStart

  # Suffix match
  while cStart <= cEnd and nStart <= nEnd and currentNodes[cEnd] == newNodes[nEnd]:
    dec cEnd
    dec nEnd

  # Simple cases after prefix/suffix matching
  if cStart > cEnd:
    # Only insertions remain
    if nEnd + 1 < nLen:
      let refNode = newNodes[nEnd + 1]
      for i in nStart .. nEnd:
        renderer.insertBefore(parent, newNodes[i], refNode)
    else:
      for i in nStart .. nEnd:
        renderer.appendChild(parent, newNodes[i])
    currentNodes = newNodes
    return

  if nStart > nEnd:
    # Only removals remain
    for i in cStart .. cEnd:
      renderer.removeChild(parent, currentNodes[i])
    currentNodes = newNodes
    return

  # LIS-based reconciliation for the remaining middle range.
  # Build a map from old node identity to old index
  var oldMap = newHashMap[N, int]()
  for i in cStart .. cEnd:
    oldMap[currentNodes[i]] = i

  # For each new node, look up its old index (or -1 if new)
  let rangeLen = nEnd - nStart + 1
  var
    newToOld = newNativeSeq[int](rangeLen)
    usedOld = newHashSet[int]()

  for i in 0 ..< rangeLen:
    let nNode = newNodes[nStart + i]
    if nNode in oldMap:
      newToOld[i] = oldMap[nNode]
      usedOld.incl(oldMap[nNode])
    else:
      newToOld[i] = -1

  # Remove old nodes not present in new list
  for i in cStart .. cEnd:
    if i notin usedOld:
      renderer.removeChild(parent, currentNodes[i])

  # Compute LIS of newToOld (only entries != -1) using patience sorting O(n log n).
  # Returns indices into newToOld that form the longest increasing subsequence.
  var
    tails = newNativeSeq[int]()      # tails[i] = smallest ending value of IS of length i+1
    tailIdx = newNativeSeq[int]()    # index in newToOld of that tail value
    parentLis = newNativeSeq[int](rangeLen)

  for i in 0 ..< rangeLen:
    parentLis[i] = -1

  for i in 0 ..< rangeLen:
    if newToOld[i] < 0: continue  # skip new nodes

    # Binary search for the leftmost tail >= newToOld[i]
    var lo = 0
    var hi = tails.len
    while lo < hi:
      let mid = (lo + hi) div 2
      if tails[mid] < newToOld[i]:
        lo = mid + 1
      else:
        hi = mid

    if lo == tails.len:
      tails.add(newToOld[i])
      tailIdx.add(i)
    else:
      tails[lo] = newToOld[i]
      tailIdx[lo] = i

    parentLis[i] = if lo > 0: tailIdx[lo - 1] else: -1

  # Reconstruct LIS indices into a set for O(1) lookup
  var lisSet = newHashSet[int]()
  if tailIdx.len > 0:
    var idx = tailIdx[tailIdx.len - 1]
    while idx >= 0:
      lisSet.incl(idx)
      idx = parentLis[idx]

  # Work backwards, inserting/moving only non-LIS nodes.
  # Track whether we have a valid reference node for insertBefore.
  var hasRef = nEnd + 1 < nLen
  var nextRef: N
  if hasRef:
    nextRef = newNodes[nEnd + 1]

  for i in countdown(rangeLen - 1, 0):
    let nNode = newNodes[nStart + i]
    if newToOld[i] == -1:
      # New node - insert it
      if hasRef:
        renderer.insertBefore(parent, nNode, nextRef)
      else:
        renderer.appendChild(parent, nNode)
    elif i notin lisSet:
      # Existing node not in LIS - needs to move
      renderer.removeChild(parent, nNode)
      if hasRef:
        renderer.insertBefore(parent, nNode, nextRef)
      else:
        renderer.appendChild(parent, nNode)
    # else: in LIS, already in correct relative position - skip
    nextRef = nNode
    hasRef = true

  currentNodes = newNodes
