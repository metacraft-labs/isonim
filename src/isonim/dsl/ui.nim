## isonim/dsl/ui.nim
##
## ui macro — Karax-style HTML DSL entry point.
## Transforms a DSL block into target-specific code at compile time.
##
## Three output modes:
##
## - ``ui(renderer): body`` — client mode. Creates a reactive element tree
##   via the renderer API (createElement, setAttribute, appendChild, etc.).
##   Dynamic attributes and text are wrapped in ``createRenderEffect`` for
##   fine-grained reactivity. Event handlers are attached via addEventListener;
##   an ``on*`` attribute whose value is a ``string`` is an inline handler and
##   is set as an attribute instead (see "Inline event-handler attributes").
##
## - ``ui: body`` — SSR string mode. Generates HTML via string concatenation
##   (``&`` operator chains). Nim's compiler already folds adjacent string
##   literals and optimises the concatenation in native code, so no
##   additional coalescing is needed here.
##
## - ``uiWrite(stream): body`` — streaming SSR mode. Emits ``stream.write()``
##   calls for each HTML fragment. Uses an intermediate representation
##   (``StreamOp``) with a coalescing pass that merges adjacent static
##   string writes into a single call. This IR-based pipeline is specific
##   to the streaming path because ``stream.write()`` calls are individually
##   costly (function call overhead) and benefit from batching, unlike
##   string concatenation which the Nim compiler handles, or element
##   creation which has no meaningful merge semantics.
##
## Under `-d:isonimEditor` the client arm gains a fourth behaviour rather than
## a fourth entry point: an authored literal in PROJECT code compiles into a
## cell the editor can write (`editor/editable_cells`), so an edit reaches the
## DOM through the framework's own reactivity instead of through a mechanism
## maintained beside it. Framework code is excluded by `isFrameworkBlock`,
## because the editor's own chrome is client-mode DSL in the same build and is
## not the document being edited.
##
## The three backends intentionally have separate codegen implementations
## rather than sharing an IR, because they have fundamentally different
## output structures:
## - String mode produces expression trees (``a & b & c``)
## - Client mode produces statement sequences with reactive effects
## - Stream mode produces flat write calls that benefit from coalescing
##
## Sharing an IR would add complexity without benefit — each backend's
## optimisations are specific to its output target.

import std/[macros, os, strutils]
import transform
import tailwind
import vocabulary
import ./scene_graph
import ./style_provenance
import ./style_binding
import ./stable_ids
import ./templates
import ./private/input_privacy_policy
# Bound, not left for the caller to import: every element of a `ui:` block
# asks for its hydration key, and a consumer that never hydrates should not
# have to know the module exists.
import ../ssr/markers
# Bound for the same reason: the client arm wraps every dynamic attribute,
# style and text in `createRenderEffect`, and emits it bound to this import.
# A `ui` block in a generic builder expands only when the builder is
# instantiated (the macro name is overloaded, so the generic pass cannot
# expand it early), and an identifier it left unbound would then be looked up
# in the INSTANTIATING module, which need not have imported the core at all.
# Only the client arm uses it; the SSR and streaming arms emit no effects.
import ../core/computation

proc recordDirective(value: bool): string =
  ## A typed privacy directive: false is explicit, never HTML presence.
  if value: "true" else: "false"

var gensymCounter {.compileTime.} = 0

const frameworkSourceRoot = block:
  ## isonim's own source tree, derived from this file's location.
  ##
  ## `ui.nim` lives at `<root>/src/isonim/dsl/ui.nim`, so three parents up is
  ## `<root>/src/isonim` -- everything the framework itself is made of, and
  ## nothing a project writes.
  const here = currentSourcePath().replace('\\', '/')
  here.parentDir().parentDir()

proc isFrameworkBlock(node: NimNode): bool {.compileTime.} =
  ## Is this ui block part of the FRAMEWORK rather than the project?
  ##
  ## The editor is an IsoNim application, so its chrome is client-mode DSL
  ## compiled into the same `nim js` invocation as the project it edits. Both
  ## reach this macro and only one of them is the user's document: a toolbar
  ## button is not something the user edits, and compiling its label into a
  ## writable cell is at best waste and at worst an invitation to change the
  ## editor by accident.
  ##
  ## A PREFIX test on the directory, not a substring test on the name. A
  ## project may well have `isonim` in its own path -- the pilot this was built
  ## against lives at `web-site-prototypes/grip/isonim/src/pages/home.nim` --
  ## and a substring test would classify it as framework code and silently
  ## leave it uneditable.
  ##
  ## Derived from `currentSourcePath()` rather than configured, so it stays
  ## true for a vendored copy, a nimble install or a sibling checkout without
  ## anything being declared anywhere.
  let file = node.lineInfoObj.filename.replace('\\', '/')
  file.startsWith(frameworkSourceRoot & "/")

proc attrNameStr(node: NimNode): string {.compileTime.} =
  ## Extract an attribute name from an attribute key node.
  ##
  ## Handles:
  ## - `nnkIdent` — plain identifier (e.g. `class = ...`)
  ## - `nnkSym` — already-resolved symbol (can appear when an attribute
  ##   name happens to match an ident in scope, or after template
  ##   expansion in a typed context)
  ## - `nnkAccQuoted` — backtick-escaped identifier composed of several
  ##   tokens (e.g. `\`data-label\` = ...`); each inner token is
  ##   recursively resolved
  ## - `nnkOpenSymChoice` / `nnkClosedSymChoice` — when an attribute
  ##   name collides with an overloaded system identifier (e.g.
  ##   `min`, `max`); the underlying name is read from the first
  ##   child symbol (all choices share the same identifier name)
  case node.kind
  of nnkIdent, nnkSym:
    result = node.strVal
  of nnkAccQuoted:
    # Inner tokens may themselves be Idents, Syms, or sym choices.
    result = ""
    for child in node:
      result.add attrNameStr(child)
  of nnkOpenSymChoice, nnkClosedSymChoice:
    result = attrNameStr(node[0])
  of nnkStrLit:
    # Some Nim parser paths wrap accent-quoted multi-token names in a
    # string literal (e.g. when reaching a hyphenated identifier in a
    # template parameter that already coalesced the tokens).
    result = node.strVal
  else:
    error("DSL attribute name must be an ident, accent-quoted ident, or " &
          "(open|closed) sym choice; got " & $node.kind, node)

proc explicitPublicPrivacy(node: NimNode; tag: string): InputPrivacy {.compileTime.} =
  ## Only this authored branch is activated until sensitive sinks are ready.
  ## Validate the entire element before any backend-specific emission occurs.
  for i in 1 ..< node.len:
    let arg = node[i]
    if arg.kind == nnkExprEqExpr and arg[0].kind != nnkRefTy and
        attrNameStr(arg[0]).toLowerAscii == "public":
      return inputPrivacy(node, tag, attrNameStr)
  ipNone

proc isHydrationFlag(attrName: string): bool {.compileTime.} =
  ## `hydrate = true` / `needsId = true`: not an attribute, a request for a
  ## hydration key on the server (ssr/markers.nim).
  attrName == "hydrate" or attrName == "needsId"

proc genName(prefix: string): NimNode {.compileTime.} =
  inc gensymCounter
  result = ident(prefix & $gensymCounter)

# ---------------------------------------------------------------------------
# Inline event-handler attributes
# ---------------------------------------------------------------------------
#
# An `on*` attribute is classified by the TYPE of its value, not by its
# syntax. A proc or closure is an event listener: `addEventListener` on the
# client, nothing in server markup, since a listener cannot be serialised. A
# `string` is the HTML inline handler (`onsubmit="return confirm(…)"`), an
# attribute like any other: written, attribute-escaped, by the server
# backends and set with `setAttribute` by the client. So a page rendered only
# on the server can carry one, and a hydrating client sets the same
# attribute (a no-op on the adopted element) instead of binding a listener.
#
# The macro sees untyped syntax, so for anything but a string literal the
# decision is emitted into the generated code (`whenStringTyped`) and made by
# the compiler once the value has a type. A value whose type cannot be
# computed on its own -- a sugar lambda `(ev) => …` whose parameter type is
# inferred from the renderer's `addEventListener` overloads -- fails the
# `compiles` probe and stays a listener, so every handler that compiled
# before still compiles to the same listener.
#
# The DSL never builds script source: the value is escaped for the HTML
# attribute only. Escaping for HTML does not make data safe inside a
# JavaScript string inside the attribute, so data belongs in a `data-*`
# attribute that a constant handler reads (`this.dataset.url`).

proc isStringLiteral(node: NimNode): bool {.compileTime.} =
  node.kind in {nnkStrLit, nnkRStrLit, nnkTripleStrLit}

proc whenStringTyped(value, asString, otherwise: NimNode): NimNode {.compileTime.} =
  ## `asString` when `value` has type `string`, else `otherwise`:
  ##
  ##   when compiles(typeof(value)):
  ##     when typeof(value) is string: asString
  ##     else: otherwise
  ##   else: otherwise
  ##
  ## Usable as a statement and as an expression (both branches must then be
  ## expressions of one type). `value` is only typed here, never evaluated:
  ## the branch that is kept evaluates it once.
  let probe = newCall(ident"typeof", value.copyNimTree)
  let inner = nnkWhenStmt.newTree(
    nnkElifBranch.newTree(infix(probe.copyNimTree, "is", ident"string"), asString),
    nnkElse.newTree(otherwise.copyNimTree))
  nnkWhenStmt.newTree(
    nnkElifBranch.newTree(newCall(ident"compiles", probe), inner),
    nnkElse.newTree(otherwise))

# ---------------------------------------------------------------------------
# Fragments and the doctype
# ---------------------------------------------------------------------------
#
# `fragment:` is a node whose block holds children and nothing else: it has
# no element, takes no hydration key, and renders its children where it
# stands. Its block is an element body (control flow, `let` / `var`), so
# markup with several roots needs no wrapper and no second walk of the
# DSL. Keys follow document order through it exactly as through the body of
# an element, because the same child walk renders it.
#
# - String and stream modes: anywhere a child may appear, and as the only
#   top-level node of a block, which then evaluates to the children's markup.
# - Client mode: anywhere a child may appear, appending its children to the
#   enclosing parent. Not as the root: a `ui(renderer):` block evaluates to
#   ONE node, and the renderer contract has no fragment node, so a root
#   fragment is a compile error rather than a silent wrapper.
#
# `doctype` (or `doctype()`) writes `<!DOCTYPE html>` and is allowed only as
# the first node of a root fragment, the one place a document can start. On
# the client it is always an error: a renderer builds elements inside a
# document that already exists.

const doctypeMarkup = "<!DOCTYPE html>"

proc isFragmentNode(node: NimNode): bool {.compileTime.} =
  node.kind in {nnkCall, nnkCommand} and callHeadName(node) == "fragment"

proc fragmentBody(node: NimNode): NimNode {.compileTime.} =
  ## The children of a `fragment:` node, or a compile error for any other
  ## spelling of it.
  if node.len != 2 or node[1].kind != nnkStmtList:
    error("ui: `fragment` takes only a block of children (`fragment:` " &
      "followed by an indented block). It has no element, so it takes no " &
      "attributes and no inline children.", node)
  node[1]

proc isDoctypeNode(node: NimNode): bool {.compileTime.} =
  (node.kind in {nnkIdent, nnkSym} and node.eqIdent("doctype")) or
    (node.kind in {nnkCall, nnkCommand} and callHeadName(node) == "doctype")

proc misplacedDoctype(node: NimNode) {.compileTime.} =
  error("ui: `doctype` is allowed only as the first node of a `fragment:` " &
    "that is the whole block (`ui:` then `fragment:` then `doctype`): it " &
    "writes `<!DOCTYPE html>`, which can only start a document.", node)

proc clientDoctype(node: NimNode) {.compileTime.} =
  error("ui(renderer): `doctype` has no client-side form: a renderer builds " &
    "elements inside a document that already exists. Write the page shell " &
    "in a server block (`ui:` or `uiWrite`).", node)

proc clientRootFragment(node: NimNode) {.compileTime.} =
  error("ui(renderer): a `fragment:` cannot be the root of a client block. " &
    "A `ui(renderer):` block evaluates to one node, and a renderer has no " &
    "fragment node. Put the fragment inside an element, where it appends " &
    "its children to that element.", node)

proc rootFragmentParts(node: NimNode): tuple[doctype: bool; children: NimNode] {.compileTime.} =
  ## A root fragment's children, with a leading `doctype` taken out (only
  ## comments may precede it). A `doctype` anywhere else in the block is an
  ## error, reported here for this level and by the child walks below it.
  let body = fragmentBody(node)
  result.children = newStmtList()
  var seenMarkup = false
  for child in body:
    if isDoctypeNode(child):
      if seenMarkup:
        misplacedDoctype(child)
      if child.kind in {nnkCall, nnkCommand} and child.len > 1:
        error("ui: `doctype` takes no argument; it always writes " &
          "`<!DOCTYPE html>`.", child)
      result.doctype = true
      seenMarkup = true
    else:
      if child.kind != nnkCommentStmt:
        seenMarkup = true
      result.children.add child

# ---------------------------------------------------------------------------
# Scene-graph emission (SGR-M1)
# ---------------------------------------------------------------------------
#
# The macro emits one `noteSceneElement` call per element, unconditionally. In a
# production build that call resolves to a template whose parameters are all
# unused, so the call AND its arguments are erased: the emitted JS is
# byte-for-byte the same size as a build from before this feature existed, and
# contains zero references to any source path.
#
# The alternative -- a parametric macro that skips generating the nodes in
# production -- was built and measured against this one, because it generates
# less AST and might therefore compile faster. It does not, measurably:
# 8 interleaved cold-cache builds of the DSL-heaviest real module in the tree
# (`editor/views/shell.nim`, 52 `ui(` blocks) gave a median difference of
# 0.010s against a within-arm spread of 0.26s -- the difference is 26x smaller
# than the noise it sits in.
#
# With compile time not deciding it, the seam wins on structure: the DSL emits
# one uniform call and has no idea an editor exists. The `when` branch lives in
# `./scene_graph`, which is the module whose job is choosing.
#
# Backend element hook. Next to the scene-graph call the macro emits a second,
# independent one per element:
#
#   noteElement(el, id, tag, loc, parentId)
#
# A renderer backend that wants each element's source location declares an
# overload typed on its own element handle, for example
#
#   proc noteElement*(el: MyNode; id, tag, loc, parentId: string)
#
# where `loc` is "file:line:column" of the element's tag in the template
# (0-based column, as Nim reports it): the element start, for the `tag(args)`
# form as well as the `tag:` form. The scene-graph call below it receives the
# call node's position instead (the `(` of `tag(args)`), because the editor's
# element id is derived from that position; the two agree on file and line
# and differ only in the column of the `tag(args)` form. The call
# is an open symbol choice over the default below (a no-op template with an
# untyped element, erased like the production seam) and whatever `noteElement`
# overloads are visible at the `ui` call site; overload resolution prefers the
# typed overload, so a backend that declares one gets it and every other
# backend compiles to nothing.
#
# The two calls never compete. The scene-graph call is bound closed to
# `./scene_graph` (it cannot be overridden from a call site), and the backend
# call cannot reach it because the seam is named differently. So with
# `-d:isonimEditor` AND a backend overload, both run, scene graph first: the
# editor records every element exactly as it does for renderers without an
# overload, and the backend still learns each element's location.
# `tests/test_dsl_element_hook.nim` pins this in both configurations.

template noteElement*(el: untyped; iid: string) =
  ## Erased unless a backend supplies a typed overload.
  discard

