## IsoNim Editor — shared workspace-wide & story-scoped settings controls.
##
## Provides:
##   * `renderWorkspaceSettingsCluster` — compact universal top-bar quick toggles
##     plus an organized, hierarchical, searchable multi-modification Settings
##     Menu popover (so projects with complex global settings never fight for
##     top-bar width).
##   * `renderStorySettingsBar` — slim story-scoped settings strip rendered
##     above the preview frame ONLY when the active story declares
##     `StoryItem.settings` (reusing the exact same control primitives and
##     overflow menu).

import std/[strutils, tables]

import isonim/core/[computation, owner, signals]
import isonim/core/nondet as nondet
import isonim/dsl/ui
import isonim/editor/types
import isonim/editor/viewmodels
import isonim/editor/workspace_controls
import isonim/editor/views/widgets/choice_group
import isonim/editor/views/ct_icons
import isonim/editor/views/view_lifecycle

when defined(js):
  import std/jsffi as jsffi
  # The dropdowns' listeners and box reads go through the nondet seams.
  proc settingsListenOn(node: jsffi.JsObject; event: cstring;
      handler: proc(ev: jsffi.JsObject); capture: bool): nondet.ListenerDisposer =
    ## The listen seam; the returned disposer removes the registration. It is
    ## registered with no owner, because each dropdown's own cleanup removes
    ## its listeners. The event name is a cstring because a captured Nim string
    ## reaches the listener encoded.
    var disposer: nondet.ListenerDisposer
    runWithOwner(nil, proc() =
      disposer = nondet.listen[jsffi.JsObject](node, $event, handler, capture))
    disposer
  proc settingsBoxOf(el: jsffi.JsObject): nondet.Rect =
    ## The measure seam: the element's bounding rectangle.
    nondet.measure(el)

const
  scBgSurface = "var(--isonim-bg-surface, #F2EFE9)"
  scBgCard = "var(--isonim-bg-card, #FCFBF8)"
  scBgPopup = "var(--isonim-bg-popup, #FCFBF8)"
  scBorder = "var(--isonim-border, #E5E0D7)"
  scBorderFaint = "var(--isonim-border-faint, #ECE8E1)"
  scBorderPopup = "var(--isonim-border-popup, #E5E0D7)"
  scShadowPopup = "var(--isonim-shadow-popover, 0 16px 40px rgba(29,28,26,0.14))"
  scTextPrimary = "var(--isonim-text-primary, #1D1C1A)"
  scTextSecondary = "var(--isonim-text-secondary, #4A4742)"
  scTextMuted = "var(--isonim-text-muted, #6B675F)"
  scAccent = "var(--isonim-accent, #775403)"
  scAccentSoft = "var(--isonim-accent-soft, #FFF8D4)"

proc settingIconSvg*(name: string): string =
  ## Canonical crisp 16x16 stroke SVGs for common workspace/story setting knobs
  ## (light/dark theme icons, language globe, multi-theme palette, sliders).
  case name.toLowerAscii
  of "moon":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="M13.2 9.9A5.5 5.5 0 0 1 6.1 2.8a5.6 5.6 0 1 0 7.1 7.1Z"/></svg>"""
  of "sun":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="3"/><path d="M8 1.5v1.6M8 12.9v1.6M1.5 8h1.6M12.9 8h1.6M3.4 3.4l1.1 1.1M11.5 11.5l1.1 1.1M12.6 3.4l-1.1 1.1M4.5 11.5l-1.1 1.1"/></svg>"""
  of "globe":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="6"/><path d="M2 8h12M8 2a9.2 9.2 0 0 1 0 12M8 2a9.2 9.2 0 0 0 0 12"/></svg>"""
  of "palette":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2a6 6 0 1 0 0 12c.9 0 1.4-.5 1.4-1.2 0-.4-.1-.7-.3-1-.2-.3-.3-.6-.3-1 0-.7.5-1.2 1.2-1.2h1.4A2.6 2.6 0 0 0 14 7c0-2.8-2.7-5-6-5Z"/><circle cx="5.5" cy="7" r=".7" fill="currentColor"/><circle cx="7.5" cy="4.8" r=".7" fill="currentColor"/><circle cx="10.5" cy="5.5" r=".7" fill="currentColor"/></svg>"""
  of "sliders":
    """<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"><path d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11"/><circle cx="5.5" cy="4.5" r="1.4" fill="currentColor"/><circle cx="10.5" cy="8" r="1.4" fill="currentColor"/><circle cx="6.5" cy="11.5" r="1.4" fill="currentColor"/></svg>"""
  else:
    ""

proc setIconHtml[E](node: E; svg: string) =
  when isDomViewHost(E):
    let s = cstring(svg)
    {.emit: ["if (", node, ") { ", node, ".innerHTML = ", s, "; }"].}
  else:
    discard node
    discard svg

