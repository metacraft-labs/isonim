## isonim/core/loading.nim
##
## The loading boundary: the logic every renderer's `Loading` component
## shares. It decides, from what the reads under it report, whether the
## boundary's place shows its content or its fallback; the renderer only
## puts the node it is given in that place (`placeIn` does that for any
## renderer with the usual `appendChild`, `insertBefore` and `removeChild`).
##
## What it decides:
##
## - *Not ready: the fallback.* A read that needs a value that has not
##   arrived (`read` of an async value that is loading, with no answer and
##   no placeholder) raises a wait (`NotReadyError`) instead of returning a
##   made-up value. The nearest loading boundary above the read takes it and
##   shows its fallback, until every computation under it that waited has
##   run again without waiting. The content is built once and stays alive
##   behind the fallback, so it shows, the same nodes, as soon as the value
##   arrives.
## - *Asked again: the content stays.* A read of a value that already shows
##   an answer does not wait while a new question for it is in flight
##   (`pending`, or a refresh): it returns the answer shown, so the content
##   stays visible and the fallback is not built again.
## - *A failure is not a wait.* A read of a value whose question failed
##   raises the failure as an ordinary error, which the boundary passes on:
##   it goes to the nearest error handler above (an error boundary), and is
##   never shown as the loading fallback.
## - *The nearest boundary.* A boundary inside another takes the waits of
##   the reads under it; the outer one sees none of them. Error handlers
##   between a read and its boundary (`onError`, an effect's error arm, an
##   error boundary) pass a wait on, untouched.
## - *A read in the body itself.* When `body` raises a wait while it is
##   being built (a read made once, at construction, outside any
##   computation), there is no content yet: the boundary shows the fallback
##   and builds the body again once the value it waited for is no longer
##   loading.
##
## With no loading boundary above it, a wait is an ordinary unhandled error:
## a read that needs a value fails where nothing would show a fallback.
##
## Why waits travel as errors: a computation that cannot have its value
## stops at the read, so it never renders a made-up value, and the core
## already tells the handlers above a computation when it next runs without
## failing, which is exactly when the wait is over; the boundary needs no
## subscription of its own to the values read under it.
##
## Lifetime and limits. Call it under an owner (a component's root): the
## content, the fallback and everything they create belong to that owner
## and end with it, after which nothing the boundary started writes to the
## tree. Like the error boundary, coming back needs a recovery: if the only
## waiting computation is disposed (a branch removed) rather than run
## again, the fallback stays until something under the boundary waits and
## resumes, or the boundary is disposed. A wait raised by the body with no
## way to tell when it is over (a `NotReadyError` without `waiting`) keeps
## the fallback until the boundary is disposed.
##
## Generic over the node type, so a server renderer can use it with a
## string as the node (`isonim/ssr/loading`). Not yet a stable API.

import std/typetraits

import graph, owner, computation