template noteElement*(el: untyped; id: static string; tag: static string;
                      loc: static string; parentId: static string) =
  ## Default backend element hook: a no-op whose parameters are all unused,
  ## so the call and its arguments are erased. A backend overrides it by
  ## declaring a `noteElement` typed on its element handle (see above).
  discard

var parentIdStack {.compileTime.}: seq[string] = @[]
  ## Parent ids during the compile-time walk. A stack rather than a threaded
  ## parameter so the emission does not change fourteen call-site signatures
  ## in the DSL's recursion; macro expansion is single-threaded, so a
  ## module-level stack is safe here in a way it would not be at runtime.

var vocabParentStack {.compileTime.}: seq[string] = @[]
  ## Parent tags for the static-vocabulary check, mirroring
  ## parentIdStack. Empty when the element being walked is at the top of
  ## its `ui` block. Its parent is then unknown -- the block may be the body
  ## of a proc whose result a caller appends inside some other element --
  ## so the emitted check skips the nesting rule for it
  ## (`parentKnown = false`). Nesting below the top level is checked here;
  ## nesting across composition is the renderer's own run-time concern.

proc sceneElementId(node: NimNode): string {.compileTime.} =
  ## Identity for one element, derived from its source position.
  ##
  ## HONEST LIMIT: this is stable against edits elsewhere in the file but NOT
  ## against inserting a line above it, which shifts every line below. SGR-M1
  ## asks for stability under sibling insertion and this does not deliver it;
  ## reaching that needs a structural path or an explicit key, and the
  ## milestone records it as unfinished rather than claiming otherwise.
  let info = node.lineInfoObj
  result = info.filename & ":" & $info.line & ":" & $info.column

proc literalText(node: NimNode): string {.compileTime.} =
  ## The authored text of a non-dynamic attribute value, or "" if the node is
  ## not one the macro can read. `isDynamic` already answers "can this be
  ## read at all"; this answers "as what string".
  case node.kind
  of nnkStrLit, nnkRStrLit, nnkTripleStrLit: node.strVal
  of nnkIntLit .. nnkFloat128Lit: node.repr
  else: ""

proc collectAttrBindings(bindings: var seq[StyleBinding];
                         attrName: string; attrVal: NimNode) {.compileTime.} =
  ## Turn one authored attribute into style-provenance records.
  ##
  ## This is the whole point of the feature and it is three lines of dispatch,
  ## because the expensive part -- knowing which syntax the author used -- is
  ## free here and unrecoverable anywhere later. Called from BOTH backends so
  ## the client-mode hook and the SSR attribute cannot describe the same
  ## element differently.
  if isEventHandler(attrName):
    return
  if attrName == "class":
    if isDynamic(attrVal):
      bindings.add dynamicBinding("class", "the class attribute")
    else:
      bindings.add classBindings(literalText(attrVal))
  elif attrName == "style":
    if isDynamic(attrVal):
      bindings.add dynamicBinding("style-attr", "the style attribute")
    else:
      bindings.add inlineStyleBindings(literalText(attrVal))
  elif isStyleProperty(attrName):
    let cssName = toStyleName(attrName)
    if isDynamic(attrVal):
      bindings.add dynamicBinding("attr:" & cssName,
                                  "the `" & cssName & "` attribute")
    else:
      bindings.add styleAttrBinding(cssName, literalText(attrVal))

proc reportUnresolved(bindings: seq[StyleBinding]; node: NimNode) {.compileTime.} =
  ## `-d:isonimStyleBindingStrict` turns an unresolvable binding into a build
  ## failure. Off by default; `dsl/style_binding.nim` records why.
  when styleBindingStrict:
    for b in bindings:
      if b.kind == sbkUnresolved:
        error("unresolved style binding " & b.detail & ": " & b.note, node)
  else:
    discard

proc tagNode(node: NimNode): NimNode {.compileTime.} =
  ## The node naming an element's tag: the callee of a `tag(args)` /
  ## `tag args` / `tag:` call, or the node itself for anything else.
  if node.kind in {nnkCall, nnkCommand} and node.len > 0:
    node[0]
  else:
    node

proc emitNoteElement(stmts, elSym: NimNode; tag: string;
                     node: NimNode): string {.compileTime.} =
  ## Emit the hook for `elSym` and return the id, so the caller can push it as
  ## the parent of whatever it nests.
  let id = sceneElementId(node)
  block:
    let info = node.lineInfoObj
    let loc = info.filename & ":" & $info.line & ":" & $info.column
    let parentId = if parentIdStack.len > 0: parentIdStack[^1] else: ""
    # The scene-graph seam: bound closed, so a call site cannot divert it.
    # Its `loc` is the call node's position, the same position the element
    # id is derived from, and is left that way: the editor keys elements,
    # their `data-isonim-src` stamps and their editable cells on that id.
    stmts.add(newCall(bindSym("noteSceneElement", brClosed), elSym,
                      newStrLitNode(id), newStrLitNode(tag),
                      newStrLitNode(loc), newStrLitNode(parentId)))
    # The backend element hook: an open choice, so a backend's typed
    # `noteElement` overload visible at the call site wins over the no-op
    # default. Independent of the seam above; see "Backend element hook".
    # Its `loc` is the position of the element's TAG, so it points at the
    # element start in both the `tag(args)` form (whose call node Nim
    # anchors at the `(`) and the `tag:` form.
    let tagInfo = tagNode(node).lineInfoObj
    let tagLoc = tagInfo.filename & ":" & $tagInfo.line & ":" &
                 $tagInfo.column
    stmts.add(newCall(bindSym("noteElement", brForceOpen), elSym,
                      newStrLitNode(id), newStrLitNode(tag),
                      newStrLitNode(tagLoc), newStrLitNode(parentId)))
  result = id

proc emitEditableAssign(stmts, rendererSym, elSym, node: NimNode;
                        setter, id, property: string;
                        literal: NimNode; privacy = ipNone; htmlTag = "") {.compileTime.} =
  ## Emit an assignment whose value the editor can change at runtime.
  ##
  ## In the edit regime an authored literal becomes a cell, and the assignment
  ## that consumes it moves inside a render effect. Writing the cell then
  ## invalidates that effect and nothing else: the element updates through the
  ## framework's own reactive path, not through a second mechanism maintained
  ## beside it.
  ##
  ## `editableValue`, `createRenderEffect` and `val` are all emitted BOUND
  ## (`bindSym`), so they resolve here, where this macro is defined, and not
  ## in whichever module instantiates a generic builder holding the block.
  ## `createRenderEffect` comes from this module's own import of the core;
  ## `editableValue` and `val` are visible only in an editor build, through
  ## `scene_graph`, which then re-exports `editor/editable_cells` (and with it
  ## the core's signals). A production build never compiles this branch, so
  ## it needs neither.
  when editRegimeEnabled:
    if not node.isFrameworkBlock():
      let cellSym = genName("cell")
      stmts.add(newLetStmt(cellSym,
        newCall(bindSym"editableValue", newStrLitNode(id),
                newStrLitNode(property), literal)))
      stmts.add(newCall(bindSym"createRenderEffect", newProc(
        params = [newEmptyNode()],
        body = newStmtList(
          newCall(newDotExpr(rendererSym, ident(setter)), elSym,
                  newStrLitNode(property),
                  # An editor literal is a live cell, including on a rebuild
                  # which reuses an earlier edit. Check the actual read bytes
                  # before the renderer sees them; the literal remains its seed.
                  checkedPrivacyValue(privacy, htmlTag, property,
                    newCall(bindSym"val", cellSym)))))))
      return
  stmts.add(newCall(newDotExpr(rendererSym, ident(setter)),
                    elSym, newStrLitNode(property), literal))

# ---------------------------------------------------------------------------
# Void elements (shared between client and SSR modes)
# ---------------------------------------------------------------------------

const voidElements* = [
  "area", "base", "br", "col", "embed", "hr", "img",
  "input", "keygen", "link", "menuitem", "meta", "param",
  "source", "track", "wbr",
]

const htmlElements = [
  "a", "abbr", "address", "area", "article", "aside", "audio", "b",
  "base", "bdi", "bdo", "blockquote", "body", "br", "button",
  "canvas", "caption", "cite", "code", "col", "colgroup", "data",
  "datalist", "dd", "del", "details", "dfn", "dialog", "div", "dl",
  "dt", "em", "embed", "fieldset", "figcaption", "figure", "footer",
  "form", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header",
  "hgroup", "hr", "html", "i", "iframe", "img", "input", "ins",
  "kbd", "label", "legend", "li", "link", "main", "map", "mark",
  "menu", "meta", "meter", "nav", "noscript", "object", "ol",
  "optgroup", "option", "output", "p", "picture", "pre", "progress",
  "q", "rp", "rt", "ruby", "s", "samp", "script", "search", "section",
  "select", "slot", "small", "source", "span", "strong", "style",
  "sub", "summary", "sup", "table", "tbody", "td", "template",
  "textarea", "tfoot", "th", "thead", "time", "title", "tr", "track",
  "u", "ul", "var", "video", "wbr",
]

proc isVoidElement*(tag: string): bool {.compileTime.} =
  for v in voidElements:
    if tag == v: return true
  return false

proc isHtmlElement(tag: string): bool {.compileTime.} =
  for el in htmlElements:
    if tag == el: return true
  return false

# ---------------------------------------------------------------------------
# Nodes built elsewhere, children added to them, and `closureScope:`
# ---------------------------------------------------------------------------
#
# A child that is not an element is a node built elsewhere, placed where it
# stands as itself (it is not copied, wrapped or re-parsed):
#
# - a helper or component call, `renderRow(r, item)`: its value;
# - `place <node>`: any node expression, such as a `let` holding a node that
#   was built before the block (`place header`). This is the documented form
#   for an already-built node; `raw <node>` places a node as itself too, but
#   `raw` is for pre-rendered markup. The form is recognised by the type of
#   its argument, not by its name alone: an argument the renderer can append
#   (on the server: markup, a `string`) is placed as itself; any other
#   argument is passed to the caller's own `place` routine, so a helper named
#   `place` keeps working (`place "label"` calls it);
#
# and either may be followed by a child block, whose children are appended to
# that node (after the children it already has), before it is placed:
#
#   ui(r):
#     appShell(r, title = "Tasks"):   # a component call: positional arguments
#       taskList(r, tasks)            # appended to the node `appShell` returns
#     place container:                # an already-built node
#       span: text "added"
#
# A call followed by a child block is a component call when its name is not a
# known HTML tag and it has at least one positional argument that is not
# markup (`appShell(r):`, `groupLeaf(r, group.id):`); otherwise it is an
# element, as before (`view(flex = "1"):`, `myTag:`). A component without
# positional arguments, one named like an HTML tag, or one called through a
# qualified or generic name takes its child block through `place`
# (`place appShell():`, `place views.appShell(r):`).
#
# Only the client arm can add children to a node: the server arms build
# markup as a string, so a child block after a component call or `place` is a
# compile error there. `place <markup>` without a block places the markup.
#
# `closureScope:` is Nim's `closureScope`, not an element: its children are
# rendered where it stands, inside a `closureScope`, so a handler created in a
# loop body captures that iteration's variables.
#
# A call statement that returns nothing (`optionNodes.add n`) is not a child,
# and a compile error says so rather than dropping it: write it in a `block:`
# (`block: optionNodes.add n`), which every backend runs as plain Nim, or
# before the `ui` block.

proc isClosureScopeNode(node: NimNode): bool {.compileTime.} =
  ## `closureScope:` followed by a block.
  node.kind in {nnkCall, nnkCommand} and node.len == 2 and
    node[1].kind == nnkStmtList and callHeadName(node) == "closureScope"

proc closureScopeBody(node: NimNode): NimNode {.compileTime.} = node[1]

proc isPlaceNode(node: NimNode): bool {.compileTime.} =
  ## `place <node>` or `place <node>:` followed by a block.
  if node.kind notin {nnkCall, nnkCommand} or callHeadName(node) != "place":
    return false
  let positional = node.len == 2 or (node.len == 3 and node[2].kind == nnkStmtList)
  positional and node[1].kind notin {nnkStmtList, nnkExprEqExpr, nnkExprColonExpr}

proc placedChildren(node: NimNode): NimNode {.compileTime.} =
  ## The child block of `place <node>:`, or nil.
  if node.len == 3: node[2] else: nil

const markupArgumentKinds = {nnkExprEqExpr, nnkExprColonExpr, nnkStmtList,
                             nnkCall, nnkCommand}
  ## What an element's arguments are: attributes, child blocks, inline children.

proc isComponentWithChildren(name: string; node: NimNode): bool {.compileTime.} =
  ## A component call followed by a child block (see above): a named call,
  ## not a known HTML tag, with a positional argument that is not markup.
  if node.kind notin {nnkCall, nnkCommand} or node.len < 3 or
      node[^1].kind != nnkStmtList or name.len == 0:
    return false
  if name in ["text", "raw", "fragment", "place", "closureScope", "ui",
              "uiWrite", "isomorphicUi"] or isHtmlElement(resolveTagName(name)):
    return false
  for i in 1 ..< node.len - 1:
    if node[i].kind notin markupArgumentKinds:
      return true
  false

proc callWithoutChildren(node: NimNode): NimNode {.compileTime.} =
  ## `appShell(r, x)` for `appShell(r, x): <children>`.
  result = newNimNode(nnkCall, node)
  for i in 0 ..< node.len - 1:
    result.add node[i]

proc placedValue(node, isBuilt: NimNode): NimNode {.compileTime.} =
  ## The value of `place <arg>`, decided by the type of `arg` (see "Nodes
  ## built elsewhere"): `arg` itself when `isBuilt` (a probe on its type)
  ## holds, else the caller's own `place(arg)`, else a compile error.
  let arg = node[1]
  let helper = newCall(node[0], arg.copyNimTree)
  copyLineInfo(helper, node)
  let typeOfHelper = newCall(ident"typeof", helper.copyNimTree)
  nnkWhenStmt.newTree(
    nnkElifBranch.newTree(isBuilt,
      newStmtList(scopedInstanceExpr(node, arg.copyNimTree))),
    nnkElifBranch.newTree(
      infix(newCall(ident"compiles", helper.copyNimTree), "and",
        nnkPar.newTree(prefix(infix(typeOfHelper, "is", ident"void"), "not"))),
      newStmtList(scopedInstanceExpr(node, helper))),
    nnkElse.newTree(newStmtList(errorPragmaAt("ui: `" & node.repr & "`: " &
      "`place` takes an already-built node (on the server: markup), and no " &
      "`place` routine in scope takes this argument and returns a node.", node))))

proc clientIsBuilt(rendererSym, arg: NimNode): NimNode {.compileTime.} =
  ## Can this renderer append `arg`? (Compiled, never run.)
  newCall(ident"compiles", newCall(newDotExpr(rendererSym.copyNimTree, ident"appendChild"),
    newCall(newDotExpr(rendererSym.copyNimTree, ident"createElement"), newLit("div")),
    arg.copyNimTree))

proc serverIsBuilt(arg: NimNode): NimNode {.compileTime.} =
  ## Is `arg` markup?
  infix(newCall(ident"typeof", arg.copyNimTree), "is", ident"string")

proc componentHost(rendererSym, node: NimNode): tuple[expr, children: NimNode] {.compileTime.} =
  ## The node a component call or `place` builds, and the child block added
  ## to it (nil for none).
  if isPlaceNode(node):
    (placedValue(node, clientIsBuilt(rendererSym, node[1])), placedChildren(node))
  else:
    (scopedInstanceExpr(node, callWithoutChildren(node)), node[^1])

proc hasChildBlock(node: NimNode): bool {.compileTime.} =
  ## A component call or `place` followed by a child block.
  (isPlaceNode(node) and placedChildren(node) != nil) or
    isComponentWithChildren(callHeadName(node), node)

