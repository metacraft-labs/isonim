---
title: The ui DSL
description: A tour of IsoNim's Karax-style ui(...) markup DSL.
section: guide
order: 3
---

# The ui DSL

IsoNim's `ui` macro compiles a nested, HTML-shaped block of Nim code into
real element-tree construction calls (client mode) or an HTML string
(server mode) -- the same markup, two different backends.

## Basic elements

```nim
ui(r):
  tdiv(class = "card"):
    h1: text "Hello"
    span: text "World"
```

`tdiv` maps to a real `<div>` tag (`div` is a Nim keyword, so the DSL uses
`tdiv` for it); every other tag name maps straight to its HTML tag.

## Dynamic attributes and text

Any expression that reads a signal -- not just a literal -- can be used as
an attribute value or a `text` argument:

```nim
ui(r):
  span(class = if active.val: "on" else: "off"):
    text $count.val
```

The DSL wraps a dynamic expression like this in a `createRenderEffect`
automatically, so the `<span>`'s class and text content update whenever
`active` or `count` change -- no manual re-render call needed.

## Control flow

`if`, `for`, and `case` all work directly inside a `ui(...)` block and
rewrite their branches' DSL children in place. They stay plain Nim
statements: each one is evaluated **once**, when the block builds its
elements, and is not wrapped in a `createRenderEffect`. That makes them the
right tool for structure that is fixed when the block runs -- a proc
parameter, a constant, a loop over a plain `seq`:

```nim runnable
import isonim/dsl/ui

proc navMenu*[R, N](r: R; compact: bool): N =
  let names = @["Section 1", "Section 2", "Section 3"]
  ui(r):
    ul(class = "nav"):
      if not compact:
        li: text "Home"
      for n0 in names:
        let name = n0
        li: text name
```

The loop copies its variable before using it: `text name` is wrapped in an
effect, which captures `name`, and a loop variable over a `seq` is a `lent`
view that cannot be captured, so `for name in names: li: text name` does
not compile inside a proc.

:::warning
A signal read in an `if` condition, a `for` header or a `case` selector is
read once, when the elements are built. A later write to that signal adds,
removes and switches nothing: the children stay as they were first built.
Only attribute values and `text` arguments update by themselves, as
described under "Dynamic attributes and text" above.
:::

A list or a conditional that has to follow a signal is written with the
control-flow components instead of `for` and `if`: `forEachKeyed` (rows
keyed by item) or `indexEach` (rows kept by position) for a list, and
`show` for a conditional. Each one takes an accessor, re-reads it in its
own effect, and adds, removes or swaps the children of the element you hand
it. Build that element with `ui(...)`, then attach the component to it.
This is the reactive form of an "empty state, else one `<li>` per item"
view:

```nim runnable
import isonim/dsl/[ui, components]

proc itemList*[R, N](r: R; items: proc(): seq[string]): N =
  proc emptyState(): N =
    ui(r):
      span: text "Nothing yet"

  proc rows(): N =
    result = ui(r):
      ul()
    forEachKeyed(r, result, items,
      proc(item: proc(): string; index: proc(): int): N =
        ui(r):
          li: text item())

  result = ui(r):
    tdiv(class = "items")
  show(r, result,
    condition = proc(): bool = items().len == 0,
    body = emptyState,
    fallback = rows)
```

Called as `itemList[R, N](r, proc(): seq[string] = items.val)` (the type
arguments spelled out, such as `itemList[MockRenderer, MockNode]` under the
test renderer, because `N` appears only in the return type and cannot be
inferred) with `items = createSignal(@["a"])`, the `<div>` holds a `<ul>`
with one `<li>`; `items.val = @["a", "b", "c"]` grows the list to three, and
`items.val = @[]` replaces it with the "Nothing yet" `<span>`. Each row gets
its item as an accessor (`item()`), so the row's `text` follows the item and
no loop variable is captured by an effect.

:::note
A bare proc call as a loop body (instead of a literal DSL element) is _not_
rewired automatically -- build the child element yourself and append it with
`r.appendChild` outside the `ui(...)` block instead.
:::

## Components

IsoNim ships a small set of built-in **control-flow components** --
`show`, `forEachKeyed`/`indexEach`, and `errorBoundary` -- generic over
both the renderer and the node type, so they work identically under SSR
and JS mount:

```nim
show(r, parent,
  condition = proc(): bool = user.val.isSome,
  body = proc(): Node = renderProfile(r, user.val.get))
```

Beyond those built-ins, an isonim-docs **component** is just a plain,
generic proc that takes a renderer and returns a node -- exactly the
convention this site's own chrome is built with (`renderShell`,
`renderMarkdownPage`, `renderSearchView` under `src/components/`).
There is no separate component-definition macro or class hierarchy:

```nim
proc renderCard*[R, N](r: R; title, body: string): N =
  ui(r):
    tdiv(class = "card"):
      h2: text title
      p: text body
```

Any page (or another component) can call `renderCard(r, ...)` like any
other proc, which is what makes a component tree composable across an
entire site without a plugin system.

Once you're comfortable with the DSL, [SSR basics](./ssr-basics.md) covers
how the exact same block renders to a string on the server, and
[Signals & Effects](./signals-effects.md) covers the reactive primitives
`ui(...)` wires up for you. Back to [the site index](../index.md).