proc loadingBoundary*[N](body: proc(): N; fallback: proc(): N;
                         display: proc(node: N)) =
  ## Builds `body` and shows, through `display`, either its content or
  ## `fallback`'s node in the boundary's place (see the module
  ## documentation): the fallback while a read under the boundary waits for
  ## a value (`NotReadyError`), the content otherwise. `display` is called
  ## with the node that is to take the boundary's place each time it
  ## changes, starting with the first; the previous node it was given leaves
  ## that place. The fallback is built each time it is shown, in its own
  ## root, and disposed when the content shows again; a wait or an error
  ## raised by the fallback goes to the handlers above this boundary. An
  ## error raised by `body` other than a wait propagates to the caller, as
  ## any component's construction error does. Not yet a stable API.
  let boundaryOwner = getOwner()
  var content: N
  var hasContent = false
  var showingContent = false
  var showingFallback = false
  var rendering = false
  var waiting: seq[ComputationBase]
    # The computations under the body whose last run raised a wait.
  var disposeBody, disposeFallback: proc()
  var retryWait: proc(): bool
    # Set while the body itself raised a wait: true while it still waits.

  proc releaseFallback() =
    # Call, then clear (see `errorBoundary`: a local copy cleared first can
    # be freed before the call under ARC/ORC).
    if not disposeFallback.isNil:
      disposeFallback()
      disposeFallback = nil

  proc showFallback() =
    if showingFallback: return
    var node: N
    # In the boundary's owner, not the body's root: a wait or an error of
    # the fallback goes to the handlers above this boundary.
    runWithOwner(boundaryOwner, proc() =
      createRoot proc(dispose: proc()) =
        disposeFallback = dispose
        node = fallback())
    showingFallback = true
    showingContent = false
    display(node)

  proc showContent() =
    if showingContent or not hasContent: return
    releaseFallback()
    showingFallback = false
    showingContent = true
    display(content)

  let box = ErrorBox(handler: proc(err: ref CatchableError;
                                   source: ComputationBase) =
    # `source` reports again (a wait, an error or a recovery), so its last
    # entry is stale; a computation disposed while it waited never resumes.
    var i = 0
    while i < waiting.len:
      if waiting[i].fn == nil or waiting[i] == source: waiting.del(i)
      else: inc i
    if err != nil and err of NotReadyError:
      waiting.add source
      if not rendering: showFallback()
    else:
      # A recovery, or a failure: either way `source` no longer waits.
      if waiting.len == 0 and not rendering: showContent()
      # A failure is not this boundary's: it goes on to the handlers above.
      if err != nil: raise err)

  proc mount() =
    ## Build the body in its own root under the boundary's owner, then show
    ## the content or the fallback.
    var wait: ref NotReadyError
    rendering = true
    try:
      runWithOwner(boundaryOwner, proc() =
        createRoot proc(dispose: proc()) =
          disposeBody = dispose
          setErrorBox(getOwner(), box)
          content = body()
          hasContent = true)
    except NotReadyError as e:
      wait = e
    except CatchableError:
      rendering = false
      if not disposeBody.isNil:
        disposeBody()
        disposeBody = nil
      raise
    rendering = false
    if wait != nil:
      # Nothing to come back to: build the body again once the value it
      # waited for is no longer loading.
      if not disposeBody.isNil:
        disposeBody()
        disposeBody = nil
      waiting.setLen(0)
      retryWait = wait.waiting
      showFallback()
    elif waiting.len > 0:
      showFallback()
    else:
      showContent()

  mount()
  if retryWait != nil:
    # One computation per boundary, under its owner, that tracks what the
    # body last waited for. `mount` builds the body in the boundary's owner,
    # not in this computation, so a re-run here does not dispose it.
    runWithOwner(boundaryOwner, proc() =
      createRenderEffect proc() =
        while retryWait != nil and not retryWait():
          retryWait = nil
          mount())

proc sameNode[N](a, b: N): bool {.inline.} =
  ## Whether `a` and `b` are the same node. A renderer's node type may be a
  ## `distinct` handle without its own `==` (Cocoa's and UIKit's are a
  ## distinct Objective-C object pointer), so the handles are compared as
  ## their base type: a ref or a pointer, compared by identity.
  when N is distinct:
    distinctBase(N)(a) == distinctBase(N)(b)
  else:
    a == b

proc placeIn*[R, N](renderer: R; parent: N): proc(node: N) =
  ## The `display` of `loadingBoundary` for a renderer with the usual tree
  ## operations: the first node is appended to `parent`, and each later one
  ## takes the place of the node shown before it (inserted before it, which
  ## is then removed), so the boundary keeps its place among its siblings.
  ## A node taking its own place keeps it: displaying the node already shown
  ## (for example a fallback that is the content node itself) changes
  ## nothing.
  ##
  ## It is the renderer's placement step, shared by both boundaries: the
  ## error boundary (`isonim/dsl/components`) calls `placeIn(renderer,
  ## parent)` itself, and a renderer's `Loading` passes it to
  ## `loadingBoundary`. The steps above suit a renderer on which a node
  ## taken out of the tree survives until it is put back. A renderer on
  ## which it does not (a native backend that drops a detached subtree at
  ## the end of a frame) defines its own `placeIn` for its renderer and
  ## node types, which overload resolution prefers to this generic one;
  ## both boundaries then use it. Such a step must show each node it is
  ## given in the boundary's place, where this one would, and keep the
  ## node that leaves it alive, because a boundary shows its content
  ## again, the same nodes; a fallback is never shown twice (it is built
  ## anew each time). It is made under the boundary's owner, so a cleanup
  ## it registers (`onCleanup`) runs when the boundary ends.
  mixin appendChild, insertBefore, removeChild
  var shown: N
  var hasShown = false
  result = proc(node: N) =
    if hasShown and sameNode(node, shown):
      # Inserting a node before itself and then removing the reference
      # would take the node out of the tree while `shown` still names it.
      return
    if hasShown:
      renderer.insertBefore(parent, node, shown)
      renderer.removeChild(parent, shown)
    else:
      renderer.appendChild(parent, node)
    shown = node
    hasShown = true