proc serverChildBlock(node: NimNode) {.compileTime.} =
  ## A child block after a component call or `place` in a server arm.
  error("ui: a child block after a component call or `place` adds children " &
    "to the node it builds, which only the client renderer can do: the " &
    "server backends write markup as a string. Render the children inside " &
    "the component, or pass them to it.", node)

proc voidIsNotAChild(value, place: NimNode; site: NimNode): NimNode {.compileTime.} =
  ## `place` (the statement placing `value`), unless `value` returns nothing:
  ## then a compile error naming the statement form.
  let msg = "ui: `" & site.repr & "` returns nothing, so it is not a child " &
    "node. A statement that only does work (`seq.add n`) is written in a " &
    "`block:` inside a `ui` block (`block: " & site.repr & "`), or before it."
  nnkWhenStmt.newTree(
    nnkElifBranch.newTree(
      infix(newCall(ident"typeof", value.copyNimTree), "is", ident"void"),
      newStmtList(errorPragmaAt(msg, site))),
    nnkElse.newTree(newStmtList(place)))

proc isElementCall(name: string; node: NimNode): bool {.compileTime.} =
  ## Distinguish DSL element calls from plain Nim helper/component calls.
  ##
  ## Element syntax is explicit when the call uses attributes or a child block.
  ## Known HTML tags are also elements, including inline-child forms like
  ## `button(span: text "x")`. Unknown plain calls such as
  ## `renderAddButton(renderer)` are treated as node-returning Nim expressions,
  ## and so are the forms above: `closureScope:`, `place` and a component call
  ## followed by a child block.
  if isClosureScopeNode(node) or isPlaceNode(node) or
      isComponentWithChildren(name, node):
    return false
  let htmlTag = resolveTagName(name)
  if isHtmlElement(htmlTag):
    return true

  for i in 1 ..< node.len:
    if node[i].kind in {nnkExprEqExpr, nnkStmtList}:
      return true

  return false

# ---------------------------------------------------------------------------
# Control flow inside an element
# ---------------------------------------------------------------------------
#
# Every backend renders the markup in an `if`, a `case`, a `for` and a
# `when` inside an element or a `fragment:` (a `when` keeps its compile-time
# choice of branch: the branches not taken are not compiled). A `while`, a
# `try` or a `block` is passed through as a plain Nim statement, so markup in
# it would reach the compiler as calls of undeclared routines (`p`, `text`).
# `rejectMarkupInStatement` turns that into one error naming the construct,
# on all three backends. The same constructs without markup (a counting
# loop, a `try` around a computation) are plain statements and still compile.

const markuplessControlFlow = {nnkWhileStmt, nnkTryStmt, nnkBlockStmt}
  ## Control flow whose body no backend renders as markup.

proc controlFlowKeyword(node: NimNode): string {.compileTime.} =
  ## The keyword a control-flow node is written with, for messages.
  case node.kind
  of nnkIfStmt, nnkIfExpr: "if"
  of nnkCaseStmt: "case"
  of nnkForStmt: "for"
  of nnkWhileStmt: "while"
  of nnkWhenStmt: "when"
  of nnkTryStmt: "try"
  else: "block"

proc isMarkupStatement(node: NimNode): bool {.compileTime.} =
  ## A statement written in one of the DSL's markup forms: `text`, `raw` or
  ## `fragment:`, a known tag with attributes or a child block
  ## (`p: text "x"`, `a(href = u)`), or a bare void element (`hr`). A known
  ## tag called like a proc (`del(s, 0)`) is not counted, since it is plain
  ## Nim inside a `while` today.
  case node.kind
  of nnkCall, nnkCommand:
    let name = callHeadName(node)
    if name in ["text", "raw", "fragment"]:
      return true
    if isHtmlElement(resolveTagName(name)):
      for i in 1 ..< node.len:
        if node[i].kind in {nnkExprEqExpr, nnkStmtList}:
          return true
    false
  of nnkIdent:
    isVoidElement(resolveTagName(node.strVal))
  else:
    false

proc markupInside(node: NimNode): NimNode {.compileTime.} =
  ## The first statement in markup form in `node`'s bodies, or nil.
  ##
  ## Only statements are tested: a void element's name in an expression is
  ## an identifier, not markup (`while col < n`, `block link:`,
  ## `i < input.len`). Nested control flow is searched (an `if` or a `for`
  ## inside a `while` has bodies of its own). A call that is not markup is
  ## not looked into: a block passed to it belongs to that call (a nested
  ## `ui:` or `uiWrite` renders its own markup, a template decides what its
  ## body means), and refusing it would reject code that compiles.
  case node.kind
  of nnkStmtList:
    for stmt in node:
      if isMarkupStatement(stmt):
        return stmt
      let found = markupInside(stmt)
      if found != nil:
        return found
    nil
  of nnkCall, nnkCommand, nnkIdent, nnkSym, nnkLetSection, nnkVarSection,
      nnkConstSection, nnkAsgn, nnkProcDef, nnkFuncDef, nnkLambda,
      nnkTemplateDef, nnkMacroDef, nnkIteratorDef:
    nil
  else:
    for child in node:
      let found = markupInside(child)
      if found != nil:
        return found
    nil

proc rejectMarkupInStatement(node: NimNode) {.compileTime.} =
  ## A `while`, `try` or `block` inside an element (or a `fragment:`) that
  ## holds markup: a compile error naming the construct and what works.
  if node.kind notin markuplessControlFlow: return
  if markupInside(node) == nil: return
  let keyword = controlFlowKeyword(node)
  error("ui: cannot render markup inside a `" & keyword & "`: no backend " &
    "renders the markup in a `while`, a `try` or a `block`. Markup renders " &
    "inside an `if`, a `case`, a `for` or a `when`. Compute what the " &
    "markup needs before it (a `try` or a loop that builds a value, then a " &
    "`for` over that value), or move the `" & keyword & "` into a helper " &
    "proc that returns the markup.", node)

# ---------------------------------------------------------------------------
# Static-vocabulary check: per-element compile-time validation
# ---------------------------------------------------------------------------

proc setVocabLineInfo(n, src: NimNode) {.compileTime.} =
  ## Point generated check nodes at the element, so a static failure cites
  ## the offending node's line rather than the `ui` call site.
  copyLineInfo(n, src)
  for child in n:
    setVocabLineInfo(child, src)

proc makeVocabCall(rendererSym: NimNode): NimNode {.compileTime.} =
  ## Fresh `staticVocabulary(typeof(renderer))` nodes. Built per use so the
  ## `compiles` guard and the `checkElement` call never share AST objects.
  ## `staticVocabulary` stays an unbound ident: it resolves in the caller's
  ## scope to the renderer's opt-in proc, and `compiles` is false when the
  ## renderer declares none.
  newCall(ident"staticVocabulary", newCall(ident"typeof", rendererSym))

proc emitVocabCheck(stmts, rendererSym: NimNode; tag: string;
    styleAttrs, attrs: seq[string]; srcNode: NimNode) {.compileTime.} =
  ## Emit the per-element static-vocabulary check:
  ##
  ##   when compiles(staticVocabulary(typeof(r))):
  ##     const msg = checkElement(staticVocabulary(typeof(r)),
  ##                              "tag", ["style", ...], ["attr", ...],
  ##                              "parent", parentKnown)
  ##     when msg != "":
  ##       {.error: msg.}
  ##
  ## Every node carries the element's line info, so a violation is reported
  ## as `<template file>(line, col) Error: <code>: ...` at the element --
  ## the only line before it is the `ui` call's own instantiation line in
  ## the same file. An `{.error.}` pragma is used rather than
  ## `macros.error` because the latter, run in the VM, prints a
  ## `stack trace:` header naming the vocabulary module first.
  ##
  ## The parent comes from `vocabParentStack`; at the top of the block it is
  ## unknown and the nesting rule is skipped (see the stack's comment).
  ## `checkElement` is bound to `dsl/vocabulary`; everything else resolves
  ## in the caller's scope. For renderers without the hook the `when` folds
  ## away and no code is emitted.
  let parentKnown = vocabParentStack.len > 0
  let parentTag = if parentKnown: vocabParentStack[^1] else: ""
  let cond = newCall(ident"compiles", makeVocabCall(rendererSym))
  var styleArr = newNimNode(nnkBracket)
  for a in styleAttrs:
    styleArr.add newStrLitNode(a)
  var attrsArr = newNimNode(nnkBracket)
  for a in attrs:
    attrsArr.add newStrLitNode(a)
  let checkCall = newCall(bindSym"checkElement", makeVocabCall(rendererSym),
    newStrLitNode(tag), styleArr, attrsArr, newStrLitNode(parentTag),
    newLit(parentKnown))
  let msgSym = genSym(nskConst, "vocabMsg")
  let constSec = newNimNode(nnkConstSection).add(
    newNimNode(nnkConstDef).add(msgSym, newEmptyNode(), checkCall))
  let reportWhen = newNimNode(nnkWhenStmt).add(
    newNimNode(nnkElifBranch).add(
      infix(msgSym, "!=", newStrLitNode("")),
      newStmtList(errorPragmaAt(msgSym, srcNode))))
  let branchBody = newStmtList(constSec, reportWhen)
  let whenStmt = newNimNode(nnkWhenStmt).add(
    newNimNode(nnkElifBranch).add(cond, branchBody))
  setVocabLineInfo(whenStmt, srcNode)
  stmts.add(whenStmt)

proc emitProcCheck(stmts, rendererSym: NimNode; tagIdent: string;
    elSym: NimNode; srcNode: NimNode) {.compileTime.} =
  ## Emit the E-VOCAB-PROC-AS-ELEMENT probe:
  ##
  ##   when compiles(staticVocabulary(typeof(r))):
  ##     when declared(<name-as-written>):
  ##       checkNotProcAsElement(<name-as-written>, <element>)
  ##
  ## Guarded by the same hook as the tag check, so renderers without a
  ## vocabulary see no change. Uses the as-written name (`tdiv` stays
  ## `tdiv`), since only it can resolve to a caller-scope proc.
  let cond = newCall(ident"compiles", makeVocabCall(rendererSym))
  let nameNode = ident(tagIdent)
  let declaredCond = newCall(ident"declared", ident(tagIdent))
  let probeCall = newCall(bindSym"checkNotProcAsElement", nameNode, elSym)
  let innerBody = newStmtList(probeCall)
  let innerWhen = newNimNode(nnkWhenStmt).add(
    newNimNode(nnkElifBranch).add(declaredCond, innerBody))
  let branchBody = newStmtList(innerWhen)
  let whenStmt = newNimNode(nnkWhenStmt).add(
    newNimNode(nnkElifBranch).add(cond, branchBody))
  setVocabLineInfo(whenStmt, srcNode)
  stmts.add(whenStmt)

# ---------------------------------------------------------------------------
# Client mode (renderer-based element creation)
# ---------------------------------------------------------------------------

# Typed setters (see `templates.nim`): a hole that writes only text, or only a paint-only style
# property, is written with the renderer's typed setter when it has one, which marks only that
# kind of change; a renderer without one is written with the contract operation.
const paintOnlyProperties = ["background-color", "opacity", "border-color", "outline-color"]

proc tplEffect(body: NimNode): NimNode {.compileTime.} =
  newCall(bindSym"createRenderEffect", newProc(params = [newEmptyNode()], body = newStmtList(body)))

# Constant attribute values. The macro sees untyped syntax, so it can tell a
# literal from everything else, but not a `const` (a design token such as
# `ColorSurface`) or a constant expression (`"1px solid " & ColorBorder`) from
# a value that changes. Such a value cannot change, and a render effect for it
# is a computation with no sources, one per attribute and per row. So the
# decision is emitted into the generated code and made by the compiler: a
# value that folds at compile time (`compiles(static(value))`) is written once
# while the element is built; any other value (a signal read, a `let`, a
# parameter) is written in a render effect, as before.
#
# Only the probe evaluates the value at compile time; the write that is kept
# evaluates the authored expression once, at run time, exactly as a literal
# attribute is written. Applies to the client arm only: the server arms write
# every value once anyway.

proc foldsAtCompileTime(value: NimNode): NimNode {.compileTime.} =
  ## `compiles(static(value))`: true for a literal, a `const` and a constant
  ## expression; false for anything known only at run time.
  newCall(ident"compiles", nnkStaticExpr.newTree(value.copyNimTree))

proc onceIfConstant(value, write: NimNode): NimNode {.compileTime.} =
  ## `write` once when `value` folds at compile time, else `write` in a render
  ## effect (see "Constant attribute values").
  nnkWhenStmt.newTree(
    nnkElifBranch.newTree(foldsAtCompileTime(value), newStmtList(write.copyNimTree)),
    nnkElse.newTree(newStmtList(tplEffect(write.copyNimTree))))

proc byStyleSource(rendererSym, sheetBranch, expandBranch: NimNode): NimNode {.compileTime.} =
  ## `sheetBranch` for a renderer that declares `classesStyledByStylesheet`
  ## true, `expandBranch` for every other renderer.
  ##
  ## Tailwind utilities in a static `class` are expanded to `setStyle` calls
  ## for a renderer with no stylesheet of its own (a native toolkit). A
  ## renderer that draws into a document carrying the app's compiled
  ## stylesheet must not get them: the stylesheet already styles the class,
  ## and an inline style would outrank every later class change. Under JS
  ## that is every renderer, so the expansion is compiled out there; a
  ## renderer compiled to C or WebAssembly that still targets such a
  ## document (`web/frame_renderer`'s, applied to a browser DOM) says so with
  ##
  ##   template classesStyledByStylesheet*(r: MyRenderer): bool = true
  ##
  ## Decided where the view is instantiated, like `createFromTemplate`.
  let probe = newDotExpr(rendererSym.copyNimTree, ident"classesStyledByStylesheet")
  nnkWhenStmt.newTree(
    nnkElifBranch.newTree(newCall(ident"compiles", probe),
      newStmtList(nnkWhenStmt.newTree(
        nnkElifBranch.newTree(probe.copyNimTree, sheetBranch),
        nnkElse.newTree(expandBranch.copyNimTree)))),
    nnkElse.newTree(expandBranch))

proc typedOr(rendererSym: NimNode; typed, plain: string; args: varargs[NimNode]): NimNode {.compileTime.} =
  ## `renderer.<typed>(args)` when the renderer has it, `renderer.<plain>(args)` otherwise.
  let typedCall = newCall(newDotExpr(rendererSym, ident(typed)))
  let plainCall = newCall(newDotExpr(rendererSym, ident(plain)))
  for a in args:
    typedCall.add a.copyNimTree
    plainCall.add a.copyNimTree
  nnkWhenStmt.newTree(
    nnkElifBranch.newTree(newCall(ident"compiles", typedCall), newStmtList(typedCall)),
    nnkElse.newTree(newStmtList(plainCall)))

proc processNode(rendererSym: NimNode; node: NimNode;
    stmts: NimNode): NimNode {.compileTime.}

proc processChildren(rendererSym, parentSym: NimNode; body: NimNode;
    stmts: NimNode) {.compileTime.}

proc processIfStmt(rendererSym, parentSym: NimNode; node: NimNode;
    stmts: NimNode) {.compileTime.} =
  ## Process an if/elif/else statement, or a `when`, transforming DSL
  ## children in each branch. A `when` stays a `when`: the branch is chosen
  ## at compile time, and the branches not taken are not compiled.
  var newIf = newNimNode(node.kind)
  for branch in node:
    case branch.kind
    of nnkElifBranch:
      let cond = branch[0]
      let body = branch[1]
      let branchStmts = newStmtList()
      processChildren(rendererSym, parentSym, body, branchStmts)
      newIf.add(newNimNode(nnkElifBranch).add(cond, branchStmts))
    of nnkElse:
      let body = branch[0]
      let branchStmts = newStmtList()
      processChildren(rendererSym, parentSym, body, branchStmts)
      newIf.add(newNimNode(nnkElse).add(branchStmts))
    else:
      discard
  stmts.add(newIf)

