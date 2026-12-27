## The Storybook entry point of the task demo
## (`demos/isonim-replica/src/storybook_components.nim`, which
## `just build-storybook-components` compiles to the bundle the stories
## import) compiles for JS and its task manager renders and reacts.
##
## Importing the module is the compile check: a rendering effect whose body
## yields a value (an `if`/`else` ending in `appendChild`) fails to compile
## against `createRenderEffect(fn: proc ())`. The tests then mount the task
## manager the way a story does and drive it through its own listeners.
##
## MOCK POLICY (workspace rule: every mock justified in the header). Node has
## no DOM, so `storybook_dom_shim` installs a minimal one (see its header);
## the component module, its task store, the event delegation and the
## reactive core are the real ones.

when not defined(js):
  {.error: "compile with the JS backend: nim js -d:nodejs".}

import storybook_dom_shim  # first: the component module uses `document` at init
import std/unittest
import isonim/web/dom_api
import storybook_components

proc findTags(root: Element; tag: cstring): seq[Element] {.
  importjs: "globalThis.__storybookFind(#, #)".}
proc fire(node: Element; kind: cstring) {.
  importjs: "globalThis.__storybookFire(#, #)".}
proc childCount(e: Element): int {.importjs: "#.childNodes.length".}
proc setValue(e: Element; v: cstring) {.importjs: "#.value = #".}

proc texts(root: Element; tag: cstring): seq[string] =
  for e in findTags(root, tag): result.add $e.Node.textContent

proc rowTexts(root: Element): seq[string] =
  ## The text of each task row, in order.
  for li in findTags(root, "li"): result.add $findTags(li, "span")[0].Node.textContent

proc countText(root: Element): string =
  for s in findTags(root, "span"):
    if s.className == "count": return $s.Node.textContent

suite "Storybook task manager":
  test "renders the initial tasks and reacts to its controls":
    let container = document.createElement("div")
    let dispose = mountTaskManager(container, @[cstring"alpha", cstring"beta"])
    check rowTexts(container) == @["alpha", "beta"]
    check findTags(container, "ul").len == 1
    check countText(container) == "2 items left"

    # Completing a row re-runs the list and the footer.
    fire(findTags(findTags(container, "li")[0], "input")[0], "change")
    check findTags(container, "li")[0].className == "completed"
    check findTags(container, "li")[1].className == ""
    check countText(container) == "1 item left"

    # The add form appends a row.
    let form = findTags(container, "form")[0]
    setValue(findTags(form, "input")[0], "gamma")
    fire(form, "submit")
    check rowTexts(container) == @["alpha", "beta", "gamma"]

    # Removing a row drops it from the list.
    let betaRow = findTags(container, "li")[1]
    for b in findTags(betaRow, "button"):
      if b.className == "remove": fire(b, "click")
    check rowTexts(container) == @["alpha", "gamma"]

    dispose()
    check container.childCount == 0

  test "an empty task list renders its empty message":
    let container = document.createElement("div")
    let dispose = mountTaskManager(container)
    check findTags(container, "li").len == 0
    check findTags(container, "ul").len == 0
    check texts(container, "p") == @["No tasks"]
    check findTags(container, "footer").len == 0
    dispose()
    check container.childCount == 0
