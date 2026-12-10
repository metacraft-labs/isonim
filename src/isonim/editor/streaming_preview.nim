## IsoNim Editor — streaming-preview widget (RS-M7).
##
## Standalone, reusable module that wires the editor's preview pane
## to `isonim-render-serve` (see the IsoNim render-stream spec under
## `isonim-specs/isonim-render-stream.status.org` in the
## cross-project specs repo).
## The editor's preview pane (`views/page_preview.nim`,
## `views/foundations_page.nim`, `views/component_detail.nim`,
## `views/storyboard.nim`, `views/component_edit.nim`) renders the
## Web composition root via an iframe with `srcdoc` populated by
## the project's ``ProjectPreviewHook.documentHtml``. For every
## native back-end that doesn't run in the browser (TUI / GPUI /
## Freya / Cocoa / Android) the preview switches to
## streaming-bridge mode: a child `isonim-render-serve`-style
## process runs the user's compiled app, captures frames, and
## streams F/M/I packets over a WebSocket; the preview pane mounts
## a `<canvas>` that connects to `ws://127.0.0.1:<port>/`. As of
## CHRM-M5 (extended by CHRM-M5b to cover the storyboard
## flow-card thumbnails and the editable component view) the
## iframe-srcdoc / ``documentHtml`` path is Web-only across every
## editor view — non-Web backends always use the canvas (or the
## fallback empty-state panel when the launcher isn't running).
## No more HTML-themed iframe fallback for non-Web previews.
##
## *Status (RS-M7 scope-down).* The editor's `ProjectPreviewVM`
## still serves HTML payloads; native back-end pipelines are M55+
## scope. This module is the *standalone widget/module* the editor
## can drop into its preview pane once those pipelines land: a
## headless ViewModel + a subprocess launcher + an iframe-src builder
## + a hot-reload hook. RS-M7's integration tests exercise it
## against the real `isonim-render-serve` binary so the
## drop-in is proved end-to-end against the locked wire protocol.
##
## *Backend availability.* The widget exposes
## `detectAvailableBackends` so the editor's Mode menu surfaces only
## modes the running host can actually serve:
##
##   * Web — always (renders in the iframe natively, no bridge).
##   * TUI — always (the `isonim-tui-serve` M26 bridge is
##     Linux-buildable everywhere our editor runs).
##   * GPUI — Linux-real (RS-M2).
##   * Freya — Linux-real (RS-M4).
##   * Cocoa — macOS host only (RS-M5 is partial-linux; the
##     selector lists it but the launcher returns a clear error if
##     the host is not macOS).
##   * Android — macOS host with an emulator only (RS-M6 same
##     gating; clear error otherwise).
##
## The Cocoa/Android entries in the selector mirror the spec's
## "mode is listed; the bridge fails gracefully" behaviour.
##
## *Bridge launcher mechanism.* `launchBridge` shells out to a
## per-backend binary via `std/osproc`. The default binary is
## `isonim-render-serve` (the stub source, RS-M7 extends its CLI
## with `--backend <name>`); the editor swaps in per-back-end binary
## paths via `registerBackendBinary` once `isonim-examples` ships
## per-backend streaming demos. The launcher passes
## `--port <ephemeral> --backend <name>`, waits briefly for the
## listening socket, and yields a `BridgeProcess` handle the editor
## stores for the lifetime of the preview tab. Stopping the bridge
## terminates the child process.
##
## *Hot-reload.* The editor already maintains
## `EditorVM.livePreviewReloadGeneration: Signal[int]` that ticks
## every time the workspace adapter applies an edit and the live
## preview should reload (see `viewmodels.nim` ~line 6760). When the
## streaming widget is mounted it subscribes via a render effect:
## each bump of the generation signal stops the current bridge and
## relaunches it, so the freshly-recompiled native binary takes
## over and the canvas client reconnects on the same iframe.
##
## *No mocks.* Tests under `tests/test_editor_streaming_preview_*.nim`
## spawn the real `isonim-render-serve` binary, connect via a real
## WebSocket client, and assert the `hello` M packet announces the
## backend identifier the launcher requested.

import std/[json, options, strutils, tables]
when not defined(js):
  import std/[net, os, osproc, times]
when defined(js):
  import std/jsffi
  import std/dom
  import std/jsconsole
  import isonim/editor/vendor/xterm as xterm_lib

import isonim/core/[signals, computation]
import isonim/core/nondet as nondet
when defined(js):
  from isonim/core/owner import runWithOwner
import isonim/editor/types
import isonim/editor/preview_canvas
import isonim/editor/render_serve_sibling  # names the sibling if it is missing
import isonim_render_serve

export types.PreviewBackend
export preview_canvas
export isonim_render_serve.ElementTreeManifest
export isonim_render_serve.ElementEntry
export isonim_render_serve.ElementBounds

type
  MutationScopeKind* = enum
    ## RS-M12. Editor → launcher ``apply-mutation`` scope. Mirrors
    ## ``isonim_render_serve.MutationScope`` 1:1 but is duplicated
    ## here so callers don't have to import `isonim_render_serve`
    ## for the public API.
    msLocalScope = "local"
    msSharedScope = "shared"

func mutationScopeWire*(scope: MutationScopeKind): string =
  ## Wire string for the ``scope`` field of ``apply-mutation``.
  case scope
  of msLocalScope: "local"
  of msSharedScope: "shared"

type
  BridgeStatus* = enum
    bsIdle       ## No bridge running (Web/TUI default).
    bsLaunching  ## Subprocess spawned; waiting for listen.
    bsRunning    ## Bridge serving on the assigned port.
    bsError      ## Last launch failed; see `lastError`.

  BridgeProcess* = ref object
    ## Handle returned by `launchBridge`. Owns the child process.
    backend*: PreviewBackend
    port*: int
    when not defined(js):
      process*: Process
    binary*: string

  StreamingPreviewVM* = ref object
    ## Headless ViewModel for the streaming-preview widget. The
    ## editor's preview-pane view binds to this VM: the Mode menu
    ## reads `availableBackends` + `selectedBackend`; the iframe's
    ## `src` reads `bridgeUrl`; the launching/error UI reads
    ## `status` + `lastError`. Pure signals/memos — no DOM bindings
    ## live here so the same VM drives both the JS-target preview
    ## pane and the native test harness.
    selectedBackend*: Signal[PreviewBackend]
    availableBackends*: Signal[seq[PreviewBackend]]
    status*: Signal[BridgeStatus]
    lastError*: Signal[string]
    frameSource*: Signal[string]
      ## PSZ-M3 note 20: the launcher's declared frame source, read from the
      ## hello bag's ``capabilities.frameSource``. ``"synthetic"`` means the
      ## frames are the tree-derived raster, not the native renderer's
      ## output, so the page preview labels them. Empty when the launcher
      ## declared nothing (or no hello has arrived yet).
    rendererFellBack*: Signal[bool]
      ## PSZ-M3 note 22: true once the bridge closed the connection with
      ## ``rendererFellBackCloseCode``: the launcher's renderer fell back
      ## mid-connection. The page preview then shows
      ## ``rendererFellBackText`` in place of the frame, and the canvas holds
      ## no frame. A new hello clears it (a new launch is a new connection).
    bridgePort*: Signal[int]
    componentPath*: Signal[string]
    reloadGeneration*: Signal[int]
    bridgeUrl*: Memo[string]
    needsBridge*: Memo[bool]
    canvas*: PreviewCanvasVM
      ## RS-M11: per-canvas state holder. Mirrors the surface
      ## dimensions, the latest `element-tree` manifest, and the
      ## selected element id. The editor's `component_detail.nim`
      ## wires pointer events on the mounted `<canvas>` into this
      ## VM via `selectAt(x, y)`.
    selectedElementId*: Signal[string]
      ## Convenience proxy — `vm.canvas.selectedElementId` is the
      ## same signal, but having it on the top-level VM keeps the
      ## test assertion shape simple (`vm.selectedElementPath.val`
      ## per the spec).
    selectedElementPath*: Signal[string]
      ## Convenience proxy — see `selectedElementId`.
    publisher*: StoryPublisher
      ## RS-M12. Set by the view layer when a bridge attaches; the
      ## viewmodel layer publishes ``select-story`` /
      ## ``apply-mutation`` packets through this hook.

  StoryPublisher* = ref object
    ## RS-M12. Optional hook that the view layer wires up so editor-
    ## side code paths (viewmodels, inspector edits) can publish
    ## ``select-story`` / ``apply-mutation`` packets to the active
    ## bridge without taking a transitive dependency on
    ## `BridgeClientHandle`. The view layer registers concrete
    ## closures via `setStoryPublisher`; consumers call the publish
    ## procs below. Calls when no publisher is registered are no-ops.
    ##
    ## VRS-M2: ``sendResizeFn`` is the viewport-resize sender —
    ## fired by the page/component/foundations preview render effects
    ## whenever ``viewport.val`` changes (and once at the moment
    ## the bridge attaches so a fresh launcher learns the current
    ## viewport). The view layer installs the closure alongside the
    ## existing select-story / apply-mutation senders in
    ## ``installStoryPublisher``; the closure is responsible for
    ## guarding against detached handles and non-OPEN sockets so
    ## consumers can fire blindly.
    sendStoryFn*: proc(storyGroup, storyName, storyKind,
                       storyId: string) {.closure.}
    sendMutationFn*: proc(target, key, valueLiteral: string;
                          scope: MutationScopeKind) {.closure.}
    sendResizeFn*: proc(width, height: int) {.closure.}
    sendHelloAcceptFn*: proc(accept: seq[string]) {.closure.}
      ## EPP-M6: the editor's onWsOpen callback fires this once a
      ## bridge attaches so the browser advertises which transports it
      ## can decode. ``accept`` is the ordered preference list — first
      ## entry the launcher's hello bag indicates it can produce wins.
      ## Today the JS shim advertises ``["e/element-tree", "w/webp",
      ## "v/avc1", "f/rgba"]`` when both ``VideoDecoder`` and
      ## ``createImageBitmap`` are feature-detected; entries fall out
      ## of the list when their underlying decoder is unavailable.
      ## ETS-M4: ``e/element-tree`` is the opt-in element-tree-delta
      ## tier; advertised first so launchers built with
      ## ``-d:withElementTreeDelta`` flip from the legacy full-manifest
      ## M body to the ``element-tree-delta`` M-subtype.

  BackendBinaryRegistry* = ref object
    ## Maps `PreviewBackend` -> path of the executable that hosts
    ## the bridge for that back-end. The editor populates this via
    ## `registerBackendBinary`. For the stub backend the default is
    ## the `isonim-render-serve` binary on `$PATH` (or the
    ## sibling-repo build output when running uninstalled).
    binaries: Table[PreviewBackend, string]

const
  DefaultBridgeBinaryEnv* = "ISONIM_RENDER_SERVE_BIN"
    ## Tests/editors point this at the build of
    ## `isonim-render-serve` they want spawned (the binary the
    ## flake or `nimble build` produced).

  BridgeListenTimeoutMs* = 5000
    ## Generous upper bound; the bridge typically binds in <50ms.

  BridgeListenPollMs* = 25
    ## Poll interval while waiting for the child process to bind.

# ---------------------------------------------------------------------------
# Backend metadata + selector helpers
# ---------------------------------------------------------------------------

func backendLabel*(b: PreviewBackend): string =
  ## Human-readable name suitable for the Mode menu.
  case b
  of pbWeb: "Web"
  of pbTui: "TUI"
  of pbGpui: "GPUI"
  of pbFreya: "Freya"
  of pbCocoa: "Cocoa"
  of pbAndroid: "Android"
  of pbIos: "iOS"

func backendId*(b: PreviewBackend): string =
  ## Wire identifier passed to the bridge via `--backend <id>` and
  ## echoed back in the hello M packet's `backend` field.
  case b
  of pbWeb: "web"
  of pbTui: "tui"
  of pbGpui: "gpui"
  of pbFreya: "freya"
  of pbCocoa: "cocoa"
  of pbAndroid: "android"
  of pbIos: "ios"

func backendFromId*(id: string): PreviewBackend =
  ## Inverse of `backendId`. Used by the M58 thunk-driven chip rebuild
  ## path to recover the `PreviewBackend` enum value from the
  ## `data-preview-backend` data attribute baked into each chip option.
  ## Returns `pbWeb` for unrecognised inputs (callers normally only feed
  ## values produced by `backendId` so this is a guard, not a contract).
  case id
  of "web": pbWeb
  of "tui": pbTui
  of "gpui": pbGpui
  of "freya": pbFreya
  of "cocoa": pbCocoa
  of "android": pbAndroid
  of "ios": pbIos
  else: pbWeb

func backendNeedsRenderServe*(b: PreviewBackend): bool =
  ## True if the back-end is served by `isonim-render-serve`
  ## (i.e. not Web and not TUI, which have other transports).
  case b
  of pbWeb, pbTui: false
  of pbGpui, pbFreya, pbCocoa, pbAndroid, pbIos: true

func detectAvailableBackends*(): seq[PreviewBackend] =
  ## Returns the back-ends the *current host* can serve. The Cocoa
  ## and Android adapters are partial-linux at RS-M5/M6 — the spec
  ## lists them in the menu and the bridge launcher emits a clear
  ## error if the host can't honour them, so this list includes
  ## them only when the host can actually serve them. Web + TUI are
  ## universal because they don't depend on `isonim-render-serve`.
  result = @[pbWeb, pbTui]
  when defined(linux) or defined(macosx) or defined(bsd) or
      defined(windows):
    # GPUI + Freya are Linux-real but their backend binaries can be
    # cross-compiled / shipped to macOS as well; the canonical
    # builds today are Linux. Surface them everywhere; the launcher
    # surfaces a clear "binary not found" error if the host can't
    # produce them.
    result.add pbGpui
    result.add pbFreya
  when defined(macosx):
    result.add pbCocoa
    result.add pbIos
    when defined(android):
      result.add pbAndroid
  when defined(android):
    if pbAndroid notin result:
      result.add pbAndroid

proc backendIsAvailable*(vm: StreamingPreviewVM;
                        b: PreviewBackend): bool =
  b in vm.availableBackends.val

# ---------------------------------------------------------------------------
# Backend binary registry
# ---------------------------------------------------------------------------

proc newBackendBinaryRegistry*(): BackendBinaryRegistry =
  BackendBinaryRegistry(binaries: initTable[PreviewBackend, string]())

proc registerBackendBinary*(reg: BackendBinaryRegistry;
                            backend: PreviewBackend; path: string) =
  ## Editor calls this once per backend it wants to support, passing
  ## the absolute path to the executable that hosts the
  ## bridge for that back-end (the stub binary, or a per-backend
  ## demo binary from `isonim-examples`).
  reg.binaries[backend] = path

proc binaryFor*(reg: BackendBinaryRegistry;
                backend: PreviewBackend): Option[string] =
  if backend in reg.binaries:
    some(reg.binaries[backend])
  else:
    none(string)

when not defined(js):
  proc defaultStubBinary*(): string =
    ## Resolve the stub `isonim-render-serve` binary. Order:
    ##
    ##   1. `$ISONIM_RENDER_SERVE_BIN` (set by the test harness).
    ##   2. `findExe("isonim-render-serve")` on `$PATH`.
    ##   3. Empty string — caller treats as "binary not found".
    let envPath = getEnv(DefaultBridgeBinaryEnv)
    if envPath.len > 0:
      return envPath
    let path = findExe("isonim-render-serve")
    if path.len > 0:
      return path
    ""

# ---------------------------------------------------------------------------
# Port allocation + bridge launcher (native-only — `std/net`/`std/osproc`
# don't compile under the JS target)
# ---------------------------------------------------------------------------