proc processForStmt(rendererSym, parentSym: NimNode; node: NimNode;
    stmts: NimNode) {.compileTime.} =
  ## Process a for loop, transforming DSL children in the body.
  ## for x in collection: dslBody
  let body = node[^1]
  let bodyStmts = newStmtList()
  processChildren(rendererSym, parentSym, body, bodyStmts)
  var newFor = newNimNode(nnkForStmt)
  for i in 0 ..< node.len - 1:
    newFor.add(node[i])
  newFor.add(bodyStmts)
  stmts.add(newFor)

proc processCaseStmt(rendererSym, parentSym: NimNode; node: NimNode;
                    stmts: NimNode) {.compileTime.} =
  ## Process a case statement, transforming DSL children in each branch.
  var newCase = newNimNode(nnkCaseStmt)
  newCase.add(node[0]) # case expression
  for i in 1 ..< node.len:
    let branch = node[i]
    case branch.kind
    of nnkOfBranch:
      let body = branch[^1]
      let branchStmts = newStmtList()
      processChildren(rendererSym, parentSym, body, branchStmts)
      var newBranch = newNimNode(nnkOfBranch)
      for j in 0 ..< branch.len - 1:
        newBranch.add(branch[j])
      newBranch.add(branchStmts)
      newCase.add(newBranch)
    of nnkElse:
      let body = branch[0]
      let branchStmts = newStmtList()
      processChildren(rendererSym, parentSym, body, branchStmts)
      newCase.add(newNimNode(nnkElse).add(branchStmts))
    else:
      newCase.add(branch)
  stmts.add(newCase)

proc processChildren(rendererSym, parentSym: NimNode; body: NimNode;
    stmts: NimNode) {.compileTime.} =
  ## Process a statement list of DSL children.
  ## Handles element nodes, text nodes, control flow (if/for/case),
  ## and passes through arbitrary Nim statements.
  var i = 0
  while i < body.len:
    let child = body[i]
    case child.kind
    of nnkCall, nnkCommand:
      # Every call child produces a node: an element when it is spelled as
      # one (a known tag, or attributes / a child block), otherwise the
      # call's own value — a helper or component returning a node, appended
      # where it appears. Generic calls (`renderRow[R, N](r, item)`) and the
      # names a generic proc's pre-pass has bound to symbols are helper
      # calls too (`callHeadName`); a call returning nothing is a compile
      # error at its `appendChild`, never a silently dropped statement.
      # `raw <expr>`: pre-rendered HTML dropped in where it appears. Handled
      # here rather than in `processNode` because the fragment may be any
      # number of sibling nodes, so there is nothing to return and append --
      # it has to append itself, into the parent only this scope knows.
      # `fragment:` appends its children to this parent for the same reason.
      if isFragmentNode(child):
        processChildren(rendererSym, parentSym, fragmentBody(child), stmts)
      elif isClosureScopeNode(child):
        # Rendered where it stands, inside Nim's own `closureScope`.
        let scoped = newStmtList()
        processChildren(rendererSym, parentSym, closureScopeBody(child), scoped)
        stmts.add(newCall(ident"closureScope", scoped))
      elif isDoctypeNode(child):
        clientDoctype(child)
      elif child.kind in {nnkCall, nnkCommand} and child.len == 2 and
          callHeadName(child) == "raw":
        let value = scopedInstanceExpr(child, child[1])
        # Raw component results are nodes on the client and markup on the
        # server. Type selection erases itself for existing raw HTML callers.
        # A node is appended as itself, not copied or re-parsed; `place` is
        # the form that says so (see "Nodes built elsewhere").
        let appendHtml = newCall(newDotExpr(rendererSym, ident"appendRawHtml"), parentSym, value)
        let appendNode = newCall(newDotExpr(rendererSym, ident"appendChild"), parentSym, value)
        stmts.add(newNimNode(nnkWhenStmt).add(
          newNimNode(nnkElifBranch).add(newCall(ident"compiles", appendHtml), newStmtList(appendHtml)),
          newNimNode(nnkElse).add(newStmtList(appendNode))))
      else:
        let childNode = processNode(rendererSym, child, stmts)
        if childNode != nil:
          let append = newCall(newDotExpr(rendererSym, ident"appendChild"),
                               parentSym, childNode)
          let name = callHeadName(child)
          if name != "raw" and (name.len == 0 or not isElementCall(name, child)) and
              not hasChildBlock(child):
            # A node built elsewhere: a call returning nothing is reported
            # as such (see "Nodes built elsewhere").
            stmts.add(voidIsNotAChild(childNode, append, child))
          else:
            stmts.add(append)
    of nnkIdent:
      # Bare identifier — check if it's a known HTML void element (e.g. `br`, `hr`)
      let tagName = resolveTagName(child.strVal)
      if isDoctypeNode(child):
        clientDoctype(child)
      elif isVoidElement(tagName):
        let elSym = genName("el")
        emitVocabCheck(stmts, rendererSym, tagName, @[], @[], child)
        stmts.add(newLetStmt(elSym,
          newCall(newDotExpr(rendererSym, ident"createElement"), newStrLitNode(tagName))))
        stmts.add(newCall(newDotExpr(rendererSym, ident"appendChild"),
                          parentSym, elSym))
      else:
        stmts.add(child)
    of nnkStmtList:
      processChildren(rendererSym, parentSym, child, stmts)
    of nnkIfStmt, nnkWhenStmt:
      processIfStmt(rendererSym, parentSym, child, stmts)
    of nnkForStmt:
      processForStmt(rendererSym, parentSym, child, stmts)
    of nnkCaseStmt:
      processCaseStmt(rendererSym, parentSym, child, stmts)
    else:
      # Pass through arbitrary Nim statements (let, var, discard, etc.)
      rejectMarkupInStatement(child)
      stmts.add(child)
    inc i

proc processElementMaybeTemplated(rendererSym: NimNode; node: NimNode;
    stmts: NimNode): NimNode {.compileTime.}

proc processNode(rendererSym: NimNode; node: NimNode;
    stmts: NimNode): NimNode {.compileTime.} =
  ## Process a single DSL node. Returns the NimNode symbol for the created element,
  ## or nil for text nodes (which are appended by this proc directly).

  # Handle `text` calls
  if node.kind in {nnkCall, nnkCommand}:
    let name = callHeadName(node)

    # Where one node is expected (a block's root), a fragment has none to
    # give; inside a parent, `processChildren` appends its children.
    if isFragmentNode(node):
      clientRootFragment(node)
    if isDoctypeNode(node):
      clientDoctype(node)

    if name == "text":
      # text "literal" or text $expr
      let arg = node[1]
      let txtSym = genName("txt")

      if not isDynamic(arg):
        # Static text
        var emitted = false
        when editRegimeEnabled:
          if not node.isFrameworkBlock():
            # Keyed on the TEXT's own source position, not the parent
            # element's: one element can hold several text literals
            # (`h1: text "a"; text "b"`), and keying on the parent would make
            # them one cell, so editing either would change both.
            let cellSym = genName("cell")
            stmts.add(newLetStmt(cellSym,
              newCall(bindSym"editableValue",
                      newStrLitNode(sceneElementId(node)),
                      newStrLitNode("text"), arg)))
            stmts.add(newLetStmt(txtSym,
              newCall(newDotExpr(rendererSym, ident"createTextNode"),
                      newStrLitNode(""))))
            stmts.add(newCall(bindSym"createRenderEffect", newProc(
              params = [newEmptyNode()],
              body = newStmtList(
                newCall(newDotExpr(rendererSym, ident"setTextContent"),
                        txtSym, newCall(bindSym"val", cellSym))))))
            emitted = true
        # The plain form, for framework blocks and for production builds. It
        # has to stay reachable in BOTH: a `when/else` here compiled the
        # fallback out of editor builds, so a framework block emitted no text
        # node at all and the generated code referenced an undeclared symbol.
        if not emitted:
          stmts.add(newLetStmt(txtSym,
            newCall(newDotExpr(rendererSym, ident"createTextNode"), arg)))
        return txtSym
      else:
        # Dynamic text - create text node then wrap update in effect
        stmts.add(newLetStmt(txtSym,
          newCall(newDotExpr(rendererSym, ident"createTextNode"), newStrLitNode(""))))

        # Create render effect to update text content
        let rendererCopy = rendererSym
        let txtCopy = txtSym
        let effectBody = newProc(
          params = [newEmptyNode()],
          body = newStmtList(
            typedOr(rendererCopy, "setNodeText", "setTextContent", txtCopy, arg)
          )
        )
        stmts.add(newCall(bindSym"createRenderEffect", effectBody))
        return txtSym

    if name == "raw":
      return scopedInstanceExpr(node, node[1])
    if isClosureScopeNode(node):
      error("ui: `closureScope:` renders its children where it stands, so it " &
        "cannot be the root of a `ui` block, which evaluates to one node. " &
        "Put it inside an element.", node)
    if isPlaceNode(node) or isComponentWithChildren(name, node):
      # A node built elsewhere, with the children of its block appended to
      # it (see "Nodes built elsewhere").
      let (host, children) = componentHost(rendererSym, node)
      if children == nil and not isPlaceNode(node):
        return host
      # Bound first: `place` chooses its value with a `when` (see
      # `placedValue`).
      let hostSym = genName("host")
      stmts.add(newLetStmt(hostSym, host))
      if children == nil:
        return hostSym
      # The children's parent is not an element this block spells, so the
      # vocabulary's nesting rule has no parent to check them against.
      # Moved out element by element: the VM's seq assignment of a
      # compile-time global may share storage rather than copy it.
      var outerParents: seq[string]
      while vocabParentStack.len > 0:
        outerParents.insert(vocabParentStack.pop(), 0)
      processChildren(rendererSym, hostSym, children, stmts)
      for tag in outerParents:
        vocabParentStack.add tag
      return hostSym
    if name.len == 0 or not isElementCall(name, node):
      # A helper / component call: its value is the child node. A head that
      # is not a name (`renderRow[R, N](r, item)`, `views.renderRow(r)`) is
      # always one — an element is spelled with its bare tag. A call that
      # returns nothing fails to compile at the `appendChild` below rather
      # than being dropped.
      return scopedInstanceExpr(node, node)

  # Handle element nodes: tagName(...): body or tagName: body
  if node.kind in {nnkCall, nnkCommand}:
    return processElementMaybeTemplated(rendererSym, node, stmts)

  return nil

