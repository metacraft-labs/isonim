## Targeted tests for IsoNim Editor promo-polish & product features:
##   1. close-panel / open-panel typed control commands
##   2. Inline walkthrough video player (safe /artifacts/*.mp4 only)
##   3. Live Vector Editor Usage-Context SVG previews (reactive updates)
##   4. Chrome-bar Publish button & confirmation popover
##   5. Reactive Storyboard canvas (empty starting studio -> mood board cards)

import std/[unittest, json, strutils, tables]
import nim_agents
import nim_agents/activity
import isonim/core/[signals, computation, owner]
import isonim/testing/mock_dom
import isonim/editor/[types, viewmodels, workspace, control, source_catalog]
import isonim/editor/views/[chat_activity, shell, vector_editor]

proc findByAttr(node: MockNode; name, value: string): MockNode =
  if node.kind == mnkElement and node.attributes.getOrDefault(name) == value:
    return node
  for child in node.children:
    let found = findByAttr(child, name, value)
    if found != nil: return found

proc collectByAttr(node: MockNode; name, value: string; outList: var seq[MockNode]) =
  if node.kind == mnkElement and node.attributes.getOrDefault(name) == value:
    outList.add node
  for child in node.children:
    collectByAttr(child, name, value, outList)

suite "Editor promo-polish features":

  test "open-panel and close-panel mutate panel visibility cleanly":
    createRoot proc(dispose: proc()) =
      let vm = createEditorVM()
      vm.controlConnected = true
      vm.controlInstanceId = "inst-1"
      let r0 = vm.refreshControlRevision()
      let closed = vm.admitControlOperation(%* {
        "workspace": vm.workspaceId, "instance": "inst-1", "commandId": "c1",
        "command": "close-panel", "target": "sidebar", "expectedRevision": r0})
      check closed{"status"}.getStr() == "applied"
      check vm.panels.val.sidebar == false
      check vm.panels.val.inspector == true

      let r1 = vm.refreshControlRevision()
      let reopened = vm.admitControlOperation(%* {
        "workspace": vm.workspaceId, "instance": "inst-1", "commandId": "c2",
        "command": "open-panel", "target": "sidebar", "expectedRevision": r1})
      check reopened{"status"}.getStr() == "applied"
      check vm.panels.val.sidebar == true

      let r2 = vm.refreshControlRevision()
      let bad = vm.admitControlOperation(%* {
        "workspace": vm.workspaceId, "instance": "inst-1", "commandId": "c3",
        "command": "close-panel", "target": "preview", "expectedRevision": r2})
      check bad{"status"}.getStr() == "failed"
      dispose()

  test "safeWalkthroughVideoSrc admits only same-origin /artifacts/*.mp4 paths":
    check safeWalkthroughVideoSrc("/artifacts/sunroom-walkthrough.mp4") == "/artifacts/sunroom-walkthrough.mp4"
    check safeWalkthroughVideoSrc("/artifacts/nested/tour_01.mp4") == "/artifacts/nested/tour_01.mp4"
    check safeWalkthroughVideoSrc("https://evil.example/video.mp4") == ""
    check safeWalkthroughVideoSrc("javascript:alert(1).mp4") == ""
    check safeWalkthroughVideoSrc("/artifacts/../secret.mp4") == ""
    check safeWalkthroughVideoSrc("/artifacts/tour.webm") == ""
    check safeWalkthroughVideoSrc("/artifacts/tour.mp4?x=1") == ""

  test "chat activity renders safe video block as inline player and degrades unsafe URLs":
    createRoot proc(dispose: proc()) =
      let vm = createEditorVM()
      let r = MockRenderer()
      let host = r.createElement("div")
      r.renderActivityTimeline(host, vm.chat)
      var state = vm.chat.activity.val
      state.entries.add ActivityEntry(
        id: "msg-walkthrough", role: arAssistant, kind: aekMessageChunk, turn: 1,
        text: "Here is your tour:\n\n```video\n/artifacts/sunroom-walkthrough.mp4\ntitle: Morning Pre-Order Tour\n```\n\n```video\nhttps://evil.example/bad.mp4\n```")
      vm.chat.activity.val = state

      let card = findByAttr(host, "data-chat-video-card", "true")
      check card != nil
      check card.attributes.getOrDefault("data-chat-video-src") == "/artifacts/sunroom-walkthrough.mp4"
      let player = findByAttr(card, "data-chat-video-player", "true")
      check player != nil
      check player.tag == "video"
      check player.attributes.getOrDefault("src") == "/artifacts/sunroom-walkthrough.mp4"
      check player.attributes.getOrDefault("controls") == "controls"
      check player.attributes.getOrDefault("playsinline") == "playsinline"
      let titleNode = findByAttr(card, "data-chat-video-title", "true")
      check titleNode != nil
      check titleNode.textContent == "Morning Pre-Order Tour"

      # Unsafe URL degraded to a normal code block, never a second video card.
      var cards: seq[MockNode]
      collectByAttr(host, "data-chat-video-card", "true", cards)
      check cards.len == 1
      dispose()

  test "vector editor usage context renders live SVG and updates reactively":
    createRoot proc(dispose: proc()) =
      let ws = newEditorWorkspace(
        "Sunroom Bakehouse",
        @[
          StoryGroup(name: "Pages", kind: skPage, expanded: true, items: @[
            StoryItem(group: "Pages", name: "Home", kind: skPage, usesVectorSymbols: @["SunroomMark"]),
            StoryItem(group: "Pages", name: "Pre-Order", kind: skPage, usesVectorSymbols: @["SunroomMark"]),
          ]),
          StoryGroup(name: "Brand", kind: skVectorSymbol, expanded: true, items: @[
            StoryItem(group: "Brand", name: "SunroomMark", kind: skVectorSymbol),
          ]),
        ],
        id = "sunroom-bakehouse",
        vectorSymbols = @[
          VectorSymbol(name: "SunroomMark", svgContent: "<circle cx=\"32\" cy=\"32\" r=\"16\" fill=\"#B85A3A\"/>"),
        ])
      let vm = createEditorVM(ws)
      let r = MockRenderer()
      let root = renderVectorEditor[MockRenderer, MockNode](r, vm)
      discard vm.openVectorEditor(StoryRef(group: "Brand", name: "SunroomMark", kind: skVectorSymbol, index: 0))

      var liveHosts: seq[MockNode]
      collectByAttr(root, "data-vector-usage-live-svg", "true", liveHosts)
      check liveHosts.len == 2
      check "#B85A3A" in liveHosts[0].textContent

      # Mutate the vector symbol's SVG content and confirm live preview updates.
      var syms = vm.vectorEditor.symbols.val
      syms[0].svgContent = "<rect x=\"10\" y=\"10\" width=\"44\" height=\"44\" fill=\"#0F766E\"/>"
      vm.vectorEditor.symbols.val = syms

      liveHosts.setLen(0)
      collectByAttr(root, "data-vector-usage-live-svg", "true", liveHosts)
      check liveHosts.len == 2
      check "#0F766E" in liveHosts[0].textContent
      check "#0F766E" in liveHosts[1].textContent
      dispose()

  test "chrome bar Publish button toggles confirmation popover with live link":
    createRoot proc(dispose: proc()) =
      let ws = newEditorWorkspace("Sunroom Bakehouse", @[], id = "sunroom-bakehouse")
      let vm = createEditorVM(ws)
      let r = MockRenderer()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      let btn = findByAttr(shell, "data-preview-publish-button", "true")
      let pop = findByAttr(shell, "data-preview-publish-popover", "true")
      let link = findByAttr(shell, "data-preview-publish-live-link", "true")
      let domLabel = findByAttr(shell, "data-preview-publish-domain", "true")
      check btn != nil
      check pop != nil
      check link != nil
      check domLabel != nil
      check pop.styles.getOrDefault("display") == "none"
      btn.fireEvent("click")
      check pop.styles.getOrDefault("display") == "flex"
      check "sunroom.isonim.app" in domLabel.textContent
      check link.attributes.getOrDefault("href") == "/live/"
      dispose()

  test "storyboard reactively transitions from welcome state to mood board flow cards":
    createRoot proc(dispose: proc()) =
      let ws = newEditorWorkspace("Sunroom Bakehouse", @[], id = "sunroom-bakehouse")
      let vm = createEditorVM(ws)
      let r = MockRenderer()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      check findByAttr(shell, "data-studio-welcome-card", "true") != nil
      var cards: seq[MockNode]
      collectByAttr(shell, "data-flow-card", "true", cards)
      check cards.len == 0

      vm.sidebar.groups.val = @[
        StoryGroup(name: "Mood Boards", kind: skFlow, expanded: true, items: @[
          StoryItem(group: "Mood Boards", name: "Warm Editorial", kind: skFlow),
          StoryItem(group: "Mood Boards", name: "Playful Morning", kind: skFlow),
          StoryItem(group: "Mood Boards", name: "Quiet Craft", kind: skFlow),
        ])
      ]
      check findByAttr(shell, "data-studio-welcome-card", "true") == nil
      cards.setLen(0)
      collectByAttr(shell, "data-flow-card", "true", cards)
      check cards.len == 3
      dispose()

  test "safeScreenRoute and safeScreenDevice validate safe app routes and devices":
    check safeScreenRoute("/") == "/"
    check safeScreenRoute("/admin") == "/admin"
    check safeScreenRoute("/orders/today") == "/orders/today"
    check safeScreenRoute("https://evil.example/admin") == ""
    check safeScreenRoute("javascript:alert(1)") == ""
    check safeScreenRoute("/admin/../secret") == ""
    check safeScreenRoute("admin") == ""
    check safeScreenDevice("mobile") == "phone"
    check safeScreenDevice("phone") == "phone"
    check safeScreenDevice("desktop") == "desktop"
    check safeScreenDevice("tablet") == "tablet"
    check safeScreenDevice("invalid-size") == ""

  test "chat screen link cards switch story and viewport cleanly on click":
    createRoot proc(dispose: proc()) =
      let ws = newEditorWorkspace(
        "Sunroom Bakehouse",
        @[
          StoryGroup(name: "Pages", kind: skPage, expanded: true, items: @[
            StoryItem(group: "Pages", name: "Home", kind: skPage, route: "/"),
            StoryItem(group: "Pages", name: "Counter Admin", kind: skPage, route: "/admin"),
          ]),
        ],
        id = "sunroom-bakehouse")
      let vm = createEditorVM(ws)
      discard vm.selectStory(StoryRef(group: "Pages", name: "Home", kind: skPage, index: 0))
      vm.changeViewport(builtinViewportFromSlug("desktop"))

      let r = MockRenderer()
      let host = r.createElement("div")
      r.renderActivityTimeline(host, vm.chat,
        onOpenScreen = proc(route, storyId, device: string) =
          discard vm.openScreenLink(route, storyId, device))

      var state = vm.chat.activity.val
      state.entries.add ActivityEntry(
        id: "msg-admin-link", role: arAssistant, kind: aekMessageChunk, turn: 1,
        text: "I built a mobile Counter Admin screen for your phone:\n\n" &
          "```screen\nroute: /admin\nstory: Pages / Counter Admin\ndevice: mobile\ntitle: Counter Admin\nsubtitle: Tap to mark pastries sold out\n```\n\n" &
          "[Back to Storefront (/)](isonim-screen:///?device=desktop)\n\n" &
          "[Bad Link](isonim-screen://javascript:alert(1))")
      vm.chat.activity.val = state

      var linkCards: seq[MockNode]
      collectByAttr(host, "data-chat-screen-link", "true", linkCards)
      check linkCards.len == 2
      check linkCards[0].attributes.getOrDefault("data-chat-screen-route") == "/admin"
      check linkCards[0].attributes.getOrDefault("data-chat-screen-device") == "phone"
      check linkCards[1].attributes.getOrDefault("data-chat-screen-route") == "/"
      check linkCards[1].attributes.getOrDefault("data-chat-screen-device") == "desktop"

      # Click the /admin link card -> switches story to Counter Admin AND viewport to phone!
      linkCards[0].fireEvent("click")
      check vm.selectedStory.val.name == "Counter Admin"
      check vm.viewport.val.slug == "phone"

      # Click the / storefront link card -> switches back to Home AND desktop!
      linkCards[1].fireEvent("click")
      check vm.selectedStory.val.name == "Home"
      check vm.viewport.val.slug == "desktop"
      dispose()

  test "editor defaults to the Gold Dark theme and Settings picker switches gold/light cleanly":
    createRoot proc(dispose: proc()) =
      let ws = newEditorWorkspace("Sunroom Bakehouse", @[], id = "sunroom-bakehouse")
      let vm = createEditorVM(ws)
      check vm.editorTheme.val == "gold"
      let r = MockRenderer()
      let shell = renderEditorShell[MockRenderer, MockNode](r, vm)
      check shell.attributes.getOrDefault("data-theme") == "gold"

      let settingsBtn = findByAttr(shell, "data-editor-settings-button", "true")
      let settingsPop = findByAttr(shell, "data-editor-settings-popover", "true")
      let goldOpt = findByAttr(shell, "data-theme-option", "gold")
      let lightOpt = findByAttr(shell, "data-theme-option", "light")
      check settingsBtn != nil
      check settingsPop != nil
      check goldOpt != nil
      check lightOpt != nil
      # Studio Dark is not offered in Settings; its colours stay in browser.nim.
      check findByAttr(shell, "data-theme-option", "dark") == nil
      check goldOpt.textContent.contains("Gold Dark")
      check lightOpt.textContent.contains("Warm Light")
      check settingsPop.styles.getOrDefault("display") == "none"
      check goldOpt.attributes.getOrDefault("aria-pressed") == "true"
      check lightOpt.attributes.getOrDefault("aria-pressed") == "false"

      # Open Settings popover and switch to Warm Light
      settingsBtn.fireEvent("click")
      check settingsPop.styles.getOrDefault("display") == "flex"
      lightOpt.fireEvent("click")
      check vm.editorTheme.val == "light"
      check shell.attributes.getOrDefault("data-theme") == "light"
      check lightOpt.attributes.getOrDefault("aria-pressed") == "true"
      check goldOpt.attributes.getOrDefault("aria-pressed") == "false"

      # Switch back to Gold Dark
      goldOpt.fireEvent("click")
      check vm.editorTheme.val == "gold"
      check shell.attributes.getOrDefault("data-theme") == "gold"
      check goldOpt.attributes.getOrDefault("aria-pressed") == "true"
      dispose()
