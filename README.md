# IsoNim

Cross-platform reactive UI framework for Nim, inspired by SolidJS.

## Overview

IsoNim brings SolidJS's fine-grained reactivity model to Nim. It provides signals, effects, and memos as reactive primitives -- no virtual DOM diffing, no re-renders of entire component trees. Reactive updates target exactly the nodes that depend on changed data.

IsoNim is **cross-platform**: the same component code compiles to browser DOM (JS target), server-side HTML strings (C target), native iOS views (UIKit via objc_msgSend), native Android views (JNI command buffer), or desktop GUIs (Freya via Rust FFI). It ships with a pluggable renderer architecture, Yoga-based flexbox layout, and Tailwind CSS support across all targets.

## Features

- **Fine-grained reactivity** -- signals, effects, memos with automatic dependency tracking (no virtual DOM)
- **Cross-platform** -- same DSL renders to web, iOS (UIKit), Android (Material), desktop (Freya), terminal
- **Karax-style DSL** -- `ui` macro for type-safe, compile-time-checked HTML
- **Tailwind CSS** -- real Tailwind CLI integration; utility classes work on all platforms
- **Server-side rendering** -- `uiString`, `renderToString`, and streaming SSR with loading boundaries
- **Isomorphic components** -- `isomorphicUi` compiles the same code for server and client
- **Natural control flow** -- standard Nim `if`/`for`/`case` work inside the DSL macro
- **Natural control flow** -- standard Nim `if`/`else`, `for`, and `case` inside DSL blocks
- **Yoga layout engine** -- cross-platform flexbox positioning (embedded in renderer)
- **Native controls** -- compile-time switch between branded (identical) and native (UIKit/Material) controls
- **GUI-agnostic core** -- pluggable renderers (browser DOM, iOS, Android, Freya, terminal, mock, SSR)
- **Client hydration** with event replay
- **ViewModel/View testing** -- test reactive logic without a DOM
- **Pluggable clock** -- `TestClock` and `withFakeTime` for deterministic time-dependent tests
- **faststreams integration** -- optional high-performance streaming via `-d:useFaststreams`
- **js-framework-benchmark** participation -- keyed benchmark entry included

## IsoNim Editor

The IsoNim Editor is the framework dogfood design-system editor. Its maturity
gate, public consumer contract, metacraft-web launch target, schema extension
checklist, and required test matrix are documented in
[`docs/contributors/editor-dogfood-release.md`](docs/contributors/editor-dogfood-release.md).

## Quick Start

```sh
# Fresh clone: provision submodules first (required, once per clone).
just setup
```

`src/isonim/layout/yoga` is a git submodule (facebook/yoga) whose C++ sources
`src/isonim/layout/yoga_bindings.nim` compiles directly. `git clone` does not
populate submodules, so without `just setup` anything importing
`isonim/layout/{flexbox,layout_engine,yoga_bindings}` fails to compile — as do
downstream consumers such as isonim-tui, which compile against this working
tree via `--path`. Clone with `git clone --recurse-submodules` to skip the
extra step. `just check-submodules` verifies the state at any time.

```sh
# With Nix (recommended)
nix develop
just test-c

# Or manually
nimble install
nim c -r tests/test_signals.nim
```

Run the full test suite (C and JS backends, 18 test files):

```sh
just test      # both C and JS
just test-c    # C backend only
just test-js   # JS backend only
```

## Usage

### Signals and effects

```nim
import isonim/core/[signals, computation, owner]

createRoot proc(dispose: proc()) =
  var count = createSignal(0)
  createEffect proc() =
    echo "Count is: ", count.val
  count.val = 1  # prints "Count is: 1"
  count.val = 2  # prints "Count is: 2"
```

### Building HTML with the DSL

```nim
import isonim/core/[signals, computation]
import isonim/dsl/ui
import isonim/testing/mock_dom

let renderer = MockRenderer()
var count = createSignal(0)
let root = ui(renderer):
  tdiv(class = "counter"):
    span: text $count.val
    button(onclick = proc() = count.val = count.val + 1):
      text "+"
```

### Server-side rendering