proc processElement(rendererSym: NimNode; node: NimNode;
    stmts: NimNode): NimNode {.compileTime.} =
  ## The per-node code for one element and everything it nests: one renderer call per node.
  if node.kind in {nnkCall, nnkCommand}:
    let nameNode = node[0]
    var tagIdent: string

    if callHeadName(node).len > 0:
      tagIdent = callHeadName(node)
    else:
      # Unreachable: a call without a name head is a helper call (above).
      error("ui: cannot tell what this call renders", node)

    let htmlTag = resolveTagName(tagIdent)
    let privacy = explicitPublicPrivacy(node, htmlTag)
    let elSym = genName("el")

    # Per-element static vocabulary check. Collects the attribute names
    # (skipping `ref`, which is a macro directive, and `on*` handlers,
    # which route to addEventListener, or are HTML inline handlers that no
    # vocabulary lists), split by
    # the same style/attr routing the codegen below uses, and emits a
    # `when compiles` guard that folds away for renderers without the hook.
    var vocabStyles: seq[string] = @[]
    var vocabAttrs: seq[string] = @[]
    for i in 1 ..< node.len:
      let arg = node[i]
      if arg.kind == nnkExprEqExpr and arg[0].kind != nnkRefTy:
        let attrName = attrNameStr(arg[0])
        if attrName.toLowerAscii == "data-isonim-record":
          error("use the typed record = true/false directive", arg)
        if (privacy == ipPublic and attrName.toLowerAscii in ["public", "sensitive"]) or
            attrName == "record" or isEventHandler(attrName) or isHydrationFlag(attrName) or
            (stableIdsEnabled and attrName == "key"):
          continue
        if isStyleProperty(attrName):
          vocabStyles.add attrName
        else:
          vocabAttrs.add attrName
    stmts.add(newLetStmt(elSym,
      newCall(newDotExpr(rendererSym, ident"createElement"), newStrLitNode(htmlTag))))

    if privacy == ipPublic:
      stmts.add(newCall(newDotExpr(rendererSym, ident"setAttribute"),
        elSym, newLit("data-isonim-public"), newLit("true")))

    # Static vocabulary: proc-as-element probe first (a hit reports here, before the tag
    # check, so the actionable error leads; the sibling unknown-tag error
    # still follows, and both are true), then the tag/attribute/nesting
    # check. Bare identifiers cannot be proc calls, so the void-ident path
    # in processChildren needs no probe.
    emitProcCheck(stmts, rendererSym, tagIdent, elSym, node)
    emitVocabCheck(stmts, rendererSym, htmlTag, vocabStyles, vocabAttrs,
      node)

    # SGR-M1: record this element, then make it the parent of everything its
    # body nests. Pushed before the argument walk and popped after, so a
    # `return` out of the loop cannot leave the stack unbalanced -- every exit
    # from this proc after the push goes through the pop below.
    let stableId = elementIid(node)
    if stableId.len > 0:
      let iidExpr = newCall(bindSym"runtimeIid", newLit(stableId))
      stmts.add(newCall(newDotExpr(rendererSym, ident"setAttribute"),
        elSym, newLit("data-iid"), iidExpr))
      # A separate overload avoids changing the established editor hook.
      stmts.add(newCall(bindSym("noteElement", brForceOpen), elSym, iidExpr))
    let sceneId = emitNoteElement(stmts, elSym, htmlTag, node)
    parentIdStack.add sceneId
    vocabParentStack.add htmlTag

    # Stamp the source location, as SSR mode already does.
    #
    # `noteSceneElement` records the tree in memory, which is enough to answer
    # "what is nested in what" and not enough to answer "where is this
    # written" from a DOM node the user just clicked. SSR has always carried
    # `data-isonim-src` in the markup for exactly that, and the editor's walk
    # reads it; a client-mounted preview without it produced element ids
    # beginning `::`, with the file and line simply missing.
    #
    # Editor builds only. In production `sceneGraphEnabled` is false, the
    # branch is not taken, and the attribute does not exist.
    if sceneGraphEnabled:
      stmts.add(newCall(newDotExpr(rendererSym, ident"setAttribute"),
                        elSym, newStrLitNode("data-isonim-src"),
                        newStrLitNode(sceneId)))
      stmts.add(newCall(newDotExpr(rendererSym, ident"setAttribute"),
                        elSym, newStrLitNode("data-isonim-tag"),
                        newStrLitNode(htmlTag)))

    # The authored styling of this element, recorded as the attributes are
    # walked. A computed style cannot answer "was this a binding?"; this can,
    # and only here.
    var styleBindings: seq[StyleBinding] = @[]

    # Process arguments (attributes, event handlers) and body
    for i in 1 ..< node.len:
      let arg = node[i]

      case arg.kind
      of nnkExprEqExpr:
        # Check for ref=varName — `ref` is a Nim keyword, so the parser
        # produces ExprEqExpr(RefTy, Ident "varName") instead of
        # ExprEqExpr(Ident "ref", ...).
        if arg[0].kind == nnkRefTy:
          # ref = varName — assign the created element to the variable
          stmts.add(newAssignment(arg[1], elSym))
        else:
          # attr = value
          let attrName = attrNameStr(arg[0])
          if attrName.toLowerAscii == "data-isonim-record":
            error("use the typed record = true/false directive", arg)
          let authoredVal = arg[1]
          # Only raw string literals were validated by inputPrivacy. Other
          # forms, including dollar-prefix literals, need the exact value guard.
          let attrVal = if authoredVal.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
              checkedPrivacyValue(privacy, htmlTag, attrName, authoredVal)
            else: authoredVal
          if attrName != "record" and not (privacy == ipPublic and
              attrName.toLowerAscii in ["public", "sensitive"]):
            collectAttrBindings(styleBindings, attrName, authoredVal)

          if privacy == ipPublic and attrName.toLowerAscii in ["public", "sensitive"]:
            discard # Typed metadata, never an authored HTML attribute.
          elif attrName == "record":
            stmts.add(newCall(newDotExpr(rendererSym, ident"setAttribute"),
              elSym, newLit("data-isonim-record"), newCall(bindSym"recordDirective", attrVal)))
          elif stableIdsEnabled and attrName == "key":
            discard
          elif isHydrationFlag(attrName):
            # `hydrate = true` is a server-side request for a key; the
            # client counts every element anyway.
            discard
          elif isEventHandler(attrName):
            # A proc value is a listener (`onclick = proc() = ...`); a string
            # value is the inline-handler attribute (see "Inline
            # event-handler attributes"), set once for a literal and in a
            # render effect otherwise, as any attribute.
            let listen = newCall(
              newDotExpr(rendererSym, ident"addEventListener"),
              elSym, newStrLitNode(eventName(attrName)), attrVal)
            let setAttr = newCall(newDotExpr(rendererSym, ident"setAttribute"),
              elSym, newStrLitNode(attrName), attrVal.copyNimTree)
            if isStringLiteral(authoredVal):
              stmts.add(setAttr)
            else:
              stmts.add(whenStringTyped(attrVal,
                newStmtList(onceIfConstant(authoredVal, setAttr)), newStmtList(listen)))
          elif attrName == "class" and not isDynamic(attrVal):
            # Static class attribute — always set as attribute (for CSS/debugging),
            # AND expand recognized Tailwind utilities to setStyle calls on native.
            emitEditableAssign(stmts, rendererSym, elSym, node, "setAttribute",
                               sceneId, "class", attrVal)
            when not defined(js):
              # A renderer whose document carries the app's stylesheet (see
              # `classesStyledByStylesheet`) gets the class alone, as under JS.
              let classStr = attrVal.strVal
              let styles = expandTailwindClassesCompileTime(classStr)
              if styles.len > 0:
                let expanded = newStmtList()
                for (prop, val) in styles:
                  expanded.add(newCall(
                    newDotExpr(rendererSym, ident"setStyle"),
                    elSym, newStrLitNode(prop), newStrLitNode(val)))
                stmts.add byStyleSource(rendererSym,
                  newStmtList(nnkDiscardStmt.newTree(newEmptyNode())), expanded)
          elif isStyleProperty(attrName):
            # CSS style property: emit setStyle instead of setAttribute
            let cssName = toStyleName(attrName)
            if not isDynamic(attrVal):
              emitEditableAssign(stmts, rendererSym, elSym, node, "setStyle",
                                 sceneId, cssName, attrVal)
            else:
              let write =
                if cssName in paintOnlyProperties:
                  typedOr(rendererSym, "setPaintStyle", "setStyle",
                          elSym, newStrLitNode(cssName), attrVal)
                else:
                  newCall(newDotExpr(rendererSym, ident"setStyle"),
                          elSym, newStrLitNode(cssName), attrVal)
              # Once for a constant (see "Constant attribute values").
              stmts.add(onceIfConstant(authoredVal, write))
          elif not isDynamic(attrVal):
            # Static attribute
            emitEditableAssign(stmts, rendererSym, elSym, node, "setAttribute",
                               sceneId, attrName, attrVal, privacy, htmlTag)
          else:
            # Any other value: once for a constant (see "Constant attribute
            # values"), otherwise in a render effect.
            stmts.add(onceIfConstant(authoredVal,
              newCall(newDotExpr(rendererSym, ident"setAttribute"),
                      elSym, newStrLitNode(attrName), attrVal)))

      of nnkStmtList:
        # Child block
        processChildren(rendererSym, elSym, arg, stmts)

      of nnkCall, nnkCommand:
        # Inline child element (no colon block form)
        if isFragmentNode(arg):
          processChildren(rendererSym, elSym, fragmentBody(arg), stmts)
        else:
          let childNode = processNode(rendererSym, arg, stmts)
          if childNode != nil:
            stmts.add(newCall(newDotExpr(rendererSym, ident"appendChild"),
                              elSym, childNode))
      else:
        discard

    # DSE: one provenance payload per element, emitted after the attribute
    # walk so it describes every attribute, and through the same seam as
    # `noteSceneElement` so production erases it on the same terms.
    reportUnresolved(styleBindings, node)
    stmts.add(newCall(bindSym"noteProperties", elSym,
                      newStrLitNode(sceneId),
                      newStrLitNode(encodeStyleBindings(styleBindings))))

    # SGR-M1: children are walked; this element is no longer the parent.
    discard parentIdStack.pop()
    discard vocabParentStack.pop()
    return elSym

  return nil

# ---------------------------------------------------------------------------
# Static subtree templates (see `templates.nim`)
# ---------------------------------------------------------------------------
#
# An element whose subtree is fixed in shape — every tag, class, attribute and style a literal,
# with only text, attribute and style values and event handlers changing — is described once as a
# `StaticTemplate` and created with one `createFromTemplate` call by a renderer that implements it.
# The per-node code is emitted beside it, in the other arm of a `when compiles`, so a renderer
# without the call is unaffected. Templates are not used while the editor, the scene graph or
# stable ids are compiled in: each of those wants a hook per element, which a template does not
# give.

var templateCounter {.compileTime.} = 0

type
  TplBuild = object
    nodes: seq[NimNode]     ## a `TemplateNode` constructor per node
    sheetNodes: seq[NimNode]
      ## the same nodes without the styles Tailwind classes expand to, for a
      ## renderer that declares `classesStyledByStylesheet`
    holes: int              ## how many holes so far
    holeSyms: seq[NimNode]  ## the symbol each hole is bound to
    actions: seq[NimNode]   ## what runs on the holes once the subtree exists

proc tplHole(b: var TplBuild): (int, NimNode) {.compileTime.} =
  result = (b.holes, genName("hole"))
  b.holeSyms.add result[1]
  inc b.holes

proc tplNode(parent: int; tag, text, classes: string;
             attrs, styles: seq[(string, string)]; hole: int): NimNode {.compileTime.} =
  let attrsLit = newNimNode(nnkBracket)
  for (k, v) in attrs: attrsLit.add nnkTupleConstr.newTree(newLit(k), newLit(v))
  let stylesLit = newNimNode(nnkBracket)
  for (k, v) in styles: stylesLit.add nnkTupleConstr.newTree(newLit(k), newLit(v))
  let attrsSeq = if attrs.len > 0: prefix(attrsLit, "@")
                 else: newCall(nnkBracketExpr.newTree(ident"newSeq", nnkTupleConstr.newTree(ident"string", ident"string")))
  let stylesSeq = if styles.len > 0: prefix(stylesLit, "@")
                  else: newCall(nnkBracketExpr.newTree(ident"newSeq", nnkTupleConstr.newTree(ident"string", ident"string")))
  nnkObjConstr.newTree(bindSym"TemplateNode",
    nnkExprColonExpr.newTree(ident"parent", newLit(parent)),
    nnkExprColonExpr.newTree(ident"tag", newLit(tag)),
    nnkExprColonExpr.newTree(ident"text", newLit(text)),
    nnkExprColonExpr.newTree(ident"classes", newLit(classes)),
    nnkExprColonExpr.newTree(ident"attrs", attrsSeq),
    nnkExprColonExpr.newTree(ident"styles", stylesSeq),
    nnkExprColonExpr.newTree(ident"hole", newLit(hole)))

proc tplElement(rendererSym, node: NimNode; parent: int;
                b: var TplBuild): bool {.compileTime.}

proc tplChildren(rendererSym, body: NimNode; parent: int;
                 b: var TplBuild): bool {.compileTime.} =
  for child in body:
    case child.kind
    of nnkCall, nnkCommand:
      let name = callHeadName(child)
      if isFragmentNode(child):
        # Flattened into this parent, as the per-node code does.
        if not tplChildren(rendererSym, fragmentBody(child), parent, b): return false
      elif isDoctypeNode(child):
        return false  # the per-node code reports it
      elif name == "text":
        if child.len != 2: return false
        let arg = child[1].copyNimTree
        if not isDynamic(arg):
          if arg.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}: return false
          b.nodes.add tplNode(parent, "", arg.strVal, "", @[], @[], -1)
          b.sheetNodes.add tplNode(parent, "", arg.strVal, "", @[], @[], -1)
        else:
          let (hole, sym) = tplHole(b)
          b.nodes.add tplNode(parent, "", "", "", @[], @[], hole)
          b.sheetNodes.add tplNode(parent, "", "", "", @[], @[], hole)
          b.actions.add tplEffect(typedOr(rendererSym, "setNodeText", "setTextContent", sym, arg))
      elif name.len > 0 and name != "raw" and isElementCall(name, child):
        if not tplElement(rendererSym, child, parent, b): return false
      else:
        return false
    of nnkIdent:
      let tag = resolveTagName(child.strVal)
      if not isVoidElement(tag): return false
      b.nodes.add tplNode(parent, tag, "", "", @[], @[], -1)
      b.sheetNodes.add tplNode(parent, tag, "", "", @[], @[], -1)
    of nnkStmtList:
      if not tplChildren(rendererSym, child, parent, b): return false
    else:
      return false
  true

proc tplElement(rendererSym, node: NimNode; parent: int;
                b: var TplBuild): bool {.compileTime.} =
  if node.kind notin {nnkCall, nnkCommand}: return false
  let tagIdent = callHeadName(node)
  if tagIdent.len == 0: return false
  let htmlTag = resolveTagName(tagIdent)
  if explicitPublicPrivacy(node, htmlTag) == ipPublic: return false
  let index = b.nodes.len
  var classes = ""
  var attrs, styles, sheetStyles: seq[(string, string)]
    # `sheetStyles`: `styles` less the Tailwind expansion (`byStyleSource`)
  var hole = -1
  var holeSym: NimNode
  template ensureHole() =
    if hole < 0:
      (hole, holeSym) = tplHole(b)
  var pending: seq[NimNode]  # actions that need this element's hole, in authored order
  var childBodies: seq[NimNode]
  for i in 1 ..< node.len:
    let arg = node[i]
    case arg.kind
    of nnkExprEqExpr:
      if arg[0].kind == nnkRefTy:
        ensureHole()
        pending.add newAssignment(arg[1].copyNimTree, holeSym)
        continue
      let attrName = attrNameStr(arg[0])
      let lowered = attrName.toLowerAscii
      if lowered in ["data-isonim-record", "record", "public", "sensitive", "style"]:
        return false
      if isHydrationFlag(attrName):
        continue
      let value = arg[1].copyNimTree
      if isEventHandler(attrName):
        if isStringLiteral(value):
          # An inline handler (see "Inline event-handler attributes").
          attrs.add (attrName, value.strVal)
        else:
          ensureHole()
          let listen = newCall(newDotExpr(rendererSym, ident"addEventListener"),
                               holeSym, newStrLitNode(eventName(attrName)), value)
          let setAttr = newCall(newDotExpr(rendererSym, ident"setAttribute"),
                                holeSym, newStrLitNode(attrName), value.copyNimTree)
          pending.add whenStringTyped(value,
            newStmtList(onceIfConstant(value, setAttr)), newStmtList(listen))
      elif attrName == "class":
        if not isDynamic(value):
          if value.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}: return false
          classes = value.strVal
          when not defined(js):
            for (prop, val) in expandTailwindClassesCompileTime(classes):
              styles.add (prop, val)
        else:
          ensureHole()
          pending.add onceIfConstant(value, newCall(newDotExpr(rendererSym, ident"setAttribute"),
                                        holeSym, newStrLitNode("class"), value))
      elif isStyleProperty(attrName):
        let cssName = toStyleName(attrName)
        if not isDynamic(value):
          if value.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}: return false
          styles.add (cssName, value.strVal)
          sheetStyles.add (cssName, value.strVal)
        else:
          ensureHole()
          if cssName in paintOnlyProperties:
            pending.add onceIfConstant(value, typedOr(rendererSym, "setPaintStyle", "setStyle",
                                          holeSym, newStrLitNode(cssName), value))
          else:
            pending.add onceIfConstant(value, newCall(newDotExpr(rendererSym, ident"setStyle"),
                                          holeSym, newStrLitNode(cssName), value))
      else:
        if not isDynamic(value):
          if value.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}: return false
          attrs.add (attrName, value.strVal)
        else:
          ensureHole()
          pending.add onceIfConstant(value, newCall(newDotExpr(rendererSym, ident"setAttribute"),
                                        holeSym, newStrLitNode(attrName), value))
    of nnkStmtList:
      childBodies.add arg
    of nnkCall, nnkCommand:
      childBodies.add newStmtList(arg)
    else:
      discard
  b.nodes.add tplNode(parent, htmlTag, "", classes, attrs, styles, hole)
  b.sheetNodes.add tplNode(parent, htmlTag, "", classes, attrs, sheetStyles, hole)
  b.actions.add pending
  for body in childBodies:
    if not tplChildren(rendererSym, body, index, b): return false
  true

proc processElementMaybeTemplated(rendererSym: NimNode; node: NimNode;
    stmts: NimNode): NimNode {.compileTime.} =
  ## An element, as a template a renderer can create in one call, with the per-node code beside
  ## it for a renderer that cannot.
  when sceneGraphEnabled or stableIdsEnabled or editRegimeEnabled:
    return processElement(rendererSym, node, stmts)
  else:
    var build: TplBuild
    if not tplElement(rendererSym, node, -1, build) or build.nodes.len < 2:
      return processElement(rendererSym, node, stmts)
    let perNode = newStmtList()
    let elSym = processElement(rendererSym, node, perNode)
    inc templateCounter
    let tplSym = genName("tpl")
    let sheetTplSym = genName("sheetTpl")
    let outSym = genName("made")
    let templated = newStmtList()
    # Two descriptions of one call site, differing only in the Tailwind
    # expansion (`byStyleSource`); a renderer is only ever handed one, so
    # they share the id.
    for (sym, nodes) in [(tplSym, build.nodes), (sheetTplSym, build.sheetNodes)]:
      let nodesLit = newNimNode(nnkBracket)
      for n in nodes: nodesLit.add n
      templated.add nnkConstSection.newTree(nnkConstDef.newTree(sym, newEmptyNode(),
        nnkObjConstr.newTree(bindSym"StaticTemplate",
          nnkExprColonExpr.newTree(ident"id", newLit(templateCounter)),
          nnkExprColonExpr.newTree(ident"nodes", prefix(nodesLit, "@")),
          nnkExprColonExpr.newTree(ident"holes", newLit(build.holes)))))
    templated.add byStyleSource(rendererSym,
      newStmtList(newLetStmt(outSym,
        newCall(newDotExpr(rendererSym, ident"createFromTemplate"), sheetTplSym))),
      newStmtList(newLetStmt(outSym,
        newCall(newDotExpr(rendererSym, ident"createFromTemplate"), tplSym))))
    templated.add newLetStmt(elSym, nnkBracketExpr.newTree(outSym, newLit(0)))
    for i, sym in build.holeSyms:
      templated.add newLetStmt(sym, nnkBracketExpr.newTree(outSym, newLit(i + 1)))
    for action in build.actions:
      templated.add action
    let probe = newCall(newDotExpr(rendererSym, ident"createFromTemplate"),
                        nnkObjConstr.newTree(bindSym"StaticTemplate"))
    stmts.add nnkWhenStmt.newTree(
      nnkElifBranch.newTree(newCall(ident"compiles", probe), templated),
      nnkElse.newTree(perNode))
    elSym

