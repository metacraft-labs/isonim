## A generic view builder whose `ui` block writes reactive values.
##
## Imported by `tests/test_ui_block_effects_bind_at_definition.nim`, which
## instantiates it from a module that does not import the reactive core.
##
## The block carries the three shapes the client arm of the `ui` macro wraps
## in a render effect: a dynamic attribute, a dynamic style property (one a
## renderer may write with a typed paint-only setter, and one it writes with
## the contract operation) and dynamic text. It imports the core the way an
## author of a view module does, so the only thing that differs between this
## module and the test is where the reactive core is visible.

import isonim/core/[signals, computation]
import isonim/dsl/ui

proc renderCounter*[R, E](r: R; count: Signal[int]): E =
  ## A counter whose attribute, styles and text all follow `count`.
  ui(r):
    tdiv(title = "count " & $count.val,
         color = (if count.val > 0: "red" else: "blue"),
         opacity = (if count.val > 0: "1" else: "0.5")):
      text $count.val