```nim
import isonim/dsl/ui
import isonim/ssr/[renderer, escape]

let html = renderToString(proc(): string =
  uiString:
    tdiv(class = "app"):
      h1: text "Hello from SSR"
      if loggedIn:
        p: text "Welcome!"
      else:
        p: text "Please log in"
)
```

### Isomorphic components

```nim
proc myComponent(renderer: auto): auto =
  var count = createSignal(0)
  isomorphicUi(renderer):
    tdiv:
      span: text $count.val
# Compiles to DOM ops (default) or HTML strings (-d:isServer)
```

### DSL control flow

Standard Nim control flow works directly inside the `ui` macro -- no special directives needed:

```nim
ui(renderer):
  ul:
    for item in items:
      li: text item
  if loading:
    p: text "Loading..."
  else:
    p: text "Ready"
  case status
  of "ok": span: text "OK"
  of "error": span: text "Error"
  else: span: text "Unknown"
```

Use natural Nim control flow inside the DSL:

```nim
ui(renderer):
  ul:
    for index, item in items.val:
      li: text $item
  if loading.val:
    p: text "Loading..."
  else:
    p: text "Ready"
```

`showIf`/`showElse` and `forIn` are deprecated migration shims. New code should use natural Nim syntax immediately.

### Components

A component is a plain Nim proc that takes a renderer and returns a node. No base class, no registration — just functions:

```nim
proc Button(r: auto; label: string; onClick: proc()): auto =
  ui(r):
    button(class="btn", onclick=onClick):
      text label

proc Counter(r: auto; count: Signal[int]): auto =
  ui(r):
    tdiv(class="counter"):
      span: text $count.val      # reactive — DSL auto-wraps in effect
      Button(r, "+1", proc() =
        count.val = count.val + 1)
```

Components compose naturally — call them inside a `ui` block and the result is appended to the parent:

```nim
ui(renderer):
  tdiv(class="app"):
    h1: text "My App"
    Counter(renderer, myCount)     # component call, appended as child
    Counter(renderer, otherCount)  # another instance
```

Components that take signals get fine-grained reactivity — only the DOM nodes that read a signal update when it changes. The DSL wraps dynamic attribute expressions in `createRenderEffect` automatically.

For lists of components, use natural Nim loops:

```nim
ui(renderer):
  ul:
    for index, todo in todos.val:
      TodoItem(renderer, todo, index)  # each item rendered by a component
```

### Tailwind CSS (cross-platform)

```sh
# Build step: extract Tailwind styles from source
node tools/tailwind-extract.mjs
```

```nim
# Same classes work on web, iOS, Android, and desktop
ui(renderer):
  tdiv(class = "flex flex-col p-4 bg-slate-50 rounded-lg gap-2"):
    span(class = "text-xl font-bold text-gray-900"):
      text "Powered by real Tailwind CSS"
    button(class = "px-4 py-2 bg-indigo-500 text-white rounded-md"):
      text "Click me"
```

On web, the classes use the generated `build/tailwind.css`. On native, they're expanded to `setStyle` calls at compile time using data from the real Tailwind CSS CLI.

## Architecture

IsoNim is layered so each concern is isolated:

1. **Reactive core** (`core/`) -- signals, effects, memos, owners, batch, context, the loading boundary (`core/loading`); async data lives in async values (`createAsync`, `services/async_value`)
2. **rxcore adapter** (`rxcore.nim`) -- 7-proc interface that renderers import instead of core internals
3. **Renderers** -- MockRenderer (testing), browser DOM (`web/`), UIKit (`isonim-cocoa`), Android (`isonim-android`), Freya (`isonim-freya`), terminal (`renderers/`), SSR (`ssr/`)
4. **DSL macros** (`dsl/ui.nim`) -- `ui`, `uiString`, `isomorphicUi`, with Tailwind CSS expansion
5. **Control flow** (`dsl/components.nim`) -- reactive primitives: `show`, `forEachKeyed`, `indexEach`, `errorBoundary`
6. **Component layer** (`components/`) -- cross-platform controls with compile-time backend selection
7. **Layout engine** (`layout/`) -- Yoga flexbox for cross-platform positioning
8. **Theme system** (`theming/`) -- branded, native, and adaptive theme modes