proc effectiveSettingControlKind*(sp: WorkspaceSettingSpec): WorkspaceSettingControlKind =
  if sp.controlKind != wskAuto:
    return sp.controlKind
  if sp.options.len > 2:
    return wskDropdown
  for opt in sp.options:
    if opt.icon.len > 0:
      return wskIconToggle
  wskSegmented

proc renderSingleSettingControl[R, E](
    r: R;
    sp: WorkspaceSettingSpec;
    readValues: proc(): Table[string, string];
    writeValue: proc(key, val: string);
    attrPrefix: string;
    inMenu: bool): E =
  ## Render one `WorkspaceSettingSpec` control (inline bar OR inside a Settings
  ## Menu row), with reactive value sync and conditional `visibleWhenKey`.
  let kind = effectiveSettingControlKind(sp)
  let initVals = readValues()
  let curVal = initVals.getOrDefault(sp.key, sp.defaultValue)

  var wrapEl: E
  discard ui(r):
    tdiv(ref = wrapEl,
         display = (if inMenu: "flex" else: "inline-flex"),
         align_items = "center",
         justify_content = (if inMenu: "space-between" else: "flex-start"),
         gap = (if inMenu: "10px" else: "4px"),
         width = (if inMenu: "100%" else: "auto"),
         padding = (if inMenu: "5px 4px" else: "0"),
         flex_shrink = "0",
         position = "relative")
  r.setAttribute(wrapEl, "data-" & attrPrefix & "-setting", sp.key)
  r.setAttribute(wrapEl, "data-" & attrPrefix & "-setting-kind", $kind)

  var controlHost = wrapEl
  if inMenu:
    var labelCol: E
    discard ui(r):
      tdiv(ref = labelCol,
           display = "flex", flex_direction = "column", gap = "1px",
           min_width = "0", flex = "1"):
        span(font_size = "11px", font_weight = "500",
             color = scTextPrimary, line_height = "1.3"):
          text sp.label
        if sp.description.len > 0:
          span(font_size = "10px", color = scTextMuted, line_height = "1.3"):
            text sp.description
    r.appendChild(wrapEl, labelCol)
    var rightSlot: E
    discard ui(r):
      tdiv(ref = rightSlot,
           display = "inline-flex", align_items = "center",
           flex_shrink = "0", position = "relative")
    r.appendChild(wrapEl, rightSlot)
    controlHost = rightSlot

  if kind == wskCustom and sp.customControlMount != nil:
    when isDomViewHost(E):
      let mountHost = cast[WorkspaceCustomControlHost](controlHost)
      sp.customControlMount(
        mountHost,
        proc(): string =
          readValues().getOrDefault(sp.key, sp.defaultValue),
        proc(nextVal: string) =
          writeValue(sp.key, nextVal))
  elif kind == wskIconToggle:
    var trough: E
    discard ui(r):
      tdiv(ref = trough,
           role = "group",
           `aria-label` = sp.label,
           display = "inline-flex", align_items = "center",
           gap = "1px",
           background_color = scBgSurface,
           border = "1px solid " & scBorder,
           border_radius = "6px", padding = "1px 2px")
    r.appendChild(controlHost, trough)
    var btnNodes: seq[tuple[val: string, el: E]] = @[]
    for optIdx in 0 ..< sp.options.len:
      closureScope:
        let optVal = sp.options[optIdx].value
        let optLbl = sp.options[optIdx].label
        let svg = settingIconSvg(sp.options[optIdx].icon)
        var btn: E
        discard ui(r):
          tdiv(ref = btn,
               role = "button", tabindex = "0",
               `aria-label` = sp.label & ": " & optLbl,
               title = sp.label & ": " & optLbl,
               display = "inline-flex", align_items = "center",
               justify_content = "center",
               min_width = "24px", height = "22px",
               padding = "0 5px", border_radius = "4px",
               cursor = "pointer", user_select = "none",
               font_size = "11px", font_weight = "500")
        r.setAttribute(btn, "data-" & attrPrefix & "-setting-key", sp.key)
        r.setAttribute(btn, "data-" & attrPrefix & "-setting-option", optVal)
        if svg.len > 0:
          setIconHtml(btn, svg)
        else:
          r.setTextContent(btn, optLbl)
        r.addEventListener(btn, "click", proc() =
          writeValue(sp.key, optVal))
        r.appendChild(trough, btn)
        btnNodes.add((optVal, btn))

    let capturedBtns = btnNodes
    createRenderEffect proc() =
      let vals = readValues()
      let activeVal = vals.getOrDefault(sp.key, sp.defaultValue)
      for entry in capturedBtns:
        let active = entry.val == activeVal
        r.setAttribute(entry.el, "aria-pressed", if active: "true" else: "false")
        r.setStyle(entry.el, "background-color",
          if active: "var(--isonim-bg-active-pill, rgba(255,255,255,0.12))" else: "transparent")
        r.setStyle(entry.el, "color",
          if active: scTextPrimary else: scTextSecondary)

  elif kind == wskDropdown:
    let dropdownOpen = createSignal(false)
    let searchQuery = createSignal("")
    var triggerBtn: E
    var valueLabelEl: E
    var leadIconEl: E
    let leadSvg = settingIconSvg(sp.icon)
    discard ui(r):
      tdiv(ref = triggerBtn,
           role = "button", tabindex = "0",
           `aria-haspopup` = "listbox",
           `aria-expanded` = "false",
           `aria-label` = sp.label,
           title = sp.label,
           display = "inline-flex", align_items = "center",
           gap = "5px", height = "24px",
           padding = "0 7px",
           background_color = scBgSurface,
           border = "1px solid " & scBorder,
           border_radius = "6px",
           font_size = "11px", line_height = "1",
           color = scTextPrimary,
           cursor = "pointer", user_select = "none"):
        if leadSvg.len > 0:
          tspan(ref = leadIconEl, display = "inline-flex",
                align_items = "center", color = scTextSecondary)
        if not inMenu:
          tspan(font_size = "10px", font_weight = "600",
                color = scTextSecondary, white_space = "nowrap"):
            text sp.label
        tspan(ref = valueLabelEl, font_weight = "600",
              color = scTextPrimary, white_space = "nowrap"):
          text curVal
        r.newCtIconHost(ctUiChevronDown, "12px")
    r.setAttribute(triggerBtn, "data-" & attrPrefix & "-setting-trigger", sp.key)
    if leadSvg.len > 0:
      setIconHtml(leadIconEl, leadSvg)
    r.appendChild(controlHost, triggerBtn)

    var popupEl: E
    var searchInputEl: E
    var listEl: E
    discard ui(r):
      tdiv(ref = popupEl,
           position = "fixed", left = "0", top = "0",
           min_width = "168px", max_width = "240px",
           padding = "6px",
           background_color = scBgPopup,
           border = "1px solid " & scBorderPopup,
           border_radius = "6px",
           box_shadow = scShadowPopup,
           z_index = "65",
           display = "none", flex_direction = "column", gap = "4px"):
        input(ref = searchInputEl,
              `type` = "text",
              placeholder = "Search " & sp.label & "…",
              `aria-label` = "Search " & sp.label,
              width = "100%", box_sizing = "border-box",
              padding = "4px 7px",
              font_size = "11px", font_family = "inherit",
              color = scTextPrimary,
              background_color = scBgSurface,
              border = "1px solid " & scBorder,
              border_radius = "4px", outline = "none")
        tdiv(ref = listEl, role = "listbox",
             `aria-label` = sp.label & " options",
             display = "flex", flex_direction = "column",
             gap = "1px", max_height = "220px", overflow_y = "auto")
    r.setAttribute(popupEl, "data-" & attrPrefix & "-setting-dropdown", sp.key)
    r.setAttribute(searchInputEl, "data-" & attrPrefix & "-setting-search", sp.key)
    r.appendChild(controlHost, popupEl)

    let openSig = dropdownOpen
    let querySig = searchQuery
    let trigEl = triggerBtn
    let popEl = popupEl
    let srchEl = searchInputEl
    let lstEl = listEl
    let valLblEl = valueLabelEl

    r.addEventListener(trigEl, "click", proc() =
      let next = not openSig.value
      if next:
        querySig.val = ""
        when isDomViewHost(E):
          {.emit: ["if (", srchEl, ") { ", srchEl, ".value = ''; }"].}
      openSig.val = next)

    when isDomViewHost(E):
      let onInputCb = proc(q: cstring) =
        querySig.val = $q
      let closeCb = proc() =
        openSig.val = false
      let listenOn = settingsListenOn
      {.emit: ["""
        (function (trig, pop, inp, onInp, onClose, listenOn) {
          var disposers = [];
          if (inp) {
            disposers.push(listenOn(inp, 'input', function () { onInp(inp.value || ''); }, false));
            disposers.push(listenOn(inp, 'keydown', function (e) {
              if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); onClose(); }
            }, false));
          }
          var onDown = function (e) {
            if (pop.style.display === 'none') return;
            if (trig.contains(e.target) || pop.contains(e.target)) return;
            onClose();
          };
          var onKey = function (e) {
            if (e.key === 'Escape' && pop.style.display !== 'none') {
              e.preventDefault(); e.stopPropagation(); onClose();
            }
          };
          disposers.push(listenOn(document, 'mousedown', onDown, true));
          disposers.push(listenOn(window, 'keydown', onKey, true));
          pop.__wsCleanup = function () {
            disposers.splice(0).forEach(function (dispose) { dispose(); });
          };
        })(""", trigEl, ", ", popEl, ", ", srchEl, ", ", onInputCb, ", ", closeCb, ", ", listenOn, ");"].}
      onCleanup proc() =
        {.emit: ["if (", popEl, " && ", popEl, ".__wsCleanup) ", popEl, ".__wsCleanup();"].}

    createRenderEffect proc() =
      let open = openSig.val
      r.setAttribute(trigEl, "aria-expanded", if open: "true" else: "false")
      if open:
        when isDomViewHost(E):
          var pl = 0.0
          var pt = 0.0
          let boxOf = settingsBoxOf
          {.emit: ["""
            if (""", trigEl, """) {
              var b = """, boxOf, """(""", trigEl, """);
              """, pl, """ = Math.max(8, Math.min(b.x, window.innerWidth - 190));
              """, pt, """ = b.y + b.height + 4;
            }
          """].}
          r.setStyle(popEl, "left", $pl & "px")
          r.setStyle(popEl, "top", $pt & "px")
        r.setStyle(popEl, "display", "flex")
        when isDomViewHost(E):
          discard nondet.scheduleAt(0, proc() =
            {.emit: ["try { if (", srchEl, ") ", srchEl, ".focus(); } catch(e){}"].})
      else:
        r.setStyle(popEl, "display", "none")

    createRenderEffect proc() =
      let vals = readValues()
      let activeVal = vals.getOrDefault(sp.key, sp.defaultValue)
      let q = querySig.val.strip().toLowerAscii
      var activeLabel = activeVal
      for opt in sp.options:
        if opt.value == activeVal:
          activeLabel = opt.label
          break
      r.setTextContent(valLblEl, activeLabel)
      r.clearChildren(lstEl)
      for optIdx in 0 ..< sp.options.len:
        let opt = sp.options[optIdx]
        if q.len > 0 and q notin opt.label.toLowerAscii and q notin opt.value.toLowerAscii:
          continue
        closureScope:
          let optVal = sp.options[optIdx].value
          let optLbl = sp.options[optIdx].label
          let isSel = optVal == activeVal
          var rowEl: E
          discard ui(r):
            tdiv(ref = rowEl,
                 role = "option",
                 `aria-selected` = (if isSel: "true" else: "false"),
                 display = "flex", align_items = "center",
                 justify_content = "space-between",
                 gap = "8px", padding = "5px 8px",
                 font_size = "11px",
                 font_weight = (if isSel: "600" else: "500"),
                 color = scTextPrimary,
                 background_color = (if isSel: "var(--isonim-bg-active-pill, rgba(255,255,255,0.08))" else: "transparent"),
                 border_radius = "4px", cursor = "pointer",
                 white_space = "nowrap"):
              tspan():
                text optLbl
              tspan(font_size = "10px",
                    color = (if isSel: scTextPrimary else: "transparent")):
                text "✓"
          r.setAttribute(rowEl, "data-" & attrPrefix & "-setting-key", sp.key)
          r.setAttribute(rowEl, "data-" & attrPrefix & "-setting-option", optVal)
          r.addEventListener(rowEl, "click", proc() =
            writeValue(sp.key, optVal)
            openSig.val = false)
          r.appendChild(lstEl, rowEl)

  else:
    # Compact segmented pills (2-choice visual or layout modes).
    var labels = newSeqOfCap[string](sp.options.len)
    for opt in sp.options:
      labels.add opt.label
    var initIdx = 0
    for idx, opt in sp.options:
      if opt.value == curVal:
        initIdx = idx
        break
    var choiceHost: E
    if inMenu:
      discard ui(r):
        tdiv(ref = choiceHost,
             display = "inline-flex", align_items = "center",
             background_color = scBgSurface,
             border = "1px solid " & scBorder,
             border_radius = "6px", padding = "1px 2px")
      r.appendChild(controlHost, choiceHost)
    else:
      let segWrap = ui(r):
        tdiv(display = "inline-flex", align_items = "center", gap = "4px"):
          span(font_size = "10px", font_weight = "600",
               letter_spacing = "0.03em",
               color = scTextSecondary, white_space = "nowrap",
               user_select = "none"):
            text sp.label
          tdiv(ref = choiceHost,
               display = "inline-flex", align_items = "center",
               background_color = scBgSurface,
               border = "1px solid " & scBorder,
               border_radius = "6px", padding = "1px 2px")
      r.appendChild(controlHost, segWrap)

    let choiceVm = createSegmentedChoiceVM(labels, initialIndex = initIdx)
    r.mountSegmentedChoice(choiceHost, choiceVm,
      proc(i: int) {.closure.} =
        if i >= 0 and i < sp.options.len:
          writeValue(sp.key, sp.options[i].value),
      variant = cgvTransparent,
      quietActive = true,
      onPillMounted = proc(pill: E; i: int) =
        if i >= 0 and i < sp.options.len:
          r.setAttribute(pill, "data-" & attrPrefix & "-setting-key", sp.key)
          r.setAttribute(pill, "data-" & attrPrefix & "-setting-option", sp.options[i].value)
          r.setAttribute(pill, "aria-label", sp.label & ": " & sp.options[i].label))

    createRenderEffect proc() =
      let vals = readValues()
      let activeVal = vals.getOrDefault(sp.key, sp.defaultValue)
      for idx, opt in sp.options:
        if opt.value == activeVal:
          if choiceVm.activeIndex.value != idx:
            choiceVm.activate(idx)
          break

  # Conditional visibility for dependent settings (`visibleWhenKey`).
  let wrappedItem = wrapEl
  if sp.visibleWhenKey.len > 0:
    createRenderEffect proc() =
      let vals = readValues()
      let condVal = vals.getOrDefault(sp.visibleWhenKey, "")
      let vis = condVal == sp.visibleWhenValue
      r.setStyle(wrappedItem, "display",
        if vis: (if inMenu: "flex" else: "inline-flex") else: "none")
      r.setAttribute(wrappedItem, "data-" & attrPrefix & "-setting-visible",
        if vis: "true" else: "false")

  wrapEl

