## isonim/ssr/renderer.nim
##
## Server-side rendering: renderToString and SSR element helpers.
## Generates HTML strings from the reactive component tree without a DOM.
##
## Port of dom-expressions server rendering.

import isonim/core/owner
import isonim/core/large_text
import isonim/ssr/escape
import isonim/ssr/markers

when defined(useFaststreams):
  import faststreams/outputs as fsOutputs

  proc renderToOutputStream*(output: fsOutputs.OutputStream;
                              fn: proc(): string;
                              hydration: bool = true;
                              nonce: string = "") =
    ## Renders an SSR app directly to a faststreams OutputStream.
    ## The HTML is written and flushed immediately -- no intermediate string
    ## copy beyond what the component tree produces. Works with any
    ## OutputStream backend (nginx, chronos, memory, etc.).
    var html = ""
    withHydrationKeys(""):
      createRoot proc(dispose: proc()) =
        html = fn()
        dispose()
    # Write directly to the stream
    fsOutputs.write(output, html)
    if hydration:
      fsOutputs.write(output, generateHydrationScript(nonce = nonce))
    fsOutputs.flush(output)

proc renderToString*(fn: proc(): string; renderId = ""): string =
  ## Synchronous SSR. Creates a reactive root, runs the component,
  ## collects the HTML string output. A hydratable render: every element
  ## carries its `data-hk` key, prefixed with `renderId` (markers.nim).
  var html = ""
  withHydrationKeys(renderId):
    createRoot proc(dispose: proc()) =
      html = fn()
      dispose()
  result = html

const voidElements = [
  "area", "base", "br", "col", "embed", "hr", "img",
  "input", "keygen", "link", "menuitem", "meta", "param",
  "source", "track", "wbr",
]

proc ssrElement*(tag: string; attrs: openArray[(string, string)] = [];
    children: string = ""; needsId: bool = false): string =
  ## Renders an HTML element as a string.
  result = "<" & tag
  # Only on request: `children` is evaluated before this call, so an
  # automatic key would be taken after the children's, out of document order.
  if needsId:
    result.add ssrHydrationKey(force = true)
  for (key, val) in attrs:
    result.addLarge " " & escapeHtml(key) & "=\"" & escapeAttr(val) & "\""
  if tag in voidElements:
    result.add " />"
  else:
    result.add ">" & children & "</" & tag & ">"

proc ssrAttribute*(key: string; value: string; isBoolean: bool = false): string =
  ## Renders a single HTML attribute as a string.
  if isBoolean:
    if value.len > 0 and value != "false": " " & key else: ""
  elif value.len > 0:
    " " & key & "=\"" & escapeAttr(value) & "\""
  else: ""

proc ssrStyle*(styles: openArray[(string, string)]): string =
  ## Renders inline styles as a semicolon-separated string.
  for i, (key, val) in styles:
    if i > 0: result.add ";"
    result.addLarge key & ":" & escapeAttr(val)

proc ssrClassList*(classes: openArray[(string, bool)]): string =
  ## Renders a class list from name/active pairs.
  var first = true
  for (name, active) in classes:
    if active:
      if not first: result.add " "
      result.addLarge escapeHtml(name)
      first = false

proc ssrFor*[T](items: seq[T]; body: proc(item: T, index: int): string): string =
  ## SSR For: renders each item to string, concatenates.
  for i, item in items:
    result.addLarge body(item, i)

proc ssrShow*(condition: bool; body: proc(): string;
              fallback: proc(): string = nil): string =
  ## SSR Show: renders body or fallback as string based on condition.
  if condition:
    result = body()
  elif fallback != nil:
    result = fallback()
