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

An attribute whose value is a constant -- a literal, a `const` such as a
design token, or an expression that folds at compile time -- is set once
while the element is built, with no effect, so tokens cost no more than
literals:

```nim
const ColorSurface = "#fafafa"
const Border = "1px solid " & "#d0d0d0"

ui(r):
  tdiv(background_color = ColorSurface, border = Border)
```

## Control flow

`if`, `for`, and `case` all work directly inside a `ui(...)` block and
rewrite their branches' DSL children in place:

```nim
ui(r):
  tdiv:
    if items.val.len == 0:
      span: text "Nothing yet"
    else:
      for item in items.val:
        li: text item
```

:::note
A call that returns a node (a helper or component call) is placed where it
appears, in a loop body too. A call that returns nothing, such as
`made.add n`, is not a child and does not compile there: write it in a
`block:` (`block: made.add n`), which runs as plain Nim, or before the
`ui(...)` block.
:::

`closureScope:` inside a block is Nim's own `closureScope`: its children are
rendered where it stands, and a handler made inside it captures that loop
iteration's variables:

```nim
ui(r):
  ul:
    for i in 0 ..< 3:
      closureScope:
        let n = i
        li(onclick = proc() = picked.val = n): text $n
```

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

### Nodes built elsewhere, and children for them

A component's node is placed as itself, and so is a node built before the
block, written with `place`. Either can be followed by a child block, whose
children are appended to that node (after the ones it already has):

```nim
let header = renderHeader(r)

ui(r):
  tdiv(class = "page"):
    place header                  # an already-built node, as itself
    appShell(r, title = "Tasks"): # children appended to appShell's node
      for task in tasks:
        taskRow(r, task)
```

A call followed by a block is a component call when its name is not an HTML
tag and it has a positional argument (`appShell(r):`); otherwise it is an
element. A component without positional arguments, one named like an HTML
tag, or one called through a qualified or generic name takes its children
through `place` (`place views.appShell(r):`). `place` is recognised by its
argument's type: a node the renderer can append (on the server, markup) is
placed as itself, and any other argument goes to your own `place` proc, if
you have one. `raw <node>` also places a node as itself, but `raw` is meant
for pre-rendered markup. Adding children
to a node is client-only: on the server a component returns markup as a
string, so a child block after it does not compile there.

Once you're comfortable with the DSL, [SSR basics](./ssr-basics.md) covers
how the exact same block renders to a string on the server, and
[Signals & Effects](./signals-effects.md) covers the reactive primitives
`ui(...)` wires up for you. Back to [the site index](../index.md).