proc settingMatchesMenuFilter(sp: WorkspaceSettingSpec; sectionPath, q: string): bool =
  if q.len == 0:
    return true
  if q in sp.label.toLowerAscii or q in sp.key.toLowerAscii or
      q in sp.description.toLowerAscii or q in sectionPath.toLowerAscii:
    return true
  for opt in sp.options:
    if q in opt.label.toLowerAscii or q in opt.value.toLowerAscii:
      return true
  false

proc renderSettingsMenuButton[R, E](
    r: R;
    menuSpecs: seq[WorkspaceSettingSpec];
    readValues: proc(): Table[string, string];
    writeValue: proc(key, val: string);
    resetMenu: proc();
    menuTitle: string;
    triggerLabel: string;
    attrPrefix: string): E =
  ## Organized, hierarchical, searchable multi-modification Settings Menu button
  ## & popover. Stays open across multiple setting changes so users can adjust
  ## complex global or story setting trees without crowding the top bar.
  let menuOpen = createSignal(false)
  let menuSearch = createSignal("")
  let sections = groupMenuSettings(menuSpecs)
  let showSearch = menuSpecs.len >= 4

  var containerEl: E
  var triggerBtn: E
  var slidersIconEl: E
  var modBadgeEl: E
  var popoverEl: E
  var searchEl: E
  var resetBtnEl: E
  var bodyEl: E

  discard ui(r):
    tdiv(ref = containerEl,
         display = "inline-flex", align_items = "center",
         position = "relative", flex_shrink = "0"):
      tdiv(ref = triggerBtn,
           role = "button", tabindex = "0",
           `aria-haspopup` = "menu",
           `aria-expanded` = "false",
           `aria-label` = menuTitle,
           title = menuTitle,
           display = "inline-flex", align_items = "center",
           gap = "5px", height = "24px",
           padding = "0 8px",
           background_color = scBgSurface,
           border = "1px solid " & scBorder,
           border_radius = "6px",
           font_size = "11px", font_weight = "500", line_height = "1",
           color = scTextPrimary,
           cursor = "pointer", user_select = "none"):
        tspan(ref = slidersIconEl, display = "inline-flex",
              align_items = "center", color = scTextSecondary)
        tspan(white_space = "nowrap"):
          text triggerLabel
        tspan(ref = modBadgeEl,
              display = "none",
              min_width = "14px", height = "14px",
              padding = "0 4px", border_radius = "999px",
              background_color = scAccentSoft,
              color = scAccent,
              font_size = "9px", font_weight = "700",
              align_items = "center", justify_content = "center"):
          text "0"
      tdiv(ref = popoverEl,
           role = "menu",
           `aria-label` = menuTitle,
           position = "fixed", left = "0", top = "0",
           min_width = "290px", max_width = "350px",
           max_height = "70vh",
           background_color = scBgPopup,
           border = "1px solid " & scBorderPopup,
           border_radius = "8px",
           box_shadow = scShadowPopup,
           z_index = "58",
           display = "none", flex_direction = "column",
           overflow = "hidden"):
        tdiv(display = "flex", align_items = "center",
             justify_content = "space-between",
             gap = "8px", padding = "8px 12px",
             border_bottom = "1px solid " & scBorderFaint):
          span(font_size = "11px", font_weight = "700",
               color = scTextPrimary, letter_spacing = "0.01em"):
            text menuTitle
          tdiv(ref = resetBtnEl,
               role = "button", tabindex = "0",
               `aria-label` = "Reset " & menuTitle,
               font_size = "10px", font_weight = "600",
               color = scTextMuted,
               padding = "2px 6px", border_radius = "4px",
               cursor = "pointer", user_select = "none"):
            text "Reset"
        if showSearch:
          tdiv(padding = "8px 10px 4px 10px"):
            input(ref = searchEl,
                  `type` = "text",
                  placeholder = "Filter settings…",
                  `aria-label` = "Filter " & menuTitle,
                  width = "100%", box_sizing = "border-box",
                  padding = "5px 8px",
                  font_size = "11px", font_family = "inherit",
                  color = scTextPrimary,
                  background_color = scBgSurface,
                  border = "1px solid " & scBorder,
                  border_radius = "5px", outline = "none")
        tdiv(ref = bodyEl,
             display = "flex", flex_direction = "column",
             gap = "4px", padding = "8px 10px 10px 10px",
             overflow_y = "auto")

  setIconHtml(slidersIconEl, settingIconSvg("sliders"))
  r.setAttribute(triggerBtn, "data-" & attrPrefix & "-settings-menu-trigger", "true")
  r.setAttribute(popoverEl, "data-" & attrPrefix & "-settings-menu", "true")
  r.setAttribute(resetBtnEl, "data-" & attrPrefix & "-settings-menu-reset", "true")
  if showSearch:
    r.setAttribute(searchEl, "data-" & attrPrefix & "-settings-menu-search", "true")

  # Populate hierarchical sections inside bodyEl; filter reactively via display
  # toggling so mounted controls retain state without rebuilding on keystrokes.
  var sectionEntries: seq[tuple[
    secEl: E,
    path: string,
    rows: seq[tuple[el: E, sp: WorkspaceSettingSpec]]
  ]] = @[]

  for secIdx in 0 ..< sections.len:
    let sec = sections[secIdx]
    var secWrap: E
    let indentPx = sec.depth * 10
    discard ui(r):
      tdiv(ref = secWrap,
           `data-settings-menu-group` = sec.groupPath,
           display = "flex", flex_direction = "column",
           gap = "2px",
           margin_top = (if secIdx > 0 and sec.depth == 0: "6px" else: "2px"),
           padding_top = (if secIdx > 0 and sec.depth == 0: "6px" else: "0"),
           padding_left = (if indentPx > 0: $indentPx & "px" else: "0"),
           border_top = (if secIdx > 0 and sec.depth == 0: "1px solid " & scBorderFaint else: "none"),
           border_left = (if sec.depth > 0: "2px solid " & scBorderFaint else: "none")):
        span(font_size = (if sec.depth == 0: "10px" else: "10px"),
             font_weight = (if sec.depth == 0: "700" else: "600"),
             text_transform = (if sec.depth == 0: "uppercase" else: "none"),
             letter_spacing = (if sec.depth == 0: "0.05em" else: "0.01em"),
             color = (if sec.depth == 0: scTextMuted else: scTextSecondary),
             padding = "2px 4px",
             user_select = "none"):
          text sec.displayTitle
    var rowRefs: seq[tuple[el: E, sp: WorkspaceSettingSpec]] = @[]
    for itemIdx in 0 ..< sec.items.len:
      let sp = sec.items[itemIdx]
      let rowEl = renderSingleSettingControl[R, E](
        r, sp, readValues, writeValue, attrPrefix, inMenu = true)
      r.appendChild(secWrap, rowEl)
      rowRefs.add((rowEl, sp))
    r.appendChild(bodyEl, secWrap)
    sectionEntries.add((secWrap, sec.groupPath, rowRefs))

  # Empty-search hint
  var emptyHintEl: E
  discard ui(r):
    span(ref = emptyHintEl,
         display = "none",
         font_size = "11px", color = scTextMuted,
         padding = "10px 6px", text_align = "center"):
      text "No matching settings."
  r.appendChild(bodyEl, emptyHintEl)

  let openSig = menuOpen
  let querySig = menuSearch
  let trigEl = triggerBtn
  let popEl = popoverEl
  let badgeEl = modBadgeEl
  let rstEl = resetBtnEl
  let capturedSections = sectionEntries
  let capturedEmpty = emptyHintEl

  r.addEventListener(trigEl, "click", proc() =
    let next = not openSig.value
    if next and showSearch:
      querySig.val = ""
      when isDomViewHost(E):
        {.emit: ["if (", searchEl, ") { ", searchEl, ".value = ''; }"].}
    openSig.val = next)

  r.addEventListener(rstEl, "click", proc() =
    resetMenu())

  when isDomViewHost(E):
    let onInputCb = proc(q: cstring) =
      querySig.val = $q
    let closeCb = proc() =
      openSig.val = false
    let listenOn = settingsListenOn
    {.emit: [popEl, ".__menuDisposers = [];"].}
    if showSearch:
      {.emit: ["""
        (function (pop, inp, onInp, onClose, listenOn) {
          if (!inp) return;
          pop.__menuDisposers.push(listenOn(inp, 'input', function () {
            onInp(inp.value || '');
          }, false));
          pop.__menuDisposers.push(listenOn(inp, 'keydown', function (e) {
            if (e.key === 'Escape') { e.preventDefault(); onClose(); }
          }, false));
        })(""", popEl, ", ", searchEl, ", ", onInputCb, ", ", closeCb, ", ", listenOn, ");"].}
    {.emit: ["""
      (function (trig, pop, onClose, listenOn) {
        var onDown = function (e) {
          if (pop.style.display === 'none') return;
          if (trig.contains(e.target) || pop.contains(e.target)) return;
          // Keep menu open if the user clicked a nested setting dropdown popup.
          if (e.target && e.target.closest &&
              (e.target.closest('[data-workspace-setting-dropdown]') ||
               e.target.closest('[data-story-setting-dropdown]'))) return;
          onClose();
        };
        var onKey = function (e) {
          if (e.key === 'Escape' && pop.style.display !== 'none') {
            e.preventDefault(); onClose();
          }
        };
        pop.__menuDisposers.push(listenOn(document, 'mousedown', onDown, true));
        pop.__menuDisposers.push(listenOn(window, 'keydown', onKey, true));
        pop.__menuCleanup = function () {
          pop.__menuDisposers.splice(0).forEach(function (dispose) { dispose(); });
        };
      })(""", trigEl, ", ", popEl, ", ", closeCb, ", ", listenOn, ");"].}
    onCleanup proc() =
      {.emit: ["if (", popEl, " && ", popEl, ".__menuCleanup) ", popEl, ".__menuCleanup();"].}

  # Position & toggle popover visibility
  createRenderEffect proc() =
    let open = openSig.val
    r.setAttribute(trigEl, "aria-expanded", if open: "true" else: "false")
    if open:
      when isDomViewHost(E):
        var pl = 0.0
        var pt = 0.0
        let boxOf = settingsBoxOf
        {.emit: ["""
          if (""", trigEl, """) {
            var b = """, boxOf, """(""", trigEl, """);
            """, pl, """ = Math.max(8, Math.min(b.x, window.innerWidth - 330));
            """, pt, """ = b.y + b.height + 5;
          }
        """].}
        r.setStyle(popEl, "left", $pl & "px")
        r.setStyle(popEl, "top", $pt & "px")
      r.setStyle(popEl, "display", "flex")
      if showSearch:
        when isDomViewHost(E):
          discard nondet.scheduleAt(0, proc() =
            {.emit: ["try { if (", searchEl, ") ", searchEl, ".focus(); } catch(e){}"].})
    else:
      r.setStyle(popEl, "display", "none")

  # Track modified count badge & Reset button state
  createRenderEffect proc() =
    let vals = readValues()
    var modified = 0
    for sp in menuSpecs:
      var defVal = sp.defaultValue
      if defVal.len == 0 and sp.options.len > 0:
        defVal = sp.options[0].value
      if vals.getOrDefault(sp.key, defVal) != defVal:
        inc modified
    if modified > 0:
      r.setTextContent(badgeEl, $modified)
      r.setStyle(badgeEl, "display", "inline-flex")
      r.setStyle(rstEl, "color", scAccent)
      r.setStyle(rstEl, "opacity", "1")
      r.setAttribute(rstEl, "aria-disabled", "false")
    else:
      r.setStyle(badgeEl, "display", "none")
      r.setStyle(rstEl, "color", scTextMuted)
      r.setStyle(rstEl, "opacity", "0.5")
      r.setAttribute(rstEl, "aria-disabled", "true")

  # Live filter across groups & rows (respecting conditional visibility!)
  createRenderEffect proc() =
    let q = querySig.val.strip().toLowerAscii
    let vals = readValues()
    var anySectionVisible = false
    for idx in 0 ..< capturedSections.len:
      let entry = capturedSections[idx]
      var anyRowMatch = false
      for row in entry.rows:
        let condVis = row.sp.visibleWhenKey.len == 0 or
          vals.getOrDefault(row.sp.visibleWhenKey, "") == row.sp.visibleWhenValue
        let textMatch = settingMatchesMenuFilter(row.sp, entry.path, q)
        let showRow = condVis and textMatch
        r.setStyle(row.el, "display", if showRow: "flex" else: "none")
        if showRow:
          anyRowMatch = true
      # Keep ancestor header visible if any descendant section matched
      if not anyRowMatch and entry.rows.len == 0:
        let childPrefix = entry.path & " / "
        for otherIdx in 0 ..< capturedSections.len:
          let other = capturedSections[otherIdx]
          if other.path.startsWith(childPrefix):
            for row in other.rows:
              let condVis = row.sp.visibleWhenKey.len == 0 or
                vals.getOrDefault(row.sp.visibleWhenKey, "") == row.sp.visibleWhenValue
              if condVis and settingMatchesMenuFilter(row.sp, other.path, q):
                anyRowMatch = true
                break
          if anyRowMatch: break
      r.setStyle(entry.secEl, "display", if anyRowMatch: "flex" else: "none")
      if anyRowMatch:
        anySectionVisible = true
    r.setStyle(capturedEmpty, "display",
      if q.len > 0 and not anySectionVisible: "block" else: "none")

  containerEl