proc buildClientTree(renderer, body: NimNode): NimNode {.compileTime.} =
  ## The client arm's code generation.
  let stmts = newStmtList()
  var rootSym: NimNode = nil

  # The body is a statement list of top-level DSL nodes
  if body.kind == nnkStmtList:
    for child in body:
      if isDoctypeNode(child):
        clientDoctype(child)
  case body.kind
  of nnkStmtList:
    # Multiple top-level nodes or single node in stmtlist
    if body.len == 1:
      rootSym = processNode(renderer, body[0], stmts)
    else:
      # Multiple top-level nodes: wrap in a fragment (div)
      let fragSym = genName("frag")
      stmts.add(newLetStmt(fragSym,
        newCall(newDotExpr(renderer, ident"createElement"), newStrLitNode("div"))))
      for child in body:
        let childNode = processNode(renderer, child, stmts)
        if childNode != nil:
          stmts.add(newCall(newDotExpr(renderer, ident"appendChild"),
                            fragSym, childNode))
      rootSym = fragSym

  of nnkCall, nnkCommand:
    rootSym = processNode(renderer, body, stmts)

  else:
    error("ui expects a DSL body block", body)

  # Return the root element
  if rootSym != nil:
    stmts.add(rootSym)

  result = newBlockStmt(stmts)

macro ui*(renderer: untyped; body: untyped): untyped =
  ## Karax-style DSL macro (client mode). Takes a renderer and a body block,
  ## produces code that creates a tree of elements via the renderer API.
  ##
  ## Usage:
  ##   let root = ui(myRenderer):
  ##     tdiv(class = "container"):
  ##       h1: text "Hello"
  ##       span: text $count.val
  ##       button(onclick = handler):
  ##         text "Click me"
  ##
  ## An attribute value that folds at compile time (a literal, a `const`, a
  ## constant expression) is set once; any other value is set in a render
  ## effect (see "Constant attribute values").
  ##
  ## Nodes built elsewhere are placed as themselves (see "Nodes built
  ## elsewhere"):
  ##
  ##   tdiv:
  ##     renderRow(r, item)      # a helper or component call: its node
  ##     place header            # an already-built node
  ##     raw header              # the same for a node; `raw` is for markup
  ##     appShell(r, "Tasks"):   # a component call with a child block:
  ##       span: text "x"        #   appended to the node it returns
  ##     place header:           # any node expression, with a child block
  ##       span: text "y"
  ##     closureScope:           # Nim's closureScope around its children
  ##       li(onclick = proc() = use(i)): text $i
  ##     block: made.add n       # a statement that only does work

  let registrations = prepareStableIds(body, isElementCall, attrNameStr)
  result = buildClientTree(renderer, body)
  result[^1].insert(0, registrations)


# ---------------------------------------------------------------------------
# SSR mode (string building)
#
# A block builds its markup by appending to one result string, with
# sequential statements in document order (`ssrAdd`): an element's opening
# tag, its children (a loop or a branch is a statement that appends its own
# children), its closing tag. Keys are taken while the markup is built, so
# this order IS the key order, and it must be the same on every backend.
#
# It is not one `&` expression. The C code generator evaluates such a chain
# left to right, but the JS code generator evaluates a statement-list
# expression inside it (a `for` loop's `block:`, an `if` or `case`
# expression) before the rest of the chain, so under `nim js` a loop's
# elements took their keys before the enclosing element's and its earlier
# siblings'. Statements that are not markup (`let`, `var`, calls) are still
# hoisted to the start of the block, or of the branch or loop body they are
# written in (`stmts`).
# ---------------------------------------------------------------------------

proc ssrNodeInto(node, stmts, acc, res: NimNode): bool {.compileTime.}

proc ssrAdd(acc, res, part: NimNode) {.compileTime.} =
  ## Appends `part` (a string expression) to the result `res`, as the next
  ## statement of `acc`. A literal right after a literal append is merged
  ## into it, so the static parts of the markup cost one append each.
  if part.kind == nnkStrLit and acc.len > 0:
    let last = acc[^1]
    if last.kind == nnkCall and last.len == 2 and last[0].kind == nnkDotExpr and
        last[0][0] == res and last[1].kind == nnkStrLit:
      last[1] = newStrLitNode(last[1].strVal & part.strVal)
      return
  acc.add(newCall(newDotExpr(res, ident"add"), part))

proc ssrVoidElementInto(tagName: string; acc, res: NimNode) {.compileTime.} =
  ## A bare void element (`br`, `hr`): `<br />`, with its hydration key.
  ssrAdd(acc, res, newStrLitNode("<" & tagName))
  ssrAdd(acc, res, newCall(bindSym"ssrHydrationKey", newLit(false)))
  ssrAdd(acc, res, newStrLitNode(" />"))

proc ssrChildrenInto(body, stmts, acc, res: NimNode) {.compileTime.}

proc ssrBranchBody(body, res: NimNode): NimNode {.compileTime.} =
  ## The statements of a branch or loop body: its own non-markup statements,
  ## then the appends of its markup.
  let branchStmts = newStmtList()
  let branchAcc = newStmtList()
  ssrChildrenInto(body, branchStmts, branchAcc, res)
  result = newStmtList()
  for s in branchStmts:
    result.add(s)
  for s in branchAcc:
    result.add(s)
  if result.len == 0:
    result.add(nnkDiscardStmt.newTree(newEmptyNode()))

proc ssrChildrenInto(body, stmts, acc, res: NimNode) {.compileTime.} =
  ## Appends the markup of a list of SSR children to `res` (statements into
  ## `acc`); the children's other statements go to `stmts`.
  for child in body:
    case child.kind
    of nnkCall, nnkCommand:
      discard ssrNodeInto(child, stmts, acc, res)
    of nnkIdent:
      # Bare identifier — check if it's a known HTML void element (e.g. `br`, `hr`, `img`)
      let tagName = resolveTagName(child.strVal)
      if isDoctypeNode(child):
        misplacedDoctype(child)
      elif isVoidElement(tagName):
        ssrVoidElementInto(tagName, acc, res)
      else:
        # Not a void element — pass through as Nim code
        stmts.add(child)
    of nnkStmtList:
      ssrChildrenInto(child, stmts, acc, res)
    of nnkIfStmt, nnkWhenStmt:
      # A plain `if` whose branches contain DSL nodes: an `if` statement
      # whose branches append their markup. A `when` stays a `when`, so its
      # branch is chosen at compile time, as on the client.
      let ifStmt = newNimNode(child.kind)
      for branch in child:
        case branch.kind
        of nnkElifBranch:
          ifStmt.add(nnkElifBranch.newTree(branch[0], ssrBranchBody(branch[^1], res)))
        of nnkElse:
          ifStmt.add(nnkElse.newTree(ssrBranchBody(branch[^1], res)))
        else:
          discard
      acc.add(ifStmt)
    of nnkForStmt:
      # A plain `for` loop whose body contains DSL nodes: the same loop,
      # appending its body's markup on each iteration.
      let forLoop = newNimNode(nnkForStmt)
      for j in 0 ..< child.len - 2:
        forLoop.add(child[j])
      forLoop.add(child[^2])
      forLoop.add(ssrBranchBody(child[^1], res))
      acc.add(forLoop)
    of nnkCaseStmt:
      # A plain `case` whose branches contain DSL nodes: a `case` statement
      # whose branches append their markup.
      let caseStmt = newNimNode(nnkCaseStmt)
      caseStmt.add(child[0]) # case expression
      for j in 1 ..< child.len:
        let branch = child[j]
        case branch.kind
        of nnkOfBranch:
          let newBranch = newNimNode(nnkOfBranch)
          for k in 0 ..< branch.len - 1:
            newBranch.add(branch[k])
          newBranch.add(ssrBranchBody(branch[^1], res))
          caseStmt.add(newBranch)
        of nnkElse:
          caseStmt.add(nnkElse.newTree(ssrBranchBody(branch[^1], res)))
        else:
          caseStmt.add(branch)
      acc.add(caseStmt)
    else:
      # Pass through arbitrary Nim statements
      rejectMarkupInStatement(child)
      stmts.add(child)

proc ssrNodeInto(node, stmts, acc, res: NimNode): bool {.compileTime.} =
  ## Appends the markup of a single SSR node to `res` (statements into
  ## `acc`); false, with nothing appended, for a node that is not a call.

  if node.kind in {nnkCall, nnkCommand}:
    let name = callHeadName(node)

    # A fragment's children, rendered where it stands; no element, no key.
    if isFragmentNode(node):
      ssrChildrenInto(fragmentBody(node), stmts, acc, res)
      return true
    if isDoctypeNode(node):
      misplacedDoctype(node)

    # Handle `text` calls
    if name == "text":
      ssrAdd(acc, res, newCall(ident"escapeHtml", node[1]))
      return true

    # Handle `raw` calls - insert pre-rendered HTML without escaping
    if name == "raw":
      ssrAdd(acc, res, scopedInstanceExpr(node, node[1]))
      return true
    # `closureScope:`: its children, inside Nim's own `closureScope`.
    if isClosureScopeNode(node):
      acc.add(newCall(ident"closureScope", ssrBranchBody(closureScopeBody(node), res)))
      return true
    if hasChildBlock(node):
      serverChildBlock(node)
    if isPlaceNode(node):
      # Markup built elsewhere, or the caller's own `place` (see
      # "Nodes built elsewhere"), bound first and then appended.
      let placed = genName("placed")
      acc.add(newLetStmt(placed, placedValue(node, serverIsBuilt(node[1]))))
      ssrAdd(acc, res, placed)
      return true
    if name.len == 0 or not isElementCall(name, node):
      # Markup built elsewhere (see "Nodes built elsewhere").
      let value = scopedInstanceExpr(node, node)
      acc.add(voidIsNotAChild(value,
        newCall(newDotExpr(res, ident"add"), value.copyNimTree), node))
      return true

    # Handle element nodes
    let htmlTag = resolveTagName(name)
    let privacy = explicitPublicPrivacy(node, htmlTag)
    let isVoid = isVoidElement(htmlTag)

    # Build the opening tag as a string expression
    var tagParts: seq[NimNode] = @[]
    tagParts.add(newStrLitNode("<" & htmlTag))
    # The element's hydration key (markers.nim). Taken here, before the
    # children's, so that keys follow document order as the client's
    # `createElement` calls do. The force flag is patched in below once the
    # arguments have been read.
    let keyCall = newCall(bindSym"ssrHydrationKey", newLit(false))
    tagParts.add(keyCall)
    let stableId = elementIid(node)
    if stableId.len > 0:
      tagParts.add(newLit(" data-iid=\""))
      tagParts.add(newCall(ident"escapeAttr", newCall(bindSym"ssrRuntimeIid", newLit(stableId))))
      tagParts.add(newLit("\""))

    # SGR-M1b: in an editor build, carry the source location in the markup.
    # String mode has no renderer to call and no element handle to hand a
    # recorder, but its output IS the HTML the Web preview loads in an iframe.
    #
    # The attribute is `data-isonim-src`, and the name is not a new invention:
    # the editor's preview bridge ALREADY parses it
    # (`editor/views/component_edit.nim`, `parseSource` / `sourceKeyFor` /
    # `layerTree`), and the editor spec's § "Compile-Time Source Mapping"
    # specifies exactly this attribute. Until now nothing emitted it, so every
    # element fell back to `fallbackSource`. This is the producer for a
    # consumer that was already written.
    #
    # No parent attribute: `layerTree()` derives parentage by walking
    # `parentElement` in the rendered DOM, and in string mode the nesting IS
    # the linkage. Emitting it again would be a second source of truth that
    # could disagree with the tree the browser actually built.
    #
    # In a production build `sceneGraphEnabled` is false and not one byte of
    # this is emitted.
    let ssrSceneId = sceneElementId(node)
    when sceneGraphEnabled:
      tagParts.add(newStrLitNode(
        " data-isonim-src=\"" & ssrSceneId & "\"" &
        " data-isonim-tag=\"" & htmlTag & "\""))

    if privacy == ipPublic:
      tagParts.add(newLit(" data-isonim-public=\"true\""))

    # Collect attributes and children
    var childBody: NimNode = nil
    var hasHydrationKey = false
    var styleBindings: seq[StyleBinding] = @[]

    for i in 1 ..< node.len:
      let arg = node[i]
      case arg.kind
      of nnkExprEqExpr:
        if arg[0].kind == nnkRefTy:
          # `ref = x` binds the client's element; there is none on the server.
          continue
        let attrName = attrNameStr(arg[0])
        if attrName.toLowerAscii == "data-isonim-record":
          error("use the typed record = true/false directive", arg)
        let authoredVal = arg[1]
        # Only raw string literals were validated by inputPrivacy. Other
        # forms, including dollar-prefix literals, need the exact value guard.
        let attrVal = if authoredVal.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
            checkedPrivacyValue(privacy, htmlTag, attrName, authoredVal)
          else: authoredVal
        if attrName != "record" and not (privacy == ipPublic and
            attrName.toLowerAscii in ["public", "sensitive"]):
          collectAttrBindings(styleBindings, attrName, authoredVal)

        if privacy == ipPublic and attrName.toLowerAscii in ["public", "sensitive"]:
          discard # Typed metadata, never an authored HTML attribute.
        elif attrName == "record":
          tagParts.add(newStrLitNode(" data-isonim-record=\""))
          tagParts.add(newCall(bindSym"recordDirective", attrVal))
          tagParts.add(newStrLitNode("\""))
        elif stableIdsEnabled and attrName == "key":
          discard
        elif isEventHandler(attrName):
          # A listener has no markup; a string value is the inline-handler
          # attribute (see "Inline event-handler attributes").
          let written = newCall(ident"&", newCall(ident"&",
            newStrLitNode(" " & attrName & "=\""),
            newCall(ident"escapeAttr", attrVal)), newStrLitNode("\""))
          if isStringLiteral(authoredVal):
            tagParts.add(written)
          else:
            tagParts.add(whenStringTyped(attrVal, written, newStrLitNode("")))
        elif attrName == "needsId" or attrName == "hydrate":
          # Special: mark for hydration key
          hasHydrationKey = true
        elif not isDynamic(attrVal):
          # Static attribute
          tagParts.add(newStrLitNode(" " & attrName & "=\""))
          tagParts.add(newCall(ident"escapeAttr", attrVal))
          tagParts.add(newStrLitNode("\""))
        else:
          # Dynamic attribute
          tagParts.add(newStrLitNode(" " & attrName & "=\""))
          tagParts.add(newCall(ident"escapeAttr", attrVal))
          tagParts.add(newStrLitNode("\""))

      of nnkStmtList:
        childBody = arg

      of nnkCall, nnkCommand:
        # Inline child - treat as part of children
        if childBody == nil:
          childBody = newStmtList(arg)
        else:
          childBody.add(arg)
      else:
        discard

    # DSE: the SSR counterpart of `noteProperties`. String mode has no
    # element handle to hand a recorder, but its output IS the HTML the Web
    # preview loads, and the editor reads provenance off the rendered DOM --
    # `data-isonim-props` sits beside `data-isonim-src` and is read by the
    # same walk. Inside the same `when` for the same reason: in a production
    # build not one byte of this is emitted.
    reportUnresolved(styleBindings, node)
    when sceneGraphEnabled:
      if styleBindings.len > 0:
        tagParts.add(newStrLitNode(
          " data-isonim-props=\"" &
          htmlAttrEscape(encodeStyleBindings(styleBindings)) & "\""))

    # `hydrate = true` asks for a key even outside a hydratable render.
    if hasHydrationKey:
      keyCall[1] = newLit(true)

    # The opening tag, then the children, then the closing tag: appended in
    # document order, so the children's keys follow this element's.
    tagParts.add(newStrLitNode(if isVoid: " />" else: ">"))
    for part in tagParts:
      ssrAdd(acc, res, part)

    if not isVoid:
      # Process children. SGR-M1b: this element is their parent.
      if childBody != nil:
        parentIdStack.add ssrSceneId
        ssrChildrenInto(childBody, stmts, acc, res)
        discard parentIdStack.pop()

      ssrAdd(acc, res, newStrLitNode("</" & htmlTag & ">"))

    result = true

  else:
    return false