## DSL Gotchas

### Build per-item callbacks in a helper proc

On Nim 2.2.4, both C and JS closures created in a `for` body share the
loop's environment. A loop-body `let` does not freeze the value. Pass the
item into a helper proc, or use `std/sugar.closureScope`, before creating
callbacks or effects that outlive the iteration:

```nim
proc filterHandler(value: Filter): proc() =
  result = proc() = store.setFilter(value)

for value in filters:
  renderer.addEventListener(buttonFor(value), "click", filterHandler(value))
```

When an effect captures both an item and its rendered node, build and bind
the whole item in the helper so both retain their own identities.

### Bare proc calls inside `ui()` blocks can be silently dropped

The DSL macro recognises an `nnkCall` / `nnkCommand` node as a DSL
element only when the call's name matches a known HTML tag, void
element, or registered component. Any other call (a regular Nim proc
that returns a `MenuNode`, builds a subtree, etc.) is passed to
`processNode`, which returns `nil` — and the call is **dropped**.

This is the intended behaviour for nested `ui()` calls that build their
own subtrees and append directly, but it is a frequent surprise for:

- **Bare proc call as a `ui()` block child** -- the call vanishes from
  the generated code; the proc never runs.
- **Bare proc call as a `for`-loop body inside `ui()`** -- every
  iteration drops its call; the loop produces no DOM rows. Surfaced
  in practice by the codetracer deep-review unified-diff renderer,
  where `for hunk in file.hunks: renderHunk(...)` silently produced
  zero rows until the workaround was applied.

**Workarounds:**

1. Append the result explicitly via the renderer API **outside** the
   `ui()` block:

   ```nim
   var root: typeof(r.createElement("div"))
   let node = ui(r):
     tdiv(ref = root, class = "container"): discard
   # Iterate outside the ui block — bare proc calls here are real Nim.
   for hunk in file.hunks:
     r.appendChild(root, renderHunkSubtree(r, hunk))
   ```

2. Refactor the helper into a template that expands into recognised
   DSL elements at the call site, so the DSL macro sees them directly
   rather than as a bare call.

3. If the call returns a `MenuNode` / element value, capture it into a
   `let` outside `ui()` and reference the binding inside.

See `dsl/ui.nim:processChildren` (the `nnkCall` / `nnkCommand` arm) for
the drop site with an inline reminder; the worked example lives in
`codetracer/src/frontend/viewmodel/views/isonim_deepreview_view.nim`
near `renderUnifiedHunkImpl`.

## Project Structure

```
src/isonim/
├── core/           # Reactive primitives (signals, effects, memos, batch, context, ...)
├── dsl/            # HTML DSL macros (ui, uiString, isomorphicUi)
│   ├── html.nim    #   DSL entry points
│   ├── components.nim  # Control flow (show, forEachKeyed, errorBoundary)
│   ├── transform.nim   # AST helpers (tag resolution, style property detection)
│   ├── tailwind.nim    # Compile-time Tailwind CSS class expansion
│   └── sugar.nim       # Syntax sugar
├── components/     # Cross-platform UI components
│   ├── task_app.nim        # App orchestrator (show + forEachKeyed)
│   ├── task_manager.nim    # Data model + signal-based TaskStore
│   ├── branded_controls.nim    # Styled controls (identical on all platforms)
│   ├── native_ios_controls.nim # iOS UIKit controls
│   └── native_android_controls.nim # Android Material controls
├── layout/         # Yoga flexbox layout engine
├── theming/        # Cross-platform theme system
├── renderers/      # Alternative renderers (terminal, native prototype)
├── web/            # Browser DOM renderer, hydration, events
├── ssr/            # Server-side rendering (renderToString, streaming, escape)
├── ssr_nginx/      # nginx native SSR module
├── testing/        # MockRenderer and test utilities
├── rxcore.nim      # Adapter seam between core and renderers
└── viewmodel.nim   # ViewModel pattern for testable UI logic

tools/
└── tailwind-extract.mjs  # Build step: runs Tailwind CLI, generates JSON for native

tests/              # 18+ test files covering signals, effects, DSL, SSR, hydration, ...
demos/              # Demo apps (SolidJS reference, IsoNim replica, terminal counter)
benchmarks/         # js-framework-benchmark keyed entry
```