when not defined(js):
  proc pickEphemeralPort*(): int =
    ## Bind a temporary socket to port 0; read the kernel-assigned
    ## port; close. Same pattern the `isonim-render-serve` tests use
    ## (`ws_test_client.pickPort`).
    let s = newSocket()
    s.bindAddr(Port(0))
    let p = s.getLocalAddr()[1]
    s.close()
    int(p)

  proc waitForListen(host: string; port: int;
                    timeoutMs: int): bool =
    ## Poll-connect until the bridge binds. Returns true on success.
    let deadline = epochTime() + (timeoutMs.float / 1000.0)
    while epochTime() < deadline:
      try:
        let s = newSocket()
        defer: s.close()
        s.connect(host, Port(port), timeout = BridgeListenPollMs)
        return true
      except CatchableError:
        sleep(BridgeListenPollMs)
    false

  proc launchBridge*(reg: BackendBinaryRegistry;
                    backend: PreviewBackend;
                    componentPath: string = "";
                    port: int = 0;
                    width: int = 640;
                    height: int = 480;
                    fps: int = 20;
                    staticDir: string = ""): BridgeProcess =
    ## Spawn the bridge child process for `backend`. Returns a
    ## `BridgeProcess` whose `port` field tells the editor where to
    ## point its iframe. Raises `OSError` if the binary is not
    ## registered or fails to bind.
    ##
    ## The widget calls this on Mode menu transitions to a non-Web /
    ## non-TUI backend, and again on hot-reload after the editor's
    ## recompile pipeline produces a fresh per-backend binary.
    doAssert backendNeedsRenderServe(backend),
      "launchBridge is only for native render-serve backends"
    let bin = block:
      let b = reg.binaryFor(backend)
      if b.isSome: b.get()
      else: defaultStubBinary()
    if bin.len == 0:
      raise newException(OSError,
        "no bridge binary registered for " & backendLabel(backend) &
        " and " & DefaultBridgeBinaryEnv & " / $PATH lookup failed")
    if not fileExists(bin):
      raise newException(OSError,
        "bridge binary not found: " & bin)
    let assigned = if port > 0: port else: pickEphemeralPort()
    var args = @[
      "--port", $assigned,
      "--backend", backendId(backend),
      "--width", $width,
      "--height", $height,
      "--fps", $fps]
    if staticDir.len > 0:
      args.add @["--static", staticDir]
    if componentPath.len > 0:
      # Forwarded to the per-backend adapter binary's CLI when one is
      # registered. The stub `isonim-render-serve` binary ignores
      # unknown args via `quit(... , 1)`, so we only add this flag
      # when the registered binary is not the stub.
      let stub = defaultStubBinary()
      if stub.len == 0 or bin != stub:
        args.add @["--component", componentPath]
    let p = startProcess(bin, args = args,
                        options = {poStdErrToStdOut, poUsePath})
    let ok = waitForListen("127.0.0.1", assigned, BridgeListenTimeoutMs)
    if not ok:
      p.terminate()
      discard p.waitForExit(timeout = 1000)
      raise newException(OSError,
        "bridge " & bin & " did not bind to 127.0.0.1:" & $assigned &
        " within " & $BridgeListenTimeoutMs & "ms")
    BridgeProcess(backend: backend, port: assigned, process: p,
                  binary: bin)

  proc stop*(bp: BridgeProcess) =
    ## Tear down the child process. Safe to call twice.
    if bp.process != nil and bp.process.running:
      bp.process.terminate()
      discard bp.process.waitForExit(timeout = 2000)

proc bridgeUrlFor*(port: int): string =
  ## Builds the iframe `src` the preview pane should load. The
  ## bridge serves `static/index.html` (the canvas client) at `/`
  ## and the WebSocket upgrade at the same origin.
  "http://127.0.0.1:" & $port & "/"

# ---------------------------------------------------------------------------
# ViewModel constructor
# ---------------------------------------------------------------------------

proc newStreamingPreviewVM*(initial: PreviewBackend = pbWeb;
                            available: seq[PreviewBackend] =
                              detectAvailableBackends()):
                              StreamingPreviewVM =
  ## Construct the widget's ViewModel. Must be called inside a
  ## `createRoot` so the memos own their effects.
  let selectedBackend = createSignal(initial)
  let availableBackends = createSignal(available)
  let status = createSignal(bsIdle)
  let lastError = createSignal("")
  let frameSource = createSignal("")
  let rendererFellBack = createSignal(false)
  let bridgePort = createSignal(0)
  let componentPath = createSignal("")
  let reloadGeneration = createSignal(0)

  let needsBridge = createMemo[bool](proc(): bool =
    backendNeedsRenderServe(selectedBackend.val))

  let bridgeUrl = createMemo[string](proc(): string =
    let port = bridgePort.val
    if needsBridge.val and port > 0:
      bridgeUrlFor(port)
    else:
      "")

  let canvas = newPreviewCanvasVM()

  StreamingPreviewVM(
    selectedBackend: selectedBackend,
    availableBackends: availableBackends,
    status: status,
    lastError: lastError,
    frameSource: frameSource,
    rendererFellBack: rendererFellBack,
    bridgePort: bridgePort,
    componentPath: componentPath,
    reloadGeneration: reloadGeneration,
    bridgeUrl: bridgeUrl,
    needsBridge: needsBridge,
    canvas: canvas,
    selectedElementId: canvas.selectedElementId,
    selectedElementPath: canvas.selectedComponentPath,
    publisher: nil)

proc setStoryPublisher*(vm: StreamingPreviewVM;
                        sendStory: proc(storyGroup, storyName,
                                        storyKind, storyId: string)
                                    {.closure.};
                        sendMutation: proc(target, key,
                                           valueLiteral: string;
                                           scope: MutationScopeKind)
                                       {.closure.};
                        sendResize: proc(width, height: int)
                                       {.closure.} = nil;
                        sendHelloAccept: proc(accept: seq[string])
                                       {.closure.} = nil) =
  ## RS-M12 / VRS-M2 / EPP-M6: the view layer registers concrete
  ## bridge senders here once a bridge has attached; pass nil-fn
  ## arguments to clear (on detach). Idempotent — the binding installs
  ## the same closures across re-attaches so consumer call-sites can
  ## keep firing without dropping packets during reconnects.
  ##
  ## ``sendResize`` is optional for back-compat with existing
  ## tests / call sites that only need select-story + mutation
  ## publishing; the editor's view layer always passes a non-nil
  ## closure (see ``installStoryPublisher`` in ``canvas_mount.nim``).
  ##
  ## EPP-M6: ``sendHelloAccept`` is the transport-negotiation
  ## advertiser fired by the bridge's onWsOpen callback so the browser
  ## reports which transports it can decode (``"v/avc1"`` when
  ## ``VideoDecoder`` is available, ``"f/rgba"`` always). The launcher
  ## already advertises what it can PRODUCE in the hello capability
  ## bag; once both halves are advertised neither side needs to
  ## renegotiate.
  vm.publisher = StoryPublisher(sendStoryFn: sendStory,
                                sendMutationFn: sendMutation,
                                sendResizeFn: sendResize,
                                sendHelloAcceptFn: sendHelloAccept)

proc clearStoryPublisher*(vm: StreamingPreviewVM) =
  ## RS-M12. Call on bridge detach; subsequent publish attempts are
  ## silent no-ops.
  vm.publisher = nil

proc publishSelectStory*(vm: StreamingPreviewVM;
                          storyGroup, storyName, storyKind,
                          storyId: string) =
  ## RS-M12: fire ``select-story`` through the registered publisher.
  ## No-op when no bridge is attached.
  if vm == nil or vm.publisher == nil or vm.publisher.sendStoryFn == nil:
    return
  vm.publisher.sendStoryFn(storyGroup, storyName, storyKind, storyId)

proc publishApplyMutation*(vm: StreamingPreviewVM;
                            target, key, valueLiteral: string;
                            scope: MutationScopeKind) =
  ## RS-M12: fire ``apply-mutation`` through the registered
  ## publisher. No-op when no bridge is attached or when the active
  ## backend is Web (Web renders via iframe `srcdoc`; the wire path
  ## is non-Web only).
  if vm == nil or vm.selectedBackend.val == pbWeb: return
  if vm.publisher == nil or vm.publisher.sendMutationFn == nil:
    return
  vm.publisher.sendMutationFn(target, key, valueLiteral, scope)

proc publishResize*(vm: StreamingPreviewVM; width, height: int) =
  ## VRS-M2: fire a ``resize`` I packet through the registered
  ## publisher so the active launcher re-renders its surface at the
  ## new dimensions. No-op when no bridge is attached or when the
  ## active backend is Web (Web renders via iframe `srcdoc`; there
  ## is no streaming launcher to resize). Also no-op for non-positive
  ## dimensions (defensive against premature ticks before the
  ## viewport signal is initialised).
  if vm == nil or vm.selectedBackend.val == pbWeb: return
  if vm.publisher == nil or vm.publisher.sendResizeFn == nil:
    return
  if width <= 0 or height <= 0: return
  vm.publisher.sendResizeFn(width, height)

proc publishHelloAccept*(vm: StreamingPreviewVM; accept: seq[string]) =
  ## EPP-M6: fire the editor's accepted-transports advertisement
  ## through the registered publisher. The view layer wires this from
  ## the bridge's onWsOpen callback so the launcher learns what the
  ## browser can decode the moment the socket reaches OPEN. No-op when
  ## no bridge is attached, when the active backend is Web (no
  ## streaming launcher), or when the accept list is empty (the
  ## launcher's existing transport stays in force).
  if vm == nil or vm.selectedBackend.val == pbWeb: return
  if vm.publisher == nil or vm.publisher.sendHelloAcceptFn == nil:
    return
  if accept.len == 0: return
  vm.publisher.sendHelloAcceptFn(accept)

proc selectBackend*(vm: StreamingPreviewVM; backend: PreviewBackend) =
  ## Mode menu wiring. Editor calls this on user click; clears any
  ## previous error state and resets `bridgePort` so the caller's
  ## launch-on-change effect re-fires.
  if backend notin vm.availableBackends.val:
    vm.lastError.val = backendLabel(backend) &
      " is not available on this host"
    vm.status.val = bsError
    return
  vm.selectedBackend.val = backend
  vm.lastError.val = ""
  vm.rendererFellBack.val = false
  vm.bridgePort.val = 0
  vm.status.val = if backendNeedsRenderServe(backend): bsLaunching
                  else: bsIdle

proc onBridgeLaunched*(vm: StreamingPreviewVM; bp: BridgeProcess) =
  ## Editor calls this after `launchBridge` returns. Wires the port
  ## back into the VM so the iframe-src memo refreshes.
  vm.bridgePort.val = bp.port
  vm.status.val = bsRunning
  vm.lastError.val = ""

const
  rendererFellBackCloseCode* = 4001
    ## PSZ-M3 note 22: the WebSocket close code the bridge sends when the
    ## launcher's frame source changed after its hello (the renderer fell back
    ## to the synthetic raster). The bridge's copy is
    ## `rendererFellBackCloseCode` in isonim-render-serve `bridge.nim`; a test
    ## on each side pins the value.
  rendererFellBackText* = "GPUI preview unavailable: renderer fell back"
    ## The message the page preview shows in place of a fallen-back frame.

proc applyBridgeClose*(vm: StreamingPreviewVM; code: int; reason: string) =
  ## PSZ-M3 note 22: the state transition for a closed bridge connection. The
  ## fallback close is the only close that changes the preview: any other close
  ## (a normal close, a protocol error, a detach by the editor) leaves the
  ## preview as it is. ``reason`` is accepted for the record but not parsed, so
  ## the code alone decides. A reason that names the fallback without the code
  ## does not count.
  if vm == nil: return
  if code == rendererFellBackCloseCode:
    vm.rendererFellBack.val = true

proc onBridgeError*(vm: StreamingPreviewVM; message: string) =
  vm.bridgePort.val = 0
  vm.status.val = bsError
  vm.lastError.val = message

proc bumpReloadGeneration*(vm: StreamingPreviewVM) =
  ## Editor calls this when the upstream `livePreviewReloadGeneration`
  ## (or a file-watcher) fires. Anything observing
  ## `vm.reloadGeneration` re-runs.
  vm.reloadGeneration.val = vm.reloadGeneration.val + 1

# ---------------------------------------------------------------------------
# RS-M11: M-packet dispatch + canvas hit-test forwarding
# ---------------------------------------------------------------------------

proc decodeTuiElementTreeAsManifest(jsonBody: string): ElementTreeManifest =
  ## RS-M13: handle the D/M/P TUI launcher's element-tree schema. It
  ## differs from RS-M11's by:
  ##
  ##   * surface dims are ``surfaceCols`` / ``surfaceRows`` (cells)
  ##     not ``surfaceWidth`` / ``surfaceHeight`` (pixels);
  ##   * a top-level ``"boundsUnit": "cells"`` tag is present.
  ##
  ## We project into the existing ``ElementTreeManifest`` shape so
  ## downstream code (``elementAt``, overlay positioning) works
  ## unmodified. The bounds stay in cells — callers that need pixels
  ## must branch on ``boundsUnit`` at the manifest level (the
  ## TUI-terminal mount path translates cell coords directly).
  let node = json.parseJson(jsonBody)
  result.frameSeq = if node.hasKey("frameSeq"): node["frameSeq"].getInt else: 0
  result.surfaceWidth = node["surfaceCols"].getInt
  result.surfaceHeight = node["surfaceRows"].getInt
  result.boundsUnit = "cells"
  result.elements = @[]
  for raw in node["elements"]:
    var entry: ElementEntry
    entry.id = raw["id"].getStr
    entry.componentPath = raw["componentPath"].getStr
    entry.kind = raw["kind"].getStr
    let b = raw["bounds"]
    entry.bounds = ElementBounds(
      x: b["x"].getInt, y: b["y"].getInt,
      w: b["w"].getInt, h: b["h"].getInt)
    result.elements.add entry

proc helloFrameSource*(jsonBody: string): string =
  ## PSZ-M3 note 20: the ``capabilities.frameSource`` value of a ``hello``
  ## M-packet body, or ``""`` when the body does not carry one, is not a
  ## hello, or does not parse. The launcher's own ``hello`` is the only
  ## source; nothing here guesses a frame source from the backend name.
  try:
    let node = parseJson(jsonBody)
    if node.kind == JObject and node.hasKey("type") and
       node["type"].kind == JString and node["type"].getStr() == "hello" and
       node.hasKey("capabilities") and
       node["capabilities"].kind == JObject and
       node["capabilities"].hasKey("frameSource") and
       node["capabilities"]["frameSource"].kind == JString:
      return node["capabilities"]["frameSource"].getStr()
  except CatchableError:
    discard
  ""