const topLevelControlFlow = {
  nnkIfStmt, nnkIfExpr, nnkCaseStmt, nnkForStmt, nnkWhileStmt,
  nnkWhenStmt, nnkTryStmt, nnkBlockStmt,
}
  ## Statement kinds that are valid DSL *children* but not valid DSL *roots*.
  ## See `ssrTopLevelInto` for why they are rejected rather than rendered.

proc quotedBlockName(macroName: string): string {.compileTime.} =
  ## How a refusal names the block: "`ui:`", "`uiWrite`".
  if macroName == "ui": "`ui:`" else: "`" & macroName & "`"

proc checkTopLevelNode(node: NimNode; macroName: string) {.compileTime.} =
  ## The checks every server backend makes on a node at the top level of a
  ## block before rendering it: control flow there is a compile error (it has
  ## no element to be a child of), and so is a `doctype` outside a root
  ## fragment. `macroName` is the macro the block belongs to, for the message.
  let name = quotedBlockName(macroName)
  if node.kind in topLevelControlFlow:
    let keyword = controlFlowKeyword(node)
    # Only suggest what works for this kind. Every backend renders the
    # markup in an `if`, a `case`, a `for` or a `when` inside an element or
    # a `fragment:`; a `while`, `try` or `block` holding markup is refused
    # there too (`rejectMarkupInStatement`), so the one fix is to move it
    # out of the block.
    let fix =
      if node.kind notin markuplessControlFlow:
        "Put the control flow inside a `fragment:` (which renders its " &
        "children with no wrapper) or inside an element (e.g. `tdiv:`), " &
        "where it renders normally, or move it outside the " & name &
        " block and keep one " & name & " per branch."
      else:
        "The DSL renders markup inside an `if`, a `case`, a `for` or a " &
        "`when`, but not inside a `" & keyword & "`, so neither a " &
        "`fragment:` nor an enclosing element helps here. Move the `" &
        keyword & "` outside the " & name & " block and keep one " & name &
        " per branch (or per iteration)."
    error(macroName & ": cannot render a `" & keyword &
      "` at the top level of the block: there is no element for its branches " &
      "to be children of, and a " & name & " block must evaluate to markup. " &
      fix, node)

  if isDoctypeNode(node):
    misplacedDoctype(node)

proc rejectUnrenderableTopLevel(node: NimNode; macroName: string) {.compileTime.} =
  ## Any other node a server backend cannot render at the top level of a block.
  let name = quotedBlockName(macroName)
  error(macroName & ": cannot render " & $node.kind & " at the top level of the " &
    "block. A " & name & " block must evaluate to markup; only element calls, " &
    "`text`, `raw` and bare void elements are renderable here.", node)

proc ssrTopLevelInto(node, stmts, acc, res: NimNode): bool {.compileTime.} =
  ## Render one node appearing at the top level of a `ui:` block, or reject it
  ## at compile time. False for a node that carries no markup (a comment).
  ##
  ## The string backend can only turn *elements* into an HTML expression. Until
  ## this proc existed, anything else at the top level was dropped in silence:
  ## the node walk returned nothing, `uiSsrImpl` emitted an empty `block:`, and the
  ## enclosing proc returned its default "" — no error, no warning, a blank
  ## page. The failure mode reached production: `isonim-platform`'s
  ## `dashboard/src/onboarding_pages.nim` opened `stepCard`'s `ui:` block with
  ## a bare `case step`, and that card rendered as nothing at all.
  ##
  ## The rule is therefore: a `ui:` block that cannot be rendered does not
  ## compile. Control flow gets its own message because it is the common
  ## mistake and, for an `if`, a `case` or a `for`, one with a mechanical fix —
  ## nest it one level inside an element, where `ssrChildrenInto` already
  ## renders it correctly. The stream backend (`collectTopLevel`) makes the
  ## same checks.
  checkTopLevelNode(node, "ui")

  # Doc comments survive into the AST and carry no markup; they are the one
  # thing that may legitimately render to nothing.
  if node.kind == nnkCommentStmt:
    return false

  # Bare void-element idents (`br`, `hr`) are legal children; accept them as
  # roots too rather than rejecting a form the nested path already allows.
  if node.kind == nnkIdent and isVoidElement(resolveTagName(node.strVal)):
    ssrVoidElementInto(resolveTagName(node.strVal), acc, res)
    return true

  if not ssrNodeInto(node, stmts, acc, res):
    rejectUnrenderableTopLevel(node, "ui")
  result = true

proc ssrRootFragmentInto(node, stmts, acc, res: NimNode) {.compileTime.} =
  ## A `fragment:` that is the whole block: its children's markup, after
  ## `<!DOCTYPE html>` when it starts with `doctype`.
  let (hasDoctype, children) = rootFragmentParts(node)
  if hasDoctype:
    ssrAdd(acc, res, newStrLitNode(doctypeMarkup))
  ssrChildrenInto(children, stmts, acc, res)

proc uiSsrImpl(body: NimNode): NimNode {.compileTime.} =
  ## Shared SSR implementation used by both `ui` (no renderer) and `uiString`.
  ##
  ## The block evaluates to the markup: `block: <statements>; var res = "";
  ## <appends>; res` (see "SSR mode (string building)" above).
  let registrations = prepareStableIds(body, isElementCall, attrNameStr)
  let stmts = newStmtList()
  stmts.add(registrations)
  let res = genSym(nskVar, "ssrHtml")
  let acc = newStmtList()
  var rendered = false

  case body.kind
  of nnkStmtList:
    if body.len == 1 and isFragmentNode(body[0]):
      ssrRootFragmentInto(body[0], stmts, acc, res)
      rendered = true
    elif body.len == 1:
      rendered = ssrTopLevelInto(body[0], stmts, acc, res)
    else:
      # Multiple top-level nodes: wrap in a div. The client wraps them in a
      # div too (`buildClientTree`), so the wrapper takes the first key.
      ssrAdd(acc, res, newStrLitNode("<div"))
      ssrAdd(acc, res, newCall(bindSym"ssrHydrationKey", newLit(false)))
      ssrAdd(acc, res, newStrLitNode(">"))
      for child in body:
        discard ssrTopLevelInto(child, stmts, acc, res)
      ssrAdd(acc, res, newStrLitNode("</div>"))
      rendered = true

  of nnkCall, nnkCommand:
    if isFragmentNode(body):
      ssrRootFragmentInto(body, stmts, acc, res)
      rendered = true
    else:
      rendered = ssrTopLevelInto(body, stmts, acc, res)

  else:
    error("ui expects a DSL body block", body)

  # An empty block would compile to `block: discard`, leave the enclosing
  # proc's `result` at "" and render nothing — the silent blank this whole
  # path exists to prevent. A `ui:` block with no markup in it is an error.
  if not rendered:
    error("ui: the block contains no markup, so it cannot produce HTML.", body)

  stmts.add(newVarStmt(res, newStrLitNode("")))
  for s in acc:
    stmts.add(s)
  stmts.add(res)

  result = newBlockStmt(stmts)

# ---------------------------------------------------------------------------
# Streaming SSR mode — IR-based pipeline
#
# This backend uses an intermediate representation (StreamOp) because
# stream.write() calls have per-call overhead that benefits from batching.
# The IR enables a coalescing pass that merges adjacent static string
# fragments into a single write call at compile time.
#
# The string-mode backend (above) does NOT use this IR: it appends to one
# result string, and merges adjacent literal appends as it goes (`ssrAdd`). The client-mode backend
# (further above) also doesn't use it because createElement/appendChild
# calls have no meaningful merge semantics.
#
# Pipeline:
#   1. collect:  DSL → seq[StreamOp]
#   2. coalesce: merge adjacent sokStatic ops
#   3. emit:     seq[StreamOp] → NimNode AST (stream.write / writeEscapedHtml)
# ---------------------------------------------------------------------------

type
  StreamOpKind* = enum
    sokStatic       ## Literal string fragment (e.g. "<div class=\"x\">")
    sokEscapedHtml  ## Dynamic text content (needs HTML escaping)
    sokEscapedAttr  ## Dynamic attribute value (needs attr escaping)
    sokRaw          ## Raw expression (no escaping, e.g. raw "...")
    sokHydrationKey ## The element's hydration key (markers.nim)
    sokInlineHandler ## A non-literal `on*` value: its attribute when it is a string
    sokNimStmt      ## Pass-through Nim statement (let, var, discard, etc.)
    sokIf           ## if/elif/else control flow
    sokFor          ## for loop
    sokCase         ## case statement
    sokClosureScope ## `closureScope:` around its children

  StreamOp* = ref object
    case kind*: StreamOpKind
    of sokStatic:
      text*: string
    of sokEscapedHtml, sokEscapedAttr, sokRaw:
      expr*: NimNode
      site*: NimNode
        ## for a `sokRaw` placing markup built elsewhere: the authored call,
        ## so a call that returns nothing is reported at it; nil otherwise
    of sokHydrationKey:
      forceKey*: bool  ## `hydrate = true`: a key even outside a hydratable render
    of sokInlineHandler:
      handlerAttr*: string   ## the attribute name as written (`onsubmit`)
      handlerExpr*: NimNode  ## the authored value
    of sokNimStmt:
      stmt*: NimNode
    of sokIf:
      ifBranches*: seq[tuple[cond: NimNode; body: seq[StreamOp]]]
        ## cond is nil for the else branch
      ifIsWhen*: bool
        ## a `when`: emitted as a `when`, so the branch is chosen at
        ## compile time
    of sokFor:
      forVars*: seq[NimNode]   ## loop variables
      forIter*: NimNode        ## iterator expression
      forBody*: seq[StreamOp]
    of sokCase:
      caseExpr*: NimNode
      caseOfBranches*: seq[tuple[values: seq[NimNode]; body: seq[StreamOp]]]
      caseElse*: seq[StreamOp] ## empty if no else branch
    of sokClosureScope:
      scopeBody*: seq[StreamOp]

# ---------------------------------------------------------------------------
# Phase 1: Collect DSL → seq[StreamOp]
# ---------------------------------------------------------------------------

proc escapeAttrCompileTime(s: string): string {.compileTime.} =
  ## Escape " and & for HTML attribute context at compile time.
  result = newStringOfCap(s.len)
  for c in s:
    case c
    of '"': result.add "&quot;"
    of '&': result.add "&amp;"
    else: result.add c

proc collectNode(node: NimNode; ops: var seq[StreamOp]) {.compileTime.}

proc collectVoidElement(tagName: string; ops: var seq[StreamOp]) {.compileTime.} =
  ## A bare void element (`br`, `hr`): `<br />`, with its hydration key.
  ops.add(StreamOp(kind: sokStatic, text: "<" & tagName))
  ops.add(StreamOp(kind: sokHydrationKey))
  ops.add(StreamOp(kind: sokStatic, text: " />"))

proc collectChildren(body: NimNode; ops: var seq[StreamOp]) {.compileTime.} =
  var i = 0
  while i < body.len:
    let child = body[i]
    case child.kind
    of nnkCall, nnkCommand:
      collectNode(child, ops)
    of nnkIdent:
      let tagName = resolveTagName(child.strVal)
      if isDoctypeNode(child):
        misplacedDoctype(child)
      elif isVoidElement(tagName):
        collectVoidElement(tagName, ops)
      else:
        ops.add(StreamOp(kind: sokNimStmt, stmt: child))
    of nnkStmtList:
      collectChildren(child, ops)
    of nnkIfStmt, nnkWhenStmt:
      var branches: seq[tuple[cond: NimNode; body: seq[StreamOp]]]
      for branch in child:
        case branch.kind
        of nnkElifBranch:
          var branchOps: seq[StreamOp]
          collectChildren(branch[^1], branchOps)
          branches.add((cond: branch[0], body: branchOps))
        of nnkElse:
          var branchOps: seq[StreamOp]
          collectChildren(branch[^1], branchOps)
          branches.add((cond: NimNode(nil), body: branchOps))
        else: discard
      ops.add(StreamOp(kind: sokIf, ifBranches: branches,
        ifIsWhen: child.kind == nnkWhenStmt))
    of nnkForStmt:
      var forBody: seq[StreamOp]
      collectChildren(child[^1], forBody)
      var forVars: seq[NimNode]
      for j in 0 ..< child.len - 2:
        forVars.add(child[j])
      ops.add(StreamOp(kind: sokFor,
        forVars: forVars,
        forIter: child[^2],
        forBody: forBody))
    of nnkCaseStmt:
      var ofBranches: seq[tuple[values: seq[NimNode]; body: seq[StreamOp]]]
      var elseOps: seq[StreamOp]
      for j in 1 ..< child.len:
        let branch = child[j]
        case branch.kind
        of nnkOfBranch:
          var branchOps: seq[StreamOp]
          collectChildren(branch[^1], branchOps)
          var values: seq[NimNode]
          for k in 0 ..< branch.len - 1:
            values.add(branch[k])
          ofBranches.add((values: values, body: branchOps))
        of nnkElse:
          collectChildren(branch[^1], elseOps)
        else: discard
      ops.add(StreamOp(kind: sokCase,
        caseExpr: child[0],
        caseOfBranches: ofBranches,
        caseElse: elseOps))
    else:
      rejectMarkupInStatement(child)
      ops.add(StreamOp(kind: sokNimStmt, stmt: child))
    inc i