## Platform Repos

| Repo             | Platform             | Renderer                             |
| ---------------- | -------------------- | ------------------------------------ |
| `isonim`         | Core framework + web | DomRenderer, MockRenderer, SSR       |
| `isonim-cocoa`   | iOS + macOS          | UIKitRenderer (objc_msgSend + Yoga)  |
| `isonim-android` | Android              | AndroidRenderer (JNI command buffer) |
| `isonim-freya`   | Desktop (Freya)      | FreyaRenderer (Rust FFI)             |

## Testing

```sh
just test           # Full suite: C + JS backends
just test-signals   # Signals only (C + JS)
just test-effects   # Effects, memos, owners, batch (C + JS)
just test-dsl       # DSL and SSR DSL (C + JS)
just test-ssr       # SSR, streaming, round-trip (C only)
just test-web       # Browser DOM renderer (JS only)
just bench-test     # Benchmark correctness tests
```

Individual test files can be run directly:

```sh
nim c -r tests/test_signals.nim
nim js -r tests/test_dsl.nim
```

## IsoNim Editor

The editor is packaged as framework code under `isonim/editor`. Applications
own their workspace definitions and import the editor package instead of copying
the editor shell.

Stable public imports:

- `isonim/editor` exports the workspace, type, and ViewModel contract for
  native tests, build-time workspace construction, and browser entry points.
- `isonim/editor/browser` is the JS-only browser mount surface. It should only
  be imported from `nim js` entry points.

The editor package does not require the in-repo examples. Example projects such
as Wanderlust may import their own story data and then pass an `EditorWorkspace`
to the public package.

```nim
import isonim/editor

let workspace = newEditorWorkspace(
  title = "Metacraft Back Office",
  id = "metacraft-web",
  storyGroups = @[
    StoryGroup(
      name: "Operations dashboard",
      kind: skPage,
      expanded: true,
      description: "Customers, licenses, partners, and settlements",
      items: @[
        StoryItem(
          name: "Seeded local data",
          description: "Dashboard with realistic billing and license data",
          kind: skPage,
          group: "Operations dashboard")
      ])
  ],
  initialView = evPagePreview)
```

Browser entry points additionally import `isonim/editor/browser` and mount the
workspace:

```nim
when defined(js):
  import isonim/editor/browser

  discard mountEditor(workspace)
```

### Editor Consumer Contract

Consumers own the workspace data. A valid `EditorWorkspace` supplies
`storyGroups` and may also supply `canvasItems`, `connections`, `flowSteps`,
`vectorSymbols`, `initialStory`, `initialInspectorElement`,
`initialInspectorSection`, `initialVectorSymbol`, `initialReviewBaseline`,
`previewHook`, `platform`, and `panels`. The editor reads those values into an
`EditorVM`; it does not read consumer source files directly.

Agent integration is optional. Projects can pass `agentPromptAdapter` and
`agentCancelAdapter` when constructing the workspace. The core editor remains
usable without adapter packages; a missing prompt adapter is reported in chat
state instead of introducing a hard dependency.

The browser mount contract is:

```nim
when defined(js):
  import isonim/editor
  import isonim/editor/browser

  let vm = mountEditor(workspace, root = document.body)
```

`mountEditor` injects editor styles by default, renders into the supplied DOM
root, and returns the live `EditorVM` for host tests or controlled integrations.
Consumer browser entry points should import only `isonim/editor` and
`isonim/editor/browser`, plus their own workspace module.

The in-repo Wanderlust editor demo uses the same API:

```sh
just editor-build
just editor-serve
```

The shared editor server exposes the browser and agent API on the same port.
It builds `isonim-review` and detects an optional `agent-harbor` checkout beside
this IsoNim checkout. When present, Reprobuild resolves and builds Harbor's exported executable
from the local checkout in its own development environment. The daemon uses
the executable through the `nim-agents` REST backend. A local build failure
is reported instead of selecting an older installed binary. Without the private
checkout, the existing agent configuration is retained.