proc dispatchMetaPacket*(vm: StreamingPreviewVM; jsonBody: string) =
  ## Dispatch one decoded M-packet JSON body. Today the editor
  ## consumes two element-tree sub-kinds from a launcher:
  ##
  ##   * ``type:"element-tree"`` — the legacy full-manifest body
  ##     (RS-M11). Decoded into ``ElementTreeManifest`` and pushed
  ##     into ``vm.canvas.manifest``. Also seeds the ETS-M4 delta
  ##     cache so a subsequent ``element-tree-delta`` can mutate
  ##     incrementally.
  ##   * ``type:"element-tree-delta"`` — the ETS-M2 per-element delta
  ##     body. Decoded into ``ElementOp`` list; applied to the local
  ##     cache; the recomposed manifest goes through the SAME
  ##     ``vm.canvas.manifest`` signal so ``bindCanvasOverlayEffect``
  ##     is transparent to which wire path delivered the update.
  ##
  ## Other sub-kinds (`hello`, `resize`, `hot-reload`, …) are handled
  ## by the existing bridge plumbing or simply ignored. Unknown sub-
  ## kinds are intentionally non-fatal per RS-M0 § "Error handling".
  ##
  ## RS-M13: the TUI native-terminal launcher uses the legacy
  ## ``element-tree`` sub-kind but with cell coordinates and a
  ## ``"boundsUnit": "cells"`` tag. We detect that variant by the
  ## tag's presence and decode through a TUI-aware projection that
  ## re-uses the existing ``ElementTreeManifest`` shape.
  ##
  ## Order of probes matters: ``isElementTreeBody`` substring-scans for
  ## ``"type":"element-tree"`` which ALSO matches
  ## ``"type":"element-tree-delta"`` (the delta string contains the
  ## legacy string as a prefix). The delta probe MUST run first so
  ## delta bodies route to ``applyElementTreeDeltaOps`` instead of
  ## ``decodeElementTreeJson`` (which would raise).
  # PSZ-M3 note 20: a `hello` records the launcher's declared frame source on
  # ``vm.frameSource`` (empty when it declares none), so each launch replaces
  # the previous launcher's value. Hello carries no element-tree body, so it
  # returns before the element-tree probes.
  if jsonBody.contains("\"type\":\"hello\""):
    vm.frameSource.val = helloFrameSource(jsonBody)
    # PSZ-M3 note 22: a new hello is a new connection, so an earlier fallback
    # no longer applies to the frames that follow it.
    vm.rendererFellBack.val = false
    return
  if isElementTreeDeltaBody(jsonBody):
    try:
      let decoded = decodeElementTreeDelta(jsonBody)
      discard vm.canvas.applyElementTreeDeltaOps(decoded.ops, decoded.seqNo)
    except PacketProtocolError:
      # Malformed delta: drop it. The bridge will re-emit on the next
      # change (and a seed will eventually re-establish the cache via
      # the legacy path).
      discard
    return
  if isElementTreeBody(jsonBody):
    if jsonBody.contains("\"boundsUnit\":\"cells\""):
      try:
        let manifest = decodeTuiElementTreeAsManifest(jsonBody)
        vm.canvas.updateManifest(manifest)
      except CatchableError:
        discard
      return
    try:
      let manifest = decodeElementTreeJson(jsonBody)
      vm.canvas.updateManifest(manifest)
    except PacketProtocolError:
      # Malformed manifest: drop it. The bridge will re-emit on the
      # next change.
      discard

proc clickCanvas*(vm: StreamingPreviewVM; x, y: int): bool =
  ## Editor's pointer handler calls this. Returns true if the click
  ## resolved to a manifest entry. The selection signals
  ## (`selectedElementId` / `selectedElementPath`) update reactively
  ## so subscribers (e.g. the sidebar selection memo) re-run on
  ## change.
  vm.canvas.selectAt(x, y)

proc hoverCanvas*(vm: StreamingPreviewVM; x, y: int): bool =
  ## M-EVP-10: Editor's mousemove handler calls this. Forwards to
  ## `PreviewCanvasVM.hoverAt`, which updates `hoveredElementId` /
  ## `hoveredComponentPath` so the overlay's hover label re-renders.
  vm.canvas.hoverAt(x, y)

# ---------------------------------------------------------------------------
# RS-M11 Pattern A: browser-side bridge client (JS target only).
# ---------------------------------------------------------------------------
#
# When the editor bundle runs in a real browser and the user selects a
# non-Web preview backend, we need to:
#   1. Open a WebSocket to the per-backend launcher's bridge port.
#   2. Decode incoming binary `F` packets and paint them on the
#      mounted `<canvas data-canvas-active="true">` element.
#   3. Decode `M` packets and route their JSON body through
#      ``dispatchMetaPacket``. The `element-tree` sub-kind feeds the
#      `PreviewCanvasVM` manifest cache; the editor's sidebar selection
#      memo reactively follows.
#   4. Forward `mousedown` / `mouseup` / `mousemove` / `click` / `wheel`
#      events from the canvas back to the launcher as `I` packets.
#
# The wire layout is the RS-M0 protocol (see
# `isonim-render-serve/static/index.html` for the reference JS).
# Per-backend launcher ports come from `playwright.config.ts` /
# `BridgePortFor`:
#
#   pbTui     → 8102
#   pbGpui    → 8103
#   pbFreya   → 8104
#   pbCocoa   → 8105
#   pbAndroid → 8106
#   pbIos     → 8107
#
# These ports are the bridge ports `isonim-examples` uses. They are
# also exposed to the playwright suite via `BRIDGE_PORTS`. The editor
# binds them through ``bridgeUrlForBackend`` so tests and runtime
# agree on a single source of truth.

func bridgePortForBackend*(backend: PreviewBackend): int =
  ## Default per-backend bridge port. Matches
  ## `isonim-examples/tests/browser/playwright.config.ts`. Web has no
  ## bridge (the editor renders Web in an iframe), so it returns 0.
  ##
  ## RS-M13: the TUI backend moved off the pixel F/M/I transport
  ## (which served on 8102) onto the D/M/P native-terminal transport
  ## (which serves on 8112 via the new ``isonim-examples-tui-term``
  ## launcher, proxied through ``/tui-bridge``).
  case backend
  of pbWeb: 0
  of pbTui: 8112
  of pbGpui: 8103
  of pbFreya: 8104
  of pbCocoa: 8105
  of pbAndroid: 8106
  of pbIos: 8107

when defined(js):
  proc jsBridgeUrl(slug: cstring; fallbackPort: int): cstring {.importjs:
    """
    (function(slug, fallbackPort) {
      var scheme = 'ws';
      var host = '';
      try {
        if (window.location.protocol === 'https:') scheme = 'wss';
        host = window.location.host || '';
      } catch (_) {}
      if (!host) host = '127.0.0.1:' + fallbackPort;
      return scheme + '://' + host + '/bridge/' + slug;
    })(#, #)
    """.}

  proc jsTuiBridgeUrl(fallbackPort: int): cstring {.importjs:
    """
    (function(fallbackPort) {
      var scheme = 'ws';
      var host = '';
      try {
        if (window.location.protocol === 'https:') scheme = 'wss';
        host = window.location.host || '';
      } catch (_) {}
      if (!host) host = '127.0.0.1:' + fallbackPort;
      return scheme + '://' + host + '/tui-bridge';
    })(#)
    """.}

func bridgeUrlForBackend*(backend: PreviewBackend): string =
  ## WebSocket URL for ``backend``'s default bridge launcher. Empty
  ## for ``pbWeb`` (which uses the iframe path).
  ##
  ## On JS targets we use a same-origin path-based URL
  ## (``ws://<location.host>/bridge/<backend>`` for F/M/I backends,
  ## ``ws://<location.host>/tui-bridge`` for the RS-M13 TUI D/M/P
  ## launcher) so the page works when the browser is on a different
  ## machine from the editor host — ``tools/editor-server.mjs``
  ## proxies these paths to the launcher's localhost port. On native
  ## targets (tests, headless) we keep the direct ``ws://127.0.0.1:
  ## <port>`` URL so the launcher-subprocess tests don't need a proxy
  ## in the loop.
  let port = bridgePortForBackend(backend)
  if port == 0: return ""
  when defined(js):
    case backend
    of pbTui:
      $jsTuiBridgeUrl(port)
    else:
      let slug =
        case backend
        of pbWeb: ""
        of pbTui: ""  # unreachable; handled above
        of pbGpui: "gpui"
        of pbFreya: "freya"
        of pbCocoa: "cocoa"
        of pbAndroid: "android"
        of pbIos: "ios"
      $jsBridgeUrl(slug.cstring, port)
  else:
    "ws://127.0.0.1:" & $port & "/"

# ---------------------------------------------------------------------------
# RS-M12 — JSON body builders for `select-story` and `apply-mutation`.
# Used by the JS-side WS sender (below) and the native test harness.
# The byte shape is hand-rolled here so the editor's outbound JSON is
# deterministic (the launcher's reference round-trip test pins it).
# ---------------------------------------------------------------------------

