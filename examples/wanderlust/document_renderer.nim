## Wanderlust — a renderer that writes a view as HTML.
##
## The example's views are generic over the renderer (`renderX*[R, E](r: R;
## ...): E`). The editor's web preview shows a story as a self-contained HTML
## document, so the example needs a renderer whose tree can be written out as
## markup, on every target the example is built for: the editor's JavaScript
## bundle and the C and Node tests, none of which has a document to render
## into.
##
## `DocumentRenderer` builds an in-memory element tree (`DocumentNode`) through
## the renderer interface of `isonim/renderers/abstract_renderer`, and `toHtml`
## writes it as markup. It follows the DOM's semantics where a view could tell
## the difference (`appendChild` moves a node that already has a parent, a
## style set to the empty string is removed, `setTextContent` on an element
## replaces its children).
##
## A document is static: event listeners are accepted and dropped, as
## server-rendered markup drops them.
##
## Escaping (https://html.spec.whatwg.org/multipage/parsing.html#escapingString):
## text is escaped for element content (`<`, `>`, `&`) and every attribute
## value, the `style` attribute included, for a double-quoted attribute
## (`"`, `&`), with `isonim/ssr/escape`. Tag and attribute names come from the
## view's source, never from data.

import isonim/renderers/abstract_renderer
import isonim/ssr/escape

type
  DocumentNodeKind* = enum
    dnkElement  ## An element: a tag, its attributes, styles and children.
    dnkText     ## A text node.

  DocumentNode* = ref object
    ## One node of the tree a view builds.
    kind*: DocumentNodeKind
    tag*: string                             ## The element's tag name.
    text*: string                            ## A text node's text.
    attributes*: seq[(string, string)]       ## In first-set order.
    styles*: seq[(string, string)]           ## In first-set order.
    children*: seq[DocumentNode]
    parent*: DocumentNode

  DocumentRenderer* = object
    ## The renderer a view is instantiated with to be written as HTML.

const voidElements = ["area", "base", "br", "col", "embed", "hr", "img",
  "input", "link", "meta", "source", "track", "wbr"]
  ## Elements that have no content and no end tag
  ## (https://html.spec.whatwg.org/multipage/syntax.html#void-elements).

proc setPair(pairs: var seq[(string, string)]; name, value: string) =
  ## Sets `name` to `value`, in place when it is already present, so a
  ## property keeps the position it was first written at.
  for i in 0 ..< pairs.len:
    if pairs[i][0] == name:
      pairs[i] = (name, value)
      return
  pairs.add((name, value))

proc deletePair(pairs: var seq[(string, string)]; name: string) =
  for i in 0 ..< pairs.len:
    if pairs[i][0] == name:
      pairs.delete(i)
      return

proc detach(node: DocumentNode) =
  ## Removes `node` from its parent's children, if it has a parent.
  let parent = node.parent
  if parent != nil:
    for i in 0 ..< parent.children.len:
      if parent.children[i] == node:
        parent.children.delete(i)
        break
    node.parent = nil

proc createElement*(r: DocumentRenderer; tag: string): DocumentNode =
  DocumentNode(kind: dnkElement, tag: tag)

proc createTextNode*(r: DocumentRenderer; text: string): DocumentNode =
  DocumentNode(kind: dnkText, text: text)

proc appendChild*(r: DocumentRenderer; parent, child: DocumentNode) =
  ## Appends `child` to `parent`, first removing it from where it was.
  child.detach()
  child.parent = parent
  parent.children.add(child)

proc insertBefore*(r: DocumentRenderer; parent, child, reference: DocumentNode) =
  ## Inserts `child` before `reference` in `parent`, or appends it when
  ## `reference` is nil or not a child of `parent`.
  child.detach()
  child.parent = parent
  for i, sibling in parent.children:
    if sibling == reference:
      parent.children.insert(child, i)
      return
  parent.children.add(child)

proc removeChild*(r: DocumentRenderer; parent, child: DocumentNode) =
  if child.parent == parent:
    child.detach()

proc setAttribute*(r: DocumentRenderer; node: DocumentNode; name, value: string) =
  node.attributes.setPair(name, value)

proc removeAttribute*(r: DocumentRenderer; node: DocumentNode; name: string) =
  node.attributes.deletePair(name)

proc setTextContent*(r: DocumentRenderer; node: DocumentNode; text: string) =
  ## A text node's text, or an element's whole content replaced by one text
  ## node.
  if node.kind == dnkText:
    node.text = text
  else:
    for child in node.children:
      child.parent = nil
    node.children.setLen(0)
    let textNode = DocumentNode(kind: dnkText, text: text, parent: node)
    node.children.add(textNode)

proc setStyle*(r: DocumentRenderer; node: DocumentNode; prop, value: string) =
  ## Sets one style property; the empty string removes it, as
  ## `CSSStyleDeclaration.setProperty` does.
  if value.len == 0:
    node.styles.deletePair(prop)
  else:
    node.styles.setPair(prop, value)

proc addEventListener*(r: DocumentRenderer; node: DocumentNode; event: string;
                       handler: proc()) =
  ## Dropped: a written document has no behaviour.
  discard

proc firstChild*(r: DocumentRenderer; node: DocumentNode): DocumentNode =
  if node.children.len > 0: node.children[0] else: nil

proc nextSibling*(r: DocumentRenderer; node: DocumentNode): DocumentNode =
  if node.parent == nil: return nil
  let siblings = node.parent.children
  for i in 0 ..< siblings.len - 1:
    if siblings[i] == node:
      return siblings[i + 1]

proc parentNode*(r: DocumentRenderer; node: DocumentNode): DocumentNode =
  node.parent

when not compiles(checkRendererBackend[DocumentRenderer, DocumentNode]()):
  # The whole renderer interface, so any view the example writes can be
  # instantiated with this renderer, not only the calls today's views make.
  {.error: "DocumentRenderer does not implement the renderer interface".}

proc styleText(styles: seq[(string, string)]): string =
  ## The `style` attribute's value: `prop:value` pairs joined by `;`.
  for i, (prop, value) in styles:
    if i > 0: result.add ";"
    result.add prop & ":" & value

proc writeHtml(node: DocumentNode; output: var string) =
  case node.kind
  of dnkText:
    output.add escapeHtml(node.text)
  of dnkElement:
    output.add "<" & node.tag
    var styleAttr = ""
    for (name, value) in node.attributes:
      if name == "style":
        # An explicit style attribute comes first; properties set one by one
        # follow it, so they win where both name the same property.
        styleAttr = value
      else:
        output.add " " & name & "=\"" & escapeAttr(value) & "\""
    let properties = styleText(node.styles)
    if styleAttr.len > 0 and properties.len > 0:
      styleAttr.add ";"
    styleAttr.add properties
    if styleAttr.len > 0:
      output.add " style=\"" & escapeAttr(styleAttr) & "\""
    if node.tag in voidElements:
      output.add " />"
    else:
      output.add ">"
      for child in node.children:
        child.writeHtml(output)
      output.add "</" & node.tag & ">"

proc toHtml*(node: DocumentNode): string =
  ## `node` and everything under it as HTML markup.
  node.writeHtml(result)
