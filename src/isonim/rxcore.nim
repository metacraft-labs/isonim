## rxcore — the adapter seam between IsoNim's reactive core and renderers.
##
## Renderers import only this module, never core/* directly.
## This provides a stable, minimal API surface for renderer implementations.

import isonim/core/[owner, computation, batch, graph, signals]

# Re-export core types and procs that renderers need
export owner.createRoot, owner.createDetachedRoot, owner.onCleanup, owner.getOwner, owner.runWithOwner
export signals.createSignal, signals.val, signals.`val=`, signals.update
export computation.createEffect, computation.createRenderEffect, computation.createMemo
export batch.batch, batch.untrack
export graph.OwnerBase

# ---- Renderer-facing convenience wrappers ----

proc root*(fn: proc(dispose: proc())) =
  ## Creates a reactive root (wraps createRoot). Void variant.
  createRoot(fn)

proc effect*(fn: proc()) =
  ## Creates a render effect (synchronous, used by renderers).
  createRenderEffect(fn)

proc memo*[T](fn: proc(): T): proc(): T =
  ## Creates a memoized accessor (wraps createMemo).
  ## Returns a closure that reads the memo value.
  let m = createMemo(fn)
  return proc(): T = m.val

proc createComponent*[P, R](comp: proc(props: P): R; props: P): R =
  ## Invokes a component function under untrack with proper owner tracking.
  ## Components don't track their own props -- only their body does.
  untrack(proc(): R = comp(props))

proc mergeProps*[T](base: T; overrides: T): T =
  ## Merges two property objects. Simple shallow merge for now.
  ## Server version may differ (added in SSR milestone).
  # For now, overrides take full precedence
  result = overrides

# Shared hydration config
type
  HydrationContext* = ref object
    ## Where the client is in the server's hydration keys while it hydrates:
    ## each element built takes the next key, `id` followed by the count.
    id*: string
      ## The prefix of the keys counted under this context ("" for the
      ## page, or a boundary's namespace).
    count*: int
      ## How many keys have been taken; the next key ends in `count + 1`.
    noHydrate*: bool
      ## Reserved for a part built without adopting the server's elements;
      ## no renderer reads it yet.

when defined(js):
  import std/jsffi

  type
    HydrationRegistry* = ref object
      ## Map of hydration key -> DOM node. JS Map under the hood.
      map*: JsObject
        ## The JS `Map` itself.

    HydrationEvent* = array[2, JsObject]
      ## An `[element, event]` pair captured before hydration completes.

    SharedConfig* = object
      ## The hydration state shared by the renderer and the components on
      ## the client (one per page, `sharedConfig`).
      context*: HydrationContext
        ## The current key context while `hydrate` runs, nil otherwise (so
        ## nil means: not hydrating).
      registry*: HydrationRegistry
        ## The server's elements by hydration key, gathered from the page.
      completed*: JsObject  ## WeakSet of completed elements
      events*: JsObject     ## Array of [element, event] pairs
      done*: bool
        ## True once hydration has finished.
      gather*: proc(root: cstring)
        ## Gathers the server's keyed elements under `root` into `registry`.
      load*: proc(id: cstring): JsObject
        ## The resource data the server sent under `id`.
      has*: proc(id: cstring): bool
        ## Whether the server sent resource data under `id`.

  proc newHydrationRegistry*(): HydrationRegistry =
    ## An empty registry.
    result = HydrationRegistry()
    {.emit: [result.map, " = new Map();"].}

  proc get*(r: HydrationRegistry, key: cstring): JsObject =
    ## The element registered under `key`, or `undefined`.
    var res: JsObject
    {.emit: [res, " = ", r.map, ".get(", key, ");"].}
    return res

  proc set*(r: HydrationRegistry, key: cstring, value: JsObject) =
    ## Registers `value` under `key`, replacing an earlier one.
    {.emit: [r.map, ".set(", key, ", ", value, ");"].}

  proc has*(r: HydrationRegistry, key: cstring): bool =
    ## Whether an element is registered under `key`.
    {.emit: [result, " = ", r.map, ".has(", key, ");"].}

  proc delete*(r: HydrationRegistry, key: cstring) =
    ## Removes the element registered under `key` (an adopted element is
    ## removed, so it is never adopted twice).
    {.emit: [r.map, ".delete(", key, ");"].}

else:
  type
    SharedConfig* = object
      ## The hydration state; on the server only the key context.
      context*: HydrationContext
        ## The current key context while hydrating, nil otherwise.

var sharedConfig*: SharedConfig
  ## The hydration state of this page (see `SharedConfig`).

proc isHydrating*(): bool =
  ## Returns true if we are currently in a hydration context.
  sharedConfig.context != nil

proc getHydrationKey*(): cstring =
  ## Returns the current hydration key based on context id and count.
  ## Matches ssrHydrationKey() which increments before returning,
  ## so keys are 1-based: "1", "2", "3", ...
  if sharedConfig.context == nil:
    return cstring""
  let ctx = sharedConfig.context
  inc ctx.count
  let key = ctx.id & $ctx.count
  return cstring(key)

# ---- The split effect (compute and apply) ----
# Declared last, so that the generated names of the symbols above do not
# change for renderers that do not use it.

import isonim/core/split_effect
export split_effect.EffectCleanup, graph.ErrorHandler

proc splitEffect*[T](compute: proc(): T; apply: proc(value: T): EffectCleanup;
                     skipInitial = false) =
  ## An effect in two parts (`core/split_effect.createSplitEffect`):
  ## `compute` runs tracked and may wait or raise; `apply` runs untracked
  ## with its value, only when compute returned. One effect, like `effect`.
  createSplitEffect(compute, apply, skipInitial)

proc splitEffectWithErrorArm*[T](compute: proc(): T;
                                 apply: proc(value: T): EffectCleanup;
                                 onError: ErrorHandler; skipInitial = false) =
  ## `splitEffect` with an error arm
  ## (`core/split_effect.createSplitEffectWithErrorArm`): the effect's
  ## errors go to `onError` before the handlers above it.
  createSplitEffectWithErrorArm(compute, apply, onError, skipInitial)