Explicit agent backends, commands, and `ISONIM_ACP_AGENT_CMD` take precedence.
Set `ISONIM_LOCAL_HARBOR=0` to disable detection, or
`ISONIM_AGENT_HARBOR_SIBLING=/path/to/agent-harbor` to select a checkout explicitly.
For an already running REST service, set `ISONIM_HARBOR_URL`; optional
`ISONIM_HARBOR_TOKEN` and `ISONIM_HARBOR_AGENT` configure authentication and agent
software (default `claude`). These settings stay in the daemon process.

`tools/editor_server.py` accepts `--bind`, `--port`, `--directory`, and
`--project-root`. It listens on loopback only: `--bind` defaults to
`127.0.0.1` and may name another loopback address (`localhost`,
`127.0.0.0/8` or `::1`); any other address is refused before anything starts.
The page it serves carries a bootstrap secret that lets the page register an
editor instance and receive control credentials for the workspace. From
another machine, reach the editor through an SSH port forward
(`ssh -L 8090:127.0.0.1:8090 <host>`).

`--bind localhost` is accepted only when `localhost` resolves to loopback
addresses alone. Every request must name the editor's own host
(`127.0.0.1:<port>` or `localhost:<port>`; `[::1]:<port>` for an IPv6
bind) in a single `Host` header, whatever its path, or it is answered
`421` before anything else, so the page and its secret are served only
under the editor's own name. It forwards a WebSocket upgrade (the
`/bridge/<backend>` and `/tui-bridge` launcher routes, and a kept
frontend's) only when its `Origin` is the editor's own,
`http://127.0.0.1:<port>` or `http://localhost:<port>`, and refuses
(`403`) an `/api/` request, and any request other than GET and HEAD, that
carries another `Origin`. The page's `isonim-review-api` meta tag names
the editor's own origin the page was asked for, HTML-escaped. The tui-term
launcher requires its launch token on every upgrade: start it with
`--token-file <path>` and `--allowed-origin http://127.0.0.1:<port>`, and
give the same path to the editor server with `--tui-term-token-file <path>`
(or `ISONIM_TUI_TERM_TOKEN_FILE`). The server reads the file at each
`/tui-bridge` upgrade, adds the token to the request it forwards, and never
logs it; without a token file, or with one that is a symlink, is not
this user's or is not mode 0600, the route answers `502`.

It retains `~/.isonim/config.toml` and accepts an explicit `--config`; it
overrides only the daemon's loopback listener and project root.
`--daemon-url http://host:port` uses an independently managed editor daemon.
`--daemon-binary` uses an already built daemon instead of rebuilding it.
SIGINT and SIGTERM shut down the launcher and its owned services. A custom
`--command` can preserve a consumer's write or WebSocket bridge while receiving
the daemon endpoint in its server environment. `--frontend-command` keeps a native
consumer frontend on loopback and proxies its existing HTTP and WebSocket routes
alongside the agent API.

This launcher enables agent routes without a PostgreSQL review database. Harbor
REST prompts currently support text; image blocks produce an explicit error.

The editor maturity gate is documented in
`docs/contributors/editor-dogfood-release.md`. The machine-checkable feature matrix lives in
`docs/contributors/editor-feature-matrix.json` and is verified by
`tests/test_editor_release_gate.nim`. Every editor feature must list its target
workflow, maturity status, headless ViewModel tests, Playwright tests required
for pointer/focus/iframe/canvas behavior, visual assertion plan, and IsoNim
example plus metacraft-web consumer coverage. `functional` is not a Figma-grade
claim.

## Development

### Nix flake

The project includes a Nix flake with Nim, Nimble, Node.js, and just:

```sh
nix develop    # enter dev shell
```

### faststreams

Streaming SSR uses an `OutputStream` abstraction. Enable the high-performance faststreams backend with:

```sh
nim c -d:useFaststreams -r tests/test_streaming.nim
```

### Metacraft workspace

To add IsoNim to a metacraft workspace:

```sh
cd ~/metacraft
just init isonim
```

## License

Apache License 2.0 — see [LICENSE](./LICENSE).