proc jsonEscapeString(s: string): string =
  ## Minimal RFC 8259 escaper for ASCII property strings the editor
  ## emits. Mirrors the launcher-side helper in
  ## ``isonim-render-serve/src/isonim_render_serve/event_dispatch.nim``.
  result = newStringOfCap(s.len + 2)
  result.add '"'
  for ch in s:
    case ch
    of '\\': result.add "\\\\"
    of '"': result.add "\\\""
    of '\b': result.add "\\b"
    of '\f': result.add "\\f"
    of '\n': result.add "\\n"
    of '\r': result.add "\\r"
    of '\t': result.add "\\t"
    else:
      if ch.uint8 < 0x20'u8:
        const hexChars = "0123456789abcdef"
        result.add "\\u00"
        result.add hexChars[int(ch.uint8 shr 4)]
        result.add hexChars[int(ch.uint8 and 0x0F'u8)]
      else:
        result.add ch
  result.add '"'

proc encodeSelectStoryBody*(storyGroup, storyName, storyKind,
                            storyId: string): string =
  ## Build the ``select-story`` JSON body. Field order locked to
  ## ``type, group, name, kind, storyId`` — see RS-M12 § *Wire
  ## protocol changes*.
  result = newStringOfCap(96 + storyId.len + storyGroup.len +
                          storyName.len + storyKind.len)
  result.add "{\"type\":\"select-story\""
  result.add ",\"group\":"
  result.add jsonEscapeString(storyGroup)
  result.add ",\"name\":"
  result.add jsonEscapeString(storyName)
  result.add ",\"kind\":"
  result.add jsonEscapeString(storyKind)
  result.add ",\"storyId\":"
  result.add jsonEscapeString(storyId)
  result.add "}"

proc encodeApplyMutationBody*(target, key, valueLiteral: string;
                              scope: MutationScopeKind): string =
  ## Build the ``apply-mutation`` JSON body. ``valueLiteral`` must
  ## be the *JSON literal* of the value (e.g. ``"true"``, ``"14"``,
  ## ``"\"solarized\""``) — the editor's inspector knows the
  ## value's primitive type at edit time and emits the matching
  ## literal so the launcher can decode it as the right JSON node
  ## without a separate type tag. Field order locked to ``type,
  ## target, key, value, scope``.
  result = newStringOfCap(96 + target.len + key.len + valueLiteral.len)
  result.add "{\"type\":\"apply-mutation\""
  result.add ",\"target\":"
  result.add jsonEscapeString(target)
  result.add ",\"key\":"
  result.add jsonEscapeString(key)
  result.add ",\"value\":"
  result.add valueLiteral
  result.add ",\"scope\":"
  result.add jsonEscapeString(mutationScopeWire(scope))
  result.add "}"

proc encodeResizeBody*(width, height: int): string =
  ## VRS-M2: build the ``resize`` I-packet JSON body. Field order
  ## locked to ``type, width, height`` for byte-stable diffs across
  ## the test surface (mirrors ``encodeSelectStoryBody`` /
  ## ``encodeApplyMutationBody``). Width and height are encoded as
  ## decimal integers; the launcher's
  ## ``decodeInputEvent`` (``isonim-render-serve/.../event_dispatch.nim``)
  ## rejects missing fields with ``PacketProtocolError`` so the
  ## minimal schema is the one we ship — extra fields would be
  ## ignored but make the wire body harder to round-trip in tests.
  result = newStringOfCap(48)
  result.add "{\"type\":\"resize\""
  result.add ",\"width\":"
  result.add $width
  result.add ",\"height\":"
  result.add $height
  result.add "}"

proc encodeKeyboardBody*(action, key, code, text: string;
                         ctrl, shift, alt, meta: bool): string =
  ## EPP-M7: build the ``keyboard`` I-packet JSON body. Field order
  ## locked to ``type, action, key, code, text, modifiers`` matching
  ## the JS shim's ``sendInput`` payload shape and the launcher-side
  ## ``encodeKeyboardJson`` deterministic encoder in
  ## ``isonim-render-serve/.../event_dispatch.nim``. Browser-side
  ## tests use this to assert byte-exact match against what the
  ## shim emits when the user types into the focused canvas.
  ## ``action`` is one of ``"down"`` / ``"up"`` / ``"repeat"`` —
  ## same string surface as ``KeyboardAction``.
  result = newStringOfCap(96 + key.len + code.len + text.len)
  result.add "{\"type\":\"keyboard\""
  result.add ",\"action\":"
  result.add jsonEscapeString(action)
  result.add ",\"key\":"
  result.add jsonEscapeString(key)
  result.add ",\"code\":"
  result.add jsonEscapeString(code)
  result.add ",\"text\":"
  result.add jsonEscapeString(text)
  result.add ",\"modifiers\":{\"ctrl\":"
  result.add (if ctrl: "true" else: "false")
  result.add ",\"shift\":"
  result.add (if shift: "true" else: "false")
  result.add ",\"alt\":"
  result.add (if alt: "true" else: "false")
  result.add ",\"meta\":"
  result.add (if meta: "true" else: "false")
  result.add "}}"

proc valueLiteralForString*(s: string): string =
  ## Convenience for callers that have a raw string value to inject
  ## as a JSON string literal in the ``apply-mutation`` body.
  jsonEscapeString(s)

func storyKindWire*(kind: StoryKind): string =
  ## Wire identifier for ``select-story.kind``. Mirrors the editor
  ## enum but ships as a flat string so the launcher can dispatch
  ## without importing the editor types.
  case kind
  of skFoundation: "skFoundation"
  of skComponent: "skComponent"
  of skPattern: "skPattern"
  of skPage: "skPage"
  of skFlow: "skFlow"
  of skGuideline: "skGuideline"
  of skVectorSymbol: "skVectorSymbol"

proc storyIdFor*(story: StoryRef): string =
  ## Canonical ``"<group> / <name>"`` identifier the editor sends to
  ## the launcher. Mirrors the format the launcher's story-id
  ## taxonomy modules (``task_app/core/story_ids.nim`` /
  ## ``settings_app/core/story_ids.nim``) declare.
  story.group & " / " & story.name

when defined(js):
  type BridgeClientHandle* = ref object
    ## Opaque handle stored on `StreamingPreviewVM` while a bridge
    ## client is attached. Holds the live `WebSocket` JS object plus
    ## the canvas element so ``detachBridgeClient`` can close cleanly.
    socket*: JsObject
    canvas*: Element
    url*: string

  proc socketListenOn(node: JsObject; event: cstring;
      handler: proc(ev: JsObject)): nondet.ListenerDisposer =
    ## The nondet listen seam for a listener that lives as long as its
    ## socket. It is registered with no reactive owner: the socket, not the
    ## scope that opened it, decides when it goes away. The event name is a
    ## cstring because a captured Nim string reaches the listener encoded.
    var disposer: nondet.ListenerDisposer
    runWithOwner(nil, proc() =
      disposer = nondet.listen[JsObject](node, $event, handler))
    disposer

  proc attachBridgeClient*(vm: StreamingPreviewVM; canvas: Element;
                          bridgeUrl: string;
                          onVectorSymbolDblClick: proc(componentPath: string)
                              = nil;
                          onWsOpen: proc() = nil): BridgeClientHandle =
    ## Open a WebSocket from the editor bundle to ``bridgeUrl`` and
    ## wire its F/M/I packet stream into ``vm`` + ``canvas``.
    ##
    ## The implementation is a thin Nim wrapper around an `{.emit.}`
    ## JS block — same wire decoding as
    ## `isonim-render-serve/static/index.html`. The reason we don't
    ## use individual `importjs` procs for every step is that the WS
    ## listeners need to close over the VM dispatch callbacks via a
    ## tiny shim object, and an inline emit keeps the byte-level
    ## decoding tracing the reference one-to-one.
    ##
    ## ``onVectorSymbolDblClick`` is the M-EVP-11 hook: when the user
    ## double-clicks a manifest entry whose ``kind == "vector-symbol"``,
    ## the JS shim resolves the hit through ``PreviewCanvasVM.elementAt``
    ## and invokes the callback with the matching ``componentPath``.
    ## The callback walks the editor's sidebar for the seeded
    ## ``skVectorSymbol`` story and calls ``openVectorEditor`` — that
    ## bridge runs in the editor's view layer (``component_detail.nim``)
    ## because ``streaming_preview`` cannot import ``viewmodels``
    ## without creating a circular dependency.
    var socket: JsObject
    let dispatchMeta = proc(body: cstring) =
      vm.dispatchMetaPacket($body)
    let onClick = proc(x: int; y: int) =
      discard vm.clickCanvas(x, y)
      when defined(js):
        # Test-only side channel: mirror the resolved component path to
        # window so the playwright Pattern-A spec can assert the
        # editor's sidebar selection followed the click. Gated on
        # `__isonimTestMode === true` so production builds never write.
        let path = vm.canvas.selectedComponentPath.val
        let id = vm.canvas.selectedElementId.val
        let bOpt = vm.canvas.boundsOf(id)
        # Surface the selected element's bounds (in F-packet pixel
        # space) so the overlay can sanity-check its CSS-space
        # transform and the playwright suite can assert outline
        # positioning. `__isonimSelectedBounds` is null when no
        # selection is active, an `{x,y,w,h}` object otherwise.
        var boundsX = 0
        var boundsY = 0
        var boundsW = 0
        var boundsH = 0
        var haveBounds = false
        if bOpt.isSome:
          let b = bOpt.get
          boundsX = b.x
          boundsY = b.y
          boundsW = b.w
          boundsH = b.h
          haveBounds = true
        let haveBoundsFlag = if haveBounds: 1 else: 0
        {.emit: ["""
          try {
            if (window.__isonimTestMode === true) {
              window.__isonimSelectedComponentPath = """, path.cstring, """;
              window.__isonimSelectedElementId = """, id.cstring, """;
              if (""", haveBoundsFlag, """) {
                window.__isonimSelectedBounds = {
                  x: """, boundsX, """,
                  y: """, boundsY, """,
                  w: """, boundsW, """,
                  h: """, boundsH, """
                };
              } else {
                window.__isonimSelectedBounds = null;
              }
            }
          } catch (_) {}
        """].}
    let onHover = proc(x: int; y: int) =
      discard vm.hoverCanvas(x, y)
      when defined(js):
        # Test-only side channel: mirror the hover signals to window
        # so the playwright M-EVP-10 spec can assert hover labels
        # follow the cursor. Same `__isonimTestMode === true` gate as
        # the click-side channel above — production never writes.
        let pOpt = vm.canvas.hoveredComponentPath.val
        let iOpt = vm.canvas.hoveredElementId.val
        let hovered = if pOpt.isSome: pOpt.get else: ""
        let hoveredId = if iOpt.isSome: iOpt.get else: ""
        let hasHoverFlag = if pOpt.isSome: 1 else: 0
        {.emit: ["""
          try {
            if (window.__isonimTestMode === true) {
              if (""", hasHoverFlag, """) {
                window.__isonimHoveredComponentPath = """, hovered.cstring, """;
                window.__isonimHoveredElementId = """, hoveredId.cstring, """;
              } else {
                window.__isonimHoveredComponentPath = null;
                window.__isonimHoveredElementId = null;
              }
            }
          } catch (_) {}
        """].}
    let onSocketClose = proc(code: int; reason: string) =
      ## PSZ-M3 note 22: the socket closed. Only the renderer-fell-back close
      ## changes the preview; see ``applyBridgeClose``.
      vm.applyBridgeClose(code, reason)
    let onDblClick = proc(x: int; y: int) =
      ## M-EVP-11: hit-test the manifest at the dblclick coordinate.
      ## When the resolved entry's ``kind == "vector-symbol"``, fire
      ## the editor's vector-editor open path through the supplied
      ## callback. Non-vector-symbol entries are intentional no-ops —
      ## the Pattern A click → selection invariant must NOT regress.
      let hit = vm.canvas.elementAt(x, y)
      if hit.isNone:
        return
      let entry = hit.get
      if entry.kind != "vector-symbol":
        return
      if onVectorSymbolDblClick != nil:
        onVectorSymbolDblClick(entry.componentPath)
    # The socket's close listener registers through the nondet listen seam
    # (`socketListenOn`), so the close the bridge reports is recorded like any
    # other registration.
    let listenOn = socketListenOn
    {.emit: ["""
      (function (canvas, url, dispatchMeta, onClick, onHover, onDblClick, onWsOpen, onSocketClose, listenOn) {
        if (!canvas || !url) return null;
        var ws = new WebSocket(url);
        ws.binaryType = 'arraybuffer';
        // EPP-M6: per-connection WebCodecs VideoDecoder state. Lazily
        // configured on the first V packet so the decoder picks up the
        // launcher-advertised codec_id from the wire (the launcher's
        // hello capability bag also carries it, but the V packet
        // header is the canonical source — it survives reconfigure
        // across resize when the launcher tears down + re-init's its
        // VTCompressionSession). ``activeTransport`` mirrors which
        // packet kind is actually painting; toggled by the first
        // successfully-handled F or V packet so tests can assert via
        // ``document.body.dataset.isonimActiveTransport``.
        var videoDecoder = null;
        var videoDecoderConfigured = false;
        var videoDecoderCodecId = '';
        var videoDecoderWidth = 0;
        var videoDecoderHeight = 0;
        var videoChunkSeq = 0;
        var activeTransport = '';
        // ERV-M2: when ``ensureSize`` changes the canvas intrinsic
        // dimensions, setting ``canvas.width`` / ``canvas.height``
        // clears the backing buffer to transparent per the HTML spec.
        // A subsequent W-diff (or F-diff) partial paint would then
        // composite a small rect of new pixels on top of a fully-
        // transparent canvas — the rest reads as black against the
        // dark editor pane and the user sees an intermittent black
        // frame after resize. We set the guard true on every size
        // change (skipping the first paint when the canvas had no
        // prior content) and clear it when a full frame arrives.
        // Partial-draw branches consult the flag and skip while set.
        var pendingResizeNeedsFullFrame = false;
        function hasVideoDecoder() {
          return typeof VideoDecoder === 'function' &&
                 typeof EncodedVideoChunk === 'function';
        }
        function setActiveTransport(tag) {
          if (activeTransport === tag) return;
          activeTransport = tag;
          try {
            document.body.setAttribute(
              'data-isonim-active-transport', tag);
          } catch (_) {}
        }
        // RS-M12: fire the onWsOpen Nim callback once the socket
        // reaches OPEN state so the editor can flush queued sends
        // (e.g. the initial `select-story` packet) without polling.
        ws.addEventListener('open', function () {
          // EPP-M6 transport negotiation: advertise the browser's
          // accepted transports as a hello M packet so the launcher
          // (which already advertises its capabilities in its own
          // hello) knows which one to emit. Order = preference; first
          // entry the launcher can produce wins. The legacy F/RGBA
          // path is always advertised as a safety net. When
          // ``VideoDecoder`` is undefined (non-Chromium hypothetical)
          // the V path is dropped from the accept list so the
          // launcher silently stays on F.
          try {
            // ETS-M4: advertise the element-tree-delta tier first.
            // This is the new opt-in transport — when the launcher's
            // hello capabilities include ``e/element-tree`` (which
            // happens when isonim-examples is built with
            // ``-d:withElementTreeDelta``), the bridge flips its
            // per-tick element-tree emission from the legacy
            // full-manifest body to the ``element-tree-delta``
            // M-subtype. Launchers that DON'T advertise
            // ``e/element-tree`` ignore the unknown token per RS-M0 §
            // "Error handling" and keep emitting the legacy body —
            // the editor's M dispatcher handles both paths
            // transparently (Nim-side ``dispatchMetaPacket``).
            //
            // ELT-M8: advertise the WebP transport next (highest
            // preference among the pixel transports — the only true
            // L1=0 path via the universal ``createImageBitmap``
            // decoder per the ELT-M7 synthesis report). V (H.264 via
            // WebCodecs) stays after W; F (raw RGBA) is the always-
            // available safety net. The launcher picks the first
            // PIXEL transport from this list it can produce.
            var hasWebP = (typeof createImageBitmap === 'function');
            var accept;
            if (hasWebP && hasVideoDecoder()) {
              accept = ['e/element-tree', 'w/webp', 'v/avc1', 'f/rgba'];
            } else if (hasVideoDecoder()) {
              accept = ['e/element-tree', 'v/avc1', 'f/rgba'];
            } else if (hasWebP) {
              accept = ['e/element-tree', 'w/webp', 'f/rgba'];
            } else {
              accept = ['e/element-tree', 'f/rgba'];
            }
            var helloJson = JSON.stringify({
              type: 'hello',
              accept: accept,
            });
            var enc = new TextEncoder();
            var bodyBytes = enc.encode(helloJson);
            var buf = new Uint8Array(5 + bodyBytes.length);
            buf[0] = 0x4D; // 'M'
            var n = bodyBytes.length;
            buf[1] = n & 0xFF;
            buf[2] = (n >>> 8) & 0xFF;
            buf[3] = (n >>> 16) & 0xFF;
            buf[4] = (n >>> 24) & 0xFF;
            buf.set(bodyBytes, 5);
            ws.send(buf);
          } catch (_) {}
          try { if (onWsOpen) onWsOpen(); } catch (_) {}
        });
        function readU32LE(view, offset) {
          return view.getUint32(offset, true);
        }
        function ensureSize(width, height) {
          if (canvas.width !== width || canvas.height !== height) {
            // ERV-M2: snapshot the prior canvas content BEFORE we
            // reassign canvas.width / canvas.height (which clears the
            // buffer per the HTML spec). On resize we draw the
            // snapshot back, stretched to the new intrinsic dims, so
            // the canvas shows a visually-approximate prior frame
            // until the launcher delivers a fresh full frame instead
            // of going black. The stretched snapshot is overwritten
            // wholesale by the next W-full / F-full / V-frame draw.
            var hadPriorContent =
              canvas.width > 0 && canvas.height > 0;
            var snapshotCanvas = null;
            if (hadPriorContent) {
              try {
                snapshotCanvas =
                  document.createElement('canvas');
                snapshotCanvas.width = canvas.width;
                snapshotCanvas.height = canvas.height;
                var snapCtx =
                  snapshotCanvas.getContext('2d');
                if (snapCtx) {
                  snapCtx.drawImage(canvas, 0, 0);
                } else {
                  snapshotCanvas = null;
                }
              } catch (_) {
                snapshotCanvas = null;
              }
            }
            canvas.width = width;
            canvas.height = height;
            // VRS-M2 follow-up: the launcher renders at PHYSICAL
            // pixels (dpr-scaled by ``sendResize`` below). Set the
            // canvas's CSS width/height to ``intrinsic / dpr`` so
            // the bitmap maps 1:1 to device pixels at display time
            // rather than getting upsampled by the browser. Without
            // this the deviceFrame would also blow up to dpr×
            // intended size on a Retina display.
            //
            // EPP-M6 reuse: V-packet ``codedWidth`` / ``codedHeight``
            // funnel through the same ensureSize so the DPR contract
            // applies identically whether the launcher ships raw RGBA
            // F-packets or H.264 V-packets. The decoded VideoFrame's
            // intrinsic dims ARE the canvas intrinsic; CSS sizing
            // follows / dpr.
            var dpr = (typeof window !== 'undefined' &&
                       window.devicePixelRatio) || 1;
            canvas.style.width = (width / dpr) + 'px';
            canvas.style.height = (height / dpr) + 'px';
            // ERV-M2: redraw the prior snapshot stretched to the new
            // intrinsic dims so the canvas is not transparent while
            // we wait for the next full frame. Test-mode mirror so
            // playwright can verify the guard armed.
            if (snapshotCanvas !== null) {
              try {
                var rctx = canvas.getContext('2d');
                if (rctx) {
                  rctx.imageSmoothingEnabled = true;
                  rctx.imageSmoothingQuality = 'high';
                  rctx.drawImage(snapshotCanvas, 0, 0,
                                 width, height);
                }
              } catch (_) {}
            }
            if (hadPriorContent) {
              pendingResizeNeedsFullFrame = true;
              try {
                if (window.__isonimTestMode === true) {
                  window.__isonimPendingResizeNeedsFullFrame = true;
                }
              } catch (_) {}
            }
          }
        }
        function teardownVideoDecoder() {
          try {
            if (videoDecoder &&
                typeof videoDecoder.close === 'function') {
              videoDecoder.close();
            }
          } catch (_) {}
          videoDecoder = null;
          videoDecoderConfigured = false;
          videoDecoderCodecId = '';
          videoDecoderWidth = 0;
          videoDecoderHeight = 0;
        }
        function ensureVideoDecoder(codecId, width, height) {
          // (Re)configure when the codec_id changes (launcher swapped
          // profile/level), the coded dimensions change (mid-stream
          // resize: the launcher tore down + re-init'd its
          // VTCompressionSession — see EPP-M5 brief § "Encoder
          // lifecycle"), or the decoder closed due to a previous
          // decode error (the WebCodecs spec transitions the decoder
          // to ``'closed'`` permanently on any error event, so the
          // next decode() would throw "Cannot call 'decode' on a
          // closed codec" — we re-create transparently). The
          // decoder is created lazily on the first V packet so the
          // configure() call sees the wire-canonical codec_id rather
          // than guessing from the hello capability bag.
          var decoderClosed = videoDecoder &&
            videoDecoder.state === 'closed';
          if (videoDecoder && videoDecoderConfigured && !decoderClosed &&
              videoDecoderCodecId === codecId &&
              videoDecoderWidth === width &&
              videoDecoderHeight === height) {
            return videoDecoder;
          }
          teardownVideoDecoder();
          if (!hasVideoDecoder()) return null;
          try {
            videoDecoder = new VideoDecoder({
              output: function (frame) {
                try {
                  ensureSize(frame.codedWidth, frame.codedHeight);
                  var ctx = canvas.getContext('2d');
                  if (ctx) {
                    ctx.imageSmoothingEnabled = true;
                    ctx.imageSmoothingQuality = 'high';
                    ctx.drawImage(frame, 0, 0);
                  }
                  // ERV-M2: V frames are always full-frame (decoded
                  // VideoFrame covers the entire canvas). Lift the
                  // post-resize partial-draw guard so any concurrent
                  // W-diff / F-diff packets resume painting against
                  // the now-current backing buffer.
                  pendingResizeNeedsFullFrame = false;
                  try {
                    if (window.__isonimTestMode === true) {
                      window.__isonimPendingResizeNeedsFullFrame = false;
                    }
                  } catch (_) {}
                } catch (_) {}
                // EPP-M6 lifetime contract (audit § 3.4): VideoFrame
                // holds a GPU texture; the browser caps in-flight
                // frames per origin (Chrome: 64). Closing
                // synchronously after the draw releases the surface
                // immediately and prevents the decoder from
                // throttling, which would otherwise raise the
                // perceived latency on a steady stream.
                try { frame.close(); } catch (_) {}
              },
              error: function (e) {
                // Production: swallow per-frame decode errors —
                // the next keyframe will resync (EPP-M5 ships GOP=1
                // so every frame is a keyframe). Test-mode mirror
                // for diagnostics.
                try {
                  if (window.__isonimTestMode === true) {
                    window.__isonimLastVideoDecodeError = String(e &&
                      e.message ? e.message : e);
                  }
                } catch (_) {}
              },
            });
            videoDecoder.configure({
              codec: codecId,
              codedWidth: width,
              codedHeight: height,
              // EPP-M6 § 3.1: ``optimizeForLatency`` is the
              // load-bearing knob. Without it the decoder may queue
              // frames waiting for B-frames that EPP-M5's encoder
              // never produces (AllowFrameReordering=false). With it
              // the output callback fires as soon as the decoded
              // frame is ready, matching the launcher's per-frame
              // cadence.
              optimizeForLatency: true,
              // EPP-M9: drop the EPP-M6 ``prefer-hardware`` hint.
              // Headless Chromium on macOS (the EPP-M8 acceptance
              // matrix runner) does NOT expose the host's hardware
              // H.264 decoder — ``VideoDecoder.isConfigSupported``
              // returns ``{ supported: false }`` for *every*
              // ``avc1.42E01E`` / ``avc1.420028`` / ``avc1.64xxx``
              // combination with ``prefer-hardware``, and the
              // subsequent ``configure`` call surfaces "Unsupported
              // configuration. Check isConfigSupported() prior to
              // calling configure()" at the first ``decode()``. Per
              // the WebCodecs spec ``no-preference`` lets Chrome
              // pick its software decoder when no GPU decode is
              // available — that path always succeeds on Chromium
              // 122+. The non-headless editor still gets the GPU
              // decode path because Chrome's heuristics prefer it
              // when the host advertises hardware support.
              hardwareAcceleration: 'no-preference',
            });
            videoDecoderConfigured = true;
            videoDecoderCodecId = codecId;
            videoDecoderWidth = width;
            videoDecoderHeight = height;
            return videoDecoder;
          } catch (e) {
            try {
              if (window.__isonimTestMode === true) {
                window.__isonimLastVideoConfigureError = String(e &&
                  e.message ? e.message : e);
              }
            } catch (_) {}
            teardownVideoDecoder();
            return null;
          }
        }
        function handleV(bytes) {
          // V packet wire format (EPP-M5):
          //   'V' | u8 flags | u8 codec_id_len | codec_id UTF-8 bytes
          //       | u32 LE width | u32 LE height | u32 LE length
          //       | NALU bytes
          // Flag bits: 0 = isKeyframe, 1 = hasExtraData, 2..7 reserved.
          if (bytes.length < 15) {
            ws.close(1002, 'V packet truncated (header)'); return;
          }
          var flags = bytes[1];
          if ((flags & 0xFC) !== 0) {
            ws.close(1002, 'V flag reserved bits set'); return;
          }
          var isKeyframe = (flags & 0x01) !== 0;
          // bit 1 (hasExtraData) — EPP-M5 prepends SPS/PPS inline so
          // the NALU stream is self-describing; no extra-data field
          // to peel off here. We could fast-path the very first
          // keyframe by carving SPS/PPS into a ``description`` for
          // ``decoder.configure`` but the GOP=1 stream means every
          // chunk is self-decodable, and Chrome's H.264 decoder
          // accepts Annex-B with inline SPS/PPS directly.
          var codecLen = bytes[2];
          if (bytes.length < 3 + codecLen + 12) {
            ws.close(1002, 'V packet truncated (codec_id)'); return;
          }
          var codecId = '';
          for (var ci = 0; ci < codecLen; ci++) {
            codecId += String.fromCharCode(bytes[3 + ci]);
          }
          var view = new DataView(bytes.buffer, bytes.byteOffset,
                                  bytes.byteLength);
          var widthOff = 3 + codecLen;
          var width = readU32LE(view, widthOff);
          var height = readU32LE(view, widthOff + 4);
          var length = readU32LE(view, widthOff + 8);
          var headerEnd = widthOff + 12;
          if (bytes.length < headerEnd + length) {
            ws.close(1002, 'V payload length mismatch'); return;
          }
          var nalu = bytes.subarray(headerEnd, headerEnd + length);
          var dec = ensureVideoDecoder(codecId, width, height);
          if (!dec) {
            // No decoder available — silently drop. The accept-list
            // advertisement at hello time should have prevented the
            // launcher from emitting V at all, so reaching here is
            // either a test-time injection (e.g. forcing the launcher
            // into h264 while WebCodecs is stripped) or a launcher
            // bug. Either way we do NOT close the socket — that
            // would tear down the F path the launcher MAY also be
            // running on.
            return;
          }
          setActiveTransport('v/avc1');
          try {
            var chunk = new EncodedVideoChunk({
              type: isKeyframe ? 'key' : 'delta',
              timestamp: videoChunkSeq * 16667, // ~60 FPS spacing
              duration: 16667,
              data: nalu,
            });
            videoChunkSeq++;
            dec.decode(chunk);
          } catch (e) {
            try {
              if (window.__isonimTestMode === true) {
                window.__isonimLastVideoDecodeError = String(e &&
                  e.message ? e.message : e);
              }
            } catch (_) {}
          }
        }
        function handleW(bytes) {
          // ELT-M8 W-packet wire format (mirrors V layout exactly,
          // payload is a complete WebP RIFF instead of a NALU stream):
          //   'W' | u8 flags | u8 codec_id_len | codec_id UTF-8 bytes
          //       | u32 LE width | u32 LE height | u32 LE length
          //       | WebP RIFF bytes
          //
          // ELT-M9 wire-format variant: flag bit 1 (``isDiffRegion``)
          // signals that the payload is NOT a single full-frame RIFF
          // but a length-prefixed sequence of per-rectangle RIFFs:
          //   u32 LE rect_count
          //   rect_count × {
          //     u32 LE x, u32 LE y, u32 LE w, u32 LE h,
          //     u32 LE riff_length,
          //     riff_length bytes of WebP RIFF
          //   }
          // The header (width, height) fields still report the full-
          // frame canvas dimensions so the browser can ensureSize once
          // per packet. We branch on the flag bit and walk the rect
          // list when set.
          if (bytes.length < 15) {
            ws.close(1002, 'W packet truncated (header)'); return;
          }
          var flags = bytes[1];
          // ELT-M9: bit 1 is ``isDiffRegion``; only bits 2..7 are
          // reserved (mask 0xFC).
          if ((flags & 0xFC) !== 0) {
            ws.close(1002, 'W flag reserved bits set'); return;
          }
          var isDiffRegion = (flags & 0x02) !== 0;
          // FUH-M6 test-mode mirror — record per-packet arrival
          // wall-clock so the browser test can compute median W-packet
          // inter-arrival time. At a known launcher --fps the gap
          // between consecutive W packets is a tight upper bound on
          // the launcher's per-frame encode wall-clock budget (the
          // bridge sleeps the frame-interval residue per
          // isonim-render-serve/bridge.nim:912-914 — if encode blows
          // the budget, the residue collapses to 1 ms and the gap
          // becomes ~encodeMs). Sub-16 ms gap is impossible at
          // --fps 30 (capped at ~33 ms); the FUH-M6 budget assertion
          // therefore uses the 60 FPS / 1280×800 unit budget (16 ms)
          // as an UPPER bound on what the bridge could deliver if the
          // encoder is in-process AND the tick budget is the dominant
          // wait, and asserts inter-arrival lands inside the wider
          // tick budget ≤ 50 ms (matches EPP-M8 frame-latency gate).
          try {
            if (window.__isonimTestMode === true) {
              var nowMs = (typeof performance !== 'undefined' &&
                           performance && typeof performance.now === 'function')
                ? performance.now()
                : Date.now();
              if (isDiffRegion) {
                if (!Array.isArray(window.__isonimWDiffArrivalMs)) {
                  window.__isonimWDiffArrivalMs = [];
                }
                window.__isonimWDiffArrivalMs.push(nowMs);
                window.__isonimLastWDiffArrivalMs = nowMs;
              } else {
                if (!Array.isArray(window.__isonimWFullArrivalMs)) {
                  window.__isonimWFullArrivalMs = [];
                }
                if (!Array.isArray(window.__isonimWFullByteLengths)) {
                  window.__isonimWFullByteLengths = [];
                }
                window.__isonimWFullArrivalMs.push(nowMs);
                window.__isonimWFullByteLengths.push(bytes.length);
                window.__isonimLastWFullArrivalMs = nowMs;
                window.__isonimLastWFullByteLength = bytes.length;
              }
            }
          } catch (_) {}
          var codecLen = bytes[2];
          if (bytes.length < 3 + codecLen + 12) {
            ws.close(1002, 'W packet truncated (codec_id)'); return;
          }
          var codecId = '';
          for (var ci = 0; ci < codecLen; ci++) {
            codecId += String.fromCharCode(bytes[3 + ci]);
          }
          var view = new DataView(bytes.buffer, bytes.byteOffset,
                                  bytes.byteLength);
          var widthOff = 3 + codecLen;
          var width = readU32LE(view, widthOff);
          var height = readU32LE(view, widthOff + 4);
          var length = readU32LE(view, widthOff + 8);
          var headerEnd = widthOff + 12;
          if (bytes.length < headerEnd + length) {
            ws.close(1002, 'W payload length mismatch'); return;
          }
          if (typeof createImageBitmap !== 'function') {
            // No native decoder — drop the packet silently. The accept-
            // list advertisement at hello time should have prevented
            // the launcher from emitting W at all; reaching here means
            // the launcher ignored our preference. Don't close the
            // socket — the F path may still be running concurrently
            // (per-frame transport selection on the launcher side may
            // be falling back to F for some frames anyway).
            return;
          }
          var mime = codecId || 'image/webp';
          if (!isDiffRegion) {
            // ELT-M8 full-frame path.
            var riff = bytes.subarray(headerEnd, headerEnd + length);
            // Take an immutable copy of the RIFF slice — the Blob spec
            // says the bytes are consumed asynchronously, so we MUST NOT
            // hand the underlying ArrayBuffer (which the WebSocket
            // recycles for the next message) to the Blob constructor
            // directly.
            var riffCopy = new Uint8Array(riff.length);
            riffCopy.set(riff);
            var blob = new Blob([riffCopy], { type: mime });
            createImageBitmap(blob).then(function (bitmap) {
              try {
                ensureSize(width, height);
                var ctx = canvas.getContext('2d');
                if (ctx) {
                  ctx.imageSmoothingEnabled = true;
                  ctx.imageSmoothingQuality = 'high';
                  ctx.drawImage(bitmap, 0, 0);
                }
                // ERV-M2: a full-frame W repaints the entire canvas,
                // so any post-resize stale-snapshot redraw from
                // ``ensureSize`` is overwritten and the partial-draw
                // skip guard can be lifted for subsequent W-diff
                // packets that depend on this backing buffer.
                pendingResizeNeedsFullFrame = false;
                try {
                  if (window.__isonimTestMode === true) {
                    window.__isonimPendingResizeNeedsFullFrame = false;
                  }
                } catch (_) {}
                setActiveTransport('w/webp');
              } catch (_) {}
              // ELT-M8 lifetime contract: ImageBitmap holds a GPU
              // surface; closing synchronously releases it without
              // waiting for GC. Mirrors the EPP-M6 ``frame.close()``
              // discipline for V-packets per the audit § 3.4
              // recommendation, applied to the still-image path.
              try { bitmap.close(); } catch (_) {}
            }).catch(function (e) {
              try {
                if (window.__isonimTestMode === true) {
                  window.__isonimLastWebPDecodeError = String(e &&
                    e.message ? e.message : e);
                }
              } catch (_) {}
            });
            return;
          }
          // ELT-M9 diff-region path. Walk the rect list, decode each
          // RIFF via ``createImageBitmap``, then paint each at its
          // (x, y) anchor. We await all bitmaps before painting so
          // composition order is deterministic — async resolution
          // ordering would otherwise let a late-arriving rectangle
          // paint over a later rectangle that happens to overlap.
          if (length < 4) {
            ws.close(1002, 'W-diff body too short for rect_count');
            return;
          }
          var rectCount = readU32LE(view, headerEnd);
          // Test-mode mirror so the playwright suite can count
          // per-packet rectangle counts (and byte lengths — the
          // headline ELT-M9 bandwidth claim) without instrumenting
          // the launcher.
          try {
            if (window.__isonimTestMode === true) {
              if (typeof window.__isonimWDiffRectCounts !== 'object' ||
                  !Array.isArray(window.__isonimWDiffRectCounts)) {
                window.__isonimWDiffRectCounts = [];
              }
              if (typeof window.__isonimWDiffByteLengths !== 'object' ||
                  !Array.isArray(window.__isonimWDiffByteLengths)) {
                window.__isonimWDiffByteLengths = [];
              }
              window.__isonimWDiffRectCounts.push(rectCount);
              window.__isonimWDiffByteLengths.push(bytes.length);
              window.__isonimLastWDiffRectCount = rectCount;
              window.__isonimLastWDiffByteLength = bytes.length;
            }
          } catch (_) {}
          // ensureSize is called only when the (fullW, fullH) header
          // values change. The browser canvas is already sized by the
          // M-packet hello + the previous F/W packet on connection
          // setup; we still call ensureSize defensively to handle a
          // mid-stream resize that flushed a full-frame W via the
          // EPP-M8 selector.
          ensureSize(width, height);
          var rects = [];
          var off = headerEnd + 4;
          for (var i = 0; i < rectCount; i++) {
            if (off + 20 > bytes.length) {
              ws.close(1002, 'W-diff rect header truncated');
              return;
            }
            var rx = readU32LE(view, off);
            var ry = readU32LE(view, off + 4);
            var rw = readU32LE(view, off + 8);
            var rh = readU32LE(view, off + 12);
            var rl = readU32LE(view, off + 16);
            off += 20;
            if (off + rl > bytes.length) {
              ws.close(1002, 'W-diff rect payload truncated');
              return;
            }
            var rriff = bytes.subarray(off, off + rl);
            off += rl;
            var rriffCopy = new Uint8Array(rriff.length);
            rriffCopy.set(rriff);
            rects.push({
              x: rx, y: ry, w: rw, h: rh,
              blob: new Blob([rriffCopy], { type: mime }),
            });
          }
          // Heartbeat (zero rects) — flip the active transport and
          // exit. The canvas paint surface is unchanged, but the
          // editor's activity signal still ticks via setActiveTransport.
          if (rects.length === 0) {
            setActiveTransport('w/webp');
            return;
          }
          // ERV-M2: if the canvas was just resized, the launcher's
          // W-diff was encoded against the OLD intrinsic dimensions
          // and would paint rectangles at stale coordinates onto the
          // freshly-sized canvas. Drop these partial draws and wait
          // for the next full-frame W (worst case ~85 ms at 12 FPS
          // for WebP) which is guaranteed to repaint the entire
          // canvas. Meanwhile ``ensureSize`` has already painted the
          // stretched prior snapshot so the canvas is not black.
          // Test-mode mirror records the drop so the playwright
          // regression suite can verify the guard fired.
          if (pendingResizeNeedsFullFrame) {
            try {
              if (window.__isonimTestMode === true) {
                if (!Array.isArray(
                    window.__isonimWDiffSkippedAfterResize)) {
                  window.__isonimWDiffSkippedAfterResize = [];
                }
                window.__isonimWDiffSkippedAfterResize.push(
                  rects.length);
              }
            } catch (_) {}
            setActiveTransport('w/webp');
            return;
          }
          var pending = rects.map(function (r) {
            return createImageBitmap(r.blob).then(function (bm) {
              return { rect: r, bitmap: bm };
            });
          });
          Promise.all(pending).then(function (decoded) {
            try {
              // ERV-M2: re-check the flag on the promise resolution.
              // ``ensureSize`` runs synchronously on the next packet
              // (or the next M-resize), so a resize that races
              // between the dispatch above and bitmap decode here
              // would still produce stale-coord rects. The guard is
              // cheap and the partial-draw is what causes the visible
              // black flash.
              if (pendingResizeNeedsFullFrame) {
                for (var i = 0; i < decoded.length; i++) {
                  try { decoded[i].bitmap.close(); } catch (_) {}
                }
                setActiveTransport('w/webp');
                return;
              }
              var ctx = canvas.getContext('2d');
              if (ctx) {
                ctx.imageSmoothingEnabled = true;
                ctx.imageSmoothingQuality = 'high';
                for (var i = 0; i < decoded.length; i++) {
                  var d = decoded[i];
                  ctx.drawImage(d.bitmap, d.rect.x, d.rect.y);
                }
              }
              setActiveTransport('w/webp');
            } catch (_) {}
            // Release GPU surfaces synchronously.
            for (var i = 0; i < decoded.length; i++) {
              try { decoded[i].bitmap.close(); } catch (_) {}
            }
          }).catch(function (e) {
            try {
              if (window.__isonimTestMode === true) {
                window.__isonimLastWebPDecodeError = String(e &&
                  e.message ? e.message : e);
              }
            } catch (_) {}
          });
        }
        function handleF(bytes) {
          var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
          var flags = bytes[1];
          if ((flags & 0xFC) !== 0) { ws.close(1002, 'reserved flag bits set'); return; }
          var isDiff = (flags & 0x01) !== 0;
          var isVideo = (flags & 0x02) !== 0;
          if (isVideo) { ws.close(1002, 'video bit set at protocolVersion=1'); return; }
          var width = readU32LE(view, 2);
          var height = readU32LE(view, 6);
          var length = readU32LE(view, 10);
          var payload = bytes.subarray(14, 14 + length);
          ensureSize(width, height);
          var ctx = canvas.getContext('2d');
          if (!ctx) return;
          // Quality polish: hint the canvas resampler to use the
          // highest-quality kernel for any drawImage downscale. The
          // current pipeline only goes through putImageData (no scaling
          // at the canvas API layer) but this future-proofs the path
          // if we ever switch to a smaller backing buffer + drawImage
          // downscale. It also documents the intent to the next reader.
          try {
            ctx.imageSmoothingEnabled = true;
            ctx.imageSmoothingQuality = 'high';
          } catch (_) {}
          setActiveTransport('f/rgba');
          if (!isDiff) {
            if (payload.length !== width * height * 4) {
              ws.close(1002, 'full frame length mismatch'); return;
            }
            var img = new ImageData(new Uint8ClampedArray(payload), width, height);
            ctx.putImageData(img, 0, 0);
            // ERV-M2: F-full repaints the entire canvas, so lift the
            // post-resize partial-draw guard (mirrors the W-full
            // clear above). Important when the launcher's accept-
            // list negotiation lands on F for some frames and W for
            // others — the guard must clear on either path.
            pendingResizeNeedsFullFrame = false;
            try {
              if (window.__isonimTestMode === true) {
                window.__isonimPendingResizeNeedsFullFrame = false;
              }
            } catch (_) {}
          } else {
            // ERV-M2: F-diff is the raw-RGBA mirror of W-diff and
            // suffers the same post-resize garbage-coord problem.
            // Drop the partial paint while we wait for the next
            // full F (or W) frame. The ``ensureSize`` snapshot
            // redraw keeps the canvas visually non-black.
            if (pendingResizeNeedsFullFrame) {
              try {
                if (window.__isonimTestMode === true) {
                  if (!Array.isArray(
                      window.__isonimFDiffSkippedAfterResize)) {
                    window.__isonimFDiffSkippedAfterResize = [];
                  }
                  window.__isonimFDiffSkippedAfterResize.push(1);
                }
              } catch (_) {}
              return;
            }
            var count = new DataView(payload.buffer, payload.byteOffset).getUint32(0, true);
            var off = 4;
            for (var i = 0; i < count; i++) {
              var rv = new DataView(payload.buffer, payload.byteOffset + off);
              var rx = rv.getUint32(0, true);
              var ry = rv.getUint32(4, true);
              var rw = rv.getUint32(8, true);
              var rh = rv.getUint32(12, true);
              var rlen = rv.getUint32(16, true);
              off += 20;
              var rectBytes = payload.subarray(off, off + rlen);
              off += rlen;
              var rimg = new ImageData(new Uint8ClampedArray(rectBytes), rw, rh);
              ctx.putImageData(rimg, rx, ry);
            }
          }
        }
        function handleM(bytes) {
          var view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
          var length = readU32LE(view, 1);
          var json = new TextDecoder('utf-8').decode(bytes.subarray(5, 5 + length));
          var node;
          try { node = JSON.parse(json); } catch (_) { return; }
          if (node) {
            if (node.type === 'hello' && node.initialSize) {
              ensureSize(node.initialSize.width, node.initialSize.height);
            } else if (node.type === 'resize') {
              ensureSize(node.width, node.height);
            } else if (node.type === 'hot-reload') {
              var ctx = canvas.getContext('2d');
              if (ctx) ctx.clearRect(0, 0, canvas.width, canvas.height);
            }
          }
          dispatchMeta(json);
          // Test-only instrumentation. Production builds leave
          // `window.__isonimTestMode` unset (or set to anything other
          // than `true`); the strict `=== true` guard keeps this side
          // channel firmly out of production page lifetimes. The
          // playwright suite flips the flag on via addInitScript and
          // mirrors the latest element-tree manifest onto window.
          try {
            if (window.__isonimTestMode === true && node && node.type === 'element-tree') {
              window.__isonimManifest = node;
              if (!Array.isArray(window.__isonimManifests)) {
                window.__isonimManifests = [];
              }
              window.__isonimManifests.push(node);
            }
            // ETS-M4: mirror the element-tree-delta M-subtype too so
            // the playwright suite can count ops + verify the bridge
            // flipped from the legacy full body to the delta sub-kind
            // after the editor's hello-accept advertised
            // ``e/element-tree``.
            if (window.__isonimTestMode === true && node && node.type === 'element-tree-delta') {
              window.__isonimLastElementTreeDelta = node;
              if (!Array.isArray(window.__isonimElementTreeDeltas)) {
                window.__isonimElementTreeDeltas = [];
              }
              window.__isonimElementTreeDeltas.push(node);
            }
          } catch (_) {}
        }
        function encodeI(jsonStr) {
          var enc = new TextEncoder();
          var body = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + body.length);
          buf[0] = 0x49;
          var n = body.length;
          buf[1] = n & 0xFF;
          buf[2] = (n >>> 8) & 0xFF;
          buf[3] = (n >>> 16) & 0xFF;
          buf[4] = (n >>> 24) & 0xFF;
          buf.set(body, 5);
          return buf;
        }
        function sendInput(obj) {
          if (ws.readyState !== WebSocket.OPEN) return;
          try { ws.send(encodeI(JSON.stringify(obj))); } catch (_) {}
        }
        function modsFromEvent(e) {
          return { ctrl: !!e.ctrlKey, shift: !!e.shiftKey,
                   alt: !!e.altKey, meta: !!e.metaKey };
        }
        function pointFromEvent(e) {
          var rect = canvas.getBoundingClientRect();
          var x = Math.round((e.clientX - rect.left) * (canvas.width / rect.width));
          var y = Math.round((e.clientY - rect.top) * (canvas.height / rect.height));
          return { x: x, y: y };
        }
        ws.addEventListener('message', function (e) {
          if (!(e.data instanceof ArrayBuffer)) return;
          var bytes = new Uint8Array(e.data);
          if (bytes.length === 0) return;
          var kind = String.fromCharCode(bytes[0]);
          if (kind === 'F') { handleF(bytes); }
          else if (kind === 'M') { handleM(bytes); }
          else if (kind === 'V') { handleV(bytes); }
          else if (kind === 'W') { handleW(bytes); }
        });
        function onMouseDown(e) {
          var p = pointFromEvent(e);
          sendInput({ type: 'mouse', action: 'down', button: e.button,
                      x: p.x, y: p.y, modifiers: modsFromEvent(e) });
        }
        function onMouseUp(e) {
          var p = pointFromEvent(e);
          sendInput({ type: 'mouse', action: 'up', button: e.button,
                      x: p.x, y: p.y, modifiers: modsFromEvent(e) });
        }
        function onMouseMove(e) {
          var p = pointFromEvent(e);
          sendInput({ type: 'mouse', action: 'move', button: -1,
                      x: p.x, y: p.y, modifiers: modsFromEvent(e) });
          // M-EVP-10: drive the editor's hover hit-test on every
          // mousemove. The Nim side updates the hover signals and the
          // overlay re-renders. Also publishes the latest pointer
          // CSS coords on the canvas DOM node so the overlay's hover
          // label can anchor near the cursor without subscribing to
          // pointer events itself.
          try {
            canvas.__isonimPointerCss = {
              clientX: e.clientX,
              clientY: e.clientY,
            };
          } catch (_) {}
          onHover(p.x, p.y);
        }
        function onMouseLeave() {
          // Clear hover state when the pointer leaves the canvas so
          // the overlay's hover label vanishes.
          try { canvas.__isonimPointerCss = null; } catch (_) {}
          onHover(-1, -1);
        }
        function onClickEvt(e) {
          var p = pointFromEvent(e);
          sendInput({ type: 'mouse', action: 'click', button: e.button,
                      x: p.x, y: p.y, modifiers: modsFromEvent(e) });
          onClick(p.x, p.y);
        }
        // M-EVP-11: dblclick path. The Nim closure first hit-tests the
        // manifest and only invokes the editor's openVectorEditor when
        // the resolved entry's kind === 'vector-symbol'. Non-vector
        // dblclicks are deliberate no-ops so the Pattern A
        // click → selection invariant is not perturbed.
        function onDblClickEvt(e) {
          var p = pointFromEvent(e);
          sendInput({ type: 'mouse', action: 'dblclick', button: e.button,
                      x: p.x, y: p.y, modifiers: modsFromEvent(e) });
          onDblClick(p.x, p.y);
        }
        function onWheel(e) {
          var p = pointFromEvent(e);
          sendInput({ type: 'scroll', x: p.x, y: p.y,
                      deltaX: e.deltaX, deltaY: e.deltaY,
                      modifiers: modsFromEvent(e) });
        }
        // EPP-M7 canvas focus management. Clicking the canvas gives
        // it keyboard focus so subsequent keydown/keyup events route
        // to the launcher instead of the editor chrome bar's
        // global window-level handlers (browser.nim). While the
        // canvas owns focus, the chrome bar's keydown listener
        // skips shortcuts by checking the
        // ``data-isonim-canvas-focused`` body attribute we toggle
        // here. Pressing Esc releases focus back to the editor.
        try {
          canvas.tabIndex = 0;
          canvas.style.outline = 'none';
        } catch (_) {}
        function setCanvasFocusMarker(on) {
          try {
            if (on) {
              document.body.setAttribute('data-isonim-canvas-focused',
                                         'true');
            } else {
              document.body.removeAttribute('data-isonim-canvas-focused');
            }
          } catch (_) {}
        }
        function onCanvasFocus() {
          setCanvasFocusMarker(true);
        }
        function onCanvasBlur() {
          setCanvasFocusMarker(false);
        }
        function focusOnPointerDown() {
          // The browser default is to focus the canvas on mousedown
          // when tabIndex is set, but Safari needs an explicit
          // ``focus()`` call to match Chrome/Firefox. preventScroll
          // keeps the chrome-bar layout stable.
          try { canvas.focus({ preventScroll: true }); } catch (_) {}
        }
        // EPP-M7. Keyboard event handlers. Only emit while the
        // canvas is the active element so the chrome bar's own
        // shortcuts keep working when focus is elsewhere.
        function keyboardAction(e) {
          if (e.type === 'keyup') return 'up';
          // keydown — distinguish auto-repeat from initial press so
          // the launcher's per-key dispatch table can dedupe.
          return e.repeat ? 'repeat' : 'down';
        }
        function onCanvasKey(e) {
          if (document.activeElement !== canvas) return;
          if (e.key === 'Escape' && e.type === 'keydown') {
            // EPP-M7 Esc-to-release contract: blur the canvas so
            // chrome-bar shortcuts work again. Do NOT also forward
            // the Esc as a keyboard packet — it would race with
            // the editor's own Escape handlers.
            try { canvas.blur(); } catch (_) {}
            e.preventDefault();
            return;
          }
          sendInput({
            type: 'keyboard',
            action: keyboardAction(e),
            key: String(e.key || ''),
            code: String(e.code || ''),
            text: (e.key && e.key.length === 1) ? e.key : '',
            modifiers: modsFromEvent(e),
          });
          // Suppress browser-default for keys the launcher consumes
          // (otherwise Tab would walk focus off the canvas, Space
          // would scroll the page, etc.). Modifier-bearing combos
          // (cmd-c, ctrl-r) stay native so the user can still copy/
          // reload.
          if (!e.ctrlKey && !e.metaKey) {
            e.preventDefault();
          }
        }
        canvas.addEventListener('mousedown', onMouseDown);
        canvas.addEventListener('mouseup', onMouseUp);
        canvas.addEventListener('mousemove', onMouseMove);
        canvas.addEventListener('mouseleave', onMouseLeave);
        canvas.addEventListener('click', onClickEvt);
        canvas.addEventListener('dblclick', onDblClickEvt);
        canvas.addEventListener('wheel', onWheel);
        canvas.addEventListener('focus', onCanvasFocus);
        canvas.addEventListener('blur', onCanvasBlur);
        canvas.addEventListener('pointerdown', focusOnPointerDown);
        canvas.addEventListener('keydown', onCanvasKey);
        canvas.addEventListener('keyup', onCanvasKey);
        ws.__isonimHandlers = {
          mousedown: onMouseDown, mouseup: onMouseUp,
          mousemove: onMouseMove, mouseleave: onMouseLeave,
          click: onClickEvt, dblclick: onDblClickEvt, wheel: onWheel,
          focus: onCanvasFocus, blur: onCanvasBlur,
          pointerdown: focusOnPointerDown,
          keydown: onCanvasKey, keyup: onCanvasKey,
        };
        // PSZ-M3 note 22: the bridge closes with 4001 when the launcher's
        // renderer fell back mid-connection. Report it to the editor (which
        // shows the "renderer fell back" note) and clear the canvas, so the
        // last frame of the healthy renderer is not left on screen.
        listenOn(ws, 'close', function (e) {
          if (!e || e.code !== 4001) return;
          try { if (onSocketClose) onSocketClose(e.code, e.reason || ''); } catch (_) {}
          try {
            var c2d = canvas.getContext('2d');
            if (c2d) c2d.clearRect(0, 0, canvas.width, canvas.height);
          } catch (_) {}
        });
        ws.__isonimCanvas = canvas;
        // EPP-M6: expose the video-decoder teardown so
        // ``detachBridgeClient`` can release any held GPU surface
        // when the editor flips backend / detaches the bridge. The
        // closure captures ``videoDecoder`` by reference so the
        // detach path always sees the latest decoder instance even
        // after a mid-stream reconfigure.
        ws.__isonimTeardownVideoDecoder = teardownVideoDecoder;
        """, socket, """ = ws;
      })(""", canvas, ", ", bridgeUrl.cstring, ", ",
       dispatchMeta, ", ", onClick, ", ", onHover, ", ", onDblClick,
       ", ", onWsOpen, ", ", onSocketClose, ", ", listenOn, """);
    """].}
    BridgeClientHandle(socket: socket, canvas: canvas, url: bridgeUrl)

  proc sendSelectStory*(handle: BridgeClientHandle;
                        storyGroup, storyName, storyKind,
                        storyId: string) =
    ## RS-M12: send a ``select-story`` I packet over the bridge's
    ## WebSocket. The launcher's `StoryDispatchSink` decodes it and
    ## reconfigures the live VM. No-op when the socket isn't open
    ## yet — callers re-fire on bridge reconnect via the editor's
    ## attach lifecycle.
    if handle == nil: return
    var sock = handle.socket
    let body = encodeSelectStoryBody(storyGroup, storyName, storyKind,
                                     storyId)
    {.emit: ["""
      (function (ws, jsonStr) {
        if (!ws || ws.readyState !== WebSocket.OPEN) return;
        try {
          var enc = new TextEncoder();
          var bodyBytes = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + bodyBytes.length);
          buf[0] = 0x49; // 'I'
          var n = bodyBytes.length;
          buf[1] = n & 0xFF;
          buf[2] = (n >>> 8) & 0xFF;
          buf[3] = (n >>> 16) & 0xFF;
          buf[4] = (n >>> 24) & 0xFF;
          buf.set(bodyBytes, 5);
          ws.send(buf);
        } catch (_) {}
      })(""", sock, ", ", body.cstring, ");"].}

  proc sendApplyMutation*(handle: BridgeClientHandle;
                          target, key, valueLiteral: string;
                          scope: MutationScopeKind) =
    ## RS-M12: send an ``apply-mutation`` I packet. ``valueLiteral``
    ## is the JSON literal of the value (see
    ## ``encodeApplyMutationBody`` for the contract). No-op when the
    ## socket isn't open.
    if handle == nil: return
    var sock = handle.socket
    let body = encodeApplyMutationBody(target, key, valueLiteral, scope)
    {.emit: ["""
      (function (ws, jsonStr) {
        if (!ws || ws.readyState !== WebSocket.OPEN) return;
        try {
          var enc = new TextEncoder();
          var bodyBytes = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + bodyBytes.length);
          buf[0] = 0x49; // 'I'
          var n = bodyBytes.length;
          buf[1] = n & 0xFF;
          buf[2] = (n >>> 8) & 0xFF;
          buf[3] = (n >>> 16) & 0xFF;
          buf[4] = (n >>> 24) & 0xFF;
          buf.set(bodyBytes, 5);
          ws.send(buf);
        } catch (_) {}
      })(""", sock, ", ", body.cstring, ");"].}

  proc sendResize*(handle: BridgeClientHandle;
                   width, height: int) =
    ## VRS-M2: send a ``resize`` I packet over the bridge's
    ## WebSocket so the launcher's input-decode loop fires an
    ## ``iekResize`` event into its ``StoryDispatchSink → resizingSink``
    ## chain. The decoded event mutates the launcher's
    ## ``AnyFrameSource.width`` / ``.height`` so the next ``renderFrame``
    ## emits an F packet at the new dimensions; the JS shim's
    ## ``handleF`` → ``ensureSize`` then reseeds ``canvas.width`` /
    ## ``canvas.height`` automatically.
    ##
    ## Mirrors ``sendSelectStory`` / ``sendApplyMutation``: thin
    ## ``{.emit.}`` shim that guards on ``ws.readyState === OPEN``
    ## so the call is a silent no-op when the bridge has not yet
    ## attached. Callers re-fire the most recent (w, h) on socket
    ## open via the editor's attach lifecycle.
    ##
    ## VRS-M2 follow-up (2026-05-29): scale by
    ## ``window.devicePixelRatio`` inside the JS shim so the
    ## launcher renders at PHYSICAL pixels. The canvas's intrinsic
    ## size tracks the F-packet (physical px) while its CSS size
    ## remains the logical viewport dimensions, giving a 1:1
    ## bitmap → device-pixel mapping at display time. Without
    ## DPR scaling the browser upsamples a CSS-pixel-sized bitmap
    ## to 2× on a Retina display, producing the bilinear-blur the
    ## user reported as "pixelated".
    if handle == nil: return
    var sock = handle.socket
    {.emit: ["""
      (function (ws, w, h) {
        if (!ws || ws.readyState !== WebSocket.OPEN) return;
        try {
          var dpr = (typeof window !== 'undefined' &&
                     window.devicePixelRatio) || 1;
          var pw = Math.max(1, Math.round(w * dpr));
          var ph = Math.max(1, Math.round(h * dpr));
          var jsonStr = '{"type":"resize","width":' + pw +
                        ',"height":' + ph + '}';
          var enc = new TextEncoder();
          var bodyBytes = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + bodyBytes.length);
          buf[0] = 0x49; // 'I'
          var n = bodyBytes.length;
          buf[1] = n & 0xFF;
          buf[2] = (n >>> 8) & 0xFF;
          buf[3] = (n >>> 16) & 0xFF;
          buf[4] = (n >>> 24) & 0xFF;
          buf.set(bodyBytes, 5);
          ws.send(buf);
        } catch (_) {}
      })(""", sock, ", ", width, ", ", height, ");"].}

  proc sendHelloAccept*(handle: BridgeClientHandle;
                        accept: seq[string]) =
    ## EPP-M6: send an M-packet hello reply advertising which
    ## transports the browser can decode. The launcher's hello (sent
    ## first per RS-M0) advertises what it can produce; the editor's
    ## reply tells the launcher the browser's preference order. Both
    ## sides drop into steady-state without further negotiation —
    ## ``accept`` is a hint, not a renegotiation.
    ##
    ## The launcher's existing inbound M handler accepts unknown M
    ## sub-kinds silently (``bridge.nim:480-486``) so older launchers
    ## without explicit transport selection ignore this packet
    ## gracefully. The wire format is ``'M' | u32 LE length | JSON
    ## body`` mirroring the launcher-side encoder in
    ## ``isonim-render-serve/.../packet.nim``.
    ##
    ## The JS shim ALSO sends the same packet immediately on ws.open
    ## (so the launcher learns the accept list before any select-story
    ## packet arrives); this Nim entry point exists so the editor's
    ## view layer can re-advertise after a backend change without
    ## requiring a socket reopen.
    if handle == nil: return
    var sock = handle.socket
    var json = "{\"type\":\"hello\",\"accept\":["
    for i, t in accept:
      if i > 0: json.add ','
      json.add '"'
      json.add t
      json.add '"'
    json.add "]}"
    {.emit: ["""
      (function (ws, jsonStr) {
        if (!ws || ws.readyState !== WebSocket.OPEN) return;
        try {
          var enc = new TextEncoder();
          var bodyBytes = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + bodyBytes.length);
          buf[0] = 0x4D; // 'M'
          var n = bodyBytes.length;
          buf[1] = n & 0xFF;
          buf[2] = (n >>> 8) & 0xFF;
          buf[3] = (n >>> 16) & 0xFF;
          buf[4] = (n >>> 24) & 0xFF;
          buf.set(bodyBytes, 5);
          ws.send(buf);
        } catch (_) {}
      })(""", sock, ", ", json.cstring, ");"].}

  proc isBridgeOpen*(handle: BridgeClientHandle): bool =
    ## Probe whether the bridge socket is OPEN — used by reactive
    ## senders to delay the initial select-story until the WS
    ## handshake completes.
    if handle == nil or handle.socket == nil: return false
    var sock = handle.socket
    var ready = 0
    {.emit: ["""
      try { """, ready, """ = """, sock, """.readyState; } catch (_) {}
    """].}
    ready == 1  # WebSocket.OPEN

  proc detachBridgeClient*(handle: BridgeClientHandle) =
    ## Close the WebSocket and unbind the canvas mouse listeners. Safe
    ## to call when the handle is nil — the editor calls this on
    ## backend switches even when no bridge was attached.
    if handle == nil: return
    var sock = handle.socket
    let canvas = handle.canvas
    {.emit: ["""
      (function (ws, canvas) {
        if (!ws) return;
        try {
          if (ws.__isonimHandlers && canvas) {
            for (var k in ws.__isonimHandlers) {
              canvas.removeEventListener(k, ws.__isonimHandlers[k]);
            }
            ws.__isonimHandlers = null;
          }
        } catch (_) {}
        // EPP-M6: release any GPU-backed VideoDecoder before closing
        // the socket so the next attach starts from a clean slate.
        try {
          if (typeof ws.__isonimTeardownVideoDecoder === 'function') {
            ws.__isonimTeardownVideoDecoder();
            ws.__isonimTeardownVideoDecoder = null;
          }
        } catch (_) {}
        try { ws.close(); } catch (_) {}
      })(""", sock, ", ", canvas, ");"].}
    handle.socket = nil
    handle.canvas = nil

  # ---------------------------------------------------------------------------
  # RS-M13: TUI native-terminal client (xterm.js).
  # ---------------------------------------------------------------------------
  type
    TuiTerminalHandle* = ref object
      ## Opaque handle for an attached RS-M13 TUI terminal. Holds the
      ## live WebSocket, the host DIV element, and the JS-side
      ## xterm.js ``Terminal`` instance.  The terminal handle is a
      ## typed ``XtermTerminalHandle`` from ``vendor/xterm.nim``; the
      ## consumer constructs and tears it down via the FFI surface.
      socket*: JsObject
      host*: Element
      term*: xterm_lib.XtermTerminalHandle
      url*: string

  proc ttyCellWidthPx*(fontSize: int): float =
    ## PSZ-M3: the width of one terminal column at ``fontSize`` in the terminal
    ## font, measured the way xterm.js measures its own cell (a run of 32 "W"
    ## glyphs, ``offsetWidth`` divided by 32, see xterm's CharSizeService). The
    ## page preview sizes the cell frame from it, so the grid xterm draws
    ## fits the frame exactly. The font the browser resolves is not always
    ## 0.6 em wide, and xterm lays columns out in whole-pixel measures.
    ## A JS host with no document (headless node) has no font to measure, so
    ## the result is 0: the caller keeps its 0.6 em estimate, as its comment
    ## promises for a headless build.
    {.emit: [result, """ = (function (size) {
        if (typeof document === 'undefined' || !document.body) return 0;
        var s = document.createElement('span');
        s.style.position = 'absolute';
        s.style.visibility = 'hidden';
        s.style.whiteSpace = 'pre';
        s.style.fontKerning = 'none';
        s.style.fontFamily = 'ui-monospace, SFMono-Regular, Menlo, monospace';
        s.style.fontSize = size + 'px';
        s.textContent = new Array(33).join('W');
        document.body.appendChild(s);
        var w = s.offsetWidth / 32;
        document.body.removeChild(s);
        return w;
      })(""", fontSize, ");"].}

  proc attachTuiTerminalClient*(vm: StreamingPreviewVM; host: Element;
                                bridgeUrl: string;
                                cols: int = 80; rows: int = 24;
                                onWsOpen: proc() = nil;
                                fixedFontSize: int = 0):
                                TuiTerminalHandle =
    ## PSZ-M3: ``fixedFontSize`` > 0 draws the grid at that font and never
    ## refits it to the host (the page preview's cell frame, spec "Cell frame
    ## (TUI)"); 0 keeps the fit-to-host font the component views use.
    ## RS-M13: open a WS to ``bridgeUrl``, mount an xterm.js Terminal
    ## inside ``host``, and wire the D/M/P packet stream into
    ## ``vm`` + ``host``. D-packet payloads stream into ``term.write``;
    ## M packets route through ``dispatchMetaPacket``; click handlers
    ## translate cell coordinates to manifest hits via the editor's
    ## ``clickCanvas`` / ``hoverCanvas`` callbacks.
    var socket: JsObject
    var term: xterm_lib.XtermTerminalHandle
    let dispatchMeta = proc(body: cstring) =
      vm.dispatchMetaPacket($body)
    let onClick = proc(x: int; y: int) =
      discard vm.clickCanvas(x, y)
      when defined(js):
        let path = vm.canvas.selectedComponentPath.val
        let id = vm.canvas.selectedElementId.val
        let bOpt = vm.canvas.boundsOf(id)
        var boundsX = 0
        var boundsY = 0
        var boundsW = 0
        var boundsH = 0
        var haveBounds = false
        if bOpt.isSome:
          let b = bOpt.get
          boundsX = b.x
          boundsY = b.y
          boundsW = b.w
          boundsH = b.h
          haveBounds = true
        let haveBoundsFlag = if haveBounds: 1 else: 0
        {.emit: ["""
          try {
            if (window.__isonimTestMode === true) {
              window.__isonimSelectedComponentPath = """, path.cstring, """;
              window.__isonimSelectedElementId = """, id.cstring, """;
              if (""", haveBoundsFlag, """) {
                window.__isonimSelectedBounds = {
                  x: """, boundsX, """,
                  y: """, boundsY, """,
                  w: """, boundsW, """,
                  h: """, boundsH, """
                };
              } else {
                window.__isonimSelectedBounds = null;
              }
            }
          } catch (_) {}
        """].}
    let onHover = proc(x: int; y: int) =
      discard vm.hoverCanvas(x, y)
      when defined(js):
        # M-EVP-10: mirror the hover signals to window under the gated
        # ``__isonimTestMode === true`` flag so the playwright suite can
        # assert that hovering over a manifest entry on the TUI surface
        # drives the editor's hover hit-test (parity with the F/M/I
        # ``attachBridgeClient`` mirror above).
        let pOpt = vm.canvas.hoveredComponentPath.val
        let iOpt = vm.canvas.hoveredElementId.val
        let hovered = if pOpt.isSome: pOpt.get else: ""
        let hoveredId = if iOpt.isSome: iOpt.get else: ""
        let hasHoverFlag = if pOpt.isSome: 1 else: 0
        {.emit: ["""
          try {
            if (window.__isonimTestMode === true) {
              if (""", hasHoverFlag, """) {
                window.__isonimHoveredComponentPath = """, hovered.cstring, """;
                window.__isonimHoveredElementId = """, hoveredId.cstring, """;
              } else {
                window.__isonimHoveredComponentPath = null;
                window.__isonimHoveredElementId = null;
              }
            }
          } catch (_) {}
        """].}
    if host == nil or bridgeUrl.len == 0:
      return nil
    if not xterm_lib.isAvailable():
      console.error(cstring(
        "attachTuiTerminalClient: XtermTerminal undefined; xterm.js bundle missing"))
      return nil
    # The host is the *dedicated* terminal mount point — a sibling of
    # the canvas inside the preview-pane wrapper (see `ensureTuiHost`
    # in canvas_mount.nim). xterm.js's `.terminal` element fills its
    # parent on its own; we deliberately keep `display: block` and
    # explicit `box-sizing: border-box` on the host so no flex / grid
    # layout leaks back into the wider editor chrome (sidebar,
    # chrome-bar, inspector) — round-2 reviewer feedback under
    # M-EVP-14 traced an editor-chrome scale regression to a prior
    # `display:flex; align-items:center; justify-content:center;`
    # applied here, where xterm's internal layout interacted with
    # ResizeObserver to repeatedly re-fit and visibly compress the
    # surrounding shell.
    host.setAttribute("data-tui-terminal", "true")
    host.style.display = "block".cstring
    host.style.boxSizing = "border-box".cstring
    let curPos = host.style.position
    if curPos.isNil or curPos.len == 0:
      host.style.position = "absolute".cstring
    host.style.overflow = "hidden".cstring
    # Compute an initial font size that fits the cols x rows grid in
    # the host area using approximate monospace metrics (char width
    # ~= 0.6 * fontSize, line height ~= 1.18 * fontSize for SF Mono
    # / Menlo). M-EVP-14 round-8: the previous hardMax=12 clamp made
    # the terminal box mount at ~38 % of the preview pane width even
    # on a 1500-px-wide pane; the strict reviewer read that as a
    # tiny TUI box floating in empty editor canvas (with the rest
    # of the pane left as the bare wrapper background). The
    # geometric solve already guarantees the cols x rows grid fits
    # the host; the cap was redundant. Drop it so the TUI actually
    # fills the preview pane. Floor at 12 so very small panes still
    # render a legible cell — see M-EVP-14 Wave-X (X-3 fix) note
    # below.
    proc pickFontSize(): int =
      # The client box through the nondet client-size seam (the same read the
      # recorded and replayed preview fit uses), not a raw DOM read.
      let size = nondet.clientSize(cast[JsObject](host))
      let w = size.width
      let h = size.height
      if w <= 0 or h <= 0:
        return 14
      let fw = w.float / (cols.float * 0.6)
      let fh = h.float / (rows.float * 1.18)
      var fs = int(min(fw, fh))
      # M-EVP-14 Wave-X (X-3 fix): floor at 12 instead of 8 so the
      # TUI never paints as the unreadable "tiny rectangle in the
      # upper-left corner" reviewers flagged. At cols=100 / rows=30
      # a 12-px font needs ~720 × 425 px to fit; if the host has not
      # resolved its size yet we'd rather paint the grid slightly
      # overflowing than render a thumbnail-scale TUI. The
      # ResizeObserver below downsizes back if the host is later
      # measured smaller (with min still respecting the 12-px floor).
      if fs < 12: fs = 12
      fs
    let initialFontSize =
      if fixedFontSize > 0: fixedFontSize else: pickFontSize()
    let opts = xterm_lib.newOptions()
    xterm_lib.setCols(opts, cols)
    xterm_lib.setRows(opts, rows)
    xterm_lib.setScrollback(opts, 0)
    xterm_lib.setAllowProposedApi(opts, true)
    xterm_lib.setFontFamily(opts,
      "ui-monospace, SFMono-Regular, Menlo, monospace".cstring)
    xterm_lib.setFontSize(opts, initialFontSize)
    xterm_lib.setTheme(opts, "#0a101e".cstring, "#e2e8f0".cstring)
    xterm_lib.setDisableStdin(opts, true)
    xterm_lib.setCursorBlink(opts, false)
    xterm_lib.setCursorStyle(opts, "block".cstring)
    xterm_lib.setConvertEol(opts, false)
    term = xterm_lib.newTerminal(xterm_lib.XtermTerminal, opts)
    # ``vendor/xterm.open`` takes ``JsObject`` for ``host`` so this
    # consumer can pass a ``std/dom.Element`` without dragging a
    # second DOM-API binding into scope.  At runtime both Nim DOM
    # bindings are the same JS object.
    try:
      xterm_lib.open(term, cast[JsObject](host))
    except:
      console.error(cstring("term.open failed"))
    # M-EVP-14 round-7: belt-and-braces image-rendering hint on
    # xterm.js's canvases. Round-8 lifted the pickFontSize cap so
    # the TUI fills the preview pane at native resolution and the
    # canvas is not bilinear-scaled in steady state; we keep the
    # pixelated cascade as a guard against future code paths that
    # resize the host without re-fitting the font.
    # The fit's client box comes from the nondet client-size seam, handed to the
    # emitted script as a callable so the script never reads clientWidth itself.
    let fitClientSize = proc(): nondet.ClientSize =
      nondet.clientSize(cast[JsObject](host))
    {.emit: ["""
      (function (host, url, cols, rows, dispatchMeta, onClick, onHover, onWsOpen, term, initialFontSize, fixedFontSize, fitClientSize) {
        try {
          if (!document.getElementById('__isonim-tui-pixelated-style')) {
            var styleEl = document.createElement('style');
            styleEl.id = '__isonim-tui-pixelated-style';
            styleEl.textContent =
              '[data-tui-terminal="true"] canvas {' +
              '  image-rendering: pixelated;' +
              '  image-rendering: crisp-edges;' +
              '  image-rendering: -moz-crisp-edges;' +
              '}';
            document.head.appendChild(styleEl);
          }
        } catch (_) {}
        function applyPixelatedToCanvas(c) {
          if (!c || c.tagName !== 'CANVAS') return;
          try {
            c.style.setProperty('image-rendering', 'pixelated');
            c.style.setProperty('image-rendering', 'crisp-edges');
          } catch (_) {}
        }
        try {
          var existing = host.querySelectorAll('canvas');
          for (var i = 0; i < existing.length; i++) {
            applyPixelatedToCanvas(existing[i]);
          }
        } catch (_) {}
        var pixelatedObs = null;
        try {
          pixelatedObs = new MutationObserver(function (muts) {
            for (var m = 0; m < muts.length; m++) {
              var added = muts[m].addedNodes;
              for (var n = 0; n < added.length; n++) {
                var node = added[n];
                if (node && node.nodeType === 1) {
                  if (node.tagName === 'CANVAS') {
                    applyPixelatedToCanvas(node);
                  } else if (node.querySelectorAll) {
                    var cs = node.querySelectorAll('canvas');
                    for (var k = 0; k < cs.length; k++) {
                      applyPixelatedToCanvas(cs[k]);
                    }
                  }
                }
              }
            }
          });
          pixelatedObs.observe(host, { childList: true, subtree: true });
        } catch (_) {}
        // Install a ResizeObserver so the terminal refits when the
        // preview pane (or the editor viewport) is resized. Tracks the
        // last applied font size so we skip no-op refits. The pixel-
        // sizing math mirrors the ``pickFontSize`` Nim proc above.
        var lastFontSize = initialFontSize;
        var refitPending = false;
        function pickFontSizeJs() {
          // PSZ-M3: a fixed font never follows the host's size.
          if (fixedFontSize > 0) return fixedFontSize;
          // The client box through the seam; the bounding rectangle stays the
          // fallback for a host that has not laid out yet, as before.
          var size = fitClientSize();
          var w = size.width || host.getBoundingClientRect().width || 0;
          var h = size.height || host.getBoundingClientRect().height || 0;
          if (w <= 0 || h <= 0) return 14;
          var fw = w / (cols * 0.6);
          var fh = h / (rows * 1.18);
          var fs = Math.floor(Math.min(fw, fh));
          if (fs < 12) fs = 12;
          return fs;
        }
        function refit() {
          refitPending = false;
          try {
            var fs = pickFontSizeJs();
            if (fs !== lastFontSize) {
              term.options.fontSize = fs;
              lastFontSize = fs;
            }
          } catch (_) {}
        }
        var resizeObs = null;
        try {
          resizeObs = new ResizeObserver(function () {
            if (refitPending) return;
            refitPending = true;
            requestAnimationFrame(refit);
          });
          resizeObs.observe(host);
        } catch (_) {}
        // M-EVP-14 Wave-X (X-3 fix): schedule a delayed refit so the
        // terminal recovers even if the ResizeObserver never fires
        // (e.g. when the host was hidden + sized 0 at mount and only
        // becomes visible after the first WS frame paints). 80 ms +
        // 250 ms give two retry beats covering both the immediate-show
        // and the layout-settle cases reviewers caught in Wave-X-3.
        try { setTimeout(refit, 80); } catch (_) {}
        try { setTimeout(refit, 250); } catch (_) {}
        var ws = new WebSocket(url);
        ws.binaryType = 'arraybuffer';
        ws.addEventListener('open', function () {
          try { if (onWsOpen) onWsOpen(); } catch (_) {}
        });
        function readU32BE(view, offset) {
          return view.getUint32(offset, false);
        }
        function decodeUtf8(bytes) {
          return new TextDecoder('utf-8').decode(bytes);
        }
        // The D/M/P framing is 1-byte type + 4-byte BE length + payload.
        // Multiple packets may share a single WS frame; we walk the
        // buffer to drain all complete packets.
        function handleFrame(bytes) {
          var off = 0;
          while (off + 5 <= bytes.length) {
            var view = new DataView(bytes.buffer, bytes.byteOffset + off, 5);
            var kind = bytes[off];
            var n = readU32BE(view, 1);
            if (off + 5 + n > bytes.length) break;
            var payload = bytes.subarray(off + 5, off + 5 + n);
            off += 5 + n;
            if (kind === 0x44) { // 'D'
              try { term.write(decodeUtf8(payload)); } catch (_) {}
            } else if (kind === 0x4D) { // 'M'
              var json = decodeUtf8(payload);
              try {
                var node = JSON.parse(json);
                if (node && node.type === 'element-tree') {
                  if (window.__isonimTestMode === true) {
                    window.__isonimManifest = node;
                    if (!Array.isArray(window.__isonimManifests)) {
                      window.__isonimManifests = [];
                    }
                    window.__isonimManifests.push(node);
                  }
                }
              } catch (_) {}
              dispatchMeta(json);
            }
            // 'P' (0x50) from server side is not expected; ignore.
          }
        }
        ws.addEventListener('message', function (e) {
          if (!(e.data instanceof ArrayBuffer)) return;
          var bytes = new Uint8Array(e.data);
          if (bytes.length === 0) return;
          handleFrame(bytes);
        });
        // Map pointer events on the xterm.js host element into
        // cell-space (col, row) coords using the terminal's cell size.
        function cellFromEvent(e) {
          var rect = host.getBoundingClientRect();
          if (rect.width <= 0 || rect.height <= 0) return null;
          var cellW = rect.width / cols;
          var cellH = rect.height / rows;
          if (cellW <= 0 || cellH <= 0) return null;
          var col = Math.floor((e.clientX - rect.left) / cellW);
          var row = Math.floor((e.clientY - rect.top) / cellH);
          if (col < 0 || row < 0 || col >= cols || row >= rows) return null;
          return { col: col, row: row };
        }
        function onMouseMove(e) {
          var c = cellFromEvent(e);
          if (!c) { onHover(-1, -1); return; }
          try {
            host.__isonimPointerCss = {
              clientX: e.clientX, clientY: e.clientY,
            };
          } catch (_) {}
          onHover(c.col, c.row);
        }
        function onMouseLeave() {
          try { host.__isonimPointerCss = null; } catch (_) {}
          onHover(-1, -1);
        }
        function onClickEvt(e) {
          var c = cellFromEvent(e);
          if (!c) return;
          onClick(c.col, c.row);
        }
        host.addEventListener('mousemove', onMouseMove);
        host.addEventListener('mouseleave', onMouseLeave);
        host.addEventListener('click', onClickEvt);
        ws.__isonimTuiHandlers = {
          mousemove: onMouseMove,
          mouseleave: onMouseLeave,
          click: onClickEvt,
        };
        ws.__isonimTuiHost = host;
        // PSZ-M3: the page preview gives the terminal its viewport's grid
        // when the viewport changes. The grid is the xterm's own size; the
        // host and the frame are sized by the Nim side.
        host.__isonimTuiResize = function (newCols, newRows) {
          try {
            if (newCols > 0 && newRows > 0 &&
                (newCols !== cols || newRows !== rows)) {
              cols = newCols;
              rows = newRows;
              term.resize(newCols, newRows);
            }
          } catch (_) {}
        };
        ws.__isonimTuiResizeObs = resizeObs;
        ws.__isonimTuiPixelatedObs = pixelatedObs;
        """, socket, """ = ws;
      })(""", host, ", ", bridgeUrl.cstring, ", ", cols, ", ", rows, ", ",
       dispatchMeta, ", ", onClick, ", ", onHover, ", ", onWsOpen, ", ",
       cast[JsObject](term), ", ", initialFontSize, ", ", fixedFontSize, ", ", fitClientSize, """);
    """].}
    TuiTerminalHandle(socket: socket, host: host, term: term,
                      url: bridgeUrl)

  proc resizeTuiTerminalGrid*(host: Element; cols, rows: int) =
    ## PSZ-M3: give an attached terminal the cell grid of its viewport. The
    ## xterm grid changes; the host keeps its size, which the caller sets from
    ## the same cell count (``previewFrameSize``). A host with no terminal is
    ## ignored, so this is safe before the attach has run.
    if host == nil: return
    {.emit: ["""
      (function (host, cols, rows) {
        if (host && typeof host.__isonimTuiResize === 'function') {
          host.__isonimTuiResize(cols, rows);
        }
      })(""", host, ", ", cols, ", ", rows, ");"].}

  proc isTuiBridgeOpen*(handle: TuiTerminalHandle): bool =
    if handle == nil or handle.socket == nil: return false
    var sock = handle.socket
    var ready = 0
    {.emit: ["""
      try { """, ready, """ = """, sock, """.readyState; } catch (_) {}
    """].}
    ready == 1

  proc sendTuiSelectStory*(handle: TuiTerminalHandle;
                           storyGroup, storyName, storyKind,
                           storyId: string) =
    ## RS-M13: send a ``select-story`` P packet over the TUI bridge.
    ## Body bytes are byte-identical to the RS-M12 I-body (the wire
    ## stays consistent across transports).
    if handle == nil: return
    var sock = handle.socket
    let body = encodeSelectStoryBody(storyGroup, storyName, storyKind,
                                     storyId)
    {.emit: ["""
      (function (ws, jsonStr) {
        if (!ws || ws.readyState !== WebSocket.OPEN) return;
        try {
          var enc = new TextEncoder();
          var bodyBytes = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + bodyBytes.length);
          buf[0] = 0x50; // 'P'
          var n = bodyBytes.length;
          buf[1] = (n >>> 24) & 0xFF;
          buf[2] = (n >>> 16) & 0xFF;
          buf[3] = (n >>> 8) & 0xFF;
          buf[4] = n & 0xFF;
          buf.set(bodyBytes, 5);
          ws.send(buf);
        } catch (_) {}
      })(""", sock, ", ", body.cstring, ");"].}

  proc sendTuiApplyMutation*(handle: TuiTerminalHandle;
                             target, key, valueLiteral: string;
                             scope: MutationScopeKind) =
    if handle == nil: return
    var sock = handle.socket
    let body = encodeApplyMutationBody(target, key, valueLiteral, scope)
    {.emit: ["""
      (function (ws, jsonStr) {
        if (!ws || ws.readyState !== WebSocket.OPEN) return;
        try {
          var enc = new TextEncoder();
          var bodyBytes = enc.encode(jsonStr);
          var buf = new Uint8Array(5 + bodyBytes.length);
          buf[0] = 0x50; // 'P'
          var n = bodyBytes.length;
          buf[1] = (n >>> 24) & 0xFF;
          buf[2] = (n >>> 16) & 0xFF;
          buf[3] = (n >>> 8) & 0xFF;
          buf[4] = n & 0xFF;
          buf.set(bodyBytes, 5);
          ws.send(buf);
        } catch (_) {}
      })(""", sock, ", ", body.cstring, ");"].}

  proc detachTuiTerminalClient*(handle: TuiTerminalHandle) =
    if handle == nil: return
    var sock = handle.socket
    let host = handle.host
    # WS teardown stays in JS: it needs to walk the JS-installed
    # ``__isonimTuiHandlers`` / ``__isonimTuiResizeObs`` /
    # ``__isonimTuiPixelatedObs`` fields that the attach path stashed
    # on the socket.  xterm teardown + host-attribute cleanup move to
    # the typed FFI surface below.
    {.emit: ["""
      (function (ws, host) {
        if (ws) {
          try {
            if (ws.__isonimTuiHandlers && host) {
              for (var k in ws.__isonimTuiHandlers) {
                host.removeEventListener(k, ws.__isonimTuiHandlers[k]);
              }
              ws.__isonimTuiHandlers = null;
            }
          } catch (_) {}
          try {
            if (ws.__isonimTuiResizeObs) {
              ws.__isonimTuiResizeObs.disconnect();
              ws.__isonimTuiResizeObs = null;
            }
          } catch (_) {}
          try {
            if (ws.__isonimTuiPixelatedObs) {
              ws.__isonimTuiPixelatedObs.disconnect();
              ws.__isonimTuiPixelatedObs = null;
            }
          } catch (_) {}
          try { ws.close(); } catch (_) {}
        }
      })(""", sock, ", ", host, ");"].}
    if not handle.term.isNil:
      try:
        xterm_lib.dispose(handle.term)
      except:
        discard
    if host != nil:
      host.removeAttribute("data-tui-terminal")
    handle.socket = nil
    handle.term = nil
    handle.host = nil