proc renderWorkspaceSettingsCluster*[R, E](r: R; vm: EditorVM): E =
  ## Project-defined workspace-wide setting pickers rendered in the central
  ## top-bar area beside the screen-size strip. Universal quick toggles
  ## (`wspTopBar`, or up to 2 ungrouped `wspAuto` specs) appear inline; grouped
  ## (`workspaceSettingsMenuGroup`) or overflow settings automatically live
  ## inside the organized Workspace Settings Menu popover so projects never
  ## fight for top-bar area.
  let cluster = ui(r):
    tdiv(`data-toolbar-cluster` = "workspace-settings",
         `data-workspace-settings-cluster` = "true",
         display = "none", align_items = "center",
         gap = "8px", flex_shrink = "0")

  let capturedVm = vm
  var disposeInner: proc() = nil

  createRenderEffect proc() =
    let specs = capturedVm.workspaceSettingSpecs.val
    if disposeInner != nil:
      disposeInner()
      disposeInner = nil
    r.clearChildren(cluster)
    if specs.len == 0:
      r.setStyle(cluster, "display", "none")
      return
    r.setStyle(cluster, "display", "inline-flex")

    let sep = ui(r):
      tdiv(width = "1px", height = "16px",
           background_color = scBorder, flex_shrink = "0")
    r.appendChild(cluster, sep)

    let parts = partitionWorkspaceSettings(specs, maxAutoTopBar = 2)
    let readVals = proc(): Table[string, string] =
      capturedVm.workspaceSettingValues.val
    let writeVal = proc(key, val: string) =
      capturedVm.setWorkspaceSetting(key, val)

    createDetachedRoot(proc(dispose: proc()) =
      disposeInner = dispose
      for i in 0 ..< parts.topBar.len:
        let itemEl = renderSingleSettingControl[R, E](
          r, parts.topBar[i], readVals, writeVal, "workspace", inMenu = false)
        r.appendChild(cluster, itemEl)

      if parts.menu.len > 0:
        var menuKeys = newSeqOfCap[string](parts.menu.len)
        for sp in parts.menu:
          menuKeys.add sp.key
        let resetMenuFn = proc() =
          capturedVm.resetWorkspaceSettings(menuKeys)
        let menuBtn = renderSettingsMenuButton[R, E](
          r, parts.menu, readVals, writeVal, resetMenuFn,
          menuTitle = "Workspace Settings",
          triggerLabel = "Settings",
          attrPrefix = "workspace")
        r.appendChild(cluster, menuBtn))

  onCleanup proc() =
    if disposeInner != nil:
      disposeInner()
      disposeInner = nil

  cluster