proc collectNode(node: NimNode; ops: var seq[StreamOp]) {.compileTime.} =
  if node.kind in {nnkCall, nnkCommand}:
    let name = callHeadName(node)

    # A fragment's children, written where it stands; no element, no key.
    if isFragmentNode(node):
      collectChildren(fragmentBody(node), ops)
      return
    if isDoctypeNode(node):
      misplacedDoctype(node)

    if name == "text":
      ops.add(StreamOp(kind: sokEscapedHtml, expr: node[1]))
      return
    if name == "raw":
      ops.add(StreamOp(kind: sokRaw, expr: scopedInstanceExpr(node, node[1])))
      return
    # `closureScope:`: its children, inside Nim's own `closureScope`.
    if isClosureScopeNode(node):
      var scoped: seq[StreamOp]
      collectChildren(closureScopeBody(node), scoped)
      ops.add(StreamOp(kind: sokClosureScope, scopeBody: scoped))
      return
    if hasChildBlock(node):
      serverChildBlock(node)
    if isPlaceNode(node):
      # Markup built elsewhere, or the caller's own `place` (see
      # "Nodes built elsewhere"), bound first and then written.
      let placed = genName("placed")
      ops.add(StreamOp(kind: sokNimStmt,
        stmt: newLetStmt(placed, placedValue(node, serverIsBuilt(node[1])))))
      ops.add(StreamOp(kind: sokRaw, expr: placed))
      return
    if name.len == 0 or not isElementCall(name, node):
      # Markup built elsewhere (see "Nodes built elsewhere"); a call that
      # returns nothing is reported when the write is emitted.
      let value = scopedInstanceExpr(node, node)
      ops.add(StreamOp(kind: sokRaw, expr: value, site: node))
      return

    let htmlTag = resolveTagName(name)
    let privacy = explicitPublicPrivacy(node, htmlTag)
    let isVoid = isVoidElement(htmlTag)

    # Build opening tag, concatenating static attributes at compile time
    var openTag = "<" & htmlTag
    var childBody: NimNode = nil

    # We accumulate static parts into openTag and flush when a dynamic
    # part is encountered. The hydration key comes first, right after the
    # tag name (document order, as in string mode).
    var pendingOps: seq[StreamOp]
    pendingOps.add(StreamOp(kind: sokStatic, text: openTag))
    openTag = ""
    let keyOp = StreamOp(kind: sokHydrationKey)
    pendingOps.add(keyOp)
    let stableId = elementIid(node)
    if stableId.len > 0:
      pendingOps.add(StreamOp(kind: sokStatic, text: " data-iid=\""))
      pendingOps.add(StreamOp(kind: sokEscapedAttr,
        expr: newCall(bindSym"ssrRuntimeIid", newLit(stableId))))
      pendingOps.add(StreamOp(kind: sokStatic, text: "\""))

    if privacy == ipPublic:
      openTag.add(" data-isonim-public=\"true\"")

    for i in 1 ..< node.len:
      let arg = node[i]
      case arg.kind
      of nnkExprEqExpr:
        if arg[0].kind == nnkRefTy:
          continue  # `ref = x` binds the client's element
        let attrName = attrNameStr(arg[0])
        if attrName.toLowerAscii == "data-isonim-record":
          error("use the typed record = true/false directive", arg)
        let authoredVal = arg[1]
        # Only raw string literals were validated by inputPrivacy. Other
        # forms, including dollar-prefix literals, need the exact value guard.
        let attrVal = if authoredVal.kind notin {nnkStrLit, nnkRStrLit, nnkTripleStrLit}:
            checkedPrivacyValue(privacy, htmlTag, attrName, authoredVal)
          else: authoredVal

        if privacy == ipPublic and attrName.toLowerAscii in ["public", "sensitive"]:
          discard # Typed metadata, never an authored HTML attribute.
        elif attrName == "record":
          openTag.add(" data-isonim-record=\"")
          pendingOps.add(StreamOp(kind: sokStatic, text: openTag))
          openTag = "\""
          pendingOps.add(StreamOp(kind: sokEscapedAttr,
            expr: newCall(bindSym"recordDirective", attrVal)))
        elif stableIdsEnabled and attrName == "key":
          discard
        elif isEventHandler(attrName):
          # A listener has no markup; a string value is the inline-handler
          # attribute (see "Inline event-handler attributes"). A literal is
          # escaped now, like a static attribute; any other value is typed
          # by the compiler in the emitted code.
          if isStringLiteral(attrVal):
            openTag.add(" " & attrName & "=\"" & escapeAttrCompileTime(
                attrVal.strVal) & "\"")
          else:
            pendingOps.add(StreamOp(kind: sokStatic, text: openTag))
            openTag = ""
            pendingOps.add(StreamOp(kind: sokInlineHandler,
              handlerAttr: attrName, handlerExpr: attrVal))
        elif attrName == "needsId" or attrName == "hydrate":
          keyOp.forceKey = true
        elif not isDynamic(attrVal):
          # Static attribute — concatenate into the opening tag string
          # Escape the value at compile time for HTML attribute context
          openTag.add(" " & attrName & "=\"" & escapeAttrCompileTime(
              attrVal.strVal) & "\"")
        else:
          # Dynamic attribute — flush static, add escaped attr
          openTag.add(" " & attrName & "=\"")
          pendingOps.add(StreamOp(kind: sokStatic, text: openTag))
          openTag = ""
          pendingOps.add(StreamOp(kind: sokEscapedAttr, expr: attrVal))
          openTag = "\""
      of nnkStmtList:
        childBody = arg
      of nnkCall, nnkCommand:
        if childBody == nil:
          childBody = newStmtList(arg)
        else:
          childBody.add(arg)
      else: discard

    if isVoid:
      openTag.add(" />")
      pendingOps.add(StreamOp(kind: sokStatic, text: openTag))
      for op in pendingOps:
        ops.add(op)
    else:
      openTag.add(">")
      pendingOps.add(StreamOp(kind: sokStatic, text: openTag))
      for op in pendingOps:
        ops.add(op)

      if childBody != nil:
        collectChildren(childBody, ops)

      ops.add(StreamOp(kind: sokStatic, text: "</" & htmlTag & ">"))

proc collectTopLevel(node: NimNode; ops: var seq[StreamOp];
    macroName: string): bool {.compileTime.} =
  ## One node at the top level of a stream-mode block, or a compile error.
  ## False for a node that carries no markup (a comment), as in string mode.
  ##
  ## The same rule as the string backend's (`ssrTopLevelInto`): a node that
  ## cannot be written there does not compile. `collectNode` writes only
  ## calls and returns without an op for anything else, so before this check
  ## a top-level `if` / `case` / `for` (or a `let`) compiled and wrote
  ## nothing: a blank page, or a branch missing from the wrapper `div`.
  checkTopLevelNode(node, macroName)
  # A doc comment carries no markup, and writes none.
  if node.kind == nnkCommentStmt:
    return false
  # Bare void-element idents (`br`, `hr`), as in an element's body.
  if node.kind == nnkIdent and isVoidElement(resolveTagName(node.strVal)):
    collectVoidElement(resolveTagName(node.strVal), ops)
    return true
  if node.kind notin {nnkCall, nnkCommand}:
    rejectUnrenderableTopLevel(node, macroName)
  collectNode(node, ops)
  result = true

# ---------------------------------------------------------------------------
# Phase 2: Optimize — coalesce adjacent sokStatic ops
# ---------------------------------------------------------------------------

proc coalesce(ops: seq[StreamOp]): seq[StreamOp] {.compileTime.} =
  ## Merge adjacent sokStatic ops into one. Recurse into control flow.
  result = @[]
  var accum = ""

  for op in ops:
    if op.kind == sokStatic:
      accum.add(op.text)
    else:
      if accum.len > 0:
        result.add(StreamOp(kind: sokStatic, text: accum))
        accum = ""
      case op.kind
      of sokIf:
        var newBranches: seq[tuple[cond: NimNode; body: seq[StreamOp]]]
        for branch in op.ifBranches:
          newBranches.add((cond: branch.cond, body: coalesce(branch.body)))
        result.add(StreamOp(kind: sokIf, ifBranches: newBranches,
          ifIsWhen: op.ifIsWhen))
      of sokFor:
        result.add(StreamOp(kind: sokFor,
          forVars: op.forVars, forIter: op.forIter,
          forBody: coalesce(op.forBody)))
      of sokCase:
        var newBranches: seq[tuple[values: seq[NimNode]; body: seq[StreamOp]]]
        for branch in op.caseOfBranches:
          newBranches.add((values: branch.values, body: coalesce(branch.body)))
        result.add(StreamOp(kind: sokCase,
          caseExpr: op.caseExpr,
          caseOfBranches: newBranches,
          caseElse: coalesce(op.caseElse)))
      of sokClosureScope:
        result.add(StreamOp(kind: sokClosureScope, scopeBody: coalesce(op.scopeBody)))
      else:
        result.add(op)

  if accum.len > 0:
    result.add(StreamOp(kind: sokStatic, text: accum))

# ---------------------------------------------------------------------------
# Phase 3: Emit AST from optimized ops
# ---------------------------------------------------------------------------

proc emit(ops: seq[StreamOp]; streamSym: NimNode;
    stmts: NimNode) {.compileTime.} =
  for op in ops:
    case op.kind
    of sokStatic:
      stmts.add(newCall(newDotExpr(streamSym, ident"write"),
        newStrLitNode(op.text)))
    of sokEscapedHtml:
      stmts.add(newCall(ident"writeEscapedHtml", streamSym, op.expr))
    of sokEscapedAttr:
      stmts.add(newCall(ident"writeEscapedAttr", streamSym, op.expr))
    of sokRaw:
      let write = newCall(newDotExpr(streamSym, ident"write"), op.expr)
      if op.site != nil:
        stmts.add(voidIsNotAChild(op.expr, write, op.site))
      else:
        stmts.add(write)
    of sokHydrationKey:
      stmts.add(newCall(newDotExpr(streamSym, ident"write"),
        newCall(bindSym"ssrHydrationKey", newLit(op.forceKey))))
    of sokInlineHandler:
      let writes = newStmtList(
        newCall(newDotExpr(streamSym, ident"write"),
          newStrLitNode(" " & op.handlerAttr & "=\"")),
        newCall(ident"writeEscapedAttr", streamSym, op.handlerExpr.copyNimTree),
        newCall(newDotExpr(streamSym, ident"write"), newStrLitNode("\"")))
      stmts.add(whenStringTyped(op.handlerExpr, writes,
        newStmtList(nnkDiscardStmt.newTree(newEmptyNode()))))
    of sokNimStmt:
      stmts.add(op.stmt)
    of sokIf:
      var ifNode = newNimNode(if op.ifIsWhen: nnkWhenStmt else: nnkIfStmt)
      for branch in op.ifBranches:
        let branchStmts = newStmtList()
        emit(branch.body, streamSym, branchStmts)
        if branch.cond != nil:
          ifNode.add(newNimNode(nnkElifBranch).add(branch.cond, branchStmts))
        else:
          ifNode.add(newNimNode(nnkElse).add(branchStmts))
      stmts.add(ifNode)
    of sokFor:
      let forBody = newStmtList()
      emit(op.forBody, streamSym, forBody)
      var forNode = newNimNode(nnkForStmt)
      for v in op.forVars:
        forNode.add(v)
      forNode.add(op.forIter)
      forNode.add(forBody)
      stmts.add(forNode)
    of sokCase:
      var caseNode = newNimNode(nnkCaseStmt)
      caseNode.add(op.caseExpr)
      for branch in op.caseOfBranches:
        let branchStmts = newStmtList()
        emit(branch.body, streamSym, branchStmts)
        var ofBranch = newNimNode(nnkOfBranch)
        for v in branch.values:
          ofBranch.add(v)
        ofBranch.add(branchStmts)
        caseNode.add(ofBranch)
      if op.caseElse.len > 0:
        let elseStmts = newStmtList()
        emit(op.caseElse, streamSym, elseStmts)
        caseNode.add(newNimNode(nnkElse).add(elseStmts))
      stmts.add(caseNode)
    of sokClosureScope:
      let scoped = newStmtList()
      emit(op.scopeBody, streamSym, scoped)
      if scoped.len == 0:
        scoped.add(nnkDiscardStmt.newTree(newEmptyNode()))
      stmts.add(newCall(ident"closureScope", scoped))

# ---------------------------------------------------------------------------
# Pipeline entry point
# ---------------------------------------------------------------------------

proc uiStreamImpl*(streamSym: NimNode; body: NimNode;
    macroName = "uiWrite"): NimNode {.compileTime.} =
  ## Streaming SSR codegen pipeline: DSL → collect → coalesce → emit.
  ## Adjacent static string writes are coalesced into a single write call
  ## at compile time. `macroName` names the calling macro in the compile
  ## errors for a node that cannot be written at the top level.
  let registrations = prepareStableIds(body, isElementCall, attrNameStr)
  var ops: seq[StreamOp]

  let rootFragment =
    if body.kind == nnkStmtList and body.len == 1 and isFragmentNode(body[0]): body[0]
    elif isFragmentNode(body): body
    else: nil

  if rootFragment != nil:
    # A fragment that is the whole block: its children, after the doctype
    # when it starts with one.
    let (hasDoctype, children) = rootFragmentParts(rootFragment)
    if hasDoctype:
      ops.add(StreamOp(kind: sokStatic, text: doctypeMarkup))
    collectChildren(children, ops)
  elif body.kind == nnkStmtList:
    if body.len == 1:
      # A block whose only node is a comment would write nothing at all, the
      # silent blank this check exists to prevent; string mode refuses it too.
      if not collectTopLevel(body[0], ops, macroName):
        error(macroName & ": the block contains no markup, so it cannot " &
          "produce HTML.", body)
    else:
      ops.add(StreamOp(kind: sokStatic, text: "<div"))
      ops.add(StreamOp(kind: sokHydrationKey))
      ops.add(StreamOp(kind: sokStatic, text: ">"))
      for child in body:
        discard collectTopLevel(child, ops, macroName)
      ops.add(StreamOp(kind: sokStatic, text: "</div>"))
  elif body.kind in {nnkCall, nnkCommand}:
    discard collectTopLevel(body, ops, macroName)
  else:
    error("ui expects a DSL body block", body)

  let optimized = coalesce(ops)

  let stmts = newStmtList()
  stmts.add(registrations)
  emit(optimized, streamSym, stmts)
  result = newBlockStmt(stmts)

macro uiWrite*(stream: untyped; body: untyped): untyped =
  ## Streaming SSR macro. Writes HTML directly to a FastStreams OutputStream.
  ## No intermediate string allocation — each HTML fragment is written via
  ## stream.write() as it is generated.
  ##
  ## Usage:
  ##   var output = memoryOutput()
  ##   uiWrite(output):
  ##     tdiv(class = "container"):
  ##       h1: text "Hello"
  ##       p: text $someVar
  ##
  ## Generates:
  ##   output.write("<div class=\"container\">")
  ##   output.write("<h1>")
  ##   writeEscapedHtml(output, "Hello")
  ##   output.write("</h1>")
  ##   output.write("<p>")
  ##   writeEscapedHtml(output, $someVar)
  ##   output.write("</p>")
  ##   output.write("</div>")
  ##
  ## Text content and attribute values are escaped directly to the stream
  ## via writeEscapedHtml/writeEscapedAttr — no intermediate string for
  ## the escaped result.
  result = uiStreamImpl(stream, body)

macro ui*(body: untyped): untyped =
  ## SSR-mode DSL macro. When `ui` is called without a renderer argument,
  ## it produces an HTML string from the DSL block.
  ##
  ## Usage:
  ##   proc myPage(): string =
  ##     ui:
  ##       tdiv(class = "container"):
  ##         h1: text "Hello"
  ##         p: text $someVar
  ##
  ## This is the same DSL syntax as `ui(renderer): body`, but targeting
  ## string output instead of a renderer element tree. Dynamic expressions
  ## are evaluated inline (no reactive effects). Event listeners (proc
  ## values) are omitted; a string `on*` value is written as its attribute.
  result = uiSsrImpl(body)

macro isomorphicUi*(renderer: untyped; body: untyped): untyped =
  ## Isomorphic DSL macro: compiles to `ui(renderer)` in client mode
  ## or `ui` (SSR string mode) when `-d:isServer` is defined.
  ##
  ## Usage:
  ##   proc myComponent(renderer: auto): auto =
  ##     isomorphicUi(renderer):
  ##       tdiv: text "works everywhere"
  ##
  ## In client mode, returns a renderer element node.
  ## In SSR mode, returns an HTML string. The renderer param is ignored.
  result = newNimNode(nnkWhenStmt)

  # when defined(isServer): ui: body  (SSR string mode)
  let serverBranch = newNimNode(nnkElifBranch)
  serverBranch.add(newCall(ident"defined", ident"isServer"))
  serverBranch.add(uiSsrImpl(body))

  # else: ui(renderer): body  (client renderer mode)
  let clientBranch = newNimNode(nnkElse)
  clientBranch.add(newCall(ident"ui", renderer, body))

  result.add(serverBranch)
  result.add(clientBranch)