proc renderStorySettingsBar*[R, E](r: R; vm: EditorVM): E =
  ## Story-scoped settings bar rendered right above the preview frame ONLY when
  ## the active story declares `StoryItem.settings`. Hidden (`display: none`)
  ## on every story that declares no story-specific settings.
  let bar = ui(r):
    tdiv(`data-story-settings-bar` = "true",
         role = "toolbar",
         `aria-label` = "Story settings",
         display = "none", align_items = "center",
         flex_wrap = "wrap",
         gap = "10px",
         padding = "6px 14px",
         background_color = scBgCard,
         border_bottom = "1px solid " & scBorder,
         flex_shrink = "0")

  let capturedVm = vm
  var disposeInner: proc() = nil

  createRenderEffect proc() =
    let story = capturedVm.selectedStory.val
    let specs = capturedVm.storySettingSpecsFor(story)
    if disposeInner != nil:
      disposeInner()
      disposeInner = nil
    r.clearChildren(bar)
    if specs.len == 0:
      r.setStyle(bar, "display", "none")
      return
    r.setStyle(bar, "display", "flex")

    let tag = ui(r):
      span(font_size = "10px", font_weight = "700",
           text_transform = "uppercase", letter_spacing = "0.06em",
           color = scTextMuted, user_select = "none",
           padding_right = "4px",
           border_right = "1px solid " & scBorderFaint):
        text "Story"
    r.appendChild(bar, tag)

    let activeStory = story
    let skey = storySettingsKey(activeStory)
    let parts = partitionWorkspaceSettings(specs, maxAutoTopBar = 3)
    let readVals = proc(): Table[string, string] =
      let allVals = capturedVm.storySettingValues.val
      if allVals.hasKey(skey): allVals[skey]
      else: initTable[string, string]()
    let writeVal = proc(key, val: string) =
      capturedVm.setStorySetting(activeStory, key, val)

    createDetachedRoot(proc(dispose: proc()) =
      disposeInner = dispose
      for i in 0 ..< parts.topBar.len:
        let itemEl = renderSingleSettingControl[R, E](
          r, parts.topBar[i], readVals, writeVal, "story", inMenu = false)
        r.appendChild(bar, itemEl)

      if parts.menu.len > 0:
        var menuKeys = newSeqOfCap[string](parts.menu.len)
        for sp in parts.menu:
          menuKeys.add sp.key
        let resetMenuFn = proc() =
          capturedVm.resetStorySettings(activeStory, menuKeys)
        let menuBtn = renderSettingsMenuButton[R, E](
          r, parts.menu, readVals, writeVal, resetMenuFn,
          menuTitle = "Story Settings",
          triggerLabel = "More",
          attrPrefix = "story")
        r.appendChild(bar, menuBtn))

  onCleanup proc() =
    if disposeInner != nil:
      disposeInner()
      disposeInner = nil

  bar
